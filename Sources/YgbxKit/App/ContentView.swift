import AppKit
import SwiftUI

struct ContentView: View {
    @Bindable var store: WorkspaceStore
    /// Measured width of the top strip; lets the performance readout drop
    /// chips before they crowd the toolbar in narrow windows.
    @State private var topStripWidth: CGFloat = 0
    /// The window's persistent AppKit pane-tree host, owned by
    /// `YgbxWindowController`. Passing the instance (instead of building it
    /// here) is what guarantees SwiftUI structure changes can never tear the
    /// terminal tree down — the representable always re-mounts the same view.
    let paneHost: PaneTreeHostView
    /// Narrow AppKit seam: the store remains the source of truth for sidebar
    /// state; the owning window controller only mirrors those widths into
    /// `NSWindow.minSize`. `expandIfNeeded` asks it to grow the window frame
    /// to the new minimum when it's narrower (mode toggles, pane-tree
    /// changes); drag-driven width changes pass `false` — the window must
    /// never jump while a sidebar drag is in flight. `animate` animates that
    /// expansion (mode toggles only).
    var onWindowLayoutChange: (_ expandIfNeeded: Bool, _ animate: Bool) -> Void = { _, _ in }

    var body: some View {
        VStack(spacing: 0) {
            topStrip
            Rectangle().fill(Theme.chromeSeparator).frame(height: 1)

            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    if store.sidebarMode != .hidden {
                        SidebarView(store: store)
                            .equatable()
                            .frame(width: sidebarWidth)
                        Rectangle().fill(Theme.chromeSeparator)
                            .frame(width: 1)
                            .offset(x: sidebarWidth)
                    }
                    mainPane
                        .frame(width: terminalWidth(in: geo.size.width), height: geo.size.height)
                        .offset(x: terminalLeadingOffset)
                    if store.rightSidebarMode != .hidden {
                        Rectangle().fill(Theme.chromeSeparator)
                            .frame(width: 1)
                            .offset(x: geo.size.width - rightSidebarWidth - 1)
                        AgentOverviewSidebar(store: store)
                            .frame(width: rightSidebarWidth)
                            .offset(x: geo.size.width - rightSidebarWidth)
                        // Boundary grip straddles the separator, so the line
                        // the pointer is aiming at is inside the hit area.
                        RightPanelResizer(store: store)
                            .frame(width: Self.panelResizeHitWidth, height: geo.size.height)
                            .offset(
                                x: geo.size.width - rightSidebarWidth - Self.panelResizeHitWidth / 2
                            )
                    }
                }
                // Pin the stack to the full container: children are laid out
                // with `.offset`, which does not grow the ZStack's own bounds,
                // so without this the overlays below (title hint, folder `+`
                // wheel scrim) were narrower than the window and clicks on the
                // uncovered right edge never reached them.
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                // The hover card for a clipped sidebar title. Its own layer,
                // above every pane, so the sidebar's `ScrollView` cannot clip
                // it — rows report their rect in this same space.
                .coordinateSpace(name: SidebarTitleHintSpace.name)
                .overlay { SidebarTitleHintLayer() }
                // The folder `+` wheel lives above every pane too, in the same
                // window space its anchor is reported in.
                .overlay { FolderPlusWheelLayer() }
                // The folder launch list (⇧⌘L) — same window space, own layer.
                .overlay { FolderPlusLaunchListLayer() }
                // The new-task wheel (⇧⌘K).
                .overlay { LaunchWheelLayer() }
            }
        }
        .glassWindowBackground(fallback: chromeBackground)
        .overlay(alignment: .bottom) {
            undoToasts
                .animation(.easeOut(duration: 0.18), value: store.pendingCloseUndo?.id)
                .animation(.easeOut(duration: 0.18), value: store.pendingVirtualWorkspaceUndo?.id)
        }
        .preferredColorScheme(Theme.chromeColorScheme)
        .ignoresSafeArea(.all)
        .onChange(of: store.sidebarMode) { _, _ in
            SidebarTitleHint.shared.hideAll()
            onWindowLayoutChange(true, true)
        }
        // 批量模式的选中框和卡片是两个悬浮层；gathering 开始的那一刻就收起
        // 卡片，不等指针离开那一行。
        .onChange(of: store.isBulkSelecting) { _, active in
            if active { SidebarTitleHint.shared.hideAll() }
        }
        .onChange(of: store.rightSidebarMode) { _, _ in
            onWindowLayoutChange(true, true)
        }
        .onChange(of: store.isSidebarResizing) { _, active in
            // Never expand the window during an interactive sidebar drag;
            // updating `minSize` is enough and avoids a per-frame window jump.
            if active { onWindowLayoutChange(false, false) }
        }
        .onChange(of: store.sidebarWidth) { _, _ in
            onWindowLayoutChange(false, false)
        }
        .onChange(of: store.rightSidebarWidth) { _, _ in
            onWindowLayoutChange(false, false)
        }
        .onChange(of: minimumTerminalTreeWidth) { _, _ in
            // Split/close/workspace-switch is discrete. Expand immediately:
            // unlike sidebar mode changes, split creation does not suspend
            // existing engines for an animation-wide SIGWINCH burst.
            // A smaller tree only relaxes the future resize limit.
            onWindowLayoutChange(true, false)
        }
    }
    /// Top chrome strip. `window.isMovable = false` is set globally, so the
    /// `WindowDragHandle` background is the only place AppKit allows
    /// window dragging. The responsive `SearchTriggerPill` is scoped to the
    /// drag-handle area (not the whole strip), with an explicit safety gap
    /// from the controls on either side. It condenses before disappearing,
    /// so narrow windows keep a usable quick-open target whenever possible;
    /// `⌘P` + the File menu remain available when it is fully hidden.
    private var topStrip: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: Theme.topStripLeadingReservedWidth)
                .allowsHitTesting(false)
            HoverableIconButton(
                systemName: "sidebar.left",
                fontSize: 12,
                size: Theme.chromeToolbarButtonSize,
                help: sidebarTooltip
            ) {
                withAnimation(Theme.chromeTransition) {
                    store.setSidebarMode(store.sidebarMode.next)
                }
            }
            WindowDragHandle()
                // `.title` — the prototype puts the `>_` wordmark on the
                // titlebar line, right after the sidebar toggle, not inside
                // the sidebar below it. Overlaid rather than laid out so the
                // whole strip stays draggable behind the (non-interactive)
                // text.
                .overlay(alignment: .leading) {
                    HStack(spacing: 7) {
                        Text(verbatim: ">_")
                            .font(Theme.mono(11.5, weight: .semibold))
                            .foregroundStyle(Theme.taskSelection)
                        Text(verbatim: YgbxApp.name)
                            .font(Theme.mono(11.5, weight: .semibold))
                            .foregroundStyle(Theme.chromeForeground)
                    }
                    .padding(.leading, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .overlay {
                    GeometryReader { proxy in
                        if YgbxSettingsModel.shared.showSearchPill,
                           proxy.size.width >= SearchTriggerPill.minimumContainerWidth {
                            SearchTriggerPill {
                                NSApp.sendAction(#selector(AppDelegate.handleQuickOpen), to: nil, from: nil)
                            }
                            .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
                }
            HStack(spacing: Theme.chromeControlSpacing) {
                PerfTitlebarReadout(containerWidth: topStripWidth)
                PerfGaugeButton()
                OpenInButton(store: store)
                HoverableIconButton(
                    systemName: "sidebar.right",
                    fontSize: 12,
                    size: Theme.chromeToolbarButtonSize,
                    help: "Session History"
                ) {
                    withAnimation(Theme.chromeTransition) {
                        store.setRightSidebarMode(store.rightSidebarMode.next)
                    }
                }
                ScheduledTaskPill()
                InboxBell()
                // Rightmost on purpose: a status light lives in the corner —
                // like a hardware power LED — not mixed into content buttons.
                KeepAwakeButton()
            }
            .padding(.trailing, Theme.chromeBarEdgeInset)
        }
        .frame(height: Theme.Height.titlebar)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: TopStripWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(TopStripWidthKey.self) { width in
            topStripWidth = width
        }
    }

    private var mainPane: some View {
        // No `.id`, no conditional: the host view is permanent and handles
        // "no workspace" itself. The old `.id(workspace.id)` teardown/rebuild
        // per switch was the root of the mount-churn bug class (issues #8,
        // #24, workspace-switch flicker) — the AppKit host switches by
        // visibility instead.
        PaneTreeHostRepresentable(host: paneHost)
    }

    @ViewBuilder
    private var undoToasts: some View {
        VStack(spacing: 8) {
            closeUndoToast
            virtualWorkspaceUndoToast
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.bottom, closeUndoToastBottomInset)
    }

    /// The close-undo bar, bottom-centre of the window.
    ///
    /// Hosted by the window rather than the sidebar on purpose: ⌘⇧W closes a
    /// folder while the sidebar can be hidden, and the offer must still be
    /// visible where the user is looking. The store owns the clock, so the bar
    /// only has to fade in and animate its own hairline.
    @ViewBuilder
    private var closeUndoToast: some View {
        if let pending = store.pendingCloseUndo {
            CloseUndoToast(
                folderTitle: pending.workspace.title,
                undoWindow: WorkspaceStore.closeUndoWindow,
                undo: { store.undoCloseWorkspace() }
            )
            .id(pending.id)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Reuses the close toast's chrome and five-second countdown for the
    /// latest sidebar membership change (assign / move out / dissolve /
    /// rename). Sits beside the close offer rather than replacing it.
    @ViewBuilder
    private var virtualWorkspaceUndoToast: some View {
        if let pending = store.pendingVirtualWorkspaceUndo {
            CloseUndoToast(
                message: pending.message,
                systemName: "square.stack",
                undoWindow: WorkspaceStore.virtualWorkspaceUndoWindow,
                undoHelp: String.localizedStringWithFormat(
                    String(localized: "Undo (%d s)", bundle: .ygbxResources),
                    Int(WorkspaceStore.virtualWorkspaceUndoWindow.components.seconds)
                ),
                accessibilityText: pending.message,
                undo: { store.undoVirtualWorkspaceChange() }
            )
            .id(pending.id)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Clear the ⌘L composer when it is open — the bar must never sit on the
    /// text the user is typing into. The composer is a bottom strip of the pane
    /// (see `PaneTreeView`), so a fixed 18pt would land right on it.
    private var closeUndoToastBottomInset: CGFloat {
        store.active?.activeSession?.composerActive == true ? 54 : 18
    }

    private var chromeBackground: Color {
        let color = store.active?.activeSession?.engine.backgroundColor ?? Theme.terminalSurface
        return Color(nsColor: color)
    }

    private var minimumTerminalTreeWidth: CGFloat {
        YgbxWindowLayout.minimumTerminalTreeWidth(for: store.active?.root)
    }

    /// Rendered width of the left sidebar — the store's draggable width while
    /// open, zero while collapsed. Mirrors `SidebarView`'s own `frame(width:)`
    /// so the terminal's leading offset can never disagree with the sidebar's
    /// rendered edge.
    private var sidebarWidth: CGFloat {
        store.sidebarMode == .hidden ? 0 : store.sidebarWidth
    }

    private var rightSidebarWidth: CGFloat {
        store.rightSidebarMode == .hidden ? 0 : store.rightSidebarWidth
    }

    private var terminalLeadingOffset: CGFloat {
        sidebarWidth + (store.sidebarMode == .hidden ? 0 : 1)
    }

    /// Terminal width for the given content width. The drag gesture uses a
    /// global coordinate space, so the sidebar edge is stable while this
    /// value follows the live width on every frame. Engine size propagation
    /// remains suspended until drag end to avoid SIGWINCH storms.
    private func terminalWidth(in total: CGFloat) -> CGFloat {
        let separators = (store.sidebarMode == .hidden ? 0 : 1)
            + (store.rightSidebarMode == .hidden ? 0 : 1)
        return max(0, total - sidebarWidth - rightSidebarWidth - CGFloat(separators))
    }

    /// Width of the terminal/panel boundary grip. 10pt is the smallest strip
    /// that still catches a trackpad drag aimed at the 1pt separator.
    private static let panelResizeHitWidth: CGFloat = 10

    private var sidebarTooltip: String {
        store.sidebarMode == .full
            ? String(localized: "Hide sidebar", bundle: .ygbxResources)
            : String(localized: "Show sidebar", bundle: .ygbxResources)
    }

}

/// Drag the terminal/right-panel boundary. Lives in the window rather than in
/// the panel because the pointer aims at the 1pt border between the two: the
/// old handle sat 7pt *inside* the panel's leading edge and missed the line
/// entirely, and the panel's floor equalled its default width, so half the
/// gesture did nothing.
///
/// Shows a violet hairline while hovered or dragged, and suspends engine size
/// propagation for the drag — a width change re-frames every libghostty view
/// per frame, which is the SIGWINCH storm the split divider also guards.
private struct RightPanelResizer: View {
    @Bindable var store: WorkspaceStore

    @State private var dragStartWidth: CGFloat?
    @State private var isSuspended = false
    @State private var suspendedEngines: [any TerminalEngine] = []
    @State private var isHovering = false

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) {
                if isHovering || dragStartWidth != nil {
                    Rectangle()
                        .fill(Theme.taskSelection.opacity(0.85))
                        .frame(width: 1)
                        .padding(.leading, 4.5)
                }
            }
            .hoverCursor(.resizeLeftRight)
            .onHover { isHovering = $0 }
            .gesture(dragGesture)
            .onDisappear { endDrag() }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if dragStartWidth == nil {
                    dragStartWidth = store.rightSidebarWidth
                    store.beginSidebarResize()
                }
                let proposed = (dragStartWidth ?? store.rightSidebarWidth) - value.translation.width
                let clamped = AgentOverviewSidebar.clampWidth(proposed)
                guard abs(clamped - store.rightSidebarWidth) > .ulpOfOne else { return }
                if !isSuspended {
                    isSuspended = true
                    suspendedEngines = store.active?.root.allEngines ?? []
                    for engine in suspendedEngines { engine.beginSizePropagationSuspension() }
                }
                store.rightSidebarWidth = clamped
            }
            .onEnded { _ in endDrag() }
    }

    /// Ends the drag once, and only when one started — a plain click on the
    /// boundary must not flush persistence.
    private func endDrag() {
        guard dragStartWidth != nil || isSuspended else { return }
        dragStartWidth = nil
        if isSuspended {
            isSuspended = false
            for engine in suspendedEngines {
                engine.endSizePropagationSuspension()
                if !engine.suspendsSizePropagation { engine.flushSize() }
            }
            suspendedEngines = []
        }
        store.endSidebarResize()
        store.flushPersistence()
    }
}

/// Reports the top strip's rendered width so the performance readout can drop
/// chips before they crowd the toolbar buttons on narrow windows.
private struct TopStripWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
