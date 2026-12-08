import AppKit
import SwiftUI
import TandockCore

// MARK: - Task Detail View

struct TaskDetailView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let detail: TandockTaskDetail
    var windowWidth: CGFloat = 1240

    private static let inspectorAutoCollapseWidth: CGFloat = 1050

    @State private var drawerTab: TaskDetailDrawerTab = .artifacts
    @State private var inspectorAutoCollapsed = false
    @State private var showingAppendStepSheet = false
    @State private var showingApproveGateSheet = false
    @State private var showingRerunSheet = false
    @State private var showingCompleteConfirmSheet = false
    @State private var steerDraft = ""
    @State private var isNearBottom = true
    @State private var forceScrollToBottomTrigger = 0

    private var activeStep: TandockTaskStep? {
        model.selectedStep
    }

    private var activePlugin: TandockPluginSummary? {
        guard let step = activeStep else { return nil }
        return model.plugin(for: step.pluginID)
    }

    private var isRawOutputMode: Bool {
        model.isPTYMode(for: detail.task.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            taskHeaderAndStepRail
            Divider()

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let error = model.errorMessage, !error.isEmpty {
                        errorBar(error)
                    }
                    if isRawOutputMode {
                        rawOutputReadOnlyArea
                    } else {
                        eventStreamArea
                    }
                    floatingSteerComposer
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if model.detailInspectorVisible {
                    Divider()
                    TaskDetailDrawerView(
                        model: model,
                        detail: detail,
                        selectedTab: $drawerTab
                    )
                    .frame(
                        minWidth: TandockMetrics.inspectorMinWidth,
                        idealWidth: TandockMetrics.inspectorWidth,
                        maxWidth: TandockMetrics.inspectorMaxWidth
                    )
                    .frame(width: TandockMetrics.inspectorWidth)
                    .transition(.move(edge: .trailing))
                }
            }
            .animation(TandockMotion.panelArea, value: model.detailInspectorVisible)
        }
        .onAppear {
            applyAutoInspectorCollapse(width: windowWidth)
        }
        .onChange(of: windowWidth) { _, newWidth in
            applyAutoInspectorCollapse(width: newWidth)
        }
        .sheet(isPresented: $showingAppendStepSheet) {
            AppendStepSheetView(
                model: model,
                todoID: detail.task.id,
                isPresented: $showingAppendStepSheet
            )
        }
        .sheet(isPresented: $showingApproveGateSheet) {
            if let step = activeStep {
                ApproveGateSheetView(
                    model: model,
                    detail: detail,
                    step: step,
                    isPresented: $showingApproveGateSheet
                )
            }
        }
        .sheet(isPresented: $showingRerunSheet) {
            if let step = activeStep {
                RerunStepSheetView(
                    model: model,
                    todoID: detail.task.id,
                    step: step,
                    isPresented: $showingRerunSheet
                )
            }
        }
        .sheet(isPresented: $showingCompleteConfirmSheet) {
            CompleteTaskConfirmationSheetView(
                model: model,
                detail: detail,
                isPresented: $showingCompleteConfirmSheet
            )
        }
    }

    private func applyAutoInspectorCollapse(width: CGFloat) {
        if width < Self.inspectorAutoCollapseWidth {
            guard model.detailInspectorVisible else { return }
            inspectorAutoCollapsed = true
            withAnimation(TandockMotion.panelArea) {
                model.detailInspectorVisible = false
            }
        } else if inspectorAutoCollapsed {
            inspectorAutoCollapsed = false
            withAnimation(TandockMotion.panelArea) {
                model.detailInspectorVisible = true
            }
        }
    }

    // MARK: - Task Header + Horizontal Workflow Step Rail

    private var taskHeaderAndStepRail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let project = model.project(for: detail.task.projectID) {
                    TandockProjectBadge(projectID: project.id, name: project.name)
                }

                Text(detail.task.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                branchBadge

                TandockIconToggle(
                    systemImage: "sidebar.right",
                    isOn: model.detailInspectorVisible,
                    showBorder: false,
                    help: model.detailInspectorVisible ? "收起右侧检查器 (⌘⌥→)" : "展开右侧检查器 (⌘⌥→)"
                ) {
                    inspectorAutoCollapsed = false
                    withAnimation(TandockMotion.panelArea) {
                        model.toggleDetailInspector()
                    }
                }

                if detail.task.status != .done {
                    TandockIconButton(
                        systemImage: "checkmark",
                        variant: .success,
                        disabled: model.isSubmitting,
                        help: "验收完成并移至「已完成」"
                    ) {
                        showingCompleteConfirmSheet = true
                    }
                }
            }

            // Horizontal Workflow Step Rail
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(detail.steps.enumerated()), id: \.element.id) { index, step in
                            if index > 0 {
                                Text("→")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            let isSelected = activeStep?.id == step.id
                            Button {
                                model.selectStep(step.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Text(stepMarkerGlyph(step.status))
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(stepTint(step.status))
                                    Text("\(index + 1). \(step.name)")
                                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                    Text("(\(model.plugin(for: step.pluginID)?.name ?? step.pluginID))")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background {
                                    Capsule()
                                        .fill(isSelected ? Color.tandockAccent.opacity(0.14) : Color(nsColor: .windowBackgroundColor))
                                        .overlay {
                                            Capsule()
                                                .strokeBorder(isSelected ? Color.tandockAccent : Color.tandockHairline)
                                        }
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            showingAppendStepSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("追加步骤")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background {
                                Capsule()
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                    .foregroundStyle(Color.secondary.opacity(0.45))
                            }
                        }
                        .buttonStyle(.plain)
                        .help("动态追加一个新的 Agent 步骤")
                    }
                }

                Spacer(minLength: 6)

                if let step = activeStep {
                    stepActionButtons(for: step)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Color.tandockChrome.opacity(0.55))
    }

    private var branchBadge: some View {
        let label: String = {
            if let branch = detail.task.branchName, !branch.isEmpty {
                return branch
            }
            if let worktree = detail.task.worktreePath, !worktree.isEmpty {
                return URL(fileURLWithPath: worktree).lastPathComponent
            }
            return "主工作区"
        }()
        return Label(label, systemImage: "arrow.triangle.branch")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                Color(nsColor: .windowBackgroundColor),
                in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(Color.tandockHairline)
            }
            .lineLimit(1)
    }

    private func stepMarkerGlyph(_ status: TandockStepStatus) -> String {
        switch status {
        case .passed: "✓"
        case .running: "●"
        case .waitingApproval, .waitingGate: "⏸"
        case .failed: "✕"
        case .changesRequested: "↺"
        case .skipped: "–"
        case .pending: "○"
        }
    }

    @ViewBuilder
    private func stepActionButtons(for step: TandockTaskStep) -> some View {
        HStack(spacing: 6) {
            if step.status == .waitingGate {
                Button {
                    showingApproveGateSheet = true
                } label: {
                    Label("批准卡点并继续下一步", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.tandockOK)
                .controlSize(.small)
                .disabled(model.isSubmitting)
            }

            if step.status == .running {
                Button {
                    Task { _ = await model.interruptStep(todoID: detail.task.id, stepID: step.id) }
                } label: {
                    Label("打断", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(Color.tandockErr)
                .controlSize(.small)
                .disabled(model.isSubmitting)
            } else if step.status == .pending || step.status == .failed || step.status == .changesRequested {
                Button {
                    Task { _ = await model.startTask(todoID: detail.task.id, stepID: step.id) }
                } label: {
                    Label(step.status == .pending ? "启动步骤" : "重新执行", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.isSubmitting)
            }

            if step.status == .passed || step.status == .failed || step.status == .changesRequested || step.status == .waitingGate {
                Button {
                    showingRerunSheet = true
                } label: {
                    Label("按反馈返工", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isSubmitting)
            }
        }
    }

    // MARK: - Event Stream

    private var eventStreamArea: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if !detail.task.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            taskDescriptionCard
                        }

                        if model.eventBlocks.isEmpty {
                            emptyEventStreamPlaceholder
                        } else {
                            ForEach(model.eventBlocks) { block in
                                TaskEventBlockView(
                                    block: block,
                                    isSubmitting: model.isSubmitting,
                                    onApprove: { approvalID, decision in
                                        guard let stepID = activeStep?.id else { return }
                                        Task {
                                            _ = await model.respondApproval(
                                                todoID: detail.task.id,
                                                stepID: stepID,
                                                approvalID: approvalID,
                                                decision: decision
                                            )
                                        }
                                    }
                                )
                                .id(block.id)
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("stream-bottom")
                            .onAppear { isNearBottom = true }
                            .onDisappear { isNearBottom = false }
                    }
                    .padding(16)
                }
                .onChange(of: model.eventStreamRevision) { _, _ in
                    guard isNearBottom else { return }
                    withAnimation(TandockMotion.scroll) {
                        proxy.scrollTo("stream-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: forceScrollToBottomTrigger) { _, _ in
                    isNearBottom = true
                    withAnimation(TandockMotion.scroll) {
                        proxy.scrollTo("stream-bottom", anchor: .bottom)
                    }
                }

                if !isNearBottom && !model.eventBlocks.isEmpty {
                    Button {
                        forceScrollToBottomTrigger += 1
                    } label: {
                        Label("回到底部", systemImage: "arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .shadow(color: Color.tandockShadow, radius: 4, y: 2)
                    .padding(16)
                    .transition(.opacity)
                }
            }
        }
    }

    private var taskDescriptionCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("任务说明")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(detail.task.description)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(
            Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
        )
    }

    private var emptyEventStreamPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text("当前步骤尚无执行事件")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            if let step = activeStep, step.status == .pending {
                Text("点击右上角「启动步骤」或在下方输入指令开始执行。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func errorBar(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.tandockErr)
                .font(.caption)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button { model.errorMessage = nil } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(TandockPlainButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.tandockErr.opacity(0.10))
    }

    // MARK: - Raw Output (Read-Only) View

    private var rawOutputReadOnlyArea: some View {
        let ptyTexts = model.eventBlocks.compactMap { block -> String? in
            if case let .ptyOutput(_, _, text, _) = block { return text }
            return nil
        }
        let stepEvents = model.rawEvents(for: detail.task.id).filter { event in
            guard let stepID = activeStep?.id else { return true }
            return event.stepID == stepID
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .foregroundStyle(Color.tandockAccent)
                    Text("原始输出（只读）· \(activePlugin?.name ?? activeStep?.pluginID ?? "CLI")")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                }

                Divider()

                if !ptyTexts.isEmpty {
                    Text(ptyTexts.joined(separator: "\n"))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if !stepEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前步骤无 PTY 原始字节流，以下为真实原始事件日志（只读）：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(stepEvents, id: \.seq) { event in
                            Text("#\(event.seq) [\(event.eventType)] \(event.payloadJSON)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("暂无原始输出记录")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("此视图用于只读查看 pty.output 与原始事件日志。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(14)
            .tandockCard(cornerRadius: TandockMetrics.radiusCard, elevated: false)
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Floating Steering Composer

    private var floatingSteerComposer: some View {
        let canSendToSession = (activeStep?.providerSessionID?.isEmpty == false)
        let canStartWithPrompt = (activeStep?.status == .pending || activeStep?.status == .failed || activeStep?.status == .changesRequested)
        let enabled = (canSendToSession || canStartWithPrompt) && !model.isSubmitting

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                if let step = activeStep {
                    Text("\(activePlugin?.name ?? step.pluginID) · \(executionModeLabel(step.executionMode))")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize()
                }

                if let customActions = activePlugin?.customActions, !customActions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(customActions, id: \.id) { action in
                                customActionChip(action)
                            }
                        }
                    }
                }

                Spacer(minLength: 6)

                TandockIconToggle(
                    systemImage: "terminal",
                    activeSystemImage: "text.bubble",
                    isOn: isRawOutputMode,
                    size: .mini,
                    showBorder: false,
                    help: isRawOutputMode ? "切回结构化对话流" : "查看原始输出（只读）"
                ) {
                    model.togglePTYMode(for: detail.task.id)
                }
            }

            Divider()

            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    canSendToSession ? "输入纠偏指令，或补充要求发送给当前步骤（⌘↩ 发送）…" : "输入指令并启动当前步骤（⌘↩ 启动）…",
                    text: $steerDraft,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(1...5)
                .padding(.vertical, 4)
                .disabled(!enabled)

                Button {
                    sendSteerMessage()
                } label: {
                    let canSend = enabled && !steerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(canSend ? Color.tandockAccent : Color.secondary.opacity(0.35))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .help("发送指令 (⌘↩)")
                .disabled(!enabled || steerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .tandockCard(cornerRadius: TandockMetrics.radiusCard, elevated: true)
    }

    @ViewBuilder
    private func customActionChip(_ action: TandockPluginCustomAction) -> some View {
        let stepID = activeStep?.id ?? ""
        let hasActiveSession = (activeStep?.providerSessionID?.isEmpty == false)
        let isPreStartConfigurable = (action.id == "model")

        if let options = action.options, !options.isEmpty {
            let current = model.selectedCustomActionOption(
                stepID: stepID,
                actionID: action.id,
                defaultOption: activeStep?.modelID ?? options.first
            ) ?? options.first ?? ""
            let isActionEnabled = (hasActiveSession || isPreStartConfigurable) && !stepID.isEmpty && !model.isSubmitting

            TandockMenuPill(
                title: current,
                systemImage: action.id == "model" ? "cpu" : "dial.medium",
                size: .mini,
                disabled: !isActionEnabled,
                help: isActionEnabled ? (action.description ?? action.label) : "\(action.label)（启动步骤后可用）"
            ) {
                ForEach(options, id: \.self) { option in
                    Button {
                        guard !stepID.isEmpty else { return }
                        model.setSelectedCustomActionOption(stepID: stepID, actionID: action.id, value: option)
                        if let step = activeStep, let sessionID = step.providerSessionID, !sessionID.isEmpty {
                            Task {
                                _ = await model.sendMessage(
                                    todoID: detail.task.id,
                                    stepID: step.id,
                                    prompt: "/\(action.id) \(option)"
                                )
                            }
                        }
                    } label: {
                        if current == option {
                            Label(option, systemImage: "checkmark")
                        } else {
                            Text(option)
                        }
                    }
                }
            }
            .help(isActionEnabled ? (action.description ?? action.label) : "启动步骤后可用")
        } else {
            let isActionEnabled = hasActiveSession && !stepID.isEmpty && !model.isSubmitting
            Button {
                guard let step = activeStep, let sessionID = step.providerSessionID, !sessionID.isEmpty else { return }
                let commandText = action.id.hasPrefix("/") ? action.id : "/\(action.id)"
                Task {
                    _ = await model.sendMessage(todoID: detail.task.id, stepID: step.id, prompt: commandText)
                }
            } label: {
                Text(action.label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isActionEnabled ? .secondary : .tertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Color(nsColor: .windowBackgroundColor),
                        in: RoundedRectangle(cornerRadius: TandockMetrics.radiusChip, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: TandockMetrics.radiusChip, style: .continuous)
                            .strokeBorder(Color.tandockHairline)
                    }
            }
            .buttonStyle(.plain)
            .disabled(!isActionEnabled)
            .opacity(isActionEnabled ? 1 : 0.55)
            .help(isActionEnabled ? (action.description ?? action.label) : "启动步骤后可用")
        }
    }

    private func executionModeLabel(_ mode: TandockStepExecutionMode) -> String {
        switch mode {
        case .readOnly: "只读"
        case .workspaceWrite: "可写"
        case .fullAccess: "完全权限"
        case .ptyNative: "PTY"
        }
    }

    private func sendSteerMessage() {
        let text = steerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let step = activeStep else { return }
        steerDraft = ""
        forceScrollToBottomTrigger += 1
        Task {
            if let sessionID = step.providerSessionID, !sessionID.isEmpty {
                _ = await model.sendMessage(todoID: detail.task.id, stepID: step.id, prompt: text)
            } else {
                _ = await model.startTask(todoID: detail.task.id, stepID: step.id, prompt: text)
            }
        }
    }

    private func stepSymbol(_ status: TandockStepStatus) -> String {
        switch status {
        case .passed: "checkmark.circle.fill"
        case .running: "record.circle.fill"
        case .waitingApproval, .waitingGate: "exclamationmark.triangle.fill"
        case .failed: "xmark.circle.fill"
        case .changesRequested: "arrow.uturn.backward.circle.fill"
        case .skipped: "minus.circle"
        case .pending: "circle"
        }
    }

    private func stepTint(_ status: TandockStepStatus) -> Color {
        switch status {
        case .passed: Color.tandockOK
        case .running: Color.tandockAccent
        case .waitingApproval, .waitingGate, .changesRequested: Color.tandockWarn
        case .failed: Color.tandockErr
        case .pending, .skipped: Color.secondary
        }
    }
}

// MARK: - Unified Event Stream Block Renderer

struct TaskEventBlockView: View {
    let block: TaskEventStreamBlock
    let isSubmitting: Bool
    let onApprove: (String, TandockApprovalDecision) -> Void

    @State private var isExpanded = false

    var body: some View {
        switch block {
        case let .text(_, _, content, _):
            textBlockView(content)
        case let .thinking(_, _, content, _):
            thinkingBlockView(content)
        case let .toolCall(_, _, _, name, summary, inputJSON, result, _):
            toolCallBlockView(name: name, summary: summary, inputJSON: inputJSON, result: result)
        case let .approval(_, _, approvalID, title, command, risk, resolution, _):
            approvalBlockView(approvalID: approvalID, title: title, command: command, risk: risk, resolution: resolution)
        case let .proof(_, _, proof):
            TaskProofCardView(proof: proof)
        case let .stageStatus(_, _, status, message, _):
            stageStatusView(status: status, message: message)
        case let .usage(_, _, summary, _):
            usagePillView(summary)
        case let .ptyOutput(_, _, text, _):
            ptyOutputView(text)
        }
    }

    private func textBlockView(_ content: String) -> some View {
        TaskMarkdownContentView(markdown: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .tandockCard(cornerRadius: TandockMetrics.cornerRadius, elevated: false)
    }

    private func thinkingBlockView(_ content: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(TandockMotion.hover) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Image(systemName: "brain")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("思考过程")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    if !isExpanded {
                        Text(content.replacingOccurrences(of: "\n", with: " "))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Text(content)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 18)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
        )
    }

    private func toolCallBlockView(
        name: String,
        summary: String,
        inputJSON: String?,
        result: TaskToolResultPayload?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(TandockMotion.hover) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(name)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if let result {
                        HStack(spacing: 4) {
                            Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(result.ok ? Color.tandockOK : Color.tandockErr)
                            Text(result.summary)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                if let inputJSON, !inputJSON.isEmpty {
                    ScrollView([.vertical, .horizontal]) {
                        Text(inputJSON)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 220)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 4))
                }
                if let diff = result?.diff, !diff.isEmpty {
                    ScrollView([.vertical, .horizontal]) {
                        InlineUnifiedDiffView(diffText: diff)
                    }
                    .frame(maxHeight: 220)
                } else if let output = result?.output, !output.isEmpty {
                    ScrollView([.vertical, .horizontal]) {
                        Text(output)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 220)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .padding(10)
        .tandockCard(cornerRadius: TandockMetrics.cornerRadius, elevated: false)
    }

    private func approvalBlockView(
        approvalID: String,
        title: String,
        command: String?,
        risk: String?,
        resolution: TandockApprovalDecision?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(Color.tandockWarn)
                    .font(.system(size: 12))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                if let risk, !risk.isEmpty {
                    Text(risk.uppercased())
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(risk == "high" ? Color.tandockErr : Color.tandockWarn)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            (risk == "high" ? Color.tandockErr : Color.tandockWarn).opacity(0.14),
                            in: Capsule()
                        )
                }
                Spacer()
                if let resolution {
                    Text(approvalResolutionText(resolution))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(resolution == .deny ? Color.tandockErr : Color.tandockOK)
                }
            }

            if let command, !command.isEmpty {
                Text(command)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
            }

            if resolution == nil {
                HStack(spacing: 8) {
                    Button("允许一次") {
                        onApprove(approvalID, .allowOnce)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSubmitting)

                    Button("本会话允许") {
                        onApprove(approvalID, .allowSession)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isSubmitting)

                    Button("拒绝", role: .destructive) {
                        onApprove(approvalID, .deny)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isSubmitting)
                }
            }
        }
        .padding(12)
        .background(
            Color.tandockWarn.opacity(0.08),
            in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                .strokeBorder(Color.tandockWarn.opacity(0.35))
        }
    }

    private func approvalResolutionText(_ decision: TandockApprovalDecision) -> String {
        switch decision {
        case .allowOnce: "已允许（本次）"
        case .allowSession: "已允许（本会话）"
        case .deny: "已拒绝"
        }
    }

    private func stageStatusView(status: String, message: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(stageStatusColor(status))
                .frame(width: 6, height: 6)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    private func stageStatusColor(_ status: String) -> Color {
        switch status {
        case "passed": Color.tandockOK
        case "failed": Color.tandockErr
        case "waiting_approval", "waiting_gate": Color.tandockWarn
        case "running": Color.tandockAccent
        default: Color.secondary
        }
    }

    private func usagePillView(_ summary: TaskUsageSummary) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Text("Tokens: \(summary.inputTokens) in / \(summary.outputTokens) out")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
            if let cost = summary.costUSD {
                Text(String(format: "$%.4f", cost))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.04), in: Capsule())
    }

    private func ptyOutputView(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "terminal")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("PTY 终端输出")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: true) {
                Text(text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
        )
    }
}

// MARK: - Proof Card View (Used both in Event Stream and Proof Drawer)

struct TaskProofCardView: View {
    let proof: TaskProofRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: proof.passed ? "checkmark.seal.fill" : "xmark.seal.fill")
                    .foregroundStyle(proof.passed ? Color.tandockOK : Color.tandockErr)
                    .font(.system(size: 12.5))
                Text(proof.command.isEmpty ? proof.kind : proof.command)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text("exit \(proof.exitCode)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(proof.passed ? Color.tandockOK : Color.tandockErr)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        (proof.passed ? Color.tandockOK : Color.tandockErr).opacity(0.14),
                        in: Capsule()
                    )
                if proof.durationMilliseconds > 0 {
                    Text("\(proof.durationMilliseconds)ms")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            if !proof.excerpt.isEmpty {
                Text(proof.excerpt)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(10)
        .background(
            (proof.passed ? Color.tandockOK : Color.tandockErr).opacity(0.06),
            in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                .strokeBorder((proof.passed ? Color.tandockOK : Color.tandockErr).opacity(0.28))
        }
    }
}

// MARK: - Inline Unified Diff Renderer

struct InlineUnifiedDiffView: View {
    let diffText: String

    var body: some View {
        let parsed = TandockUnifiedDiff(text: diffText)
        VStack(alignment: .leading, spacing: 2) {
            if parsed.hunks.isEmpty {
                Text(diffText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else {
                ForEach(parsed.hunks) { hunk in
                    Text(hunk.header)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                    ForEach(hunk.lines) { line in
                        Text(line.text)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(line.kind.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .background(line.kind.background)
                    }
                }
            }
        }
        .padding(6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - Right Collapsible Drawer (Artifacts / Diff / Proof)

struct TaskDetailDrawerView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let detail: TandockTaskDetail
    @Binding var selectedTab: TaskDetailDrawerTab

    @State private var expandedDiffPaths: Set<String> = []
    @State private var selectedArtifactID: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("", selection: $selectedTab) {
                    ForEach(TaskDetailDrawerTab.allCases) { tab in
                        Text(tabTitle(tab)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if selectedTab == .diff {
                    Button {
                        Task { await model.refreshSelectedTaskDiff() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
                    .help("刷新 Git Diff")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color.tandockChrome.opacity(0.6))

            Divider()

            switch selectedTab {
            case .artifacts:
                artifactsContent
            case .diff:
                diffContent
            case .proof:
                proofContent
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    private func tabTitle(_ tab: TaskDetailDrawerTab) -> String {
        switch tab {
        case .artifacts:
            detail.artifacts.isEmpty ? "产物" : "产物 (\(detail.artifacts.count))"
        case .diff:
            if let count = model.gitStatus?.changes.count, count > 0 {
                "Diff (\(count))"
            } else {
                "Diff 变更"
            }
        case .proof:
            model.taskProofs.isEmpty ? "Proof 铁证" : "Proof (\(model.taskProofs.count))"
        }
    }

    // MARK: Artifacts Tab (Editable)

    private var artifactsContent: some View {
        Group {
            if detail.artifacts.isEmpty {
                drawerEmptyState(
                    symbol: "doc.text",
                    title: "暂无任务产物",
                    message: "步骤生成的 plan.md、review.md 等产物会集中展示在这里，可直接编辑且不污染 Git 仓库。"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(detail.artifacts) { artifact in
                            let expanded = selectedArtifactID == nil
                                ? (artifact.id == detail.artifacts.last?.id)
                                : (selectedArtifactID == artifact.id)
                            VStack(alignment: .leading, spacing: 6) {
                                Button {
                                    selectedArtifactID = expanded ? "" : artifact.id
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.tertiary)
                                        Image(systemName: "doc.text.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.tandockAccent)
                                        Text(artifact.name)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        Spacer()
                                        if let saveState = model.artifactSaveStateByID[artifact.id], saveState != .idle {
                                            Text(saveState == .saving ? "保存中…" : "已保存")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(saveState == .saving ? Color.secondary : Color.tandockOK)
                                        }
                                        Text("可编辑 · v\(artifact.version)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if expanded {
                                    let binding = Binding<String>(
                                        get: {
                                            model.editedArtifactDrafts[artifact.id] ?? artifactBody(artifact)
                                        },
                                        set: { newValue in
                                            model.saveEditedArtifact(artifact, content: newValue)
                                        }
                                    )
                                    TextEditor(text: binding)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .frame(minHeight: 180)
                                        .padding(6)
                                        .background(
                                            Color(nsColor: .textBackgroundColor),
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(Color.tandockHairline)
                                        }
                                }
                            }
                            .padding(10)
                            .tandockCard(cornerRadius: TandockMetrics.cornerRadius, elevated: false)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func artifactBody(_ artifact: TandockTaskArtifact) -> String {
        if let inline = artifact.contentText, !inline.isEmpty {
            return inline
        }
        if !artifact.filePath.isEmpty,
           let content = try? String(contentsOfFile: artifact.filePath, encoding: .utf8),
           !content.isEmpty {
            return content
        }
        return artifact.filePath.isEmpty ? "（无内容）" : artifact.filePath
    }

    // MARK: Diff Tab

    private var diffContent: some View {
        Group {
            if model.isLoadingDiff && model.gitStatus == nil {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("读取 Git 变更…").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = model.gitDiffError {
                drawerEmptyState(symbol: "exclamationmark.triangle", title: "无法读取 Git 变更", message: err)
            } else if let status = model.gitStatus, !status.changes.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if let branch = status.branch.current {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.triangle.branch")
                                    .font(.caption2)
                                Text(branch)
                                    .font(.system(size: 11, design: .monospaced))
                                Spacer()
                                Text("\(status.changes.count) 个文件")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                        }

                        ForEach(status.changes) { change in
                            let expanded = expandedDiffPaths.contains(change.path)
                            let stat = model.gitLineStats[change.path]
                            VStack(alignment: .leading, spacing: 6) {
                                Button {
                                    if expanded {
                                        expandedDiffPaths.remove(change.path)
                                    } else {
                                        expandedDiffPaths.insert(change.path)
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.tertiary)
                                        Text(change.path)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        if let stat {
                                            HStack(spacing: 3) {
                                                if stat.additions > 0 {
                                                    Text("+\(stat.additions)")
                                                        .foregroundStyle(Color.tandockOK)
                                                }
                                                if stat.deletions > 0 {
                                                    Text("-\(stat.deletions)")
                                                        .foregroundStyle(Color.tandockErr)
                                                }
                                            }
                                            .font(.system(size: 10, design: .monospaced))
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if expanded, let diff = model.gitDiffByPath[change.path], !diff.isEmpty {
                                    InlineUnifiedDiffView(diffText: diff)
                                }
                            }
                            .padding(8)
                            .tandockCard(cornerRadius: TandockMetrics.cornerRadius, elevated: false)
                        }
                    }
                    .padding(10)
                }
            } else {
                drawerEmptyState(
                    symbol: "checkmark.circle",
                    title: "工作区干净",
                    message: "当前项目或 Worktree 暂无未提交变更。"
                )
            }
        }
    }

    // MARK: Proof Tab

    private var proofContent: some View {
        Group {
            if model.taskProofs.isEmpty {
                drawerEmptyState(
                    symbol: "checkmark.shield",
                    title: "暂无执行铁证",
                    message: "测试、构建与验证命令的退出码和摘要会自动汇总在此。"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        let passedCount = model.taskProofs.filter(\.passed).count
                        HStack {
                            Text("验证汇总")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(passedCount)/\(model.taskProofs.count) 通过")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(passedCount == model.taskProofs.count ? Color.tandockOK : Color.tandockWarn)
                        }
                        .padding(.horizontal, 4)

                        ForEach(model.taskProofs) { proof in
                            TaskProofCardView(proof: proof)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func drawerEmptyState(symbol: String, title: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 230)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }
}

// MARK: - Append Step Sheet

struct AppendStepSheetView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let todoID: String
    @Binding var isPresented: Bool

    @State private var name = ""
    @State private var selectedPluginID = ""
    @State private var executionMode: TandockStepExecutionMode = .readOnly
    @State private var promptTemplate = ""
    @State private var outputArtifact = ""
    @State private var gateAfter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("追加步骤")
                    .font(.headline)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
            }

            Divider()

            VStack(alignment: .leading, spacing: 11) {
                TandockFormRow(label: "步骤名称") {
                    TextField("例如：Antigravity 代码审查 / 补充单测", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                TandockFormRow(label: "执行插件") {
                    Picker("", selection: $selectedPluginID) {
                        if model.plugins.isEmpty {
                            Text("antigravity").tag("antigravity")
                            Text("claude-code").tag("claude-code")
                            Text("codex").tag("codex")
                        } else {
                            ForEach(model.plugins) { plugin in
                                Text("\(plugin.name) (\(plugin.transportType))").tag(plugin.id)
                            }
                        }
                    }
                    .labelsHidden()
                }

                TandockFormRow(label: "执行权限") {
                    Picker("", selection: $executionMode) {
                        Text("只读分析 (read_only)").tag(TandockStepExecutionMode.readOnly)
                        Text("工作区写入 (workspace_write)").tag(TandockStepExecutionMode.workspaceWrite)
                        Text("完全权限 (full_access)").tag(TandockStepExecutionMode.fullAccess)
                        Text("原生终端 (pty_native)").tag(TandockStepExecutionMode.ptyNative)
                    }
                    .labelsHidden()
                }

                TandockFormRow(label: "指令模板", hint: "支持 {{task.title}} 与 {{task.description}}") {
                    TextEditor(text: $promptTemplate)
                        .font(.body)
                        .frame(height: 76)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)) }
                }

                TandockFormRow(label: "约定产物名", hint: "可选，如 review.md") {
                    TextField("review.md", text: $outputArtifact)
                        .textFieldStyle(.roundedBorder)
                }

                TandockFormRow(label: "人工卡点") {
                    Toggle("步骤完成后暂停等待人工确认", isOn: $gateAfter)
                        .toggleStyle(.checkbox)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("追加步骤") {
                    let stepName = name
                    let pluginID = selectedPluginID
                    let mode = executionMode
                    let prompt = promptTemplate
                    let artifact = outputArtifact
                    let gate = gateAfter
                    Task {
                        if await model.appendStep(
                            todoID: todoID,
                            name: stepName,
                            pluginID: pluginID,
                            executionMode: mode,
                            promptTemplate: prompt,
                            outputArtifact: artifact,
                            gateAfter: gate
                        ) != nil {
                            isPresented = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isSubmitting)
            }
        }
        .padding(18)
        .frame(width: 480)
        .onAppear {
            selectedPluginID = model.defaultPluginID
        }
    }
}

// MARK: - Approve Gate Sheet

struct ApproveGateSheetView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let detail: TandockTaskDetail
    let step: TandockTaskStep
    @Binding var isPresented: Bool

    @State private var artifactName = ""
    @State private var artifactContent = ""
    @State private var hasArtifactEditor = false

    private var latestStepArtifact: TandockTaskArtifact? {
        let targetName = step.outputArtifact?.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = detail.artifacts.filter { artifact in
            if let targetName, !targetName.isEmpty {
                return artifact.name == targetName
            }
            return artifact.stepID == step.id
        }
        return matches.max { lhs, rhs in
            if lhs.version != rhs.version { return lhs.version < rhs.version }
            return lhs.createdAtMilliseconds < rhs.createdAtMilliseconds
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("批准卡点并继续下一步", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
            }

            Divider()

            Text("步骤「\(step.name)」已完成并停在人工卡点。确认无误后将自动启动下一个待执行步骤。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if hasArtifactEditor {
                VStack(alignment: .leading, spacing: 6) {
                    Text("编辑产物：\(artifactName)")
                        .font(.system(size: 11.5, weight: .semibold))
                    TextEditor(text: $artifactContent)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 200)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)) }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("批准并继续下一步") {
                    let name = artifactName
                    let edited = hasArtifactEditor ? artifactContent : nil
                    Task {
                        if await model.approveStepGate(
                            todoID: detail.task.id,
                            stepID: step.id,
                            artifactName: name.isEmpty ? nil : name,
                            editedArtifactContent: edited,
                            autoStartNext: true
                        ) != nil {
                            isPresented = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSubmitting)
            }
        }
        .padding(18)
        .frame(width: 540)
        .onAppear {
            if let existing = latestStepArtifact {
                artifactName = existing.name
                if let draft = model.editedArtifactDrafts[existing.id] {
                    artifactContent = draft
                } else if let inline = existing.contentText, !inline.isEmpty {
                    artifactContent = inline
                } else if !existing.filePath.isEmpty,
                          let disk = try? String(contentsOfFile: existing.filePath, encoding: .utf8) {
                    artifactContent = disk
                }
                hasArtifactEditor = true
            } else if let output = step.outputArtifact, !output.isEmpty {
                artifactName = output
                artifactContent = ""
                hasArtifactEditor = true
            }
        }
    }
}

// MARK: - Rerun Step Sheet

struct RerunStepSheetView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let todoID: String
    let step: TandockTaskStep
    @Binding var isPresented: Bool

    @State private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("按反馈返工步骤", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.headline)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
            }

            Divider()

            Text("将携带以下反馈重新执行「\(step.name)」" + (step.providerSessionID?.isEmpty == false ? "（复用原会话 resume）。" : "（启动新会话）。"))
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $feedback)
                .font(.body)
                .frame(height: 120)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)) }

            Divider()

            HStack {
                Spacer()
                Button("取消") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("开始返工") {
                    let text = feedback
                    Task {
                        if await model.rerunStep(todoID: todoID, stepID: step.id, feedback: text) != nil {
                            isPresented = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isSubmitting)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}

// MARK: - Complete Task Confirmation Sheet

private struct CompleteTaskConfirmationSheetView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let detail: TandockTaskDetail
    @Binding var isPresented: Bool

    @State private var cleanupWorktree = true

    private var hasWorktree: Bool {
        if let path = detail.task.worktreePath, !path.isEmpty {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("确认移至已完成", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.tandockOK)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
            }

            Divider()

            Text("将任务「\(detail.task.title)」标记为已完成，记录最终提交并关闭当前任务标签。")
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if hasWorktree {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.tandockWarn)
                            .font(.caption)
                        Text("此任务启用了隔离 Git Worktree")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.tandockWarn)
                    }
                    if let path = detail.task.worktreePath {
                        Text(path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    Toggle("同时清理隔离 Worktree（请确认未合并代码已提交或合并）", isOn: $cleanupWorktree)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.tandockWarn.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                        .strokeBorder(Color.tandockWarn.opacity(0.30))
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("确认完成") {
                    let shouldCleanup = hasWorktree ? cleanupWorktree : false
                    Task {
                        if await model.completeTask(todoID: detail.task.id, cleanupWorktree: shouldCleanup) != nil {
                            isPresented = false
                            await model.closeTaskTab(detail.task.id)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.tandockOK)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSubmitting)
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}

// MARK: - Markdown Event Stream Renderer

private enum MarkdownSegment: Identifiable {
    case prose(id: Int, text: String)
    case codeBlock(id: Int, language: String?, code: String)

    var id: Int {
        switch self {
        case let .prose(id, _): id
        case let .codeBlock(id, _, _): id
        }
    }
}

private struct TaskMarkdownContentView: View {
    let markdown: String

    var body: some View {
        let segments = Self.parseSegments(from: markdown)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(segments) { segment in
                switch segment {
                case let .prose(_, text):
                    proseView(text)
                case let .codeBlock(_, language, code):
                    MarkdownCodeBlockView(language: language, code: code)
                }
            }
        }
    }

    private func proseView(_ text: String) -> some View {
        let lines = text.components(separatedBy: "\n")
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Color.clear.frame(height: 3)
                } else if trimmed.hasPrefix("### ") {
                    inlineMarkdownText(String(trimmed.dropFirst(4)))
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.top, 2)
                } else if trimmed.hasPrefix("## ") {
                    inlineMarkdownText(String(trimmed.dropFirst(3)))
                        .font(.system(size: 14.5, weight: .semibold))
                        .padding(.top, 3)
                } else if trimmed.hasPrefix("# ") {
                    inlineMarkdownText(String(trimmed.dropFirst(2)))
                        .font(.system(size: 15.5, weight: .bold))
                        .padding(.top, 4)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                        inlineMarkdownText(String(trimmed.dropFirst(2)))
                            .font(.system(size: 13))
                    }
                    .padding(.leading, 6)
                } else {
                    inlineMarkdownText(line)
                        .font(.system(size: 13))
                }
            }
        }
        .foregroundStyle(.primary)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: source, options: options) {
            return Text(attributed)
        }
        return Text(source)
    }

    private static func parseSegments(from input: String) -> [MarkdownSegment] {
        var segments: [MarkdownSegment] = []
        var nextID = 0
        var proseLines: [String] = []
        var inCodeFence = false
        var fenceLanguage: String?
        var codeLines: [String] = []

        func flushProse() {
            let joined = proseLines.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                segments.append(.prose(id: nextID, text: joined))
                nextID += 1
            }
            proseLines.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            segments.append(.codeBlock(id: nextID, language: fenceLanguage, code: codeLines.joined(separator: "\n")))
            nextID += 1
            codeLines.removeAll(keepingCapacity: true)
            fenceLanguage = nil
        }

        for line in input.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inCodeFence {
                    flushProse()
                    inCodeFence = true
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    fenceLanguage = lang.isEmpty ? nil : lang
                } else {
                    flushCode()
                    inCodeFence = false
                }
            } else if inCodeFence {
                codeLines.append(line)
            } else {
                proseLines.append(line)
            }
        }

        if inCodeFence {
            flushCode()
        } else {
            flushProse()
        }

        return segments
    }
}

private struct MarkdownCodeBlockView: View {
    let language: String?
    let code: String

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language ?? "code")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(copied ? Color.tandockOK : Color.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05))

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            Color(nsColor: .textBackgroundColor).opacity(0.7),
            in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                .strokeBorder(Color.tandockHairline)
        }
    }
}
