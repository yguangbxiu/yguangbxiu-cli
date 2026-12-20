import AppKit
import QuartzCore

/// Base host for Core Animation decorative views (sidebar flow, glow rings,
/// activity glyphs). It pauses the layer subtree whenever the owning window is
/// not actually on screen — minimized, ordered out, ⌘H-hidden, or fully
/// occluded by another window — and resumes on the wall-clock time base when
/// the window is visible again.
///
/// Core Animation usually runs on the render server, but a repeating animation
/// attached to a window that is occluded still advances every display cycle
/// (and costs WindowServer/GPU energy). Freezing via `layer.speed = 0` makes
/// invisible effects genuinely free without changing what the user sees.
@MainActor
class MotionVisibilityHostView: NSView {
    private var observers: [NSObjectProtocol] = []
    private var motionPaused = false
    private var hasReportedVisibleOcclusion = false
    private var deferredSyncScheduled = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        syncMotionState()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncMotionState()
    }

    /// Re-evaluates visibility after a window/app visibility change.
    func syncMotionState() {
        let visible: Bool
        if let window {
            if isHiddenOrHasHiddenAncestor
                || !window.isVisible
                || window.isMiniaturized
                || NSApplication.shared.isHidden {
                visible = false
            } else if window.occlusionState.contains(.visible) {
                hasReportedVisibleOcclusion = true
                visible = true
            } else {
                // Some hosts (tests / CLI launches) never report `.visible`;
                // only trust an occlusion false after the window has reported
                // visible once, otherwise effects would freeze permanently.
                visible = !hasReportedVisibleOcclusion
            }
        } else {
            visible = false
        }
        setMotionPaused(!visible)
    }

    private func setMotionPaused(_ pause: Bool) {
        guard pause != motionPaused else { return }
        motionPaused = pause
        guard let layer else { return }
        if pause {
            // Freeze at the current local time; `timeOffset` holds the phase.
            let local = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = local
            layer.beginTime = 0
        } else {
            // Restore the natural (wall-clock) time base instead of shifting
            // `beginTime` by the pause duration. Every flow animation anchors
            // its `beginTime` to `CACurrentMediaTime()`; if local time stayed
            // behind wall time, animations rebuilt after a pause would land in
            // the local future and stay frozen for the whole time the window
            // was hidden/occluded. Returning to the natural base also puts all
            // hosts back in phase with each other.
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
        }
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
                    MainActor.assumeIsolated { self?.syncMotionState() }
                })
            }
        }
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            observers.append(center.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncMotionState() }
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
                self.syncMotionState()
            }
        }
    }
}
