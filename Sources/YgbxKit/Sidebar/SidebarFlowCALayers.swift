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
