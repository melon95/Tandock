import AppKit
import SwiftUI
import TandockCore

// MARK: - Workbench Mode Switcher (Shared between Task & Terminal modes)

struct TandockWorkbenchModeSwitcher: View {
    @Binding var mode: TandockWorkbenchMode
    var attentionCount: Int = 0

    var body: some View {
        HStack(spacing: 2) {
            modeButton(
                target: .tasks,
                title: "待办工作台",
                symbol: "checklist",
                badge: attentionCount
            )
            modeButton(
                target: .terminal,
                title: "终端工作台",
                symbol: "terminal",
                badge: 0
            )
        }
        .padding(2)
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius + 1, style: .continuous)
        )
    }

    private func modeButton(
        target: TandockWorkbenchMode,
        title: String,
        symbol: String,
        badge: Int
    ) -> some View {
        let isSelected = mode == target
        return Button {
            withAnimation(TandockMotion.contentSwap) {
                mode = target
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.tandockWarn))
                }
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius - 1, style: .continuous)
                        .fill(Color.tandockSelection)
                        .shadow(color: Color.tandockShadow, radius: 1, y: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Main Task Workbench View

struct TaskWorkbenchView: View {
    @ObservedObject var model: TaskWorkbenchModel
    @Binding var workbenchMode: TandockWorkbenchMode
    var isFullScreen: Bool
    let onAddProject: () -> Void

    @State private var showingNewTaskSheet = false
    @State private var showingPluginHealthSheet = false
    @State private var collapsedGroups: Set<TaskLifecycleGroup> = [.done]

    var body: some View {
        HStack(spacing: 0) {
            TaskWorkbenchSidebarView(
                model: model,
                reservesWindowControlsSpace: !isFullScreen,
                onAddProject: onAddProject,
                onOpenPluginHealth: {
                    showingPluginHealthSheet = true
                    Task { await model.runPluginHealthCheck() }
                }
            )
            .frame(width: 248)

            Divider()

            VStack(spacing: 0) {
                if let detail = model.selectedTaskDetail {
                    TaskDetailView(
                        model: model,
                        detail: detail,
                        workbenchMode: $workbenchMode
                    )
                } else {
                    homeTopBar
                    Divider()
                    homeContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            Task { await model.refreshAll() }
            model.startPolling()
        }
        .onDisappear {
            model.stopPolling()
        }
        .sheet(isPresented: $showingNewTaskSheet) {
            NewTaskSheetView(model: model, isPresented: $showingNewTaskSheet)
        }
        .sheet(isPresented: $showingPluginHealthSheet) {
            TaskPluginHealthSheet(model: model, isPresented: $showingPluginHealthSheet)
        }
    }

    // MARK: - Home Top Bar

    private var homeTopBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                if let projectID = model.selectedProjectID, let project = model.project(for: projectID) {
                    TandockProjectDot(projectID: project.id, size: 10)
                    Text(project.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text("·")
                        .foregroundStyle(.tertiary)
                }
                Text(model.globalFilter.title)
                    .font(.system(size: 13, weight: model.selectedProjectID == nil ? .semibold : .medium))
                    .foregroundStyle(model.selectedProjectID == nil ? .primary : .secondary)

                Text("\(model.filteredTasks.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            Spacer(minLength: 8)

            TandockWorkbenchModeSwitcher(
                mode: $workbenchMode,
                attentionCount: model.attentionTaskCount
            )

            Button {
                Task { await model.refreshAll() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(TandockIconButtonStyle())
            .help("刷新待办列表")
            .disabled(model.isLoading)

            Button {
                showingNewTaskSheet = true
            } label: {
                Label("新建待办", systemImage: "plus")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!model.connectionState.isConnected || model.projects.isEmpty)
        }
        .padding(.horizontal, 14)
        .frame(height: TandockMetrics.topBarHeight)
        .background(Color.tandockChrome)
    }

    // MARK: - Home Content

    @ViewBuilder
    private var homeContent: some View {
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
        } else if model.groupedTasks.isEmpty {
            emptyTasksPlaceholder
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(model.groupedTasks, id: \.group) { entry in
                        taskGroupSection(group: entry.group, tasks: entry.tasks)
                    }
                }
                .padding(18)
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

    private var emptyTasksPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "checklist")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(model.projects.isEmpty ? "请先添加一个项目" : "当前筛选下暂无待办")
                .font(.headline)
            Text(model.projects.isEmpty
                 ? "添加项目后即可创建待办并驱动 Agent 自动执行。"
                 : "点击右上角「新建待办」，选择 CLI 插件即可一键直出执行。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if model.projects.isEmpty {
                Button("添加项目") { onAddProject() }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("新建待办") { showingNewTaskSheet = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func taskGroupSection(group: TaskLifecycleGroup, tasks: [TandockTask]) -> some View {
        let isCollapsed = collapsedGroups.contains(group)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(TandockMotion.hover) {
                    if isCollapsed {
                        collapsedGroups.remove(group)
                    } else {
                        collapsedGroups.insert(group)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                    Image(systemName: group.symbolName)
                        .font(.system(size: 12))
                        .foregroundStyle(groupTint(group))
                    Text(group.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("\(tasks.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(groupTint(group).opacity(0.12), in: Capsule())
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                LazyVStack(spacing: 10) {
                    ForEach(tasks) { task in
                        TaskCardView(
                            task: task,
                            project: model.project(for: task.projectID),
                            steps: model.steps(for: task.id),
                            onOpen: {
                                Task { await model.selectTask(task.id) }
                            },
                            onStart: {
                                Task {
                                    await model.selectTask(task.id)
                                    _ = await model.startTask(todoID: task.id)
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private func groupTint(_ group: TaskLifecycleGroup) -> Color {
        switch group {
        case .attention: Color.tandockWarn
        case .inProgress: Color.tandockAccent
        case .todo: Color.secondary
        case .done: Color.tandockOK
        }
    }
}

// MARK: - Left Sidebar

struct TaskWorkbenchSidebarView: View {
    @ObservedObject var model: TaskWorkbenchModel
    var reservesWindowControlsSpace: Bool
    let onAddProject: () -> Void
    let onOpenPluginHealth: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("待办工作台")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.leading, reservesWindowControlsSpace ? TandockMetrics.trafficLightWidth + 8 : 14)
            .padding(.trailing, 10)
            .frame(height: TandockMetrics.topBarHeight)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    globalFiltersSection
                    projectsSection
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }

            Divider()
            sidebarFooter
        }
        .background(Color.tandockChrome)
    }

    private var globalFiltersSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("全局视图")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(TaskWorkbenchFilter.allCases) { filter in
                let isSelected = model.selectedProjectID == nil && model.globalFilter == filter && model.selectedTaskID == nil
                Button {
                    model.selectedProjectID = nil
                    model.globalFilter = filter
                    Task { await model.selectTask(nil) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: filter.symbolName)
                            .font(.system(size: 12))
                            .foregroundStyle(filter == .attention && model.attentionTaskCount > 0 ? Color.tandockWarn : Color.secondary)
                            .frame(width: 16)
                        Text(filter.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                        filterCountBadge(for: filter)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: TandockMetrics.rowHeight)
                    .tandockRow(isSelected: isSelected, selection: .raised)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func filterCountBadge(for filter: TaskWorkbenchFilter) -> some View {
        switch filter {
        case .all:
            Text("\(model.tasks.count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
        case .attention:
            if model.attentionTaskCount > 0 {
                Text("\(model.attentionTaskCount)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.tandockWarn))
            } else {
                Text("0")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        case .inProgress:
            Text("\(model.inProgressTaskCount)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(model.inProgressTaskCount > 0 ? Color.tandockAccentText : Color.tandockLabel3)
        }
    }

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("项目列表")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(action: onAddProject) {
                    Image(systemName: "plus")
                        .font(.system(size: 11))
                }
                .buttonStyle(TandockIconButtonStyle(width: 20, height: 20, fontSize: 11))
                .help("添加项目")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)

            if model.projects.isEmpty {
                Text("暂无项目")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                ForEach(model.projects) { project in
                    let isSelected = model.selectedProjectID == project.id && model.selectedTaskID == nil
                    Button {
                        model.selectedProjectID = project.id
                        model.globalFilter = .all
                        Task { await model.selectTask(nil) }
                    } label: {
                        HStack(spacing: 8) {
                            TandockProjectDot(projectID: project.id, size: 9)
                            Text(project.name)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            if project.pendingAttentionCount > 0 {
                                Text("\(project.pendingAttentionCount)")
                                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.tandockWarn))
                            }
                            if project.todoCount > 0 {
                                Text("\(project.todoCount)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(height: TandockMetrics.rowHeight)
                        .tandockRow(isSelected: isSelected, selection: .raised)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(connectionDotColor)
                    .frame(width: 7, height: 7)
                Text(model.connectionState.statusLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if !model.connectionState.isConnected {
                    Button("重连") {
                        Task { await model.refreshAll() }
                    }
                    .buttonStyle(TandockPlainButtonStyle())
                    .font(.system(size: 11, weight: .medium))
                }
            }

            Button(action: onOpenPluginHealth) {
                HStack(spacing: 6) {
                    Image(systemName: "stethoscope")
                        .font(.system(size: 11.5))
                    Text("插件体检与热加载")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Text("\(model.plugins.count)")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: TandockMetrics.cornerRadius, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!model.connectionState.isConnected)
        }
        .padding(10)
    }

    private var connectionDotColor: Color {
        switch model.connectionState {
        case .connected: Color.tandockOK
        case .connecting: Color.tandockWarn
        case .disconnected: Color.tandockErr
        }
    }
}

// MARK: - Task Card

struct TaskCardView: View {
    let task: TandockTask
    let project: TandockDaemonProjectSummary?
    let steps: [TandockTaskStep]
    let onOpen: () -> Void
    let onStart: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                if let project {
                    TandockProjectBadge(projectID: project.id, name: project.name)
                }
                statusBadge
                if let branch = task.branchName, !branch.isEmpty {
                    Label(branch, systemImage: "arrow.triangle.branch")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if task.status == .todo && !steps.isEmpty {
                    Button("开始执行", action: onStart)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hovering ? .primary : .tertiary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !task.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(task.description)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            if !steps.isEmpty {
                CompactStepProgressBar(steps: steps)
            }
        }
        .padding(13)
        .tandockCard(cornerRadius: TandockMetrics.radiusCard, elevated: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onOpen)
    }

    @ViewBuilder
    private var statusBadge: some View {
        let (label, color): (String, Color) = {
            switch task.attentionState {
            case .approvalNeeded: return ("等待审批", Color.tandockWarn)
            case .gateWaiting: return ("等待确认", Color.tandockWarn)
            case .reviewReady: return ("待验收", Color.tandockWarn)
            case .failed: return ("执行失败", Color.tandockErr)
            case .none:
                switch task.status {
                case .doing: return ("进行中", Color.tandockAccent)
                case .todo: return ("待开始", Color.secondary)
                case .done: return ("已完成", Color.tandockOK)
                }
            }
        }()

        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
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
                        Text("──▶")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 4) {
                        Text(stepMarker(step.status))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(stepColor(step.status))
                        Text(step.name)
                            .font(.system(size: 11, weight: step.status == .running ? .semibold : .medium))
                            .foregroundStyle(step.status == .pending ? .secondary : .primary)
                            .lineLimit(1)
                        Text("(\(step.pluginID))")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        stepColor(step.status).opacity(step.status == .pending ? 0.06 : 0.12),
                        in: RoundedRectangle(cornerRadius: TandockMetrics.radiusChip, style: .continuous)
                    )
                }
            }
        }
    }

    private func stepMarker(_ status: TandockStepStatus) -> String {
        switch status {
        case .passed: "✓"
        case .running: "●"
        case .waitingApproval, .waitingGate: "!"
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

// MARK: - New Task Sheet

struct NewTaskSheetView: View {
    @ObservedObject var model: TaskWorkbenchModel
    @Binding var isPresented: Bool

    @State private var selectedProjectID = ""
    @State private var title = ""
    @State private var description = ""
    @State private var selectedWorkflowID = TandockWorkflowLoader.singleStepID
    @State private var selectedPluginID = ""
    @State private var executionMode: TandockStepExecutionMode = .workspaceWrite
    @State private var useWorktree = false
    @State private var startImmediately = false

    private var selectedWorkflow: TandockWorkflowDefinition? {
        model.workflows.first { $0.id == selectedWorkflowID }
    }

    private var isSingleStepMode: Bool {
        selectedWorkflowID == TandockWorkflowLoader.singleStepID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("新建待办")
                    .font(.headline)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                TandockFormRow(label: "所属项目") {
                    Picker("", selection: $selectedProjectID) {
                        ForEach(model.projects) { project in
                            Text(project.name).tag(project.id)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: selectedProjectID) { _, newValue in
                        Task { await model.loadWorkflows(for: newValue) }
                    }
                }

                TandockFormRow(label: "待办标题") {
                    TextField("例如：实现插件热加载机制", text: $title)
                        .textFieldStyle(.roundedBorder)
                }

                TandockFormRow(label: "需求说明", hint: "可选，将作为 Agent 的任务上下文") {
                    TextEditor(text: $description)
                        .font(.body)
                        .frame(height: 82)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)) }
                }

                TandockFormRow(label: "工作流模板", hint: selectedWorkflow?.description ?? "默认单步极简直出，可选多步跨 CLI 协作流") {
                    Picker("", selection: $selectedWorkflowID) {
                        ForEach(model.workflows) { wf in
                            Text("\(wf.name) (\(wf.steps.count) 步)").tag(wf.id)
                        }
                    }
                    .labelsHidden()
                }

                if isSingleStepMode {
                    TandockFormRow(label: "执行插件", hint: "默认单步极简直出，执行后可随时追加更多步骤") {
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
                            Text("工作区写入 (workspace_write)").tag(TandockStepExecutionMode.workspaceWrite)
                            Text("只读分析 (read_only)").tag(TandockStepExecutionMode.readOnly)
                            Text("完全权限 (full_access)").tag(TandockStepExecutionMode.fullAccess)
                            Text("原生终端 (pty_native)").tag(TandockStepExecutionMode.ptyNative)
                        }
                        .labelsHidden()
                    }
                } else if let wf = selectedWorkflow {
                    TandockFormRow(label: "步骤预览") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(Array(wf.steps.enumerated()), id: \.offset) { idx, step in
                                    if idx > 0 {
                                        Text("→")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text("\(step.name) (\(step.plugin))")
                                        .font(.system(size: 11))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                                }
                            }
                        }
                    }
                }

                TandockFormRow(label: "Git 隔离") {
                    Toggle("启用隔离 Worktree（自动创建独立任务分支）", isOn: $useWorktree)
                        .toggleStyle(.checkbox)
                }

                TandockFormRow(label: "立即执行") {
                    Toggle("创建后立刻启动首步 Agent", isOn: $startImmediately)
                        .toggleStyle(.checkbox)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button(startImmediately ? "创建并启动" : "创建待办") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedProjectID.isEmpty || model.isSubmitting)
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear {
            selectedProjectID = model.selectedProjectID ?? model.projects.first?.id ?? ""
            selectedPluginID = model.defaultPluginID
            Task { await model.loadWorkflows(for: selectedProjectID) }
        }
    }

    private func submit() {
        let projectID = selectedProjectID
        let taskTitle = title
        let taskDesc = description
        let workflowID = selectedWorkflowID
        let pluginID = selectedPluginID
        let mode = executionMode
        let isolate = useWorktree
        let start = startImmediately
        Task {
            if let detail = await model.createTask(
                projectID: projectID,
                title: taskTitle,
                description: taskDesc,
                workflowID: workflowID,
                useWorktree: isolate,
                pluginID: pluginID,
                executionMode: mode,
                startImmediately: start
            ) {
                isPresented = false
                if start {
                    await model.selectTask(detail.task.id)
                }
            }
        }
    }
}

// MARK: - Plugin Health Sheet

struct TaskPluginHealthSheet: View {
    @ObservedObject var model: TaskWorkbenchModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("CLI 插件体检与热加载", systemImage: "stethoscope")
                    .font(.headline)
                Spacer()
                Button("热重载插件") {
                    Task {
                        await model.reloadPlugins()
                        await model.runPluginHealthCheck()
                    }
                }
                .controlSize(.small)
                .disabled(model.isCheckingPluginHealth)

                Button("重新体检") {
                    Task { await model.runPluginHealthCheck() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.isCheckingPluginHealth)

                Button { isPresented = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TandockIconButtonStyle(width: 22, height: 22, fontSize: 11))
            }

            Divider()

            if model.isCheckingPluginHealth && model.pluginHealthChecks.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在探测本机 CLI 插件可用状态…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else if model.pluginHealthChecks.isEmpty {
                VStack(spacing: 8) {
                    Text("已加载 \(model.plugins.count) 个插件，点击「重新体检」检测本机 CLI 环境。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(model.pluginHealthChecks, id: \.pluginID) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.healthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.healthy ? Color.tandockOK : Color.tandockWarn)
                                    .font(.system(size: 14))
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.name)
                                            .font(.system(size: 13, weight: .semibold))
                                        Text(item.pluginID)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        Text(item.transportType)
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.primary.opacity(0.06), in: Capsule())
                                        if let version = item.version, !version.isEmpty {
                                            Text(version)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    Text(item.message)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let resolved = item.resolvedPath, !resolved.isEmpty {
                                        Text(resolved)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer()
                            }
                            .padding(10)
                            .tandockCard(cornerRadius: TandockMetrics.cornerRadius, elevated: false)
                        }
                    }
                }
                .frame(minHeight: 180, maxHeight: 340)
            }

            if !model.pluginWarnings.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("扫描警告")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.tandockWarn)
                    ForEach(model.pluginWarnings, id: \.directory) { warning in
                        Text("\(warning.directory): \(warning.error)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 540)
    }
}
