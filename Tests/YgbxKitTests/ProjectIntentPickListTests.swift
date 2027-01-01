import Foundation
import XCTest
@testable import YgbxKit

@MainActor
final class ProjectIntentPickListTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUp() {
        super.setUp()
        root = URL(fileURLWithPath: "/tmp/project-intent-pick-tests-\(UUID().uuidString)")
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

    private func candidate(
        _ name: String,
        path: String = "~/IdeaProjects/placeholder",
        owner: String? = nil
    ) -> ProjectIntentCandidate {
        ProjectIntentCandidate(
            id: UUID(),
            name: name,
            pathText: path,
            ownerGroupName: owner
        )
    }

    // MARK: - Candidates

    func testCandidatesExcludeMembersAndWorktreesAndFlagOtherOwners() throws {
        let store = makeTestStore()
        let a = store.addWorkspace(workingDirectory: dir("a"))
        let b = store.addWorkspace(workingDirectory: dir("b"))
        let c = store.addWorkspace(workingDirectory: dir("c"))
        let worktree = store.addWorkspace(
            workingDirectory: dir("wt"),
            worktreeParent: a,
            worktreeBranch: "feat"
        )
        let ssh = store.addWorkspace(sshRemoteHost: "dev@staging-02")

        let destination = try XCTUnwrap(
            store.createVirtualWorkspace(name: "低频项目", color: .violet, workspaceIds: [a.id])
        )
        let other = try XCTUnwrap(
            store.createVirtualWorkspace(name: "外包项目", color: .orange, workspaceIds: [b.id])
        )
        _ = other

        let candidates = ProjectIntentPickList.candidates(
            workspaces: store.workspaces,
            groups: store.virtualWorkspaces,
            destinationGroupId: destination
        )
        let ids = Set(candidates.map(\.id))
        XCTAssertFalse(ids.contains(a.id), "目标组成员不再列出")
        XCTAssertFalse(ids.contains(worktree.id), "worktree 不单独候选")
        XCTAssertTrue(ids.contains(c.id))
        XCTAssertTrue(ids.contains(b.id))

        let moved = try XCTUnwrap(candidates.first { $0.id == b.id })
        XCTAssertEqual(moved.ownerGroupName, "外包项目", "在其它虚拟工作区的候选标注原组")
        let ungrouped = try XCTUnwrap(candidates.first { $0.id == c.id })
        XCTAssertNil(ungrouped.ownerGroupName)

        let sshCandidate = try XCTUnwrap(candidates.first { $0.id == ssh.id })
        XCTAssertEqual(sshCandidate.pathText, "dev@staging-02", "SSH 候选按主机匹配")
    }

    func testCandidatesEmptyWhenEverythingIsAlreadyInDestination() throws {
        let store = makeTestStore()
        _ = store.addWorkspace(workingDirectory: dir("only"))
        let allIds = store.workspaces.map(\.id)
        let destination = try XCTUnwrap(
            store.createVirtualWorkspace(name: "全部", color: .green, workspaceIds: allIds)
        )
        let candidates = ProjectIntentPickList.candidates(
            workspaces: store.workspaces,
            groups: store.virtualWorkspaces,
            destinationGroupId: destination
        )
        XCTAssertTrue(candidates.isEmpty)
    }

    // MARK: - Search + first-5 projection

    func testProjectionShowsFirstFiveAndHidesSearchUnderThreshold() {
        let five = (1...5).map { candidate("w\($0)", path: "~/p/w\($0)") }
        let short = ProjectIntentPickList.project(five, query: "", showAll: false)
        XCTAssertEqual(short.rows.count, 5)
        XCTAssertEqual(short.hiddenCount, 0)
        XCTAssertFalse(short.showsSearch, "5 条以内不出现搜索")
        XCTAssertFalse(short.showsExpandToggle)

        let seven = (1...7).map { candidate("w\($0)", path: "~/p/w\($0)") }
        let collapsed = ProjectIntentPickList.project(seven, query: "", showAll: false)
        XCTAssertEqual(collapsed.rows.map(\.name), ["w1", "w2", "w3", "w4", "w5"])
        XCTAssertEqual(collapsed.hiddenCount, 2)
        XCTAssertTrue(collapsed.showsSearch, "超过 5 条出现搜索")
        XCTAssertTrue(collapsed.showsExpandToggle)

        let expanded = ProjectIntentPickList.project(seven, query: "", showAll: true)
        XCTAssertEqual(expanded.rows.count, 7)
        XCTAssertEqual(expanded.hiddenCount, 0)
        XCTAssertTrue(expanded.showsSearch)
        XCTAssertTrue(expanded.showsExpandToggle, "展开后仍可收起回前 5 条")
    }

    func testSearchMatchesNamePathAndOwnerGroupAndShowsAllMatches() {
        var list = (1...6).map { candidate("w\($0)", path: "~/p/w\($0)") }
        list[4] = candidate("移动端", path: "~/IdeaProjects/mobile-app")
        list[5] = candidate("旧版官网", path: "~/IdeaProjects/legacy-site", owner: "外包项目")

        let byName = ProjectIntentPickList.project(list, query: "移动", showAll: false)
        XCTAssertEqual(byName.rows.map(\.name), ["移动端"])
        XCTAssertEqual(byName.hiddenCount, 0)
        XCTAssertFalse(byName.showsExpandToggle, "搜索时隐藏展开按钮")
        XCTAssertTrue(byName.showsSearch)

        let byPath = ProjectIntentPickList.project(list, query: "MOBILE", showAll: false)
        XCTAssertEqual(byPath.rows.map(\.name), ["移动端"], "路径匹配且大小写不敏感")

        let byGroup = ProjectIntentPickList.project(list, query: "外包", showAll: false)
        XCTAssertEqual(byGroup.rows.map(\.name), ["旧版官网"], "按所在虚拟工作区也能搜到")

        let noHit = ProjectIntentPickList.project(list, query: "找不到", showAll: false)
        XCTAssertTrue(noHit.rows.isEmpty)
        XCTAssertEqual(noHit.hiddenCount, 0)
        XCTAssertFalse(noHit.showsExpandToggle)
        XCTAssertTrue(noHit.showsSearch)

        let blank = ProjectIntentPickList.project(list, query: "   ", showAll: false)
        XCTAssertEqual(blank.rows.count, 5, "纯空格不进入搜索态")
        XCTAssertEqual(blank.hiddenCount, 1)
        XCTAssertTrue(blank.showsExpandToggle)
    }
}
