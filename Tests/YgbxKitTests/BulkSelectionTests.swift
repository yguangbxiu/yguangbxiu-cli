import XCTest
@testable import YgbxKit

/// 批量选择's contract: the set is store-owned (so the tree, the conversation
/// list and the header bar can't disagree), 全选 / 反选 work off the filtered
/// list rather than what happens to be unfolded, and a batch clears every row
/// it gathered without stacking one "close this folder?" sheet per project.
@MainActor
final class BulkSelectionTests: XCTestCase {
    private let project = URL(fileURLWithPath: "/tmp/bulk-selection-project")

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }

    private func makeStore() -> WorkspaceStore {
        makeTestStore()
    }

    private func firstPane(_ ws: Workspace) -> Pane {
        guard let pane = ws.root.firstPane else { preconditionFailure("expected a pane") }
        return pane
    }

    /// A project with a main task plus one side task — two rows to gather.
    private func makeTwoRowProject(_ store: WorkspaceStore) -> Workspace {
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        XCTAssertEqual(ws.taskRows.count, 2)
        return ws
    }

    // MARK: - Entering / toggling

    func testTickingARowEntersTheModeWithThatRowGathered() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        let id = ws.taskRows[0].id

        store.toggleBulkSelection(id)

        XCTAssertTrue(store.isBulkSelecting)
        XCTAssertEqual(store.bulkSelection, [id])
    }

    func testTogglingTheSameRowAgainRemovesItWithoutLeavingTheMode() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        let id = ws.taskRows[0].id

        store.toggleBulkSelection(id)
        store.toggleBulkSelection(id)

        XCTAssertTrue(store.isBulkSelecting, "an empty selection is still the mode")
        XCTAssertTrue(store.bulkSelection.isEmpty)
    }

    func testSelectionSurvivesAcrossProjects() {
        let store = makeStore()
        let first = makeTwoRowProject(store)
        let other = URL(fileURLWithPath: "/tmp/bulk-selection-other")
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let second = store.addWorkspace(workingDirectory: other)

        store.toggleBulkSelection(first.taskRows[0].id)
        store.toggleBulkSelection(second.taskRows[0].id)

        XCTAssertEqual(store.bulkSelection.count, 2, "a batch is not scoped to one folder")
    }

    // MARK: - 全选 / 反选

    func testSelectAllCoversEveryTaskUnderTheCurrentFilterNotJustUnfoldedOnes() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        store.setSidebarFilter(.all)

        store.beginBulkSelection()
        store.selectAllBulk()

        // makeTestStore seeds a Home workspace of its own, so the expected set
        // is "every row in the store", not "the two rows of my project".
        let expected = Set(store.workspaces.flatMap { $0.taskRows.map(\.id) })
        XCTAssertEqual(store.bulkSelection, expected)
        XCTAssertTrue(expected.isSuperset(of: Set(ws.taskRows.map(\.id))))
    }

    func testSelectAllRespectsTheSearchNeedle() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        let main = ws.taskRows[0]
        store.renameTab(main.session, to: "登录修复")

        store.sidebarQuery = "登录"
        store.beginBulkSelection()
        store.selectAllBulk()

        XCTAssertEqual(store.bulkSelection, [main.id])
    }

    func testInvertDropsWhatWasNotGathered() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        let first = ws.taskRows[0].id
        let second = ws.taskRows[1].id

        store.toggleBulkSelection(first)
        store.invertBulkSelection()

        XCTAssertFalse(store.bulkSelection.contains(first))
        XCTAssertTrue(store.bulkSelection.contains(second))
    }

    // MARK: - 点文件夹

    func testClickingAFolderGathersEveryTaskUnderIt() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        store.beginBulkSelection()

        store.toggleBulkSelection(forWorkspace: ws)

        XCTAssertEqual(store.bulkSelection, Set(ws.taskRows.map(\.id)))
        XCTAssertEqual(store.bulkCount(for: ws), 2, "the head badge counts its own rows")
    }

    func testClickingAFullyGatheredFolderClearsIt() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        store.beginBulkSelection()

        store.toggleBulkSelection(forWorkspace: ws)
        store.toggleBulkSelection(forWorkspace: ws)

        XCTAssertEqual(store.bulkCount(for: ws), 0)
    }

    func testAPartlyGatheredFolderIsFilledRatherThanCleared() {
        // 半选时点文件夹 = 补满。清空那是「已选满」才做的事,否则一次误点
        // 就把刚挑好的几条全丢了。
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        store.toggleBulkSelection(ws.taskRows[0].id)

        store.toggleBulkSelection(forWorkspace: ws)

        XCTAssertEqual(store.bulkCount(for: ws), 2)
    }

    func testFolderClickOnlyTouchesItsOwnRows() {
        let store = makeStore()
        let mine = makeTwoRowProject(store)
        let other = URL(fileURLWithPath: "/tmp/bulk-selection-other-2")
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let theirs = store.addWorkspace(workingDirectory: other)

        store.beginBulkSelection()
        store.toggleBulkSelection(forWorkspace: mine)

        XCTAssertEqual(store.bulkCount(for: mine), 2)
        XCTAssertEqual(store.bulkCount(for: theirs), 0)
    }

    // MARK: - 空文件夹

    /// A folder that still exists but holds no tasks — the "select it, then
    /// delete" case.
    private func makeEmptyWorkspace(_ store: WorkspaceStore, path: String = "/tmp/bulk-selection-empty") -> Workspace {
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path),
            withIntermediateDirectories: true
        )
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: path))
        if let session = ws.taskRows.first?.session {
            store.deleteTaskRecord(session, in: ws)
        }
        XCTAssertTrue(ws.taskRows.isEmpty)
        return ws
    }

    func testAnEmptyFolderCanBeGatheredEvenWithNoTasks() {
        let store = makeStore()
        let empty = makeEmptyWorkspace(store)
        store.beginBulkSelection()

        store.toggleBulkSelection(forWorkspace: empty)

        XCTAssertTrue(store.isBulkSelected(emptyFolder: empty))
        XCTAssertEqual(store.bulkSelectionCount, 1, "the bar counts the folder itself")
        XCTAssertTrue(store.bulkSelection.isEmpty, "no task ids — it has none")
    }

    func testClickingAnEmptyFolderAgainClearsIt() {
        let store = makeStore()
        let empty = makeEmptyWorkspace(store)
        store.beginBulkSelection()

        store.toggleBulkSelection(forWorkspace: empty)
        store.toggleBulkSelection(forWorkspace: empty)

        XCTAssertFalse(store.isBulkSelected(emptyFolder: empty))
        XCTAssertEqual(store.bulkSelectionCount, 0)
    }

    func testBulkDeleteClosesAGatheredEmptyFolder() {
        let store = makeStore()
        let empty = makeEmptyWorkspace(store)
        store.beginBulkSelection()
        store.toggleBulkSelection(forWorkspace: empty)

        let closed = store.bulkDeleteSelection()

        XCTAssertEqual(closed, 1)
        XCTAssertFalse(store.workspaces.contains { $0.id == empty.id }, "the folder left the sidebar")
        XCTAssertFalse(store.isBulkSelecting)
    }

    func testDeletionSummaryReportsEmptyFoldersSeparately() {
        let store = makeStore()
        let empty = makeEmptyWorkspace(store)
        store.beginBulkSelection()
        store.toggleBulkSelection(forWorkspace: empty)

        let summary = store.bulkDeletionSummary()

        XCTAssertEqual(summary.total, 0)
        XCTAssertEqual(summary.emptyFolders, 1)
    }

    // MARK: - Acting on the batch

    func testBulkArchiveClosesEveryGatheredRowAndEndsTheMode() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)

        store.beginBulkSelection()
        store.selectAllBulk()
        let gathered = store.bulkSelection.count
        let archived = store.bulkArchiveSelection()

        XCTAssertEqual(archived, gathered)
        XCTAssertTrue(ws.taskRows.isEmpty, "both rows left the list")
        XCTAssertFalse(store.isBulkSelecting, "the mode ends with the action")
        XCTAssertTrue(store.bulkSelection.isEmpty)
    }

    func testBulkDeleteRemovesEveryGatheredRowAndEndsTheMode() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)

        store.beginBulkSelection()
        store.selectAllBulk()
        let gathered = store.bulkSelection.count
        let deleted = store.bulkDeleteSelection()

        XCTAssertEqual(deleted, gathered)
        XCTAssertTrue(ws.taskRows.isEmpty)
        XCTAssertFalse(store.isBulkSelecting)
    }

    func testBulkArchiveLeavesTheEmptiedFoldersOpen() {
        // A batch that clears a project leaves it empty and in place — closing
        // is the user's own gesture, and it carries an undo.
        let store = makeStore()
        let ws = makeTwoRowProject(store)

        store.beginBulkSelection()
        store.selectAllBulk()
        store.bulkArchiveSelection()

        XCTAssertTrue(ws.taskRows.isEmpty)
        XCTAssertTrue(store.workspaces.contains { $0.id == ws.id })
        XCTAssertNil(store.pendingCloseUndo, "a batch never closes a folder")
    }

    func testSingleArchiveAlsoLeavesTheFolderOpen() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let only = ws.taskRows[0].session

        store.archiveTask(only, in: ws)

        XCTAssertTrue(store.workspaces.contains { $0.id == ws.id })
        XCTAssertNil(store.pendingCloseUndo)
    }

    func testDeletionSummaryCountsRowsAndSideTasksBeforeAnythingIsRemoved() {
        let store = makeStore()
        let ws = makeTwoRowProject(store)

        store.beginBulkSelection()
        store.selectAllBulk()
        let summary = store.bulkDeletionSummary()

        XCTAssertEqual(summary.total, store.bulkSelectableIds.count)
        XCTAssertEqual(
            summary.sideTasks, 0,
            "the side task is gathered too, so nothing is left to move up"
        )
        XCTAssertEqual(ws.taskRows.count, 2, "the summary is counted before anything is removed")
    }

    /// A side task left out of the batch is re-parented, not deleted — that is
    /// the one case the confirmation can promise.
    func testDeletionSummaryCountsOnlyTheSideTasksThatStay() throws {
        let store = makeStore()
        let ws = makeTwoRowProject(store)
        let main = try XCTUnwrap(ws.taskRows.first { $0.session.parentId == nil })

        store.beginBulkSelection(with: main.id)
        let summary = store.bulkDeletionSummary()

        XCTAssertEqual(summary.total, 1)
        XCTAssertEqual(summary.sideTasks, 1)
    }
}
