import AppKit
import SwiftUI

/// Theme-aware selection cues for sidebar task rows.
///
/// The legacy circuit palette's `taskSel` differs from `taskBg` by only
/// 1.15–1.38:1 (1–3% luminance on dark themes), and the old 28%-ink stroke
/// vanished on most palettes. Status-tinted rows also overwrote the selection
/// surface entirely. This snapshot derives a fill, border and leading bar from
/// the *current* task surface and selection accent with contrast floors, so
/// "which task is selected" is unmistakable on all 52 bundled themes.
struct TaskSelectionStyle: Equatable, Sendable {
    let fillHex: String
    let strokeHex: String
    let barHex: String
    let locateHighlightHex: String
    let locateFillHex: String
    let fillContrast: Double
    let strokeContrast: Double

    var fillNS: NSColor { NSColor(hex: fillHex) ?? .clear }
    var fill: Color { Color(hex: fillHex) ?? .clear }
    var stroke: Color { Color(hex: strokeHex) ?? .clear }
    var bar: Color { Color(hex: barHex) ?? .clear }
    var locateHighlight: Color { Color(hex: locateHighlightHex) ?? .clear }
    var locateFill: Color { Color(hex: locateFillHex) ?? .clear }

    /// Minimum separation between the selected card and its unselected sibling.
    /// The legacy `taskSel` only reached 1.15–1.38:1, which is why the selected
    /// task was hard to spot on many palettes.
    static let minimumFillContrast = 1.50
    /// Minimum separation for the selection ring and leading bar against the card.
    static let minimumStrokeContrast = 3.0

    static func resolve(surfaceHex: String, accentHex: String) -> TaskSelectionStyle {
        let surface = normalized(surfaceHex)
        let accent = normalized(accentHex)

        let stroke = readable(accent, on: surface, minimumRatio: minimumStrokeContrast)
        let locate = readable(accent, on: surface, minimumRatio: 3.4)
        let selectedFill = fill(from: surface, toward: accent, minimumRatio: minimumFillContrast, maxMix: 0.55)
        let locateFill = fill(from: surface, toward: accent, minimumRatio: 1.70, maxMix: 0.70)

        return TaskSelectionStyle(
            fillHex: selectedFill,
            strokeHex: stroke,
            barHex: stroke,
            locateHighlightHex: locate,
            locateFillHex: locateFill,
            fillContrast: contrast(selectedFill, surface),
            strokeContrast: contrast(stroke, surface)
        )
    }

    /// WCAG 2.1 relative luminance of `#RRGGBB`.
    static func luminance(_ hex: String) -> Double {
        let value = normalized(hex).dropFirst()
        guard value.count == 6 else { return 0 }
        let components = stride(from: 0, to: 6, by: 2).compactMap { index -> Double? in
            guard let byte = Int(String(value.dropFirst(index).prefix(2)), radix: 16) else { return nil }
            let channel = Double(byte) / 255
            return channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        guard components.count == 3 else { return 0 }
        return 0.2126 * components[0] + 0.7152 * components[1] + 0.0722 * components[2]
    }

    static func contrast(_ lhs: String, _ rhs: String) -> Double {
        let a = luminance(lhs), b = luminance(rhs)
        let hi = max(a, b), lo = min(a, b)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// Smallest blend of `accent` into `surface` that clears `minimumRatio`.
    /// If the accent's hue sits too close in luminance to the surface, fall
    /// back to shifting the surface's brightness along the same hue direction
    /// so the selected card still reads at a glance.
    private static func fill(
        from surface: String,
        toward accent: String,
        minimumRatio: Double,
        maxMix: Double
    ) -> String {
        var low: Double = 0, high: Double = maxMix
        for _ in 0..<20 {
            let mid = (low + high) / 2
            if contrast(mix(surface, accent, mid), surface) >= minimumRatio {
                high = mid
            } else {
                low = mid
            }
        }
        let candidate = mix(surface, accent, high)
        if contrast(candidate, surface) >= minimumRatio { return candidate }
        return shiftBrightness(surface, minimumRatio: minimumRatio)
    }

    /// Keeps hue and saturation, adjusting only brightness until the colour
    /// clears `minimumRatio` against `surface`.
    private static func readable(_ color: String, on surface: String, minimumRatio: Double) -> String {
        if contrast(color, surface) >= minimumRatio { return color }
        let surfaceL = luminance(surface)
        let lighten = surfaceL < 0.25
        var low: Double = 0, high: Double = 1
        for _ in 0..<24 {
            let mid = (low + high) / 2
            let candidate = lighten ? brighten(color, mid) : darken(color, mid)
            if contrast(candidate, surface) >= minimumRatio {
                high = mid
            } else {
                low = mid
            }
        }
        let candidate = lighten ? brighten(color, high) : darken(color, high)
        return contrast(candidate, surface) >= minimumRatio
            ? candidate
            : (lighten ? "#ffffff" : "#000000")
    }

    private static func shiftBrightness(_ surface: String, minimumRatio: Double) -> String {
        let darkenSurface = luminance(surface) > 0.4
        var low: Double = 0, high: Double = 1
        for _ in 0..<24 {
            let mid = (low + high) / 2
            let candidate = darkenSurface ? darken(surface, mid) : brighten(surface, mid)
            if contrast(candidate, surface) >= minimumRatio {
                high = mid
            } else {
                low = mid
            }
        }
        let candidate = darkenSurface ? darken(surface, high) : brighten(surface, high)
        return contrast(candidate, surface) >= minimumRatio
            ? candidate
            : (darkenSurface ? "#000000" : "#ffffff")
    }

    private static func mix(_ a: String, _ b: String, _ t: Double) -> String {
        let ca = rgb(a), cb = rgb(b)
        return hex(
            ca.0 * (1 - t) + cb.0 * t,
            ca.1 * (1 - t) + cb.1 * t,
            ca.2 * (1 - t) + cb.2 * t
        )
    }

    private static func brighten(_ color: String, _ t: Double) -> String {
        let c = rgb(color)
        return hex(c.0 + (1 - c.0) * t, c.1 + (1 - c.1) * t, c.2 + (1 - c.2) * t)
    }

    private static func darken(_ color: String, _ t: Double) -> String {
        let c = rgb(color)
        return hex(c.0 * (1 - t), c.1 * (1 - t), c.2 * (1 - t))
    }

    private static func rgb(_ hex: String) -> (Double, Double, Double) {
        let value = normalized(hex).dropFirst()
        let parts = stride(from: 0, to: 6, by: 2).map { index -> Double in
            guard let byte = Int(String(value.dropFirst(index).prefix(2)), radix: 16) else { return 0 }
            return Double(byte) / 255
        }
        return (parts[0], parts[1], parts[2])
    }

    private static func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
        func byte(_ v: Double) -> Int { Int(round(min(1, max(0, v)) * 255)) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }

    private static func normalized(_ hex: String) -> String {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !value.hasPrefix("#") { value = "#" + value }
        if value.count == 4 {
            value = "#" + value.dropFirst().map { String(repeating: $0, count: 2) }.joined()
        }
        return value.count == 7 ? value : "#808080"
    }
}
