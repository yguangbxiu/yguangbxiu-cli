import Foundation
import XCTest
@testable import YgbxKit

@MainActor
final class SidebarFoldAllTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUp() {
        super.setUp()
        root = URL(fileURLWithPath: "/tmp/sidebar-fold-all-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        super.tearDown()
    }

    private func dir(_ name: String) -> URL {
        let url = root.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Header fit rule

    func testVisibleCountKeepsFoldButtonsAtNarrowWidths() {
        // Sidebar 252pt: avail = 252 - 20 padding - 92 switch - 8 gap = 132.
        // 3 visible + … = 4 slots = 113pt fits; 4 + … = 142pt does not.
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 132, itemCount: 7), 3)
        // Default 280pt: avail 160 → 4 visible + … = 142pt fits, 5 + … = 171 does not.
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 160, itemCount: 7), 4)
        // 291pt: avail 171 → 5 visible + … fits.
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 171, itemCount: 7), 5)
        // 319pt: avail 191 → 6 + … needs 200, still 5 + ….
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 191, itemCount: 7), 5)
        // 320pt: avail 200 → all 7 fit with no overflow button.
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 200, itemCount: 7), 7)
        // A wide sidebar (447pt: avail 327) keeps every action on the bar —
        // `…` only appears once something no longer fits.
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 327, itemCount: 7), 7)
    }

    func testVisibleCountForConversationDimensionDropsFoldButtons() {
        // 会话 dimension has 5 actions: locate / sort / add / bulk / static.
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 160, itemCount: 5), 5)
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 327, itemCount: 5), 5)
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 132, itemCount: 5), 3)
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 0, itemCount: 7), 0)
        XCTAssertEqual(SidebarHeaderFit.visibleCount(availableWidth: 132, itemCount: 0), 0)
    }

    func testActionOrderPutsFoldButtonsRightAfterLocate() {
        XCTAssertEqual(
            SidebarHeaderAction.allCases,
            [.locate, .expandAll, .collapseAll, .sort, .addProject, .bulkSelect, .staticMotion]
        )
    }

    // MARK: - Expand / collapse all

    func testExpandAllAndCollapseAllCoverEveryFoldLayer() throws {
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        let a = store.addWorkspace(workingDirectory: dir("a"))
        let b = store.addWorkspace(workingDirectory: dir("b"))
        let group = try XCTUnwrap(
            store.createVirtualWorkspace(name: "Group", color: .violet, workspaceIds: [a.id])
        )
        let main = try XCTUnwrap(a.activeSession)
        store.addSideTask(to: main, in: a)
        let side = try XCTUnwrap(a.taskRows.first { $0.session.parentId == main.id })
        XCTAssertEqual(side.session.parentId, main.id)
        XCTAssertEqual(store.sidebarFoldableTaskIds, [main.id])

        // Start folded on every layer.
        store.toggleSidebarFolderCollapsed(a.id)
        store.toggleSidebarFolderCollapsed(b.id)
        store.toggleSidebarTaskCollapsed(main.id)
        store.flushPersistence()

        store.expandAllSidebar()
        XCTAssertEqual(store.virtualWorkspaces.first { $0.id == group }?.collapsed, false)
        XCTAssertTrue(store.sidebarCollapsedFolderIds.isEmpty)
        XCTAssertTrue(store.sidebarCollapsedTaskIds.isEmpty)
        XCTAssertTrue(store.sidebarAllExpanded)
        XCTAssertFalse(store.sidebarAllCollapsed)
        store.flushPersistence()
        let expandedState = try XCTUnwrap(persistence.saved)
        XCTAssertNil(expandedState.sidebarCollapsedFolderIds)
        XCTAssertEqual(expandedState.virtualWorkspaces?.first { $0.id == group }?.collapsed, false)

        store.collapseAllSidebar()
        let allFolders = Set(store.workspaces.map(\.id))
        XCTAssertEqual(store.virtualWorkspaces.first { $0.id == group }?.collapsed, true)
        XCTAssertEqual(store.sidebarCollapsedFolderIds, allFolders)
        XCTAssertTrue(store.sidebarCollapsedFolderIds.isSuperset(of: [a.id, b.id]))
        XCTAssertEqual(store.sidebarCollapsedTaskIds, [main.id])
        XCTAssertTrue(store.sidebarAllCollapsed)
        XCTAssertFalse(store.sidebarAllExpanded)
        store.flushPersistence()
        let collapsedState = try XCTUnwrap(persistence.saved)
        XCTAssertEqual(Set(collapsedState.sidebarCollapsedFolderIds ?? []), allFolders)
        XCTAssertEqual(collapsedState.virtualWorkspaces?.first { $0.id == group }?.collapsed, true)
    }

    func testStaleTaskFoldIdsDoNotBlockAllExpanded() throws {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: dir("a"))
        let main = try XCTUnwrap(a.activeSession)
        store.addSideTask(to: main, in: a)
        store.collapseAllSidebar()
        XCTAssertTrue(store.sidebarCollapsedTaskIds.contains(main.id))

        // A task fold id that no longer owns a live side task must not keep
        // 展开全部 enabled after everything visible is already open.
        store.sidebarCollapsedTaskIds.insert(UUID())
        store.expandAllSidebar()
        store.sidebarCollapsedTaskIds.insert(UUID())
        XCTAssertTrue(store.sidebarAllExpanded)
    }

    func testCollapseAllLeavesNoStaleOpenFolderState() throws {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: dir("a"))
        _ = store.addWorkspace(workingDirectory: dir("b"))
        store.toggleSidebarFolderCollapsed(a.id)
        store.expandSidebarFolder(a.id)
        store.collapseAllSidebar()
        XCTAssertEqual(store.sidebarCollapsedFolderIds, store.sidebarFoldableFolderIds)
        XCTAssertFalse(store.sidebarCollapsedFolderIds.isEmpty)
        XCTAssertTrue(store.sidebarAllCollapsed)
    }
}
