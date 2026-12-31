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

    init(windowId: UUID, store: WorkspaceStore) {
        self.windowId = windowId
        self.store = store
        self.paneHost = PaneTreeHostView(store: store)
        super.init(window: Self.makeWindow())
        window?.delegate = self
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
        let window = YgbxMainWindow(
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
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        alignTrafficLights()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        alignTrafficLights()
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        return NSSize(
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
            if let mainWindow = window as? YgbxMainWindow {
                target = mainWindow.appKitConstrainedFrame(target, to: screen)
            } else {
                target = window.constrainFrameRect(target, to: screen)
            }
        }
        window.setFrame(target, display: true, animate: animate)
    }

}

/// Main workspace window. On a display / system sleep→wake (the lock cycle
/// passes through one) AppKit re-runs its constrain pass over every window.
/// The default `constrainFrameRect(_:to:)` also repositions and shrinks
/// windows that are already fully on-screen, using the `visibleFrame` of
/// that moment — which can be transiently smaller (shorter by the lock /
/// Dock chrome). A full-workspace window clamps to that smaller area with its
/// bottom edge pinned and the top edge drops; the visible frame later returns
/// but AppKit never grows the window back. Refuse the re-constrain whenever
/// the proposed frame is still grabbable on some screen, and defer to AppKit's
/// default only when the window is actually stranded off-screen (e.g. its
/// display was disconnected).
final class YgbxMainWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if Self.shouldPreserveFrameDuringConstrain(
            frameRect, visibleFrames: NSScreen.screens.map(\.visibleFrame)
        ) {
            return frameRect
        }
        return super.constrainFrameRect(frameRect, to: screen)
    }

    /// AppKit's default constraint — used by the app's own deliberate frame
    /// changes (minimum-width expansion), which should stay inside the screen.
    func appKitConstrainedFrame(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        super.constrainFrameRect(frameRect, to: screen)
    }

    /// Whether `proposedFrame` is reachable enough across `visibleFrames` that
    /// AppKit's constraining pass should be skipped: it overlaps some screen's
    /// visible area by at least `minimumVisibleExtent` points in both
    /// dimensions (or its full extent, when smaller), i.e. a usable, grabbable
    /// slice of the window is on-screen.
    nonisolated static func shouldPreserveFrameDuringConstrain(
        _ proposedFrame: NSRect,
        visibleFrames: [NSRect],
        minimumVisibleExtent: CGFloat = 60
    ) -> Bool {
        let requiredWidth = min(proposedFrame.width, minimumVisibleExtent)
        let requiredHeight = min(proposedFrame.height, minimumVisibleExtent)
        for visibleFrame in visibleFrames {
            let intersection = proposedFrame.intersection(visibleFrame)
            if intersection.width >= requiredWidth, intersection.height >= requiredHeight {
                return true
            }
        }
        return false
    }
}

/// Where a ygbx window opens on the CURRENT screen layout.
/// Pure so the display-gone / oversize / multi-window cases are unit-tested.
enum WindowPlacement {
    /// Every window fills the main screen's visible frame, reserving the menu
    /// bar and Dock. Additional windows created during use get a cascade inset.
    /// Window geometry is never persisted; `YgbxMainWindow` refuses AppKit's
    /// constrain pass on reachable frames, and launch always starts from a
    /// clean full-workspace fill.
    static func launchFrame(minSize: NSSize, screens: [NSRect], inset: CGFloat = 0) -> NSRect? {
        guard let main = screens.first else { return nil }
        var frame = main.insetBy(dx: max(0, inset), dy: max(0, inset))
        // A minimum size can outgrow a small display after a layout change
        // (wider sidebars, a split tree). Fill the screen and let the panes
        // share the shortfall — the compromise `clampedSplitFraction` makes.
        frame.size.width = min(max(frame.width, minSize.width), main.width)
        frame.size.height = min(max(frame.height, minSize.height), main.height)
        frame.origin = NSPoint(
            x: main.midX - frame.width / 2,
            y: main.midY - frame.height / 2
        )
        return frame
    }
}
