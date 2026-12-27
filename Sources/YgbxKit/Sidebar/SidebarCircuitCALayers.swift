import AppKit
import QuartzCore
import SwiftUI

// MARK: - Pre-baked sprites (cached CGImage textures, zero blur filters, zero per-frame drawing)

@MainActor
enum CircuitSprites {
    struct Key: Hashable {
        let profile: CircuitProfile
        let light: Bool
        let variant: String
        /// Pre-baked CGImages are cached by key; including the eye-care token
        /// snapshot invalidates the sprites when the user switches themes.
        let palette: EyeCareTokens?
    }

    static var cache: [Key: CGImage] = [:]

    static func resolvedCG(_ color: NSColor, light: Bool) -> CGColor {
        resolvedNS(color, light: light).cgColor
    }

    static func resolvedNS(_ color: NSColor, light: Bool) -> NSColor {
        let app = NSAppearance(named: light ? .aqua : .darkAqua) ?? NSAppearance.currentDrawing()
        var ns = color
        app.performAsCurrentDrawingAppearance {
            ns = (color.usingColorSpace(.sRGB) ?? color)
        }
        return ns
    }

    /// Ring sprite for icon ripple (drawn large so 0.85 → 1.85 scale stays sharp).
    static func haloImage(profile: CircuitProfile, light: Bool) -> CGImage? {
        let key = Key(profile: profile, light: light, variant: "halo", palette: Theme.resolved.eyeCarePalette?.tokens)
        if let cached = cache[key] { return cached }
        let px = 128
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        ctx.setStrokeColor(resolvedCG(CircuitPalette.nsColor(for: profile.tone), light: light))
        // Prototype `.halo`: 1.6px ring filling the 26pt box (`inset: -1px` on the 24pt mark).
        ctx.setLineWidth(8.0)
        let inset: CGFloat = 4
        ctx.strokeEllipse(in: CGRect(x: inset, y: inset, width: CGFloat(px) - inset * 2, height: CGFloat(px) - inset * 2))
        guard let img = ctx.makeImage() else { return nil }
        cache[key] = img
        return img
    }

    static func headStops(for profile: CircuitProfile, collapsed: Bool) -> [(CGFloat, CGFloat)] {
        // Strengthened header wash (prototype `--ha`/`--hc`): the old 12% peak was invisible on
        // the card head, so the soft band now carries a bright crest core at the sweep centre.
        let side: CGFloat = (profile == .unread || profile == .running) ? 0.10 : 0.12
        let peak: CGFloat = collapsed ? 0.30 : 0.24
        let crest: CGFloat = collapsed ? 0.46 : 0.40
        return [(0, 0), (0.30, side), (0.455, peak), (0.50, crest), (0.545, peak), (0.70, side), (1, 0)]
    }
}

// MARK: - Pure timing & pulse helpers (unit-testable without runloop)

enum CircuitTiming {
    /// Shared epoch constant for phase `residue`. Identical motes and wash bands use the same residue
    /// origin, so their `beginTime`s are congruent modulo `period` and hit the icon on the same frame.
    static let phaseOrigin: CFTimeInterval = 0

    /// Greatest `S <= now` such that `S ≡ residue (mod period)`.
    static func alignedBeginTime(residue: CFTimeInterval, period: CFTimeInterval, now: CFTimeInterval) -> CFTimeInterval {
        guard period > 0 else { return now }
        var r = residue.truncatingRemainder(dividingBy: period)
        if r < 0 { r += period }
        return r + floor((now - r) / period) * period
    }

    struct PulseSample {
        let keyTime: Double
        let scale: Double
        let opacity: Double
    }

    static func pulseSamples(arrLocalsSec: [Double], periodSec: Double, pulseDurSec: Double, peakAlpha: Double, peakScale: Double = 1.85) -> [PulseSample] {
        let fallback = [PulseSample(keyTime: 0, scale: 1, opacity: 0), PulseSample(keyTime: 1, scale: 1, opacity: 0)]
        guard let cycles = periodicKeyframes(
            arrLocalsSec: arrLocalsSec, periodSec: periodSec,
            leadDur: 0.025, trailDur: pulseDurSec,
            leadScale: 0.85, leadAlpha: 0,
            peakScale: 0.85, peakAlpha: peakAlpha,
            trailScale: peakScale, trailAlpha: 0
        ) else { return fallback }
        return cycles.map { PulseSample(keyTime: $0.keyTime, scale: $0.scale, opacity: $0.opacity) }
    }

    /// Water-ripple scan: one expanding ring burst per arrival. It starts nearly invisible just
    /// before landing, shows the ring at its brightest exactly on arrival, then keeps expanding
    /// while fading out — wrapped across ±period so ripples crossing the cycle boundary stay seamless.
    static func rippleSamples(arrLocalsSec: [Double], periodSec: Double, pulseDurSec: Double, peakAlpha: Double, startScale: Double, peakScale: Double, endScale: Double) -> [PulseSample] {
        let fallback = [PulseSample(keyTime: 0, scale: startScale, opacity: 0), PulseSample(keyTime: 1, scale: startScale, opacity: 0)]
        guard let cycles = periodicKeyframes(
            arrLocalsSec: arrLocalsSec, periodSec: periodSec,
            leadDur: 0.03, trailDur: pulseDurSec,
            leadScale: startScale, leadAlpha: 0,
            peakScale: peakScale, peakAlpha: peakAlpha,
            trailScale: endScale, trailAlpha: 0
        ) else { return fallback }
        return cycles.map { PulseSample(keyTime: $0.keyTime, scale: $0.scale, opacity: $0.opacity) }
    }

    struct MarkBeatSample {
        let keyTime: Double
        let scale: Double
        let glow: Double
    }

    /// Cyclic keyframes for the status mark: neutral between arrivals, then a short attack to
    /// `(peakScale, peakGlow)` exactly at each arrival offset and a smooth settle back to neutral.
    /// The peak keyTime matches `pulseSamples` / the wash peak / the mote landing, so the glyph,
    /// the halo ring and the row scan all fire on the same frame.
    static func markBeatSamples(arrLocalsSec: [Double], periodSec: Double, attackSec: Double, decaySec: Double, peakScale: Double, peakGlow: Double) -> [MarkBeatSample] {
        let neutral = [MarkBeatSample(keyTime: 0, scale: 1, glow: 0), MarkBeatSample(keyTime: 1, scale: 1, glow: 0)]
        guard let cycles = periodicKeyframes(
            arrLocalsSec: arrLocalsSec, periodSec: periodSec,
            leadDur: attackSec, trailDur: decaySec,
            leadScale: 1, leadAlpha: 0,
            peakScale: peakScale, peakAlpha: peakGlow,
            trailScale: 1, trailAlpha: 0
        ) else { return neutral }
        return cycles.map { MarkBeatSample(keyTime: $0.keyTime, scale: $0.scale, glow: $0.opacity) }
    }

    /// Builds seamless cyclic keyframes from periodic events: each arrival contributes a
    /// lead → peak → trail pulse, wrapped across ±period so a pulse crossing the cycle boundary
    /// evaluates its true tail/head values at keyTime 0 and 1 instead of snapping to neutral.
    private static func periodicKeyframes(
        arrLocalsSec: [Double],
        periodSec: Double,
        leadDur: Double,
        trailDur: Double,
        leadScale: Double, leadAlpha: Double,
        peakScale: Double, peakAlpha: Double,
        trailScale: Double, trailAlpha: Double
    ) -> [(keyTime: Double, scale: Double, opacity: Double)]? {
        let P = periodSec
        guard P > 1e-6, trailDur > 0 else { return nil }
        struct Event { let t: Double; let s: Double; let o: Double }
        var events: [Event] = []
        for a in arrLocalsSec {
            for shift in [-P, 0, P] {
                let base = a + shift
                events.append(Event(t: base - leadDur, s: leadScale, o: leadAlpha))
                events.append(Event(t: base, s: peakScale, o: peakAlpha))
                events.append(Event(t: base + trailDur, s: trailScale, o: trailAlpha))
            }
        }
        guard events.count >= 2 else { return nil }
        events.sort { $0.t < $1.t }

        func evaluate(_ t: Double) -> (Double, Double) {
            if t <= events[0].t { return (events[0].s, events[0].o) }
            let last = events[events.count - 1]
            if t >= last.t { return (last.s, last.o) }
            var lo = 0, hi = events.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if events[mid].t <= t { lo = mid } else { hi = mid }
            }
            let a = events[lo], b = events[hi]
            let dt = b.t - a.t
            guard dt > 1e-12 else { return (b.s, b.o) }
            let f = (t - a.t) / dt
            return (a.s + (b.s - a.s) * f, a.o + (b.o - a.o) * f)
        }

        let head = evaluate(0)
        let tail = evaluate(P)
        var raw: [(Double, Double, Double)] = [(0, head.0, head.1)]
        for e in events where e.t > 1e-9 && e.t < P - 1e-9 {
            raw.append((e.t / P, e.s, e.o))
        }
        raw.append((1, tail.0, tail.1))
        raw.sort { $0.0 < $1.0 }
        var out: [(keyTime: Double, scale: Double, opacity: Double)] = []
        for (u, s, o) in raw {
            if let last = out.last, u <= last.keyTime + 1e-6 {
                out[out.count - 1] = (keyTime: u, scale: s, opacity: o)
            } else {
                out.append((keyTime: u, scale: s, opacity: o))
            }
        }
        guard out.count >= 2 else { return nil }
        out[0] = (keyTime: 0, scale: out[0].scale, opacity: out[0].opacity)
        out[out.count - 1] = (keyTime: 1, scale: out[out.count - 1].scale, opacity: out[out.count - 1].opacity)
        return out
    }
}

@MainActor
private func resetLayerTiming(_ l: CALayer) {
    l.speed = 1
    l.timeOffset = 0
    l.beginTime = 0
}

// MARK: - 1. Per-row FX layer (wash bands + edge glow, mounted BELOW row text in `.background`)

@MainActor
final class SidebarCircuitRowFXLayer: CALayer {
    private var bandHolder = CALayer()
    private var bandLayers: [CALayer] = []
    private var edgeLayer: CAShapeLayer?
    private struct BandKey: Equatable {
        let style: CircuitScanStyle
        let profile: CircuitProfile
        let focus: Bool
        let plan: SidebarCircuitModel.SlotPlan
        let size: CGSize
        let icon: CGFloat
        let light: Bool
    }
    private var sig: BandKey?

    override init() {
        super.init()
        MainActor.assumeIsolated {
            masksToBounds = false
            actions = ["bounds": NSNull(), "position": NSNull()]
            bandHolder.masksToBounds = true
            bandHolder.cornerRadius = 9
            bandHolder.actions = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull()]
            addSublayer(bandHolder)
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var runningAnimationCount: Int {
        bandLayers.reduce(0) { $0 + ($1.animationKeys()?.count ?? 0) } + (edgeLayer?.animationKeys()?.count ?? 0)
    }

    var visibleBandCount: Int { bandLayers.filter { !$0.isHidden }.count }
    var visibleBandLayers: [CALayer] { bandLayers.filter { !$0.isHidden } }
    var hasEdgeLayer: Bool { edgeLayer?.isHidden == false }

    func configure(
        size: CGSize,
        profile: CircuitProfile?,
        isFocus: Bool,
        isHovered: Bool,
        plan: SidebarCircuitModel.SlotPlan?,
        xIconRel: CGFloat,
        animated: Bool,
        light: Bool,
        style: CircuitScanStyle = .auto
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        frame = CGRect(origin: .zero, size: CGSize(width: max(0, size.width), height: max(0, size.height)))
        let localNow = convertTime(CACurrentMediaTime(), from: nil)

        guard let profile, let plan, animated, style != .off, size.width > 4, size.height > 4 else {
            teardown()
            return
        }

        let Psec = plan.periodMs / 1000
        // Whole-point geometry keeps the BandKey stable across SwiftUI's sub-pixel re-reports,
        // so a body pass can never tear down and restart the wash/ripple animations.
        let qSize = CGSize(
            width: SidebarCircuitModel.quantize(max(0, size.width)),
            height: SidebarCircuitModel.quantize(max(0, size.height))
        )
        let rowW = qSize.width
        let rowH = qSize.height
        let bandCount = plan.reactionCount
        let wantEdge = profile == .approval || isFocus
        let qIcon = SidebarCircuitModel.quantize(xIconRel)
        let key = BandKey(style: style, profile: profile, focus: isFocus, plan: plan,
                          size: qSize, icon: qIcon, light: light)

        if sig != key || bandLayers.count < bandCount {
            rebuildBands(style: style, profile: profile, plan: plan, Psec: Psec, rowW: rowW, rowH: rowH, xIconRel: qIcon, light: light, localNow: localNow)
            updateEdge(profile: profile, plan: plan, Psec: Psec, rowW: rowW, rowH: rowH,
                       wantEdge: wantEdge, light: light, localNow: localNow)
            sig = key
        }
        // Hover never pauses or rebuilds the sweep: the sidebar must keep flowing like the
        // settings preview even while the pointer rests on a row (`isHovered` is intentionally
        // ignored here — hover only tints the row surface in SwiftUI).
        _ = isHovered
    }

    private func teardown() {
        sig = nil
        bandHolder.isHidden = true
        for b in bandLayers { b.removeAllAnimations(); b.isHidden = true; resetLayerTiming(b) }
        if let e = edgeLayer { e.removeAllAnimations(); e.isHidden = true; resetLayerTiming(e) }
    }

    private func rebuildBands(style: CircuitScanStyle, profile: CircuitProfile, plan: SidebarCircuitModel.SlotPlan, Psec: CFTimeInterval, rowW: CGFloat, rowH: CGFloat, xIconRel: CGFloat, light: Bool, localNow: CFTimeInterval) {
        bandHolder.frame = CGRect(x: 0, y: 0, width: rowW, height: rowH)
        bandHolder.isHidden = false
        resetLayerTiming(bandHolder)

        let reactionCount = plan.reactionCount
        while bandLayers.count < reactionCount {
            let b = CALayer()
            b.contentsScale = 2
            b.actions = ["transform": NSNull(), "position": NSNull(), "opacity": NSNull(), "contents": NSNull()]
            bandLayers.append(b)
            bandHolder.addSublayer(b)
        }

        if style.resolved(for: profile) == .ripple {
            let square: CGFloat = 160
            let rippleSec = min(1.35, profile.markHaloMaxDuration * 1.1)
            let peakAlpha = profile.markHaloPeakAlpha * 0.85
            let image = CircuitSprites.scan(style, profile: profile, light: light)
            let begin = CircuitTiming.alignedBeginTime(residue: CircuitTiming.phaseOrigin, period: Psec, now: localNow)
            for (k, arrival) in plan.reactionArrLocals.enumerated() {
                let b = bandLayers[k]
                b.opacity = profile == .running ? 0.78 : 1
                b.contents = image
                b.contentsGravity = .resize
                b.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                b.bounds = CGRect(x: 0, y: 0, width: square, height: square)
                b.position = CGPoint(x: xIconRel, y: rowH / 2)
                b.isHidden = false
                resetLayerTiming(b)
                b.removeAllAnimations()

                let aLocal = arrival / 1000
                let samples = CircuitTiming.rippleSamples(
                    arrLocalsSec: [aLocal], periodSec: Psec, pulseDurSec: rippleSec,
                    peakAlpha: peakAlpha, startScale: 0.28, peakScale: 0.4, endScale: 3.1
                )
                let scale = CAKeyframeAnimation(keyPath: "transform.scale")
                scale.values = samples.map { NSNumber(value: $0.scale) }
                scale.keyTimes = samples.map { NSNumber(value: $0.keyTime) }
                scale.duration = Psec
                let opacity = CAKeyframeAnimation(keyPath: "opacity")
                opacity.values = samples.map { NSNumber(value: $0.opacity) }
                opacity.keyTimes = samples.map { NSNumber(value: $0.keyTime) }
                opacity.duration = Psec
                let group = CAAnimationGroup()
                group.animations = [scale, opacity]
                group.duration = Psec
                group.repeatCount = .infinity
                group.beginTime = begin
                group.isRemovedOnCompletion = false
                b.add(group, forKey: "ripple")
            }
            for i in reactionCount..<bandLayers.count {
                bandLayers[i].isHidden = true
                bandLayers[i].removeAllAnimations()
            }
            return
        }

        let bandW: CGFloat = 210
        let bandImage = CircuitSprites.scan(style, profile: profile, light: light)
        let fHit = Double(xIconRel + bandW / 2) / Double(rowW + bandW)
        let twWashSec = plan.twWashMs / 1000
        let fWashEnd = twWashSec / Psec

        for (k, arrival) in plan.reactionArrLocals.enumerated() {
            let b = bandLayers[k]
            b.opacity = profile == .running ? 0.78 : 1
            b.contents = bandImage
            b.contentsGravity = .resize
            b.frame = CGRect(x: -bandW, y: 0, width: bandW, height: rowH)
            b.isHidden = false
            resetLayerTiming(b)
            b.removeAllAnimations()

            let sweep = CAKeyframeAnimation(keyPath: "transform.translation.x")
            sweep.values = [0, rowW + bandW, rowW + bandW]
            sweep.keyTimes = [0, NSNumber(value: fWashEnd), 1]
            sweep.duration = Psec
            sweep.repeatCount = .infinity
            sweep.calculationMode = .linear
            sweep.beginTime = CircuitTiming.alignedBeginTime(
                residue: CircuitTiming.phaseOrigin + arrival / 1000 - fHit * twWashSec,
                period: Psec, now: localNow
            )
            sweep.isRemovedOnCompletion = false
            b.add(sweep, forKey: "wash")
        }
        for i in reactionCount..<bandLayers.count {
            bandLayers[i].isHidden = true
            bandLayers[i].removeAllAnimations()
        }
    }

    private func updateEdge(profile: CircuitProfile, plan: SidebarCircuitModel.SlotPlan, Psec: CFTimeInterval, rowW: CGFloat, rowH: CGFloat, wantEdge: Bool, light: Bool, localNow: CFTimeInterval) {
        guard wantEdge else {
            if let e = edgeLayer { e.removeAllAnimations(); e.isHidden = true; resetLayerTiming(e) }
            return
        }
        let e = edgeLayer ?? CAShapeLayer()
        edgeLayer = e
        e.bounds = CGRect(x: 0, y: 0, width: rowW, height: rowH)
        e.position = CGPoint(x: rowW / 2, y: rowH / 2)
        e.path = CGPath(roundedRect: CGRect(x: 0.75, y: 0.75, width: max(1, rowW - 1.5), height: max(1, rowH - 1.5)), cornerWidth: 9, cornerHeight: 9, transform: nil)
        e.fillColor = nil
        e.strokeColor = CircuitSprites.resolvedCG(CircuitPalette.nsColor(for: profile.tone), light: light)
        e.lineWidth = 1.5
        e.zPosition = 3
        e.actions = ["opacity": NSNull(), "path": NSNull(), "frame": NSNull()]
        e.isHidden = false
        resetLayerTiming(e)
        if e.superlayer !== self { e.removeFromSuperlayer(); addSublayer(e) }
        e.removeAllAnimations()

        // Prototype: edge glow reuses the halo pulse window scaled by 0.85 (`pulseDur * 0.85`).
        let pulseDur = min(profile.markHaloMaxDuration, (plan.reactionMinGapMs / 1000) * 0.72) * 0.85
        let kf = CircuitTiming.pulseSamples(arrLocalsSec: plan.reactionArrLocals.map { $0 / 1000 }, periodSec: Psec, pulseDurSec: pulseDur, peakAlpha: profile == .approval ? 0.85 : 0.6)
        let opAnim = CAKeyframeAnimation(keyPath: "opacity")
        opAnim.values = kf.map { NSNumber(value: $0.opacity) }
        opAnim.keyTimes = kf.map { NSNumber(value: $0.keyTime) }
        opAnim.duration = Psec
        opAnim.repeatCount = .infinity
        opAnim.calculationMode = .linear
        opAnim.beginTime = CircuitTiming.alignedBeginTime(residue: CircuitTiming.phaseOrigin, period: Psec, now: localNow)
        opAnim.isRemovedOnCompletion = false
        e.add(opAnim, forKey: "edgePulse")
    }

}

// MARK: - 2. Tree-level circuit layer (wire + motes + halo, mounted in tree `.overlay` above row fills)

@MainActor
final class SidebarCircuitTreeLayer: CALayer {
    struct RowItem: Equatable {
        let id: UUID
        let rowRect: CGRect
        let profile: CircuitProfile?
        let isFocus: Bool
        let isHovered: Bool
        var iconXRel: CGFloat = SidebarCircuitModel.rowLeadingPad + SidebarCircuitModel.markSize / 2
    }

    private(set) var baseWireLayer = CAShapeLayer()
    private(set) var wireLayer = CAShapeLayer()
    private var moteHolder = CALayer()
    private let markCutoutMask = CAShapeLayer()
    private var rowFX: [UUID: RowMotes] = [:]

    private struct FlightKey: Equatable {
        let style: CircuitParticleStyle
        let profile: CircuitProfile
        let plan: SidebarCircuitModel.SlotPlan
        let origin, destination: CGPoint
        let radius: CGFloat
        let light: Bool
    }

    private final class RowMotes {
        var motes: [CALayer] = []
        var halo: CALayer?
        var sig: FlightKey?
    }

    override init() {
        super.init()
        MainActor.assumeIsolated {
            masksToBounds = false
            actions = ["bounds": NSNull(), "position": NSNull()]
            baseWireLayer.fillColor = nil
            baseWireLayer.lineCap = .round
            baseWireLayer.lineJoin = .round
            baseWireLayer.lineWidth = 1.4
            baseWireLayer.lineDashPattern = [NSNumber(value: 2), NSNumber(value: 4)]
            baseWireLayer.masksToBounds = false
            baseWireLayer.actions = ["path": NSNull(), "frame": NSNull(), "strokeColor": NSNull()]
            addSublayer(baseWireLayer)
            wireLayer.fillColor = nil
            wireLayer.lineCap = .round
            wireLayer.lineJoin = .round
            wireLayer.lineWidth = 1.5
            wireLayer.masksToBounds = false
            wireLayer.actions = ["path": NSNull(), "frame": NSNull(), "strokeColor": NSNull()]
            addSublayer(wireLayer)
            moteHolder.masksToBounds = false
            moteHolder.zPosition = 4
            moteHolder.actions = ["bounds": NSNull(), "position": NSNull()]
            addSublayer(moteHolder)
            markCutoutMask.fillRule = .evenOdd
            markCutoutMask.fillColor = CGColor.white
            markCutoutMask.actions = ["path": NSNull(), "frame": NSNull()]
            mask = markCutoutMask
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var baseWirePath: CGPath? { baseWireLayer.path }
    var activeWirePath: CGPath? { wireLayer.path }

    var visibleMoteLayers: [CALayer] {
        rowFX.values.flatMap { $0.motes.filter { !$0.isHidden } }
    }

    var haloLayerCount: Int { rowFX.values.compactMap(\.halo).filter { !$0.isHidden }.count }

    var runningAnimationCount: Int {
        rowFX.values.reduce(0) { partial, rm in
            partial + rm.motes.reduce(0) { $0 + ($1.animationKeys()?.count ?? 0) } + (rm.halo?.animationKeys()?.count ?? 0)
        }
    }

    func configure(
        size: CGSize,
        rows: [RowItem],
        schedule: SidebarCircuitModel.TrunkSchedule,
        yStart: CGFloat = 0,
        radius: CGFloat,
        animated: Bool,
        light: Bool,
        style: CircuitParticleStyle = .cursor
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        frame = CGRect(origin: .zero, size: CGSize(width: max(0, size.width), height: max(0, size.height)))
        moteHolder.frame = CGRect(origin: .zero, size: bounds.size)
        baseWireLayer.frame = CGRect(origin: .zero, size: bounds.size)
        wireLayer.frame = CGRect(origin: .zero, size: bounds.size)
        let localNow = convertTime(CACurrentMediaTime(), from: nil)

        let visible = rows.sorted { $0.rowRect.midY < $1.rowRect.midY }
        let active = visible.filter { $0.profile != nil && schedule.plans[$0.id] != nil }
        let trunkX: CGFloat = SidebarCircuitModel.trunkXInRowSpace
        updateMarkCutoutMask(visible)

        // Base wire: dashed trunk + branches to every visible task, static (0 animations).
        baseWireLayer.strokeColor = CircuitSprites.resolvedCG(CircuitPalette.wire, light: light)
        if !visible.isEmpty {
            baseWireLayer.path = SidebarCircuitModel.circuitWirePath(
                yStart: yStart,
                trunkX: trunkX,
                activeBranches: visible.map { (iconY: $0.rowRect.midY, iconX: $0.rowRect.minX + $0.iconXRel) },
                radius: radius
            )
        } else {
            baseWireLayer.path = nil
        }

        // Live wire: solid overlay from the folder to each non-stationary task; motes ride this path.
        wireLayer.strokeColor = CircuitSprites.resolvedCG(CircuitPalette.wireLive, light: light)
        if !active.isEmpty {
            wireLayer.path = SidebarCircuitModel.circuitWirePath(
                yStart: yStart,
                trunkX: trunkX,
                activeBranches: active.map { (iconY: $0.rowRect.midY, iconX: $0.rowRect.minX + $0.iconXRel) },
                radius: radius
            )
        } else {
            wireLayer.path = nil
        }

        let keep = Set(rows.map(\.id))
        for (id, rm) in rowFX where !keep.contains(id) {
            for m in rm.motes { m.removeAllAnimations(); m.removeFromSuperlayer() }
            rm.halo?.removeFromSuperlayer()
            rowFX.removeValue(forKey: id)
        }

        for row in rows {
            guard let prof = row.profile, let plan = schedule.plans[row.id], animated, style != .off else {
                if let rm = rowFX[row.id] {
                    for m in rm.motes { m.removeAllAnimations(); m.removeFromSuperlayer() }
                    rm.halo?.removeAllAnimations(); rm.halo?.removeFromSuperlayer()
                    rowFX.removeValue(forKey: row.id)
                }
                continue
            }
            let key = FlightKey(
                style: style, profile: prof, plan: plan,
                origin: CGPoint(x: trunkX, y: yStart),
                destination: CGPoint(x: row.rowRect.minX + row.iconXRel, y: row.rowRect.midY),
                radius: radius, light: light
            )

            let rm = rowFX[row.id] ?? RowMotes()
            rowFX[row.id] = rm
            if rm.sig != key {
                rebuildRowMotes(rm, style: style, row: row, prof: prof, plan: plan, yStart: yStart, trunkX: trunkX, iconXInset: row.iconXRel, light: light, localNow: localNow, radius: radius, speedScale: schedule.speedScale)
                rm.sig = key
            }
        }
        // `row.isHovered` is deliberately not consulted: hovering a row must not freeze the
        // trunk/branch particle stream (the preview has no hover pause either).
    }

    /// The 24pt `.mark` disc (z5 in the prototype) must cover the wire endpoint and arriving motes.
    /// This tree layer lives in SwiftUI `.overlay` above the row bodies, so an even-odd mask punches
    /// transparent sockets at every mark center to reproduce the prototype's z-order exactly.
    private func updateMarkCutoutMask(_ rows: [RowItem]) {
        let path = CGMutablePath()
        path.addRect(bounds)
        let r = SidebarCircuitModel.markSize / 2
        for row in rows {
            let center = CGPoint(x: row.rowRect.minX + row.iconXRel, y: row.rowRect.midY)
            path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
        markCutoutMask.frame = bounds
        markCutoutMask.path = path
    }

    private func rebuildRowMotes(_ rm: RowMotes, style: CircuitParticleStyle, row: RowItem, prof: CircuitProfile, plan: SidebarCircuitModel.SlotPlan, yStart: CGFloat, trunkX: CGFloat, iconXInset: CGFloat, light: Bool, localNow: CFTimeInterval, radius rCurve: CGFloat, speedScale: Double) {
        let Psec = plan.periodMs / 1000
        while rm.motes.count < plan.K {
            let m = CALayer()
            m.bounds = CGRect(x: 0, y: 0, width: 26, height: 14)
            m.anchorPoint = CGPoint(x: 23.0 / 26, y: 0.5)
            m.contentsGravity = .resize
            m.actions = ["transform": NSNull(), "position": NSNull(), "opacity": NSNull(), "contents": NSNull()]
            rm.motes.append(m)
            moteHolder.addSublayer(m)
        }
        for m in rm.motes {
            m.removeAllAnimations()
            resetLayerTiming(m)
        }

        let corner = SidebarCircuitModel.cornerTable(radius: Double(rCurve))
        let fFly = (plan.TflyMs / 1000) / Psec
        let samples = SidebarCircuitModel.flightSamples(
            yStart: yStart, iconY: row.rowRect.midY, iconX: row.rowRect.minX + iconXInset,
            trunkX: trunkX, radius: rCurve, flyFraction: fFly, corner: corner
        )
        let opValues: [Any] = samples.map { NSNumber(value: Double($0.opacity)) }
        let keyTimes: [NSNumber] = samples.map { NSNumber(value: $0.offset) }
        let frames = (0..<style.frameCount).compactMap {
            CircuitSprites.particle(style, profile: prof, light: light, frame: $0)
        }
        // Multi-frame sprites breathe on one global wall-clock cycle (prototype PARTICLE_FRAME_MS),
        // identical for every mote regardless of flight length — the stream reads as one living
        // current. The speed tier only stretches the tempo.
        let frameCycle = style.frameCycleMs > 0 ? style.frameCycleMs * speedScale / 1000 : 0
        let frameBegin = frameCycle > 0
            ? CircuitTiming.alignedBeginTime(residue: CircuitTiming.phaseOrigin, period: frameCycle, now: localNow)
            : 0
        // Orient the nose along the tangent. Shorten the trail at launch and
        // in the bend so it stays in the gutter instead of crossing the row.
        let transforms = samples.map { sample -> NSValue in
            let dx = max(0, sample.x - trunkX)
            let dy = max(0, row.rowRect.midY - sample.y)
            let t = min(1, sqrt(dx / max(1, rCurve)))
            let angle = atan2(1 - t, t)
            let inset = min(1, max(0.22, (sample.y - yStart) / 23))
            let length = min(inset, max(0.34, max(dx, dy) / 23))
            let translation = CATransform3DMakeTranslation(sample.x - trunkX, sample.y - yStart, 0)
            let rotation = CATransform3DRotate(translation, angle, 0, 0, 1)
            return NSValue(caTransform3D: CATransform3DScale(rotation, length, 1, 1))
        }

        for k in 0..<plan.K {
            let m = rm.motes[k]
            m.contents = frames.first
            m.contentsScale = 2
            m.isHidden = false
            // Model values match initial frame (offscreen top of trunk, invisible) so a frame before
            // Core Animation commits presentation never flashes a stray dot at the origin.
            m.position = CGPoint(x: trunkX, y: yStart)
            m.opacity = 0
            m.zPosition = 4

            let start = CircuitTiming.alignedBeginTime(residue: CircuitTiming.phaseOrigin + plan.startMs[k] / 1000, period: Psec, now: localNow)
            if frames.count > 1, frameCycle > 0 {
                let texture = CAKeyframeAnimation(keyPath: "contents")
                texture.calculationMode = .discrete
                // Core Animation requires values.count == keyTimes.count; each frame then holds
                // exactly one slot (frameCount × cycle/frames.count) of the sprite-strip cycle.
                texture.values = frames
                texture.keyTimes = frames.indices.map { NSNumber(value: Double($0) / Double(frames.count)) }
                texture.duration = frameCycle
                texture.repeatCount = .infinity
                texture.beginTime = frameBegin
                m.add(texture, forKey: "flightTexture")
            }

            let flight = CAKeyframeAnimation(keyPath: "transform")
            flight.values = transforms
            flight.keyTimes = keyTimes
            flight.duration = Psec
            flight.repeatCount = .infinity
            flight.beginTime = start
            m.add(flight, forKey: "flightTransform")

            let opAnim = CAKeyframeAnimation(keyPath: "opacity")
            opAnim.values = opValues
            opAnim.keyTimes = keyTimes
            opAnim.duration = Psec
            opAnim.repeatCount = .infinity
            opAnim.calculationMode = .linear
            opAnim.beginTime = start
            opAnim.isRemovedOnCompletion = false
            m.add(opAnim, forKey: "flightOp")
        }
        for i in plan.K..<rm.motes.count {
            rm.motes[i].isHidden = true
            rm.motes[i].opacity = 0
            rm.motes[i].removeAllAnimations()
        }

        // Every non-stationary task answers its arriving mote with a halo ring; urgency tiers
        // shape its opacity, expansion and lifetime (approval loudest, running a quiet ripple).
        let h = rm.halo ?? CALayer()
        rm.halo = h
        h.contents = CircuitSprites.haloImage(profile: prof, light: light)
        h.contentsScale = 4
        h.bounds = CGRect(x: 0, y: 0, width: SidebarCircuitModel.markSize + 2, height: SidebarCircuitModel.markSize + 2)
        h.position = CGPoint(x: row.rowRect.minX + iconXInset, y: row.rowRect.midY)
        h.zPosition = 5
        h.actions = ["transform": NSNull(), "opacity": NSNull(), "position": NSNull()]
        h.isHidden = false
        h.opacity = 0
        resetLayerTiming(h)
        if h.superlayer !== self { h.removeFromSuperlayer(); addSublayer(h) }
        h.removeAllAnimations()

        let pulseDur = min(prof.markHaloMaxDuration, (plan.reactionMinGapMs / 1000) * 0.72)
        let kf = CircuitTiming.pulseSamples(
            arrLocalsSec: plan.reactionArrLocals.map { $0 / 1000 },
            periodSec: Psec,
            pulseDurSec: pulseDur,
            peakAlpha: prof.markHaloPeakAlpha,
            peakScale: prof.markHaloPeakScale
        )
        let times: [NSNumber] = kf.map { NSNumber(value: $0.keyTime) }
        let begin = CircuitTiming.alignedBeginTime(residue: CircuitTiming.phaseOrigin, period: Psec, now: localNow)

        let scaleAnim = CAKeyframeAnimation(keyPath: "transform")
        scaleAnim.values = kf.map { NSValue(caTransform3D: CATransform3DMakeScale($0.scale, $0.scale, 1)) }
        scaleAnim.keyTimes = times
        scaleAnim.duration = Psec
        scaleAnim.repeatCount = .infinity
        scaleAnim.calculationMode = .linear
        scaleAnim.beginTime = begin
        scaleAnim.isRemovedOnCompletion = false

        let opAnim = CAKeyframeAnimation(keyPath: "opacity")
        opAnim.values = kf.map { NSNumber(value: $0.opacity) }
        opAnim.keyTimes = times
        opAnim.duration = Psec
        opAnim.repeatCount = .infinity
        opAnim.calculationMode = .linear
        opAnim.beginTime = begin
        opAnim.isRemovedOnCompletion = false

        h.add(scaleAnim, forKey: "haloScale")
        h.add(opAnim, forKey: "haloOpacity")
    }
}

// MARK: - 2b. Status-mark glyph motion (running flow spin + arrival beat/glow)

/// Drives the glyph inside the 20pt `.mark` disc. Keeps the static mark as the model state and
/// layers only GPU-cheap transform/opacity animations on top:
///   • `flowSpin`  — running/serving arcs turn once per trunk beat (wall-clock locked, same phase on every row)
///   • `arrivalBeat` + `arrivalGlow` — a short punch + hot-sprite crossfade at every mote arrival,
///     which is also the instant the row wash peaks on the icon centre and the halo ring fires.
@MainActor
final class SidebarCircuitMarkLayer: CALayer {
    private var beatLayer = CALayer()
    private var spinLayer = CALayer()
    private var glyphLayer = CALayer()
    private var hotLayer = CALayer()

    private struct MotionKey: Equatable {
        let profile: CircuitProfile
        let kind: String
        let plan: SidebarCircuitModel.SlotPlan
        let beatMs: Double
        let light: Bool
    }
    private var sig: MotionKey?

    override init() {
        super.init()
        MainActor.assumeIsolated {
            masksToBounds = false
            actions = ["bounds": NSNull(), "position": NSNull()]
            let mark = SidebarCircuitModel.markSize
            let glyph = SidebarCircuitModel.glyphSize
            for l in [beatLayer, spinLayer] {
                l.bounds = CGRect(x: 0, y: 0, width: mark, height: mark)
                l.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                l.position = CGPoint(x: mark / 2, y: mark / 2)
                l.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "opacity": NSNull()]
            }
            addSublayer(beatLayer)
            beatLayer.addSublayer(spinLayer)
            for l in [glyphLayer, hotLayer] {
                l.bounds = CGRect(x: 0, y: 0, width: glyph, height: glyph)
                l.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                l.position = CGPoint(x: mark / 2, y: mark / 2)
                l.contentsGravity = .resize
                l.contentsScale = 2
                l.actions = ["contents": NSNull(), "opacity": NSNull(), "transform": NSNull(), "position": NSNull(), "bounds": NSNull()]
                spinLayer.addSublayer(l)
            }
            hotLayer.opacity = 0
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var runningAnimationCount: Int {
        (beatLayer.animationKeys()?.count ?? 0)
            + (spinLayer.animationKeys()?.count ?? 0)
            + (hotLayer.animationKeys()?.count ?? 0)
    }

    var hasFlowSpin: Bool { spinAnimationForTesting != nil }
    var spinAnimationForTesting: CABasicAnimation? { spinLayer.animation(forKey: "flowSpin") as? CABasicAnimation }
    var hasArrivalBeat: Bool { beatLayer.animation(forKey: "arrivalBeat") is CAKeyframeAnimation }
    var hasArrivalGlow: Bool { hotLayer.animation(forKey: "arrivalGlow") is CAKeyframeAnimation }
    var glyphContents: Any? { glyphLayer.contents }
    var isMotionFrozen: Bool { beatLayer.speed == 0 && spinLayer.speed == 0 && hotLayer.speed == 0 }

    func configure(
        size: CGSize,
        profile: CircuitProfile,
        kind: String,
        plan: SidebarCircuitModel.SlotPlan?,
        beatMs: Double,
        isHovered: Bool,
        animated: Bool,
        light: Bool
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        frame = CGRect(origin: .zero, size: CGSize(width: max(0, size.width), height: max(0, size.height)))
        layoutLayers(size: frame.size)
        let localNow = convertTime(CACurrentMediaTime(), from: nil)

        guard animated, let plan, plan.periodMs > 0, size.width > 4, size.height > 4 else {
            teardown(staticProfile: profile, kind: kind, light: light)
            return
        }

        let key = MotionKey(profile: profile, kind: kind, plan: plan, beatMs: beatMs, light: light)
        if sig != key {
            rebuild(profile: profile, kind: kind, plan: plan, beatMs: beatMs, light: light, localNow: localNow)
            sig = key
        }
        // Hover never freezes the glyph beat/spin (see RowFXLayer): the flow stays continuous.
        _ = isHovered
    }

    private func layoutLayers(size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let glyphSize = CGSize(width: SidebarCircuitModel.glyphSize, height: SidebarCircuitModel.glyphSize)
        for l in [beatLayer, spinLayer] {
            l.bounds = CGRect(origin: .zero, size: size)
            l.position = center
        }
        for l in [glyphLayer, hotLayer] {
            l.bounds = CGRect(origin: .zero, size: glyphSize)
            l.position = center
        }
    }

    private func teardown(staticProfile: CircuitProfile, kind: String, light: Bool) {
        sig = nil
        for l in [beatLayer, spinLayer, hotLayer] {
            l.removeAllAnimations()
            resetLayerTiming(l)
        }
        hotLayer.opacity = 0
        glyphLayer.contents = CircuitSprites.glyph(kind, profile: staticProfile, light: light, hot: false)
        hotLayer.contents = CircuitSprites.glyph(kind, profile: staticProfile, light: light, hot: true)
    }

    private func rebuild(profile: CircuitProfile, kind: String, plan: SidebarCircuitModel.SlotPlan, beatMs: Double, light: Bool, localNow: CFTimeInterval) {
        for l in [beatLayer, spinLayer, hotLayer] {
            l.removeAllAnimations()
            resetLayerTiming(l)
        }
        glyphLayer.contents = CircuitSprites.glyph(kind, profile: profile, light: light, hot: false)
        hotLayer.contents = CircuitSprites.glyph(kind, profile: profile, light: light, hot: true)
        hotLayer.opacity = 0

        let Psec = plan.periodMs / 1000
        let arrs = plan.reactionArrLocals.map { $0 / 1000 }
        if Psec > 0, !arrs.isEmpty {
            let minGap = plan.reactionMinGapMs / 1000
            let decay = min(0.62, max(0.22, minGap * 0.55))
            let samples = CircuitTiming.markBeatSamples(
                arrLocalsSec: arrs,
                periodSec: Psec,
                attackSec: 0.07,
                decaySec: decay,
                peakScale: profile.markBeatScale,
                peakGlow: profile.markGlowAlpha
            )
            let begin = CircuitTiming.alignedBeginTime(residue: CircuitTiming.phaseOrigin, period: Psec, now: localNow)
            let times: [NSNumber] = samples.map { NSNumber(value: $0.keyTime) }

            let beat = CAKeyframeAnimation(keyPath: "transform")
            beat.values = samples.map { NSValue(caTransform3D: CATransform3DMakeScale($0.scale, $0.scale, 1)) }
            beat.keyTimes = times
            beat.duration = Psec
            beat.repeatCount = .infinity
            beat.calculationMode = .linear
            beat.beginTime = begin
            beat.isRemovedOnCompletion = false
            beatLayer.add(beat, forKey: "arrivalBeat")

            let glow = CAKeyframeAnimation(keyPath: "opacity")
            glow.values = samples.map { NSNumber(value: $0.glow) }
            glow.keyTimes = times
            glow.duration = Psec
            glow.repeatCount = .infinity
            glow.calculationMode = .linear
            glow.beginTime = begin
            glow.isRemovedOnCompletion = false
            hotLayer.add(glow, forKey: "arrivalGlow")
        }

        if profile.markSpinsContinuously {
            let spinPeriod = max(0.5, beatMs / 1000)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = Double.pi * 2
            spin.duration = spinPeriod
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            spin.beginTime = CircuitTiming.alignedBeginTime(residue: CircuitTiming.phaseOrigin, period: spinPeriod, now: localNow)
            spin.isRemovedOnCompletion = false
            spinLayer.add(spin, forKey: "flowSpin")
        }
    }
}

// MARK: - 3. Folder header wash (2 lightweight gradient bands)

@MainActor
final class SidebarCircuitHeaderLayer: CALayer {
    private(set) var bandLayers: [CALayer] = []
    private var sig = ""

    override init() {
        super.init()
        masksToBounds = true
        cornerRadius = 12
        maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        actions = ["bounds": NSNull(), "position": NSNull()]
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var runningAnimationCount: Int {
        bandLayers.reduce(0) { $0 + ($1.animationKeys()?.count ?? 0) }
    }

    func configure(size: CGSize, profile: CircuitProfile?, collapsed: Bool, animated: Bool, light: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frame = CGRect(origin: .zero, size: CGSize(width: max(0, size.width), height: max(0, size.height)))
        let localNow = convertTime(CACurrentMediaTime(), from: nil)

        guard let profile, animated, size.width > 4, size.height > 4 else {
            sig = ""
            for b in bandLayers { b.removeAllAnimations(); b.isHidden = true }
            return
        }

        let nextSig = "\(profile.rawValue)|\(collapsed)|\(light)|\(String(format: "%.1f", size.width))|\(String(format: "%.1f", size.height))"
        guard nextSig != sig || bandLayers.isEmpty else { return }
        sig = nextSig
        maskedCorners = collapsed
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner]

        let stops = CircuitSprites.headStops(for: profile, collapsed: collapsed)
        let colorCG = CircuitSprites.resolvedCG(CircuitPalette.nsColor(for: profile.tone), light: light)
        let bandW: CGFloat = 210
        // Prototype header relay: `B = round(crestTarget / (2 × trunkBeat)) × (2 × trunkBeat)`,
        // sweep period `Tw = 2B`, two bands offset by `B`, continuously crossing the head with no
        // parked tail (unlike the row wash, which waits off-row until its next departure).
        let crestTarget: Double
        switch profile {
        case .approval: crestTarget = 2.7
        case .fail: crestTarget = 2.9
        case .question: crestTarget = 3.3
        case .unread: crestTarget = 4.2
        case .running: crestTarget = 5.0
        }
        let arrRef = SidebarCircuitModel.minTrunkBeatMs / 1000 * 2
        let half = max(1, (crestTarget / arrRef).rounded()) * arrRef
        let period = 2 * half

        while bandLayers.count < 2 {
            let b = CALayer()
            b.contentsScale = 2
            b.actions = ["transform": NSNull(), "position": NSNull(), "opacity": NSNull(), "contents": NSNull()]
            bandLayers.append(b)
            addSublayer(b)
        }

        for (i, b) in bandLayers.prefix(2).enumerated() {
            b.contents = SidebarFlowGradients.band(width: bandW, height: size.height, color: colorCG, kind: .head, stops: stops).contents
            b.contentsGravity = .resize
            b.frame = CGRect(x: 0, y: 0, width: bandW, height: size.height)
            b.isHidden = false
            b.removeAllAnimations()
            resetLayerTiming(b)

            let sweep = CAKeyframeAnimation(keyPath: "transform.translation.x")
            sweep.values = [NSNumber(value: Double(-bandW)), NSNumber(value: Double(size.width))]
            sweep.keyTimes = [0, 1]
            sweep.duration = period
            sweep.repeatCount = .infinity
            sweep.calculationMode = .linear
            sweep.beginTime = CircuitTiming.alignedBeginTime(residue: -Double(i) * half, period: period, now: localNow)
            sweep.isRemovedOnCompletion = false
            b.add(sweep, forKey: "headWash")
        }
    }
}

// MARK: - Hosting NSViews (all inherit MotionVisibilityHostView -> freeze speed=0 on window occlusion)

class CircuitLayerHostView<L: CALayer>: MotionVisibilityHostView {
    let managedLayer: L
    private var configureParams: ((CGSize) -> Void)?

    override var isFlipped: Bool { true }

    init(managedLayer: L) {
        self.managedLayer = managedLayer
        super.init(frame: .zero)
        layer?.masksToBounds = false
        managedLayer.frame = CGRect(origin: .zero, size: bounds.size)
        layer?.addSublayer(managedLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateParameters(_ apply: @escaping (CGSize) -> Void) {
        configureParams = apply
        syncSizeNow()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncSizeNow()
    }

    override func layout() {
        super.layout()
        syncSizeNow()
    }

    private func syncSizeNow() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        managedLayer.frame = CGRect(origin: .zero, size: bounds.size)
        configureParams?(bounds.size)
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - SwiftUI bridges

struct SidebarCircuitRowFXView: NSViewRepresentable {
    let profile: CircuitProfile?
    let isFocus: Bool
    let isHovered: Bool
    let plan: SidebarCircuitModel.SlotPlan?
    let animated: Bool
    let light: Bool
    var style: CircuitScanStyle = .auto
    var xIconRel: CGFloat = 20

    var previewStart: CFTimeInterval?

    func makeNSView(context: Context) -> CircuitLayerHostView<SidebarCircuitRowFXLayer> {
        CircuitLayerHostView(managedLayer: SidebarCircuitRowFXLayer())
    }

    func updateNSView(_ view: CircuitLayerHostView<SidebarCircuitRowFXLayer>, context: Context) {
        view.updateParameters { [weak view] size in
            guard let view else { return }
            if let previewStart { view.managedLayer.beginTime = previewStart }
            view.managedLayer.configure(
                size: size, profile: profile, isFocus: isFocus, isHovered: isHovered,
                plan: plan, xIconRel: xIconRel,
                animated: animated, light: light, style: style
            )
        }
    }

    /// Fill-style overlay: answer the proposal directly so SwiftUI never runs
    /// an AppKit AutoLayout `fittingSize` pass per row on sidebar re-layout.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CircuitLayerHostView<SidebarCircuitRowFXLayer>, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }
}

struct SidebarCircuitMarkFXView: NSViewRepresentable {
    let profile: CircuitProfile
    let kind: String
    let plan: SidebarCircuitModel.SlotPlan?
    let beatMs: Double
    let isHovered: Bool
    let animated: Bool
    let light: Bool

    var previewStart: CFTimeInterval?

    func makeNSView(context: Context) -> CircuitLayerHostView<SidebarCircuitMarkLayer> {
        CircuitLayerHostView(managedLayer: SidebarCircuitMarkLayer())
    }

    func updateNSView(_ view: CircuitLayerHostView<SidebarCircuitMarkLayer>, context: Context) {
        view.updateParameters { [weak view] size in
            guard let view else { return }
            if let previewStart { view.managedLayer.beginTime = previewStart }
            view.managedLayer.configure(
                size: size, profile: profile, kind: kind, plan: plan,
                beatMs: beatMs, isHovered: isHovered,
                animated: animated, light: light
            )
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CircuitLayerHostView<SidebarCircuitMarkLayer>, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }
}

struct SidebarCircuitTreeFlowView: NSViewRepresentable {
    var style: CircuitParticleStyle = .cursor
    let rows: [SidebarCircuitTreeLayer.RowItem]
    let schedule: SidebarCircuitModel.TrunkSchedule
    let radius: CGFloat
    var yStart: CGFloat = 0
    let animated: Bool
    let light: Bool

    var previewStart: CFTimeInterval?

    func makeNSView(context: Context) -> CircuitLayerHostView<SidebarCircuitTreeLayer> {
        CircuitLayerHostView(managedLayer: SidebarCircuitTreeLayer())
    }

    func updateNSView(_ view: CircuitLayerHostView<SidebarCircuitTreeLayer>, context: Context) {
        view.updateParameters { [weak view] size in
            guard let view else { return }
            if let previewStart { view.managedLayer.beginTime = previewStart }
            view.managedLayer.configure(size: size, rows: rows, schedule: schedule, yStart: yStart, radius: radius, animated: animated, light: light, style: style)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CircuitLayerHostView<SidebarCircuitTreeLayer>, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }
}

struct SidebarCircuitHeaderFlow: NSViewRepresentable {
    let profile: CircuitProfile?
    let collapsed: Bool
    let animated: Bool
    let light: Bool

    func makeNSView(context: Context) -> CircuitLayerHostView<SidebarCircuitHeaderLayer> {
        CircuitLayerHostView(managedLayer: SidebarCircuitHeaderLayer())
    }

    func updateNSView(_ view: CircuitLayerHostView<SidebarCircuitHeaderLayer>, context: Context) {
        view.updateParameters { [weak view] size in
            guard let view else { return }
            view.managedLayer.configure(size: size, profile: profile, collapsed: collapsed, animated: animated, light: light)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CircuitLayerHostView<SidebarCircuitHeaderLayer>, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }
}
