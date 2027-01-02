import AppKit
import SwiftUI

/// Namespace for the View menu's Tab/Workspace/Task/Folder switch items. Tags
/// share a single integer field on `NSMenuItem`, so we partition them: 1...9
/// for tabs, 101...109 for workspaces (⌥⌘N), 201–219 is taken by pane
/// directions, 401...409 for sidebar tasks (⌘N), 501...509 for folders
/// (⌥⌘N) and 601 for the context-dependent ⌘F. Ranges never overlap, which is
/// what keeps every action's tag readable from `menuNeedsUpdate` and
/// `validateMenuItem`.
private enum MenuTag {
    static let tabRange = 1...9
    /// ⌘9 jumps to the last tab, not the ninth — Ghostty, Warp and browsers.
    /// Kept for the tag arithmetic only: the tabs' ⌘-digits were handed to the
    /// sidebar's task rows, so 9 no longer means "last" on the keyboard.
    static let lastTab = 9
    static let workspaceRange = 101...109
    static let taskRange = 401...409
    static let folderRange = 501...509
    static func tab(_ n: Int) -> Int { n }
    static func workspace(_ n: Int) -> Int { 100 + n }
    static func task(_ n: Int) -> Int { 400 + n }
    static func folder(_ n: Int) -> Int { 500 + n }
    /// The tab a ⌘1–9 item targets, nil when the pane has no such tab.
    static func tabIndex(from tag: Int, tabCount: Int) -> Int? {
        let index = tag == lastTab ? tabCount - 1 : tag - 1
        return (0..<tabCount).contains(index) ? index : nil
    }
    static func workspaceIndex(from tag: Int) -> Int { tag - 101 }
    /// Zero-based sidebar ordinals — the same index into the displayed rows.
    static func taskIndex(from tag: Int) -> Int { tag - 401 }
    static func folderIndex(from tag: Int) -> Int { tag - 501 }
    static func direction(_ direction: PaneDirection) -> Int { 201 + direction.rawValue }
    static func direction(from tag: Int) -> PaneDirection? { PaneDirection(rawValue: tag - 201) }
    /// ⌘N — the one File row whose meaning depends on whether a project is
    /// open, so `menuNeedsUpdate` retitles it.
    static let newInContext = 301
    /// ⌘F — terminal find or sidebar find, depending on who owns the keyboard.
    /// `menuNeedsUpdate` retitles it so the row never promises the wrong one.
    static let findInContext = 601
}

/// Menu presentation for the ⌥⌘ / ⌃⌘ + arrow rows — exhaustive, so a new
/// direction can't ship as a blank, shortcut-less item.
private extension PaneDirection {
    /// NSEvent's arrow function-key codepoints.
    var arrowKey: String {
        switch self {
        case .up: return "\u{F700}"
        case .down: return "\u{F701}"
        case .left: return "\u{F702}"
        case .right: return "\u{F703}"
        }
    }

    var focusPaneTitle: String {
        switch self {
        case .up: return "Pane Above"
        case .down: return "Pane Below"
        case .left: return "Pane on Left"
        case .right: return "Pane on Right"
        }
    }

    var moveDividerTitle: String {
        switch self {
        case .up: return "Up"
        case .down: return "Down"
        case .left: return "Left"
        case .right: return "Right"
        }
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    /// AppKit's supported system-appearance signal. Windows carry an explicit
    /// Aqua/Dark Aqua appearance for stable Liquid Glass rendering, so observe
    /// the application (which remains system-owned) rather than any window.
    private var systemAppearanceObservation: NSKeyValueObservation?
    /// The result-walking monitor for the sidebar search (see
    /// `installSidebarSearchArrowNavigation`). It never starts a search.
    private var sidebarSearchArrowMonitor: Any?
    /// File → Open Recent. Items are rebuilt from `RecentFolders` on every
    /// open via the dedicated delegate — the menu itself is a stable shell.
    private let openRecentMenu = NSMenu(title: "Open Recent")
    private let openRecentMenuDelegate = OpenRecentMenuDelegate()
    private var windowControllers: [YgbxWindowController] = [] {
        // Every window add/remove flows through this one property, so bump the
        // agent monitor here — the right sidebar re-aggregates over the new
        // window set, and no future mutation site can forget to.
        didSet { AgentMonitor.shared.windowGeneration += 1 }
    }
    private let appPersistence = AppPersistence()
    /// Auto-update engine. Sparkle owns check/download/verify/install; created
    /// here (the composition root) so it outlives any window and starts after
    /// launch. Replaces the old GitHub-API-only manual check.
    private lazy var updateController = UpdateController()
    /// Set in `applicationShouldTerminate` so `windowWillClose` (fired for
    /// every window during ⌘Q) can tell "app quitting" from "user closed
    /// one window" — the former keeps each window's persisted slot.
    private var isTerminating = false
    /// Native surface frees join renderer/PTY threads and must never run on the
    /// main actor. AppKit's terminate-later handshake keeps those workers alive
    /// long enough to finish after ⌘Q or the last window closes.
    private var terminationReplyPending = false
    private var terminationFallback: Task<Void, Never>?
    private var terminatingApplication: NSApplication?
    /// SIGTERM / SIGINT sources. Kept alive for the process lifetime: a
    /// collected source silently stops delivering, and the whole point is to
    /// still be listening at the moment a restart script fires `pkill`.
    private var terminationSignalSources: [DispatchSourceSignal] = []
    /// The ygbx window that was key most recently. `activeStore` routes
    /// here (not an arbitrary array slot) when a Settings / Update panel is
    /// the key window. Weak so a closed window doesn't pin its store.
    private weak var lastKeyController: YgbxWindowController?
    /// Deep links parked until launch completes. AppKit documents no ordering
    /// between a cold-start `application(_:open:)` and
    /// `applicationDidFinishLaunching`, and handling one needs the restored
    /// window set — so URLs buffer here and drain at the end of launch.
    private var pendingDeepLinks: [YgbxDeepLink] = []
    private var deepLinksReady = false
    /// Posts macOS notifications when a backgrounded agent needs attention or
    /// a command fails. Bundle-gated, so it no-ops under `swift run`.
    private let notificationManager = NotificationManager.shared
    /// Native `NSStatusItem` showing the same cross-window live agent set as
    /// the right sidebar. It starts only after `AgentMonitor` is wired below.
    private var agentMenuBarController: AgentMenuBarController?
    /// Agent hook events carry a global surface-UUID. Broadcast to every
    /// window's store — `applyHookEvent` & friends no-op when the session
    /// isn't theirs, so exactly the owning window reacts.
    private lazy var hookServer = HookServer { [weak self] message in
        guard let self else { return }
        for controller in self.windowControllers {
            let store = controller.store
            switch message {
            case .agent(let agent, let event, let sessionId):
                store.applyHookEvent(agent: agent, event: event, sessionId: sessionId)
            case .shellEnvironment(let env, let sessionId):
                store.applyShellEnvironment(env, sessionId: sessionId)
            case .conversationId(let conversationId, let sessionId):
                store.applyConversationId(conversationId: conversationId, sessionId: sessionId)
            case .userPrompt(let prompt, let sessionId):
                store.applyUserPrompt(prompt, sessionId: sessionId)
            case .toolCall(let agent, let toolName, let identifier, let event, let success, let toolUseId, let sessionId):
                store.applyToolCallEvent(
                    agent: agent,
                    toolName: toolName,
                    identifier: identifier,
                    event: event,
                    success: success,
                    toolUseId: toolUseId,
                    sessionId: sessionId
                )
            }
        }
    }


    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        YgbxFonts.registerOnce()
        // MUST STAY ABOVE ANY UI CONSTRUCTION — `restoreWindows()` below is the
        // near neighbour that would break it. NSToolTipManager reads this delay
        // once, when it is first created, and never re-reads it; the manager is
        // created by the first SwiftUI view carrying `.help`. Registering after
        // that point is a silent no-op — no error, no log, and no test would
        // catch the revert to the system default.
        //
        // AppKit's tooltip delay has no public API. `NSInitialToolTipDelay`
        // (milliseconds) is the preference it reads — an old key, still honoured
        // as of macOS 26 — and the system default is long enough that an
        // icon-only sidebar hover feels dead (issue #43); 600ms was picked by
        // feel. `register` rather than `set` keeps it a default: nothing is
        // written to the user's plist, and the registration domain is lowest
        // priority, so anyone who set their own value system-wide still wins.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 600])
        // First-launch onboarding (blocking NSAlert if a ghostty config exists)
        // — must run before any window is created and before any libghostty
        // surface is spawned, since `LibghosttyApp` reads `~/.ygbx-cli/settings.json`
        // at process init when the first surface is created.
        YgbxOnboarding.runIfNeeded()
        let settings = YgbxSettingsModel.shared
        // Onboarding can construct the shared model before a potential import
        // writes settings.json. Reload so first-launch imports are reflected
        // in the windows created below.
        settings.load()
        // Disposable quote files: sweep anything a crash left behind before
        // the first pane can reference a stale path.
        QuoteService.shared.collectGarbage()
        // Keep the observable settings model independent of NSApplication.
        // These are the only two imperative app-wide effects a save needs;
        // wiring narrow callbacks here leaves AppDelegate as the owner of
        // windows/stores and keeps standalone model tests AppKit-free.
        settings.onAgentTemplatesChanged = { [weak self] in
            self?.refreshAgentTemplates()
        }
        settings.onThemeAppearanceChanged = { [weak self] in
            self?.refreshThemeAppearances()
        }
        settings.onPerfMonitoringChanged = { [weak self] in
            self?.syncPerfMonitor()
        }
        systemAppearanceObservation = NSApp.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] _, change in
            guard let appearance = change.newValue else { return }
            let isDark = YgbxAppearanceMode.resolvesSystemDark(appearance: appearance)
            Task { @MainActor [weak self] in
                self?.handleSystemAppearanceChanged(isDark: isDark)
            }
        }
        YgbxShellIntegration.installAgentHooks(sshRemoteAgentDetection: settings.sshRemoteAgentDetection)
        YgbxShellIntegration.refreshClaudeCustomSettings(customAgents: settings.customAgents)
        // Opts this process into icon pruning (deletes files), then sweeps
        // whatever a previous run left behind. An xctest process never reaches
        // here, so it can't prune the developer's real icons.
        AgentIconStore.wireForApp()
        AgentIconStore.prune(keeping: settings.customAgents)

        restoreWindows()
        // DSH history conversations projected into the sidebar need the
        // shared record list before the History pane is ever opened.
        AgentSessionHistory.shared.refresh()
        syncPerfMonitor()
        installTerminationSignalHandlers()
        // The ⌘-hold sidebar hints listen from here: the monitor needs the app
        // running, and the chips only make sense once a window exists.
        SidebarKeyHints.shared.install()
        // Who owns the keyboard (sidebar vs terminal) — ⌘F reads it to decide
        // between "search this folder" and the terminal's own find bar.
        SidebarFocus.shared.install()
        installSidebarSearchArrowNavigation()

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        installMainMenu()
        // A rebind in Settings must take effect without a relaunch. Menus are
        // rebuilt wholesale rather than patched: `keyEquivalent` lives on the
        // item, and rebuilding keeps the hidden ⌘T alias and the dynamic
        // Open Recent delegate wiring identical to launch.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShortcutsChanged),
            name: .ygbxShortcutsChanged,
            object: nil
        )
        // Saved commands carry their own shortcuts (File → Saved Commands), so
        // an edit to the shelf or a folder switch rebuilds the menu too.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShortcutsChanged),
            name: .ygbxSavedCommandsChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShortcutsChanged),
            name: .ygbxActiveWorkspaceChanged,
            object: nil
        )
        // Wire the CLI verb executor before the socket opens so the first
        // request can't race an unset handler. The isTerminating guard is
        // the same discipline as the deep-link path: during the ⌘Q drain a
        // request must not spawn a tab into a store that's already flushed
        // (the second persistence flush would write the phantom tab).
        hookServer.onCLIRequest = { [weak self] request, isCallerWaiting, completion in
            guard let self, !self.isTerminating else {
                completion(.failure("YguangbxiuCli is shutting down"))
                return
            }
            self.cliController.handle(
                request,
                isCallerWaiting: isCallerWaiting,
                completion: completion
            )
        }
        hookServer.onShellCommandRequest = { [weak self] request in
            guard let self, !self.isTerminating else { return nil }
            for controller in self.windowControllers {
                if let command = controller.store.takeShellCommand(sessionId: request.surface, shellPID: request.shellPID) {
                    return command
                }
            }
            return nil
        }
        hookServer.start()
        // Mirror ygbx-cli into Application Support (same Gatekeeper story
        // as YgbxHook: /Applications exec-assessment kills fresh-cdhash
        // adhoc binaries run from inside the bundle). Launch-time so the
        // stable path always carries the running build's CLI.
        _ = YgbxShellIntegration.ygbxCLIBinaryPath
        notificationManager.onActivate = { [weak self] sessionId in
            self?.activateFromNotification(sessionId)
        }
        notificationManager.start()
        // The right-side agent overview reads the global AgentMonitor; give it
        // the live window stores to aggregate + the same reveal-tab jump.
        AgentMonitor.shared.storesProvider = { [weak self] in
            self?.windowControllers.map(\.store) ?? []
        }
        AgentMonitor.shared.onActivate = { [weak self] sessionId in
            self?.activateFromNotification(sessionId)
        }
        let agentMenuBarController = AgentMenuBarController(
            monitor: .shared,
            settings: settings,
            onOpenYgbx: { [weak self] in self?.openYgbxFromMenuBar() },
            onOpenSettings: { [weak self] in self?.handleOpenSettings() }
        )
        self.agentMenuBarController = agentMenuBarController
        agentMenuBarController.start()
        // Keep-awake watches the same monitor; start after its stores are wired.
        SleepGuard.shared.start()
        // Scheduled tasks: sync launchd agents for saved rules, then start the
        // in-app fallback timer (also handles rules when launchd is unavailable).
        ScheduledTaskScheduler.shared.start { [weak self] _, title, body in
            self?.notificationManager.post(title: title, body: body)
        }

        // Sweep paste-image cache off the launch hot path. macOS's
        // own Caches eviction is unreliable; without this a heavy
        // Cmd+V-screenshots workflow accumulates GBs over months.
        Task.detached(priority: .utility) {
            YgbxShellIntegration.prunePastesCache()
        }

        // LAST: windows + hook server + monitors all exist now, so a deep
        // link that raced launch can finally act.
        deepLinksReady = true
        for link in pendingDeepLinks { handleDeepLink(link) }
        pendingDeepLinks = []
    }

    /// System mode has two jobs on a macOS appearance flip: explicitly apply
    /// the newly resolved Aqua/Dark Aqua appearance to every window (important
    /// for NSGlassEffectView), and reload libghostty with the other palette.
    /// KVO fires after `NSApp.effectiveAppearance` has changed. Mirror that
    /// external AppKit value into the observable settings model first: unlike
    /// a manual Light/Dark picker change, an OS preference flip otherwise
    /// gives SwiftUI no state mutation to invalidate existing glass/chrome
    /// layers, producing a mixed old-background/new-foreground window.
    private func handleSystemAppearanceChanged(isDark: Bool) {
        let settings = YgbxSettingsModel.shared
        guard settings.systemAppearanceIsDark != isDark else { return }
        settings.systemAppearanceIsDark = isDark
        guard settings.appearanceMode == .system else { return }
        LibghosttyApp.shared.reloadConfig()
        refreshThemeAppearances()
    }

    /// Starts or stops the continuous performance monitor to match
    /// `performance.monitoring` in settings. Idempotent: safe to call at launch
    /// and from the settings save hook.
    private func syncPerfMonitor() {
        if YgbxSettingsModel.shared.perfMonitoringEnabled {
            PerfMonitor.shared.start { [weak self] in
                self?.perfWorkloadContext() ?? PerfWorkloadContext()
            }
        } else {
            PerfMonitor.shared.stop()
        }
    }

    /// Counts + live terminal pids for one sampling tick, read on the main
    /// actor right before the sample runs off-main. Per-store work lives on
    /// `WorkspaceStore.perfWorkloadContext()`; this only sums the windows.
    private func perfWorkloadContext() -> PerfWorkloadContext {
        var context = PerfWorkloadContext()
        context.windows = windowControllers.count
        for controller in windowControllers {
            let part = controller.store.perfWorkloadContext()
            context.folders += part.folders
            context.tasks += part.tasks
            context.runningTasks += part.runningTasks
            context.liveTerminals += part.liveTerminals
            context.sessions.append(contentsOf: part.sessions)
        }
        return context
    }

    /// Rebuilds every window persisted in `state.json`, or opens one default
    /// window on a fresh install.
    private func restoreWindows() {
        let ids = appPersistence.windowIds
        if ids.isEmpty {
            addWindow()
        } else {
            for id in ids { addWindow(windowId: id, atLaunch: true) }
        }
        // `addWindow` keys each as it's created, so the last restored window
        // ends up frontmost — ygbx doesn't persist which window was key.
        //
        // Worktree two-way reconcile runs off the main actor so launch
        // isn't blocked by N × `git worktree list` subprocesses. Sidebar
        // paints first; adoptions / zombie removals trickle in once each
        // store's reconcile returns.
        for controller in windowControllers {
            Task { [store = controller.store] in
                await store.reconcileWorktrees()
            }
        }
    }

    /// Creates a window + its own `WorkspaceStore`. A fresh `windowId` (the
    /// `⌘⇧N` default) gets an empty store, which opens one default
    /// workspace; a restored id loads that window's persisted slice.
    @discardableResult
    private func addWindow(windowId: UUID = UUID(), atLaunch: Bool = false) -> YgbxWindowController {
        let persistence = WindowPersistence(windowId: windowId, app: appPersistence)
        let store = WorkspaceStore(
            persistence: persistence,
            peerStores: { [weak self] in self?.windowControllers.map(\.store) ?? [] },
            moveToNewWindow: { [weak self] id in self?.moveTabToNewWindow(sessionId: id) },
            onSessionAlert: { [weak self] id, kind in self?.handleSessionAlert(id, kind) },
            noteRecentFolder: { RecentFolders.shared.note($0) }
        )
        let controller = YgbxWindowController(windowId: windowId, store: store)
        controller.onShouldClose = { [weak self] in self?.shouldCloseWindow($0) ?? true }
        controller.onWillClose = { [weak self] in self?.handleWindowWillClose($0) }
        controller.onDidBecomeKey = { [weak self] in self?.lastKeyController = $0 }
        windowControllers.append(controller)
        if let window = controller.window {
            let step = atLaunch ? 0 : min(windowControllers.count - 1, 6) * 24
            place(window, inset: CGFloat(step))
            window.makeKeyAndOrderFront(nil)
        }
        return controller
    }

    private func place(_ window: NSWindow, inset: CGFloat) {
        let screens = NSScreen.screens.map(\.visibleFrame)
        guard let frame = WindowPlacement.launchFrame(
            minSize: window.minSize, screens: screens, inset: inset
        ) else {
            // No screen at all (only during a session handover): there is
            // nothing sensible to place against, let AppKit find a spot.
            window.center()
            return
        }
        window.setFrame(frame, display: false)
    }

    /// Right-click → "Move to New Window": creates a fresh window and pulls
    /// the session into it via the same cross-window machinery as a drag
    /// between existing windows. The new window's throwaway default tab is
    /// discarded once the adoption lands — `discardTab` (vs `closeTab`)
    /// keeps it off the `⌘⇧T` reopen stack since the user never asked for it.
    private func moveTabToNewWindow(sessionId: UUID) {
        let controller = addWindow()
        guard let workspace = controller.store.active,
              let pane = workspace.activePane else { return }
        let defaultTab = pane.tabs.first
        controller.store.handleTabDrop(droppedId: sessionId, to: pane, at: pane.tabs.count, in: workspace)
        // `count > 1` is a soft-fail guard for the rare case where
        // cross-window adoption returned false (e.g. the source store
        // vanished between right-click and here) — without it we'd discard
        // the placeholder, leaving the new window with zero tabs.
        if let defaultTab, pane.tabs.count > 1 {
            controller.store.discardTab(defaultTab, in: workspace)
        }
    }

    /// No other window is on screen. Evaluated against the live array, which
    /// still holds a closing controller until the next-tick drop — so it is
    /// correct from inside both `windowShouldClose` and `windowWillClose`.
    private func isLastWindow(_ controller: YgbxWindowController) -> Bool {
        !windowControllers.contains { $0 !== controller && !$0.hiddenOnClose }
    }

    /// User-initiated close of the last window hides it instead — PTYs, agents
    /// and scrollback stay as they are; the next Dock click brings the same
    /// window back. One of several windows, or any window during ⌘Q, really closes.
    private func shouldCloseWindow(_ controller: YgbxWindowController) -> Bool {
        guard isLastWindow(controller), !isTerminating else { return true }
        controller.hideInsteadOfClose()
        return false
    }

    private func handleWindowWillClose(_ controller: YgbxWindowController) {
        // Keep the persisted slot when this is the last window (it only gets
        // here programmatically — its final workspace went — and the slot is
        // what the next Dock click / launch restores) or when ⌘Q is closing
        // every window. Closing one of several open windows discards just
        // that one.
        if isTerminating || isLastWindow(controller) {
            controller.store.flushPersistence()
        } else {
            appPersistence.removeWindow(controller.windowId)
        }
        controller.store.terminate()
        // Drop the controller next tick — releasing it (and its NSWindow)
        // synchronously inside windowWillClose can crash AppKit mid-close.
        DispatchQueue.main.async { [weak self] in
            self?.windowControllers.removeAll { $0 === controller }
        }
    }

    // MARK: - Dock menu

    /// Right-clicking the Dock tile shows New Window + every workspace across
    /// all windows, each a submenu of its tabs. ygbx hides its title bars
    /// (`titleVisibility = .hidden`), so AppKit never populates the Dock's
    /// automatic per-window list — picking a tab raises the window that owns
    /// it, selects the workspace, and focuses the tab.
    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let newWindow = NSMenuItem(
            title: String(localized: "New Window", bundle: .ygbxResources),
            action: #selector(handleNewWindow),
            keyEquivalent: ""
        )
        newWindow.target = self
        menu.addItem(newWindow)

        let workspaces = windowControllers.flatMap(\.store.workspaces)
        guard !workspaces.isEmpty else { return menu }
        menu.addItem(.separator())
        for workspace in workspaces {
            let tabs = workspace.root.allPanes.flatMap(\.tabs)
            if tabs.count == 1, let only = tabs.first {
                // Single tab: click the workspace to jump straight to it,
                // no submenu to drill through.
                menu.addItem(dockTabItem(title: dockMenuTitle(for: workspace), sessionId: only.id))
            } else {
                let item = NSMenuItem(title: dockMenuTitle(for: workspace), action: nil, keyEquivalent: "")
                item.submenu = dockTabSubmenu(for: tabs)
                menu.addItem(item)
            }
        }
        return menu
    }

    /// A worktree's branch disambiguates two workspaces sharing a folder
    /// name; the detected branch (worktree created outside ygbx) counts too.
    private func dockMenuTitle(for workspace: Workspace) -> String {
        if let branch = workspace.sidebarWorktreeDetail?.branch, !branch.isEmpty {
            return "\(workspace.title) (\(branch))"
        }
        return workspace.title
    }

    /// One item per tab; used when a workspace has more than one.
    private func dockTabSubmenu(for tabs: [Session]) -> NSMenu {
        let submenu = NSMenu()
        for session in tabs {
            submenu.addItem(dockTabItem(title: session.title, sessionId: session.id))
        }
        return submenu
    }

    /// A Dock menu item that jumps to `sessionId`'s tab when clicked.
    private func dockTabItem(title: String, sessionId: UUID) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(handleDockJumpToTab(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = sessionId
        return item
    }

    @objc private func handleDockJumpToTab(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let hit = dockTabLocation(for: id)
        else { return }
        NSApp.activate(ignoringOtherApps: true)
        revealTab(hit.session, in: hit.workspace, controller: hit.controller)
    }

    private func dockTabLocation(for sessionId: UUID)
        -> (controller: YgbxWindowController, workspace: Workspace, session: Session)? {
        for controller in windowControllers {
            for workspace in controller.store.workspaces {
                // `pane(containingSessionId:)` short-circuits the tree walk —
                // the codebase prefers it over `allPanes.first(where:)` (per
                // PaneNode.swift), matching the Command Palette's tab jump.
                if let pane = workspace.root.pane(containingSessionId: sessionId),
                   let session = pane.tabs.first(where: { $0.id == sessionId }) {
                    return (controller, workspace, session)
                }
            }
        }
        return nil
    }

    /// Raise a tab's window (restoring it if minimized), select its workspace,
    /// and focus the tab. Shared by the Command Palette's tab pick
    /// (`activate(_:)`) and the Dock menu so the cross-window jump lives in one
    /// place. Callers resolve the (controller, workspace, session) trio their
    /// own way — the palette by coordinate, the Dock by session id.
    private func revealTab(_ session: Session, in workspace: Workspace, controller: YgbxWindowController) {
        // Activate the target BEFORE fronting: `front` clears unread for
        // whichever task is active in the newly key window, so fronting first
        // silently marked the window's old task read. `markingActiveSeen:
        // false` also keeps the folder's previous active task unread — only
        // the task the jump actually lands on counts as seen.
        controller.store.activateWorkspace(workspace, markingActiveSeen: false)
        controller.store.activateTab(session, in: workspace)
        if let window = controller.window { front(window) }
    }

    /// Deminiaturize-and-front — the shared tail of every "bring a ygbx
    /// window to the user" path (tab reveal, menu-bar open, deep link), so a
    /// future fronting fix (Spaces, activation ordering) lands everywhere.
    private func front(_ window: NSWindow) {
        controller(for: window)?.markPresented()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        // The app may already be active (last window closed, ygbx still
        // frontmost), so `applicationDidBecomeActive` won't fire — clear the
        // active tab's unread here, it is on screen now.
        markVisibleSessionRead(clearsUnreadResults: true)
    }

    // MARK: - Deep links

    /// `ygbx-cli://` URL entry point (registered via `CFBundleURLTypes` in the
    /// generated Info.plist, so it only fires in the packaged .app — Launch
    /// Services never routes URLs to a bundle-less `swift run` binary).
    /// Unparseable URLs are dropped silently: the scheme is public surface,
    /// so arbitrary malformed links must not beep or alert.
    public func application(_ application: NSApplication, open urls: [URL]) {
        // Mid-quit links are dropped: the stores are already flushed and
        // terminated, so acting would spawn into a dying app (and the second
        // persistence flush would write the phantom tab to state.json).
        guard !isTerminating else { return }
        let links = urls.compactMap(YgbxDeepLink.parse)
        guard deepLinksReady else {
            pendingDeepLinks.append(contentsOf: links)
            return
        }
        for link in links { handleDeepLink(link) }
    }

    private func handleDeepLink(_ link: YgbxDeepLink) {
        NSApp.activate(ignoringOtherApps: true)
        switch link {
        case .resumeSession(let agentId, let conversationId, let cwd):
            resumeSessionFromDeepLink(agentId: agentId, conversationId: conversationId, cwd: cwd)
        case .invalid(let reason):
            presentDeepLinkFailure(reason)
        }
    }

    /// Deep-link wrapper around `resumeSession` — failures become the
    /// visible sheet (the link just activated the app, so silence would
    /// read as a dead link), dropped tiers stay log-only exactly as before.
    private func resumeSessionFromDeepLink(agentId: String, conversationId: String, cwd: String?) {
        resumeSession(agentId: agentId, conversationId: conversationId, cwd: cwd) { [weak self] outcome in
            switch outcome {
            case .revealed, .opened:
                break
            case .failed(let reason):
                self?.presentDeepLinkFailure(reason)
            case .dropped(let reason):
                NSLog("ygbx-cli: resume request dropped — %@", reason)
            }
        }
    }

    /// Jump to the conversation if a tab is already running it, else find it
    /// in the agent's own session store and resume — the History row's exact
    /// pipeline, so SSH-workspace fallback rides along for free. Spawn-cwd
    /// precedence: the scanner record's cwd while it still exists (local
    /// store is first-hand), else the caller's validated cwd (covers a moved
    /// project AND conversations beyond the scanner's per-agent cap — the
    /// agent itself rejects an id it doesn't know, visibly in the tab), else
    /// the record's dead cwd (`resolvedSpawnCwd` falls back to `$HOME`, the
    /// History row's behavior).
    ///
    /// Shared core for BOTH front doors (ygbx-cli://resume, `ygbx-cli
    /// resume`): every path lands in `completion` exactly once, and the
    /// wrapper decides the feedback channel — sheet for links, response
    /// line for the CLI. The `dropped` tiers were always silent for links;
    /// keeping them a distinct case preserves that while still answering a
    /// CLI caller.
    /// The whole resume request's budget, and the smaller one each directory
    /// probe gets. The probe budget MUST stay strictly under the request's:
    /// they are checked in series (the outer deadline starts first and is
    /// read after the probes return), so equal budgets make the fallback
    /// unreachable by arithmetic — a probe that runs its full length leaves
    /// the request already expired, and a `--cwd` that resolved perfectly
    /// well gets thrown away with it. That fallback is the entire point of
    /// passing `--cwd` for a project that has since moved.
    static let resumeRequestBudget: Duration = .seconds(10)
    static let resumeProbeBudget: Duration = .seconds(6)

    /// `isCallerWaiting` defaults to "yes" for the deep-link path, whose
    /// caller is a URL that has no connection to lose. The CLI passes a real
    /// check: its caller can ^C or time out while the scan below runs, and
    /// nothing after that point should build a window for them.
    func resumeSession(
        agentId: String,
        conversationId: String,
        cwd: String?,
        isCallerWaiting: @escaping @MainActor () -> Bool = { true },
        completion: @escaping @MainActor (ResumeRequestOutcome) -> Void
    ) {
        // Roster whitelist — the only agents a caller can name are the ones
        // whose session stores ygbx itself reads.
        guard AgentSessionScanner.supportedAgentIds.contains(agentId) else {
            completion(.failed("unknown agent '\(agentId)'"))
            return
        }
        if revealOpenConversation(agentId: agentId, conversationId: conversationId) {
            completion(.revealed)
            return
        }
        // Bounds the WHOLE request, not just the probes below: a probe can
        // win its race and still land here after the user has moved on (or
        // after the CLI's own timeout), and a session appearing minutes later
        // is exactly what this used to prevent before the probe refactor
        // replaced it with per-probe races.
        let deadline = RequestDeadline(Self.resumeRequestBudget)
        Task { [weak self] in
            // Store read + cwd stat off-main, and the stat only when it can
            // matter: `cwd` comes from an untrusted caller — a stat against
            // an unmounted network path blocks for the automount timeout —
            // so a scanner hit with a live directory never pays it.
            //
            // The 10s bound is a RACE, not an elapsed-time check afterwards:
            // a stat stuck on a dead mount never returns, so measuring after
            // the await could never fire. Same reasoning (and same helper) as
            // `YgbxCLIController.handleOpen`.
            // Two INDEPENDENT races, for the same reason `handleOpen` splits
            // its own: the scanned record's directory can sit on a dead
            // mount (the project moved and the record is stale) while the
            // caller passed a perfectly healthy `--cwd`. Sharing one race
            // let the stale half time out the whole resume, so the good cwd
            // never got its turn. Either probe timing out just means "this
            // source has nothing to offer".
            // The double optional is the race's own: the OUTER nil means the
            // probe timed out, the inner one that it found nothing. Both
            // collapse to "nothing to offer" below.
            // A `Task`, not `async let`: the caller's cwd only matters if the
            // recorded one turns out unusable, and `async let` would still be
            // awaited when this scope exits — so a healthy record would sit
            // out the caller probe's full timeout for a value it never uses.
            // Starting both at once keeps the both-needed case at max() rather
            // than sum(); the loser is simply abandoned (its blocking stat
            // can't be interrupted, but nothing waits on it).
            let callerProbe = Task {
                await withOffMainTimeout(Self.resumeProbeBudget) {
                    cwd.map(URL.init(fileURLWithPath:)).flatMap { isDirectory($0) ? $0 : nil }
                }
            }
            let record = (await withOffMainTimeout(Self.resumeProbeBudget) {
                guard let record = AgentSessionScanner.findRecordInDefaultRoot(
                    agentId: agentId, conversationId: conversationId
                ) else { return (cwd: URL, usable: Bool)?.none }
                return (record.cwd, isDirectory(record.cwd))
            }) ?? nil
            // Precedence unchanged: a usable recorded directory wins, else
            // the caller's, else the recorded one anyway so `resolvedSpawnCwd`
            // can fall back to $HOME rather than refusing outright.
            let spawnCwd: URL?
            if record?.usable == true {
                spawnCwd = record?.cwd
                callerProbe.cancel()
            } else {
                spawnCwd = ((await callerProbe.value) ?? nil) ?? record?.cwd
            }
            guard let self, !self.isTerminating else {
                completion(.dropped("YguangbxiuCli is shutting down"))
                return
            }
            // Before ANY side effect below — the reveal fronts a window, and
            // the resume builds one. A link the user abandoned must not
            // yank ygbx forward long after they stopped waiting.
            guard !deadline.hasExpired else {
                completion(.dropped("resume for '\(agentId)' timed out"))
                return
            }
            // Same gate, different cause: the caller may have walked away
            // while the scan ran. Everything below fronts or builds a window.
            guard isCallerWaiting() else {
                completion(.dropped("the caller stopped waiting"))
                return
            }
            // Re-check after the async hop: a double-fired request's first
            // resume may have landed while this one was scanning.
            if self.revealOpenConversation(agentId: agentId, conversationId: conversationId) {
                completion(.revealed)
                return
            }
            guard let spawnCwd else {
                if let cwd {
                    completion(.failed("directory does not exist: \(cwd)"))
                } else {
                    completion(.failed("conversation '\(conversationId)' is not among the newest sessions ygbx scans for \(agentId) — pass a cwd (&cwd= / --cwd) to resume an older one"))
                }
                return
            }
            // Refuse BEFORE anything is built. `deepLinkController()` below
            // may create a window, and `handleWindowWillClose` treats a lone
            // window as worth persisting — so a refusal after that point
            // both leaves an empty window on screen and files it in
            // state.json for next launch, once per failed attempt.
            if let refusal = WorkspaceStore.resumeRefusal(
                agentId: agentId, conversationId: conversationId
            ) {
                completion(.failed(refusal.message(agentId: agentId, conversationId: conversationId)))
                return
            }
            guard let landing = self.deepLinkController() else {
                completion(.dropped("YguangbxiuCli is shutting down"))
                return
            }
            let controller = landing.controller
            // Refusals are decided before anything spawns, so a failure
            // leaves no tab behind for a script to accumulate. Nothing is
            // FRONTED yet either: a request that ends in a refusal must not
            // pull the user's window forward to say no, and a window built
            // just for this request has to go back where it came from —
            // otherwise a retrying script leaves a stack of empty windows.
            let session: Session
            switch controller.store.resumeAgentSession(
                agentId: agentId, conversationId: conversationId, cwd: spawnCwd
            ) {
            case .success(let spawned):
                session = spawned
            case .failure(let refusal):
                // Defence in depth: the pre-check above uses the default
                // options provider, this store could in principle carry a
                // different one. Drop the persistence slot AFTER the close —
                // `handleWindowWillClose` flushes on its way out, so removing
                // it first would just be overwritten.
                if landing.builtWindow {
                    controller.window?.close()
                    self.appPersistence.removeWindow(controller.windowId)
                }
                completion(.failed(refusal.message(agentId: agentId, conversationId: conversationId)))
                return
            }
            // Same shape as `ygbx-cli open`: a link that arrived with zero
            // terminal windows had one built for it, and that window's seed
            // tab is a byproduct of this resume, not a session of the user's.
            if landing.builtWindow {
                controller.store.discardSeedTab(keeping: session)
            }
            // Front only now, with the tab already in place.
            if let window = controller.window { self.front(window) }
            completion(.opened)
        }
    }

    /// The window a deep link should land in — the active controller, or a
    /// fresh window when none exists (Settings/About can keep the app alive
    /// with zero terminal windows; a valid link must not silently vanish
    /// there, mirroring the Dock menu's New Window recovery).
    /// `builtWindow` is true only when this call created the window. A
    /// window built to serve one request arrives with a seed tab of its own,
    /// and that tab exists solely because the request needed somewhere to
    /// land — see `WorkspaceStore.discardSeedTab(keeping:)`. Reporting the
    /// fact here keeps every caller from re-deriving it (and getting it
    /// subtly wrong: `activeController` can still find a controller in the
    /// window between a close and its deallocation).
    private func deepLinkController() -> (controller: YgbxWindowController, builtWindow: Bool)? {
        revealHiddenWindow()
        if let controller = activeController { return (controller, false) }
        guard !isTerminating else { return nil }
        return (addWindow(), true)
    }

    private func presentDeepLinkFailure(_ reason: String) {
        NSLog("ygbx-cli: deep link rejected — %@", reason)
        // Defensive cap besides the parse-level limits: the sheet has no
        // scroll view, so an oversized reason must never reach layout.
        let display = reason.count > 500 ? String(reason.prefix(500)) + "…" : reason
        guard let window = deepLinkController()?.controller.window else { return }
        // A sheet on a miniaturized window is invisible (NSApp.activate does
        // not deminiaturize) — front it like the success path does.
        front(window)
        DeepLinkFailurePresenter.present(on: window, reason: display)
    }

    /// True when some window already runs the conversation and was revealed.
    private func revealOpenConversation(agentId: String, conversationId: String) -> Bool {
        // Same one-tick hazard the CLI's `windows` provider filters: a store
        // that has already been terminated is still in the array, and
        // "revealing" one of its tabs would report success for a tab that
        // disappears with the window a moment later.
        for controller in windowControllers where !controller.store.isTerminated {
            if let hit = controller.store.findOpenConversation(agentId: agentId, conversationId: conversationId) {
                revealTab(hit.session, in: hit.workspace, controller: controller)
                return true
            }
        }
        return false
    }

    // MARK: - CLI control channel

    /// Verb executor for `ygbx-cli` requests arriving over the hook socket.
    /// The window list, reveal, template lookup, and resume pipeline are
    /// closures so the controller's decisions stay unit-testable without an
    /// AppDelegate (DeepLinkTests' split: pure decisions pinned, AppKit
    /// manual).
    private lazy var cliController = YgbxCLIController(
        appVersion: YgbxApp.displayVersion,
        windows: { [weak self] in
            guard let self else { return [] }
            // Skip stores already torn down: `handleWindowWillClose` calls
            // `terminate()` synchronously but only drops the controller on
            // the next main-queue tick, so a CLI request that arrives in
            // between would otherwise land a tab in a store that is about to
            // vanish — and answer "ok" with an id nothing can reach.
            return self.windowControllers
                .filter { !$0.store.isTerminated }
                .map { self.cliWindowContext(for: $0) }
        },
        fallbackWindow: { [weak self] in
            guard let self, let landing = self.deepLinkController() else { return nil }
            return (self.cliWindowContext(for: landing.controller), landing.builtWindow)
        },
        activateApp: { NSApp.activate(ignoringOtherApps: true) },
        isShuttingDown: { [weak self] in self?.isTerminating ?? true },
        templates: {
            // Terminal presets first (their ids live in settings alongside
            // agent ids), then the terminal itself, then real agents via
            // `ordered(model:)` — built-ins + customs in the user's Settings
            // order WITH its colliding-id dedup, hidden ones included
            // (hiding curates the `+` menu, it shouldn't break an external
            // script), and never half-configured customs (`isShell` filters
            // those out).
            var roster = YgbxSettingsModel.shared.terminalPresets.map(AgentTemplate.fromTerminalPreset)
            roster.append(.terminal)
            roster.append(contentsOf: AgentTemplate.ordered(model: YgbxSettingsModel.shared).filter { !$0.isShell })
            return roster
        },
        resume: { [weak self] agentId, conversationId, cwd, isCallerWaiting, completion in
            // No isTerminating check here — onCLIRequest already gated it in
            // the same synchronous tick, and resumeSession re-checks after
            // its async hop (the load-bearing one).
            guard let self else {
                completion(.dropped("YguangbxiuCli is shutting down"))
                return
            }
            self.resumeSession(
                agentId: agentId,
                conversationId: conversationId,
                cwd: cwd,
                isCallerWaiting: isCallerWaiting,
                completion: completion
            )
        },
        scheduledRun: { id in
            ScheduledTaskScheduler.shared.handleCLIFire(idString: id)
        }
    )

    private func cliWindowContext(for controller: YgbxWindowController) -> YgbxCLIController.WindowContext {
        YgbxCLIController.WindowContext(
            store: controller.store,
            // "Active" by ygbx's own bookkeeping, not AppKit's isKeyWindow:
            // CLI calls almost always arrive while ygbx is in the
            // background, where AppKit reports NO key window and every
            // window would tie at false — activeController falls back to
            // the last key window, which is the one the user works in.
            isKey: controller === activeController,
            reveal: { [weak self, weak controller] session, workspace in
                guard let self, let controller else { return }
                self.revealTab(session, in: workspace, controller: controller)
            },
            window: { [weak controller] in controller?.window }
        )
    }

    // MARK: - Notifications

    /// Called by any window's store when a session raises an alert —
    /// attention, command failure, completion, or a program's own OSC 9/777
    /// notification. Every kind lands in the inbox (visible tab → read); the
    /// system banner only fires for a tab the user can't currently see, and
    /// only when notifications are enabled.
    private func handleSessionAlert(_ sessionId: UUID, _ kind: SessionAlertKind) {
        guard let location = dockTabLocation(for: sessionId) else { return }
        let tab = location.session.title
        let workspace = location.workspace.title
        // A tab that's already on-screen when the event fires lands read — the
        // user is looking at it, so it shouldn't light the bell. Computed once
        // and reused below to also suppress the banner.
        let visible = isSessionVisible(sessionId)
        // Every kind — including completed — lands in the inbox.
        NotificationInbox.shared.add(
            kind: kind,
            sessionId: sessionId,
            agent: location.session.displayAgent,
            tab: tab,
            workspace: workspace,
            isRead: visible
        )
        // System banner: attention / failure only, gated on the setting + its
        // sub-toggle + visibility. Completed is inbox-only (never a banner).
        let settings = YgbxSettingsModel.shared
        switch kind {
        case .completed:
            return
        case .programNotification(let title, let body):
            // Program-originated (own core-side gate: `desktop-notifications`)
            // — ygbx's per-kind sub-toggles don't apply, but the master
            // switch does: a user who turned notifications off must not get
            // banners (or the OS authorization prompt) from a stray OSC 9.
            guard settings.notificationsEnabled, !visible else { return }
            notificationManager.post(
                title: title.isEmpty ? location.session.displayAgent.title : title,
                body: body,
                sessionId: sessionId
            )
        case .attention(let detail):
            guard settings.notificationsEnabled, settings.notifyOnAttention,
                  !visible else { return }
            // A program-declared hint (OSC 7501 `blocked` message) says *what*
            // the agent waits for — show it above the tab/workspace location.
            // Ordinary attention carries no detail and keeps the old body.
            let where_ = tab == workspace ? tab : "\(tab) · \(workspace)"
            notificationManager.post(
                title: "\(location.session.displayAgent.title) needs you",
                body: detail.map { "\($0)\n\(where_)" } ?? where_,
                sessionId: sessionId
            )
        case .failure:
            guard settings.notificationsEnabled, settings.notifyOnFailure,
                  !visible else { return }
            notificationManager.post(
                title: "\(tab) — command failed",
                body: workspace,
                sessionId: sessionId
            )
        }
    }

    /// True only when the session is the active tab of the active workspace in
    /// the key window AND ygbx is frontmost — i.e. the user can already see
    /// it. A backgrounded app, a non-key window, a different workspace/tab, or
    /// a zoom hiding this pane all read as not-visible (→ worth a notification).
    private func isSessionVisible(_ sessionId: UUID) -> Bool {
        guard NSApp.isActive,
              let controller = windowControllers.first(where: { $0.window?.isKeyWindow == true }),
              let workspace = controller.store.workspaces.first(where: { $0.id == controller.store.activeWorkspaceId }),
              let pane = workspace.root.pane(containingSessionId: sessionId),
              pane.activeTabId == sessionId
        else { return false }
        // Zoom hides every pane but the zoomed one.
        if let zoomed = workspace.zoomedPaneId, zoomed != pane.id { return false }
        return true
    }

    /// Mark the currently-visible tab's notifications read. `activateTab` only
    /// fires on a tab *change*, so a notification that arrived while the
    /// (unchanged) active tab was hidden would otherwise keep the bell lit.
    /// `clearsUnreadResults` is true only for `front(_:)` — actually bringing a
    /// window forward. `applicationDidBecomeActive` passes false: activation
    /// can come from clicking the menu-bar status item to *inspect* unread
    /// results, which must not read the tab sitting behind the popover.
    private func markVisibleSessionRead(clearsUnreadResults: Bool) {
        guard NSApp.isActive,
              let controller = windowControllers.first(where: { $0.window?.isKeyWindow == true }),
              let workspace = controller.store.workspaces.first(where: { $0.id == controller.store.activeWorkspaceId }),
              let session = workspace.activeSession
        else { return }
        applyForegroundReadPolicy(
            to: controller.store,
            session: session,
            clearsUnreadResults: clearsUnreadResults
        )
    }

    /// Notification click → bring ygbx forward and jump to the tab.
    private func activateFromNotification(_ sessionId: UUID) {
        NSApp.activate(ignoringOtherApps: true)
        guard let location = dockTabLocation(for: sessionId) else { return }
        revealTab(location.session, in: location.workspace, controller: location.controller)
    }

    /// Toggle the agent inbox panel — from the top-chrome bell or ⇧⌘I.
    @objc func handleShowInbox() {
        revealHiddenWindow()
        InboxWindowController.shared.toggle(
            anchor: activeController?.window,
            onActivate: { [weak self] event in self?.activateFromInbox(event) }
        )
    }

    /// Toggle the scheduled-tasks panel — from the titlebar pill.
    @objc func handleShowScheduledTasks() {
        revealHiddenWindow()
        ScheduledTasksPanelController.shared.toggle(anchor: activeController?.window)
    }

    /// Open Settings → Scheduled Tasks, optionally preselecting a rule or
    /// prefilling a new rule for a folder (sidebar context menu / panel).
    @objc func handleOpenScheduledTaskSettings(_ sender: Any?) {
        let request = sender as? ScheduledTaskOpenRequest
        ScheduledTaskNavigation.shared.request(
            ruleId: request?.ruleId,
            folder: request?.folder,
            startsNewRule: request?.startsNewRule ?? false,
            template: request?.template
        )
        openSettings(category: .scheduled)
    }

    /// Open the standalone Run History window (titlebar panel / settings).
    @objc func handleOpenScheduledTaskRuns(_ sender: Any?) {
        let request = sender as? ScheduledTaskRunsOpenRequest
        ScheduledTaskRunsWindowController.show(
            runId: request?.runId,
            filter: request?.filter ?? .all
        )
    }

    /// Inbox row click → mark that event read, bring ygbx forward, jump to the
    /// tab. The jump no-ops if the session has since closed (event outlives it).
    private func activateFromInbox(_ event: NotificationInbox.Event) {
        NotificationInbox.shared.markRead(event.id)
        NSApp.activate(ignoringOtherApps: true)
        guard let location = dockTabLocation(for: event.sessionId) else { return }
        revealTab(location.session, in: location.workspace, controller: location.controller)
        // Jumping in from a notification means the user has now looked at the
        // tab, so clear any lingering command-failure dot on it (the same
        // fields the next-keystroke clear resets) — not just the inbox entry.
        location.session.lastCommandExit = nil
        location.session.lastCommandDuration = nil
    }

    /// The terminal-window controller owning `window`, if it's one of ours.
    private func controller(for window: NSWindow) -> YgbxWindowController? {
        windowControllers.first(where: { $0.window === window })
    }

    /// The ygbx window that should host a menu action — the key window
    /// when it's one of ours, otherwise the most-recently-key ygbx window.
    /// Nil only when no ygbx window exists.
    private var activeController: YgbxWindowController? {
        if let key = NSApp.keyWindow, let controller = controller(for: key),
           !controller.store.isTerminated {
            return controller
        }
        if let last = lastKeyController, !last.store.isTerminated { return last }
        // Same one-tick window as `windows()` above: a controller whose store
        // is already terminated is still in the array, and handing it to a
        // deep link or the CLI fallback would spawn into a dying store.
        return windowControllers.first { !$0.store.isTerminated }
    }

    /// A close-hidden window is still the user's window. Every path that is
    /// about to show UI in it (⌘T, ⌘O's sheet, ⌘P, the inbox, a deep link,
    /// menu-bar Open, Dock reopen) calls this first so it acts on a window
    /// the user can see. Pure queries — `activeController`, the CLI's
    /// `windows()`, menu validation — never do, so `ygbx-cli list` or a
    /// background `rename` can't pop the window. Returns whether one was shown.
    @discardableResult
    private func revealHiddenWindow() -> Bool {
        guard let window = windowControllers
            .first(where: { $0.hiddenOnClose && !$0.store.isTerminated })?.window
        else { return false }
        front(window)
        return true
    }

    /// The `WorkspaceStore` of the key window — the target for menu actions.
    /// When a non-ygbx window (Settings / Update) is key, routes to the
    /// most-recently-key ygbx window; nil only when no ygbx window exists.
    private var activeStore: WorkspaceStore? { activeController?.store }

    /// The key window when it is NOT a terminal window — Settings, About,
    /// the update prompt, a floating panel, or a sheet. The Close shortcuts
    /// must target it (or no-op) instead of riding `activeStore`'s fallback
    /// into a terminal window the user isn't looking at (issue #38).
    private var keyAuxiliaryWindow: NSWindow? {
        guard let key = NSApp.keyWindow, controller(for: key) == nil else { return nil }
        return key
    }

    /// Pushes edited agent templates into already-open tabs. Called from
    /// `YgbxSettingsModel.save()`; see `WorkspaceStore.refreshAgentTemplates`.
    func refreshAgentTemplates() {
        for controller in windowControllers {
            controller.store.refreshAgentTemplates()
        }
    }

    /// Re-applies `Theme.windowAppearance` to every ygbx-owned window so a
    /// theme switch flips title bar / traffic lights / sheets in lockstep
    /// with the SwiftUI chrome. Enumerated rather than walking `NSApp.windows`
    /// because the latter touches system-spawned panels (alerts, color
    /// pickers) that aren't ours.

    func refreshThemeAppearances() {
        let appearance = Theme.windowAppearance
        // Glass needs non-opaque windows so the glass layer can sample the
        // desktop; reverting to opaque restores the default background so a
        // glass→off toggle doesn't leave a window see-through. Every ygbx
        // window (main + the shared panels) carries glass on macOS 26.
        let auxiliary = [
            YgbxSettingsWindowController.shared.window,
            CommandPaletteWindowController.shared.window,
            InboxWindowController.shared.window,
            ScheduledTaskRunsWindowController.shared.window,
            AboutWindowController.shared.window,
        ]
        for window in windowControllers.map(\.window) + auxiliary {
            window?.appearance = appearance
            window?.applyGlassBacking()
        }
    }

    /// Terminal-style: the last window hides instead of closing
    /// (`shouldCloseWindow`); ⌘Q quits.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Dock click / `open -a` with nothing on screen: bring the close-hidden
    /// window back (AppKit's default reopen only un-minimizes), or, with no
    /// window at all, restore the persisted set as a relaunch would.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !isTerminating, !hasVisibleWindows else { return true }
        if revealHiddenWindow() { return false }
        guard windowControllers.isEmpty else { return true }
        restoreWindows()
        return false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReplyPending { return .terminateLater }

        // Runs before AppKit closes the windows, so every `windowWillClose`
        // that follows sees the flag and keeps its persisted slot. Start every
        // surface before waiting: one slow agent must not strand another tab.
        isTerminating = true
        for controller in windowControllers {
            controller.store.flushPersistence()
            controller.store.terminate()
        }
        guard !SurfaceTeardownCoordinator.shared.isDrained else { return .terminateNow }

        terminationReplyPending = true
        terminatingApplication = sender
        SurfaceTeardownCoordinator.shared.whenDrained { [weak self] in
            self?.finishDeferredTermination()
        }
        terminationFallback = Task { @MainActor [weak self] in
            // Foreground shutdown now precedes native shell shutdown; each
            // can spend 12s on SIGHUP and 3s on SIGKILL before freeing.
            try? await Task.sleep(for: .seconds(35))
            guard !Task.isCancelled else { return }
            self?.finishDeferredTermination()
        }
        return .terminateLater
    }

    private func finishDeferredTermination() {
        guard terminationReplyPending else { return }
        terminationReplyPending = false
        terminationFallback?.cancel()
        terminationFallback = nil
        terminatingApplication?.reply(toApplicationShouldTerminate: true)
        terminatingApplication = nil
    }

    public func applicationWillTerminate(_ notification: Notification) {
        terminationFallback?.cancel()
        terminationFallback = nil
        systemAppearanceObservation = nil
        // `windowWillClose` is not reliably delivered to every window during
        // app termination, so flush each live window's store here — the 1s
        // `scheduleSave` debounce would otherwise drop changes made in the
        // final second before ⌘Q.
        for controller in windowControllers {
            controller.store.flushPersistence()
        }
        // If closed-lid mode is engaged, re-enable lid sleep before dying —
        // a system-wide pmset flag outlives the process, unlike assertions.
        SleepGuard.shared.shutdownCleanup()
        ScheduledTaskScheduler.shared.stop()
        agentMenuBarController?.stop()
        hookServer.stop()
        YgbxShellIntegration.cleanup()
    }

    /// `pkill`(SIGTERM) and Ctrl-C(SIGINT) never reach AppKit's termination
    /// handshake: the process dies before `applicationShouldTerminate` runs, so
    /// the store's 1s `scheduleSave` debounce never reaches disk and whatever
    /// the user did in that final second is lost. `scripts/run.sh` and
    /// `restart.command` restart the app exactly this way — their comments
    /// promise SIGTERM flushes, which was never true until here.
    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            // Ignore the default action first so only the dispatch source
            // reacts; otherwise the signal can kill the process mid-flush.
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.flushAndExitAfterSignal()
            }
            source.resume()
            terminationSignalSources.append(source)
        }
    }

    /// Reaching disk is the part that must not be skipped. No drain wait here:
    /// a restart script gives up after a few seconds, and the engines die with
    /// the process exactly as they did under a bare SIGTERM before.
    private func flushAndExitAfterSignal() {
        guard !isTerminating else { return }
        isTerminating = true
        for controller in windowControllers {
            controller.store.flushPersistence()
        }
        NSLog("YguangbxiuCli: flushed %ld window(s) on SIGTERM/SIGINT, exiting",
              windowControllers.count)
        exit(0)
    }

    /// Returning to the foreground retires the notification bell's red dot,
    /// but NOT the sidebar / menu-bar unread results: activation can come from
    /// clicking the menu-bar status item to look at those results, so only a
    /// real window-fronting gesture (`front(_:)`) or an explicit task switch
    /// counts as reading them.
    public func applicationDidBecomeActive(_ notification: Notification) {
        markVisibleSessionRead(clearsUnreadResults: false)
        // Coming back from another terminal (dsh, dsh-tui) is when new DSH
        // conversations land in the store; the scan is throttled internally.
        AgentSessionHistory.shared.refresh()
    }

    // MARK: - Menu

    /// Builds the menu bar at app launch. Keyboard shortcuts route through
    /// NSMenu first, so they fire even though `GhosttySurfaceView.keyDown`
    /// captures every other key — the menu system gets first dibs on `⌘x`
    /// before keyDown sees the event.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App menu — system-routed selectors via the responder chain. About
        // routes to our own handler so we can populate the panel without a
        // bundled Info.plist (the responder-chain default reads from there).
        mainMenu.addItem(submenu(buildMenu(title: YgbxApp.name, entries: [
            selfRow("About \(YgbxApp.name)", #selector(handleAbout)),
            selfRow("Check for Updates…", #selector(handleCheckForUpdates(_:))),
            .separator,
            selfRow("Settings…", #selector(handleOpenSettings), ","),
            .separator,
            responderRow("Hide \(YgbxApp.name)", #selector(NSApplication.hide(_:)), "h"),
            responderRow("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", modifiers: [.command, .option]),
            responderRow("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator,
            responderRow("Quit \(YgbxApp.name)", #selector(NSApplication.terminate(_:)), "q"),
        ])))

        openRecentMenu.title = String(localized: "Open Recent", bundle: .ygbxResources)
        openRecentMenuDelegate.rebuild = { [weak self] menu in self?.rebuildOpenRecentMenu(menu) }
        openRecentMenu.delegate = openRecentMenuDelegate
        let fileMenu = buildMenu(title: "File", entries: [
            // One row per command: ⌘N is the advertised "new" gesture and its
            // title tracks what it will do (`menuNeedsUpdate`); ⌘T stays a
            // working alias for the same gesture, hidden because a second
            // identically-titled row would only raise questions.
            selfRow("New Task", #selector(handleNewInContext), "n", tag: MenuTag.newInContext),
            selfRow("New Task", #selector(handleNewTask), "t"),
            selfRow("New Task from List…", #selector(handleNewTaskList), "l", modifiers: [.command, .shift]),
            selfRow("New Task Wheel…", #selector(handleNewTaskWheel), "k", modifiers: [.command, .shift]),
            selfRow("New SSH Workspace…", #selector(handleNewSSHWorkspace)),
            selfRow("New Window", #selector(handleNewWindow), "n", modifiers: [.command, .shift]),
            .separator,
            selfRow("Quick Open…", #selector(handleQuickOpen), action: .quickOpen),
            selfRow("Notifications", #selector(handleShowInbox), action: .notifications),
            selfRow("Add Project…", #selector(handleOpenFolder), "o"),
            .sub(openRecentMenu),
            .separator,
            selfRow("Close Task", #selector(handleCloseTask), action: .closeTask),
            // Closing the window itself stays in the menu, but no longer owns
            // ⌘W — that key closes the focused task. The traffic light / this
            // row are the explicit "close the window" gestures.
            selfRow("Close Window", #selector(handleCloseWindow)),
            selfRow("Reopen Closed Tab", #selector(handleReopenClosedTab), "t", modifiers: [.command, .shift]),
            selfRow("Close Workspace", #selector(handleCloseWorkspace), "w", modifiers: [.command, .shift]),
            .separator,
            selfRow("Rename Tab…", #selector(handleRenameTab), "r"),
            selfRow("Rename Workspace…", #selector(handleRenameWorkspace), "r", modifiers: [.command, .shift]),
        ])
        fileMenu.delegate = self
        // ⌘T predates the ⌘N remap and muscle memory is real: keep it firing
        // from the hidden row. Hidden items normally forfeit their key
        // equivalents (see `menuNeedsUpdate`), which is exactly the default
        // we want everywhere else — opted back in for this one row.
        if let alias = fileMenu.items.first(where: {
            $0.keyEquivalent == "t" && $0.keyEquivalentModifierMask == .command
        }) {
            alias.isHidden = true
            alias.allowsKeyEquivalentWhenHidden = true
        }
        mainMenu.addItem(submenu(fileMenu))

        // Edit menu — first-responder selectors so libghostty's NSResponder
        // implementation handles copy/paste inside the surface.
        mainMenu.addItem(submenu(buildMenu(title: "Edit", entries: [
            responderRow("Cut", #selector(NSText.cut(_:)), "x"),
            responderRow("Copy", #selector(NSText.copy(_:)), "c"),
            responderRow("Paste", #selector(NSText.paste(_:)), "v"),
            responderRow("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator,
            selfRow("Find…", #selector(handleFind), tag: MenuTag.findInContext, action: .searchInContext),
            selfRow("Search All Folders", #selector(handleSearchAllFolders), action: .searchAllFolders),
            selfRow("Find Next", #selector(handleFindNext), "g"),
            selfRow("Find Previous", #selector(handleFindPrevious), "g", modifiers: [.command, .shift]),
            .separator,
            selfRow("Compose Prompt…", #selector(handleComposePrompt), action: .composePrompt),
            selfRow("Quote Selection", #selector(handleQuoteSelection), action: .quoteSelection),
            .separator,
            selfRow("Save Last Command as Saved Command…", #selector(handleSaveLastCommand)),
        ] + savedCommandsMenuEntries() + [
            selfRow("Saved Commands…", #selector(handleShowSavedCommands), action: .savedCommands),
        ])))

        let tabSwitchRows: [MenuEntry] = MenuTag.tabRange.map { n in
            // No key equivalent: ⌘1…⌘9 belongs to the sidebar's task rows
            // (`handleSwitchSidebarTask`), which is the gesture the prototype
            // advertises on screen. The rows stay for discovery and for a pane
            // with more than one tab; ⌃⇥ / ⌃⇧⇥ still cycle.
            selfRow(
                n == MenuTag.lastTab ? "Last Tab" : String.localizedStringWithFormat(
                    String(localized: "Tab %d", bundle: .ygbxResources),
                    n
                ),
                #selector(handleSwitchTab(_:)),
                "",
                tag: MenuTag.tab(n)
            )
        }
        let taskSwitchRows: [MenuEntry] = (1...9).map { n in
            selfRow(
                String.localizedStringWithFormat(
                    String(localized: "Task %d", bundle: .ygbxResources),
                    n
                ),
                #selector(handleSwitchSidebarTask(_:)),
                "\(n)",
                tag: MenuTag.task(n)
            )
        }
        let folderSwitchRows: [MenuEntry] = (1...9).map { n in
            selfRow(
                String.localizedStringWithFormat(
                    String(localized: "Folder %d", bundle: .ygbxResources),
                    n
                ),
                #selector(handleSwitchSidebarFolder(_:)),
                "\(n)",
                modifiers: [.command, .option],
                tag: MenuTag.folder(n)
            )
        }
        let workspaceSwitchRows: [MenuEntry] = (1...9).map { n in
            // No key equivalent: ⌥⌘1…⌥⌘9 is now 跳到文件夹, the gesture the
            // sidebar advertises on its own row. The entries stay clickable.
            selfRow(
                String.localizedStringWithFormat(
                    String(localized: "Workspace %d", bundle: .ygbxResources),
                    n
                ),
                #selector(handleSwitchWorkspace(_:)),
                "",
                tag: MenuTag.workspace(n)
            )
        }
        // ⌥⌘ / ⌃⌘ + arrow: Ghostty's (and Warp's / cmux's) pane navigation
        // and divider keys.
        let focusPaneMenu = buildMenu(title: "Focus Pane", entries: PaneDirection.allCases.map {
            selfRow($0.focusPaneTitle, #selector(handleFocusPaneInDirection(_:)), $0.arrowKey,
                    modifiers: [.command, .option], tag: MenuTag.direction($0))
        })
        let moveDividerMenu = buildMenu(title: "Move Divider", entries: PaneDirection.allCases.map {
            selfRow($0.moveDividerTitle, #selector(handleMoveDivider(_:)), $0.arrowKey,
                    modifiers: [.command, .control], tag: MenuTag.direction($0))
        })
        let viewEntries: [MenuEntry] = [
            // Rebindable rows carry only their action id — the key lives in
            // `ShortcutAction.defaultBinding` (and the user's override), so
            // there is exactly one place to read a shortcut's current value.
            selfRow("Toggle Sidebar", #selector(handleToggleSidebar), action: .toggleSidebar),
            // ⌃⌘E: toggles the center Files / Git tab view at the anchored
            // folder. The sidebar folder brick is the pointer path to it.
            selfRow("Toggle Project Files", #selector(handleToggleProjectFiles), action: .toggleProjectFiles),
            // Shows / hides the title-bar performance readout (⌘⇧M). The
            // sampling switch lives in Settings → Performance.
            selfRow("Toggle Performance Readout", #selector(handleTogglePerfReadout), action: .togglePerfReadout),
            // Prototype's 回到当前任务（⌘L）. Compose Prompt moved to ⌘⇧L so
            // the two do not fight over the same key.
            selfRow("Locate Current Task", #selector(handleLocateCurrentTask), action: .locateCurrentTask),
            // Task-level switching across folders and windows: the MRU
            // switcher panel, one-key jump back, and the next task waiting
            // on the user.
            selfRow("Task Switcher…", #selector(handleShowTaskSwitcher), action: .taskSwitcher),
            selfRow("Switch to Previous Task", #selector(handleSwitchLastTask), action: .switchLastTask),
            selfRow("Next Task Needing Attention", #selector(handleNextAttentionTask), action: .nextAttentionTask),
            // 侧栏跳转：按住 ⌘ 时行尾会亮出这些键（`SidebarKeyHints`）。任务按
            // 当前文件夹内可见行编号，文件夹按列表顺序编号。
            .sub(buildMenu(title: "Go to Task", entries: taskSwitchRows)),
            .sub(buildMenu(title: "Go to Folder", entries: folderSwitchRows)),
            .separator,
            selfRow("Increase Font Size", #selector(handleIncreaseFontSize), "="),
            selfRow("Decrease Font Size", #selector(handleDecreaseFontSize), "-"),
            selfRow("Default Font Size", #selector(handleResetFontSize), "0"),
            .separator,
            selfRow("Clear Pane", #selector(handleClearScrollback), "k"),
            .separator,
            // Arrow function-keys via NSEvent's specialKey codepoints — AppKit
            // renders them as ↑/↓ glyphs in the menu. Routed through libghostty
            // bindings so the engine is the single source of truth on what
            // counts as a prompt boundary.
            selfRow("Jump to Previous Prompt", #selector(handleJumpToPreviousPrompt), "\u{F700}"),
            selfRow("Jump to Next Prompt", #selector(handleJumpToNextPrompt), "\u{F701}"),
            .separator,
            selfRow("Split Right", #selector(handleSplitRight), action: .splitRight),
            selfRow("Split Down", #selector(handleSplitDown), action: .splitDown),
            selfRow("Zoom Pane", #selector(handleToggleZoom), action: .zoomPane),
            selfRow("Focus Previous Pane", #selector(handleFocusPreviousPane), "["),
            selfRow("Focus Next Pane", #selector(handleFocusNextPane), "]"),
            .sub(focusPaneMenu),
            .sub(moveDividerMenu),
            .separator,
            // ⌃⇥ / ⌃⇧⇥ cycle within the focused pane's tab list — same gesture
            // browsers use. Discrete from ⌘1-⌘8 below which jump to a tab by
            // ordinal (⌘9 = last tab); cycle wraps at the ends.
            selfRow("Next Tab", #selector(handleNextTab), "\t", modifiers: [.control]),
            selfRow("Previous Tab", #selector(handlePreviousTab), "\t", modifiers: [.control, .shift]),
            .separator,
        ]
        + tabSwitchRows
        + [
            .separator,
            // ⌃⌘[ / ⌃⌘] — cmux's keys for the same sidebar-level step; Ghostty
            // has no workspace layer to align with. Wraps at the ends.
            selfRow("Previous Workspace", #selector(handlePreviousWorkspace), "[", modifiers: [.command, .control]),
            selfRow("Next Workspace", #selector(handleNextWorkspace), "]", modifiers: [.command, .control]),
        ]
        + workspaceSwitchRows
        + [
            .separator,
            responderRow("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", modifiers: [.command, .control]),
        ]
        let viewMenu = buildMenu(title: "View", entries: viewEntries)
        viewMenu.delegate = self
        mainMenu.addItem(submenu(viewMenu))

        let windowMenu = buildMenu(title: "Window", entries: [
            responderRow("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            responderRow("Zoom", #selector(NSWindow.performZoom(_:))),
            selfRow("Center", #selector(handleCenterWindow)),
        ])
        mainMenu.addItem(submenu(windowMenu))

        #if DEBUG
        mainMenu.addItem(submenu(buildMenu(title: "Debug", entries: [
            selfRow("Cycle Activity", #selector(handleCycleActivity), "a", modifiers: [.command, .shift]),
        ])))
        #endif

        let helpMenu = buildMenu(title: "Help", entries: [
            selfRow("Report an Issue", #selector(handleOpenIssues)),
            selfRow("View on GitHub", #selector(handleOpenRepo)),
        ])
        mainMenu.addItem(submenu(helpMenu))

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
        NSApp.helpMenu = helpMenu
    }

    // MARK: - Menu DSL

    private struct MenuRow {
        let title: String
        let selector: Selector
        let key: String
        let modifiers: NSEvent.ModifierFlags
        let target: AnyObject?
        let tag: Int
        /// Set for commands the user may rebind in Settings › 快捷键.
        /// `buildMenu` resolves the live binding from the settings model, so a
        /// row's `key`/`modifiers` here are only the shipped defaults.
        var actionId: ShortcutAction? = nil
    }

    private enum MenuEntry {
        case row(MenuRow)
        case separator
        /// Nested submenu at this position (e.g. File → Open Recent, whose
        /// items a delegate rebuilds on every open).
        case sub(NSMenu)
    }

    /// Item routed to `self` — used for the AppDelegate's own `handle*`
    /// methods that need a concrete target.
    private func selfRow(_ title: String, _ selector: Selector, _ key: String = "",
                         modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0,
                         action: ShortcutAction? = nil) -> MenuEntry {
        .row(MenuRow(
            title: String(
                localized: String.LocalizationValue(title),
                bundle: .ygbxResources
            ),
            selector: selector,
            key: key,
            modifiers: modifiers,
            target: self,
            tag: tag,
            actionId: action
        ))
    }

    /// Item with `target: nil` — AppKit dispatches via the responder chain.
    /// Used for system selectors like `NSWindow.performZoom(_:)` and
    /// `NSText.cut(_:)`, which let libghostty / the active window handle them.
    private func responderRow(_ title: String, _ selector: Selector, _ key: String = "",
                              modifiers: NSEvent.ModifierFlags = .command) -> MenuEntry {
        .row(MenuRow(
            title: String(
                localized: String.LocalizationValue(title),
                bundle: .ygbxResources
            ),
            selector: selector,
            key: key,
            modifiers: modifiers,
            target: nil,
            tag: 0
        ))
    }

    private func buildMenu(title: String, entries: [MenuEntry]) -> NSMenu {
        let menu = NSMenu(title: String(
            localized: String.LocalizationValue(title),
            bundle: .ygbxResources
        ))
        for entry in entries {
            switch entry {
            case .row(let row):
                // Rebindable commands take their key from the settings model
                // (override ?? shipped default). Everything else keeps the key
                // written at the call site.
                let binding = row.actionId.map { YgbxSettingsModel.shared.shortcuts.binding(for: $0) }
                let item = NSMenuItem(
                    title: row.title,
                    action: row.selector,
                    keyEquivalent: binding?.menuKeyEquivalent ?? row.key
                )
                item.keyEquivalentModifierMask = binding?.eventFlags ?? row.modifiers
                item.target = row.target
                item.tag = row.tag
                menu.addItem(item)
            case .separator:
                menu.addItem(.separator())
            case .sub(let nested):
                menu.addItem(submenu(nested))
            }
        }
        return menu
    }

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        // AppKit's menu bar renders the menu item's own title — submenu.title
        // isn't used as a fallback. An empty title degrades to "NSMenuItem"
        // in the bar, so copy the submenu's title across.
        let item = NSMenuItem()
        item.title = menu.title
        item.submenu = menu
        return item
    }

    // MARK: - Menu actions

    @objc private func handleNewWindow() {
        // ⌘⇧N is already in-app, but the Dock-tile "New Window" can fire while
        // ygbx is in the background — without activating, the new window opens
        // behind whatever app is frontmost.
        NSApp.activate(ignoringOtherApps: true)
        revealHiddenWindow()
        addWindow()
    }

    /// ⇧⌘L — open the folder launch list for the current folder (the list-form
    /// sibling of the `+` wheel). Falls back to the active / first folder when
    /// nothing is focused so the shortcut never silently does nothing.
    @objc private func handleNewTaskList() {
        revealHiddenWindow()
        guard let store = activeStore else { return }
        if FolderPlusLaunchListPresenter.shared.isOpen {
            FolderPlusLaunchListPresenter.shared.dismiss()
            return
        }
        if !FolderPlusLaunchListPresenter.shared.openCurrent(store: store),
           let workspace = store.active ?? store.workspaces.first {
            FolderPlusLaunchListPresenter.shared.open(workspace: workspace, store: store)
        }
    }

    /// ⇧⌘K — open the new-task wheel (Terminal fixed at 12 o'clock, frequent
    /// agents around it, "More" for the rest). Picking a sector creates a task
    /// in the current folder; ⌘N / ⌘T remain deterministic direct creates.
    @objc private func handleNewTaskWheel() {
        revealHiddenWindow()
        guard let store = activeStore else { return }
        if LaunchWheelPresenter.shared.isOpen {
            LaunchWheelPresenter.shared.dismiss()
        } else {
            LaunchWheelPresenter.shared.open(store: store)
        }
    }

    @objc private func handleNewTask() {
        revealHiddenWindow()
        guard let store = activeStore, let workspace = store.active else { return }
        // ⌘N / ⌘T are deterministic: always create a task, never a picker.
        // The shipped default is a plain Terminal task; the user can point
        // this at an agent in Settings → Startup. The new task is a PEER
        // block (no parent), so the sidebar adds a row at project level
        // rather than indenting it under whatever was focused; ⌘D is the
        // "split a side task" gesture.
        let template = AgentTemplate.newTaskTemplate(model: YgbxSettingsModel.shared)
        store.addMainTask(in: workspace, template: template)
    }

    /// ⌘N — "new", resolved against what is actually on screen.
    ///
    /// With a project open, ⌘N is the same gesture ⌘T already is: a new task
    /// in the current project. That task is a plain Terminal one by default
    /// (adjustable in Settings → Startup) — never a `+` popover and never an
    /// implicit dsh-tui. That is what the key means to anyone coming from a
    /// terminal (⌘N = create something here), and it is the reason the old
    /// mapping — ⌘N = "another workspace inheriting this directory" — read
    /// as a bug: it asked for a folder while the user had already picked one,
    /// and `addWorkspace`'s per-directory dedupe then turned the answer into a
    /// no-op.
    ///
    /// With no project open there is nothing to add a task to, so ⌘N falls
    /// back to the folder picker — which is how a project comes into
    /// existence in the first place (a project IS a folder). `menuNeedsUpdate`
    /// retitles the row to match, so the menu never promises the wrong thing.
    @objc private func handleNewInContext() {
        guard activeStore?.active != nil else {
            handleOpenFolder()
            return
        }
        handleNewTask()
    }

    /// File menu / command palette: the store parks the request and reveals
    /// a hidden sidebar; the animation wrap keeps the reveal from snapping
    /// (matches the palette's worktree-create routing).
    @objc private func handleNewSSHWorkspace() {
        revealHiddenWindow()
        guard let store = activeStore else { return }
        withAnimation(Theme.chromeTransition) {
            store.requestCreateSSHWorkspace()
        }
    }

    /// Rebuilt on every submenu open — folders that vanished from disk are
    /// filtered by `existing`, and duplicate folder names fall back to the
    /// abbreviated path so two repos both named `app` stay tellable apart.
    private func rebuildOpenRecentMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let folders = RecentFolders.shared.existing
        let nameCounts = Dictionary(grouping: folders, by: \.lastPathComponent).mapValues(\.count)
        for url in folders {
            let abbreviated = (url.path as NSString).abbreviatingWithTildeInPath
            let title = nameCounts[url.lastPathComponent, default: 0] > 1 ? abbreviated : url.lastPathComponent
            let item = NSMenuItem(title: title, action: #selector(handleOpenRecentFolder(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url.path
            item.toolTip = abbreviated
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !folders.isEmpty { menu.addItem(.separator()) }
        // macOS convention: Clear Menu is always present, disabled when
        // there's nothing to clear (nil action → auto-disabled). Enabled off
        // the RAW list, not the disk-filtered `folders`: when every recorded
        // dir is deleted/unmounted the menu shows empty, but the hidden
        // entries still hold list slots — Clear must stay reachable (Codex).
        let clear = NSMenuItem(
            title: String(localized: "Clear Menu", bundle: .ygbxResources),
            action: RecentFolders.shared.paths.isEmpty ? nil : #selector(handleClearRecentFolders),
            keyEquivalent: ""
        )
        clear.target = self
        menu.addItem(clear)
    }

    /// One seam for both open-recent entry points (menu item + ⌘P palette)
    /// so a future behavior change — say, jump to an existing workspace
    /// instead of adding a duplicate — can't land in one and not the other
    /// (the `revealTab` precedent).
    private func openRecentFolder(atPath path: String) {
        revealHiddenWindow()
        activeStore?.addWorkspace(workingDirectory: URL(fileURLWithPath: path, isDirectory: true))
    }

    @objc private func handleOpenRecentFolder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        openRecentFolder(atPath: path)
    }

    @objc private func handleClearRecentFolders() {
        RecentFolders.shared.clear()
    }

    /// Internal (not `private`) so `#selector` in `ContentView` can typecheck.
    /// The runtime dispatch goes through Obj-C selectors either way.
    @objc func handleQuickOpen() {
        revealHiddenWindow()
        // Built fresh every open so a workspace added / tab renamed since
        // the panel was last shown reflects in the index without us
        // tracking invalidations. `toggle` makes ⌘P symmetric — press to
        // open, press again (or Esc) to dismiss.
        CommandPaletteWindowController.shared.toggle(
            items: { [weak self] in
                guard let self else { return [] }
                let projectPath = self.activeStore?.active?.rootDirectory.path
                let cwdPath = self.activeStore?.active?.activeSession?.currentDirectory.path
                return PaletteIndex.build(
                    controllers: self.windowControllers,
                    model: YgbxSettingsModel.shared,
                    recentFolders: RecentFolders.shared.existing,
                    projectPath: projectPath,
                    cwdPath: cwdPath
                )
            },
            anchor: activeController?.window,
            onActivate: { [weak self] item in self?.activate(item) ?? false },
            onManage: { [weak self] in self?.openSettings(category: .commands) }
        )
    }

    /// The commands-only panel (⌘⇧P / sidebar footer): every visible command,
    /// grouped by scope, no jump rows and no 20-row cap.
    @objc func handleShowSavedCommands() {
        revealHiddenWindow()
        let projectPath = activeStore?.active?.rootDirectory.path
        let cwdPath = activeStore?.active?.activeSession?.currentDirectory.path
        let commands = SavedCommandStore.shared.visible(projectPath: projectPath, cwd: cwdPath)
        CommandPaletteWindowController.shared.show(
            items: PaletteIndex.buildCommands(commands, projectPath: projectPath),
            anchor: activeController?.window,
            onActivate: { [weak self] item in self?.activate(item) ?? false },
            onManage: { [weak self] in self?.openSettings(category: .commands) },
            resultLimit: SavedCommandStore.cap,
            emptyMessage: String(
                localized: "No saved commands yet. Save one from a task's right-click menu, the ☆ on the last-command bar, or a ⌘P query that matched nothing.",
                bundle: .ygbxResources
            )
        )
    }

    /// Opens Settings → 常用命令 (sidebar footer / right-click 管理 row).
    @objc func handleManageSavedCommands() {
        openSettings(category: .commands)
    }

    /// File → Saved Commands: one row per visible command, carrying its own
    /// shortcut as the key equivalent. The submenu only appears once the
    /// shelf has at least one command.
    private func savedCommandsMenuEntries() -> [MenuEntry] {
        guard let menu = buildSavedCommandsMenu() else { return [] }
        return [.sub(menu), .separator]
    }

    private func buildSavedCommandsMenu() -> NSMenu? {
        let projectPath = activeStore?.active?.rootDirectory.path
        let cwdPath = activeStore?.active?.activeSession?.currentDirectory.path
        let commands = SavedCommandStore.shared.visible(projectPath: projectPath, cwd: cwdPath)
        guard !commands.isEmpty else { return nil }
        let menu = NSMenu(title: String(localized: "Saved Commands", bundle: .ygbxResources))
        for command in commands {
            let binding = command.shortcutBinding
            let item = NSMenuItem(
                title: command.displayTitle,
                action: #selector(handleRunSavedCommand(_:)),
                keyEquivalent: binding?.menuKeyEquivalent ?? ""
            )
            item.keyEquivalentModifierMask = binding?.eventFlags ?? []
            item.target = self
            item.representedObject = command.id.uuidString
            menu.addItem(item)
        }
        return menu
    }

    /// File → Saved Commands item: same fill-only path as a palette pick.
    @objc private func handleRunSavedCommand(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw),
              let command = SavedCommandStore.shared.commands.first(where: { $0.id == id }) else { return }
        revealHiddenWindow()
        guard let store = activeStore, let workspace = store.active,
              let session = workspace.activeSession else {
            NSSound.beep()
            return
        }
        _ = fillSavedCommand(command, on: session, workspace: workspace, store: store)
    }

    /// Edit menu: shelve the active task's last completed command.
    @objc private func handleSaveLastCommand() {
        guard let store = activeStore,
              let workspace = store.active,
              let session = workspace.activeSession,
              let command = session.saveableCommand else {
            NSSound.beep()
            return
        }
        SavedCommandSheetPresenter.presentSave(
            command: command,
            projectPath: workspace.rootDirectory.path,
            projectTitle: workspace.title
        )
    }

    /// Routes a palette pick to the owning window + workspace. Workspace
    /// and tab picks raise their owning window first so a cross-window
    /// jump lands in front. Agent / preset picks spawn in the *currently*
    /// active workspace (matches the muscle memory of ⌘T).
    ///
    /// Returns false only when the pick had nothing to act on — the palette
    /// stays open and prints the reason instead of vanishing on a no-op.
    @discardableResult
    private func activate(_ item: PaletteItem) -> Bool {
        // Jumps dismiss first, as they did before saved commands existed: the
        // target window must become key before `front`/`revealTab` run. Saved
        // commands stay open on failure so the panel can say why nothing was
        // typed (see `CommandPaletteView.activate`).
        if case .savedCommand = item.kind {
            // keep the panel up until the fill succeeds
        } else {
            CommandPaletteWindowController.shared.dismiss()
        }
        switch item.kind {
        case .workspace(let wsId, let winId):
            guard let target = windowControllers.first(where: { $0.windowId == winId }),
                  let ws = target.store.workspaces.first(where: { $0.id == wsId }) else { return false }
            // Switch before fronting: `front` marks the now-visible task read,
            // and the old workspace's task was never looked at.
            target.store.activateWorkspace(ws)
            if let window = target.window { front(window) }
            return true
        case .tab(let sId, let wsId, let winId):
            // `pane(containingSessionId:)` short-circuits on the first
            // matching pane; the codebase prefers it over `allPanes.first(where:)`
            // for tree walks (per PaneNode.swift doc).
            guard let target = windowControllers.first(where: { $0.windowId == winId }),
                  let ws = target.store.workspaces.first(where: { $0.id == wsId }),
                  let pane = ws.root.pane(containingSessionId: sId),
                  let session = pane.tabs.first(where: { $0.id == sId }) else { return false }
            revealTab(session, in: ws, controller: target)
            return true
        case .createWorktree(let wsId, let winId):
            guard let target = windowControllers.first(where: { $0.windowId == winId }),
                  let ws = target.store.workspaces.first(where: { $0.id == wsId }) else { return false }
            target.store.activateWorkspace(ws)
            if let window = target.window { front(window) }
            // The animation wrap keeps a hidden sidebar's reveal from
            // snapping (same as `handleNewSSHWorkspace`).
            withAnimation(Theme.chromeTransition) {
                target.store.requestCreateWorktree(ws)
            }
            return true
        case .agent(let templateId):
            guard let store = activeStore, let ws = store.active else { return false }
            let template = AgentTemplate.visibleOrdered(model: YgbxSettingsModel.shared)
                .first(where: { $0.id == templateId }) ?? .terminal
            store.addTab(in: ws, template: template)
            return true
        case .createSSHWorkspace:
            handleNewSSHWorkspace()
            return true
        case .openRecentFolder(let path):
            openRecentFolder(atPath: path)
            return true
        case .savedCommand(let id):
            guard let command = SavedCommandStore.shared.commands.first(where: { $0.id == id }),
                  let store = activeStore, let workspace = store.active,
                  let session = workspace.activeSession else { return false }
            return fillSavedCommand(command, on: session, workspace: workspace, store: store)
        case .saveCommandDraft(let text):
            // Async: the palette closes first (this returns true), then the
            // sheet attaches to the main window with the panel already gone.
            let projectPath = activeStore?.active?.rootDirectory.path
            let projectTitle = activeStore?.active?.title
            DispatchQueue.main.async {
                SavedCommandSheetPresenter.presentSave(
                    command: text,
                    projectPath: projectPath,
                    projectTitle: projectTitle
                )
            }
            return true
        case .manageSavedCommands:
            openSettings(category: .commands)
            return true
        }
    }

    /// Saved-command picks stop at the input line: `CommandInsert` types the
    /// text, the user presses Return. Variables get their own small form
    /// first, because a half-substituted command is not the saved command.
    private func fillSavedCommand(
        _ command: SavedCommand, on session: Session, workspace: Workspace, store: WorkspaceStore
    ) -> Bool {
        let (target, isFreshTab) = CommandInsert.placementTarget(
            for: command, session: session, workspace: workspace, store: store
        )
        // 原型 07「运行位置·目录」: a current-split fill lands in the asked-for
        // directory by prefixing `cd '<dir>' && `; a fresh tab is spawned there.
        let prefix = isFreshTab ? nil : CommandInsert.directoryPrefix(
            for: command, on: target, workspace: workspace
        )
        if command.needsFillSheet {
            DispatchQueue.main.async {
                SavedCommandSheetPresenter.presentVariables(command: command) { filled, values in
                    let text = CommandInsert.preparedText(filled, prefix: prefix)
                    guard CommandInsert.deliver(
                        text, values: values, on: target, queueIfNotReady: isFreshTab
                    ) else {
                        NSSound.beep()
                        return
                    }
                    SavedCommandStore.shared.noteUse(id: command.id)
                }
            }
            return true
        }
        guard CommandInsert.fill(
            CommandInsert.preparedText(command.command, prefix: prefix),
            on: target,
            allowingAgentForeground: true,
            queueIfNotReady: isFreshTab
        ) else { return false }
        SavedCommandStore.shared.noteUse(id: command.id)
        return true
    }

    /// Settings editor's 「填入」: same fill-only path as a palette pick, on
    /// the active task.
    @discardableResult
    func fillSavedCommand(_ command: SavedCommand) -> Bool {
        revealHiddenWindow()
        guard let store = activeStore, let workspace = store.active,
              let session = workspace.activeSession else { return false }
        return fillSavedCommand(command, on: session, workspace: workspace, store: store)
    }

    /// 原型 07「▶ 运行」: the explicit run from the saved-command editor.
    /// Variables go through the same fill sheet first; a risky command asks
    /// for confirmation (`ShellCommandRisk` / `ConfirmReplayCommand`); the
    /// shell's finish writes the exit code + duration back to the shelf.
    @discardableResult
    func runSavedCommand(_ command: SavedCommand) -> Bool {
        revealHiddenWindow()
        guard let store = activeStore, let workspace = store.active,
              let session = workspace.activeSession else {
            NSSound.beep()
            return false
        }
        if command.needsFillSheet {
            DispatchQueue.main.async {
                SavedCommandSheetPresenter.presentVariables(
                    command: command, projectTitle: workspace.title
                ) { _, values in
                    _ = self.executeRunSavedCommand(
                        command, values: values, on: session, workspace: workspace, store: store
                    )
                }
            }
            return true
        }
        return executeRunSavedCommand(
            command, values: [:], on: session, workspace: workspace, store: store
        )
    }

    @discardableResult
    private func executeRunSavedCommand(
        _ command: SavedCommand,
        values: [String: String],
        on session: Session,
        workspace: Workspace,
        store: WorkspaceStore
    ) -> Bool {
        let (target, isFreshTab) = CommandInsert.placementTarget(
            for: command, session: session, workspace: workspace, store: store
        )
        let prefix = isFreshTab ? nil : CommandInsert.directoryPrefix(
            for: command, on: target, workspace: workspace
        )
        let text = CommandInsert.preparedText(command.command, prefix: prefix)
        let launch: @MainActor () -> Void = {
            if !CommandInsert.run(
                text, values: values, on: target, queueIfNotReady: isFreshTab, runId: command.id
            ) {
                NSSound.beep()
            }
        }
        let shown = SavedCommandVariables.fill(text, values: values)
        if let finding = ShellCommandRisk.assess(shown) {
            ConfirmReplayCommand.request(command: shown, finding: finding, onConfirm: launch)
        } else {
            launch()
        }
        return true
    }

    /// ⌘O / File menu: the unified Add Project sheet (open / create / clone),
    /// parked on the store so a hidden sidebar comes back to host it.
    @objc private func handleOpenFolder() {
        revealHiddenWindow()
        guard let store = activeStore else { return }
        withAnimation(Theme.chromeTransition) {
            store.requestAddProject()
        }
    }

    /// An auxiliary window (floating panel, sheet, open panel) owns its own
    /// ⌘W: dismiss it rather than closing a terminal task hidden behind it.
    /// Floating panels dismiss via their controllers (`orderOut`, not close);
    /// sheets cancel through their owning UI (open panel directly, sidebar
    /// sheets via the store signal — their `@State` lives in `SidebarView`).
    /// Returns true when the key window was auxiliary and got dismissed.
    @discardableResult
    private func dismissKeyAuxiliaryWindow() -> Bool {
        guard let aux = keyAuxiliaryWindow else { return false }
        if let panel = aux.windowController as? DismissablePanel {
            panel.dismiss()
        } else if let panel = aux as? NSSavePanel {
            panel.cancel(nil)
        } else if let parent = aux.sheetParent,
                  let controller = controller(for: parent) {
            controller.store.requestDismissActiveSheet()
        } else if aux.styleMask.contains(.closable) {
            aux.performClose(nil)
        }
        return true
    }

    /// ⌘W never drops the focused TASK outright: it routes through the same
    /// `ConfirmCloseTab` path as the tab's ✕ and right-click Close, which
    /// asks first and — on agree — ARCHIVES a task with real content (its
    /// record moves to 已归档, resumable later). An empty task is removed
    /// immediately without a confirmation or archive record. A tab in a pane
    /// showing several tabs is a plain tab close — no sheet and no archive
    /// record, since the block stays. A running meaningful task or the
    /// folder's last task keeps its confirmation. The red traffic
    /// light / the unbound Close Window menu row remain the explicit "close
    /// the window" gestures.
    @objc private func handleCloseTask() {
        if dismissKeyAuxiliaryWindow() { return }
        guard let store = activeStore,
              let workspace = store.active,
              let session = workspace.activeSession else { return }
        ConfirmCloseTab.request(
            session,
            in: workspace,
            store: store,
            anchorWindow: activeController?.window
        )
    }

    /// The menu-only Close Window row (no key equivalent): AppKit's own
    /// window path. `windowShouldClose` hides the last window with its
    /// sessions intact, and really closes one of several.
    @objc private func handleCloseWindow() {
        if dismissKeyAuxiliaryWindow() { return }
        activeController?.window?.performClose(nil)
    }

    @objc private func handleReopenClosedTab() {
        activeStore?.reopenLastClosedTab()
    }

    @objc private func handleNextTab() {
        guard let store = activeStore, let workspace = store.active else { return }
        store.cycleTab(in: workspace, direction: 1)
    }

    @objc private func handlePreviousTab() {
        guard let store = activeStore, let workspace = store.active else { return }
        store.cycleTab(in: workspace, direction: -1)
    }

    @objc private func handleSplitRight() {
        guard let store = activeStore, let workspace = store.active,
              let pane = workspace.activePane else { return }
        store.splitPane(pane, orientation: .horizontal, in: workspace)
    }

    @objc private func handleSplitDown() {
        guard let store = activeStore, let workspace = store.active,
              let pane = workspace.activePane else { return }
        store.splitPane(pane, orientation: .vertical, in: workspace)
    }

    @objc private func handleToggleZoom() {
        guard let store = activeStore, let workspace = store.active else { return }
        // `withAnimation` (matching `handleToggleSidebar`) propagates the
        // transaction to *every* view change triggered by the mutation —
        // SplitContainer's fraction/offset morph AND the outer
        // PaneStatusBar visibility transition both animate together.
        withAnimation(Theme.chromeTransition) {
            store.toggleZoom(in: workspace)
        }
    }

    @objc private func handleFocusNextPane() {
        cyclePaneFocus(forward: true)
    }

    @objc private func handleFocusPreviousPane() {
        cyclePaneFocus(forward: false)
    }

    @objc private func handleFocusPaneInDirection(_ sender: NSMenuItem) {
        guard let direction = MenuTag.direction(from: sender.tag),
              let store = activeStore, let workspace = store.active else { return }
        store.focusPane(toward: direction, in: workspace)
    }

    @objc private func handleMoveDivider(_ sender: NSMenuItem) {
        guard let direction = MenuTag.direction(from: sender.tag),
              let store = activeStore, let workspace = store.active else { return }
        store.moveDivider(toward: direction, in: workspace)
    }

    @objc private func handleNextWorkspace() {
        activeStore?.cycleWorkspace(direction: 1)
    }

    @objc private func handlePreviousWorkspace() {
        activeStore?.cycleWorkspace(direction: -1)
    }

    private func cyclePaneFocus(forward: Bool) {
        guard let store = activeStore, let workspace = store.active else { return }
        let panes = workspace.root.allPanes
        guard panes.count > 1 else { return }
        let currentId = workspace.activePaneId ?? panes.first?.id
        let idx = panes.firstIndex(where: { $0.id == currentId }) ?? 0
        store.focusPane(panes[panes.cyclicIndex(from: idx, step: forward ? 1 : -1)], in: workspace)
    }

    @objc private func handleCloseWorkspace() {
        guard keyAuxiliaryWindow == nil else { return }
        guard let store = activeStore, let workspace = store.active else { return }
        store.requestCloseWorkspace(workspace)
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        // Hidden NSMenuItems don't fire their keyEquivalents — pressing ⌘5
        // with 3 tabs is a no-op, matching what the menu shows.
        let store = activeStore
        let tabCount = store?.active?.activePane?.tabs.count ?? 0
        let workspaceCount = store?.workspaces.count ?? 0
        for item in menu.items {
            if item.tag == MenuTag.newInContext {
                // ⌘N means two different things depending on whether a
                // project is open; the row says which one it will do.
                item.title = store?.active == nil
                    ? String(localized: "New Project…", bundle: .ygbxResources)
                    : String(localized: "New Task", bundle: .ygbxResources)
            } else if item.tag == MenuTag.findInContext {
                // ⌘F is 终端内查找 until the sidebar has the keyboard; then it
                // searches the folder you are in. The row has to say which.
                let sidebarHasKeyboard = store.map(sidebarOwnsKeyboard) ?? false
                item.title = sidebarHasKeyboard
                    ? String(localized: "Find in This Folder", bundle: .ygbxResources)
                    : String(localized: "Find…", bundle: .ygbxResources)
            } else if item.tag == MenuTag.lastTab {
                // Redundant with Tab 1 until there's a second tab.
                item.isHidden = tabCount < 2
            } else if MenuTag.tabRange.contains(item.tag) {
                item.isHidden = item.tag > tabCount
            } else if MenuTag.workspaceRange.contains(item.tag) {
                item.isHidden = MenuTag.workspaceIndex(from: item.tag) >= workspaceCount
            }
        }
    }

    /// App-scoped File/Window actions remain available while Settings or
    /// another auxiliary window is key. Terminal-scoped actions do not: a
    /// shortcut pressed in Settings must never mutate the last terminal
    /// window hidden behind it. AppKit asks this for both menu display and
    /// key-equivalent routing, which keeps the responder boundary in one
    /// native validation hook instead of duplicating guards in every action.
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let terminalWindowIsKey = keyAuxiliaryWindow == nil

        if menuItemMatches(menuItem, #selector(handleCloseWindow)) {
            if let auxiliary = keyAuxiliaryWindow {
                return auxiliary.windowController is DismissablePanel
                    || auxiliary is NSSavePanel
                    || auxiliary.sheetParent != nil
                    || auxiliary.styleMask.contains(.closable)
            }
            // An empty terminal window is still a window worth closing;
            // the menu row (no key) no longer depends on a live tab.
            return activeController?.window != nil
        }

        if menuItemMatches(menuItem, #selector(handleCloseTask)) {
            // A sheet/panel owns ⌘W while it is key — the same auxiliary
            // guard as Close Window. Otherwise a task must exist to close.
            if let auxiliary = keyAuxiliaryWindow {
                return auxiliary.windowController is DismissablePanel
                    || auxiliary is NSSavePanel
                    || auxiliary.sheetParent != nil
                    || auxiliary.styleMask.contains(.closable)
            }
            return terminalWindowIsKey && activeStore?.active?.activeSession != nil
        }

        // ⌘F is enabled for either meaning: a terminal tab to search, or the
        // sidebar holding the keyboard with a folder to search.
        if menuItemMatches(menuItem, #selector(handleFind)) {
            guard terminalWindowIsKey else { return false }
            if let store = activeStore, sidebarOwnsKeyboard(store) { return true }
            return activeStore?.active?.activeSession != nil
        }

        if menuItemMatches(menuItem, #selector(handleSearchAllFolders)) {
            return terminalWindowIsKey && activeStore?.active != nil
        }

        if menuItemMatches(
            menuItem,
            #selector(handleFindNext),
            #selector(handleFindPrevious),
            #selector(handleComposePrompt),
            #selector(handleRenameTab),
            #selector(handleIncreaseFontSize),
            #selector(handleDecreaseFontSize),
            #selector(handleResetFontSize),
            #selector(handleClearScrollback),
            #selector(handleJumpToPreviousPrompt),
            #selector(handleJumpToNextPrompt)
        ) {
            return terminalWindowIsKey && activeStore?.active?.activeSession != nil
        }

        if menuItemMatches(
            menuItem,
            #selector(handleSplitRight),
            #selector(handleSplitDown)
        ) {
            return terminalWindowIsKey && activeStore?.active?.activePane != nil
        }

        if menuItemMatches(menuItem, #selector(handleToggleZoom)) {
            return terminalWindowIsKey && (activeStore?.active?.canZoom ?? false)
        }

        if menuItemMatches(
            menuItem,
            #selector(handleFocusPreviousPane),
            #selector(handleFocusNextPane),
            #selector(handleFocusPaneInDirection(_:))
        ) {
            return terminalWindowIsKey
                && (activeStore?.active?.root.hasMultiplePanes ?? false)
        }

        if menuItemMatches(menuItem, #selector(handleMoveDivider(_:))) {
            guard let workspace = activeStore?.active else { return false }
            return terminalWindowIsKey
                && workspace.root.hasMultiplePanes
                && workspace.zoomedPaneId == nil
        }

        if menuItemMatches(
            menuItem,
            #selector(handlePreviousWorkspace),
            #selector(handleNextWorkspace)
        ) {
            return terminalWindowIsKey && (activeStore?.workspaces.count ?? 0) > 1
        }

        if menuItemMatches(
            menuItem,
            #selector(handleNextTab),
            #selector(handlePreviousTab)
        ) {
            return terminalWindowIsKey
                && (activeStore?.active?.activePane?.tabs.count ?? 0) > 1
        }

        if menuItemMatches(menuItem, #selector(handleSwitchTab(_:))) {
            let count = activeStore?.active?.activePane?.tabs.count ?? 0
            return terminalWindowIsKey && MenuTag.tabIndex(from: menuItem.tag, tabCount: count) != nil
        }

        if menuItemMatches(menuItem, #selector(handleSwitchWorkspace(_:))) {
            let index = MenuTag.workspaceIndex(from: menuItem.tag)
            let count = activeStore?.workspaces.count ?? 0
            return terminalWindowIsKey && index >= 0 && index < count
        }

        // ⌘N is only "task N of the folder you are in" while that row exists;
        // a digit with no row must do nothing rather than jump somewhere
        // arbitrary.
        if menuItemMatches(menuItem, #selector(handleSwitchSidebarTask(_:))) {
            guard terminalWindowIsKey,
                  let store = activeStore,
                  let workspace = store.active else { return false }
            let index = MenuTag.taskIndex(from: menuItem.tag)
            return SidebarKeyHints.shared.sessionId(ordinal: index + 1, in: workspace.id) != nil
        }

        if menuItemMatches(menuItem, #selector(handleSwitchSidebarFolder(_:))) {
            guard terminalWindowIsKey, let store = activeStore else { return false }
            let index = MenuTag.folderIndex(from: menuItem.tag)
            let count = store.projectGroups().ordered.count
            return index >= 0 && index < count
        }

        if menuItemMatches(
            menuItem,
            #selector(handleToggleSidebar),
            #selector(handleToggleProjectFiles),
            #selector(handleCloseWorkspace),
            #selector(handleRenameWorkspace),
            #selector(handleSwitchLastTask),
            #selector(handleNextAttentionTask)
        ) {
            return terminalWindowIsKey && activeStore?.active != nil
        }

        if menuItemMatches(menuItem, #selector(handleReopenClosedTab)) {
            return terminalWindowIsKey && (activeStore?.canReopenClosedTab ?? false)
        }

        if menuItemMatches(menuItem, #selector(handleRunSavedCommand(_:))) {
            // Same terminal-scoped rule as the other task actions: a saved
            // command's shortcut must not fill a terminal hidden behind
            // Settings or another auxiliary window.
            return terminalWindowIsKey && activeStore?.active != nil
        }

        #if DEBUG
        if menuItemMatches(menuItem, #selector(handleCycleActivity)) {
            return terminalWindowIsKey && activeStore?.active?.activeSession != nil
        }
        #endif

        return true
    }

    private func menuItemMatches(_ item: NSMenuItem, _ selectors: Selector...) -> Bool {
        guard let action = item.action else { return false }
        return selectors.contains(action)
    }

    @objc private func handleIncreaseFontSize() {
        activeStore?.active?.activeSession?.engine.performAction("increase_font_size:1")
    }

    @objc private func handleDecreaseFontSize() {
        activeStore?.active?.activeSession?.engine.performAction("decrease_font_size:1")
    }

    @objc private func handleResetFontSize() {
        activeStore?.active?.activeSession?.engine.performAction("reset_font_size")
    }

    @objc private func handleClearScrollback() {
        activeStore?.active?.activeSession?.engine.performAction("clear_screen")
    }

    @objc private func handleJumpToPreviousPrompt() {
        activeStore?.active?.activeSession?.engine.performAction("jump_to_prompt:-1")
    }

    @objc private func handleJumpToNextPrompt() {
        activeStore?.active?.activeSession?.engine.performAction("jump_to_prompt:1")
    }

    @objc private func handleToggleSidebar() {
        guard let store = activeStore else { return }
        withAnimation(Theme.chromeTransition) {
            store.setSidebarMode(store.sidebarMode.next)
        }
    }

    /// ⌃⌘E — the keyboard twin of the sidebar folder brick: opens the center
    /// Files / Git tab view at the anchored folder, or returns to the
    /// terminal when it is up (`WorkspaceStore.toggleFilesPanel()`).
    @objc private func handleToggleProjectFiles() {
        guard let store = activeStore else { return }
        withAnimation(Theme.chromeTransition) {
            store.toggleFilesPanel()
        }
    }

    /// ⌘⇧M — shows / hides the title-bar performance readout. Sampling and
    /// the perf log keep running; only the readout visibility changes.
    @objc private func handleTogglePerfReadout() {
        YgbxSettingsModel.shared.togglePerfReadout()
    }

    /// Top-strip gauge button: opens / closes the performance panel anchored
    /// to the active window's top-right corner.
    @objc func handleShowPerfPanel() {
        revealHiddenWindow()
        PerfPanelWindowController.shared.toggle(anchor: activeController?.window)
    }

    /// Settings wrote a new binding. The menu bar is the only place a key
    /// equivalent lives, so rebuilding it is the whole update.
    @objc private func handleShortcutsChanged() {
        installMainMenu()
    }

    /// 回到当前任务 (⌘L): the sidebar expands, scrolls and flashes the active
    /// task. The store parks the request because the scroll view belongs to
    /// `SidebarView`; a hidden sidebar is revealed before it can consume it.
    @objc private func handleLocateCurrentTask() {
        guard let store = activeStore else { return }
        withAnimation(Theme.chromeTransition) {
            store.requestLocateActiveTask()
        }
    }

    // MARK: - Task switching (MRU / attention)

    /// Every live task across every window, in the switcher's stable order.
    private func taskSwitchEntries() -> [TaskSwitchEntry] {
        let windows = windowControllers
            .filter { !$0.store.isTerminated }
            .map { TaskSwitchIndex.WindowTasks(windowId: $0.windowId, store: $0.store) }
        return TaskSwitchIndex.entries(
            windows: windows,
            currentSessionId: activeStore?.active?.activeSession?.id
        )
    }

    /// ⌥⌘P — open the task switcher panel (MRU order, current task pinned,
    /// previous task preselected). Pressing the shortcut again while the
    /// panel is up advances the selection instead of closing it.
    @objc private func handleShowTaskSwitcher() {
        if CommandPaletteWindowController.shared.isTaskSwitcherVisible {
            CommandPaletteWindowController.shared.advanceTaskSelection()
            return
        }
        revealHiddenWindow()
        let entries = TaskSwitchIndex.mruOrdered(taskSwitchEntries())
        guard !entries.isEmpty else { return }
        let items = TaskSwitchIndex.paletteItems(from: entries)
        CommandPaletteWindowController.shared.showTaskSwitcher(
            items: items,
            anchor: activeController?.window,
            initialSelection: entries.count > 1 ? 1 : 0,
            onActivate: { [weak self] item in
                CommandPaletteWindowController.shared.dismiss()
                guard let sessionId = TaskSwitchIndex.sessionId(from: item) else { return true }
                self?.activateTask(sessionId: sessionId)
                return true
            }
        )
    }

    /// ⌥⌘` — jump straight back to the task the user was on before this one.
    /// Repeated presses ping-pong between the two most recent tasks because
    /// each switch puts the target back on top of the MRU.
    @objc private func handleSwitchLastTask() {
        let entries = taskSwitchEntries()
        guard let target = TaskSwitchIndex.previousTask(
            in: entries,
            currentSessionId: activeStore?.active?.activeSession?.id
        ) else { return }
        activateTask(sessionId: target.id)
    }

    /// ⌥⌘N — jump to the next task that wants the user, walking
    /// attention → unread → failed → running and skipping quiet tasks.
    @objc private func handleNextAttentionTask() {
        let entries = taskSwitchEntries()
        guard let target = TaskSwitchIndex.nextAttention(
            in: entries,
            currentSessionId: activeStore?.active?.activeSession?.id
        ) else { return }
        activateTask(sessionId: target.id)
    }

    /// Shared activation seam for the task switcher: raise the owning
    /// window, run the same `focusTask` a sidebar click runs (files panel
    /// follow, unread cleared, pane/tab focused), then park a locate request
    /// so the sidebar expands and scrolls the current row into view.
    @discardableResult
    private func activateTask(sessionId: UUID) -> Bool {
        guard let location = dockTabLocation(for: sessionId) else { return false }
        CommandPaletteWindowController.shared.dismiss()
        // Focus the target task before fronting the window: `front` clears
        // unread for whichever task is active in the newly key window, so the
        // task must already be the target — otherwise jumping windows would
        // silently mark the window's old task read.
        location.controller.store.focusTask(location.session, in: location.workspace)
        if let window = location.controller.window { front(window) }
        withAnimation(Theme.chromeTransition) {
            location.controller.store.requestLocateActiveTask()
        }
        return true
    }

    /// ⌘F — context dependent, like ⌘N.
    ///
    /// With the sidebar holding the keyboard (a row or the field was just
    /// clicked) it searches *this folder*: a source list's "find" means "in
    /// here". Anywhere else it keeps its old meaning, the terminal's own
    /// search bar, because a terminal without ⌘F find would be a regression.
    @objc private func handleFind() {
        if let store = activeStore, sidebarOwnsKeyboard(store) {
            // No folder open yet: nothing to scope to, so fall back to the
            // whole-list search rather than doing nothing.
            if store.currentSearchFolderId == nil {
                store.beginGlobalSearch()
            } else {
                store.beginCurrentFolderSearch()
            }
            return
        }
        guard let session = activeStore?.active?.activeSession else { return }
        // ⌘F is a toggle on the active tab. Search state is per-session, so
        // ⌘F in pane A doesn't affect pane B's open search bar — both can
        // be active simultaneously, each with their own needle / count.
        if session.searchActive {
            session.engine.performAction("end_search")
        } else {
            session.engine.performAction("start_search")
        }
    }

    /// ⌘⇧F — search every folder. Free key before this feature: the
    /// prototype's 文件面板 toggle was never wired in the app.
    @objc private func handleSearchAllFolders() {
        activeStore?.beginGlobalSearch()
    }

    /// Who owns the keyboard right now. `sidebarSearchFocused` covers the field
    /// being edited; `SidebarFocus` covers a row click, which does not move
    /// AppKit's first responder away from the terminal.
    private func sidebarOwnsKeyboard(_ store: WorkspaceStore) -> Bool {
        store.sidebarSearchFocused || SidebarFocus.shared.isFocused
    }

    // MARK: - 侧栏搜索结果键盘导航

    /// ↑↓ walks a narrowed result list. Nothing else.
    ///
    /// Search has exactly one doorway: the search field. A printable key typed
    /// with the sidebar focused is *not* a search trigger any more — it falls
    /// through to whatever AppKit has as first responder, so a stray keystroke
    /// can never silently open a query. See `SidebarHeader` for the field's own
    /// `⌘F` / `⌘⇧F` entry points.
    private func installSidebarSearchArrowNavigation() {
        guard sidebarSearchArrowMonitor == nil else { return }
        sidebarSearchArrowMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleSidebarSearchArrow(event)
        }
    }

    private func handleSidebarSearchArrow(_ event: NSEvent) -> NSEvent? {
        guard SidebarFocus.shared.isFocused,
              let window = NSApp.keyWindow,
              controller(for: window) != nil,
              let store = activeStore
        else { return event }

        // A form is up (a sheet on this window): the arrows belong to its
        // fields, where they move a caret.
        guard window.attachedSheet == nil else { return event }

        // ↑↓ walks the results — whether the field is focused or the user just
        // clicked a row, as long as the list is narrowed. Bare arrows only:
        // ⌘↑ / ⌥↑ belong to the terminal and the panes. Not from inside another
        // text control though (the composer, a sheet's field): there the arrows
        // move a caret, and swallowing them would make that field feel broken.
        let inOtherTextControl = window.firstResponder is NSTextView && !store.sidebarSearchFocused
        guard store.isSidebarNarrowing,
              !inOtherTextControl,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let step = Self.searchCursorStep(for: event.keyCode)
        else { return event }

        store.moveSidebarSearchSelection(by: step)
        return nil
    }

    /// ↑ = -1, ↓ = +1 — the search cursor's direction, matching the list's own
    /// top-to-bottom order.
    private static func searchCursorStep(for keyCode: UInt16) -> Int? {
        switch keyCode {
        case 126: return -1
        case 125: return 1
        default: return nil
        }
    }

    @objc private func handleComposePrompt() {
        guard let session = activeStore?.active?.activeSession else { return }
        // ⌘L toggles the composer on the active tab. Per-session, like search.
        session.composerActive.toggle()
    }

    /// ⌘⇧C — capture the terminal's current selection into the quote tray and
    /// open the composer so the note has somewhere to go. When the focused
    /// program captures the mouse (Claude Code, vim, htop) there is no
    /// selection to read; quote the recent screenful instead of beeping.
    @objc private func handleQuoteSelection() {
        guard let session = activeStore?.active?.activeSession else { return }
        if let text = session.engine.readSelection(), !text.isEmpty {
            QuoteService.shared.addQuote(session: session, text: text)
            session.engine.clearSelection()
        } else {
            QuoteService.shared.addRecentOutput(session: session, fromFallback: true)
        }
        session.selectionAnchor = nil
    }

    @objc private func handleFindNext() {
        activeStore?.active?.activeSession?.engine.performAction("navigate_search:next")
    }

    @objc private func handleFindPrevious() {
        activeStore?.active?.activeSession?.engine.performAction("navigate_search:previous")
    }

    @objc private func handleRenameTab() {
        activeStore?.requestRenameActiveTab()
    }

    @objc private func handleRenameWorkspace() {
        activeStore?.requestRenameActiveWorkspace()
    }

    @objc private func handleAbout() {
        AboutWindowController.shared.show()
    }

    @objc private func handleOpenIssues() {
        NSWorkspace.shared.open(YgbxApp.issuesURL)
    }

    @objc private func handleOpenRepo() {
        NSWorkspace.shared.open(YgbxApp.repositoryURL)
    }

    @objc private func handleCheckForUpdates(_ sender: NSMenuItem) {
        updateController.checkForUpdates()
    }

    @objc private func handleOpenSettings() {
        openSettings(category: nil)
    }

    /// Opens Settings, optionally landing on a category. The palette's
    /// 「管理常用命令…」 row and the sidebar footer both use this so the click
    /// does not just open Settings on whatever tab was last visited.
    func openSettings(category: SettingsCategory?) {
        // Pass a live resolver, not a snapshot — the Settings window is a
        // singleton that outlives any one window; a captured store would
        // dangle once its window closed.
        YgbxSettingsWindowController.show(
            storeProvider: { [weak self] in self?.activeStore },
            category: category
        )
    }

    private func openYgbxFromMenuBar() {
        NSApp.activate(ignoringOtherApps: true)
        if revealHiddenWindow() { return }
        guard let window = activeController?.window else { return }
        front(window)
    }

    @objc private func handleCenterWindow() {
        // NSWindow.center() takes no sender arg, so it can't be a direct
        // first-responder selector — wrap it.
        NSApp.keyWindow?.center()
    }

    @objc private func handleSwitchTab(_ sender: NSMenuItem) {
        guard let store = activeStore, let workspace = store.active,
              let pane = workspace.activePane,
              let index = MenuTag.tabIndex(from: sender.tag, tabCount: pane.tabs.count)
        else { return }
        store.activateTab(pane.tabs[index], in: workspace)
    }

    @objc private func handleSwitchWorkspace(_ sender: NSMenuItem) {
        let index = MenuTag.workspaceIndex(from: sender.tag)
        guard let store = activeStore,
              index >= 0, index < store.workspaces.count else { return }
        store.activateWorkspace(store.workspaces[index])
    }

    /// ⌘1…⌘9 — the Nth *visible* row of the folder you are in.
    ///
    /// The list comes from `SidebarKeyHints`, which `TaskTreeView` fills with
    /// exactly what it draws: rows folded behind 更多 N or a collapsed parent
    /// are absent, so a digit can never jump into something the sidebar is
    /// hiding. The chip on the row and this lookup read the same array.
    @objc private func handleSwitchSidebarTask(_ sender: NSMenuItem) {
        let index = MenuTag.taskIndex(from: sender.tag)
        guard index >= 0,
              let store = activeStore,
              let workspace = store.active,
              let sessionId = SidebarKeyHints.shared.sessionId(ordinal: index + 1, in: workspace.id),
              let row = workspace.taskRows.first(where: { $0.id == sessionId })
        else { return }
        store.focusTask(row.session, in: workspace)
        SidebarKeyHints.shared.hide()
    }

    /// ⌥⌘1…⌥⌘9 — the Nth entry in the sidebar's own order (已置顶 first, then
    /// 全部项目), shared by real folders and aggregate virtual workspace
    /// folders. Letters were the first idea and ⌘⇧ the second; ⌘A / ⌘C are 全选
    /// and 复制, and ⌘⇧3/4/5 belong to macOS's screenshot shortcuts, so the
    /// only combination left that is free and reaches the app is ⌥⌘`digit`.
    @objc private func handleSwitchSidebarFolder(_ sender: NSMenuItem) {
        let index = MenuTag.folderIndex(from: sender.tag)
        guard index >= 0, let store = activeStore else { return }
        // Same scope as the list: while a folder-scoped search is up, ⌥⌘1 is
        // that folder (the only row on screen), not whatever global row 1 is.
        let groups = store.projectGroups()
        let ordered = groups.ordered
        guard index >= 0, index < ordered.count else { return }
        switch ordered[index] {
        case .workspace(_, let workspace):
            store.activateWorkspace(workspace)
        case .virtualWorkspace(let group):
            store.toggleVirtualWorkspaceCollapsed(group.id)
        }
        SidebarKeyHints.shared.hide()
    }

    #if DEBUG
    /// Cycles through every dot state in precedence order: idle → running
    /// → failure → attention → idle. Used to preview the dot palette without
    /// running real agents / commands.
    @objc private func handleCycleActivity() {
        guard let session = activeStore?.active?.activeSession else { return }
        let isFailure = session.lastCommandExit.map { $0 != 0 } ?? false
        switch (session.activityState, isFailure) {
        case (.idle, false):
            session.activityState = .running
        case (.running, _):
            session.activityState = .idle
            session.lastCommandExit = 1
            session.lastCommandDuration = 0.42
        case (.idle, true):
            session.activityState = .attention
        case (.attention, _):
            session.activityState = .idle
            session.lastCommandExit = nil
            session.lastCommandDuration = nil
        }
    }
    #endif
}

/// Read bookkeeping shared by foreground activation (`didBecomeActive`) and
/// explicit window fronting (`front(_:)`). Both retire the notification bell
/// for the visible tab; only fronting / an explicit task switch retires its
/// unread results, so clicking the menu-bar status item can show what is
/// waiting without immediately erasing it.
@MainActor
func applyForegroundReadPolicy(
    to store: WorkspaceStore,
    session: Session,
    clearsUnreadResults: Bool
) {
    NotificationInbox.shared.markRead(forSession: session.id)
    if clearsUnreadResults {
        store.markUnreadSeen(for: session)
    }
}

/// Dedicated delegate for File → Open Recent. A separate object — not
/// `AppDelegate` — on purpose: (1) `menuHasKeyEquivalent` returning false
/// exempts this menu from AppKit's key-equivalent scan, which otherwise
/// calls `menuNeedsUpdate` on EVERY ⌘-keypress (hot in a terminal app) and
/// would re-stat every recent path + fetch its folder icon per keystroke;
/// (2) implementing that method on `AppDelegate` would also divert the View
/// menu, whose ⌘1-9 hidden-item gating depends on the `menuNeedsUpdate`
/// populate path.
private final class OpenRecentMenuDelegate: NSObject, NSMenuDelegate {
    var rebuild: (NSMenu) -> Void = { _ in }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    func menuHasKeyEquivalent(
        _ menu: NSMenu,
        for event: NSEvent,
        target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
        action: UnsafeMutablePointer<Selector?>
    ) -> Bool {
        false // recent items never carry key equivalents
    }
}
