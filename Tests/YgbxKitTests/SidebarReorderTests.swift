import Foundation
import XCTest
@testable import YgbxKit

/// 侧边栏统一拖拽排序（文件夹 / 虚拟工作区 / 任务）的 store 层契约：
/// 指针前后半区落位、置顶分桶拒绝、拖到末尾、任务手动顺序与持久化。
@MainActor
final class SidebarReorderTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUp() {
        super.setUp()
        root = URL(fileURLWithPath: "/tmp/sidebar-reorder-tests-\(UUID().uuidString)")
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

    private func addWorkspace(_ store: WorkspaceStore, _ name: String) -> Workspace {
        store.addWorkspace(workingDirectory: dir(name), template: .terminal)
    }

    // MARK: - 顶层条目（文件夹 + 虚拟工作区）

    func testMoveSidebarEntryRelativePlacement() throws {
        let store = makeTestStore()
        let home = try XCTUnwrap(store.workspaces.first)
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let c = addWorkspace(store, "c")
        XCTAssertEqual(store.sidebarEntryOrder, [home.id, a.id, b.id, c.id])

        // 向下拖：落在目标之后。
        XCTAssertTrue(store.moveSidebarEntry(a.id, relativeTo: b.id, placement: .after))
        XCTAssertEqual(store.sidebarEntryOrder, [home.id, b.id, a.id, c.id])
        XCTAssertEqual(store.workspaces.map(\.id), [home.id, b.id, a.id, c.id])

        // 向下拖：落在目标之前（即原位置，不变）。
        XCTAssertTrue(store.moveSidebarEntry(home.id, relativeTo: c.id, placement: .before))
        XCTAssertEqual(store.sidebarEntryOrder, [b.id, a.id, home.id, c.id])

        // 向上拖：落在目标之前。
        XCTAssertTrue(store.moveSidebarEntry(c.id, relativeTo: b.id, placement: .before))
        XCTAssertEqual(store.sidebarEntryOrder, [c.id, b.id, a.id, home.id])

        // 向上拖：落在目标之后。
        XCTAssertTrue(store.moveSidebarEntry(c.id, relativeTo: b.id, placement: .after))
        XCTAssertEqual(store.sidebarEntryOrder, [b.id, c.id, a.id, home.id])

        // 自己拖到自己：拒绝。
        XCTAssertFalse(store.moveSidebarEntry(b.id, relativeTo: b.id, placement: .before))
        XCTAssertEqual(store.sidebarEntryOrder, [b.id, c.id, a.id, home.id])
    }

    func testMoveSidebarEntryToEnd() throws {
        let store = makeTestStore()
        let home = try XCTUnwrap(store.workspaces.first)
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        XCTAssertEqual(store.sidebarEntryOrder, [home.id, a.id, b.id])

        XCTAssertTrue(store.canMoveSidebarEntryToEnd(home.id))
        XCTAssertFalse(store.canMoveSidebarEntryToEnd(b.id), "已在末尾无需移动")

        XCTAssertTrue(store.moveSidebarEntryToEnd(home.id))
        XCTAssertEqual(store.sidebarEntryOrder, [a.id, b.id, home.id])
        XCTAssertFalse(store.moveSidebarEntryToEnd(home.id), "末尾再次拖到末尾是 no-op")
    }

    func testSidebarEntryReorderRefusesCrossPinBucket() throws {
        let store = makeTestStore()
        let home = try XCTUnwrap(store.workspaces.first)
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        store.setPinned(true, for: b)

        // b 已置顶，a 未置顶：跨桶拖拽拒绝，且不改变顺序。
        let before = store.sidebarEntryOrder
        XCTAssertFalse(store.canReorderSidebarEntry(a.id, onto: b.id))
        XCTAssertFalse(store.moveSidebarEntry(a.id, relativeTo: b.id, placement: .before))
        XCTAssertFalse(store.moveSidebarEntry(b.id, relativeTo: a.id, placement: .after))
        XCTAssertEqual(store.sidebarEntryOrder, before)

        // 同桶（未置顶的 home / a）仍可拖。
        XCTAssertTrue(store.moveSidebarEntry(home.id, relativeTo: a.id, placement: .after))
        let order = store.sidebarEntryOrder
        let homeIdx = try XCTUnwrap(order.firstIndex(of: home.id))
        let aIdx = try XCTUnwrap(order.firstIndex(of: a.id))
        XCTAssertLessThan(aIdx, homeIdx)

        // 置顶条目不能拖到未置顶区末尾。
        XCTAssertFalse(store.canMoveSidebarEntryToEnd(b.id))
    }

    // MARK: - 虚拟工作区成员

    func testVirtualGroupMemberRelativeReorderAndEnd() throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let c = addWorkspace(store, "c")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .blue, workspaceIds: [a.id, b.id, c.id])
        )
        func memberIds() throws -> [UUID] {
            try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupId }).workspaceIds
        }
        XCTAssertEqual(try memberIds(), [a.id, b.id, c.id])

        XCTAssertTrue(store.moveWorkspace(inVirtualWorkspace: groupId, movingId: a.id, relativeTo: c.id, placement: .after))
        XCTAssertEqual(try memberIds(), [b.id, c.id, a.id])

        XCTAssertTrue(store.moveWorkspace(inVirtualWorkspace: groupId, movingId: a.id, relativeTo: b.id, placement: .before))
        XCTAssertEqual(try memberIds(), [a.id, b.id, c.id])

        XCTAssertTrue(store.moveWorkspaceToEnd(inVirtualWorkspace: groupId, movingId: b.id))
        XCTAssertEqual(try memberIds(), [a.id, c.id, b.id])
        XCTAssertFalse(store.moveWorkspaceToEnd(inVirtualWorkspace: groupId, movingId: b.id))

        // 置顶成员不能跨桶拖动。
        store.setPinned(true, for: c)
        XCTAssertFalse(store.canReorderWorkspace(inVirtualWorkspace: groupId, movingId: a.id, onto: c.id))
        XCTAssertFalse(store.moveWorkspace(inVirtualWorkspace: groupId, movingId: c.id, relativeTo: b.id, placement: .after))
        XCTAssertEqual(try memberIds(), [a.id, c.id, b.id])
    }

    // MARK: - 任务手动排序

    private func addTasks(_ store: WorkspaceStore, _ ws: Workspace, count: Int) -> [UUID] {
        var ids: [UUID] = ws.taskRows.filter { !$0.isSide }.map(\.id)
        while ids.count < count {
            let session = store.addTab(in: ws, template: .terminal)
            ids.append(session.id)
        }
        return ids
    }

    func testTaskReorderRelativeAndToEndSwitchesSortToManual() throws {
        let store = makeTestStore()
        let ws = addWorkspace(store, "tasks")
        let ids = addTasks(store, ws, count: 4)
        XCTAssertEqual(ws.taskRows.map(\.id), ids)
        XCTAssertNotEqual(store.sidebarSortKey, .manual)

        // 拖到目标之后。
        XCTAssertTrue(store.moveSidebarTask(ids[0], relativeTo: ids[2], placement: .after, in: ws))
        XCTAssertEqual(store.sidebarSortKey, .manual, "手动拖拽自动切到手动排序，落位不再被日期排序弹回")
        XCTAssertEqual(store.manualTaskOrder(for: ws), [ids[1], ids[2], ids[0], ids[3]])
        XCTAssertEqual(store.orderTasksManually(ws.taskRows, in: ws).map(\.id), [ids[1], ids[2], ids[0], ids[3]])

        // 拖到目标之前。
        XCTAssertTrue(store.moveSidebarTask(ids[3], relativeTo: ids[1], placement: .before, in: ws))
        XCTAssertEqual(store.manualTaskOrder(for: ws), [ids[3], ids[1], ids[2], ids[0]])

        // 拖到末尾。
        XCTAssertTrue(store.canMoveSidebarTaskToEnd(ids[3], in: ws))
        XCTAssertFalse(store.canMoveSidebarTaskToEnd(ids[0], in: ws))
        XCTAssertTrue(store.moveSidebarTaskToEnd(ids[3], in: ws))
        XCTAssertEqual(store.manualTaskOrder(for: ws), [ids[1], ids[2], ids[0], ids[3]])
        XCTAssertFalse(store.moveSidebarTaskToEnd(ids[3], in: ws))

        // 自己拖到自己拒绝。
        XCTAssertFalse(store.moveSidebarTask(ids[1], relativeTo: ids[1], placement: .after, in: ws))
        XCTAssertEqual(store.manualTaskOrder(for: ws), [ids[1], ids[2], ids[0], ids[3]])
    }

    func testTaskReorderRefusesCrossPinBucket() throws {
        let store = makeTestStore()
        let ws = addWorkspace(store, "pinned")
        let ids = addTasks(store, ws, count: 3)
        store.setPinned(true, for: ws.taskRows.first { $0.id == ids[2] }!.session)

        XCTAssertFalse(store.canReorderSidebarTask(ids[0], onto: ids[2], in: ws))
        XCTAssertFalse(store.moveSidebarTask(ids[0], relativeTo: ids[2], placement: .before, in: ws))
        XCTAssertFalse(store.moveSidebarTask(ids[2], relativeTo: ids[0], placement: .after, in: ws))
        // 手动顺序里置顶任务始终排在前面。
        let order = store.manualTaskOrder(for: ws)
        XCTAssertEqual(order.first, ids[2])
    }

    func testSideTaskReorderStaysWithinParent() throws {
        let store = makeTestStore()
        let ws = addWorkspace(store, "sides")
        let firstPane = try XCTUnwrap(ws.root.firstPane)
        let main = try XCTUnwrap(firstPane.activeTab)
        let sidePane = try XCTUnwrap(store.splitPane(firstPane, orientation: .horizontal, in: ws))
        let side = try XCTUnwrap(sidePane.activeTab)
        XCTAssertEqual(side.parentId, main.id)

        let other = store.addTab(in: ws, template: .terminal)

        // 主子任务与主任务之间不可互拖。
        XCTAssertFalse(store.canReorderSidebarTask(side.id, onto: main.id, in: ws))
        XCTAssertFalse(store.canReorderSidebarTask(side.id, onto: other.id, in: ws))
        XCTAssertFalse(store.canReorderSidebarTask(main.id, onto: side.id, in: ws))

        // 子任务拖到末尾只在自己兄弟组内移动（仍是唯一子任务 → no-op）。
        XCTAssertFalse(store.canMoveSidebarTaskToEnd(side.id, in: ws))

        // 主任务拖到末尾不会插到子任务之后。
        XCTAssertTrue(store.moveSidebarTaskToEnd(main.id, in: ws))
        let order = store.manualTaskOrder(for: ws)
        let mainIdx = try XCTUnwrap(order.firstIndex(of: main.id))
        let sideIdx = try XCTUnwrap(order.firstIndex(of: side.id))
        XCTAssertEqual(sideIdx, mainIdx + 1, "子任务跟随父任务")
    }

    func testTaskManualOrderPersistsAcrossRestore() throws {
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        let ws = addWorkspace(store, "persist")
        let ids = addTasks(store, ws, count: 3)

        XCTAssertTrue(store.moveSidebarTaskToEnd(ids[0], in: ws))
        let expected = store.manualTaskOrder(for: ws)
        XCTAssertEqual(expected, [ids[1], ids[2], ids[0]])

        store.flushPersistence()
        let saved = try XCTUnwrap(persistence.saved)
        XCTAssertEqual(saved.sidebarTaskOrder?[ws.id.uuidString], expected)
        XCTAssertEqual(saved.sidebarSortKey, SidebarSortKey.manual.rawValue)

        let reloaded = makeTestStore(persistence: InMemoryPersistence(initial: saved))
        XCTAssertEqual(reloaded.sidebarTaskOrder[ws.id], expected)
        XCTAssertEqual(reloaded.sidebarSortKey, .manual)
    }

    func testRestoreDropsDeadTaskIDsFromManualOrder() throws {
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        let ws = addWorkspace(store, "dead-ids")
        let ids = addTasks(store, ws, count: 2)
        XCTAssertTrue(store.moveSidebarTask(ids[1], relativeTo: ids[0], placement: .before, in: ws))
        store.flushPersistence()
        var saved = try XCTUnwrap(persistence.saved)
        let ghost = UUID()
        saved.sidebarTaskOrder = [ws.id.uuidString: [ghost, ids[1], ids[0]]]

        let reloaded = makeTestStore(persistence: InMemoryPersistence(initial: saved))
        XCTAssertEqual(reloaded.sidebarTaskOrder[ws.id], [ids[1], ids[0]], "不存在的任务 id 在恢复时被丢弃")
    }
}
