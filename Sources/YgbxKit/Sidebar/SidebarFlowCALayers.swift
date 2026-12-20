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

/// Common host: flipped, layer-backed, motion-gated (pauses while its window
/// is occluded/hidden) and invisible to hit testing.
final class SidebarFlowHostingView: MotionVisibilityHostView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.isGeometryFlipped = true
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

    /// Band sweep matching the prototype's `head-scan-x` keyframes: travel
    /// from fully off the left edge to 208% of the band width during the first
    /// 72% of the lap, then park off the right edge for the rest. Two bands
    /// half a lap apart mean one is always crossing — no rest gap.
    static func sweep(_ layer: CALayer, bandWidth: CGFloat, duration: CFTimeInterval, offset: Double) {
        let parked = NSNumber(value: Double(bandWidth * SidebarFlowMotion.scanEndTranslation + bandWidth * 0.0001))
        keyframes(layer, keyPath: "transform.translation.x",
                  values: [NSNumber(value: Double(-bandWidth)), parked, parked],
                  keyTimes: [0, NSNumber(value: SidebarFlowMotion.scanTravelFraction), 1],
                  duration: duration, offset: offset, key: "sweep")
    }
}

// MARK: - Gradient band factory

/// Color components used to key cached Core Graphics textures. CGColor isn't
/// Hashable, and the sidebar scan/particle sprites are identical for identical
/// resolved colors.
struct FlowRGBAKey: Hashable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(_ color: CGColor) {
        let comps = color.components ?? [0, 0, 0, 1]
        if comps.count >= 4 {
            r = comps[0]; g = comps[1]; b = comps[2]; a = comps[3]
        } else if comps.count == 2 {
            r = comps[0]; g = comps[0]; b = comps[0]; a = comps[1]
        } else {
            r = 0; g = 0; b = 0; a = 1
        }
    }
}

enum SidebarScanBandKind: String {
    case row, head, curtain
}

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

    private struct BandTextureKey: Hashable {
        let kind: String
        let color: FlowRGBAKey
    }

    private static var bandTextures: [BandTextureKey: CGImage] = [:]

    /// A horizontal gradient band backed by a cached 128px-wide bitmap.
    /// The old `CAGradientLayer` re-evaluated gradient shading every time the
    /// band swept across the row; with `contents = image` Core Animation only
    /// translates a cached texture on the render server.
    static func band(width: CGFloat, height: CGFloat, color: CGColor,
                     kind: SidebarScanBandKind, stops: [(CGFloat, CGFloat)]) -> CALayer {
        let layer = CALayer()
        layer.frame = CGRect(x: 0, y: 0, width: max(1, width), height: max(1, height))
        layer.contents = bandTexture(color: color, kind: kind, stops: stops)
        layer.contentsGravity = .resize
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer.magnificationFilter = .linear
        layer.minificationFilter = .linear
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        return layer
    }

    /// Horizontal edge fade mask for a scan container (prototype `mask-image:
    /// linear-gradient(90deg, transparent 0, #000 Lpx, #000 calc(100%-Rpx),
    /// transparent 100%)`), so the light never hits a hard border edge.
    static func horizontalFadeMask(width: CGFloat, height: CGFloat,
                                   leading: CGFloat, trailing: CGFloat) -> CAGradientLayer {
        let mask = CAGradientLayer()
        mask.frame = CGRect(x: 0, y: 0, width: max(1, width), height: max(1, height))
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [
            CGColor(gray: 0, alpha: 0),
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: 0),
        ]
        let w = max(1, width)
        let a = min(0.49, max(0, leading / w))
        let b = max(a, min(0.99, 1 - trailing / w))
        mask.locations = [0, NSNumber(value: Double(a)), NSNumber(value: Double(b)), 1]
        return mask
    }

    private static func bandTexture(color: CGColor, kind: SidebarScanBandKind,
                                    stops: [(CGFloat, CGFloat)]) -> CGImage? {
        let key = BandTextureKey(kind: kind.rawValue, color: FlowRGBAKey(color))
        if let cached = bandTextures[key] { return cached }
        let width = 128
        let height = 4
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        let colors = stops.map { color.copy(alpha: $0.1) ?? color }
        let locations = stops.map { $0.0 }
        guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else {
            return nil
        }
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: CGFloat(width), y: 0),
            options: []
        )
        guard let image = context.makeImage() else { return nil }
        bandTextures[key] = image
        return image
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = size.width, h = size.height
        guard w > 1, h > 1 else { return }

        let base = SidebarFlowPaint.cg(Theme.sidebarScanBase)
        let edge = SidebarFlowPaint.cg(Theme.sidebarScanEdge)
        let cycle = SidebarFlowMotion.scanCycle
        let bw = w * SidebarFlowMotion.scanBandWidthFraction

        // ① whole-block light curtain — rounded clip + horizontal edge fade on
        // the outer layer, vertical top-to-bottom fade on an inner body.
        let curtain = CALayer()
        curtain.frame = CGRect(x: 0, y: 0, width: w, height: h)
        curtain.cornerRadius = SidebarFlowMotion.folderCornerRadius
        curtain.masksToBounds = true
        curtain.mask = SidebarFlowGradients.horizontalFadeMask(
            width: w, height: h, leading: 10, trailing: 10
        )
        let curtainBody = CALayer()
        curtainBody.frame = curtain.bounds
        let vMask = CAGradientLayer()
        vMask.frame = curtainBody.bounds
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
        curtainBody.mask = vMask
        curtain.addSublayer(curtainBody)
        root.addSublayer(curtain)
        addBands(to: curtainBody, height: h, bandWidth: bw, color: base,
                 kind: .curtain, stops: SidebarFlowGradients.curtainScanStops, cycle: cycle)

        // ② header scan
        let headH = min(h, Theme.sidebarFolderRowHeight)
        let head = CALayer()
        head.frame = CGRect(x: 0, y: 0, width: w, height: headH)
        head.cornerRadius = SidebarFlowMotion.folderCornerRadius
        head.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        head.masksToBounds = true
        head.mask = SidebarFlowGradients.horizontalFadeMask(
            width: w, height: headH, leading: 12, trailing: 9
        )
        root.addSublayer(head)
        addBands(to: head, height: headH, bandWidth: bw, color: base,
                 kind: .head, stops: SidebarFlowGradients.headScanStops, cycle: cycle)

        // ③ static arc riding the rounded border (perf: no dash animation,
        // no halo — the arc stays put; the scan bands carry the motion).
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
        let arc = CAShapeLayer()
        arc.path = path
        arc.fillColor = nil
        arc.strokeColor = edge.copy(alpha: 0.40) ?? edge
        arc.lineWidth = 2
        arc.lineCap = .round
        arc.lineDashPattern = style.pattern
        arc.lineDashPhase = 0
        root.addSublayer(arc)
    }

    private static func addBands(to container: CALayer, height: CGFloat,
                                 bandWidth: CGFloat, color: CGColor,
                                 kind: SidebarScanBandKind,
                                 stops: [(CGFloat, CGFloat)], cycle: CFTimeInterval) {
        for offset in [0.0, SidebarFlowMotion.scanPhaseOffset] {
            let band = SidebarFlowGradients.band(
                width: bandWidth, height: height, color: color, kind: kind, stops: stops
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
        SidebarRowFlowRenderer.update(
            view: view, frames: ordered, animated: animated, light: light,
            state: context.coordinator.renderState
        )
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var signature: RowFlowSignature?
        let renderState = SidebarRowFlowRenderer.State()
    }
}

struct RowFlowSignature: Equatable {
    let frames: [WireRowFrame]
    let animated: Bool
    let light: Bool
}

@MainActor
enum SidebarRowFlowRenderer {
    struct RowKey: Equatable {
        let frame: CGRect
        let kind: StatusFlowKind
    }

    final class Entry {
        let key: RowKey
        let layers: [CALayer]
        init(key: RowKey, layers: [CALayer]) {
            self.key = key
            self.layers = layers
        }
    }

    final class State {
        var animated = false
        var light = false
        var rows: [UUID: Entry] = [:]
    }

    /// Incremental update: only rows whose frame/state changed are rebuilt, so
    /// one status flip doesn't tear down and restart every other row's scan
    /// and border animation in the folder.
    static func update(view: NSView, frames: [WireRowFrame], animated: Bool,
                       light: Bool, state: State) {
        guard let root = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let active = frames.filter { $0.kind != nil && $0.frame.width > 1 && $0.frame.height > 1 }
            .sorted { $0.frame.minY < $1.frame.minY }

        if state.light != light || state.animated != animated {
            for entry in state.rows.values {
                entry.layers.forEach { $0.removeFromSuperlayer() }
            }
            state.rows.removeAll()
            state.light = light
            state.animated = animated
        }

        let liveIds = Set(active.map(\.id))
        for (id, entry) in state.rows where !liveIds.contains(id) {
            entry.layers.forEach { $0.removeFromSuperlayer() }
            state.rows.removeValue(forKey: id)
        }

        for row in active {
            guard let kind = row.kind else { continue }
            let key = RowKey(frame: row.frame, kind: kind)
            if state.rows[row.id]?.key == key { continue }
            if let old = state.rows.removeValue(forKey: row.id) {
                old.layers.forEach { $0.removeFromSuperlayer() }
            }
            let layers = makeRowLayers(rect: row.frame, kind: kind, animated: animated)
            layers.forEach { root.addSublayer($0) }
            state.rows[row.id] = Entry(key: key, layers: layers)
        }
    }

    private static func makeRowLayers(rect: CGRect, kind: StatusFlowKind,
                                      animated: Bool) -> [CALayer] {
        var layers: [CALayer] = []
        let color = SidebarFlowPaint.cg(kind.beam)

        if animated {
            let bw = rect.width * SidebarFlowMotion.scanBandWidthFraction
            let cycle = SidebarFlowMotion.rowScanCycle(for: kind)
            let clip = CALayer()
            clip.frame = rect
            clip.cornerRadius = 10
            clip.masksToBounds = true
            clip.actions = ["bounds": NSNull(), "position": NSNull()]
            clip.mask = SidebarFlowGradients.horizontalFadeMask(
                width: rect.width, height: rect.height, leading: 12, trailing: 10
            )
            for offset in [0.0, SidebarFlowMotion.scanPhaseOffset] {
                let band = SidebarFlowGradients.band(
                    width: bw, height: rect.height, color: color,
                    kind: .row, stops: SidebarFlowGradients.rowScanStops
                )
                clip.addSublayer(band)
                SidebarFlowTiming.sweep(band, bandWidth: bw, duration: cycle, offset: offset)
            }
            layers.append(clip)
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
        layers.append(track)

        // Perf: static state arc, no halo and no dash-offset animation.
        let arc = CAShapeLayer()
        arc.path = path
        arc.fillColor = nil
        arc.strokeColor = color.copy(alpha: 0.78) ?? color
        arc.lineWidth = 1.6
        arc.lineCap = .round
        arc.lineDashPattern = pattern
        arc.lineDashPhase = 0
        layers.append(arc)
        return layers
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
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

        // Perf: static state ring, no halo and no dash-offset animation.
        let arc = CAShapeLayer()
        arc.path = path
        arc.fillColor = nil
        arc.strokeColor = color.copy(alpha: 0.85) ?? color
        arc.lineWidth = 1.7
        arc.lineCap = .round
        arc.lineJoin = .round
        arc.lineDashPattern = pattern
        arc.lineDashPhase = 0
        root.addSublayer(arc)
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
        SidebarWireRenderer.update(
            view: view, geometry: geometry, animated: animated, light: light,
            state: context.coordinator.renderState
        )
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var signature: WireFlowSignature?
        let renderState = SidebarWireRenderer.State()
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

    struct TrunkKey: Equatable {
        let activeEndY: CGFloat?
        let lastY: CGFloat
    }

    struct BranchKey: Equatable {
        let index: Int
        let target: UnreadWireTarget
    }

    final class BranchEntry {
        let key: BranchKey
        let layers: [CALayer]
        init(key: BranchKey, layers: [CALayer]) {
            self.key = key
            self.layers = layers
        }
    }

    final class State {
        var animated = false
        var light = false
        var headBottom: CGFloat = 0
        var trunkKey: TrunkKey?
        var trunkLayers: [CALayer] = []
        var trackKey: [BranchKey]?
        var trackLayers: [CALayer] = []
        var branches: [UUID: BranchEntry] = [:]
    }

    /// Incremental update: the trunk, each branch track/flow/particles and the
    /// spark are keyed by geometry + state, so a single row changing state
    /// leaves every other branch's running animation untouched instead of
    /// tearing the whole folder's wire down and rebuilding it.
    static func update(view: NSView, geometry: UnreadWireGeometry, animated: Bool,
                       light: Bool, state: State) {
        guard let root = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        func clearAll() {
            state.trunkLayers.forEach { $0.removeFromSuperlayer() }
            state.trunkLayers = []
            state.trunkKey = nil
            state.trackLayers.forEach { $0.removeFromSuperlayer() }
            state.trackLayers = []
            state.trackKey = nil
            for entry in state.branches.values {
                entry.layers.forEach { $0.removeFromSuperlayer() }
            }
            state.branches.removeAll()
        }

        if state.light != light || state.animated != animated || state.headBottom != geometry.headBottom {
            clearAll()
            state.light = light
            state.animated = animated
            state.headBottom = geometry.headBottom
        }

        guard !geometry.isEmpty else {
            clearAll()
            return
        }

        let liveIds = Set(geometry.targets.map(\.id))
        for (id, entry) in state.branches where !liveIds.contains(id) {
            entry.layers.forEach { $0.removeFromSuperlayer() }
            state.branches.removeValue(forKey: id)
        }

        // Trunk layers stay underneath every branch.
        let lastY = geometry.targets.last?.y ?? geometry.headBottom
        let trunkKey = TrunkKey(activeEndY: geometry.activeTrunkEndY, lastY: lastY)
        if state.trunkKey != trunkKey {
            state.trunkLayers.forEach { $0.removeFromSuperlayer() }
            let layers = makeTrunkLayers(geometry: geometry, animated: animated)
            for (offset, layer) in layers.enumerated() {
                root.insertSublayer(layer, at: UInt32(offset))
            }
            state.trunkLayers = layers
            state.trunkKey = trunkKey
        }

        // All static branch rails are merged into at most two layers (live +
        // idle), so idle rows cost zero per-row layers instead of one each.
        let branchKeys = geometry.targets.enumerated().map {
            BranchKey(index: $0.offset, target: $0.element)
        }
        if state.trackKey != branchKeys {
            state.trackLayers.forEach { $0.removeFromSuperlayer() }
            let layers = makeTrackLayers(geometry: geometry)
            let base = UInt32(state.trunkLayers.count)
            for (offset, layer) in layers.enumerated() {
                root.insertSublayer(layer, at: base + UInt32(offset))
            }
            state.trackLayers = layers
            state.trackKey = branchKeys
        }

        for (index, target) in geometry.targets.enumerated() {
            guard index < geometry.branchPaths.count else { continue }
            guard target.kind != nil else {
                if let old = state.branches.removeValue(forKey: target.id) {
                    old.layers.forEach { $0.removeFromSuperlayer() }
                }
                continue
            }
            let key = BranchKey(index: index, target: target)
            if state.branches[target.id]?.key == key { continue }
            if let old = state.branches.removeValue(forKey: target.id) {
                old.layers.forEach { $0.removeFromSuperlayer() }
            }
            let layers = makeBranchLayers(
                geometry: geometry, index: index, target: target,
                animated: animated, light: light
            )
            layers.forEach { root.addSublayer($0) }
            state.branches[target.id] = BranchEntry(key: key, layers: layers)
        }
    }

    // MARK: Branch rails

    /// Static rails for every branch in the folder: one combined shape layer
    /// for live branches and one for idle branches.
    private static func makeTrackLayers(geometry: UnreadWireGeometry) -> [CALayer] {
        let neutral = SidebarFlowPaint.cg(SidebarUnreadWire.neutralTrack)
        let activePath = CGMutablePath()
        let idlePath = CGMutablePath()
        var hasActive = false
        var hasIdle = false
        for (index, target) in geometry.targets.enumerated() {
            guard index < geometry.branchPaths.count else { continue }
            let path = geometry.branchPaths[index].cgPath
            if target.kind != nil {
                activePath.addPath(path)
                hasActive = true
            } else {
                idlePath.addPath(path)
                hasIdle = true
            }
        }
        var layers: [CALayer] = []
        if hasActive {
            let track = CAShapeLayer()
            track.path = activePath
            track.fillColor = nil
            track.strokeColor = neutral.copy(alpha: CGFloat(SidebarUnreadWire.branchActiveOpacity)) ?? neutral
            track.lineWidth = SidebarUnreadWire.trackLineWidth
            track.lineCap = .round
            layers.append(track)
        }
        if hasIdle {
            let track = CAShapeLayer()
            track.path = idlePath
            track.fillColor = nil
            let midOpacity = CGFloat(
                (SidebarUnreadWire.idleBranchStartOpacity + SidebarUnreadWire.idleBranchEndOpacity) / 2
            )
            track.strokeColor = neutral.copy(alpha: midOpacity * 0.6) ?? neutral
            track.lineWidth = SidebarUnreadWire.trackLineWidth
            track.lineCap = .round
            layers.append(track)
        }
        return layers
    }

    // MARK: Trunk

    private static func makeTrunkLayers(geometry: UnreadWireGeometry,
                                        animated: Bool) -> [CALayer] {
        var layers: [CALayer] = []
        let neutral = SidebarFlowPaint.cg(SidebarUnreadWire.neutralTrack)
        let trunkColor = SidebarFlowPaint.cg(Theme.sidebarFlowRunning)
        let hasActive = geometry.activeTrunkEndY != nil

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
            layers.append(activeTrack)
        }
        if !geometry.idleTrunkPath.isEmpty {
            let idleTrack = CAShapeLayer()
            idleTrack.path = geometry.idleTrunkPath.cgPath
            idleTrack.fillColor = nil
            idleTrack.strokeColor = neutral.copy(alpha: CGFloat(SidebarUnreadWire.trunkIdleOpacity)) ?? neutral
            idleTrack.lineWidth = SidebarUnreadWire.trackLineWidth
            idleTrack.lineCap = .round
            layers.append(idleTrack)
        }

        // ── static trunk flow only down to the last live row ─────────────
        // Perf: the shared bus is a static coloured line (no dash animation,
        // no halo, no sliding beads); the branch particles carry the motion.
        // It must stop at the last stateful row — idle rows below keep only
        // the faint neutral rail, never the bright flow.
        let activeEnd = geometry.activeTrunkEndY ?? geometry.headBottom
        if animated, hasActive, activeEnd > geometry.headBottom + 1 {
            let flow = CAShapeLayer()
            flow.path = geometry.activeTrunkPath.cgPath
            flow.fillColor = nil
            flow.strokeColor = trunkColor.copy(alpha: 0.34) ?? trunkColor
            flow.lineWidth = SidebarUnreadWire.trunkFlowWidth
            flow.lineCap = .round
            layers.append(flow)
        }
        return layers
    }

    // MARK: Branches

    private static func makeBranchLayers(geometry: UnreadWireGeometry, index: Int,
                                         target: UnreadWireTarget, animated: Bool,
                                         light: Bool) -> [CALayer] {
        var layers: [CALayer] = []
        guard index < geometry.branchPaths.count else { return layers }
        let branchPath = geometry.branchPaths[index].cgPath

        guard let kind = target.kind else {
            // Idle rails are merged into a single static track layer.
            return layers
        }

        let color = SidebarFlowPaint.cg(kind.beam)
        guard animated else { return layers }

        // Perf: static state-coloured branch line (no dash animation, no halo).
        let flow = CAShapeLayer()
        flow.path = branchPath
        flow.fillColor = nil
        flow.strokeColor = color.copy(alpha: 0.48) ?? color
        flow.lineWidth = SidebarUnreadWire.flowLineWidth
        flow.lineCap = .round
        layers.append(flow)

        // Per-state particles (reduced count, crisp core, no glow).
        let style = SidebarUnreadWire.particleStyle(for: kind)
        let radius = style.radius * Theme.sidebarParticleRadiusScale
        for particle in 0..<style.count {
            let offset = Double(particle) / Double(style.count)
            let layer = particleLayer(style: style, radius: radius, color: color, light: light)
            layers.append(layer)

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
                // Paced: travel at a uniform speed measured along the path's
                // arc length instead of splitting the cycle evenly between the
                // curve segment and the straight segment.
                anim.calculationMode = .paced
                anim.duration = style.cycle
                anim.repeatCount = .infinity
                anim.beginTime = SidebarFlowTiming.alignedBeginTime(duration: style.cycle, offset: offset)
                anim.isRemovedOnCompletion = false
                layer.add(anim, forKey: "particleMove")
            }
            SidebarFlowTiming.keyframes(
                layer, keyPath: "opacity",
                values: style.fadeValues.map { NSNumber(value: $0) },
                keyTimes: style.fadeKeyTimes.map { NSNumber(value: $0) },
                duration: style.cycle, offset: offset, key: "particleFade",
                discrete: style.stepped
            )
        }

        return layers
    }

    // MARK: - Cached glow sprites

    private struct SpriteKey: Hashable {
        let shape: String
        let radius: CGFloat
        let glowRadius: CGFloat
        let color: FlowRGBAKey
        let coreColor: FlowRGBAKey
        let light: Bool
    }

    private static var spriteCache: [SpriteKey: CGImage] = [:]

    private static func shapeName(_ shape: WireParticleShape) -> String {
        switch shape {
        case .circle: return "circle"
        case .square: return "square"
        case .diamond: return "diamond"
        }
    }

    /// A pre-rendered glow+shape sprite. Previously every particle/bead/spark
    /// was a `CAShapeLayer` with a live `shadowPath`; as its position animated,
    /// the render server re-rasterized the blurred shadow each display cycle.
    /// Baking the radial falloff into a cached bitmap turns movement into a
    /// plain texture composite (no blur, no path re-tessellation).
    private static func spriteLayer(
        shape: WireParticleShape,
        radius: CGFloat,
        glowRadius: CGFloat,
        color: CGColor,
        coreColor: CGColor,
        light: Bool
    ) -> CALayer {
        let key = SpriteKey(
            shape: shapeName(shape),
            radius: radius,
            glowRadius: glowRadius,
            color: FlowRGBAKey(color),
            coreColor: FlowRGBAKey(coreColor),
            light: light
        )
        // Perf mode renders crisp particles (glowRadius 0 → no radial halo).
        let effectiveGlow: CGFloat = glowRadius <= 0 ? 0 : max(1, glowRadius * (light ? 1.5 : 1.0))
        let side = (radius + effectiveGlow + 2) * 2
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        layer.position = .zero
        layer.contents = spriteTexture(key: key, shape: shape, radius: radius,
                                       glowRadius: effectiveGlow, color: color,
                                       coreColor: coreColor)
        layer.contentsGravity = .resize
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer.magnificationFilter = .linear
        layer.minificationFilter = .linear
        layer.actions = ["opacity": NSNull(), "position": NSNull()]
        return layer
    }

    private static func spriteTexture(
        key: SpriteKey,
        shape: WireParticleShape,
        radius: CGFloat,
        glowRadius: CGFloat,
        color: CGColor,
        coreColor: CGColor
    ) -> CGImage? {
        if let cached = spriteCache[key] { return cached }
        let scale: CGFloat = 2
        let half = radius + glowRadius + 2
        let pixels = max(8, Int(ceil(half * 2 * scale)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: pixels, height: pixels,
                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        let center = CGPoint(x: CGFloat(pixels) / 2, y: CGFloat(pixels) / 2)
        let halfPixels = CGFloat(pixels) / 2
        let baseAlpha = FlowRGBAKey(color).a
        if glowRadius > 0 {
            let glowColors: [CGColor] = [
                color.copy(alpha: baseAlpha * 0.85) ?? color,
                color.copy(alpha: baseAlpha * 0.52) ?? color,
                color.copy(alpha: baseAlpha * 0.20) ?? color,
                color.copy(alpha: 0) ?? color,
            ]
            let glowLocations: [CGFloat] = [0, 0.30, 0.68, 1]
            if let gradient = CGGradient(colorsSpace: space, colors: glowColors as CFArray, locations: glowLocations) {
                context.drawRadialGradient(
                    gradient, startCenter: center, startRadius: 0,
                    endCenter: center, endRadius: halfPixels,
                    options: []
                )
            }
        }
        let corePixels = radius * scale
        let corePath: CGPath
        switch shape {
        case .circle:
            corePath = CGPath(
                ellipseIn: CGRect(x: center.x - corePixels, y: center.y - corePixels,
                                  width: corePixels * 2, height: corePixels * 2),
                transform: nil
            )
        case .square:
            corePath = CGPath(
                roundedRect: CGRect(x: center.x - corePixels, y: center.y - corePixels,
                                    width: corePixels * 2, height: corePixels * 2),
                cornerWidth: 0.4 * scale, cornerHeight: 0.4 * scale, transform: nil
            )
        case .diamond:
            let p = CGMutablePath()
            p.move(to: CGPoint(x: center.x, y: center.y - corePixels))
            p.addLine(to: CGPoint(x: center.x + corePixels, y: center.y))
            p.addLine(to: CGPoint(x: center.x, y: center.y + corePixels))
            p.addLine(to: CGPoint(x: center.x - corePixels, y: center.y))
            p.closeSubpath()
            corePath = p
        }
        context.addPath(corePath)
        context.setFillColor(coreColor)
        context.fillPath()
        guard let image = context.makeImage() else { return nil }
        spriteCache[key] = image
        return image
    }

    private static func particleLayer(style: WireParticleStyle, radius: CGFloat,
                                      color: CGColor, light: Bool) -> CALayer {
        spriteLayer(
            shape: style.shape,
            radius: radius,
            glowRadius: 0,
            color: color,
            coreColor: color,
            light: light
        )
    }
}
