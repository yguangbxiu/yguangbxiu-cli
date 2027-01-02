import AppKit
import Observation
import SwiftUI

/// App-level menu-bar view of `AgentMonitor` — the same cross-window agent
/// set that feeds the right sidebar. AppKit owns only the `NSStatusItem`, the
/// popover hanging off it, and the live count on the button; `AgentMonitor`
/// remains the single source of truth.
///
/// The button shows the **unread result count** (total `unseenResultCount`
/// across every task in every window), and the popover is a two-tab panel:
/// 「Unread」 lists only tasks whose results are still waiting, 「All」 lists
/// every live agent tab. Both lists show at most `AgentMenuBarList.rowLimit`
/// rows until the user expands 「More」.
@MainActor
final class AgentMenuBarController: NSObject, NSPopoverDelegate {
    private let monitor: AgentMonitor
    private let settings: YgbxSettingsModel
    private let onOpenYgbx: () -> Void
    private let onOpenSettings: () -> Void
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var observing = false

    init(
        monitor: AgentMonitor = .shared,
        settings: YgbxSettingsModel = .shared,
        onOpenYgbx: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.settings = settings
        self.onOpenYgbx = onOpenYgbx
        self.onOpenSettings = onOpenSettings
        super.init()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
    }

    /// Starts a one-shot Observation loop. `AgentMonitor.unreadResultCount`
    /// reads every session's `unseenResultCount`, so a result landing / being
    /// read refreshes the count without a parallel notification system.
    func start() {
        guard !observing else { return }
        observing = true
        observe()
    }

    func stop() {
        observing = false
        closePopover()
        removeStatusItem()
    }

    private func observe() {
        guard observing else { return }
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            // Observation fires at willSet. Read the settled model values on
            // the next main-actor turn, then register the one-shot tracker again.
            Task { @MainActor in self?.observe() }
        }
    }

    /// Last count actually written to the button. Every title change used to
    /// rewrite all the NSStatusItem fields even when the rendered text was
    /// identical.
    private var lastRenderedCount: Int?

    /// Test seam: the count currently on the button.
    var renderedCountForTesting: Int? { lastRenderedCount }

    private func refresh() {
        guard settings.showInMenuBar else {
            removeStatusItem()
            return
        }
        // Unread results, not the live agent count: what the number should
        // answer is "how much finished work is waiting for me". A restored
        // display identity or an idle agent tab no longer inflates it.
        let count = monitor.unreadResultCount
        // nil lastRenderedCount (fresh item, or just removed) never equals
        // a real count, so the first render always writes.
        if count == lastRenderedCount { return }
        let item = ensureStatusItem()
        guard let button = item.button else { return }
        lastRenderedCount = count
        button.title = Self.countTitle(count)
        button.imagePosition = count == 0 ? .imageOnly : .imageLeading
        button.toolTip = Self.unreadTooltip(count)
        button.setAccessibilityLabel(button.toolTip)
    }

    static func unreadTooltip(_ count: Int, bundle: Bundle = .ygbxResources) -> String {
        guard count > 0 else {
            return String(localized: "No unread results", bundle: bundle)
        }
        if count == 1 {
            return String(localized: "1 result to review", bundle: bundle)
        }
        return String.localizedStringWithFormat(
            String(localized: "%d results to review", bundle: bundle),
            count
        )
    }

    private func ensureStatusItem() -> NSStatusItem {
        if let statusItem { return statusItem }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = YgbxMenuBarIcon.make()
            button.imageScaling = .scaleProportionallyDown
            button.imagePosition = .imageOnly
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item
        return item
    }

    private func removeStatusItem() {
        closePopover()
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
        lastRenderedCount = nil
    }

    // MARK: - Popover

    /// A transient popover closes itself on the mouse-down that lands on the
    /// status item too; without this guard the button's own action would then
    /// see `isShown == false` and immediately reopen what the click just closed.
    private var lastPopoverCloseAt: Date?

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            closePopover()
            return
        }
        if let closedAt = lastPopoverCloseAt,
           Date().timeIntervalSince(closedAt) < 0.2 {
            return
        }
        showPopover()
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        let view = AgentMenuBarPanel(
            monitor: monitor,
            settings: settings,
            onActivate: { [weak self] id in
                self?.closePopover()
                self?.monitor.onActivate(id)
            },
            onOpenYgbx: { [weak self] in
                self?.closePopover()
                self?.onOpenYgbx()
            },
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings()
            },
            onQuit: { NSApp.terminate(nil) },
            onPreferredHeightChange: { [weak self] height in
                self?.popover.contentSize = NSSize(
                    width: AgentMenuBarLayout.width,
                    height: height
                )
            }
        )
        let host = NSHostingController(rootView: view)
        host.safeAreaRegions = []
        popover.contentViewController = host
        let unread = AgentMenuBarList.withinWindow(
            monitor.unreadEntries,
            window: settings.menuBarTaskWindow
        )
        let visible = AgentMenuBarList(entries: unread).visible(expanded: false)
        popover.contentSize = NSSize(
            width: AgentMenuBarLayout.width,
            height: AgentMenuBarLayout.panelHeight(
                rowCount: visible.rows.count,
                hasExtraRow: visible.remaining > 0,
                showsMarkAll: monitor.unreadResultCount > 0
            )
        )
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        lastPopoverCloseAt = Date()
    }

    static func awakeModeTitle(
        _ mode: AwakeMode,
        bundle: Bundle = .ygbxResources
    ) -> String {
        let key: String
        switch mode {
        case .off: key = "Off"
        case .auto: key = "Auto"
        case .always: key = "Always"
        }
        return String(
            localized: String.LocalizationValue(key),
            bundle: bundle
        )
    }

    static func countTitle(_ count: Int) -> String {
        count > 0 ? "\(count)" : ""
    }
}

// MARK: - Time window & paging model

/// How far back the menu-bar lists and sidebar folder task lists look.
/// Defaults to 7 days so long-abandoned tabs don't crowd out recent work; the
/// user can narrow it or switch to 「All time」 from the popover or Settings.
/// The menu-bar copy persists under `general.menuBarTaskWindow`, the sidebar
/// copy under `sidebar.taskWindow` (both only when non-default).
enum TaskTimeWindow: String, CaseIterable, Identifiable {
    case oneDay = "1d"
    case threeDays = "3d"
    case sevenDays = "7d"
    case fourteenDays = "14d"
    case thirtyDays = "30d"
    case allTime = "all"

    static let `default`: Self = .sevenDays

    var id: String { rawValue }

    /// `nil` means no cutoff.
    var days: Int? {
        switch self {
        case .oneDay: 1
        case .threeDays: 3
        case .sevenDays: 7
        case .fourteenDays: 14
        case .thirtyDays: 30
        case .allTime: nil
        }
    }

    @MainActor
    var title: String {
        let key: String
        switch self {
        case .oneDay: key = "Last 1 day"
        case .threeDays: key = "Last 3 days"
        case .sevenDays: key = "Last 7 days"
        case .fourteenDays: key = "Last 14 days"
        case .thirtyDays: key = "Last 30 days"
        case .allTime: key = "All time"
        }
        return String(localized: String.LocalizationValue(key), bundle: .ygbxResources)
    }

    /// Sentence-case form for inline copy ("Showing only the last 7 days").
    /// The picker title is title-case, which reads wrong mid-sentence in
    /// English while Chinese has no case distinction.
    @MainActor
    var inlineTitle: String {
        switch self {
        case .oneDay:
            return String(localized: "the last day", bundle: .ygbxResources)
        case .threeDays, .sevenDays, .fourteenDays, .thirtyDays:
            return String.localizedStringWithFormat(
                String(localized: "the last %d days", bundle: .ygbxResources),
                days ?? 0
            )
        case .allTime:
            return String(localized: "all time", bundle: .ygbxResources)
        }
    }

    /// Cutoff instant for the window; `nil` means no cutoff.
    func cutoff(now: Date = Date()) -> Date? {
        guard let days else { return nil }
        return now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
    }

    /// Pure cutoff test over a timestamp; `now` is injectable.
    func includes(date: Date, now: Date = Date()) -> Bool {
        guard let cutoff = cutoff(now: now) else { return true }
        return date >= cutoff
    }

    /// Pure cutoff test over an entry's last activity; `now` is injectable.
    func includes(_ entry: AgentMonitor.Entry, now: Date = Date()) -> Bool {
        includes(date: entry.lastActivityAt, now: now)
    }
}

/// Historical name kept so the menu-bar call sites and tests keep compiling.
typealias MenuBarTaskWindow = TaskTimeWindow
/// Sidebar folder task lists share the same window vocabulary.
typealias SidebarTaskWindow = TaskTimeWindow

/// Pure paging rule for the popover lists: at most `rowLimit` rows by default,
/// with the rest kept behind one 「More (N)」 row until expanded.
struct AgentMenuBarList {
    static let rowLimit = 5
    let entries: [AgentMonitor.Entry]

    /// Applies the user's time window to a tab's entries before paging/search.
    static func withinWindow(
        _ entries: [AgentMonitor.Entry],
        window: MenuBarTaskWindow,
        now: Date = Date()
    ) -> [AgentMonitor.Entry] {
        entries.filter { window.includes($0, now: now) }
    }

    func visible(expanded: Bool) -> (rows: [AgentMonitor.Entry], remaining: Int) {
        guard !expanded, entries.count > Self.rowLimit else {
            return (entries, 0)
        }
        return (Array(entries.prefix(Self.rowLimit)), entries.count - Self.rowLimit)
    }

    var canCollapse: Bool { entries.count > Self.rowLimit }

    /// Case-insensitive match over the fields a user can recognise a task by:
    /// its title, workspace path / ssh host, agent name, and project tag.
    /// Whitespace-separated terms are ANDed across those fields so
    /// 「claude yguang」 narrows to Claude tasks in that project.
    static func matches(_ entry: AgentMonitor.Entry, query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = [
            entry.tabTitle,
            entry.locationPathLabel,
            entry.agent.title,
            entry.tag?.hashLabel ?? ""
        ].joined(separator: "\n").localizedLowercase
        return terms.allSatisfy { haystack.contains($0.localizedLowercase) }
    }

    func filtered(query: String) -> AgentMenuBarList {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return self }
        return AgentMenuBarList(
            entries: entries.filter { Self.matches($0, query: needle) }
        )
    }
}

enum AgentMenuBarTab: Hashable, CaseIterable {
    case all
    case running
    case unread
    case failed

    /// 原型 11 的胶囊页签文案。
    var title: String {
        switch self {
        case .all: return String(localized: "All", bundle: .ygbxResources)
        case .running: return String(localized: "Running", bundle: .ygbxResources)
        case .unread: return String(localized: "Unread", bundle: .ygbxResources)
        case .failed: return String(localized: "Failed", bundle: .ygbxResources)
        }
    }
}

enum AgentMenuBarLayout {
    static let width: CGFloat = 340
    static let headerHeight: CGFloat = 40
    static let tabBarHeight: CGFloat = 38
    static let searchBarHeight: CGFloat = 38
    static let rowHeight: CGFloat = 48
    static let moreRowHeight: CGFloat = 30
    static let emptyHeight: CGFloat = 104
    static let maxListHeight: CGFloat = 336
    static let actionRowHeight: CGFloat = 38
    /// Three rows: task window, Keep Awake, and the app buttons.
    static let footerHeight: CGFloat = 116
    static let hairline: CGFloat = 1

    static func listHeight(rowCount: Int, hasExtraRow: Bool) -> CGFloat {
        guard rowCount > 0 else { return emptyHeight }
        return min(
            CGFloat(rowCount) * rowHeight + (hasExtraRow ? moreRowHeight : 0),
            maxListHeight
        )
    }

    static func panelHeight(rowCount: Int, hasExtraRow: Bool, showsMarkAll: Bool) -> CGFloat {
        headerHeight
            + tabBarHeight
            + searchBarHeight
            + listHeight(rowCount: rowCount, hasExtraRow: hasExtraRow)
            + (showsMarkAll ? actionRowHeight : 0)
            + hairline
            + footerHeight
    }
}

/// Theme-coloured focus replacement for the system's blue AppKit focus ring.
/// The popover's warm eye-care palettes clashed with Aqua's default blue;
/// `focusEffectDisabled` suppresses the native ring while `isFocused` keeps a
/// keyboard-visible outline in the theme's own accent.
@MainActor
private struct MenuBarButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Theme.taskSelection.opacity(0.85), lineWidth: 1.5)
                }
            }
    }
}

private extension View {
    /// Buttons in the menu-bar popover all share one theme-aware focus ring.
    func menuBarButton(cornerRadius: CGFloat = 8) -> some View {
        buttonStyle(MenuBarButtonStyle(cornerRadius: cornerRadius))
    }
}

// MARK: - Panel

/// The popover content: two side-by-side tabs (「Unread」 / 「All」), a capped
/// row list with a 「More (N)」 expander, the one-click 「Mark all read」 action
/// while anything is waiting, and the app controls that used to live in the
/// native menu (Keep Awake, Open, Settings, Quit).
@MainActor
struct AgentMenuBarPanel: View {
    var monitor: AgentMonitor
    var settings: YgbxSettingsModel
    let onActivate: (UUID) -> Void
    let onOpenYgbx: () -> Void
    let onOpenSettings: () -> Void
    let onQuit: () -> Void
    let onPreferredHeightChange: (CGFloat) -> Void

    @State private var tab: AgentMenuBarTab = .unread
    @State private var expandedTabs: Set<AgentMenuBarTab> = []
    @State private var query = ""
    @State private var taskWindow: MenuBarTaskWindow
    @FocusState private var isSearchFocused: Bool

    init(
        monitor: AgentMonitor,
        settings: YgbxSettingsModel,
        onActivate: @escaping (UUID) -> Void,
        onOpenYgbx: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onPreferredHeightChange: @escaping (CGFloat) -> Void
    ) {
        self.monitor = monitor
        self.settings = settings
        self.onActivate = onActivate
        self.onOpenYgbx = onOpenYgbx
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.onPreferredHeightChange = onPreferredHeightChange
        _taskWindow = State(initialValue: settings.menuBarTaskWindow)
    }

    private func selectTaskWindow(_ window: MenuBarTaskWindow) {
        guard taskWindow != window else { return }
        taskWindow = window
        settings.menuBarTaskWindow = window
        settings.scheduleSave()
    }

    /// Both tabs only show tasks active within the chosen window (7 days by
    /// default), so stale tasks don't crowd out recent work.
    private var unreadEntries: [AgentMonitor.Entry] {
        AgentMenuBarList.withinWindow(monitor.unreadEntries, window: taskWindow)
    }
    private var allEntries: [AgentMonitor.Entry] {
        AgentMenuBarList.withinWindow(monitor.entries, window: taskWindow)
    }
    private var runningEntries: [AgentMonitor.Entry] {
        allEntries.filter { $0.state == .running }
    }
    private var failedEntries: [AgentMonitor.Entry] {
        allEntries.filter { $0.state == .failed }
    }
    private var tabEntries: [AgentMonitor.Entry] {
        switch tab {
        case .all: return allEntries
        case .running: return runningEntries
        case .unread: return unreadEntries
        case .failed: return failedEntries
        }
    }
    /// Tasks excluded by the time window, used to offer a one-click switch to
    /// 「All time」 in the empty state. The header, badge and 「Mark all read」
    /// stay whole-app counts.
    private var hiddenCount: Int {
        let total: Int
        switch tab {
        case .all: total = monitor.entries.count
        case .running: total = monitor.entries.filter { $0.state == .running }.count
        case .unread: total = monitor.unreadEntries.count
        case .failed: total = monitor.entries.filter { $0.state == .failed }.count
        }
        return max(0, total - tabEntries.count)
    }
    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var activeEntries: [AgentMonitor.Entry] {
        isSearching
            ? tabEntries.filter { AgentMenuBarList.matches($0, query: query) }
            : tabEntries
    }
    private var isExpanded: Bool { expandedTabs.contains(tab) }
    /// Search shows every hit immediately (still scroll-capped) — no extra
    /// 「More」 tap between typing and finding the task.
    private var effectiveExpanded: Bool { isSearching || isExpanded }
    private var activeList: AgentMenuBarList { AgentMenuBarList(entries: activeEntries) }
    /// Hidden while searching: 「Mark all read」 always clears every unread
    /// task, not just the visible hits, so showing it under a filter invites
    /// clearing tasks the user never saw.
    private var showsMarkAll: Bool { !isSearching && tab == .unread && monitor.unreadResultCount > 0 }
    /// Search always shows every hit, so the 「Show less」 row is suppressed
    /// while filtering; `showsExtraRow` must mirror the row actually rendered
    /// or the list frame keeps a blank 30pt band under the hits.
    private var showsCollapseRow: Bool {
        !isSearching && isExpanded && activeList.canCollapse
    }
    private var showsExtraRow: Bool {
        let visible = activeList.visible(expanded: effectiveExpanded)
        return visible.remaining > 0 || showsCollapseRow
    }

    private var preferredHeight: CGFloat {
        let visible = activeList.visible(expanded: effectiveExpanded)
        return AgentMenuBarLayout.panelHeight(
            rowCount: visible.rows.count,
            hasExtraRow: showsExtraRow,
            showsMarkAll: showsMarkAll
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            tabBar
            searchBar
            listArea
            if showsMarkAll {
                markAllRow
            }
            Rectangle().fill(Theme.chromeSeparator).frame(height: AgentMenuBarLayout.hairline)
            footer
        }
        .frame(width: AgentMenuBarLayout.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassWindowBackground(fallback: Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .ignoresSafeArea(.all)
        .onAppear { onPreferredHeightChange(preferredHeight) }
        .onChange(of: preferredHeight) { _, newHeight in
            onPreferredHeightChange(newHeight)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(Theme.chromeSelection)
                Text("Y")
                    .font(Theme.mono(11, weight: .bold))
                    .foregroundStyle(Theme.taskSelection)
            }
            .frame(width: 20, height: 20)
            Text(YgbxApp.name)
                .font(Theme.display(11.5, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)
            Spacer(minLength: 8)
            Circle()
                .fill(Theme.taskSelection)
                .frame(width: 6, height: 6)
            Text(String.localizedStringWithFormat(
                String(localized: "%d running · %d unread", bundle: .ygbxResources),
                monitor.entries.count,
                monitor.unreadResultCount
            ))
            .font(Theme.display(10.5))
            .foregroundStyle(Theme.chromeMuted)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: AgentMenuBarLayout.headerHeight)
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(AgentMenuBarTab.allCases, id: \.self) { target in
                tabButton(target, count: count(for: target))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .frame(height: AgentMenuBarLayout.tabBarHeight)
    }

    private func count(for target: AgentMenuBarTab) -> Int {
        switch target {
        case .all: return allEntries.count
        case .running: return runningEntries.count
        case .unread: return unreadEntries.count
        case .failed: return failedEntries.count
        }
    }

    private func tabButton(_ target: AgentMenuBarTab, count: Int) -> some View {
        let selected = tab == target
        let accent = target == .unread ? Theme.taskUnread : Theme.taskSelection
        return Button {
            tab = target
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: target.title)
                    .font(Theme.display(11.5, weight: selected ? .semibold : .regular))
                Text("\(count)")
                    .font(Theme.mono(10, weight: selected ? .semibold : .regular))
                    .monospacedDigit()
            }
            .foregroundStyle(selected ? accent : Theme.chromeMuted)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                Capsule()
                    .fill(selected ? accent.opacity(0.14) : Color.clear)
            )
            .overlay(
                Capsule()
                    .strokeBorder(selected ? accent.opacity(0.42) : Color.clear, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .menuBarButton(cornerRadius: 13)
        .focusEffectDisabled(true)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.chromeMuted)
            ZStack(alignment: .leading) {
                // Hand-drawn placeholder: SwiftUI's TextField prompt ignores
                // foreground modifiers and renders too bright on warm chrome.
                if query.isEmpty {
                    Text(String(localized: "Search tasks…", bundle: .ygbxResources))
                        .font(Theme.display(11))
                        .foregroundStyle(Theme.chromeMuted.opacity(0.7))
                        .allowsHitTesting(false)
                }
                TextField("", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.display(11.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .focused($isSearchFocused)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isSearching {
                Text("\(activeEntries.count)")
                    .font(Theme.mono(10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.chromeMuted)
            }
            if !query.isEmpty {
                Button {
                    query = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.chromeMuted)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .menuBarButton(cornerRadius: Theme.Radius.sm)
                .focusEffectDisabled(true)
                .help(String(localized: "Clear search", bundle: .ygbxResources))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(Theme.chromeHover)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(
                    isSearchFocused ? Theme.taskSelection.opacity(0.6) : Theme.chromeHairline,
                    lineWidth: 1
                )
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(height: AgentMenuBarLayout.searchBarHeight)
        .onAppear {
            // Defer one turn so the transient NSPopover is on screen before
            // asking AppKit to make the field first responder.
            DispatchQueue.main.async { isSearchFocused = true }
        }
        .onExitCommand {
            if !query.isEmpty {
                query = ""
            } else {
                isSearchFocused = false
            }
        }
        .onSubmit { activateFirstMatch() }
    }

    /// Enter in the search field jumps straight to the top hit — the popover
    /// closes on activation just like a row click.
    private func activateFirstMatch() {
        guard isSearching,
              let first = activeList.visible(expanded: effectiveExpanded).rows.first else { return }
        onActivate(first.id)
    }

    /// A hit in the other tab (e.g. an already-read task while on 「Unread」)
    /// is one click away without losing the typed query.
    private var otherTabMatchCount: Int {
        otherTabMatches.count
    }

    /// (tab, count) of the first other tab whose rows match the query.
    private var otherTabMatches: [(tab: AgentMenuBarTab, count: Int)] {
        AgentMenuBarTab.allCases
            .filter { $0 != tab }
            .compactMap { candidate in
                let base: [AgentMonitor.Entry]
                switch candidate {
                case .all: base = allEntries
                case .running: base = runningEntries
                case .unread: base = unreadEntries
                case .failed: base = failedEntries
                }
                let n = base.filter { AgentMenuBarList.matches($0, query: query) }.count
                return n > 0 ? (candidate, n) : nil
            }
    }

    // MARK: List

    @ViewBuilder
    private var listArea: some View {
        let visible = activeList.visible(expanded: effectiveExpanded)
        if visible.rows.isEmpty {
            emptyState
                .frame(height: AgentMenuBarLayout.emptyHeight)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible.rows) { entry in
                        AgentMenuBarRow(entry: entry) { onActivate(entry.id) }
                    }
                    if visible.remaining > 0 {
                        moreRow(visible.remaining)
                    } else if showsCollapseRow {
                        lessRow
                    }
                }
            }
            .frame(height: AgentMenuBarLayout.listHeight(
                rowCount: visible.rows.count,
                hasExtraRow: showsExtraRow
            ))
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let showAllHint = tab == .unread && allEntries.count > 0
        let title = isSearching
            ? String(localized: "No matching tasks", bundle: .ygbxResources)
            : (hiddenCount > 0
                ? String(localized: "No tasks in this window", bundle: .ygbxResources)
                : String(
                    localized: String.LocalizationValue(emptyTitleKey),
                    bundle: .ygbxResources
                ))
        let symbol = isSearching
            ? "magnifyingglass"
            : (tab == .unread ? "checkmark" : (tab == .failed ? "exclamationmark.triangle" : "sparkles"))
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(Theme.chromeSelection)
                    .frame(width: 24, height: 24)
                Image(systemName: symbol)
                    .font(.system(size: symbol == "sparkles" ? 12 : 11, weight: .semibold))
                    .foregroundStyle(Theme.taskSelection)
            }
            Text(title)
                .font(Theme.display(12.5, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)
            if isSearching {
                if let firstMatch = otherTabMatches.first {
                    let hint = String.localizedStringWithFormat(
                        String(localized: "%d matches in %@", bundle: .ygbxResources),
                        firstMatch.count,
                        firstMatch.tab.title
                    )
                    Button {
                        tab = firstMatch.tab
                    } label: {
                        Text(hint)
                            .font(Theme.display(11))
                            .foregroundStyle(Theme.taskSelection)
                    }
                    .menuBarButton()
                    .focusEffectDisabled(true)
                } else {
                    Text(String(localized: "Try a different keyword", bundle: .ygbxResources))
                        .font(Theme.display(11))
                        .foregroundStyle(Theme.chromeMuted)
                }
            } else if hiddenCount > 0, taskWindow != .allTime {
                Button { selectTaskWindow(.allTime) } label: {
                    Text(String.localizedStringWithFormat(
                        String(localized: "%d older tasks · View all time", bundle: .ygbxResources),
                        hiddenCount
                    ))
                    .font(Theme.display(11))
                    .foregroundStyle(Theme.taskSelection)
                }
                .menuBarButton()
                .focusEffectDisabled(true)
            } else if showAllHint {
                Button { tab = .all } label: {
                    Text(String.localizedStringWithFormat(
                        String(localized: "%d agents running · View all", bundle: .ygbxResources),
                        allEntries.count
                    ))
                    .font(Theme.display(11))
                    .foregroundStyle(Theme.taskSelection)
                }
                .menuBarButton()
                .focusEffectDisabled(true)
            } else if tab == .unread {
                Text(String(localized: "No unread results", bundle: .ygbxResources))
                    .font(Theme.display(11))
                    .foregroundStyle(Theme.chromeMuted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(Theme.chromeHover)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
        .padding(.horizontal, 12)
    }

    private var emptyTitleKey: String {
        switch tab {
        case .unread: return "All caught up"
        case .failed: return "No failed tasks"
        case .running, .all: return "No agents running"
        }
    }

    private func moreRow(_ remaining: Int) -> some View {
        Button {
            setExpanded(true)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                Text(String.localizedStringWithFormat(
                    String(localized: "More (%d)", bundle: .ygbxResources),
                    remaining
                ))
                Spacer(minLength: 0)
            }
            .font(Theme.display(11))
            .foregroundStyle(Theme.chromeMuted)
            .padding(.horizontal, 14)
            .frame(height: AgentMenuBarLayout.moreRowHeight)
            .contentShape(Rectangle())
        }
        .menuBarButton()
        .focusEffectDisabled(true)
    }

    private var lessRow: some View {
        Button {
            setExpanded(false)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                Text(String(localized: "Show less", bundle: .ygbxResources))
                Spacer(minLength: 0)
            }
            .font(Theme.display(11))
            .foregroundStyle(Theme.chromeMuted)
            .padding(.horizontal, 14)
            .frame(height: AgentMenuBarLayout.moreRowHeight)
            .contentShape(Rectangle())
        }
        .menuBarButton()
        .focusEffectDisabled(true)
    }

    private func setExpanded(_ expanded: Bool) {
        if expanded {
            expandedTabs.insert(tab)
        } else {
            expandedTabs.remove(tab)
        }
    }

    private var markAllRow: some View {
        Button {
            monitor.markAllResultsSeen()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                Text(String(localized: "Mark all read", bundle: .ygbxResources))
                    .font(Theme.display(11, weight: .medium))
            }
            .foregroundStyle(Theme.chromeForeground)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(Theme.chromeHover)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(Theme.chromeHairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .menuBarButton()
        .focusEffectDisabled(true)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .frame(height: AgentMenuBarLayout.actionRowHeight)
    }

    // MARK: Footer

    private var awakeControl: some View {
        HStack(spacing: 2) {
            ForEach(AwakeMode.allCases, id: \.self) { mode in
                awakeButton(mode)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(Theme.chromeHover)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
    }

    private func awakeButton(_ mode: AwakeMode) -> some View {
        let selected = settings.awakeMode == mode
        return Button {
            settings.applyAwakeMode(mode)
        } label: {
            Text(AgentMenuBarController.awakeModeTitle(mode))
                .font(Theme.display(10.5, weight: .medium))
                .foregroundStyle(selected ? Theme.taskSelection : Theme.chromeMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .menuBarButton(cornerRadius: Theme.Radius.md)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(selected ? Theme.chromeSelection : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(
                    selected ? Theme.taskSelection.opacity(0.55) : Color.clear,
                    lineWidth: 1
                )
        )
        .focusEffectDisabled(true)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var taskWindowControl: some View {
        Picker("", selection: Binding(
            get: { taskWindow },
            set: { selectTaskWindow($0) }
        )) {
            ForEach(MenuBarTaskWindow.allCases) { window in
                Text(window.title).tag(window)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(minWidth: 110, alignment: .trailing)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(String(localized: "Task window", bundle: .ygbxResources))
                    .font(Theme.display(11))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer(minLength: 8)
                taskWindowControl
            }
            HStack(spacing: 8) {
                Text(String(localized: "Keep Awake", bundle: .ygbxResources))
                    .font(Theme.display(11))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer(minLength: 8)
                awakeControl
            }
            HStack(spacing: 6) {
                footerButton("Open app", action: onOpenYgbx, primary: true)
                footerButton("Settings", action: onOpenSettings)
                Spacer(minLength: 6)
                footerButton("Quit", action: onQuit, muted: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(height: AgentMenuBarLayout.footerHeight)
    }

    private func footerButton(
        _ titleKey: String,
        action: @escaping () -> Void,
        primary: Bool = false,
        muted: Bool = false
    ) -> some View {
        Button(action: action) {
            Text(String(localized: String.LocalizationValue(titleKey), bundle: .ygbxResources))
                .font(Theme.display(11, weight: .medium))
                .foregroundStyle(
                    primary ? Theme.taskSelection
                        : (muted ? Theme.chromeMuted : Theme.chromeForeground)
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .menuBarButton(cornerRadius: Theme.Radius.md)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(primary ? Theme.chromeSelection : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(
                    primary ? Theme.taskSelection.opacity(0.55) : Theme.chromeHairline,
                    lineWidth: 1
                )
        )
        .focusEffectDisabled(true)
    }
}

private struct AgentMenuBarRow: View {
    let entry: AgentMonitor.Entry
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 9) {
                AgentIconView(
                    asset: entry.agent.iconAsset,
                    fallbackSymbol: entry.agent.symbol,
                    size: 15
                )
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .fill(isHovered ? Theme.chromeActive : Theme.chromeHover)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.tabTitle)
                        .font(Theme.display(12, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .lineLimit(1)
                    Text(entry.locationPathLabel)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 6)
                Text(SidebarListRules.shortTime(entry.lastActivityAt))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted.opacity(0.8))
                    .lineLimit(1)
                if entry.unreadCount > 0 {
                    Text("\(entry.unreadCount)")
                        .font(Theme.mono(10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.taskUnreadBadgeInk)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.taskUnread))
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 9)
            .frame(height: AgentMenuBarLayout.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(isHovered ? Theme.chromeHover : Color.clear)
            )
            .overlay(alignment: .leading) {
                if entry.unreadCount > 0 {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Theme.taskUnreadInk)
                        .frame(width: 2.5, height: 26)
                        .padding(.leading, 2)
                }
            }
            .contentShape(Rectangle())
        }
        .menuBarButton()
        .focusEffectDisabled(true)
        .onHover { isHovered = $0 }
        .help(entry.hoverText(tag: entry.tag))
    }
}
