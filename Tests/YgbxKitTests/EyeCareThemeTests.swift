import SwiftUI
import XCTest
@testable import YgbxKit

/// Contract for the ten bundled eye-care themes authored in
/// `docs/prototypes/eye-care-themes-prototype.html`. Their palette travels as
/// an annotation comment in the Ghostty theme file so both the terminal and
/// SwiftUI chrome render the exact colors from the prototype.
@MainActor
final class EyeCareThemeTests: XCTestCase {
    private static let dayIDs = [
        "eye-care-paper-moon", "eye-care-morning-mist", "eye-care-celadon",
        "eye-care-solarized-dawn", "eye-care-rose-dawn",
    ]
    private static let nightIDs = [
        "eye-care-ember", "eye-care-nord", "eye-care-rose-pine",
        "eye-care-everforest", "eye-care-kanagawa",
    ]
    private static let allIDs = dayIDs + nightIDs

    func testTenEyeCareThemesLoadAlongsideExistingPresets() throws {
        let presets = YgbxTerminalTheme.presets
        XCTAssertEqual(Set(presets.map(\.id)).count, presets.count)
        for id in Self.allIDs {
            let theme = try XCTUnwrap(YgbxTerminalTheme.preset(for: id), "missing eye-care theme \(id)")
            XCTAssertEqual(theme.storedValue, "ygbx:\(id)")
            XCTAssertTrue(theme.isBundled)
            XCTAssertNotNil(theme.eyeCareTokens, "missing explicit tokens for \(id)")
        }
        // Existing upstream presets stay unmodified and keep derived chrome.
        XCTAssertNil(YgbxTerminalTheme.preset(for: "one-dark")?.eyeCareTokens)
        XCTAssertNil(YgbxTerminalTheme.preset(for: "nord")?.eyeCareTokens)
        XCTAssertNil(YgbxTerminalTheme.preset(for: "rose-pine")?.eyeCareTokens)
    }

    func testExplicitTokensMatchGhosttySurfaceAndPaletteLines() throws {
        for id in Self.allIDs {
            let theme = try XCTUnwrap(YgbxTerminalTheme.preset(for: id))
            let ec = try XCTUnwrap(theme.eyeCareTokens)
            XCTAssertEqual(theme.backgroundHex, ec.bg, "surface mismatch for \(id)")
            XCTAssertEqual(theme.foregroundHex, ec.ink, "foreground mismatch for \(id)")
            XCTAssertTrue(theme.lines.contains { $0.hasPrefix("cursor-color = ") })
            let palette = theme.lines.filter { $0.hasPrefix("palette = ") }
            XCTAssertEqual(palette.count, 16, "incomplete ANSI palette for \(id)")
            for line in theme.lines {
                let color = try XCTUnwrap(line.split(separator: "=").last)
                    .trimmingCharacters(in: .whitespaces)
                XCTAssertEqual(color.count, 7, "non-RGB color in \(id): \(line)")
                XCTAssertEqual(color.first, "#")
                XCTAssertTrue(color.dropFirst().allSatisfy(\.isHexDigit))
            }
        }
    }

    func testDayAndNightSplitAndEyeCareContrastBounds() throws {
        for id in Self.dayIDs {
            let theme = try XCTUnwrap(YgbxTerminalTheme.preset(for: id))
            let ec = try XCTUnwrap(theme.eyeCareTokens)
            XCTAssertFalse(theme.isDark, "\(id) should be grouped as light")
            XCTAssertTrue((0.80...0.89).contains(ec.surfaceLuminance), "day surface luminance for \(id)")
            XCTAssertTrue((6.4...13.4).contains(ec.bodyContrast), "body contrast for \(id)")
            XCTAssertGreaterThanOrEqual(ec.mutedContrast, 4.5, "muted contrast for \(id)")
        }
        for id in Self.nightIDs {
            let theme = try XCTUnwrap(YgbxTerminalTheme.preset(for: id))
            let ec = try XCTUnwrap(theme.eyeCareTokens)
            XCTAssertTrue(theme.isDark, "\(id) should be grouped as dark")
            XCTAssertLessThan(ec.surfaceLuminance, 0.06, "night surface luminance for \(id)")
            XCTAssertTrue((6.4...13.4).contains(ec.bodyContrast), "body contrast for \(id)")
            XCTAssertGreaterThanOrEqual(ec.mutedContrast, 4.5, "muted contrast for \(id)")
        }
    }

    /// Terminal ANSI entries are text (diffs, syntax highlighting, CLI output),
    /// not decorative swatches. The soft prototype tokens would land at 2.4–4.4:1
    /// on light surfaces, so the generated Ghostty palette is brightness-matched
    /// to the terminal background while keeping its hue and the surface colors.
    func testTerminalANSICursorAndSelectionClearTextContrast() throws {
        for id in Self.allIDs {
            let theme = try XCTUnwrap(YgbxTerminalTheme.preset(for: id))
            let bg = theme.backgroundHex
            XCTAssertGreaterThanOrEqual(
                EyeCareTokens.contrast(theme.foregroundHex, bg), 6.4, "\(id) body foreground"
            )
            let cursor = try XCTUnwrap(
                theme.lines.first { $0.hasPrefix("cursor-color = ") }?
                    .split(separator: "=").last
            ).trimmingCharacters(in: .whitespaces)
            let selBG = try XCTUnwrap(
                theme.lines.first { $0.hasPrefix("selection-background = ") }?
                    .split(separator: "=").last
            ).trimmingCharacters(in: .whitespaces)
            let selFG = try XCTUnwrap(
                theme.lines.first { $0.hasPrefix("selection-foreground = ") }?
                    .split(separator: "=").last
            ).trimmingCharacters(in: .whitespaces)
            XCTAssertGreaterThanOrEqual(EyeCareTokens.contrast(cursor, bg), 5.0, "\(id) cursor")
            XCTAssertGreaterThanOrEqual(EyeCareTokens.contrast(selFG, selBG), 7.0, "\(id) selection text")
            let palette = try theme.lines
                .filter { $0.hasPrefix("palette = ") }
                .map { line in
                    String(try XCTUnwrap(line.split(separator: "=").last)
                        .trimmingCharacters(in: .whitespaces))
                }
            XCTAssertEqual(palette.count, 16)
            for (index, color) in palette.enumerated() {
                XCTAssertGreaterThanOrEqual(
                    EyeCareTokens.contrast(color, bg), 4.5, "\(id) ANSI \(index)"
                )
            }
        }
    }

    func testTokenAnnotationParsesRGBASelectionAndRejectsOrdinaryThemes() throws {
        let text = try String(
            contentsOf: XCTUnwrap(Bundle.module.url(forResource: "eye-care-paper-moon", withExtension: nil)),
            encoding: .utf8
        )
        let ec = try XCTUnwrap(EyeCareTokens.parse(from: text))
        XCTAssertEqual(ec.bg, "#f4efe4")
        XCTAssertEqual(ec.panel, "#efe9dc")
        XCTAssertEqual(ec.ink, "#3d372e")
        XCTAssertEqual(ec.accent, "#b0603c")
        XCTAssertEqual(ec.sel, "rgba(176,96,60,.12)")
        XCTAssertEqual(try XCTUnwrap(ec.selColor.cgColor).alpha, 0.12, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ec.accentColor.cgColor).alpha, 1, accuracy: 0.001)

        let ordinary = try String(
            contentsOf: XCTUnwrap(Bundle.module.url(forResource: "one-dark", withExtension: nil)),
            encoding: .utf8
        )
        XCTAssertNil(EyeCareTokens.parse(from: ordinary))
        XCTAssertNil(EyeCareTokens.parse(from: "background = #101010\n"))
    }
}
