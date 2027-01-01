import XCTest
@testable import YgbxKit

/// S-5 阶段 1 / S-6: `SidebarSnapshot` answers the derived list questions and
/// `WorkspaceStore.bulkSelectableIds` memoizes them until an observed input
/// (filter, query, workspace list, pane tree, session title / pin) changes.
@MainActor
final class SidebarSnapshotTests: XCTestCase {
    private let project = URL(fileURLWithPath: "/tmp/sidebar-snapshot-project")

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }

    /// The ids of `workspace`'s rows in the order they appear in `ids`
    /// (other folders' rows may sit in between when the store already had a
    /// default workspace).
    private func subsequence(of workspace: Workspace, in ids: [UUID]) -> [UUID] {
        let own = Set(workspace.taskRows.map(\.id))
        return ids.filter { own.contains($0) }
    }

    func testSnapshotMatchesAllFilterThenNarrowsByQuery() {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: project)
        let b = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/sidebar-snapshot-project-b-\(UUID().uuidString)"))

        let all = SidebarSnapshot(store: store).selectableIds(in: store.workspaces)
        XCTAssertEqual(all, store.workspaces.flatMap { $0.taskRows.map(\.id) })
        let allSet = Set(all)
        XCTAssertTrue(a.taskRows.allSatisfy { allSet.contains($0.id) })
        XCTAssertTrue(b.taskRows.allSatisfy { allSet.contains($0.id) })

        store.sidebarQuery = "zzz-no-such-title"
        XCTAssertTrue(SidebarSnapshot(store: store).selectableIds(in: store.workspaces).isEmpty)
    }

    func testBulkSelectableIdsMatchesSnapshotAndFollowsQueryChanges() {
        let store = makeTestStore()
        _ = store.addWorkspace(workingDirectory: project)
        let before = store.bulkSelectableIds
        XCTAssertEqual(before, SidebarSnapshot(store: store).selectableIds(in: store.workspaces))
        XCTAssertEqual(store.bulkSelectableIds, before, "second read hits the memo")

        store.sidebarQuery = "no-such-title-\(UUID().uuidString)"
        XCTAssertTrue(store.bulkSelectableIds.isEmpty, "query change invalidates the memo")
    }

    func testBulkSelectableIdsMemoFollowsNewTasksAndPinChanges() {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let before = store.bulkSelectableIds

        _ = store.addTab(in: ws, template: .terminal)
        let afterAdd = store.bulkSelectableIds
        XCTAssertEqual(afterAdd.count, before.count + 1, "new task invalidates the memo")

        // Pin state flips the row order → memo must recompute.
        let first = ws.taskRows.first!.session
        first.isPinned = true
        let pinned = store.bulkSelectableIds
        XCTAssertEqual(
            subsequence(of: ws, in: pinned),
            ws.taskRows.map(\.id),
            "pinned row leads its folder's rows after the memo recomputes"
        )
        XCTAssertEqual(Set(pinned), Set(afterAdd))
    }

    func testBulkSelectableIdsMemoFollowsFilterAndWorkspaceRemoval() {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: project)
        XCTAssertFalse(store.bulkSelectableIds.isEmpty)

        store.setSidebarFilter(.running)
        XCTAssertEqual(
            store.bulkSelectableIds,
            SidebarSnapshot(store: store).selectableIds(in: store.workspaces),
            "filter change invalidates the memo and matches a fresh snapshot"
        )

        store.setSidebarFilter(.all)
        let before = store.bulkSelectableIds.count
        let ws2 = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/sidebar-snapshot-project-c-\(UUID().uuidString)"))
        XCTAssertEqual(store.bulkSelectableIds.count, before + ws2.taskRows.count)
        XCTAssertFalse(store.bulkSelectableIds.isEmpty)
        _ = ws
    }

    // MARK: - 渲染路径读取的快照字段（S-5 阶段 1 余项）

    func testSnapshotCapturesFilterCountsScopeAndViewDimension() {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: project)
        let b = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/sidebar-snapshot-project-d-\(UUID().uuidString)"))

        let snapshot = SidebarSnapshot(store: store)
        XCTAssertEqual(snapshot.workspaces.map(\.id), store.workspaces.map(\.id))
        XCTAssertEqual(snapshot.viewDimension, store.sidebarViewDimension)

        let all = snapshot.filterCounts(scopedFolderId: nil)
        let expectedTotal = store.workspaces.reduce(0) { $0 + $1.taskRows.count }
        XCTAssertEqual(all.values.reduce(0, +), expectedTotal)

        let scoped = snapshot.filterCounts(scopedFolderId: a.id)
        XCTAssertEqual(scoped.values.reduce(0, +), a.taskRows.count)
        XCTAssertEqual(
            snapshot.filterCounts(scopedFolderId: b.id).values.reduce(0, +),
            b.taskRows.count
        )
    }

    func testSnapshotIsNarrowingMirrorsStore() {
        let store = makeTestStore()
        _ = store.addWorkspace(workingDirectory: project)

        XCTAssertEqual(SidebarSnapshot(store: store).isNarrowing, store.isSidebarNarrowing)
        XCTAssertFalse(SidebarSnapshot(store: store).isNarrowing)

        store.sidebarQuery = "   "
        XCTAssertFalse(SidebarSnapshot(store: store).isNarrowing, "whitespace-only query does not narrow")

        store.sidebarQuery = "  Foo "
        let querying = SidebarSnapshot(store: store)
        XCTAssertEqual(querying.query, "Foo")
        XCTAssertEqual(querying.needle, "foo")
        XCTAssertTrue(querying.isNarrowing)
        XCTAssertEqual(querying.isNarrowing, store.isSidebarNarrowing)

        store.sidebarQuery = ""
        store.setSidebarFilter(.running)
        XCTAssertEqual(SidebarSnapshot(store: store).isNarrowing, store.isSidebarNarrowing)
        XCTAssertTrue(SidebarSnapshot(store: store).isNarrowing)
    }
}
