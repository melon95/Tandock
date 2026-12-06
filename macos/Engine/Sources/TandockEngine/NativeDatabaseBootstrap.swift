import Foundation

public enum TandockNativeDatabase {
    private static let todoExtensionColumns: [(name: String, definition: String)] = [
        ("description", "TEXT NOT NULL DEFAULT ''"),
        ("workflow_id", "TEXT"),
        ("worktree_path", "TEXT"),
        ("branch_name", "TEXT"),
        ("base_commit", "TEXT"),
        ("final_commit", "TEXT"),
        ("attention_state", "TEXT NOT NULL DEFAULT 'none'")
    ]

    private static let taskOrchestrationSchemaSQL = """
        CREATE TABLE IF NOT EXISTS task_steps (
            id TEXT PRIMARY KEY,
            todo_id TEXT NOT NULL REFERENCES project_todos(id) ON DELETE CASCADE,
            step_index INTEGER NOT NULL,
            name TEXT NOT NULL,
            plugin_id TEXT NOT NULL,
            model_id TEXT,
            execution_mode TEXT NOT NULL DEFAULT 'workspace_write',
            prompt_template TEXT NOT NULL DEFAULT '',
            output_artifact TEXT,
            gate_after INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'pending',
            provider_session_id TEXT,
            attempt_count INTEGER NOT NULL DEFAULT 0,
            max_attempts INTEGER NOT NULL DEFAULT 2,
            started_at INTEGER,
            finished_at INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_task_steps_todo_index ON task_steps(todo_id, step_index ASC);

        CREATE TABLE IF NOT EXISTS task_artifacts (
            id TEXT PRIMARY KEY,
            todo_id TEXT NOT NULL REFERENCES project_todos(id) ON DELETE CASCADE,
            step_id TEXT REFERENCES task_steps(id) ON DELETE SET NULL,
            name TEXT NOT NULL,
            version INTEGER NOT NULL DEFAULT 1,
            file_path TEXT NOT NULL,
            content_text TEXT,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_task_artifacts_todo_name_version ON task_artifacts(todo_id, name, version DESC);
        CREATE INDEX IF NOT EXISTS idx_task_artifacts_step ON task_artifacts(step_id);

        CREATE TABLE IF NOT EXISTS step_events (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            todo_id TEXT NOT NULL REFERENCES project_todos(id) ON DELETE CASCADE,
            step_id TEXT NOT NULL REFERENCES task_steps(id) ON DELETE CASCADE,
            event_type TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_step_events_todo_seq ON step_events(todo_id, seq ASC);
        CREATE INDEX IF NOT EXISTS idx_step_events_step_seq ON step_events(step_id, seq ASC);
        """

    public static func prepare(at url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let isNew = !fileManager.fileExists(atPath: url.path)
        let database = try SQLiteConnection(path: url.path)
        if isNew {
            try database.execute(LegacyMigrationService.currentSchemaSQL)
        }
        guard try database.tableExists("projects"), try database.tableExists("sessions") else {
            throw TandockMigrationError.unsupportedSchema("native database is missing projects or sessions")
        }
        try migrateTaskOrchestrationSchema(in: database)
        try database.execute("PRAGMA foreign_keys=ON")
    }

    private static func migrateTaskOrchestrationSchema(in database: SQLiteConnection) throws {
        if try !database.tableExists("project_todos") {
            try database.execute("""
                CREATE TABLE project_todos (
                    id TEXT PRIMARY KEY,
                    project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                    title TEXT NOT NULL,
                    status TEXT NOT NULL DEFAULT 'todo',
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    started_at INTEGER,
                    done_at INTEGER
                );
                CREATE INDEX IF NOT EXISTS idx_project_todos_project ON project_todos(project_id);
                """)
        }

        let existingColumns = try database.columns(in: "project_todos")
        for column in todoExtensionColumns where !existingColumns.contains(column.name) {
            try database.execute("ALTER TABLE project_todos ADD COLUMN \(column.name) \(column.definition)")
        }

        try database.execute(taskOrchestrationSchemaSQL)
    }
}

public enum TandockDataRootResolver {
    public static func resolve(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fallback: URL? = nil,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> URL {
        if let index = arguments.firstIndex(of: "--data-root"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true).standardizedFileURL
        }
        if let path = environment["YCODE_NATIVE_DATA_ROOT"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        if let path = environment["YCODE_DATA_ROOT"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        return (fallback ?? TandockDataLocations.current.defaultRoot(bundleIdentifier: bundleIdentifier)).standardizedFileURL
    }
}
