import AppKit
import Foundation
import SwiftUI

/// Explicit chrome and semantic palette carried by a bundled eye-care theme.
///
/// Ordinary bundled themes only ship Ghostty's `background` / `foreground` /
/// `palette` lines, from which `Theme.Resolved` derives chrome colors by
/// mixing. Eye-care themes additionally carry one `# Ygbx eye-care tokens:`
/// comment line with the exact palette authored in
/// `docs/prototypes/eye-care-themes-prototype.html`, so the sidebar, muted
/// tiers, selection and status colors match the prototype instead of an
/// approximation. The annotation is a comment: libghostty never sees it.
struct EyeCareTokens: Equatable, Hashable, Sendable {
    let bg: String
    let panel: String
    let raise: String
    let line: String
    let linesoft: String
    let ink: String
    let ink2: String
    let ink3: String
    let accent: String
    let blue: String
    let green: String
    let orange: String
    let red: String
    let code: String
    let sel: String
    let shadow: String

    static let annotationPrefix = "# Ygbx eye-care tokens: "

    /// Parses the annotation line from a bundled theme file. Returns nil when
    /// absent or malformed, so ordinary themes keep the derived chrome path.
    static func parse(from text: String) -> Self? {
        guard let line = text.split(whereSeparator: \.isNewline)
            .first(where: { $0.hasPrefix(annotationPrefix) }),
              let data = String(line.dropFirst(annotationPrefix.count))
                .data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bg = raw["bg"] as? String,
              let panel = raw["panel"] as? String,
              let raise = raw["raise"] as? String,
              let line = raw["line"] as? String,
              let linesoft = raw["linesoft"] as? String,
              let ink = raw["ink"] as? String,
              let ink2 = raw["ink2"] as? String,
              let ink3 = raw["ink3"] as? String,
              let accent = raw["accent"] as? String,
              let blue = raw["blue"] as? String,
              let green = raw["green"] as? String,
              let orange = raw["orange"] as? String,
              let red = raw["red"] as? String,
              let code = raw["code"] as? String,
              let sel = raw["sel"] as? String,
              let shadow = raw["shadow"] as? String else { return nil }
        return Self(
            bg: bg, panel: panel, raise: raise, line: line, linesoft: linesoft,
            ink: ink, ink2: ink2, ink3: ink3, accent: accent, blue: blue,
            green: green, orange: orange, red: red, code: code,
            sel: sel, shadow: shadow
        )
    }

    /// WCAG contrast ratio between the theme's body ink and surface.
    var bodyContrast: Double {
        Self.contrast(ink, bg)
    }

    /// WCAG contrast ratio for the secondary text tier.
    var mutedContrast: Double {
        Self.contrast(ink2, bg)
    }

    /// Relative luminance of the surface as a percentage (0...1 scale).
    var surfaceLuminance: Double {
        Double(NSColor(hex: bg)?.relativeLuminance ?? 0)
    }

    static func contrast(_ lhs: String, _ rhs: String) -> Double {
        guard let a = NSColor(hex: lhs)?.relativeLuminance,
              let b = NSColor(hex: rhs)?.relativeLuminance else { return 0 }
        let hi = Double(max(a, b)), lo = Double(min(a, b))
        return (hi + 0.05) / (lo + 0.05)
    }

    /// The prototype's soft hues are authored for large surfaces, where low
    /// contrast is the point. Reused as 9–11pt text, terminal ANSI colours or
    /// 1.4pt status rings they fall below WCAG AA. This keeps hue and
    /// saturation intact and darkens/brightens brightness just enough to clear
    /// `minimumRatio` on every surface the token can appear on — the same
    /// calibration applied to the Ghostty `palette` lines at generation time.
    func readable(_ hex: String, on surfaces: [String], minimumRatio: Double = 4.6) -> String {
        guard !surfaces.isEmpty, let color = NSColor(hex: hex)?.usingColorSpace(.sRGB) else {
            return hex
        }
        if surfaces.allSatisfy({ Self.contrast(hex, $0) >= minimumRatio }) { return hex }
        let (h, s, originalV) = Self.rgbToHSV(color.redComponent, color.greenComponent, color.blueComponent)
        let averageLuminance = surfaces.reduce(0) { $0 + (NSColor(hex: $1)?.relativeLuminance ?? 0) } / Double(surfaces.count)
        let darken = averageLuminance > 0.4
        // Contrast is monotonic as t moves brightness away from the surfaces,
        // so bisection finds the minimal adjustment in ~24 steps.
        func candidate(at t: Double) -> String {
            let v = darken ? originalV * (1 - t) : originalV + (1 - originalV) * t
            return Self.hsvToHex(h, s, max(0, min(1, v)))
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if surfaces.allSatisfy({ Self.contrast(candidate(at: mid), $0) >= minimumRatio }) {
                high = mid
            } else {
                low = mid
            }
        }
        let result = candidate(at: high)
        return surfaces.allSatisfy { Self.contrast(result, $0) >= minimumRatio }
            ? result
            : (darken ? "#000000" : "#ffffff")
    }

    private static func rgbToHSV(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        let v = mx
        let s = mx == 0 ? 0 : d / mx
        var h: CGFloat = 0
        if d != 0 {
            switch mx {
            case r: h = ((g - b) / d).truncatingRemainder(dividingBy: 6)
            case g: h = (b - r) / d + 2
            default: h = (r - g) / d + 4
            }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, s, v)
    }

    private static func hsvToHex(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> String {
        let i = floor(h * 6)
        let f = h * 6 - i
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        let r: CGFloat, g: CGFloat, b: CGFloat
        switch Int(i) % 6 {
        case 0: (r, g, b) = (v, t, p)
        case 1: (r, g, b) = (q, v, p)
        case 2: (r, g, b) = (p, v, t)
        case 3: (r, g, b) = (p, q, v)
        case 4: (r, g, b) = (t, p, v)
        default: (r, g, b) = (v, p, q)
        }
        return String(
            format: "#%02x%02x%02x",
            Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255))
        )
    }
}

extension EyeCareTokens {
    var bgColor: Color { Color(hex: bg) ?? .clear }
    var panelColor: Color { Color(hex: panel) ?? .clear }
    var ink2Color: Color { Color(hex: ink2) ?? .clear }
    var ink3Color: Color { Color(hex: ink3) ?? .clear }
    var accentColor: Color { Color(hex: accent) ?? .clear }
    var blueColor: Color { Color(hex: blue) ?? .clear }
    var greenColor: Color { Color(hex: green) ?? .clear }
    var orangeColor: Color { Color(hex: orange) ?? .clear }
    var redColor: Color { Color(hex: red) ?? .clear }
    var lineColor: Color { Color(hex: line) ?? .clear }
    var linesoftColor: Color { Color(hex: linesoft) ?? .clear }
    var selColor: Color { Self.color(from: sel) }

    // MARK: Readable foreground tiers
    //
    // Backgrounds, hairlines and selection washes keep the prototype's exact
    // values. Only colours that render 9–11pt text, 1.4pt status rings or ANSI
    // terminal glyphs are brightness-calibrated against the surfaces they sit
    // on, so the eye-care palette stays soft without becoming illegible.

    /// Secondary text and faint 9pt labels can land on any of the three
    /// surfaces, so all three are held to AA text contrast.
    var readableInk2: String { readable(ink2, on: [bg, panel, raise]) }
    var readableInk3: String { readable(ink3, on: [bg, panel, raise]) }
    /// Semantic accents live on the main canvas and sidebar panel; on raised
    /// cards they mostly appear as dots / rings (3:1 graphical contrast).
    var readableAccent: String { readable(accent, on: [bg, panel]) }
    var readableBlue: String { readable(blue, on: [bg, panel]) }
    var readableGreen: String { readable(green, on: [bg, panel]) }
    var readableOrange: String { readable(orange, on: [bg, panel]) }
    var readableRed: String { readable(red, on: [bg, panel]) }

    var readableInk2Color: Color { Color(hex: readableInk2) ?? .clear }
    var readableInk3Color: Color { Color(hex: readableInk3) ?? .clear }
    var readableAccentColor: Color { Color(hex: readableAccent) ?? .clear }
    var readableBlueColor: Color { Color(hex: readableBlue) ?? .clear }
    var readableGreenColor: Color { Color(hex: readableGreen) ?? .clear }
    var readableOrangeColor: Color { Color(hex: readableOrange) ?? .clear }
    var readableRedColor: Color { Color(hex: readableRed) ?? .clear }

    /// Parses either `#RRGGBB` or `rgba(r,g,b,a)` — `sel` and `shadow` are
    /// authored as translucent rgba in the prototype.
    static func color(from value: String) -> Color {
        if let hex = Color(hex: value) { return hex }
        let parts = value
            .replacingOccurrences(of: "rgba(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 4,
              let r = Double(parts[0]), let g = Double(parts[1]),
              let b = Double(parts[2]), let a = Double(parts[3]) else { return .clear }
        return Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: a)
    }
}
