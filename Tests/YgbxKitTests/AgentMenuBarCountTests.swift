import AppKit
import XCTest
@testable import YgbxKit

/// Menu-bar counter / agents panel liveness: the number must come down when an
/// agent stops being live. These pin the paths that used to leave a session
/// counted forever (count only ever grew).
@MainActor
final class AgentMenuBarCountTests: XCTestCase {
    private let projectA = URL(fileURLWithPath: "/tmp/projectA")

    private func makeStore(initial: PersistedState? = nil) -> WorkspaceStore {
        WorkspaceStore(
            persistence: InMemoryPersistence(initial: initial),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true }
        )
    }

    private func engine(_ session: Session) -> TestEngine {
        guard let e = session.engine as? TestEngine else { preconditionFailure("expected TestEngine") }
        return e
    }

    private func firstPane(_ ws: Workspace) -> Pane {
        guard let pane = ws.root.firstPane else { preconditionFailure("expected pane") }
        return pane
    }

    /// A plain shell task that only remembers an agent identity (persisted
    /// `displayAgentId`) is not a live agent after relaunch: it must keep its
    /// icon but stay out of the menu-bar count and agents list.
    func testRestoredDisplayIdentityDoesNotCountAsLiveAgent() {
        let tab = PersistedTab(
            id: UUID(),
            agentId: "terminal",
            currentDirectoryPath: "/tmp/projectA",
            displayAgentId: AgentTemplate.claudeCodeID
        )
        let pane = PersistedPane(id: UUID(), tabs: [tab], activeTabId: tab.id)
        let ws = PersistedWorkspace(
            id: UUID(),
            workingDirectoryPath: "/tmp/projectA",
            root: PersistedPaneNode(id: pane.id, kind: .pane(pane))
        )
        let state = PersistedState(workspaces: [ws], activeWorkspaceId: ws.id, sidebarMode: .full)
        let store = makeStore(initial: state)
        let session = firstPane(store.workspaces[0]).tabs[0]
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        XCTAssertEqual(session.displayAgent.id, AgentTemplate.claudeCodeID, "icon/name still remembered")
        XCTAssertEqual(monitor.activeAgentCount, 0, "a remembered identity is not a running agent")
        XCTAssertTrue(monitor.entries.isEmpty)
    }

    /// A shell tab promoted to an agent by a hook must fall back to the shell
    /// once the foreground command finishes without an `ended` event (crashed
    /// / killed agent, shadowing alias).
    func testHookPromotionFallsBackToShellWhenCommandFinishes() {
        let store = makeStore()
        let ws = store.workspaces[0]
        let session = firstPane(ws).tabs[0]
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        store.applyHookEvent(agent: .claudeCode, event: .running, sessionId: session.id)
        XCTAssertEqual(monitor.activeAgentCount, 1)

        engine(session).emitCommandFinished(exit: 0, duration: 1)

        XCTAssertEqual(session.agent.id, AgentTemplate.terminal.id)
        XCTAssertEqual(session.displayAgent.id, AgentTemplate.terminal.id)
        XCTAssertEqual(monitor.activeAgentCount, 0)
        XCTAssertEqual(session.lastAgentId, AgentTemplate.claudeCode.id)
    }

    /// A liveness marker (transient agent) may still be around when the
    /// agent's own `ended` hook lands; ending must clear it or `displayAgent`
    /// keeps the tab in the menu-bar count forever.
    func testHookEndedClearsTransientAgentEvenWhenAgentWasPromoted() {
        let store = makeStore()
        let ws = store.workspaces[0]
        let session = firstPane(ws).tabs[0]
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        engine(session).emitTitle(AgentStatusMarker.title(slug: "claude", event: .running))
        store.applyHookEvent(agent: .claudeCode, event: .running, sessionId: session.id)
        XCTAssertEqual(monitor.activeAgentCount, 1)

        store.applyHookEvent(agent: .claudeCode, event: .ended, sessionId: session.id)

        XCTAssertNil(session.transientAgent)
        XCTAssertEqual(session.agent.id, AgentTemplate.terminal.id)
        XCTAssertEqual(session.displayAgent.id, AgentTemplate.terminal.id)
        XCTAssertEqual(monitor.activeAgentCount, 0)
    }

    /// A custom, hook-less agent (dsh-tui) typed in a shell tab is promoted
    /// by the foreground sniffer. Exiting it must drop the promotion instead
    /// of pinning the tab to the agent forever.
    func testSniffPromotedAgentRevertsWhenCommandFinishes() {
        let store = makeStore()
        let ws = store.workspaces[0]
        let session = firstPane(ws).tabs[0]
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }
        let custom = AgentTemplate(
            id: "dsh-tui",
            title: "DSH TUI",
            symbol: "wand.and.stars",
            iconAsset: nil,
            tintHex: nil,
            initialCommand: "dsh-tui --continue"
        )

        session.adoptSniffedAgent(custom, pid: 4242)
        XCTAssertEqual(monitor.activeAgentCount, 1)
        engine(session).emitProgramStatus(.working)
        XCTAssertEqual(session.displayActivityState, .running)

        engine(session).emitCommandFinished(exit: 0, duration: 2)

        XCTAssertEqual(session.agent.id, AgentTemplate.terminal.id)
        XCTAssertEqual(session.displayAgent.id, AgentTemplate.terminal.id)
        XCTAssertFalse(session.isAgentLive)
        XCTAssertEqual(monitor.activeAgentCount, 0)
        XCTAssertEqual(session.lastAgentId, "dsh-tui")
        // The dead TUI's live declaration must not keep the shell row running.
        XCTAssertNil(session.programStatusPhase)
        XCTAssertEqual(session.displayActivityState, .idle)
    }

    /// A runtime promotion from a preset terminal must put the preset back on
    /// revert — collapsing it to `.terminal` would drop the preset's id and
    /// extra cwd from persistence after one agent run.
    func testPromotedPresetTerminalRestoresItsTemplateOnRevert() {
        let store = makeStore()
        let ws = store.workspaces[0]
        let preset = AgentTemplate.fromTerminalPreset(
            TerminalPreset(id: "preset-1", title: "Dev", path: "/tmp/projectA")
        )
        let session = store.addTab(in: ws, template: preset)
        XCTAssertEqual(session.agent.id, preset.id)

        store.applyHookEvent(agent: .claudeCode, event: .running, sessionId: session.id)
        XCTAssertEqual(session.agent.id, AgentTemplate.claudeCode.id)
        XCTAssertTrue(session.isAgentLive)

        engine(session).emitCommandFinished(exit: 0, duration: 1)

        XCTAssertEqual(session.agent.id, preset.id)
        XCTAssertEqual(session.displayAgent.id, preset.id)
        XCTAssertFalse(session.isAgentLive)
        XCTAssertEqual(session.lastAgentId, AgentTemplate.claudeCode.id)
    }

    /// A hook-backed agent (claude) sniffed in a plain shell also reverts when
    /// the shell regains the foreground — the probe must not gate this check
    /// on `probeApplies` (which is false for hook-backed agents).
    func testSniffPromotedHookBackedAgentRevertsWhenShellRegainsForeground() {
        let store = makeStore()
        let ws = store.workspaces[0]
        let session = firstPane(ws).tabs[0]
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        session.adoptSniffedAgent(.claudeCode, pid: 4242)
        XCTAssertEqual(monitor.activeAgentCount, 1)

        session.shellControlPID = 100
        engine(session).foregroundPid = 100
        _ = session.probeForegroundActivity(now: Date())

        XCTAssertEqual(session.agent.id, AgentTemplate.terminal.id)
        XCTAssertEqual(monitor.activeAgentCount, 0)
    }

    /// Bash emits no OSC 133; the probe notices the sniffed agent left the
    /// foreground because the shell pid owns it again.
    func testSniffPromotedAgentRevertsWhenShellRegainsForeground() {
        let store = makeStore()
        let ws = store.workspaces[0]
        let session = firstPane(ws).tabs[0]
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }
        let custom = AgentTemplate(
            id: "dsh-tui",
            title: "DSH TUI",
            symbol: "wand.and.stars",
            iconAsset: nil,
            tintHex: nil,
            initialCommand: "dsh-tui --continue"
        )

        session.adoptSniffedAgent(custom, pid: 4242)
        XCTAssertEqual(monitor.activeAgentCount, 1)

        session.shellControlPID = 100
        engine(session).foregroundPid = 100
        _ = session.probeForegroundActivity(now: Date())

        XCTAssertEqual(session.agent.id, AgentTemplate.terminal.id)
        XCTAssertEqual(monitor.activeAgentCount, 0)
    }

    /// The menu-bar badge is the total unread-result count; the popover's
    /// one-click clear marks every task seen so the badge drops to zero.
    func testMenuBarControllerShowsUnreadResultsAndClearsThemInOneClick() async throws {
        let store = makeStore()
        let ws = store.workspaces[0]
        let pane = firstPane(ws)
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }
        let controller = AgentMenuBarController(
            monitor: monitor,
            settings: YgbxSettingsModel(),
            onOpenYgbx: {},
            onOpenSettings: {}
        )
        controller.start()
        defer { controller.stop() }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.renderedCountForTesting, 0)

        pane.tabs[0].unseenResultCount = 2
        let second = store.addTab(in: ws, template: .terminal)
        second.unseenResultCount = 1
        let inbox = NotificationInbox.shared
        inbox.clearAll()
        inbox.add(
            kind: .completed,
            sessionId: pane.tabs[0].id,
            agent: .claudeCode,
            tab: pane.tabs[0].title,
            workspace: ws.diskPath.lastPathComponent
        )
        defer { inbox.clearAll() }
        XCTAssertTrue(inbox.hasUnread)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(controller.renderedCountForTesting, 3)

        monitor.markAllResultsSeen()

        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(pane.tabs[0].unseenResultCount, 0)
        XCTAssertEqual(second.unseenResultCount, 0)
        XCTAssertEqual(monitor.unreadResultCount, 0)
        XCTAssertTrue(monitor.unreadEntries.isEmpty)
        XCTAssertEqual(controller.renderedCountForTesting, 0)
        XCTAssertFalse(inbox.hasUnread, "one-click clear retires the bell's unread events too")
    }

    /// The 「Unread」 and 「All」 tabs draw from different sets — unread results
    /// vs live agents — and both cap at five rows until expanded.
    func testUnreadAndAllTabsSplitSetsAndCapAtFiveUntilExpanded() {
        let store = makeStore()
        let ws = store.workspaces[0]
        let pane = firstPane(ws)
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        pane.tabs[0].unseenResultCount = 1
        var unreadIds: [UUID] = [pane.tabs[0].id]
        for i in 0..<6 {
            let session = store.addTab(in: ws, template: .claudeCode)
            session.unseenResultCount = i + 2
            unreadIds.append(session.id)
        }
        var readIds: [UUID] = []
        for _ in 0..<7 {
            readIds.append(store.addTab(in: ws, template: .codex).id)
        }

        // Unread tab: every task with a waiting result (including the plain
        // shell), capped at five rows with the rest behind 「More」.
        let unreadList = AgentMenuBarList(entries: monitor.unreadEntries)
        XCTAssertEqual(Set(unreadList.entries.map(\.id)), Set(unreadIds))
        let collapsedUnread = unreadList.visible(expanded: false)
        XCTAssertEqual(collapsedUnread.rows.count, AgentMenuBarList.rowLimit)
        XCTAssertEqual(collapsedUnread.remaining, 2)
        let expandedUnread = unreadList.visible(expanded: true)
        XCTAssertEqual(expandedUnread.rows.count, 7)
        XCTAssertEqual(expandedUnread.remaining, 0)
        XCTAssertTrue(unreadList.canCollapse)

        // All tab: every live agent, unread or not, same five-row cap.
        let allList = AgentMenuBarList(entries: monitor.entries)
        XCTAssertEqual(allList.entries.count, 13)
        XCTAssertEqual(Set(allList.entries.filter { $0.unreadCount > 0 }.map(\.id)),
                       Set(unreadIds.dropFirst()))
        XCTAssertEqual(Set(allList.entries.filter { $0.unreadCount == 0 }.map(\.id)),
                       Set(readIds))
        let collapsedAll = allList.visible(expanded: false)
        XCTAssertEqual(collapsedAll.rows.count, AgentMenuBarList.rowLimit)
        XCTAssertEqual(collapsedAll.remaining, 8)
        XCTAssertEqual(allList.visible(expanded: true).rows.count, 13)

        // Five or fewer needs no expander at all.
        let small = AgentMenuBarList(entries: Array(allList.entries.prefix(5)))
        XCTAssertFalse(small.canCollapse)
        XCTAssertEqual(small.visible(expanded: false).remaining, 0)
    }

    /// A plain shell task can finish with an unread result too; it must show
    /// up under Unread (so icon count and listed rows agree) while 「All」
    /// (live agent tabs) stays empty.
    func testUnreadEntriesIncludeNonAgentTaskWithUnreadResults() {
        let store = makeStore()
        let session = firstPane(store.workspaces[0]).tabs[0]
        session.unseenResultCount = 3
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }
        XCTAssertEqual(monitor.unreadResultCount, 3)
        XCTAssertEqual(monitor.unreadEntries.map(\.id), [session.id])
        XCTAssertEqual(monitor.unreadEntries.first?.unreadCount, 3)
        XCTAssertTrue(monitor.entries.isEmpty)
    }

    func testUnreadTooltipCounts() {
        XCTAssertEqual(
            AgentMenuBarController.unreadTooltip(0),
            YgbxTestCopy.localized("No unread results")
        )
        XCTAssertEqual(
            AgentMenuBarController.unreadTooltip(1),
            YgbxTestCopy.localized("1 result to review")
        )
        XCTAssertEqual(
            AgentMenuBarController.unreadTooltip(3),
            YgbxTestCopy.localized("%d results to review", 3)
        )
    }

    /// The menu-bar controller mirrors the live count, so a restored
    /// display-only identity must render as zero, not one.
    func testMenuBarControllerRendersZeroForRestoredDisplayIdentity() async throws {
        let tab = PersistedTab(
            id: UUID(),
            agentId: "terminal",
            currentDirectoryPath: "/tmp/projectA",
            displayAgentId: AgentTemplate.claudeCodeID
        )
        let pane = PersistedPane(id: UUID(), tabs: [tab], activeTabId: tab.id)
        let ws = PersistedWorkspace(
            id: UUID(),
            workingDirectoryPath: "/tmp/projectA",
            root: PersistedPaneNode(id: pane.id, kind: .pane(pane))
        )
        let state = PersistedState(workspaces: [ws], activeWorkspaceId: ws.id, sidebarMode: .full)
        let store = makeStore(initial: state)
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }
        let controller = AgentMenuBarController(
            monitor: monitor,
            settings: YgbxSettingsModel(),
            onOpenYgbx: {},
            onOpenSettings: {}
        )
        controller.start()
        defer { controller.stop() }
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(controller.renderedCountForTesting, 0)
    }

    /// Clicking the status item activates the app without fronting a window.
    /// Activation must retire the notification bell but keep `unseenResultCount`
    /// (and therefore the popover's Unread tab); only fronting a window or
    /// switching tasks counts as reading the results.
    func testMenuBarActivationDoesNotClearUnreadResults() async throws {
        let store = makeStore()
        let ws = try XCTUnwrap(store.workspaces.first)
        let session = try XCTUnwrap(ws.activeSession)
        session.unseenResultCount = 2

        let inbox = NotificationInbox.shared
        inbox.clearAll()
        inbox.add(
            kind: .completed,
            sessionId: session.id,
            agent: .claudeCode,
            tab: session.title,
            workspace: ws.diskPath.lastPathComponent
        )
        defer { inbox.clearAll() }

        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        // App activation from the menu-bar icon: bell clears, unread stays.
        applyForegroundReadPolicy(to: store, session: session, clearsUnreadResults: false)
        XCTAssertFalse(inbox.hasUnread, "activation still retires the bell")
        XCTAssertEqual(session.unseenResultCount, 2)
        XCTAssertEqual(monitor.unreadResultCount, 2)
        XCTAssertEqual(monitor.unreadEntries.map(\.id), [session.id])

        // The 2s dwell coordinator must pause on blur and NOT re-arm on activation.
        let coordinator = SidebarCircuitReadCoordinator(observeLifecycle: true)
        coordinator.isAppFrontmostOverride = { true }
        coordinator.selectTask(session, in: ws, store: store)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(coordinator.hasPendingTimerForTesting)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(coordinator.hasPendingTimerForTesting, "activation must not arm the 2s read timer")
        XCTAssertEqual(session.unseenResultCount, 2, "no armed timer can fire to mark the task read")

        // Actually fronting the window still reads the task's results.
        applyForegroundReadPolicy(to: store, session: session, clearsUnreadResults: true)
        XCTAssertEqual(session.unseenResultCount, 0)
        XCTAssertTrue(monitor.unreadEntries.isEmpty)
    }

    /// `NSPopover.contentSize` is computed from `panelHeight`; every section
    /// must be counted or the footer gets clipped / a gap appears below it.
    func testMenuBarPanelHeightAccountsForHeaderAndFooter() {
        let base = AgentMenuBarLayout.panelHeight(
            rowCount: 0, hasExtraRow: false, showsMarkAll: false
        )
        XCTAssertEqual(
            base,
            AgentMenuBarLayout.headerHeight
                + AgentMenuBarLayout.tabBarHeight
                + AgentMenuBarLayout.searchBarHeight
                + AgentMenuBarLayout.emptyHeight
                + AgentMenuBarLayout.hairline
                + AgentMenuBarLayout.footerHeight
        )
        let withMarkAll = AgentMenuBarLayout.panelHeight(
            rowCount: 0, hasExtraRow: false, showsMarkAll: true
        )
        XCTAssertEqual(withMarkAll - base, AgentMenuBarLayout.actionRowHeight)
        let twoRows = AgentMenuBarLayout.panelHeight(
            rowCount: 2, hasExtraRow: false, showsMarkAll: false
        )
        XCTAssertEqual(
            twoRows - base,
            2 * AgentMenuBarLayout.rowHeight - AgentMenuBarLayout.emptyHeight
        )
    }

    /// The row's relative time column reads `Entry.lastActivityAt`; it must
    /// reflect the session's real activity rather than a default `Date()`.
    func testMenuBarEntriesCarrySessionLastActivityAt() {
        let store = makeStore()
        let session = firstPane(store.workspaces[0]).tabs[0]
        store.applyHookEvent(agent: .claudeCode, event: .running, sessionId: session.id)
        let older = Date().addingTimeInterval(-3600)
        session.lastActivityAt = older
        session.unseenResultCount = 2
        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        XCTAssertEqual(monitor.entries.first?.lastActivityAt, older)
        XCTAssertEqual(monitor.unreadEntries.first?.lastActivityAt, older)
    }

    /// The popover's search matches every field a user can recognise a task
    /// by — title, workspace path / ssh host, agent name, project tag —
    /// case-insensitively, with whitespace terms ANDed across those fields.
    func testMenuBarSearchFiltersAcrossVisibleFields() {
        let claude = AgentTemplate(
            id: "claude-code", title: "Claude Code", symbol: "sparkles",
            iconAsset: nil, tintHex: nil, initialCommand: "claude"
        )
        let codex = AgentTemplate(
            id: "codex", title: "Codex", symbol: "terminal",
            iconAsset: nil, tintHex: nil, initialCommand: "codex"
        )
        let tagged = WorkspaceTag(color: .custom(hex: "FF8800"), name: "urgent")
        let local = AgentMonitor.Entry(
            id: UUID(), agent: claude, state: .attention,
            tabTitle: "修复登录 login bug",
            directory: URL(fileURLWithPath: "/tmp/yguangbxiu-cli"),
            remoteHost: nil, tag: tagged, unreadCount: 2
        )
        let remote = AgentMonitor.Entry(
            id: UUID(), agent: codex, state: .running,
            tabTitle: "Refactor parser",
            directory: URL(fileURLWithPath: "/tmp/other"),
            remoteHost: "devbox.example", tag: nil, unreadCount: 0
        )
        let list = AgentMenuBarList(entries: [local, remote])

        XCTAssertEqual(list.filtered(query: "   ").entries.count, 2)
        XCTAssertEqual(list.filtered(query: "LOGIN").entries.map(\.id), [local.id])
        XCTAssertEqual(list.filtered(query: "yguangbxiu").entries.map(\.id), [local.id])
        XCTAssertEqual(list.filtered(query: "claude code").entries.map(\.id), [local.id])
        XCTAssertEqual(list.filtered(query: "#urgent").entries.map(\.id), [local.id])
        XCTAssertEqual(list.filtered(query: "ssh devbox").entries.map(\.id), [remote.id])
        XCTAssertEqual(list.filtered(query: "修复 登录").entries.map(\.id), [local.id])
        XCTAssertTrue(list.filtered(query: "claude devbox").entries.isEmpty, "terms are ANDed")
        XCTAssertTrue(list.filtered(query: "nothing matches").entries.isEmpty)
    }

    /// Both tabs default to the last 7 days; older tasks stay hidden until the
    /// user widens the window, while the status badge stays a whole-app alert.
    func testMenuBarTaskWindowFiltersBothTabsWithSevenDayDefault() {
        let now = Date()
        let store = makeStore()
        let ws = store.workspaces[0]
        let pane = firstPane(ws)
        let recentAgent = pane.tabs[0]
        store.applyHookEvent(agent: .claudeCode, event: .running, sessionId: recentAgent.id)
        recentAgent.unseenResultCount = 1
        recentAgent.lastActivityAt = now.addingTimeInterval(-2 * 86400)

        let recentUnread = store.addTab(in: ws, template: .claudeCode)
        recentUnread.unseenResultCount = 2
        recentUnread.lastActivityAt = now.addingTimeInterval(-6 * 86400)

        let oldUnread = store.addTab(in: ws, template: .terminal)
        oldUnread.unseenResultCount = 3
        oldUnread.lastActivityAt = now.addingTimeInterval(-9 * 86400)

        let oldAgent = store.addTab(in: ws, template: .codex)
        store.applyHookEvent(agent: .codex, event: .running, sessionId: oldAgent.id)
        oldAgent.lastActivityAt = now.addingTimeInterval(-40 * 86400)

        let monitor = AgentMonitor()
        monitor.storesProvider = { [store] }

        XCTAssertEqual(MenuBarTaskWindow.default, .sevenDays)
        XCTAssertEqual(YgbxSettingsModel().menuBarTaskWindow, .sevenDays)
        XCTAssertEqual(monitor.unreadResultCount, 6, "the status badge stays a global alert")

        let recentIds = Set([recentAgent.id, recentUnread.id])
        let unread7d = AgentMenuBarList.withinWindow(
            monitor.unreadEntries, window: .sevenDays, now: now
        )
        let all7d = AgentMenuBarList.withinWindow(
            monitor.entries, window: .sevenDays, now: now
        )
        XCTAssertEqual(Set(unread7d.map(\.id)), recentIds)
        XCTAssertEqual(Set(all7d.map(\.id)), recentIds)

        let unreadAll = AgentMenuBarList.withinWindow(
            monitor.unreadEntries, window: .allTime, now: now
        )
        let allAll = AgentMenuBarList.withinWindow(
            monitor.entries, window: .allTime, now: now
        )
        XCTAssertEqual(Set(unreadAll.map(\.id)), Set([recentAgent.id, recentUnread.id, oldUnread.id]))
        XCTAssertEqual(Set(allAll.map(\.id)), Set([recentAgent.id, recentUnread.id, oldAgent.id]))

        XCTAssertTrue(AgentMenuBarList.withinWindow(
            monitor.unreadEntries, window: .oneDay, now: now
        ).isEmpty)
        XCTAssertEqual(Set(AgentMenuBarList.withinWindow(
            monitor.entries, window: .thirtyDays, now: now
        ).map(\.id)), recentIds)
    }

    /// Unknown / missing stored values fall back to 7 days, and every option
    /// has its own localized label.
    func testMenuBarTaskWindowSettingResolutionAndTitles() {
        XCTAssertEqual(YgbxSettingsModel.resolvedMenuBarTaskWindow(nil), .sevenDays)
        XCTAssertEqual(YgbxSettingsModel.resolvedMenuBarTaskWindow("all"), .allTime)
        XCTAssertEqual(YgbxSettingsModel.resolvedMenuBarTaskWindow("30d"), .thirtyDays)
        XCTAssertEqual(YgbxSettingsModel.resolvedMenuBarTaskWindow("bogus"), .sevenDays)
        XCTAssertEqual(MenuBarTaskWindow.sevenDays.title, YgbxTestCopy.localized("Last 7 days"))
        XCTAssertEqual(MenuBarTaskWindow.allTime.title, YgbxTestCopy.localized("All time"))
        XCTAssertNil(MenuBarTaskWindow.allTime.days)
        XCTAssertEqual(MenuBarTaskWindow.sevenDays.days, 7)
    }
}
