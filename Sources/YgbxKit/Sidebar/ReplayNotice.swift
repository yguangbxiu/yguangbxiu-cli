import AppKit
import SwiftUI

/// A short-lived, non-modal note for replay outcomes that have no other
/// on-screen trace: a replay held until the next prompt, or a refusal. The
/// executed-now path needs none — the command is already running in the
/// terminal. One panel is reused; a new note cancels the previous timer so a
/// burst of clicks can't stack panels.
@MainActor
enum ReplayNotice {
    private static let panel = NoticePanel()
    private static var dismissWork: DispatchWorkItem?

    static func show(_ message: String, systemName: String = "arrow.clockwise") {
        dismissWork?.cancel()
        panel.configure(message: message, systemName: systemName)
        panel.anchorAndShow()
        let work = DispatchWorkItem { [weak panel] in
            guard let panel else { return }
            DispatchQueue.main.async { panel.orderOut(nil) }
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }
}

private final class NoticePanel: NSPanel {
    var message: String = ""
    var systemName: String = "arrow.clockwise"

    func configure(message: String, systemName: String) {
        self.message = message
        self.systemName = systemName
        contentViewController = NSHostingController(
            rootView: ReplayNoticeView(message: message, systemName: systemName)
        )
    }

    init() {
        super.init(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 10, height: 10)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        appearance = Theme.windowAppearance
        contentViewController = NSHostingController(
            rootView: ReplayNoticeView(message: "", systemName: systemName)
        )
    }

    /// Centre just above the bottom of the key window (or the main screen when
    /// there is none), mirroring where the close-undo bar lives.
    func anchorAndShow() {
        let host = contentViewController as? NSHostingController<ReplayNoticeView>
        let fitting = host?.view.fittingSize ?? NSSize(width: 360, height: 40)
        setContentSize(NSSize(width: max(fitting.width, 260), height: max(fitting.height, 38)))
        let frame = NSApp.keyWindow?.contentView?.window?.frame ?? NSScreen.main?.visibleFrame
        let base: NSRect = frame ?? NSRect(origin: .zero, size: NSSize(width: 1024, height: 768))
        let origin = NSPoint(
            x: base.midX - frameWidth / 2,
            y: base.minY + 48
        )
        setFrameOrigin(origin)
        orderFront(nil)
    }

    private var frameWidth: CGFloat { frame.size.width }
}

private struct ReplayNoticeView: View {
    let message: String
    let systemName: String

    var body: some View {
        HStack(spacing: Theme.space2) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.chromeMuted)
            Text(verbatim: message)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.chromeBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .stroke(Theme.chromeHairline, lineWidth: 1)
        }
        .preferredColorScheme(Theme.chromeColorScheme)
    }
}
