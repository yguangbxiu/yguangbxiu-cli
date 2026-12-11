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
/// the task rows keep their own vertical rhythm — the two axes never compete.
///
/// Layer 4 sits on the task rows themselves, and it is the one the folder
/// cannot do for them: *which* task. `UnreadRowWash` (area), `UnreadRowBar`
/// (leading edge) and `UnreadCountChip` (a numeral in the head badge's own
/// language) are all static — the folder may sweep, but the row that owes you
/// an answer has to be identifiable in a single glance, at any phase, with
/// animation off.
enum SidebarUnreadGuide {
    /// `.flow-sweep > i` — the band a single *row* carries. Narrower than the
    /// head's: a 27pt row flipped solid would stop reading as a pass, and the
    /// row's own wash is already covering the whole width.
    static let rowBandWidthRatio: CGFloat = 0.36

    /// A row sweeps on its **own, faster clock**. The prototype shared the
    /// folder's 3.6s cycle and gave the row a single 0.94s pass, so for 2.6s of
    /// every cycle the row was perfectly still — measured against "can I tell at
    /// a glance that this one wants a click", that is a dead row. Two bands,
    /// 1.5s apart, 0.84s of travel each, overlap slightly: the row now always has
    /// light crossing it, at roughly the prototype's band speed.
    static let rowCycle: TimeInterval = 1.5
    static let rowTravelFraction: Double = 0.56

    /// `.flow-sweep > i`'s gradient: `transparent → .14 tint → .66 beam → .14
    /// tint → transparent`, located at 0 / 22 / 50 / 78 / 100%. Two colours
    /// because the prototype's core is a *lighter* amber than the trail — an
    /// opacity ramp alone tops out at the trail's own hue and reads as a dull
    /// smear instead of a passing light.
    @MainActor
    static func rowBandGradient(tint: Color, beam: Color) -> LinearGradient {
        LinearGradient(stops: rowBandStops(tint: tint, beam: beam), startPoint: .leading, endPoint: .trailing)
    }

    /// The stops on their own, so the shape is testable: `LinearGradient`'s
    /// own `gradient` is package-internal and cannot be read from the test
    /// target.
    @MainActor
    static func rowBandStops(tint: Color, beam: Color) -> [Gradient.Stop] {
        [
            .init(color: tint.opacity(0.00), location: 0.00),
            .init(color: tint.opacity(0.14), location: 0.22),
            .init(color: tint.opacity(0.34), location: 0.40),
            .init(color: beam.opacity(0.66), location: 0.50),
            .init(color: tint.opacity(0.34), location: 0.60),
            .init(color: tint.opacity(0.14), location: 0.78),
            .init(color: tint.opacity(0.00), location: 1.00),
        ]
    }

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

/// Which debt a row's flowing border is announcing. The tint, cycle and dash
/// length differ so neighbouring rows do not merge into one continuous band.
enum StatusFlowKind: Equatable {
    case unread
    case attention
    case failure

    @MainActor
    var tint: Color {
        switch self {
        case .unread:   return Theme.taskUnread
        case .attention: return Theme.activityAttentionInk
        case .failure:   return Theme.activityFailureInk
        }
    }

    var cycle: TimeInterval {
        switch self {
        case .unread:   return 3.6
        case .attention: return 2.5
        case .failure:   return 2.1
        }
    }

    /// Fraction of the perimeter one travelling dash covers.
    var segmentLength: Double {
        switch self {
        case .unread:   return 0.12
        case .attention: return 0.08
        case .failure:   return 0.06
        }
    }

    /// Wall-clock offset, so adjacent states are never breathing on the same beat.
    var phaseOffset: Double {
        switch self {
        case .unread:   return 0
        case .attention: return 0.31
        case .failure:   return 0.67
        }
    }

    static func phase(at date: Date, cycle: TimeInterval, offset: Double = 0) -> Double {
        let raw = date.timeIntervalSinceReferenceDate / cycle + offset
        return raw - raw.rounded(.down)
    }

    /// 0 at the quiet end of the breath, 1 at the bright end.
    static func breath(phase: Double) -> Double {
        (1 - cos(phase * 2 * Double.pi)) / 2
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
            .help(count == 1 ? "1 个任务等你处理" : "\(count) 个任务等你处理")
            .accessibilityLabel(count == 1 ? "1 个任务等你处理" : "\(count) 个任务等你处理")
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
            .help(count == 1 ? "1 条结果待查看" : "\(count) 条结果待查看")
            .accessibilityLabel(count == 1 ? "1 条结果待查看" : "\(count) 条结果待查看")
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
            .help("有结果未查看")
            .accessibilityLabel("有结果未查看")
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
            .help(count == 1 ? "1 条结果待查看" : "\(count) 条结果待查看")
            .accessibilityLabel(count == 1 ? "1 条结果待查看" : "\(count) 条结果待查看")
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
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(tint.opacity(0.16 + 0.14 * breath), lineWidth: 1)
                        ForEach(StatusFlowKind.trims(phase: phase, length: kind.segmentLength), id: \.self) { trim in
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
