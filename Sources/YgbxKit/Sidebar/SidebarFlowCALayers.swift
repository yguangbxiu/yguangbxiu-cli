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
        /// Quantised (location, alpha) pairs — the same colour can carry different stop shapes
        /// (e.g. expanded vs collapsed header wash), which must not share one cached texture.
        let stops: [Int]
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

    private static func bandTexture(color: CGColor, kind: SidebarScanBandKind,
                                    stops: [(CGFloat, CGFloat)]) -> CGImage? {
        let quantised = stops.flatMap { [Int(($0.0 * 1000).rounded()), Int(($0.1 * 1000).rounded())] }
        let key = BandTextureKey(kind: kind.rawValue, color: FlowRGBAKey(color), stops: quantised)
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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarFlowHostingView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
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
