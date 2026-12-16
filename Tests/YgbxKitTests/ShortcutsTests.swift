import AppKit
import XCTest
@testable import YgbxKit

final class ShortcutsTests: XCTestCase {
    private func binding(_ key: String, _ modifiers: ShortcutModifiers) -> ShortcutBinding {
        guard let binding = ShortcutBinding(key: key, modifiers: modifiers) else {
            XCTFail("\(key) + \(modifiers.symbols) should be a valid shortcut")
            fatalError()
        }
        return binding
    }

    // MARK: - Binding

    func testBareLetterIsRejected() {
        // A ⌘-less letter would swallow terminal typing; only function keys
        // may stand alone.
        XCTAssertNil(ShortcutBinding(key: "e", modifiers: []))
        XCTAssertNotNil(ShortcutBinding(key: "\u{F700}", modifiers: []))
    }

    func testDisplayUsesAppleSymbolOrder() {
        XCTAssertEqual(binding("e", [.control, .command]).display, "⌃⌘E")
        XCTAssertEqual(binding("p", [.command, .shift]).display, "⇧⌘P")
        XCTAssertEqual(binding("d", [.command, .option, .shift, .control]).display, "⌃⌥⇧⌘D")
    }

    func testParseAcceptsSymbolAndWordForms() {
        XCTAssertEqual(ShortcutBinding.parse("⌃⌘E"), binding("e", [.control, .command]))
        XCTAssertEqual(ShortcutBinding.parse("ctrl+cmd+e"), binding("e", [.control, .command]))
        XCTAssertEqual(ShortcutBinding.parse("Ctrl + Alt + E"), binding("e", [.control, .option]))
        XCTAssertEqual(ShortcutBinding.parse("⌃⌘E")?.stored, "⌃⌘E")
    }

    func testParseRejectsJunk() {
        XCTAssertNil(ShortcutBinding.parse(""))
        XCTAssertNil(ShortcutBinding.parse("⌃⌘"))
        XCTAssertNil(ShortcutBinding.parse("ctrl+command+escape"))
        XCTAssertNil(ShortcutBinding.parse("⌃⌘EЯ"))
    }

    func testDisplayRoundTripsThroughParse() {
        for action in ShortcutAction.allCases {
            let stored = action.defaultBinding.stored
            XCTAssertEqual(
                ShortcutBinding.parse(stored),
                action.defaultBinding,
                "\(action.rawValue) must survive its own stored form"
            )
        }
    }

    func testMenuFlagsMirrorModifiers() {
        let binding = binding("e", [.control, .command])
        XCTAssertEqual(binding.menuKeyEquivalent, "e")
        XCTAssertTrue(binding.eventFlags.contains(.control))
        XCTAssertTrue(binding.eventFlags.contains(.command))
        XCTAssertFalse(binding.eventFlags.contains(.shift))
    }

    // MARK: - Action defaults

    func testProjectFilesShipsWithControlCommandE() {
        XCTAssertEqual(
            ShortcutAction.toggleProjectFiles.defaultBinding,
            binding("e", [.control, .command])
        )
        // …and nothing else claims it.
        let table = ShortcutTable()
        XCTAssertNil(table.conflict(for: binding("e", [.control, .command]), excluding: .toggleProjectFiles))
    }

    func testDefaultsMatchTheKeysTheMenusShippedWith() {
        // Spot-check the rows whose keys predate this table: a drift here
        // would silently reassign a menu command on upgrade.
        XCTAssertEqual(ShortcutAction.toggleSidebar.defaultBinding, binding("s", [.control, .command]))
        XCTAssertEqual(ShortcutAction.locateCurrentTask.defaultBinding, binding("l", [.command]))
        XCTAssertEqual(ShortcutAction.quickOpen.defaultBinding, binding("p", [.command]))
        XCTAssertEqual(ShortcutAction.savedCommands.defaultBinding, binding("p", [.command, .shift]))
        XCTAssertEqual(ShortcutAction.closeWindow.defaultBinding, binding("w", [.command]))
        XCTAssertEqual(ShortcutAction.zoomPane.defaultBinding, binding("e", [.command, .shift]))
    }

    func testEveryDefaultIsDistinct() {
        let displays = ShortcutAction.allCases.map(\.defaultBinding.display)
        XCTAssertEqual(Set(displays).count, displays.count, "shipped defaults must not collide: \(displays)")
    }

    func testCloseWindowKeepsTheOldSettingsIdAndLabel() {
        // ⌘W used to close a tab; the settings.json key must survive the remap
        // so a user who rebound it doesn't silently get the shipped key back.
        XCTAssertEqual(ShortcutAction(rawValue: "closeTab"), .closeWindow)
        XCTAssertEqual(ShortcutAction.closeWindow.titleKey, "Close Window")
        let table = ShortcutTable(stored: ["closeTab": "⌃⌥⌘W"])
        XCTAssertEqual(table.binding(for: .closeWindow), binding("w", [.control, .option, .command]))
        XCTAssertEqual(table.stored, ["closeTab": "⌃⌥⌘W"])
    }

    // MARK: - Table

    func testTableStartsWithShippedKeys() {
        let table = ShortcutTable()
        XCTAssertTrue(table.isEmpty)
        for action in ShortcutAction.allCases {
            XCTAssertEqual(table.binding(for: action), action.defaultBinding)
            XCTAssertFalse(table.isOverridden(action))
        }
    }

    func testOverrideStoresOnlyTheDeviation() {
        var table = ShortcutTable()
        let mine = binding("e", [.control, .option, .command])
        table.set(mine, for: .toggleProjectFiles)
        XCTAssertEqual(table.binding(for: .toggleProjectFiles), mine)
        XCTAssertTrue(table.isOverridden(.toggleProjectFiles))
        XCTAssertEqual(table.stored, ["toggleProjectFiles": "⌃⌥⌘E"])

        table.reset(.toggleProjectFiles)
        XCTAssertEqual(table.binding(for: .toggleProjectFiles), ShortcutAction.toggleProjectFiles.defaultBinding)
        XCTAssertTrue(table.stored.isEmpty)
    }

    func testRebindingToTheShippedKeyIsNotAnOverride() {
        var table = ShortcutTable()
        table.set(ShortcutAction.closeWindow.defaultBinding, for: .closeWindow)
        XCTAssertTrue(table.isEmpty, "typing the default back must not grow settings.json")
    }

    func testStoredReadIsTolerant() {
        let table = ShortcutTable(stored: [
            "toggleProjectFiles": "⌃⌥⌘E",
            "closeTab": "⌘W",            // equals the default → not an override
            "nope": "⌘J",                // unknown action id
            "zoomPane": "garbage"        // unparseable
        ])
        XCTAssertEqual(table.stored, ["toggleProjectFiles": "⌃⌥⌘E"])
    }

    func testStoredDictionaryRoundTrips() {
        var table = ShortcutTable()
        table.set(binding("j", [.control, .command]), for: .toggleProjectFiles)
        table.set(binding("k", [.command, .option]), for: .quickOpen)
        let reloaded = ShortcutTable(stored: table.stored)
        XCTAssertEqual(reloaded, table)
    }

    func testConflictFindsTheOtherCommand() {
        let table = ShortcutTable()
        // ⌘W belongs to Close Window; asking from another command must say so.
        XCTAssertEqual(
            table.conflict(for: binding("w", [.command]), excluding: .toggleProjectFiles),
            .closeWindow
        )
        // Asking from Close Window itself is not a conflict.
        XCTAssertNil(table.conflict(for: binding("w", [.command]), excluding: .closeWindow))
    }

    func testConflictFollowsOverrides() {
        var table = ShortcutTable()
        table.set(binding("e", [.command]), for: .closeWindow)
        // Close Window no longer owns ⌘W, so ⌘W is free for another command…
        XCTAssertNil(table.conflict(for: binding("w", [.command]), excluding: .toggleProjectFiles))
        // …and ⌘E is taken now.
        XCTAssertEqual(
            table.conflict(for: binding("e", [.command]), excluding: .toggleProjectFiles),
            .closeWindow
        )
    }

    func testResetAllDropsEveryOverride() {
        var table = ShortcutTable()
        table.set(binding("j", [.command]), for: .closeWindow)
        table.set(binding("k", [.command]), for: .quickOpen)
        table.resetAll()
        XCTAssertTrue(table.isEmpty)
        XCTAssertEqual(table.binding(for: .closeWindow), ShortcutAction.closeWindow.defaultBinding)
    }

    // MARK: - Menu lookup

    @MainActor
    func testMenuLookupFindsARowThisTableDoesNotOwn() {
        let menu = NSMenu(title: "File")
        let openFolder = NSMenuItem(title: "Open Folder…", action: nil, keyEquivalent: "o")
        openFolder.keyEquivalentModifierMask = [.command]
        menu.addItem(openFolder)
        menu.addItem(.separator())

        XCTAssertTrue(menu.item(owning: binding("o", [.command]), skipping: nil) === openFolder)
        XCTAssertNil(menu.item(owning: binding("o", [.command, .shift]), skipping: nil))
    }

    @MainActor
    func testMenuLookupIgnoresTheRowBeingEdited() {
        let menu = NSMenu(title: "View")
        let row = NSMenuItem(title: "Toggle Project Files", action: nil, keyEquivalent: "e")
        row.keyEquivalentModifierMask = [.control, .command]
        menu.addItem(row)

        // Pressing the keys the row already has is a no-op, not a collision
        // with itself.
        XCTAssertNil(menu.item(owning: binding("e", [.control, .command]), skipping: binding("e", [.control, .command])))
        XCTAssertNotNil(menu.item(owning: binding("e", [.control, .command]), skipping: binding("s", [.command])))
    }

    @MainActor
    func testMenuLookupSearchesNestedSubmenus() {
        let root = NSMenu(title: "Root")
        let nested = NSMenu(title: "View")
        let zoom = NSMenuItem(title: "Zoom Pane", action: nil, keyEquivalent: "e")
        zoom.keyEquivalentModifierMask = [.command, .shift]
        nested.addItem(zoom)
        let host = NSMenuItem()
        host.submenu = nested
        root.addItem(host)

        XCTAssertTrue(root.item(owning: binding("e", [.command, .shift]), skipping: nil) === zoom)
    }
}
