import Foundation

public enum TandockWorkflowLoader {
    public static let singleStepID = "single-step"
    public static let planCodeReviewID = "plan-code-review"
    public static let codeAndReviewID = "code-and-review"

    public static func builtinWorkflows() -> [TandockWorkflowDefinition] {
        [
            TandockWorkflowDefinition(
                id: singleStepID,
                name: "单步直出",
                description: "默认极简模式，单个 Agent 直接执行任务。",
                steps: [
                    TandockWorkflowStepDefinition(
                        name: "执行任务",
                        plugin: "claude-code",
                        mode: .workspaceWrite,
                        promptTemplate: "{{task.title}}\n\n{{task.description}}"
                    )
                ],
                source: .builtin
            ),
            TandockWorkflowDefinition(
                id: planCodeReviewID,
                name: "规划 → 实现 → 审查",
                description: "先只读规划并人工确认 plan.md，再自动编码实现并由独立 Agent 审查 diff。",
                steps: [
                    TandockWorkflowStepDefinition(
                        name: "方案规划",
                        plugin: "codex",
                        mode: .readOnly,
                        promptTemplate: "为任务《{{task.title}}》制定实现方案与验收标准：\n{{task.description}}",
                        outputArtifact: "plan.md",
                        gateAfter: true
                    ),
                    TandockWorkflowStepDefinition(
                        name: "代码实现",
                        plugin: "claude-code",
                        mode: .workspaceWrite,
                        promptTemplate: "严格按以下方案实现并自测：\n{{artifact.plan.md}}"
                    ),
                    TandockWorkflowStepDefinition(
                        name: "检验与审查",
                        plugin: "antigravity",
                        mode: .readOnly,
                        promptTemplate: "对照验收标准审查当前 diff 并给出结论：\n{{artifact.plan.md}}\n\nDiff:\n{{git.diff}}",
                        outputArtifact: "review.md"
                    )
                ],
                source: .builtin
            ),
            TandockWorkflowDefinition(
                id: codeAndReviewID,
                name: "实现 → 审查",
                description: "直接编码实现，完成后自动进入只读代码审查。",
                steps: [
                    TandockWorkflowStepDefinition(
                        name: "代码实现",
                        plugin: "claude-code",
                        mode: .workspaceWrite,
                        promptTemplate: "实现任务《{{task.title}}》并完成自测：\n{{task.description}}"
                    ),
                    TandockWorkflowStepDefinition(
                        name: "检验与审查",
                        plugin: "antigravity",
                        mode: .readOnly,
                        promptTemplate: "审查任务《{{task.title}}》的变更并指出风险或问题：\n\nDiff:\n{{git.diff}}",
                        outputArtifact: "review.md"
                    )
                ],
                source: .builtin
            )
        ]
    }

    public static func loadWorkflows(
        globalDirectory: URL,
        projectRepoPath: String? = nil
    ) -> WorkflowListResult {
        var byID: [String: TandockWorkflowDefinition] = [:]
        var orderedIDs: [String] = []
        var warnings: [TandockWorkflowLoadWarning] = []

        func register(_ workflow: TandockWorkflowDefinition) {
            if byID[workflow.id] == nil {
                orderedIDs.append(workflow.id)
            }
            byID[workflow.id] = workflow
        }

        // 1. Built-in defaults
        for builtin in builtinWorkflows() {
            register(builtin)
        }

        // 2. Global directory: <dataRoot>/workflows/*.json
        let (globalLoaded, globalWarnings) = scanDirectory(globalDirectory, source: .global)
        warnings.append(contentsOf: globalWarnings)
        for wf in globalLoaded {
            register(wf)
        }

        // 3. Project directory: <repo>/.tandock/workflows/*.json (highest priority)
        if let projectRepoPath, !projectRepoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let projectDir = URL(fileURLWithPath: projectRepoPath, isDirectory: true)
                .appendingPathComponent(".tandock", isDirectory: true)
                .appendingPathComponent("workflows", isDirectory: true)
            let (projectLoaded, projectWarnings) = scanDirectory(projectDir, source: .project)
            warnings.append(contentsOf: projectWarnings)
            for wf in projectLoaded {
                register(wf)
            }
        }

        let workflows = orderedIDs.compactMap { byID[$0] }
        return WorkflowListResult(workflows: workflows, warnings: warnings)
    }

    public static func workflow(
        id: String,
        globalDirectory: URL,
        projectRepoPath: String? = nil
    ) -> TandockWorkflowDefinition? {
        let result = loadWorkflows(globalDirectory: globalDirectory, projectRepoPath: projectRepoPath)
        return result.workflows.first { $0.id == id }
    }

    @discardableResult
    public static func saveWorkflow(
        _ definition: TandockWorkflowDefinition,
        in globalDirectory: URL
    ) throws -> TandockWorkflowDefinition {
        let trimmedID = definition.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidWorkflowID(trimmedID) else {
            throw TandockWorkflowError.invalidID(trimmedID)
        }
        let trimmedName = definition.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw TandockWorkflowError.emptyName
        }
        guard !definition.steps.isEmpty else {
            throw TandockWorkflowError.emptySteps
        }
        var sanitizedSteps: [TandockWorkflowStepDefinition] = []
        for (index, step) in definition.steps.enumerated() {
            let stepName = step.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stepName.isEmpty else {
                throw TandockWorkflowError.invalidStep("step \(index + 1) name must not be empty")
            }
            let plugin = step.plugin.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plugin.isEmpty else {
                throw TandockWorkflowError.invalidStep("step \(index + 1) plugin must not be empty")
            }
            let model = step.model?.trimmingCharacters(in: .whitespacesAndNewlines)
            let outputArtifact = step.outputArtifact?.trimmingCharacters(in: .whitespacesAndNewlines)
            sanitizedSteps.append(
                TandockWorkflowStepDefinition(
                    name: stepName,
                    plugin: plugin,
                    model: model?.isEmpty == true ? nil : model,
                    mode: step.mode,
                    promptTemplate: step.promptTemplate,
                    outputArtifact: outputArtifact?.isEmpty == true ? nil : outputArtifact,
                    gateAfter: step.gateAfter,
                    maxAttempts: step.maxAttempts
                )
            )
        }

        let trimmedDescription = definition.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        try fm.createDirectory(at: globalDirectory, withIntermediateDirectories: true)

        let fileURL = globalDirectory
            .appendingPathComponent("\(trimmedID).json", isDirectory: false)
            .standardizedFileURL

        let persisted = TandockWorkflowDefinition(
            id: trimmedID,
            name: trimmedName,
            description: trimmedDescription?.isEmpty == true ? nil : trimmedDescription,
            steps: sanitizedSteps,
            source: .global,
            filePath: fileURL.path
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(persisted)
        try data.write(to: fileURL, options: .atomic)
        return persisted
    }

    @discardableResult
    public static func deleteWorkflow(
        id: String,
        in globalDirectory: URL
    ) throws -> Bool {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidWorkflowID(trimmedID) else {
            throw TandockWorkflowError.invalidID(trimmedID)
        }

        let fm = FileManager.default
        var deletedAny = false

        let directURL = globalDirectory
            .appendingPathComponent("\(trimmedID).json", isDirectory: false)
            .standardizedFileURL
        if fm.fileExists(atPath: directURL.path) {
            try fm.removeItem(at: directURL)
            deletedAny = true
        }

        // Also remove any global JSON file with a different filename whose decoded id matches.
        if let entries = try? fm.contentsOfDirectory(
            at: globalDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let decoder = JSONDecoder()
            for entry in entries where entry.pathExtension.lowercased() == "json" {
                guard let data = try? Data(contentsOf: entry),
                      let decoded = try? decoder.decode(TandockWorkflowDefinition.self, from: data),
                      decoded.id == trimmedID else {
                    continue
                }
                try fm.removeItem(at: entry)
                deletedAny = true
            }
        }

        return deletedAny
    }

    public static func isValidWorkflowID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        guard !id.contains("/"), !id.contains("\\"), !id.contains("..") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func scanDirectory(
        _ directory: URL,
        source: TandockWorkflowSource
    ) -> ([TandockWorkflowDefinition], [TandockWorkflowLoadWarning]) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return ([], [])
        }

        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }

        let jsonFiles = entries
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var loaded: [TandockWorkflowDefinition] = []
        var warnings: [TandockWorkflowLoadWarning] = []
        let decoder = JSONDecoder()

        for fileURL in jsonFiles {
            do {
                let data = try Data(contentsOf: fileURL)
                let decoded = try decoder.decode(TandockWorkflowDefinition.self, from: data)
                loaded.append(decoded.withSource(source, filePath: fileURL.path))
            } catch {
                warnings.append(
                    TandockWorkflowLoadWarning(
                        filePath: fileURL.path,
                        error: error.localizedDescription
                    )
                )
            }
        }
        return (loaded, warnings)
    }
}
