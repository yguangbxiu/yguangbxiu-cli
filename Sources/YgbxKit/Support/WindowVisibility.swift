import AppKit
import SwiftUI

/// Pure "is this window actually on screen" decision, shared by the
/// UI-polling pause logic (S-4). Mirrors `MotionVisibilityHostView`
/// (`Sidebar/MotionVisibility.swift`) so animations and UI polling agree on
/// what counts as visible:
///
/// - No window, hidden view / hidden ancestor, an ordered-out window
///   (`!isVisible`), a miniaturized window, or ⌘H-hidden app → not visible.
/// - Fully occluded (no `.visible` in `occlusionState`) → not visible once the
///   window has reported `.visible` at least once; hosts that never report it
///   (tests / CLI launches) are treated as visible so nothing freezes forever.
/// - Partially occluded (still any pixel visible) → visible.
enum WindowVisibilityRules {
    static func isVisible(
        hasWindow: Bool,
        isHiddenOrHasHiddenAncestor: Bool = false,
        windowIsVisible: Bool,
        isMiniaturized: Bool = false,
        appHidden: Bool = false,
        occlusionVisible: Bool,
        hasReportedVisibleOcclusion: Bool
    ) -> Bool {
        guard hasWindow else { return false }
        if isHiddenOrHasHiddenAncestor || !windowIsVisible || isMiniaturized || appHidden {
            return false
        }
        if occlusionVisible { return true }
        return !hasReportedVisibleOcclusion
    }
}

/// Reports the owning window's visibility to SwiftUI. Views use it to pause
/// pure-UI polling loops (`.task(id: visible)`) while the window is
/// minimized, hidden, closed-into-background, or fully occluded, and to
/// refresh immediately when it becomes visible again.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    func makeNSView(context: Context) -> WindowVisibilityProbeView {
        let view = WindowVisibilityProbeView()
        view.onChange = { [weak coordinator = context.coordinator] visible in
            coordinator?.onChange(visible)
        }
        return view
    }

    func updateNSView(_ nsView: WindowVisibilityProbeView, context: Context) {
        context.coordinator.onChange = onChange
        nsView.syncVisibility()
    }

    @MainActor
    final class Coordinator {
        var onChange: (Bool) -> Void
        init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }
    }
}

/// Zero-size host that watches its window's visibility (same notification
/// set as `MotionVisibilityHostView`) and calls `onChange` only when the
/// answer flips. Starts optimistic (`true`) so a host that is never attached
/// to a window never pauses anything.
@MainActor
final class WindowVisibilityProbeView: NSView {
    var onChange: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var reportedVisible = true
    private var hasReportedVisibleOcclusion = false
    private var deferredSyncScheduled = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { removeObservers() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installObservers()
        scheduleDeferredSync()
    }

    override func viewDidHide() {
        super.viewDidHide()
        syncVisibility()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncVisibility()
    }

    func syncVisibility() {
        let visible: Bool
        if let window {
            let occlusionVisible = window.occlusionState.contains(.visible)
            if occlusionVisible { hasReportedVisibleOcclusion = true }
            visible = WindowVisibilityRules.isVisible(
                hasWindow: true,
                isHiddenOrHasHiddenAncestor: isHiddenOrHasHiddenAncestor,
                windowIsVisible: window.isVisible,
                isMiniaturized: window.isMiniaturized,
                appHidden: NSApplication.shared.isHidden,
                occlusionVisible: occlusionVisible,
                hasReportedVisibleOcclusion: hasReportedVisibleOcclusion
            )
        } else {
            visible = true
        }
        guard visible != reportedVisible else { return }
        reportedVisible = visible
        onChange?(visible)
    }

    private func installObservers() {
        removeObservers()
        hasReportedVisibleOcclusion = false
        let center = NotificationCenter.default
        if let window {
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didBecomeMainNotification,
            ]
            for name in names {
                observers.append(center.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncVisibility() }
                })
            }
        }
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            observers.append(center.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncVisibility() }
            })
        }
    }

    private func removeObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func scheduleDeferredSync() {
        guard !deferredSyncScheduled else { return }
        deferredSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deferredSyncScheduled = false
                self.syncVisibility()
            }
        }
    }
}

extension View {
    /// Calls `handler` whenever the host window becomes visible / hidden
    /// (minimized, ordered out, ⌘H, fully occluded). Pairs with
    /// `.task(id:)` to pause pure-UI polling while nothing can be seen.
    func onWindowVisibilityChange(_ handler: @escaping (Bool) -> Void) -> some View {
        background(
            WindowVisibilityReader(onChange: handler)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }
}
