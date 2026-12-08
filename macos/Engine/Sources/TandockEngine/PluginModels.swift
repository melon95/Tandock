import Foundation

public struct TandockPluginCustomAction: Codable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let description: String?
    public let kind: String?
    public let options: [String]?

    public init(
        id: String,
        label: String,
        description: String? = nil,
        kind: String? = nil,
        options: [String]? = nil
    ) {
        self.id = id
        self.label = label
        self.description = description
        self.kind = kind
        self.options = options
    }
}

public struct TandockPluginPTYFallback: Codable, Equatable, Sendable {
    public let command: [String]

    public init(command: [String]) {
        self.command = command
    }
}

public struct TandockPluginCapabilities: Codable, Equatable, Sendable {
    public let readOnlyMode: Bool?
    public let resumeSession: Bool?
    public let midRunSteer: Bool?
    public let ptyFallback: TandockPluginPTYFallback?

    public init(
        readOnlyMode: Bool? = nil,
        resumeSession: Bool? = nil,
        midRunSteer: Bool? = nil,
        ptyFallback: TandockPluginPTYFallback? = nil
    ) {
        self.readOnlyMode = readOnlyMode
        self.resumeSession = resumeSession
        self.midRunSteer = midRunSteer
        self.ptyFallback = ptyFallback
    }

    enum CodingKeys: String, CodingKey {
        case readOnlyMode = "read_only_mode"
        case resumeSession = "resume_session"
        case midRunSteer = "mid_run_steer"
        case ptyFallback = "pty_fallback"
    }
}

public struct TandockPluginSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let icon: String?
    public let source: String
    public let directory: String
    public let transportType: String
    public let defaultRoles: [String]
    public let capabilities: TandockPluginCapabilities
    public let customActions: [TandockPluginCustomAction]

    public init(
        id: String,
        name: String,
        version: String,
        icon: String? = nil,
        source: String,
        directory: String,
        transportType: String,
        defaultRoles: [String] = [],
        capabilities: TandockPluginCapabilities = TandockPluginCapabilities(),
        customActions: [TandockPluginCustomAction] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.icon = icon
        self.source = source
        self.directory = directory
        self.transportType = transportType
        self.defaultRoles = defaultRoles
        self.capabilities = capabilities
        self.customActions = customActions
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version, icon, source, directory, capabilities
        case transportType = "transport_type"
        case defaultRoles = "default_roles"
        case customActions = "custom_actions"
    }
}

public struct TandockPluginScanWarning: Codable, Equatable, Sendable {
    public let directory: String
    public let error: String

    public init(directory: String, error: String) {
        self.directory = directory
        self.error = error
    }
}

public struct PluginListResult: Codable, Equatable, Sendable {
    public let plugins: [TandockPluginSummary]
    public let warnings: [TandockPluginScanWarning]

    public init(plugins: [TandockPluginSummary], warnings: [TandockPluginScanWarning] = []) {
        self.plugins = plugins
        self.warnings = warnings
    }
}

public struct PluginHealthCheckParams: Codable, Equatable, Sendable {
    public let pluginID: String?

    public init(pluginID: String? = nil) {
        self.pluginID = pluginID
    }

    enum CodingKeys: String, CodingKey {
        case pluginID = "plugin_id"
    }
}

public struct TandockPluginHealthCheckItem: Codable, Equatable, Sendable {
    public let pluginID: String
    public let name: String
    public let source: String
    public let transportType: String
    public let healthy: Bool
    public let binary: String?
    public let resolvedPath: String?
    public let version: String?
    public let loginCommand: [String]?
    public let message: String

    public init(
        pluginID: String,
        name: String,
        source: String,
        transportType: String,
        healthy: Bool,
        binary: String? = nil,
        resolvedPath: String? = nil,
        version: String? = nil,
        loginCommand: [String]? = nil,
        message: String
    ) {
        self.pluginID = pluginID
        self.name = name
        self.source = source
        self.transportType = transportType
        self.healthy = healthy
        self.binary = binary
        self.resolvedPath = resolvedPath
        self.version = version
        self.loginCommand = loginCommand
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case name, source, healthy, binary, version, message
        case pluginID = "plugin_id"
        case transportType = "transport_type"
        case resolvedPath = "resolved_path"
        case loginCommand = "login_command"
    }
}

public struct PluginHealthCheckResult: Codable, Equatable, Sendable {
    public let results: [TandockPluginHealthCheckItem]

    public init(results: [TandockPluginHealthCheckItem]) {
        self.results = results
    }
}

public struct TaskStartParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let stepID: String?
    public let cwd: String?
    public let prompt: String?
    public let model: String?

    public init(
        todoID: String,
        stepID: String? = nil,
        cwd: String? = nil,
        prompt: String? = nil,
        model: String? = nil
    ) {
        self.todoID = todoID
        self.stepID = stepID
        self.cwd = cwd
        self.prompt = prompt
        self.model = model
    }

    enum CodingKeys: String, CodingKey {
        case cwd, prompt, model
        case todoID = "todo_id"
        case stepID = "step_id"
    }
}

public struct TaskStartResult: Codable, Equatable, Sendable {
    public let task: TandockTask
    public let step: TandockTaskStep
    public let providerSessionID: String
    public let transportType: String

    public init(
        task: TandockTask,
        step: TandockTaskStep,
        providerSessionID: String,
        transportType: String
    ) {
        self.task = task
        self.step = step
        self.providerSessionID = providerSessionID
        self.transportType = transportType
    }

    enum CodingKeys: String, CodingKey {
        case task, step
        case providerSessionID = "provider_session_id"
        case transportType = "transport_type"
    }
}

public struct StepSendMessageParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let stepID: String
    public let prompt: String

    public init(todoID: String, stepID: String, prompt: String) {
        self.todoID = todoID
        self.stepID = stepID
        self.prompt = prompt
    }

    enum CodingKeys: String, CodingKey {
        case prompt
        case todoID = "todo_id"
        case stepID = "step_id"
    }
}

public struct StepSendMessageResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let stepID: String
    public let providerSessionID: String

    public init(ok: Bool, stepID: String, providerSessionID: String) {
        self.ok = ok
        self.stepID = stepID
        self.providerSessionID = providerSessionID
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case stepID = "step_id"
        case providerSessionID = "provider_session_id"
    }
}

public struct StepInterruptParams: Codable, Equatable, Sendable {
    public let todoID: String
    public let stepID: String

    public init(todoID: String, stepID: String) {
        self.todoID = todoID
        self.stepID = stepID
    }

    enum CodingKeys: String, CodingKey {
        case todoID = "todo_id"
        case stepID = "step_id"
    }
}

public struct StepInterruptResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let stepID: String
    public let providerSessionID: String

    public init(ok: Bool, stepID: String, providerSessionID: String) {
        self.ok = ok
        self.stepID = stepID
        self.providerSessionID = providerSessionID
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case stepID = "step_id"
        case providerSessionID = "provider_session_id"
    }
}

public enum TandockApprovalDecision: String, Codable, Equatable, Sendable {
    case allowOnce = "allow_once"
    case allowSession = "allow_session"
    case deny
}

public struct ApprovalRespondParams: Codable, Equatable, Sendable {
    public let todoID: String?
    public let stepID: String?
    public let approvalID: String
    public let decision: TandockApprovalDecision

    public init(
        todoID: String? = nil,
        stepID: String? = nil,
        approvalID: String,
        decision: TandockApprovalDecision
    ) {
        self.todoID = todoID
        self.stepID = stepID
        self.approvalID = approvalID
        self.decision = decision
    }

    enum CodingKeys: String, CodingKey {
        case decision
        case todoID = "todo_id"
        case stepID = "step_id"
        case approvalID = "approval_id"
    }
}

public struct ApprovalRespondResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let approvalID: String
    public let providerSessionID: String?

    public init(ok: Bool, approvalID: String, providerSessionID: String? = nil) {
        self.ok = ok
        self.approvalID = approvalID
        self.providerSessionID = providerSessionID
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case approvalID = "approval_id"
        case providerSessionID = "provider_session_id"
    }
}
