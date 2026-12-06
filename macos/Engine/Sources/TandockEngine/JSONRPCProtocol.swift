import Foundation

public enum TandockDaemonProtocol {
    public static let jsonRPCVersion = "2.0"
    public static let protocolVersion = 1
}

public enum JSONRPCID: Codable, Equatable, Hashable, Sendable {
    case int(Int64)
    case string(String)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.typeMismatch(
                JSONRPCID.self,
                .init(codingPath: decoder.codingPath, debugDescription: "JSON-RPC id must be string, integer, or null")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .int(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

public struct JSONRPCRequest: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: JSONRPCID?
    public let method: String
    public let params: JSONValue?

    public init(
        jsonrpc: String = TandockDaemonProtocol.jsonRPCVersion,
        id: JSONRPCID? = nil,
        method: String,
        params: JSONValue? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct JSONRPCError: Codable, Equatable, Sendable, LocalizedError {
    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603
    public static let validationError = -32000
    public static let notFound = -32004

    public let code: Int
    public let message: String
    public let data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var errorDescription: String? {
        "JSON-RPC error \(code): \(message)"
    }
}

public struct JSONRPCResponse: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: JSONRPCID
    public let result: JSONValue?
    public let error: JSONRPCError?

    public init(
        id: JSONRPCID,
        result: JSONValue? = nil,
        error: JSONRPCError? = nil
    ) {
        self.jsonrpc = TandockDaemonProtocol.jsonRPCVersion
        self.id = id
        self.result = result
        self.error = error
    }
}

public extension JSONValue {
    static func fromEncodable<T: Encodable>(_ value: T) throws -> JSONValue {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    func decode<T: Decodable>(as type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder().decode(type, from: data)
    }
}

// MARK: - Daemon RPC Payloads

public struct DaemonPingResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let protocolVersion: Int
    public let daemonVersion: String
    public let pid: Int32

    public init(ok: Bool, protocolVersion: Int, daemonVersion: String, pid: Int32) {
        self.ok = ok
        self.protocolVersion = protocolVersion
        self.daemonVersion = daemonVersion
        self.pid = pid
    }

    enum CodingKeys: String, CodingKey {
        case ok, pid
        case protocolVersion = "protocol_version"
        case daemonVersion = "daemon_version"
    }
}

public struct DaemonStatusResult: Codable, Equatable, Sendable {
    public let pid: Int32
    public let protocolVersion: Int
    public let daemonVersion: String
    public let uptimeMilliseconds: Int64
    public let socketPath: String
    public let databasePath: String
    public let totalProjects: Int
    public let totalTasks: Int
    public let runningTasks: Int
    public let runningSteps: Int

    public init(
        pid: Int32,
        protocolVersion: Int,
        daemonVersion: String,
        uptimeMilliseconds: Int64,
        socketPath: String,
        databasePath: String,
        totalProjects: Int,
        totalTasks: Int,
        runningTasks: Int,
        runningSteps: Int
    ) {
        self.pid = pid
        self.protocolVersion = protocolVersion
        self.daemonVersion = daemonVersion
        self.uptimeMilliseconds = uptimeMilliseconds
        self.socketPath = socketPath
        self.databasePath = databasePath
        self.totalProjects = totalProjects
        self.totalTasks = totalTasks
        self.runningTasks = runningTasks
        self.runningSteps = runningSteps
    }

    enum CodingKeys: String, CodingKey {
        case pid
        case protocolVersion = "protocol_version"
        case daemonVersion = "daemon_version"
        case uptimeMilliseconds = "uptime_ms"
        case socketPath = "socket_path"
        case databasePath = "database_path"
        case totalProjects = "total_projects"
        case totalTasks = "total_tasks"
        case runningTasks = "running_tasks"
        case runningSteps = "running_steps"
    }
}

public struct ProjectListResult: Codable, Equatable, Sendable {
    public let projects: [TandockDaemonProjectSummary]

    public init(projects: [TandockDaemonProjectSummary]) {
        self.projects = projects
    }
}

public struct TaskListParams: Codable, Equatable, Sendable {
    public let projectID: String?
    public let status: TandockTodoStatus?

    public init(projectID: String? = nil, status: TandockTodoStatus? = nil) {
        self.projectID = projectID
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case status
        case projectID = "project_id"
    }
}

public struct TaskListResult: Codable, Equatable, Sendable {
    public let tasks: [TandockTask]

    public init(tasks: [TandockTask]) {
        self.tasks = tasks
    }
}

public struct TaskCreateParams: Codable, Equatable, Sendable {
    public let projectID: String
    public let title: String
    public let description: String?
    public let workflowID: String?
    public let useWorktree: Bool?
    public let worktreePath: String?
    public let branchName: String?
    public let baseCommit: String?
    public let initialSteps: [TandockTaskStepDraft]?

    public init(
        projectID: String,
        title: String,
        description: String? = nil,
        workflowID: String? = nil,
        useWorktree: Bool? = nil,
        worktreePath: String? = nil,
        branchName: String? = nil,
        baseCommit: String? = nil,
        initialSteps: [TandockTaskStepDraft]? = nil
    ) {
        self.projectID = projectID
        self.title = title
        self.description = description
        self.workflowID = workflowID
        self.useWorktree = useWorktree
        self.worktreePath = worktreePath
        self.branchName = branchName
        self.baseCommit = baseCommit
        self.initialSteps = initialSteps
    }

    enum CodingKeys: String, CodingKey {
        case title, description
        case projectID = "project_id"
        case workflowID = "workflow_id"
        case useWorktree = "use_worktree"
        case worktreePath = "worktree_path"
        case branchName = "branch_name"
        case baseCommit = "base_commit"
        case initialSteps = "initial_steps"
    }
}

public struct TaskGetParams: Codable, Equatable, Sendable {
    public let todoID: String

    public init(todoID: String) {
        self.todoID = todoID
    }

    enum CodingKeys: String, CodingKey {
        case todoID = "todo_id"
    }
}

public struct StepAppendParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let name: String
    public let pluginID: String
    public let modelID: String?
    public let executionMode: TandockStepExecutionMode?
    public let promptTemplate: String?
    public let outputArtifact: String?
    public let gateAfter: Bool?
    public let maxAttempts: Int?

    public init(
        todoID: String,
        name: String,
        pluginID: String,
        modelID: String? = nil,
        executionMode: TandockStepExecutionMode? = nil,
        promptTemplate: String? = nil,
        outputArtifact: String? = nil,
        gateAfter: Bool? = nil,
        maxAttempts: Int? = nil
    ) {
        self.todoID = todoID
        self.name = name
        self.pluginID = pluginID
        self.modelID = modelID
        self.executionMode = executionMode
        self.promptTemplate = promptTemplate
        self.outputArtifact = outputArtifact
        self.gateAfter = gateAfter
        self.maxAttempts = maxAttempts
    }

    enum CodingKeys: String, CodingKey {
        case name
        case todoID = "todo_id"
        case pluginID = "plugin_id"
        case modelID = "model_id"
        case executionMode = "execution_mode"
        case promptTemplate = "prompt_template"
        case outputArtifact = "output_artifact"
        case gateAfter = "gate_after"
        case maxAttempts = "max_attempts"
    }
}

public struct StepAppendResult: Codable, Equatable, Sendable {
    public let step: TandockTaskStep
    public let event: TandockStepEvent

    public init(step: TandockTaskStep, event: TandockStepEvent) {
        self.step = step
        self.event = event
    }
}

public struct EventsReplayParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let stepID: String?
    public let afterSeq: Int64?
    public let limit: Int?

    public init(
        todoID: String,
        stepID: String? = nil,
        afterSeq: Int64? = nil,
        limit: Int? = nil
    ) {
        self.todoID = todoID
        self.stepID = stepID
        self.afterSeq = afterSeq
        self.limit = limit
    }

    enum CodingKeys: String, CodingKey {
        case limit
        case todoID = "todo_id"
        case stepID = "step_id"
        case afterSeq = "after_seq"
    }
}

public struct EventsReplayResult: Codable, Equatable, Sendable {
    public let events: [TandockStepEvent]
    public let lastSeq: Int64

    public init(events: [TandockStepEvent], lastSeq: Int64) {
        self.events = events
        self.lastSeq = lastSeq
    }

    enum CodingKeys: String, CodingKey {
        case events
        case lastSeq = "last_seq"
    }
}
