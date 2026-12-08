import Foundation

public final class TandockWorkflowOrchestrator: @unchecked Sendable {
    public let repository: TandockTaskRepository
    public let paths: TandockDaemonPaths
    public let pluginRuntime: BunPluginRuntimeHost
    public let worktreeManager: TandockWorktreeManager

    private let stateLock = NSLock()
    private var readOnlyPreStatusByStepID: [String: String] = [:]
    private let orchestratorQueue = DispatchQueue(label: "dev.tandock.workflow.orchestrator", qos: .userInitiated)

    public init(
        repository: TandockTaskRepository,
        paths: TandockDaemonPaths,
        pluginRuntime: BunPluginRuntimeHost,
        worktreeManager: TandockWorktreeManager = TandockWorktreeManager()
    ) {
        self.repository = repository
        self.paths = paths
        self.pluginRuntime = pluginRuntime
        self.worktreeManager = worktreeManager
    }

    // MARK: - Prompt Rendering & Project Context Injection

    public func renderPrompt(
        override: String? = nil,
        task: TandockTask,
        step: TandockTaskStep,
        steps: [TandockTaskStep],
        artifacts: [TandockTaskArtifact],
        cwd: String,
        projectRepoPath: String? = nil
    ) -> String {
        if let override, !override.isEmpty {
            return override
        }

        let rawTemplate = step.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        var rendered: String
        if !rawTemplate.isEmpty {
            rendered = rawTemplate
        } else if task.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rendered = task.title
        } else {
            rendered = "\(task.title)\n\n\(task.description)"
        }

        let projectContext = loadProjectContext(cwd: cwd, fallbackRepoPath: projectRepoPath)
        let templateHasExplicitProjectContext = rendered.contains("{{project.context}}")

        rendered = rendered
            .replacingOccurrences(of: "{{task.title}}", with: task.title)
            .replacingOccurrences(of: "{{task.description}}", with: task.description)

        if rendered.contains("{{prev.artifact}}") {
            let prevContent = resolvePreviousArtifactContent(step: step, steps: steps, artifacts: artifacts)
            rendered = rendered.replacingOccurrences(of: "{{prev.artifact}}", with: prevContent)
        }

        if rendered.contains("{{artifact.") {
            rendered = replaceNamedArtifactPlaceholders(in: rendered, artifacts: artifacts)
        }

        if rendered.contains("{{git.diff}}") {
            let diff = worktreeManager.gitDiff(at: cwd)
            rendered = rendered.replacingOccurrences(of: "{{git.diff}}", with: diff)
        }

        if templateHasExplicitProjectContext {
            rendered = rendered.replacingOccurrences(of: "{{project.context}}", with: projectContext?.content ?? "")
        } else if let projectContext, !projectContext.content.isEmpty {
            rendered = "[Project Context (\(projectContext.fileName))]\n\(projectContext.content)\n\n\(rendered)"
        }

        return rendered
    }

    public func loadProjectContext(
        cwd: String,
        fallbackRepoPath: String? = nil
    ) -> (fileName: String, content: String)? {
        let candidateRoots = [cwd, fallbackRepoPath ?? ""].filter { !$0.isEmpty }
        let fileNames = ["AGENTS.md", "CLAUDE.md"]

        for root in candidateRoots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            for name in fileNames {
                let fileURL = rootURL.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: fileURL.path),
                   let text = try? String(contentsOf: fileURL, encoding: .utf8) {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        return (name, trimmed)
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Step Execution

    public func startStep(
        todoID: String,
        stepID: String? = nil,
        cwdOverride: String? = nil,
        promptOverride: String? = nil,
        modelOverride: String? = nil
    ) throws -> TaskStartResult {
        let detail = try repository.taskDetail(id: todoID)
        let targetStep: TandockTaskStep
        if let requestedStepID = stepID {
            guard let found = detail.steps.first(where: { $0.id == requestedStepID }) else {
                throw TandockTaskError.stepNotFound(requestedStepID)
            }
            targetStep = found
        } else if let pending = detail.steps.first(where: { $0.status == .pending || $0.status == .changesRequested }) {
            targetStep = pending
        } else if let first = detail.steps.first {
            targetStep = first
        } else {
            throw JSONRPCError(
                code: JSONRPCError.validationError,
                message: "Task \(todoID) has no steps to start"
            )
        }

        let projectRepoPath = resolveProjectRepoPath(projectID: detail.task.projectID)
        let resolvedCWD = resolveWorkingDirectory(override: cwdOverride, task: detail.task, projectRepoPath: projectRepoPath)
        let prompt = renderPrompt(
            override: promptOverride,
            task: detail.task,
            step: targetStep,
            steps: detail.steps,
            artifacts: detail.artifacts,
            cwd: resolvedCWD,
            projectRepoPath: projectRepoPath
        )

        if targetStep.executionMode == .readOnly {
            let preStatus = worktreeManager.gitStatusPorcelain(at: resolvedCWD)
            stateLock.lock()
            readOnlyPreStatusByStepID[targetStep.id] = preStatus
            stateLock.unlock()
        }

        let now = Self.nowMilliseconds()
        let updatedTask = try repository.updateTask(
            id: detail.task.id,
            status: .doing,
            attentionState: TandockAttentionState.none
        )
        let effectiveModelID: String? = {
            if let modelOverride, !modelOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return targetStep.modelID
        }()
        let runningStep = try repository.updateStep(
            id: targetStep.id,
            status: .running,
            attemptCount: targetStep.attemptCount + 1,
            startedAtMilliseconds: .some(now),
            finishedAtMilliseconds: .some(nil),
            modelID: .some(effectiveModelID)
        )
        let startPayload = try Self.encodeStageStatusEvent(
            status: TandockStepStatus.running.rawValue,
            message: "starting step \(runningStep.name) with plugin \(runningStep.pluginID)"
        )
        _ = try repository.appendEvent(
            todoID: detail.task.id,
            stepID: runningStep.id,
            eventType: "stage.status",
            payloadJSON: startPayload
        )

        do {
            let started = try pluginRuntime.startSession(
                pluginID: runningStep.pluginID,
                todoID: detail.task.id,
                stepID: runningStep.id,
                cwd: resolvedCWD,
                mode: runningStep.executionMode,
                model: runningStep.modelID,
                prompt: prompt
            )
            let boundStep = try repository.updateStep(
                id: runningStep.id,
                providerSessionID: .some(started.providerSessionID)
            )
            return TaskStartResult(
                task: updatedTask,
                step: boundStep,
                providerSessionID: started.providerSessionID,
                transportType: started.transportType
            )
        } catch {
            markStepStartFailure(todoID: detail.task.id, stepID: runningStep.id, error: error)
            throw error
        }
    }

    // MARK: - Turn Completion & Auto-Advancement

    public func enqueueTurnCompleted(
        todoID: String,
        stepID: String,
        exitStatus: String,
        summary: String
    ) {
        orchestratorQueue.async { [weak self] in
            self?.handleTurnCompleted(
                todoID: todoID,
                stepID: stepID,
                exitStatus: exitStatus,
                summary: summary
            )
        }
    }

    public func handleTurnCompleted(
        todoID: String,
        stepID: String,
        exitStatus: String,
        summary: String
    ) {
        guard let detail = try? repository.taskDetail(id: todoID),
              let currentStep = detail.steps.first(where: { $0.id == stepID }) else {
            return
        }

        let now = Self.nowMilliseconds()
        let projectRepoPath = resolveProjectRepoPath(projectID: detail.task.projectID)
        let cwd = resolveWorkingDirectory(override: nil, task: detail.task, projectRepoPath: projectRepoPath)

        switch exitStatus {
        case "passed":
            // 1. Read-only protection check
            if currentStep.executionMode == .readOnly {
                checkReadOnlyGuard(todoID: todoID, step: currentStep, cwd: cwd)
            }

            // 2. Output artifact auto-extraction & persistence
            if let outputName = currentStep.outputArtifact?.trimmingCharacters(in: .whitespacesAndNewlines),
               !outputName.isEmpty {
                let extracted = extractLatestStepText(todoID: todoID, stepID: stepID, fallback: summary)
                _ = try? persistArtifact(
                    todoID: todoID,
                    stepID: stepID,
                    name: outputName,
                    content: extracted
                )
            }

            // 3. Gate vs auto-advance
            if currentStep.gateAfter {
                _ = try? repository.updateStep(
                    id: stepID,
                    status: .waitingGate,
                    finishedAtMilliseconds: .some(now)
                )
                _ = try? repository.updateTask(id: todoID, attentionState: .gateWaiting)
                let msg = summary.isEmpty ? "step \(currentStep.name) waiting for gate approval" : summary
                appendStageStatusBestEffort(todoID: todoID, stepID: stepID, status: TandockStepStatus.waitingGate.rawValue, message: msg)
            } else {
                _ = try? repository.updateStep(
                    id: stepID,
                    status: .passed,
                    finishedAtMilliseconds: .some(now)
                )
                let msg = summary.isEmpty ? "step \(currentStep.name) passed" : summary
                appendStageStatusBestEffort(todoID: todoID, stepID: stepID, status: TandockStepStatus.passed.rawValue, message: msg)

                // Check for next pending step
                let refreshedSteps = (try? repository.listSteps(todoID: todoID)) ?? detail.steps
                if let nextStep = refreshedSteps.first(where: { $0.stepIndex > currentStep.stepIndex && $0.status == .pending }) {
                    _ = try? startStep(todoID: todoID, stepID: nextStep.id)
                } else {
                    if detail.task.status != .done {
                        _ = try? repository.updateTask(id: todoID, attentionState: .reviewReady)
                    }
                }
            }

        case "interrupted":
            _ = try? repository.updateStep(
                id: stepID,
                status: .changesRequested,
                finishedAtMilliseconds: .some(now)
            )
            _ = try? repository.updateTask(id: todoID, attentionState: TandockAttentionState.none)
            let msg = summary.isEmpty ? "step interrupted" : summary
            appendStageStatusBestEffort(todoID: todoID, stepID: stepID, status: TandockStepStatus.changesRequested.rawValue, message: msg)

        default:
            _ = try? repository.updateStep(
                id: stepID,
                status: .failed,
                finishedAtMilliseconds: .some(now)
            )
            _ = try? repository.updateTask(id: todoID, attentionState: .failed)
            let msg = summary.isEmpty ? "step failed" : summary
            appendStageStatusBestEffort(todoID: todoID, stepID: stepID, status: TandockStepStatus.failed.rawValue, message: msg)
        }
    }

    // MARK: - Gate Approval

    public func approveGate(_ params: StepApproveGateParams) throws -> StepApproveGateResult {
        let detail = try repository.taskDetail(id: params.todoID)
        guard let step = detail.steps.first(where: { $0.id == params.stepID }) else {
            throw TandockTaskError.stepNotFound(params.stepID)
        }
        guard step.todoID == params.todoID else {
            throw TandockTaskError.invalidStepOwnership(stepID: params.stepID, todoID: params.todoID)
        }
        guard step.status == .waitingGate else {
            throw JSONRPCError(
                code: JSONRPCError.validationError,
                message: "Step \(params.stepID) is not waiting for gate approval (status=\(step.status.rawValue))"
            )
        }

        var updatedArtifact: TandockTaskArtifact?
        if let editedContent = params.editedArtifactContent {
            let artifactName = (params.artifactName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? params.artifactName!.trimmingCharacters(in: .whitespacesAndNewlines)
                : (step.outputArtifact?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? step.outputArtifact!.trimmingCharacters(in: .whitespacesAndNewlines)
                    : "artifact.md")
            updatedArtifact = try persistArtifact(
                todoID: params.todoID,
                stepID: step.id,
                name: artifactName,
                content: editedContent
            )
        }

        let approvedStep = try repository.updateStep(id: step.id, status: .passed)
        appendStageStatusBestEffort(
            todoID: params.todoID,
            stepID: step.id,
            status: TandockStepStatus.passed.rawValue,
            message: "gate approved for step \(step.name)"
        )

        let autoStart = params.autoStartNext ?? true
        let nextPending = detail.steps.first { $0.stepIndex > step.stepIndex && $0.status == .pending }

        if autoStart, let nextPending {
            let started = try startStep(todoID: params.todoID, stepID: nextPending.id)
            return StepApproveGateResult(
                task: started.task,
                approvedStep: approvedStep,
                updatedArtifact: updatedArtifact,
                nextStepStarted: started
            )
        }

        let nextAttention: TandockAttentionState = (nextPending == nil) ? .reviewReady : .none
        let updatedTask = try repository.updateTask(id: params.todoID, attentionState: nextAttention)
        return StepApproveGateResult(
            task: updatedTask,
            approvedStep: approvedStep,
            updatedArtifact: updatedArtifact,
            nextStepStarted: nil
        )
    }

    // MARK: - Semi-Automatic Rerun

    public func rerunStep(_ params: StepRerunParams) throws -> StepRerunResult {
        let feedback = params.feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feedback.isEmpty else {
            throw TandockTaskError.emptyField("feedback")
        }

        let detail = try repository.taskDetail(id: params.todoID)
        guard let step = detail.steps.first(where: { $0.id == params.stepID }) else {
            throw TandockTaskError.stepNotFound(params.stepID)
        }
        guard step.todoID == params.todoID else {
            throw TandockTaskError.invalidStepOwnership(stepID: params.stepID, todoID: params.todoID)
        }

        let projectRepoPath = resolveProjectRepoPath(projectID: detail.task.projectID)
        let resolvedCWD = resolveWorkingDirectory(override: params.cwd, task: detail.task, projectRepoPath: projectRepoPath)

        if step.executionMode == .readOnly {
            let preStatus = worktreeManager.gitStatusPorcelain(at: resolvedCWD)
            stateLock.lock()
            readOnlyPreStatusByStepID[step.id] = preStatus
            stateLock.unlock()
        }

        let now = Self.nowMilliseconds()
        let updatedTask = try repository.updateTask(
            id: detail.task.id,
            status: .doing,
            attentionState: TandockAttentionState.none
        )
        let runningStep = try repository.updateStep(
            id: step.id,
            status: .running,
            attemptCount: step.attemptCount + 1,
            startedAtMilliseconds: .some(now),
            finishedAtMilliseconds: .some(nil)
        )
        let startPayload = try Self.encodeStageStatusEvent(
            status: TandockStepStatus.running.rawValue,
            message: "rerunning step \(runningStep.name) with feedback"
        )
        _ = try repository.appendEvent(
            todoID: detail.task.id,
            stepID: runningStep.id,
            eventType: "stage.status",
            payloadJSON: startPayload
        )

        do {
            let response: BunPluginRuntimeHost.StartSessionResponse
            let resumed: Bool
            if let existingSessionID = step.providerSessionID, !existingSessionID.isEmpty {
                response = try pluginRuntime.resumeSession(
                    pluginID: runningStep.pluginID,
                    todoID: detail.task.id,
                    stepID: runningStep.id,
                    providerSessionID: existingSessionID,
                    cwd: resolvedCWD,
                    mode: runningStep.executionMode,
                    model: runningStep.modelID,
                    prompt: feedback
                )
                resumed = true
            } else {
                let basePrompt = renderPrompt(
                    override: nil,
                    task: detail.task,
                    step: runningStep,
                    steps: detail.steps,
                    artifacts: detail.artifacts,
                    cwd: resolvedCWD,
                    projectRepoPath: projectRepoPath
                )
                let combinedPrompt = "\(basePrompt)\n\n[Feedback for Rerun]\n\(feedback)"
                response = try pluginRuntime.startSession(
                    pluginID: runningStep.pluginID,
                    todoID: detail.task.id,
                    stepID: runningStep.id,
                    cwd: resolvedCWD,
                    mode: runningStep.executionMode,
                    model: runningStep.modelID,
                    prompt: combinedPrompt
                )
                resumed = false
            }

            let boundStep = try repository.updateStep(
                id: runningStep.id,
                providerSessionID: .some(response.providerSessionID)
            )
            return StepRerunResult(
                task: updatedTask,
                step: boundStep,
                providerSessionID: response.providerSessionID,
                transportType: response.transportType,
                resumed: resumed
            )
        } catch {
            markStepStartFailure(todoID: detail.task.id, stepID: runningStep.id, error: error)
            throw error
        }
    }

    // MARK: - Task Completion & Worktree Cleanup

    public func completeTask(_ params: TaskCompleteParams) throws -> TaskCompleteResult {
        let task = try repository.task(id: params.todoID)
        let projectRepoPath = resolveProjectRepoPath(projectID: task.projectID)
        let workingDir = resolveWorkingDirectory(override: nil, task: task, projectRepoPath: projectRepoPath)
        let finalCommit = worktreeManager.currentCommit(at: workingDir)

        var worktreeCleaned = false
        let shouldCleanup = params.cleanupWorktree ?? true
        if shouldCleanup,
           let wtPath = task.worktreePath,
           !wtPath.isEmpty {
            let repoForRemoval = projectRepoPath ?? workingDir
            try worktreeManager.removeWorktree(repoPath: repoForRemoval, worktreePath: wtPath)
            worktreeCleaned = true
        }

        let updatedTask = try repository.updateTask(
            id: task.id,
            status: .done,
            finalCommit: .some(finalCommit),
            attentionState: TandockAttentionState.none
        )

        return TaskCompleteResult(
            task: updatedTask,
            finalCommit: finalCommit,
            worktreeCleaned: worktreeCleaned
        )
    }

    // MARK: - Private Helpers

    private func persistArtifact(
        todoID: String,
        stepID: String,
        name: String,
        content: String
    ) throws -> TandockTaskArtifact {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let finalName = safeName.isEmpty ? "artifact.md" : safeName
        let dir = paths.taskArtifactsDirectory(todoID: todoID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(finalName)
        try Data(content.utf8).write(to: fileURL, options: .atomic)

        let artifact = try repository.createArtifact(
            todoID: todoID,
            stepID: stepID,
            name: finalName,
            filePath: fileURL.path,
            contentText: content
        )

        let payload: JSONValue = .object([
            "type": .string("artifact.updated"),
            "name": .string(artifact.name),
            "kind": .string(artifact.name),
            "version": .number(Double(artifact.version)),
            "file_path": .string(artifact.filePath)
        ])
        if let data = try? JSONEncoder().encode(payload) {
            let json = String(decoding: data, as: UTF8.self)
            _ = try? repository.appendEvent(
                todoID: todoID,
                stepID: stepID,
                eventType: "artifact.updated",
                payloadJSON: json
            )
        }
        return artifact
    }

    private func extractLatestStepText(todoID: String, stepID: String, fallback: String) -> String {
        guard let events = try? repository.replayEvents(todoID: todoID, stepID: stepID, afterSeq: 0, limit: 5_000) else {
            return fallback
        }
        // Only take text.delta events emitted after the latest running stage.status for this step
        var startSeq: Int64 = 0
        for event in events where event.eventType == "stage.status" {
            if let data = event.payloadJSON.data(using: .utf8),
               let obj = try? JSONDecoder().decode(JSONValue.self, from: data),
               case let .object(dict) = obj,
               case let .string(status) = dict["status"],
               status == TandockStepStatus.running.rawValue {
                startSeq = event.seq
            }
        }

        var chunks: [String] = []
        for event in events where event.seq > startSeq && event.eventType == "text.delta" {
            if let data = event.payloadJSON.data(using: .utf8),
               let obj = try? JSONDecoder().decode(JSONValue.self, from: data),
               case let .object(dict) = obj {
                if case let .string(delta) = dict["delta"] {
                    chunks.append(delta)
                } else if case let .string(text) = dict["text"] {
                    chunks.append(text)
                }
            }
        }
        let combined = chunks.joined()
        return combined.isEmpty ? fallback : combined
    }

    private func checkReadOnlyGuard(todoID: String, step: TandockTaskStep, cwd: String) {
        stateLock.lock()
        let beforeStatus = readOnlyPreStatusByStepID.removeValue(forKey: step.id)
        stateLock.unlock()

        guard worktreeManager.isGitRepository(at: cwd) else { return }
        let afterStatus = worktreeManager.gitStatusPorcelain(at: cwd)
        let changed = !afterStatus.isEmpty && (beforeStatus == nil || afterStatus != beforeStatus)
        if changed {
            appendStageStatusBestEffort(
                todoID: todoID,
                stepID: step.id,
                status: "warning",
                message: "Read-only step '\(step.name)' detected unexpected git working tree changes:\n\(afterStatus)"
            )
        }
    }

    private func resolvePreviousArtifactContent(
        step: TandockTaskStep,
        steps: [TandockTaskStep],
        artifacts: [TandockTaskArtifact]
    ) -> String {
        let precedingStepIDs = Set(steps.filter { $0.stepIndex < step.stepIndex }.map(\.id))
        let candidates = artifacts.filter { artifact in
            guard let sid = artifact.stepID else { return false }
            return precedingStepIDs.contains(sid)
        }
        let target = (candidates.isEmpty ? artifacts : candidates)
            .max { lhs, rhs in
                if lhs.createdAtMilliseconds != rhs.createdAtMilliseconds {
                    return lhs.createdAtMilliseconds < rhs.createdAtMilliseconds
                }
                return lhs.version < rhs.version
            }
        return target.map(readArtifactText) ?? ""
    }

    private func replaceNamedArtifactPlaceholders(
        in template: String,
        artifacts: [TandockTaskArtifact]
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{artifact\.([A-Za-z0-9._-]+)\}\}"#) else {
            return template
        }
        let nsTemplate = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: nsTemplate.length))
        guard !matches.isEmpty else { return template }

        var result = template
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                  let fullRange = Range(match.range(at: 0), in: result),
                  let nameRange = Range(match.range(at: 1), in: result) else {
                continue
            }
            let name = String(result[nameRange])
            let latest = artifacts
                .filter { $0.name == name }
                .max { lhs, rhs in
                    if lhs.version != rhs.version { return lhs.version < rhs.version }
                    return lhs.createdAtMilliseconds < rhs.createdAtMilliseconds
                }
            let replacement = latest.map(readArtifactText) ?? ""
            result.replaceSubrange(fullRange, with: replacement)
        }
        return result
    }

    private func readArtifactText(_ artifact: TandockTaskArtifact) -> String {
        if let inline = artifact.contentText, !inline.isEmpty {
            return inline
        }
        if !artifact.filePath.isEmpty,
           let disk = try? String(contentsOfFile: artifact.filePath, encoding: .utf8) {
            return disk
        }
        return ""
    }

    private func resolveProjectRepoPath(projectID: String) -> String? {
        guard let projects = try? repository.listProjects(),
              let project = projects.first(where: { $0.id == projectID }),
              !project.repoPath.isEmpty else {
            return nil
        }
        return project.repoPath
    }

    private func resolveWorkingDirectory(
        override: String?,
        task: TandockTask,
        projectRepoPath: String?
    ) -> String {
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return override
        }
        if let worktree = task.worktreePath, !worktree.isEmpty {
            return worktree
        }
        if let projectRepoPath, !projectRepoPath.isEmpty, FileManager.default.fileExists(atPath: projectRepoPath) {
            return projectRepoPath
        }
        return FileManager.default.currentDirectoryPath
    }

    private func markStepStartFailure(todoID: String, stepID: String, error: Error) {
        _ = try? repository.updateStep(
            id: stepID,
            status: .failed,
            finishedAtMilliseconds: .some(Self.nowMilliseconds())
        )
        _ = try? repository.updateTask(id: todoID, attentionState: .failed)
        appendStageStatusBestEffort(
            todoID: todoID,
            stepID: stepID,
            status: TandockStepStatus.failed.rawValue,
            message: "failed to start plugin session: \(error.localizedDescription)"
        )
    }

    private func appendStageStatusBestEffort(todoID: String, stepID: String, status: String, message: String) {
        if let payload = try? Self.encodeStageStatusEvent(status: status, message: message) {
            _ = try? repository.appendEvent(
                todoID: todoID,
                stepID: stepID,
                eventType: "stage.status",
                payloadJSON: payload
            )
        }
    }

    public static func encodeStageStatusEvent(status: String, message: String) throws -> String {
        let payload: JSONValue = .object([
            "type": .string("stage.status"),
            "status": .string(status),
            "message": .string(message)
        ])
        let data = try JSONEncoder().encode(payload)
        return String(decoding: data, as: UTF8.self)
    }

    private static func nowMilliseconds() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }
}
