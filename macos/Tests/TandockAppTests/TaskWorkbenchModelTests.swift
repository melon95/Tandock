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
