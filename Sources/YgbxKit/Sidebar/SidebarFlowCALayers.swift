import AppKit
import QuartzCore
import SwiftUI

// MARK: - Core Animation port of the sidebar flow

/// Every moving part of the sidebar — folder scan bands, whole-block curtain,
/// folder border arc, task-row scan + perimeter border, avatar state ring,
/// wire dashes, particles and the vertical trunk — is rendered with Core
/// Animation layers driven by the render server instead of SwiftUI
/// `TimelineView`/`Canvas` frames. That is the same execution model as the
/// prototype's CSS animations: motion stays on cadence even while the app's
/// main thread is busy with terminal output, and nothing here re-evaluates
/// SwiftUI state per frame.
///
/// Layers are rebuilt only when their inputs (geometry / state / appearance)
/// change. Animations are anchored to the wall clock (`beginTime` in the past)
/// so all loops running the same cycle stay in phase across surfaces.

@MainActor
enum SidebarFlowPaint {
    static var isLight: Bool { Theme.resolved.isLight }

    static func cg(_ color: Color, _ alpha: CGFloat = 1) -> CGColor {
        let ns = NSColor(color)
        let resolved = ns.usingColorSpace(.sRGB) ?? ns
        let base = resolved.cgColor
        guard alpha < 0.999 else { return base }
        return base.copy(alpha: max(0, alpha)) ?? base
    }
}

/// Common host: flipped, layer-backed and invisible to hit testing.
final class SidebarFlowHostingView: NSView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isGeometryFlipped = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
enum SidebarFlowTiming {
    static func alignedBeginTime(duration: CFTimeInterval, offset: Double) -> CFTimeInterval {
        let now = CACurrentMediaTime()
        let within = now.truncatingRemainder(dividingBy: duration)
        return now - within - offset * duration
    }

    static func linear(_ layer: CALayer, keyPath: String, from: Any, to: Any,
                       duration: CFTimeInterval, offset: Double = 0, key: String) {
        let anim = CABasicAnimation(keyPath: keyPath)
        anim.fromValue = from
        anim.toValue = to
        anim.duration = duration
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.beginTime = alignedBeginTime(duration: duration, offset: offset)
        anim.isRemovedOnCompletion = false
        layer.add(anim, forKey: key)
    }

    static func keyframes(_ layer: CALayer, keyPath: String, values: [Any],
                          keyTimes: [NSNumber]?, duration: CFTimeInterval,
                          offset: Double = 0, key: String, discrete: Bool = false) {
        let anim = CAKeyframeAnimation(keyPath: keyPath)
        anim.values = values
        anim.keyTimes = keyTimes
        anim.duration = duration
        anim.repeatCount = .infinity
        anim.calculationMode = discrete ? .discrete : .linear
        if !discrete { anim.timingFunction = CAMediaTimingFunction(name: .linear) }
        anim.beginTime = alignedBeginTime(duration: duration, offset: offset)
        anim.isRemovedOnCompletion = false
        layer.add(anim, forKey: key)
    }

    /// `lineDashPhase` lap. `steps == nil` glides; otherwise CSS
    /// `steps(n, end)` is emulated with discrete keyframes.
    static func dashPhase(on layer: CAShapeLayer, period: CGFloat, duration: CFTimeInterval,
                          steps: Int?, offset: Double = 0, key: String) {
        if let steps, steps > 0 {
            let n = steps
            var values: [NSNumber] = []
            var times: [NSNumber] = []
            for i in 0...n {
                values.append(NSNumber(value: Double(-period * CGFloat(i) / CGFloat(n))))
                times.append(NSNumber(value: Double(i) / Double(n)))
            }
            keyframes(layer, keyPath: "lineDashPhase", values: values, keyTimes: times,
                      duration: duration, offset: offset, key: key, discrete: true)
        } else {
            linear(layer, keyPath: "lineDashPhase", from: NSNumber(value: 0),
                   to: NSNumber(value: Double(-period)), duration: duration,
                   offset: offset, key: key)
        }
    }

    /// Band sweep from fully off the left edge to fully off the right edge,
    /// linear across the whole lap. Two bands half a lap apart mean one is
    /// always crossing — no rest gap.
    static func sweep(_ layer: CALayer, bandWidth: CGFloat, duration: CFTimeInterval, offset: Double) {
        linear(layer, keyPath: "transform.translation.x",
               from: NSNumber(value: Double(-bandWidth)),
               to: NSNumber(value: Double(bandWidth * SidebarFlowMotion.scanEndTranslation + bandWidth * 0.0001)),
               duration: duration, offset: offset, key: "sweep")
    }
}

// MARK: - Gradient band factory

@MainActor
enum SidebarFlowGradients {
    static let rowScanStops: [(CGFloat, CGFloat)] = [
        (0.000, 0.000), (0.250, 0.060), (0.500, 0.150), (0.700, 0.260),
        (0.820, 0.400), (0.880, 0.520), (0.910, 0.600), (0.935, 0.520),
        (0.960, 0.320), (0.985, 0.120), (1.000, 0.000),
    ]

    static let headScanStops: [(CGFloat, CGFloat)] = [
        (0.000, 0.000), (0.250, 0.060), (0.500, 0.150), (0.700, 0.260),
        (0.820, 0.400), (0.880, 0.520), (0.910, 0.620), (0.935, 0.520),
        (0.960, 0.320), (0.985, 0.120), (1.000, 0.000),
    ]

    static let curtainScanStops: [(CGFloat, CGFloat)] = [
        (0.000, 0.000), (0.340, 0.028), (0.620, 0.062), (0.820, 0.105),
        (0.910, 0.155), (0.960, 0.200), (0.992, 0.085), (1.000, 0.000),
    ]

    static func band(width: CGFloat, height: CGFloat, color: CGColor,
                     stops: [(CGFloat, CGFloat)]) -> CAGradientLayer {
        let layer = CAGradientLayer()
        layer.type = .axial
        layer.frame = CGRect(x: 0, y: 0, width: max(1, width), height: max(1, height))
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        layer.colors = stops.map { color.copy(alpha: $0.1) ?? color }
        layer.locations = stops.map { NSNumber(value: Double($0.0)) }
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        return layer
    }
}

// MARK: - Folder scan + border arc

struct SidebarFolderFlowRepresentable: NSViewRepresentable {
    let size: CGSize
    let light: Bool

    func makeNSView(context: Context) -> SidebarFlowHostingView {
        SidebarFlowHostingView(frame: .zero)
    }

    func updateNSView(_ view: SidebarFlowHostingView, context: Context) {
        let sig = FolderFlowSignature(size: size, light: light)
        guard context.coordinator.signature != sig else { return }
        context.coordinator.signature = sig
        SidebarFolderFlowRenderer.build(view: view, size: size)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var signature: FolderFlowSignature?
    }
}

struct FolderFlowSignature: Equatable {
    let width: CGFloat
    let height: CGFloat
    let light: Bool
    init(size: CGSize, light: Bool) {
        self.width = size.width
        self.height = size.height
        self.light = light
    }
}

@MainActor
enum SidebarFolderFlowRenderer {
    static func build(view: NSView, size: CGSize) {
        guard let root = view.layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = size.width, h = size.height
        guard w > 1, h > 1 else { return }

        let base = SidebarFlowPaint.cg(Theme.sidebarScanBase)
        let mid = SidebarFlowPaint.cg(Theme.sidebarScanMid)
        let edge = SidebarFlowPaint.cg(Theme.sidebarScanEdge)
        let cycle = SidebarFlowMotion.scanCycle
        let bw = w * SidebarFlowMotion.scanBandWidthFraction

        // ① whole-block light curtain
        let curtain = CALayer()
        curtain.frame = CGRect(x: 0, y: 0, width: w, height: h)
        curtain.cornerRadius = SidebarFlowMotion.folderCornerRadius
        curtain.masksToBounds = true
        let vMask = CAGradientLayer()
        vMask.frame = curtain.bounds
        vMask.startPoint = CGPoint(x: 0.5, y: 0)
        vMask.endPoint = CGPoint(x: 0.5, y: 1)
        let solid = min(1, SidebarFlowMotion.projScanTopSolidHeight / h)
        let half = max(solid, min(1, SidebarFlowMotion.projScanFadeHalfHeight / h))
        vMask.colors = [
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: 0.45),
            CGColor(gray: 0, alpha: 0),
        ]
        vMask.locations = [0, NSNumber(value: Double(solid)), NSNumber(value: Double(half)), 1]
        curtain.mask = vMask
        root.addSublayer(curtain)
        addBands(to: curtain, height: h, bandWidth: bw, color: base,
                 stops: SidebarFlowGradients.curtainScanStops, cycle: cycle)

        // ② header scan
        let headH = min(h, Theme.sidebarFolderRowHeight)
        let head = CALayer()
        head.frame = CGRect(x: 0, y: 0, width: w, height: headH)
        head.cornerRadius = SidebarFlowMotion.folderCornerRadius
        head.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        head.masksToBounds = true
        root.addSublayer(head)
        addBands(to: head, height: headH, bandWidth: bw, color: base,
                 stops: SidebarFlowGradients.headScanStops, cycle: cycle)

        // ③ arc riding the rounded border
        let borderRect = CGRect(x: 1, y: 1, width: max(0, w - 2), height: max(0, h - 2))
        let radius = SidebarFlowMotion.borderCornerRadius
        let path = CGPath(roundedRect: borderRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let perimeter = SidebarFlowMotion.borderPerimeter(width: w, height: h)
        let dash = SidebarFlowMotion.borderDash(perimeter: perimeter)

        let track = CAShapeLayer()
        track.path = path
        track.fillColor = nil
        track.strokeColor = base.copy(alpha: 0.14) ?? base
        track.lineWidth = 1.2
        root.addSublayer(track)

        let style = DashStyleBuilder(dash: dash)
        let arcStrength = CGFloat(Theme.sidebarScanArcStrength)
        let halo = CAShapeLayer()
        halo.path = path
        halo.fillColor = nil
        halo.strokeColor = mid.copy(alpha: 0.20 * arcStrength) ?? mid
        halo.lineWidth = 5
        halo.lineCap = .round
        halo.lineDashPattern = style.pattern
        halo.lineDashPhase = 0
        root.addSublayer(halo)
        SidebarFlowTiming.dashPhase(on: halo, period: perimeter, duration: cycle, steps: nil, key: "arc")

        let arc = CAShapeLayer()
        arc.path = path
        arc.fillColor = nil
        arc.strokeColor = edge.copy(alpha: 0.85 * arcStrength) ?? edge
        arc.lineWidth = 2
        arc.lineCap = .round
        arc.lineDashPattern = style.pattern
        arc.lineDashPhase = 0
        root.addSublayer(arc)
        SidebarFlowTiming.dashPhase(on: arc, period: perimeter, duration: cycle, steps: nil, key: "arc")
    }

    private static func addBands(to container: CALayer, height: CGFloat,
                                 bandWidth: CGFloat, color: CGColor,
                                 stops: [(CGFloat, CGFloat)], cycle: CFTimeInterval) {
        for offset in [0.0, SidebarFlowMotion.scanPhaseOffset] {
            let band = SidebarFlowGradients.band(
                width: bandWidth, height: height, color: color, stops: stops
            )
            band.actions = ["transform": NSNull(), "position": NSNull(), "bounds": NSNull()]
            container.addSublayer(band)
            SidebarFlowTiming.sweep(band, bandWidth: bandWidth, duration: cycle, offset: offset)
        }
    }
}

struct DashStyleBuilder {
    let pattern: [NSNumber]
    init(dash: [CGFloat]) {
        self.pattern = dash.map { NSNumber(value: Double($0)) }
    }
}

// MARK: - Row scan + row perimeter border

struct SidebarRowFlowRepresentable: NSViewRepresentable {
    let frames: [WireRowFrame]
    let animated: Bool
    let light: Bool

    func makeNSView(context: Context) -> SidebarFlowHostingView {
        SidebarFlowHostingView(frame: .zero)
    }

    func updateNSView(_ view: SidebarFlowHostingView, context: Context) {
        let ordered = frames.sorted {
            if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
            return $0.id.uuidString < $1.id.uuidString
        }
        let sig = RowFlowSignature(frames: ordered, animated: animated, light: light)
        guard context.coordinator.signature != sig else { return }
        context.coordinator.signature = sig
        SidebarRowFlowRenderer.build(view: view, frames: ordered, animated: animated)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var signature: RowFlowSignature?
    }
}

struct RowFlowSignature: Equatable {
    let frames: [WireRowFrame]
    let animated: Bool
    let light: Bool
}

@MainActor
enum SidebarRowFlowRenderer {
    static func build(view: NSView, frames: [WireRowFrame], animated: Bool) {
        guard let root = view.layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }

        let active = frames.filter { $0.kind != nil && $0.frame.width > 1 && $0.frame.height > 1 }
            .sorted { $0.frame.minY < $1.frame.minY }
        for row in active {
            guard let kind = row.kind else { continue }
            let rect = row.frame
            let color = SidebarFlowPaint.cg(kind.beam)

            if animated {
                let bw = rect.width * SidebarFlowMotion.scanBandWidthFraction
                let cycle = SidebarFlowMotion.rowScanCycle(for: kind)
                let clip = CALayer()
                clip.frame = rect
                clip.cornerRadius = 10
                clip.masksToBounds = true
                clip.actions = ["bounds": NSNull(), "position": NSNull()]
                root.addSublayer(clip)
                for offset in [0.0, SidebarFlowMotion.scanPhaseOffset] {
                    let band = SidebarFlowGradients.band(
                        width: bw, height: rect.height, color: color,
                        stops: SidebarFlowGradients.rowScanStops
                    )
                    clip.addSublayer(band)
                    SidebarFlowTiming.sweep(band, bandWidth: bw, duration: cycle, offset: offset)
                }
            }

            let borderRect = rect.insetBy(dx: 0.75, dy: 0.75)
            let radius = min(9.5, borderRect.height / 2)
            let path = CGPath(roundedRect: borderRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            let perimeter = SidebarFlowMotion.roundedRectPerimeter(
                width: borderRect.width, height: borderRect.height, cornerRadius: radius
            )
            let style = SidebarFlowMotion.rowBorderStyle(for: kind)
            let dash = SidebarFlowMotion.normalizedDash(style.dash, perimeter: perimeter)
            let pattern = dash.map { NSNumber(value: Double($0)) }

            let track = CAShapeLayer()
            track.path = path
            track.fillColor = nil
            track.strokeColor = color.copy(alpha: 0.16) ?? color
            track.lineWidth = 1
            track.lineCap = .round
            root.addSublayer(track)

            let halo = CAShapeLayer()
            halo.path = path
            halo.fillColor = nil
            halo.strokeColor = color.copy(alpha: 0.18) ?? color
            halo.lineWidth = 4.6
            halo.lineCap = .round
            halo.lineDashPattern = pattern
            halo.lineDashPhase = 0
            root.addSublayer(halo)

            let arc = CAShapeLayer()
            arc.path = path
            arc.fillColor = nil
            arc.strokeColor = color.copy(alpha: 0.95) ?? color
            arc.lineWidth = 1.6
            arc.lineCap = .round
            arc.lineDashPattern = pattern
            arc.lineDashPhase = 0
            root.addSublayer(arc)

            if animated {
                SidebarFlowTiming.dashPhase(on: halo, period: perimeter, duration: style.cycle,
                                            steps: style.steps, key: "arc")
                SidebarFlowTiming.dashPhase(on: arc, period: perimeter, duration: style.cycle,
                                            steps: style.steps, key: "arc")
            }
        }
    }
}

// MARK: - Avatar tile state ring

struct SidebarTileRingRepresentable: NSViewRepresentable {
    let kind: StatusFlowKind
    let tileSize: CGFloat
    let animated: Bool
    let light: Bool

    func makeNSView(context: Context) -> SidebarFlowHostingView {
        SidebarFlowHostingView(frame: .zero)
    }

    func updateNSView(_ view: SidebarFlowHostingView, context: Context) {
        let sig = TileRingSignature(kind: kind, tileSize: tileSize, animated: animated, light: light)
        guard context.coordinator.signature != sig else { return }
        context.coordinator.signature = sig
        SidebarTileRingRenderer.build(view: view, kind: kind, tileSize: tileSize, animated: animated)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var signature: TileRingSignature?
    }
}

struct TileRingSignature: Equatable {
    let kind: StatusFlowKind
    let tileSize: CGFloat
    let animated: Bool
    let light: Bool
}

@MainActor
enum SidebarTileRingRenderer {
    static func build(view: NSView, kind: StatusFlowKind, tileSize: CGFloat, animated: Bool) {
        guard let root = view.layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let radius: CGFloat = tileSize <= 22 ? 7 : 8.5
        let rect = CGRect(x: 1, y: 1, width: tileSize, height: tileSize)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let perimeter = SidebarFlowMotion.roundedRectPerimeter(width: tileSize, height: tileSize, cornerRadius: radius)
        let style = SidebarFlowMotion.tileRingStyle(for: kind)
        let dash = SidebarFlowMotion.normalizedDash(style.dash, perimeter: perimeter)
        let pattern = dash.map { NSNumber(value: Double($0)) }
        let color = SidebarFlowPaint.cg(kind.beam)

        let track = CAShapeLayer()
        track.path = path
        track.fillColor = nil
        track.strokeColor = color.copy(alpha: 0.22) ?? color
        track.lineWidth = 1
        track.lineCap = .round
        root.addSublayer(track)

        let halo = CAShapeLayer()
        halo.path = path
        halo.fillColor = nil
        halo.strokeColor = color.copy(alpha: 0.18) ?? color
        halo.lineWidth = 4.2
        halo.lineCap = .round
        halo.lineJoin = .round
        halo.lineDashPattern = pattern
        halo.lineDashPhase = 0
        root.addSublayer(halo)

        let arc = CAShapeLayer()
        arc.path = path
        arc.fillColor = nil
        arc.strokeColor = color.copy(alpha: 0.96) ?? color
        arc.lineWidth = 1.7
        arc.lineCap = .round
        arc.lineJoin = .round
        arc.lineDashPattern = pattern
        arc.lineDashPhase = 0
        root.addSublayer(arc)

        if animated {
            SidebarFlowTiming.dashPhase(on: halo, period: perimeter, duration: style.cycle,
                                        steps: style.steps, key: "ring")
            SidebarFlowTiming.dashPhase(on: arc, period: perimeter, duration: style.cycle,
                                        steps: style.steps, key: "ring")
        }
    }
}

// MARK: - Wire: trunk, branches, particles

struct SidebarWireRepresentable: NSViewRepresentable {
    let geometry: UnreadWireGeometry
    let animated: Bool
    let light: Bool

    func makeNSView(context: Context) -> SidebarFlowHostingView {
        SidebarFlowHostingView(frame: .zero)
    }

    func updateNSView(_ view: SidebarFlowHostingView, context: Context) {
        let sig = WireFlowSignature(
            targets: geometry.targets,
            headBottom: geometry.headBottom,
            animated: animated,
            light: light
        )
        guard context.coordinator.signature != sig else { return }
        context.coordinator.signature = sig
        SidebarWireRenderer.build(view: view, geometry: geometry, animated: animated)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var signature: WireFlowSignature?
    }
}

struct WireFlowSignature: Equatable {
    let targets: [UnreadWireTarget]
    let headBottom: CGFloat
    let animated: Bool
    let light: Bool
}

@MainActor
enum SidebarWireRenderer {
    static let haloColorKey = "halo"

    static func build(view: NSView, geometry: UnreadWireGeometry, animated: Bool) {
        guard let root = view.layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard !geometry.isEmpty else { return }

        let neutral = SidebarFlowPaint.cg(SidebarUnreadWire.neutralTrack)
        let trunkColor = SidebarFlowPaint.cg(Theme.sidebarFlowRunning)
        let light = SidebarFlowPaint.isLight
        let hasActive = geometry.activeTrunkEndY != nil
        let activeEnd = geometry.activeTrunkEndY ?? geometry.headBottom

        // ── static trunk tracks ──────────────────────────────────────────
        // Active segment (header → last live task) carries the flow; the
        // remainder fades to a faint rail that still exists.
        if !geometry.activeTrunkPath.isEmpty {
            let activeTrack = CAShapeLayer()
            activeTrack.path = geometry.activeTrunkPath.cgPath
            activeTrack.fillColor = nil
            activeTrack.strokeColor = neutral.copy(alpha: CGFloat(SidebarUnreadWire.trunkActiveOpacity)) ?? neutral
            activeTrack.lineWidth = SidebarUnreadWire.trackLineWidth
            activeTrack.lineCap = .round
            root.addSublayer(activeTrack)
        }
        if !geometry.idleTrunkPath.isEmpty {
            let idleTrack = CAShapeLayer()
            idleTrack.path = geometry.idleTrunkPath.cgPath
            idleTrack.fillColor = nil
            idleTrack.strokeColor = neutral.copy(alpha: CGFloat(SidebarUnreadWire.trunkIdleOpacity)) ?? neutral
            idleTrack.lineWidth = SidebarUnreadWire.trackLineWidth
            idleTrack.lineCap = .round
            root.addSublayer(idleTrack)
        }

        // ── trunk flow + beads (only over the active segment) ────────────
        if animated, hasActive, activeEnd > geometry.headBottom + 1 {
            let trunkPath = geometry.activeTrunkPath.cgPath
            let haloAlpha = CGFloat(Theme.sidebarTrunkHaloOpacity)
            if haloAlpha > 0.001 {
                let halo = CAShapeLayer()
                halo.path = trunkPath
                halo.fillColor = nil
                halo.strokeColor = trunkColor.copy(alpha: haloAlpha) ?? trunkColor
                halo.lineWidth = 4.4
                halo.lineCap = .round
                halo.lineDashPattern = SidebarUnreadWire.trunkDash.map { NSNumber(value: Double($0)) }
                halo.lineDashPhase = 0
                root.addSublayer(halo)
                SidebarFlowTiming.dashPhase(
                    on: halo, period: SidebarUnreadWire.trunkDash.reduce(0, +),
                    duration: 0.72, steps: nil, key: "trunk"
                )
            }
            let flow = CAShapeLayer()
            flow.path = trunkPath
            flow.fillColor = nil
            flow.strokeColor = trunkColor.copy(alpha: CGFloat(Theme.sidebarTrunkFlowOpacity)) ?? trunkColor
            flow.lineWidth = SidebarUnreadWire.trunkFlowWidth
            flow.lineCap = .round
            flow.lineDashPattern = SidebarUnreadWire.trunkDash.map { NSNumber(value: Double($0)) }
            flow.lineDashPhase = 0
            root.addSublayer(flow)
            SidebarFlowTiming.dashPhase(
                on: flow, period: SidebarUnreadWire.trunkDash.reduce(0, +),
                duration: 0.72, steps: nil, key: "trunk"
            )

            // Three staggered beads sliding down the live trunk.
            let beadCycle = SidebarUnreadWire.trunkBeadCycle
            let beadCount = SidebarUnreadWire.trunkBeadCount
            let r = SidebarUnreadWire.trunkBeadRadius
            for bead in 0..<beadCount {
                let offset = Double(bead) / Double(beadCount)
                let holder = beadLayer(radius: r, color: trunkColor, glow: 4.5 * (light ? 1.4 : 1), light: light)
                holder.position = CGPoint(x: SidebarUnreadWire.trunkX, y: geometry.headBottom)
                root.addSublayer(holder)
                let move = CAKeyframeAnimation(keyPath: "position")
                move.values = [
                    NSValue(point: CGPoint(x: SidebarUnreadWire.trunkX, y: geometry.headBottom)),
                    NSValue(point: CGPoint(x: SidebarUnreadWire.trunkX, y: activeEnd)),
                ]
                move.duration = beadCycle
                move.repeatCount = .infinity
                move.timingFunction = CAMediaTimingFunction(name: .linear)
                move.beginTime = SidebarFlowTiming.alignedBeginTime(duration: beadCycle, offset: offset)
                move.isRemovedOnCompletion = false
                holder.add(move, forKey: "beadMove")
                SidebarFlowTiming.keyframes(
                    holder, keyPath: "opacity",
                    values: [0.25, 1.0, 1.0, 0.25],
                    keyTimes: [0, 0.10, 0.90, 1],
                    duration: beadCycle, offset: offset, key: "beadFade"
                )
            }
        }

        // ── branches ─────────────────────────────────────────────────────
        for (index, target) in geometry.targets.enumerated() {
            guard index < geometry.branchPaths.count else { continue }
            let branch = geometry.branchPaths[index]
            let branchPath = branch.cgPath

            if let kind = target.kind {
                let color = SidebarFlowPaint.cg(kind.beam)

                let track = CAShapeLayer()
                track.path = branchPath
                track.fillColor = nil
                track.strokeColor = neutral.copy(alpha: CGFloat(SidebarUnreadWire.branchActiveOpacity)) ?? neutral
                track.lineWidth = SidebarUnreadWire.trackLineWidth
                track.lineCap = .round
                root.addSublayer(track)

                guard animated else { continue }

                let dashPeriod = kind.dash.reduce(0, +)
                let speedDuration = CFTimeInterval(dashPeriod / kind.dashSpeed)
                let pattern = kind.dash.map { NSNumber(value: Double($0)) }

                let haloAlpha = CGFloat(Theme.sidebarWireHaloOpacity)
                if haloAlpha > 0.001 {
                    let halo = CAShapeLayer()
                    halo.path = branchPath
                    halo.fillColor = nil
                    halo.strokeColor = color.copy(alpha: haloAlpha) ?? color
                    halo.lineWidth = 4.6
                    halo.lineCap = .round
                    halo.lineDashPattern = pattern
                    halo.lineDashPhase = 0
                    root.addSublayer(halo)
                    SidebarFlowTiming.dashPhase(on: halo, period: dashPeriod, duration: speedDuration,
                                                steps: kind.stepCount, key: "branch")
                }

                let flow = CAShapeLayer()
                flow.path = branchPath
                flow.fillColor = nil
                flow.strokeColor = color.copy(alpha: CGFloat(Theme.sidebarWireFlowOpacity)) ?? color
                flow.lineWidth = SidebarUnreadWire.flowLineWidth
                flow.lineCap = .round
                flow.lineDashPattern = pattern
                flow.lineDashPhase = 0
                root.addSublayer(flow)
                SidebarFlowTiming.dashPhase(on: flow, period: dashPeriod, duration: speedDuration,
                                            steps: kind.stepCount, key: "branch")

                // Per-state particles.
                let style = SidebarUnreadWire.particleStyle(for: kind)
                let radius = style.radius * Theme.sidebarParticleRadiusScale
                for particle in 0..<style.count {
                    let offset = Double(particle) / Double(style.count)
                    let layer = particleLayer(style: style, radius: radius, color: color, light: light)
                    root.addSublayer(layer)

                    if style.stepped, let times = style.moveKeyTimes {
                        let positions: [NSValue] = times.map { t in
                            let p = geometry.branchPoint(branchIndex: index, at: style.progress(at: t))
                            return NSValue(point: p)
                        }
                        let anim = CAKeyframeAnimation(keyPath: "position")
                        anim.values = positions
                        anim.keyTimes = times.map { NSNumber(value: $0) }
                        anim.calculationMode = .discrete
                        anim.duration = style.cycle
                        anim.repeatCount = .infinity
                        anim.beginTime = SidebarFlowTiming.alignedBeginTime(duration: style.cycle, offset: offset)
                        anim.isRemovedOnCompletion = false
                        layer.add(anim, forKey: "particleMove")
                    } else {
                        let anim = CAKeyframeAnimation(keyPath: "position")
                        anim.path = branchPath
                        anim.duration = style.cycle
                        anim.repeatCount = .infinity
                        anim.timingFunction = CAMediaTimingFunction(name: .linear)
                        anim.beginTime = SidebarFlowTiming.alignedBeginTime(duration: style.cycle, offset: offset)
                        anim.isRemovedOnCompletion = false
                        layer.add(anim, forKey: "particleMove")
                    }
                    SidebarFlowTiming.keyframes(
                        layer, keyPath: "opacity",
                        values: style.fadeValues.map { NSNumber(value: $0) },
                        keyTimes: style.fadeKeyTimes.map { NSNumber(value: $0) },
                        duration: style.cycle, offset: offset, key: "particleFade"
                    )
                }

                // Unread-only delivery spark.
                if kind == .unread {
                    let sparkR = SidebarUnreadWire.sparkRadius * Theme.sidebarParticleRadiusScale
                    let spark = sparkLayer(radius: sparkR, color: color, light: light)
                    root.addSublayer(spark)
                    let cycle = SidebarUnreadWire.sparkCycle
                    var positions: [NSValue] = []
                    var times: [NSNumber] = []
                    let samples = 28
                    for s in 0...samples {
                        let t = Double(s) / Double(samples)
                        times.append(NSNumber(value: t))
                        let p = geometry.ridePoint(
                            branchIndex: index,
                            at: SidebarUnreadWire.sparkProgress(cycleFraction: t)
                        )
                        positions.append(NSValue(point: p))
                    }
                    let move = CAKeyframeAnimation(keyPath: "position")
                    move.values = positions
                    move.keyTimes = times
                    move.duration = cycle
                    move.repeatCount = .infinity
                    move.beginTime = SidebarFlowTiming.alignedBeginTime(duration: cycle, offset: 0)
                    move.isRemovedOnCompletion = false
                    spark.add(move, forKey: "sparkMove")
                    SidebarFlowTiming.keyframes(
                        spark, keyPath: "opacity",
                        values: [0.0, 1.0, 1.0, 0.0, 0.0],
                        keyTimes: [0, 0.03, 0.38, 0.44, 1],
                        duration: cycle, offset: 0, key: "sparkFade"
                    )
                }
            } else {
                // Idle branch: a faint rail that still exists, faded toward the tile.
                let track = CAShapeLayer()
                track.path = branchPath
                track.fillColor = nil
                let midOpacity = CGFloat(
                    (SidebarUnreadWire.idleBranchStartOpacity + SidebarUnreadWire.idleBranchEndOpacity) / 2
                )
                track.strokeColor = neutral.copy(alpha: midOpacity * 0.6) ?? neutral
                track.lineWidth = SidebarUnreadWire.trackLineWidth
                track.lineCap = .round
                root.addSublayer(track)
            }
        }
    }

    private static func particleLayer(style: WireParticleStyle, radius: CGFloat,
                                      color: CGColor, light: Bool) -> CAShapeLayer {
        let pad = max(3, style.glowRadius + 2)
        let side = (radius + pad) * 2
        let layer = CAShapeLayer()
        layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        layer.position = .zero
        let c = CGPoint(x: side / 2, y: side / 2)
        let path: CGPath
        switch style.shape {
        case .circle:
            path = CGPath(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius,
                                            width: radius * 2, height: radius * 2), transform: nil)
        case .square:
            path = CGPath(roundedRect: CGRect(x: c.x - radius, y: c.y - radius,
                                              width: radius * 2, height: radius * 2),
                          cornerWidth: 0.4, cornerHeight: 0.4, transform: nil)
        case .diamond:
            let p = CGMutablePath()
            p.move(to: CGPoint(x: c.x, y: c.y - radius))
            p.addLine(to: CGPoint(x: c.x + radius, y: c.y))
            p.addLine(to: CGPoint(x: c.x, y: c.y + radius))
            p.addLine(to: CGPoint(x: c.x - radius, y: c.y))
            p.closeSubpath()
            path = p
        }
        layer.path = path
        layer.fillColor = color
        layer.shadowColor = color
        layer.shadowPath = path
        layer.shadowOffset = .zero
        layer.shadowOpacity = 0.85
        layer.shadowRadius = max(1, style.glowRadius * (light ? 1.5 : 1.0))
        layer.actions = ["opacity": NSNull(), "position": NSNull()]
        return layer
    }

    private static func sparkLayer(radius: CGFloat, color: CGColor, light: Bool) -> CALayer {
        let holder = CALayer()
        let glowR = radius + 5.5 + (light ? 2.5 : 0)
        let side = (glowR + 2) * 2
        holder.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        holder.position = .zero

        let glow = CAShapeLayer()
        glow.frame = holder.bounds
        let c = CGPoint(x: side / 2, y: side / 2)
        glow.path = CGPath(ellipseIn: CGRect(x: c.x - glowR, y: c.y - glowR,
                                             width: glowR * 2, height: glowR * 2), transform: nil)
        glow.fillColor = color.copy(alpha: 0.22) ?? color
        glow.shadowColor = color
        glow.shadowPath = glow.path
        glow.shadowOffset = .zero
        glow.shadowOpacity = 0.9
        glow.shadowRadius = glowR * 0.7
        holder.addSublayer(glow)

        let core = CAShapeLayer()
        core.frame = holder.bounds
        core.path = CGPath(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius,
                                             width: radius * 2, height: radius * 2), transform: nil)
        core.fillColor = SidebarFlowPaint.cg(Theme.sidebarFlowSparkCore)
        holder.addSublayer(core)
        holder.actions = ["opacity": NSNull(), "position": NSNull()]
        return holder
    }

    private static func beadLayer(radius: CGFloat, color: CGColor, glow: CGFloat, light: Bool) -> CALayer {
        let side = (radius + glow + 2) * 2
        let holder = CALayer()
        holder.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let c = CGPoint(x: side / 2, y: side / 2)
        let circle = CAShapeLayer()
        circle.frame = holder.bounds
        let path = CGPath(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius,
                                            width: radius * 2, height: radius * 2), transform: nil)
        circle.path = path
        circle.fillColor = color
        circle.shadowColor = color
        circle.shadowPath = path
        circle.shadowOffset = .zero
        circle.shadowOpacity = 0.95
        circle.shadowRadius = glow
        holder.addSublayer(circle)
        holder.actions = ["opacity": NSNull(), "position": NSNull()]
        return holder
    }
}
