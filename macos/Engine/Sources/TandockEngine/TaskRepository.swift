import Foundation

public final class TandockTaskRepository: @unchecked Sendable {
    private let database: SQLiteConnection
    private let lock = NSRecursiveLock()

    public init(databaseURL: URL) throws {
        try TandockNativeDatabase.prepare(at: databaseURL)
        database = try SQLiteConnection(path: databaseURL.path)
        try database.execute("PRAGMA foreign_keys=ON")
        try database.execute("PRAGMA journal_mode=WAL")
    }

    // MARK: - Projects & Counts

    public func listProjects() throws -> [TandockDaemonProjectSummary] {
        try locked {
            let hasOrderTable = try database.tableExists("native_project_order")
            let sql: String
            if hasOrderTable {
                sql = """
                    SELECT p.id, p.name, p.repo_path, p.created_at, p.isolate_sessions,
                           (SELECT COUNT(*) FROM project_todos t WHERE t.project_id = p.id),
                           (SELECT COUNT(*) FROM project_todos t WHERE t.project_id = p.id AND t.status = 'doing'),
                           (SELECT COUNT(*) FROM project_todos t WHERE t.project_id = p.id AND t.attention_state != 'none' AND t.status != 'done')
                    FROM projects p
                    LEFT JOIN native_project_order o ON o.project_id = p.id
                    ORDER BY CASE WHEN o.sort_order IS NULL THEN 1 ELSE 0 END,
                             o.sort_order ASC, p.created_at DESC, p.id ASC
                    """
            } else {
                sql = """
                    SELECT p.id, p.name, p.repo_path, p.created_at, p.isolate_sessions,
                           (SELECT COUNT(*) FROM project_todos t WHERE t.project_id = p.id),
                           (SELECT COUNT(*) FROM project_todos t WHERE t.project_id = p.id AND t.status = 'doing'),
                           (SELECT COUNT(*) FROM project_todos t WHERE t.project_id = p.id AND t.attention_state != 'none' AND t.status != 'done')
                    FROM projects p
                    ORDER BY p.created_at DESC, p.id ASC
                    """
            }
            return try database.query(sql) { row in
                TandockDaemonProjectSummary(
                    id: sqliteString(row, column: 0) ?? "",
                    name: sqliteString(row, column: 1) ?? "",
                    repoPath: sqliteString(row, column: 2) ?? "",
                    createdAtMilliseconds: sqliteInt(row, column: 3) ?? 0,
                    isolateSessions: (sqliteInt(row, column: 4) ?? 0) != 0,
                    todoCount: Int(sqliteInt(row, column: 5) ?? 0),
                    doingCount: Int(sqliteInt(row, column: 6) ?? 0),
                    pendingAttentionCount: Int(sqliteInt(row, column: 7) ?? 0)
                )
            }
        }
    }

    public func counts() throws -> TandockDaemonCounts {
        try locked {
            let totalProjects = try database.scalarInt("SELECT COUNT(*) FROM projects")
            let totalTasks = try database.scalarInt("SELECT COUNT(*) FROM project_todos")
            let runningTasks = try database.scalarInt("SELECT COUNT(*) FROM project_todos WHERE status = 'doing'")
            let runningSteps = try database.scalarInt("SELECT COUNT(*) FROM task_steps WHERE status = 'running'")
            return TandockDaemonCounts(
                totalProjects: totalProjects,
                totalTasks: totalTasks,
                runningTasks: runningTasks,
                runningSteps: runningSteps
            )
        }
    }

    // MARK: - Tasks

    public func listTasks(
        projectID: String? = nil,
        status: TandockTodoStatus? = nil
    ) throws -> [TandockTask] {
        try locked {
            if let projectID {
                guard try projectExists(projectID) else { throw TandockTaskError.projectNotFound(projectID) }
            }
            var conditions: [String] = []
            var bindings: [SQLiteBinding] = []
            if let projectID {
                conditions.append("project_id = ?")
                bindings.append(.text(projectID))
            }
            if let status {
                conditions.append("status = ?")
                bindings.append(.text(status.rawValue))
            }
            let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
            return try database.query("""
                SELECT \(Self.taskColumnsSQL)
                FROM project_todos
                \(whereClause)
                ORDER BY sort_order ASC, created_at ASC, id ASC
                """, bindings: bindings, map: Self.task)
        }
    }

    public func task(id: String) throws -> TandockTask {
        try locked {
            try fetchTask(id: id)
        }
    }

    public func taskDetail(id: String) throws -> TandockTaskDetail {
        try locked {
            let item = try fetchTask(id: id)
            let steps = try fetchSteps(todoID: id)
            let artifacts = try fetchArtifacts(todoID: id, stepID: nil)
            return TandockTaskDetail(task: item, steps: steps, artifacts: artifacts)
        }
    }

    @discardableResult
    public func createTask(
        projectID: String,
        title: String,
        description: String = "",
        workflowID: String? = nil,
        worktreePath: String? = nil,
        branchName: String? = nil,
        baseCommit: String? = nil,
        initialSteps: [TandockTaskStepDraft] = []
    ) throws -> TandockTaskDetail {
        let validatedTitle = try validateNonEmpty(title, error: .emptyTitle)
        for draft in initialSteps {
            _ = try validateNonEmpty(draft.name, error: .emptyField("step.name"))
            _ = try validateNonEmpty(draft.pluginID, error: .emptyField("step.plugin_id"))
        }

        let detail = try transaction { () throws -> TandockTaskDetail in
            guard try projectExists(projectID) else { throw TandockTaskError.projectNotFound(projectID) }
            let nextOrder = try database.scalarInt(
                "SELECT COALESCE(MAX(sort_order) + 1, 0) FROM project_todos WHERE project_id = \(sqlLiteral(projectID))"
            )
            let id = UUID().uuidString.lowercased()
            let now = Self.nowMilliseconds()
            try database.execute("""
                INSERT INTO project_todos (
                    id, project_id, title, description, status, sort_order,
                    workflow_id, worktree_path, branch_name, base_commit, final_commit,
                    attention_state, started_at, done_at, created_at, updated_at
                ) VALUES (?, ?, ?, ?, 'todo', ?, ?, ?, ?, ?, NULL, 'none', NULL, NULL, ?, ?)
                """, bindings: [
                    .text(id),
                    .text(projectID),
                    .text(validatedTitle),
                    .text(description),
                    .integer(Int64(nextOrder)),
                    workflowID.map(SQLiteBinding.text) ?? .null,
                    worktreePath.map(SQLiteBinding.text) ?? .null,
                    branchName.map(SQLiteBinding.text) ?? .null,
                    baseCommit.map(SQLiteBinding.text) ?? .null,
                    .integer(now),
                    .integer(now)
                ])

            var steps: [TandockTaskStep] = []
            for (index, draft) in initialSteps.enumerated() {
                let step = try insertStep(todoID: id, stepIndex: index, draft: draft)
                steps.append(step)
            }
            let created = try fetchTask(id: id)
            return TandockTaskDetail(task: created, steps: steps, artifacts: [])
        }
        notifyTodosChanged(projectID: projectID)
        return detail
    }

    @discardableResult
    public func updateTask(
        id: String,
        title: String? = nil,
        description: String? = nil,
        status: TandockTodoStatus? = nil,
        workflowID: String?? = nil,
        worktreePath: String?? = nil,
        branchName: String?? = nil,
        baseCommit: String?? = nil,
        finalCommit: String?? = nil,
        attentionState: TandockAttentionState? = nil
    ) throws -> TandockTask {
        let validatedTitle = try title.map { try validateNonEmpty($0, error: .emptyTitle) }
        let updated = try transaction { () throws -> TandockTask in
            let current = try fetchTask(id: id)
            let now = Self.nowMilliseconds()
            let resolvedStatus = status ?? current.status
            var started = current.startedAtMilliseconds
            var done = current.doneAtMilliseconds
            if let status, status != current.status {
                if status == .doing { started = now }
                if status == .done { done = now }
            }

            let resolvedWorkflowID = workflowID ?? current.workflowID
            let resolvedWorktreePath = worktreePath ?? current.worktreePath
            let resolvedBranchName = branchName ?? current.branchName
            let resolvedBaseCommit = baseCommit ?? current.baseCommit
            let resolvedFinalCommit = finalCommit ?? current.finalCommit

            try database.execute("""
                UPDATE project_todos
                SET title = ?, description = ?, status = ?, workflow_id = ?,
                    worktree_path = ?, branch_name = ?, base_commit = ?, final_commit = ?,
                    attention_state = ?, started_at = ?, done_at = ?, updated_at = ?
                WHERE id = ?
                """, bindings: [
                    .text(validatedTitle ?? current.title),
                    .text(description ?? current.description),
                    .text(resolvedStatus.rawValue),
                    resolvedWorkflowID.map(SQLiteBinding.text) ?? .null,
                    resolvedWorktreePath.map(SQLiteBinding.text) ?? .null,
                    resolvedBranchName.map(SQLiteBinding.text) ?? .null,
                    resolvedBaseCommit.map(SQLiteBinding.text) ?? .null,
                    resolvedFinalCommit.map(SQLiteBinding.text) ?? .null,
                    .text((attentionState ?? current.attentionState).rawValue),
                    started.map(SQLiteBinding.integer) ?? .null,
                    done.map(SQLiteBinding.integer) ?? .null,
                    .integer(now),
                    .text(id)
                ])
            return try fetchTask(id: id)
        }
        notifyTodosChanged(projectID: updated.projectID)
        return updated
    }

    public func deleteTask(id: String) throws {
        let projectID = try transaction { () throws -> String in
            let current = try fetchTask(id: id)
            guard try database.execute("DELETE FROM project_todos WHERE id = ?", bindings: [.text(id)]) == 1 else {
                throw TandockTaskError.taskNotFound(id)
            }
            return current.projectID
        }
        notifyTodosChanged(projectID: projectID)
    }

    // MARK: - Steps

    public func listSteps(todoID: String) throws -> [TandockTaskStep] {
        try locked {
            _ = try fetchTask(id: todoID)
            return try fetchSteps(todoID: todoID)
        }
    }

    public func step(id: String) throws -> TandockTaskStep {
        try locked {
            try fetchStep(id: id)
        }
    }

    @discardableResult
    public func appendStep(todoID: String, draft: TandockTaskStepDraft) throws -> TandockTaskStep {
        _ = try validateNonEmpty(draft.name, error: .emptyField("step.name"))
        _ = try validateNonEmpty(draft.pluginID, error: .emptyField("step.plugin_id"))
        return try transaction {
            _ = try fetchTask(id: todoID)
            let nextIndex = try database.scalarInt(
                "SELECT COALESCE(MAX(step_index) + 1, 0) FROM task_steps WHERE todo_id = \(sqlLiteral(todoID))"
            )
            let step = try insertStep(todoID: todoID, stepIndex: nextIndex, draft: draft)
            let now = Self.nowMilliseconds()
            try database.execute(
                "UPDATE project_todos SET updated_at = ? WHERE id = ?",
                bindings: [.integer(now), .text(todoID)]
            )
            return step
        }
    }

    @discardableResult
    public func updateStep(
        id: String,
        status: TandockStepStatus? = nil,
        providerSessionID: String?? = nil,
        attemptCount: Int? = nil,
        startedAtMilliseconds: Int64?? = nil,
        finishedAtMilliseconds: Int64?? = nil,
        modelID: String?? = nil
    ) throws -> TandockTaskStep {
        try transaction {
            let current = try fetchStep(id: id)
            let resolvedStatus = status ?? current.status
            let resolvedSessionID = providerSessionID ?? current.providerSessionID
            let resolvedAttempts = attemptCount ?? current.attemptCount
            let resolvedStarted = startedAtMilliseconds ?? current.startedAtMilliseconds
            let resolvedFinished = finishedAtMilliseconds ?? current.finishedAtMilliseconds
            let resolvedModelID = modelID ?? current.modelID

            try database.execute("""
                UPDATE task_steps
                SET status = ?, provider_session_id = ?, attempt_count = ?,
                    started_at = ?, finished_at = ?, model_id = ?
                WHERE id = ?
                """, bindings: [
                    .text(resolvedStatus.rawValue),
                    resolvedSessionID.map(SQLiteBinding.text) ?? .null,
                    .integer(Int64(resolvedAttempts)),
                    resolvedStarted.map(SQLiteBinding.integer) ?? .null,
                    resolvedFinished.map(SQLiteBinding.integer) ?? .null,
                    resolvedModelID.map(SQLiteBinding.text) ?? .null,
                    .text(id)
                ])
            return try fetchStep(id: id)
        }
    }

    // MARK: - Artifacts

    public func listArtifacts(todoID: String, stepID: String? = nil) throws -> [TandockTaskArtifact] {
        try locked {
            _ = try fetchTask(id: todoID)
            return try fetchArtifacts(todoID: todoID, stepID: stepID)
        }
    }

    @discardableResult
    public func createArtifact(
        todoID: String,
        stepID: String? = nil,
        name: String,
        filePath: String,
        contentText: String? = nil
    ) throws -> TandockTaskArtifact {
        let validatedName = try validateNonEmpty(name, error: .emptyField("artifact.name"))
        let validatedPath = try validateNonEmpty(filePath, error: .emptyField("artifact.file_path"))
        return try transaction {
            _ = try fetchTask(id: todoID)
            if let stepID {
                let step = try fetchStep(id: stepID)
                guard step.todoID == todoID else {
                    throw TandockTaskError.invalidStepOwnership(stepID: stepID, todoID: todoID)
                }
            }
            let nextVersion = try database.scalarInt(
                "SELECT COALESCE(MAX(version) + 1, 1) FROM task_artifacts WHERE todo_id = \(sqlLiteral(todoID)) AND name = \(sqlLiteral(validatedName))"
            )
            let id = UUID().uuidString.lowercased()
            let now = Self.nowMilliseconds()
            try database.execute("""
                INSERT INTO task_artifacts (
                    id, todo_id, step_id, name, version, file_path, content_text, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, bindings: [
                    .text(id),
                    .text(todoID),
                    stepID.map(SQLiteBinding.text) ?? .null,
                    .text(validatedName),
                    .integer(Int64(nextVersion)),
                    .text(validatedPath),
                    contentText.map(SQLiteBinding.text) ?? .null,
                    .integer(now)
                ])
            guard let created = try database.query("""
                SELECT id, todo_id, step_id, name, version, file_path, content_text, created_at
                FROM task_artifacts WHERE id = ? LIMIT 1
                """, bindings: [.text(id)], map: Self.artifact).first else {
                throw TandockTaskError.taskNotFound(todoID)
            }
            return created
        }
    }

    // MARK: - Events

    @discardableResult
    public func appendEvent(
        todoID: String,
        stepID: String,
        eventType: String,
        payloadJSON: String
    ) throws -> TandockStepEvent {
        let validatedType = try validateNonEmpty(eventType, error: .emptyField("event_type"))
        return try transaction {
            let step = try fetchStep(id: stepID)
            guard step.todoID == todoID else {
                throw TandockTaskError.invalidStepOwnership(stepID: stepID, todoID: todoID)
            }
            let now = Self.nowMilliseconds()
            try database.execute("""
                INSERT INTO step_events (todo_id, step_id, event_type, payload_json, created_at)
                VALUES (?, ?, ?, ?, ?)
                """, bindings: [
                    .text(todoID),
                    .text(stepID),
                    .text(validatedType),
                    .text(payloadJSON),
                    .integer(now)
                ])
            let seq = database.lastInsertRowID()
            return TandockStepEvent(
                seq: seq,
                todoID: todoID,
                stepID: stepID,
                eventType: validatedType,
                payloadJSON: payloadJSON,
                createdAtMilliseconds: now
            )
        }
    }

    public func replayEvents(
        todoID: String,
        stepID: String? = nil,
        afterSeq: Int64 = 0,
        limit: Int = 500
    ) throws -> [TandockStepEvent] {
        try locked {
            _ = try fetchTask(id: todoID)
            let clampedLimit = max(1, min(limit, 5_000))
            if let stepID {
                return try database.query("""
                    SELECT seq, todo_id, step_id, event_type, payload_json, created_at
                    FROM step_events
                    WHERE todo_id = ? AND step_id = ? AND seq > ?
                    ORDER BY seq ASC
                    LIMIT ?
                    """, bindings: [
                        .text(todoID),
                        .text(stepID),
                        .integer(afterSeq),
                        .integer(Int64(clampedLimit))
                    ], map: Self.event)
            }
            return try database.query("""
                SELECT seq, todo_id, step_id, event_type, payload_json, created_at
                FROM step_events
                WHERE todo_id = ? AND seq > ?
                ORDER BY seq ASC
                LIMIT ?
                """, bindings: [
                    .text(todoID),
                    .integer(afterSeq),
                    .integer(Int64(clampedLimit))
                ], map: Self.event)
        }
    }

    // MARK: - Private Helpers

    private func insertStep(
        todoID: String,
        stepIndex: Int,
        draft: TandockTaskStepDraft
    ) throws -> TandockTaskStep {
        let id = UUID().uuidString.lowercased()
        let maxAttempts = max(1, draft.maxAttempts)
        try database.execute("""
            INSERT INTO task_steps (
                id, todo_id, step_index, name, plugin_id, model_id,
                execution_mode, prompt_template, output_artifact, gate_after,
                status, provider_session_id, attempt_count, max_attempts,
                started_at, finished_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', NULL, 0, ?, NULL, NULL)
            """, bindings: [
                .text(id),
                .text(todoID),
                .integer(Int64(stepIndex)),
                .text(draft.name.trimmingCharacters(in: .whitespacesAndNewlines)),
                .text(draft.pluginID.trimmingCharacters(in: .whitespacesAndNewlines)),
                draft.modelID.map(SQLiteBinding.text) ?? .null,
                .text(draft.executionMode.rawValue),
                .text(draft.promptTemplate),
                draft.outputArtifact.map(SQLiteBinding.text) ?? .null,
                .integer(draft.gateAfter ? 1 : 0),
                .integer(Int64(maxAttempts))
            ])
        return try fetchStep(id: id)
    }

    private func fetchTask(id: String) throws -> TandockTask {
        guard let row = try database.query("""
            SELECT \(Self.taskColumnsSQL)
            FROM project_todos WHERE id = ? LIMIT 1
            """, bindings: [.text(id)], map: Self.task).first else {
            throw TandockTaskError.taskNotFound(id)
        }
        return row
    }

    private func fetchSteps(todoID: String) throws -> [TandockTaskStep] {
        try database.query("""
            SELECT \(Self.stepColumnsSQL)
            FROM task_steps WHERE todo_id = ?
            ORDER BY step_index ASC, id ASC
            """, bindings: [.text(todoID)], map: Self.step)
    }

    private func fetchStep(id: String) throws -> TandockTaskStep {
        guard let row = try database.query("""
            SELECT \(Self.stepColumnsSQL)
            FROM task_steps WHERE id = ? LIMIT 1
            """, bindings: [.text(id)], map: Self.step).first else {
            throw TandockTaskError.stepNotFound(id)
        }
        return row
    }

    private func fetchArtifacts(todoID: String, stepID: String?) throws -> [TandockTaskArtifact] {
        if let stepID {
            return try database.query("""
                SELECT id, todo_id, step_id, name, version, file_path, content_text, created_at
                FROM task_artifacts
                WHERE todo_id = ? AND step_id = ?
                ORDER BY created_at ASC, version ASC, id ASC
                """, bindings: [.text(todoID), .text(stepID)], map: Self.artifact)
        }
        return try database.query("""
            SELECT id, todo_id, step_id, name, version, file_path, content_text, created_at
            FROM task_artifacts
            WHERE todo_id = ?
            ORDER BY created_at ASC, version ASC, id ASC
            """, bindings: [.text(todoID)], map: Self.artifact)
    }

    private func projectExists(_ id: String) throws -> Bool {
        try database.scalarInt("SELECT COUNT(*) FROM projects WHERE id = \(sqlLiteral(id))") == 1
    }

    private func validateNonEmpty(_ value: String, error: TandockTaskError) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw error }
        return trimmed
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try locked {
            try database.execute("BEGIN IMMEDIATE")
            do {
                let value = try body()
                try database.execute("COMMIT")
                return value
            } catch {
                try? database.execute("ROLLBACK")
                throw error
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func notifyTodosChanged(projectID: String) {
        DistributedNotificationCenter.default().postNotificationName(
            .tandockTodosChanged,
            object: nil,
            userInfo: ["projectID": projectID],
            deliverImmediately: true
        )
    }

    private static let taskColumnsSQL = """
        id, project_id, title, description, status, sort_order,
        workflow_id, worktree_path, branch_name, base_commit, final_commit,
        attention_state, started_at, done_at, created_at, updated_at
        """

    private static let stepColumnsSQL = """
        id, todo_id, step_index, name, plugin_id, model_id,
        execution_mode, prompt_template, output_artifact, gate_after,
        status, provider_session_id, attempt_count, max_attempts,
        started_at, finished_at
        """

    private static func task(_ row: OpaquePointer) throws -> TandockTask {
        let statusRaw = sqliteString(row, column: 4) ?? ""
        guard let status = TandockTodoStatus(rawValue: statusRaw) else {
            throw TandockTaskError.invalidStatus(statusRaw)
        }
        let attentionRaw = sqliteString(row, column: 11) ?? TandockAttentionState.none.rawValue
        guard let attention = TandockAttentionState(rawValue: attentionRaw) else {
            throw TandockTaskError.invalidAttentionState(attentionRaw)
        }
        return TandockTask(
            id: sqliteString(row, column: 0) ?? "",
            projectID: sqliteString(row, column: 1) ?? "",
            title: sqliteString(row, column: 2) ?? "",
            description: sqliteString(row, column: 3) ?? "",
            status: status,
            sortOrder: sqliteInt(row, column: 5) ?? 0,
            workflowID: sqliteString(row, column: 6),
            worktreePath: sqliteString(row, column: 7),
            branchName: sqliteString(row, column: 8),
            baseCommit: sqliteString(row, column: 9),
            finalCommit: sqliteString(row, column: 10),
            attentionState: attention,
            startedAtMilliseconds: sqliteInt(row, column: 12),
            doneAtMilliseconds: sqliteInt(row, column: 13),
            createdAtMilliseconds: sqliteInt(row, column: 14) ?? 0,
            updatedAtMilliseconds: sqliteInt(row, column: 15) ?? 0
        )
    }

    private static func step(_ row: OpaquePointer) throws -> TandockTaskStep {
        let modeRaw = sqliteString(row, column: 6) ?? ""
        guard let mode = TandockStepExecutionMode(rawValue: modeRaw) else {
            throw TandockTaskError.invalidExecutionMode(modeRaw)
        }
        let statusRaw = sqliteString(row, column: 10) ?? ""
        guard let status = TandockStepStatus(rawValue: statusRaw) else {
            throw TandockTaskError.invalidStepStatus(statusRaw)
        }
        return TandockTaskStep(
            id: sqliteString(row, column: 0) ?? "",
            todoID: sqliteString(row, column: 1) ?? "",
            stepIndex: Int(sqliteInt(row, column: 2) ?? 0),
            name: sqliteString(row, column: 3) ?? "",
            pluginID: sqliteString(row, column: 4) ?? "",
            modelID: sqliteString(row, column: 5),
            executionMode: mode,
            promptTemplate: sqliteString(row, column: 7) ?? "",
            outputArtifact: sqliteString(row, column: 8),
            gateAfter: (sqliteInt(row, column: 9) ?? 0) != 0,
            status: status,
            providerSessionID: sqliteString(row, column: 11),
            attemptCount: Int(sqliteInt(row, column: 12) ?? 0),
            maxAttempts: Int(sqliteInt(row, column: 13) ?? 2),
            startedAtMilliseconds: sqliteInt(row, column: 14),
            finishedAtMilliseconds: sqliteInt(row, column: 15)
        )
    }

    private static func artifact(_ row: OpaquePointer) -> TandockTaskArtifact {
        TandockTaskArtifact(
            id: sqliteString(row, column: 0) ?? "",
            todoID: sqliteString(row, column: 1) ?? "",
            stepID: sqliteString(row, column: 2),
            name: sqliteString(row, column: 3) ?? "",
            version: Int(sqliteInt(row, column: 4) ?? 1),
            filePath: sqliteString(row, column: 5) ?? "",
            contentText: sqliteString(row, column: 6),
            createdAtMilliseconds: sqliteInt(row, column: 7) ?? 0
        )
    }

    private static func event(_ row: OpaquePointer) -> TandockStepEvent {
        TandockStepEvent(
            seq: sqliteInt(row, column: 0) ?? 0,
            todoID: sqliteString(row, column: 1) ?? "",
            stepID: sqliteString(row, column: 2) ?? "",
            eventType: sqliteString(row, column: 3) ?? "",
            payloadJSON: sqliteString(row, column: 4) ?? "{}",
            createdAtMilliseconds: sqliteInt(row, column: 5) ?? 0
        )
    }

    private static func nowMilliseconds() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }
}
