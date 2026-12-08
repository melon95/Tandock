import Darwin
import Foundation
import Testing
@testable import TandockEngine

@Suite("M4 Declarative Workflow Orchestration & Worktree Isolation", .serialized)
struct WorkflowOrchestrationTests {

    // MARK: - 1. Workflow Loader Priority + Prompt Templates + AGENTS.md Injection

    @Test("Global and project workflows override builtins in priority order, and prompt renderer injects templates and AGENTS.md")
    func workflowLoaderOverridesAndPromptTemplateInjection() throws {
        let dataRoot = try makeTempDirectory(prefix: "td-m4-wf-root")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let repoDir = try makeTempDirectory(prefix: "td-m4-wf-repo")
        defer { try? FileManager.default.removeItem(at: repoDir) }

        let paths = TandockDaemonPaths(dataRoot: dataRoot)

        // 1. Builtins loaded cleanly by default
        let baseline = TandockWorkflowLoader.loadWorkflows(
            globalDirectory: paths.workflowsDirectory,
            projectRepoPath: repoDir.path
        )
        let baselineIDs = baseline.workflows.map(\.id)
        #expect(baselineIDs.contains("single-step"))
        #expect(baselineIDs.contains("plan-code-review"))
        #expect(baselineIDs.contains("code-and-review"))
        #expect(baseline.warnings.isEmpty)

        // 2. Global workflow overrides builtin `plan-code-review` and adds `global-audit` + invalid JSON warning
        try FileManager.default.createDirectory(at: paths.workflowsDirectory, withIntermediateDirectories: true)
        let globalOverride = """
        {
          "id": "plan-code-review",
          "name": "Global Plan-Code-Review",
          "steps": [
            { "name": "Global Plan", "plugin": "codex", "mode": "read_only", "output_artifact": "plan.md", "gate_after": true }
          ]
        }
        """
        try Data(globalOverride.utf8).write(to: paths.workflowsDirectory.appendingPathComponent("plan-code-review.json"))

        let globalCustom = """
        {
          "id": "global-audit",
          "name": "Global Security Audit",
          "steps": [
            { "name": "Audit", "plugin": "gemini", "mode": "read_only" }
          ]
        }
        """
        try Data(globalCustom.utf8).write(to: paths.workflowsDirectory.appendingPathComponent("global-audit.json"))
        try Data("{ invalid json".utf8).write(to: paths.workflowsDirectory.appendingPathComponent("broken.json"))

        let afterGlobal = TandockWorkflowLoader.loadWorkflows(
            globalDirectory: paths.workflowsDirectory,
            projectRepoPath: repoDir.path
        )
        let globalPCR = try #require(afterGlobal.workflows.first { $0.id == "plan-code-review" })
        #expect(globalPCR.name == "Global Plan-Code-Review")
        #expect(globalPCR.source == .global)
        #expect(afterGlobal.workflows.contains { $0.id == "global-audit" && $0.source == .global })
        #expect(afterGlobal.warnings.count == 1)

        // 3. Project workflow overrides both builtin and global
        let projectWorkflowsDir = repoDir.appendingPathComponent(".tandock/workflows", isDirectory: true)
        try FileManager.default.createDirectory(at: projectWorkflowsDir, withIntermediateDirectories: true)
        let projectOverride = """
        {
          "id": "plan-code-review",
          "name": "Project Plan-Code-Review",
          "steps": [
            { "name": "Project Plan", "plugin": "claude-code", "mode": "read_only", "output_artifact": "plan.md", "gate_after": true },
            { "name": "Project Build", "plugin": "codex", "mode": "workspace_write" }
          ]
        }
        """
        try Data(projectOverride.utf8).write(to: projectWorkflowsDir.appendingPathComponent("pcr.json"))

        let afterProject = TandockWorkflowLoader.loadWorkflows(
            globalDirectory: paths.workflowsDirectory,
            projectRepoPath: repoDir.path
        )
        let projectPCR = try #require(afterProject.workflows.first { $0.id == "plan-code-review" })
        #expect(projectPCR.name == "Project Plan-Code-Review")
        #expect(projectPCR.source == .project)
        #expect(projectPCR.steps.count == 2)

        // 4. Prompt template rendering & AGENTS.md / CLAUDE.md injection
        try initGitRepo(at: repoDir)
        try Data("Always run swift test before finishing.".utf8)
            .write(to: repoDir.appendingPathComponent("AGENTS.md"))
        try Data("let modified = true\n".utf8)
            .write(to: repoDir.appendingPathComponent("README.md"))

        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        let repo = try TandockTaskRepository(databaseURL: paths.databaseURL)
        let runtime = BunPluginRuntimeHost(repository: repo, paths: paths)
        let orchestrator = TandockWorkflowOrchestrator(repository: repo, paths: paths, pluginRuntime: runtime)

        let now: Int64 = 1_700_000_000_000
        let task = TandockTask(
            id: "todo-tpl",
            projectID: "proj-1",
            title: "Add OAuth2 PKCE",
            description: "Implement PKCE flow in AuthService",
            status: .doing,
            sortOrder: 0,
            workflowID: "plan-code-review",
            worktreePath: nil,
            branchName: nil,
            baseCommit: nil,
            finalCommit: nil,
            attentionState: .none,
            startedAtMilliseconds: now,
            doneAtMilliseconds: nil,
            createdAtMilliseconds: now,
            updatedAtMilliseconds: now
        )
        let step1 = TandockTaskStep(
            id: "step-1",
            todoID: "todo-tpl",
            stepIndex: 0,
            name: "Plan",
            pluginID: "codex",
            modelID: nil,
            executionMode: .readOnly,
            promptTemplate: "",
            outputArtifact: "plan.md",
            gateAfter: true,
            status: .passed,
            providerSessionID: nil,
            attemptCount: 1,
            maxAttempts: 2,
            startedAtMilliseconds: now,
            finishedAtMilliseconds: now
        )
        let step2 = TandockTaskStep(
            id: "step-2",
            todoID: "todo-tpl",
            stepIndex: 1,
            name: "Review",
            pluginID: "gemini",
            modelID: nil,
            executionMode: .readOnly,
            promptTemplate: """
            Title: {{task.title}}
            Desc: {{task.description}}
            Prev: {{prev.artifact}}
            Named: {{artifact.plan.md}}
            Rules: {{project.context}}
            Diff:
            {{git.diff}}
            """,
            outputArtifact: "review.md",
            gateAfter: false,
            status: .pending,
            providerSessionID: nil,
            attemptCount: 0,
            maxAttempts: 2,
            startedAtMilliseconds: nil,
            finishedAtMilliseconds: nil
        )
        let planV1 = TandockTaskArtifact(
            id: "art-1",
            todoID: "todo-tpl",
            stepID: "step-1",
            name: "plan.md",
            version: 1,
            filePath: "/tmp/plan.md",
            contentText: "Old plan v1",
            createdAtMilliseconds: now
        )
        let planV2 = TandockTaskArtifact(
            id: "art-2",
            todoID: "todo-tpl",
            stepID: "step-1",
            name: "plan.md",
            version: 2,
            filePath: "/tmp/plan.md",
            contentText: "Approved plan v2",
            createdAtMilliseconds: now + 10
        )

        let explicitRendered = orchestrator.renderPrompt(
            task: task,
            step: step2,
            steps: [step1, step2],
            artifacts: [planV1, planV2],
            cwd: repoDir.path,
            projectRepoPath: repoDir.path
        )
        #expect(explicitRendered.contains("Title: Add OAuth2 PKCE"))
        #expect(explicitRendered.contains("Desc: Implement PKCE flow in AuthService"))
        #expect(explicitRendered.contains("Prev: Approved plan v2"))
        #expect(explicitRendered.contains("Named: Approved plan v2"))
        #expect(explicitRendered.contains("Rules: Always run swift test before finishing."))
        #expect(explicitRendered.contains("let modified = true"))

        // Auto-injection when {{project.context}} is NOT in template, plus fallback to CLAUDE.md
        try FileManager.default.removeItem(at: repoDir.appendingPathComponent("AGENTS.md"))
        try Data("Follow Swift 6 strict concurrency.".utf8)
            .write(to: repoDir.appendingPathComponent("CLAUDE.md"))

        let stepImplicit = TandockTaskStep(
            id: "step-3",
            todoID: "todo-tpl",
            stepIndex: 2,
            name: "Implement",
            pluginID: "claude-code",
            modelID: nil,
            executionMode: .workspaceWrite,
            promptTemplate: "Build {{task.title}}",
            outputArtifact: nil,
            gateAfter: false,
            status: .pending,
            providerSessionID: nil,
            attemptCount: 0,
            maxAttempts: 2,
            startedAtMilliseconds: nil,
            finishedAtMilliseconds: nil
        )
        let implicitRendered = orchestrator.renderPrompt(
            task: task,
            step: stepImplicit,
            steps: [step1, step2, stepImplicit],
            artifacts: [planV2],
            cwd: repoDir.path,
            projectRepoPath: repoDir.path
        )
        #expect(implicitRendered.contains("[Project Context (CLAUDE.md)]"))
        #expect(implicitRendered.contains("Follow Swift 6 strict concurrency."))
        #expect(implicitRendered.contains("Build Add OAuth2 PKCE"))
    }

    // MARK: - 2. On-Demand Git Worktree Isolation, .env.local Symlink & Completion Cleanup

    @Test("On-demand Git Worktree creates isolated branch, symlinks .env.local from worktree_setup.json, records final_commit and cleans up on complete")
    func onDemandWorktreeCreationSymlinkAndCleanup() throws {
        let dataRoot = try makeTempDirectory(prefix: "td-m4-wt-root")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let repoDir = try makeTempDirectory(prefix: "td-m4-wt-repo")
        defer { try? FileManager.default.removeItem(at: repoDir) }

        try initGitRepo(at: repoDir)
        let worktreeManager = TandockWorktreeManager()
        let baseCommit = try #require(worktreeManager.currentCommit(at: repoDir.path))

        // Add untracked .env.local and .tandock/worktree_setup.json
        try Data("API_SECRET=tandock-m4-test\n".utf8).write(to: repoDir.appendingPathComponent(".env.local"))
        let tandockDir = repoDir.appendingPathComponent(".tandock", isDirectory: true)
        try FileManager.default.createDirectory(at: tandockDir, withIntermediateDirectories: true)
        let setupJSON = """
        {
          "symlinks": [".env.local"]
        }
        """
        try Data(setupJSON.utf8).write(to: tandockDir.appendingPathComponent("worktree_setup.json"))

        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-m4-wt-\(shortID).sock")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL)
        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        try seedProject(at: paths.databaseURL, id: "proj-wt", name: "WorktreeRepo", repoPath: repoDir.path)

        let server = try TandockDaemonServer(paths: paths, daemonVersion: "0.4.0-test")
        try server.start()
        defer { server.stop() }

        let client = TandockDaemonClient(paths: paths, timeoutSeconds: 10)

        // Create task with useWorktree = true
        let created = try client.createTask(
            TaskCreateParams(
                projectID: "proj-wt",
                title: "Isolated Worktree Task",
                workflowID: "single-step",
                useWorktree: true
            )
        )
        let worktreePath = try #require(created.task.worktreePath)
        let branchName = try #require(created.task.branchName)
        #expect(branchName.hasPrefix("tandock/task-"))
        #expect(created.task.baseCommit == baseCommit)
        #expect(FileManager.default.fileExists(atPath: worktreePath))

        // Verify .env.local symlink in worktree
        let linkedEnv = URL(fileURLWithPath: worktreePath).appendingPathComponent(".env.local")
        let attrs = try FileManager.default.attributesOfItem(atPath: linkedEnv.path)
        #expect(attrs[.type] as? FileAttributeType == .typeSymbolicLink)
        let envContent = try String(contentsOf: linkedEnv, encoding: .utf8)
        #expect(envContent == "API_SECRET=tandock-m4-test\n")

        // Make a commit inside the worktree so final_commit differs from base_commit
        let wtFeature = URL(fileURLWithPath: worktreePath).appendingPathComponent("isolated.txt")
        try Data("isolated work\n".utf8).write(to: wtFeature)
        try runGitCommand(["-C", worktreePath, "add", "isolated.txt"])
        try runGitCommand(["-C", worktreePath, "commit", "-m", "feat: isolated work"])
        let expectedFinalCommit = try #require(worktreeManager.currentCommit(at: worktreePath))
        #expect(expectedFinalCommit != baseCommit)

        // Complete task & clean up worktree
        let completed = try client.completeTask(TaskCompleteParams(todoID: created.task.id, cleanupWorktree: true))
        #expect(completed.task.status == .done)
        #expect(completed.finalCommit == expectedFinalCommit)
        #expect(completed.task.finalCommit == expectedFinalCommit)
        #expect(completed.worktreeCleaned == true)
        #expect(!FileManager.default.fileExists(atPath: worktreePath))
        // Main repository remains intact
        #expect(FileManager.default.fileExists(atPath: repoDir.appendingPathComponent(".env.local").path))
    }

    // MARK: - 3. End-to-End 3-Step Workflow + Gate Edit + Auto-Advance + Rerun + Complete

    @Test("Real tandockd + resident Bun runtime executes full 3-step workflow with plan.md gate edit, git diff handoff, read-only guard, step.rerun, and task.complete")
    func endToEndThreeStepWorkflowWithGateAndRerun() throws {
        let bunPath = try #require(
            TandockPluginRuntimeConfig.resolveBunExecutable(),
            "Bun executable must be installed to run M4 end-to-end test"
        )
        let runtimeEntry = try #require(
            TandockPluginRuntimeConfig.resolveRuntimeEntry(),
            "plugin-runtime/src/index.ts must be locatable"
        )

        let dataRoot = try makeTempDirectory(prefix: "td-m4-e2e-root")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let repoDir = try makeTempDirectory(prefix: "td-m4-e2e-repo")
        defer { try? FileManager.default.removeItem(at: repoDir) }

        try initGitRepo(at: repoDir)
        try Data("SHARED_RULE: Always keep functions pure.\n".utf8)
            .write(to: repoDir.appendingPathComponent("AGENTS.md"))
        try runGitCommand(["-C", repoDir.path, "add", "AGENTS.md"])
        try runGitCommand(["-C", repoDir.path, "commit", "-m", "chore: add AGENTS.md"])

        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-m4-e2e-\(shortID).sock")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL)

        // Stage a mock workflow adapter plugin that:
        // - echoes prompt markers so we can assert rendered templates & edited artifacts & git diff
        // - when prompt contains WRITE_FEATURE_FILE, writes feature.swift in cwd so Step 3 receives a real git diff
        // - when prompt contains VIOLATE_READONLY, writes dirty.txt to trigger the read-only guard warning
        let mockPluginDir = paths.pluginsDirectory.appendingPathComponent("mock-wf", isDirectory: true)
        try FileManager.default.createDirectory(at: mockPluginDir, withIntermediateDirectories: true)

        let adapterScriptURL = mockPluginDir.appendingPathComponent("adapter.ts")
        let adapterScript = """
        import { writeFileSync } from "node:fs";
        import { join } from "node:path";

        let sessionCounter = 0;
        const sessionCwd = new Map<string, string>();

        function writeJSON(obj: unknown): void {
          process.stdout.write(JSON.stringify(obj) + "\\n");
        }
        function emitEvent(event: Record<string, unknown>): void {
          writeJSON({ jsonrpc: "2.0", method: "event.emit", params: { event } });
        }
        function emitCompleted(sid: string, exitStatus: string, summary: string): void {
          writeJSON({
            jsonrpc: "2.0",
            method: "turn.completed",
            params: { provider_session_id: sid, exit_status: exitStatus, summary },
          });
        }

        function handleTurn(sid: string, cwd: string, prompt: string, modeTag: string): void {
          if (prompt.includes("WRITE_FEATURE_FILE")) {
            writeFileSync(join(cwd, "feature.swift"), "public let m4Feature = 42\\n", "utf8");
          }
          if (prompt.includes("VIOLATE_READONLY")) {
            writeFileSync(join(cwd, "dirty_readonly.txt"), "oops\\n", "utf8");
          }
          emitEvent({
            type: "text.delta",
            delta: `[${modeTag}:${sid}] ${prompt}`,
          });
          emitCompleted(sid, "passed", `Completed ${modeTag}`);
        }

        async function main(): Promise<void> {
          const decoder = new TextDecoder();
          let buffer = "";
          for await (const chunk of Bun.stdin.stream()) {
            buffer += decoder.decode(chunk, { stream: true });
            let idx: number;
            while ((idx = buffer.indexOf("\\n")) !== -1) {
              const line = buffer.slice(0, idx).trim();
              buffer = buffer.slice(idx + 1);
              if (!line) continue;
              const req = JSON.parse(line);
              const id = req.id ?? null;
              const method = String(req.method ?? "");
              const params = (req.params as Record<string, unknown>) ?? {};

              if (method === "adapter.init") {
                writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
              } else if (method === "session.start") {
                sessionCounter++;
                const sid = `wf-sess-${sessionCounter}`;
                const cwd = String(params.cwd ?? process.cwd());
                sessionCwd.set(sid, cwd);
                writeJSON({ jsonrpc: "2.0", id, result: { provider_session_id: sid } });
                handleTurn(sid, cwd, String(params.prompt ?? ""), "START");
              } else if (method === "session.resume") {
                const sid = String(params.provider_session_id ?? `wf-resumed`);
                const cwd = String(params.cwd ?? sessionCwd.get(sid) ?? process.cwd());
                sessionCwd.set(sid, cwd);
                writeJSON({ jsonrpc: "2.0", id, result: { provider_session_id: sid } });
                handleTurn(sid, cwd, String(params.prompt ?? ""), "RESUME");
              } else if (method === "adapter.shutdown") {
                writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
                setTimeout(() => process.exit(0), 10);
              } else {
                writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
              }
            }
          }
        }
        void main();
        """
        try Data(adapterScript.utf8).write(to: adapterScriptURL)

        let manifestJSON = """
        {
          "schema_version": 1,
          "id": "mock-wf",
          "name": "Mock Workflow Adapter",
          "version": "1.0.0",
          "transport": {
            "type": "adapter_stdio",
            "command": ["bun", "run", "\(adapterScriptURL.path)"]
          },
          "capabilities": {
            "read_only_mode": true,
            "resume_session": true,
            "mid_run_steer": true
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: mockPluginDir.appendingPathComponent("plugin.json"))

        // Stage a project-level 3-step workflow in <repo>/.tandock/workflows/
        let projWfDir = repoDir.appendingPathComponent(".tandock/workflows", isDirectory: true)
        try FileManager.default.createDirectory(at: projWfDir, withIntermediateDirectories: true)
        let workflowJSON = """
        {
          "id": "e2e-three-step",
          "name": "E2E 3-Step Workflow",
          "steps": [
            {
              "name": "Plan",
              "plugin": "mock-wf",
              "mode": "read_only",
              "output_artifact": "plan.md",
              "gate_after": true,
              "prompt_template": "PLAN_STEP title={{task.title}} desc={{task.description}}"
            },
            {
              "name": "Implement",
              "plugin": "mock-wf",
              "mode": "workspace_write",
              "prompt_template": "WRITE_FEATURE_FILE IMPL_STEP plan={{artifact.plan.md}}"
            },
            {
              "name": "Review",
              "plugin": "mock-wf",
              "mode": "read_only",
              "output_artifact": "review.md",
              "prompt_template": "REVIEW_STEP plan={{artifact.plan.md}} DIFF_START {{git.diff}} DIFF_END"
            }
          ]
        }
        """
        try Data(workflowJSON.utf8).write(to: projWfDir.appendingPathComponent("e2e.json"))

        try TandockNativeDatabase.prepare(at: paths.databaseURL)
        try seedProject(at: paths.databaseURL, id: "proj-e2e", name: "E2ERepo", repoPath: repoDir.path)

        let server = try TandockDaemonServer(
            paths: paths,
            daemonVersion: "0.4.0-test",
            pluginRuntimeConfig: TandockPluginRuntimeConfig(
                bunExecutablePath: bunPath,
                runtimeEntryPath: runtimeEntry.path
            )
        )
        try server.start()
        defer { server.stop() }

        let client = TandockDaemonClient(paths: paths, timeoutSeconds: 15)

        // 1. workflow.list includes project-level e2e-three-step
        let listedWorkflows = try client.listWorkflows(projectID: "proj-e2e")
        #expect(listedWorkflows.workflows.contains { $0.id == "e2e-three-step" && $0.source == .project })

        // 2. task.create expands workflow into 3 steps and creates isolated worktree
        let created = try client.createTask(
            TaskCreateParams(
                projectID: "proj-e2e",
                title: "Build M4 Orchestrator",
                description: "Wire multi-step handoff",
                workflowID: "e2e-three-step",
                useWorktree: true
            )
        )
        #expect(created.steps.count == 3)
        let step1 = created.steps[0]
        let step2 = created.steps[1]
        let worktreePath = try #require(created.task.worktreePath)

        // 3. Start Step 1 -> produces plan.md in <dataRoot>/tasks/<todoID>/plan.md and stops at waiting_gate
        _ = try client.startTask(TaskStartParams(todoID: created.task.id))

        let gateDetail = try waitForTaskDetail(client: client, todoID: created.task.id, timeout: 6.0) { detail in
            detail.steps[0].status == .waitingGate
        }
        #expect(gateDetail.steps[0].status == .waitingGate)
        #expect(gateDetail.task.attentionState == .gateWaiting)
        #expect(gateDetail.steps[1].status == .pending)
        #expect(gateDetail.steps[2].status == .pending)

        // Verify plan.md was persisted to dataRoot/tasks/<todoID>/plan.md and NOT inside the git worktree
        let planArtifactV1 = try #require(gateDetail.artifacts.first { $0.name == "plan.md" })
        #expect(planArtifactV1.version == 1)
        #expect(planArtifactV1.filePath.hasPrefix(paths.taskArtifactsDirectory(todoID: created.task.id).path))
        #expect(FileManager.default.fileExists(atPath: planArtifactV1.filePath))
        #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: worktreePath).appendingPathComponent("plan.md").path))
        // Verify AGENTS.md was automatically injected into Step 1 prompt
        #expect(planArtifactV1.contentText?.contains("SHARED_RULE: Always keep functions pure.") == true)

        // 4. step.approveGate with edited plan.md -> auto-starts Step 2 -> auto-advances to Step 3!
        let editedPlan = "EDITED_PLAN_CONTENT: Build feature.swift cleanly"
        let gateResult = try client.approveStepGate(
            StepApproveGateParams(
                todoID: created.task.id,
                stepID: step1.id,
                editedArtifactContent: editedPlan,
                autoStartNext: true
            )
        )
        #expect(gateResult.approvedStep.status == .passed)
        #expect(gateResult.updatedArtifact?.version == 2)
        #expect(gateResult.nextStepStarted?.step.id == step2.id)

        // Wait for both Step 2 AND Step 3 to auto-complete!
        let completedPipeline = try waitForTaskDetail(client: client, todoID: created.task.id, timeout: 8.0) { detail in
            detail.steps[1].status == .passed && detail.steps[2].status == .passed
        }
        #expect(completedPipeline.steps[1].status == .passed)
        #expect(completedPipeline.steps[2].status == .passed)
        #expect(completedPipeline.task.attentionState == .reviewReady)

        // Verify Step 2 received the EDITED plan.md content
        let step2Events = try client.replayEvents(todoID: created.task.id, stepID: step2.id, afterSeq: 0).events
        let step2Text = step2Events.filter { $0.eventType == "text.delta" }.map(\.payloadJSON).joined()
        #expect(step2Text.contains("EDITED_PLAN_CONTENT: Build feature.swift cleanly"))

        // Verify Step 3 received both edited plan.md AND real git diff of feature.swift, and persisted review.md
        let reviewArtifact = try #require(completedPipeline.artifacts.last { $0.name == "review.md" })
        #expect(FileManager.default.fileExists(atPath: reviewArtifact.filePath))
        let reviewText = try #require(reviewArtifact.contentText)
        #expect(reviewText.contains("EDITED_PLAN_CONTENT: Build feature.swift cleanly"))
        #expect(reviewText.contains("feature.swift"))
        #expect(reviewText.contains("public let m4Feature = 42"))

        // 5. step.rerun on Step 2 with feedback -> reuses provider_session_id via session.resume
        let beforeRerunSeq = try client.replayEvents(todoID: created.task.id, stepID: step2.id, afterSeq: 0).lastSeq
        let rerunResult = try client.rerunStep(
            StepRerunParams(
                todoID: created.task.id,
                stepID: step2.id,
                feedback: "RERUN_FEEDBACK: handle edge cases"
            )
        )
        #expect(rerunResult.resumed == true)
        #expect(rerunResult.step.attemptCount == 2)
        #expect(rerunResult.providerSessionID == completedPipeline.steps[1].providerSessionID)

        // Wait for rerun to emit RESUME text and return to passed
        let afterRerunDetail = try waitForTaskDetail(client: client, todoID: created.task.id, timeout: 6.0) { detail in
            detail.steps[1].status == .passed && detail.steps[1].attemptCount == 2
        }
        #expect(afterRerunDetail.steps[1].status == .passed)
        let rerunEvents = try client.replayEvents(todoID: created.task.id, stepID: step2.id, afterSeq: beforeRerunSeq).events
        let rerunText = rerunEvents.filter { $0.eventType == "text.delta" }.map(\.payloadJSON).joined()
        #expect(rerunText.contains("RESUME:"))
        #expect(rerunText.contains("RERUN_FEEDBACK: handle edge cases"))

        // 6. Read-only guard check: append a read_only step that violates read-only and verify warning event
        let appended = try client.appendStep(
            StepAppendParams(
                todoID: created.task.id,
                name: "Read-Only Audit",
                pluginID: "mock-wf",
                executionMode: .readOnly,
                promptTemplate: "VIOLATE_READONLY check"
            )
        )
        _ = try client.startTask(TaskStartParams(todoID: created.task.id, stepID: appended.step.id))
        _ = try waitForTaskDetail(client: client, todoID: created.task.id, timeout: 6.0) { detail in
            detail.steps.first(where: { $0.id == appended.step.id })?.status == .passed
        }
        let roEvents = try client.replayEvents(todoID: created.task.id, stepID: appended.step.id, afterSeq: 0).events
        let hasReadOnlyWarning = roEvents.contains {
            $0.eventType == "stage.status"
                && $0.payloadJSON.contains("warning")
                && $0.payloadJSON.contains("dirty_readonly.txt")
        }
        #expect(hasReadOnlyWarning == true)

        // 7. task.complete records final_commit and cleans up worktree
        let finished = try client.completeTask(TaskCompleteParams(todoID: created.task.id, cleanupWorktree: true))
        #expect(finished.task.status == .done)
        #expect(finished.finalCommit?.isEmpty == false)
        #expect(finished.worktreeCleaned == true)
        #expect(!FileManager.default.fileExists(atPath: worktreePath))
    }

    // MARK: - 4. Custom Workflow Save / Override / Delete Persistence RPC

    @Test("workflow.save and workflow.delete persist to workflows directory, override builtins, restore on delete, and reject invalid inputs")
    func workflowSaveAndDeletePersistenceOverrideAndRestore() throws {
        let dataRoot = try makeTempDirectory(prefix: "td-wf-crud")
        defer { try? FileManager.default.removeItem(at: dataRoot) }

        let socketURL = URL(fileURLWithPath: "/tmp/tandockd-wfcrud-\(UUID().uuidString.prefix(8)).sock")
        let paths = TandockDaemonPaths(dataRoot: dataRoot, socketURL: socketURL)
        try TandockNativeDatabase.prepare(at: paths.databaseURL)

        let server = try TandockDaemonServer(paths: paths, daemonVersion: "0.4.0-wfcrud")
        try server.start()
        defer { server.stop() }

        let client = TandockDaemonClient(socketURL: socketURL, timeoutSeconds: 5)

        // 1. Save a brand new custom workflow
        let custom = TandockWorkflowDefinition(
            id: "security-audit",
            name: "安全审计与修复",
            description: "先只读安全审计，再自动修复",
            steps: [
                TandockWorkflowStepDefinition(
                    name: "安全审计",
                    plugin: "codex",
                    mode: .readOnly,
                    promptTemplate: "Audit {{task.title}}",
                    outputArtifact: "audit.md",
                    gateAfter: true
                ),
                TandockWorkflowStepDefinition(
                    name: "修复实现",
                    plugin: "claude-code",
                    mode: .workspaceWrite,
                    promptTemplate: "Fix issues from {{prev.artifact}}"
                )
            ],
            source: .global
        )

        let saveResult = try client.saveWorkflow(custom)
        #expect(saveResult.workflow.id == "security-audit")
        #expect(saveResult.workflow.source == .global)
        #expect(saveResult.workflows.contains { $0.id == "security-audit" && $0.steps.count == 2 })

        let expectedFile = paths.workflowsDirectory.appendingPathComponent("security-audit.json")
        #expect(FileManager.default.fileExists(atPath: expectedFile.path))

        // Immediately visible via workflow.list
        let listedAfterSave = try client.listWorkflows()
        let fetchedCustom = try #require(listedAfterSave.workflows.first { $0.id == "security-audit" })
        #expect(fetchedCustom.name == "安全审计与修复")
        #expect(fetchedCustom.steps[0].gateAfter == true)
        #expect(fetchedCustom.steps[0].outputArtifact == "audit.md")

        // 2. Override a builtin workflow, then delete to restore builtin
        let overrideBuiltin = TandockWorkflowDefinition(
            id: TandockWorkflowLoader.planCodeReviewID,
            name: "自定义三段式",
            steps: [
                TandockWorkflowStepDefinition(
                    name: "自定义规划",
                    plugin: "antigravity",
                    mode: .readOnly,
                    outputArtifact: "plan.md",
                    gateAfter: true
                )
            ],
            source: .global
        )
        let overrideResult = try client.saveWorkflow(overrideBuiltin)
        let overriddenInList = try #require(overrideResult.workflows.first { $0.id == TandockWorkflowLoader.planCodeReviewID })
        #expect(overriddenInList.source == .global)
        #expect(overriddenInList.name == "自定义三段式")

        let restoreResult = try client.deleteWorkflow(id: TandockWorkflowLoader.planCodeReviewID)
        #expect(restoreResult.deleted == true)
        let restoredBuiltin = try #require(restoreResult.workflows.first { $0.id == TandockWorkflowLoader.planCodeReviewID })
        #expect(restoredBuiltin.source == .builtin)
        #expect(restoredBuiltin.steps.count == 3)

        // 3. Delete custom workflow removes file and disappears from workflow.list
        let deleteCustomResult = try client.deleteWorkflow(id: "security-audit")
        #expect(deleteCustomResult.deleted == true)
        #expect(!FileManager.default.fileExists(atPath: expectedFile.path))
        #expect(!deleteCustomResult.workflows.contains { $0.id == "security-audit" })

        let listedAfterDelete = try client.listWorkflows()
        #expect(!listedAfterDelete.workflows.contains { $0.id == "security-audit" })

        // 4. Reject invalid workflow ID (path traversal) with validation error
        let invalidID = TandockWorkflowDefinition(
            id: "../escape",
            name: "Bad ID",
            steps: [TandockWorkflowStepDefinition(name: "Run", plugin: "codex")]
        )
        let badResp = try client.callRaw(
            method: "workflow.save",
            params: try .fromEncodable(WorkflowSaveParams(workflow: invalidID))
        )
        #expect(badResp.error?.code == JSONRPCError.validationError)
    }

    // MARK: - Helpers

    private func waitForTaskDetail(
        client: TandockDaemonClient,
        todoID: String,
        timeout: TimeInterval,
        predicate: (TandockTaskDetail) -> Bool
    ) throws -> TandockTaskDetail {
        let deadline = Date().addingTimeInterval(timeout)
        var latest = try client.getTask(todoID: todoID)
        while Date() < deadline {
            if predicate(latest) {
                return latest
            }
            usleep(30_000)
            latest = try client.getTask(todoID: todoID)
        }
        return latest
    }

    private func initGitRepo(at url: URL) throws {
        try runGitCommand(["-C", url.path, "init"])
        try runGitCommand(["-C", url.path, "config", "user.email", "tandock-test@example.com"])
        try runGitCommand(["-C", url.path, "config", "user.name", "Tandock Test"])
        try Data("# Test Repo\n".utf8).write(to: url.appendingPathComponent("README.md"))
        try runGitCommand(["-C", url.path, "add", "README.md"])
        try runGitCommand(["-C", url.path, "commit", "-m", "initial commit"])
    }

    private func runGitCommand(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        process.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(decoding: errData, as: UTF8.self)
            throw TandockWorktreeError.gitCommandFailed(command: arguments.joined(separator: " "), stderr: errText)
        }
    }
}
