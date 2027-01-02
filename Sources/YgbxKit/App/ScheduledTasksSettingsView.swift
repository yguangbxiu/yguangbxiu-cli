import AppKit
import SwiftUI

/// 设置 → 定时任务。
///
/// 三栏：文件夹筛选（含「全部文件夹」）→ 该文件夹的规则列表 → 规则编辑器。
/// 编辑器是草稿式：改动先留在草稿里，「保存规则」才校验并写入
/// `scheduled-tasks.json`（`ScheduledTaskStore` 随即同步 launchd）。
struct ScheduledTasksSettingsView: View {
    var store: ScheduledTaskStore = .shared
    let storeProvider: () -> WorkspaceStore?

    @Bindable private var navigation = ScheduledTaskNavigation.shared
    @State private var selection: EditorTarget?
    @State private var folderFilter: String?
    @State private var newDraft: ScheduledTask?
    @State private var fromFolderContext: String?
    @State private var parentNotice: String?

    private enum EditorTarget: Hashable {
        case existing(UUID)
        case new(UUID)
    }

    private let folderWidth: CGFloat = 118
    private let rulesWidth: CGFloat = 162

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            split
                .frame(height: 442)
                .padding(.horizontal, 28)
            footer
        }
        .onAppear {
            consumeRequestIfNeeded()
            ensureSelection()
        }
        .onChange(of: navigation.requestToken) { _, _ in
            consumeRequestIfNeeded()
        }
    }

    // MARK: - Header / footer

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(String(localized: "Scheduled Tasks", bundle: .ygbxResources))
                .font(Theme.display(18, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
            Text(String(localized: "launchd fires each rule on schedule and safely types into the target terminal or agent composer. Fill-only is the default; auto-submit needs explicit authorization.", bundle: .ygbxResources))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 14)
    }

    private var split: some View {
        HStack(spacing: 0) {
            folderPane
                .frame(width: folderWidth)
            hairline
            rulesPane
                .frame(width: rulesWidth)
            hairline
            editorPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.chromeFaint.opacity(0.14))
        .bracketBorder()
    }

    private var hairline: some View {
        Rectangle()
            .fill(Theme.chromeHairline)
            .frame(width: 1)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([ScheduledTaskStore.defaultFileURL])
            } label: {
                Text(String(localized: "Show in Finder", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            Spacer(minLength: 12)
            if let parentNotice {
                Text(verbatim: parentNotice)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
            } else {
                Text(String(localized: "Stored in scheduled-tasks.json — plain text, 0600; launchd plists live in ~/Library/LaunchAgents.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 9)
        .padding(.bottom, 10)
    }

    // MARK: - Data helpers

    private var allStores: [WorkspaceStore] {
        let monitored = AgentMonitor.shared.storesProvider().filter { !$0.isTerminated }
        if !monitored.isEmpty { return monitored }
        return storeProvider().map { [$0] } ?? []
    }

    private var targetOptions: [ScheduledTaskTargetOption] {
        ScheduledTaskDisplay.taskOptions(from: allStores)
    }

    private var agentTemplates: [AgentTemplate] {
        ScheduledTaskDisplay.agentOptions()
    }

    private var folderCandidates: [String] {
        ScheduledTaskDisplay.folderCandidates(ruleTasks: store.tasks, stores: allStores)
    }

    private func sessionIds(in path: String) -> Set<UUID> {
        let normalized = ScheduledTaskPaths.standardized(path)
        var ids = Set<UUID>()
        for store in allStores {
            for workspace in store.workspaces where workspace.sshRemoteHost == nil {
                guard ScheduledTaskPaths.standardized(workspace.diskPath.path) == normalized else { continue }
                for pane in workspace.root.allPanes {
                    for tab in pane.tabs { ids.insert(tab.id) }
                }
            }
        }
        return ids
    }

    private func rules(in path: String) -> [ScheduledTask] {
        ScheduledTaskFolderIndex.rules(store.tasks, folderPath: path, sessionIds: sessionIds(in: path))
    }

    private var visibleRules: [ScheduledTask] {
        if let folderFilter {
            return rules(in: folderFilter)
        }
        return store.tasks
    }

    // MARK: - Folder pane

    private var folderPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            paneCaption(String(localized: "Folders", bundle: .ygbxResources))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    folderRow(
                        title: String(localized: "All folders", bundle: .ygbxResources),
                        count: store.tasks.count,
                        status: overallFolderStatus,
                        isSelected: folderFilter == nil,
                        help: nil
                    ) {
                        folderFilter = nil
                        parentNotice = nil
                    }
                    ForEach(folderCandidates, id: \.self) { path in
                        let folderRules = rules(in: path)
                        let status = alertStatus(for: folderRules)
                        folderRow(
                            title: ScheduledTaskDisplay.folderName(path),
                            count: folderRules.count,
                            status: status,
                            isSelected: folderFilter == path,
                            help: ScheduledTaskPaths.abbreviated(path)
                        ) {
                            folderFilter = path
                            parentNotice = nil
                        }
                    }
                }
                .padding(.vertical, 3)
            }
            Spacer(minLength: 0)
            Text(String(localized: "Right-click a folder in the sidebar to set a scheduled task for it.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var overallFolderStatus: FolderAlertStatus {
        alertStatus(for: store.tasks)
    }

    private enum FolderAlertStatus {
        case none
        case missed
        case failed
    }

    private func alertStatus(for tasks: [ScheduledTask]) -> FolderAlertStatus {
        let ids = Set(tasks.map(\.id))
        let alerts = store.alerts.filter { ids.contains($0.ruleId) }
        if alerts.contains(where: { $0.kind == .failed }) { return .failed }
        if alerts.contains(where: { $0.kind == .missed }) { return .missed }
        return .none
    }

    private func folderRow(
        title: String,
        count: Int,
        status: FolderAlertStatus,
        isSelected: Bool,
        help: String?,
        action: @escaping () -> Void
    ) -> some View {
        let countColor: Color = switch status {
        case .failed: Theme.activityFailureInk
        case .missed: Theme.activityAttentionInk
        case .none: Theme.chromeMuted
        }
        return Button(action: action) {
            HStack(spacing: 4) {
                Text(verbatim: title)
                    .font(Theme.mono(10, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.chromeForeground : Theme.chromeMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                if count > 0 {
                    HStack(spacing: 1) {
                        Image(systemName: "clock")
                            .font(.system(size: 10, weight: .medium))
                        Text(verbatim: "\(count)")
                            .font(Theme.mono(10, weight: .medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(countColor)
                } else {
                    Text(verbatim: "·")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeFaint)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.taskSelection.opacity(0.14) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(help ?? title)
    }

    // MARK: - Rules pane

    private var rulesPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                paneCaption(String(localized: "Rules", bundle: .ygbxResources))
                if let filter = folderFilter {
                    filterChip(filter)
                }
                Spacer(minLength: 0)
                Button {
                    beginNew(folder: folderFilter)
                } label: {
                    Text(String(localized: "+ New", bundle: .ygbxResources))
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .bracketBorder()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                .help(String(localized: "New rule", bundle: .ygbxResources))
            }
            .padding(.leading, 10)
            .padding(.trailing, 7)
            .padding(.top, 10)
            .padding(.bottom, 6)
            hairlineHorizontal
            if visibleRules.isEmpty {
                emptyRules
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(visibleRules) { rule in
                            ScheduledRuleRowView(
                                rule: rule,
                                alert: store.alert(for: rule.id),
                                targetLabel: ScheduledTaskDisplay.targetLabel(rule, options: targetOptions),
                                isSelected: selection == .existing(rule.id),
                                onSelect: {
                                    selection = .existing(rule.id)
                                    newDraft = nil
                                    fromFolderContext = nil
                                    parentNotice = nil
                                }
                            )
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var hairlineHorizontal: some View {
        Rectangle()
            .fill(Theme.chromeHairline.opacity(0.6))
            .frame(height: 1)
    }

    private func paneCaption(_ text: String) -> some View {
        Text(verbatim: text)
            .font(Theme.mono(10, weight: .medium))
            .tracking(0.8)
            .foregroundStyle(Theme.chromeFaint)
    }

    private func filterChip(_ path: String) -> some View {
        HStack(spacing: 3) {
            Text(verbatim: ScheduledTaskDisplay.folderName(path))
                .font(Theme.mono(10, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
            Button {
                folderFilter = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Clear folder filter", bundle: .ygbxResources))
        }
        .padding(.leading, 4)
        .padding(.trailing, 2)
        .padding(.vertical, 1.5)
        .background(Theme.taskSelection.opacity(0.16))
        .bracketBorder()
    }

    private var emptyRules: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(folderFilter == nil
                 ? String(localized: "No rules yet.", bundle: .ygbxResources)
                 : String(localized: "No scheduled tasks in this folder yet.", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeForeground)
            Text(String(localized: "Right-click a folder in the sidebar, or press + New.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
    }

    // MARK: - Editor pane

    @ViewBuilder
    private var editorPane: some View {
        if let selection {
            switch selection {
            case .existing(let id):
                if let task = store.task(id: id) {
                    ScheduledTaskEditor(
                        initialTask: task,
                        isNew: false,
                        sourceFolder: nil,
                        store: store,
                        targetOptions: targetOptions,
                        agentOptions: agentTemplates,
                        onSaved: { savedId in
                            parentNotice = nil
                            self.selection = .existing(savedId)
                        },
                        onDeleted: { handleDelete(id: id) },
                        onEditAsNewRule: { task in beginCopy(of: task) },
                        onOpenRuns: { filter in
                            ScheduledTaskRoute.openRuns(filter: filter)
                        }
                    )
                    .id(selection)
                } else {
                    editorPlaceholder
                }
            case .new:
                if let task = newDraft {
                    ScheduledTaskEditor(
                        initialTask: task,
                        isNew: true,
                        sourceFolder: fromFolderContext,
                        store: store,
                        targetOptions: targetOptions,
                        agentOptions: agentTemplates,
                        onSaved: { savedId in
                            newDraft = nil
                            fromFolderContext = nil
                            self.selection = .existing(savedId)
                            parentNotice = String(localized: "Rule saved · launchd plist synced", bundle: .ygbxResources)
                        },
                        onDeleted: { cancelNewDraft() },
                        onEditAsNewRule: { task in beginCopy(of: task) },
                        onOpenRuns: { filter in
                            ScheduledTaskRoute.openRuns(filter: filter)
                        }
                    )
                    .id(selection)
                } else {
                    editorPlaceholder
                }
            }
        } else {
            editorPlaceholder
        }
    }

    private var editorPlaceholder: some View {
        VStack(spacing: 7) {
            Text(String(localized: "No rule selected", bundle: .ygbxResources))
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
            Text(String(localized: "Pick a rule on the left, or create a new one.", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func ensureSelection() {
        guard selection == nil else { return }
        if let first = visibleRules.first ?? store.tasks.first {
            selection = .existing(first.id)
        }
    }

    private func consumeRequestIfNeeded() {
        guard let request = navigation.consume() else { return }
        parentNotice = nil
        if let template = request.template {
            folderFilter = nil
            fromFolderContext = nil
            newDraft = template
            selection = .new(template.id)
            parentNotice = String(localized: "Copied as a new rule — adjust and save; the original rule and its history are unchanged.", bundle: .ygbxResources)
            return
        }
        if let ruleId = request.ruleId, store.task(id: ruleId) != nil {
            selection = .existing(ruleId)
            newDraft = nil
            fromFolderContext = nil
            if let folder = request.folder {
                folderFilter = ScheduledTaskPaths.standardized(folder)
            }
            return
        }
        if request.startsNewRule {
            let folder = request.folder.map(ScheduledTaskPaths.standardized)
            if let folder {
                folderFilter = folder
            }
            beginNew(folder: folder)
            return
        }
        if let folder = request.folder {
            let normalized = ScheduledTaskPaths.standardized(folder)
            folderFilter = normalized
            newDraft = nil
            fromFolderContext = nil
            let filtered = ScheduledTaskFolderIndex.rules(
                store.tasks,
                folderPath: normalized,
                sessionIds: sessionIds(in: normalized)
            )
            if case .existing(let current)? = selection,
               filtered.contains(where: { $0.id == current }) {
                // 当前选中的规则就在这个文件夹里：保持选中。
            } else {
                selection = filtered.first.map { .existing($0.id) }
            }
            return
        }
        // 「管理全部规则」：清空文件夹筛选并确保有选中项。
        folderFilter = nil
        newDraft = nil
        fromFolderContext = nil
        ensureSelection()
    }

    private func beginNew(folder: String?) {
        var task = ScheduledTask()
        task.id = UUID()
        task.createdAt = Date()
        task.updatedAt = task.createdAt
        task.enabled = false
        task.frequency = .daily
        task.time = "01:00"
        task.timeZoneID = TimeZone.current.identifier
        if let folder {
            let name = ScheduledTaskDisplay.folderName(folder)
            task.name = String.localizedStringWithFormat(
                String(localized: "%@ · scheduled task", bundle: .ygbxResources),
                name.isEmpty ? ScheduledTaskDisplay.folderName(folder) : name
            )
            task.target = .folder
            task.folder = ScheduledTaskPaths.abbreviated(folder)
            task.launch = .shell
        } else if let first = targetOptions.first {
            task.name = String(localized: "New scheduled task", bundle: .ygbxResources)
            task.target = .task
            task.taskId = first.id.uuidString
        } else {
            task.name = String(localized: "New scheduled task", bundle: .ygbxResources)
            task.target = .folder
            task.folder = ""
            task.launch = .shell
        }
        newDraft = task
        fromFolderContext = folder
        selection = .new(task.id)
    }

    /// 从一条规则（或历史记录）生成新规则副本并在编辑器打开：全新 id、空历史、
    /// 默认暂停、自动提交需重新确认；原规则与历史不变。
    private func beginCopy(of task: ScheduledTask) {
        let copy = task.copiedAsNewRule()
        folderFilter = nil
        fromFolderContext = nil
        newDraft = copy
        selection = .new(copy.id)
        parentNotice = String(localized: "Copied as a new rule — adjust and save; the original rule and its history are unchanged.", bundle: .ygbxResources)
    }

    private func cancelNewDraft() {
        newDraft = nil
        fromFolderContext = nil
        parentNotice = nil
        let remaining = visibleRules
        selection = remaining.first.map { .existing($0.id) }
    }

    private func handleDelete(id: UUID) {
        store.remove(id: id)
        newDraft = nil
        fromFolderContext = nil
        parentNotice = nil
        let remaining = visibleRules
        selection = remaining.first.map { .existing($0.id) }
    }
}

// MARK: - Rule row

private struct ScheduledRuleRowView: View {
    let rule: ScheduledTask
    let alert: ScheduledTaskAlert?
    let targetLabel: String
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5, height: 5)
                    Text(verbatim: ScheduledTaskDisplay.ruleName(rule))
                        .font(Theme.mono(11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(rule.enabled ? Theme.chromeForeground : Theme.chromeMuted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                Text(verbatim: "\(ScheduledTaskDisplay.scheduleSummary(rule)) · \(targetLabel)")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    if let alert {
                        chip(
                            ScheduledTaskDisplay.alertKindTitle(alert.kind),
                            color: alert.kind == .failed ? Theme.activityFailure : Theme.activityAttention,
                            ink: alert.kind == .failed ? Theme.activityFailureInk : Theme.activityAttentionInk
                        )
                    } else if rule.submit {
                        chip(
                            String(localized: "Auto-submit", bundle: .ygbxResources),
                            color: Theme.activityAttention,
                            ink: Theme.activityAttentionInk
                        )
                    } else {
                        chip(
                            String(localized: "Fill only", bundle: .ygbxResources),
                            color: Theme.chromeMuted,
                            ink: Theme.chromeMuted
                        )
                    }
                    chip(
                        rule.target == .task
                            ? String(localized: "Existing task", bundle: .ygbxResources)
                            : String(localized: "New task", bundle: .ygbxResources),
                        color: Theme.chromeMuted,
                        ink: Theme.chromeMuted
                    )
                }
                lastRunLine
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private var lastRunLine: some View {
        if let last = rule.lastRun {
            HStack(spacing: 3) {
                Text(verbatim: ScheduledTaskDisplay.outcomeIcon(last.outcome))
                    .font(.system(size: 10, weight: .semibold))
                Text(verbatim: String.localizedStringWithFormat(
                    String(localized: "Last %@ · %@", bundle: .ygbxResources),
                    ScheduledTaskDisplay.stampLabel(last.at, timeZoneID: rule.timeZoneID),
                    ScheduledTaskDisplay.outcomeShortTitle(last.outcome)
                ))
                .font(Theme.mono(10))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .foregroundStyle(lastRunColor(last.outcome))
        } else {
            HStack(spacing: 3) {
                Text(verbatim: "○")
                    .font(.system(size: 10))
                Text(String(localized: "Never run", bundle: .ygbxResources))
                    .font(Theme.mono(10))
            }
            .foregroundStyle(Theme.chromeFaint)
        }
    }

    private func lastRunColor(_ outcome: ScheduledTaskRunOutcome) -> Color {
        switch outcome {
        case .delivered, .submitted: return Theme.activitySuccessInk
        case .skipped: return Theme.activityAttentionInk
        case .failed: return Theme.activityFailureInk
        case .trial: return Theme.chromeMuted
        }
    }

    private var dotColor: Color {
        if let alert {
            return alert.kind == .failed ? Theme.activityFailure : Theme.activityAttention
        }
        return rule.enabled ? Theme.activitySuccess : Theme.chromeFaint
    }

    private var rowBackground: Color {
        if isSelected { return Theme.taskSelection.opacity(0.14) }
        if isHovered { return Theme.chromeHover }
        return .clear
    }

    private func chip(_ text: String, color: Color, ink: Color) -> some View {
        Text(verbatim: text)
            .font(Theme.mono(10, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.14))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(color.opacity(0.30), lineWidth: 0.8))
            .lineLimit(1)
    }
}

// MARK: - Editor

private struct ScheduledTaskEditor: View {
    let sourceFolder: String?
    let store: ScheduledTaskStore
    let targetOptions: [ScheduledTaskTargetOption]
    let agentOptions: [AgentTemplate]
    let onSaved: (UUID) -> Void
    let onDeleted: () -> Void
    let onEditAsNewRule: (ScheduledTask) -> Void
    let onOpenRuns: (ScheduledTaskRunFilter) -> Void

    private let isNew: Bool

    @State private var draft: ScheduledTask
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var trialInFlight = false
    @State private var runInFlight = false
    @State private var pendingRunConfirm = false
    @State private var expandedRunIds: Set<UUID> = []
    @State private var showTimePicker = false
    @State private var showDatePicker = false

    init(
        initialTask: ScheduledTask,
        isNew: Bool,
        sourceFolder: String?,
        store: ScheduledTaskStore,
        targetOptions: [ScheduledTaskTargetOption],
        agentOptions: [AgentTemplate],
        onSaved: @escaping (UUID) -> Void,
        onDeleted: @escaping () -> Void,
        onEditAsNewRule: @escaping (ScheduledTask) -> Void,
        onOpenRuns: @escaping (ScheduledTaskRunFilter) -> Void
    ) {
        self.isNew = isNew
        self.sourceFolder = sourceFolder
        self.store = store
        self.targetOptions = targetOptions
        self.agentOptions = agentOptions
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        self.onEditAsNewRule = onEditAsNewRule
        self.onOpenRuns = onOpenRuns
        _draft = State(initialValue: initialTask)
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            editorHeader
            horizontalHairline
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let sourceFolder {
                        sourceBanner(sourceFolder)
                    }
                    execStatusCard
                    scheduleCard
                    targetCard
                    contentCard
                    executionCard
                    historyCard
                    previewCard
                }
                .padding(12)
            }
            horizontalHairline
            editorFooter
        }
    }

    /// 当前规则的执行历史：已保存规则读实时存储（试运行/立即执行后立刻刷新），
    /// 未保存的新规则读草稿里累积的记录。
    private var liveHistory: [ScheduledTaskRun] {
        store.task(id: draft.id)?.history ?? draft.history
    }

    private var horizontalHairline: some View {
        Rectangle()
            .fill(Theme.chromeHairline.opacity(0.6))
            .frame(height: 1)
    }

    private var editorHeader: some View {
        HStack(spacing: 6) {
            TextField(String(localized: "Rule name", bundle: .ygbxResources), text: $draft.name)
                .textFieldStyle(.plain)
                .font(Theme.mono(11.5, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(Theme.chromeBackground.opacity(0.9))
                .bracketBorder()
            Toggle(isOn: $draft.enabled) {
                Text(verbatim: draft.enabled
                     ? String(localized: "Enabled", bundle: .ygbxResources)
                     : String(localized: "Paused", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(draft.enabled ? Theme.chromeForeground : Theme.chromeMuted)
            }
            .toggleStyle(.checkbox)
            .controlSize(.mini)
            .fixedSize()
            Button {
                deleteCurrent()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.activityFailureInk)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(String(localized: "Delete rule", bundle: .ygbxResources))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func sourceBanner(_ folder: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "clock")
                .font(.system(size: 10))
                .foregroundStyle(Theme.taskSelection)
            Text(String(localized: "Created from the folder menu — this folder is prefilled as the target; you can still switch to an existing task.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Theme.taskSelection.opacity(0.10))
        .overlay(Rectangle().strokeBorder(Theme.taskSelection.opacity(0.30), lineWidth: 1))
    }

    // MARK: Cards

    private var scheduleCard: some View {
        ScheduledEditorCard(
            title: String(localized: "When to run", bundle: .ygbxResources),
            hint: String(localized: "Off-peak windows use the provider's time zone", bundle: .ygbxResources)
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ScheduledSegmented(
                    items: [
                        .init(value: ScheduledTaskFrequency.daily, title: ScheduledTaskDisplay.frequencyTitle(.daily)),
                        .init(value: ScheduledTaskFrequency.weekly, title: ScheduledTaskDisplay.frequencyTitle(.weekly)),
                        .init(value: ScheduledTaskFrequency.once, title: ScheduledTaskDisplay.frequencyTitle(.once)),
                    ],
                    selection: $draft.frequency
                )
                Text(verbatim: ScheduledTaskDisplay.frequencyNote(draft.frequency))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
                    .fixedSize(horizontal: false, vertical: true)
                if draft.frequency == .weekly {
                    HStack(spacing: 8) {
                        FieldLabel(text: String(localized: "Weekday", bundle: .ygbxResources))
                        weekdayPicker
                            .frame(width: 168)
                        Text(verbatim: ScheduledTaskDisplay.weekdayTitle(draft.weekday))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                        Spacer(minLength: 0)
                    }
                }
                if draft.frequency == .once {
                    HStack(spacing: 8) {
                        FieldLabel(text: String(localized: "Date", bundle: .ygbxResources))
                        dateField
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 8) {
                    FieldLabel(text: String(localized: "Time", bundle: .ygbxResources))
                    timeField
                    FieldLabel(text: String(localized: "Time zone", bundle: .ygbxResources))
                    Picker("", selection: $draft.timeZoneID) {
                        ForEach(ScheduledTaskSchedule.timeZoneCandidates(current: draft.timeZoneID), id: \.self) { id in
                            Text(verbatim: id).tag(id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 128)
                    Spacer(minLength: 0)
                }
                quickRow
                nextFireRow
                peakRow
            }
        }
        .onChange(of: draft.frequency) { _, next in
            switch next {
            case .weekly:
                if draft.weekday == nil { draft.weekday = 2 }
            case .once:
                if draft.date?.isEmpty != false {
                    draft.date = defaultOnceDateString()
                }
            case .daily:
                break
            }
            pendingRunConfirm = false
        }
    }

    private var dateField: some View {
        Button {
            showDatePicker.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "calendar")
                    .font(.system(size: 10, weight: .medium))
                Text(verbatim: ScheduledTaskDisplay.dateFieldLabel(draft.date, timeZoneID: draft.timeZoneID))
                    .font(Theme.mono(10.5, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.chromeFaint)
            }
            .foregroundStyle(Theme.chromeForeground)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Theme.chromeBackground.opacity(0.9))
            .bracketBorder()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(String(localized: "Click to pick a date", bundle: .ygbxResources))
        .popover(isPresented: $showDatePicker, arrowEdge: .bottom) {
            ScheduledDatePickerPopover(
                date: dateBinding,
                timeZoneID: draft.timeZoneID,
                onDone: { showDatePicker = false }
            )
        }
    }

    private var timeField: some View {
        Button {
            showTimePicker.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: 10, weight: .medium))
                Text(verbatim: draft.time.isEmpty ? "--:--" : draft.time)
                    .font(Theme.mono(10.5, weight: .medium))
                    .monospacedDigit()
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.chromeFaint)
            }
            .foregroundStyle(Theme.chromeForeground)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Theme.chromeBackground.opacity(0.9))
            .bracketBorder()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(String(localized: "Click to pick a time", bundle: .ygbxResources))
        .popover(isPresented: $showTimePicker, arrowEdge: .bottom) {
            ScheduledTimePickerPopover(
                time: $draft.time,
                timeZoneID: draft.timeZoneID,
                onDone: { showTimePicker = false }
            )
        }
    }

    private static let quickDeltas = [0, 5, 10, 30, 60]

    private var quickRow: some View {
        HStack(spacing: 4) {
            FieldLabel(text: String(localized: "Quick", bundle: .ygbxResources))
            ForEach(Self.quickDeltas, id: \.self) { delta in
                Button {
                    applyQuick(delta)
                } label: {
                    Text(verbatim: ScheduledTaskDisplay.quickChipTitle(delta))
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2.5)
                        .background(Theme.taskSelection.opacity(0.16))
                        .bracketBorder()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                .fixedSize()
                .help(String(localized: "Switches to Once and sets the time relative to now", bundle: .ygbxResources))
            }
            Text(String(localized: "Switches to Once", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private var nextFireRow: some View {
        let summary = ScheduledTaskDisplay.nextFireSummary(for: draft, now: Date())
        var parts: [String] = []
        if summary.state == .scheduled {
            parts.append(String.localizedStringWithFormat(
                String(localized: "Next run: %@ %@", bundle: .ygbxResources),
                summary.dayText,
                summary.timeText
            ))
            if let relative = summary.relativeText { parts.append(relative) }
            if summary.isPaused {
                parts.append(String(localized: "Paused — will not fire", bundle: .ygbxResources))
            }
        }
        let scheduledText = parts.joined(separator: " · ")
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            switch summary.state {
            case .scheduled:
                Image(systemName: "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.activitySuccessInk)
                Text(verbatim: scheduledText)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeForeground)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            case .past:
                Image(systemName: "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.activityFailureInk)
                Text(verbatim: String.localizedStringWithFormat(
                    String(localized: "That time has passed (%@) — pick a future time, or", bundle: .ygbxResources),
                    summary.dayText
                ))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.activityFailureInk)
                .fixedSize(horizontal: false, vertical: true)
                Button {
                    applyQuick(5)
                } label: {
                    Text(String(localized: "Change to 5 minutes later", bundle: .ygbxResources))
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .underline()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                Spacer(minLength: 0)
            case .missingDate:
                Image(systemName: "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.chromeFaint)
                Text(String(localized: "Pick a date and time, or use the quick buttons below (5 / 10 minutes later).", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            case .invalid:
                Image(systemName: "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.activityFailureInk)
                Text(String(localized: "Invalid date — pick it again.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.activityFailureInk)
                Spacer(minLength: 0)
            }
        }
    }

    /// 默认「仅一次」日期：今天的该时刻还没到就用今天，否则明天（规则时区）。
    private func defaultOnceDateString() -> String {
        let calendar = ScheduledTaskSchedule.calendar(for: draft.timeZoneID)
        let now = Date()
        let time = ScheduledTaskSchedule.parseTime(draft.time) ?? .init(hour: 0, minute: 0)
        var comps = calendar.dateComponents([.year, .month, .day], from: now)
        comps.hour = time.hour
        comps.minute = time.minute
        comps.second = 0
        var candidate = calendar.date(from: comps) ?? now
        if candidate <= now {
            candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
        }
        return ScheduledTaskSchedule.dateString(from: candidate, calendar: calendar)
    }

    private func applyQuick(_ delta: Int) {
        guard let target = ScheduledTaskDisplay.quickTarget(for: draft, minutesFromNow: delta, now: Date()) else {
            return
        }
        draft.frequency = .once
        draft.date = target.dateString
        draft.time = target.timeString
        pendingRunConfirm = false
        let label = ScheduledTaskDisplay.quickResultLabel(delta)
        setNotice(
            String.localizedStringWithFormat(
                String(localized: "Set to once · %@ (%@ %@)", bundle: .ygbxResources),
                label,
                target.dayTag,
                target.timeString
            ),
            isError: false
        )
    }

    private var weekdayPicker: some View {
        HStack(spacing: 2) {
            ForEach(1...7, id: \.self) { day in
                let on = draft.weekday == day
                Button {
                    draft.weekday = day
                } label: {
                    Text(verbatim: ScheduledTaskDisplay.weekdayShortTitles[day - 1])
                        .font(Theme.mono(10, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.chromeForeground : Theme.chromeMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(on ? Theme.taskSelection.opacity(0.20) : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
        }
        .padding(2)
        .background(Theme.chromeFaint.opacity(0.10))
        .bracketBorder()
    }

    private var dateBinding: Binding<String> {
        Binding(
            get: { draft.date ?? "" },
            set: { draft.date = $0 }
        )
    }

    private var peakRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 10))
                .foregroundStyle(Theme.activityAttentionInk)
            Text(String(localized: "DeepSeek off-peak window 00:30–08:30 (Beijing time)", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                draft.time = "01:00"
                draft.timeZoneID = "Asia/Shanghai"
            } label: {
                Text(String(localized: "Apply 01:00", bundle: .ygbxResources))
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .bracketBorder()
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
        }
        .padding(7)
        .background(Theme.activityAttention.opacity(0.08))
        .overlay(Rectangle().strokeBorder(Theme.activityAttention.opacity(0.30), lineWidth: 1))
    }

    private var targetCard: some View {
        ScheduledEditorCard(
            title: String(localized: "Target", bundle: .ygbxResources),
            hint: String(localized: "Folder = new task; existing task = inject into a session", bundle: .ygbxResources)
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ScheduledSegmented(
                    items: [
                        .init(value: ScheduledTaskTargetKind.folder, title: String(localized: "Folder", bundle: .ygbxResources)),
                        .init(value: ScheduledTaskTargetKind.task, title: String(localized: "Existing task", bundle: .ygbxResources)),
                    ],
                    selection: $draft.target
                )
                if draft.target == .folder {
                    folderTargetFields
                } else {
                    taskTargetPicker
                }
            }
        }
        .onChange(of: draft.target) { _, next in
            if next == .task, UUID(uuidString: draft.taskId) == nil {
                draft.taskId = targetOptions.first?.id.uuidString ?? ""
                if draft.content.isEmpty == false, draft.taskId.isEmpty == false {
                    // keep content as-is
                }
            }
        }
    }

    @ViewBuilder
    private var folderTargetFields: some View {
        HStack(spacing: 5) {
            TextField("~/IdeaProjects/...", text: $draft.folder)
                .modifier(ScheduledFieldStyle())
            Button {
                chooseFolder()
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(width: 24, height: 24)
                    .bracketBorder()
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(String(localized: "Choose folder…", bundle: .ygbxResources))
        }
        HStack(spacing: 8) {
            FieldLabel(text: String(localized: "Launch", bundle: .ygbxResources))
            ScheduledSegmented(
                items: [
                    .init(value: ScheduledTaskLaunch.shell, title: String(localized: "Shell command", bundle: .ygbxResources)),
                    .init(value: ScheduledTaskLaunch.agent, title: String(localized: "Agent template", bundle: .ygbxResources)),
                ],
                selection: $draft.launch
            )
        }
        .onChange(of: draft.launch) { _, next in
            if next == .agent, (draft.agentId ?? "").isEmpty {
                draft.agentId = agentOptions.first?.id
            }
        }
        if draft.launch == .agent {
            HStack(spacing: 8) {
                FieldLabel(text: String(localized: "Agent", bundle: .ygbxResources))
                Picker("", selection: agentBinding) {
                    if draft.agentId == nil || !agentOptions.contains(where: { $0.id == draft.agentId }) {
                        Text(verbatim: String(localized: "Pick an agent template", bundle: .ygbxResources)).tag("")
                    }
                    ForEach(agentOptions, id: \.id) { template in
                        Text(verbatim: template.title).tag(template.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
            }
        }
    }

    private var agentBinding: Binding<String> {
        Binding(
            get: { draft.agentId ?? "" },
            set: { draft.agentId = $0.isEmpty ? nil : $0 }
        )
    }

    private var taskTargetPicker: some View {
        let selectedExists = !draft.taskId.isEmpty
            && targetOptions.contains(where: { $0.id.uuidString == draft.taskId })
        return VStack(alignment: .leading, spacing: 6) {
            if targetOptions.isEmpty {
                Text(String(localized: "No open tasks to inject into — open one first, or switch the target to a folder.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(targetOptions) { option in
                            taskOptionRow(option)
                        }
                    }
                }
                .frame(maxHeight: 112)
                .background(Theme.chromeBackground.opacity(0.6))
                .bracketBorder()
            }
            if !draft.taskId.isEmpty && !selectedExists {
                Text(String(localized: "The selected task is closed right now — pick another task or switch to a folder target.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.activityFailureInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func taskOptionRow(_ option: ScheduledTaskTargetOption) -> some View {
        let selected = draft.taskId == option.id.uuidString
        return Button {
            draft.taskId = option.id.uuidString
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(stateColor(option.state))
                    .frame(width: 5, height: 5)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(verbatim: option.title)
                            .font(Theme.mono(10.5, weight: selected ? .semibold : .regular))
                            .foregroundStyle(Theme.chromeForeground)
                            .lineLimit(1)
                        Text(verbatim: ScheduledTaskDisplay.stateTitle(option.state))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                    }
                    Text(verbatim: "\(option.workspaceTitle) · \(ScheduledTaskPaths.abbreviated(option.cwd))")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(selected ? Theme.taskSelection.opacity(0.16) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    private func stateColor(_ state: ScheduledTaskAgentState) -> Color {
        switch state {
        case .running: return Theme.activityRunning
        case .attention: return Theme.activityAttention
        case .failed: return Theme.activityFailure
        case .idle: return Theme.activitySuccess
        }
    }

    private var contentCard: some View {
        ScheduledEditorCard(
            title: draft.target == .task
                ? String(localized: "Message", bundle: .ygbxResources)
                : String(localized: "Content", bundle: .ygbxResources),
            hint: String(localized: "Supports {{variables}} and {{enter}}", bundle: .ygbxResources)
        ) {
            VStack(alignment: .leading, spacing: 6) {
                TextField(
                    draft.target == .task
                        ? String(localized: "Prompt or instruction for the agent", bundle: .ygbxResources)
                        : String(localized: "Command, or prompt for the agent", bundle: .ygbxResources),
                    text: $draft.content
                )
                .modifier(ScheduledFieldStyle())
                Text(String(localized: "One line only — a newline would act as Return.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
                HStack(spacing: 8) {
                    FieldLabel(text: String(localized: "Ready policy", bundle: .ygbxResources))
                    Picker("", selection: $draft.gate) {
                        Text(verbatim: String(localized: "Wait until idle (up to 10 minutes)", bundle: .ygbxResources))
                            .tag(ScheduledTaskGate.idle)
                        Text(verbatim: String(localized: "Try now; skip and notify if busy", bundle: .ygbxResources))
                            .tag(ScheduledTaskGate.any)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var executionCard: some View {
        ScheduledEditorCard(
            title: String(localized: "Execution", bundle: .ygbxResources),
            hint: String(localized: "Project rule: fill only by default", bundle: .ygbxResources)
        ) {
            VStack(alignment: .leading, spacing: 7) {
                ScheduledRadioRow(
                    selected: !draft.submit,
                    title: String(localized: "Fill the input line (recommended)", bundle: .ygbxResources),
                    detail: String(localized: "At the scheduled time the text is ready; you still press Return.", bundle: .ygbxResources)
                ) {
                    draft.submit = false
                    draft.confirmed = false
                }
                ScheduledRadioRow(
                    selected: draft.submit,
                    title: String(localized: "Auto-submit (unattended)", bundle: .ygbxResources),
                    detail: String(localized: "Types the text and presses {{enter}}; dangerous commands are screened by ShellCommandRisk.", bundle: .ygbxResources)
                ) {
                    draft.submit = true
                }
                if draft.submit {
                    submitWarningBox
                }
                HStack(spacing: 14) {
                    Toggle(isOn: $draft.wake) {
                        Text(String(localized: "Wake Mac", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeForeground)
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.mini)
                    Toggle(isOn: $draft.notify) {
                        Text(String(localized: "Notify on result", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeForeground)
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.mini)
                }
            }
        }
    }

    private var submitWarningBox: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(String(localized: "⚠ Unattended auto-submit really runs commands and spends quota — it only applies to rules you explicitly authorize.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.activityAttentionInk)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $draft.confirmed) {
                Text(String(localized: "I confirm this rule may auto-submit, and I have checked its target and content.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .controlSize(.mini)
            if let finding = riskFinding {
                let reason = String(localized: String.LocalizationValue(finding.reasonKey), bundle: .ygbxResources)
                Text(String.localizedStringWithFormat(
                    String(localized: "High-risk command detected (%@): saving will be blocked; switch to fill-only or run it manually.", bundle: .ygbxResources),
                    reason
                ))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.activityFailureInk)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(Theme.activityAttention.opacity(0.09))
        .overlay(Rectangle().strokeBorder(Theme.activityAttention.opacity(0.45), lineWidth: 1))
    }

    private var riskFinding: ShellCommandRisk.Finding? {
        let resolved = ScheduledTaskVariables.resolve(
            draft.content.trimmingCharacters(in: .whitespacesAndNewlines),
            task: draft,
            at: Date()
        )
        return ShellCommandRisk.assess(resolved)
    }

    private var previewCard: some View {
        let preview = ScheduledTaskPreview.lines(for: draft).joined(separator: "\n")
        return ScheduledEditorCard(
            title: String(localized: "Equivalent command preview", bundle: .ygbxResources),
            hint: String(localized: "Actually run by launchd → ygbx-cli", bundle: .ygbxResources)
        ) {
            Text(verbatim: preview)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Theme.chromeBackground.opacity(0.9))
                .bracketBorder()
        }
    }

    // MARK: - Execution status & history

    private var execStatusCard: some View {
        let history = liveHistory
        let stats = ScheduledTaskRunStats(history: history)
        let last = history.first { $0.outcome != .trial }
        let trial = history.first { $0.outcome == .trial }
        let confirming = pendingRunConfirm && draft.submit
        return ScheduledEditorCard(
            title: String(localized: "Last run", bundle: .ygbxResources),
            hint: String(localized: "Run overview", bundle: .ygbxResources)
        ) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let last {
                            HStack(spacing: 6) {
                                runBadge(last.outcome)
                                Text(verbatim: ScheduledTaskDisplay.stampLabel(last.at, timeZoneID: draft.timeZoneID))
                                    .font(Theme.mono(10))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.chromeFaint)
                                if last.trigger != .schedule {
                                    triggerTag(last.trigger)
                                }
                            }
                            Text(verbatim: last.message)
                                .font(Theme.mono(10))
                                .foregroundStyle(Theme.chromeMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(String(localized: "Never run", bundle: .ygbxResources))
                                .font(Theme.mono(10.5, weight: .medium))
                                .foregroundStyle(Theme.chromeMuted)
                            Text(draft.enabled
                                 ? String(localized: "Waiting for the schedule; you can also run now or try a trial run.", bundle: .ygbxResources)
                                 : String(localized: "The rule is paused and will not fire; run it manually or try a trial run.", bundle: .ygbxResources))
                                .font(Theme.mono(10))
                                .foregroundStyle(Theme.chromeFaint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let trial {
                            Text(verbatim: String.localizedStringWithFormat(
                                String(localized: "Recent trial: %@ · not counted as scheduled runs", bundle: .ygbxResources),
                                ScheduledTaskDisplay.stampLabel(trial.at, timeZoneID: draft.timeZoneID)
                            ))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeFaint)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(minimum: 40), spacing: 4, alignment: .leading),
                                GridItem(.flexible(minimum: 40), spacing: 4, alignment: .leading),
                            ],
                            alignment: .leading,
                            spacing: 3
                        ) {
                            statText(stats.executed, format: String(localized: "%d executed", bundle: .ygbxResources), color: Theme.activitySuccessInk)
                            statText(stats.skipped, format: String(localized: "%d not run", bundle: .ygbxResources), color: Theme.activityAttentionInk)
                            statText(stats.failed, format: String(localized: "%d failed", bundle: .ygbxResources), color: Theme.activityFailureInk)
                            statText(stats.trial, format: String(localized: "%d trials", bundle: .ygbxResources), color: Theme.chromeMuted)
                        }
                        Button {
                            onOpenRuns(.all)
                        } label: {
                            Text(verbatim: String.localizedStringWithFormat(
                                String(localized: "All runs (%d) →", bundle: .ygbxResources),
                                stats.total
                            ))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeForeground)
                            .underline()
                        }
                        .buttonStyle(.plain)
                        .hoverCursor(.pointingHand)
                    }
                    .frame(width: 128, alignment: .leading)
                }
                horizontalHairline
                if confirming {
                    HStack(spacing: 6) {
                        Text(verbatim: String.localizedStringWithFormat(
                            String(localized: "Will send and press Return to %@", bundle: .ygbxResources),
                            ScheduledTaskDisplay.targetDescription(draft, options: targetOptions)
                        ))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.activityAttentionInk)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        BracketButton(String(localized: "Confirm run", bundle: .ygbxResources)) {
                            pendingRunConfirm = false
                            startRunNow()
                        }
                        BracketButton(String(localized: "Cancel", bundle: .ygbxResources)) {
                            pendingRunConfirm = false
                        }
                    }
                } else {
                    HStack(spacing: 7) {
                        Button {
                            runNowTapped()
                        } label: {
                            Text(draft.submit
                                 ? String(localized: "▶ Run now", bundle: .ygbxResources)
                                 : String(localized: "▶ Run now (fill only)", bundle: .ygbxResources))
                                .font(Theme.mono(10, weight: .semibold))
                                .foregroundStyle(Theme.activitySuccessInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(Theme.activitySuccess.opacity(0.14))
                                .overlay(Rectangle().strokeBorder(Theme.activitySuccess.opacity(0.45), lineWidth: 1))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverCursor(.pointingHand)
                        .disabled(runInFlight)
                        .opacity(runInFlight ? 0.45 : 1)
                        Text(draft.submit
                             ? String(localized: "Submits and presses Return for real; risky commands are blocked.", bundle: .ygbxResources)
                             : String(localized: "Fills the input line without pressing Return.", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeFaint)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .onChange(of: draft.submit) { _, _ in
            pendingRunConfirm = false
        }
    }

    private func statText(_ value: Int, format: String, color: Color) -> some View {
        Text(verbatim: String.localizedStringWithFormat(format, value))
            .font(Theme.mono(10))
            .monospacedDigit()
            .foregroundStyle(value > 0 ? color : Theme.chromeFaint)
    }

    private func runBadge(_ outcome: ScheduledTaskRunOutcome, compact: Bool = false) -> some View {
        let color = outcomeColor(outcome)
        let label = compact
            ? ScheduledTaskDisplay.outcomeShortTitle(outcome)
            : ScheduledTaskDisplay.outcomeLongTitle(outcome)
        return Text(verbatim: "\(ScheduledTaskDisplay.outcomeIcon(outcome)) \(label)")
            .font(Theme.mono(10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.12))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(color.opacity(0.32), lineWidth: 0.8))
            .lineLimit(1)
            .fixedSize()
    }

    private func outcomeColor(_ outcome: ScheduledTaskRunOutcome) -> Color {
        switch outcome {
        case .delivered, .submitted: return Theme.activitySuccessInk
        case .skipped: return Theme.activityAttentionInk
        case .failed: return Theme.activityFailureInk
        case .trial: return Theme.chromeMuted
        }
    }

    private func triggerTag(_ trigger: ScheduledTaskRunTrigger) -> some View {
        Text(verbatim: ScheduledTaskDisplay.triggerTitle(trigger))
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeFaint)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(Theme.chromeHairline, lineWidth: 0.8))
            .fixedSize()
    }

    private var historyCard: some View {
        let history = liveHistory
        let stats = ScheduledTaskRunStats(history: history)
        let summary = history.isEmpty
            ? String(localized: "Keeps the latest 20 runs", bundle: .ygbxResources)
            : [
                String.localizedStringWithFormat(String(localized: "%d executed", bundle: .ygbxResources), stats.executed),
                String.localizedStringWithFormat(String(localized: "%d not run", bundle: .ygbxResources), stats.skipped),
                String.localizedStringWithFormat(String(localized: "%d failed", bundle: .ygbxResources), stats.failed),
                String.localizedStringWithFormat(String(localized: "%d trials", bundle: .ygbxResources), stats.trial),
            ].joined(separator: " · ")
        return ScheduledEditorCard(
            title: String(localized: "Run history", bundle: .ygbxResources),
            hint: summary
        ) {
            VStack(alignment: .leading, spacing: 2) {
                if history.isEmpty {
                    Text(String(localized: "No run history yet — trial-run to verify (fill only) or run now; results show up here.", bundle: .ygbxResources))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 3)
                } else {
                    ForEach(history) { run in
                        historyRow(run)
                    }
                    HStack(spacing: 8) {
                        Text(String(localized: "Click a run to show details; re-run or edit it as a new rule.", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeFaint)
                        Spacer(minLength: 4)
                        Button {
                            onOpenRuns(.all)
                        } label: {
                            Text(String(localized: "All rules' run history →", bundle: .ygbxResources))
                                .font(Theme.mono(10))
                                .foregroundStyle(Theme.chromeForeground)
                        }
                        .buttonStyle(.plain)
                        .hoverCursor(.pointingHand)
                    }
                    .padding(.top, 5)
                }
            }
        }
    }

    private func historyRow(_ run: ScheduledTaskRun) -> some View {
        let entry = ScheduledTaskRunEntry(
            id: run.id,
            taskId: draft.id,
            taskName: ScheduledTaskDisplay.ruleName(draft),
            timeZoneID: draft.timeZoneID,
            run: run
        )
        return ScheduledTaskRunRowView(
            entry: entry,
            rule: draft,
            style: .inline,
            timeText: ScheduledTaskDisplay.stampLabel(run.at, timeZoneID: draft.timeZoneID),
            showsRuleName: false,
            isExpanded: expandedRunIds.contains(run.id),
            isRunning: runInFlight,
            confirmTargetText: ScheduledTaskDisplay.targetDescription(draft, options: targetOptions),
            onToggle: { toggleRunExpanded(run.id) },
            onRunAgain: { startRunNow() },
            onEditAsNewRule: isNew ? nil : { onEditAsNewRule(draft) },
            onOpenRule: nil
        )
    }

    private func toggleRunExpanded(_ id: UUID) {
        if expandedRunIds.contains(id) {
            expandedRunIds.remove(id)
        } else {
            expandedRunIds.insert(id)
        }
    }

    private var editorFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                BracketButton(String(localized: "Trial run (fill only)", bundle: .ygbxResources)) {
                    runTrial()
                }
                .opacity(trialInFlight ? 0.45 : 1)
                .disabled(trialInFlight)
                Spacer(minLength: 0)
                Button {
                    save()
                } label: {
                    Text(String(localized: "Save rule", bundle: .ygbxResources))
                        .font(Theme.mono(11, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.taskSelection.opacity(0.20))
                        .overlay(Rectangle().stroke(Theme.taskSelection.opacity(0.65), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
            if let notice {
                Text(verbatim: notice)
                    .font(Theme.mono(10))
                    .foregroundStyle(noticeIsError ? Theme.activityFailureInk : Theme.activitySuccessInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if hasUnsavedChanges {
                Text(String(localized: "Unsaved changes — press Save rule to apply.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var hasUnsavedChanges: Bool {
        if isNew { return true }
        guard let saved = store.task(id: draft.id) else { return true }
        return !Self.fieldsEqual(draft, saved)
    }

    private static func fieldsEqual(_ a: ScheduledTask, _ b: ScheduledTask) -> Bool {
        var x = a
        var y = b
        x.history = []
        y.history = []
        x.createdAt = .distantPast
        y.createdAt = .distantPast
        x.updatedAt = .distantPast
        y.updatedAt = .distantPast
        return x == y
    }

    // MARK: Actions

    private func setNotice(_ text: String, isError: Bool) {
        notice = text
        noticeIsError = isError
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if !draft.folder.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: ScheduledTaskPaths.standardized(draft.folder))
        }
        if panel.runModal() == .OK, let url = panel.url {
            draft.folder = ScheduledTaskPaths.abbreviated(url.path)
        }
    }

    private func save() {
        notice = nil
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { draft.name = trimmed }
        var candidate = draft
        if !isNew, let live = store.task(id: draft.id) {
            candidate.history = live.history
            candidate.createdAt = live.createdAt
        }
        candidate.updatedAt = Date()
        let roster = Set(agentOptions.map(\.id))
        let errors = ScheduledTaskValidator.validate(candidate, agentIDs: roster, now: Date())
        if let first = errors.first {
            setNotice(first.message, isError: true)
            return
        }
        if isNew {
            guard let saved = store.add(candidate) else {
                setNotice(String(localized: "Rule limit reached — delete an old rule first.", bundle: .ygbxResources), isError: true)
                return
            }
            onSaved(saved.id)
        } else {
            store.update(candidate)
            draft = candidate
            setNotice(String(localized: "Rule saved · launchd plist synced", bundle: .ygbxResources), isError: false)
        }
    }

    private func deleteCurrent() {
        notice = nil
        if !isNew, store.task(id: draft.id) != nil {
            store.remove(id: draft.id)
        }
        onDeleted()
    }

    private func insertRunIntoDraft(_ run: ScheduledTaskRun) {
        draft.history.insert(run, at: 0)
        if draft.history.count > draft.historyLimit {
            draft.history = Array(draft.history.prefix(draft.historyLimit))
        }
    }

    private func runTrial() {
        notice = nil
        let trialDraft = ScheduledTaskScheduler.trialCopy(draft)
        let roster = Set(agentOptions.map(\.id))
        let errors = ScheduledTaskValidator.validate(trialDraft, agentIDs: roster, now: Date())
        if let first = errors.first {
            setNotice(first.message, isError: true)
            return
        }
        trialInFlight = true
        let ruleId = draft.id
        let unsavedNew = isNew
        ScheduledTaskScheduler.shared.runTrial(draft) { run in
            trialInFlight = false
            guard let run else {
                setNotice(String(localized: "Trial could not start — check the rule and target.", bundle: .ygbxResources), isError: true)
                return
            }
            if unsavedNew, store.task(id: ruleId) == nil {
                insertRunIntoDraft(run)
            }
            setNotice(run.message, isError: run.outcome == .failed)
        }
    }

    private func runNowTapped() {
        notice = nil
        if draft.submit {
            pendingRunConfirm = true
            return
        }
        startRunNow()
    }

    private func startRunNow() {
        notice = nil
        let roster = Set(agentOptions.map(\.id))
        let errors = ScheduledTaskValidator.validate(draft, agentIDs: roster, now: Date())
        if let first = errors.first {
            setNotice(first.message, isError: true)
            return
        }
        runInFlight = true
        let ruleId = draft.id
        let unsavedNew = isNew
        ScheduledTaskScheduler.shared.runNow(draft) { run in
            runInFlight = false
            pendingRunConfirm = false
            guard let run else {
                setNotice(String(localized: "Could not run — check the rule and target.", bundle: .ygbxResources), isError: true)
                return
            }
            if unsavedNew, store.task(id: ruleId) == nil {
                insertRunIntoDraft(run)
            }
            setNotice(run.message, isError: run.outcome == .failed || run.outcome == .skipped)
        }
    }
}

// MARK: - Small shared controls

private struct ScheduledEditorCard<Content: View>: View {
    let title: String
    let hint: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: title)
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(Theme.chromeForeground)
                if let hint {
                    Text(verbatim: hint)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeFaint)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 8)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chromeFaint.opacity(0.10))
        .bracketBorder()
    }
}

private struct ScheduledSegmented<Value: Hashable>: View {
    struct Item: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }

    let items: [Item]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let on = item.value == selection
                Button {
                    selection = item.value
                } label: {
                    Text(verbatim: item.title)
                        .font(Theme.mono(10, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.chromeForeground : Theme.chromeMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .background(on ? Theme.taskSelection.opacity(0.18) : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                .strokeBorder(on ? Theme.taskSelection.opacity(0.5) : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
        }
        .padding(2)
        .background(Theme.chromeFaint.opacity(0.10))
        .bracketBorder()
    }
}

private struct ScheduledRadioRow: View {
    let selected: Bool
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 7) {
                ZStack {
                    Circle()
                        .strokeBorder(selected ? Theme.taskSelection : Theme.chromeMuted.opacity(0.6), lineWidth: 1.3)
                        .frame(width: 13, height: 13)
                    if selected {
                        Circle()
                            .fill(Theme.taskSelection)
                            .frame(width: 6.5, height: 6.5)
                    }
                }
                .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(Theme.mono(10.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(Theme.chromeForeground)
                    Text(verbatim: detail)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.taskSelection.opacity(0.10) : Color.clear)
            .overlay(
                Rectangle()
                    .strokeBorder(selected ? Theme.taskSelection.opacity(0.45) : Theme.chromeHairline.opacity(0.7), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }
}

private struct FieldLabel: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeFaint)
            .fixedSize()
    }
}

private struct ScheduledFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(Theme.mono(10.5))
            .foregroundStyle(Theme.chromeForeground)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(Theme.chromeBackground.opacity(0.9))
            .bracketBorder()
    }
}

// MARK: - Time picker popover

/// 单列滚轮：`scrollTargetBehavior(.viewAligned)` + `scrollPosition(id:)`，
/// 选中项吸附在中央高亮带里；点击某项直接滚过去。
private struct ScheduledWheelColumn: View {
    let values: [Int]
    @Binding var selection: Int

    private let rowHeight: CGFloat = 26
    private let visibleRows = 5

    var body: some View {
        let height = rowHeight * CGFloat(visibleRows)
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(values, id: \.self) { value in
                    Text(verbatim: String(format: "%02d", value))
                        .font(Theme.mono(11, weight: value == selection ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(value == selection ? Theme.chromeForeground : Theme.chromeMuted)
                        .frame(width: 46, height: rowHeight)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selection = value
                        }
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, (height - rowHeight) / 2)
        }
        .frame(width: 50, height: height)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: Binding<Int?>(
            get: { selection },
            set: { newValue in
                if let newValue, newValue != selection {
                    selection = newValue
                }
            }
        ), anchor: .center)
        .overlay(alignment: .center) {
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .fill(Theme.chromeFaint.opacity(0.14))
                .frame(height: rowHeight)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [Theme.chromeBackground, Theme.chromeBackground.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: rowHeight)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [Theme.chromeBackground.opacity(0), Theme.chromeBackground],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: rowHeight)
            .allowsHitTesting(false)
        }
    }
}

private struct ScheduledTimePickerPopover: View {
    @Binding var time: String
    let timeZoneID: String
    let onDone: () -> Void

    private static let presets = ["00:00", "01:00", "07:00", "09:00", "12:00", "18:00", "21:00"]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(String(localized: "Pick time", bundle: .ygbxResources))
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(Theme.chromeForeground)
                Spacer(minLength: 0)
                Button {
                    setToNow()
                } label: {
                    Text(String(localized: "Set to now", bundle: .ygbxResources))
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .underline()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
            HStack(spacing: 4) {
                ScheduledWheelColumn(values: Array(0..<24), selection: hourBinding)
                Text(verbatim: ":")
                    .font(Theme.mono(15, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
                ScheduledWheelColumn(values: Array(0..<60), selection: minuteBinding)
            }
            .frame(maxWidth: .infinity)
            Text(String(localized: "Common times", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4),
                spacing: 4
            ) {
                ForEach(Self.presets, id: \.self) { preset in
                    let on = time == preset
                    Button {
                        time = preset
                    } label: {
                        Text(verbatim: preset)
                            .font(Theme.mono(10, weight: on ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(on ? Theme.chromeForeground : Theme.chromeMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                            .background(on ? Theme.taskSelection.opacity(0.20) : Theme.chromeFaint.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                    .strokeBorder(on ? Theme.taskSelection.opacity(0.55) : Theme.chromeHairline.opacity(0.7), lineWidth: 0.8)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                }
            }
            HStack(spacing: 8) {
                Text(verbatim: String.localizedStringWithFormat(
                    String(localized: "In %@ time zone", bundle: .ygbxResources),
                    timeZoneID
                ))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .lineLimit(1)
                Spacer(minLength: 0)
                BracketButton(String(localized: "Done", bundle: .ygbxResources)) {
                    onDone()
                }
            }
        }
        .padding(12)
        .frame(width: 232)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }

    private var hourBinding: Binding<Int> {
        Binding(
            get: { ScheduledTaskSchedule.parseTime(time)?.hour ?? 0 },
            set: { hour in
                let minute = ScheduledTaskSchedule.parseTime(time)?.minute ?? 0
                time = ScheduledTaskSchedule.timeString(hour: hour, minute: minute)
            }
        )
    }

    private var minuteBinding: Binding<Int> {
        Binding(
            get: { ScheduledTaskSchedule.parseTime(time)?.minute ?? 0 },
            set: { minute in
                let hour = ScheduledTaskSchedule.parseTime(time)?.hour ?? 0
                time = ScheduledTaskSchedule.timeString(hour: hour, minute: minute)
            }
        )
    }

    private func setToNow() {
        let calendar = ScheduledTaskSchedule.calendar(for: timeZoneID)
        let comps = calendar.dateComponents([.hour, .minute], from: Date())
        time = ScheduledTaskSchedule.timeString(hour: comps.hour ?? 0, minute: comps.minute ?? 0)
    }
}

// MARK: - Date picker popover

private struct ScheduledDatePickerPopover: View {
    @Binding var date: String
    let timeZoneID: String
    let onDone: () -> Void

    @State private var displayYear = 2026
    @State private var displayMonth = 1
    @State private var initialized = false

    var body: some View {
        let month = ScheduledTaskCalendar.month(
            year: displayYear,
            month: displayMonth,
            timeZoneID: timeZoneID,
            now: Date(),
            selected: date.isEmpty ? nil : date
        )
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(String(localized: "Pick date", bundle: .ygbxResources))
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(Theme.chromeForeground)
                Spacer(minLength: 0)
                Button {
                    selectDay(offset: 0)
                } label: {
                    Text(String(localized: "Today", bundle: .ygbxResources))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .bracketBorder()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                Button {
                    selectDay(offset: 1)
                } label: {
                    Text(String(localized: "Tomorrow", bundle: .ygbxResources))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .bracketBorder()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
            HStack(spacing: 4) {
                monthNavButton(systemName: "chevron.left") { shiftMonth(-1) }
                Spacer(minLength: 0)
                Text(verbatim: month.title)
                    .font(Theme.mono(10.5, weight: .semibold))
                    .foregroundStyle(Theme.chromeForeground)
                Spacer(minLength: 0)
                monthNavButton(systemName: "chevron.right") { shiftMonth(1) }
            }
            HStack(spacing: 0) {
                ForEach(ScheduledTaskCalendar.weekdayHeaders, id: \.self) { title in
                    Text(verbatim: title)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeFaint)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7),
                spacing: 2
            ) {
                ForEach(month.cells, id: \.dateString) { cell in
                    dayButton(cell)
                }
            }
            HStack(spacing: 8) {
                Text(verbatim: footerText)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
                    .lineLimit(1)
                Spacer(minLength: 0)
                BracketButton(String(localized: "Done", bundle: .ygbxResources)) {
                    onDone()
                }
            }
        }
        .padding(12)
        .frame(width: 256)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            let current = ScheduledTaskCalendar.monthContaining(
                dateString: date.isEmpty ? nil : date,
                timeZoneID: timeZoneID,
                now: Date()
            )
            displayYear = current.year
            displayMonth = current.month
        }
    }

    private var footerText: String {
        let selectedPart = date.isEmpty
            ? String(localized: "No date selected", bundle: .ygbxResources)
            : String.localizedStringWithFormat(
                String(localized: "Selected %@", bundle: .ygbxResources),
                date
            )
        let disabledPart = String(localized: "Past dates disabled", bundle: .ygbxResources)
        return "\(selectedPart) · \(disabledPart)"
    }

    private func monthNavButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    private func dayButton(_ cell: ScheduledTaskCalendarCell) -> some View {
        Button {
            guard !cell.isPast else { return }
            date = cell.dateString
        } label: {
            Text(verbatim: "\(cell.day)")
                .font(Theme.mono(10, weight: cell.isSelected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(dayTextColor(cell))
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background(cell.isSelected ? Theme.taskSelection.opacity(0.38) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .strokeBorder(dayBorderColor(cell), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(cell.isPast)
        .hoverCursor(cell.isPast ? .arrow : .pointingHand)
        .opacity(cell.inMonth ? 1 : 0.35)
    }

    private func dayTextColor(_ cell: ScheduledTaskCalendarCell) -> Color {
        if cell.isPast { return Theme.chromeFaint.opacity(0.6) }
        if cell.isSelected { return Theme.chromeForeground }
        if cell.isToday { return Theme.chromeForeground }
        return Theme.chromeMuted
    }

    private func dayBorderColor(_ cell: ScheduledTaskCalendarCell) -> Color {
        if cell.isSelected { return Theme.taskSelection.opacity(0.75) }
        if cell.isToday { return Theme.taskSelection.opacity(0.75) }
        return Color.clear
    }

    private func shiftMonth(_ delta: Int) {
        var month = displayMonth + delta
        var year = displayYear
        if month < 1 {
            month = 12
            year -= 1
        } else if month > 12 {
            month = 1
            year += 1
        }
        displayMonth = month
        displayYear = year
    }

    private func selectDay(offset: Int) {
        let calendar = ScheduledTaskSchedule.calendar(for: timeZoneID)
        let target = calendar.date(byAdding: .day, value: offset, to: Date()) ?? Date()
        let string = ScheduledTaskSchedule.dateString(from: target, calendar: calendar)
        date = string
        let current = ScheduledTaskCalendar.monthContaining(
            dateString: string,
            timeZoneID: timeZoneID,
            now: Date()
        )
        displayYear = current.year
        displayMonth = current.month
    }
}
