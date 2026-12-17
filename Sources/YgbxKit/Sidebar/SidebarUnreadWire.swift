import SwiftUI

/// `.flow-wire` — the folder → task wire, ported from `prototype-gui-v3.html`.
///
/// A wire now also flows into *running* tasks, not just rows that owe you a
/// look: a live terminal is work in progress, so the pipe is lit while it runs.
/// The prototype only wired unread (finished) rows; the app keeps that rule
/// and adds running as a lower-priority signal (see `Signal`).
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
    /// Which state the folder's wire is speaking for — the same precedence the
    /// folder head's badge uses (`blocked > unread > running`, see
    /// `SidebarWorkspaceRow.fullBody`). One wire per folder, so a folder with
    /// both a running task and an unread result shows the higher-priority hue;
    /// a running-only folder finally gets its own blue pipe.
    enum Signal: Equatable {
        case attention
        case unread
        case running

        static func dominant(attention: Int, unread: Int, running: Int) -> Signal? {
            if attention > 0 { return .attention }
            if unread > 0 { return .unread }
            if running > 0 { return .running }
            return nil
        }
    }

    /// Whether a row earns a branch from the folder's wire. Delegates to the
    /// same `StatusFlowKind.forRow` the row border reads, so the wire and the
    /// border can never disagree about which state a row is speaking.
    static func reportsWire(
        isRunning: Bool, hasUnread: Bool, isAttention: Bool, isSelected: Bool
    ) -> Bool {
        StatusFlowKind.forRow(
            isRunning: isRunning,
            isAttention: isAttention,
            hasUnread: hasUnread,
            isSelected: isSelected
        ) != nil
    }

    /// `.wire-track` — the shared route. Neutral in both themes: it is the
    /// bus, not a state, so no single hue may own it.
    static let trackTint = Color.primary.opacity(0.13)
    static let trunkTint = Color.primary.opacity(0.09)
    /// Branch track: stateful branch / idle row's static structural branch.
    static let branchTrack = Color.primary.opacity(0.13)
    static let idleBranchTrack = Color.primary.opacity(0.11)
    /// The shared bus now carries an icy-blue moving dash whenever any row in
    /// the folder is stateful — visible across the whole folder (v4).
    @MainActor
    static var trunkFlowColor: Color { Theme.sidebarIce }
    static let trunkDash: [CGFloat] = [18, 14]
    static let trunkSpeed: CGFloat = 32 / 1.6
    static let trunkFlowWidth: CGFloat = 1.25
    static let trunkFlowOpacity: Double = 0.46
    static let trackLineWidth: CGFloat = 1.4
    static let trackOpacity: Double = 0.42

    /// `.wire-flow` — thin travelling light over a dim structural track.
    static let flowLineWidth: CGFloat = 1.45
    static let flowOpacity: Double = 0.85

    /// `stroke-dasharray: 17 15` — period 32, and 32/0.5s is the prototype's
    /// 64px/s. Same numbers, so a wire's pulse rate matches the HTML exactly.
    static let dash: [CGFloat] = [17, 15]
    static var dashPeriod: CGFloat { dash.reduce(0, +) }
    static let dashSpeed: CGFloat = 64

    /// `.wire-dot { r: 2 }`, `.wire-spark { r: 2.4 }`.
    static let dotRadius: CGFloat = 2
    static let sparkRadius: CGFloat = 2.1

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
    static let trunkX: CGFloat = 10
    /// Legacy landing x for callers that only pass row frames (tests /
    /// plain frames). Live rows always carry their tile's leading edge, so the
    /// branch plugs into the avatar tile itself.
    static let landingX: CGFloat = 20
    static let minimumEndX: CGFloat = landingX
    static let minimumDrop: CGFloat = 8
    static let cornerRange: ClosedRange<CGFloat> = 5...9
    static let cornerFactor: CGFloat = 0.30

    /// Named space every unread row reports its frame in. One name is enough:
    /// a `.named` space resolves to the *nearest* ancestor that declares it, and
    /// each project's `TaskTreeView` declares its own.
    static let rowSpaceName = "sidebar.tasks"

    /// Dash offset at a wall-clock instant, in the path's own units. Negative
    /// because SwiftUI's `dashPhase` shifts the pattern backwards: decreasing it
    /// over time moves the dashes along the path, folder → task. Derived from the
    /// date (not a per-view counter) so every wire in the sidebar shares a phase.
    static func dashPhase(at date: Date) -> CGFloat {
        dashPhase(at: date, speed: dashSpeed, period: dashPeriod, steps: nil)
    }

    /// Per-kind phase. `steps` emulates CSS `steps(n, end)`: the light advances
    /// in discrete jumps rather than gliding, which is what makes 待确认 read
    /// as a knock and 失败 as an alarm instead of just "a faster normal".
    static func dashPhase(
        at date: Date, speed: CGFloat, period: CGFloat, steps: Int?
    ) -> CGFloat {
        let travelled = CGFloat(date.timeIntervalSinceReferenceDate) * speed
        let raw = travelled.truncatingRemainder(dividingBy: period)
        guard let steps, steps > 0 else { return -raw }
        // The whole travel spans exactly one pattern period; n steps means n
        // equal quanta. Snap the raw offset down to the nearest quantum.
        let quantum = period / CGFloat(steps)
        return -(raw / quantum).rounded(.down) * quantum
    }

    static func dashPhase(at date: Date, for kind: StatusFlowKind) -> CGFloat {
        dashPhase(at: date, speed: kind.dashSpeed, period: kind.dash.reduce(0, +), steps: kind.stepCount)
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
    /// Which state this branch speaks for — nil for an idle / finished row,
    /// whose branch is a static structural track (the route always exists in
    /// v4; only stateful rows flow). The trunk stays neutral.
    var kind: StatusFlowKind? = .unread
}

/// Pure geometry: frames in → path out. Everything the view needs is derived
/// here so the numbers can be asserted without rendering a pixel.
struct UnreadWireGeometry {
    let targets: [UnreadWireTarget]
    /// Combined path — trunk + every branch, pen lifted between branches.
    /// Kept for the spark, which rides the whole route from the folder exit.
    let path: Path
    /// The neutral bus: one straight run down the gutter to the last branch.
    /// Drawn on its own so it can flow slowly without borrowing any state's hue.
    let trunkPath: Path
    /// One path per branch, index-aligned with `targets`. Each is stroked in
    /// that target's own colour / dash / cadence.
    let branchPaths: [Path]
    /// Flattened polyline with cumulative distance — how the spark knows where
    /// "60% along the wire" is. `M` jumps contribute nothing, so the spark glides
    /// from a branch end back onto the trunk instead of teleporting.
    let samples: [CGPoint]
    let distances: [CGFloat]
    let length: CGFloat

    var isEmpty: Bool { targets.isEmpty }

    /// Convenience for callers/tests that treat every row as an unread debt.
    init(plainRowFrames: [(id: UUID, frame: CGRect)], headBottom: CGFloat) {
        self.init(
            rowFrames: plainRowFrames.map { (id: $0.id, frame: $0.frame, kind: StatusFlowKind.unread) },
            headBottom: headBottom
        )
    }

    /// - Parameters:
    ///   - rowFrames: wire-target rows, each with the state its branch speaks
    ///     for, frames in the host's coordinate space. Legacy shape: the
    ///     branch ends at `landingX`.
    ///   - headBottom: the folder head's bottom edge in that same space. The
    ///     trunk starts there; it is the folder's exit.
    init(rowFrames: [(id: UUID, frame: CGRect, kind: StatusFlowKind)], headBottom: CGFloat) {
        self.init(
            resolvedRows: rowFrames.map { ($0.id, $0.frame, $0.kind, SidebarUnreadWire.landingX) },
            headBottom: headBottom
        )
    }

    /// Live v4 signature: every row carries its avatar tile's leading edge so
    /// the branch plugs straight into the tile.
    init(wireFrames: [WireRowFrame], headBottom: CGFloat) {
        self.init(
            resolvedRows: wireFrames.map { row in
                let endX: CGFloat
                if let tileLeft = row.tileLeft {
                    endX = max(SidebarUnreadWire.trunkX + 4, tileLeft - 1)
                } else {
                    endX = SidebarUnreadWire.landingX
                }
                return (row.id, row.frame, row.kind, endX)
            },
            headBottom: headBottom
        )
    }

    private init(
        resolvedRows: [(id: UUID, frame: CGRect, kind: StatusFlowKind?, endX: CGFloat)],
        headBottom: CGFloat
    ) {
        var built: [UnreadWireTarget] = []
        for item in resolvedRows {
            let drop = item.frame.midY - headBottom
            // `filter(it => it.y > 8)` — a row that overlaps the head is not a
            // destination, it is part of the exit.
            guard drop > SidebarUnreadWire.minimumDrop else { continue }
            let endX = item.endX
            let raw = (min(drop - 1, endX - SidebarUnreadWire.trunkX) * SidebarUnreadWire.cornerFactor).rounded()
            let radius = min(
                SidebarUnreadWire.cornerRange.upperBound,
                max(SidebarUnreadWire.cornerRange.lowerBound, raw)
            )
            built.append(UnreadWireTarget(
                id: item.id, y: item.frame.midY, drop: drop, endX: endX,
                cornerRadius: radius, kind: item.kind
            ))
        }
        built.sort { $0.y < $1.y }

        let targets = built
        var path = Path()
        var trunkPath = Path()
        var branchPaths: [Path] = []
        if !targets.isEmpty {
            trunkPath.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom))
            trunkPath.addLine(to: CGPoint(x: SidebarUnreadWire.trunkX, y: targets[targets.count - 1].y))
            path.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom))
            for (index, target) in targets.enumerated() {
                var branch = Path()
                branch.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: target.y - target.cornerRadius))
                branch.addQuadCurve(
                    to: CGPoint(x: SidebarUnreadWire.trunkX + target.cornerRadius, y: target.y),
                    control: CGPoint(x: SidebarUnreadWire.trunkX, y: target.y)
                )
                branch.addLine(to: CGPoint(x: target.endX, y: target.y))
                branchPaths.append(branch)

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
        self.trunkPath = trunkPath
        self.branchPaths = branchPaths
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

/// One wire target: where the row is and which state its branch speaks.
struct WireRowFrame: Equatable {
    let id: UUID
    let frame: CGRect
    /// nil = idle / finished row: still gets a static branch (v4 default wire),
    /// but no flow, no dot, no spark.
    let kind: StatusFlowKind?
    /// Leading edge of this row's avatar tile, in the same tree space. When
    /// present the branch ends here (-1pt) instead of the legacy `landingX`.
    var tileLeft: CGFloat? = nil
}

/// Reports wire-target row frames up to the tree, so the wire is drawn against
/// the rows' *actual* laid-out positions. A row that is folded, filtered out or
/// not realized simply never reports, and its wire is never drawn — which is
/// exactly the prototype's "folded folders get no wires" rule, obtained free.
struct UnreadRowFramePreference: PreferenceKey {
    static let defaultValue: [UUID: WireRowFrame] = [:]
    static func reduce(value: inout [UUID: WireRowFrame], nextValue: () -> [UUID: WireRowFrame]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// `.flow-wire` — neutral trunk, one dashed branch per state, landing dots and
/// the unread-only delivery bead. No folder-level tint: a running branch is
/// blue next to a gold unread branch in the same folder, and neither wins.
struct ProjectUnreadWire: View {
    let geometry: UnreadWireGeometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if geometry.isEmpty {
            Color.clear
        } else if reduceMotion {
            // Routes stay (they are the information); flow and bead go.
            canvas(date: nil, spark: nil)
        } else {
            TimelineView(.animation(minimumInterval: SidebarUnreadGuide.frameInterval)) { context in
                let instant = context.date.timeIntervalSinceReferenceDate
                let cycleFraction = instant.truncatingRemainder(dividingBy: SidebarUnreadWire.sparkCycle)
                    / SidebarUnreadWire.sparkCycle
                let opacity = SidebarUnreadWire.sparkOpacity(cycleFraction: cycleFraction)
                // Only unread rows carry a bead — a live terminal's flow is
                // already continuous, a bead would announce a false delivery.
                let sparkTarget = geometry.targets.first(where: { $0.kind?.showsSpark == true })
                let sparkKind = sparkTarget?.kind
                canvas(
                    date: context.date,
                    spark: sparkKind != nil && opacity > 0
                        ? (point: geometry.point(at: SidebarUnreadWire.sparkProgress(cycleFraction: cycleFraction)),
                           opacity: opacity, tint: sparkKind!.beam, color: sparkKind!.sparkColor)
                        : nil
                )
            }
        }
    }

    private func canvas(
        date: Date?,
        spark: (point: CGPoint, opacity: Double, tint: Color, color: Color)?
    ) -> some View {
        Canvas { context, _ in
            // Neutral bus: a slow, dim dash that says "this folder carries
            // flow" without claiming any one state's colour.
            context.stroke(
                geometry.trunkPath,
                with: .color(SidebarUnreadWire.trunkTint),
                style: StrokeStyle(lineWidth: SidebarUnreadWire.trackLineWidth, lineCap: .round)
            )
            // The shared bus only flows when at least one branch in this
            // folder is stateful — an all-idle folder keeps a static track.
            if let date, geometry.targets.contains(where: { $0.kind != nil }) {
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: SidebarUnreadWire.trunkFlowColor.opacity(0.35), radius: 2))
                    layer.stroke(
                        geometry.trunkPath,
                        with: .color(SidebarUnreadWire.trunkFlowColor.opacity(SidebarUnreadWire.trunkFlowOpacity)),
                        style: StrokeStyle(
                            lineWidth: SidebarUnreadWire.trunkFlowWidth,
                            lineCap: .round,
                            dash: SidebarUnreadWire.trunkDash,
                            dashPhase: SidebarUnreadWire.dashPhase(
                                at: date, speed: SidebarUnreadWire.trunkSpeed,
                                period: SidebarUnreadWire.trunkDash.reduce(0, +), steps: nil
                            )
                        )
                    )
                }
            }

            // One branch per target. Every row gets a branch (v4: the route
            // is always visible); only rows with a live state carry the moving
            // light, in that state's own colour / speed / cadence. An idle
            // branch is just the quiet structural track.
            for (target, branch) in zip(geometry.targets, geometry.branchPaths) {
                if let kind = target.kind {
                    context.stroke(
                        branch,
                        with: .color(SidebarUnreadWire.branchTrack),
                        style: StrokeStyle(lineWidth: SidebarUnreadWire.trackLineWidth, lineCap: .round)
                    )
                    if let date {
                        context.drawLayer { layer in
                            layer.addFilter(.shadow(
                                color: kind.beam.opacity(0.45 * SidebarUnreadWire.flowOpacity),
                                radius: 2
                            ))
                            layer.stroke(
                                branch,
                                with: .color(kind.beam.opacity(SidebarUnreadWire.flowOpacity)),
                                style: StrokeStyle(
                                    lineWidth: SidebarUnreadWire.flowLineWidth,
                                    lineCap: .round,
                                    dash: kind.dash,
                                    dashPhase: SidebarUnreadWire.dashPhase(at: date, for: kind)
                                )
                            )
                        }
                    }
                } else {
                    context.stroke(
                        branch,
                        with: .color(SidebarUnreadWire.idleBranchTrack),
                        style: StrokeStyle(lineWidth: SidebarUnreadWire.trackLineWidth, lineCap: .round)
                    )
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
                    layer.addFilter(.shadow(color: spark.tint.opacity(0.55), radius: 4))
                    layer.fill(Path(ellipseIn: rect), with: .color(spark.color.opacity(spark.opacity)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
