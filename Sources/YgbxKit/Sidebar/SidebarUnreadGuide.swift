import SwiftUI

/// 待查看 — the sidebar's unread guide, ported from `prototype-gui-v3.html`.
///
/// The problem it solves is narrow and specific: an agent finishes a turn in a
/// task you are no longer looking at, and the folder that owns it has to
/// *announce itself* without you opening every task. Three layers do that, and
/// each one is load-bearing:
///
///  1. `UnreadHeadWash` — a static warm fill + 1pt amber edge on the folder head.
///     This is the layer that carries the state even with animation off. A guide
///     that only exists while something is moving fails for motion-sensitive
///     users and fails again whenever a frame lands in a lull.
///  2. `UnreadScanLayer` — two bands sweeping left→right, always in motion (one
///     leaves the right edge as the next enters the left). This is what the
///     peripheral vision catches; a 33pt row with a 1pt border has almost no
///     moving pixels, which is why an earlier "breathing" design was invisible.
///  3. `UnreadBadge` — a solid amber count. The one element that is a *shape*
///     rather than a brightness change, and the only one that says how much is
///     waiting.
///
/// `ProjectUnreadVeil` repeats layer 2 down the whole folder block at a fifth of
/// the intensity, so the sweep reads as one wall of light crossing the folder
/// rather than a strip of chrome on its head. Horizontal sweep is the "plane";
/// the task rows answer on their own borders — the two axes never compete.
///
/// Layer 4 sits on the task rows themselves, and it is the one the folder
/// cannot do for them: *which* task. `UnreadRowWash` (area), `UnreadRowBar`
/// (leading edge) and `UnreadCountChip` (a numeral in the head badge's own
/// language) are static, so the row stays identifiable at any phase and with
/// animation off; the one moving part is the border flow (`StatusFlowBorder`),
/// which replaced the old full-row sweep because several rows sweeping at once
/// merged into a single wash.
enum SidebarUnreadGuide {
    /// One full sweep. Slow enough to read as movement rather than a strobe,
    /// fast enough that a glance always catches it mid-travel.
    static let cycle: TimeInterval = 3.6

    /// Band width as a fraction of the row. The head band and the block veil
    /// share this number *and* the offset formula — different widths would put
    /// their leading edges at different x positions, and the head beam would
    /// visibly detach from the veil behind it.
    static let bandWidthRatio: CGFloat = 0.48

    /// How much of the cycle the band spends travelling; the rest it waits
    /// off-screen. Two bands half a cycle apart mean at least one is always
    /// moving, with no dead frame between them.
    static let travelFraction: Double = 0.72

    /// 30fps is plenty for a 3.6s horizontal translate. 60 would burn a core to
    /// render movement nobody can resolve.
    static let frameInterval: TimeInterval = 1.0 / 30.0

    /// Head band: long faint tail, saturated amber body, a ~1.5pt bright leading
    /// edge so peripheral vision has something crisp to grab, then a fast
    /// falloff. A cream-white peak was tried and read as a white bar on dark
    /// chrome — the hue has to stay amber at every stop.
    ///
    /// `@MainActor` because `Theme` resolves against the current appearance;
    /// these gradients are only ever built from a view body.
    @MainActor
    static var headBandGradient: LinearGradient { headBandGradient(tint: Theme.taskUnread) }

    /// Tinted variant: the head speaks in the colour of whatever it is
    /// announcing — gold for "a result finished", orange for "a task is blocked
    /// on you". Same shape either way; only the hue and the badge differ.
    @MainActor
    static func headBandGradient(tint: Color) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: tint.opacity(0.00), location: 0.00),
                .init(color: tint.opacity(0.035), location: 0.25),
                .init(color: tint.opacity(0.09), location: 0.50),
                .init(color: tint.opacity(0.17), location: 0.70),
                .init(color: tint.opacity(0.28), location: 0.82),
                .init(color: tint.opacity(0.38), location: 0.88),
                .init(color: tint.opacity(0.44), location: 0.91),
                .init(color: tint.opacity(0.40), location: 0.935),
                .init(color: tint.opacity(0.26), location: 0.96),
                .init(color: tint.opacity(0.09), location: 0.985),
                .init(color: tint.opacity(0.00), location: 1.00),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// Block veil: same shape, a fifth of the strength, and its peak sits
    /// further back so it reads as a wall of light rather than a bright edge
    /// dragging across the task list.
    @MainActor
    static var veilGradient: LinearGradient { veilGradient(tint: Theme.taskUnread) }

    @MainActor
    static func veilGradient(tint: Color) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: tint.opacity(0.000), location: 0.00),
                .init(color: tint.opacity(0.010), location: 0.34),
                .init(color: tint.opacity(0.024), location: 0.62),
                .init(color: tint.opacity(0.042), location: 0.82),
                .init(color: tint.opacity(0.064), location: 0.91),
                .init(color: tint.opacity(0.085), location: 0.96),
                .init(color: tint.opacity(0.035), location: 0.992),
                .init(color: tint.opacity(0.000), location: 1.00),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// Cycle position in `0..<1` for a wall-clock instant. Derived from the
    /// date rather than a view-local counter so every unread folder shares one
    /// phase — three folders sweeping in lockstep reads as one system, three
    /// folders at random phases read as three unrelated animations.
    static func phase(at date: Date, cycle: TimeInterval = SidebarUnreadGuide.cycle) -> Double {
        let elapsed = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        return (elapsed < 0 ? elapsed + cycle : elapsed) / cycle
    }

    /// Leading-edge x for one band, in the row's own coordinate space.
    /// `progress` is the cycle position; the band starts fully off the left edge
    /// (`-bandWidth`) and finishes just past the right one (`+rowWidth`), which
    /// is what the prototype's `translateX(-100%)` → `208%` resolves to once the
    /// band is 48% of the row.
    static func leadingEdge(
        progress: Double,
        bandWidth: CGFloat,
        rowWidth: CGFloat,
        travelFraction: Double = SidebarUnreadGuide.travelFraction
    ) -> CGFloat {
        let travelled = min(max(progress / travelFraction, 0), 1)
        return -bandWidth + CGFloat(travelled) * (rowWidth + bandWidth)
    }

    /// A row stops writing the numeral when there is only one result waiting.
    /// The flowing border already answers "which row"; the folder badge keeps
    /// the count, so the information is not lost — just no longer duplicated.
    static func showsRowCount(_ count: Int) -> Bool { count > 1 }
}

/// The one flow language shared by the folder → task wire and the row border.
/// Five states, each with its own speed, rhythm and display rule — ported from
/// `prototype-gui-v3-quote-breathe.html`'s `flowKind()`. Colour says *which*;
/// speed, cadence and the delivery bead say *what kind* of signal it is:
///   • running  — a steady conveyor, mid-speed long dashes, smooth.
///   • attention — a knock, the fastest short dashes in a stepped cadence.
///   • input    — a softer ask, medium even dashes, smooth.
///   • unread   — a delivery, slow dashes plus one bead that rides the wire
///                once per cycle; looking at the row settles it.
///   • failure  — an alarm, fastest dotted dashes in a stepped cadence.
enum StatusFlowKind: Equatable {
    case running
    case attention
    case input
    case unread
    case failure

    /// The single decision both surfaces read. Live states (running / waiting
    /// on you / failed) are not settled by looking, so they flow on the current
    /// row too; only unread drops off it — that debt is paid by a click.
    /// Precedence matches `AgentStatusPresentation.ring`: attention > failure
    /// > running, with unread as the fallback debt.
    static func forRow(
        isRunning: Bool,
        isAttention: Bool,
        isInput: Bool = false,
        hasFailure: Bool = false,
        hasUnread: Bool = false,
        isSelected: Bool = false
    ) -> StatusFlowKind? {
        if isAttention { return isInput ? .input : .attention }
        if hasFailure { return .failure }
        if isRunning { return .running }
        if hasUnread && !isSelected { return .unread }
        return nil
    }

    /// The row border's ink. Deepened on light chrome by the Theme tokens.
    @MainActor
    var tint: Color {
        switch self {
        case .running:   return Theme.activityRunningInk
        case .attention: return Theme.activityAttentionInk
        case .input:     return Theme.sidebarAccentText
        case .unread:    return Theme.taskUnreadInk
        case .failure:   return Theme.activityFailureInk
        }
    }

    /// The wire's travelling light — same hue family, tuned to glow on the
    /// dark gutter and stay legible on light chrome.
    @MainActor
    var beam: Color {
        switch self {
        case .running:   return Theme.runningWire
        case .attention: return Theme.activityAttentionBeam
        case .input:     return Theme.inputWire
        case .unread:    return Theme.unreadWire
        case .failure:   return Theme.failureWire
        }
    }

    /// Border outline cycle — the near view of the same cadence as the wire.
    var cycle: TimeInterval {
        switch self {
        case .running:   return 2.6
        case .attention: return 1.7
        case .input:     return 2.2
        case .unread:    return 3.6
        case .failure:   return 1.1
        }
    }

    /// Fraction of the perimeter one travelling dash covers.
    var segmentLength: Double {
        switch self {
        case .running:   return 0.38
        case .attention: return 0.20
        case .input:     return 0.26
        case .unread:    return 0.34
        case .failure:   return 0.14
        }
    }

    /// Wall-clock offset, so adjacent states are never breathing on the same beat.
    var phaseOffset: Double {
        switch self {
        case .running:   return 0.42
        case .attention: return 0.17
        case .input:     return 0.67
        case .unread:    return 0
        case .failure:   return 0.83
        }
    }

    /// `stroke-dasharray` — every pattern sums to 32 or 16, so one -32 keyframe
    /// covers a whole number of periods and the loop has no visible seam.
    var dash: [CGFloat] {
        switch self {
        case .running:   return [22, 10]
        case .attention: return [6, 10]
        case .input:     return [16, 16]
        case .unread:    return [17, 15]
        case .failure:   return [4, 12]
        }
    }

    /// Pixels per second — the prototype moves 32 units per `--flow-speed`.
    var dashSpeed: CGFloat {
        switch self {
        case .running:   return 32 / 1.05
        case .attention: return 32 / 0.40
        case .input:     return 32 / 0.72
        case .unread:    return 32 / 1.05
        case .failure:   return 32 / 0.45
        }
    }

    /// CSS `steps(n, end)` cadence; nil means a smooth linear glide. The knock
    /// and the alarm step, so they read as urgency rather than "faster normal".
    var stepCount: Int? {
        switch self {
        case .attention: return 4
        case .failure:   return 5
        default:         return nil
        }
    }

    /// The one-shot delivery bead's core. Quiet colours reuse their beam —
    /// only unread ever draws a bead, so the others are never consulted.
    @MainActor
    var sparkColor: Color {
        switch self {
        case .unread: return Theme.unreadWireSpark
        case .running: return Theme.runningWireSpark
        default: return beam
        }
    }

    /// Only unread carries the one-shot delivery bead. A live terminal's flow
    /// is already continuous; a bead would falsely announce a result.
    var showsSpark: Bool { self == .unread }

    static func phase(at date: Date, cycle: TimeInterval, offset: Double = 0) -> Double {
        let raw = date.timeIntervalSinceReferenceDate / cycle + offset
        return raw - raw.rounded(.down)
    }

    /// 0 at the quiet end of the breath, 1 at the bright end.
    static func breath(phase: Double) -> Double {
        (1 - cos(phase * 2 * Double.pi)) / 2
    }

    /// Quantise a `0..<1` phase to `steps` equal buckets — the SwiftUI form of
    /// CSS `steps(n, end)`. Used only for the dash position; the outline's
    /// breath stays smooth so a knock reads as urgency, not a strobe.
    static func stepped(phase: Double, steps: Int?) -> Double {
        guard let steps, steps > 0 else { return phase }
        let quantum = 1.0 / Double(steps)
        return (phase / quantum).rounded(.down) * quantum
    }

    static func trims(phase: Double, length: Double, count: Int = 4) -> [StatusFlowTrim] {
        guard length > 0, count > 0 else { return [] }
        var out: [StatusFlowTrim] = []
        for index in 0..<count {
            let shifted = phase + Double(index) / Double(count)
            let start = shifted - shifted.rounded(.down)
            let end = start + min(max(length, 0), 1)
            if end <= 1 {
                out.append(StatusFlowTrim(from: start, to: end))
            } else {
                out.append(StatusFlowTrim(from: start, to: 1))
                out.append(StatusFlowTrim(from: 0, to: end - 1))
            }
        }
        return out
    }
}

struct StatusFlowTrim: Hashable {
    let from: Double
    let to: Double
}

// MARK: - Layers

/// The folder head's static state: warm wash + amber edge. Deliberately *not*
/// animated beyond a very shallow breath — this layer exists to be legible when
/// nothing is moving.
struct UnreadHeadWash: View {
    /// False on a pinned project: its head already carries the violet gradient,
    /// and a translucent amber over that mixes into a muddy brown — the pinned
    /// row keeps the edge, the sweep and the badge, which are all self-coloured
    /// and survive any base.
    var showsWash: Bool = true
    /// Which signal the head is speaking for: gold for unread, orange for a
    /// blocked task. The edge uses `beam` because on light chrome the luminous
    /// `tint` reads as a smudge rather than a border.
    var tint: Color = Theme.taskUnread
    var beam: Color = Theme.taskUnreadBeam

    var body: some View {
        ZStack {
            if showsWash {
                LinearGradient(
                    colors: [
                        tint.opacity(0.20),
                        tint.opacity(0.09),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(beam.opacity(0.42), lineWidth: 1)
        }
    }
}

/// Two bands sweeping left→right, forever. Purely decorative, so it never
/// intercepts a click. Serves the folder head, the block veil and the task rows;
/// the three differ only in gradient, width and clock.
struct UnreadScanLayer: View {
    /// Nil means "the head's gold gradient" — a stored default cannot name a
    /// `@MainActor` property, so it is resolved in the body instead.
    var gradient: LinearGradient?
    var bandWidthRatio: CGFloat = SidebarUnreadGuide.bandWidthRatio
    var cycle: TimeInterval = SidebarUnreadGuide.cycle
    var travelFraction: Double = SidebarUnreadGuide.travelFraction
    /// How far apart the two bands are, as a fraction of the cycle. `0.5` puts
    /// one on screen while the other is off; a row uses the same and gets
    /// overlap because its travel fraction is longer.
    var bandOffset: Double = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var resolvedGradient: LinearGradient {
        gradient ?? SidebarUnreadGuide.headBandGradient
    }

    var body: some View {
        GeometryReader { geo in
            if reduceMotion {
                // A paused sweep freezes into a static bright blot on the row's
                // left third — worse than no guide at all. The state survives
                // without it via the wash and the badge.
                Color.clear
            } else {
                // The clock only ticks while this row is on screen, and only as
                // fast as movement this slow can actually be resolved.
                TimelineView(.animation(minimumInterval: SidebarUnreadGuide.frameInterval)) { context in
                    let phase = SidebarUnreadGuide.phase(at: context.date, cycle: cycle)
                    bands(width: geo.size.width, height: geo.size.height, phase: phase)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bands(width: CGFloat, height: CGFloat, phase: Double) -> some View {
        let bandWidth = width * bandWidthRatio
        let second = (phase + bandOffset).truncatingRemainder(dividingBy: 1)
        return ZStack(alignment: .topLeading) {
            band(width: bandWidth, height: height, x: SidebarUnreadGuide.leadingEdge(
                progress: phase, bandWidth: bandWidth, rowWidth: width, travelFraction: travelFraction
            ))
            band(width: bandWidth, height: height, x: SidebarUnreadGuide.leadingEdge(
                progress: second, bandWidth: bandWidth, rowWidth: width, travelFraction: travelFraction
            ))
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func band(width: CGFloat, height: CGFloat, x: CGFloat) -> some View {
        Rectangle()
            .fill(resolvedGradient)
            .frame(width: width, height: height)
            .offset(x: x)
    }
}

/// The whole-folder veil: the head's sweep continued down over the task list, at
/// a fifth of the strength and fading out toward the bottom. The vertical fade
/// is what keeps it from reading as a translucent panel laid over the block.
struct ProjectUnreadVeil: View {
    var tint: Color = Theme.taskUnread

    var body: some View {
        UnreadScanLayer(gradient: SidebarUnreadGuide.veilGradient(tint: tint))
            // Vertical fade: solid across the head, gone by mid-list. Without it
            // the veil's bottom edge is a hard line and the whole block reads as
            // a translucent panel rather than light.
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.00),
                        .init(color: .black, location: 0.30),
                        .init(color: .black.opacity(0.45), location: 0.66),
                        .init(color: .clear, location: 1.00),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            // Horizontal fade at both ends, so the veil never draws a square
            // corner outside the rows' rounded chrome.
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.00),
                        .init(color: .black, location: 0.035),
                        .init(color: .black, location: 0.965),
                        .init(color: .clear, location: 1.00),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
    }
}

/// The blocked-count badge: the attention counterpart of `UnreadBadge`.
///
/// Deliberately an **outline** rather than a solid fill. Solid amber means
/// "N results are waiting to be read"; a blocked task is not a result, so the
/// two must not be told apart by hue alone — at 9pt, orange and gold are the
/// same colour to a glancing eye. The outline matches the 待处理 filter chip
/// above the list, which is the one place the user has already been taught
/// "orange outline = needs an answer".
struct AttentionBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: "\(count)")
            .font(Theme.sidebarMono(9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.activityAttentionInk)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .fixedSize()
            .background(Capsule().fill(Theme.activityAttention.opacity(0.14)))
            .overlay(
                Capsule().strokeBorder(Theme.activityAttention.opacity(0.45), lineWidth: 1)
            )
            .help(count == 1
                  ? String(localized: "1 task is waiting for you", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d tasks are waiting for you", bundle: .ygbxResources), count))
            .accessibilityLabel(count == 1
                  ? String(localized: "1 task is waiting for you", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d tasks are waiting for you", bundle: .ygbxResources), count))
    }
}

/// `.proj-unread` — a solid amber capsule. The strongest single element in the
/// guide on purpose: it is the only part that changes *shape*, which the eye
/// picks up far earlier than any brightness difference.
struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: "\(count)")
            .font(Theme.sidebarMono(9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.taskUnreadBadgeInk)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .fixedSize()
            .background(Capsule().fill(Theme.taskUnread))
            .overlay(
                Capsule().strokeBorder(Theme.taskUnreadBadgeInk.opacity(0.12), lineWidth: 0.5)
            )
            .help(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
            .accessibilityLabel(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
    }
}

/// `.unread-row` — the task row's own wash. The row is the *point* the folder's
/// sweep is supposed to land on, and the previous 5pt pip at the trailing edge
/// failed at exactly that: 5pt of amber on a 27pt row, sitting next to the
/// agents' own badges, is not something peripheral vision resolves. So the row
/// now says it with area, not with a speck.
///
/// Weak on purpose: the head's wash is .11→.045 and the head is the louder
/// statement ("look here"); the row only has to survive being scanned past.
/// Running rows keep their cool wash — a row cannot carry two states' fills,
/// and running is the more perishable fact. The bar and the chip carry unread
/// on those rows instead.
struct UnreadRowWash: View {
    var body: some View {
        LinearGradient(
            colors: [
                Theme.taskUnread.opacity(0.125),
                Theme.taskUnread.opacity(0.055),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

/// The attention row's wash — the same construction as `UnreadRowWash`, in the
/// attention orange, for the state that says "this task cannot proceed without
/// your answer".
///
/// Attention and unread are separate debts and both can be owed by one row, so
/// the row picks one fill: attention wins, because a blocked task is *stuck*
/// while an unread result is merely waiting. The colour also matches the row's
/// own `!` mark, so the fill and the glyph cannot tell two stories.
struct AttentionRowWash: View {
    var body: some View {
        LinearGradient(
            colors: [
                Theme.activityAttention.opacity(0.15),
                Theme.activityAttention.opacity(0.055),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

/// `.unread-row::before` — a 2×16 amber bar on the row's leading edge, in the
/// same slot the selection bar uses. Geometry is shared, colour is the tell:
/// scanning a list of rows, the left edge is where the eye enters each row, so
/// that is where the "this one" mark belongs. A trailing mark would have to be
/// hunted for; the trailing edge already belongs to the action cluster.
struct UnreadRowBar: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Theme.taskUnread)
            .frame(width: 2, height: 16)
            .shadow(color: Theme.taskUnread.opacity(0.45), radius: 3)
            .padding(.leading, 1)
            .allowsHitTesting(false)
            .help(String(localized: "Has a result you have not seen", bundle: .ygbxResources))
            .accessibilityLabel(String(localized: "Has a result you have not seen", bundle: .ygbxResources))
    }
}

/// `.unread-pip` (has-n) — the row's count, in the head badge's own language:
/// same solid amber, same 9pt mono bold, same dark ink. Deliberately the same
/// shape as `UnreadBadge`, because the link it has to teach is "the folder's 1
/// is *this* row's 1". A plain dot teaches nothing and is not countable.
struct UnreadCountChip: View {
    let count: Int

    var body: some View {
        Text(verbatim: "\(count)")
            .font(Theme.sidebarMono(9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.taskUnreadBadgeInk)
            .padding(.horizontal, 4)
            .frame(minWidth: 15, minHeight: 14)
            .fixedSize()
            .background(Capsule().fill(Theme.taskUnread))
            .overlay(
                Capsule().strokeBorder(Theme.taskUnreadBadgeInk.opacity(0.12), lineWidth: 0.5)
            )
            .help(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
            .accessibilityLabel(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
    }
}

/// The row's new state voice: short dashes travel around the whole rounded
/// border while the whole outline breathes. Static when the user asks for
/// reduced motion — the tint and the folder badge still carry the state.
struct StatusFlowBorder: View {
    let kind: StatusFlowKind
    var cornerRadius: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tint = kind.tint
        Group {
            if reduceMotion {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(tint.opacity(0.5), lineWidth: 1)
            } else {
                TimelineView(.animation(minimumInterval: SidebarUnreadGuide.frameInterval)) { context in
                    let phase = StatusFlowKind.phase(
                        at: context.date,
                        cycle: kind.cycle,
                        offset: kind.phaseOffset
                    )
                    let breath = StatusFlowKind.breath(phase: phase)
                    // Urgent states knock: the dashes advance in steps while
                    // the outline keeps breathing smoothly.
                    let dashPhase = StatusFlowKind.stepped(phase: phase, steps: kind.stepCount)
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(tint.opacity(0.16 + 0.14 * breath), lineWidth: 1)
                        ForEach(StatusFlowKind.trims(phase: dashPhase, length: kind.segmentLength), id: \.self) { trim in
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .trim(from: CGFloat(trim.from), to: CGFloat(trim.to))
                                .stroke(
                                    tint.opacity(0.55 + 0.45 * breath),
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round)
                                )
                        }
                    }
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
