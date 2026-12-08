import AppKit
import SwiftUI
import TandockCore

// MARK: - Settings Deep-Link Coordinator

@MainActor
final class TandockSettingsNavigation {
    static let shared = TandockSettingsNavigation()
    var pendingSectionRawValue: String?

    func open(section: String? = nil, openSettingsAction: OpenSettingsAction) {
        pendingSectionRawValue = section
        if let section {
            NotificationCenter.default.post(name: .openTandockSettingsSection, object: section)
        }
        openSettingsAction()
    }
}

// MARK: - Main Task Workbench View

struct TaskWorkbenchView: View {
    @ObservedObject var model: TaskWorkbenchModel
    @ObservedObject var sidebarPresentation: TandockSidebarPresentation
    var isFullScreen: Bool
    let onToggleSidebar: () -> Void
    let onAddProject: () -> Void

    @Environment(\.openSettings) private var openSettings
    @State private var windowWidth: CGFloat = 1240

    var body: some View {
        VStack(spacing: 0) {
            TaskTopTabBarView(
                model: model,
                sidebarExpanded: sidebarPresentation.isExpanded,
                reservesWindowControlsSpace: !isFullScreen,
                onToggleSidebar: onToggleSidebar
            )

            Divider()

            TandockSidebarLayout(
                presentation: sidebarPresentation,
                defaultWidth: 224,
                minWidth: 200
            ) {
                HStack(spacing: 0) {
                    TaskWorkbenchSidebarView(
                        model: model,
                        onAddProject: onAddProject,
                        onOpenSettings: {
                            TandockSettingsNavigation.shared.open(section: nil, openSettingsAction: openSettings)
                        }
                    )
                    Divider()
                }
            } detail: {
                Group {
                    if case .task = model.activeTab, let detail = model.selectedTaskDetail {
                        TaskDetailView(model: model, detail: detail, windowWidth: windowWidth)
                    } else {
                        boardContentView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            windowWidth = width
        }
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            Task { await model.refreshAll() }
            model.startPolling()
        }
        .onDisappear {
            model.stopPolling()
        }
        .onReceive(NotificationCenter.default.publisher(for: .tandockWorkflowsDidChange)) { _ in
            Task { await model.loadWorkflows(for: model.selectedProjectID) }
        }
    }

    // MARK: - Board Tab Content

    private var boardContentView: some View {
        VStack(spacing: 0) {
            if let error = model.errorMessage, !error.isEmpty {
                errorBanner(error)
            }

            if !model.connectionState.isConnected && model.tasks.isEmpty {
                disconnectedPlaceholder
            } else if model.isLoading && model.tasks.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在连接 tandockd 并加载待办…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 14) {
                    QuickCaptureBarView(
                        model: model,
                        onAddProject: onAddProject,
                        onManageWorkflows: {
                            TandockSettingsNavigation.shared.open(section: "workflows", openSettingsAction: openSettings)
                        }
                    )

                    if model.projects.isEmpty && model.tasks.isEmpty {
                        emptyProjectsPlaceholder
                    } else {
                        ThreeColumnKanbanBoardView(model: model)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.tandockErr)
                .font(.caption)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                model.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(TandockPlainButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.tandockErr.opacity(0.10))
    }

    private var disconnectedPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "bolt.slash.circle")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
            Text("尚未连接到本地守护进程 tandockd")
                .font(.headline)
            if case let .disconnected(detail) = model.connectionState, let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Button("重新连接") {
                Task { await model.refreshAll() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var emptyProjectsPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("请先添加一个本地 Git 项目")
                .font(.headline)
            Text("添加项目后即可使用上方极速创建条派发单个 CLI 或多步骤协作工作流。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Button("添加项目") { onAddProject() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

// MARK: - Top Multi-Task Tab Bar

struct TaskTopTabBarView: View {
    @ObservedObject var model: TaskWorkbenchModel
    var sidebarExpanded: Bool
    var reservesWindowControlsSpace: Bool
    let onToggleSidebar: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onToggleSidebar) {
                Image(systemName: "sidebar.leading")
            }
            .buttonStyle(TandockIconButtonStyle(isOn: sidebarExpanded))
            .help(sidebarExpanded ? "折叠侧边栏 (⌘B)" : "展开侧边栏 (⌘B)")

            pinnedBoardTab

            if !model.openTabTasks.isEmpty {
                Divider()
                    .frame(height: 16)
                    .padding(.horizontal, 2)

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(model.openTabTasks) { task in
                                TaskTabPillView(
                                    task: task,
                                    isActive: model.activeTab == .task(task.id),
                                    onActivate: {
                                        Task { await model.activateTaskTab(task.id) }
                                    },
                                    onClose: {
                                        Task { await model.closeTaskTab(task.id) }
                                    }
                                )
                                .id(task.id)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .onChange(of: model.activeTab) { _, newTab in
                        if case let .task(taskID) = newTab {
                            withAnimation(TandockMotion.scroll) {
                                proxy.scrollTo(taskID, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: model.openTabTaskIDs) { _, _ in
                        if case let .task(taskID) = model.activeTab {
                            withAnimation(TandockMotion.scroll) {
                                proxy.scrollTo(taskID, anchor: .center)
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.leading, reservesWindowControlsSpace ? TandockMetrics.trafficLightWidth + 10 : 12)
        .padding(.trailing, 12)
        .frame(height: TandockMetrics.topBarHeight)
        .background(Color.tandockChrome)
    }

    private var pinnedBoardTab: some View {
        let isActive = model.activeTab == .board
        return Button {
            model.activateBoardTab()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.3x1.below.line.grid.1x2")
                    .font(.system(size: 11, weight: .semibold))
                Text("待办看板")
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? Color.primary : Color.secondary)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background {
                RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius + 1, style: .continuous)
                    .fill(isActive ? Color(nsColor: .windowBackgroundColor) : Color.clear)
                    .overlay {
                        if isActive {
                            RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius + 1, style: .continuous)
                                .strokeBorder(Color.tandockHairline)
                        }
                    }
                    .shadow(color: isActive ? Color.tandockShadow : .clear, radius: 1, y: 1)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("待办看板 (⌘1)")
    }
}

private struct TaskTabPillView: View {
    let task: TandockTask
    let isActive: Bool
    let onActivate: () -> Void
    let onClose: () -> Void

    @State private var hovering = false

    private var showsCloseButton: Bool {
        isActive || hovering
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onActivate) {
                HStack(spacing: 6) {
                    TaskStatusDotView(task: task, size: 7)
                    Text(task.title)
                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(showsCloseButton ? 1 : 0)
            .allowsHitTesting(showsCloseButton)
            .help("关闭标签 (⌘W)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 28)
        .frame(maxWidth: 210)
        .background {
            RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius + 1, style: .continuous)
                .fill(isActive ? Color(nsColor: .windowBackgroundColor) : (hovering ? Color.primary.opacity(0.06) : Color.primary.opacity(0.025)))
                .overlay {
                    RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius + 1, style: .continuous)
                        .strokeBorder(isActive ? Color.tandockHairline : Color.clear)
                }
                .shadow(color: isActive ? Color.tandockShadow : .clear, radius: 1, y: 1)
        }
        .onHover { hovering = $0 }
    }
}

// MARK: - Status Dot Helper

struct TaskStatusDotView: View {
    let task: TandockTask
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(dotColor)
            .frame(width: size, height: size)
    }

    private var dotColor: Color {
        switch task.attentionState {
        case .gateWaiting, .approvalNeeded:
            return Color.tandockWarn
        case .failed:
            return Color.tandockErr
        case .reviewReady:
            return Color.tandockOK
        case .none:
            switch task.status {
            case .doing: return Color.tandockAccent
            case .done: return Color.tandockOK.opacity(0.65)
            case .todo: return Color.secondary.opacity(0.55)
            }
        }
    }
}

// MARK: - Minimal Left Sidebar

struct TaskWorkbenchSidebarView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let onAddProject: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    projectScopeSection
                    statusSummarySection
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }

            Divider()

            Button(action: onOpenSettings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                    Text("设置")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Text("⌘,")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .tandockRow(isSelected: false, selection: .quiet)
            }
            .buttonStyle(.plain)
            .padding(8)
        }
        .background(Color.tandockChrome)
    }

    private var projectScopeSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("项目范围")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(action: onAddProject) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(TandockIconButtonStyle(width: 20, height: 20, fontSize: 11))
                .help("添加本地 Git 项目 (⌘O)")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)

            let allSelected = model.activeTab == .board && model.selectedProjectID == nil
            Button {
                model.selectedProjectID = nil
                model.activateBoardTab()
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.tandockAccent)
                        .frame(width: 7, height: 7)
                    Text("全部项目")
                        .font(.system(size: 12.5, weight: allSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(model.tasks.count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: TandockMetrics.rowHeight)
                .tandockRow(isSelected: allSelected, selection: .raised)
            }
            .buttonStyle(.plain)

            ForEach(model.projects) { project in
                let isSelected = model.activeTab == .board && model.selectedProjectID == project.id
                let count = model.taskCount(for: project.id)
                let hasActive = model.hasActiveWork(in: project.id)
                Button {
                    model.selectedProjectID = project.id
                    model.activateBoardTab()
                } label: {
                    HStack(spacing: 8) {
                        TandockProjectDot(projectID: project.id, size: 8)
                        Text(project.name)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        if hasActive {
                            Circle()
                                .fill(Color.tandockOK)
                                .frame(width: 6, height: 6)
                        }
                        Text("\(count)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: TandockMetrics.rowHeight)
                    .tandockRow(isSelected: isSelected, selection: .raised)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var statusSummarySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("任务概览")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            statusCountRow(
                title: "待处理",
                count: model.attentionTaskCount,
                color: model.attentionTaskCount > 0 ? Color.tandockWarn : Color.secondary.opacity(0.45)
            )
            statusCountRow(
                title: "进行中",
                count: model.inProgressTaskCount,
                color: Color.tandockAccent
            )
            statusCountRow(
                title: "待开始",
                count: model.todoTaskCount,
                color: Color.secondary.opacity(0.6)
            )
            statusCountRow(
                title: "已完成",
                count: model.doneTaskCount,
                color: Color.tandockOK
            )
        }
    }

    private func statusCountRow(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(count)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(count > 0 ? .primary : .tertiary)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
    }
}

// MARK: - Inline Quick Capture Bar

struct QuickCaptureBarView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let onAddProject: () -> Void
    let onManageWorkflows: () -> Void

    @State private var titleDraft = ""
    @State private var descriptionDraft = ""
    @State private var showingDescription = false
    @State private var selectedProjectID = ""
    @FocusState private var titleFieldFocused: Bool

    private var availablePlugins: [(id: String, name: String)] {
        if !model.plugins.isEmpty {
            return model.plugins.map { ($0.id, $0.name) }
        }
        return [
            ("antigravity", "Antigravity CLI"),
            ("claude-code", "Claude Code"),
            ("codex", "Codex CLI")
        ]
    }

    private var executionDisplayIcon: String {
        switch model.quickCaptureExecutionTarget {
        case let .singlePlugin(pluginID):
            switch pluginID {
            case "antigravity": return "sparkles"
            case "claude-code": return "bolt.horizontal.circle"
            case "codex": return "cpu"
            default: return "terminal"
            }
        case .workflow:
            return "point.3.connected.trianglepath.dotted"
        }
    }

    private var executionDisplayLabel: String {
        switch model.quickCaptureExecutionTarget {
        case let .singlePlugin(pluginID):
            let raw = availablePlugins.first(where: { $0.id == pluginID })?.name ?? pluginID
            return raw.replacingOccurrences(of: " CLI", with: "")
        case let .workflow(workflowID):
            if let wf = model.workflows.first(where: { $0.id == workflowID }) {
                return wf.name
            }
            return workflowID
        }
    }

    private var canSubmit: Bool {
        !titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !selectedProjectID.isEmpty
            && model.connectionState.isConnected
            && !model.isSubmitting
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.tandockAccent)

                TextField(
                    "快速记一条待办，回车加入「待开始」，⌘↩ 立即启动…",
                    text: $titleDraft
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused($titleFieldFocused)
                .onSubmit {
                    submit(startImmediately: false)
                }

                TandockIconToggle(
                    systemImage: "doc.plaintext",
                    activeSystemImage: "text.alignleft",
                    isOn: showingDescription || !descriptionDraft.isEmpty,
                    size: .small,
                    showBorder: false,
                    help: showingDescription ? "收起详细描述" : "添加详细描述（填充 {{task.description}}）"
                ) {
                    withAnimation(TandockMotion.hover) {
                        showingDescription.toggle()
                    }
                }
            }

            if showingDescription {
                TextField(
                    "可选详细描述、上下文或验收要求（填充 {{task.description}}）…",
                    text: $descriptionDraft,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(2...5)
                .padding(8)
                .background(
                    Color(nsColor: .textBackgroundColor).opacity(0.75),
                    in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                        .strokeBorder(Color.tandockHairline)
                }
            }

            Divider()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    projectPickerControl
                    executionModePickerControl
                    worktreeToggleControl
                    Spacer(minLength: 8)
                    submitButtons(compact: false)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        projectPickerControl
                        executionModePickerControl
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        worktreeToggleControl
                        Spacer(minLength: 8)
                        submitButtons(compact: true)
                    }
                }
            }
        }
        .padding(12)
        .tandockCard(cornerRadius: TandockMetrics.radiusCard, elevated: false)
        .onAppear {
            syncDefaults()
        }
        .onChange(of: model.selectedProjectID) { _, newValue in
            if let newValue {
                selectedProjectID = newValue
            }
        }
        .onChange(of: model.projects) { _, _ in
            syncDefaults()
        }
        .onChange(of: model.plugins) { _, _ in
            if case let .singlePlugin(id) = model.quickCaptureExecutionTarget,
               !availablePlugins.contains(where: { $0.id == id }),
               let first = availablePlugins.first {
                model.quickCaptureExecutionTarget = .singlePlugin(first.id)
            }
        }
        .onChange(of: model.quickCaptureFocusRequestID) { _, _ in
            titleFieldFocused = true
        }
    }

    @ViewBuilder
    private var projectPickerControl: some View {
        if model.projects.isEmpty {
            Button("添加项目…", action: onAddProject)
                .buttonStyle(.bordered)
                .controlSize(.small)
        } else {
            TandockMenuPill(
                title: model.project(for: selectedProjectID)?.name ?? "选择项目",
                systemImage: "folder",
                help: "选择目标项目"
            ) {
                ForEach(model.projects) { project in
                    Button {
                        selectedProjectID = project.id
                        Task { await model.loadWorkflows(for: project.id) }
                    } label: {
                        if selectedProjectID == project.id {
                            Label(project.name, systemImage: "checkmark")
                        } else {
                            Text(project.name)
                        }
                    }
                }
            }
        }
    }

    private var executionModePickerControl: some View {
        TandockMenuPill(
            title: executionDisplayLabel,
            systemImage: executionDisplayIcon,
            help: "选择执行 CLI 或协作工作流"
        ) {
            Section("单个 CLI") {
                ForEach(availablePlugins, id: \.id) { plugin in
                    Button {
                        model.quickCaptureExecutionTarget = .singlePlugin(plugin.id)
                    } label: {
                        if model.quickCaptureExecutionTarget == .singlePlugin(plugin.id) {
                            Label(plugin.name, systemImage: "checkmark")
                        } else {
                            Text(plugin.name)
                        }
                    }
                }
            }

            Section("协作工作流") {
                ForEach(model.multiStepWorkflows) { wf in
                    Button {
                        model.quickCaptureExecutionTarget = .workflow(wf.id)
                    } label: {
                        let label = "\(wf.name) (\(wf.steps.count)步)"
                        if model.quickCaptureExecutionTarget == .workflow(wf.id) {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }

            Divider()

            Button {
                onManageWorkflows()
            } label: {
                Label("管理工作流…", systemImage: "slider.horizontal.3")
            }
        }
    }

    private var worktreeToggleControl: some View {
        TandockIconToggle(
            systemImage: "arrow.triangle.branch",
            isOn: model.quickCaptureUseWorktree,
            help: model.quickCaptureUseWorktree ? "已开启 Git Worktree 隔离（点击关闭）" : "启用 Git Worktree 隔离"
        ) {
            model.quickCaptureUseWorktree.toggle()
        }
    }

    private func submitButtons(compact: Bool) -> some View {
        HStack(spacing: 6) {
            TandockIconButton(
                systemImage: "tray.and.arrow.down",
                variant: .outline,
                disabled: !canSubmit,
                help: "加入「待开始」(↩)"
            ) {
                submit(startImmediately: false)
            }

            TandockActionButton(
                title: compact ? nil : "启动",
                systemImage: "play.fill",
                variant: .primary,
                disabled: !canSubmit,
                help: "立即启动任务并打开新 Tab (⌘↩)"
            ) {
                submit(startImmediately: true)
            }
            .keyboardShortcut(.return, modifiers: .command)
        }
    }

    private func syncDefaults() {
        if selectedProjectID.isEmpty || !model.projects.contains(where: { $0.id == selectedProjectID }) {
            selectedProjectID = model.selectedProjectID ?? model.projects.first?.id ?? ""
        }
        if case let .singlePlugin(id) = model.quickCaptureExecutionTarget,
           !availablePlugins.contains(where: { $0.id == id }) {
            model.quickCaptureExecutionTarget = .singlePlugin(model.defaultPluginID)
        }
    }

    private func submit(startImmediately: Bool) {
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !selectedProjectID.isEmpty else { return }
        let description = descriptionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let execution = model.quickCaptureExecutionTarget
        let projectID = selectedProjectID
        let worktree = model.quickCaptureUseWorktree
        titleDraft = ""
        descriptionDraft = ""
        showingDescription = false

        Task {
            _ = await model.createTask(
                projectID: projectID,
                title: trimmed,
                description: description,
                execution: execution,
                useWorktree: worktree,
                startImmediately: startImmediately,
                openTab: startImmediately
            )
        }
    }
}

// MARK: - Three-Column Kanban Board

struct ThreeColumnKanbanBoardView: View {
    @ObservedObject var model: TaskWorkbenchModel

    private static let columnMinWidth: CGFloat = 260
    private static let columnSpacing: CGFloat = 14
    private static let minThreeColumnWidth: CGFloat = columnMinWidth * 3 + columnSpacing * 2

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width < Self.minThreeColumnWidth {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: Self.columnSpacing) {
                        ForEach(TaskBoardColumn.allCases) { column in
                            KanbanColumnView(
                                model: model,
                                column: column,
                                tasks: model.boardTasks(for: column)
                            )
                            .frame(width: 268)
                            .frame(minHeight: proxy.size.height, maxHeight: proxy.size.height, alignment: .top)
                        }
                    }
                    .padding(.bottom, 4)
                }
            } else {
                HStack(alignment: .top, spacing: Self.columnSpacing) {
                    ForEach(TaskBoardColumn.allCases) { column in
                        KanbanColumnView(
                            model: model,
                            column: column,
                            tasks: model.boardTasks(for: column)
                        )
                        .frame(minWidth: Self.columnMinWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct KanbanColumnView: View {
    @ObservedObject var model: TaskWorkbenchModel
    let column: TaskBoardColumn
    let tasks: [TandockTask]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(columnDotColor)
                    .frame(width: 8, height: 8)
                Text(column.title)
                    .font(.system(size: 12.5, weight: .semibold))
                if let subtitle = column.subtitle {
                    Text("（\(subtitle)）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(tasks.count)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(column == .doing && !tasks.isEmpty ? Color.tandockAccent : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Color(nsColor: .windowBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.tandockHairline)
                    }
            }
            .padding(.horizontal, 4)

            ScrollView {
                if tasks.isEmpty {
                    Text(emptyMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(tasks) { task in
                            KanbanTaskCardView(
                                task: task,
                                project: model.project(for: task.projectID),
                                steps: model.steps(for: task.id),
                                isOpenedInTab: model.openTabTaskIDs.contains(task.id),
                                isSubmitting: model.isSubmitting,
                                onOpen: {
                                    Task { await model.openTaskTab(task.id) }
                                },
                                onStart: {
                                    Task {
                                        await model.openTaskTab(task.id)
                                        _ = await model.startTask(todoID: task.id)
                                    }
                                },
                                onQuickApproveGate: { step in
                                    Task {
                                        _ = await model.approveStepGate(
                                            todoID: task.id,
                                            stepID: step.id,
                                            autoStartNext: true
                                        )
                                    }
                                }
                            )
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .padding(12)
        .background(
            Color.tandockChrome.opacity(0.45),
            in: RoundedRectangle(cornerRadius: TandockMetrics.radiusCard, style: .continuous)
        )
    }

    private var columnDotColor: Color {
        switch column {
        case .todo: Color.secondary.opacity(0.7)
        case .doing: Color.tandockAccent
        case .done: Color.tandockOK
        }
    }

    private var emptyMessage: String {
        switch column {
        case .todo: "暂无待开始任务"
        case .doing: "暂无进行中任务"
        case .done: "暂无已完成任务"
        }
    }
}

// MARK: - Kanban Task Card

struct KanbanTaskCardView: View {
    let task: TandockTask
    let project: TandockDaemonProjectSummary?
    let steps: [TandockTaskStep]
    let isOpenedInTab: Bool
    let isSubmitting: Bool
    let onOpen: () -> Void
    let onStart: () -> Void
    let onQuickApproveGate: (TandockTaskStep) -> Void

    @State private var hovering = false

    private var waitingGateStep: TandockTaskStep? {
        steps.first { $0.status == .waitingGate }
    }

    private var attentionStripColor: Color? {
        switch task.attentionState {
        case .gateWaiting, .approvalNeeded:
            return Color.tandockWarn
        case .failed:
            return Color.tandockErr
        case .reviewReady:
            return Color.tandockOK
        case .none:
            return task.status == .doing ? Color.tandockAccent : nil
        }
    }

    private var statusSummaryText: String {
        switch task.attentionState {
        case .gateWaiting:
            if let artifact = waitingGateStep?.outputArtifact, !artifact.isEmpty {
                return "等待批准 \(artifact)"
            }
            return "等待卡点确认"
        case .approvalNeeded:
            return "等待工具审批"
        case .reviewReady:
            return "检验通过 · 待验收"
        case .failed:
            return "执行失败"
        case .none:
            switch task.status {
            case .todo:
                return steps.count > 1 ? "待开始 · \(steps.count) 步" : "待开始 · 单步"
            case .doing:
                if let running = steps.first(where: { $0.status == .running }) {
                    return "\(running.pluginID) · 执行中"
                }
                return "进行中"
            case .done:
                if let commit = task.finalCommit, !commit.isEmpty {
                    return "commit \(commit.prefix(8))"
                }
                return "已完成"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let project {
                    TandockProjectBadge(projectID: project.id, name: project.name)
                }
                Spacer(minLength: 4)
                Text(statusSummaryText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(task.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if !steps.isEmpty {
                CompactStepProgressBar(steps: steps)
            }

            if showFooter {
                Divider()
                HStack(spacing: 6) {
                    Text(branchLabel)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    if task.status == .todo && task.attentionState == .none {
                        Button {
                            onStart()
                        } label: {
                            Label("启动", systemImage: "play.fill")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(isSubmitting)
                    } else if task.attentionState == .gateWaiting, let gateStep = waitingGateStep {
                        Button {
                            onQuickApproveGate(gateStep)
                        } label: {
                            let artifactName = gateStep.outputArtifact ?? "卡点"
                            Text("批准 \(artifactName)")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .disabled(isSubmitting)
                    } else if task.attentionState == .reviewReady {
                        Text("✓ 待验收")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.tandockOK)
                    } else if isOpenedInTab {
                        Text("已开 Tab")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.tandockAccent)
                    }
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.trailing, 10)
        .padding(.leading, attentionStripColor != nil ? 13 : 10)
        .tandockCard(cornerRadius: TandockMetrics.radiusCard, elevated: hovering)
        .overlay(alignment: .leading) {
            if let stripColor = attentionStripColor {
                UnevenRoundedRectangle(
                    topLeadingRadius: TandockMetrics.radiusCard,
                    bottomLeadingRadius: TandockMetrics.radiusCard,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 0
                )
                .fill(stripColor)
                .frame(width: 3)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onOpen)
    }

    private var branchLabel: String {
        if let branch = task.branchName, !branch.isEmpty {
            return branch
        }
        return "主工作区"
    }

    private var showFooter: Bool {
        task.status == .todo
            || task.attentionState == .gateWaiting
            || task.attentionState == .reviewReady
            || isOpenedInTab
            || (task.branchName?.isEmpty == false)
    }
}

// MARK: - Compact Dynamic Step Progress Bar

struct CompactStepProgressBar: View {
    let steps: [TandockTaskStep]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    if index > 0 {
                        Text("→")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 3) {
                        Text(stepMarker(step.status))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(stepColor(step.status))
                        Text(step.name)
                            .font(.system(size: 11, weight: step.status == .running ? .semibold : .regular))
                            .foregroundStyle(step.status == .pending ? .secondary : .primary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func stepMarker(_ status: TandockStepStatus) -> String {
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

    private func stepColor(_ status: TandockStepStatus) -> Color {
        switch status {
        case .passed: Color.tandockOK
        case .running: Color.tandockAccent
        case .waitingApproval, .waitingGate, .changesRequested: Color.tandockWarn
        case .failed: Color.tandockErr
        case .pending, .skipped: Color.secondary
        }
    }
}
