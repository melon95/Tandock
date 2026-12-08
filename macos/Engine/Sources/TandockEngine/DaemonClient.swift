import Darwin
import Foundation

public final class TandockDaemonClient: @unchecked Sendable {
    public let socketURL: URL
    public let timeoutSeconds: Int

    private let idLock = NSLock()
    private var nextID: Int64 = 1

    public init(socketURL: URL, timeoutSeconds: Int = 10) {
        self.socketURL = socketURL.standardizedFileURL
        self.timeoutSeconds = max(1, timeoutSeconds)
    }

    public convenience init(paths: TandockDaemonPaths, timeoutSeconds: Int = 10) {
        self.init(socketURL: paths.socketURL, timeoutSeconds: timeoutSeconds)
    }

    // MARK: - Typed RPC Methods

    public func ping() throws -> DaemonPingResult {
        try call(method: "daemon.ping", params: Optional<JSONValue>.none)
    }

    public func status() throws -> DaemonStatusResult {
        try call(method: "daemon.status", params: Optional<JSONValue>.none)
    }

    public func listProjects() throws -> [TandockDaemonProjectSummary] {
        let result: ProjectListResult = try call(method: "project.list", params: Optional<JSONValue>.none)
        return result.projects
    }

    public func listTasks(
        projectID: String? = nil,
        status: TandockTodoStatus? = nil
    ) throws -> [TandockTask] {
        let result: TaskListResult = try call(
            method: "task.list",
            params: TaskListParams(projectID: projectID, status: status)
        )
        return result.tasks
    }

    public func createTask(_ params: TaskCreateParams) throws -> TandockTaskDetail {
        try call(method: "task.create", params: params)
    }

    public func getTask(todoID: String) throws -> TandockTaskDetail {
        try call(method: "task.get", params: TaskGetParams(todoID: todoID))
    }

    public func appendStep(_ params: StepAppendParams) throws -> StepAppendResult {
        try call(method: "step.append", params: params)
    }

    public func replayEvents(
        todoID: String,
        stepID: String? = nil,
        afterSeq: Int64 = 0,
        limit: Int = 500
    ) throws -> EventsReplayResult {
        try call(
            method: "events.replay",
            params: EventsReplayParams(todoID: todoID, stepID: stepID, afterSeq: afterSeq, limit: limit)
        )
    }

    public func listPlugins() throws -> PluginListResult {
        try call(method: "plugin.list", params: Optional<JSONValue>.none)
    }

    public func reloadPlugins() throws -> PluginListResult {
        try call(method: "plugin.reload", params: Optional<JSONValue>.none)
    }

    public func healthCheckPlugins(pluginID: String? = nil) throws -> PluginHealthCheckResult {
        try call(method: "plugin.healthCheck", params: PluginHealthCheckParams(pluginID: pluginID))
    }

    public func startTask(_ params: TaskStartParams) throws -> TaskStartResult {
        try call(method: "task.start", params: params)
    }

    public func sendStepMessage(_ params: StepSendMessageParams) throws -> StepSendMessageResult {
        try call(method: "step.sendMessage", params: params)
    }

    public func interruptStep(_ params: StepInterruptParams) throws -> StepInterruptResult {
        try call(method: "step.interrupt", params: params)
    }

    public func respondApproval(_ params: ApprovalRespondParams) throws -> ApprovalRespondResult {
        try call(method: "approval.respond", params: params)
    }

    public func listWorkflows(
        projectID: String? = nil,
        repoPath: String? = nil
    ) throws -> WorkflowListResult {
        try call(
            method: "workflow.list",
            params: WorkflowListParams(projectID: projectID, repoPath: repoPath)
        )
    }

    public func saveWorkflow(
        _ workflow: TandockWorkflowDefinition,
        projectID: String? = nil
    ) throws -> WorkflowSaveResult {
        try call(
            method: "workflow.save",
            params: WorkflowSaveParams(workflow: workflow, projectID: projectID)
        )
    }

    public func deleteWorkflow(
        id: String,
        projectID: String? = nil
    ) throws -> WorkflowDeleteResult {
        try call(
            method: "workflow.delete",
            params: WorkflowDeleteParams(id: id, projectID: projectID)
        )
    }

    public func approveStepGate(_ params: StepApproveGateParams) throws -> StepApproveGateResult {
        try call(method: "step.approveGate", params: params)
    }

    public func rerunStep(_ params: StepRerunParams) throws -> StepRerunResult {
        try call(method: "step.rerun", params: params)
    }

    public func completeTask(_ params: TaskCompleteParams) throws -> TaskCompleteResult {
        try call(method: "task.complete", params: params)
    }

    // MARK: - Generic JSON-RPC 2.0 Transport

    public func call<Params: Encodable, Result: Decodable>(
        method: String,
        params: Params?
    ) throws -> Result {
        let encodedParams: JSONValue? = try params.map { try .fromEncodable($0) }
        let response = try callRaw(method: method, params: encodedParams)
        if let error = response.error {
            throw error
        }
        guard let result = response.result else {
            throw TandockDaemonTransportError.invalidResponse("missing result for method \(method)")
        }
        do {
            return try result.decode(as: Result.self)
        } catch {
            throw TandockDaemonTransportError.invalidResponse("failed to decode \(Result.self): \(error.localizedDescription)")
        }
    }

    public func callRaw(method: String, params: JSONValue? = nil) throws -> JSONRPCResponse {
        let requestID = JSONRPCID.int(allocateRequestID())
        let request = JSONRPCRequest(id: requestID, method: method, params: params)
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        let lineData = try sendAndReceiveLine(payload)
        do {
            return try JSONDecoder().decode(JSONRPCResponse.self, from: lineData)
        } catch {
            throw TandockDaemonTransportError.invalidResponse(error.localizedDescription)
        }
    }

    public func sendRawLine(_ rawJSONLine: String) throws -> JSONRPCResponse {
        var payload = Data(rawJSONLine.utf8)
        if payload.last != 0x0A { payload.append(0x0A) }
        let lineData = try sendAndReceiveLine(payload)
        do {
            return try JSONDecoder().decode(JSONRPCResponse.self, from: lineData)
        } catch {
            throw TandockDaemonTransportError.invalidResponse(error.localizedDescription)
        }
    }

    private func sendAndReceiveLine(_ payload: Data) throws -> Data {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw TandockDaemonTransportError.socketCreationFailed(errno)
        }
        defer { _ = Darwin.close(fd) }

        UnixDomainSocketSupport.disableSigPipe(fd: fd)
        UnixDomainSocketSupport.setTimeout(fd: fd, seconds: timeoutSeconds)

        var address = try UnixDomainSocketSupport.makeAddress(path: socketURL.path)
        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw TandockDaemonTransportError.connectFailed(socketURL.path, errno)
        }

        try UnixDomainSocketSupport.writeAll(fd: fd, data: payload)

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while true {
            let bytesRead = Darwin.read(fd, &chunk, chunk.count)
            if bytesRead > 0 {
                buffer.append(contentsOf: chunk[0..<bytesRead])
                if let newlineIndex = buffer.firstIndex(of: 0x0A) {
                    return buffer.subdata(in: 0..<newlineIndex)
                }
            } else if bytesRead == 0 {
                if !buffer.isEmpty { return buffer }
                throw TandockDaemonTransportError.connectionClosed
            } else {
                let err = errno
                if err == EINTR { continue }
                throw TandockDaemonTransportError.ioFailed(err)
            }
        }
    }

    private func allocateRequestID() -> Int64 {
        idLock.lock()
        defer { idLock.unlock() }
        let id = nextID
        nextID += 1
        return id
    }
}
