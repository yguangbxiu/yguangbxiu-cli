import AppKit
import SwiftUI

// MARK: - Titlebar pill

/// 标题栏右上角常驻的「定时任务」胶囊：
///   * 无异常：显示最近一次即将触发的时间（`HH:mm` 或跨天 `MM-dd HH:mm`）；
///   * 有失败：红色 + 待处理计数；仅未执行：琥珀色 + 待处理计数；
///   * 点击开关右上角异常优先面板。
struct ScheduledTaskPill: View {
    var store = ScheduledTaskStore.shared
    @State private var isHovered = false
    @State private var now = Date()
    @State private var windowVisible = true

    var body: some View {
        let failed = store.failedAlertCount
        let missed = store.missedAlertCount
        let pending = failed + missed
        let next = ScheduledTaskSchedule.nextFire(for: store.tasks, after: now)
        let flashOutcome = ScheduledTaskPillFlash.shared.outcome
        let flashLabel: String? = pending == 0 ? flashOutcome.map(ScheduledTaskDisplay.outcomeShortTitle) : nil
        let label: String = {
            if pending > 0 { return String(localized: "Pending", bundle: .ygbxResources) }
            if let flashLabel { return flashLabel }
            if let next {
                return ScheduledTaskDisplay.nextFireLabel(
                    next.date,
                    timeZoneID: next.task.timeZoneID,
                    now: now
                )
            }
            return String(localized: "No schedules", bundle: .ygbxResources)
        }()
        let tint: Color = failed > 0
            ? Theme.activityFailure
            : (missed > 0
               ? Theme.activityAttention
               : (flashLabel != nil
                  ? Theme.activitySuccess
                  : (isHovered ? Theme.chromeForeground : Theme.chromeMuted)))
        let badgeBackground: Color = failed > 0 ? Theme.activityFailure : Theme.activityAttention
        let badgeText: Color = failed > 0 ? Color.white : Color(nsColor: NSColor(srgbRed: 0.14, green: 0.11, blue: 0.05, alpha: 1))
        let help = helpText(failed: failed, missed: missed, next: next)

        Button {
            ScheduledTaskRoute.togglePanel()
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: "clock")
                    .font(.system(size: 10.5, weight: .medium))
                Text(verbatim: label)
                    .font(Theme.mono(10.5, weight: pending > 0 || flashLabel != nil ? .semibold : .regular))
                    .monospacedDigit()
                    .lineLimit(1)
                if pending > 0 {
                    Text(verbatim: "\(pending)")
                        .font(Theme.mono(10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(badgeText)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(Capsule().fill(badgeBackground))
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                Capsule().fill(
                    failed > 0
                        ? Theme.activityFailure.opacity(0.14)
                        : (missed > 0
                           ? Theme.activityAttention.opacity(0.14)
                           : (flashLabel != nil
                              ? Theme.activitySuccess.opacity(0.14)
                              : (isHovered ? Theme.chromeHover : Color.clear)))
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    failed > 0
                        ? Theme.activityFailure.opacity(0.45)
                        : (missed > 0
                           ? Theme.activityAttention.opacity(0.45)
                           : (flashLabel != nil ? Theme.activitySuccess.opacity(0.45) : Theme.chromeHairline)),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        // 空闲时每 30s 刷一次「下次执行」，避免跨过触发时刻后还停留在旧时间。
        // 窗口不可见（最小化 / ⌘H / 完全遮挡）时停表，恢复可见立刻补刷一次。
        .onWindowVisibilityChange { windowVisible = $0 }
        .task(id: windowVisible) {
            guard windowVisible else { return }
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func helpText(
        failed: Int,
        missed: Int,
        next: (task: ScheduledTask, date: Date)?
    ) -> String {
        if failed + missed > 0 {
            return String.localizedStringWithFormat(
                String(localized: "Scheduled tasks: %d failed · %d not run — click to review", bundle: .ygbxResources),
                failed,
                missed
            )
        }
        if let next {
            let time = ScheduledTaskDisplay.nextFireLabel(
                next.date,
                timeZoneID: next.task.timeZoneID,
                now: now
            )
            return String.localizedStringWithFormat(
                String(localized: "Scheduled tasks: no issues · next run at %@", bundle: .ygbxResources),
                time
            )
        }
        return String(localized: "Scheduled tasks: no issues · no enabled rules", bundle: .ygbxResources)
    }
}

// MARK: - Panel view

/// 右上角弹出面板：异常按「执行失败 → 未执行 / 已跳过」优先置顶，
/// 下方是即将执行的启用规则。点击「管理全部规则 →」进入设置页。
struct ScheduledTasksPanelView: View {
    var store = ScheduledTaskStore.shared
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    let onEditRule: (UUID) -> Void
    let onEditAsNewRule: (ScheduledTask) -> Void
    let onOpenRuns: () -> Void
    @State private var notice: String?
    @State private var expandedRunIds: Set<UUID> = []
    @State private var runningRuleIds: Set<UUID> = []
    @State private var now = Date()
    @State private var windowVisible = true

    var body: some View {
        let failed = store.alerts.filter { $0.kind == .failed }
        let missed = store.alerts.filter { $0.kind == .missed }
        let enabledCount = store.tasks.filter(\.enabled).count
        let upcoming = ScheduledTaskSchedule.upcoming(tasks: store.tasks, after: now, limit: 3)
        let recent = Array(ScheduledTaskDisplay.allRuns(tasks: store.tasks).prefix(5))

        VStack(spacing: 0) {
            header(failed: failed.count, missed: missed.count, enabled: enabledCount)
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !failed.isEmpty {
                        sectionHeader(
                            title: String(localized: "Failed", bundle: .ygbxResources),
                            count: failed.count
                        )
                        ForEach(failed) { alert in
                            alertCard(alert)
                        }
                    }
                    if !missed.isEmpty {
                        sectionHeader(
                            title: String(localized: "Not run / skipped", bundle: .ygbxResources),
                            count: missed.count
                        )
                        ForEach(missed) { alert in
                            alertCard(alert)
                        }
                    }
                    if failed.isEmpty && missed.isEmpty {
                        emptyState
                    }
                    recentHeader
                    if recent.isEmpty {
                        Text(String(localized: "No run history yet — run a rule or trial-run it and results show up here.", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(recent) { entry in
                            recentRow(entry)
                        }
                    }
                    sectionHeader(
                        title: String(localized: "Upcoming", bundle: .ygbxResources),
                        count: nil
                    )
                    if upcoming.isEmpty {
                        Text(String(localized: "No enabled rules yet.", bundle: .ygbxResources))
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.chromeMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(Array(upcoming.enumerated()), id: \.element.task.id) { _, item in
                            upcomingRow(task: item.task, date: item.date)
                        }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            footer(hasAlerts: !store.alerts.isEmpty)
        }
        .frame(width: 380)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassWindowBackground(fallback: Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .ignoresSafeArea(.all)
        .onWindowVisibilityChange { windowVisible = $0 }
        .task(id: windowVisible) {
            guard windowVisible else { return }
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var recentHeader: some View {
        HStack(spacing: 6) {
            Text(String(localized: "Recent runs", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeFaint)
            Spacer(minLength: 4)
            Button {
                onOpenRuns()
            } label: {
                Text(String(localized: "All runs →", bundle: .ygbxResources))
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
        }
        .padding(.horizontal, 2)
    }

    private func recentRow(_ entry: ScheduledTaskRunEntry) -> some View {
        let task = store.task(id: entry.taskId)
        return ScheduledTaskRunRowView(
            entry: entry,
            rule: task,
            style: .card,
            timeText: ScheduledTaskDisplay.stampLabel(entry.run.at, timeZoneID: entry.timeZoneID),
            showsRuleName: true,
            isExpanded: expandedRunIds.contains(entry.id),
            isRunning: runningRuleIds.contains(entry.taskId),
            confirmTargetText: nil,
            onToggle: { toggleRecentExpanded(entry.id) },
            onRunAgain: { runRecentAgain(entry) },
            onEditAsNewRule: { if let task { onEditAsNewRule(task) } },
            onOpenRule: task == nil ? nil : { onEditRule(entry.taskId) }
        )
    }

    private func toggleRecentExpanded(_ id: UUID) {
        if expandedRunIds.contains(id) {
            expandedRunIds.remove(id)
        } else {
            expandedRunIds.insert(id)
        }
    }

    private func runRecentAgain(_ entry: ScheduledTaskRunEntry) {
        notice = nil
        guard let task = store.task(id: entry.taskId) else {
            notice = String(localized: "The rule for this run was deleted — history is kept for reference.", bundle: .ygbxResources)
            return
        }
        guard runningRuleIds.insert(task.id).inserted else { return }
        ScheduledTaskScheduler.shared.runNow(task) { run in
            runningRuleIds.remove(task.id)
            if let run {
                notice = run.message
            } else {
                notice = String(localized: "Could not run — check the rule and target.", bundle: .ygbxResources)
            }
        }
    }

    private func header(failed: Int, missed: Int, enabled: Int) -> some View {
        let pending = failed + missed
        let summary = pending > 0
            ? String.localizedStringWithFormat(
                String(localized: "%d pending · %d enabled", bundle: .ygbxResources),
                pending,
                enabled
            )
            : String.localizedStringWithFormat(
                String(localized: "No issues · %d enabled", bundle: .ygbxResources),
                enabled
            )
        return HStack(spacing: 7) {
            Text(String(localized: "Scheduled Tasks", bundle: .ygbxResources))
                .font(Theme.mono(13, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)
            Text(verbatim: summary)
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
            Spacer(minLength: 8)
            HoverableIconButton(
                systemName: "xmark",
                fontSize: 10.5,
                size: Theme.chromeCompactButtonSize,
                help: "Close",
                action: onClose
            )
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .frame(height: 48)
    }

    private func sectionHeader(title: String, count: Int?) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: title)
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeFaint)
            if let count {
                Text(verbatim: "\(count)")
                    .font(Theme.mono(10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.chromeMuted)
            }
        }
        .padding(.horizontal, 2)
    }

    private func alertCard(_ alert: ScheduledTaskAlert) -> some View {
        let task = store.task(id: alert.ruleId)
        let isFailed = alert.kind == .failed
        let accent = isFailed ? Theme.activityFailure : Theme.activityAttention
        let tagTextColor: Color = isFailed
            ? Color.white
            : Color(nsColor: NSColor(srgbRed: 0.14, green: 0.11, blue: 0.05, alpha: 1))
        let name = task.map(ScheduledTaskDisplay.ruleName(_:))
            ?? String(localized: "Deleted rule", bundle: .ygbxResources)
        let zone = task?.timeZoneID ?? TimeZone.current.identifier
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Text(verbatim: ScheduledTaskDisplay.alertKindTitle(alert.kind))
                    .font(Theme.mono(10, weight: .semibold))
                    .foregroundStyle(tagTextColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(accent))
                Text(verbatim: name)
                    .font(Theme.mono(11.5, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(verbatim: ScheduledTaskDisplay.dayTimeLabel(alert.time, timeZoneID: zone, now: now))
                    .font(Theme.mono(10))
                    .monospacedDigit()
                    .foregroundStyle(Theme.chromeFaint)
            }
            Text(verbatim: alert.reason)
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                BracketButton(String(localized: "Retry", bundle: .ygbxResources)) {
                    retry(alert)
                }
                if task != nil {
                    BracketButton(String(localized: "Edit rule", bundle: .ygbxResources)) {
                        onEditRule(alert.ruleId)
                    }
                }
                BracketButton(String(localized: "Ignore this run", bundle: .ygbxResources)) {
                    store.removeAlert(id: alert.id)
                }
            }
        }
        .padding(10)
        .background(accent.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg)
                .strokeBorder(accent.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg))
    }

    private func retry(_ alert: ScheduledTaskAlert) {
        switch ScheduledTaskScheduler.shared.retry(alert) {
        case .accepted:
            notice = String(localized: "Retry triggered — the alert clears on success.", bundle: .ygbxResources)
        case .alreadyRan:
            notice = String(localized: "This rule is already running.", bundle: .ygbxResources)
        case .unknownTask:
            store.removeAlert(id: alert.id)
            notice = String(localized: "The rule no longer exists; the alert was removed.", bundle: .ygbxResources)
        case .disabled:
            notice = String(localized: "The rule is paused.", bundle: .ygbxResources)
        case .invalid(let errors):
            notice = errors.first?.message
        }
    }

    private var emptyState: some View {
        VStack(alignment: .center, spacing: 4) {
            Text(String(localized: "✓ No failed or skipped runs", bundle: .ygbxResources))
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.activitySuccessInk)
            Text(String(localized: "Failures and skipped runs will surface here, failed first.", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
    }

    private func upcomingRow(task: ScheduledTask, date: Date) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: ScheduledTaskDisplay.nextFireLabel(date, timeZoneID: task.timeZoneID, now: now))
                .font(Theme.mono(11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.activitySuccessInk)
            Text(verbatim: ScheduledTaskDisplay.ruleName(task))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(task.submit
                 ? String(localized: "Auto-submit", bundle: .ygbxResources)
                 : String(localized: "Fill only", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.chromeFaint.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg)
                .strokeBorder(Theme.chromeHairline.opacity(0.7), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg))
    }

    private func footer(hasAlerts: Bool) -> some View {
        HStack(spacing: 8) {
            if let notice {
                Text(verbatim: notice)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Button {
                    onOpenSettings()
                } label: {
                    Text(String(localized: "Manage all rules →", bundle: .ygbxResources))
                        .font(Theme.mono(10.5, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
            Spacer(minLength: 8)
            if hasAlerts {
                Button {
                    store.removeAllAlerts()
                    notice = nil
                } label: {
                    Text(String(localized: "Ignore all", bundle: .ygbxResources))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            } else {
                Text(String(localized: "launchd in sync", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.chromeFaint.opacity(0.06))
    }
}

// MARK: - Floating panel host

/// 定时任务弹出面板的 NSPanel 宿主，镜像 `InboxWindowController`：
/// 非激活浮动面板、每次打开重建宿主视图、失焦即收起、贴主窗口右上角。
@MainActor
final class ScheduledTasksPanelController: NSWindowController, DismissablePanel {
    static let shared = ScheduledTasksPanelController()

    private static let panelSize = NSSize(width: 380, height: 460)

    convenience init() {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.appearance = Theme.windowAppearance
        panel.applyGlassBacking()
        self.init(window: panel)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelResignedKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: panel
        )
    }

    @objc private func panelResignedKey(_ note: Notification) {
        dismiss()
    }

    func toggle(anchor: NSWindow?) {
        if window?.isVisible == true {
            dismiss()
        } else {
            show(anchor: anchor)
        }
    }

    func show(anchor: NSWindow?) {
        guard let panel = window else { return }
        let view = ScheduledTasksPanelView(
            onClose: { [weak self] in self?.dismiss() },
            onOpenSettings: { [weak self] in
                self?.dismiss()
                ScheduledTaskRoute.openSettings()
            },
            onEditRule: { [weak self] ruleId in
                self?.dismiss()
                ScheduledTaskRoute.openSettings(ruleId: ruleId)
            },
            onEditAsNewRule: { [weak self] task in
                let copy = task.copiedAsNewRule()
                self?.dismiss()
                ScheduledTaskRoute.openSettings(startsNewRule: true, template: copy)
            },
            onOpenRuns: { [weak self] in
                self?.dismiss()
                ScheduledTaskRoute.openRuns(filter: .all)
            }
        )
        let host = NSHostingController(rootView: view)
        host.safeAreaRegions = []
        panel.contentViewController = host
        panel.setContentSize(Self.panelSize)
        positionTopRight(of: anchor)
        panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        window?.orderOut(nil)
    }

    private func positionTopRight(of anchor: NSWindow?) {
        guard let panel = window else { return }
        let size = panel.frame.size
        let ref = anchor?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let preferred = NSPoint(
            x: ref.maxX - size.width - 16,
            y: ref.maxY - 44 - size.height
        )
        let visibleFrame = anchor?.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? ref
        panel.setFrameOrigin(PanelPlacement.clampedOrigin(
            preferred: preferred,
            panelSize: size,
            visibleFrame: visibleFrame
        ))
    }
}
