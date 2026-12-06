import Darwin
import Foundation

public enum BunPluginRuntimeError: LocalizedError, Sendable {
    case bunNotFound
    case runtimeEntryNotFound
    case launchFailed(String)
    case processNotRunning
    case requestTimedOut(String)
    case remoteError(code: Int, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .bunNotFound:
            "Bun executable not found (checked TANDOCK_BUN_PATH, ~/.bun/bin/bun, /opt/homebrew/bin/bun, /usr/local/bin/bun)"
        case .runtimeEntryNotFound:
            "Plugin runtime entry (plugin-runtime/src/index.ts) not found"
        case let .launchFailed(reason):
            "Failed to launch Bun plugin runtime: \(reason)"
        case .processNotRunning:
            "Bun plugin runtime process is not running"
        case let .requestTimedOut(method):
            "Bun plugin runtime request timed out: \(method)"
        case let .remoteError(code, message):
            "Plugin runtime error (\(code)): \(message)"
        case let .invalidResponse(reason):
            "Invalid response from Bun plugin runtime: \(reason)"
        }
    }
}

public struct TandockPluginRuntimeConfig: Equatable, Sendable {
    public let bunExecutablePath: String?
    public let runtimeEntryPath: String?
    public let builtinPluginsDirectory: URL?
    public let userPluginsDirectory: URL?
    public let requestTimeoutSeconds: Double

    public init(
        bunExecutablePath: String? = nil,
        runtimeEntryPath: String? = nil,
        builtinPluginsDirectory: URL? = nil,
        userPluginsDirectory: URL? = nil,
        requestTimeoutSeconds: Double = 20.0
    ) {
        self.bunExecutablePath = bunExecutablePath
        self.runtimeEntryPath = runtimeEntryPath
        self.builtinPluginsDirectory = builtinPluginsDirectory
        self.userPluginsDirectory = userPluginsDirectory
        self.requestTimeoutSeconds = max(1.0, requestTimeoutSeconds)
    }

    public static func resolveBunExecutable(override: String? = nil) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let override, !override.isEmpty {
            candidates.append(override)
        }
        if let envPath = ProcessInfo.processInfo.environment["TANDOCK_BUN_PATH"], !envPath.isEmpty {
            candidates.append(envPath)
        }
        let home = fm.homeDirectoryForCurrentUser.path
        candidates.append("\(home)/.bun/bin/bun")
        candidates.append("/opt/homebrew/bin/bun")
        candidates.append("/usr/local/bin/bun")

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/bun")
            }
        }

        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
    }

    public static func resolveRuntimeEntry(override: String? = nil) -> URL? {
        let fm = FileManager.default
        if let override, !override.isEmpty {
            let url = URL(fileURLWithPath: override).standardizedFileURL
            if fm.fileExists(atPath: url.path) { return url }
        }
        if let envEntry = ProcessInfo.processInfo.environment["TANDOCK_PLUGIN_RUNTIME_ENTRY"], !envEntry.isEmpty {
            let url = URL(fileURLWithPath: envEntry).standardizedFileURL
            if fm.fileExists(atPath: url.path) { return url }
        }

        // Check relative to current working directory and walking up parent directories
        var searchBases: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true),
            Bundle.main.bundleURL
        ]
        // Also walk up from this source file's compile-time path (useful in SwiftPM tests)
        searchBases.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent())

        for base in searchBases {
            var cursor = base.standardizedFileURL
            for _ in 0..<8 {
                let candidates = [
                    cursor.appendingPathComponent("plugin-runtime/src/index.ts"),
                    cursor.appendingPathComponent("Resources/plugin-runtime/src/index.ts")
                ]
                for candidate in candidates where fm.fileExists(atPath: candidate.path) {
                    return candidate
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }
        return nil
    }
}

private final class PendingRPCWaiter: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    var response: JSONRPCResponse?
    var failure: Error?
}

public final class BunPluginRuntimeHost: @unchecked Sendable {
    public let repository: TandockTaskRepository
    public let paths: TandockDaemonPaths
    public let config: TandockPluginRuntimeConfig

    private let stateLock = NSLock()
    private let writeLock = NSLock()
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var isInitialized = false
    private var isShuttingDown = false
    private var nextRequestID: Int64 = 1
    private var pendingWaiters: [Int64: PendingRPCWaiter] = [:]
    private var turnCompletedHandler: (@Sendable (String, String, String, String) -> Void)?

    private let readQueue = DispatchQueue(label: "dev.tandock.plugin-runtime.stdout", qos: .userInitiated)
    private let stderrQueue = DispatchQueue(label: "dev.tandock.plugin-runtime.stderr", qos: .utility)
    private let eventQueue = DispatchQueue(label: "dev.tandock.plugin-runtime.events", qos: .userInitiated)

    public init(
        repository: TandockTaskRepository,
        paths: TandockDaemonPaths,
        config: TandockPluginRuntimeConfig = TandockPluginRuntimeConfig()
    ) {
        self.repository = repository
        self.paths = paths
        self.config = config
    }

    deinit {
        shutdown()
    }

    public var runtimeProcessID: Int32? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let proc = process, proc.isRunning else { return nil }
        return proc.processIdentifier
    }

    public var isRunning: Bool {
        runtimeProcessID != nil
    }

    public func setTurnCompletedHandler(
        _ handler: (@Sendable (_ todoID: String, _ stepID: String, _ exitStatus: String, _ summary: String) -> Void)?
    ) {
        stateLock.lock()
        turnCompletedHandler = handler
        stateLock.unlock()
    }

    // MARK: - High-Level Plugin & Session Operations

    public func listPlugins() throws -> PluginListResult {
        try ensureStarted()
        return try call(method: "plugin.list", params: nil)
    }

    public func reloadPlugins() throws -> PluginListResult {
        try ensureStarted()
        let params: JSONValue = .object([
            "user_plugins_dir": .string(resolvedUserPluginsDirectory().path)
        ])
        return try call(method: "plugin.reload", params: params)
    }

    public func healthCheck(pluginID: String? = nil) throws -> PluginHealthCheckResult {
        try ensureStarted()
        let params: JSONValue? = pluginID.map { .object(["plugin_id": .string($0)]) }
        return try call(method: "plugin.healthCheck", params: params)
    }

    public struct StartSessionResponse: Codable, Equatable, Sendable {
        public let providerSessionID: String
        public let pluginID: String
        public let transportType: String

        enum CodingKeys: String, CodingKey {
            case providerSessionID = "provider_session_id"
            case pluginID = "plugin_id"
            case transportType = "transport_type"
        }
    }

    public func startSession(
        pluginID: String,
        todoID: String,
        stepID: String,
        cwd: String,
        mode: TandockStepExecutionMode,
        model: String?,
        prompt: String
    ) throws -> StartSessionResponse {
        try ensureStarted()
        var obj: [String: JSONValue] = [
            "plugin_id": .string(pluginID),
            "todo_id": .string(todoID),
            "step_id": .string(stepID),
            "cwd": .string(cwd),
            "mode": .string(mode.rawValue),
            "prompt": .string(prompt)
        ]
        if let model, !model.isEmpty {
            obj["model"] = .string(model)
        }
        return try call(method: "session.start", params: .object(obj))
    }

    public func resumeSession(
        pluginID: String,
        todoID: String,
        stepID: String,
        providerSessionID: String,
        cwd: String,
        mode: TandockStepExecutionMode,
        model: String?,
        prompt: String
    ) throws -> StartSessionResponse {
        try ensureStarted()
        var obj: [String: JSONValue] = [
            "plugin_id": .string(pluginID),
            "todo_id": .string(todoID),
            "step_id": .string(stepID),
            "provider_session_id": .string(providerSessionID),
            "cwd": .string(cwd),
            "mode": .string(mode.rawValue),
            "prompt": .string(prompt)
        ]
        if let model, !model.isEmpty {
            obj["model"] = .string(model)
        }
        return try call(method: "session.resume", params: .object(obj))
    }

    public func sendTurn(providerSessionID: String, prompt: String) throws {
        try ensureStarted()
        let _: JSONValue = try call(
            method: "turn.send",
            params: .object([
                "provider_session_id": .string(providerSessionID),
                "prompt": .string(prompt)
            ])
        )
    }

    public func interruptTurn(providerSessionID: String) throws {
        try ensureStarted()
        let _: JSONValue = try call(
            method: "turn.interrupt",
            params: .object([
                "provider_session_id": .string(providerSessionID)
            ])
        )
    }

    public func replyApproval(
        providerSessionID: String?,
        approvalID: String,
        decision: TandockApprovalDecision
    ) throws -> ApprovalRespondResult {
        try ensureStarted()
        var obj: [String: JSONValue] = [
            "approval_id": .string(approvalID),
            "decision": .string(decision.rawValue)
        ]
        if let providerSessionID, !providerSessionID.isEmpty {
            obj["provider_session_id"] = .string(providerSessionID)
        }
        return try call(method: "approval.reply", params: .object(obj))
    }

    // MARK: - Lifecycle

    public func ensureStarted() throws {
        stateLock.lock()
        if let proc = process, proc.isRunning, isInitialized {
            stateLock.unlock()
            return
        }
        isShuttingDown = false
        stateLock.unlock()

        try startProcessAndInit()
    }

    public func shutdown() {
        stateLock.lock()
        guard let proc = process else {
            stateLock.unlock()
            return
        }
        isShuttingDown = true
        isInitialized = false
        let inPipe = stdinPipe
        stateLock.unlock()

        // Best-effort graceful runtime.shutdown RPC
        if proc.isRunning {
            _ = try? callRaw(method: "runtime.shutdown", params: nil, timeoutSeconds: 1.5)
        }

        try? inPipe?.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(2.0)
        while proc.isRunning && Date() < deadline {
            usleep(20_000)
        }
        if proc.isRunning {
            proc.terminate()
            let termDeadline = Date().addingTimeInterval(1.0)
            while proc.isRunning && Date() < termDeadline {
                usleep(20_000)
            }
        }
        if proc.isRunning {
            _ = Darwin.kill(proc.processIdentifier, SIGKILL)
            let killDeadline = Date().addingTimeInterval(0.5)
            while proc.isRunning && Date() < killDeadline {
                usleep(10_000)
            }
        }

        stateLock.lock()
        let waiters = pendingWaiters
        pendingWaiters.removeAll()
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        stderrPipe = nil
        stateLock.unlock()

        for (_, waiter) in waiters {
            waiter.failure = BunPluginRuntimeError.processNotRunning
            waiter.semaphore.signal()
        }
    }

    // MARK: - Internal Process & JSON-RPC Plumbing

    private func resolvedUserPluginsDirectory() -> URL {
        (config.userPluginsDirectory ?? paths.pluginsDirectory).standardizedFileURL
    }

    private func startProcessAndInit() throws {
        guard let bunPath = TandockPluginRuntimeConfig.resolveBunExecutable(override: config.bunExecutablePath) else {
            throw BunPluginRuntimeError.bunNotFound
        }
        guard let entryURL = TandockPluginRuntimeConfig.resolveRuntimeEntry(override: config.runtimeEntryPath) else {
            throw BunPluginRuntimeError.runtimeEntryNotFound
        }

        let builtinDir = (config.builtinPluginsDirectory ?? entryURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("builtin-plugins", isDirectory: true)).standardizedFileURL
        let userDir = resolvedUserPluginsDirectory()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bunPath)
        proc.arguments = [
            "run",
            entryURL.path,
            "--builtin-plugins", builtinDir.path,
            "--user-plugins", userDir.path
        ]

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        stateLock.lock()
        if let existing = process, existing.isRunning, isInitialized {
            stateLock.unlock()
            return
        }
        do {
            try proc.run()
        } catch {
            stateLock.unlock()
            throw BunPluginRuntimeError.launchFailed(error.localizedDescription)
        }
        process = proc
        stdinPipe = inPipe
        stdoutPipe = outPipe
        stderrPipe = errPipe
        isInitialized = false
        stateLock.unlock()

        let outFD = outPipe.fileHandleForReading.fileDescriptor
        let errFD = errPipe.fileHandleForReading.fileDescriptor

        readQueue.async { [weak self] in
            self?.runStdoutReader(fd: outFD)
        }
        stderrQueue.async {
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(errFD, &buf, buf.count)
                if n <= 0 { break }
            }
        }

        // Send runtime.init handshake
        let initParams: JSONValue = .object([
            "builtin_plugins_dir": .string(builtinDir.path),
            "user_plugins_dir": .string(userDir.path)
        ])
        let _: JSONValue = try call(method: "runtime.init", params: initParams)

        stateLock.lock()
        isInitialized = true
        stateLock.unlock()
    }

    private func call<Result: Decodable>(
        method: String,
        params: JSONValue?,
        timeoutSeconds: Double? = nil
    ) throws -> Result {
        let response = try callRaw(
            method: method,
            params: params,
            timeoutSeconds: timeoutSeconds ?? config.requestTimeoutSeconds
        )
        if let err = response.error {
            throw BunPluginRuntimeError.remoteError(code: err.code, message: err.message)
        }
        guard let result = response.result else {
            throw BunPluginRuntimeError.invalidResponse("missing result for \(method)")
        }
        do {
            return try result.decode(as: Result.self)
        } catch {
            throw BunPluginRuntimeError.invalidResponse("failed to decode \(Result.self): \(error.localizedDescription)")
        }
    }

    private func callRaw(
        method: String,
        params: JSONValue?,
        timeoutSeconds: Double
    ) throws -> JSONRPCResponse {
        stateLock.lock()
        guard let proc = process, proc.isRunning, let inPipe = stdinPipe else {
            stateLock.unlock()
            throw BunPluginRuntimeError.processNotRunning
        }
        let reqID = nextRequestID
        nextRequestID += 1
        let waiter = PendingRPCWaiter()
        pendingWaiters[reqID] = waiter
        stateLock.unlock()

        let request = JSONRPCRequest(id: .int(reqID), method: method, params: params)
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)

        writeLock.lock()
        do {
            try inPipe.fileHandleForWriting.write(contentsOf: payload)
        } catch {
            writeLock.unlock()
            stateLock.lock()
            pendingWaiters.removeValue(forKey: reqID)
            stateLock.unlock()
            throw BunPluginRuntimeError.processNotRunning
        }
        writeLock.unlock()

        let waitResult = waiter.semaphore.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            stateLock.lock()
            pendingWaiters.removeValue(forKey: reqID)
            stateLock.unlock()
            throw BunPluginRuntimeError.requestTimedOut(method)
        }
        if let failure = waiter.failure {
            throw failure
        }
        guard let response = waiter.response else {
            throw BunPluginRuntimeError.invalidResponse("empty response for \(method)")
        }
        return response
    }

    private func runStdoutReader(fd: Int32) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)

        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                pending.append(contentsOf: chunk[0..<n])
                while let newlineIndex = pending.firstIndex(of: 0x0A) {
                    let lineData = pending.subdata(in: 0..<newlineIndex)
                    pending.removeSubrange(0...newlineIndex)
                    if !lineData.isEmpty {
                        handleIncomingLine(lineData)
                    }
                }
            } else if n == 0 {
                if !pending.isEmpty {
                    handleIncomingLine(pending)
                }
                break
            } else {
                if errno == EINTR { continue }
                break
            }
        }

        // Fail any remaining waiters if stdout closes unexpectedly
        stateLock.lock()
        let waiters = pendingWaiters
        pendingWaiters.removeAll()
        isInitialized = false
        stateLock.unlock()

        for (_, waiter) in waiters {
            waiter.failure = BunPluginRuntimeError.processNotRunning
            waiter.semaphore.signal()
        }
    }

    private func handleIncomingLine(_ lineData: Data) {
        guard let obj = try? JSONDecoder().decode(JSONValue.self, from: lineData),
              case let .object(dict) = obj else {
            return
        }

        // Notification from runtime (has method, no id)
        if case let .string(method) = dict["method"], dict["id"] == nil {
            let params = dict["params"]
            eventQueue.async { [weak self] in
                self?.handleNotification(method: method, params: params)
            }
            return
        }

        // JSON-RPC Response
        guard let response = try? JSONDecoder().decode(JSONRPCResponse.self, from: lineData) else {
            return
        }
        guard case let .int(reqID) = response.id else { return }

        stateLock.lock()
        let waiter = pendingWaiters.removeValue(forKey: reqID)
        stateLock.unlock()

        if let waiter {
            waiter.response = response
            waiter.semaphore.signal()
        }
    }

    private func handleNotification(method: String, params: JSONValue?) {
        guard case let .object(dict) = params else { return }

        if method == "event.emit" {
            guard case let .string(todoID) = dict["todo_id"],
                  case let .string(stepID) = dict["step_id"],
                  let eventValue = dict["event"],
                  case let .object(eventDict) = eventValue,
                  case let .string(eventType) = eventDict["type"] else {
                return
            }

            guard let payloadData = try? JSONEncoder().encode(eventValue) else { return }
            let payloadJSON = String(decoding: payloadData, as: UTF8.self)
            _ = try? repository.appendEvent(
                todoID: todoID,
                stepID: stepID,
                eventType: eventType,
                payloadJSON: payloadJSON
            )

            if eventType == "approval.request" {
                _ = try? repository.updateStep(id: stepID, status: .waitingApproval)
                _ = try? repository.updateTask(id: todoID, attentionState: .approvalNeeded)
            }
            return
        }

        if method == "turn.completed" {
            guard case let .string(todoID) = dict["todo_id"],
                  case let .string(stepID) = dict["step_id"] else {
                return
            }
            let exitStatus: String
            if case let .string(raw) = dict["exit_status"] {
                exitStatus = raw
            } else {
                exitStatus = "passed"
            }
            let summary: String
            if case let .string(raw) = dict["summary"] {
                summary = raw
            } else {
                summary = ""
            }

            stateLock.lock()
            let customHandler = turnCompletedHandler
            stateLock.unlock()

            if let customHandler {
                customHandler(todoID, stepID, exitStatus, summary)
                return
            }

            let now = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
            let currentStep = try? repository.step(id: stepID)

            let nextStepStatus: TandockStepStatus
            let nextAttention: TandockAttentionState
            switch exitStatus {
            case "passed":
                if currentStep?.gateAfter == true {
                    nextStepStatus = .waitingGate
                    nextAttention = .gateWaiting
                } else {
                    nextStepStatus = .passed
                    nextAttention = .none
                }
            case "interrupted":
                nextStepStatus = .changesRequested
                nextAttention = .none
            default:
                nextStepStatus = .failed
                nextAttention = .failed
            }

            _ = try? repository.updateStep(
                id: stepID,
                status: nextStepStatus,
                finishedAtMilliseconds: .some(now)
            )
            _ = try? repository.updateTask(id: todoID, attentionState: nextAttention)

            let stagePayload: JSONValue = .object([
                "type": .string("stage.status"),
                "status": .string(nextStepStatus.rawValue),
                "message": .string(summary.isEmpty ? "step \(nextStepStatus.rawValue)" : summary)
            ])
            if let data = try? JSONEncoder().encode(stagePayload) {
                let json = String(decoding: data, as: UTF8.self)
                _ = try? repository.appendEvent(
                    todoID: todoID,
                    stepID: stepID,
                    eventType: "stage.status",
                    payloadJSON: json
                )
            }
        }
    }
}
