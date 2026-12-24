import AppKit
import SwiftUI

/// Width contract shared by SwiftUI content and the AppKit window boundary.
/// Sidebar views own their concrete widths; this policy adds the visible
/// pieces and reserves a genuinely usable terminal column between them.
@MainActor
enum YgbxWindowLayout {
    /// Smallest width that keeps the fixed top-chrome controls plus the 28pt
    /// search trigger and its 15pt safety gap on both sides.
    static let minimumChromeWidth: CGFloat = 301
    /// Keeps one terminal useful at the narrowest supported window size while
    /// still leaving the status bar enough room to wrap inside its own pane.
    static let minimumTerminalWidth: CGFloat = 200
    static let separatorWidth: CGFloat = 1

    /// Width required by the current pane tree. Side-by-side children both
    /// need a full pane and a divider, while stacked children reuse the same
    /// horizontal span. This mirrors `SplitContainer`'s rendering recursion.
    static func minimumTerminalTreeWidth(for node: PaneNode?) -> CGFloat {
        guard let node else { return minimumTerminalWidth }
        switch node.content {
        case .pane:
            return minimumTerminalWidth
        case .split(let orientation, let first, let second, _):
            let firstWidth = minimumTerminalTreeWidth(for: first)
            let secondWidth = minimumTerminalTreeWidth(for: second)
            switch orientation {
            case .horizontal:
                return firstWidth + separatorWidth + secondWidth
            case .vertical:
                return max(firstWidth, secondWidth)
            }
        }
    }

    /// Rebalances only horizontal splits on the root→target path after a
    /// leaf is split. Without this, repeatedly splitting the rightmost pane
    /// leaves every ancestor at 50/50, producing 1/2, 1/4, 1/8… widths even
    /// when sibling panes have abundant space. Unrelated branches — including
    /// user-adjusted dividers elsewhere — are untouched.
    @discardableResult
    static func rebalanceHorizontalSplits(in node: PaneNode, alongPathTo target: PaneNode) -> Bool {
        if node === target {
            rebalanceHorizontalSplit(node)
            return true
        }
        guard case .split(let orientation, let first, let second, _) = node.content else {
            return false
        }
        let targetIsBelow = rebalanceHorizontalSplits(in: first, alongPathTo: target)
            || rebalanceHorizontalSplits(in: second, alongPathTo: target)
        guard targetIsBelow else { return false }
        if orientation == .horizontal {
            node.setFraction(balancedFraction(first: first, second: second))
        }
        return true
    }

    private static func rebalanceHorizontalSplit(_ node: PaneNode) {
        guard case .split(.horizontal, let first, let second, _) = node.content else { return }
        node.setFraction(balancedFraction(first: first, second: second))
    }

    private static func balancedFraction(first: PaneNode, second: PaneNode) -> Double {
        let firstWidth = minimumTerminalTreeWidth(for: first)
        let secondWidth = minimumTerminalTreeWidth(for: second)
        return Double(firstWidth / (firstWidth + secondWidth))
    }

    static func minimumWindowWidth(
        leftMode: SidebarMode,
        expandedLeftWidth: CGFloat,
        rightMode: SidebarMode,
        expandedRightWidth: CGFloat,
        terminalWidth: CGFloat = minimumTerminalWidth
    ) -> CGFloat {
        let leftWidth: CGFloat = leftMode == .hidden
            ? 0
            : SidebarView.clampWidth(expandedLeftWidth)

        let rightWidth: CGFloat = rightMode == .hidden
            ? 0
            : AgentOverviewSidebar.clampWidth(expandedRightWidth)

        let separators = (leftMode == .hidden ? 0 : separatorWidth)
            + (rightMode == .hidden ? 0 : separatorWidth)
        return max(
            minimumChromeWidth,
            leftWidth + separators + terminalWidth + rightWidth
        )
    }

    static func screenBoundMinimumWindowWidth(
        desiredWidth: CGFloat,
        visibleScreenWidth: CGFloat?
    ) -> CGFloat {
        guard let visibleScreenWidth, visibleScreenWidth > 0 else { return desiredWidth }
        return min(desiredWidth, visibleScreenWidth)
    }

    /// Clamps a divider to the usable size required by both child trees.
    /// A side-by-side subtree may itself contain several terminal columns,
    /// so a fixed 10% bound is not enough to keep every leaf usable. When the
    /// current screen is physically too narrow for all requested minima, pin
    /// the divider to the proportional split instead of allowing one branch
    /// to absorb all of the compression.
    static func clampedSplitFraction(
        _ proposed: Double,
        orientation: SplitOrientation,
        first: PaneNode,
        second: PaneNode,
        usableLength: CGFloat
    ) -> Double {
        guard usableLength > 0 else { return 0.5 }
        guard orientation == .horizontal else {
            return min(max(proposed, 0.1), 0.9)
        }

        let firstMinimum = minimumTerminalTreeWidth(for: first)
        let secondMinimum = minimumTerminalTreeWidth(for: second)
        let required = firstMinimum + secondMinimum
        guard usableLength >= required else {
            return Double(firstMinimum / required)
        }

        let minimumFraction = Double(firstMinimum / usableLength)
        let maximumFraction = 1 - Double(secondMinimum / usableLength)
        return min(max(proposed, minimumFraction), maximumFraction)
    }
}

/// One ygbx window: an `NSWindow` paired with its own `WorkspaceStore`.
/// `AppDelegate` keeps an array of these — every window is fully
/// independent (own sidebar, own workspaces, own persisted slice keyed by
/// `windowId`).
@MainActor
final class YgbxWindowController: NSWindowController, NSWindowDelegate {
    let windowId: UUID
    let store: WorkspaceStore
    /// The window's persistent AppKit pane-tree host. Owned here — not by
    /// SwiftUI — so every terminal NSView's lifetime is bound to the window,
    /// never to SwiftUI view identity.
    let paneHost: PaneTreeHostView
    /// Set by `AppDelegate`. Fires from `windowWillClose` so the delegate
    /// can drop this window from its list and decide whether the window's
    /// persisted slot survives (one of several closed) or is discarded.
    var onWillClose: ((YgbxWindowController) -> Void)?
    /// Set by `AppDelegate`. Fires from `windowShouldClose` — a user-initiated
    /// close (traffic light) — and returning `false` keeps the window alive;
    /// the delegate hides the last window instead of tearing its sessions
    /// down. Programmatic `close()` (the emptied-window path) bypasses it.
    var onShouldClose: ((YgbxWindowController) -> Bool)?
    /// Ordered out by a user close, sessions still running. Explicit rather
    /// than derived from `NSWindow.isVisible`, which ⌘H (Hide ygbx) and a
    /// just-closed window awaiting its next-tick drop also make false.
    private(set) var hiddenOnClose = false
    /// Fires when this window becomes key — lets `AppDelegate` remember the
    /// most-recently-active ygbx window, so menu actions route there when a
    /// Settings / Update panel is the key window instead.
    var onDidBecomeKey: ((YgbxWindowController) -> Void)?

    /// The frame ygbx persists for this window: the live frame, or — while
    /// in native fullscreen, transitions included — the frame it had before
    /// entering, so a ⌘Q from fullscreen doesn't restore a screen-sized
    /// normal window. Read through `WindowPersistence.frameProvider` on every
    /// state save; nil once the window is gone (the saved value is kept).
    var persistableFrame: PersistedFrame? {
        guard let window else { return nil }
        if let preFullScreenFrame { return PersistedFrame(preFullScreenFrame) }
        // A frame clamped while a display wake burst is still settling is
        // transient; keep reporting the intended layout so an unrelated save
        // can't write the shifted frame to state.json.
        if screenChangePending, let intendedFrame { return PersistedFrame(intendedFrame) }
        return PersistedFrame(window.frame)
    }
    private var preFullScreenFrame: NSRect?

    /// Last frame the window was actually meant to have (launch placement or
    /// a settled user move/resize). Frames AppKit clamps during a display
    /// reconfiguration burst never update this.
    private var intendedFrame: NSRect?
    /// Whether `intendedFrame` was the launch/settled full-workspace fill.
    private var windowWasFilled = false
    /// True from the first screen-parameter change until the debounced settle
    /// pass runs. Transient frames clamped during this window must neither be
    /// remembered as intent nor persisted.
    private var screenChangePending = false

    /// Owns the screen-change observer tokens and pending settle work item so
    /// a nonisolated Swift 6 `deinit` can clean them up without touching
    /// `@MainActor` state. The cleanup closures capture the center each token
    /// belongs to (NotificationCenter, NSWorkspace's center and
    /// DistributedNotificationCenter are separate instances).
    private final class ScreenChangeResources: @unchecked Sendable {
        var cleanups: [() -> Void] = []
        var settle: DispatchWorkItem?
        deinit {
            settle?.cancel()
            for cleanup in cleanups { cleanup() }
        }
    }
    private nonisolated let screenChangeResources = ScreenChangeResources()

    init(windowId: UUID, store: WorkspaceStore) {
        self.windowId = windowId
        self.store = store
        self.paneHost = PaneTreeHostView(store: store)
        super.init(window: Self.makeWindow())
        window?.delegate = self
        installScreenChangeObserver()
        window?.contentView = NSHostingView(
            rootView: ContentView(store: store, paneHost: paneHost) { [weak self] expandIfNeeded, animate in
                self?.updateMinimumWindowSize(expandIfNeeded: expandIfNeeded, animate: animate)
            }
        )
        alignTrafficLights()
        // AppKit may perform one final titlebar layout after the hosting view
        // is attached. Reapply once on the next run-loop turn; the operation
        // is absolute and idempotent, so this can never accumulate an offset.
        DispatchQueue.main.async { [weak self] in self?.alignTrafficLights() }
        updateMinimumWindowSize(expandIfNeeded: true, animate: false)
        // The last workspace closing normally leaves an empty window, which we
        // close. Keep it when closed-folder archives remain: the global 已归档
        // fold is the only place those can be found again, so the window has
        // to stay until the user restores or dismisses them.
        store.onBecameEmpty = { [weak self] in
            guard let self, self.store.closedWorkspaceArchives.isEmpty else { return }
            self.close()
        }
    }

    required init?(coder: NSCoder) { fatalError("not a storyboard window") }

    /// Builds a ygbx main window with the standard chrome. Mirrors the
    /// config that used to live inline in `applicationDidFinishLaunching`.
    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = YgbxApp.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // Tab strips sit under the transparent titlebar; only our explicit
        // sidebar handle moves the window so tab DnD never races AppKit.
        window.isMovable = false
        window.isMovableByWindowBackground = false
        window.appearance = Theme.windowAppearance
        // The controller governs the window's lifetime; without this,
        // `close()` would also `release` it out from under the controller.
        window.isReleasedWhenClosed = false
        // Every window's NSWindow title is the app name, so the system
        // Windows-menu / Dock-tile auto window list stacks a useless
        // "ygbx × N" above our own workspace/tab list. Drop them — the Dock
        // menu's workspace list and ⌘P are the real navigation.
        window.isExcludedFromWindowsMenu = true
        // Liquid Glass needs a non-opaque window so the glass layer can sample
        // the desktop behind it and the terminal's `background-opacity` reads
        // through. `refreshThemeAppearances` keeps this in sync on live edits.
        window.applyGlassBacking()
        return window
    }

    /// The close-instead-of-hide half of `shouldCloseWindow`.
    func hideInsteadOfClose() {
        hiddenOnClose = true
        store.setOnScreen(false)
        window?.orderOut(nil)
    }

    /// Any path that puts the window back in front (Dock reopen, deep link,
    /// menu action) lands here — from `front(_:)` explicitly and again from
    /// `windowDidBecomeKey`, whichever comes first.
    func markPresented() {
        hiddenOnClose = false
        store.setOnScreen(true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onShouldClose?(self) ?? true
    }

    func windowWillClose(_ notification: Notification) {
        onWillClose?(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        markPresented()
        alignTrafficLights()
        onDidBecomeKey?(self)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        alignTrafficLights()
        updateMinimumWindowSize(expandIfNeeded: true, animate: false)
    }

    func windowDidResize(_ notification: Notification) {
        alignTrafficLights()
        noteFrameChanged()
    }

    func windowDidMove(_ notification: Notification) {
        noteFrameChanged()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        preFullScreenFrame = window?.frame
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        preFullScreenFrame = nil
        alignTrafficLights()
        // The exit transition's own resize / move notifications arrived while
        // the frame was pinned and were skipped — save once now.
        noteFrameChanged()
    }

    /// An interrupted enter (animation cancelled, gesture conflict) leaves a
    /// normal window with no `didExit` coming — unpin here or every later
    /// move / resize would be ignored and the stale frame saved forever.
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        preFullScreenFrame = nil
        noteFrameChanged()
    }

    /// Per-frame during drags and live resizes; the store's 1s debounce
    /// coalesces those into one write. While fullscreen the persisted frame
    /// is pinned to `preFullScreenFrame`, so a save would only rewrite
    /// state.json with what's already on disk.
    private func noteFrameChanged() {
        guard preFullScreenFrame == nil else { return }
        // A frame change while the screen configuration is still settling is
        // AppKit clamping the window to a transient display — remember it as
        // neither intent nor a save-worthy move; `settleScreenChange` owns the
        // frame recovery once the burst finishes.
        if screenChangePending { return }
        recordIntendedFrame()
        store.scheduleSave()
    }

    /// Records the current window frame as the intended (non-transient)
    /// layout. Called at launch after `place`, on every settled move/resize,
    /// and after a screen-change settle pass.
    func recordIntendedFrame() {
        guard let frame = window?.frame else { return }
        intendedFrame = frame
        windowWasFilled = WindowPlacement.fillsScreen(frame, among: Self.visibleScreenFrames)
    }

    private static var visibleScreenFrames: [NSRect] {
        NSScreen.screens.map(\.visibleFrame)
    }

    /// Watches every signal a display sleep / wake / reconfiguration cycle
    /// produces:
    /// - `screensDidSleep` / `willSleep` open the settle window *before* the
    ///   display goes away, so any frame AppKit clamps while the screen/lock is
    ///   transitioning is never mistaken for the user's intent (the clamp can
    ///   land before `didChangeScreenParameters` is delivered).
    /// - `screensDidWake` / `didWake` / `didChangeScreenParameters` request
    ///   the debounced settle pass.
    /// - `com.apple.screenIsUnlocked` requests a short settle pass once the
    ///   user is actually back in: unlock is where a late clamp / wake-time
    ///   frame must be reconciled, and AppKit activation is not guaranteed.
    private func installScreenChangeObserver() {
        let center = NotificationCenter.default
        let paramsToken = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleScreenChangeNotification() }
        }
        screenChangeResources.cleanups.append { center.removeObserver(paramsToken) }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            let token = workspaceCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.beginScreenChange() }
            }
            screenChangeResources.cleanups.append { workspaceCenter.removeObserver(token) }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            let token = workspaceCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleScreenChangeNotification() }
            }
            screenChangeResources.cleanups.append { workspaceCenter.removeObserver(token) }
        }

        let distributed = DistributedNotificationCenter.default()
        let unlockToken = distributed.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleScreenChangeNotification(settleDelay: 0.3) }
        }
        screenChangeResources.cleanups.append { distributed.removeObserver(unlockToken) }
    }

    /// Freezes the intended frame the moment a display sleep / reconfiguration
    /// begins. Called before the display goes away (sleep) and when a wake
    /// burst starts; idempotent while `screenChangePending` is already set.
    private func beginScreenChange() {
        guard window != nil else { return }
        guard !screenChangePending else { return }
        screenChangePending = true
        if intendedFrame == nil { recordIntendedFrame() }
    }

    /// Starts/extends the settle window after a screen-parameter change (or a
    /// display wake / unlock). The wake burst can transiently expose another
    /// display shape (e.g. a 1920×1080 pass between 2048×1152 modes); AppKit
    /// clamps a full-height window to it, keeping the bottom edge anchored so
    /// the top edge drops ("the window shifted down"). Wait for the burst to
    /// finish before restoring the intended layout, and keep transient clamps
    /// out of intent and persistence in the meantime.
    private func handleScreenChangeNotification(settleDelay: Double = 1.0) {
        beginScreenChange()
        guard window != nil else { return }
        screenChangeResources.settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.settleScreenChange() }
        }
        screenChangeResources.settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: work)
    }

    /// Restores the intended layout once the screen configuration has settled.
    private func settleScreenChange() {
        screenChangePending = false
        screenChangeResources.settle = nil
        guard let window, preFullScreenFrame == nil else { return }
        let screens = Self.visibleScreenFrames
        let current = window.frame
        guard let target = WindowPlacement.settledFrame(
            previous: intendedFrame,
            current: current,
            wasFilled: windowWasFilled,
            minSize: window.minSize,
            screens: screens
        ) else { return }
        if !Self.framesMatch(current, target) {
            window.setFrame(target, display: true, animate: false)
            store.scheduleSave()
        }
        intendedFrame = target
        windowWasFilled = WindowPlacement.fillsScreen(target, among: screens)
    }

    private static func framesMatch(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
            && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(
            width: max(frameSize.width, minimumWindowWidth(on: sender.screen)),
            height: frameSize.height
        )
    }

    private var desiredMinimumWindowWidth: CGFloat {
        YgbxWindowLayout.minimumWindowWidth(
            leftMode: store.sidebarMode,
            expandedLeftWidth: store.sidebarWidth,
            rightMode: store.rightSidebarMode,
            expandedRightWidth: store.rightSidebarWidth,
            terminalWidth: YgbxWindowLayout.minimumTerminalTreeWidth(for: store.active?.root)
        )
    }

    private func minimumWindowWidth(on screen: NSScreen?) -> CGFloat {
        YgbxWindowLayout.screenBoundMinimumWindowWidth(
            desiredWidth: desiredMinimumWindowWidth,
            visibleScreenWidth: (screen ?? NSScreen.main)?.visibleFrame.width
        )
    }

    /// SwiftUI cannot reposition AppKit's native titlebar controls. Keep that
    /// imperative edge here: move the standard three-button group as a unit,
    /// preserving native sizes, spacing, hit testing, accessibility, and
    /// fullscreen behaviour. Computing the delta from the close button's
    /// current centre makes repeated lifecycle calls idempotent and also
    /// repairs AppKit relayouts after leaving fullscreen.
    private func alignTrafficLights() {
        guard let window,
              let close = window.standardWindowButton(.closeButton)
        else { return }
        let delta = Theme.sidebarLeadingIconCenterX - close.frame.midX
        guard abs(delta) > .ulpOfOne else { return }
        for type in [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ] {
            guard let button = window.standardWindowButton(type) else { continue }
            button.setFrameOrigin(NSPoint(x: button.frame.origin.x + delta, y: button.frame.origin.y))
        }
    }

    /// `NSWindow.minSize` does not follow observable sidebar/pane-tree state,
    /// so mirror the current layout policy here. If the required width grows,
    /// expand up to the current screen's visible width; beyond that physical
    /// limit, the balanced split fractions let every pane shrink together.
    func updateMinimumWindowSize(expandIfNeeded: Bool, animate: Bool) {
        guard let window else { return }
        let screen = window.screen ?? NSScreen.main
        let width = minimumWindowWidth(on: screen)
        window.minSize = NSSize(width: width, height: window.minSize.height)
        guard expandIfNeeded, window.frame.width < width else { return }

        var target = window.frame
        target.size.width = width
        if let screen {
            target = window.constrainFrameRect(target, to: screen)
        }
        window.setFrame(target, display: true, animate: animate)
    }

}

extension PersistedFrame {
    init(_ rect: NSRect) {
        self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    var rect: NSRect { NSRect(x: x, y: y, width: width, height: height) }
}

/// Where a ygbx window opens on the CURRENT screen layout.
/// Pure so the display-gone / oversize / multi-window cases are unit-tested.
enum WindowPlacement {
    /// Saved geometry selects the display only. The normal titled window
    /// fills its visible frame, reserving the menu bar and Dock.
    /// Only additional windows created during use receive a cascade inset.
    static func launchFrame(saved: NSRect?, minSize: NSSize, screens: [NSRect], inset: CGFloat = 0) -> NSRect? {
        guard let main = screens.first else { return nil }
        if let saved, isUsable(saved) {
            return screenOverlapping(saved, among: screens)
                ?? nearestScreen(to: saved, among: screens)
                ?? main
        }
        return fill(main, minSize: minSize, inset: inset)
    }

    /// Non-finite or non-positive rects are garbage from a corrupt / partial
    /// state.json; treating them as "no frame" is what makes the caller fall
    /// back to a fill instead of a `NaN` window.
    private static func isUsable(_ rect: NSRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.width.isFinite && rect.height.isFinite
            && rect.width > 0 && rect.height > 0
    }

    /// True when `frame` fills one of the visible screen frames (within a
    /// point of rounding) — the launch / settled full-workspace layout.
    static func fillsScreen(_ frame: NSRect, among screens: [NSRect]) -> Bool {
        screenFilled(frame, among: screens) != nil
    }

    /// The visible frame `rect` exactly fills, if any. A display sleep/wake
    /// burst can expose a transient shorter display (e.g. a 1920×1080 pass
    /// between 2048×1152 modes) and AppKit clamps a full-height window to it
    /// while keeping the bottom edge anchored — the top edge drops by the
    /// height difference (the "window shifted down" symptom). Keeping the
    /// pre-burst rect lets the settle pass recognize and undo that clamp.
    private static func screenFilled(_ rect: NSRect, among screens: [NSRect]) -> NSRect? {
        screens.first { screen in
            abs(rect.minX - screen.minX) <= 1
                && abs(rect.minY - screen.minY) <= 1
                && abs(rect.width - screen.width) <= 1
                && abs(rect.height - screen.height) <= 1
        }
    }

    /// The frame a window should settle on once a display wake or screen
    /// parameter burst returns to a stable configuration.
    ///
    /// A window that was filling its screen's visible frame before the burst
    /// (`wasFilled`) fills the settled screen's visible frame again — undoing
    /// AppKit's transient clamp. Any other (user-sized) frame comes back
    /// (`previous`), only fitted inside the settled screen so a genuinely
    /// changed display layout never strands it off-screen. `current` is the
    /// frame the window has right now, used to pick the settled screen when
    /// the burst moved it. Nil when there is no screen at all.
    static func settledFrame(
        previous: NSRect?,
        current: NSRect,
        wasFilled: Bool,
        minSize: NSSize,
        screens: [NSRect]
    ) -> NSRect? {
        guard let main = screens.first else { return nil }
        if wasFilled {
            return screenOverlapping(current, among: screens)
                ?? previous.flatMap { screenOverlapping($0, among: screens) }
                ?? nearestScreen(to: current, among: screens)
                ?? main
        }
        let base = previous.flatMap { isUsable($0) ? $0 : nil } ?? current
        guard isUsable(base) else { return fit(current, in: main, minSize: minSize) }
        let screen = screenOverlapping(current, among: screens)
            ?? screenOverlapping(base, among: screens)
            ?? nearestScreen(to: base, among: screens)
            ?? main
        return fit(base, in: screen, minSize: minSize)
    }

    /// The rect grown to the layout minimum, capped at the screen size and
    /// pulled fully inside it.
    private static func fit(_ frame: NSRect, in screen: NSRect, minSize: NSSize) -> NSRect {
        var f = frame
        f.size.width = min(max(f.width, minSize.width), screen.width)
        f.size.height = min(max(f.height, minSize.height), screen.height)
        f.origin.x = min(max(f.minX, screen.minX), screen.maxX - f.width)
        f.origin.y = min(max(f.minY, screen.minY), screen.maxY - f.height)
        return f
    }

    /// The usable screen area, minus `inset`, never off the screen and never
    /// under the window's layout minimum.
    private static func fill(_ screen: NSRect, minSize: NSSize, inset: CGFloat) -> NSRect {
        var frame = screen.insetBy(dx: max(0, inset), dy: max(0, inset))
        // A minimum size can outgrow a small display after a layout change
        // (wider sidebars, a split tree). Fill the screen and let the panes
        // share the shortfall — the compromise `clampedSplitFraction` makes.
        frame.size.width = min(max(frame.width, minSize.width), screen.width)
        frame.size.height = min(max(frame.height, minSize.height), screen.height)
        frame.origin = NSPoint(
            x: screen.midX - frame.width / 2,
            y: screen.midY - frame.height / 2
        )
        return frame
    }

    /// The screen a saved frame belongs to: the one it overlaps most, nil when
    /// it overlaps none (the display it lived on is gone).
    private static func screenOverlapping(_ saved: NSRect, among screens: [NSRect]) -> NSRect? {
        let overlap = { (screen: NSRect) -> CGFloat in
            let i = screen.intersection(saved)
            return i.isNull ? 0 : i.width * i.height
        }
        guard let best = screens.max(by: { overlap($0) < overlap($1) }), overlap(best) > 0 else {
            return nil
        }
        return best
    }

    /// The screen nearest a saved frame's centre, so a window whose display
    /// went away still comes back on the display the user was working on.
    private static func nearestScreen(to saved: NSRect, among screens: [NSRect]) -> NSRect? {
        let centre = NSPoint(x: saved.midX, y: saved.midY)
        func distance(_ rect: NSRect) -> CGFloat {
            hypot(rect.midX - centre.x, rect.midY - centre.y)
        }
        return screens.min { distance($0) < distance($1) }
    }
}
