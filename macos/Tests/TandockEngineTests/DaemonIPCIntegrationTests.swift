import Darwin
import Foundation
import Testing
@testable import TandockEngine

@Suite("Daemon Unix Socket JSON-RPC integration", .serialized)
struct DaemonIPCIntegrationTests {
    @Test("End-to-end JSON-RPC over Unix Domain Socket covers all M1 RPC methods, errors, permissions, and shutdown cleanup")
    func endToEndDaemonRPC() throws {
        let dataRoot = try makeTempDirectory(prefix: "td-root")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        // Keep socket path short (< 104 bytes on macOS)
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-\(shortID).sock")
        let pidURL = dataRoot.appendingPathComponent("run/tandockd.pid")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL, pidFileURL: pidURL)

        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        try seedProject(at: paths.databaseURL, id: "proj-e2e", name: "Tandock", repoPath: "/tmp/tandock-e2e")

        let server = try TandockDaemonServer(paths: paths, daemonVersion: "0.1.0-test")
        try server.start()
        defer { server.stop() }

        // Verify socket permissions (0600) and PID metadata file
        let attrs = try FileManager.default.attributesOfItem(atPath: socketURL.path)
        let posixPerms = try #require(attrs[.posixPermissions] as? Int)
        #expect((posixPerms & 0o777) == 0o600)

        let pidMeta = try TandockDaemonPIDMetadata.read(from: pidURL)
        #expect(pidMeta.pid == getpid())
        #expect(pidMeta.protocolVersion == TandockDaemonProtocol.protocolVersion)
        #expect(pidMeta.daemonVersion == "0.1.0-test")
        #expect(pidMeta.socketPath == socketURL.path)
        #expect(TandockDaemonPIDMetadata.isProcessAlive(pidMeta.pid))

        let client = TandockDaemonClient(paths: paths)

        // 1. daemon.ping
        let ping = try client.ping()
        #expect(ping.ok == true)
        #expect(ping.protocolVersion == TandockDaemonProtocol.protocolVersion)
        #expect(ping.daemonVersion == "0.1.0-test")
        #expect(ping.pid == getpid())

        // 2. daemon.status
        let statusBefore = try client.status()
        #expect(statusBefore.totalProjects == 1)
        #expect(statusBefore.totalTasks == 0)
        #expect(statusBefore.socketPath == socketURL.path)
        #expect(statusBefore.databasePath == paths.databaseURL.path)

        // 3. project.list
        let projects = try client.listProjects()
        #expect(projects.count == 1)
        #expect(projects[0].id == "proj-e2e")
        #expect(projects[0].name == "Tandock")

        // 4. task.create (with initial step)
        let created = try client.createTask(
            TaskCreateParams(
                projectID: "proj-e2e",
                title: "Build M1 daemon",
                description: "Unix socket + JSON-RPC 2.0",
                workflowID: "single-step",
                initialSteps: [
                    TandockTaskStepDraft(
                        name: "Plan",
                        pluginID: "codex",
                        executionMode: .readOnly,
                        outputArtifact: "plan.md",
                        gateAfter: true
                    )
                ]
            )
        )
        #expect(created.task.projectID == "proj-e2e")
        #expect(created.task.title == "Build M1 daemon")
        #expect(created.steps.count == 1)
        #expect(created.steps[0].stepIndex == 0)

        // 5. task.list
        let tasks = try client.listTasks(projectID: "proj-e2e", status: .todo)
        #expect(tasks.count == 1)
        #expect(tasks[0].id == created.task.id)

        // 6. step.append
        let appended = try client.appendStep(
            StepAppendParams(
                todoID: created.task.id,
                name: "Review",
                pluginID: "gemini",
                executionMode: .readOnly,
                outputArtifact: "review.md"
            )
        )
        #expect(appended.step.stepIndex == 1)
        #expect(appended.step.pluginID == "gemini")
        #expect(appended.event.eventType == "stage.status")
        #expect(appended.event.stepID == appended.step.id)

        // 7. task.get
        let detail = try client.getTask(todoID: created.task.id)
        #expect(detail.task.id == created.task.id)
        #expect(detail.steps.map(\.name) == ["Plan", "Review"])

        // 8. events.replay (full + incremental after_seq + step filter)
        let fullReplay = try client.replayEvents(todoID: created.task.id, afterSeq: 0)
        #expect(fullReplay.events.count == 2)
        #expect(fullReplay.lastSeq == appended.event.seq)

        let incrementalReplay = try client.replayEvents(
            todoID: created.task.id,
            afterSeq: fullReplay.events[0].seq
        )
        #expect(incrementalReplay.events.count == 1)
        #expect(incrementalReplay.events[0].id == appended.event.id)

        let filteredReplay = try client.replayEvents(
            todoID: created.task.id,
            stepID: appended.step.id,
            afterSeq: 0
        )
        #expect(filteredReplay.events.count == 1)
        #expect(filteredReplay.events[0].stepID == appended.step.id)

        // 9. Error responses
        let unknownMethod = try client.callRaw(method: "nonexistent.method")
        #expect(unknownMethod.error?.code == JSONRPCError.methodNotFound)

        let malformed = try client.sendRawLine("{not-valid-json")
        #expect(malformed.error?.code == JSONRPCError.parseError)

        do {
            _ = try client.getTask(todoID: "missing-task-id")
            Issue.record("Expected task.get to fail for missing task ID")
        } catch let error as JSONRPCError {
            #expect(error.code == JSONRPCError.notFound)
        }

        // 10. Concurrent client requests
        let errorBox = ConcurrentErrorBox()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do {
                let res = try client.ping()
                if !res.ok {
                    errorBox.append(TandockDaemonTransportError.invalidResponse("ping not ok"))
                }
            } catch {
                errorBox.append(error)
            }
        }
        #expect(errorBox.errors.isEmpty)

        // 11. Graceful stop removes socket and PID files
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
        #expect(!FileManager.default.fileExists(atPath: pidURL.path))
    }
}

private final class ConcurrentErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Error] = []

    var errors: [Error] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ error: Error) {
        lock.lock()
        storage.append(error)
        lock.unlock()
    }
}
