import AppKit
import SwiftUI

/// Concrete colour values derived once from an eye-care theme's 16 authored
/// tokens, so the circuit sidebar, Git/Files panels and flow accents all
/// resolve to the same palette instead of their own hardcoded hex tables.
///
/// Only eye-care themes use this snapshot. Ordinary bundled themes keep the
/// exact dynamic appearance colours they had before, with zero behaviour
/// change. Every value is computed once per `Theme.Resolved` cache entry.
@MainActor
struct EyeCarePalette {
    let tokens: EyeCareTokens

    // MARK: Circuit sidebar (NSColor)

    let projBg: NSColor
    let projHead: NSColor
    let elev: NSColor
    let sel: NSColor
    let text: NSColor
    let taskText: NSColor
    let muted: NSColor
    let amber: NSColor
    let violet: NSColor
    let cyan: NSColor
    let red: NSColor
    let mint: NSColor
    let green: NSColor
    let wire: NSColor
    let wireLive: NSColor
    let wt: NSColor
    let onAmber: NSColor
    let projLine: NSColor
    let headLine: NSColor
    let projHl: NSColor
    let groupBg: NSColor
    let groupInsetShadow: NSColor
    let groupLine: NSColor
    let taskBg: NSColor
    let taskSel: NSColor
    let taskLine: NSColor
    let shadowColor: NSColor

    // MARK: Git / Files panels (Color)

    let gitCanvas: Color
    let gitCard: Color
    let gitInset: Color
    let gitTrack: Color
    let gitTrackOn: Color
    let gitInk: Color
    let gitDim: Color
    let gitFaint: Color
    let gitAccent: Color
    let gitAccentStrong: Color
    let gitOnAccent: Color
    let gitAmber: Color
    let gitMint: Color
    let gitRed: Color
    let gitViolet: Color
    let gitLine: Color
    let gitLineSoft: Color
    let gitHover: Color

    // MARK: Flow accents (Color)

    let flowRunning: Color
    let flowApproval: Color
    let flowInput: Color
    let flowUnread: Color
    /// Unread gold, derived from the theme's orange by a small hue rotation
    /// toward yellow. The prototype ships one warm accent, but the sidebar
    /// encodes "blocked on you" (orange) and "finished while away" (gold) as
    /// two distinct signals — they must never collapse to one colour.
    let unreadGold: Color
    let flowFailure: Color
    let flowDone: Color
    let flowQueued: Color
    let flowSparkCore: Color
    let selectedCardFill: Color
    let selectedCardStroke: Color
    let selectionAccent: Color
    let worktreeTint: Color
    let tileInk: Color

    init(tokens: EyeCareTokens) {
        self.tokens = tokens

        func ns(_ hex: String) -> NSColor { NSColor(hex: hex) ?? NSColor.black }
        func rgba(_ value: String) -> NSColor { EyeCarePalette.nsColor(from: value) }
        func col(_ hex: String) -> Color { Color(hex: hex) ?? .clear }
        func mix(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
            let ca = a.usingColorSpace(.sRGB) ?? a
            let cb = b.usingColorSpace(.sRGB) ?? b
            return NSColor(
                srgbRed: ca.redComponent * (1 - t) + cb.redComponent * t,
                green: ca.greenComponent * (1 - t) + cb.greenComponent * t,
                blue: ca.blueComponent * (1 - t) + cb.blueComponent * t,
                alpha: ca.alphaComponent * (1 - t) + cb.alphaComponent * t
            )
        }
        /// Alpha-over blend producing an opaque surface (the CSS `color-mix`
        /// equivalent the circuit palette uses for its row fills).
        func opaqueOver(_ fg: NSColor, _ bg: NSColor) -> NSColor {
            let a = fg.alphaComponent
            let f = fg.usingColorSpace(.sRGB) ?? fg
            let b = bg.usingColorSpace(.sRGB) ?? bg
            return NSColor(
                srgbRed: f.redComponent * a + b.redComponent * (1 - a),
                green: f.greenComponent * a + b.greenComponent * (1 - a),
                blue: f.blueComponent * a + b.blueComponent * (1 - a),
                alpha: 1
            )
        }

        let bg = ns(tokens.bg)
        let panel = ns(tokens.panel)
        let raise = ns(tokens.raise)
        let line = ns(tokens.line)
        let linesoft = ns(tokens.linesoft)
        let ink = ns(tokens.ink)
        let ink2 = ns(tokens.readableInk2)
        let ink3 = ns(tokens.readableInk3)
        let sel = rgba(tokens.sel)
        let shadow = rgba(tokens.shadow)

        self.projBg = panel
        self.projHead = raise
        self.elev = raise
        self.sel = sel
        self.text = ink
        self.taskText = ink
        self.muted = ink2
        self.amber = ns(tokens.readableOrange)
        self.violet = ns(tokens.readableAccent)
        self.cyan = ns(tokens.readableBlue)
        self.red = ns(tokens.readableRed)
        self.mint = ns(tokens.readableGreen)
        self.green = ns(tokens.readableGreen)
        self.wire = line
        self.wireLive = mix(ink3, line, 0.45)
        self.wt = ns(tokens.readableBlue)
        self.onAmber = bg
        self.projLine = line
        self.headLine = line
        self.projHl = sel
        self.groupBg = panel
        self.groupInsetShadow = shadow
        self.groupLine = linesoft
        self.taskBg = raise
        // `sel` is an rgba wash authored over `panel`/`raise`; blend it once
        // into an opaque surface so cards don't get a double-transparent fill.
        self.taskSel = opaqueOver(sel, raise)
        self.taskLine = linesoft
        self.shadowColor = shadow

        self.gitCanvas = col(tokens.bg)
        self.gitCard = col(tokens.raise)
        self.gitInset = col(tokens.panel)
        self.gitTrack = col(tokens.panel)
        self.gitTrackOn = col(tokens.raise)
        self.gitInk = col(tokens.ink)
        self.gitDim = col(tokens.readableInk2)
        self.gitFaint = col(tokens.readableInk3)
        self.gitAccent = col(tokens.readableBlue)
        self.gitAccentStrong = col(tokens.readableAccent)
        self.gitOnAccent = col(tokens.bg)
        self.gitAmber = col(tokens.readableOrange)
        self.gitMint = col(tokens.readableGreen)
        self.gitRed = col(tokens.readableRed)
        self.gitViolet = col(tokens.readableAccent)
        self.gitLine = col(tokens.line)
        self.gitLineSoft = col(tokens.linesoft)
        self.gitHover = tokens.selColor

        self.flowRunning = col(tokens.readableBlue)
        self.flowApproval = col(tokens.readableOrange)
        self.flowInput = col(tokens.readableAccent)
        // Rotating orange toward yellow raises perceptual luminance sharply,
        // so a light-theme gold that matched AA as orange drops to ~3.2:1.
        // Re-calibrate the gold itself, keeping its hue distinct from orange.
        let goldHex = EyeCarePalette.hexString(from: EyeCarePalette.gold(from: tokens.readableOrange))
        self.unreadGold = Color(hex: tokens.readable(goldHex, on: [tokens.bg, tokens.panel])) ?? .clear
        self.flowUnread = self.unreadGold
        self.flowFailure = col(tokens.readableRed)
        self.flowDone = col(tokens.readableGreen)
        self.flowQueued = col(tokens.readableInk3)
        self.flowSparkCore = col(tokens.readableAccent)
        self.selectedCardFill = tokens.selColor
        self.selectedCardStroke = col(tokens.readableAccent).opacity(0.45)
        self.selectionAccent = col(tokens.readableAccent)
        self.worktreeTint = col(tokens.readableBlue)
        self.tileInk = col(tokens.readableInk2)
    }

    /// Rotates the theme's orange ~20° toward gold while keeping saturation
    /// and brightness intact. Hue separation is what distinguishes "finished
    /// while away" from "blocked on you"; contrast is restored separately.
    static func gold(from hex: String) -> NSColor {
        guard let c = NSColor(hex: hex)?.usingColorSpace(.sRGB) else { return .clear }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        h = (h + 0.055).truncatingRemainder(dividingBy: 1)
        return NSColor(hue: h, saturation: min(1, s * 1.04), brightness: b, alpha: a)
    }

    static func hexString(from color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        return String(
            format: "#%02x%02x%02x",
            Int(round(c.redComponent * 255)),
            Int(round(c.greenComponent * 255)),
            Int(round(c.blueComponent * 255))
        )
    }

    /// Parses `#RRGGBB` or `rgba(r,g,b,a)` into an sRGB NSColor, falling back
    /// to clear on malformed input so a hand-edited theme never crashes.
    static func nsColor(from value: String) -> NSColor {
        if let ns = NSColor(hex: value) { return ns }
        let parts = value
            .replacingOccurrences(of: "rgba(", with: "")
            .replacingOccurrences(of: "rgb(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 3,
              let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]) else {
            return .clear
        }
        let a = parts.count >= 4 ? (Double(parts[3]) ?? 1) : 1
        return NSColor(
            srgbRed: CGFloat(min(1, max(0, r / 255))),
            green: CGFloat(min(1, max(0, g / 255))),
            blue: CGFloat(min(1, max(0, b / 255))),
            alpha: CGFloat(min(1, max(0, a)))
        )
    }
}
