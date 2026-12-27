import XCTest
@testable import YgbxKit

@MainActor
final class TaskSelectionStyleTests: XCTestCase {
    private static let allIDs = [
        "eye-care-paper-moon", "eye-care-morning-mist", "eye-care-celadon",
        "eye-care-solarized-dawn", "eye-care-rose-dawn",
        "eye-care-ember", "eye-care-nord", "eye-care-rose-pine",
        "eye-care-everforest", "eye-care-kanagawa",
    ]

    private func tokens(for id: String) throws -> EyeCareTokens {
        let theme = try XCTUnwrap(YgbxTerminalTheme.preset(for: id))
        return try XCTUnwrap(theme.eyeCareTokens)
    }
    /// Selection must clear its contrast floors on every surface family:
    /// deep charcoal, near-white, mid-gray and tinted dark/light cards.
    func testContrastFloorsHoldAcrossSurfacesAndAccents() {
        let surfaces = ["#0d1118", "#1f2634", "#353c4a", "#7a7a7a", "#e9effb", "#faf6ec", "#ffffff"]
        let accents = ["#a68cfa", "#8b7ce0", "#5b9bd5", "#c98b2e", "#f0e8e9", "#808080"]
        for surface in surfaces {
            for accent in accents {
                let style = TaskSelectionStyle.resolve(surfaceHex: surface, accentHex: accent)
                XCTAssertGreaterThanOrEqual(
                    style.fillContrast, TaskSelectionStyle.minimumFillContrast,
                    "fill \(style.fillHex) on \(surface) with accent \(accent)"
                )
                XCTAssertGreaterThanOrEqual(
                    style.strokeContrast, TaskSelectionStyle.minimumStrokeContrast,
                    "stroke \(style.strokeHex) on \(surface) with accent \(accent)"
                )
                XCTAssertGreaterThanOrEqual(
                    TaskSelectionStyle.contrast(style.locateHighlightHex, surface), 3.4,
                    "locate highlight \(style.locateHighlightHex) on \(surface)"
                )
                XCTAssertGreaterThanOrEqual(
                    TaskSelectionStyle.contrast(style.locateFillHex, surface), 1.70,
                    "locate fill \(style.locateFillHex) on \(surface)"
                )
            }
        }
    }

    /// The legacy circuit palette's taskSel differed from taskBg by only
    /// 1.15–1.38:1; the new selection fill must be a clear step above that.
    func testLegacyTaskSelectionIsSubstantiallyStrengthened() {
        let dark = TaskSelectionStyle.resolve(surfaceHex: "#1f2634", accentHex: "#a68cfa")
        let light = TaskSelectionStyle.resolve(surfaceHex: "#ffffff", accentHex: "#a68cfa")
        XCTAssertGreaterThan(dark.fillContrast, 1.45)
        XCTAssertGreaterThan(light.fillContrast, 1.45)
        XCTAssertGreaterThanOrEqual(dark.strokeContrast, 3.0)
        XCTAssertNotEqual(light.fillHex, "#e9effb")
    }

    /// Every shipped eye-care theme carries its own surface and readable
    /// accent; the derived selection must be legible on all ten.
    func testAllEyeCareThemesHaveLegibleSelection() throws {
        for id in Self.allIDs {
            let tokens = try tokens(for: id)
            let style = TaskSelectionStyle.resolve(
                surfaceHex: tokens.raise,
                accentHex: tokens.readableAccent
            )
            XCTAssertGreaterThanOrEqual(style.fillContrast, TaskSelectionStyle.minimumFillContrast, "\(id) fill")
            XCTAssertGreaterThanOrEqual(style.strokeContrast, 3.0, "\(id) stroke")
            XCTAssertGreaterThanOrEqual(
                TaskSelectionStyle.contrast(style.locateHighlightHex, tokens.raise), 3.4,
                "\(id) locate highlight"
            )
        }
    }

    /// Locate uses the selection accent, not the success green, so a locate
    /// pulse cannot be mistaken for a task finishing successfully.
    func testLocateCueIsDistinctFromSuccessStatus() {
        let style = Theme.taskSelectionStyle
        if let cg = Theme.activitySuccess.cgColor,
           let success = NSColor(cgColor: cg) {
            XCTAssertNotEqual(style.locateHighlightHex, EyeCarePalette.hexString(from: success))
        }
        let surface = Theme.resolved.eyeCare?.raise
            ?? (Theme.resolved.isLight ? "#ffffff" : "#1f2634")
        XCTAssertGreaterThanOrEqual(
            TaskSelectionStyle.contrast(style.locateHighlightHex, surface), 3.4
        )
    }

    func testNormalizedHexHandlesShortAndBareForms() {
        XCTAssertEqual(TaskSelectionStyle.luminance("#fff"), 1, accuracy: 0.001)
        XCTAssertEqual(TaskSelectionStyle.luminance("000000"), 0, accuracy: 0.001)
        XCTAssertEqual(TaskSelectionStyle.contrast("#ffffff", "#000000"), 21, accuracy: 0.01)
    }
}
