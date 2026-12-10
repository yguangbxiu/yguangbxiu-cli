import XCTest
@testable import YgbxKit
import YgbxHookKit

@MainActor
final class LegacyMigrationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var support: URL { root.appendingPathComponent("Application Support", isDirectory: true) }
    private var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    private var newSupport: URL { support.appendingPathComponent(YgbxHookKit.supportDirectoryName, isDirectory: true) }
    private var legacySupport: URL { support.appendingPathComponent("kooky", isDirectory: true) }

    private func write(_ string: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try string.write(to: url, atomically: true, encoding: .utf8)
    }

    private func migrate() -> [String] {
        YgbxLegacyMigration.migrate(
            supportDirectory: support, home: home, fileManager: .default
        )
    }

    // MARK: - Support directory

    func testCarriesStateAndRecentFoldersIntoTheRenamedSupportDirectory() throws {
        let state = #"{"windows":[]}"#
        try write(state, to: legacySupport.appendingPathComponent("state.json"))
        try write(#"["/tmp/a"]"#, to: legacySupport.appendingPathComponent("recent-folders.json"))
        // Rebuilt-every-launch entries must NOT be carried: a stale binary or
        // socket from the previous name would be worse than nothing.
        try write("#!/bin/sh\n", to: legacySupport.appendingPathComponent("bin/claude"))
        try write("{}", to: legacySupport.appendingPathComponent("hooks/claude.json"))

        let carried = migrate()

        XCTAssertTrue(carried.contains("state.json"))
        let migrated = try String(
            contentsOf: newSupport.appendingPathComponent("state.json"), encoding: .utf8
        )
        XCTAssertEqual(migrated, state, "the file is copied byte for byte")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: newSupport.appendingPathComponent("recent-folders.json").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: newSupport.appendingPathComponent("bin/claude").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: newSupport.appendingPathComponent("hooks/claude.json").path
        ))
    }

    func testThemeFilesMergeWithoutDroppingExistingOnes() throws {
        try write("a", to: legacySupport.appendingPathComponent("themes/old.css"))
        try write("b", to: newSupport.appendingPathComponent("themes/current.css"))

        _ = migrate()

        let themes = try FileManager.default.contentsOfDirectory(
            atPath: newSupport.appendingPathComponent("themes").path
        )
        XCTAssertEqual(Set(themes), ["old.css", "current.css"])
    }

    func testSecondRunIsANoop() throws {
        try write("{}", to: legacySupport.appendingPathComponent("state.json"))
        XCTAssertFalse(migrate().isEmpty)

        try write(#"{"windows":[{"id":"changed"}]}"#, to: legacySupport.appendingPathComponent("state.json"))
        XCTAssertTrue(migrate().isEmpty, "an existing destination is never overwritten")
        XCTAssertEqual(
            try String(contentsOf: newSupport.appendingPathComponent("state.json"), encoding: .utf8),
            "{}"
        )
    }

    func testMissingLegacyDirectoryCarriesNothing() {
        XCTAssertTrue(migrate().isEmpty)
    }

    // MARK: - Settings

    func testMergesLegacySettingsIntoTheNewHome() throws {
        try write(
            #"{"agents":{"hidden":["codex"]},"appearance":{"mode":"dark"}}"#,
            to: home.appendingPathComponent(".kooky/settings.json")
        )
        try write(
            #"{"terminal":{"font-size":13}}"#,
            to: home.appendingPathComponent(".ygbx/settings.json")
        )

        _ = migrate()

        let url = home.appendingPathComponent(".ygbx-cli/settings.json")
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        XCTAssertEqual((object["agents"] as? [String: Any])?["hidden"] as? [String], ["codex"])
        XCTAssertEqual((object["appearance"] as? [String: Any])?["mode"] as? String, "dark")
        XCTAssertEqual((object["terminal"] as? [String: Any])?["font-size"] as? Int, 13)
    }

    /// The case that cost real settings: the newer `~/.ygbx` file is a 25-byte
    /// stub, the older `~/.kooky` one holds every user choice. Picking "the
    /// newest file" would migrate the stub and lose the rest.
    func testEmptyNewerStubDoesNotWinOverTheRichOlderFile() throws {
        try write(
            #"{"agents":{"hidden":["codex","amp"]},"openin":{"webLinks":"chrome"}}"#,
            to: home.appendingPathComponent(".kooky/settings.json")
        )
        try write(#"{"terminal":{}}"#, to: home.appendingPathComponent(".ygbx/settings.json"))

        _ = migrate()

        let url = home.appendingPathComponent(".ygbx-cli/settings.json")
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        XCTAssertEqual((object["agents"] as? [String: Any])?["hidden"] as? [String], ["codex", "amp"])
        XCTAssertEqual((object["openin"] as? [String: Any])?["webLinks"] as? String, "chrome")
    }

    func testNewerSettingsFileOverridesPerKey() throws {
        try write(
            #"{"appearance":{"mode":"dark","lightTheme":"a"},"inbox":{"badge":true}}"#,
            to: home.appendingPathComponent(".kooky/settings.json")
        )
        try write(
            #"{"appearance":{"mode":"light"}}"#,
            to: home.appendingPathComponent(".ygbx/settings.json")
        )

        _ = migrate()

        let url = home.appendingPathComponent(".ygbx-cli/settings.json")
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let appearance = try XCTUnwrap(object["appearance"] as? [String: Any])
        XCTAssertEqual(appearance["mode"] as? String, "light", "newer wins")
        XCTAssertEqual(appearance["lightTheme"] as? String, "a", "sibling keys survive")
        XCTAssertEqual((object["inbox"] as? [String: Any])?["badge"] as? Bool, true)
    }

    func testExistingSettingsFileIsLeftAlone() throws {
        try write(#"{"terminal":{}}"#, to: home.appendingPathComponent(".kooky/settings.json"))
        try write(#"{"agents":{"hidden":[]}}"#, to: home.appendingPathComponent(".ygbx-cli/settings.json"))

        _ = migrate()

        XCTAssertEqual(
            try String(
                contentsOf: home.appendingPathComponent(".ygbx-cli/settings.json"), encoding: .utf8
            ),
            #"{"agents":{"hidden":[]}}"#
        )
    }

    func testUnparseableLegacySettingsIsSkippedNotFatal() throws {
        try write("{ not json", to: home.appendingPathComponent(".kooky/settings.json"))
        try write(
            #"{"terminal":{"font-size":15}}"#,
            to: home.appendingPathComponent(".ygbx/settings.json")
        )

        _ = migrate()

        let url = home.appendingPathComponent(".ygbx-cli/settings.json")
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        XCTAssertEqual((object["terminal"] as? [String: Any])?["font-size"] as? Int, 15)
    }

    // MARK: - deepMerge

    func testDeepMergeReplacesArraysAndScalars() {
        let merged = YgbxLegacyMigration.deepMerge(
            ["a": ["x": 1, "list": [1, 2]], "b": "keep"],
            ["a": ["x": 2, "list": [3]]]
        )
        let a = try? XCTUnwrap(merged["a"] as? [String: Any])
        XCTAssertEqual(a?["x"] as? Int, 2)
        XCTAssertEqual(a?["list"] as? [Int], [3])
        XCTAssertEqual(merged["b"] as? String, "keep")
    }
}
