import SwiftUI

/// `.flow-wire` — the folder → task wire, ported from `prototype-gui-v5.html`.
///
/// One neutral trunk runs down the folder gutter (`x = 10`); every visible row
/// gets a rounded branch into its avatar tile (idle rows keep a static track,
/// stateful rows add a static state-coloured line plus crisp particles). This
/// is the performance-first variant from `prototype-gui-v5-perf.html`: flow
/// lines and border arcs are static, particles are reduced by one per state and
/// drawn without glow, and the unread delivery spark is gone. Cadences stay:
///   • trunk        static coloured rail (no dash animation)
///   • running     1.05s linear   → 2 small circles (conveyor)
///   • unread      0.90s linear   → 1 large bright circle
///   • input       0.78s linear   → 1 medium breathing circle
///   • approval    0.60s steps(4) → 1 square hopping twice (a knock)
///   • failure     0.42s steps(5) → 2 diamonds flickering (alarm)
///
/// Rendering notes (performance): all motion is drawn by Core Animation layers
/// in `SidebarWireRenderer` on the render server; there is no per-frame
/// `TimelineView`/`Canvas` redraw while SwiftUI re-evaluates the sidebar.
/// Reduce Motion keeps the tracks and arcs static and drops the moving
/// particles. The geometry below stays pure so every path, polyline and
/// particle schedule is unit-testable without rendering a frame.
enum SidebarUnreadWire {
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

    static func reportsWire(
        isRunning: Bool, hasUnread: Bool, isAttention: Bool, isSelected: Bool,
        isDone: Bool = false, isServing: Bool = false
    ) -> Bool {
        StatusFlowKind.forRow(
            isRunning: isRunning,
            isServing: isServing,
            isAttention: isAttention,
            hasUnread: hasUnread,
            isSelected: isSelected,
            isDone: isDone
        ) != nil
    }

    /// Most urgent live kind in a folder — drives the trunk's travelling
    /// beads so the vertical bus always visibly carries flow.
    static func dominantKind(in kinds: [StatusFlowKind]) -> StatusFlowKind? {
        let rank: [StatusFlowKind: Int] = [
            .failure: 6, .attention: 5, .input: 4, .unread: 3, .done: 2, .running: 1,
            .serving: 1,
        ]
        return kinds.max { (rank[$0] ?? 0) < (rank[$1] ?? 0) }
    }

    /// `.wire-track` — the shared route. Cool neutral grey-blue in both
    /// themes (prototype `--wire-rgb`): dark 170,188,220 / light 86,110,150.
    /// Inactive lines halve the previous strength; active ones lift.
    @MainActor
    static var neutralTrack: Color { Theme.sidebarWireNeutral }
    /// Static trunk: always present as a continuous base line (idle folders
    /// keep a visible faint rail; active folders lift it clearly) so the
    /// vertical guide never disappears between dash cycles.
    static let trunkIdleOpacity: Double = 0.07
    static let trunkActiveOpacity: Double = 0.30
    /// Static track under a stateful branch (flow overlays it).
    static let branchActiveOpacity: Double = 0.18
    /// Idle branch fades trunk → tile: `.042 → .021 → .006`.
    static let idleBranchStartOpacity: Double = 0.042
    static let idleBranchMidOpacity: Double = 0.021
    static let idleBranchEndOpacity: Double = 0.006
    static let trackLineWidth: CGFloat = 1.5
    static let trackOpacity: Double = 1

    /// Continuous beads sliding down the trunk (always visible, staggered).
    static let trunkBeadCount = 3
    static let trunkBeadCycle: TimeInterval = 1.8
    static let trunkBeadRadius: CGFloat = 1.7

    /// v5 trunk flow: icy-blue dashed bus, 1.9pt at 72% opacity, 0.72s a lap.
    @MainActor
    static var trunkFlowColor: Color { Theme.sidebarFlowRunning }
    static let trunkDash: [CGFloat] = [18, 14]
    static let trunkSpeed: CGFloat = 32 / 0.72
    static let trunkFlowWidth: CGFloat = 1.9
    static let trunkFlowOpacity: Double = 0.72

    /// `.wire-flow` — thin travelling light over a dim structural track.
    static let flowLineWidth: CGFloat = 2.2
    static let flowOpacity: Double = 0.92

    /// `stroke-dasharray: 17 15` — period 32. The per-kind speeds come from
    /// `StatusFlowKind.dashSpeed`, so a lap still spans 32 units.
    static let dash: [CGFloat] = [17, 15]
    static var dashPeriod: CGFloat { dash.reduce(0, +) }

    /// `.wire-spark { r: 3 }`, unread only. 2.1s per delivery: leaves at 0,
    /// reaches the end by 42%, fades out by 44%, then stays dark.
    static let sparkRadius: CGFloat = 3
    static let sparkCycle: TimeInterval = 2.1
    static let sparkTravelFraction: Double = 0.42
    static let sparkFadeInEnd: Double = 0.03
    static let sparkHoldEnd: Double = 0.38
    static let sparkFadeOutEnd: Double = 0.44

    /// `.flow-wire` geometry, mirrored from `commitWires`.
    static let trunkX: CGFloat = 10
    static let landingX: CGFloat = 20
    static let minimumEndX: CGFloat = landingX
    static let minimumDrop: CGFloat = 8
    static let cornerRange: ClosedRange<CGFloat> = 5...9
    static let cornerFactor: CGFloat = 0.30

    /// Named space every unread row reports its frame in.
    static let rowSpaceName = "sidebar.tasks"

    /// Perf-mode particle table (v5 counts reduced by one per state):
    /// shape / radius / count / cadence / cycle per state.
    static func particleStyle(for kind: StatusFlowKind) -> WireParticleStyle {
        switch kind {
        case .running, .serving:
            // 常驻 flows exactly like 运行中: stopping/restarting the particles
            // on every CPU-output quiet flip is what made the wire read as
            // intermittent next to the prototype's always-on conveyor.
            return WireParticleStyle(
                count: 2, radius: 1.3, shape: .circle, stepped: false,
                moveKeyPoints: nil, moveKeyTimes: nil,
                fadeValues: [0, 1, 1, 0], fadeKeyTimes: [0, 0.12, 0.82, 1],
                cycle: 1.05, glowRadius: 2
            )
        case .unread:
            return WireParticleStyle(
                count: 1, radius: 1.8, shape: .circle, stepped: false,
                moveKeyPoints: nil, moveKeyTimes: nil,
                fadeValues: [0, 1, 1, 0], fadeKeyTimes: [0, 0.2, 0.85, 1],
                cycle: 0.9, glowRadius: 4
            )
        case .input:
            return WireParticleStyle(
                count: 1, radius: 1.5, shape: .circle, stepped: false,
                moveKeyPoints: nil, moveKeyTimes: nil,
                fadeValues: [0, 0.7, 1, 0.7, 0], fadeKeyTimes: [0, 0.25, 0.5, 0.75, 1],
                cycle: 0.78, glowRadius: 2
            )
        case .attention:
            return WireParticleStyle(
                count: 1, radius: 1.6, shape: .square, stepped: true,
                moveKeyPoints: [0, 0.5, 1], moveKeyTimes: [0, 0.5, 1],
                fadeValues: [0, 1, 0.15, 1, 0], fadeKeyTimes: [0, 0.2, 0.5, 0.7, 1],
                cycle: 0.6, glowRadius: 3
            )
        case .failure:
            return WireParticleStyle(
                count: 2, radius: 1.7, shape: .diamond, stepped: true,
                moveKeyPoints: [0, 0.2, 0.4, 0.6, 0.8, 1],
                moveKeyTimes: [0, 0.2, 0.4, 0.6, 0.8, 1],
                fadeValues: [0, 1, 0, 1, 0, 1, 0],
                fadeKeyTimes: [0, 0.15, 0.3, 0.5, 0.65, 0.8, 1],
                cycle: 0.42, glowRadius: 4
            )
        case .done:
            return WireParticleStyle(
                count: 1, radius: 1.4, shape: .circle, stepped: false,
                moveKeyPoints: nil, moveKeyTimes: nil,
                fadeValues: [0, 1, 1, 0], fadeKeyTimes: [0, 0.15, 0.85, 1],
                cycle: 1.2, glowRadius: 2
            )
        }
    }

    /// One branch-flow lap covers 32 units — the prototype's
    /// `stroke-dashoffset: 0 → -32` keyframes. Every state's dash pattern
    /// divides 32 (approval/failure sum to 16), so stepping a full lap keeps
    /// their original `steps(n)` cadence instead of doubling its frequency.
    static func flowLapDuration(for kind: StatusFlowKind) -> CFTimeInterval {
        CFTimeInterval(dashPeriod / kind.dashSpeed)
    }

    /// Dash offset at a wall-clock instant, in the path's own units. Negative
    /// so dashes move folder → task. Derived from the date so every wire
    /// shares a phase.
    static func dashPhase(at date: Date) -> CGFloat {
        dashPhase(at: date, speed: trunkSpeed, period: 32, steps: nil)
    }

    /// Per-kind phase. `steps` emulates CSS `steps(n, end)`: the light advances
    /// in discrete jumps rather than gliding (待确认 knocks, 失败 alarms).
    static func dashPhase(
        at date: Date, speed: CGFloat, period: CGFloat, steps: Int?
    ) -> CGFloat {
        let travelled = CGFloat(date.timeIntervalSinceReferenceDate) * speed
        var raw = travelled.truncatingRemainder(dividingBy: period)
        // Snap an FP remainder that landed a hair below the period onto 0 so
        // a lap boundary never flashes a near-full-period negative offset.
        if period - raw < 1e-6 { raw = 0 }
        guard let steps, steps > 0 else { return -raw }
        let quantum = period / CGFloat(steps)
        return -(raw / quantum).rounded(.down) * quantum
    }

    static func dashPhase(at date: Date, for kind: StatusFlowKind) -> CGFloat {
        dashPhase(at: date, speed: kind.dashSpeed, period: kind.dash.reduce(0, +), steps: kind.stepCount)
    }

    /// Spark progress, `0...1`, along its delivery path.
    static func sparkProgress(cycleFraction: Double) -> Double {
        let f = cycleFraction - floor(cycleFraction)
        return min(1, max(0, f / sparkTravelFraction))
    }

    /// SMIL `values="0;1;1;0;0"` at `keyTimes="0;0.03;0.38;0.44;1"`.
    static func sparkOpacity(cycleFraction: Double) -> Double {
        let f = cycleFraction - floor(cycleFraction)
        if f < sparkFadeInEnd {
            return f / sparkFadeInEnd
        }
        if f < sparkHoldEnd { return 1 }
        if f < sparkFadeOutEnd {
            return 1 - (f - sparkHoldEnd) / (sparkFadeOutEnd - sparkHoldEnd)
        }
        return 0
    }
}

// MARK: - Particle style

enum WireParticleShape: Equatable {
    case circle
    case square
    case diamond
}

/// One state's particle choreography, straight from `PARTICLE_STYLE`.
struct WireParticleStyle: Equatable {
    let count: Int
    let radius: CGFloat
    let shape: WireParticleShape
    /// `calcMode="discrete"` with `keyPoints` — positions jump instead of gliding.
    let stepped: Bool
    let moveKeyPoints: [Double]?
    let moveKeyTimes: [Double]?
    let fadeValues: [Double]
    let fadeKeyTimes: [Double]
    let cycle: TimeInterval
    let glowRadius: CGFloat

    func progress(at fraction: Double) -> Double {
        let f = fraction - floor(fraction)
        if stepped, let points = moveKeyPoints, let times = moveKeyTimes {
            var index = 0
            let n = min(points.count, times.count)
            for i in 0..<n where f >= times[i] { index = i }
            return points[index]
        }
        return f
    }

    func opacity(at fraction: Double) -> Double {
        let f = fraction - floor(fraction)
        return Self.sample(values: fadeValues, keyTimes: fadeKeyTimes, at: f)
    }

    /// Piecewise-linear `animate values/keyTimes` interpolation.
    static func sample(values: [Double], keyTimes: [Double], at t: Double) -> Double {
        guard let first = values.first else { return 0 }
        guard let firstTime = keyTimes.first else { return first }
        if t <= firstTime { return first }
        let n = min(values.count, keyTimes.count)
        for i in 1..<n where t <= keyTimes[i] {
            let t0 = keyTimes[i - 1]
            let t1 = keyTimes[i]
            let span = t1 - t0
            guard span > 0 else { return values[i] }
            let u = (t - t0) / span
            return values[i - 1] + (values[i] - values[i - 1]) * u
        }
        return values.last ?? first
    }
}

// MARK: - Geometry

/// One branch's landing point plus its state.
struct UnreadWireTarget: Equatable, Identifiable {
    let id: UUID
    let y: CGFloat
    let drop: CGFloat
    let endX: CGFloat
    let cornerRadius: CGFloat
    /// nil for an idle / finished row: static structural branch only.
    var kind: StatusFlowKind? = .unread
}

/// A polyline with cumulative distances, for placing particles/sparks along
/// a branch without touching `Path` trimming every frame.
struct WirePolyline: Equatable {
    let points: [CGPoint]
    let distances: [CGFloat]
    let length: CGFloat

    static func make(_ raw: [CGPoint]) -> WirePolyline {
        var points: [CGPoint] = []
        var distances: [CGFloat] = []
        var running: CGFloat = 0
        for point in raw {
            if let previous = points.last {
                running += hypot(point.x - previous.x, point.y - previous.y)
            }
            points.append(point)
            distances.append(running)
        }
        return WirePolyline(points: points, distances: distances, length: running)
    }

    func point(at fraction: Double) -> CGPoint {
        guard let first = points.first else { return .zero }
        guard points.count > 1, length > 0 else { return first }
        let wanted = CGFloat(min(1, max(0, fraction))) * length
        guard wanted > 0 else { return first }
        for index in 1..<points.count where distances[index] >= wanted {
            let previous = distances[index - 1]
            let span = distances[index] - previous
            let t = span > 0 ? (wanted - previous) / span : 0
            let a = points[index - 1]
            let b = points[index]
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        return points[points.count - 1]
    }
}

/// Pure geometry: frames in → path out.
struct UnreadWireGeometry {
    let targets: [UnreadWireTarget]
    /// Combined path — trunk + every branch, pen lifted between branches.
    let path: Path
    let trunkPath: Path
    /// Folder head bottom (the trunk's origin).
    let headBottom: CGFloat
    /// Y of the last row whose branch carries a live state (running / waiting /
    /// unread / failed / done-as-flow); nil when every row is idle. The trunk
    /// only connects this far with live flow — rows below fade to a quiet rail.
    let activeTrunkEndY: CGFloat?
    /// Header → last live row (drawn with the active track + flow + beads).
    let activeTrunkPath: Path
    /// Last live row → last visible row (faint static rail, never disappears).
    let idleTrunkPath: Path
    let branchPaths: [Path]
    /// Per-branch sample polylines, aligned with `targets`.
    let branchPolylines: [WirePolyline]
    /// For unread branches: trunk-from-exit + branch, the spark's ride.
    let ridePolylines: [WirePolyline?]
    /// Flattened whole-route polyline (legacy spark helper / tests).
    let samples: [CGPoint]
    let distances: [CGFloat]
    let length: CGFloat

    var isEmpty: Bool { targets.isEmpty }

    init(plainRowFrames: [(id: UUID, frame: CGRect)], headBottom: CGFloat) {
        self.init(
            rowFrames: plainRowFrames.map { (id: $0.id, frame: $0.frame, kind: StatusFlowKind.unread) },
            headBottom: headBottom
        )
    }

    init(rowFrames: [(id: UUID, frame: CGRect, kind: StatusFlowKind)], headBottom: CGFloat) {
        self.init(
            resolvedRows: rowFrames.map { ($0.id, $0.frame, $0.kind, SidebarUnreadWire.landingX) },
            headBottom: headBottom
        )
    }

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
        var branchPolylines: [WirePolyline] = []
        var ridePolylines: [WirePolyline?] = []
        if !targets.isEmpty {
            trunkPath.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom))
            trunkPath.addLine(to: CGPoint(x: SidebarUnreadWire.trunkX, y: targets[targets.count - 1].y))
            path.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom))
            for (index, target) in targets.enumerated() {
                let start = CGPoint(x: SidebarUnreadWire.trunkX, y: target.y - target.cornerRadius)
                let control = CGPoint(x: SidebarUnreadWire.trunkX, y: target.y)
                let curveEnd = CGPoint(x: SidebarUnreadWire.trunkX + target.cornerRadius, y: target.y)
                let end = CGPoint(x: target.endX, y: target.y)

                var branch = Path()
                branch.move(to: start)
                branch.addQuadCurve(to: curveEnd, control: control)
                branch.addLine(to: end)
                branchPaths.append(branch)

                var rawPoints: [CGPoint] = [start]
                for step in 1...8 {
                    let t = CGFloat(step) / 8
                    let oneMinus = 1 - t
                    let point = CGPoint(
                        x: oneMinus * oneMinus * start.x + 2 * oneMinus * t * control.x + t * t * curveEnd.x,
                        y: oneMinus * oneMinus * start.y + 2 * oneMinus * t * control.y + t * t * curveEnd.y
                    )
                    rawPoints.append(point)
                }
                rawPoints.append(end)
                branchPolylines.append(WirePolyline.make(rawPoints))
                if target.kind == .unread {
                    var ride: [CGPoint] = [CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom)]
                    let trunkEnd = CGPoint(x: SidebarUnreadWire.trunkX, y: max(headBottom, target.y - target.cornerRadius))
                    if trunkEnd.y > headBottom + 0.01 { ride.append(trunkEnd) }
                    ride.append(contentsOf: rawPoints)
                    ridePolylines.append(WirePolyline.make(ride))
                } else {
                    ridePolylines.append(nil)
                }

                path.addLine(to: start)
                path.addQuadCurve(to: curveEnd, control: control)
                path.addLine(to: end)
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
                cursor = CGPoint(x: SidebarUnreadWire.trunkX, y: target.y)
            }
        }

        let activeEndY = targets.last(where: { $0.kind != nil })?.y
        var activeTrunk = Path()
        var idleTrunk = Path()
        if let last = targets.last {
            let splitY = min(max(activeEndY ?? headBottom, headBottom), last.y)
            if splitY > headBottom + 0.01 {
                activeTrunk.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: headBottom))
                activeTrunk.addLine(to: CGPoint(x: SidebarUnreadWire.trunkX, y: splitY))
            }
            if last.y > splitY + 0.01 {
                idleTrunk.move(to: CGPoint(x: SidebarUnreadWire.trunkX, y: splitY))
                idleTrunk.addLine(to: CGPoint(x: SidebarUnreadWire.trunkX, y: last.y))
            }
        }

        self.targets = targets
        self.path = path
        self.trunkPath = trunkPath
        self.headBottom = headBottom
        self.activeTrunkEndY = activeEndY
        self.activeTrunkPath = activeTrunk
        self.idleTrunkPath = idleTrunk
        self.branchPaths = branchPaths
        self.branchPolylines = branchPolylines
        self.ridePolylines = ridePolylines
        self.samples = samples
        self.distances = distances
        self.length = running
    }

    /// Point `fraction` of the way along the drawn whole route (legacy helper).
    func point(at fraction: Double) -> CGPoint {
        guard !samples.isEmpty, length > 0 else {
            return CGPoint(x: SidebarUnreadWire.trunkX, y: 0)
        }
        let wanted = CGFloat(min(1, max(0, fraction))) * length
        guard wanted > 0 else { return samples[0] }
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

    /// Position `fraction` along one branch (particles).
    func branchPoint(branchIndex: Int, at fraction: Double) -> CGPoint {
        guard branchPolylines.indices.contains(branchIndex) else { return .zero }
        return branchPolylines[branchIndex].point(at: fraction)
    }

    /// Position `fraction` along one unread spark's ride (trunk start → branch end).
    func ridePoint(branchIndex: Int, at fraction: Double) -> CGPoint {
        guard ridePolylines.indices.contains(branchIndex), let ride = ridePolylines[branchIndex] else {
            return branchPoint(branchIndex: branchIndex, at: fraction)
        }
        return ride.point(at: fraction)
    }
}

// MARK: - Views

/// One wire target: where the row is and which state its branch speaks.
struct WireRowFrame: Equatable {
    let id: UUID
    let frame: CGRect
    let kind: StatusFlowKind?
    var tileLeft: CGFloat? = nil
}

struct UnreadRowFramePreference: PreferenceKey {
    static let defaultValue: [UUID: WireRowFrame] = [:]
    static func reduce(value: inout [UUID: WireRowFrame], nextValue: () -> [UUID: WireRowFrame]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// `.flow-wire` — neutral trunk, per-state flowing branches, particles and
/// the unread-only delivery bead. Geometry comes from `UnreadWireGeometry`
/// (pure, unit-tested); the actual motion is built from Core Animation layers
/// in `SidebarWireRenderer`, so dashes, particles and beads glide on the
/// render server at display cadence instead of ticking SwiftUI timelines.
struct ProjectUnreadWire: View {
    let geometry: UnreadWireGeometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Kept mounted even when the geometry is momentarily empty: tearing the
        // representable down and recreating it would destroy every CA layer and
        // restart the flow. The renderer simply clears its layers for an empty
        // geometry.
        SidebarWireRepresentable(
            geometry: geometry,
            animated: !reduceMotion,
            light: Theme.resolved.isLight
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
