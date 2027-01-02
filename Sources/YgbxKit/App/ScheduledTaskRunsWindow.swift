import AppKit
import Observation
import SwiftUI

/// 执行记录窗口的选中状态（筛选 + 当前记录）。窗口按单例复用，
/// 每次从入口打开时由控制器重置筛选与选中项。
@MainActor
@Observable
final class ScheduledTaskRunsWindowState {
    var filter: ScheduledTaskRunFilter = .all
    /// 当前选中的记录 id；不在筛选结果里时界面回退到第一条。
    var selectedRunId: UUID?
}

/// 独立的「执行记录」窗口：左侧是按天分组的历史列表，右侧是选中记录的
/// 完整详情与「上一条 / 下一条」快速切换。
///
/// 查看详情、逐条切换、再执行一次、编辑为新规则都在本窗口内完成，
/// 不会把用户带回设置页；只有显式点「打开规则 →」才跳设置页编辑器。
@MainActor
final class ScheduledTaskRunsWindowController: NSWindowController {
    static let shared = ScheduledTaskRunsWindowController()
    private let state = ScheduledTaskRunsWindowState()

    private init() {
        super.init(window: nil)
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    static func show(runId: UUID? = nil, filter: ScheduledTaskRunFilter = .all) {
        let controller = shared
        controller.state.filter = filter
        controller.state.selectedRunId = runId
        controller.buildWindowIfNeeded()
        if controller.window?.isVisible != true {
            controller.window?.center()
        }
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildWindowIfNeeded() {
        guard window == nil else { return }
        let view = ScheduledTaskRunsWindowView(
            store: .shared,
            state: state,
            onOpenRule: { ruleId in
                ScheduledTaskRoute.openSettings(ruleId: ruleId)
            },
            onEditAsNewRule: { task in
                let copy = task.copiedAsNewRule()
                ScheduledTaskRoute.openSettings(startsNewRule: true, template: copy)
            }
        )
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.title = String(localized: "Run history", bundle: .ygbxResources)
        window.titleVisibility = .hidden
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.setContentSize(NSSize(width: 900, height: 600))
        window.minSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        window.appearance = Theme.windowAppearance
        window.configureGlassChrome()
        self.window = window
    }
}

struct ScheduledTaskRunsWindowView: View {
    var store: ScheduledTaskStore
    let state: ScheduledTaskRunsWindowState
    let onOpenRule: (UUID) -> Void
    let onEditAsNewRule: (ScheduledTask) -> Void

    @State private var runningRuleIds: Set<UUID> = []
    @State private var pendingConfirmRunId: UUID?
    @State private var notice: RunAgainNotice?
    @State private var scrollRequest: UUID?
    @State private var now = Date()
    @State private var windowVisible = true

    private struct RunAgainNotice: Equatable {
        let entryId: UUID
        let outcome: ScheduledTaskRunOutcome
        let message: String
        let newRunId: UUID?
    }

    var body: some View {
        let all = ScheduledTaskDisplay.allRuns(tasks: store.tasks)
        let filtered = ScheduledTaskRunFilter.filter(all, by: state.filter)
        let selectedId = ScheduledTaskRunBrowser.selection(keeping: state.selectedRunId, in: filtered)
        let selectedEntry = filtered.first { $0.id == selectedId }
        let filteredIds = filtered.map(\.id)

        VStack(spacing: 0) {
            topBar(total: all.count)
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            HStack(spacing: 0) {
                listPane(all: all, filtered: filtered, selectedId: selectedId)
                    .frame(width: 310)
                Rectangle().fill(Theme.chromeHairline).frame(width: 1)
                detailPane(
                    entry: selectedEntry,
                    filtered: filtered,
                    selectedId: selectedId,
                    totalCount: all.count
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .onAppear {
            if state.selectedRunId == nil {
                state.selectedRunId = selectedId
            }
        }
        .onChange(of: state.filter) { _, _ in
            pendingConfirmRunId = nil
            let current = ScheduledTaskDisplay.allRuns(tasks: store.tasks)
            let next = ScheduledTaskRunFilter.filter(current, by: state.filter)
            state.selectedRunId = ScheduledTaskRunBrowser.selection(
                keeping: state.selectedRunId,
                in: next
            )
        }
        .onChange(of: filteredIds) { _, ids in
            if let current = state.selectedRunId, !ids.contains(current) {
                state.selectedRunId = ids.first
                pendingConfirmRunId = nil
            }
        }
        .onWindowVisibilityChange { windowVisible = $0 }
        .task(id: windowVisible) {
            guard windowVisible else { return }
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    // MARK: Top bar

    private func topBar(total: Int) -> some View {
        let stats = ScheduledTaskRunStats(history: store.tasks.flatMap(\.history))
        return HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Run history", bundle: .ygbxResources))
                    .font(Theme.display(18, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                Text(verbatim: String.localizedStringWithFormat(
                    String(localized: "Total %d · executed %d · not run %d · failed %d · trials %d", bundle: .ygbxResources),
                    total,
                    stats.executed,
                    stats.skipped,
                    stats.failed,
                    stats.trial
                ))
                .font(Theme.mono(10))
                .monospacedDigit()
                .foregroundStyle(Theme.chromeMuted)
            }
            Spacer(minLength: 8)
            Text(String(localized: "History is read-only — re-running adds a new record; editing creates a new rule.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 330, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 12)
    }

    // MARK: List pane

    private func listPane(
        all: [ScheduledTaskRunEntry],
        filtered: [ScheduledTaskRunEntry],
        selectedId: UUID?
    ) -> some View {
        VStack(spacing: 0) {
            filterBar(entries: all)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            if filtered.isEmpty {
                emptyBox(
                    title: all.isEmpty
                        ? String(localized: "No run history yet", bundle: .ygbxResources)
                        : String(localized: "No runs match this filter", bundle: .ygbxResources),
                    detail: all.isEmpty
                        ? String(localized: "Run a rule or trial-run it; results will appear here.", bundle: .ygbxResources)
                        : String(localized: "Try another filter.", bundle: .ygbxResources)
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(ScheduledTaskDisplay.groupedByDay(filtered, now: now)) { group in
                                Text(verbatim: group.label)
                                    .font(Theme.mono(10, weight: .medium))
                                    .foregroundStyle(Theme.chromeFaint)
                                    .padding(.horizontal, 6)
                                    .padding(.top, 7)
                                    .padding(.bottom, 2)
                                ForEach(group.entries) { entry in
                                    ScheduledTaskRunListRow(
                                        entry: entry,
                                        rule: store.task(id: entry.taskId),
                                        isSelected: entry.id == selectedId,
                                        isRunning: runningRuleIds.contains(entry.taskId),
                                        onSelect: { select(entry.id) },
                                        onRunAgain: { requestRunAgain(entry) },
                                        onEditAsNewRule: {
                                            if let rule = store.task(id: entry.taskId) {
                                                onEditAsNewRule(rule)
                                            }
                                        }
                                    )
                                    .id(entry.id)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 10)
                    }
                    .onChange(of: scrollRequest) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func filterBar(entries: [ScheduledTaskRunEntry]) -> some View {
        HStack(spacing: 3) {
            ForEach(ScheduledTaskRunFilter.allCases, id: \.self) { item in
                let on = state.filter == item
                Button {
                    pendingConfirmRunId = nil
                    state.filter = item
                } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: filterTitle(item))
                            .font(Theme.mono(10, weight: on ? .semibold : .regular))
                        Text(verbatim: "\(item.count(in: entries))")
                            .font(Theme.mono(10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(on ? Theme.chromeForeground : Theme.chromeFaint)
                    }
                    .foregroundStyle(on ? Theme.chromeForeground : Theme.chromeMuted)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(on ? Theme.taskSelection.opacity(0.20) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm)
                            .strokeBorder(
                                on ? Theme.taskSelection.opacity(0.55) : Theme.chromeHairline.opacity(0.8),
                                lineWidth: 0.8
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
            Spacer(minLength: 0)
        }
    }

    private func filterTitle(_ filter: ScheduledTaskRunFilter) -> String {
        switch filter {
        case .all: return String(localized: "All", bundle: .ygbxResources)
        case .executed: return String(localized: "Executed", bundle: .ygbxResources)
        case .skipped: return String(localized: "Not run", bundle: .ygbxResources)
        case .failed: return String(localized: "Failed", bundle: .ygbxResources)
        case .trial: return String(localized: "Trial", bundle: .ygbxResources)
        }
    }

    // MARK: Detail pane

    private func detailPane(
        entry: ScheduledTaskRunEntry?,
        filtered: [ScheduledTaskRunEntry],
        selectedId: UUID?,
        totalCount: Int
    ) -> some View {
        VStack(spacing: 0) {
            navigationBar(filtered: filtered, selectedId: selectedId)
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            if let entry {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        detailHeader(entry)
                        if let rule = store.task(id: entry.taskId) {
                            actionArea(entry: entry, rule: rule)
                        }
                        if let notice, notice.entryId == entry.id {
                            noticeBar(notice)
                        }
                        resultCard(entry)
                        ruleCard(entry)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                emptyBox(
                    title: totalCount == 0
                        ? String(localized: "No run history yet", bundle: .ygbxResources)
                        : String(localized: "No runs match this filter", bundle: .ygbxResources),
                    detail: totalCount == 0
                        ? String(localized: "Run a rule or trial-run it; results will appear here.", bundle: .ygbxResources)
                        : String(localized: "Try another filter.", bundle: .ygbxResources)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func navigationBar(
        filtered: [ScheduledTaskRunEntry],
        selectedId: UUID?
    ) -> some View {
        let position = ScheduledTaskRunBrowser.position(of: selectedId, in: filtered)
        let previous = ScheduledTaskRunBrowser.step(from: selectedId, in: filtered, delta: -1)
        let next = ScheduledTaskRunBrowser.step(from: selectedId, in: filtered, delta: 1)
        return HStack(spacing: 6) {
            navButton(
                title: String(localized: "↑ Previous", bundle: .ygbxResources),
                help: String(localized: "Previous run in the list (⌘↑)", bundle: .ygbxResources),
                key: .upArrow,
                enabled: previous != nil
            ) {
                guard let previous else { return }
                pendingConfirmRunId = nil
                state.selectedRunId = previous
                scrollRequest = previous
            }
            if let position {
                Text(verbatim: "\(position.index) / \(position.total)")
                    .font(Theme.mono(10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(minWidth: 48)
            }
            navButton(
                title: String(localized: "Next ↓", bundle: .ygbxResources),
                help: String(localized: "Next run in the list (⌘↓)", bundle: .ygbxResources),
                key: .downArrow,
                enabled: next != nil
            ) {
                guard let next else { return }
                pendingConfirmRunId = nil
                state.selectedRunId = next
                scrollRequest = next
            }
            Spacer(minLength: 4)
            Text(String(localized: "History is read-only", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func navButton(
        title: String,
        help: String,
        key: KeyEquivalent,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.mono(10, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .bracketBorder()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.32)
        .help(help)
        .keyboardShortcut(key, modifiers: .command)
    }

    private func detailHeader(_ entry: ScheduledTaskRunEntry) -> some View {
        let color = scheduledRunColor(entry.run.outcome)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 7) {
                Text(verbatim: "\(ScheduledTaskDisplay.outcomeIcon(entry.run.outcome)) \(ScheduledTaskDisplay.outcomeLongTitle(entry.run.outcome))")
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(color.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.md)
                            .strokeBorder(color.opacity(0.45), lineWidth: 1)
                    )
                if entry.run.trigger != .schedule {
                    triggerTag(entry.run.trigger)
                }
                Spacer(minLength: 0)
            }
            Text(verbatim: entry.taskName)
                .font(Theme.display(17, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(verbatim: ScheduledTaskDisplay.fullStampLabel(entry.run.at, timeZoneID: entry.timeZoneID))
                    .font(Theme.mono(10))
                    .monospacedDigit()
                    .foregroundStyle(Theme.chromeMuted)
                Text(verbatim: entry.timeZoneID)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
            }
        }
    }

    private func triggerTag(_ trigger: ScheduledTaskRunTrigger) -> some View {
        Text(verbatim: ScheduledTaskDisplay.triggerTitle(trigger))
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeFaint)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(Theme.chromeHairline, lineWidth: 0.8))
            .fixedSize()
    }

    // MARK: Actions

    @ViewBuilder
    private func actionArea(entry: ScheduledTaskRunEntry, rule: ScheduledTask) -> some View {
        let isRunning = runningRuleIds.contains(rule.id)
        if pendingConfirmRunId == entry.id && rule.submit {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: String.localizedStringWithFormat(
                    String(localized: "Will send and press Return to %@", bundle: .ygbxResources),
                    ScheduledTaskDisplay.targetDetail(rule)
                ))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.activityAttentionInk)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    actionButton(
                        String(localized: "Confirm run", bundle: .ygbxResources),
                        tint: Theme.activityAttentionInk,
                        filled: true
                    ) {
                        executeRunAgain(entry, rule: rule)
                    }
                    actionButton(
                        String(localized: "Cancel", bundle: .ygbxResources),
                        tint: Theme.chromeMuted,
                        filled: false
                    ) {
                        pendingConfirmRunId = nil
                    }
                    Spacer(minLength: 0)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    actionButton(
                        isRunning
                            ? String(localized: "Running…", bundle: .ygbxResources)
                            : String(localized: "▶ Run again", bundle: .ygbxResources),
                        tint: Theme.activitySuccessInk,
                        filled: true
                    ) {
                        guard !isRunning else { return }
                        if rule.submit {
                            pendingConfirmRunId = entry.id
                        } else {
                            executeRunAgain(entry, rule: rule)
                        }
                    }
                    .disabled(isRunning)
                    .opacity(isRunning ? 0.45 : 1)
                    actionButton(
                        String(localized: "Edit as new rule", bundle: .ygbxResources),
                        tint: Theme.chromeForeground,
                        filled: false
                    ) {
                        onEditAsNewRule(rule)
                    }
                    Spacer(minLength: 4)
                    Button {
                        onOpenRule(entry.taskId)
                    } label: {
                        Text(String(localized: "Open rule →", bundle: .ygbxResources))
                            .font(Theme.mono(10, weight: .medium))
                            .foregroundStyle(Theme.chromeMuted)
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                    .help(String(localized: "Open the original rule in the editor", bundle: .ygbxResources))
                }
                Text(rule.submit
                     ? String(localized: "Running again presses Return for real; risky commands are blocked. Editing copies the rule as a new one — history is never modified.", bundle: .ygbxResources)
                     : String(localized: "Running again fills the input line without pressing Return. Editing copies the rule as a new one — history is never modified.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func actionButton(
        _ title: String,
        tint: Color,
        filled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.mono(10, weight: filled ? .semibold : .medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(filled ? tint.opacity(0.14) : Color.clear)
                .overlay(
                    Rectangle()
                        .strokeBorder(filled ? tint.opacity(0.45) : Theme.chromeHairline, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    private func noticeBar(_ notice: RunAgainNotice) -> some View {
        let color = scheduledRunColor(notice.outcome)
        return HStack(spacing: 7) {
            Text(verbatim: "\(ScheduledTaskDisplay.outcomeIcon(notice.outcome)) \(ScheduledTaskDisplay.outcomeLongTitle(notice.outcome))")
                .font(Theme.mono(10, weight: .semibold))
                .foregroundStyle(color)
                .fixedSize()
            Text(verbatim: notice.message)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let newRunId = notice.newRunId {
                Button {
                    self.notice = nil
                    pendingConfirmRunId = nil
                    state.filter = .all
                    state.selectedRunId = newRunId
                } label: {
                    Text(String(localized: "Show new run →", bundle: .ygbxResources))
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .underline()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(color.opacity(0.10))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(color.opacity(0.35), lineWidth: 1))
    }

    // MARK: Cards

    private func resultCard(_ entry: ScheduledTaskRunEntry) -> some View {
        RunsDetailCard(
            title: String(localized: "What happened", bundle: .ygbxResources),
            hint: ScheduledTaskDisplay.outcomeLongTitle(entry.run.outcome)
        ) {
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: entry.run.message)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Rectangle().fill(Theme.chromeHairline.opacity(0.6)).frame(height: 1)
                detailRow(
                    String(localized: "Status", bundle: .ygbxResources),
                    "\(ScheduledTaskDisplay.outcomeIcon(entry.run.outcome)) \(ScheduledTaskDisplay.outcomeLongTitle(entry.run.outcome))"
                )
                detailRow(
                    String(localized: "Trigger", bundle: .ygbxResources),
                    ScheduledTaskDisplay.triggerTitle(entry.run.trigger)
                )
                detailRow(
                    String(localized: "Time", bundle: .ygbxResources),
                    "\(ScheduledTaskDisplay.fullStampLabel(entry.run.at, timeZoneID: entry.timeZoneID)) · \(entry.timeZoneID)"
                )
                detailRow(
                    String(localized: "Rule", bundle: .ygbxResources),
                    entry.taskName
                )
            }
        }
    }

    private func ruleCard(_ entry: ScheduledTaskRunEntry) -> some View {
        let rule = store.task(id: entry.taskId)
        return RunsDetailCard(
            title: String(localized: "Rule", bundle: .ygbxResources),
            hint: rule == nil
                ? nil
                : String(localized: "Current settings — later edits do not rewrite this record", bundle: .ygbxResources)
        ) {
            if let rule {
                VStack(alignment: .leading, spacing: 7) {
                    detailRow(
                        String(localized: "Schedule", bundle: .ygbxResources),
                        "\(ScheduledTaskDisplay.scheduleSummary(rule)) · \(rule.timeZoneID)"
                    )
                    detailRow(
                        String(localized: "Target", bundle: .ygbxResources),
                        ScheduledTaskDisplay.targetDetail(rule)
                    )
                    detailRow(
                        String(localized: "Launch", bundle: .ygbxResources),
                        rule.launch == .agent
                            ? String(localized: "Agent template", bundle: .ygbxResources)
                            : String(localized: "Shell command", bundle: .ygbxResources)
                    )
                    detailRow(
                        String(localized: "Send", bundle: .ygbxResources),
                        rule.submit
                            ? String(localized: "Submits and presses Return", bundle: .ygbxResources)
                            : String(localized: "Fills only, does not press Return", bundle: .ygbxResources)
                    )
                    if !rule.content.isEmpty {
                        Rectangle().fill(Theme.chromeHairline.opacity(0.6)).frame(height: 1)
                        Text(String(localized: "Content", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeFaint)
                        Text(verbatim: rule.content)
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeForeground)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.chromeBackground.opacity(0.7))
                            .overlay(Rectangle().strokeBorder(Theme.chromeHairline.opacity(0.8), lineWidth: 1))
                    }
                }
            } else {
                Text(String(localized: "The rule for this run was deleted — history is kept for reference.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(verbatim: label)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .frame(width: 64, alignment: .leading)
            Text(verbatim: value)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeForeground)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func emptyBox(title: String, detail: String) -> some View {
        VStack(spacing: 5) {
            Text(verbatim: title)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
            Text(verbatim: detail)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 14)
    }

    // MARK: State changes

    private func select(_ id: UUID) {
        pendingConfirmRunId = nil
        state.selectedRunId = id
    }

    private func requestRunAgain(_ entry: ScheduledTaskRunEntry) {
        pendingConfirmRunId = nil
        notice = nil
        state.selectedRunId = entry.id
        guard let rule = store.task(id: entry.taskId) else { return }
        if rule.submit {
            pendingConfirmRunId = entry.id
        } else {
            executeRunAgain(entry, rule: rule)
        }
    }

    private func executeRunAgain(_ entry: ScheduledTaskRunEntry, rule: ScheduledTask) {
        guard runningRuleIds.insert(rule.id).inserted else { return }
        pendingConfirmRunId = nil
        state.selectedRunId = entry.id
        ScheduledTaskScheduler.shared.runNow(rule) { run in
            runningRuleIds.remove(rule.id)
            if let run {
                notice = RunAgainNotice(
                    entryId: entry.id,
                    outcome: run.outcome,
                    message: run.message,
                    newRunId: run.id
                )
            } else {
                notice = RunAgainNotice(
                    entryId: entry.id,
                    outcome: .failed,
                    message: String(localized: "Could not run — check the rule and target.", bundle: .ygbxResources),
                    newRunId: nil
                )
            }
        }
    }
}

// MARK: - List row

private struct ScheduledTaskRunListRow: View {
    let entry: ScheduledTaskRunEntry
    let rule: ScheduledTask?
    let isSelected: Bool
    let isRunning: Bool
    let onSelect: () -> Void
    let onRunAgain: () -> Void
    let onEditAsNewRule: () -> Void

    @State private var hovering = false

    private var color: Color { scheduledRunColor(entry.run.outcome) }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onSelect) {
                HStack(alignment: .top, spacing: 6) {
                    Text(verbatim: ScheduledTaskDisplay.outcomeIcon(entry.run.outcome))
                        .font(Theme.mono(10.5, weight: .semibold))
                        .foregroundStyle(color)
                        .frame(width: 13, alignment: .center)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(verbatim: ScheduledTaskDisplay.localTimeLabel(entry.run.at))
                                .font(Theme.mono(10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.chromeForeground)
                            Text(verbatim: ScheduledTaskDisplay.outcomeShortTitle(entry.run.outcome))
                                .font(Theme.mono(10, weight: .medium))
                                .foregroundStyle(color)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if entry.run.trigger != .schedule {
                                Text(verbatim: ScheduledTaskDisplay.triggerTitle(entry.run.trigger))
                                    .font(Theme.mono(10))
                                    .foregroundStyle(Theme.chromeFaint)
                                    .lineLimit(1)
                            }
                        }
                        Text(verbatim: entry.taskName)
                            .font(Theme.mono(10, weight: .medium))
                            .foregroundStyle(Theme.chromeForeground)
                            .lineLimit(1)
                        Text(verbatim: entry.run.message)
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .padding(.leading, 7)
                .padding(.trailing, showsActions ? 2 : 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)

            if showsActions {
                HStack(spacing: 0) {
                    rowActionButton(
                        systemName: isRunning ? "hourglass" : "arrow.clockwise",
                        tint: Theme.activitySuccessInk,
                        help: String(localized: "Run again", bundle: .ygbxResources),
                        enabled: !isRunning,
                        action: onRunAgain
                    )
                    rowActionButton(
                        systemName: "square.and.pencil",
                        tint: Theme.chromeMuted,
                        help: String(localized: "Edit as new rule", bundle: .ygbxResources),
                        enabled: true,
                        action: onEditAsNewRule
                    )
                }
                .padding(.trailing, 3)
            }
        }
        .background(rowBackground)
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle()
                    .fill(Theme.taskSelection)
                    .frame(width: 2)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .strokeBorder(
                    isSelected ? Theme.taskSelection.opacity(0.45) : Color.clear,
                    lineWidth: 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .onHover { hovering = $0 }
    }

    private var showsActions: Bool {
        rule != nil && (isSelected || hovering)
    }

    private var rowBackground: Color {
        if isSelected { return Theme.taskSelection.opacity(0.18) }
        if hovering { return Theme.chromeFaint.opacity(0.08) }
        return .clear
    }

    private func rowActionButton(
        systemName: String,
        tint: Color,
        help: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 19, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .help(help)
    }
}

// MARK: - Detail card

private struct RunsDetailCard<Content: View>: View {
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

// MARK: - Shared helpers

@MainActor
private func scheduledRunColor(_ outcome: ScheduledTaskRunOutcome) -> Color {
    switch outcome {
    case .delivered, .submitted: return Theme.activitySuccessInk
    case .skipped: return Theme.activityAttentionInk
    case .failed: return Theme.activityFailureInk
    case .trial: return Theme.chromeMuted
    }
}
