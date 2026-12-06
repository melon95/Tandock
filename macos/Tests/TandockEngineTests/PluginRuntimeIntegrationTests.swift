import Darwin
import Foundation
import Testing
@testable import TandockEngine

@Suite("Swift Daemon + Resident Bun Plugin Runtime integration", .serialized)
struct PluginRuntimeIntegrationTests {
    @Test("Real tandockd spawns resident Bun runtime, executes mock plugin flow with approval, replays events, and exits cleanly without orphan")
    func endToEndResidentBunPluginRuntime() throws {
        let bunPath = try #require(
            TandockPluginRuntimeConfig.resolveBunExecutable(),
            "Bun executable must be installed to run M2 integration test"
        )
        let runtimeEntry = try #require(
            TandockPluginRuntimeConfig.resolveRuntimeEntry(),
            "plugin-runtime/src/index.ts must be locatable from repo"
        )
        let repoRoot = runtimeEntry
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let mockAdapterScript = repoRoot
            .appendingPathComponent("plugin-runtime/tests/fixtures/mock-adapter.ts")
        #expect(FileManager.default.fileExists(atPath: mockAdapterScript.path))

        let dataRoot = try makeTempDirectory(prefix: "td-m2-root")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-m2-\(shortID).sock")
        let pidURL = dataRoot.appendingPathComponent("run/tandockd.pid")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL, pidFileURL: pidURL)

        // Stage a mock adapter plugin in the daemon's user plugins directory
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
        try seedProject(at: paths.databaseURL, id: "proj-m2", name: "TandockM2", repoPath: dataRoot.path)

        let server = try TandockDaemonServer(
            paths: paths,
            daemonVersion: "0.2.0-test",
            pluginRuntimeConfig: TandockPluginRuntimeConfig(
                bunExecutablePath: bunPath,
                runtimeEntryPath: runtimeEntry.path
            )
        )
        try server.start()
        defer { server.stop() }

        let client = TandockDaemonClient(paths: paths, timeoutSeconds: 15)

        // 1. plugin.list (lazily spawns the single resident Bun runtime)
        let listed = try client.listPlugins()
        let pluginIDs = listed.plugins.map(\.id)
        #expect(pluginIDs.contains("antigravity"))
        #expect(pluginIDs.contains("claude-code"))
        #expect(pluginIDs.contains("codex"))
        #expect(pluginIDs.contains("mock-adapter"))

        let bunPID = try #require(server.dispatcher.pluginRuntime.runtimeProcessID)
        #expect(TandockDaemonPIDMetadata.isProcessAlive(bunPID))

        // 2. plugin.healthCheck
        let health = try client.healthCheckPlugins(pluginID: "mock-adapter")
        #expect(health.results.count == 1)
        #expect(health.results[0].pluginID == "mock-adapter")
        #expect(health.results[0].healthy == true)
        #expect(health.results[0].version?.isEmpty == false)
        // Confirm still the exact same resident Bun process
        #expect(server.dispatcher.pluginRuntime.runtimeProcessID == bunPID)

        // 3. plugin.reload picks up a newly added user plugin
        let extraDir = paths.pluginsDirectory.appendingPathComponent("hot-pty", isDirectory: true)
        try FileManager.default.createDirectory(at: extraDir, withIntermediateDirectories: true)
        let extraManifest = """
        {
          "schema_version": 1,
          "id": "hot-pty",
          "name": "Hot Reload PTY",
          "version": "0.1.0",
          "transport": {
            "type": "pty",
            "command": ["/bin/echo", "hello"]
          }
        }
        """
        try Data(extraManifest.utf8).write(to: extraDir.appendingPathComponent("plugin.json"))
        let reloaded = try client.reloadPlugins()
        #expect(reloaded.plugins.map(\.id).contains("hot-pty"))

        // 4. task.create + task.start with mock-adapter (triggers approval.request)
        let created = try client.createTask(
            TaskCreateParams(
                projectID: "proj-m2",
                title: "Verify M2 Bun Runtime",
                description: "Run mock adapter end-to-end",
                initialSteps: [
                    TandockTaskStepDraft(
                        name: "Execute Mock",
                        pluginID: "mock-adapter",
                        executionMode: .workspaceWrite,
                        promptTemplate: "Please APPROVE_ME for {{task.title}}"
                    )
                ]
            )
        )
        let stepID = created.steps[0].id

        let started = try client.startTask(TaskStartParams(todoID: created.task.id, stepID: stepID))
        #expect(started.task.status == .doing)
        #expect(started.step.status == .running)
        #expect(!started.providerSessionID.isEmpty)
        #expect(started.transportType == "adapter_stdio")

        // Wait for approval.request event to be persisted and step to enter waiting_approval
        var approvalID: String?
        let approvalDeadline = Date().addingTimeInterval(5.0)
        while Date() < approvalDeadline {
            let replay = try client.replayEvents(todoID: created.task.id, stepID: stepID, afterSeq: 0)
            if let reqEvent = replay.events.first(where: { $0.eventType == "approval.request" }),
               let payload = try? JSONDecoder().decode(JSONValue.self, from: Data(reqEvent.payloadJSON.utf8)),
               case let .object(dict) = payload,
               case let .string(aid) = dict["approval_id"] {
                approvalID = aid
                break
            }
            usleep(30_000)
        }
        let resolvedApprovalID = try #require(approvalID, "Expected approval.request event")

        let waitingDetail = try client.getTask(todoID: created.task.id)
        #expect(waitingDetail.steps[0].status == .waitingApproval)
        #expect(waitingDetail.task.attentionState == .approvalNeeded)

        // 5. approval.respond allows execution to complete
        let approved = try client.respondApproval(
            ApprovalRespondParams(
                todoID: created.task.id,
                stepID: stepID,
                approvalID: resolvedApprovalID,
                decision: .allowOnce
            )
        )
        #expect(approved.ok == true)

        // Wait for step to reach passed
        var finalStepStatus: TandockStepStatus = .running
        let finishDeadline = Date().addingTimeInterval(5.0)
        while Date() < finishDeadline {
            let detail = try client.getTask(todoID: created.task.id)
            if let step = detail.steps.first(where: { $0.id == stepID }) {
                finalStepStatus = step.status
                if step.status == .passed || step.status == .failed {
                    break
                }
            }
            usleep(30_000)
        }
        #expect(finalStepStatus == .passed)

        // 6. Verify full persisted event stream via events.replay
        let replay = try client.replayEvents(todoID: created.task.id, stepID: stepID, afterSeq: 0)
        let eventTypes = replay.events.map(\.eventType)
        #expect(eventTypes.contains("stage.status"))
        #expect(eventTypes.contains("thinking.delta"))
        #expect(eventTypes.contains("tool.call"))
        #expect(eventTypes.contains("tool.result"))
        #expect(eventTypes.contains("approval.request"))
        #expect(eventTypes.contains("text.delta"))
        #expect(eventTypes.contains("usage.updated"))

        // 7. step.sendMessage follow-up steer
        let beforeSeq = replay.lastSeq
        let steer = try client.sendStepMessage(
            StepSendMessageParams(
                todoID: created.task.id,
                stepID: stepID,
                prompt: "Second turn steer"
            )
        )
        #expect(steer.ok == true)

        var sawSecondTurnText = false
        let steerDeadline = Date().addingTimeInterval(5.0)
        while Date() < steerDeadline {
            let inc = try client.replayEvents(todoID: created.task.id, stepID: stepID, afterSeq: beforeSeq)
            if inc.events.contains(where: { $0.eventType == "text.delta" && $0.payloadJSON.contains("Second turn steer") }) {
                sawSecondTurnText = true
                break
            }
            usleep(30_000)
        }
        #expect(sawSecondTurnText == true)

        // 8. Stop daemon server and verify resident Bun subprocess exited cleanly (no orphan)
        server.stop()
        #expect(server.dispatcher.pluginRuntime.runtimeProcessID == nil)

        // Wait briefly for OS process table cleanup
        var aliveAfterStop = true
        let exitDeadline = Date().addingTimeInterval(2.0)
        while Date() < exitDeadline {
            if !TandockDaemonPIDMetadata.isProcessAlive(bunPID) {
                aliveAfterStop = false
                break
            }
            usleep(30_000)
        }
        #expect(aliveAfterStop == false, "Resident Bun runtime process (pid=\(bunPID)) should exit when tandockd stops")
    }
}
