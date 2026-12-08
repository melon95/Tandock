import AppKit
import SwiftUI
import TandockCore

// MARK: - Editable Workflow Draft Models

private struct EditableWorkflowStep: Identifiable, Equatable {
    let id: UUID
    var name: String
    var plugin: String
    var mode: TandockStepExecutionMode
    var promptTemplate: String
    var outputArtifact: String
    var gateAfter: Bool

    init(
        id: UUID = UUID(),
        name: String = "执行步骤",
        plugin: String = "claude-code",
        mode: TandockStepExecutionMode = .workspaceWrite,
        promptTemplate: String = "{{task.title}}\n\n{{task.description}}",
        outputArtifact: String = "",
        gateAfter: Bool = false
    ) {
        self.id = id
        self.name = name
        self.plugin = plugin
        self.mode = mode
        self.promptTemplate = promptTemplate
        self.outputArtifact = outputArtifact
        self.gateAfter = gateAfter
    }

    init(from step: TandockWorkflowStepDefinition) {
        self.id = UUID()
        self.name = step.name
        self.plugin = step.plugin
        self.mode = step.mode
        self.promptTemplate = step.promptTemplate
        self.outputArtifact = step.outputArtifact ?? ""
        self.gateAfter = step.gateAfter
    }

    func toDefinition() -> TandockWorkflowStepDefinition {
        TandockWorkflowStepDefinition(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            plugin: plugin.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: mode,
            promptTemplate: promptTemplate,
            outputArtifact: outputArtifact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : outputArtifact.trimmingCharacters(in: .whitespacesAndNewlines),
            gateAfter: gateAfter
        )
    }
}

private struct WorkflowEditorState: Identifiable {
    let id = UUID()
    let isNew: Bool
    var workflowID: String
    var name: String
    var description: String
    var steps: [EditableWorkflowStep]

    init(editing workflow: TandockWorkflowDefinition?, defaultPluginID: String) {
        if let workflow {
            self.isNew = false
            self.workflowID = workflow.id
            self.name = workflow.name
            self.description = workflow.description ?? ""
            self.steps = workflow.steps.map(EditableWorkflowStep.init(from:))
        } else {
            self.isNew = true
            self.workflowID = "custom-workflow-\(Int(Date().timeIntervalSince1970) % 10000)"
            self.name = ""
            self.description = ""
            self.steps = [
                EditableWorkflowStep(
                    name: "方案规划",
                    plugin: defaultPluginID,
                    mode: .readOnly,
                    promptTemplate: "为任务《{{task.title}}》制定方案：\n{{task.description}}",
                    outputArtifact: "plan.md",
                    gateAfter: true
                ),
                EditableWorkflowStep(
                    name: "代码实现",
                    plugin: defaultPluginID,
                    mode: .workspaceWrite,
                    promptTemplate: "严格按以下方案实现并自测：\n{{prev.artifact}}"
                )
            ]
        }
    }
    init(duplicating workflow: TandockWorkflowDefinition) {
        self.isNew = true
        self.workflowID = "\(workflow.id)-copy-\(Int(Date().timeIntervalSince1970) % 1000)"
        self.name = "\(workflow.name) (副本)"
        self.description = workflow.description ?? ""
        self.steps = workflow.steps.map(EditableWorkflowStep.init(from:))
    }
}

// MARK: - Workflow Settings View

struct WorkflowSettingsView: View {
    @ObservedObject var model: TaskWorkbenchModel
    @State private var editorState: WorkflowEditorState?
    @State private var pendingDeleteWorkflow: TandockWorkflowDefinition?

    private var builtinIDs: Set<String> {
        Set(TandockWorkflowLoader.builtinWorkflows().map(\.id))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自定义协作工作流")
                        .font(.system(size: 13, weight: .semibold))
                    Text("自由编排多步 CLI 协作流，保存后首页极速创建条立即可选。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    editorState = WorkflowEditorState(editing: nil, defaultPluginID: model.defaultPluginID)
                } label: {
                    Label("新建工作流", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            if let err = model.errorMessage, !err.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.tandockErr)
                        .font(.caption)
                    Text(err)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button { model.errorMessage = nil } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }
                    .buttonStyle(TandockPlainButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.tandockErr.opacity(0.10))
            }

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.workflows) { workflow in
                        workflowCard(workflow)
                    }
                }
                .padding(16)
            }
        }
        .onAppear {
            Task {
                await model.refreshAll()
            }
        }
        .sheet(item: $editorState) { state in
            WorkflowEditorSheetView(
                model: model,
                initialState: state,
                onDismiss: { editorState = nil }
            )
        }
        .confirmationDialog(
            pendingDeleteDialogTitle,
            isPresented: Binding(
                get: { pendingDeleteWorkflow != nil },
                set: { if !$0 { pendingDeleteWorkflow = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let wf = pendingDeleteWorkflow {
                let overridesBuiltin = wf.source == .global && builtinIDs.contains(wf.id)
                Button(overridesBuiltin ? "恢复默认" : "删除工作流", role: .destructive) {
                    let targetID = wf.id
                    pendingDeleteWorkflow = nil
                    Task {
                        _ = await model.deleteWorkflow(id: targetID)
                    }
                }
                Button("取消", role: .cancel) {
                    pendingDeleteWorkflow = nil
                }
            }
        } message: {
            if let wf = pendingDeleteWorkflow {
                let overridesBuiltin = wf.source == .global && builtinIDs.contains(wf.id)
                Text(overridesBuiltin
                     ? "将移除您对内置工作流「\(wf.name)」的自定义覆盖，恢复为系统默认定义。"
                     : "确定要删除自定义工作流「\(wf.name)」吗？此操作不可撤销。")
            }
        }
    }

    private var pendingDeleteDialogTitle: String {
        guard let wf = pendingDeleteWorkflow else { return "" }
        let overridesBuiltin = wf.source == .global && builtinIDs.contains(wf.id)
        return overridesBuiltin ? "恢复默认工作流「\(wf.name)」？" : "删除工作流「\(wf.name)」？"
    }

    private func workflowCard(_ workflow: TandockWorkflowDefinition) -> some View {
        let isGlobalCustom = workflow.source == .global
        let overridesBuiltin = isGlobalCustom && builtinIDs.contains(workflow.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(workflow.name)
                    .font(.system(size: 13, weight: .semibold))

                Text(workflow.id)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))

                sourceBadge(workflow.source)

                Spacer()

                Button("复制为新工作流") {
                    editorState = WorkflowEditorState(duplicating: workflow)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("编辑") {
                    editorState = WorkflowEditorState(editing: workflow, defaultPluginID: model.defaultPluginID)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if isGlobalCustom {
                    Button(overridesBuiltin ? "恢复默认" : "删除", role: .destructive) {
                        pendingDeleteWorkflow = workflow
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isSubmitting)
                }
            }

            if let desc = workflow.description, !desc.isEmpty {
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(workflow.steps.enumerated()), id: \.offset) { index, step in
                        if index > 0 {
                            Text("→")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        HStack(spacing: 4) {
                            Text("\(index + 1). \(step.name)")
                                .font(.system(size: 11, weight: .medium))
                            Text("(\(step.plugin))")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if step.gateAfter {
                                Text("⏸")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Color.tandockWarn)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
        }
        .padding(12)
        .tandockCard(cornerRadius: TandockMetrics.radiusCard, elevated: false)
    }

    private func sourceBadge(_ source: TandockWorkflowSource) -> some View {
        let (title, color): (String, Color) = {
            switch source {
            case .builtin: ("内置", Color.secondary)
            case .global: ("自定义", Color.tandockAccent)
            case .project: ("项目级", Color.tandockOK)
            }
        }()
        return Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.12), in: Capsule())
    }
}

// MARK: - Visual Workflow Editor Sheet

private struct WorkflowEditorSheetView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let onDismiss: () -> Void

    @State private var isNew: Bool
    @State private var workflowID: String
    @State private var name: String
    @State private var description: String
    @State private var steps: [EditableWorkflowStep]
    @State private var validationError: String?

    init(
        model: TaskWorkbenchModel,
        initialState: WorkflowEditorState,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.onDismiss = onDismiss
        _isNew = State(initialValue: initialState.isNew)
        _workflowID = State(initialValue: initialState.workflowID)
        _name = State(initialValue: initialState.name)
        _description = State(initialValue: initialState.description)
        _steps = State(initialValue: initialState.steps)
    }

    private var availablePlugins: [(id: String, name: String)] {
        var list: [(id: String, name: String)] = model.plugins.map { (id: $0.id, name: $0.name) }
        if list.isEmpty {
            list = [
                (id: "antigravity", name: "Antigravity CLI"),
                (id: "claude-code", name: "Claude Code"),
                (id: "codex", name: "Codex CLI")
            ]
        }
        // Ensure any plugin ID already used by steps is selectable
        for step in steps where !list.contains(where: { $0.id == step.plugin }) {
            list.append((id: step.plugin, name: step.plugin))
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(isNew ? "新建工作流" : "编辑工作流")
                    .font(.headline)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TandockFormRow(label: "工作流 ID", hint: "仅支持字母、数字、-、_") {
                        TextField("例如：security-audit", text: $workflowID)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .disabled(!isNew)
                    }

                    TandockFormRow(label: "工作流名称") {
                        TextField("例如：安全审计 → 修复 → 回归测试", text: $name)
                            .textFieldStyle(.roundedBorder)
                    }

                    TandockFormRow(label: "工作流说明") {
                        TextField("可选，简要描述该工作流的适用场景", text: $description)
                            .textFieldStyle(.roundedBorder)
                    }

                    Divider()

                    HStack {
                        Text("步骤编排（\(steps.count) 步）")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Button {
                            steps.append(
                                EditableWorkflowStep(
                                    name: "步骤 \(steps.count + 1)",
                                    plugin: model.defaultPluginID,
                                    mode: .workspaceWrite,
                                    promptTemplate: "{{task.title}}\n\n{{prev.artifact}}"
                                )
                            )
                        } label: {
                            Label("添加步骤", systemImage: "plus")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ForEach(Array(steps.enumerated()), id: \.element.id) { index, _ in
                        stepEditorCard(index: index)
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: .infinity)

            if let validationError {
                Label(validationError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.tandockErr)
            }

            Divider()

            HStack {
                Spacer()
                Button("取消", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Button("保存工作流") {
                    saveWorkflow()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSubmitting)
            }
        }
        .padding(18)
        .frame(width: 680, height: 560)
    }

    private func stepEditorCard(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("步骤 \(index + 1)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.tandockAccent)

                Spacer()

                Button {
                    guard index > 0 else { return }
                    steps.swapAt(index, index - 1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 10))
                .disabled(index == 0)
                .help("上移步骤")

                Button {
                    guard index < steps.count - 1 else { return }
                    steps.swapAt(index, index + 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 10))
                .disabled(index == steps.count - 1)
                .help("下移步骤")

                Button {
                    guard steps.count > 1 else { return }
                    steps.remove(at: index)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(steps.count > 1 ? Color.tandockErr : Color.secondary)
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 10))
                .disabled(steps.count <= 1)
                .help("删除步骤")
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("步骤名称")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("例如：方案规划", text: $steps[index].name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("CLI 插件")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $steps[index].plugin) {
                        ForEach(availablePlugins, id: \.id) { plugin in
                            Text(plugin.name).tag(plugin.id)
                        }
                    }
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("权限模式")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $steps[index].mode) {
                        Text("只读 (read_only)").tag(TandockStepExecutionMode.readOnly)
                        Text("可写 (workspace_write)").tag(TandockStepExecutionMode.workspaceWrite)
                        Text("完全权限 (full_access)").tag(TandockStepExecutionMode.fullAccess)
                        Text("原生 PTY (pty_native)").tag(TandockStepExecutionMode.ptyNative)
                    }
                    .labelsHidden()
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("输出产物名（可选）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("例如：plan.md", text: $steps[index].outputArtifact)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                }
                .frame(width: 200)

                Toggle("步骤完成后人工卡点确认 (gate_after)", isOn: $steps[index].gateAfter)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .padding(.top, 14)

                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Prompt 模板")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("点击下方变量一键插入")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Self.templateVariables, id: \.self) { token in
                            let isDimmedFirstStep = (index == 0 && token == "{{prev.artifact}}")
                            Button {
                                insertTemplateToken(token, at: index)
                            } label: {
                                Text(token)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(isDimmedFirstStep ? Color.secondary.opacity(0.55) : Color.tandockAccentText)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        (isDimmedFirstStep ? Color.primary.opacity(0.03) : Color.tandockAccent.opacity(0.10)),
                                        in: RoundedRectangle(cornerRadius: TandockMetrics.radiusChip, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .opacity(isDimmedFirstStep ? 0.6 : 1)
                            .help(isDimmedFirstStep ? "第 1 步没有上一步产物，通常仅在后续步骤使用" : "点击插入 \(token)")
                        }
                    }
                }

                TextEditor(text: $steps[index].promptTemplate)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(height: 96)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22)) }
            }
        }
        .padding(11)
        .tandockCard(cornerRadius: TandockMetrics.cornerRadius + 2, elevated: false)
    }

    private static let templateVariables: [String] = [
        "{{task.title}}",
        "{{task.description}}",
        "{{prev.artifact}}",
        "{{artifact.plan.md}}",
        "{{git.diff}}",
        "{{project.context}}"
    ]

    private func insertTemplateToken(_ token: String, at index: Int) {
        guard steps.indices.contains(index) else { return }
        let current = steps[index].promptTemplate
        if current.isEmpty || current.hasSuffix(" ") || current.hasSuffix("\n") {
            steps[index].promptTemplate += token
        } else {
            steps[index].promptTemplate += " \(token)"
        }
    }

    private func saveWorkflow() {
        let trimmedID = workflowID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TandockWorkflowLoader.isValidWorkflowID(trimmedID) else {
            validationError = "工作流 ID 仅支持字母、数字、连字符 (-) 和下划线 (_)"
            return
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            validationError = "请输入工作流名称"
            return
        }
        guard !steps.isEmpty else {
            validationError = "至少需要保留 1 个步骤"
            return
        }
        for (idx, step) in steps.enumerated() {
            if step.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                validationError = "第 \(idx + 1) 个步骤的名称不能为空"
                return
            }
            if step.plugin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                validationError = "第 \(idx + 1) 个步骤的 CLI 插件不能为空"
                return
            }
        }

        validationError = nil
        let definition = TandockWorkflowDefinition(
            id: trimmedID,
            name: trimmedName,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : description.trimmingCharacters(in: .whitespacesAndNewlines),
            steps: steps.map { $0.toDefinition() },
            source: .global
        )

        Task {
            if await model.saveWorkflow(definition) != nil {
                onDismiss()
            } else {
                validationError = model.errorMessage ?? "保存工作流失败"
            }
        }
    }
}

// MARK: - Plugin Runtime Settings View

struct PluginRuntimeSettingsView: View {
    @ObservedObject var model: TaskWorkbenchModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("CLI 插件运行时（Bun 常驻宿主）")
                            .font(.system(size: 13, weight: .semibold))
                        Circle()
                            .fill(connectionColor)
                            .frame(width: 7, height: 7)
                        Text(model.connectionState.statusLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("新增 CLI 只需放入 plugins 目录热重载，主程序零发版。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Task { await model.reloadPlugins() }
                } label: {
                    Label("热重载", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isCheckingPluginHealth || !model.connectionState.isConnected)

                Button {
                    Task { await model.runPluginHealthCheck() }
                } label: {
                    Label("全部体检", systemImage: "stethoscope")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.isCheckingPluginHealth || !model.connectionState.isConnected)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !model.connectionState.isConnected {
                        HStack {
                            Text("守护进程 tandockd 未连接，无法探测插件运行时。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("重新连接") {
                                Task { await model.refreshAll() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(12)
                        .tandockCard(cornerRadius: TandockMetrics.cornerRadius, elevated: false)
                    } else if model.plugins.isEmpty {
                        Text("尚未发现已安装的 CLI 插件。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(model.plugins) { plugin in
                            let health = model.pluginHealthChecks.first { $0.pluginID == plugin.id }
                            pluginRow(plugin: plugin, health: health)
                        }
                    }

                    if !model.pluginWarnings.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("扫描警告")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.tandockWarn)
                            ForEach(model.pluginWarnings, id: \.directory) { warning in
                                Text("\(warning.directory): \(warning.error)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.tandockWarn.opacity(0.08), in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius))
                    }
                }
                .padding(16)
            }
        }
        .onAppear {
            Task {
                await model.refreshAll()
                if model.connectionState.isConnected && model.pluginHealthChecks.isEmpty {
                    _ = await model.runPluginHealthCheck()
                }
            }
        }
    }

    private func pluginRow(plugin: TandockPluginSummary, health: TandockPluginHealthCheckItem?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(plugin.name)
                    .font(.system(size: 13, weight: .semibold))
                Text(plugin.transportType)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
                Text("v\(plugin.version)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer()
                if let health {
                    Text(health.healthy ? "就绪" : "异常")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(health.healthy ? Color.tandockOK : Color.tandockErr)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            (health.healthy ? Color.tandockOK : Color.tandockErr).opacity(0.12),
                            in: Capsule()
                        )
                } else if model.isCheckingPluginHealth {
                    ProgressView().controlSize(.mini)
                }
            }

            if let health {
                if let path = health.resolvedPath, !path.isEmpty {
                    Text("\(path)\(health.version.map { " · \($0)" } ?? "")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if !health.healthy && !health.message.isEmpty {
                    Text(health.message)
                        .font(.caption)
                        .foregroundStyle(Color.tandockErr)
                }
            } else {
                Text(plugin.directory)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if !plugin.customActions.isEmpty {
                HStack(spacing: 5) {
                    Text("扩展能力:")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    ForEach(plugin.customActions, id: \.id) { action in
                        Text(action.label)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.04), in: Capsule())
                    }
                }
            }
        }
        .padding(12)
        .tandockCard(cornerRadius: TandockMetrics.radiusCard, elevated: false)
    }

    private var connectionColor: Color {
        switch model.connectionState {
        case .connected: Color.tandockOK
        case .connecting: Color.tandockWarn
        case .disconnected: Color.tandockErr
        }
    }
}
