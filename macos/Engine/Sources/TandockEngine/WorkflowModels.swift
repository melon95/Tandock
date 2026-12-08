import Foundation

public enum TandockWorkflowSource: String, Codable, Equatable, Sendable {
    case builtin
    case global
    case project
}

public struct TandockWorkflowStepDefinition: Codable, Equatable, Sendable {
    public let name: String
    public let plugin: String
    public let model: String?
    public let mode: TandockStepExecutionMode
    public let promptTemplate: String
    public let outputArtifact: String?
    public let gateAfter: Bool
    public let maxAttempts: Int

    public init(
        name: String,
        plugin: String,
        model: String? = nil,
        mode: TandockStepExecutionMode = .workspaceWrite,
        promptTemplate: String = "",
        outputArtifact: String? = nil,
        gateAfter: Bool = false,
        maxAttempts: Int = 2
    ) {
        self.name = name
        self.plugin = plugin
        self.model = model
        self.mode = mode
        self.promptTemplate = promptTemplate
        self.outputArtifact = outputArtifact
        self.gateAfter = gateAfter
        self.maxAttempts = max(1, maxAttempts)
    }

    enum CodingKeys: String, CodingKey {
        case name
        case plugin
        case pluginID = "plugin_id"
        case model
        case modelID = "model_id"
        case mode
        case executionMode = "execution_mode"
        case promptTemplate = "prompt_template"
        case outputArtifact = "output_artifact"
        case gateAfter = "gate_after"
        case maxAttempts = "max_attempts"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = try container.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawName.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .name,
                in: container,
                debugDescription: "workflow step name must not be empty"
            )
        }
        let rawPlugin = (try container.decodeIfPresent(String.self, forKey: .plugin)
            ?? container.decodeIfPresent(String.self, forKey: .pluginID)
            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPlugin.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .plugin,
                in: container,
                debugDescription: "workflow step plugin must not be empty"
            )
        }
        let rawModel = try container.decodeIfPresent(String.self, forKey: .model)
            ?? container.decodeIfPresent(String.self, forKey: .modelID)
        let rawMode = try container.decodeIfPresent(TandockStepExecutionMode.self, forKey: .mode)
            ?? container.decodeIfPresent(TandockStepExecutionMode.self, forKey: .executionMode)
            ?? .workspaceWrite
        let rawPrompt = try container.decodeIfPresent(String.self, forKey: .promptTemplate) ?? ""
        let rawOutput = try container.decodeIfPresent(String.self, forKey: .outputArtifact)
        let rawGate = try container.decodeIfPresent(Bool.self, forKey: .gateAfter) ?? false
        let rawMaxAttempts = try container.decodeIfPresent(Int.self, forKey: .maxAttempts) ?? 2

        self.name = rawName
        self.plugin = rawPlugin
        self.model = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : rawModel
        self.mode = rawMode
        self.promptTemplate = rawPrompt
        self.outputArtifact = rawOutput?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : rawOutput
        self.gateAfter = rawGate
        self.maxAttempts = max(1, rawMaxAttempts)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(plugin, forKey: .plugin)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encode(mode, forKey: .mode)
        try container.encode(promptTemplate, forKey: .promptTemplate)
        try container.encodeIfPresent(outputArtifact, forKey: .outputArtifact)
        try container.encode(gateAfter, forKey: .gateAfter)
        try container.encode(maxAttempts, forKey: .maxAttempts)
    }

    public func toStepDraft() -> TandockTaskStepDraft {
        TandockTaskStepDraft(
            name: name,
            pluginID: plugin,
            modelID: model,
            executionMode: mode,
            promptTemplate: promptTemplate,
            outputArtifact: outputArtifact,
            gateAfter: gateAfter,
            maxAttempts: maxAttempts
        )
    }
}

public struct TandockWorkflowDefinition: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public let steps: [TandockWorkflowStepDefinition]
    public let source: TandockWorkflowSource
    public let filePath: String?

    public init(
        id: String,
        name: String,
        description: String? = nil,
        steps: [TandockWorkflowStepDefinition],
        source: TandockWorkflowSource = .builtin,
        filePath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.steps = steps
        self.source = source
        self.filePath = filePath
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, steps, source
        case filePath = "file_path"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = try container.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawID.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "workflow id must not be empty")
        }
        guard !rawName.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: "workflow name must not be empty")
        }
        let steps = try container.decode([TandockWorkflowStepDefinition].self, forKey: .steps)
        guard !steps.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .steps, in: container, debugDescription: "workflow must contain at least one step")
        }
        self.id = rawID
        self.name = rawName
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
        self.steps = steps
        self.source = try container.decodeIfPresent(TandockWorkflowSource.self, forKey: .source) ?? .builtin
        self.filePath = try container.decodeIfPresent(String.self, forKey: .filePath)
    }

    public func withSource(_ source: TandockWorkflowSource, filePath: String?) -> TandockWorkflowDefinition {
        TandockWorkflowDefinition(
            id: id,
            name: name,
            description: description,
            steps: steps,
            source: source,
            filePath: filePath
        )
    }
}

public struct TandockWorkflowLoadWarning: Codable, Equatable, Sendable {
    public let filePath: String
    public let error: String

    public init(filePath: String, error: String) {
        self.filePath = filePath
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case error
        case filePath = "file_path"
    }
}

// MARK: - Workflow & Orchestration RPC Payloads

public struct WorkflowListParams: Codable, Equatable, Sendable {
    public let projectID: String?
    public let repoPath: String?

    public init(projectID: String? = nil, repoPath: String? = nil) {
        self.projectID = projectID
        self.repoPath = repoPath
    }

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case repoPath = "repo_path"
    }
}

public struct WorkflowListResult: Codable, Equatable, Sendable {
    public let workflows: [TandockWorkflowDefinition]
    public let warnings: [TandockWorkflowLoadWarning]

    public init(
        workflows: [TandockWorkflowDefinition],
        warnings: [TandockWorkflowLoadWarning] = []
    ) {
        self.workflows = workflows
        self.warnings = warnings
    }
}

public enum TandockWorkflowError: Error, LocalizedError, Equatable, Sendable {
    case invalidID(String)
    case emptyName
    case emptySteps
    case invalidStep(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidID(id): "Invalid workflow id: \(id)"
        case .emptyName: "Workflow name must not be empty"
        case .emptySteps: "Workflow must contain at least one step"
        case let .invalidStep(reason): "Invalid workflow step: \(reason)"
        }
    }
}

public struct WorkflowSaveParams: Codable, Equatable, Sendable {
    public let workflow: TandockWorkflowDefinition
    public let projectID: String?

    public init(workflow: TandockWorkflowDefinition, projectID: String? = nil) {
        self.workflow = workflow
        self.projectID = projectID
    }

    enum CodingKeys: String, CodingKey {
        case workflow
        case projectID = "project_id"
    }
}

public struct WorkflowSaveResult: Codable, Equatable, Sendable {
    public let workflow: TandockWorkflowDefinition
    public let workflows: [TandockWorkflowDefinition]

    public init(workflow: TandockWorkflowDefinition, workflows: [TandockWorkflowDefinition]) {
        self.workflow = workflow
        self.workflows = workflows
    }
}

public struct WorkflowDeleteParams: Codable, Equatable, Sendable {
    public let id: String
    public let projectID: String?

    public init(id: String, projectID: String? = nil) {
        self.id = id
        self.projectID = projectID
    }

    enum CodingKeys: String, CodingKey {
        case id
        case projectID = "project_id"
    }
}

public struct WorkflowDeleteResult: Codable, Equatable, Sendable {
    public let id: String
    public let deleted: Bool
    public let workflows: [TandockWorkflowDefinition]

    public init(id: String, deleted: Bool, workflows: [TandockWorkflowDefinition]) {
        self.id = id
        self.deleted = deleted
        self.workflows = workflows
    }
}

public struct StepApproveGateParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let stepID: String
    public let artifactName: String?
    public let editedArtifactContent: String?
    public let autoStartNext: Bool?

    public init(
        todoID: String,
        stepID: String,
        artifactName: String? = nil,
        editedArtifactContent: String? = nil,
        autoStartNext: Bool? = true
    ) {
        self.todoID = todoID
        self.stepID = stepID
        self.artifactName = artifactName
        self.editedArtifactContent = editedArtifactContent
        self.autoStartNext = autoStartNext
    }

    enum CodingKeys: String, CodingKey {
        case todoID = "todo_id"
        case stepID = "step_id"
        case artifactName = "artifact_name"
        case editedArtifactContent = "edited_artifact_content"
        case autoStartNext = "auto_start_next"
    }
}

public struct StepApproveGateResult: Codable, Equatable, Sendable {
    public let task: TandockTask
    public let approvedStep: TandockTaskStep
    public let updatedArtifact: TandockTaskArtifact?
    public let nextStepStarted: TaskStartResult?

    public init(
        task: TandockTask,
        approvedStep: TandockTaskStep,
        updatedArtifact: TandockTaskArtifact? = nil,
        nextStepStarted: TaskStartResult? = nil
    ) {
        self.task = task
        self.approvedStep = approvedStep
        self.updatedArtifact = updatedArtifact
        self.nextStepStarted = nextStepStarted
    }

    enum CodingKeys: String, CodingKey {
        case task
        case approvedStep = "approved_step"
        case updatedArtifact = "updated_artifact"
        case nextStepStarted = "next_step_started"
    }
}

public struct StepRerunParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let stepID: String
    public let feedback: String
    public let cwd: String?

    public init(
        todoID: String,
        stepID: String,
        feedback: String,
        cwd: String? = nil
    ) {
        self.todoID = todoID
        self.stepID = stepID
        self.feedback = feedback
        self.cwd = cwd
    }

    enum CodingKeys: String, CodingKey {
        case feedback, cwd
        case todoID = "todo_id"
        case stepID = "step_id"
    }
}

public struct StepRerunResult: Codable, Equatable, Sendable {
    public let task: TandockTask
    public let step: TandockTaskStep
    public let providerSessionID: String
    public let transportType: String
    public let resumed: Bool

    public init(
        task: TandockTask,
        step: TandockTaskStep,
        providerSessionID: String,
        transportType: String,
        resumed: Bool
    ) {
        self.task = task
        self.step = step
        self.providerSessionID = providerSessionID
        self.transportType = transportType
        self.resumed = resumed
    }

    enum CodingKeys: String, CodingKey {
        case task, step, resumed
        case providerSessionID = "provider_session_id"
        case transportType = "transport_type"
    }
}

public struct TaskCompleteParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let cleanupWorktree: Bool?

    public init(todoID: String, cleanupWorktree: Bool? = true) {
        self.todoID = todoID
        self.cleanupWorktree = cleanupWorktree
    }

    enum CodingKeys: String, CodingKey {
        case todoID = "todo_id"
        case cleanupWorktree = "cleanup_worktree"
    }
}

public struct TaskCompleteResult: Codable, Equatable, Sendable {
    public let task: TandockTask
    public let finalCommit: String?
    public let worktreeCleaned: Bool

    public init(task: TandockTask, finalCommit: String?, worktreeCleaned: Bool) {
        self.task = task
        self.finalCommit = finalCommit
        self.worktreeCleaned = worktreeCleaned
    }

    enum CodingKeys: String, CodingKey {
        case task
        case finalCommit = "final_commit"
        case worktreeCleaned = "worktree_cleaned"
    }
}
