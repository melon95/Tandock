import Foundation
import Testing
@testable import TandockApp
import TandockCore

@Suite("TaskWorkbenchModel & Event Stream", .serialized)
@MainActor
struct TaskWorkbenchModelTests {

    @Test("Event stream reducer coalesces streaming deltas, pairs tool call/result, resolves approval, extracts proof and PTY")
    func eventStreamReducerCoalescesDeltasPairsToolsAndExtractsProof() throws {
        var events: [TandockStepEvent] = []
        var seq: Int64 = 1

        func append(_ type: String, _ payload: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: payload)
            let json = String(decoding: data, as: UTF8.self)
            events.append(
                TandockStepEvent(
                    seq: seq,
                    todoID: "todo-1",
                    stepID: "step-1",
                    eventType: type,
                    payloadJSON: json,
                    createdAtMilliseconds: 1_700_000_000_000 + seq
                )
            )
            seq += 1
        }

        // 1. Contiguous thinking.delta -> 1 thinking block
        try append("thinking.delta", ["delta": "先检查"])
        try append("thinking.delta", ["delta": "鉴权逻辑"])

        // 2. 40 contiguous text.delta -> 1 coalesced text block
        for i in 0..<40 {
            try append("text.delta", ["delta": "chunk\(i) "])
        }

        // 3. tool.call + tool.result paired by call_id
        try append("tool.call", [
            "call_id": "call-42",
            "name": "edit_file",
            "summary": "更新 AuthService.swift",
            "input": ["path": "AuthService.swift"]
        ])
        try append("tool.result", [
            "call_id": "call-42",
            "ok": true,
            "summary": "+2 -1",
            "diff": "@@ -1,2 +1,3 @@\n-old\n+new\n+added"
        ])

        // 4. approval.request + subsequent stage.status resolution
        try append("approval.request", [
            "approval_id": "appr-7",
            "title": "运行测试",
            "command": "swift test",
            "risk": "medium"
        ])
        try append("stage.status", [
            "status": "running",
            "message": "approval appr-7 responded: allow_once"
        ])

        // 5. proof.recorded
        try append("proof.recorded", [
            "kind": "command",
            "command": "swift test",
            "exit_code": 0,
            "duration_ms": 1820,
            "excerpt": "Executed 105 tests, 0 failures"
        ])

        // 6. usage.updated
        try append("usage.updated", [
            "input_tokens": 1200,
            "output_tokens": 350,
            "cost_usd": 0.015
        ])

        // 7. Contiguous pty.output (base64)
        try append("pty.output", ["data_base64": Data("hello ".utf8).base64EncodedString()])
        try append("pty.output", ["data_base64": Data("world\n".utf8).base64EncodedString()])

        let reduction = TaskEventStreamReducer.reduce(events: events)

        // Expected 8 blocks total (not 50+ fragmented deltas)
        #expect(reduction.blocks.count == 8)

        if case let .thinking(_, _, content, _) = reduction.blocks[0] {
            #expect(content == "先检查鉴权逻辑")
        } else {
            Issue.record("Expected thinking block at index 0")
        }

        if case let .text(_, _, content, _) = reduction.blocks[1] {
            #expect(content.hasPrefix("chunk0 chunk1 "))
            #expect(content.hasSuffix("chunk39 "))
        } else {
            Issue.record("Expected coalesced text block at index 1")
        }

        if case let .toolCall(_, _, callID, name, _, _, result, _) = reduction.blocks[2] {
            #expect(callID == "call-42")
            #expect(name == "edit_file")
            #expect(result?.ok == true)
            #expect(result?.summary == "+2 -1")
            #expect(result?.diff?.contains("+added") == true)
        } else {
            Issue.record("Expected paired toolCall block at index 2")
        }

        if case let .approval(_, _, approvalID, _, command, risk, resolution, _) = reduction.blocks[3] {
            #expect(approvalID == "appr-7")
            #expect(command == "swift test")
            #expect(risk == "medium")
            #expect(resolution == .allowOnce)
        } else {
            Issue.record("Expected resolved approval block at index 3")
        }

        #expect(reduction.proofs.count == 1)
        #expect(reduction.proofs[0].command == "swift test")
        #expect(reduction.proofs[0].passed == true)
        #expect(reduction.proofs[0].durationMilliseconds == 1820)

        #expect(reduction.latestUsage?.inputTokens == 1200)
        #expect(reduction.latestUsage?.outputTokens == 350)

        if case let .ptyOutput(_, _, text, _) = reduction.blocks[7] {
            #expect(text == "hello world\n")
        } else {
            Issue.record("Expected coalesced ptyOutput block at index 7")
        }
    }

    @Test("TaskWorkbenchModel loads projects/tasks, groups & filters, creates tasks, appends steps, and replays proof events")
    func daemonBackedTasksGroupingFilteringAndStepAppend() async throws {
        let dataRoot = try makeTempDirectory(prefix: "td-m3-basic")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-m3-\(UUID().uuidString.prefix(8)).sock")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL)
        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        try seedProject(at: paths.databaseURL, id: "proj-alpha", name: "Alpha", repoPath: dataRoot.path)
        try seedProject(at: paths.databaseURL, id: "proj-beta", name: "Beta", repoPath: dataRoot.path)

        let server = try TandockDaemonServer(paths: paths, daemonVersion: "0.3.0-test")
        try server.start()
        defer { server.stop() }

        let model = TaskWorkbenchModel(
            dataRoot: dataRoot,
            socketPath: socketURL.path,
            autoLaunchDaemon: false
        )

        await model.refreshAll()
        #expect(model.connectionState.isConnected == true)
        #expect(model.projects.count == 2)

        // Create 4 tasks across 2 projects
        let attentionDetail = try #require(
            await model.createTask(projectID: "proj-alpha", title: "Need Approval Task", pluginID: "claude-code")
        )
        let doingDetail = try #require(
            await model.createTask(projectID: "proj-alpha", title: "Running Task", pluginID: "codex")
        )
        _ = try #require(
            await model.createTask(projectID: "proj-beta", title: "Pending Task", pluginID: "gemini")
        )
        let doneDetail = try #require(
            await model.createTask(projectID: "proj-beta", title: "Completed Task", pluginID: "claude-code")
        )

        // Dynamically append a second step to attentionDetail
        let appended = try #require(
            await model.appendStep(
                todoID: attentionDetail.task.id,
                name: "Gemini 审查",
                pluginID: "gemini",
                executionMode: .readOnly,
                promptTemplate: "Review {{task.title}}"
            )
        )
        #expect(appended.step.stepIndex == 1)
        #expect(model.steps(for: attentionDetail.task.id).count == 2)

        // Update lifecycle states & persist streaming + proof events via repository
        let repo = server.dispatcher.repository
        _ = try repo.updateTask(id: attentionDetail.task.id, status: .doing, attentionState: .approvalNeeded)
        _ = try repo.updateTask(id: doingDetail.task.id, status: .doing, attentionState: TandockAttentionState.none)
        _ = try repo.updateTask(id: doneDetail.task.id, status: .done, attentionState: TandockAttentionState.none)

        let stepID = attentionDetail.steps[0].id
        _ = try repo.appendEvent(todoID: attentionDetail.task.id, stepID: stepID, eventType: "text.delta", payloadJSON: #"{"delta":"Hello "}"#)
        _ = try repo.appendEvent(todoID: attentionDetail.task.id, stepID: stepID, eventType: "text.delta", payloadJSON: #"{"delta":"Tandock!"}"#)
        _ = try repo.appendEvent(
            todoID: attentionDetail.task.id,
            stepID: stepID,
            eventType: "proof.recorded",
            payloadJSON: #"{"kind":"command","command":"swift build","exit_code":0,"duration_ms":910,"excerpt":"Build complete!"}"#
        )

        await model.refreshAll()

        // Verify grouping & counts
        #expect(model.tasks.count == 4)
        #expect(model.attentionTaskCount == 1)
        #expect(model.inProgressTaskCount == 1)
        #expect(model.groupedTasks.map(\.group) == [.attention, .inProgress, .todo, .done])

        // Verify global filter
        model.globalFilter = .attention
        #expect(model.filteredTasks.map(\.id) == [attentionDetail.task.id])

        model.globalFilter = .inProgress
        #expect(model.filteredTasks.map(\.id) == [doingDetail.task.id])

        // Verify project filter
        model.globalFilter = .all
        model.selectedProjectID = "proj-beta"
        #expect(model.filteredTasks.count == 2)

        // Select task and verify incremental event replay + delta coalescing + proof extraction
        model.selectedProjectID = nil
        await model.selectTask(attentionDetail.task.id)
        model.selectStep(stepID)

        let textBlocks = model.eventBlocks.compactMap { block -> String? in
            if case let .text(_, _, content, _) = block { return content }
            return nil
        }
        #expect(textBlocks == ["Hello Tandock!"])
        #expect(model.taskProofs.count == 1)
        #expect(model.taskProofs[0].command == "swift build")
        #expect(model.taskProofs[0].passed == true)
    }

    @Test("End-to-end mock plugin start, streaming event coalescing, approval response, and disconnect/reconnect recovery")
    func endToEndMockPluginStartApprovalAndReconnect() async throws {
        let bunPath = try #require(
            TandockPluginRuntimeConfig.resolveBunExecutable(),
            "Bun executable must be installed to run mock plugin test"
        )
        let runtimeEntry = try #require(
            TandockPluginRuntimeConfig.resolveRuntimeEntry(),
            "plugin-runtime/src/index.ts must be locatable"
        )
        let repoRoot = runtimeEntry
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let mockAdapterScript = repoRoot
            .appendingPathComponent("plugin-runtime/tests/fixtures/mock-adapter.ts")
        #expect(FileManager.default.fileExists(atPath: mockAdapterScript.path))

        let dataRoot = try makeTempDirectory(prefix: "td-m3-e2e")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-m3e2e-\(UUID().uuidString.prefix(8)).sock")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL)

        let mockPluginDir = paths.pluginsDirectory.appendingPathComponent("mock-adapter", isDirectory: true)
        try FileManager.default.createDirectory(at: mockPluginDir, withIntermediateDirectories: true)
        let manifestJSON = """
        {
          "schema_version": 1,
          "id": "mock-adapter",
          "name": "Mock Adapter",
          "version": "1.0.0",
          "detect": {
            "binary": "\(bunPath)",
            "version_args": ["--version"]
          },
          "transport": {
            "type": "adapter_stdio",
            "command": ["bun", "run", "\(mockAdapterScript.path)"]
          },
          "capabilities": {
            "read_only_mode": true,
            "resume_session": true,
            "mid_run_steer": true
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: mockPluginDir.appendingPathComponent("plugin.json"))

        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        try seedProject(at: paths.databaseURL, id: "proj-e2e", name: "E2EProject", repoPath: dataRoot.path)

        let runtimeConfig = TandockPluginRuntimeConfig(
            bunExecutablePath: bunPath,
            runtimeEntryPath: runtimeEntry.path
        )
        var server: TandockDaemonServer? = try TandockDaemonServer(
            paths: paths,
            daemonVersion: "0.3.0-e2e",
            pluginRuntimeConfig: runtimeConfig
        )
        try server?.start()
        defer { server?.stop() }

        let model = TaskWorkbenchModel(
            dataRoot: dataRoot,
            socketPath: socketURL.path,
            autoLaunchDaemon: false
        )

        await model.refreshAll()
        #expect(model.connectionState.isConnected == true)
        #expect(model.plugins.contains { $0.id == "mock-adapter" })

        // Health check
        let health = await model.runPluginHealthCheck(pluginID: "mock-adapter")
        #expect(health.count == 1)
        #expect(health[0].healthy == true)

        // Create & start task that triggers approval.request
        let created = try #require(
            await model.createTask(
                projectID: "proj-e2e",
                title: "Verify M3 Approval Flow",
                description: "Run mock adapter",
                pluginID: "mock-adapter"
            )
        )
        let stepID = try #require(created.steps.first?.id)
        await model.selectTask(created.task.id)

        let started = try #require(
            await model.startTask(
                todoID: created.task.id,
                stepID: stepID,
                prompt: "Please APPROVE_ME for M3"
            )
        )
        #expect(!started.providerSessionID.isEmpty)

        // Poll until approval block arrives
        var pendingApprovalID: String?
        let approvalDeadline = Date().addingTimeInterval(5.0)
        while Date() < approvalDeadline {
            _ = await model.pollTaskEvents(todoID: created.task.id)
            for block in model.eventBlocks {
                if case let .approval(_, _, aid, _, _, _, resolution, _) = block, resolution == nil {
                    pendingApprovalID = aid
                    break
                }
            }
            if pendingApprovalID != nil { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let approvalID = try #require(pendingApprovalID, "Expected pending approval block in event stream")

        // Respond to approval
        let approved = try #require(
            await model.respondApproval(
                todoID: created.task.id,
                stepID: stepID,
                approvalID: approvalID,
                decision: .allowOnce
            )
        )
        #expect(approved.ok == true)

        // Poll until step finishes with passed
        var finished = false
        let finishDeadline = Date().addingTimeInterval(5.0)
        while Date() < finishDeadline {
            _ = await model.pollTaskEvents(todoID: created.task.id)
            if model.selectedStep?.status == .passed {
                finished = true
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(finished == true)

        // Verify approval block is now resolved and text block is present
        let hasResolvedApproval = model.eventBlocks.contains { block in
            if case let .approval(_, _, aid, _, _, _, resolution, _) = block {
                return aid == approvalID && resolution == .allowOnce
            }
            return false
        }
        #expect(hasResolvedApproval == true)

        let hasTextOutput = model.eventBlocks.contains { block in
            if case let .text(_, _, content, _) = block {
                return !content.isEmpty
            }
            return false
        }
        #expect(hasTextOutput == true)

        // Verify disconnect detection & reconnect recovery
        server?.stop()
        server = nil

        await model.refreshAll()
        #expect(model.connectionState.isConnected == false)

        let restarted = try TandockDaemonServer(
            paths: paths,
            daemonVersion: "0.3.0-e2e",
            pluginRuntimeConfig: runtimeConfig
        )
        try restarted.start()
        server = restarted

        await model.refreshAll()
        #expect(model.connectionState.isConnected == true)
        #expect(model.tasks.contains { $0.id == created.task.id })
    }

    @Test("Multi-task tabs with independent step memory, 3-column board with attention pinning, single CLI vs custom workflow creation, and workflow save/delete")
    func multiTaskTabsThreeColumnBoardAndCustomWorkflows() async throws {
        let dataRoot = try makeTempDirectory(prefix: "td-redesign-tabs")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-tabs-\(UUID().uuidString.prefix(8)).sock")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL)
        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        try seedProject(at: paths.databaseURL, id: "proj-main", name: "Tandock", repoPath: dataRoot.path)

        let server = try TandockDaemonServer(paths: paths, daemonVersion: "0.4.0-ui")
        try server.start()
        defer { server.stop() }

        let model = TaskWorkbenchModel(
            dataRoot: dataRoot,
            socketPath: socketURL.path,
            autoLaunchDaemon: false
        )
        await model.refreshAll()
        #expect(model.connectionState.isConnected == true)

        // 1. Save a custom multi-step workflow via TaskWorkbenchModel
        let customWorkflow = TandockWorkflowDefinition(
            id: "custom-two-stage",
            name: "自定义双段流",
            description: "Codex 规划 + Claude 实现",
            steps: [
                TandockWorkflowStepDefinition(
                    name: "架构规划",
                    plugin: "codex",
                    mode: .readOnly,
                    promptTemplate: "Plan {{task.title}}",
                    outputArtifact: "plan.md",
                    gateAfter: true
                ),
                TandockWorkflowStepDefinition(
                    name: "编码实现",
                    plugin: "claude-code",
                    mode: .workspaceWrite,
                    promptTemplate: "Implement {{prev.artifact}}"
                )
            ],
            source: .global
        )
        let savedWF = try #require(await model.saveWorkflow(customWorkflow))
        #expect(savedWF.id == "custom-two-stage")
        #expect(model.multiStepWorkflows.contains { $0.id == "custom-two-stage" })

        // 2. Create tasks via Single CLI vs Custom Workflow
        let singleCLITask = try #require(
            await model.createTask(
                projectID: "proj-main",
                title: "Single CLI Task",
                execution: .singlePlugin("codex"),
                startImmediately: false,
                openTab: false
            )
        )
        #expect(singleCLITask.steps.count == 1)
        #expect(singleCLITask.steps[0].pluginID == "codex")

        let workflowTaskA = try #require(
            await model.createTask(
                projectID: "proj-main",
                title: "Workflow Task A",
                execution: .workflow("custom-two-stage"),
                startImmediately: false,
                openTab: false
            )
        )
        #expect(workflowTaskA.steps.count == 2)
        #expect(workflowTaskA.steps[0].name == "架构规划")
        #expect(workflowTaskA.steps[1].name == "编码实现")

        let workflowTaskB = try #require(
            await model.createTask(
                projectID: "proj-main",
                title: "Workflow Task B",
                execution: .workflow("custom-two-stage"),
                startImmediately: false,
                openTab: false
            )
        )
        let doneTask = try #require(
            await model.createTask(
                projectID: "proj-main",
                title: "Done Task",
                execution: .singlePlugin("antigravity"),
                startImmediately: false,
                openTab: false
            )
        )

        // 3. Configure task states for 3-column board & attention pinning verification
        let repo = server.dispatcher.repository
        // singleCLITask stays .todo / .none
        // workflowTaskB is normal .doing / .none
        _ = try repo.updateTask(id: workflowTaskB.task.id, status: .doing, attentionState: TandockAttentionState.none)
        // workflowTaskA is .doing with .gateWaiting (must be pinned above normal doing)
        _ = try repo.updateTask(id: workflowTaskA.task.id, status: .doing, attentionState: .gateWaiting)
        // doneTask is .done
        _ = try repo.updateTask(id: doneTask.task.id, status: .done, attentionState: TandockAttentionState.none)

        await model.refreshAll()

        let todoCol = model.boardTasks(for: .todo)
        let doingCol = model.boardTasks(for: .doing)
        let doneCol = model.boardTasks(for: .done)

        #expect(todoCol.map(\.id) == [singleCLITask.task.id])
        #expect(doingCol.count == 2)
        // Attention item MUST be pinned first in "正在进行"
        #expect(doingCol[0].id == workflowTaskA.task.id)
        #expect(doingCol[1].id == workflowTaskB.task.id)
        #expect(doneCol.map(\.id) == [doneTask.task.id])

        // 4. Multi-task tab open, switch, independent per-tab step memory, and close
        #expect(model.activeTab == .board)
        #expect(model.openTabTaskIDs.isEmpty)

        await model.openTaskTab(workflowTaskA.task.id)
        #expect(model.openTabTaskIDs == [workflowTaskA.task.id])
        #expect(model.activeTab == .task(workflowTaskA.task.id))
        model.selectStep(workflowTaskA.steps[0].id)
        #expect(model.selectedStep?.id == workflowTaskA.steps[0].id)

        await model.openTaskTab(workflowTaskB.task.id)
        #expect(model.openTabTaskIDs == [workflowTaskA.task.id, workflowTaskB.task.id])
        #expect(model.activeTab == .task(workflowTaskB.task.id))
        model.selectStep(workflowTaskB.steps[1].id)
        #expect(model.selectedStep?.id == workflowTaskB.steps[1].id)

        // Switching back to Task A restores Task A's remembered step (step 0)
        await model.activateTaskTab(workflowTaskA.task.id)
        #expect(model.activeTab == .task(workflowTaskA.task.id))
        #expect(model.selectedStep?.id == workflowTaskA.steps[0].id)

        // Switching back to Task B restores Task B's remembered step (step 1)
        await model.activateTaskTab(workflowTaskB.task.id)
        #expect(model.selectedStep?.id == workflowTaskB.steps[1].id)

        // Switching to board preserves open tabs
        model.activateBoardTab()
        #expect(model.activeTab == .board)
        #expect(model.selectedTaskID == nil)
        #expect(model.openTabTaskIDs == [workflowTaskA.task.id, workflowTaskB.task.id])

        // Re-activate Task B and close it -> falls back to Task A
        await model.activateTaskTab(workflowTaskB.task.id)
        await model.closeTaskTab(workflowTaskB.task.id)
        #expect(model.openTabTaskIDs == [workflowTaskA.task.id])
        #expect(model.activeTab == .task(workflowTaskA.task.id))
        #expect(model.selectedStep?.id == workflowTaskA.steps[0].id)

        // Close last tab -> falls back to board
        await model.closeTaskTab(workflowTaskA.task.id)
        #expect(model.openTabTaskIDs.isEmpty)
        #expect(model.activeTab == .board)

        // 5. Delete custom workflow via TaskWorkbenchModel
        let deleted = await model.deleteWorkflow(id: "custom-two-stage")
        #expect(deleted == true)
        #expect(!model.workflows.contains { $0.id == "custom-two-stage" })
    }

    @Test("Quick Capture persistence, per-step custom_actions isolation, debounced artifact save, and keyboard shortcut routing")
    func quickCapturePersistenceCustomActionsIsolationArtifactDebounceAndShortcuts() async throws {
        let dataRoot = try makeTempDirectory(prefix: "td-ui-polish")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-polish-\(UUID().uuidString.prefix(8)).sock")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL)
        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        try seedProject(at: paths.databaseURL, id: "proj-ui", name: "UIProject", repoPath: dataRoot.path)

        let server = try TandockDaemonServer(paths: paths, daemonVersion: "0.4.1-ui")
        try server.start()
        defer { server.stop() }

        let model = TaskWorkbenchModel(
            dataRoot: dataRoot,
            socketPath: socketURL.path,
            autoLaunchDaemon: false,
            artifactSaveDebounceMilliseconds: 80
        )
        await model.refreshAll()
        #expect(model.connectionState.isConnected == true)

        // 1. Quick Capture persisted defaults survive tab switches
        model.quickCaptureExecutionTarget = .workflow("plan-implement-review")
        model.quickCaptureUseWorktree = true

        let taskA = try #require(
            await model.createTask(
                projectID: "proj-ui",
                title: "Task Alpha",
                description: "Detailed spec for {{task.description}}",
                execution: .singlePlugin("antigravity"),
                startImmediately: false,
                openTab: true
            )
        )
        let taskB = try #require(
            await model.createTask(
                projectID: "proj-ui",
                title: "Task Beta",
                execution: .singlePlugin("codex"),
                startImmediately: false,
                openTab: true
            )
        )
        #expect(taskA.task.description == "Detailed spec for {{task.description}}")
        #expect(model.quickCaptureExecutionTarget == .workflow("plan-implement-review"))
        #expect(model.quickCaptureUseWorktree == true)

        // 2. Per-step custom_actions state isolation
        let stepA = try #require(taskA.steps.first?.id)
        let stepB = try #require(taskB.steps.first?.id)
        model.setSelectedCustomActionOption(stepID: stepA, actionID: "model", value: "claude-opus-5-5-medium")
        model.setSelectedCustomActionOption(stepID: stepB, actionID: "model", value: "gemini-4-neon-high")
        model.setSelectedCustomActionOption(stepID: stepA, actionID: "effort", value: "high")

        #expect(model.selectedCustomActionOption(stepID: stepA, actionID: "model") == "claude-opus-5-5-medium")
        #expect(model.selectedCustomActionOption(stepID: stepB, actionID: "model") == "gemini-4-neon-high")
        #expect(model.selectedCustomActionOption(stepID: stepB, actionID: "effort", defaultOption: "medium") == "medium")
        #expect(model.resolvedModelOption(forStepID: stepA) == "claude-opus-5-5-medium")
        #expect(model.resolvedModelOption(forStepID: stepB) == "gemini-4-neon-high")

        // 3. Keyboard shortcut routing (⌘1-⌘9, ⌘W, ⌘N, ⌘⌥→)
        #expect(model.openTabTaskIDs == [taskA.task.id, taskB.task.id])
        #expect(model.activeTab == .task(taskB.task.id))

        let jumpedToBoard = await model.handleTabShortcut(number: 1)
        #expect(jumpedToBoard == true)
        #expect(model.activeTab == .board)

        // ⌘W on board must NOT close anything and returns false
        let closedOnBoard = await model.closeActiveTaskTabIfNeeded()
        #expect(closedOnBoard == false)
        #expect(model.openTabTaskIDs == [taskA.task.id, taskB.task.id])

        // ⌘2 -> Task A, ⌘3 -> Task B, ⌘4 -> out of range (false)
        #expect(await model.handleTabShortcut(number: 2) == true)
        #expect(model.activeTab == .task(taskA.task.id))
        #expect(await model.handleTabShortcut(number: 3) == true)
        #expect(model.activeTab == .task(taskB.task.id))
        #expect(await model.handleTabShortcut(number: 4) == false)

        // ⌘N -> switches back to board and bumps focus trigger
        let beforeFocusID = model.quickCaptureFocusRequestID
        model.requestQuickCaptureFocus()
        #expect(model.activeTab == .board)
        #expect(model.quickCaptureFocusRequestID == beforeFocusID + 1)

        // ⌘⌥→ -> toggles detail inspector
        #expect(model.detailInspectorVisible == true)
        model.toggleDetailInspector()
        #expect(model.detailInspectorVisible == false)
        model.toggleDetailInspector()
        #expect(model.detailInspectorVisible == true)

        // ⌘W on active task tab closes only that tab
        #expect(await model.handleTabShortcut(number: 3) == true)
        #expect(await model.closeActiveTaskTabIfNeeded() == true)
        #expect(model.openTabTaskIDs == [taskA.task.id])
        #expect(model.activeTab == .task(taskA.task.id))

        // 4. Artifact debounced async save coalesces rapid edits
        let artifactFile = dataRoot.appendingPathComponent("artifacts/plan.md")
        let artifact = TandockTaskArtifact(
            id: "art-debounce-1",
            todoID: taskA.task.id,
            stepID: stepA,
            name: "plan.md",
            version: 1,
            filePath: artifactFile.path,
            contentText: "v0",
            createdAtMilliseconds: 1_700_000_000_000
        )

        model.saveEditedArtifact(artifact, content: "draft 1")
        model.saveEditedArtifact(artifact, content: "draft 2")
        model.saveEditedArtifact(artifact, content: "final draft")
        #expect(model.editedArtifactDrafts[artifact.id] == "final draft")
        #expect(model.artifactSaveStateByID[artifact.id] == .saving)

        // Wait past 80ms debounce window
        try? await Task.sleep(nanoseconds: 180_000_000)
        #expect(model.artifactSaveStateByID[artifact.id] == .saved)
        let savedText = try String(contentsOf: artifactFile, encoding: .utf8)
        #expect(savedText == "final draft")

        // 5. Event stream revision bumps on in-place streaming delta growth
        let repo = server.dispatcher.repository
        await model.activateTaskTab(taskA.task.id)
        let revBefore = model.eventStreamRevision
        _ = try repo.appendEvent(todoID: taskA.task.id, stepID: stepA, eventType: "text.delta", payloadJSON: #"{"delta":"part1 "}"#)
        _ = await model.pollTaskEvents(todoID: taskA.task.id)
        let revAfterFirst = model.eventStreamRevision
        let blockCountAfterFirst = model.eventBlocks.count
        #expect(revAfterFirst > revBefore)

        _ = try repo.appendEvent(todoID: taskA.task.id, stepID: stepA, eventType: "text.delta", payloadJSON: #"{"delta":"part2"}"#)
        _ = await model.pollTaskEvents(todoID: taskA.task.id)
        #expect(model.eventBlocks.count == blockCountAfterFirst)
        #expect(model.eventStreamRevision > revAfterFirst)
    }

    // MARK: - Helpers

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func seedProject(at databaseURL: URL, id: String, name: String, repoPath: String) throws {
        let db = try SQLiteConnection(path: databaseURL.path)
        let escapedID = id.replacingOccurrences(of: "'", with: "''")
        let escapedName = name.replacingOccurrences(of: "'", with: "''")
        let escapedPath = repoPath.replacingOccurrences(of: "'", with: "''")
        try db.execute(
            """
            INSERT INTO projects (id, name, repo_path, created_at, isolate_sessions)
            VALUES ('\(escapedID)', '\(escapedName)', '\(escapedPath)', 1700000000000, 0)
            """
        )
    }
}
