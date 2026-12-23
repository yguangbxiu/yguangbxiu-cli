import XCTest
@testable import YgbxKit

@MainActor
final class YgbxSettingsModelTests: XCTestCase {
    func testNativeAppLanguagePreferenceCodec() {
        XCTAssertEqual(YgbxAppLanguage.resolved(nil), .system)
        XCTAssertEqual(YgbxAppLanguage.resolved([]), .system)
        XCTAssertEqual(YgbxAppLanguage.resolved(["en"]), .english)
        XCTAssertEqual(YgbxAppLanguage.resolved(["en_US"]), .english)
        XCTAssertEqual(YgbxAppLanguage.resolved(["zh-Hans"]), .simplifiedChinese)
        XCTAssertEqual(YgbxAppLanguage.resolved(["zh_CN"]), .simplifiedChinese)
        XCTAssertEqual(YgbxAppLanguage.resolved(["zh-Hant"]), .system)
        XCTAssertEqual(YgbxAppLanguage.resolved(["zh_TW"]), .system)
        XCTAssertEqual(YgbxAppLanguage.resolved(["fr"]), .system)
    }

    func testSystemLanguagePreviewUsesFirstSupportedGlobalLanguage() {
        XCTAssertEqual(
            YgbxAppLanguage.systemPreferred(
                from: ["fr-FR", "zh-Hans-CN", "en-US"]
            ),
            .simplifiedChinese
        )
        XCTAssertEqual(
            YgbxAppLanguage.systemPreferred(
                from: ["fr-FR", "en-US", "zh-Hans-CN"]
            ),
            .english
        )
        XCTAssertEqual(
            YgbxAppLanguage.systemPreferred(from: ["zh-Hant", "en-US"]),
            .english
        )
        XCTAssertEqual(
            YgbxAppLanguage.systemPreferred(from: ["zh-TW", "en-US"]),
            .english
        )
        XCTAssertEqual(YgbxAppLanguage.systemPreferred(from: ["fr-FR"]), .english)
    }

    func testNativeAppLanguageWritesAppleLanguagesWithoutYgbxConfig() {
        let suite = "YgbxAppLanguageTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        YgbxAppLanguage.simplifiedChinese.persist(to: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["zh-Hans"])

        YgbxAppLanguage.english.persist(to: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["en"])

        YgbxAppLanguage.system.persist(to: defaults)
        XCTAssertNil(defaults.persistentDomain(forName: suite)?["AppleLanguages"])
    }

    func testAppLanguageOnlyNeedsRestartAfterSelectionChanges() {
        let model = YgbxSettingsModel()
        let launchedLanguage = model.appLanguage
        let changedLanguage = YgbxAppLanguage.allCases.first { $0 != launchedLanguage }!

        XCTAssertFalse(model.appLanguageNeedsRestart)
        model.appLanguage = changedLanguage
        XCTAssertTrue(model.appLanguageNeedsRestart)
        model.appLanguage = launchedLanguage
        XCTAssertFalse(model.appLanguageNeedsRestart)
    }

    func testSelectedLanguagePreviewUsesItsNativeLocalizationBundle() {
        let chineseBundle = YgbxAppLanguage.simplifiedChinese.previewBundle
        XCTAssertEqual(
            String(
                localized: "Changes take effect after restarting YguangbxiuCli.",
                bundle: chineseBundle
            ),
            "更改将在重启 YguangbxiuCli 后生效。"
        )
        XCTAssertEqual(
            String(localized: "Restart YguangbxiuCli", bundle: chineseBundle),
            "重启 YguangbxiuCli"
        )

        let englishBundle = YgbxAppLanguage.english.previewBundle
        XCTAssertEqual(
            String(
                localized: "Changes take effect after restarting YguangbxiuCli.",
                bundle: englishBundle
            ),
            "Changes take effect after restarting YguangbxiuCli."
        )
        XCTAssertEqual(
            String(localized: "Restart YguangbxiuCli", bundle: englishBundle),
            "Restart YguangbxiuCli"
        )
    }

    func testNativeChineseLocalizationLoadsFromResourceBundle() throws {
        let bundle = try languageBundle("zh-Hans")
        XCTAssertEqual(
            String(localized: "General", bundle: bundle),
            "通用"
        )
        XCTAssertEqual(
            String.localizedStringWithFormat(
                String(localized: "Tab %d", bundle: bundle),
                3
            ),
            "标签页 3"
        )
        XCTAssertEqual(
            String(localized: "Untranslated test key", bundle: bundle),
            "Untranslated test key"
        )
    }

    func testNativeEnglishLocalizationKeepsSourceStrings() throws {
        let bundle = try languageBundle("en")
        XCTAssertEqual(
            String(localized: "General", bundle: bundle),
            "General"
        )
    }

    func testYgbxResourceBundleIsProcessCached() throws {
        let first = try XCTUnwrap(ygbxResourceBundle())
        let second = try XCTUnwrap(ygbxResourceBundle())
        XCTAssertTrue(first === second)
        XCTAssertTrue(first === Bundle.ygbxResources)
    }

    private func languageBundle(_ identifier: String) throws -> Bundle {
        let resourceURL = try XCTUnwrap(Bundle.ygbxResources.resourceURL)
        let candidates = [identifier, identifier.lowercased()]
        return try XCTUnwrap(candidates.lazy.compactMap { language in
            Bundle(url: resourceURL.appendingPathComponent(
                "\(language).lproj",
                isDirectory: true
            ))
        }.first)
    }

    // MARK: - Left-sidebar motion styles
    func testSidebarMotionStyleConfigParsing() {
        XCTAssertEqual(YgbxSettingsModel.resolvedParticleStyle(nil), .cursor)
        XCTAssertEqual(YgbxSettingsModel.resolvedParticleStyle(""), .cursor)
        XCTAssertEqual(YgbxSettingsModel.resolvedParticleStyle("  PROMPT "), .prompt)
        for style in CircuitParticleStyle.allCases {
            XCTAssertEqual(YgbxSettingsModel.resolvedParticleStyle(style.rawValue), style)
        }
        XCTAssertEqual(YgbxSettingsModel.resolvedParticleStyle("unknown"), .cursor)

        XCTAssertEqual(YgbxSettingsModel.resolvedScanStyle(nil), .auto)
        XCTAssertEqual(YgbxSettingsModel.resolvedScanStyle(" RIPPLE "), .ripple)
        for style in CircuitScanStyle.allCases {
            XCTAssertEqual(YgbxSettingsModel.resolvedScanStyle(style.rawValue), style)
        }
        XCTAssertEqual(YgbxSettingsModel.resolvedScanStyle("unknown"), .auto)
    }

    func testSidebarMotionDefaultValuesAreOmittedFromConfig() {
        XCTAssertNil(YgbxSettingsModel.storedParticleStyle(.cursor))
        XCTAssertEqual(YgbxSettingsModel.storedParticleStyle(.meteor), "meteor")
        XCTAssertEqual(YgbxSettingsModel.storedParticleStyle(.photon), "photon")
        XCTAssertNil(YgbxSettingsModel.storedScanStyle(.auto))
        XCTAssertEqual(YgbxSettingsModel.storedScanStyle(.ripple), "ripple")
        XCTAssertEqual(YgbxSettingsModel.storedScanStyle(.off), "off")
        XCTAssertTrue(YgbxSettings.defaultTemplate.contains("cursor, prompt, reticle, bars, node, meteor, arc, photon, off"))
        XCTAssertTrue(YgbxSettings.defaultTemplate.contains("auto, prism, edge, veil, grid, base, ripple, off"))
    }

    // MARK: - Left-sidebar font size

    func testSidebarFontSizeCodecClampsAndDefaults() {
        XCTAssertEqual(YgbxSettingsModel.resolvedSidebarFontSize(nil), 16)
        XCTAssertEqual(YgbxSettingsModel.resolvedSidebarFontSize("17"), 16)
        XCTAssertEqual(YgbxSettingsModel.resolvedSidebarFontSize(18), 18)
        XCTAssertEqual(YgbxSettingsModel.resolvedSidebarFontSize(15.8), 15)
        XCTAssertEqual(YgbxSettingsModel.resolvedSidebarFontSize(99), 20)
        XCTAssertEqual(YgbxSettingsModel.resolvedSidebarFontSize(1), 10)
    }

    func testSidebarFontScaleUsesAuthoredBaselineAndShipsAtSixteen() {
        XCTAssertEqual(Theme.sidebarFontScale(for: 13), 1)
        XCTAssertEqual(Theme.sidebarFontScale(for: 16), 16.0 / 13.0, accuracy: 0.0001)
        XCTAssertEqual(Theme.sidebarFontScale(for: 20), 20.0 / 13.0, accuracy: 0.0001)
        XCTAssertEqual(Theme.sidebarFontScale(for: 10), 10.0 / 13.0, accuracy: 0.0001)
    }

    func testShowSearchPillDefaultsToVisible() {
        XCTAssertTrue(
            YgbxSettingsModel.resolvedShowSearchPill(
                appearance: [:],
                legacyGeneral: [:]
            )
        )
    }

    func testShowSearchPillReadsLegacyGeneralKey() {
        XCTAssertFalse(
            YgbxSettingsModel.resolvedShowSearchPill(
                appearance: [:],
                legacyGeneral: ["showSearchPill": false]
            )
        )
    }

    func testShowSearchPillPrefersNewAppearanceKey() {
        XCTAssertTrue(
            YgbxSettingsModel.resolvedShowSearchPill(
                appearance: ["showSearchPill": true],
                legacyGeneral: ["showSearchPill": false]
            )
        )
    }

    func testAgentMenuBarItemDefaultsToVisible() {
        XCTAssertTrue(
            YgbxSettingsModel.resolvedShowInMenuBar(
                general: [:],
                legacyAppearance: [:]
            )
        )
    }

    func testAgentMenuBarItemReadsGeneralSetting() {
        XCTAssertFalse(
            YgbxSettingsModel.resolvedShowInMenuBar(
                general: ["showInMenuBar": false],
                legacyAppearance: [:]
            )
        )
    }

    func testAgentMenuBarItemMigratesAppearanceSetting() {
        XCTAssertFalse(
            YgbxSettingsModel.resolvedShowInMenuBar(
                general: [:],
                legacyAppearance: ["showAgentMenuBarItem": false]
            )
        )
        XCTAssertTrue(
            YgbxSettingsModel.resolvedShowInMenuBar(
                general: ["showInMenuBar": true],
                legacyAppearance: ["showAgentMenuBarItem": false]
            )
        )
    }

    func testAgentMenuBarTextIsCappedAtThirtyCharacters() {
        let exact = String(repeating: "a", count: 30)
        XCTAssertEqual(AgentMenuBarController.shortMenuText(exact), exact)

        let long = String(repeating: "b", count: 40)
        let shortened = AgentMenuBarController.shortMenuText(long)
        XCTAssertEqual(shortened.count, 30)
        XCTAssertTrue(shortened.hasSuffix("…"))
        XCTAssertEqual(AgentMenuBarController.shortMenuText("first\nsecond"), "first second")
    }

    func testAgentMenuBarItemShowsPathOnASecondSecondaryLine() throws {
        let attributed = AgentMenuBarController.menuItemAttributedTitle(
            tabTitle: "Fixing scroll",
            path: "~/Github/ygbxcode"
        )
        XCTAssertEqual(attributed.string, "Fixing scroll\n~/Github/ygbxcode")

        let subtitleStart = attributed.string.distance(
            from: attributed.string.startIndex,
            to: attributed.string.firstIndex(of: "~")!
        )
        XCTAssertEqual(
            attributed.attribute(.foregroundColor, at: subtitleStart, effectiveRange: nil) as? NSColor,
            .secondaryLabelColor
        )

        let longLabel = AgentMenuBarController.menuItemAttributedTitle(
            tabTitle: String(repeating: "title", count: 8),
            path: "/Users/corey/Github/a-very-long-parent-directory/with-another-level/ygbxcode"
        ).string
        let parts = longLabel.components(separatedBy: "\n")
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0].count, 34)
        XCTAssertTrue(parts[0].hasSuffix("…"))
        XCTAssertEqual(parts[1].count, 44)
        XCTAssertTrue(parts[1].hasPrefix("…"))
        XCTAssertTrue(parts[1].hasSuffix("/ygbxcode"))
    }

    func testAgentMenuBarItemOmitsEmptyPathLine() {
        XCTAssertEqual(
            AgentMenuBarController.menuItemAttributedTitle(
                tabTitle: "Fixing scroll",
                path: ""
            ).string,
            "Fixing scroll"
        )
    }

    func testAgentMenuBarCountIsHiddenWhenNoAgentIsRunning() {
        XCTAssertEqual(AgentMenuBarController.countTitle(0), "")
        XCTAssertEqual(AgentMenuBarController.countTitle(1), "1")
        XCTAssertEqual(AgentMenuBarController.countTitle(12), "12")
    }

    func testAgentMenuBarAppActionsAndAwakeModesFollowAgentList() throws {
        let monitor = AgentMonitor()
        let model = YgbxSettingsModel()
        model.awakeMode = .auto
        let controller = AgentMenuBarController(
            monitor: monitor,
            settings: model,
            onOpenYgbx: {},
            onOpenSettings: {}
        )
        let menu = NSMenu()

        controller.menuNeedsUpdate(menu)

        XCTAssertEqual(menu.items.count, 6)
        XCTAssertFalse(menu.items.contains(where: \.isSectionHeader))
        XCTAssertEqual(menu.items[0].title, YgbxTestCopy.localized("No agents running"))
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertEqual(menu.items[2].title, YgbxTestCopy.localized("Open %@", YgbxApp.name))
        XCTAssertEqual(menu.items[3].title, YgbxTestCopy.localized("Settings…"))
        XCTAssertEqual(menu.items[4].title, YgbxTestCopy.localized("Keep Awake"))
        XCTAssertEqual(menu.items[5].title, YgbxTestCopy.localized("Quit %@", YgbxApp.name))
        for item in menu.items where !item.isSeparatorItem {
            XCTAssertNil(item.image, "\(item.title) must remain text-only")
        }

        let awakeItems = try XCTUnwrap(menu.items[4].submenu).items
        XCTAssertEqual(awakeItems.map(\.title), ["Off", "Auto", "Always"].map(YgbxTestCopy.localized))
        XCTAssertEqual(awakeItems.map(\.state), [.off, .on, .off])
        XCTAssertTrue(awakeItems.allSatisfy { $0.image == nil })
    }

    func testYgbxMenuBarIconIsATemplateWithNativeOneXAndTwoXReps() {
        let image = YgbxMenuBarIcon.make()
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
        // Menu-bar extras must be template images: macOS tints them for the
        // bar's appearance, and a baked colour would only work in one theme.
        XCTAssertTrue(image.isTemplate)
        XCTAssertNotNil(image.tiffRepresentation)
        // Both scales ship their own rasterisation; anything else would let
        // the system resample an 18px bitmap up to 36 and grey out the prompt.
        let pixelWidths = Set(image.representations.map(\.pixelsWide))
        XCTAssertEqual(pixelWidths, [18, 36])
    }

    // MARK: - Custom agent persistence

    /// Every field must survive settings.json and come back. Serialise and
    /// parse are written as a pair but live in `save()` / `load()`, so a field
    /// added to one and forgotten in the other would silently reset on the
    /// user's next launch — an imported icon being the case that prompted
    /// this (issue #40).
    ///
    /// The reflection step is what gives the test teeth: every property of
    /// `CustomAgentData` defaults to `""`, so a newly added field would take
    /// its default here, round-trip as `"" == ""`, and pass while being
    /// dropped in production. Enumerating the live property list instead
    /// fails the moment a field exists that this test doesn't populate.
    func testCustomAgentFieldsAreAllRoundTripped() throws {
        let original = CustomAgentData(
            id: "custom-1",
            title: "My Agent",
            command: "aichat --model gpt-4",
            baseAgentId: AgentTemplate.claudeCodeID,
            iconAsset: "custom-1-deadbeef.png",
            symbol: "wand.and.stars",
            tintHex: "FF8800",
            env: "ANTHROPIC_BASE_URL=https://example.test"
        )
        for child in Mirror(reflecting: original).children {
            let name = child.label ?? "(unnamed)"
            let value = try XCTUnwrap(
                child.value as? String,
                "\(name) isn't a String — extend this test to cover its type"
            )
            XCTAssertFalse(
                value.isEmpty,
                "\(name) was added to CustomAgentData but left unset here, so the round trip "
                + "below can't tell whether the codec drops it"
            )
        }
        let dict = YgbxSettingsModel.serializeCustomAgents([original])
        XCTAssertEqual(
            dict.first?.count, Mirror(reflecting: original).children.count,
            "every field must reach settings.json"
        )
        XCTAssertEqual(try XCTUnwrap(YgbxSettingsModel.parseCustomAgents(dict).first), original)
    }

    /// Clearing an icon must drop the key entirely rather than write an empty
    /// string, so settings.json only ever carries what the user actually set.
    func testClearedIconDropsTheKey() {
        let dict = YgbxSettingsModel.serializeCustomAgents([CustomAgentData(id: "custom-1")])
        XCTAssertNil(dict.first?["iconAsset"])
        XCTAssertEqual(dict.first?.count, 1, "only `id` should remain")
    }

    func testParseDropsBuiltinCollisionsAndDuplicates() {
        let parsed = YgbxSettingsModel.parseCustomAgents([
            ["id": AgentTemplate.claudeCodeID, "title": "impostor"],
            ["id": "custom-1", "title": "first"],
            ["id": "custom-1", "title": "second"],
            ["title": "no id at all"],
        ])
        XCTAssertEqual(parsed.map(\.id), ["custom-1"])
        XCTAssertEqual(parsed.first?.title, "first")
    }

    /// Each baseline key is a promised default that must survive the user's
    /// own ghostty config (see `YgbxSettings.baselineConfig`); losing a line
    /// is a user-visible regression, not a cleanup. `copy-on-select = false`
    /// keeps the core from copying raw cell text; select-to-copy is owned by
    /// the app (which writes the sanitized selection) and gated by the user
    /// toggle.
    func testBaselineConfigPinsPromisedDefaults() {
        for line in [
            "copy-on-select = false",
            "cursor-click-to-move = true",
            "macos-option-as-alt = false",
            "confirm-close-surface = false",
            "font-size = 16",
        ] {
            XCTAssertTrue(
                YgbxSettings.baselineConfig.contains(line + "\n"),
                "baseline lost `\(line)`"
            )
        }
    }

    /// Only a spelling ghostty itself accepts as off reads as off. `0` is
    /// invalid to ghostty's enum parser — the emitted line is rejected, the
    /// baseline `true` stays live, so the toggle must report on. An imported
    /// repeated-line array resolves last-write-wins like ghostty does.
    func testResolvedCopyOnSelectReadsEveryHandWrittenForm() {
        XCTAssertTrue(YgbxSettingsModel.resolvedCopyOnSelect(nil))
        XCTAssertTrue(YgbxSettingsModel.resolvedCopyOnSelect(true))
        XCTAssertTrue(YgbxSettingsModel.resolvedCopyOnSelect("true"))
        XCTAssertTrue(YgbxSettingsModel.resolvedCopyOnSelect("clipboard"))
        XCTAssertTrue(YgbxSettingsModel.resolvedCopyOnSelect(0))
        XCTAssertFalse(YgbxSettingsModel.resolvedCopyOnSelect(false))
        XCTAssertFalse(YgbxSettingsModel.resolvedCopyOnSelect("false"))
        XCTAssertFalse(YgbxSettingsModel.resolvedCopyOnSelect(["true", false]))
        XCTAssertTrue(YgbxSettingsModel.resolvedCopyOnSelect([false, "clipboard"]))
    }

    /// Off writes the explicit `false` that overrides ygbx's baseline; on
    /// drops the key. Sole survivor: a user-authored `"clipboard"` (see
    /// `copyOnSelectSavedValue` — the background-blur silent-drop lesson);
    /// redundant spellings of the default are normalized away.
    func testCopyOnSelectSavedValue() {
        XCTAssertEqual(
            YgbxSettingsModel.copyOnSelectSavedValue(existing: nil, enabled: false) as? Bool,
            false
        )
        XCTAssertEqual(
            YgbxSettingsModel.copyOnSelectSavedValue(existing: "clipboard", enabled: false) as? Bool,
            false
        )
        XCTAssertNil(YgbxSettingsModel.copyOnSelectSavedValue(existing: nil, enabled: true))
        XCTAssertNil(YgbxSettingsModel.copyOnSelectSavedValue(existing: false, enabled: true))
        XCTAssertNil(YgbxSettingsModel.copyOnSelectSavedValue(existing: "false", enabled: true))
        XCTAssertNil(YgbxSettingsModel.copyOnSelectSavedValue(existing: "true", enabled: true))
        XCTAssertEqual(
            YgbxSettingsModel.copyOnSelectSavedValue(existing: "clipboard", enabled: true) as? String,
            "clipboard"
        )
        // An imported array collapses to its effective (last) element.
        XCTAssertEqual(
            YgbxSettingsModel.copyOnSelectSavedValue(existing: ["true", "clipboard"], enabled: true) as? String,
            "clipboard"
        )
        XCTAssertNil(YgbxSettingsModel.copyOnSelectSavedValue(existing: [true, false], enabled: true))
    }
}
