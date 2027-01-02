import AppKit
import SwiftUI

/// Design tokens for the redesigned File / Git panels
/// (`docs/prototypes/git-files-redesign-prototype.html`). Every colour is
/// appearance-dynamic so the canvas + white-card layout tracks light and dark
/// windows like the rest of the chrome.
@MainActor
enum GitChrome {
    private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }

    private static func dynamic(_ dark: UInt32, _ light: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return hex(isDark ? dark : light, alpha: alpha)
        })
    }

    private static func overlay(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    /// Ordinary themes' hardcoded appearance-dynamic Git/Files palette.
    @MainActor
    private enum Legacy {
        static let canvas = dynamic(0x0D1118, 0xEDF0F5)
        static let card = dynamic(0x151B25, 0xFFFFFF)
        static let inset = dynamic(0x1A212D, 0xF4F6FA)
        static let track = dynamic(0x1E2634, 0xE7EBF2)
        static let trackOn = dynamic(0x2B3648, 0xFFFFFF)
        static let ink = dynamic(0xE9EDF4, 0x121826)
        static let dim = dynamic(0x9AA4B6, 0x5C677B)
        static let faint = dynamic(0x6B768A, 0x8C96A8)
        static let accent = dynamic(0x82AAD2, 0x3F74AB)
        static let accentStrong = dynamic(0x9CC0E4, 0x2F5F94)
        static let onAccent = dynamic(0x0B1220, 0xFFFFFF)
        static let amber = dynamic(0xEAB35C, 0xB36F00)
        static let mint = dynamic(0x4FD1A5, 0x0E8F65)
        static let red = dynamic(0xF07A7A, 0xD13B3B)
        static let violet = dynamic(0xB197FC, 0x6D4BD8)

        static let line = overlay(
            dark: NSColor(white: 1, alpha: 0.075),
            light: NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.08)
        )
        static let lineSoft = overlay(
            dark: NSColor(white: 1, alpha: 0.05),
            light: NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.05)
        )
        static let hover = overlay(
            dark: NSColor(white: 1, alpha: 0.05),
            light: NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.045)
        )
    }

    private static var ec: EyeCarePalette? { Theme.resolved.eyeCarePalette }

    static var canvas: Color { ec?.gitCanvas ?? Legacy.canvas }
    static var card: Color { ec?.gitCard ?? Legacy.card }
    static var inset: Color { ec?.gitInset ?? Legacy.inset }
    static var track: Color { ec?.gitTrack ?? Legacy.track }
    static var trackOn: Color { ec?.gitTrackOn ?? Legacy.trackOn }
    static var ink: Color { ec?.gitInk ?? Legacy.ink }
    static var dim: Color { ec?.gitDim ?? Legacy.dim }
    static var faint: Color { ec?.gitFaint ?? Legacy.faint }
    static var accent: Color { ec?.gitAccent ?? Legacy.accent }
    static var accentStrong: Color { ec?.gitAccentStrong ?? Legacy.accentStrong }
    static var onAccent: Color { ec?.gitOnAccent ?? Legacy.onAccent }
    static var amber: Color { ec?.gitAmber ?? Legacy.amber }
    static var mint: Color { ec?.gitMint ?? Legacy.mint }
    static var red: Color { ec?.gitRed ?? Legacy.red }
    static var violet: Color { ec?.gitViolet ?? Legacy.violet }

    static var line: Color { ec?.gitLine ?? Legacy.line }
    static var lineSoft: Color { ec?.gitLineSoft ?? Legacy.lineSoft }
    static var hover: Color { ec?.gitHover ?? Legacy.hover }

    static var accentSoft: Color { accent.opacity(0.15) }
}

extension View {
    /// Rounded white card on the canvas: clipped content, hairline border and
    /// a light shadow. Shared by every File / Git card so the vocabulary stays
    /// identical across both views.
    func gitCard(cornerRadius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .clipShape(shape)
            .background(
                shape
                    .fill(GitChrome.card)
                    .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
            )
            .overlay(shape.strokeBorder(GitChrome.line, lineWidth: 1))
    }
}

/// 34pt square card button used by the File / Git top bar (refresh, project
/// actions, sidebar toggle).
struct GitCardIconButton: View {
    let systemName: String
    let help: String
    var active: Bool = false
    var spinning: Bool = false
    var isDisabled: Bool = false
    /// Optional keyboard shortcut bound while the button is mounted (`⌘R`
    /// for the top-bar refresh, matching its help text).
    var shortcut: KeyEquivalent? = nil
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        if let shortcut {
            button.keyboardShortcut(shortcut, modifiers: .command)
        } else {
            button
        }
    }

    private var button: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(Theme.fontTitle(.medium))
                .foregroundStyle(active ? GitChrome.accentStrong : GitChrome.dim)
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(
                    spinning
                        ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                        : .default,
                    value: spinning
                )
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                        .fill(active ? GitChrome.accentSoft : GitChrome.card)
                        .shadow(color: Color.black.opacity(hovered ? 0.08 : 0.05), radius: hovered ? 4 : 1.5, x: 0, y: 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                        .strokeBorder(
                            active ? GitChrome.accentStrong.opacity(0.42) : GitChrome.line,
                            lineWidth: 1
                        )
                )
                .opacity(isDisabled ? 0.55 : 1)
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 24×22 quiet icon button for the Files tree header (project actions beside
/// the folder name). GitChrome palette so it tracks the card's appearance
/// with the rest of the panel instead of the terminal-derived Theme chrome.
struct GitInlineIconButton: View {
    let systemName: String
    let help: String
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hovered ? GitChrome.ink : GitChrome.dim)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .fill(hovered ? GitChrome.hover : Color.clear)
                )
                .opacity(isDisabled ? 0.38 : 1)
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovered = isDisabled ? false : $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Compact pill button used by the Git commit bar and the clean-state card.
struct GitActionButton: View {
    enum Style {
        case ghost, primary, accentSoft
    }

    let title: String
    var style: Style = .ghost
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.fontLabel(.semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(background)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.42 : 1)
        .onHover { hovered = $0 }
    }

    private var foreground: Color {
        switch style {
        case .primary: return GitChrome.onAccent
        case .accentSoft: return GitChrome.accentStrong
        case .ghost: return GitChrome.dim
        }
    }

    private var background: Color {
        switch style {
        case .primary: return hovered ? GitChrome.accentStrong.opacity(0.92) : GitChrome.accentStrong
        case .accentSoft: return GitChrome.accentSoft
        case .ghost: return hovered ? GitChrome.hover : Color.clear
        }
    }
}
