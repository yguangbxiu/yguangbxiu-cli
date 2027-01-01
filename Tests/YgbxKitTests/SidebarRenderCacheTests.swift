import XCTest
@testable import YgbxKit

/// P0-2: the sidebar's render path answers git / worktree questions from
/// off-main probe caches instead of walking the filesystem inside a view body.
@MainActor
final class SidebarRenderCacheTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-render-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        root = nil
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), "condition not met within \(timeout)s")
    }

    func testCanCreateWorktreeIsProbedOffMainAndCached() async throws {
        let store = makeTestStore()
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true
        )
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let repoWS = store.addWorkspace(workingDirectory: repo)
        let plainWS = store.addWorkspace(workingDirectory: plain)

        // A miss answers false immediately and schedules the probe — the
        // render path never blocks on the ancestor walk.
        XCTAssertFalse(store.canCreateWorktree(for: repoWS))
        let repoKey = repo.standardizedFileURL.path
        await waitUntil { store.gitRepoAvailability[repoKey] != nil }
        XCTAssertTrue(store.canCreateWorktree(for: repoWS))
        XCTAssertTrue(store.gitRepoAvailability[repoKey] == true)

        let plainKey = plain.standardizedFileURL.path
        XCTAssertFalse(store.canCreateWorktree(for: plainWS))
        await waitUntil { store.gitRepoAvailability[plainKey] != nil }
        XCTAssertFalse(store.canCreateWorktree(for: plainWS))
    }

    func testWorktreeChildNeverOffersCreateWorktree() async throws {
        let store = makeTestStore()
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true
        )
        let ws = store.addWorkspace(workingDirectory: repo)
        ws.worktreeParentId = UUID()
        XCTAssertFalse(store.canCreateWorktree(for: ws))
        XCTAssertNil(
            store.gitRepoAvailability[repo.standardizedFileURL.path],
            "a worktree row must not schedule a probe at all"
        )
    }

    func testWorktreeDetailIsProbedOffMainAndCached() async throws {
        let store = makeTestStore()
        let main = root.appendingPathComponent("repo", isDirectory: true)
        let gitDir = main.appendingPathComponent(".git/worktrees/feat", isDirectory: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try Data("ref: refs/heads/feat/v5\n".utf8).write(to: gitDir.appendingPathComponent("HEAD"))
        let worktree = root.appendingPathComponent("repo-feat", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try Data("gitdir: \(gitDir.path)\n".utf8).write(to: worktree.appendingPathComponent(".git"))

        let ws = store.addWorkspace(workingDirectory: main)
        let session = try XCTUnwrap(ws.activeSession)
        session.gitStatus = GitStatus(
            branch: "feat/v5", repoRoot: worktree.path,
            filesChanged: 0, insertions: 0, deletions: 0
        )

        // First read: cache miss answers nil and schedules the probe.
        XCTAssertNil(store.worktreeDetail(for: session, in: ws))
        let key = "\(ws.id.uuidString)|\(worktree.path)"
        await waitUntil { store.linkedWorktreeProbes[key] != nil }

        let detail = store.worktreeDetail(for: session, in: ws)
        XCTAssertEqual(detail?.branch, "feat/v5")
        XCTAssertEqual(detail?.path, worktree.standardizedFileURL.path)
    }

    // MARK: - P2-2 / P2-8: one head-row walk and a large-workspace bound

    /// `sidebarHeadStats` must agree with the per-field readers it replaced
    /// (`sidebarReadout`, `runningTaskCount`, `attentionTaskCount`,
    /// `unseenResultCount`) and its `sessions` must be every non-archived tab
    /// in DFS order.
    func testSidebarHeadStatsAgreesWithPerFieldReaders() async throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: root)
        for _ in 0..<8 { _ = store.addMainTask(in: ws) }
        let stats = ws.sidebarHeadStats
        XCTAssertEqual(stats.agents.map(\.id), ws.sidebarReadout.agents.map(\.id))
        XCTAssertEqual(stats.state, ws.sidebarReadout.state)
        XCTAssertEqual(stats.hasCommandFailure, ws.sidebarReadout.hasCommandFailure)
        XCTAssertEqual(stats.runningCount, ws.runningTaskCount)
        XCTAssertEqual(stats.attentionCount, ws.attentionTaskCount)
        XCTAssertEqual(stats.unseenCount, ws.unseenResultCount)
        let live = ws.root.allPanes.flatMap(\.tabs).filter { $0.archivedAt == nil }
        XCTAssertEqual(stats.sessions.map(\.id), live.map(\.id))
    }

    /// P2-8: a 200-task project must still render its head row and row list
    /// well inside a frame budget. The ceiling is deliberately loose (2s for
    /// 20 repeated reads) so it only catches an accidental O(n²) regression,
    /// never machine noise.
    func testLargeWorkspaceRenderDerivationsStayBounded() async throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: root)
        for _ in 0..<200 { _ = store.addMainTask(in: ws) }
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<20 {
                _ = ws.sidebarHeadStats
                let rows = ws.taskRows
                _ = TaskTitles.titles(for: rows, in: ws)
            }
        }
        XCTAssertGreaterThanOrEqual(ws.taskRows.count, 200)
        XCTAssertLessThan(elapsed, .seconds(2), "sidebar derivations took \(elapsed) for 20 reads")
    }
    func testProbeFreshnessExpiresAfterTTL() {
        let now = Date()
        XCTAssertTrue(WorkspaceStore.isProbeFresh(now.addingTimeInterval(-1), now: now))
        XCTAssertTrue(WorkspaceStore.isProbeFresh(
            now.addingTimeInterval(-WorkspaceStore.probeTTL + 1), now: now))
        XCTAssertFalse(WorkspaceStore.isProbeFresh(
            now.addingTimeInterval(-WorkspaceStore.probeTTL - 1), now: now))
        // A present value with no timestamp is stale, so it gets re-probed.
        XCTAssertFalse(WorkspaceStore.isProbeFresh(nil, now: now))
    }

}
