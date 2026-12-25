import SwiftUI

// MARK: - Vector glyphs ported from prototype `<symbol>` paths (viewBox 20x20 / 12x12)

private extension Path {
    mutating func line(_ from: CGPoint, _ to: CGPoint) {
        move(to: from)
        addLine(to: to)
    }
}

struct CircuitFolderGlyph: View {
    var tone: CircuitTone? = nil
    var size: CGFloat = 17

    var body: some View {
        let color = tone.map { CircuitPalette.color(for: $0) } ?? Color(nsColor: CircuitPalette.muted)
        return CircuitFolderShape()
            .stroke(color, style: StrokeStyle(lineWidth: 1.6 * size / 20, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

struct CircuitFolderShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 20
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(2.6, 5.6))
        path.addQuadCurve(to: p(4.4, 3.8), control: p(2.6, 3.8))
        path.addLine(to: p(7.7, 3.8))
        path.addLine(to: p(9.4, 5.8))
        path.addLine(to: p(15.6, 5.8))
        path.addQuadCurve(to: p(17.4, 7.6), control: p(17.4, 5.8))
        path.addLine(to: p(17.4, 14.2))
        path.addQuadCurve(to: p(15.6, 16), control: p(17.4, 16))
        path.addLine(to: p(4.4, 16))
        path.addQuadCurve(to: p(2.6, 14.2), control: p(2.6, 16))
        path.closeSubpath()
        return path
    }
}

/// `.mark` 20pt glyph: approval `!`, question `?`, running arc + dot, fail `×`, done ring + `✓`, idle ring + dot.
struct CircuitStatusGlyph: View {
    let kind: String
    let tone: CircuitTone
    var size: CGFloat = SidebarCircuitModel.glyphSize

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 20
            let color = GraphicsContext.Shading.color(CircuitPalette.color(for: tone))
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }

            func strokeCircle(r: CGFloat, w: CGFloat) {
                var path = Path()
                path.addEllipse(in: CGRect(x: (10 - r) * s, y: (10 - r) * s, width: 2 * r * s, height: 2 * r * s))
                context.stroke(path, with: color, style: StrokeStyle(lineWidth: w * s, lineCap: .round, lineJoin: .round))
            }

            func dot(_ cx: CGFloat, _ cy: CGFloat, r: CGFloat) {
                var path = Path()
                path.addEllipse(in: CGRect(x: (cx - r) * s, y: (cy - r) * s, width: 2 * r * s, height: 2 * r * s))
                context.fill(path, with: color)
            }

            switch kind {
            case "approval":
                strokeCircle(r: 7.6, w: 1.8)
                var p1 = Path()
                p1.line(p(10, 6), p(10, 11))
                context.stroke(p1, with: color, style: StrokeStyle(lineWidth: 2 * s, lineCap: .round))
                dot(10, 14, r: 1.1)
            case "question":
                strokeCircle(r: 7.6, w: 1.8)
                var hook = Path()
                hook.addArc(center: p(10, 7.7), radius: 1.95 * s, startAngle: .degrees(-165), endAngle: .degrees(40), clockwise: false)
                hook.addQuadCurve(to: p(10, 11), control: p(10, 9.8))
                context.stroke(hook, with: color, style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
                dot(10, 13.7, r: 1.0)
            case "running":
                var arc = Path()
                arc.addArc(center: p(10, 10), radius: 7.2 * s, startAngle: .degrees(-90), endAngle: .degrees(205.5), clockwise: false)
                context.stroke(arc, with: color, style: StrokeStyle(lineWidth: 2 * s, lineCap: .round))
                dot(10, 10, r: 2.4)
            case "fail":
                strokeCircle(r: 7.6, w: 1.8)
                var cross = Path()
                cross.line(p(7.3, 7.3), p(12.7, 12.7))
                cross.move(to: p(12.7, 7.3))
                cross.addLine(to: p(7.3, 12.7))
                context.stroke(cross, with: color, style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round))
            case "done":
                strokeCircle(r: 7.6, w: 1.8)
                var check = Path()
                check.move(to: p(6.5, 10.3))
                check.addLine(to: p(8.9, 12.7))
                check.addLine(to: p(13.6, 7.7))
                context.stroke(check, with: color, style: StrokeStyle(lineWidth: 2 * s, lineCap: .round, lineJoin: .round))
            default: // idle
                strokeCircle(r: 7.4, w: 1.7)
                dot(10, 10, r: 2.2)
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// `.mark` 24x24 circular chip — background MUST equal `--row-bg` so it never shows a mismatched disc.
/// Non-stationary marks swap the static Canvas glyph for a Core Animation glyph that spins (running)
/// and answers each arriving mote / scan peak with a beat + highlight flash; everything else stays static.
struct CircuitMarkView: View {
    let presentation: CircuitRowPresentation
    let rowSurface: Color
    var fxPlan: SidebarCircuitModel.SlotPlan? = nil
    var beatMs: Double = 0
    var isHovered: Bool = false
    var animated: Bool = false
    var light: Bool = false
    var previewStart: CFTimeInterval? = nil

    var body: some View {
        ZStack {
            Circle().fill(rowSurface)
            if animated, let profile = presentation.profile {
                SidebarCircuitMarkFXView(
                    profile: profile,
                    kind: presentation.markSymbol,
                    plan: fxPlan,
                    beatMs: beatMs,
                    isHovered: isHovered,
                    animated: animated,
                    light: light,
                    previewStart: previewStart
                )
                .frame(width: SidebarCircuitModel.markSize, height: SidebarCircuitModel.markSize)
            } else {
                CircuitStatusGlyph(
                    kind: presentation.markSymbol,
                    tone: presentation.tone,
                    size: SidebarCircuitModel.glyphSize
                )
            }
        }
        .frame(width: SidebarCircuitModel.markSize, height: SidebarCircuitModel.markSize)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// `.state-text` pill: solid amber approval, violet outline question, soft red fail, soft mint unread,
/// plain cyan-tinted running text, quiet plain muted text; `is-focus` appends `›`.
struct CircuitStatePill: View {
    let presentation: CircuitRowPresentation

    private var toneColor: Color { CircuitPalette.color(for: presentation.tone) }

    private var isCompactPlain: Bool {
        presentation.pillStyle == .plainRunning || presentation.pillStyle == .plainQuiet
    }

    private var fillColor: Color {
        switch presentation.pillStyle {
        case .solidAmber: return Color(nsColor: CircuitPalette.amber)
        case .outlinedViolet: return toneColor.opacity(0.12)
        case .softRed: return toneColor.opacity(0.14)
        case .softMint: return toneColor.opacity(0.11)
        case .plainRunning, .plainQuiet: return .clear
        }
    }

    private var borderColor: Color {
        switch presentation.pillStyle {
        case .outlinedViolet: return toneColor.opacity(0.40)
        case .softRed: return toneColor.opacity(0.34)
        case .softMint: return toneColor.opacity(0.24)
        default: return .clear
        }
    }

    private var foreground: Color {
        switch presentation.pillStyle {
        case .solidAmber: return Color(nsColor: CircuitPalette.onAmber)
        case .plainRunning:
            return Color(nsColor: CircuitPalette.mix(CircuitPalette.cyan, into: CircuitPalette.muted, fraction: 0.72))
        case .plainQuiet:
            return Color(nsColor: CircuitPalette.muted).opacity(0.85)
        default:
            return toneColor
        }
    }

    private var weight: Font.Weight {
        switch presentation.pillStyle {
        case .solidAmber: return .semibold // 650
        case .plainRunning: return .medium // 500
        case .plainQuiet: return .regular // 450
        default: return .medium // 550
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Text(presentation.stateText)
                .lineLimit(1)
            if presentation.isFocus {
                Text("›")
                    .fontWeight(.bold)
                    .opacity(0.85)
            }
        }
        .font(.system(size: 11, weight: weight))
        .foregroundStyle(foreground)
        .padding(.horizontal, isCompactPlain ? 0 : 7)
        .padding(.vertical, 2)
        .frame(minWidth: isCompactPlain ? 0 : 52)
        .background(Capsule().fill(fillColor))
        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }
}

// MARK: - `.l2` worktree / brand icon / short model / 5-bar effort

enum CircuitBrandKind: Equatable {
    case claude, deepseek, codex, other
}

struct CircuitWorktreeSlot: View {
    /// The slot always reserves its 18pt width: a task without a worktree keeps the glyph in a
    /// dimmed muted grey so the column never shifts; a linked worktree lights it in the worktree tint.
    var hasWorktree: Bool

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 20
            let tint: Color = hasWorktree
                ? Color(nsColor: CircuitPalette.wt)
                : Color(nsColor: CircuitPalette.muted).opacity(0.4)
            let color = GraphicsContext.Shading.color(tint)
            func circle(_ cx: CGFloat, _ cy: CGFloat) {
                var p = Path()
                p.addEllipse(in: CGRect(x: (cx - 2) * s, y: (cy - 2) * s, width: 4 * s, height: 4 * s))
                context.stroke(p, with: color, style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round))
            }
            circle(6, 5); circle(14, 7); circle(6, 15)
            var lines = Path()
            lines.move(to: CGPoint(x: 6 * s, y: 7 * s))
            lines.addLine(to: CGPoint(x: 6 * s, y: 13 * s))
            lines.move(to: CGPoint(x: 8 * s, y: 6.2 * s))
            lines.addCurve(to: CGPoint(x: 14 * s, y: 7 * s), control1: CGPoint(x: 11 * s, y: 8 * s), control2: CGPoint(x: 14 * s, y: 8 * s))
            lines.move(to: CGPoint(x: 6 * s, y: 13 * s))
            lines.addCurve(to: CGPoint(x: 14 * s, y: 9 * s), control1: CGPoint(x: 6 * s, y: 10.5 * s), control2: CGPoint(x: 14 * s, y: 11 * s))
            context.stroke(lines, with: color, style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round))
        }
        .frame(width: 14, height: 14)
        .frame(width: 18, height: 16, alignment: .leading)
        .accessibilityHidden(true)
    }
}

struct CircuitBrandSlot: View {
    let template: AgentTemplate
    var size: CGFloat = 17

    private var brand: CircuitBrandKind {
        let asset = (template.iconAsset ?? "").lowercased()
        let title = template.title.lowercased()
        let id = template.id.lowercased()
        if asset.contains("claude") || title.contains("claude") || id == "claude-code" || id == "claude" { return .claude }
        if asset.contains("codex") || title.contains("codex") || id == "codex" { return .codex }
        if asset.contains("deepseek") || title.contains("deepseek") || id == "dsh" || id == "deepseek" { return .deepseek }
        return .other
    }

    var body: some View {
        Group {
            switch brand {
            case .claude:
                ClaudeStarShape()
                    .fill(Color(nsColor: CircuitPalette.claude))
                    .frame(width: size, height: size)
            case .deepseek:
                DeepSeekMarkShape()
                    .fill(Color(nsColor: CircuitPalette.deepseek))
                    .frame(width: size, height: size)
            case .codex:
                CodexHexShape()
                    .stroke(Color(nsColor: CircuitPalette.codex), style: StrokeStyle(lineWidth: 1.8 * size / 20, lineCap: .round, lineJoin: .round))
                    .frame(width: size, height: size)
            case .other:
                AgentIconView(asset: template.iconAsset, fallbackSymbol: template.symbol, size: size)
                    .opacity(0.85)
            }
        }
        .frame(width: 20, height: 16, alignment: .center)
        .opacity(0.95)
        .accessibilityHidden(true)
    }
}

private struct ClaudeStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 20
        let raw: [(CGFloat, CGFloat)] = [
            (10, 1.8), (11.7, 6.0), (15.3, 3.5), (14.0, 7.7), (18.3, 8.1), (14.5, 10.3),
            (17.3, 13.5), (13.0, 12.7), (12.5, 17.0), (10.4, 13.3), (7.0, 15.9), (8.2, 11.7),
            (4.0, 11.0), (7.9, 9.1), (7.5, 4.6), (11.0, 6.4),
        ]
        let angle = 12 * Double.pi / 180
        let c = cos(angle), sn = sin(angle)
        var path = Path()
        for (i, pt) in raw.enumerated() {
            let dx = Double(pt.0 - 10), dy = Double(pt.1 - 10)
            let x = 10 + dx * c - dy * sn
            let y = 10 + dx * sn + dy * c
            let p = CGPoint(x: rect.minX + CGFloat(x) * s, y: rect.minY + CGFloat(y) * s)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
}

private struct DeepSeekMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 20
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(2.4, 10.8))
        path.addCurve(to: p(6.8, 9.1), control1: p(4.2, 11.0), control2: p(5.5, 10.4))
        path.addCurve(to: p(12.9, 6.9), control1: p(8.4, 7.4), control2: p(10.5, 6.5))
        path.addCurve(to: p(16.5, 9.0), control1: p(14.5, 7.1), control2: p(15.7, 7.9))
        path.addCurve(to: p(17.7, 6.4), control1: p(17.1, 8.3), control2: p(17.6, 7.4))
        path.addCurve(to: p(17.8, 10.6), control1: p(18.4, 7.8), control2: p(18.4, 9.3))
        path.addCurve(to: p(14.7, 13.5), control1: p(17.2, 12.0), control2: p(16.1, 13.0))
        path.addCurve(to: p(8.3, 13.0), control1: p(12.6, 14.3), control2: p(10.2, 13.9))
        path.addCurve(to: p(2.4, 13.1), control1: p(6.7, 12.3), control2: p(5.0, 12.4))
        path.addCurve(to: p(1.8, 12.0), control1: p(1.7, 13.3), control2: p(1.3, 12.4))
        path.addCurve(to: p(2.8, 10.8), control1: p(2.2, 11.6), control2: p(2.4, 11.2))
        path.closeSubpath()
        return path
    }
}

private struct CodexHexShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 20
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(10, 2.6))
        path.addLine(to: p(16, 6.1)); path.addLine(to: p(16, 13.9)); path.addLine(to: p(10, 17.4))
        path.addLine(to: p(4, 13.9)); path.addLine(to: p(4, 6.1)); path.closeSubpath()
        path.move(to: p(10, 6.5))
        path.addLine(to: p(13, 8.2)); path.addLine(to: p(13, 11.8)); path.addLine(to: p(10, 13.5))
        path.addLine(to: p(7, 11.8)); path.addLine(to: p(7, 8.2)); path.closeSubpath()
        return path
    }
}

/// Native thinking-level readout: plain mono text next to the model short name (e.g. `high`, `max`).
struct CircuitEffortLabel: View {
    let effort: String?

    var body: some View {
        if let effort, !effort.isEmpty {
            Text(verbatim: effort)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(nsColor: CircuitPalette.muted).opacity(0.78))
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
                .accessibilityLabel(Text(verbatim: effort))
        }
    }
}

/// Row time tail: running duration / waiting duration / finished-ago, refreshed on a low-frequency
/// timeline (30s) instead of a per-second tick so the sidebar stays animation-free.
struct CircuitRowTimeLabel: View {
    let text: String?
    let isRunning: Bool

    private var color: Color {
        if isRunning {
            return Color(nsColor: CircuitPalette.mix(CircuitPalette.cyan, into: CircuitPalette.muted, fraction: 0.62))
        }
        return Color(nsColor: CircuitPalette.muted).opacity(0.85)
    }

    var body: some View {
        if let text, !text.isEmpty {
            Text(verbatim: text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
                .accessibilityLabel(Text(verbatim: text))
        }
    }
}
