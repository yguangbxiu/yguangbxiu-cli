import Foundation
import XCTest
@testable import YgbxKit

@MainActor
final class VirtualWorkspaceTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUp() {
        super.setUp()
        root = URL(fileURLWithPath: "/tmp/virtual-workspace-tests-\(UUID().uuidString)")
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

    private func addWorkspace(
        _ store: WorkspaceStore,
        _ name: String,
        template: AgentTemplate = .terminal
    ) -> Workspace {
        store.addWorkspace(workingDirectory: dir(name), template: template)
    }

    // MARK: - 1. 归属互斥

    func testAssignmentIsMutuallyExclusiveAndIdempotent() throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let c = addWorkspace(store, "c")

        let groupA = try XCTUnwrap(
            store.createVirtualWorkspace(name: "A", color: .violet, workspaceIds: [a.id, c.id])
        )
        let groupB = try XCTUnwrap(
            store.createVirtualWorkspace(name: "B", color: .blue, workspaceIds: [b.id])
        )

        store.assignWorkspaces([a.id, a.id], to: groupB)

        let updatedA = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupA })
        let updatedB = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupB })
        XCTAssertEqual(updatedA.workspaceIds, [c.id], "A 只剩未移动的 c")
        XCTAssertEqual(updatedB.workspaceIds, [b.id, a.id], "重复 id 去重且保留收纳顺序")
        XCTAssertEqual(store.ownerVirtualWorkspace(for: a.id)?.id, groupB)
        XCTAssertEqual(store.ownerVirtualWorkspace(for: c.id)?.id, groupA)

        // 再次分配到同一组：不产生重复、不改变顺序。
        store.assignWorkspaces([a.id], to: groupB)
        XCTAssertEqual(
            store.virtualWorkspaces.first { $0.id == groupB }?.workspaceIds,
            [b.id, a.id]
        )
        XCTAssertEqual(
            store.virtualWorkspaces.first { $0.id == groupB }?.workspaceIds.filter { $0 == a.id }.count,
            1
        )

        // worktree 随父行显示，不可单独收纳。
        let worktree = store.addWorkspace(
            workingDirectory: dir("wt"),
            worktreeParent: a,
            worktreeBranch: "feat"
        )
        store.assignWorkspaces([worktree.id], to: groupA)
        XCTAssertNil(store.ownerVirtualWorkspace(for: worktree.id))
        XCTAssertFalse(store.virtualWorkspaces.flatMap(\.workspaceIds).contains(worktree.id))

        // 把 A 的最后一个项目移走后，空组自动清理。
        store.assignWorkspaces([c.id], to: groupB)
        XCTAssertFalse(store.virtualWorkspaces.contains { $0.id == groupA })
        XCTAssertEqual(store.ownerVirtualWorkspace(for: c.id)?.id, groupB)
    }

    // MARK: - 2. 持久化往返

    func testPersistenceRoundTripAndLegacyCompatibility() throws {
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let c = addWorkspace(store, "c")

        let g1 = try XCTUnwrap(
            store.createVirtualWorkspace(name: "First", color: .blue, workspaceIds: [c.id, a.id])
        )
        let g2 = try XCTUnwrap(
            store.createVirtualWorkspace(name: "Second", color: .green, workspaceIds: [b.id])
        )
        // 默认折叠 true → 切换为展开 false，往返必须保留。
        store.toggleVirtualWorkspaceCollapsed(g1)
        store.flushPersistence()

        let saved = try XCTUnwrap(persistence.saved)
        let persisted = try XCTUnwrap(saved.virtualWorkspaces)
        let sortedIds = [g1, g2].sorted { $0.uuidString < $1.uuidString }
        XCTAssertEqual(persisted.map(\.id), sortedIds, "写盘时分组按 id.uuidString 排序")

        let savedFirst = try XCTUnwrap(persisted.first { $0.id == g1 })
        XCTAssertEqual(savedFirst.name, "First")
        XCTAssertEqual(savedFirst.color, "blue")
        XCTAssertEqual(savedFirst.collapsed, false)
        XCTAssertEqual(savedFirst.workspaceIds, [c.id, a.id], "组内顺序按用户收纳先后，不排序")

        // 重新加载：保留分组顺序、组内顺序、名称、颜色、折叠态。
        let reloaded = makeTestStore(persistence: InMemoryPersistence(initial: saved))
        XCTAssertEqual(reloaded.virtualWorkspaces.map(\.id), sortedIds)
        let restoredFirst = try XCTUnwrap(reloaded.virtualWorkspaces.first { $0.id == g1 })
        XCTAssertEqual(restoredFirst.name, "First")
        XCTAssertEqual(restoredFirst.color, .blue)
        XCTAssertEqual(restoredFirst.collapsed, false)
        XCTAssertEqual(restoredFirst.workspaceIds, [c.id, a.id])
        let restoredSecond = try XCTUnwrap(reloaded.virtualWorkspaces.first { $0.id == g2 })
        XCTAssertEqual(restoredSecond.name, "Second")
        XCTAssertEqual(restoredSecond.color, .green)
        XCTAssertEqual(restoredSecond.collapsed, true)
        XCTAssertEqual(restoredSecond.workspaceIds, [b.id])

        // 未使用该功能时不写 virtualWorkspaces 键；旧 state.json 仍可解码。
        let emptyPersistence = InMemoryPersistence()
        let fresh = makeTestStore(persistence: emptyPersistence)
        fresh.flushPersistence()
        let freshSaved = try XCTUnwrap(emptyPersistence.saved)
        XCTAssertNil(freshSaved.virtualWorkspaces)
        let data = try JSONEncoder().encode(freshSaved)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["virtualWorkspaces"], "空虚拟工作区不得写出该键")

        var legacyObject = object
        legacyObject.removeValue(forKey: "virtualWorkspaces")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
        let legacy = try JSONDecoder().decode(PersistedState.self, from: legacyData)
        XCTAssertNil(legacy.virtualWorkspaces, "旧 state.json 解码不受影响")
    }

    // MARK: - 3. 恢复清理

    func testRestoreCleanupDropsDanglingDuplicatesEmptyAndRepairsFields() throws {
        let seedPersistence = InMemoryPersistence()
        let seed = makeTestStore(persistence: seedPersistence)
        let a = addWorkspace(seed, "a")
        let b = addWorkspace(seed, "b")
        seed.flushPersistence()

        var state = try XCTUnwrap(seedPersistence.saved)
        let keptGroupId = UUID()
        state.virtualWorkspaces = [
            // 空名称 + 非法颜色 + 重复 workspaceId + 悬挂 id
            PersistedVirtualWorkspace(
                id: keptGroupId,
                name: "   ",
                color: "neon",
                collapsed: nil,
                workspaceIds: [a.id, a.id, UUID(), b.id]
            ),
            // 唯一分组 id，但 a 已被第一组先到先得 → 清空后丢弃
            PersistedVirtualWorkspace(
                id: UUID(),
                name: "Empty after dedupe",
                color: "blue",
                collapsed: false,
                workspaceIds: [a.id]
            ),
            // 重复分组 id → 丢弃
            PersistedVirtualWorkspace(
                id: keptGroupId,
                name: "Duplicate group id",
                color: "green",
                collapsed: false,
                workspaceIds: [b.id]
            ),
        ]

        let store = makeTestStore(persistence: InMemoryPersistence(initial: state))
        XCTAssertEqual(store.virtualWorkspaces.count, 1)
        let group = try XCTUnwrap(store.virtualWorkspaces.first)
        XCTAssertEqual(group.id, keptGroupId)
        XCTAssertEqual(group.name, YgbxTestCopy.localized("Virtual Workspace"), "空名称回退默认名")
        XCTAssertEqual(group.color, .violet, "非法颜色降级 violet")
        XCTAssertEqual(group.collapsed, true, "nil collapsed 降级 true")
        XCTAssertEqual(group.workspaceIds, [a.id, b.id], "保留先到先得且去除重复/悬挂 id")
        XCTAssertTrue(store.workspaces.contains { $0.id == a.id })
        XCTAssertTrue(store.workspaces.contains { $0.id == b.id })
    }

    // MARK: - 4. 关闭 / 撤销关闭

    func testClosingOwnedWorkspaceDropsMembershipAndUndoRestoresIt() throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "a")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .orange, workspaceIds: [a.id])
        )
        store.toggleVirtualWorkspaceCollapsed(groupId)
        XCTAssertEqual(store.virtualWorkspaces.first?.collapsed, false)

        store.requestCloseWorkspace(a)

        XCTAssertFalse(store.workspaces.contains { $0.id == a.id })
        XCTAssertTrue(store.virtualWorkspaces.isEmpty, "关闭后归属移除，空组一起清理")
        XCTAssertNotNil(store.pendingCloseUndo)

        let restored = try XCTUnwrap(store.undoCloseWorkspace())
        XCTAssertEqual(restored.id, a.id)
        let restoredGroup = try XCTUnwrap(store.virtualWorkspaces.first)
        XCTAssertEqual(restoredGroup.id, groupId)
        XCTAssertEqual(restoredGroup.name, "G")
        XCTAssertEqual(restoredGroup.color, .orange)
        XCTAssertEqual(restoredGroup.collapsed, false)
        XCTAssertEqual(restoredGroup.workspaceIds, [a.id], "撤销关闭连同归属一起恢复")
        XCTAssertEqual(store.ownerVirtualWorkspace(for: a.id)?.id, groupId)
    }

    func testClosingOneMemberKeepsGroupAndUndoRestoresWorkspaceOrder() throws {
        let store = makeTestStore()
        let home = try XCTUnwrap(store.workspaces.first)
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .violet, workspaceIds: [a.id, b.id])
        )
        let orderBefore = store.sidebarEntryOrder
        XCTAssertEqual(orderBefore, [home.id, a.id, b.id, groupId])

        store.requestCloseWorkspace(a)
        let remainingGroup = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupId })
        XCTAssertEqual(remainingGroup.workspaceIds, [b.id], "组还在，只移掉被关闭的 a")
        XCTAssertFalse(store.sidebarEntryOrder.contains(a.id))
        XCTAssertTrue(store.sidebarEntryOrder.contains(groupId))

        XCTAssertNotNil(store.undoCloseWorkspace())
        XCTAssertEqual(store.sidebarEntryOrder, orderBefore, "撤销关闭恢复共享文件夹顺序")
        XCTAssertEqual(store.virtualWorkspaces.first { $0.id == groupId }?.workspaceIds, [a.id, b.id])

        // 之后把 a 单独拆出：仍回到它原来的相对位置，而不是追加到末尾。
        store.moveOutWorkspace(a.id)
        XCTAssertEqual(store.projectGroups().ordered.map(\.id), [home.id, a.id, groupId])
    }

    // MARK: - 5. 移出 / 解散

    func testMoveOutAndDissolveKeepWorkspacesSessionsAndArchives() throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let archivedSession = try XCTUnwrap(b.taskRows.first?.session)
        archivedSession.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(archivedSession, in: b))

        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .violet, workspaceIds: [a.id, b.id])
        )
        store.activateWorkspace(a)

        let workspaceIds = store.workspaces.map(\.id)
        let tabIds = store.workspaces.flatMap { $0.root.allPanes.flatMap(\.tabs) }.map(\.id)
        let archiveCount = store.closedWorkspaceArchives.count

        // 移出：只改分组，不改激活、项目、会话与归档。
        store.moveOutWorkspace(a.id)
        XCTAssertEqual(store.workspaces.map(\.id), workspaceIds)
        XCTAssertEqual(store.workspaces.flatMap { $0.root.allPanes.flatMap(\.tabs) }.map(\.id), tabIds)
        XCTAssertEqual(store.closedWorkspaceArchives.count, archiveCount)
        XCTAssertEqual(store.activeWorkspaceId, a.id)
        XCTAssertNil(store.ownerVirtualWorkspace(for: a.id))
        let remaining = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupId })
        XCTAssertEqual(remaining.workspaceIds, [b.id])

        // 移出最后一个成员后空组自动清理。
        store.moveOutWorkspace(b.id)
        XCTAssertTrue(store.virtualWorkspaces.isEmpty)

        // 解散：只删分组对象，所有项目与会话保留。
        let group2 = try XCTUnwrap(
            store.createVirtualWorkspace(name: "D", color: .blue, workspaceIds: [a.id, b.id])
        )
        store.dissolveVirtualWorkspace(group2)
        XCTAssertTrue(store.virtualWorkspaces.isEmpty)
        XCTAssertEqual(store.workspaces.map(\.id), workspaceIds)
        XCTAssertEqual(store.workspaces.flatMap { $0.root.allPanes.flatMap(\.tabs) }.map(\.id), tabIds)
        XCTAssertEqual(store.closedWorkspaceArchives.count, archiveCount)
        XCTAssertEqual(b.archivedTasks.count, 1, "归档记录随项目保留")
    }

    // MARK: - 6. 聚合状态

    func testAggregatePriorityAndEmptyGroupIdle() throws {
        let store = makeTestStore()

        let attention = addWorkspace(store, "attention", template: .claudeCode)
        try XCTUnwrap(attention.taskRows.first?.session).activityState = .attention

        let failure = addWorkspace(store, "failure", template: .claudeCode)
        try XCTUnwrap(failure.taskRows.first?.session).lastCommandExit = 42

        let running = addWorkspace(store, "running", template: .claudeCode)
        try XCTUnwrap(running.taskRows.first?.session).activityState = .running

        let unread = addWorkspace(store, "unread", template: .claudeCode)
        try XCTUnwrap(unread.taskRows.first?.session).unseenResultCount = 2

        let done = addWorkspace(store, "done", template: .claudeCode)
        try XCTUnwrap(done.taskRows.first?.session).lastTurnCompletedAt = Date()

        let idle = addWorkspace(store, "idle", template: .claudeCode)

        func aggregate(_ list: [Workspace]) -> VirtualWorkspaceAggregate {
            VirtualWorkspaceRules.aggregate(for: list)
        }

        XCTAssertEqual(aggregate([attention, failure, running, unread, done]).flowKind, .attention)
        XCTAssertEqual(aggregate([failure, running, unread, done]).flowKind, .failure)
        XCTAssertEqual(aggregate([running, unread, done]).flowKind, .running)
        XCTAssertEqual(aggregate([unread, done]).flowKind, .unread)
        XCTAssertEqual(aggregate([done, idle]).flowKind, .done)
        XCTAssertNil(aggregate([idle]).flowKind)

        let empty = aggregate([])
        XCTAssertNil(empty.flowKind, "空组 idle")
        XCTAssertEqual(empty.summaryText, YgbxTestCopy.localized("All idle"))

        let emptyGroup = VirtualWorkspace(id: UUID(), name: "Empty", workspaceIds: [])
        XCTAssertNil(
            VirtualWorkspaceRules.aggregate(for: emptyGroup, in: store.workspaces).flowKind,
            "无成员分组 idle"
        )

        let mixed = aggregate([attention, running])
        XCTAssertEqual(
            mixed.summaryText,
            YgbxTestCopy.localized("Contains %d needs-you · %d running", 1, 1)
        )
    }

    // MARK: - 7. 搜索自动展开

    func testSearchAutoExpandsWithoutWritingCollapsed() throws {
        let store = makeTestStore()
        let qingqi = addWorkspace(store, "qingqi-extractor")
        let other = addWorkspace(store, "unrelated")
        let alpha = addWorkspace(store, "alpha-project")

        let groupA = try XCTUnwrap(
            store.createVirtualWorkspace(name: "A", color: .violet, workspaceIds: [qingqi.id, other.id])
        )
        let groupB = try XCTUnwrap(
            store.createVirtualWorkspace(name: "B", color: .blue, workspaceIds: [alpha.id])
        )
        store.toggleVirtualWorkspaceCollapsed(groupB)
        XCTAssertFalse(store.virtualWorkspaces.first { $0.id == groupB }?.collapsed ?? true)

        store.sidebarQuery = "qingqi"
        XCTAssertEqual(store.virtualWorkspaceSearchExpands(for: store.sidebarQuery), [groupA])
        XCTAssertTrue(
            store.virtualWorkspaces.first { $0.id == groupA }?.collapsed ?? false,
            "命中只临时展开，不把临时状态写回 collapsed"
        )
        let groupAModel = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupA })
        XCTAssertEqual(
            SidebarListRules.matchingWorkspaces(
                in: groupAModel,
                workspaces: store.workspaces,
                filter: .all,
                query: store.sidebarQuery
            ).map(\.id),
            [qingqi.id],
            "收窄时只列出命中项"
        )
        let groupBModel = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupB })
        XCTAssertTrue(
            SidebarListRules.matchingWorkspaces(
                in: groupBModel,
                workspaces: store.workspaces,
                filter: .all,
                query: store.sidebarQuery
            ).isEmpty,
            "无命中分组会被隐藏"
        )

        // 任务标题命中同样驱动自动展开。
        try XCTUnwrap(other.taskRows.first?.session).customTitle = "Unique Task Needle"
        store.sidebarQuery = "unique task needle"
        XCTAssertTrue(store.virtualWorkspaceSearchExpands(for: store.sidebarQuery).contains(groupA))

        // 清空搜索：临时展开撤销，持久化 collapsed 原样恢复。
        store.sidebarQuery = ""
        XCTAssertTrue(store.virtualWorkspaceSearchExpands(for: store.sidebarQuery).isEmpty)
        XCTAssertTrue(store.virtualWorkspaces.first { $0.id == groupA }?.collapsed ?? false)
        XCTAssertFalse(
            store.virtualWorkspaces.first { $0.id == groupB }?.collapsed ?? true,
            "原本展开的分组清空搜索后仍是展开"
        )
    }

    // MARK: - 8. 撤销快照

    func testUndoRestoresEveryChangeAndNewOfferReplacesOld() throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")

        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "Alpha", color: .blue, workspaceIds: [a.id])
        )
        XCTAssertNotNil(store.pendingVirtualWorkspaceUndo, "创建并收纳也走可撤销")
        store.commitPendingVirtualWorkspaceUndo()
        XCTAssertNil(store.pendingVirtualWorkspaceUndo)

        let base = store.virtualWorkspaces

        // 收纳
        store.assignWorkspaces([b.id], to: groupId)
        XCTAssertNotNil(store.pendingVirtualWorkspaceUndo)
        XCTAssertTrue(store.undoVirtualWorkspaceChange())
        XCTAssertEqual(store.virtualWorkspaces, base)

        // 移出
        store.moveOutWorkspace(a.id)
        XCTAssertNotEqual(store.virtualWorkspaces, base)
        XCTAssertTrue(store.undoVirtualWorkspaceChange())
        XCTAssertEqual(store.virtualWorkspaces, base)

        // 重命名
        XCTAssertTrue(store.renameVirtualWorkspace(groupId, to: "Beta"))
        XCTAssertNotEqual(store.virtualWorkspaces, base)
        XCTAssertTrue(store.undoVirtualWorkspaceChange())
        XCTAssertEqual(store.virtualWorkspaces, base)

        // 解散
        store.dissolveVirtualWorkspace(groupId)
        XCTAssertTrue(store.virtualWorkspaces.isEmpty)
        XCTAssertTrue(store.undoVirtualWorkspaceChange())
        XCTAssertEqual(store.virtualWorkspaces, base)

        // 新变更替换旧 offer：第二次撤销只回到第二次变更前。
        store.assignWorkspaces([b.id], to: groupId)
        XCTAssertTrue(store.renameVirtualWorkspace(groupId, to: "Gamma"))
        XCTAssertTrue(store.undoVirtualWorkspaceChange())
        let restored = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupId })
        XCTAssertEqual(restored.name, "Alpha")
        XCTAssertEqual(restored.workspaceIds, [a.id, b.id], "undo 回到重命名之前，而非更早的 base")
        XCTAssertNil(store.pendingVirtualWorkspaceUndo)
        XCTAssertFalse(store.undoVirtualWorkspaceChange(), "没有 offer 时撤销是 no-op")
    }

    func testUndoOfferExpiresAfterWindow() async throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "a")
        _ = store.createVirtualWorkspace(name: "G", color: .violet, workspaceIds: [a.id])
        XCTAssertNotNil(store.pendingVirtualWorkspaceUndo)
        XCTAssertEqual(WorkspaceStore.virtualWorkspaceUndoWindow, .seconds(5))

        try await Task.sleep(for: .milliseconds(5_400))
        XCTAssertNil(store.pendingVirtualWorkspaceUndo, "5 秒后撤销 offer 过期")
    }

    // MARK: - P1 智能收纳建议

    func testSmartSuggestionsOnlyListOldUnownedTopLevelProjects() throws {
        let store = makeTestStore()
        let now = Date()
        let oldDate = now.addingTimeInterval(-45 * 86_400)
        let recentDate = now.addingTimeInterval(-5 * 86_400)

        let old = addWorkspace(store, "old", template: .claudeCode)
        try XCTUnwrap(old.taskRows.first?.session).lastActivityAt = oldDate

        let recent = addWorkspace(store, "recent", template: .claudeCode)
        try XCTUnwrap(recent.taskRows.first?.session).lastActivityAt = recentDate

        let emptyOld = addWorkspace(store, "empty-old")
        emptyOld.createdAt = oldDate
        let emptyTask = try XCTUnwrap(emptyOld.taskRows.first?.session)
        emptyTask.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(emptyTask, in: emptyOld))
        XCTAssertTrue(emptyOld.taskRows.isEmpty)

        let ownedOld = addWorkspace(store, "owned-old", template: .claudeCode)
        try XCTUnwrap(ownedOld.taskRows.first?.session).lastActivityAt = oldDate
        _ = try XCTUnwrap(
            store.createVirtualWorkspace(name: "Existing", color: .violet, workspaceIds: [ownedOld.id])
        )

        let worktreeOld = store.addWorkspace(
            workingDirectory: dir("worktree-old"),
            worktreeParent: old,
            worktreeBranch: "feat"
        )
        try XCTUnwrap(worktreeOld.taskRows.first?.session).lastActivityAt = oldDate

        let suggestions = VirtualWorkspaceRules.suggestions(
            workspaces: store.workspaces,
            groups: store.virtualWorkspaces,
            now: now
        )
        XCTAssertEqual(Set(suggestions.map(\.id)), Set([old.id, emptyOld.id]))
        XCTAssertFalse(suggestions.contains { $0.id == recent.id })
        XCTAssertFalse(suggestions.contains { $0.id == ownedOld.id }, "已归属项目不在建议里")
        XCTAssertFalse(suggestions.contains { $0.id == worktreeOld.id }, "worktree 不可单独收纳")
        let oldSuggestion = try XCTUnwrap(suggestions.first { $0.id == old.id })
        XCTAssertEqual(oldSuggestion.idleDays, 45)
        let emptySuggestion = try XCTUnwrap(suggestions.first { $0.id == emptyOld.id })
        XCTAssertEqual(emptySuggestion.idleDays, 45, "无任务空文件夹按 createdAt 计算闲置天数")
    }

    // MARK: - 统一项目列表：混排 / 置顶 / 手动拖拽

    func testProjectListMixesVirtualWorkspaceWithFoldersAndSupportsPinAndManualReorder() throws {
        let store = makeTestStore()
        let home = try XCTUnwrap(store.workspaces.first)
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let c = addWorkspace(store, "c")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .blue, workspaceIds: [b.id])
        )

        // 全部项目 = 未归属的真实文件夹 + 虚拟工作区，同列按手动顺序混排；
        // 被收纳的 b 不再重复出现在根列表。
        var groups = store.projectGroups()
        XCTAssertEqual(groups.ordered.map(\.id), [home.id, a.id, c.id, groupId])
        XCTAssertTrue(groups.ordered.contains { $0.id == groupId && $0.virtualWorkspace != nil })
        XCTAssertFalse(groups.ordered.contains { $0.id == b.id })

        // 虚拟工作区可置顶到「已置顶」，与普通文件夹同一套分组。
        store.setPinned(true, forVirtualWorkspace: groupId)
        groups = store.projectGroups()
        XCTAssertEqual(groups.pinned.map(\.id), [groupId])
        XCTAssertEqual(groups.others.map(\.id), [home.id, a.id, c.id])
        XCTAssertTrue(store.virtualWorkspaces.first { $0.id == groupId }?.isPinned ?? false)

        // 手动拖拽混排：虚拟工作区与普通文件夹共用一个顺序，且 workspaces
        // 数组顺序跟着同步。
        // 初始 order = [home, a, b, c, group]；把 group 拖到 a 的槽位 → 紧随 home 之后。
        store.moveSidebarEntry(groupId, onto: a.id)
        XCTAssertEqual(store.sidebarEntryOrder, [home.id, groupId, a.id, b.id, c.id])
        // 再把普通文件夹 c 拖到 home 的槽位（跨过虚拟工作区）：向上移落在目标之前。
        store.moveSidebarEntry(c.id, onto: home.id)
        XCTAssertEqual(store.sidebarEntryOrder, [c.id, home.id, groupId, a.id, b.id])
        XCTAssertEqual(
            store.workspaces.map(\.id),
            [c.id, home.id, a.id, b.id],
            "workspaces 数组顺序与共享手动顺序中的真实文件夹保持一致"
        )

        // 组内文件夹顺序可独立拖拽，且成员文件夹仍保留正常数据。
        store.assignWorkspaces([a.id, c.id], to: groupId)
        XCTAssertEqual(store.virtualWorkspaces.first { $0.id == groupId }?.workspaceIds, [b.id, a.id, c.id])
        store.moveWorkspace(inVirtualWorkspace: groupId, movingId: c.id, onto: b.id)
        XCTAssertEqual(store.virtualWorkspaces.first { $0.id == groupId }?.workspaceIds, [c.id, b.id, a.id])
        XCTAssertNotNil(store.workspaces.first { $0.id == a.id })
    }

    func testVirtualWorkspaceMemberOrderStaysManualWhenMembersRun() throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "member-a")
        let b = addWorkspace(store, "member-b")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .blue, workspaceIds: [a.id, b.id])
        )
        func currentGroup() throws -> VirtualWorkspace {
            try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupId })
        }

        // 活动更新不改变组内顺序。
        b.taskRows[0].session.activityState = .running
        b.taskRows[0].session.runningSince = Date(timeIntervalSince1970: 500)
        b.taskRows[0].session.lastActivityAt = Date(timeIntervalSince1970: 900)
        XCTAssertEqual(try currentGroup().workspaceIds, [a.id, b.id])
        XCTAssertEqual(
            SidebarListRules.matchingWorkspaces(
                in: try currentGroup(),
                workspaces: store.workspaces,
                filter: .all,
                query: ""
            ).map(\.id),
            [a.id, b.id],
            "组内成员按手动顺序展示，不随任务活动重排"
        )

        // 组内拖拽后顺序落盘逻辑生效，后续活动也不能翻回去。
        store.moveWorkspace(inVirtualWorkspace: groupId, movingId: b.id, onto: a.id)
        XCTAssertEqual(try currentGroup().workspaceIds, [b.id, a.id])
        a.taskRows[0].session.activityState = .running
        a.taskRows[0].session.runningSince = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(
            SidebarListRules.matchingWorkspaces(
                in: try currentGroup(),
                workspaces: store.workspaces,
                filter: .all,
                query: ""
            ).map(\.id),
            [b.id, a.id]
        )
    }

    func testPinnedMemberFolderLeadsInsideVirtualWorkspace() throws {
        let store = makeTestStore()
        let a = addWorkspace(store, "member-a")
        let b = addWorkspace(store, "member-b")
        let c = addWorkspace(store, "member-c")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .blue, workspaceIds: [a.id, b.id, c.id])
        )
        func memberOrder(query: String = "") throws -> [UUID] {
            try SidebarListRules.matchingWorkspaces(
                in: try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupId }),
                workspaces: store.workspaces,
                filter: .all,
                query: query
            ).map(\.id)
        }
        XCTAssertEqual(try memberOrder(), [a.id, b.id, c.id])

        // 置顶组内成员：组内显示排到最前，持久化手动顺序不变，也不漏回根列表。
        store.setPinned(true, for: c)
        XCTAssertTrue(c.isPinned)
        XCTAssertEqual(try memberOrder(), [c.id, a.id, b.id], "置顶成员排在组内最前")
        XCTAssertEqual(
            store.virtualWorkspaces.first { $0.id == groupId }?.workspaceIds,
            [a.id, b.id, c.id],
            "置顶只影响显示顺序，不改写手动顺序"
        )
        XCTAssertFalse(
            store.projectGroups().ordered.contains { $0.id == c.id },
            "成员不因置顶漏到根列表"
        )

        // 多个置顶成员保持手动手位，搜索收窄后同样置顶优先。
        store.setPinned(true, for: b)
        XCTAssertEqual(try memberOrder(), [b.id, c.id, a.id])
        XCTAssertEqual(try memberOrder(query: "member-"), [b.id, c.id, a.id])

        // 取消置顶回到手动顺序的原位置。
        store.setPinned(false, for: c)
        XCTAssertEqual(try memberOrder(), [b.id, a.id, c.id])
    }

    func testVirtualWorkspacePinAndUnifiedOrderPersistAcrossRestore() throws {
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        let home = try XCTUnwrap(store.workspaces.first)
        let a = addWorkspace(store, "a")
        let b = addWorkspace(store, "b")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "G", color: .violet, workspaceIds: [a.id])
        )
        store.setPinned(true, forVirtualWorkspace: groupId)
        store.moveSidebarEntry(groupId, onto: home.id)
        let expectedOrder = store.sidebarEntryOrder
        XCTAssertEqual(expectedOrder.first, groupId)

        store.flushPersistence()
        let saved = try XCTUnwrap(persistence.saved)
        XCTAssertEqual(saved.sidebarFolderOrder, expectedOrder)
        XCTAssertEqual(saved.virtualWorkspaces?.first?.pinned, true)
        XCTAssertNotNil(saved.virtualWorkspaces?.first?.createdAt)

        let reloaded = makeTestStore(persistence: InMemoryPersistence(initial: saved))
        XCTAssertEqual(reloaded.sidebarEntryOrder, expectedOrder)
        XCTAssertEqual(reloaded.virtualWorkspaces.first?.isPinned, true)
        XCTAssertEqual(reloaded.virtualWorkspaces.first?.createdAt, saved.virtualWorkspaces?.first?.createdAt)
        let groups = reloaded.projectGroups()
        XCTAssertEqual(groups.pinned.map(\.id), [groupId])
        XCTAssertEqual(
            groups.others.map(\.id),
            [home.id, b.id],
            "成员 a 归属虚拟工作区，根列表只剩未归属的普通文件夹"
        )
    }

    func testUnifiedSearchKeepsAggregateFolderAndScopedMember() throws {
        let store = makeTestStore()
        let home = try XCTUnwrap(store.workspaces.first)
        let alpha = addWorkspace(store, "alpha-one")
        let beta = addWorkspace(store, "beta-two")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "Group", color: .green, workspaceIds: [alpha.id, beta.id])
        )

        store.sidebarQuery = "two"
        var groups = store.projectGroups()
        XCTAssertEqual(groups.ordered.map(\.id), [groupId], "命中成员时列表保留聚合文件夹，不把成员平铺到普通项目列表")
        XCTAssertEqual(
            SidebarListRules.matchingWorkspaces(
                in: try XCTUnwrap(store.virtualWorkspaces.first),
                workspaces: store.workspaces,
                filter: .all,
                query: "two"
            ).map(\.id),
            [beta.id]
        )

        // 当前文件夹范围搜索：成员在虚拟工作区内时，仍保留其所属聚合文件夹。
        store.sidebarSearchScope = .folder(beta.id)
        groups = store.projectGroups()
        XCTAssertEqual(groups.ordered.map(\.id), [groupId])
        let scopedHits = SidebarListRules.matchingWorkspaces(
            in: try XCTUnwrap(store.virtualWorkspaces.first),
            workspaces: store.workspaces,
            filter: .all,
            query: "two"
        ).filter { $0.id == store.sidebarSearchScope.folderId }
        XCTAssertEqual(scopedHits.map(\.id), [beta.id])

        // 范围落在不命中的成员上：聚合文件夹不应凭空出现。
        store.sidebarSearchScope = .folder(alpha.id)
        XCTAssertTrue(store.projectGroups().ordered.isEmpty)

        store.clearSidebarSearch()
        groups = store.projectGroups()
        XCTAssertEqual(groups.ordered.map(\.id), [home.id, groupId])
    }

    // MARK: - 9. 从磁盘加入未打开文件夹

    func testDiskFolderClassificationDedupesAndRejectsInvalidPaths() throws {
        let store = makeTestStore()
        let openDir = dir("open-folder")
        let open = addWorkspace(store, "open-folder")
        let fresh = dir("fresh-folder")
        let file = root.appendingPathComponent("not-a-folder.txt")
        try Data("x".utf8).write(to: file)

        let classified = VirtualWorkspaceDiskFolder.classify(
            [
                fresh.appendingPathComponent("..").appendingPathComponent("fresh-folder"),
                fresh,
                openDir.appendingPathComponent("."),
                file,
                root.appendingPathComponent("missing")
            ],
            workspaces: store.workspaces
        )
        XCTAssertEqual(classified.newURLs.map(\.path), [fresh.standardizedFileURL.path])
        XCTAssertEqual(classified.existingWorkspaceIds, [open.id])
        XCTAssertEqual(classified.invalidPaths.count, 2)
    }

    func testAddAndFileProjectsOpensAndFilesInOneCommit() throws {
        let store = makeTestStore()
        let active = addWorkspace(store, "active")
        XCTAssertEqual(store.active?.id, active.id)
        let existing = addWorkspace(store, "existing")
        let groupId = try XCTUnwrap(
            store.createVirtualWorkspace(name: "Bucket", color: .blue, workspaceIds: [existing.id])
        )
        let newA = dir("new-a")
        let newB = dir("new-b")
        let beforeCount = store.workspaces.count
        let initiallyActive = store.active?.id

        let ids = store.addAndFileProjects(
            urls: [newA, newB, dir("existing")],
            existingIds: [active.id],
            to: .group(groupId),
            activateOpened: false
        )
        XCTAssertEqual(ids.count, 4)
        XCTAssertEqual(store.workspaces.count, beforeCount + 2, "已在侧栏打开的目录只归属，不重复建行")
        XCTAssertEqual(store.active?.id, initiallyActive, "批量收纳不抢走当前终端")
        let group = try XCTUnwrap(store.virtualWorkspaces.first { $0.id == groupId })
        XCTAssertEqual(Set(group.workspaceIds), Set(ids))
        XCTAssertNotNil(store.pendingVirtualWorkspaceUndo)

        XCTAssertTrue(store.undoVirtualWorkspaceChange())
        XCTAssertEqual(store.workspaces.count, beforeCount + 2, "撤销归属不关闭新打开的文件夹")
        XCTAssertEqual(store.ownerVirtualWorkspace(for: existing.id)?.id, groupId)
        XCTAssertNil(store.ownerVirtualWorkspace(for: ids[0]))
    }

    func testAddAndFileProjectsNewDestinationAndPreflight() throws {
        let store = makeTestStore()
        let existing = addWorkspace(store, "existing")
        _ = try XCTUnwrap(
            store.createVirtualWorkspace(name: "Taken", color: .violet, workspaceIds: [existing.id])
        )
        XCTAssertNotNil(store.virtualWorkspaceDestinationError(.new(name: "Taken", color: .violet)))
        XCTAssertNotNil(store.virtualWorkspaceDestinationError(.new(name: "  ", color: .violet)))
        XCTAssertNotNil(store.virtualWorkspaceDestinationError(.group(UUID())))
        XCTAssertNil(store.virtualWorkspaceDestinationError(.root))

        let fresh = dir("fresh")
        let ids = store.addAndFileProjects(
            urls: [fresh],
            to: .new(name: "Fresh Group", color: .green),
            activateOpened: true
        )
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(
            store.active?.workingDirectory.standardizedFileURL.path,
            fresh.standardizedFileURL.path
        )
        let created = try XCTUnwrap(store.virtualWorkspaces.first { $0.name == "Fresh Group" })
        XCTAssertEqual(created.workspaceIds, ids)
        XCTAssertEqual(store.ownerVirtualWorkspace(for: existing.id)?.name, "Taken", "不相关分组保持不变")
    }

    func testAddAndFileProjectsToRootOnlyOpens() throws {
        let store = makeTestStore()
        let fresh = dir("root-folder")
        let ids = store.addAndFileProjects(urls: [fresh], to: .root, activateOpened: false)
        XCTAssertEqual(ids.count, 1)
        XCTAssertTrue(store.virtualWorkspaces.isEmpty)
        XCTAssertNil(store.pendingVirtualWorkspaceUndo)
    }

    // MARK: - 10. 统一「添加 / 收纳项目」清单与原子提交

    func testProjectIntentRulesStageDedupeAndDowngrade() throws {
        let store = makeTestStore()
        let opened = addWorkspace(store, "opened")
        let fresh = dir("fresh-disk")
        let newFolder = AddProjectModel.checkName("scratch", in: root)
        let clone = AddProjectModel.CloneRequest(
            url: "https://example.com/org/repo.git",
            parent: root,
            directoryName: "repo"
        )

        let diskBatch = ProjectIntentRules.stageDiskURLs(
            [fresh, dir("opened"), fresh, root.appendingPathComponent("not-a-dir.txt")],
            staged: [],
            workspaces: store.workspaces
        )
        XCTAssertEqual(diskBatch.items.count, 2)
        XCTAssertEqual(diskBatch.items.first?.kind, .open)
        XCTAssertEqual(diskBatch.items.last?.kind, .assign)
        XCTAssertEqual(diskBatch.items.last?.workspaceId, opened.id)
        XCTAssertEqual(diskBatch.invalid, 1)
        XCTAssertEqual(diskBatch.duplicate, 1)
        XCTAssertEqual(diskBatch.downgraded, 1)

        var staged = diskBatch.items
        let create = ProjectIntentRules.makeNewFolder(newFolder)
        XCTAssertFalse(ProjectIntentRules.stage(create, staged: staged, workspaces: store.workspaces).duplicate)
        staged.append(create)
        XCTAssertTrue(ProjectIntentRules.stage(create, staged: staged, workspaces: store.workspaces).duplicate)

        let cloneItem = ProjectIntentRules.makeClone(clone)
        staged.append(cloneItem)
        let ssh = ProjectIntentRules.makeSSH(host: "dev@prod-01", displayName: nil)
        XCTAssertFalse(ProjectIntentRules.stage(ssh, staged: staged, workspaces: store.workspaces).duplicate)
        staged.append(ssh)

        let counts = ProjectIntentRules.counts(staged)
        XCTAssertEqual(counts[.open], 1)
        XCTAssertEqual(counts[.assign], 1)
        XCTAssertEqual(counts[.create], 1)
        XCTAssertEqual(counts[.clone], 1)
        XCTAssertEqual(counts[.ssh], 1)
        XCTAssertFalse(ProjectIntentRules.summary(staged).isEmpty)
    }

    func testCommitProjectIntentMixesAllSourcesWithOneUndo() throws {
        let store = makeTestStore()
        let existing = addWorkspace(store, "existing")
        let diskDir = dir("disk-project")
        let createdDir = dir("created-project")
        let clonedDir = dir("cloned-project")
        let beforeCount = store.workspaces.count

        let ids = store.commitProjectIntent(
            urls: [diskDir, createdDir, clonedDir],
            existingIds: [existing.id],
            sshHosts: [(host: "dev@staging", customTitle: "Staging")],
            to: .new(name: "Mixed", color: .orange),
            activateOpened: false
        )
        XCTAssertEqual(ids.count, 5)
        XCTAssertEqual(store.workspaces.count, beforeCount + 4)
        let sshWorkspace = try XCTUnwrap(store.workspaces.first { $0.sshRemoteHost == "dev@staging" })
        XCTAssertEqual(sshWorkspace.customTitle, "Staging")
        let group = try XCTUnwrap(store.virtualWorkspaces.first { $0.name == "Mixed" })
        XCTAssertEqual(Set(group.workspaceIds), Set(ids))
        XCTAssertEqual(store.resolvedDestination(.new(name: "Mixed", color: .orange)), .group(group.id))
        XCTAssertNotNil(store.pendingVirtualWorkspaceUndo)

        XCTAssertTrue(store.undoVirtualWorkspaceChange())
        XCTAssertEqual(store.workspaces.count, beforeCount + 4, "撤销只回退归属，不关闭新打开的项目")
        XCTAssertTrue(store.virtualWorkspaces.isEmpty)
        XCTAssertNil(store.ownerVirtualWorkspace(for: existing.id))
    }

    func testCommitProjectIntentCreatesStagedNewFolders() throws {
        let store = makeTestStore()
        let existing = addWorkspace(store, "existing")
        let newFolder = AddProjectModel.checkName("staged-new", in: root)
        XCTAssertTrue(newFolder.isValid)
        XCTAssertFalse(FileManager.default.fileExists(atPath: newFolder.destination.path))

        let ids = store.commitProjectIntent(
            urls: [],
            createURLs: [newFolder.destination],
            existingIds: [existing.id],
            to: .new(name: "New Folder Group", color: .blue),
            activateOpened: false
        )
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: newFolder.destination.path),
            "提交时创建「新建文件夹」来源的目录"
        )
        let workspace = try XCTUnwrap(store.workspaces.first { $0.id == ids[0] })
        XCTAssertEqual(
            workspace.rootDirectory.standardizedFileURL.path,
            newFolder.destination.standardizedFileURL.path
        )
        let group = try XCTUnwrap(store.virtualWorkspaces.first { $0.name == "New Folder Group" })
        XCTAssertEqual(Set(group.workspaceIds), Set(ids))
    }
}
