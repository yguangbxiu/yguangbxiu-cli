import AppKit

enum CircuitParticleStyle: String, CaseIterable {
    case cursor, prompt, reticle, bars, node, meteor, arc, photon, off

    var frameCount: Int {
        switch self {
        case .cursor, .prompt, .bars: 8
        case .reticle, .node, .meteor, .arc, .photon: 1
        case .off: 0
        }
    }

    /// Global sprite-strip cycle (prototype `PARTICLE_FRAME_MS`): every mote breathes on the same
    /// wall-clock cadence regardless of its flight length, so the flow reads as one living stream.
    var frameCycleMs: Double {
        switch self {
        case .cursor: 900
        case .prompt: 1000
        case .bars: 840
        default: 0
        }
    }

    var title: String {
        switch self {
        case .cursor: String(localized: "Cursor", bundle: .ygbxResources)
        case .prompt: String(localized: "Prompt", bundle: .ygbxResources)
        case .reticle: String(localized: "Reticle", bundle: .ygbxResources)
        case .bars: String(localized: "Data bars", bundle: .ygbxResources)
        case .node: String(localized: "Diamond node", bundle: .ygbxResources)
        case .meteor: String(localized: "Meteor", bundle: .ygbxResources)
        case .arc: String(localized: "Electric current", bundle: .ygbxResources)
        case .photon: String(localized: "Photon", bundle: .ygbxResources)
        case .off: String(localized: "Off", bundle: .ygbxResources)
        }
    }
}

enum CircuitScanStyle: String, CaseIterable {
    case auto, prism, edge, veil, grid, base, ripple, off

    var title: String {
        switch self {
        case .auto: String(localized: "Match task status", bundle: .ygbxResources)
        case .prism: String(localized: "Prism sweep", bundle: .ygbxResources)
        case .edge: String(localized: "Twin rails", bundle: .ygbxResources)
        case .veil: String(localized: "Soft light", bundle: .ygbxResources)
        case .grid: String(localized: "Digital grid", bundle: .ygbxResources)
        case .base: String(localized: "Comet underline", bundle: .ygbxResources)
        case .ripple: String(localized: "Water ripples", bundle: .ygbxResources)
        case .off: String(localized: "Off", bundle: .ygbxResources)
        }
    }
}

extension CircuitParticleStyle {
    /// Parses `sidebar.particleStyle` from settings.json; unknown values fall back to `.cursor`.
    init(configValue raw: String?) {
        let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        self = CircuitParticleStyle(rawValue: normalized) ?? .cursor
    }
}

extension CircuitScanStyle {
    /// Parses `sidebar.scanStyle` from settings.json; unknown values fall back to `.auto`.
    init(configValue raw: String?) {
        let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        self = CircuitScanStyle(rawValue: normalized) ?? .auto
    }

    func resolved(for profile: CircuitProfile) -> Self {
        guard self == .auto else { return self }
        switch profile {
        case .approval: return .prism
        case .question: return .edge
        case .unread: return .veil
        case .running: return .base
        case .fail: return .grid
        }
    }
}

enum CircuitFlowSpeed: String, CaseIterable {
    case slow, standard, fast

    /// Multiplier on every flow timing (flight time, trunk grid beat, wash, spin, sprite frames).
    /// Because flight and beat scale together, the photon spacing on the trunk (speed × beat) is
    /// identical across tiers — only the tempo changes.
    /// `standard` IS the prototype reference tempo (46 pt/s, 300 ms grid): the departure rate that
    /// reads as one continuous stream; slower tiers stretch the per-point arrival interval and
    /// start looking pulsed again, so they are opt-in only.
    var durationScale: Double {
        switch self {
        case .slow: 1.8
        case .standard: 1.0
        case .fast: 0.65
        }
    }

    var title: String {
        switch self {
        case .slow: String(localized: "Slow", bundle: .ygbxResources)
        case .standard: String(localized: "Standard", bundle: .ygbxResources)
        case .fast: String(localized: "Fast", bundle: .ygbxResources)
        }
    }
}

extension CircuitFlowSpeed {
    /// Parses `sidebar.flowSpeed` from settings.json; unknown values fall back to `.standard`.
    init(configValue raw: String?) {
        let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        self = CircuitFlowSpeed(rawValue: normalized) ?? .standard
    }
}

@MainActor
extension CircuitSprites {
    // Draw once per style, tone and appearance. All slots reuse the same Retina image.
    private static func texture(key: Key, width: Int, height: Int,
                                draw: (CGContext, CGColor) -> Void) -> CGImage? {
        if let image = cache[key] { return image }
        guard let ctx = CGContext(data: nil, width: width * 2, height: height * 2,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(ctx.height))
        ctx.scaleBy(x: 2, y: -2)
        let color = resolvedCG(CircuitPalette.nsColor(for: key.profile.tone), light: key.light)
        draw(ctx, color)
        let image = ctx.makeImage()
        cache[key] = image
        return image
    }

    static func particle(_ style: CircuitParticleStyle, profile: CircuitProfile, light: Bool, frame: Int = 0) -> CGImage? {
        guard (0..<style.frameCount).contains(frame) else { return nil }
        let phase = CGFloat(frame) / CGFloat(max(1, style.frameCount))
        let key = Key(profile: profile, light: light, variant: "particle.\(style.rawValue).\(frame)", palette: Theme.resolved.eyeCarePalette?.tokens)
        return texture(key: key, width: 26, height: 14) { ctx, color in
            // Geek-minimal glyph set: terminal cursor, >_ prompt, HUD reticle, data bars and a
            // diamond circuit node. Crisp 1px-class strokes, single color, no glow or ornaments.
            ctx.setLineCap(.butt)
            ctx.setLineJoin(.miter)
            ctx.setStrokeColor(color)
            ctx.setFillColor(color)
            let paint = { (alpha: CGFloat) in color.copy(alpha: alpha) ?? color }
            func line(_ points: [(CGFloat, CGFloat)], _ width: CGFloat, _ alpha: CGFloat = 1) {
                ctx.setAlpha(alpha)
                ctx.setLineWidth(width)
                ctx.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
                ctx.strokePath()
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ alpha: CGFloat = 1) {
                ctx.setAlpha(alpha)
                ctx.fill(CGRect(x: x, y: y, width: w, height: h))
            }
            func gradLine(_ x0: CGFloat, _ x1: CGFloat, _ width: CGFloat, _ y: CGFloat, _ stops: [(CGFloat, CGFloat)]) {
                let colors = stops.map { paint($0.1) } as CFArray
                guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                                locations: stops.map { $0.0 }) else { return }
                ctx.saveGState()
                ctx.clip(to: CGRect(x: x0, y: y - width / 2, width: x1 - x0, height: width))
                ctx.drawLinearGradient(gradient, start: CGPoint(x: x0, y: 0), end: CGPoint(x: x1, y: 0), options: [])
                ctx.restoreGState()
            }
            func dot(_ cx: CGFloat, _ cy: CGFloat, _ radius: CGFloat, _ alpha: CGFloat = 1) {
                ctx.setAlpha(alpha)
                ctx.setFillColor(color)
                ctx.fillEllipse(in: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))
            }
            // Breathing floor: every multi-frame sprite keeps a clearly visible core in every
            // frame. A deep off-phase (the old 0.22 block) dimmed the entire stream in lockstep
            // on light cards and read as one pulse ending before the next began.
            let breathe = 0.6 + 0.4 * (0.5 + 0.5 * cos(2 * .pi * phase))
            switch style {
            case .cursor:
                // Long fading trail so neighbours on the shared 300ms grid (~13.8pt apart)
                // overlap into one continuous stream, with a gently breathing terminal block.
                gradLine(4.6, 19.8, 1, 7, [(0, 0), (0.55, 0.5), (1, 0.6)])
                box(20.4, 3.3, 2.8, 7.4, breathe)
            case .prompt:
                line([(10.2, 3.2), (14.8, 7), (10.2, 10.8)], 1.35, 0.95)
                let on = 0.55 + 0.4 * (0.5 + 0.5 * cos(2 * .pi * phase))
                gradLine(16.2, 21.6, 1.35, 10.2, [(0, 0), (0.2, on), (1, on)])
            case .reticle:
                line([(12.2, 7), (16.3, 7)], 1.15, 0.92)
                line([(22.9, 7), (25.6, 7)], 1.15, 0.92)
                line([(19.6, 1.8), (19.6, 4.7)], 1.15, 0.92)
                line([(19.6, 9.3), (19.6, 12.2)], 1.15, 0.92)
                dot(19.6, 7, 1.2)
            case .bars:
                let base: [CGFloat] = [4.2, 7.6, 3.0, 5.8]
                for i in 0..<4 {
                    let wave = 0.5 + 0.5 * sin(2 * .pi * (phase + CGFloat(i) * 0.25))
                    let h = base[i] * (0.62 + 0.38 * wave)
                    box(13.0 + CGFloat(i) * 2.8, 7 - h / 2, 1.5, h, 0.45 + 0.55 * (CGFloat(i) / 3))
                }
            case .node:
                line([(20, 2.3), (24.6, 7), (20, 11.7), (15.4, 7), (20, 2.3)], 1.2, 0.9)
                dot(20, 7, 1.25)
            case .meteor:
                // Heavier meteor: thicker brighter tail + enlarged head (user feedback: too small).
                let colors = [paint(0), paint(0.30), paint(0.95)] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                              locations: [0, 0.55, 1]) {
                    ctx.saveGState()
                    ctx.move(to: CGPoint(x: 1.5, y: 7))
                    ctx.addLine(to: CGPoint(x: 20.4, y: 7))
                    ctx.setLineWidth(1.8)
                    ctx.replacePathWithStrokedPath()
                    ctx.clip()
                    ctx.drawLinearGradient(gradient, start: CGPoint(x: 1.5, y: 0),
                                           end: CGPoint(x: 21, y: 0), options: [])
                    ctx.restoreGState()
                }
                dot(22.3, 7, 2.35)
            case .arc:
                line([(1.5, 7), (6.5, 7), (9.2, 3), (12.8, 11), (15.6, 7), (22, 7)], 1.3, 0.95)
            case .photon:
                // Enlarged core with a soft radial halo so the light dot reads clearly at the
                // ~13.8pt trunk spacing (user feedback: too small).
                if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: [paint(0.30), paint(0)] as CFArray, locations: [0, 1]) {
                    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 21.6, y: 7), startRadius: 0.6,
                                           endCenter: CGPoint(x: 21.6, y: 7), endRadius: 4.4, options: [])
                }
                dot(21.6, 7, 2.6)
            case .off: break
            }
        }
    }

    /// Row wash band sprite, 1:1 with prototype `.scan-band[data-mode=…]` (210pt wide, brightest
    /// point at the horizontal centre). Only transform/opacity animate on top of this texture.
    static func scan(_ style: CircuitScanStyle, profile: CircuitProfile, light: Bool) -> CGImage? {
        guard style != .off else { return nil }
        let mode = style.resolved(for: profile)
        if mode == .ripple { return ripple(profile: profile, light: light) }
        let key = Key(profile: profile, light: light, variant: "scan." + mode.rawValue, palette: Theme.resolved.eyeCarePalette?.tokens)
        return texture(key: key, width: 210, height: 56) { ctx, color in
            let W: CGFloat = 210
            let H: CGFloat = 56
            let mid: CGFloat = W / 2
            func hGradient(_ pts: [(CGFloat, CGFloat)], x0: CGFloat = 0, x1: CGFloat = W) {
                let colors = pts.map { color.copy(alpha: $0.1)! } as CFArray
                guard let g = CGGradient(colorsSpace: color.colorSpace, colors: colors,
                                         locations: pts.map { $0.0 }) else { return }
                ctx.drawLinearGradient(g, start: CGPoint(x: x0, y: 0), end: CGPoint(x: x1, y: 0), options: [])
            }
            func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat,
                         _ alpha: CGFloat, fade: CGFloat = 1) {
                ctx.saveGState()
                ctx.translateBy(x: cx, y: cy)
                ctx.scaleBy(x: rx, y: ry)
                let colors = [color.copy(alpha: alpha)!, color.copy(alpha: 0)!, color.copy(alpha: 0)!] as CFArray
                if let g = CGGradient(colorsSpace: color.colorSpace, colors: colors, locations: [0, fade, 1]) {
                    ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0,
                                           endCenter: .zero, endRadius: 1, options: [])
                }
                ctx.restoreGState()
            }
            switch mode {
            case .prism:
                let skew = tan(17 * CGFloat.pi / 180)
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: H))
                ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: -skew, d: 1, tx: skew * H / 2, ty: 0))
                // ::before — skewed wide wash (CSS stops scaled by the 0.26 element opacity).
                hGradient([(0.14, 0), (0.36, 0.052), (0.5, 0.26), (0.66, 0.026), (0.86, 0)])
                // ::after — 1.5px bright crest line at 50% with an 8px glow.
                ctx.setShadow(offset: .zero, blur: 8, color: color.copy(alpha: 0.5))
                ctx.setFillColor(color.copy(alpha: 0.5) ?? color)
                ctx.fill(CGRect(x: mid - 0.75, y: 0, width: 1.5, height: H))
                ctx.restoreGState()
            case .edge:
                // Twin rails: 2px gradients along both borders with a 4px drop glow.
                for y: CGFloat in [0, H - 2] {
                    ctx.saveGState()
                    ctx.clip(to: CGRect(x: 0, y: y, width: W, height: 2))
                    ctx.setShadow(offset: .zero, blur: 4, color: color.copy(alpha: 0.5))
                    hGradient([(0.08, 0), (0.38, 0.48), (0.5, 1), (0.7, 0.09), (0.92, 0)])
                    ctx.restoreGState()
                }
                // ::after — soft haloes hugging the top and bottom edges at the sweep centre.
                ellipse(mid, 0, W * 0.24, H * 0.44, 0.28, fade: 0.72)
                ellipse(mid, H, W * 0.24, H * 0.44, 0.28, fade: 0.72)
            case .veil:
                ellipse(mid, H / 2, W * 0.58, H * 1.08, 0.22, fade: 0.72)
                hGradient([(0.32, 0), (0.5, 0.11), (0.68, 0)])
            case .grid:
                // Repeating 2px bars every 6px, alpha-shaped by the 15%→50%→82% mask.
                func maskAt(_ x: CGFloat) -> CGFloat {
                    let u = x / W
                    if u <= 0.15 || u >= 0.82 { return 0 }
                    return u < 0.5 ? (u - 0.15) / 0.35 : (0.82 - u) / 0.32
                }
                for x in stride(from: CGFloat(0), through: W - 2, by: 6) {
                    ctx.setAlpha(0.34 * maskAt(x + 1))
                    ctx.fill(CGRect(x: x, y: 0, width: 2, height: H))
                }
                // ::after — dashed 2px crest line at the centre (4-on/2-off) with a 6px glow.
                ctx.setAlpha(0.8)
                ctx.setShadow(offset: .zero, blur: 6, color: color.copy(alpha: 0.5))
                var y: CGFloat = 0
                while y < H {
                    ctx.fill(CGRect(x: mid - 1, y: y, width: 2, height: min(4, H - y)))
                    y += 6
                }
            case .base:
                // Comet underline only — keeps the row body clear for running/serving rows.
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: H - 14, width: W, height: 14))
                ellipse(mid, H, W * 0.34, 14 * 1.15, 0.34, fade: 0.7)
                ctx.restoreGState()
                ctx.saveGState()
                ctx.clip(to: CGRect(x: W * 0.24, y: H - 2, width: W * 0.52, height: 2))
                ctx.setShadow(offset: .zero, blur: 6, color: color.copy(alpha: 0.5))
                hGradient([(0, 0), (0.5, 1), (1, 0)], x0: W * 0.24, x1: W * 0.76)
                ctx.restoreGState()
            case .off, .auto, .ripple: break
            }
        }
    }

    /// Water-ripple scan sprite: three concentric rings centered in a square texture, sized to the
    /// prototype's 150px `.scan-band[data-mode="ripple"]` proportions (outer 50% of the box, inner
    /// rings at 17% / 33% inset, 1.35 / 1.05 / 0.85 borders with 7 / 6 / 5 glows). The row layer
    /// anchors it on the mark center and scales it out on arrival, so each packet reads as a stone
    /// dropping into water and rings spreading across the row (clipped to the row bounds).
    static func ripple(profile: CircuitProfile, light: Bool) -> CGImage? {
        let key = Key(profile: profile, light: light, variant: "scan.ripple", palette: Theme.resolved.eyeCarePalette?.tokens)
        return texture(key: key, width: 160, height: 160) { ctx, color in
            let rings: [(radius: CGFloat, lineWidth: CGFloat, alpha: CGFloat, glow: CGFloat, glowAlpha: CGFloat)] = [
                (78, 1.45, 0.92, 7, 0.45),
                (51.5, 1.12, 0.55, 6, 0.28),
                (26.5, 0.9, 0.32, 5, 0.16),
            ]
            ctx.setLineCap(.round)
            ctx.setStrokeColor(color)
            for ring in rings {
                ctx.setShadow(offset: .zero, blur: ring.glow, color: color.copy(alpha: ring.glowAlpha) ?? color)
                ctx.setAlpha(ring.alpha)
                ctx.setLineWidth(ring.lineWidth)
                ctx.strokeEllipse(in: CGRect(x: 80 - ring.radius, y: 80 - ring.radius, width: ring.radius * 2, height: ring.radius * 2))
            }
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
        }
    }

    /// Highlight ink for the mark's arrival flash: lighter on dark surfaces (58% tone + 42% white),
    /// deeper on light ones (82% tone + 18% black) — 1:1 with the prototype `.m-hot` mix.
    static func hotCGColor(for color: NSColor, light: Bool) -> CGColor {
        let resolved = resolvedNS(color, light: light).usingColorSpace(.sRGB) ?? color
        let target: CGFloat = light ? 0 : 1
        let fraction: CGFloat = light ? 0.18 : 0.42
        func mix(_ c: CGFloat) -> CGFloat { c + (target - c) * fraction }
        return NSColor(
            srgbRed: mix(resolved.redComponent),
            green: mix(resolved.greenComponent),
            blue: mix(resolved.blueComponent),
            alpha: 1
        ).cgColor
    }

    /// Pre-baked status glyph textures (`normal` and `hot` flash overlay) matching `CircuitStatusGlyph`
    /// paths 1:1, so the CA-rendered mark and the static SwiftUI fallback look identical.
    static func glyph(_ kind: String, profile: CircuitProfile, light: Bool, hot: Bool) -> CGImage? {
        let key = Key(profile: profile, light: light, variant: "glyph.\(kind)\(hot ? ".hot" : "")", palette: Theme.resolved.eyeCarePalette?.tokens)
        return texture(key: key, width: Int(SidebarCircuitModel.glyphSize), height: Int(SidebarCircuitModel.glyphSize)) { ctx, color in
            let ink = hot ? hotCGColor(for: CircuitPalette.nsColor(for: profile.tone), light: light) : color
            if hot && !light {
                ctx.setShadow(offset: .zero, blur: 2.5, color: color.copy(alpha: 0.9) ?? color)
            }
            drawGlyph(kind, in: ctx, ink: ink)
        }
    }

    private static func drawGlyph(_ kind: String, in ctx: CGContext, ink: CGColor) {
        ctx.setStrokeColor(ink)
        ctx.setFillColor(ink)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        func strokeCircle(radius r: CGFloat, width w: CGFloat) {
            ctx.setLineWidth(w)
            ctx.addEllipse(in: CGRect(x: 10 - r, y: 10 - r, width: r * 2, height: r * 2))
            ctx.strokePath()
        }
        func dot(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        }
        func strokeArc(center: CGPoint, radius r: CGFloat, from startDeg: CGFloat, to endDeg: CGFloat, steps: Int) {
            for i in 0...steps {
                let deg = startDeg + (endDeg - startDeg) * CGFloat(i) / CGFloat(steps)
                let rad = deg * .pi / 180
                let p = CGPoint(x: center.x + r * cos(rad), y: center.y + r * sin(rad))
                if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
            }
            ctx.strokePath()
        }

        switch kind {
        case "approval":
            strokeCircle(radius: 7.6, width: 1.8)
            ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: 10, y: 6))
            ctx.addLine(to: CGPoint(x: 10, y: 11))
            ctx.strokePath()
            dot(10, 14, 1.1)
        case "question":
            strokeCircle(radius: 7.6, width: 1.8)
            let center = CGPoint(x: 10, y: 7.7)
            let r: CGFloat = 1.95
            let steps = 18
            ctx.setLineWidth(1.6)
            for i in 0...steps {
                let deg = -165 + (40 - -165) * CGFloat(i) / CGFloat(steps)
                let rad = deg * .pi / 180
                let p = CGPoint(x: center.x + r * cos(rad), y: center.y + r * sin(rad))
                if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
            }
            ctx.addQuadCurve(to: CGPoint(x: 10, y: 11), control: CGPoint(x: 10, y: 9.8))
            ctx.strokePath()
            dot(10, 13.7, 1.0)
        case "running":
            ctx.setLineWidth(2)
            strokeArc(center: CGPoint(x: 10, y: 10), radius: 7.2, from: -90, to: 205.5, steps: 32)
            dot(10, 10, 2.4)
        case "fail":
            strokeCircle(radius: 7.6, width: 1.8)
            ctx.setLineWidth(1.8)
            ctx.move(to: CGPoint(x: 7.3, y: 7.3))
            ctx.addLine(to: CGPoint(x: 12.7, y: 12.7))
            ctx.move(to: CGPoint(x: 12.7, y: 7.3))
            ctx.addLine(to: CGPoint(x: 7.3, y: 12.7))
            ctx.strokePath()
        case "done":
            strokeCircle(radius: 7.6, width: 1.8)
            ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: 6.5, y: 10.3))
            ctx.addLine(to: CGPoint(x: 8.9, y: 12.7))
            ctx.addLine(to: CGPoint(x: 13.6, y: 7.7))
            ctx.strokePath()
        default: // idle
            strokeCircle(radius: 7.4, width: 1.7)
            dot(10, 10, 2.2)
        }
    }
}
