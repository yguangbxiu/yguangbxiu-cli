import SwiftUI
import XCTest
@testable import YgbxKit

@MainActor
final class FolderPlusLaunchListTests: XCTestCase {
    // MARK: Rules

    func testItemsPutTerminalFirstThenAgentsInMenuOrder() {
        let templates: [AgentTemplate] = [.claudeCode, .terminal, .codex, .gemini]
        let items = FolderPlusLaunchListRules.items(from: templates)
        XCTAssertEqual(items.first?.id, AgentTemplate.terminal.id)
        XCTAssertEqual(items.map(\.id), ["terminal", "claude-code", "codex", "gemini"])
        XCTAssertEqual(items.map(\.shortcutNumber), [1, 2, 3, 4])
        XCTAssertEqual(items.map(\.badgeText), ["⌘1", "⌘2", "⌘3", "⌘4"])
    }

    func testOnlyFirstNineRowsCarryABadge() {
        let templates = Array(repeating: AgentTemplate.codex, count: 12)
        let items = FolderPlusLaunchListRules.items(from: [.terminal] + templates)
        XCTAssertEqual(items.count, 13)
        XCTAssertEqual(items.prefix(9).compactMap(\.badgeText).count, 9)
        XCTAssertEqual(items[8].badgeText, "⌘9")
        XCTAssertNil(items[9].badgeText, "tenth row and beyond carry no badge")
        XCTAssertNil(items[12].badgeText)
    }

    func testMovedWrapsAtBothEnds() {
        XCTAssertEqual(FolderPlusLaunchListRules.moved(index: nil, delta: 1, count: 4), 0)
        XCTAssertEqual(FolderPlusLaunchListRules.moved(index: nil, delta: -1, count: 4), 3)
        XCTAssertEqual(FolderPlusLaunchListRules.moved(index: 3, delta: 1, count: 4), 0, "↓ wraps to first")
        XCTAssertEqual(FolderPlusLaunchListRules.moved(index: 0, delta: -1, count: 4), 3, "↑ wraps to last")
        XCTAssertEqual(FolderPlusLaunchListRules.moved(index: 1, delta: 1, count: 4), 2)
        XCTAssertNil(FolderPlusLaunchListRules.moved(index: 0, delta: 1, count: 0))
    }

    func testDigitIndexIsClampedToNineAndRowCount() {
        XCTAssertEqual(FolderPlusLaunchListRules.digitIndex(1, count: 13), 0)
        XCTAssertEqual(FolderPlusLaunchListRules.digitIndex(9, count: 13), 8)
        XCTAssertNil(FolderPlusLaunchListRules.digitIndex(0, count: 13))
        XCTAssertNil(FolderPlusLaunchListRules.digitIndex(10, count: 13))
        XCTAssertNil(FolderPlusLaunchListRules.digitIndex(4, count: 3))
    }

    func testRowsHeightIsExactlyEightRowsAtMost() {
        XCTAssertEqual(FolderPlusLaunchListRules.rowsHeight(rowCount: 0), 0)
        XCTAssertEqual(
            FolderPlusLaunchListRules.rowsHeight(rowCount: 4),
            4 * 46 + 3 * 2
        )
        XCTAssertEqual(
            FolderPlusLaunchListRules.rowsHeight(rowCount: 13),
            FolderPlusLaunchListRules.rowsHeight(rowCount: 8),
            "the scroll area is eight rows tall whatever the count"
        )
    }

    // MARK: Presenter

    private var items4: [FolderPlusLaunchItem] {
        [
            FolderPlusLaunchItem(id: "terminal", title: "Terminal", symbol: "terminal.fill",
                                 iconAsset: nil, command: "zsh", shortcutNumber: 1),
            FolderPlusLaunchItem(id: "claude-code", title: "Claude Code", symbol: "sparkles",
                                 iconAsset: nil, command: "claude", shortcutNumber: 2),
            FolderPlusLaunchItem(id: "codex", title: "Codex", symbol: "sparkles",
                                 iconAsset: nil, command: "codex", shortcutNumber: 3),
            FolderPlusLaunchItem(id: "gemini", title: "Gemini", symbol: "sparkles",
                                 iconAsset: nil, command: "gemini", shortcutNumber: 4),
        ]
    }

    private func openWithItems(_ items: [FolderPlusLaunchItem], store: WorkspaceStore) -> FolderPlusLaunchListPresenter.Presentation? {
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpl-\(UUID().uuidString)"))
        FolderPlusLaunchListPresenter.shared.dismiss()
        FolderPlusLaunchListPresenter.shared.open(workspace: ws, store: store)
        return FolderPlusLaunchListPresenter.shared.presentation
    }

    /// The presenter builds its own items from the real templates; tests that
    /// need a small list exercise the pure rules / key routing directly.
    func testPresenterOpensForCurrentFolderAndEscCloses() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpl-\(UUID().uuidString)"))
        store.focusFilesPanel(on: ws.id)
        FolderPlusLaunchListPresenter.shared.dismiss()
        XCTAssertTrue(FolderPlusLaunchListPresenter.shared.openCurrent(store: store))
        defer { FolderPlusLaunchListPresenter.shared.dismiss() }

        let presentation = try XCTUnwrap(FolderPlusLaunchListPresenter.shared.presentation)
        XCTAssertEqual(presentation.folderName, ws.title)
        XCTAssertEqual(presentation.items.first?.id, AgentTemplate.terminal.id)
        XCTAssertGreaterThan(presentation.items.count, 1, "all launchable agents are offered")
        XCTAssertTrue(FolderPlusLaunchListPresenter.shared.handleKey(keyCode: 53, characters: "", modifiers: []))
        XCTAssertFalse(FolderPlusLaunchListPresenter.shared.isOpen)
    }

    func testArrowKeysCycleAndEnterPicksTheHighlightedRow() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpl-\(UUID().uuidString)"))
        FolderPlusLaunchListPresenter.shared.dismiss()
        FolderPlusLaunchListPresenter.shared.open(workspace: ws, store: store)
        defer { FolderPlusLaunchListPresenter.shared.dismiss() }
        let presentation = try XCTUnwrap(FolderPlusLaunchListPresenter.shared.presentation)
        let count = presentation.items.count
        XCTAssertGreaterThanOrEqual(count, 2)

        // ↑ from nothing lands on the last row; ↓ cycles back to the first.
        XCTAssertTrue(FolderPlusLaunchListPresenter.shared.handleKey(keyCode: 126, characters: "", modifiers: []))
        XCTAssertEqual(FolderPlusLaunchListPresenter.shared.activeIndex, count - 1)
        XCTAssertTrue(FolderPlusLaunchListPresenter.shared.handleKey(keyCode: 125, characters: "", modifiers: []))
        XCTAssertEqual(FolderPlusLaunchListPresenter.shared.activeIndex, 0)

        let before = ws.taskRows.count
        XCTAssertTrue(FolderPlusLaunchListPresenter.shared.handleKey(keyCode: 36, characters: "\r", modifiers: []))
        XCTAssertEqual(ws.taskRows.count, before + 1)
        XCTAssertEqual(ws.taskRows.last?.session.displayAgent.id, presentation.items[0].id)
        XCTAssertNil(FolderPlusLaunchListPresenter.shared.presentation, "picking closes the list")
    }

    func testDigitKeysPickDirectlyAndEscDoesNotAddATask() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpl-\(UUID().uuidString)"))
        FolderPlusLaunchListPresenter.shared.dismiss()
        FolderPlusLaunchListPresenter.shared.open(workspace: ws, store: store)
        defer { FolderPlusLaunchListPresenter.shared.dismiss() }
        let presentation = try XCTUnwrap(FolderPlusLaunchListPresenter.shared.presentation)
        let before = ws.taskRows.count

        XCTAssertTrue(FolderPlusLaunchListPresenter.shared.handleKey(keyCode: 53, characters: "\u{1b}", modifiers: []))
        XCTAssertEqual(ws.taskRows.count, before, "Esc adds nothing")

        FolderPlusLaunchListPresenter.shared.open(workspace: ws, store: store)
        XCTAssertTrue(FolderPlusLaunchListPresenter.shared.handleKey(keyCode: 18, characters: "2", modifiers: []))
        XCTAssertEqual(ws.taskRows.count, before + 1)
        XCTAssertEqual(ws.taskRows.last?.session.displayAgent.id, presentation.items[1].id)
    }

    func testCommandModifiedDigitsPassThrough() {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpl-\(UUID().uuidString)"))
        FolderPlusLaunchListPresenter.shared.dismiss()
        FolderPlusLaunchListPresenter.shared.open(workspace: ws, store: store)
        defer { FolderPlusLaunchListPresenter.shared.dismiss() }
        let before = ws.taskRows.count
        XCTAssertFalse(FolderPlusLaunchListPresenter.shared.handleKey(
            keyCode: 18, characters: "2", modifiers: [.command]
        ))
        XCTAssertEqual(ws.taskRows.count, before)
        XCTAssertNotNil(FolderPlusLaunchListPresenter.shared.presentation)
    }


    func testLayerRendersWithoutCrashing() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpl-\(UUID().uuidString)"))
        FolderPlusLaunchListPresenter.shared.dismiss()
        let renderer = ImageRenderer(content: FolderPlusLaunchListLayer().frame(width: 900, height: 640))
        renderer.scale = 1
        FolderPlusLaunchListPresenter.shared.open(workspace: ws, store: store)
        defer { FolderPlusLaunchListPresenter.shared.dismiss() }
        XCTAssertNotNil(FolderPlusLaunchListPresenter.shared.presentation)
        let image = try XCTUnwrap(renderer.nsImage, "open list layer must render")
        XCTAssertGreaterThan(image.size.width, 0)
    }
}
