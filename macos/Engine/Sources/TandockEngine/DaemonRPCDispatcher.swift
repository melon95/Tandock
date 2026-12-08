import Darwin
import Foundation

public final class TandockDaemonDispatcher: Sendable {
    public let repository: TandockTaskRepository
    public let paths: TandockDaemonPaths
    public let daemonVersion: String
    public let startedAtMilliseconds: Int64
    public let pluginRuntime: BunPluginRuntimeHost
    public let worktreeManager: TandockWorktreeManager
    public let orchestrator: TandockWorkflowOrchestrator

    public init(
        repository: TandockTaskRepository,
        paths: TandockDaemonPaths,
        daemonVersion: String = TandockBuildInfo.version,
        startedAtMilliseconds: Int64 = Int64((Date().timeIntervalSince1970 * 1_000).rounded()),
        pluginRuntimeConfig: TandockPluginRuntimeConfig = TandockPluginRuntimeConfig()
    ) {
        self.repository = repository
        self.paths = paths
        self.daemonVersion = daemonVersion
        self.startedAtMilliseconds = startedAtMilliseconds
        let runtime = BunPluginRuntimeHost(
            repository: repository,
            paths: paths,
            config: pluginRuntimeConfig
        )
        let wtManager = TandockWorktreeManager()
        let orch = TandockWorkflowOrchestrator(
            repository: repository,
            paths: paths,
            pluginRuntime: runtime,
            worktreeManager: wtManager
        )
        runtime.setTurnCompletedHandler { [weak orch] todoID, stepID, exitStatus, summary in
            orch?.enqueueTurnCompleted(
                todoID: todoID,
                stepID: stepID,
                exitStatus: exitStatus,
                summary: summary
            )
        }
        self.pluginRuntime = runtime
        self.worktreeManager = wtManager
        self.orchestrator = orch
    }

    public func shutdown() {
        pluginRuntime.shutdown()
    }

    public func handle(lineData: Data) -> Data {
        let response = dispatch(lineData: lineData)
        return encodeLine(response)
    }

    public func dispatch(lineData: Data) -> JSONRPCResponse {
        let request: JSONRPCRequest
        do {
            request = try JSONDecoder().decode(JSONRPCRequest.self, from: lineData)
        } catch {
            return JSONRPCResponse(
                id: .null,
                error: JSONRPCError(code: JSONRPCError.parseError, message: "Parse error: \(error.localizedDescription)")
            )
        }

        let responseID = request.id ?? .null
        guard request.jsonrpc == TandockDaemonProtocol.jsonRPCVersion, !request.method.isEmpty else {
            return JSONRPCResponse(
                id: responseID,
                error: JSONRPCError(code: JSONRPCError.invalidRequest, message: "Invalid JSON-RPC 2.0 request")
            )
        }

        do {
            let result = try invoke(method: request.method, params: request.params)
            return JSONRPCResponse(id: responseID, result: result)
        } catch let rpcError as JSONRPCError {
            return JSONRPCResponse(id: responseID, error: rpcError)
        } catch let taskError as TandockTaskError {
            let code: Int
            switch taskError {
            case .projectNotFound, .taskNotFound, .stepNotFound:
                code = JSONRPCError.notFound
            case .emptyTitle, .emptyField, .invalidStatus, .invalidAttentionState,
                 .invalidExecutionMode, .invalidStepStatus, .invalidStepOwnership:
                code = JSONRPCError.validationError
            }
            return JSONRPCResponse(
                id: responseID,
                error: JSONRPCError(code: code, message: taskError.localizedDescription)
            )
        } catch let worktreeError as TandockWorktreeError {
            return JSONRPCResponse(
                id: responseID,
                error: JSONRPCError(code: JSONRPCError.validationError, message: worktreeError.localizedDescription)
            )
        } catch let workflowError as TandockWorkflowError {
            return JSONRPCResponse(
                id: responseID,
                error: JSONRPCError(code: JSONRPCError.validationError, message: workflowError.localizedDescription)
            )
        } catch let runtimeError as BunPluginRuntimeError {
            let code: Int
            switch runtimeError {
            case let .remoteError(remoteCode, _):
                code = remoteCode
            default:
                code = JSONRPCError.internalError
            }
            return JSONRPCResponse(
                id: responseID,
                error: JSONRPCError(code: code, message: runtimeError.localizedDescription)
            )
        } catch {
            return JSONRPCResponse(
                id: responseID,
                error: JSONRPCError(code: JSONRPCError.internalError, message: error.localizedDescription)
            )
        }
    }

    private func invoke(method: String, params: JSONValue?) throws -> JSONValue {
        switch method {
        case "daemon.ping":
            let payload = DaemonPingResult(
                ok: true,
                protocolVersion: TandockDaemonProtocol.protocolVersion,
                daemonVersion: daemonVersion,
                pid: getpid()
            )
            return try .fromEncodable(payload)

        case "daemon.status":
            let counts = try repository.counts()
            let now = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
            let payload = DaemonStatusResult(
                pid: getpid(),
                protocolVersion: TandockDaemonProtocol.protocolVersion,
                daemonVersion: daemonVersion,
                uptimeMilliseconds: max(0, now - startedAtMilliseconds),
                socketPath: paths.socketURL.path,
                databasePath: paths.databaseURL.path,
                totalProjects: counts.totalProjects,
                totalTasks: counts.totalTasks,
                runningTasks: counts.runningTasks,
                runningSteps: counts.runningSteps
            )
            return try .fromEncodable(payload)

        case "project.list":
            let projects = try repository.listProjects()
            return try .fromEncodable(ProjectListResult(projects: projects))

        case "task.list":
            let parsed = try decodeOptionalParams(params, as: TaskListParams.self) ?? TaskListParams()
            let tasks = try repository.listTasks(projectID: parsed.projectID, status: parsed.status)
            return try .fromEncodable(TaskListResult(tasks: tasks))

        case "task.create":
            let parsed = try decodeRequiredParams(params, as: TaskCreateParams.self)
            let projectRepoPath = resolveProjectRepoPath(projectID: parsed.projectID)
            var resolvedSteps = parsed.initialSteps ?? []
            if resolvedSteps.isEmpty,
               let workflowID = parsed.workflowID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !workflowID.isEmpty {
                guard let workflow = TandockWorkflowLoader.workflow(
                    id: workflowID,
                    globalDirectory: paths.workflowsDirectory,
                    projectRepoPath: projectRepoPath
                ) else {
                    throw JSONRPCError(code: JSONRPCError.notFound, message: "Workflow not found: \(workflowID)")
                }
                resolvedSteps = workflow.steps.map { $0.toStepDraft() }
            }

            var detail = try repository.createTask(
                projectID: parsed.projectID,
                title: parsed.title,
                description: parsed.description ?? "",
                workflowID: parsed.workflowID,
                worktreePath: parsed.worktreePath,
                branchName: parsed.branchName,
                baseCommit: parsed.baseCommit,
                initialSteps: resolvedSteps
            )

            if parsed.useWorktree == true, parsed.worktreePath == nil {
                guard let repoPath = projectRepoPath, !repoPath.isEmpty else {
                    try? repository.deleteTask(id: detail.task.id)
                    throw TandockWorktreeError.notAGitRepository("project \(parsed.projectID) has no repo path")
                }
                do {
                    let wtInfo = try worktreeManager.createWorktree(
                        repoPath: repoPath,
                        todoID: detail.task.id,
                        worktreesDirectory: paths.worktreesDirectory
                    )
                    _ = try repository.updateTask(
                        id: detail.task.id,
                        worktreePath: .some(wtInfo.worktreePath),
                        branchName: .some(wtInfo.branchName),
                        baseCommit: .some(wtInfo.baseCommit)
                    )
                    detail = try repository.taskDetail(id: detail.task.id)
                } catch {
                    try? repository.deleteTask(id: detail.task.id)
                    throw error
                }
            }

            for step in detail.steps {
                let payloadJSON = try encodeStageStatusEvent(
                    status: step.status.rawValue,
                    message: "step initialized: \(step.name)"
                )
                _ = try repository.appendEvent(
                    todoID: detail.task.id,
                    stepID: step.id,
                    eventType: "stage.status",
                    payloadJSON: payloadJSON
                )
            }
            return try .fromEncodable(detail)

        case "task.get":
            let parsed = try decodeRequiredParams(params, as: TaskGetParams.self)
            let detail = try repository.taskDetail(id: parsed.todoID)
            return try .fromEncodable(detail)

        case "step.append":
            let parsed = try decodeRequiredParams(params, as: StepAppendParams.self)
            let draft = TandockTaskStepDraft(
                name: parsed.name,
                pluginID: parsed.pluginID,
                modelID: parsed.modelID,
                executionMode: parsed.executionMode ?? .workspaceWrite,
                promptTemplate: parsed.promptTemplate ?? "",
                outputArtifact: parsed.outputArtifact,
                gateAfter: parsed.gateAfter ?? false,
                maxAttempts: parsed.maxAttempts ?? 2
            )
            let step = try repository.appendStep(todoID: parsed.todoID, draft: draft)
            let payloadJSON = try encodeStageStatusEvent(
                status: step.status.rawValue,
                message: "step appended: \(step.name)"
            )
            let event = try repository.appendEvent(
                todoID: parsed.todoID,
                stepID: step.id,
                eventType: "stage.status",
                payloadJSON: payloadJSON
            )
            return try .fromEncodable(StepAppendResult(step: step, event: event))

        case "events.replay":
            let parsed = try decodeRequiredParams(params, as: EventsReplayParams.self)
            let afterSeq = parsed.afterSeq ?? 0
            let events = try repository.replayEvents(
                todoID: parsed.todoID,
                stepID: parsed.stepID,
                afterSeq: afterSeq,
                limit: parsed.limit ?? 500
            )
            let lastSeq = events.last?.seq ?? afterSeq
            return try .fromEncodable(EventsReplayResult(events: events, lastSeq: lastSeq))

        case "plugin.list":
            let list = try pluginRuntime.listPlugins()
            return try .fromEncodable(list)

        case "plugin.reload":
            let list = try pluginRuntime.reloadPlugins()
            return try .fromEncodable(list)

        case "plugin.healthCheck":
            let parsed = try decodeOptionalParams(params, as: PluginHealthCheckParams.self)
            let health = try pluginRuntime.healthCheck(pluginID: parsed?.pluginID)
            return try .fromEncodable(health)

        case "workflow.list":
            let parsed = try decodeOptionalParams(params, as: WorkflowListParams.self)
            let repoPath: String?
            if let explicit = parsed?.repoPath, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                repoPath = explicit
            } else if let projectID = parsed?.projectID {
                repoPath = resolveProjectRepoPath(projectID: projectID)
            } else {
                repoPath = nil
            }
            let result = TandockWorkflowLoader.loadWorkflows(
                globalDirectory: paths.workflowsDirectory,
                projectRepoPath: repoPath
            )
            return try .fromEncodable(result)

        case "workflow.save":
            let parsed = try decodeRequiredParams(params, as: WorkflowSaveParams.self)
            let saved = try TandockWorkflowLoader.saveWorkflow(
                parsed.workflow,
                in: paths.workflowsDirectory
            )
            let repoPath = parsed.projectID.flatMap { resolveProjectRepoPath(projectID: $0) }
            let refreshed = TandockWorkflowLoader.loadWorkflows(
                globalDirectory: paths.workflowsDirectory,
                projectRepoPath: repoPath
            )
            return try .fromEncodable(
                WorkflowSaveResult(workflow: saved, workflows: refreshed.workflows)
            )

        case "workflow.delete":
            let parsed = try decodeRequiredParams(params, as: WorkflowDeleteParams.self)
            let deleted = try TandockWorkflowLoader.deleteWorkflow(
                id: parsed.id,
                in: paths.workflowsDirectory
            )
            let repoPath = parsed.projectID.flatMap { resolveProjectRepoPath(projectID: $0) }
            let refreshed = TandockWorkflowLoader.loadWorkflows(
                globalDirectory: paths.workflowsDirectory,
                projectRepoPath: repoPath
            )
            return try .fromEncodable(
                WorkflowDeleteResult(id: parsed.id, deleted: deleted, workflows: refreshed.workflows)
            )

        case "task.start":
            let parsed = try decodeRequiredParams(params, as: TaskStartParams.self)
            let started = try orchestrator.startStep(
                todoID: parsed.todoID,
                stepID: parsed.stepID,
                cwdOverride: parsed.cwd,
                promptOverride: parsed.prompt,
                modelOverride: parsed.model
            )
            return try .fromEncodable(started)

        case "step.approveGate":
            let parsed = try decodeRequiredParams(params, as: StepApproveGateParams.self)
            let result = try orchestrator.approveGate(parsed)
            return try .fromEncodable(result)

        case "step.rerun":
            let parsed = try decodeRequiredParams(params, as: StepRerunParams.self)
            let result = try orchestrator.rerunStep(parsed)
            return try .fromEncodable(result)

        case "task.complete":
            let parsed = try decodeRequiredParams(params, as: TaskCompleteParams.self)
            let result = try orchestrator.completeTask(parsed)
            return try .fromEncodable(result)

        case "step.sendMessage":
            let parsed = try decodeRequiredParams(params, as: StepSendMessageParams.self)
            let step = try repository.step(id: parsed.stepID)
            guard step.todoID == parsed.todoID else {
                throw TandockTaskError.invalidStepOwnership(stepID: parsed.stepID, todoID: parsed.todoID)
            }
            guard let sessionID = step.providerSessionID, !sessionID.isEmpty else {
                throw JSONRPCError(
                    code: JSONRPCError.validationError,
                    message: "Step \(parsed.stepID) does not have an active provider session"
                )
            }
            _ = try repository.updateStep(id: step.id, status: .running, finishedAtMilliseconds: .some(nil))
            _ = try repository.updateTask(id: parsed.todoID, attentionState: TandockAttentionState.none)
            try pluginRuntime.sendTurn(providerSessionID: sessionID, prompt: parsed.prompt)
            return try .fromEncodable(
                StepSendMessageResult(ok: true, stepID: step.id, providerSessionID: sessionID)
            )

        case "step.interrupt":
            let parsed = try decodeRequiredParams(params, as: StepInterruptParams.self)
            let step = try repository.step(id: parsed.stepID)
            guard step.todoID == parsed.todoID else {
                throw TandockTaskError.invalidStepOwnership(stepID: parsed.stepID, todoID: parsed.todoID)
            }
            guard let sessionID = step.providerSessionID, !sessionID.isEmpty else {
                throw JSONRPCError(
                    code: JSONRPCError.validationError,
                    message: "Step \(parsed.stepID) does not have an active provider session"
                )
            }
            try pluginRuntime.interruptTurn(providerSessionID: sessionID)
            return try .fromEncodable(
                StepInterruptResult(ok: true, stepID: step.id, providerSessionID: sessionID)
            )

        case "approval.respond":
            let parsed = try decodeRequiredParams(params, as: ApprovalRespondParams.self)
            var sessionID: String?
            if let stepID = parsed.stepID {
                let step = try repository.step(id: stepID)
                if let todoID = parsed.todoID, step.todoID != todoID {
                    throw TandockTaskError.invalidStepOwnership(stepID: stepID, todoID: todoID)
                }
                sessionID = step.providerSessionID
            }
            let reply = try pluginRuntime.replyApproval(
                providerSessionID: sessionID,
                approvalID: parsed.approvalID,
                decision: parsed.decision
            )
            if reply.ok, let stepID = parsed.stepID {
                let step = try repository.step(id: stepID)
                if step.status == .waitingApproval {
                    _ = try? repository.updateStep(id: step.id, status: .running)
                    _ = try? repository.updateTask(id: step.todoID, attentionState: TandockAttentionState.none)
                }
                if let payload = try? encodeStageStatusEvent(
                    status: TandockStepStatus.running.rawValue,
                    message: "approval \(parsed.approvalID) responded: \(parsed.decision.rawValue)"
                ) {
                    _ = try? repository.appendEvent(
                        todoID: step.todoID,
                        stepID: step.id,
                        eventType: "stage.status",
                        payloadJSON: payload
                    )
                }
            }
            return try .fromEncodable(reply)

        default:
            throw JSONRPCError(code: JSONRPCError.methodNotFound, message: "Method not found: \(method)")
        }
    }

    private func decodeRequiredParams<T: Decodable>(_ params: JSONValue?, as type: T.Type) throws -> T {
        guard let params else {
            throw JSONRPCError(code: JSONRPCError.invalidParams, message: "Missing required params")
        }
        do {
            return try params.decode(as: type)
        } catch {
            throw JSONRPCError(code: JSONRPCError.invalidParams, message: "Invalid params: \(error.localizedDescription)")
        }
    }

    private func decodeOptionalParams<T: Decodable>(_ params: JSONValue?, as type: T.Type) throws -> T? {
        guard let params, params != .null else { return nil }
        do {
            return try params.decode(as: type)
        } catch {
            throw JSONRPCError(code: JSONRPCError.invalidParams, message: "Invalid params: \(error.localizedDescription)")
        }
    }

    private func resolveProjectRepoPath(projectID: String) -> String? {
        guard let projects = try? repository.listProjects(),
              let project = projects.first(where: { $0.id == projectID }),
              !project.repoPath.isEmpty else {
            return nil
        }
        return project.repoPath
    }

    private func encodeStageStatusEvent(status: String, message: String) throws -> String {
        let payload: JSONValue = .object([
            "type": .string("stage.status"),
            "status": .string(status),
            "message": .string(message)
        ])
        let data = try JSONEncoder().encode(payload)
        return String(decoding: data, as: UTF8.self)
    }

    private func encodeLine(_ response: JSONRPCResponse) -> Data {
        let encoder = JSONEncoder()
        var data = (try? encoder.encode(response)) ?? Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Failed to encode response\"}}".utf8)
        data.append(0x0A)
        return data
    }
}
