import Foundation
import SwiftUI
import TandockCore

// MARK: - Workbench Navigation & Grouping Types

public enum TandockWorkbenchMode: String, CaseIterable, Identifiable, Sendable {
    case tasks
    case terminal

    public var id: String { rawValue }
}

public enum TaskWorkbenchFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case attention
    case inProgress

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "全部待办"
        case .attention: "待处理"
        case .inProgress: "进行中"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: "checklist"
        case .attention: "exclamationmark.circle"
        case .inProgress: "bolt.circle"
        }
    }
}

public enum TaskLifecycleGroup: String, CaseIterable, Identifiable, Sendable {
    case attention
    case inProgress
    case todo
    case done

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .attention: "待处理"
        case .inProgress: "进行中"
        case .todo: "待开始"
        case .done: "已完成"
        }
    }

    public var symbolName: String {
        switch self {
        case .attention: "exclamationmark.triangle.fill"
        case .inProgress: "play.circle.fill"
        case .todo: "circle"
        case .done: "checkmark.circle.fill"
        }
    }
}

public enum TaskWorkbenchTab: Equatable, Hashable, Sendable {
    case board
    case task(String)

    public var taskID: String? {
        if case let .task(id) = self { return id }
        return nil
    }
}

public enum TaskBoardColumn: String, CaseIterable, Identifiable, Sendable {
    case todo
    case doing
    case done

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .todo: "待开始"
        case .doing: "正在进行"
        case .done: "已完成"
        }
    }

    public var subtitle: String? {
        switch self {
        case .doing: "需处理置顶"
        case .todo, .done: nil
        }
    }
}

public enum TaskExecutionTarget: Hashable, Sendable {
    case singlePlugin(String)
    case workflow(String)
}

public enum ArtifactSaveState: Equatable, Sendable {
    case idle
    case saving
    case saved
}

public enum TaskDetailDrawerTab: String, CaseIterable, Identifiable, Sendable {
    case artifacts
    case diff
    case proof

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .artifacts: "产物"
        case .diff: "Diff 变更"
        case .proof: "Proof 铁证"
        }
    }
}

public enum TaskDaemonConnectionState: Equatable, Sendable {
    case disconnected(String?)
    case connecting
    case connected(DaemonPingResult)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var statusLabel: String {
        switch self {
        case .connected: "tandockd 已连接"
        case .connecting: "正在连接 tandockd…"
        case .disconnected: "tandockd 未连接"
        }
    }
}

// MARK: - Reduced Event Stream Models

public struct TaskToolResultPayload: Equatable, Sendable {
    public let ok: Bool
    public let summary: String
    public let diff: String?
    public let output: String?

    public init(ok: Bool, summary: String, diff: String? = nil, output: String? = nil) {
        self.ok = ok
        self.summary = summary
        self.diff = diff
        self.output = output
    }
}

public struct TaskProofRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let seq: Int64
    public let stepID: String
    public let kind: String
    public let command: String
    public let exitCode: Int
    public let durationMilliseconds: Int64
    public let excerpt: String
    public let createdAtMilliseconds: Int64

    public var passed: Bool { exitCode == 0 }

    public init(
        id: String,
        seq: Int64,
        stepID: String,
        kind: String,
        command: String,
        exitCode: Int,
        durationMilliseconds: Int64,
        excerpt: String,
        createdAtMilliseconds: Int64
    ) {
        self.id = id
        self.seq = seq
        self.stepID = stepID
        self.kind = kind
        self.command = command
        self.exitCode = exitCode
        self.durationMilliseconds = durationMilliseconds
        self.excerpt = excerpt
        self.createdAtMilliseconds = createdAtMilliseconds
    }
}

public struct TaskUsageSummary: Equatable, Sendable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let costUSD: Double?

    public init(inputTokens: Int, outputTokens: Int, costUSD: Double? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
    }
}

public enum TaskEventStreamBlock: Identifiable, Equatable, Sendable {
    case text(id: String, seq: Int64, content: String, createdAtMilliseconds: Int64)
    case thinking(id: String, seq: Int64, content: String, createdAtMilliseconds: Int64)
    case toolCall(
        id: String,
        seq: Int64,
        callID: String,
        name: String,
        summary: String,
        inputJSON: String?,
        result: TaskToolResultPayload?,
        createdAtMilliseconds: Int64
    )
    case approval(
        id: String,
        seq: Int64,
        approvalID: String,
        title: String,
        command: String?,
        risk: String?,
        resolution: TandockApprovalDecision?,
        createdAtMilliseconds: Int64
    )
    case proof(id: String, seq: Int64, proof: TaskProofRecord)
    case stageStatus(id: String, seq: Int64, status: String, message: String, createdAtMilliseconds: Int64)
    case usage(id: String, seq: Int64, summary: TaskUsageSummary, createdAtMilliseconds: Int64)
    case ptyOutput(id: String, seq: Int64, text: String, createdAtMilliseconds: Int64)

    public var id: String {
        switch self {
        case let .text(id, _, _, _): id
        case let .thinking(id, _, _, _): id
        case let .toolCall(id, _, _, _, _, _, _, _): id
        case let .approval(id, _, _, _, _, _, _, _): id
        case let .proof(id, _, _): id
        case let .stageStatus(id, _, _, _, _): id
        case let .usage(id, _, _, _): id
        case let .ptyOutput(id, _, _, _): id
        }
    }
}

public struct TaskEventStreamReduction: Equatable, Sendable {
    public let blocks: [TaskEventStreamBlock]
    public let proofs: [TaskProofRecord]
    public let latestUsage: TaskUsageSummary?

    public init(
        blocks: [TaskEventStreamBlock],
        proofs: [TaskProofRecord],
        latestUsage: TaskUsageSummary?
    ) {
        self.blocks = blocks
        self.proofs = proofs
        self.latestUsage = latestUsage
    }
}

// MARK: - Pure Event Stream Reducer

public enum TaskEventStreamReducer {
    public static func reduce(
        events: [TandockStepEvent],
        resolvedApprovals: [String: TandockApprovalDecision] = [:]
    ) -> TaskEventStreamReduction {
        var blocks: [TaskEventStreamBlock] = []
        var proofs: [TaskProofRecord] = []
        var latestUsage: TaskUsageSummary?
        var toolBlockIndexByCallID: [String: Int] = [:]
        var approvalIndexByID: [String: Int] = [:]
        var inferredResolutions = resolvedApprovals

        let ordered = events.sorted { $0.seq < $1.seq }

        for event in ordered {
            let dict = parseObject(event.payloadJSON)

            switch event.eventType {
            case "text.delta":
                let delta = stringValue(dict["delta"]) ?? stringValue(dict["text"]) ?? ""
                guard !delta.isEmpty else { continue }
                if case let .text(id, seq, existing, created) = blocks.last {
                    blocks[blocks.count - 1] = .text(
                        id: id,
                        seq: seq,
                        content: existing + delta,
                        createdAtMilliseconds: created
                    )
                } else {
                    blocks.append(.text(
                        id: "text-\(event.seq)",
                        seq: event.seq,
                        content: delta,
                        createdAtMilliseconds: event.createdAtMilliseconds
                    ))
                }

            case "thinking.delta":
                let delta = stringValue(dict["delta"]) ?? stringValue(dict["text"]) ?? ""
                guard !delta.isEmpty else { continue }
                if case let .thinking(id, seq, existing, created) = blocks.last {
                    blocks[blocks.count - 1] = .thinking(
                        id: id,
                        seq: seq,
                        content: existing + delta,
                        createdAtMilliseconds: created
                    )
                } else {
                    blocks.append(.thinking(
                        id: "thinking-\(event.seq)",
                        seq: event.seq,
                        content: delta,
                        createdAtMilliseconds: event.createdAtMilliseconds
                    ))
                }

            case "tool.call":
                let callID = stringValue(dict["call_id"]) ?? "call-\(event.seq)"
                let name = stringValue(dict["name"]) ?? "tool"
                let summary = stringValue(dict["summary"]) ?? name
                let inputJSON = prettyJSON(dict["input"])
                toolBlockIndexByCallID[callID] = blocks.count
                blocks.append(.toolCall(
                    id: "tool-\(callID)-\(event.seq)",
                    seq: event.seq,
                    callID: callID,
                    name: name,
                    summary: summary,
                    inputJSON: inputJSON,
                    result: nil,
                    createdAtMilliseconds: event.createdAtMilliseconds
                ))

            case "tool.result":
                let callID = stringValue(dict["call_id"]) ?? "call-\(event.seq)"
                let ok = boolValue(dict["ok"]) ?? true
                let summary = stringValue(dict["summary"]) ?? (ok ? "完成" : "失败")
                let diff = stringValue(dict["diff"])
                let output = stringValue(dict["output"]) ?? stringValue(dict["error"])
                let payload = TaskToolResultPayload(ok: ok, summary: summary, diff: diff, output: output)

                if let index = toolBlockIndexByCallID[callID],
                   case let .toolCall(id, seq, existingCallID, name, callSummary, inputJSON, _, created) = blocks[index] {
                    blocks[index] = .toolCall(
                        id: id,
                        seq: seq,
                        callID: existingCallID,
                        name: name,
                        summary: callSummary,
                        inputJSON: inputJSON,
                        result: payload,
                        createdAtMilliseconds: created
                    )
                } else {
                    blocks.append(.toolCall(
                        id: "tool-result-\(event.seq)",
                        seq: event.seq,
                        callID: callID,
                        name: stringValue(dict["name"]) ?? "tool",
                        summary: summary,
                        inputJSON: nil,
                        result: payload,
                        createdAtMilliseconds: event.createdAtMilliseconds
                    ))
                }

            case "approval.request":
                let approvalID = stringValue(dict["approval_id"]) ?? "approval-\(event.seq)"
                let title = stringValue(dict["title"]) ?? "请求执行权限"
                let command = stringValue(dict["command"])
                let risk = stringValue(dict["risk"])
                let resolution = inferredResolutions[approvalID]
                approvalIndexByID[approvalID] = blocks.count
                blocks.append(.approval(
                    id: "approval-\(approvalID)-\(event.seq)",
                    seq: event.seq,
                    approvalID: approvalID,
                    title: title,
                    command: command,
                    risk: risk,
                    resolution: resolution,
                    createdAtMilliseconds: event.createdAtMilliseconds
                ))

            case "proof.recorded":
                let kind = stringValue(dict["kind"]) ?? "command"
                let command = stringValue(dict["command"]) ?? ""
                let exitCode = intValue(dict["exit_code"]) ?? 0
                let durationMs = int64Value(dict["duration_ms"]) ?? 0
                let excerpt = stringValue(dict["excerpt"]) ?? ""
                let record = TaskProofRecord(
                    id: "proof-\(event.seq)",
                    seq: event.seq,
                    stepID: event.stepID,
                    kind: kind,
                    command: command,
                    exitCode: exitCode,
                    durationMilliseconds: durationMs,
                    excerpt: excerpt,
                    createdAtMilliseconds: event.createdAtMilliseconds
                )
                proofs.append(record)
                blocks.append(.proof(id: record.id, seq: event.seq, proof: record))

            case "stage.status":
                let status = stringValue(dict["status"]) ?? "running"
                let message = stringValue(dict["message"]) ?? status
                // If daemon recorded an approval response in stage.status, mark the approval resolved.
                if message.hasPrefix("approval "), let parsed = parseApprovalResolution(from: message) {
                    inferredResolutions[parsed.approvalID] = parsed.decision
                    if let idx = approvalIndexByID[parsed.approvalID],
                       case let .approval(id, seq, aid, title, command, risk, _, created) = blocks[idx] {
                        blocks[idx] = .approval(
                            id: id,
                            seq: seq,
                            approvalID: aid,
                            title: title,
                            command: command,
                            risk: risk,
                            resolution: parsed.decision,
                            createdAtMilliseconds: created
                        )
                    }
                }
                blocks.append(.stageStatus(
                    id: "stage-\(event.seq)",
                    seq: event.seq,
                    status: status,
                    message: message,
                    createdAtMilliseconds: event.createdAtMilliseconds
                ))

            case "usage.updated":
                let inputTokens = intValue(dict["input_tokens"]) ?? 0
                let outputTokens = intValue(dict["output_tokens"]) ?? 0
                let costUSD = doubleValue(dict["cost_usd"])
                let summary = TaskUsageSummary(inputTokens: inputTokens, outputTokens: outputTokens, costUSD: costUSD)
                latestUsage = summary
                blocks.append(.usage(
                    id: "usage-\(event.seq)",
                    seq: event.seq,
                    summary: summary,
                    createdAtMilliseconds: event.createdAtMilliseconds
                ))

            case "pty.output":
                let decoded: String
                if let b64 = stringValue(dict["data_base64"]),
                   let data = Data(base64Encoded: b64) {
                    decoded = String(decoding: data, as: UTF8.self)
                } else {
                    decoded = stringValue(dict["text"]) ?? ""
                }
                guard !decoded.isEmpty else { continue }
                if case let .ptyOutput(id, seq, existing, created) = blocks.last {
                    blocks[blocks.count - 1] = .ptyOutput(
                        id: id,
                        seq: seq,
                        text: existing + decoded,
                        createdAtMilliseconds: created
                    )
                } else {
                    blocks.append(.ptyOutput(
                        id: "pty-\(event.seq)",
                        seq: event.seq,
                        text: decoded,
                        createdAtMilliseconds: event.createdAtMilliseconds
                    ))
                }

            default:
                continue
            }
        }

        return TaskEventStreamReduction(blocks: blocks, proofs: proofs, latestUsage: latestUsage)
    }

    private static func parseObject(_ json: String) -> [String: JSONValue] {
        guard let data = json.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              case let .object(dict) = value else {
            return [:]
        }
        return dict
    }

    private static func stringValue(_ value: JSONValue?) -> String? {
        guard case let .string(str) = value else { return nil }
        return str
    }

    private static func boolValue(_ value: JSONValue?) -> Bool? {
        guard case let .bool(flag) = value else { return nil }
        return flag
    }

    private static func intValue(_ value: JSONValue?) -> Int? {
        guard case let .number(val) = value else { return nil }
        return Int(val)
    }

    private static func int64Value(_ value: JSONValue?) -> Int64? {
        guard case let .number(val) = value else { return nil }
        return Int64(val)
    }

    private static func doubleValue(_ value: JSONValue?) -> Double? {
        guard case let .number(val) = value else { return nil }
        return val
    }

    private static func prettyJSON(_ value: JSONValue?) -> String? {
        guard let value, value != .null else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func parseApprovalResolution(from message: String) -> (approvalID: String, decision: TandockApprovalDecision)? {
        // Matches: "approval <id> responded: <decision>"
        guard message.hasPrefix("approval "),
              let range = message.range(of: " responded: ") else { return nil }
        let idStart = message.index(message.startIndex, offsetBy: "approval ".count)
        let approvalID = String(message[idStart..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let decisionRaw = String(message[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !approvalID.isEmpty, let decision = TandockApprovalDecision(rawValue: decisionRaw) else {
            return nil
        }
        return (approvalID, decision)
    }
}

// MARK: - TaskWorkbenchModel

@MainActor
public final class TaskWorkbenchModel: ObservableObject {
    public let socketURL: URL
    public let dataRoot: URL
    public let autoLaunchDaemon: Bool

    @Published public private(set) var connectionState: TaskDaemonConnectionState = .disconnected(nil)
    @Published public private(set) var projects: [TandockDaemonProjectSummary] = []
    @Published public private(set) var tasks: [TandockTask] = []
    @Published public private(set) var taskDetailsByID: [String: TandockTaskDetail] = [:]
    @Published public private(set) var plugins: [TandockPluginSummary] = []
    @Published public private(set) var pluginWarnings: [TandockPluginScanWarning] = []
    @Published public private(set) var pluginHealthChecks: [TandockPluginHealthCheckItem] = []
    @Published public private(set) var workflows: [TandockWorkflowDefinition] = TandockWorkflowLoader.builtinWorkflows()

    @Published public private(set) var isLoading = false
    @Published public private(set) var isSubmitting = false
    @Published public private(set) var isCheckingPluginHealth = false
    @Published public var errorMessage: String?

    @Published public var globalFilter: TaskWorkbenchFilter = .all
    @Published public var selectedProjectID: String?
    @Published public private(set) var openTabTaskIDs: [String] = []
    @Published public private(set) var activeTab: TaskWorkbenchTab = .board
    @Published public var selectedTaskID: String?
    @Published public var selectedStepID: String?
    @Published public private(set) var selectedStepIDByTaskID: [String: String] = [:]
    @Published public var ptyModeByTaskID: [String: Bool] = [:]
    @Published public var editedArtifactDrafts: [String: String] = [:]
    @Published public private(set) var artifactSaveStateByID: [String: ArtifactSaveState] = [:]

    // Quick Capture persisted defaults
    @Published public var quickCaptureExecutionTarget: TaskExecutionTarget = .singlePlugin("antigravity")
    @Published public var quickCaptureUseWorktree: Bool = false
    @Published public private(set) var quickCaptureFocusRequestID: Int = 0

    // Task detail right inspector visibility & per-step custom actions isolation
    @Published public var detailInspectorVisible: Bool = true
    @Published public private(set) var customActionOptionsByStepID: [String: [String: String]] = [:]

    @Published public private(set) var eventBlocks: [TaskEventStreamBlock] = []
    @Published public private(set) var eventStreamRevision: Int = 0
    @Published public private(set) var taskProofs: [TaskProofRecord] = []
    @Published public private(set) var latestUsage: TaskUsageSummary?

    @Published public private(set) var gitStatus: TandockGitStatus?
    @Published public private(set) var gitDiffByPath: [String: String] = [:]
    @Published public private(set) var gitLineStats: [String: TandockGitLineStat] = [:]
    @Published public private(set) var gitDiffError: String?
    @Published public private(set) var isLoadingDiff = false

    private let client: TandockDaemonClient
    private let gitService = TandockGitService()
    private let daemonBinaryResolver: @Sendable () -> URL?
    private let pollIntervalNanoseconds: UInt64
    private let artifactSaveDebounceNanoseconds: UInt64

    private var rawEventsByTaskID: [String: [TandockStepEvent]] = [:]
    private var lastSeqByTaskID: [String: Int64] = [:]
    private var resolvedApprovals: [String: TandockApprovalDecision] = [:]
    private var pollingTask: Task<Void, Never>?
    private var artifactSaveTasks: [String: Task<Void, Never>] = [:]
    private var pendingArtifactPathsByID: [String: String] = [:]
    private var hasAttemptedAutoLaunch = false

    public init(
        dataRoot: URL = TandockDataRootResolver.resolve(),
        socketPath: String? = nil,
        autoLaunchDaemon: Bool = true,
        timeoutSeconds: Int = 10,
        pollIntervalMilliseconds: UInt64 = 650,
        artifactSaveDebounceMilliseconds: UInt64 = 400,
        daemonBinaryResolver: (@Sendable () -> URL?)? = nil
    ) {
        self.dataRoot = dataRoot.standardizedFileURL
        let resolvedSocket: URL
        if let socketPath, !socketPath.isEmpty {
            resolvedSocket = URL(fileURLWithPath: socketPath).standardizedFileURL
        } else {
            resolvedSocket = TandockDaemonPaths(dataRoot: dataRoot).socketURL
        }
        self.socketURL = resolvedSocket
        self.autoLaunchDaemon = autoLaunchDaemon
        self.client = TandockDaemonClient(socketURL: resolvedSocket, timeoutSeconds: timeoutSeconds)
        self.pollIntervalNanoseconds = max(100, pollIntervalMilliseconds) * 1_000_000
        self.artifactSaveDebounceNanoseconds = artifactSaveDebounceMilliseconds * 1_000_000
        self.daemonBinaryResolver = daemonBinaryResolver ?? Self.defaultDaemonBinaryResolver
    }

    deinit {
        pollingTask?.cancel()
        for task in artifactSaveTasks.values {
            task.cancel()
        }
    }

    // MARK: - Computed Properties

    public var attentionTaskCount: Int {
        tasks.filter { lifecycleGroup(for: $0) == .attention }.count
    }

    public var inProgressTaskCount: Int {
        tasks.filter { lifecycleGroup(for: $0) == .inProgress }.count
    }

    public var todoTaskCount: Int {
        tasks.filter { lifecycleGroup(for: $0) == .todo }.count
    }

    public var doneTaskCount: Int {
        tasks.filter { lifecycleGroup(for: $0) == .done }.count
    }

    public var filteredTasks: [TandockTask] {
        tasks.filter { task in
            if let selectedProjectID, task.projectID != selectedProjectID {
                return false
            }
            switch globalFilter {
            case .all:
                return true
            case .attention:
                return lifecycleGroup(for: task) == .attention
            case .inProgress:
                return lifecycleGroup(for: task) == .inProgress
            }
        }
    }

    public var groupedTasks: [(group: TaskLifecycleGroup, tasks: [TandockTask])] {
        let filtered = filteredTasks
        return TaskLifecycleGroup.allCases.compactMap { group in
            let matches = filtered.filter { lifecycleGroup(for: $0) == group }
            guard !matches.isEmpty else { return nil }
            return (group: group, tasks: matches)
        }
    }

    public func lifecycleGroup(for task: TandockTask) -> TaskLifecycleGroup {
        if task.status == .done {
            return .done
        }
        if task.attentionState != .none {
            return .attention
        }
        switch task.status {
        case .doing:
            return .inProgress
        case .todo:
            return .todo
        case .done:
            return .done
        }
    }

    public var projectScopedTasks: [TandockTask] {
        tasks.filter { task in
            if let selectedProjectID, task.projectID != selectedProjectID {
                return false
            }
            return true
        }
    }

    public func boardColumn(for task: TandockTask) -> TaskBoardColumn {
        if task.status == .done {
            return .done
        }
        if task.status == .doing || task.attentionState != .none {
            return .doing
        }
        return .todo
    }

    public func boardTasks(for column: TaskBoardColumn) -> [TandockTask] {
        let matches = projectScopedTasks.filter { boardColumn(for: $0) == column }
        guard column == .doing else { return matches }
        return matches.enumerated().sorted { lhs, rhs in
            let leftRank = attentionSortRank(lhs.element.attentionState)
            let rightRank = attentionSortRank(rhs.element.attentionState)
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func attentionSortRank(_ state: TandockAttentionState) -> Int {
        switch state {
        case .approvalNeeded: 0
        case .gateWaiting: 1
        case .failed: 2
        case .reviewReady: 3
        case .none: 4
        }
    }

    public var openTabTasks: [TandockTask] {
        openTabTaskIDs.compactMap { id in tasks.first { $0.id == id } }
    }

    public var multiStepWorkflows: [TandockWorkflowDefinition] {
        workflows.filter { $0.id != TandockWorkflowLoader.singleStepID }
    }

    public func plugin(for pluginID: String) -> TandockPluginSummary? {
        plugins.first { $0.id == pluginID }
    }

    public func taskCount(for projectID: String) -> Int {
        tasks.filter { $0.projectID == projectID }.count
    }

    public func hasActiveWork(in projectID: String) -> Bool {
        tasks.contains { $0.projectID == projectID && ($0.status == .doing || $0.attentionState != .none) }
    }

    public func isPTYMode(for todoID: String) -> Bool {
        ptyModeByTaskID[todoID] ?? false
    }

    public func togglePTYMode(for todoID: String) {
        ptyModeByTaskID[todoID] = !(ptyModeByTaskID[todoID] ?? false)
    }

    public func project(for projectID: String) -> TandockDaemonProjectSummary? {
        projects.first { $0.id == projectID }
    }

    public func steps(for todoID: String) -> [TandockTaskStep] {
        taskDetailsByID[todoID]?.steps ?? []
    }

    public var selectedTaskDetail: TandockTaskDetail? {
        guard let selectedTaskID else { return nil }
        return taskDetailsByID[selectedTaskID]
    }

    public var selectedStep: TandockTaskStep? {
        guard let detail = selectedTaskDetail else { return nil }
        if let selectedStepID, let match = detail.steps.first(where: { $0.id == selectedStepID }) {
            return match
        }
        return detail.steps.last
    }

    public func rawEvents(for todoID: String) -> [TandockStepEvent] {
        rawEventsByTaskID[todoID] ?? []
    }

    public var defaultPluginID: String {
        if let preferred = plugins.first(where: { $0.id == "antigravity" || $0.id == "claude-code" || $0.id == "codex" }) {
            return preferred.id
        }
        return plugins.first?.id ?? "antigravity"
    }

    // MARK: - Polling & Lifecycle

    public func startPolling() {
        guard pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollTick()
                try? await Task.sleep(nanoseconds: self.pollIntervalNanoseconds)
            }
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func pollTick() async {
        if !connectionState.isConnected {
            let reconnected = await checkConnection(allowAutoLaunch: false)
            if reconnected {
                await refreshAll()
            }
            return
        }

        if let taskID = selectedTaskID {
            await pollTaskEvents(todoID: taskID)
        } else {
            // Light background check if any task is currently running.
            let hasRunning = tasks.contains { $0.status == .doing || $0.attentionState != .none }
            if hasRunning {
                await refreshTasksAndProjectsOnly()
            }
        }
    }

    // MARK: - Connection & Auto-launch

    @discardableResult
    public func checkConnection(allowAutoLaunch: Bool = true) async -> Bool {
        if !connectionState.isConnected {
            connectionState = .connecting
        }
        let client = self.client
        do {
            let ping: DaemonPingResult = try await runRPC { try client.ping() }
            connectionState = .connected(ping)
            return true
        } catch {
            if allowAutoLaunch && autoLaunchDaemon && !hasAttemptedAutoLaunch {
                hasAttemptedAutoLaunch = true
                if await tryAutoLaunchDaemon() {
                    do {
                        let ping: DaemonPingResult = try await runRPC { try client.ping() }
                        connectionState = .connected(ping)
                        return true
                    } catch {
                        connectionState = .disconnected(error.localizedDescription)
                        return false
                    }
                }
            }
            connectionState = .disconnected(error.localizedDescription)
            return false
        }
    }

    private func tryAutoLaunchDaemon() async -> Bool {
        let resolver = daemonBinaryResolver
        let dataRootPath = dataRoot.path
        let socketPath = socketURL.path

        guard let binaryURL = resolver(),
              FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            return false
        }

        let launched = await Task.detached(priority: .utility) { () -> Bool in
            let process = Process()
            process.executableURL = binaryURL
            process.arguments = [
                "--data-root", dataRootPath,
                "--socket", socketPath
            ]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                return true
            } catch {
                return false
            }
        }.value

        guard launched else { return false }

        // Wait up to 2 seconds for socket to become ready
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if FileManager.default.fileExists(atPath: socketURL.path) {
                return true
            }
        }
        return FileManager.default.fileExists(atPath: socketURL.path)
    }

    nonisolated public static func defaultDaemonBinaryResolver() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        // 1. Inside Tandock.app/Contents/Helpers/tandockd
        if let bundleURL = Bundle.main.bundleURL.standardizedFileURL as URL? {
            candidates.append(bundleURL.appendingPathComponent("Contents/Helpers/tandockd"))
        }
        // 2. Sibling of current executable (e.g. .build/debug/TandockApp -> .build/debug/tandockd)
        if let execURL = Bundle.main.executableURL?.standardizedFileURL {
            candidates.append(execURL.deletingLastPathComponent().appendingPathComponent("tandockd"))
        }
        // 3. Relative to cwd for development runs
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent(".build/debug/tandockd"))
        candidates.append(cwd.appendingPathComponent("macos/.build/debug/tandockd"))

        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    // MARK: - Core Data Operations

    public func refreshAll() async {
        isLoading = true
        defer { isLoading = false }

        guard await checkConnection(allowAutoLaunch: true) else {
            return
        }

        let client = self.client
        let projectFilterID = selectedProjectID
        do {
            let (fetchedProjects, fetchedTasks, pluginList, workflowList) = try await runRPC {
                let projects = try client.listProjects()
                let tasks = try client.listTasks()
                let plugins = (try? client.listPlugins()) ?? PluginListResult(plugins: [])
                let workflows = (try? client.listWorkflows(projectID: projectFilterID))
                    ?? WorkflowListResult(workflows: TandockWorkflowLoader.builtinWorkflows())
                return (projects, tasks, plugins, workflows)
            }

            projects = fetchedProjects
            tasks = fetchedTasks
            plugins = pluginList.plugins
            pluginWarnings = pluginList.warnings
            workflows = workflowList.workflows
            errorMessage = nil

            // Fetch task details (steps & artifacts) for cards so compact step progress bars are populated.
            let taskIDs = fetchedTasks.map(\.id)
            let details = await runBestEffortDetails(taskIDs: taskIDs, client: client)
            for detail in details {
                taskDetailsByID[detail.task.id] = detail
            }
            // Prune removed tasks & closed tabs
            let validIDs = Set(taskIDs)
            taskDetailsByID = taskDetailsByID.filter { validIDs.contains($0.key) }
            openTabTaskIDs.removeAll { !validIDs.contains($0) }
            selectedStepIDByTaskID = selectedStepIDByTaskID.filter { validIDs.contains($0.key) }

            if let selectedTaskID {
                if validIDs.contains(selectedTaskID) {
                    syncSelectedStep(for: selectedTaskID)
                    await pollTaskEvents(todoID: selectedTaskID)
                } else {
                    if let fallbackID = openTabTaskIDs.last {
                        await activateTaskTab(fallbackID)
                    } else {
                        activateBoardTab()
                    }
                }
            }
        } catch {
            handleRPCError(error)
        }
    }

    private func refreshTasksAndProjectsOnly() async {
        let client = self.client
        do {
            let (fetchedProjects, fetchedTasks) = try await runRPC {
                let projects = try client.listProjects()
                let tasks = try client.listTasks()
                return (projects, tasks)
            }
            projects = fetchedProjects
            tasks = fetchedTasks
            let activeIDs = fetchedTasks.filter { $0.status != .done }.map(\.id)
            let details = await runBestEffortDetails(taskIDs: activeIDs, client: client)
            for detail in details {
                taskDetailsByID[detail.task.id] = detail
            }
        } catch {
            handleRPCError(error)
        }
    }

    // MARK: - Multi-Task Tab Management

    public func openTaskTab(_ todoID: String) async {
        if !openTabTaskIDs.contains(todoID) {
            openTabTaskIDs.append(todoID)
        }
        await activateTaskTab(todoID)
    }

    public func activateBoardTab() {
        activeTab = .board
        selectedTaskID = nil
        selectedStepID = nil
        gitStatus = nil
        gitDiffByPath = [:]
        gitLineStats = [:]
        gitDiffError = nil
        recomputeActiveEventStream()
    }

    public func activateTaskTab(_ todoID: String) async {
        if !openTabTaskIDs.contains(todoID) {
            openTabTaskIDs.append(todoID)
        }
        activeTab = .task(todoID)
        selectedTaskID = todoID
        selectedStepID = selectedStepIDByTaskID[todoID]
        gitStatus = nil
        gitDiffByPath = [:]
        gitLineStats = [:]
        gitDiffError = nil

        if taskDetailsByID[todoID] != nil {
            syncSelectedStep(for: todoID)
            recomputeActiveEventStream()
        }

        let client = self.client
        do {
            let detail = try await runRPC { try client.getTask(todoID: todoID) }
            taskDetailsByID[todoID] = detail
            upsertTaskInList(detail.task)
            syncSelectedStep(for: todoID)
            await pollTaskEvents(todoID: todoID)
            await refreshSelectedTaskDiff()
        } catch {
            handleRPCError(error)
        }
    }

    public func closeTaskTab(_ todoID: String) async {
        guard let closedIndex = openTabTaskIDs.firstIndex(of: todoID) else { return }
        openTabTaskIDs.remove(at: closedIndex)
        ptyModeByTaskID.removeValue(forKey: todoID)

        if activeTab == .task(todoID) {
            if openTabTaskIDs.isEmpty {
                activateBoardTab()
            } else {
                let nextIndex = min(closedIndex, openTabTaskIDs.count - 1)
                await activateTaskTab(openTabTaskIDs[nextIndex])
            }
        }
    }

    @discardableResult
    public func closeActiveTaskTabIfNeeded() async -> Bool {
        guard case let .task(taskID) = activeTab else { return false }
        await closeTaskTab(taskID)
        return true
    }

    @discardableResult
    public func handleTabShortcut(number: Int) async -> Bool {
        if number == 1 {
            activateBoardTab()
            return true
        }
        guard number >= 2, number <= 9 else { return false }
        let tabIndex = number - 2
        guard tabIndex < openTabTaskIDs.count else { return false }
        await activateTaskTab(openTabTaskIDs[tabIndex])
        return true
    }

    public func requestQuickCaptureFocus() {
        activateBoardTab()
        quickCaptureFocusRequestID += 1
    }

    public func toggleDetailInspector() {
        detailInspectorVisible.toggle()
    }

    // MARK: - Per-Step Custom Actions State

    public func selectedCustomActionOption(
        stepID: String,
        actionID: String,
        defaultOption: String? = nil
    ) -> String? {
        if let stored = customActionOptionsByStepID[stepID]?[actionID] {
            return stored
        }
        return defaultOption
    }

    public func setSelectedCustomActionOption(stepID: String, actionID: String, value: String) {
        var stepMap = customActionOptionsByStepID[stepID] ?? [:]
        stepMap[actionID] = value
        customActionOptionsByStepID[stepID] = stepMap
    }

    public func resolvedModelOption(forStepID stepID: String?) -> String? {
        guard let stepID else { return nil }
        return customActionOptionsByStepID[stepID]?["model"]
    }

    public func selectTask(_ todoID: String?) async {
        if let todoID {
            await openTaskTab(todoID)
        } else {
            activateBoardTab()
        }
    }

    public func selectStep(_ stepID: String) {
        selectedStepID = stepID
        if let taskID = selectedTaskID {
            selectedStepIDByTaskID[taskID] = stepID
        }
        recomputeActiveEventStream()
    }

    @discardableResult
    public func pollTaskEvents(todoID: String) async -> Int {
        let afterSeq = lastSeqByTaskID[todoID] ?? 0
        let client = self.client
        do {
            let (replay, detail) = try await runRPC {
                let replay = try client.replayEvents(todoID: todoID, stepID: nil, afterSeq: afterSeq, limit: 500)
                let detail = try client.getTask(todoID: todoID)
                return (replay, detail)
            }

            taskDetailsByID[todoID] = detail
            upsertTaskInList(detail.task)

            var existing = rawEventsByTaskID[todoID] ?? []
            var existingSeqs = Set(existing.map(\.seq))
            var addedCount = 0
            for event in replay.events where !existingSeqs.contains(event.seq) {
                existing.append(event)
                existingSeqs.insert(event.seq)
                addedCount += 1
            }
            if addedCount > 0 {
                existing.sort { $0.seq < $1.seq }
                rawEventsByTaskID[todoID] = existing
            }
            lastSeqByTaskID[todoID] = max(afterSeq, replay.lastSeq)

            if selectedTaskID == todoID {
                syncSelectedStep(for: todoID)
                recomputeActiveEventStream()
            }
            return addedCount
        } catch {
            handleRPCError(error)
            return 0
        }
    }

    // MARK: - Task & Step Mutations

    @discardableResult
    public func createTask(
        projectID: String,
        title: String,
        description: String = "",
        workflowID: String? = nil,
        useWorktree: Bool = false,
        pluginID: String? = nil,
        stepName: String = "执行任务",
        executionMode: TandockStepExecutionMode = .workspaceWrite,
        startImmediately: Bool = false
    ) async -> TandockTaskDetail? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            errorMessage = "待办标题不能为空"
            return nil
        }
        isSubmitting = true
        defer { isSubmitting = false }

        let trimmedWorkflowID = workflowID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesMultiStepWorkflow = (trimmedWorkflowID != nil
            && trimmedWorkflowID != ""
            && trimmedWorkflowID != TandockWorkflowLoader.singleStepID)

        let initialSteps: [TandockTaskStepDraft]?
        if usesMultiStepWorkflow {
            initialSteps = nil
        } else {
            let resolvedPlugin = (pluginID?.isEmpty == false) ? pluginID! : defaultPluginID
            initialSteps = [
                TandockTaskStepDraft(
                    name: stepName,
                    pluginID: resolvedPlugin,
                    executionMode: executionMode
                )
            ]
        }

        let params = TaskCreateParams(
            projectID: projectID,
            title: trimmedTitle,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            workflowID: (trimmedWorkflowID?.isEmpty == false) ? trimmedWorkflowID : nil,
            useWorktree: useWorktree,
            initialSteps: initialSteps
        )

        let client = self.client
        do {
            let detail = try await runRPC { try client.createTask(params) }
            taskDetailsByID[detail.task.id] = detail
            upsertTaskInList(detail.task)
            errorMessage = nil

            if startImmediately, let firstStep = detail.steps.first {
                _ = await startTask(todoID: detail.task.id, stepID: firstStep.id)
            } else {
                await refreshProjectsSummary()
            }
            return taskDetailsByID[detail.task.id] ?? detail
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func createTask(
        projectID: String,
        title: String,
        description: String = "",
        execution: TaskExecutionTarget,
        useWorktree: Bool = false,
        executionMode: TandockStepExecutionMode = .workspaceWrite,
        startImmediately: Bool = false,
        openTab: Bool = false
    ) async -> TandockTaskDetail? {
        let detail: TandockTaskDetail?
        switch execution {
        case let .singlePlugin(pluginID):
            detail = await createTask(
                projectID: projectID,
                title: title,
                description: description,
                workflowID: TandockWorkflowLoader.singleStepID,
                useWorktree: useWorktree,
                pluginID: pluginID,
                executionMode: executionMode,
                startImmediately: startImmediately
            )
        case let .workflow(workflowID):
            detail = await createTask(
                projectID: projectID,
                title: title,
                description: description,
                workflowID: workflowID,
                useWorktree: useWorktree,
                executionMode: executionMode,
                startImmediately: startImmediately
            )
        }
        if let detail, openTab || startImmediately {
            await openTaskTab(detail.task.id)
        }
        return detail
    }

    public func loadWorkflows(for projectID: String? = nil) async {
        let client = self.client
        do {
            let result = try await runRPC { try client.listWorkflows(projectID: projectID) }
            workflows = result.workflows
        } catch {
            let local = TandockWorkflowLoader.loadWorkflows(
                globalDirectory: TandockDaemonPaths(dataRoot: dataRoot).workflowsDirectory,
                projectRepoPath: projectID.flatMap { project(for: $0)?.repoPath }
            )
            workflows = local.workflows
        }
    }

    @discardableResult
    public func saveWorkflow(
        _ definition: TandockWorkflowDefinition,
        projectID: String? = nil
    ) async -> TandockWorkflowDefinition? {
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let targetProjectID = projectID ?? selectedProjectID
        do {
            let result = try await runRPC { try client.saveWorkflow(definition, projectID: targetProjectID) }
            workflows = result.workflows
            errorMessage = nil
            NotificationCenter.default.post(name: .tandockWorkflowsDidChange, object: nil)
            return result.workflow
        } catch {
            if error is TandockDaemonTransportError {
                // Offline fallback: write directly to <dataRoot>/workflows/<id>.json
                do {
                    let workflowsDir = TandockDaemonPaths(dataRoot: dataRoot).workflowsDirectory
                    let saved = try TandockWorkflowLoader.saveWorkflow(definition, in: workflowsDir)
                    let refreshed = TandockWorkflowLoader.loadWorkflows(globalDirectory: workflowsDir)
                    workflows = refreshed.workflows
                    errorMessage = nil
                    NotificationCenter.default.post(name: .tandockWorkflowsDidChange, object: nil)
                    return saved
                } catch {
                    errorMessage = error.localizedDescription
                    return nil
                }
            }
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func deleteWorkflow(
        id: String,
        projectID: String? = nil
    ) async -> Bool {
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let targetProjectID = projectID ?? selectedProjectID
        do {
            let result = try await runRPC { try client.deleteWorkflow(id: id, projectID: targetProjectID) }
            workflows = result.workflows
            errorMessage = nil
            NotificationCenter.default.post(name: .tandockWorkflowsDidChange, object: nil)
            return result.deleted
        } catch {
            if error is TandockDaemonTransportError {
                do {
                    let workflowsDir = TandockDaemonPaths(dataRoot: dataRoot).workflowsDirectory
                    let deleted = try TandockWorkflowLoader.deleteWorkflow(id: id, in: workflowsDir)
                    let refreshed = TandockWorkflowLoader.loadWorkflows(globalDirectory: workflowsDir)
                    workflows = refreshed.workflows
                    errorMessage = nil
                    NotificationCenter.default.post(name: .tandockWorkflowsDidChange, object: nil)
                    return deleted
                } catch {
                    errorMessage = error.localizedDescription
                    return false
                }
            }
            handleRPCError(error)
            return false
        }
    }

    public func saveEditedArtifact(_ artifact: TandockTaskArtifact, content: String) {
        editedArtifactDrafts[artifact.id] = content
        artifactSaveTasks[artifact.id]?.cancel()

        guard !artifact.filePath.isEmpty else {
            artifactSaveStateByID[artifact.id] = .saved
            return
        }

        let artifactID = artifact.id
        let filePath = artifact.filePath
        pendingArtifactPathsByID[artifactID] = filePath
        artifactSaveStateByID[artifactID] = .saving
        let debounceNanos = artifactSaveDebounceNanoseconds

        artifactSaveTasks[artifactID] = Task { [weak self] in
            if debounceNanos > 0 {
                do {
                    try await Task.sleep(nanoseconds: debounceNanos)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                let url = URL(fileURLWithPath: filePath)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? Data(content.utf8).write(to: url, options: .atomic)
            }.value
            guard !Task.isCancelled else { return }
            self?.artifactSaveTasks.removeValue(forKey: artifactID)
            self?.pendingArtifactPathsByID.removeValue(forKey: artifactID)
            self?.artifactSaveStateByID[artifactID] = .saved
        }
    }

    public func flushPendingArtifactSaves() async {
        let pendingIDs = Array(pendingArtifactPathsByID.keys)
        for artifactID in pendingIDs {
            artifactSaveTasks[artifactID]?.cancel()
            artifactSaveTasks.removeValue(forKey: artifactID)
            guard let filePath = pendingArtifactPathsByID.removeValue(forKey: artifactID),
                  let content = editedArtifactDrafts[artifactID] else {
                continue
            }
            await Task.detached(priority: .utility) {
                let url = URL(fileURLWithPath: filePath)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? Data(content.utf8).write(to: url, options: .atomic)
            }.value
            artifactSaveStateByID[artifactID] = .saved
        }
    }

    @discardableResult
    public func approveStepGate(
        todoID: String,
        stepID: String,
        artifactName: String? = nil,
        editedArtifactContent: String? = nil,
        autoStartNext: Bool = true
    ) async -> StepApproveGateResult? {
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let params = StepApproveGateParams(
            todoID: todoID,
            stepID: stepID,
            artifactName: artifactName,
            editedArtifactContent: editedArtifactContent,
            autoStartNext: autoStartNext
        )
        do {
            let result = try await runRPC { try client.approveStepGate(params) }
            upsertTaskInList(result.task)
            if let nextStep = result.nextStepStarted?.step, selectedTaskID == todoID {
                selectedStepID = nextStep.id
                selectedStepIDByTaskID[todoID] = nextStep.id
            }
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            await refreshProjectsSummary()
            return result
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func rerunStep(
        todoID: String,
        stepID: String,
        feedback: String
    ) async -> StepRerunResult? {
        let trimmed = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "返工反馈不能为空"
            return nil
        }
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let params = StepRerunParams(todoID: todoID, stepID: stepID, feedback: trimmed)
        do {
            let result = try await runRPC { try client.rerunStep(params) }
            upsertTaskInList(result.task)
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            await refreshProjectsSummary()
            return result
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func completeTask(
        todoID: String,
        cleanupWorktree: Bool = true
    ) async -> TaskCompleteResult? {
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let params = TaskCompleteParams(todoID: todoID, cleanupWorktree: cleanupWorktree)
        do {
            let result = try await runRPC { try client.completeTask(params) }
            upsertTaskInList(result.task)
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            await refreshProjectsSummary()
            return result
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func startTask(
        todoID: String,
        stepID: String? = nil,
        prompt: String? = nil,
        model: String? = nil
    ) async -> TaskStartResult? {
        isSubmitting = true
        defer { isSubmitting = false }

        let targetStepID = stepID
            ?? taskDetailsByID[todoID]?.steps.first(where: { $0.status == .pending || $0.status == .changesRequested })?.id
            ?? taskDetailsByID[todoID]?.steps.first?.id
        let effectiveModel = model ?? resolvedModelOption(forStepID: targetStepID)

        let client = self.client
        let params = TaskStartParams(todoID: todoID, stepID: stepID, prompt: prompt, model: effectiveModel)
        do {
            let result = try await runRPC { try client.startTask(params) }
            upsertTaskInList(result.task)
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            await refreshProjectsSummary()
            return result
        } catch {
            handleRPCError(error)
            await pollTaskEvents(todoID: todoID)
            return nil
        }
    }

    @discardableResult
    public func appendStep(
        todoID: String,
        name: String,
        pluginID: String,
        executionMode: TandockStepExecutionMode = .workspaceWrite,
        promptTemplate: String = "",
        outputArtifact: String? = nil,
        gateAfter: Bool = false
    ) async -> StepAppendResult? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "步骤名称不能为空"
            return nil
        }
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let params = StepAppendParams(
            todoID: todoID,
            name: trimmedName,
            pluginID: pluginID,
            executionMode: executionMode,
            promptTemplate: promptTemplate,
            outputArtifact: outputArtifact?.isEmpty == true ? nil : outputArtifact,
            gateAfter: gateAfter
        )
        do {
            let result = try await runRPC { try client.appendStep(params) }
            let detail = try await runRPC { try client.getTask(todoID: todoID) }
            taskDetailsByID[todoID] = detail
            upsertTaskInList(detail.task)
            if selectedTaskID == todoID {
                selectedStepID = result.step.id
                selectedStepIDByTaskID[todoID] = result.step.id
            }
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            return result
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func sendMessage(
        todoID: String,
        stepID: String,
        prompt: String
    ) async -> StepSendMessageResult? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let params = StepSendMessageParams(todoID: todoID, stepID: stepID, prompt: trimmed)
        do {
            let result = try await runRPC { try client.sendStepMessage(params) }
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            return result
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func interruptStep(
        todoID: String,
        stepID: String
    ) async -> StepInterruptResult? {
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let params = StepInterruptParams(todoID: todoID, stepID: stepID)
        do {
            let result = try await runRPC { try client.interruptStep(params) }
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            return result
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    @discardableResult
    public func respondApproval(
        todoID: String,
        stepID: String,
        approvalID: String,
        decision: TandockApprovalDecision
    ) async -> ApprovalRespondResult? {
        isSubmitting = true
        defer { isSubmitting = false }

        let client = self.client
        let params = ApprovalRespondParams(
            todoID: todoID,
            stepID: stepID,
            approvalID: approvalID,
            decision: decision
        )
        do {
            let result = try await runRPC { try client.respondApproval(params) }
            if result.ok {
                resolvedApprovals[approvalID] = decision
                recomputeActiveEventStream()
            }
            errorMessage = nil
            await pollTaskEvents(todoID: todoID)
            await refreshProjectsSummary()
            return result
        } catch {
            handleRPCError(error)
            return nil
        }
    }

    // MARK: - Plugins

    @discardableResult
    public func runPluginHealthCheck(pluginID: String? = nil) async -> [TandockPluginHealthCheckItem] {
        isCheckingPluginHealth = true
        defer { isCheckingPluginHealth = false }

        let client = self.client
        do {
            let result = try await runRPC { try client.healthCheckPlugins(pluginID: pluginID) }
            if pluginID == nil {
                pluginHealthChecks = result.results
            } else {
                var merged = pluginHealthChecks
                for item in result.results {
                    if let idx = merged.firstIndex(where: { $0.pluginID == item.pluginID }) {
                        merged[idx] = item
                    } else {
                        merged.append(item)
                    }
                }
                pluginHealthChecks = merged
            }
            errorMessage = nil
            return result.results
        } catch {
            handleRPCError(error)
            return []
        }
    }

    public func reloadPlugins() async {
        isCheckingPluginHealth = true
        defer { isCheckingPluginHealth = false }

        let client = self.client
        do {
            let result = try await runRPC { try client.reloadPlugins() }
            plugins = result.plugins
            pluginWarnings = result.warnings
            errorMessage = nil
        } catch {
            handleRPCError(error)
        }
    }

    // MARK: - Diff Drawer

    public func refreshSelectedTaskDiff() async {
        guard let detail = selectedTaskDetail else {
            gitStatus = nil
            gitDiffByPath = [:]
            gitLineStats = [:]
            gitDiffError = nil
            return
        }

        let targetPath: String?
        if let worktree = detail.task.worktreePath, !worktree.isEmpty {
            targetPath = worktree
        } else {
            targetPath = project(for: detail.task.projectID)?.repoPath
        }

        guard let targetPath, !targetPath.isEmpty else {
            gitStatus = nil
            gitDiffByPath = [:]
            gitLineStats = [:]
            gitDiffError = "未找到项目或 Worktree 路径"
            return
        }

        isLoadingDiff = true
        defer { isLoadingDiff = false }

        let service = gitService
        let rootURL = URL(fileURLWithPath: targetPath, isDirectory: true)
        let result = await Task.detached(priority: .utility) { () -> Result<(TandockGitStatus, [String: String], [String: TandockGitLineStat]), Error> in
            do {
                let status = try service.status(root: rootURL)
                let stats = (try? service.lineStats(root: rootURL)) ?? [:]
                var diffs: [String: String] = [:]
                for change in status.changes.prefix(30) {
                    if change.kind == .untracked {
                        diffs[change.path] = (try? service.diffUntracked(root: rootURL, path: change.path)) ?? ""
                    } else {
                        let worktree = (try? service.diff(root: rootURL, path: change.path, staged: false)) ?? ""
                        let staged = (try? service.diff(root: rootURL, path: change.path, staged: true)) ?? ""
                        diffs[change.path] = [staged, worktree].filter { !$0.isEmpty }.joined(separator: "\n")
                    }
                }
                return .success((status, diffs, stats))
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case let .success((status, diffs, stats)):
            gitStatus = status
            gitDiffByPath = diffs
            gitLineStats = stats
            gitDiffError = nil
        case let .failure(error):
            gitStatus = nil
            gitDiffByPath = [:]
            gitLineStats = [:]
            gitDiffError = error.localizedDescription
        }
    }

    // MARK: - Internal Helpers

    private func refreshProjectsSummary() async {
        let client = self.client
        if let fetchedProjects = try? await runRPC({ try client.listProjects() }) {
            projects = fetchedProjects
        }
    }

    private func upsertTaskInList(_ task: TandockTask) {
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.insert(task, at: 0)
        }
    }

    private func syncSelectedStep(for todoID: String) {
        guard let detail = taskDetailsByID[todoID] else {
            selectedStepID = nil
            return
        }
        if let remembered = selectedStepIDByTaskID[todoID],
           detail.steps.contains(where: { $0.id == remembered }) {
            selectedStepID = remembered
            return
        }
        if let current = selectedStepID, detail.steps.contains(where: { $0.id == current }) {
            selectedStepIDByTaskID[todoID] = current
            return
        }
        if let active = detail.steps.first(where: {
            $0.status == .running || $0.status == .waitingApproval || $0.status == .waitingGate
        }) {
            selectedStepID = active.id
            selectedStepIDByTaskID[todoID] = active.id
        } else {
            selectedStepID = detail.steps.last?.id
            if let lastID = detail.steps.last?.id {
                selectedStepIDByTaskID[todoID] = lastID
            }
        }
    }

    private func recomputeActiveEventStream() {
        guard let taskID = selectedTaskID else {
            eventBlocks = []
            taskProofs = []
            latestUsage = nil
            eventStreamRevision += 1
            return
        }
        let allTaskEvents = rawEventsByTaskID[taskID] ?? []
        let fullReduction = TaskEventStreamReducer.reduce(
            events: allTaskEvents,
            resolvedApprovals: resolvedApprovals
        )
        taskProofs = fullReduction.proofs

        let nextBlocks: [TaskEventStreamBlock]
        if let stepID = selectedStep?.id {
            let stepEvents = allTaskEvents.filter { $0.stepID == stepID }
            let stepReduction = TaskEventStreamReducer.reduce(
                events: stepEvents,
                resolvedApprovals: resolvedApprovals
            )
            nextBlocks = stepReduction.blocks
            latestUsage = stepReduction.latestUsage
        } else {
            nextBlocks = fullReduction.blocks
            latestUsage = fullReduction.latestUsage
        }

        if nextBlocks != eventBlocks {
            eventBlocks = nextBlocks
            eventStreamRevision += 1
        }
    }

    private func handleRPCError(_ error: Error) {
        if let transportError = error as? TandockDaemonTransportError {
            connectionState = .disconnected(transportError.localizedDescription)
        }
        errorMessage = error.localizedDescription
    }

    private func runRPC<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            try work()
        }.value
    }

    private func runBestEffortDetails(
        taskIDs: [String],
        client: TandockDaemonClient
    ) async -> [TandockTaskDetail] {
        await Task.detached(priority: .utility) {
            taskIDs.compactMap { try? client.getTask(todoID: $0) }
        }.value
    }
}
