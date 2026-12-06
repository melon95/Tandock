import Foundation
import Testing
@testable import TandockEngine

@Suite("Database migration and Task repository", .serialized)
struct DatabaseMigrationAndRepositoryTests {
    @Test("Legacy 9-column project_todos database migrates idempotently without losing data")
    func legacyIdempotentMigration() throws {
        let root = try makeTempDirectory(prefix: "tandock-migrate")
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("ycode.db")

        // Create a legacy database with only the original 9 columns on project_todos
        do {
            let legacy = try SQLiteConnection(path: dbURL.path)
            try legacy.execute(LegacyMigrationService.currentSchemaSQL)
            try legacy.execute("""
                INSERT INTO projects (id, name, repo_path, created_at, isolate_sessions)
                VALUES ('p1', 'Tandock', '/tmp/tandock', 1700000000000, 0);
                """)
            try legacy.execute("""
                INSERT INTO project_todos (id, project_id, title, status, sort_order, created_at, updated_at, started_at, done_at)
                VALUES ('t1', 'p1', 'Legacy todo item', 'doing', 0, 1700000001000, 1700000002000, 1700000001500, NULL);
                """)
            let beforeColumns = try legacy.columns(in: "project_todos")
            #expect(!beforeColumns.contains("description"))
            #expect(!beforeColumns.contains("attention_state"))
            #expect(try !legacy.tableExists("task_steps"))
            #expect(try !legacy.tableExists("task_artifacts"))
            #expect(try !legacy.tableExists("step_events"))
        }

        // Run migration twice to prove idempotency
        try TandockNativeDatabase.prepare(at: dbURL)
        try TandockNativeDatabase.prepare(at: dbURL)

        let conn = try SQLiteConnection(path: dbURL.path, readOnly: true)
        let columns = try conn.columns(in: "project_todos")
        for required in ["description", "workflow_id", "worktree_path", "branch_name", "base_commit", "final_commit", "attention_state"] {
            #expect(columns.contains(required), "Missing column \(required) on project_todos")
        }
        #expect(try conn.tableExists("task_steps"))
        #expect(try conn.tableExists("task_artifacts"))
        #expect(try conn.tableExists("step_events"))

        // Verify legacy data is intact via both TandockTaskRepository and legacy TandockTodoRepository
        let taskRepo = try TandockTaskRepository(databaseURL: dbURL)
        let migratedTask = try taskRepo.task(id: "t1")
        #expect(migratedTask.title == "Legacy todo item")
        #expect(migratedTask.status == .doing)
        #expect(migratedTask.description == "")
        #expect(migratedTask.attentionState == .none)
        #expect(migratedTask.startedAtMilliseconds == 1700000001500)
        #expect(migratedTask.doneAtMilliseconds == nil)

        let legacyTodoRepo = try TandockTodoRepository(databaseURL: dbURL)
        let legacyList = try legacyTodoRepo.list(projectID: "p1")
        #expect(legacyList.count == 1)
        #expect(legacyList[0].id == "t1")
        #expect(legacyList[0].title == "Legacy todo item")
    }

    @Test("Task, Step, Artifact, and Event CRUD with versioning, replay, and cascade delete")
    func repositoryFullLifecycle() throws {
        let root = try makeTempDirectory(prefix: "tandock-repo")
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("ycode.db")
        try TandockNativeDatabase.prepare(at: dbURL)
        try seedProject(at: dbURL, id: "proj-1", name: "Alpha", repoPath: "/tmp/alpha")

        let repo = try TandockTaskRepository(databaseURL: dbURL)

        // Create task with initial step
        let created = try repo.createTask(
            projectID: "proj-1",
            title: "Implement M1 daemon",
            description: "Build headless engine and Unix socket RPC",
            workflowID: "plan-code-review",
            worktreePath: "/tmp/wt/m1",
            branchName: "tandock/m1",
            baseCommit: "abc123",
            initialSteps: [
                TandockTaskStepDraft(
                    name: "Plan",
                    pluginID: "codex",
                    modelID: "gpt-5",
                    executionMode: .readOnly,
                    promptTemplate: "Plan {{task.title}}",
                    outputArtifact: "plan.md",
                    gateAfter: true,
                    maxAttempts: 2
                )
            ]
        )
        #expect(created.task.title == "Implement M1 daemon")
        #expect(created.task.description == "Build headless engine and Unix socket RPC")
        #expect(created.task.workflowID == "plan-code-review")
        #expect(created.task.branchName == "tandock/m1")
        #expect(created.steps.count == 1)
        #expect(created.steps[0].stepIndex == 0)
        #expect(created.steps[0].gateAfter == true)

        // Update task status and attention state
        let updatedTask = try repo.updateTask(
            id: created.task.id,
            status: .doing,
            finalCommit: .some("def456"),
            attentionState: .gateWaiting
        )
        #expect(updatedTask.status == .doing)
        #expect(updatedTask.startedAtMilliseconds != nil)
        #expect(updatedTask.attentionState == .gateWaiting)
        #expect(updatedTask.finalCommit == "def456")

        // Verify project summary counts reflect doing + pending attention
        let projects = try repo.listProjects()
        #expect(projects.count == 1)
        #expect(projects[0].todoCount == 1)
        #expect(projects[0].doingCount == 1)
        #expect(projects[0].pendingAttentionCount == 1)

        // Append second step dynamically
        let step2 = try repo.appendStep(
            todoID: created.task.id,
            draft: TandockTaskStepDraft(
                name: "Implement",
                pluginID: "claude-code",
                executionMode: .workspaceWrite
            )
        )
        #expect(step2.stepIndex == 1)
        #expect(step2.status == .pending)

        let runningStep2 = try repo.updateStep(
            id: step2.id,
            status: .running,
            providerSessionID: .some("sess-xyz"),
            attemptCount: 1,
            startedAtMilliseconds: .some(1700001000000)
        )
        #expect(runningStep2.status == .running)
        #expect(runningStep2.providerSessionID == "sess-xyz")
        #expect(runningStep2.attemptCount == 1)

        let counts = try repo.counts()
        #expect(counts.totalProjects == 1)
        #expect(counts.totalTasks == 1)
        #expect(counts.runningTasks == 1)
        #expect(counts.runningSteps == 1)

        // Create versioned artifacts
        let art1 = try repo.createArtifact(
            todoID: created.task.id,
            stepID: created.steps[0].id,
            name: "plan.md",
            filePath: "/tmp/tasks/\(created.task.id)/plan-v1.md",
            contentText: "# Plan v1"
        )
        let art2 = try repo.createArtifact(
            todoID: created.task.id,
            stepID: created.steps[0].id,
            name: "plan.md",
            filePath: "/tmp/tasks/\(created.task.id)/plan-v2.md",
            contentText: "# Plan v2"
        )
        #expect(art1.version == 1)
        #expect(art2.version == 2)
        #expect(try repo.listArtifacts(todoID: created.task.id).count == 2)

        // Append events and test replay with afterSeq and stepID filter
        let ev1 = try repo.appendEvent(
            todoID: created.task.id,
            stepID: created.steps[0].id,
            eventType: "text.delta",
            payloadJSON: "{\"delta\":\"hello\"}"
        )
        let ev2 = try repo.appendEvent(
            todoID: created.task.id,
            stepID: step2.id,
            eventType: "tool.call",
            payloadJSON: "{\"name\":\"edit_file\"}"
        )
        let ev3 = try repo.appendEvent(
            todoID: created.task.id,
            stepID: step2.id,
            eventType: "tool.result",
            payloadJSON: "{\"ok\":true}"
        )
        #expect(ev1.seq < ev2.seq && ev2.seq < ev3.seq)

        let allEvents = try repo.replayEvents(todoID: created.task.id, afterSeq: 0)
        #expect(allEvents.map(\.seq) == [ev1.seq, ev2.seq, ev3.seq])

        let incremental = try repo.replayEvents(todoID: created.task.id, afterSeq: ev1.seq)
        #expect(incremental.map(\.seq) == [ev2.seq, ev3.seq])

        let step2Only = try repo.replayEvents(todoID: created.task.id, stepID: step2.id, afterSeq: 0, limit: 1)
        #expect(step2Only.map(\.seq) == [ev2.seq])

        // Delete task and confirm cascade deletes steps, artifacts, and events
        try repo.deleteTask(id: created.task.id)
        #expect(throws: TandockTaskError.taskNotFound(created.task.id)) {
            _ = try repo.task(id: created.task.id)
        }
        let conn = try SQLiteConnection(path: dbURL.path, readOnly: true)
        #expect(try conn.scalarInt("SELECT COUNT(*) FROM task_steps") == 0)
        #expect(try conn.scalarInt("SELECT COUNT(*) FROM task_artifacts") == 0)
        #expect(try conn.scalarInt("SELECT COUNT(*) FROM step_events") == 0)
    }
}

func makeTempDirectory(prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func seedProject(at databaseURL: URL, id: String, name: String, repoPath: String) throws {
    let conn = try SQLiteConnection(path: databaseURL.path)
    try conn.execute(
        "INSERT INTO projects (id, name, repo_path, created_at, isolate_sessions) VALUES (?, ?, ?, ?, 0)",
        bindings: [.text(id), .text(name), .text(repoPath), .integer(1700000000000)]
    )
}
