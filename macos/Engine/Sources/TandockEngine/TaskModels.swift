import Foundation

public enum TandockAttentionState: String, CaseIterable, Codable, Sendable {
    case none
    case approvalNeeded = "approval_needed"
    case gateWaiting = "gate_waiting"
    case reviewReady = "review_ready"
    case failed
}

public enum TandockStepExecutionMode: String, CaseIterable, Codable, Sendable {
    case readOnly = "read_only"
    case workspaceWrite = "workspace_write"
    case fullAccess = "full_access"
    case ptyNative = "pty_native"
}

public enum TandockStepStatus: String, CaseIterable, Codable, Sendable {
    case pending
    case running
    case waitingApproval = "waiting_approval"
    case waitingGate = "waiting_gate"
    case passed
    case changesRequested = "changes_requested"
    case failed
    case skipped
}

public struct TandockTask: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let projectID: String
    public let title: String
    public let description: String
    public let status: TandockTodoStatus
    public let sortOrder: Int64
    public let workflowID: String?
    public let worktreePath: String?
    public let branchName: String?
    public let baseCommit: String?
    public let finalCommit: String?
    public let attentionState: TandockAttentionState
    public let startedAtMilliseconds: Int64?
    public let doneAtMilliseconds: Int64?
    public let createdAtMilliseconds: Int64
    public let updatedAtMilliseconds: Int64

    public init(
        id: String,
        projectID: String,
        title: String,
        description: String,
        status: TandockTodoStatus,
        sortOrder: Int64,
        workflowID: String?,
        worktreePath: String?,
        branchName: String?,
        baseCommit: String?,
        finalCommit: String?,
        attentionState: TandockAttentionState,
        startedAtMilliseconds: Int64?,
        doneAtMilliseconds: Int64?,
        createdAtMilliseconds: Int64,
        updatedAtMilliseconds: Int64
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.description = description
        self.status = status
        self.sortOrder = sortOrder
        self.workflowID = workflowID
        self.worktreePath = worktreePath
        self.branchName = branchName
        self.baseCommit = baseCommit
        self.finalCommit = finalCommit
        self.attentionState = attentionState
        self.startedAtMilliseconds = startedAtMilliseconds
        self.doneAtMilliseconds = doneAtMilliseconds
        self.createdAtMilliseconds = createdAtMilliseconds
        self.updatedAtMilliseconds = updatedAtMilliseconds
    }

    enum CodingKeys: String, CodingKey {
        case id, title, description, status
        case projectID = "project_id"
        case sortOrder = "sort_order"
        case workflowID = "workflow_id"
        case worktreePath = "worktree_path"
        case branchName = "branch_name"
        case baseCommit = "base_commit"
        case finalCommit = "final_commit"
        case attentionState = "attention_state"
        case startedAtMilliseconds = "started_at_ms"
        case doneAtMilliseconds = "done_at_ms"
        case createdAtMilliseconds = "created_at_ms"
        case updatedAtMilliseconds = "updated_at_ms"
    }
}

public struct TandockTaskStep: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let todoID: String
    public let stepIndex: Int
    public let name: String
    public let pluginID: String
    public let modelID: String?
    public let executionMode: TandockStepExecutionMode
    public let promptTemplate: String
    public let outputArtifact: String?
    public let gateAfter: Bool
    public let status: TandockStepStatus
    public let providerSessionID: String?
    public let attemptCount: Int
    public let maxAttempts: Int
    public let startedAtMilliseconds: Int64?
    public let finishedAtMilliseconds: Int64?

    public init(
        id: String,
        todoID: String,
        stepIndex: Int,
        name: String,
        pluginID: String,
        modelID: String?,
        executionMode: TandockStepExecutionMode,
        promptTemplate: String,
        outputArtifact: String?,
        gateAfter: Bool,
        status: TandockStepStatus,
        providerSessionID: String?,
        attemptCount: Int,
        maxAttempts: Int,
        startedAtMilliseconds: Int64?,
        finishedAtMilliseconds: Int64?
    ) {
        self.id = id
        self.todoID = todoID
        self.stepIndex = stepIndex
        self.name = name
        self.pluginID = pluginID
        self.modelID = modelID
        self.executionMode = executionMode
        self.promptTemplate = promptTemplate
        self.outputArtifact = outputArtifact
        self.gateAfter = gateAfter
        self.status = status
        self.providerSessionID = providerSessionID
        self.attemptCount = attemptCount
        self.maxAttempts = maxAttempts
        self.startedAtMilliseconds = startedAtMilliseconds
        self.finishedAtMilliseconds = finishedAtMilliseconds
    }

    enum CodingKeys: String, CodingKey {
        case id, name, status
        case todoID = "todo_id"
        case stepIndex = "step_index"
        case pluginID = "plugin_id"
        case modelID = "model_id"
        case executionMode = "execution_mode"
        case promptTemplate = "prompt_template"
        case outputArtifact = "output_artifact"
        case gateAfter = "gate_after"
        case providerSessionID = "provider_session_id"
        case attemptCount = "attempt_count"
        case maxAttempts = "max_attempts"
        case startedAtMilliseconds = "started_at_ms"
        case finishedAtMilliseconds = "finished_at_ms"
    }
}

public struct TandockTaskStepDraft: Codable, Equatable, Sendable {
    public let name: String
    public let pluginID: String
    public let modelID: String?
    public let executionMode: TandockStepExecutionMode
    public let promptTemplate: String
    public let outputArtifact: String?
    public let gateAfter: Bool
    public let maxAttempts: Int

    public init(
        name: String,
        pluginID: String,
        modelID: String? = nil,
        executionMode: TandockStepExecutionMode = .workspaceWrite,
        promptTemplate: String = "",
        outputArtifact: String? = nil,
        gateAfter: Bool = false,
        maxAttempts: Int = 2
    ) {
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
        case pluginID = "plugin_id"
        case modelID = "model_id"
        case executionMode = "execution_mode"
        case promptTemplate = "prompt_template"
        case outputArtifact = "output_artifact"
        case gateAfter = "gate_after"
        case maxAttempts = "max_attempts"
    }
}

public struct TandockTaskArtifact: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let todoID: String
    public let stepID: String?
    public let name: String
    public let version: Int
    public let filePath: String
    public let contentText: String?
    public let createdAtMilliseconds: Int64

    public init(
        id: String,
        todoID: String,
        stepID: String?,
        name: String,
        version: Int,
        filePath: String,
        contentText: String?,
        createdAtMilliseconds: Int64
    ) {
        self.id = id
        self.todoID = todoID
        self.stepID = stepID
        self.name = name
        self.version = version
        self.filePath = filePath
        self.contentText = contentText
        self.createdAtMilliseconds = createdAtMilliseconds
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version
        case todoID = "todo_id"
        case stepID = "step_id"
        case filePath = "file_path"
        case contentText = "content_text"
        case createdAtMilliseconds = "created_at_ms"
    }
}

public struct TandockStepEvent: Identifiable, Codable, Equatable, Sendable {
    public var id: Int64 { seq }
    public let seq: Int64
    public let todoID: String
    public let stepID: String
    public let eventType: String
    public let payloadJSON: String
    public let createdAtMilliseconds: Int64

    public init(
        seq: Int64,
        todoID: String,
        stepID: String,
        eventType: String,
        payloadJSON: String,
        createdAtMilliseconds: Int64
    ) {
        self.seq = seq
        self.todoID = todoID
        self.stepID = stepID
        self.eventType = eventType
        self.payloadJSON = payloadJSON
        self.createdAtMilliseconds = createdAtMilliseconds
    }

    enum CodingKeys: String, CodingKey {
        case seq
        case todoID = "todo_id"
        case stepID = "step_id"
        case eventType = "event_type"
        case payloadJSON = "payload_json"
        case createdAtMilliseconds = "created_at_ms"
    }
}

public struct TandockTaskDetail: Codable, Equatable, Sendable {
    public let task: TandockTask
    public let steps: [TandockTaskStep]
    public let artifacts: [TandockTaskArtifact]

    public init(task: TandockTask, steps: [TandockTaskStep], artifacts: [TandockTaskArtifact]) {
        self.task = task
        self.steps = steps
        self.artifacts = artifacts
    }
}

public struct TandockDaemonProjectSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let repoPath: String
    public let createdAtMilliseconds: Int64
    public let isolateSessions: Bool
    public let todoCount: Int
    public let doingCount: Int
    public let pendingAttentionCount: Int

    public init(
        id: String,
        name: String,
        repoPath: String,
        createdAtMilliseconds: Int64,
        isolateSessions: Bool,
        todoCount: Int,
        doingCount: Int,
        pendingAttentionCount: Int
    ) {
        self.id = id
        self.name = name
        self.repoPath = repoPath
        self.createdAtMilliseconds = createdAtMilliseconds
        self.isolateSessions = isolateSessions
        self.todoCount = todoCount
        self.doingCount = doingCount
        self.pendingAttentionCount = pendingAttentionCount
    }

    enum CodingKeys: String, CodingKey {
        case id, name
        case repoPath = "repo_path"
        case createdAtMilliseconds = "created_at_ms"
        case isolateSessions = "isolate_sessions"
        case todoCount = "todo_count"
        case doingCount = "doing_count"
        case pendingAttentionCount = "pending_attention_count"
    }
}

public struct TandockDaemonCounts: Codable, Equatable, Sendable {
    public let totalProjects: Int
    public let totalTasks: Int
    public let runningTasks: Int
    public let runningSteps: Int

    public init(totalProjects: Int, totalTasks: Int, runningTasks: Int, runningSteps: Int) {
        self.totalProjects = totalProjects
        self.totalTasks = totalTasks
        self.runningTasks = runningTasks
        self.runningSteps = runningSteps
    }
}

public enum TandockTaskError: LocalizedError, Equatable, Sendable {
    case projectNotFound(String)
    case taskNotFound(String)
    case stepNotFound(String)
    case emptyTitle
    case emptyField(String)
    case invalidStatus(String)
    case invalidAttentionState(String)
    case invalidExecutionMode(String)
    case invalidStepStatus(String)
    case invalidStepOwnership(stepID: String, todoID: String)

    public var errorDescription: String? {
        switch self {
        case let .projectNotFound(id): "project not found: \(id)"
        case let .taskNotFound(id): "task not found: \(id)"
        case let .stepNotFound(id): "step not found: \(id)"
        case .emptyTitle: "task title must not be empty"
        case let .emptyField(field): "\(field) must not be empty"
        case let .invalidStatus(value): "invalid task status: \(value)"
        case let .invalidAttentionState(value): "invalid attention state: \(value)"
        case let .invalidExecutionMode(value): "invalid execution mode: \(value)"
        case let .invalidStepStatus(value): "invalid step status: \(value)"
        case let .invalidStepOwnership(stepID, todoID): "step \(stepID) does not belong to task \(todoID)"
        }
    }
}
