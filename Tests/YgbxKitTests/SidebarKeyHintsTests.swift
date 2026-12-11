import XCTest
@testable import YgbxKit

/// The `⌘`-hold hints: which rows get a chip, what the chip says, and the one
/// order that both the chip and the menu command read.
///
/// The rule being pinned down here is "the chip never lies": a folder counts in
/// the sidebar's own display order (已置顶 first), a task counts inside the
/// folder you are in, and only rows that are actually drawn take a number.
@MainActor
final class SidebarKeyHintsTests: XCTestCase {
    private let alpha = URL(fileURLWithPath: "/tmp/sidebar-key-alpha")
    private let beta = URL(fileURLWithPath: "/tmp/sidebar-key-beta")
    private let gamma = URL(fileURLWithPath: "/tmp/sidebar-key-gamma")
    private let child = URL(fileURLWithPath: "/tmp/sidebar-key-child")

    override func setUp() {
        super.setUp()
        for url in [alpha, beta, gamma, child] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func groups(_ store: WorkspaceStore, query: String = "") -> SidebarListRules.FolderGroups {
        SidebarListRules.folderGroups(
            workspaces: store.workspaces,
            sort: store.sidebarSort,
            filter: store.sidebarFilter,
            query: query
        )
    }

    // MARK: - Folder order

    func testFolderOrderPutsPinnedFirstAndKeepsDragOrderInsideGroups() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        _ = store.addWorkspace(workingDirectory: alpha)
        _ = store.addWorkspace(workingDirectory: beta)
        let c = store.addWorkspace(workingDirectory: gamma)
        store.setPinned(true, for: c)

        let result = groups(store)

        XCTAssertEqual(result.ordered.first?.id, c.id, "⌘⇧1 is the pinned row")
        XCTAssertEqual(
            result.ordered.dropFirst().map(\.id),
            store.workspaces.map(\.id).filter { $0 != c.id },
            "then 全部项目 in drag order"
        )
        // The index must still point at the real array so a drag keeps working.
        let cIndex = store.workspaces.firstIndex { $0.id == c.id }
        XCTAssertEqual(result.pinned.first?.index, cIndex)
        XCTAssertEqual(result.ordered.count, store.workspaces.count)
    }

    func testWorktreeRowsAreNotFoldersTheKeysCount() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        let source = store.addWorkspace(workingDirectory: alpha)
        let other = store.addWorkspace(workingDirectory: beta)
        let worktree = store.addWorkspace(workingDirectory: child)
        worktree.worktreeParentId = source.id

        let result = groups(store)

        XCTAssertFalse(result.ordered.contains { $0.id == worktree.id }, "a nested worktree is not a folder in the list")
        XCTAssertTrue(result.ordered.contains { $0.id == source.id })
        XCTAssertTrue(result.ordered.contains { $0.id == other.id })
        XCTAssertEqual(result.topLevelCount, store.workspaces.count - 1)
    }

    func testSearchNarrowsTheFolderNumbering() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        let a = store.addWorkspace(workingDirectory: alpha)
        _ = store.addWorkspace(workingDirectory: beta)

        let result = groups(store, query: "sidebar-key-alpha")

        XCTAssertTrue(result.isNarrowing)
        XCTAssertEqual(result.ordered.map(\.id), [a.id], "⌘⇧1 follows what the filter left on screen")
    }

    func testNoMatchLeavesNothingToCount() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        _ = store.addWorkspace(workingDirectory: alpha)

        let result = groups(store, query: "nothing-matches-this")

        XCTAssertTrue(result.visibleIsEmpty)
        XCTAssertTrue(result.ordered.isEmpty)
        XCTAssertTrue(result.isNarrowing)
    }

    // MARK: - Chips

    func testTaskChipsCountDigitsAndFoldersCountOptionDigits() {
        let ids = (0..<12).map { _ in UUID() }

        let tasks = SidebarKeyHints.labels(for: ids, folder: false)
        let folders = SidebarKeyHints.labels(for: ids, folder: true)

        XCTAssertEqual(tasks[ids[0]], "⌘1")
        XCTAssertEqual(tasks[ids[8]], "⌘9")
        XCTAssertNil(tasks[ids[9]], "there is no ⌘10")
        XCTAssertEqual(folders[ids[0]], "⌥⌘1")
        XCTAssertEqual(folders[ids[8]], "⌥⌘9")
        XCTAssertNil(folders[ids[9]])
        XCTAssertEqual(SidebarKeyHints.taskLabel(10), nil)
        XCTAssertEqual(SidebarKeyHints.folderLabel(0), nil)
    }

    // MARK: - Resolution

    func testTaskOrderResolvesOnlyRowsTheTreeDrew() {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: alpha)
        let first = workspace.taskRows[0].id
        let hints = SidebarKeyHints.shared

        hints.setTaskOrder([first], for: workspace.id)

        XCTAssertEqual(hints.sessionId(ordinal: 1, in: workspace.id), first)
        XCTAssertNil(hints.sessionId(ordinal: 2, in: workspace.id), "a folded row is unreachable, not just unnumbered")
        XCTAssertNil(hints.sessionId(ordinal: 0, in: workspace.id))

        // A folder that was folded away republishes an empty list, and ⌘1 with
        // it stops pointing at a row nobody can see.
        hints.setTaskOrder([], for: workspace.id)
        XCTAssertNil(hints.sessionId(ordinal: 1, in: workspace.id))
    }

    func testTaskOrderIsScopedPerFolder() {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: alpha)
        let b = store.addWorkspace(workingDirectory: beta)
        let hints = SidebarKeyHints.shared

        hints.setTaskOrder([a.taskRows[0].id], for: a.id)
        hints.setTaskOrder([b.taskRows[0].id], for: b.id)

        XCTAssertEqual(hints.sessionId(ordinal: 1, in: a.id), a.taskRows[0].id)
        XCTAssertEqual(hints.sessionId(ordinal: 1, in: b.id), b.taskRows[0].id, "every folder restarts at ⌘1")
    }
}
