import AppKit
import SwiftUI

/// Keeps terminal NSViews mounted after their first visit. SwiftUI's `.id(tab.id)`
/// used to detach and reattach a Metal-backed view on every tab switch; the
/// AppKit reattachment is visible as a several-hundred-millisecond pause even
/// when the Ghostty surface already exists. Unvisited tabs stay lazy: their
/// view is attached only when first selected, preserving restored-tab startup
/// behaviour. CLI `open --no-focus` tabs are the exception: they mount hidden
/// immediately so their shell can start without becoming the active tab.
struct TerminalTabHost: NSViewRepresentable {
    let pane: Pane
    /// The host reads `pane` itself and never these. They are here so this
    /// value changes when the pane's tabs do — that is what makes SwiftUI
    /// call `updateNSView`.
    let tabs: [Session]
    let activeTabId: UUID?
    let grabsFocusOnMount: Bool
    /// False while the owning task page is off screen. Hidden pages keep
    /// their views mounted (C2 — the page switch stays a visibility flip),
    /// but the terminal views themselves must hide so libghostty does not
    /// create a surface / render link for a page nobody can see.
    var isPageActive: Bool = true

    func makeNSView(context: Context) -> TerminalTabHostView {
        let host = TerminalTabHostView()
        host.update(pane: pane, grabsFocusOnMount: grabsFocusOnMount, isPageActive: isPageActive)
        return host
    }

    func updateNSView(_ nsView: TerminalTabHostView, context: Context) {
        nsView.update(pane: pane, grabsFocusOnMount: grabsFocusOnMount, isPageActive: isPageActive)
    }

    /// Flexible host: take the proposed size instead of asking AppKit for an
    /// AutoLayout `fittingSize` over the terminal NSView subtree on every
    /// layout pass.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TerminalTabHostView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }
}

@MainActor
final class TerminalTabHostView: NSView {
    /// Which host renders each pane right now. Restructuring the split tree
    /// (⌘D, a split collapsing) makes SwiftUI build a new host for a pane
    /// that lives on and, in the same commit, call `updateNSView` once more
    /// on the host it is about to remove — after the new one has taken the
    /// terminal. With "last update owns the view" the dying host pulled the
    /// terminal back and took it out of the window with it (#89).
    private static let currentHosts = NSMapTable<Pane, TerminalTabHostView>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .weakMemory
    )

    private weak var pane: Pane?
    private var mountedViews: [UUID: NSView] = [:]

    override func layout() {
        super.layout()
        // A cross-pane/window move reparents the engine view before the old
        // host necessarily receives its model update. Only the current AppKit
        // owner may size it during that handoff.
        for view in mountedViews.values where view.superview === self {
            view.frame = bounds
        }
    }

    func update(pane: Pane, grabsFocusOnMount: Bool, isPageActive: Bool = true) {
        // Taking on a pane makes this host its current one. Per binding, not
        // per host: when a nested split collapses SwiftUI keeps a host and
        // hands it a different pane.
        if self.pane !== pane {
            self.pane = pane
            Self.currentHosts.setObject(self, forKey: pane)
        }
        guard Self.currentHosts.object(forKey: pane) === self else { return }
        // The pane, not a snapshot of it: that last call to a host on its way
        // out can replay the value it held before the model changed, listing
        // a tab that has since moved to another pane.
        let tabs = pane.tabs
        let activeTabId = pane.activeTabId

        let tabIds = Set(tabs.map(\.id))
        for session in tabs where session.id == activeTabId || session.spawnsInBackground {
            let view = session.engine.view
            let isActive = session.id == activeTabId
            // Set mount-time gates before addSubview triggers
            // viewDidMoveToWindow on an already-windowed host.
            session.engine.grabsFocusOnMount = grabsFocusOnMount && isActive && isPageActive
            view.autoresizingMask = [.width, .height]
            view.frame = bounds
            // A hidden page's terminal views stay hidden: `isHidden` is what
            // makes `isHiddenOrHasHiddenAncestor` true, so libghostty defers
            // surface creation (`createSurfaceIfReady`) and stops its render
            // link (`viewDidHide` → `updateRenderLink`) until the page is
            // revealed. SwiftUI `.opacity(0)` alone left the NSView visible
            // to AppKit and eagerly created a surface for every page.
            view.isHidden = !isActive || !isPageActive
            mountedViews[session.id] = view
            if view.superview !== self {
                addSubview(view)
            }
        }

        for session in tabs {
            guard let view = mountedViews[session.id], view.superview === self else { continue }
            session.engine.grabsFocusOnMount = grabsFocusOnMount && session.id == activeTabId && isPageActive
            view.isHidden = session.id != activeTabId || !isPageActive
            view.frame = bounds
        }
        if let activeTabId,
           let active = tabs.first(where: { $0.id == activeTabId }),
           active.engine.view.superview === self {
            active.engine.renderNowIfNeeded()
        }

        let removedIds = mountedViews.keys.filter { !tabIds.contains($0) }
        for id in removedIds {
            // addSubview reparents automatically. If a destination host has
            // already adopted this view, the stale source entry must only be
            // forgotten — removing it would detach the destination's terminal.
            if let view = mountedViews[id], view.superview === self {
                view.removeFromSuperview()
            }
            mountedViews[id] = nil
        }
    }
}
