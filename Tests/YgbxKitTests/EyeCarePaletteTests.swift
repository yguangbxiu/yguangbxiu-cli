import AppKit
import SwiftUI
import XCTest
@testable import YgbxKit

/// Contract for the eye-care palette snapshot that bridges the 16 authored
/// tokens into the circuit sidebar, Git/Files panels and flow accents.
@MainActor
final class EyeCarePaletteTests: XCTestCase {
    private static let allIDs = [
        "eye-care-paper-moon", "eye-care-morning-mist", "eye-care-celadon",
        "eye-care-solarized-dawn", "eye-care-rose-dawn",
        "eye-care-ember", "eye-care-nord", "eye-care-rose-pine",
        "eye-care-everforest", "eye-care-kanagawa",
    ]

    private func assertNSColor(
        _ actual: NSColor,
        equalsHex hex: String,
        checkAlpha: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let a = actual.usingColorSpace(.sRGB)
        let e = NSColor(hex: hex)?.usingColorSpace(.sRGB)
        XCTAssertNotNil(a, file: file, line: line)
        XCTAssertNotNil(e, file: file, line: line)
        guard let a, let e else { return }
        XCTAssertEqual(a.redComponent, e.redComponent, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(a.greenComponent, e.greenComponent, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(a.blueComponent, e.blueComponent, accuracy: 0.001, file: file, line: line)
        if checkAlpha {
            XCTAssertEqual(a.alphaComponent, e.alphaComponent, accuracy: 0.001, file: file, line: line)
        }
    }

    private func assertColor(
        _ actual: Color,
        equalsHex hex: String,
        checkAlpha: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let cg = actual.cgColor, let ns = NSColor(cgColor: cg) else {
            XCTFail("expected an sRGB-resolvable Color", file: file, line: line)
            return
        }
        assertNSColor(ns, equalsHex: hex, checkAlpha: checkAlpha, file: file, line: line)
    }

    private func tokens(for id: String) throws -> EyeCareTokens {
        let theme = try XCTUnwrap(YgbxTerminalTheme.preset(for: id))
        return try XCTUnwrap(theme.eyeCareTokens)
    }

    func testPaletteMapsCircuitGitAndFlowSurfacesToAuthoredTokens() throws {
        for id in Self.allIDs {
            let ec = try tokens(for: id)
            let p = EyeCarePalette(tokens: ec)
            assertNSColor(p.projBg, equalsHex: ec.panel, file: #filePath, line: #line)
            assertNSColor(p.projHead, equalsHex: ec.raise)
            assertNSColor(p.taskBg, equalsHex: ec.raise)
            assertNSColor(p.groupBg, equalsHex: ec.panel)
            assertNSColor(p.text, equalsHex: ec.ink)
            assertNSColor(p.muted, equalsHex: ec.readableInk2)
            assertNSColor(p.wire, equalsHex: ec.line)
            assertNSColor(p.groupLine, equalsHex: ec.linesoft)
            assertNSColor(p.amber, equalsHex: ec.readableOrange)
            assertNSColor(p.violet, equalsHex: ec.readableAccent)
            assertNSColor(p.cyan, equalsHex: ec.readableBlue)
            assertNSColor(p.mint, equalsHex: ec.readableGreen)
            assertNSColor(p.red, equalsHex: ec.readableRed)
            assertNSColor(p.onAmber, equalsHex: ec.bg)

            assertColor(p.gitCanvas, equalsHex: ec.bg)
            assertColor(p.gitCard, equalsHex: ec.raise)
            assertColor(p.gitInk, equalsHex: ec.ink)
            assertColor(p.gitDim, equalsHex: ec.readableInk2)
            assertColor(p.gitFaint, equalsHex: ec.readableInk3)
            assertColor(p.gitAccent, equalsHex: ec.readableBlue)
            assertColor(p.gitAccentStrong, equalsHex: ec.readableAccent)
            assertColor(p.gitLine, equalsHex: ec.line)
            assertColor(p.gitLineSoft, equalsHex: ec.linesoft)

            assertColor(p.flowRunning, equalsHex: ec.readableBlue)
            assertColor(p.flowApproval, equalsHex: ec.readableOrange)
            XCTAssertNotEqual(p.unreadGold, Color(hex: ec.readableOrange), "\(id) unread gold must differ from attention orange")
            XCTAssertEqual(p.flowUnread, p.unreadGold)
            assertColor(p.flowFailure, equalsHex: ec.readableRed)
            assertColor(p.flowDone, equalsHex: ec.readableGreen)
            assertColor(p.selectionAccent, equalsHex: ec.readableAccent)
            assertColor(p.worktreeTint, equalsHex: ec.readableBlue)
        }
    }

    /// Soft prototype hues stay exact for surfaces, hairlines and selection
    /// washes; only foregrounds that render small text or thin status shapes
    /// are brightness-calibrated to WCAG AA against the surfaces they sit on.
    func testReadableForegroundsClearAAWithoutChangingSurfaces() throws {
        for id in Self.allIDs {
            let ec = try tokens(for: id)
            let p = EyeCarePalette(tokens: ec)
            for foreground in [ec.readableInk2, ec.readableInk3] {
                for surface in [ec.bg, ec.panel, ec.raise] {
                    XCTAssertGreaterThanOrEqual(
                        EyeCareTokens.contrast(foreground, surface), 4.5,
                        "\(id) text \(foreground) on \(surface)"
                    )
                }
            }
            for foreground in [
                ec.readableAccent, ec.readableBlue, ec.readableGreen,
                ec.readableOrange, ec.readableRed,
            ] {
                for surface in [ec.bg, ec.panel] {
                    XCTAssertGreaterThanOrEqual(
                        EyeCareTokens.contrast(foreground, surface), 4.5,
                        "\(id) accent \(foreground) on \(surface)"
                    )
                }
                // Filled badges write `bg` ink on the semantic accent.
                XCTAssertGreaterThanOrEqual(
                    EyeCareTokens.contrast(ec.bg, foreground), 4.5,
                    "\(id) badge ink on \(foreground)"
                )
            }
            let goldHex = EyeCarePalette.hexString(
                from: try XCTUnwrap(NSColor(cgColor: try XCTUnwrap(p.unreadGold.cgColor)))
            )
            for surface in [ec.bg, ec.panel] {
                XCTAssertGreaterThanOrEqual(
                    EyeCareTokens.contrast(goldHex, surface), 4.5,
                    "\(id) unread gold on \(surface)"
                )
            }
            XCTAssertNotEqual(goldHex, ec.readableOrange, "\(id) unread gold must differ from orange")
            assertNSColor(p.projBg, equalsHex: ec.panel)
            assertNSColor(p.taskBg, equalsHex: ec.raise)
            assertColor(p.gitCanvas, equalsHex: ec.bg)
        }
    }

    func testTaskSelectionSurfaceIsOpaqueAndShadowIsAuthored() throws {
        for id in Self.allIDs {
            let ec = try tokens(for: id)
            let p = EyeCarePalette(tokens: ec)
            XCTAssertEqual(p.sel.alphaComponent, try XCTUnwrap(ec.selColor.cgColor).alpha, accuracy: 0.001, "\(id) sel alpha")
            XCTAssertEqual(p.taskSel.alphaComponent, 1, accuracy: 0.001, "\(id) taskSel must be opaque")
            XCTAssertEqual(p.shadowColor.alphaComponent, try XCTUnwrap(EyeCarePalette.nsColor(from: ec.shadow).cgColor).alpha, accuracy: 0.001, "\(id) shadow alpha")
        }
    }

    func testNSColorParserHandlesHexRGBAAndMalformed() {
        assertNSColor(EyeCarePalette.nsColor(from: "#f4efe4"), equalsHex: "#f4efe4")
        let rgba = EyeCarePalette.nsColor(from: "rgba(176,96,60,.12)")
        XCTAssertEqual(rgba.alphaComponent, 0.12, accuracy: 0.001)
        assertNSColor(rgba, equalsHex: "#b0603c", checkAlpha: false)
        XCTAssertEqual(EyeCarePalette.nsColor(from: "not-a-color").cgColor.alpha, 0)
    }

    func testActivePaletteFollowsThemeWithoutChangingOrdinaryThemes() throws {
        if let ec = Theme.resolved.eyeCarePalette {
            assertNSColor(CircuitPalette.projBg, equalsHex: ec.tokens.panel)
            assertNSColor(CircuitPalette.taskBg, equalsHex: ec.tokens.raise)
            assertNSColor(CircuitPalette.muted, equalsHex: ec.tokens.readableInk2)
            assertColor(GitChrome.canvas, equalsHex: ec.tokens.bg)
            assertColor(GitChrome.accentStrong, equalsHex: ec.tokens.readableAccent)
            assertColor(Theme.sidebarFlowRunning, equalsHex: ec.tokens.readableBlue)
            assertColor(Theme.taskUnreadBadgeInk, equalsHex: ec.tokens.bg)
        } else {
            // Ordinary themes keep their original appearance-dynamic palette.
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                assertNSColor(CircuitPalette.projBg, equalsHex: "#1A202C")
                assertColor(GitChrome.canvas, equalsHex: "#0D1118")
            }
            XCTAssertEqual(Theme.sidebarFlowRunning, Color(.sRGB, red: 0.561, green: 0.714, blue: 0.894, opacity: 1))
        }
    }

    /// End-to-end check: picking an eye-care theme in settings makes the
    /// circuit sidebar, Git panels and flow accents resolve to that theme's
    /// tokens, and restoring the previous selection brings back the old
    /// palette. Mutating the in-memory observable model never calls `save()`.
    func testSwitchingToEyeCareThemeRepaintsCircuitAndGitPalettes() throws {
        let model = YgbxSettingsModel.shared
        // Legacy no-theme ("Default") users keep inheriting Ghostty until an
        // Appearance control opts them into the paired schema; this test only
        // applies once the paired schema is active.
        guard model.pairedThemeSchemaEnabled else {
            throw XCTSkip("paired theme schema is not enabled in this environment")
        }
        let savedAppearance = model.appearanceMode
        let savedSystemDark = model.systemAppearanceIsDark
        let savedLight = model.lightTerminalThemeSelection
        let savedDark = model.darkTerminalThemeSelection
        defer {
            model.appearanceMode = savedAppearance
            model.systemAppearanceIsDark = savedSystemDark
            model.lightTerminalThemeSelection = savedLight
            model.darkTerminalThemeSelection = savedDark
            _ = Theme.resolved
        }

        model.appearanceMode = .light
        model.lightTerminalThemeSelection = "ygbx:eye-care-paper-moon"
        let ec = try tokens(for: "eye-care-paper-moon")
        assertNSColor(CircuitPalette.projBg, equalsHex: ec.panel)
        assertNSColor(CircuitPalette.taskBg, equalsHex: ec.raise)
        assertNSColor(CircuitPalette.muted, equalsHex: ec.readableInk2)
        assertColor(GitChrome.canvas, equalsHex: ec.bg)
        assertColor(GitChrome.accentStrong, equalsHex: ec.readableAccent)
        assertColor(Theme.sidebarFlowRunning, equalsHex: ec.readableBlue)
        assertColor(Theme.taskUnreadBadgeInk, equalsHex: ec.bg)
        XCTAssertNotEqual(Theme.activityAttention, Theme.taskUnread)
        XCTAssertNotEqual(Theme.activityAttentionBeam, Theme.taskUnreadBeam)
        XCTAssertEqual(CircuitPalette.taskShadowSel.count, 2)
        XCTAssertEqual(CircuitPalette.taskShadowSel[0].color.cgColor.alpha, 0.7, accuracy: 0.001)

        model.lightTerminalThemeSelection = "ygbx:eye-care-ember"
        let night = try tokens(for: "eye-care-ember")
        assertNSColor(CircuitPalette.projBg, equalsHex: night.panel)
        assertColor(GitChrome.canvas, equalsHex: night.bg)
        assertColor(Theme.sidebarFlowRunning, equalsHex: night.readableBlue)
    }

    func testSpriteCacheKeySeparatesEyeCareThemes() throws {
        let a = try tokens(for: "eye-care-paper-moon")
        let b = try tokens(for: "eye-care-ember")
        let keyA = CircuitSprites.Key(profile: .running, light: true, variant: "halo", palette: a)
        let keyB = CircuitSprites.Key(profile: .running, light: true, variant: "halo", palette: b)
        let keyA2 = CircuitSprites.Key(profile: .running, light: true, variant: "halo", palette: a)
        XCTAssertNotEqual(keyA, keyB)
        XCTAssertEqual(keyA, keyA2)
        XCTAssertNotEqual(
            CircuitSprites.Key(profile: .running, light: true, variant: "halo", palette: nil),
            keyA
        )
    }
}
