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

    /// Multiplier on every flow timing (flight time, departure gap, trunk beat).
    /// `standard` deliberately runs at ~0.55× of the original per-task stream speed;
    /// `fast` restores it and `slow` drifts at ~0.4×.
    var durationScale: Double {
        switch self {
        case .slow: 2.6
        case .standard: 1.8
        case .fast: 1.0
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
        let key = Key(profile: profile, light: light, variant: "particle.\(style.rawValue).\(frame)")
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
            switch style {
            case .cursor:
                gradLine(9.5, 19.6, 1, 7, [(0, 0), (1, 0.4)])
                box(20.4, 3.3, 2.8, 7.4, phase < 0.5 ? 1 : 0.22)
            case .prompt:
                line([(10.2, 3.2), (14.8, 7), (10.2, 10.8)], 1.35, 0.95)
                let on: CGFloat = phase < 0.5 ? 0.85 : 0.28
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
                    box(13.0 + CGFloat(i) * 2.8, 7 - h / 2, 1.5, h, 0.35 + 0.65 * (CGFloat(i) / 3))
                }
            case .node:
                line([(20, 2.3), (24.6, 7), (20, 11.7), (15.4, 7), (20, 2.3)], 1.2, 0.9)
                dot(20, 7, 1.25)
            case .meteor:
                let colors = [paint(0), paint(0.22), paint(0.85)] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                              locations: [0, 0.55, 1]) {
                    ctx.saveGState()
                    ctx.move(to: CGPoint(x: 1.5, y: 7))
                    ctx.addLine(to: CGPoint(x: 20.4, y: 7))
                    ctx.setLineWidth(1.1)
                    ctx.replacePathWithStrokedPath()
                    ctx.clip()
                    ctx.drawLinearGradient(gradient, start: CGPoint(x: 1.5, y: 0),
                                           end: CGPoint(x: 21, y: 0), options: [])
                    ctx.restoreGState()
                }
                dot(22.3, 7, 1.45)
            case .arc:
                line([(1.5, 7), (6.5, 7), (9.2, 3), (12.8, 11), (15.6, 7), (22, 7)], 1.3, 0.95)
            case .photon:
                dot(21.6, 7, 1.65)
            case .off: break
            }
        }
    }

    static func scan(_ style: CircuitScanStyle, profile: CircuitProfile, light: Bool) -> CGImage? {
        guard style != .off else { return nil }
        let mode = style.resolved(for: profile)
        if mode == .ripple { return ripple(profile: profile, light: light) }
        let key = Key(profile: profile, light: light, variant: "scan." + mode.rawValue)
        return texture(key: key, width: 144, height: 56) { ctx, color in
            // The brightest point is centered at x=72 for every style.
            func ramp(y: CGFloat, height: CGFloat, peak: CGFloat, end: CGFloat = 82) {
                let colors = [0, peak, 0].map { color.copy(alpha: $0)! } as CFArray
                guard let gradient = CGGradient(colorsSpace: color.colorSpace, colors: colors,
                                                locations: [0, 72 / end, 1]) else { return }
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: y, width: 144, height: height))
                ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: end, y: 0), options: [])
                ctx.restoreGState()
            }
            ctx.setFillColor(color)
            switch mode {
            case .prism:
                ctx.translateBy(x: 8, y: 0)
                ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.29, d: 1, tx: 0, ty: 0))
                ramp(y: 0, height: 56, peak: 0.22, end: 106)
                ctx.setAlpha(0.45)
                ctx.fill(CGRect(x: 71, y: 0, width: 1.5, height: 56))
            case .edge, .base:
                for y: CGFloat in mode == .edge ? [0, 54] : [54] {
                    ramp(y: y, height: 2, peak: 0.95)
                    for step in 1...6 {
                        let offset = CGFloat(step * 2)
                        ramp(y: y == 0 ? offset : y - offset, height: 2, peak: 0.23 / CGFloat(step), end: 108)
                    }
                }
            case .veil:
                ramp(y: 0, height: 56, peak: 0.19, end: 144)
            case .grid:
                for x in stride(from: 0, through: 72, by: 6) {
                    ctx.setAlpha(CGFloat(x) / 180)
                    ctx.fill(CGRect(x: x, y: 0, width: 2, height: 56))
                }
            case .off, .auto, .ripple: break
            }
        }
    }

    /// Water-ripple scan sprite: three concentric rings centered in a square texture. The row layer
    /// anchors it on the mark center and scales it out on arrival, so each packet reads as a stone
    /// dropping into water and rings spreading across the row (clipped to the row bounds).
    static func ripple(profile: CircuitProfile, light: Bool) -> CGImage? {
        let key = Key(profile: profile, light: light, variant: "scan.ripple")
        return texture(key: key, width: 160, height: 160) { ctx, color in
            let rings: [(CGFloat, CGFloat, CGFloat)] = [(66, 1.35, 1), (44, 1.05, 0.55), (22, 0.85, 0.30)]
            ctx.setLineCap(.round)
            ctx.setShadow(offset: .zero, blur: 3, color: color.copy(alpha: 0.45) ?? color)
            ctx.setStrokeColor(color)
            for (radius, lineWidth, alpha) in rings {
                ctx.setAlpha(alpha)
                ctx.setLineWidth(lineWidth)
                ctx.strokeEllipse(in: CGRect(x: 80 - radius, y: 80 - radius, width: radius * 2, height: radius * 2))
            }
        }
    }

    /// Highlight ink for the mark's arrival flash: lighter on dark surfaces, deeper on light ones.
    static func hotCGColor(for color: NSColor, light: Bool) -> CGColor {
        let resolved = resolvedNS(color, light: light).usingColorSpace(.sRGB) ?? color
        let target: CGFloat = light ? 0 : 1
        let fraction: CGFloat = light ? 0.18 : 0.58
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
        let key = Key(profile: profile, light: light, variant: "glyph.\(kind)\(hot ? ".hot" : "")")
        return texture(key: key, width: 15, height: 15) { ctx, color in
            let ink = hot ? hotCGColor(for: CircuitPalette.nsColor(for: profile.tone), light: light) : color
            if hot && !light {
                ctx.setShadow(offset: .zero, blur: 2.5, color: color.copy(alpha: 0.9) ?? color)
            }
            ctx.scaleBy(x: 0.75, y: 0.75)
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
            strokeCircle(radius: 7.6, width: 1.7)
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
            ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: 4.5, y: 10.3))
            ctx.addLine(to: CGPoint(x: 7.9, y: 13.7))
            ctx.addLine(to: CGPoint(x: 15.5, y: 6.1))
            ctx.strokePath()
        default: // idle
            strokeCircle(radius: 5, width: 1.5)
        }
    }
}
