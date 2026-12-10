import SwiftUI

/// `.flow-wire` — the folder → task wire, ported from `prototype-gui-v3.html`.
///
/// The prototype draws one path per folder: a trunk running straight down the
/// folder gutter (`x = 9`), a quarter-round `Q` corner into each unread
/// row, a short run to the task well's left edge, then the pen lifts back to
/// the trunk at the same y and continues down. The last row's horizontal end is
/// the path's end, so the trunk never dangles below the final branch.
///
/// Two overlapping strokes: a static track that is always visible (the route
/// exists whether or not light is on it), and a dashed highlight whose
/// `dashPhase` moves at 64px/s so light is always travelling folder → task.
/// Plus a dot at every landing point and one spark that rides the whole path
/// once per 4.2s — the dash says "this pipe always carries flow", the spark
/// says "this particular result just arrived".
enum SidebarUnreadWire {
    /// `.wire-track { stroke: rgba(255,204,122,.42); stroke-width: 1.6 }`
    static let trackLineWidth: CGFloat = 1.6
    static let trackOpacity: Double = 0.42

    /// `.wire-flow` — 1.8pt so the moving light sits proud of its own track.
    static let flowLineWidth: CGFloat = 1.8
    static let flowOpacity: Double = 1

    /// `stroke-dasharray: 17 15` — period 32, and 32/0.5s is the prototype's
    /// 64px/s. Same numbers, so a wire's pulse rate matches the HTML exactly.
    static let dash: [CGFloat] = [17, 15]
    static var dashPeriod: CGFloat { dash.reduce(0, +) }
    static let dashSpeed: CGFloat = 64

    /// `.wire-dot { r: 2 }`, `.wire-spark { r: 2.4 }`.
    static let dotRadius: CGFloat = 2
    static let sparkRadius: CGFloat = 2.4

    /// The spark's own cycle: leaves the folder exit at 0, reaches the end by
    /// 42% of the cycle, holds, gone by 44%. The rest of the cycle is dark —
    /// that gap is what makes it read as one delivery rather than a loop.
    static let sparkCycle: TimeInterval = 4.2
    static let sparkTravelFraction: Double = 0.42
    static let sparkFadeInEnd: Double = 0.03
    static let sparkHoldEnd: Double = 0.38
    static let sparkFadeOutEnd: Double = 0.44

    /// `.flow-wire` geometry, mirrored from `commitWires`. The trunk lives in
    /// the 18pt gutter between a folder card and its task well; the branch
    /// stops at the well's left edge, well clear of the agent glyph.
    static let trunkX: CGFloat = 9
    /// Literal rather than `Theme.sidebarTaskWellGutter + 2`: this enum is
    /// nonisolated while Theme is @MainActor. Keep the two numbers in sync.
    static let landingX: CGFloat = 20
    static let minimumEndX: CGFloat = landingX
    static let minimumDrop: CGFloat = 8
    static let cornerRange: ClosedRange<CGFloat> = 3...14
    static let cornerFactor: CGFloat = 0.42

    /// Named space every unread row reports its frame in. One name is enough:
    /// a `.named` space resolves to the *nearest* ancestor that declares it, and
    /// each project's `TaskTreeView` declares its own.
    static let rowSpaceName = "sidebar.tasks"

    /// Dash offset at a wall-clock instant, in the path's own units. Negative
    /// because SwiftUI's `dashPhase` shifts the pattern backwards: decreasing it
    /// over time moves the dashes along the path, folder → task. Derived from the
    /// date (not a per-view counter) so every wire in the sidebar shares a phase.
    static func dashPhase(at date: Date) -> CGFloat {
        let travelled = CGFloat(date.timeIntervalSinceReferenceDate) * dashSpeed
        return -travelled.truncatingRemainder(dividingBy: dashPeriod)
    }

    /// Spark position along its cycle, as `0..<1`. Mirrors the SMIL
    /// `keyPoints="0;1;1" keyTimes="0;0.42;1"`.
    static func sparkProgress(cycleFraction: Double) -> Double {
        min(1, max(0, cycleFraction / sparkTravelFraction))
    }

    /// SMIL `values="0;1;1;0;0"` at `keyTimes="0;0.03;0.38;0.44;1"`.
    static func sparkOpacity(cycleFraction: Double) -> Double {
        if cycleFraction < sparkFadeInEnd {
            return cycleFraction / sparkFadeInEnd
        }
        if cycleFraction < sparkHoldEnd { return 1 }
        if cycleFraction < sparkFadeOutEnd {
            return 1 - (cycleFraction - sparkHoldEnd) / (sparkFadeOutEnd - sparkHoldEnd)
        }
        return 0
    }
}

/// One branch's landing point: the row's centre line and the x its rail ends at.
struct UnreadWireTarget: Equatable, Identifiable {
    let id: UUID
    /// Absolute y in the host view's space (the row's vertical centre).
    let y: CGFloat
    /// How far below the folder head this branch sits — what the corner radius
    /// is sized from. Kept because `y` alone loses the head's own height.
    let drop: CGFloat
    let endX: CGFloat
    let cornerRadius: CGFloat
}

/// Pure geometry: frames in → path out. Everything the view needs is derived
/// here so the numbers can be asserted without rendering a pixel.
struct UnreadWireGeometry {
    let targets: [UnreadWireTarget]
    let path: Path
    /// Flattened polyline with cumulative distance — how the spark knows where
    /// "60% along the wire" is. `M` jumps contribute nothing, so the spark glides
    /// from a branch end back onto the trunk instead of teleporting.
    let samples: [CGPoint]
    let distances: [CGFloat]
    let length: CGFloat

    var isEmpty: Bool { targets.isEmpty }

    /// - Parameters:
    ///   - rowFrames: unread rows only, frames in the host's coordinate space.
    ///   - headBottom: the folder head's bottom edge in that same space. The
    ///     trunk starts there; it is the folder's exit.
    init(rowFrames: [(id: UUID, frame: CGRect)], headBottom: CGFloat) {
        var built: [UnreadWireTarget] = []
        for item in rowFrames {
            let drop = item.frame.midY - headBottom
            // `filter(it => it.y > 8)` — a row that overlaps the head is not a
            // destination, it is part of the exit.
            guard drop > SidebarUnreadWire.minimumDrop else { continue }
            let endX = SidebarUnreadWire.landingX
            let raw = (min(drop - 1, endX - SidebarUnreadWire.trunkX) * SidebarUnreadWire.cornerFactor).rounded()
            let radius = min(
                SidebarUnreadWire.cornerRange.upperBound,
                max(SidebarUnreadWire.cornerRange.lowerBound, raw)
            )
            built.append(UnreadWireTarget(id: item.id, y: item.frame.midY, drop: drop, endX: endX, cornerRadius: radius))
        }
        built.sort { $0.y < $1.y }

        let targets = built
        var path = Path()
        if !targets.isEmpty {
            path.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom))
            for (index, target) in targets.enumerated() {
                path.addLine(to: CGPoint(x: SidebarUnreadWire.trunkX, y: target.y - target.cornerRadius))
                path.addQuadCurve(
                    to: CGPoint(x: SidebarUnreadWire.trunkX + target.cornerRadius, y: target.y),
                    control: CGPoint(x: SidebarUnreadWire.trunkX, y: target.y)
                )
                path.addLine(to: CGPoint(x: target.endX, y: target.y))
                if index < targets.count - 1 {
                    path.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: target.y))
                }
            }
        }

        var samples: [CGPoint] = []
        var distances: [CGFloat] = []
        var running: CGFloat = 0
        var cursor = CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom)
        func append(_ point: CGPoint) {
            let step = hypot(point.x - cursor.x, point.y - cursor.y)
            running += step
            samples.append(point)
            distances.append(running)
            cursor = point
        }
        if !targets.isEmpty {
            samples.append(cursor)
            distances.append(0)
        }
        for (index, target) in targets.enumerated() {
            append(CGPoint(x: SidebarUnreadWire.trunkX, y: target.y - target.cornerRadius))
            // Sample the quarter-round so the spark follows the curve rather
            // than cutting the corner. Eight steps is under a pixel of error at
            // a 14pt radius.
            let control = CGPoint(x: SidebarUnreadWire.trunkX, y: target.y)
            let end = CGPoint(x: SidebarUnreadWire.trunkX + target.cornerRadius, y: target.y)
            let start = cursor
            for step in 1...8 {
                let t = CGFloat(step) / 8
                let oneMinus = 1 - t
                let point = CGPoint(
                    x: oneMinus * oneMinus * start.x + 2 * oneMinus * t * control.x + t * t * end.x,
                    y: oneMinus * oneMinus * start.y + 2 * oneMinus * t * control.y + t * t * end.y
                )
                append(point)
            }
            append(CGPoint(x: target.endX, y: target.y))
            if index < targets.count - 1 {
                // Pen up: the next branch continues from the trunk at this y.
                cursor = CGPoint(x: SidebarUnreadWire.trunkX, y: target.y)
            }
        }

        self.targets = targets
        self.path = path
        self.samples = samples
        self.distances = distances
        self.length = running
    }

    /// Point `fraction` of the way along the drawn path, for the spark.
    func point(at fraction: Double) -> CGPoint {
        guard !samples.isEmpty, length > 0 else {
            return CGPoint(x: SidebarUnreadWire.trunkX, y: 0)
        }
        let wanted = CGFloat(min(1, max(0, fraction))) * length
        guard wanted > 0 else { return samples[0] }
        // Walk the cumulative table; a handful of samples per branch, so a
        // linear scan beats any index structure.
        for index in distances.indices where distances[index] >= wanted {
            guard index > 0 else { return samples[0] }
            let previous = distances[index - 1]
            let span = distances[index] - previous
            let t = span > 0 ? (wanted - previous) / span : 0
            let a = samples[index - 1]
            let b = samples[index]
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        return samples[samples.count - 1]
    }
}

// MARK: - Views

/// Reports unread row frames up to the tree, so the wire is drawn against the
/// rows' *actual* laid-out positions. A row that is folded, filtered out or not
/// realized simply never reports, and its wire is never drawn — which is exactly
/// the prototype's "folded folders get no wires" rule, obtained for free.
struct UnreadRowFramePreference: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// `.flow-wire` — draws the track, the flowing dash, the landing dots and the
/// travelling spark for one folder.
struct ProjectUnreadWire: View {
    let geometry: UnreadWireGeometry
    /// The wire speaks in the folder's signal colour: gold for "results are
    /// waiting", orange for "a task is blocked on you". `tint` is the track,
    /// `beam` the travelling dash, `spark` the delivery dot — the same three
    /// roles the theme gives the unread pair.
    var tint: Color = Theme.taskUnread
    var beam: Color = Theme.unreadWire
    var sparkColor: Color = Theme.unreadWireSpark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if geometry.isEmpty {
            Color.clear
        } else if reduceMotion {
            // The prototype's reduced-motion rule: the route stays (it is the
            // information), the flow and the spark go (a frozen dash offset is
            // just an odd-looking pattern, and a stopped spark is a stray dot).
            canvas(dashPhase: 0, spark: nil)
        } else {
            TimelineView(.animation(minimumInterval: SidebarUnreadGuide.frameInterval)) { context in
                let instant = context.date.timeIntervalSinceReferenceDate
                let cycleFraction = instant.truncatingRemainder(dividingBy: SidebarUnreadWire.sparkCycle)
                    / SidebarUnreadWire.sparkCycle
                let opacity = SidebarUnreadWire.sparkOpacity(cycleFraction: cycleFraction)
                canvas(
                    dashPhase: SidebarUnreadWire.dashPhase(at: context.date),
                    spark: opacity > 0
                        ? (point: geometry.point(at: SidebarUnreadWire.sparkProgress(cycleFraction: cycleFraction)),
                           opacity: opacity)
                        : nil
                )
            }
        }
    }

    private func canvas(dashPhase: CGFloat, spark: (point: CGPoint, opacity: Double)?) -> some View {
        Canvas { context, _ in
            // Track: always there, so the route is readable at any phase.
            context.stroke(
                geometry.path,
                with: .color(tint.opacity(SidebarUnreadWire.trackOpacity)),
                style: StrokeStyle(lineWidth: SidebarUnreadWire.trackLineWidth, lineCap: .round)
            )
            // Flow: the same path, dashed and lit.
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: tint.opacity(0.8), radius: 3))
                layer.stroke(
                    geometry.path,
                    with: .color(beam.opacity(SidebarUnreadWire.flowOpacity)),
                    style: StrokeStyle(
                        lineWidth: SidebarUnreadWire.flowLineWidth,
                        lineCap: .round,
                        dash: SidebarUnreadWire.dash,
                        dashPhase: dashPhase
                    )
                )
            }
            // Landing dots, pressed onto each row's rail.
            for target in geometry.targets {
                let rect = CGRect(
                    x: target.endX - SidebarUnreadWire.dotRadius,
                    y: target.y - SidebarUnreadWire.dotRadius,
                    width: SidebarUnreadWire.dotRadius * 2,
                    height: SidebarUnreadWire.dotRadius * 2
                )
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: tint.opacity(0.9), radius: 5))
                    layer.fill(Path(ellipseIn: rect), with: .color(beam))
                }
            }
            if let spark {
                let rect = CGRect(
                    x: spark.point.x - SidebarUnreadWire.sparkRadius,
                    y: spark.point.y - SidebarUnreadWire.sparkRadius,
                    width: SidebarUnreadWire.sparkRadius * 2,
                    height: SidebarUnreadWire.sparkRadius * 2
                )
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: tint.opacity(0.95), radius: 6))
                    layer.fill(Path(ellipseIn: rect), with: .color(sparkColor.opacity(spark.opacity)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
