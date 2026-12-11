import XCTest
@testable import YgbxKit

/// 侧栏搜索的两个范围（全部 / 当前文件夹）以及 Enter 的去向。
///
/// 这一层要钉住的是「范围不会撒谎」：切到当前文件夹只留下那一个文件夹，
/// 换文件夹就把搜索收掉，会话维度没有"当前文件夹"可言。
@MainActor
final class SidebarSearchTests: XCTestCase {
    private let alpha = URL(fileURLWithPath: "/tmp/sidebar-search-alpha")
    private let beta = URL(fileURLWithPath: "/tmp/sidebar-search-beta")
    private let child = URL(fileURLWithPath: "/tmp/sidebar-search-child")

    override func setUp() {
        super.setUp()
        for url in [alpha, beta, child] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func groups(_ store: WorkspaceStore, scope: SidebarSearchScope) -> [Workspace] {
        SidebarListRules.folderGroups(
            workspaces: store.workspaces,
            sort: store.sidebarSort,
            filter: store.sidebarFilter,
            query: store.sidebarQuery,
            scope: scope
        ).ordered
    }

    // MARK: - 范围

    func testScopedSearchKeepsItsFolderEvenWhenTheFolderNameMisses() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        let a = store.addWorkspace(workingDirectory: alpha)
        let b = store.addWorkspace(workingDirectory: beta)
        a.taskRows[0].session.customTitle = "修侧栏折叠"

        store.sidebarQuery = "修侧栏折叠"

        let scoped = groups(store, scope: .folder(a.id))
        XCTAssertEqual(scoped.map(\.id), [a.id], "当前文件夹即使名字不命中也要在屏幕上，否则搜索框里的词无处可落")

        let global = groups(store, scope: .all)
        XCTAssertTrue(global.contains { $0.id == a.id })
        XCTAssertFalse(global.contains { $0.id == b.id }, "b 没有命中任何任务，全局范围下应该消失")
    }

    func testScopedSearchHidesFoldersOutsideTheScope() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        let a = store.addWorkspace(workingDirectory: alpha)
        let b = store.addWorkspace(workingDirectory: beta)
        b.taskRows[0].session.customTitle = "beta 的任务"
        store.sidebarQuery = "beta 的任务"

        XCTAssertTrue(groups(store, scope: .folder(a.id)).isEmpty, "词只在 b 命中，当前文件夹范围下一条都不该有")
        XCTAssertTrue(groups(store, scope: .all).contains { $0.id == b.id })
    }

    func testScopedSearchLeavesTheTreeAloneUntilSomethingIsTyped() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        let a = store.addWorkspace(workingDirectory: alpha)
        _ = store.addWorkspace(workingDirectory: beta)
        store.sidebarQuery = ""

        let scoped = groups(store, scope: .folder(a.id))

        XCTAssertEqual(scoped.map(\.id), store.workspaces.map(\.id), "按 ⌘F 还没打字时不该先把整棵树收成一个文件夹")
    }

    // MARK: - 收范围

    func testSwitchingFoldersEndsAScopedSearch() {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: alpha)
        let b = store.addWorkspace(workingDirectory: beta)
        // `addWorkspace` activates what it just added, so b is the current one.
        store.activateWorkspace(b)
        store.sidebarQuery = "任意词"
        store.sidebarSearchScope = .folder(b.id)

        store.activateWorkspace(a)

        XCTAssertEqual(store.sidebarQuery, "", "旧范围在新文件夹里只会剩空白，词也一起收掉")
        XCTAssertEqual(store.sidebarSearchScope, .all)
    }

    func testConversationDimensionHasNoFolderScope() {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: alpha)
        store.sidebarSearchScope = .folder(a.id)

        store.setSidebarViewDimension(.conversation)

        XCTAssertEqual(store.sidebarSearchScope, .all, "会话是跨文件夹的平铺列表，没有\"当前文件夹\"")
    }

    // MARK: - 入口

    func testBeginSearchRevealsSidebarInProjectDimensionAndAsksForFocus() {
        let store = makeTestStore()
        store.setSidebarMode(.hidden)
        store.setSidebarViewDimension(.conversation)
        let request = store.sidebarSearchFocusRequest

        store.beginGlobalSearch()

        XCTAssertEqual(store.sidebarMode, .full)
        XCTAssertEqual(store.sidebarViewDimension, .project)
        XCTAssertEqual(store.sidebarSearchScope, .all)
        XCTAssertEqual(store.sidebarSearchFocusRequest, request + 1)
    }

    func testCurrentFolderSearchScopesToTheActiveFolder() {
        let store = makeTestStore()
        store.setSidebarMode(.full)
        let a = store.addWorkspace(workingDirectory: alpha)
        store.activateWorkspace(a)

        store.beginCurrentFolderSearch()

        XCTAssertEqual(store.sidebarSearchScope, .folder(a.id))
    }

    func testWorktreeScopesToItsSourceFolder() {
        let store = makeTestStore()
        let source = store.addWorkspace(workingDirectory: alpha)
        let worktree = store.addWorkspace(workingDirectory: child)
        worktree.worktreeParentId = source.id
        store.activateWorkspace(worktree)

        XCTAssertEqual(store.currentSearchFolderId, source.id, "worktree 没有自己的文件夹行，范围落到源项目")
    }

    // MARK: - 收窄时的父子行（这条语义不许漂）

    /// 一条主任务 + 一条命名的子任务，父子标题都能被单独命中。
    private func makeParentAndChild(_ store: WorkspaceStore) -> (workspace: Workspace, parent: TaskRow, child: TaskRow) {
        store.sidebarSortKey = .manual
        let workspace = store.addWorkspace(workingDirectory: alpha)
        let parent = workspace.taskRows[0]
        parent.session.customTitle = "父任务维度"
        store.addSideTask(to: parent.session, in: workspace)
        let child = workspace.taskRows.first { $0.session.parentId == parent.id }
        XCTAssertNotNil(child, "addSideTask 应该生成一条侧边任务")
        child?.session.customTitle = "子任务折叠"
        return (workspace, parent, child ?? parent)
    }

    func testNarrowingShowsOnlyTheParentWhenTheParentMatches() {
        let store = makeTestStore()
        let (workspace, parent, child) = makeParentAndChild(store)
        store.sidebarQuery = "维度"

        let rows = SidebarListRules.narrowedRows(
            in: workspace,
            sort: store.sidebarSort,
            filter: .all,
            query: "维度"
        )

        XCTAssertEqual(rows.map(\.id), [parent.id], "父命中、子没命中：只显示父，子不必出现")
        XCTAssertFalse(rows.contains { $0.id == child.id })
        XCTAssertEqual(store.sidebarSearchResultIds, [parent.id], "键盘也只在这条父任务上")
    }

    func testNarrowingKeepsTheParentAsContextWhenOnlyTheChildMatches() {
        let store = makeTestStore()
        let (workspace, parent, child) = makeParentAndChild(store)
        store.sidebarQuery = "折叠"

        let drawn = SidebarListRules.narrowedRows(
            in: workspace,
            sort: store.sidebarSort,
            filter: .all,
            query: "折叠"
        )
        XCTAssertEqual(drawn.map(\.id), [parent.id, child.id], "子命中：父作为上下文顺带画出来，子跟在后面")

        // 画出来 ≠ 能选中：上下文父行是脚手架，↑↓ 与 Enter 都不该停在它上面。
        XCTAssertEqual(store.sidebarSearchResultIds, [child.id], "光标只走真命中")
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, child.id, "输入即选中第一条真命中，而不是上面的父行")
    }

    func testCursorSkipsContextParentsWhenSiblingsAlsoMatch() {
        let store = makeTestStore()
        let (workspace, parent, child) = makeParentAndChild(store)
        // 父与子同时命中：两条都是真命中，光标依次走过两者。
        parent.session.customTitle = "父任务折叠"
        store.sidebarQuery = "折叠"

        XCTAssertEqual(store.sidebarSearchResultIds, [parent.id, child.id])
        store.moveSidebarSearchSelection(by: 1)
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, child.id)
    }

    // MARK: - 搜索光标

    /// Two matching rows in one folder, so ↑↓ has somewhere to go.
    private func makeTwoHits(_ store: WorkspaceStore) -> (workspace: Workspace, ids: [UUID]) {
        store.sidebarSortKey = .manual
        let workspace = store.addWorkspace(workingDirectory: alpha)
        workspace.taskRows[0].session.customTitle = "匹配甲"
        store.addMainTask(in: workspace)
        workspace.taskRows.first { $0.session.customTitle == nil }?.session.customTitle = "匹配乙"
        let ids = SidebarListRules.narrowedRows(
            in: workspace,
            sort: store.sidebarSort,
            filter: .all,
            query: "匹配"
        ).map(\.id)
        return (workspace, ids)
    }

    func testSearchCursorStartsAtTheFirstResultAndClampsAtBothEnds() {
        let store = makeTestStore()
        let (_, ids) = makeTwoHits(store)
        XCTAssertEqual(ids.count, 2, "两个任务都命中「匹配」")
        store.sidebarQuery = "匹配"

        XCTAssertEqual(store.sidebarSearchResultIds, ids)
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[0], "输入即选中第一项")

        store.moveSidebarSearchSelection(by: 1)
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[1])

        store.moveSidebarSearchSelection(by: 1)
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[1], "到底不环绕")

        store.moveSidebarSearchSelection(by: -1)
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[0])

        store.moveSidebarSearchSelection(by: -1)
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[0], "到顶不环绕")
    }

    func testSearchCursorFallsBackToTheFirstRowWhenItsRowLeavesTheResults() {
        let store = makeTestStore()
        let (workspace, ids) = makeTwoHits(store)
        store.sidebarQuery = "匹配"
        store.moveSidebarSearchSelection(by: 1)
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[1])

        // 更窄的词把光标那一行筛掉：光标不能凭空消失，落到新的第一行。
        workspace.taskRows.first { $0.id == ids[1] }?.session.customTitle = "匹配乙已改名"
        store.sidebarQuery = "匹配甲"
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[0])
    }

    func testEnterOpensTheRowUnderTheCursor() {
        let store = makeTestStore()
        let (workspace, ids) = makeTwoHits(store)
        store.sidebarQuery = "匹配"
        store.moveSidebarSearchSelection(by: 1)

        XCTAssertTrue(store.focusSidebarSearchSelection())
        XCTAssertEqual(workspace.activeSession?.id, ids[1], "Enter 打开光标那一行，不是第一条")
    }

    func testClicksMoveTheCursorOnlyWhileNarrowing() {
        let store = makeTestStore()
        let (_, ids) = makeTwoHits(store)

        store.selectSidebarSearchRow(ids[1])
        XCTAssertNil(store.resolvedSidebarSearchSelectionId, "没在搜索时点击不该留下光标")

        store.sidebarQuery = "匹配"
        store.selectSidebarSearchRow(ids[1])
        XCTAssertEqual(store.resolvedSidebarSearchSelectionId, ids[1])
    }

    func testCursorIgnoresHitsInFoldersOutsideTheScope() {
        let store = makeTestStore()
        let (workspace, _) = makeTwoHits(store)
        let other = store.addWorkspace(workingDirectory: beta)
        other.taskRows[0].session.customTitle = "匹配丙"

        store.sidebarQuery = "匹配"
        store.sidebarSearchScope = .folder(workspace.id)

        XCTAssertEqual(store.sidebarSearchResultIds.count, 2, "范围只留下当前文件夹")
        XCTAssertFalse(store.sidebarSearchResultIds.contains(other.taskRows[0].id))
    }

    // MARK: - Enter 指向

    func testFirstHitPrefersATaskAndFallsBackToTheFolder() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        let a = store.addWorkspace(workingDirectory: alpha)
        a.taskRows[0].session.customTitle = "部署脚本"

        let taskHit = SidebarListRules.firstSearchHit(
            workspaces: store.workspaces,
            sort: store.sidebarSort,
            filter: .all,
            query: "部署",
            scope: .all
        )
        XCTAssertEqual(taskHit?.workspace.id, a.id)
        XCTAssertEqual(taskHit?.row?.id, a.taskRows[0].id)

        let folderHit = SidebarListRules.firstSearchHit(
            workspaces: store.workspaces,
            sort: store.sidebarSort,
            filter: .all,
            query: "sidebar-search-alpha",
            scope: .all
        )
        XCTAssertEqual(folderHit?.workspace.id, a.id)
        XCTAssertNil(folderHit?.row, "只命中文件夹名时，Enter 意味着\"打开这个文件夹\"")
    }

    func testFirstHitHonoursTheScope() {
        let store = makeTestStore()
        store.sidebarSortKey = .manual
        let a = store.addWorkspace(workingDirectory: alpha)
        let b = store.addWorkspace(workingDirectory: beta)
        b.taskRows[0].session.customTitle = "只在 b 里"

        let scoped = SidebarListRules.firstSearchHit(
            workspaces: store.workspaces,
            sort: store.sidebarSort,
            filter: .all,
            query: "只在 b 里",
            scope: .folder(a.id)
        )
        XCTAssertNil(scoped, "当前文件夹范围下，Enter 不能跳到别的文件夹")
    }

    func testEmptyQueryHasNoHit() {
        let store = makeTestStore()
        _ = store.addWorkspace(workingDirectory: alpha)
        XCTAssertNil(SidebarListRules.firstSearchHit(
            workspaces: store.workspaces,
            sort: store.sidebarSort,
            filter: .all,
            query: "   ",
            scope: .all
        ))
    }
}
