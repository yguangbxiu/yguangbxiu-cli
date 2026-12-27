import AppKit
import QuartzCore
import SwiftUI

/// One read of a session's status, shared by every surface that shows it.
///
/// The mark's precedence (attention > failure > running > idle) is encoded
/// here once, so the glyph, the row tint, the transition flash and the spoken
/// label can never disagree about what a row is doing.
@MainActor
struct SessionActivityReadout {
    let state: SessionActivityState
    let hasFailure: Bool
    let runningSince: Date?
    /// When the last turn reported *done* — the difference between "finished"
    /// and "nothing ever happened here".
    let completedAt: Date?
    /// True only during the short 已完成 celebration window; the green ✓ and
    /// static green border stay afterwards, but flowing effects stop.
    let doneFlowActive: Bool
    /// A program-declared hint for the attention state (OSC 7501 `blocked`
    /// message, e.g. "等待回答：…"). Tooltip-only — never drives state or tint.
    let detail: String?
    /// 常驻运行 — a long-lived foreground shell command that has gone quiet
    /// (local dev server, watcher). Still `.running`; only presentation calms.
    let isServing: Bool

    init(session: Session) {
        let display = session.displayActivityState
        let failure = session.lastCommandExit.map { $0 != 0 } ?? false
        state = display
        hasFailure = failure
        isServing = display == .running && !failure && session.foregroundServing
        runningSince = session.runningSince
        // A successful shell command is a finished run too: without this a
        // terminal returning to its prompt stepped straight back to idle and
        // lost its 已完成 state (and every sidebar effect with it).
        let shellDone = session.lastCompletedCommand.flatMap { command in
            command.exit == 0 ? command.finishedAt : nil
        }
        completedAt = session.lastTurnCompletedAt ?? shellDone
        doneFlowActive = session.doneFlowActive
        detail = display == .attention ? session.programStatusMessage : nil
    }

    /// Running *as the row paints it*: attention and failure outrank running,
    /// so a row can never look "in flight" and "needs you" at the same time.
    var isRunning: Bool { state == .running && !hasFailure }

    /// Quiet *and* something finished: the green ✓. Attention and failure
    /// still outrank it, so a broken or blocked tab never wears the check.
    var isDone: Bool { state == .idle && !hasFailure && completedAt != nil }

    /// The flowing 已完成 effects (tile ring / row border + scan / wire flow /
    /// folder scan) only for the bounded celebration window. Settled done
    /// keeps the green ✓ and static border and mounts no animated layers.
    var showsDoneFlow: Bool { isDone && doneFlowActive }

    var tint: Color {
        if state == .attention { return Theme.activityAttentionInk }
        if hasFailure { return Theme.activityFailureInk }
        if state == .running { return Theme.activityRunningInk }
        if isDone { return Theme.activitySuccessInk }
        return Theme.taskIdleDot
    }

    /// Changes exactly on a transition — remembers which run, so a re-fired
    /// `.running` from the next turn is not mistaken for a fresh start.
    var signature: String {
        let kind: String
        if state == .attention {
            kind = "attention"
        } else if hasFailure {
            kind = "failure"
        } else if state == .running {
            kind = "running"
        } else if isDone {
            kind = "done"
        } else {
            kind = "idle"
        }
        // Both stamps ride along: a fresh run or a fresh completion is its own
        // transition, so the row flashes again on the next turn.
        let run = runningSince?.timeIntervalSinceReferenceDate ?? 0
        let done = completedAt?.timeIntervalSinceReferenceDate ?? 0
        return "\(kind)-\(run)-\(done)"
    }

    /// The tooltip's status line — the same precedence, spoken.
    var label: String {
        if state == .attention {
            if let detail, !detail.isEmpty {
                return String.localizedStringWithFormat(
                    String(localized: "Waiting for you · %@", bundle: .ygbxResources), detail
                )
            }
            return String(localized: "Waiting for you", bundle: .ygbxResources)
        }
        if hasFailure {
            return String(localized: "The last command failed", bundle: .ygbxResources)
        }
        if state == .running {
            if isServing {
                guard let clock = SidebarListRules.elapsedClock(since: runningSince) else {
                    return String(localized: "Service running", bundle: .ygbxResources)
                }
                return String.localizedStringWithFormat(
                    String(localized: "Service running · %@ elapsed", bundle: .ygbxResources), clock
                )
            }
            guard let clock = SidebarListRules.elapsedClock(since: runningSince) else {
                return String(localized: "Working", bundle: .ygbxResources)
            }
            return String.localizedStringWithFormat(
                String(localized: "Working · %@ elapsed", bundle: .ygbxResources), clock
            )
        }
        return isDone
            ? String(localized: "Finished", bundle: .ygbxResources)
            : String(localized: "Idle", bundle: .ygbxResources)
    }
}

/// `.status-dot` from `prototype-gui-v3.html`, rebuilt as **shape + colour**
/// instead of a coloured dot for every state.
///
/// The redesign answers one question the old 7pt circle could not: "which
/// task is executing right now?". Running is the only state that *moves* — a
/// permanently spinning arc — so it reads from across the room; every other
/// state stays still and is told apart by shape (`!` / `✕` / hollow ring),
/// which also keeps them legible without colour vision.
///
/// One owner for all four surfaces that show activity: sidebar task rows,
/// conversation rows, pane headers and the project head's live badge.
struct ActivityMark: View {
    let state: SessionActivityState
    var hasFailure = false
    /// A quiet tab whose last turn reported done: green ✓ instead of the
    /// hollow "nothing has happened" ring.
    var isDone = false
    /// A quiet long-lived command: keep the running arc but stop it spinning
    /// so 常驻 reads as calm presence instead of active work.
    var isServing = false
    var size: CGFloat = 13

    var body: some View {
        content
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// Precedence is the app-wide one: attention > failure > running > idle.
    @ViewBuilder
    private var content: some View {
        if state == .attention {
            attentionMark
        } else if hasFailure {
            failureMark
        } else if state == .running {
            if isServing {
                ActivitySpinner(side: size, showsHalo: false, spins: false)
            } else {
                ActivitySpinner(side: size, showsHalo: true)
            }
        } else if isDone {
            doneMark
        } else {
            Circle()
                .strokeBorder(Theme.taskIdleDot, lineWidth: 1.2)
                .frame(width: size * 0.46, height: size * 0.46)
        }
    }

    /// A hollow ring breathing slowly around a hard `!` — "blocked, waiting on
    /// you". No rotation: rotation belongs to running and nothing else.
    private var attentionMark: some View {
        AttentionBreathMark(size: size)
    }

    /// The prototype's `.status-dot.done`: a bare green check, no disc — a
    /// filled circle here would compete with the failure disc at a glance.
    private var doneMark: some View {
        Text(verbatim: "✓")
            .font(.system(size: size * 0.82, weight: .bold))
            .foregroundStyle(Theme.activitySuccessInk)
    }

    private var failureMark: some View {
        ZStack {
            Circle().fill(Theme.activityFailureInk.opacity(0.16))
            Text(verbatim: "✕")
                .font(.system(size: size * 0.6, weight: .bold))
                .foregroundStyle(Theme.activityFailureInk)
        }
    }

    /// 0…1 sawtooth for a repeating period, shared by the pulsing glyphs.
    static func phase(_ date: Date, period: Double) -> Double {
        let t = date.timeIntervalSinceReferenceDate
        return t.truncatingRemainder(dividingBy: period) / period
    }
}

/// Color resolved into sRGB components so a Core Animation layer can be
/// rebuilt only when the actual theme color changes (SwiftUI `Color` bridges
/// through `NSColor` and doesn't expose components directly).
private struct ActivityRGBA: Equatable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(_ color: Color) {
        let ns = (NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color))
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        ns.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        r = red; g = green; b = blue; a = alpha
    }

    func cg(alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a * alpha)
    }
}

/// Host for the tiny CA-only activity glyphs. Layer-backed, transparent,
/// motion-gated (pauses while its window is occluded/hidden) and invisible to
/// hit testing; SwiftUI only sizes/updates it, Core Animation runs the motion
/// on the render server.
private final class ActivityLayerHostView: MotionVisibilityHostView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Breathing ring behind the waiting-for-you `!`. Driven by a repeat-forever
/// `CABasicAnimation` instead of a SwiftUI animation/TimelineView: SwiftUI
/// animation values are evaluated on the main thread and each frame
/// invalidates the hosting view's graph, which used to force a full window
/// layout pass (including every terminal host) continuously.
private struct AttentionBreathMark: View {
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageIsActive) private var pageIsActive

    private var animates: Bool { pageIsActive && !reduceMotion }

    var body: some View {
        ZStack {
            AttentionRingRepresentable(
                side: size,
                color: Theme.activityAttentionInk,
                animated: animates
            )
            .frame(width: size, height: size)
            Text(verbatim: "!")
                .font(.system(size: size * 0.72, weight: .heavy))
                .foregroundStyle(Theme.activityAttentionInk)
        }
    }
}

private struct AttentionRingSignature: Equatable {
    let side: CGFloat
    let color: ActivityRGBA
    let animated: Bool
}

private struct AttentionRingRepresentable: NSViewRepresentable {
    let side: CGFloat
    let color: Color
    let animated: Bool

    final class Coordinator { var signature: AttentionRingSignature? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> ActivityLayerHostView { ActivityLayerHostView(frame: .zero) }

    func updateNSView(_ view: ActivityLayerHostView, context: Context) {
        let sig = AttentionRingSignature(side: side, color: ActivityRGBA(color), animated: animated)
        guard context.coordinator.signature != sig else { return }
        context.coordinator.signature = sig
        build(in: view, sig: sig)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ActivityLayerHostView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }

    private func build(in view: ActivityLayerHostView, sig: AttentionRingSignature) {
        guard let root = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let side = sig.side
        guard side > 0 else { return }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let lineWidth: CGFloat = 1.4
        let ring = CAShapeLayer()
        ring.bounds = bounds
        ring.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        ring.position = CGPoint(x: side / 2, y: side / 2)
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = sig.color.cg()
        ring.lineWidth = lineWidth
        ring.opacity = 0.45
        root.addSublayer(ring)
        guard sig.animated else { return }
        let timing = CAMediaTimingFunction(name: .easeInEaseOut)
        let breath = CABasicAnimation(keyPath: "opacity")
        breath.fromValue = 0.45
        breath.toValue = 0.80
        breath.duration = 1.2
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = timing
        ring.add(breath, forKey: "breath")
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.0
        scale.toValue = 1.1
        scale.duration = 1.2
        scale.autoreverses = true
        scale.repeatCount = .infinity
        scale.timingFunction = timing
        ring.add(scale, forKey: "scale")
    }
}

/// The running glyph on its own: track ring + a permanently rotating arc, so
/// "something is executing" looks identical in a task row, a project head's
/// live badge and the 运行中 filter chip.
///
/// Drawn and animated entirely by Core Animation layers — no SwiftUI state
/// changes per frame, no TimelineView. `animated` resets to the static phase
/// while the owning page is off screen or Reduce Motion is enabled.
struct ActivitySpinner: View {
    var side: CGFloat
    var color: Color = Theme.activityRunningInk
    var showsHalo = false
    /// False keeps the arc at its static phase (常驻运行 / Reduce Motion).
    var spins = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageIsActive) private var pageIsActive

    private var animates: Bool { pageIsActive && !reduceMotion && spins }

    var body: some View {
        ActivitySpinnerRepresentable(
            side: side,
            color: color,
            showsHalo: showsHalo,
            animated: animates
        )
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

private struct ActivitySpinnerSignature: Equatable {
    let side: CGFloat
    let color: ActivityRGBA
    let showsHalo: Bool
    let animated: Bool
}

private struct ActivitySpinnerRepresentable: NSViewRepresentable {
    let side: CGFloat
    let color: Color
    let showsHalo: Bool
    let animated: Bool

    final class Coordinator { var signature: ActivitySpinnerSignature? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> ActivityLayerHostView { ActivityLayerHostView(frame: .zero) }

    func updateNSView(_ view: ActivityLayerHostView, context: Context) {
        let sig = ActivitySpinnerSignature(
            side: side,
            color: ActivityRGBA(color),
            showsHalo: showsHalo,
            animated: animated
        )
        guard context.coordinator.signature != sig else { return }
        context.coordinator.signature = sig
        build(in: view, sig: sig)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ActivityLayerHostView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }

    private func build(in view: ActivityLayerHostView, sig: ActivitySpinnerSignature) {
        guard let root = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let side = sig.side
        guard side > 0 else { return }
        let stroke: CGFloat = max(1.2, side * 0.11)
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let center = CGPoint(x: side / 2, y: side / 2)
        let circlePath = CGPath(ellipseIn: bounds.insetBy(dx: stroke / 2, dy: stroke / 2), transform: nil)

        let track = CAShapeLayer()
        track.bounds = bounds
        track.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        track.position = center
        track.path = circlePath
        track.fillColor = nil
        track.strokeColor = sig.color.cg(alpha: 0.2)
        track.lineWidth = stroke
        root.addSublayer(track)

        if sig.showsHalo {
            let halo = CAShapeLayer()
            halo.bounds = bounds
            halo.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            halo.position = center
            let haloRect = CGRect(
                x: center.x - side * 0.46,
                y: center.y - side * 0.46,
                width: side * 0.92,
                height: side * 0.92
            )
            halo.path = CGPath(ellipseIn: haloRect, transform: nil)
            halo.fillColor = nil
            halo.strokeColor = sig.color.cg(alpha: 0.32)
            halo.lineWidth = 1
            root.addSublayer(halo)
            if sig.animated {
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 1.0
                grow.toValue = 1.5
                grow.duration = 2.0
                grow.repeatCount = .infinity
                grow.timingFunction = CAMediaTimingFunction(name: .linear)
                halo.add(grow, forKey: "grow")
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1.0
                fade.toValue = 0.0
                fade.duration = 2.0
                fade.repeatCount = .infinity
                fade.timingFunction = CAMediaTimingFunction(name: .linear)
                halo.add(fade, forKey: "fade")
            }
        }

        let arc = CAShapeLayer()
        arc.bounds = bounds
        arc.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        arc.position = center
        arc.path = circlePath
        arc.fillColor = nil
        arc.strokeColor = sig.color.cg()
        arc.lineWidth = stroke
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = 0.3
        root.addSublayer(arc)
        if sig.animated {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = Double.pi * 2
            spin.duration = 0.85
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            arc.add(spin, forKey: "spin")
        }
    }
}

/// Just the 已运行 stopwatch, for surfaces that carry their own motion cue and
/// only need the number (sidebar rows, pane headers). The indeterminate bar it
/// used to carry was a fourth way of saying "still going" — the spinning arc,
/// the row tint and this clock already say it three times.
///
/// Backed by an `NSTextField` refreshed from one shared 1 Hz timer instead of a
/// per-row SwiftUI `TimelineView`: with a dozen running tasks the timelines
/// invalidated the hosting graph every second (and each tick could trigger a
/// full sidebar layout). The shared timer touches only the label's `stringValue`.
struct RunningClock: View {
    let since: Date?
    var tint: Color = Theme.activityRunningInk
    var size: CGFloat = 9

    @Environment(\.pageIsActive) private var pageIsActive

    var body: some View {
        RunningClockRepresentable(since: since, tint: tint, size: size, active: pageIsActive)
            .accessibilityHidden(true)
    }
}

@MainActor
private final class RunningClockLabel: NSTextField {
    private var since: Date?
    private var active = true
    private var lastRendered: String?
    private var isRegistered = false
    private static let monoName = "JetBrainsMono-Regular"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isEditable = false
        isBordered = false
        drawsBackground = false
        isSelectable = false
        alignment = .right
        lineBreakMode = .byClipping
        usesSingleLineMode = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Inside a layer-backed SwiftUI host the cell anchors its single line to
    /// the *bottom* of the frame, so the digits hang ~4pt below the status
    /// `Text` beside them. Draw the line centered in bounds instead — the box
    /// is already the font's line height, so this is the only honest place.
    override func draw(_ dirtyRect: NSRect) {
        Self.drawCenteredLine(
            stringValue, font: font, color: textColor, alignment: alignment,
            lineBreakMode: lineBreakMode, in: bounds
        )
    }

    static func drawCenteredLine(
        _ text: String, font: NSFont?, color: NSColor?, alignment: NSTextAlignment,
        lineBreakMode: NSLineBreakMode, in bounds: NSRect
    ) {
        guard !text.isEmpty, let font, let color else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = lineBreakMode
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph
        ]
        let size = text.size(withAttributes: attrs)
        let rect = NSRect(
            x: bounds.minX,
            y: bounds.minY + (bounds.height - size.height) / 2,
            width: bounds.width,
            height: size.height
        )
        text.draw(in: rect, withAttributes: attrs)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncRegistration()
    }

    func configure(since: Date?, tint: Color, size: CGFloat, active: Bool) {
        self.since = since
        self.active = active
        let nextFont = NSFont(name: Self.monoName, size: size)
            ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        if font != nextFont {
            font = nextFont
            // Re-measure with the real font: the box SwiftUI centers must be the
            // 9pt line height, not the default-font height measured at creation.
            invalidateIntrinsicContentSize()
        }
        let nextColor = NSColor(tint).usingColorSpace(.sRGB) ?? NSColor(tint)
        if textColor != nextColor { textColor = nextColor }
        syncRegistration()
        refresh(now: Date())
    }

    func refresh(now: Date) {
        let text = since.flatMap { SidebarListRules.elapsedClock(since: $0, now: now) } ?? ""
        guard lastRendered != text else { return }
        lastRendered = text
        stringValue = text
    }

    private func syncRegistration() {
        let shouldRegister = window != nil && active && since != nil
        guard shouldRegister != isRegistered else { return }
        isRegistered = shouldRegister
        if shouldRegister {
            RunningClockTicker.register(self)
        } else {
            RunningClockTicker.unregister(self)
        }
    }
}

private struct RunningClockRepresentable: NSViewRepresentable {
    let since: Date?
    let tint: Color
    let size: CGFloat
    let active: Bool

    func makeNSView(context: Context) -> RunningClockLabel {
        let label = RunningClockLabel(frame: .zero)
        label.configure(since: since, tint: tint, size: size, active: active)
        return label
    }

    func updateNSView(_ view: RunningClockLabel, context: Context) {
        view.configure(since: since, tint: tint, size: size, active: active)
    }
}

/// One process-wide 1 Hz timer servicing every visible `RunningClockLabel`.
/// Sleeping when no labels are registered means an idle sidebar costs nothing.
@MainActor
private enum RunningClockTicker {
    private static let views = NSHashTable<RunningClockLabel>.weakObjects()
    private static var timer: Timer?
    private static let target = RunningClockTimerTarget()

    static func register(_ view: RunningClockLabel) {
        views.add(view)
        guard timer == nil else { return }
        let t = Timer(
            timeInterval: 1.0,
            target: target,
            selector: #selector(RunningClockTimerTarget.fire(_:)),
            userInfo: nil,
            repeats: true
        )
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    static func unregister(_ view: RunningClockLabel) {
        views.remove(view)
        if views.allObjects.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    static func tick() {
        let now = Date()
        for view in views.allObjects {
            view.refresh(now: now)
        }
    }
}

private final class RunningClockTimerTarget: NSObject {
    @objc func fire(_ timer: Timer) {
        MainActor.assumeIsolated {
            RunningClockTicker.tick()
        }
    }
}

/// The idle half of a row's time column — 刚刚 / 12分前 / 2小时前 / 昨天 / 12/5.
/// Shares the slot (and the 9pt mono) with `RunningClock`, so one column answers
/// "how long since this last stopped" and a live row answers "how long it has
/// been going" without the reader having to switch mental gears.
///
/// Backed by an `NSTextField` refreshed by one shared 20s timer instead of a
/// per-row SwiftUI `TimelineView` (which invalidated the hosting graph).
/// 20s is the coarsest cadence that still turns 刚刚 into 1分前 while watching.
struct RelativeTimeLabel: View {
    let date: Date
    /// Fixed width puts every row's label on one vertical line, so the column
    /// reads as a table instead of a row of badges. `nil` = natural width, for
    /// surfaces that align to their own trailing edge.
    var width: CGFloat? = 46
    var color: Color = Theme.chromeQuiet
    var size: CGFloat = 9
    /// What the timestamp means, for the accessibility readout. A live row
    /// ends a turn; an archive row was archived. Same clock, two honest words.
    var label: String = String(localized: "Ended", bundle: .ygbxResources)

    var body: some View {
        RelativeTimeRepresentable(date: date, color: color, size: size)
            .frame(width: width, alignment: .trailing)
            .accessibilityLabel("\(label) \(SidebarListRules.fullTime(date))")
    }
}

@MainActor
private final class RelativeTimeLabelView: NSTextField {
    private var date: Date?
    private var lastRendered: String?
    private var registered = false
    private static let monoName = "JetBrainsMono-Regular"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isEditable = false
        isBordered = false
        drawsBackground = false
        isSelectable = false
        alignment = .right
        lineBreakMode = .byClipping
        usesSingleLineMode = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Same bottom-anchoring fix as `RunningClockLabel`.
    override func draw(_ dirtyRect: NSRect) {
        RunningClockLabel.drawCenteredLine(
            stringValue, font: font, color: textColor, alignment: alignment,
            lineBreakMode: lineBreakMode, in: bounds
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncRegistration()
    }

    func configure(date: Date, color: Color, size: CGFloat) {
        self.date = date
        let nextFont = NSFont(name: Self.monoName, size: size)
            ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        if font != nextFont {
            font = nextFont
            invalidateIntrinsicContentSize()
        }
        let nextColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        if textColor != nextColor { textColor = nextColor }
        syncRegistration()
        refresh(now: Date())
    }

    func refresh(now: Date) {
        guard let date else { return }
        let text = SidebarListRules.shortTime(date, now: now)
        guard lastRendered != text else { return }
        lastRendered = text
        stringValue = text
    }

    private func syncRegistration() {
        let should = window != nil && date != nil
        guard should != registered else { return }
        registered = should
        if should {
            RelativeTimeTicker.register(self)
        } else {
            RelativeTimeTicker.unregister(self)
        }
    }
}

private struct RelativeTimeRepresentable: NSViewRepresentable {
    let date: Date
    let color: Color
    let size: CGFloat

    func makeNSView(context: Context) -> RelativeTimeLabelView {
        let label = RelativeTimeLabelView(frame: .zero)
        label.configure(date: date, color: color, size: size)
        return label
    }

    func updateNSView(_ view: RelativeTimeLabelView, context: Context) {
        view.configure(date: date, color: color, size: size)
    }
}

@MainActor
private enum RelativeTimeTicker {
    private static let views = NSHashTable<RelativeTimeLabelView>.weakObjects()
    private static var timer: Timer?
    private static let target = RelativeTimeTimerTarget()

    static func register(_ view: RelativeTimeLabelView) {
        views.add(view)
        guard timer == nil else { return }
        let t = Timer(
            timeInterval: 20.0,
            target: target,
            selector: #selector(RelativeTimeTimerTarget.fire(_:)),
            userInfo: nil,
            repeats: true
        )
        t.tolerance = 1.0
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    static func unregister(_ view: RelativeTimeLabelView) {
        views.remove(view)
        if views.allObjects.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    static func tick() {
        let now = Date()
        for view in views.allObjects {
            view.refresh(now: now)
        }
    }
}

private final class RelativeTimeTimerTarget: NSObject {
    @objc func fire(_ timer: Timer) {
        MainActor.assumeIsolated {
            RelativeTimeTicker.tick()
        }
    }
}

extension View {
    /// The one-second flash a row gets when its status changes (prototype
    /// `.task-row.st-flash`): an inset ring in the **new** state's colour, at
    /// full strength immediately, then faded out.
    ///
    /// `signature` is any string that changes with the state; the first render
    /// of a row never flashes, only transitions do.
    func activityFlash(signature: String, tint: Color, cornerRadius: CGFloat) -> some View {
        modifier(ActivityFlash(signature: signature, tint: tint, cornerRadius: cornerRadius))
    }
}

private struct ActivityFlash: ViewModifier {
    let signature: String
    let tint: Color
    let cornerRadius: CGFloat

    @State private var shown: Color?
    @State private var last: String?

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(shown ?? .clear, lineWidth: 1.5)
                    .shadow(color: (shown ?? .clear).opacity(0.45), radius: 7)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.22), value: shown)
            .task(id: signature) {
                guard let last, last != signature else {
                    self.last = signature
                    return
                }
                self.last = signature
                shown = tint
                do {
                    try await Task.sleep(for: .milliseconds(950))
                } catch {
                    // Superseded by another transition: leave the newer flash up.
                    return
                }
                shown = nil
            }
    }
}
