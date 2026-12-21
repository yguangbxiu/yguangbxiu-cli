import XCTest
@testable import YgbxKit

/// The sidebar header's contract: the four chips map to the row states, the
/// search matches what the prototype matches, sorting keeps pinned rows first,
/// and the per-dimension sort memory behaves like `sortMemory` in
/// `prototype-gui-v3.html`.
@MainActor
final class SidebarListModelTests: XCTestCase {
    private let projectA = URL(fileURLWithPath: "/tmp/sidebar-list-a")
    private let projectB = URL(fileURLWithPath: "/tmp/sidebar-list-b")

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(at: projectA, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: projectB, withIntermediateDirectories: true)
    }

    private func makeStore() -> WorkspaceStore {
        makeTestStore()
    }

    // MARK: - Status / filter

    func testChipsMapToActivityAndFailure() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session

        XCTAssertEqual(SidebarListRules.filterState(of: session), .done)

        session.activityState = .running
        XCTAssertEqual(SidebarListRules.filterState(of: session), .running)

        session.activityState = .attention
        XCTAssertEqual(SidebarListRules.filterState(of: session), .attention)

        session.activityState = .idle
        session.lastCommandExit = 1
        XCTAssertEqual(SidebarListRules.filterState(of: session), .attention, "a failed command is 待处理, not 已完成")
    }

    func testFilterMatchesAllOrTheExactChip() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        session.activityState = .running

        XCTAssertTrue(SidebarListRules.matches(.all, session: session))
        XCTAssertTrue(SidebarListRules.matches(.running, session: session))
        XCTAssertFalse(SidebarListRules.matches(.done, session: session))
    }

    // MARK: - Search

    func testTaskSearchMatchesTitleAndAgent() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        session.customTitle = "补齐折叠交互"

        XCTAssertTrue(SidebarListRules.matches(query: "折叠", title: "补齐折叠交互", session: session))
        XCTAssertTrue(
            SidebarListRules.matches(query: "terminal", title: "补齐折叠交互", session: session),
            "the Agent… half of the placeholder searches agent names"
        )
        XCTAssertFalse(SidebarListRules.matches(query: "登录", title: "补齐折叠交互", session: session))
        XCTAssertTrue(SidebarListRules.matches(query: "  ", title: "补齐折叠交互", session: session))
    }

    func testProjectSearchSeesNameAndTaskHits() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        ws.taskRows[0].session.customTitle = "侧栏改版"

        XCTAssertTrue(SidebarListRules.projectMatches(workspace: ws, filter: .all, query: "sidebar-list-a"))
        XCTAssertTrue(SidebarListRules.projectMatches(workspace: ws, filter: .all, query: "改版"))
        XCTAssertFalse(SidebarListRules.projectMatches(workspace: ws, filter: .all, query: "登录"))
    }

    func testProjectSearchAppliesTheChipToo() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        session.customTitle = "侧栏改版"
        session.activityState = .running

        XCTAssertTrue(SidebarListRules.projectMatches(workspace: ws, filter: .running, query: "改版"))
        XCTAssertFalse(SidebarListRules.projectMatches(workspace: ws, filter: .done, query: "改版"))
    }

    // MARK: - Sorting

    func testCreatedSortHonoursDirection() {
        let store = makeStore()
        let a = store.addWorkspace(workingDirectory: projectA)
        let b = store.addWorkspace(workingDirectory: projectB)
        a.createdAt = Date(timeIntervalSince1970: 100)
        b.createdAt = Date(timeIntervalSince1970: 200)

        let ascending = SidebarListRules.sortProjects([a, b], sort: SidebarSort(key: .created, ascending: true))
        XCTAssertEqual(ascending.map(\.id), [a.id, b.id])

        let descending = SidebarListRules.sortProjects([a, b], sort: SidebarSort(key: .created, ascending: false))
        XCTAssertEqual(descending.map(\.id), [b.id, a.id])
    }

    func testUpdatedSortUsesTheNewestTask() {
        let store = makeStore()
        let a = store.addWorkspace(workingDirectory: projectA)
        let b = store.addWorkspace(workingDirectory: projectB)
        a.createdAt = Date(timeIntervalSince1970: 100)
        b.createdAt = Date(timeIntervalSince1970: 200)
        a.taskRows[0].session.lastActivityAt = Date(timeIntervalSince1970: 300)
        b.taskRows[0].session.lastActivityAt = Date(timeIntervalSince1970: 150)

        let sorted = SidebarListRules.sortProjects([b, a], sort: SidebarSort(key: .updated, ascending: false))
        XCTAssertEqual(sorted.map(\.id), [a.id, b.id], "the project with the newer task wins regardless of array order")
    }

    /// A live run's sort anchor is when the run began, not the last event.
    /// `applyHookEvent` bumps `lastActivityAt` on every tool call even when the
    /// state stays `.running`; if ordering read that clock, two folders running
    /// side by side would leapfrog on every tool call.
    func testRecencyKeyOfRunningTaskIgnoresActivityBursts() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        session.activityState = .running
        session.runningSince = Date(timeIntervalSince1970: 100)

        let key = SidebarListRules.recencyKey(of: session)
        XCTAssertEqual(key.tier, 1)
        XCTAssertEqual(key.anchor, Date(timeIntervalSince1970: 100))

        for tick in 0..<20 {
            session.lastActivityAt = Date(timeIntervalSince1970: 200 + Double(tick))
            let refreshed = SidebarListRules.recencyKey(of: session)
            XCTAssertEqual(refreshed.tier, key.tier)
            XCTAssertEqual(refreshed.anchor, key.anchor, "an event burst must never move a running task's anchor")
        }
    }

    /// The exact bug report: two projects running at once. Each agent emits
    /// events in turn; the folder order must hold steady regardless of which
    /// one produced the newest activity stamp.
    func testConcurrentRunningFoldersKeepTheirOrderAcrossEvents() {
        let store = makeStore()
        let a = store.addWorkspace(workingDirectory: projectA)
        let b = store.addWorkspace(workingDirectory: projectB)
        a.taskRows[0].session.activityState = .running
        a.taskRows[0].session.runningSince = Date(timeIntervalSince1970: 100)
        b.taskRows[0].session.activityState = .running
        b.taskRows[0].session.runningSince = Date(timeIntervalSince1970: 200)

        let sort = SidebarSort(key: .updated, ascending: false)
        // B began its run later, so it leads in ↓ — and that is where it stays.
        XCTAssertEqual(SidebarListRules.sortProjects([a, b], sort: sort).map(\.id), [b.id, a.id])

        for tick in 0..<20 {
            if tick.isMultiple(of: 2) {
                a.taskRows[0].session.lastActivityAt = Date(timeIntervalSince1970: 1_000 + Double(tick))
            } else {
                b.taskRows[0].session.lastActivityAt = Date(timeIntervalSince1970: 1_000 + Double(tick))
            }
            XCTAssertEqual(
                SidebarListRules.sortProjects([a, b], sort: sort).map(\.id),
                [b.id, a.id],
                "alternating activity at tick \(tick) must not swap the folders"
            )
        }
    }

    /// 常驻服务在两条日志之间 CPU 归零,探针把展示态翻成 idle;排序不能跟着
    /// 翻,否则文件夹在列表里来回换位置。粘滞态快进慢出:working 立即置位,
    /// quiet 起 dwell,中途任何 working 都清零计时,满窗才释放。
    func testSortTierHoldsSteadyAcrossProbeFlapping() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 服务启动,探针首次 working:粘滞态立即置位并记住稳定起点。
        session.foregroundBusy = true
        session.syncSortTier(now: t0)
        let baseline = SidebarListRules.recencyKey(of: session)
        XCTAssertEqual(baseline.tier, 1)
        XCTAssertEqual(baseline.anchor, t0)

        // 两条日志之间 CPU 归零→又输出,反复横跳。展示态确实跟着翻,
        // 但排序键的 tier/anchor 全程不变。间隔 0.5s 远小于 dwell。
        for tick in 1...20 {
            let now = t0.addingTimeInterval(Double(tick) * 0.5)
            let working = tick.isMultiple(of: 2)  // 交替 idle / working
            session.foregroundBusy = working
            session.syncSortTier(now: now)
            XCTAssertEqual(session.displayActivityState, working ? .running : .idle)
            let key = SidebarListRules.recencyKey(of: session)
            XCTAssertEqual(key.tier, 1, "tick \(tick): 毛刺不能把文件夹挪出运行组")
            XCTAssertEqual(key.anchor, t0, "tick \(tick): 稳定起点不能被 working 翻转重置")
        }
    }

    /// 探针每个 tick 都调 `syncSortTier`,但粘滞态属性被侧栏排序在 view body
    /// 里读。同值赋值也会触发 @Observable 通知,不 guard 就会把整个项目列表
    /// 反复重排重绘。这里钉住「心跳不写、只在真翻转时通知」。
    func testSortTierHeartbeatDoesNotNotifyOnSameValue() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        let t0 = Date(timeIntervalSince1970: 1_500)

        session.foregroundBusy = true
        session.syncSortTier(now: t0)
        XCTAssertTrue(session.sortTierIsRunning)
        XCTAssertEqual(session.sortTierSince, t0)

        let notified = expectation(description: "sort tier change notification")
        notified.isInverted = true
        withObservationTracking {
            _ = session.sortTierIsRunning
            _ = session.sortTierSince
        } onChange: { notified.fulfill() }

        // 持续 running 的 20 次心跳:起点、置位都不变,不该有任何通知。
        for tick in 1...20 {
            session.syncSortTier(now: t0.addingTimeInterval(Double(tick) * 0.5))
        }
        wait(for: [notified], timeout: 0.1)
        XCTAssertEqual(session.sortTierSince, t0, "心跳不能挪动稳定起点")
    }

    /// 用户报告的原场景:两个常驻服务各自横跳,文件夹顺序始终不变。
    func testTwoFoldersKeepOrderAcrossProbeFlapping() {
        let store = makeStore()
        let a = store.addWorkspace(workingDirectory: projectA)
        let b = store.addWorkspace(workingDirectory: projectB)
        // A 先起(t=100)、B 后起(t=200),降序下 B 在前。
        a.taskRows[0].session.foregroundBusy = true
        a.taskRows[0].session.syncSortTier(now: Date(timeIntervalSince1970: 100))
        b.taskRows[0].session.foregroundBusy = true
        b.taskRows[0].session.syncSortTier(now: Date(timeIntervalSince1970: 200))
        let sort = SidebarSort(key: .updated, ascending: false)
        XCTAssertEqual(SidebarListRules.sortProjects([a, b], sort: sort).map(\.id), [b.id, a.id])

        for tick in 1...20 {
            let now = Date(timeIntervalSince1970: 300 + Double(tick) * 0.5)
            let aWorking = tick.isMultiple(of: 2)
            a.taskRows[0].session.foregroundBusy = aWorking
            a.taskRows[0].session.syncSortTier(now: now)
            b.taskRows[0].session.foregroundBusy = !aWorking
            b.taskRows[0].session.syncSortTier(now: now)
            XCTAssertEqual(
                SidebarListRules.sortProjects([a, b], sort: sort).map(\.id),
                [b.id, a.id],
                "tick \(tick): 两个文件夹不该交换位置"
            )
        }
    }

    /// 连续 quiet 满 dwell 才释放;中途一次 working 就把计时清零重新数。
    func testSortTierReleasesOnlyAfterContinuousQuietDwell() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        let t0 = Date(timeIntervalSince1970: 2_000)

        session.foregroundBusy = true
        session.syncSortTier(now: t0)
        XCTAssertTrue(session.sortTierIsRunning)

        session.foregroundBusy = false
        session.syncSortTier(now: t0.addingTimeInterval(4))
        // 快到窗口时来一次 working,计时归零。
        session.foregroundBusy = true
        session.syncSortTier(now: t0.addingTimeInterval(8))
        XCTAssertTrue(session.sortTierIsRunning)
        // 再安静 9s(距上次 working 不足 dwell)仍不释放。
        session.foregroundBusy = false
        session.syncSortTier(now: t0.addingTimeInterval(17))
        XCTAssertTrue(session.sortTierIsRunning, "中途 working 后 dwell 必须重新计时")
        // 累计满 dwell 才落到 quiet 组。
        session.syncSortTier(now: t0.addingTimeInterval(18 + Session.sortTierDwell))
        XCTAssertFalse(session.sortTierIsRunning)
        XCTAssertNil(session.sortTierSince)
        XCTAssertEqual(SidebarListRules.recencyKey(of: session).tier, 0)
    }

    /// 真正结束(命令边界 / hook done)走 syncRunningStamp 的 quiet 边沿,
    /// 同样要等 dwell,不能因为一次 idle 就立刻下沉。
    func testSortTierSurvivesSingleExplicitIdleEdge() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session

        session.foregroundBusy = true
        session.syncSortTier()  // 真实时间置位
        XCTAssertTrue(session.sortTierIsRunning)
        // 单个 idle 边沿:hook done / 命令结束都经 syncRunningStamp,仍要等
        // dwell 满窗。syncRunningStamp 内部用真实 Date,与置位同源,不会错算。
        session.foregroundBusy = false
        session.syncRunningStamp()
        XCTAssertTrue(session.sortTierIsRunning, "一次 idle 边沿不该立刻下沉")
        XCTAssertEqual(SidebarListRules.recencyKey(of: session).tier, 1)
    }

    /// A running folder sits above a quiet one even if the quiet task's last
    /// turn ended moments ago — "what is happening now" keeps its slot, and a
    /// quiet folder's fresh activity cannot climb over it.
    func testRunningFolderLeadsQuietFolderRegardlessOfEndTime() {
        let store = makeStore()
        let running = store.addWorkspace(workingDirectory: projectA)
        let quiet = store.addWorkspace(workingDirectory: projectB)
        running.taskRows[0].session.activityState = .running
        running.taskRows[0].session.runningSince = Date(timeIntervalSince1970: 100)
        quiet.taskRows[0].session.lastTurnEndedAt = Date(timeIntervalSince1970: 500)
        quiet.taskRows[0].session.lastActivityAt = Date(timeIntervalSince1970: 500)

        let descending = SidebarSort(key: .updated, ascending: false)
        XCTAssertEqual(
            SidebarListRules.sortProjects([quiet, running], sort: descending).map(\.id),
            [running.id, quiet.id]
        )
        // Ascending reverses both tiers: quiet first, running last.
        let ascending = SidebarSort(key: .updated, ascending: true)
        XCTAssertEqual(
            SidebarListRules.sortProjects([running, quiet], sort: ascending).map(\.id),
            [quiet.id, running.id]
        )
    }

    /// Ordering was decoupled from the display clock — but the time column and
    /// day buckets must still read fresh activity for a live row.
    func testDisplayEndTimeStillTracksLiveActivity() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        session.activityState = .running
        session.runningSince = Date(timeIntervalSince1970: 100)
        session.lastActivityAt = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(SidebarListRules.endTime(of: session), Date(timeIntervalSince1970: 200))
        XCTAssertEqual(SidebarListRules.dayBucket(SidebarListRules.endTime(of: session), now: Date(timeIntervalSince1970: 200)), YgbxTestCopy.localized("Today"))
    }

    func testPinnedRowsLeadTheirBucketInEverySort() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let main = ws.taskRows[0].session
        let peer = store.addMainTask(in: ws)!.activeTab!
        main.createdAt = Date(timeIntervalSince1970: 100)
        peer.createdAt = Date(timeIntervalSince1970: 200)

        peer.isPinned = true
        let createdAt = SidebarListRules.sortTasks(
            ws.taskRows,
            sort: SidebarSort(key: .created, ascending: true)
        )
        XCTAssertEqual(createdAt.map(\.id), [peer.id, main.id])

        peer.isPinned = false
        main.isPinned = true
        let manual = SidebarListRules.sortTasks(
            ws.taskRows,
            sort: SidebarSort(key: .manual, ascending: true)
        )
        XCTAssertEqual(manual.map(\.id), [main.id, peer.id])
    }

    func testConversationSortFallsBackToUpdatedDescending() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let a = ws.taskRows[0]
        let bSession = store.addMainTask(in: ws)!.activeTab!
        let b = ws.taskRows.first { $0.id == bSession.id }!
        a.session.lastActivityAt = Date(timeIntervalSince1970: 100)
        b.session.lastActivityAt = Date(timeIntervalSince1970: 200)

        let entries = [a, b].map {
            SidebarConversationEntry(workspace: ws, row: $0, parentTitle: nil)
        }
        let sorted = SidebarListRules.sortConversation(entries, sort: SidebarSort(key: .manual, ascending: true))
        XCTAssertEqual(sorted.map(\.row.id), [b.id, a.id], "手动排序 has no cross-project meaning; use 最近结束 ↓")
    }

    // MARK: - Sort memory

    func testSortMemoryIsPerDimension() {
        let store = makeStore()

        XCTAssertEqual(
            store.sidebarSort,
            SidebarSort(key: .updated, ascending: false),
            "项目 starts on 最近结束 ↓ — an insertion order answers nothing"
        )

        store.setSidebarSort(.created)          // project: 创建顺序 ↑
        XCTAssertEqual(store.sidebarSort, SidebarSort(key: .created, ascending: true))
        store.setSidebarSort(.created)          // click again: flip ↓
        XCTAssertEqual(store.sidebarSort, SidebarSort(key: .created, ascending: false))

        store.setSidebarViewDimension(.conversation)
        XCTAssertEqual(
            store.sidebarSort,
            SidebarSort(key: .updated, ascending: false),
            "会话 keeps its own 最近结束 ↓"
        )

        store.setSidebarViewDimension(.project)
        XCTAssertEqual(store.sidebarSort, SidebarSort(key: .created, ascending: false), "project keeps its flipped direction")
    }

    /// 最近结束 reads the turn-end stamp, not 最近活动: opening a row bumps the
    /// latter, and a list that re-sorts itself as you click is a list you stop
    /// trusting.
    func testEndTimePrefersTheTurnEndStamp() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        session.lastActivityAt = Date(timeIntervalSince1970: 500)
        session.lastTurnEndedAt = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(SidebarListRules.endTime(of: session), Date(timeIntervalSince1970: 100))

        session.lastTurnEndedAt = nil
        XCTAssertEqual(
            SidebarListRules.endTime(of: session),
            Date(timeIntervalSince1970: 500),
            "a task that never ended a turn falls back to 最近活动"
        )
    }

    func testUpdatedSortOrdersByWhenTheTurnEnded() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let a = ws.taskRows[0]
        let bSession = store.addMainTask(in: ws)!.activeTab!
        let b = ws.taskRows.first { $0.id == bSession.id }!

        // `a` was *touched* later, but `b` is the one whose turn ended later.
        a.session.lastActivityAt = Date(timeIntervalSince1970: 900)
        a.session.lastTurnEndedAt = Date(timeIntervalSince1970: 100)
        b.session.lastActivityAt = Date(timeIntervalSince1970: 200)
        b.session.lastTurnEndedAt = Date(timeIntervalSince1970: 800)

        let sorted = SidebarListRules.sortTasks(
            ws.taskRows,
            sort: SidebarSort(key: .updated, ascending: false)
        )
        XCTAssertEqual(sorted.map(\.id), [b.id, a.id])
    }

    // MARK: - Task fold

    func testTaskFoldKeepsFiveRowsAndCountsTheRest() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        for _ in 0..<6 { _ = store.addMainTask(in: ws) }
        let rows = ws.taskRows
        XCTAssertEqual(rows.count, 7)

        let counts = Array(repeating: 1, count: rows.count)
        let folded = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            isNarrowing: false
        )
        XCTAssertEqual(folded.familyCount, 5)
        XCTAssertEqual(folded.hiddenTasks, 2)

        let opened = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            limit: 10,
            isNarrowing: false
        )
        XCTAssertEqual(opened.familyCount, 7)
        XCTAssertEqual(opened.hiddenTasks, 0)

        let searching = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            isNarrowing: true
        )
        XCTAssertEqual(searching.familyCount, 7, "search / filter never hides a match")
        XCTAssertEqual(searching.hiddenTasks, 0)
    }

    func testTaskFoldGrowsOnePageAtATime() {
        // 更多 opens one batch of five families; the remainder stays folded
        // until another page is requested.
        let counts = Array(repeating: 1, count: 12)
        let first = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            limit: 5,
            isNarrowing: false
        )
        XCTAssertEqual(first.familyCount, 5)
        XCTAssertEqual(first.hiddenTasks, 7)

        let second = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            limit: 10,
            isNarrowing: false
        )
        XCTAssertEqual(second.familyCount, 10)
        XCTAssertEqual(second.hiddenTasks, 2)

        let last = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            limit: 15,
            isNarrowing: false
        )
        XCTAssertEqual(last.familyCount, 12)
        XCTAssertEqual(last.hiddenTasks, 0)
    }

    func testTaskFoldTakesAWholeFamilyAndCountsEveryRow() {
        // Five main tasks are shown; the sixth family (1 main + 2 side rows)
        // stays behind 更多, and the hidden count includes its side rows.
        let result = SidebarListRules.foldedFamilies(
            rowCounts: [1, 1, 1, 1, 1, 3],
            limit: 5,
            isNarrowing: false
        )
        XCTAssertEqual(result.familyCount, 5)
        XCTAssertEqual(result.hiddenTasks, 3, "the hidden count includes side rows")
    }

    func testTaskFoldLeavesFiveOrFewerAlone() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        for _ in 0..<4 { _ = store.addMainTask(in: ws) }
        let rows = ws.taskRows
        XCTAssertEqual(rows.count, 5)

        let folded = SidebarListRules.foldedFamilies(
            rowCounts: Array(repeating: 1, count: rows.count),
            isNarrowing: false
        )
        XCTAssertEqual(folded.familyCount, 5)
        XCTAssertEqual(folded.hiddenTasks, 0)
    }

    func testTaskFoldScrollGateOpensOnePagePerDownwardScroll() {
        var gate = TaskFoldScrollGate()
        let viewport: CGFloat = 600

        // The first page is an explicit fold: scrolling to 更多 alone never
        // auto-loads.
        XCTAssertFalse(gate.observe(minY: 700, viewportHeight: viewport, canAutoLoad: false))
        XCTAssertFalse(gate.observe(minY: 640, viewportHeight: viewport, canAutoLoad: false))

        // Clicking 更多 inserts rows above the row (pushes it down) and
        // disarms the gate, so one click opens exactly one batch.
        gate.disarm()
        XCTAssertFalse(gate.observe(minY: 880, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: 860, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: 720, viewportHeight: viewport, canAutoLoad: true))

        // Scrolling into the bottom load zone opens one page; the inserted
        // rows push the 更多 row back out of the zone.
        XCTAssertTrue(gate.observe(minY: 650, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: 890, viewportHeight: viewport, canAutoLoad: true))

        // Scrolling up does not open a page.
        XCTAssertFalse(gate.observe(minY: 940, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: 1000, viewportHeight: viewport, canAutoLoad: true))

        // Downward again: arms above the zone, loads when it enters.
        XCTAssertFalse(gate.observe(minY: 970, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: 700, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertTrue(gate.observe(minY: 660, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: 900, viewportHeight: viewport, canAutoLoad: true))

        // A row already scrolled off the top (negative y) must not chain-load
        // the folder while the user keeps scrolling past it.
        XCTAssertFalse(gate.observe(minY: -40, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: -120, viewportHeight: viewport, canAutoLoad: true))
        // Scrolling back up into view does not load either.
        XCTAssertFalse(gate.observe(minY: -10, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertFalse(gate.observe(minY: 30, viewportHeight: viewport, canAutoLoad: true))
    }

    func testTaskFoldScrollGateStaysQuietWhileScrollingUpInAZone() {
        // Tall viewport: even when the 更多 row sits inside the load zone,
        // rows inserted above only disarm the gate — scrolling up never loads.
        var gate = TaskFoldScrollGate()
        let viewport: CGFloat = 1200

        XCTAssertFalse(gate.observe(minY: 500, viewportHeight: viewport, canAutoLoad: true))
        XCTAssertTrue(gate.observe(minY: 450, viewportHeight: viewport, canAutoLoad: true))
        // Inserted rows push it down: not a scroll, no second page.
        XCTAssertFalse(gate.observe(minY: 690, viewportHeight: viewport, canAutoLoad: true))
        // Scrolling up increases minY; still inside the zone but disarmed.
        XCTAssertFalse(gate.observe(minY: 720, viewportHeight: viewport, canAutoLoad: true))
    }

    // MARK: - Locate

    func testLocateParksARequestAndRevealsTheSidebar() {
        let store = makeStore()
        _ = store.addWorkspace(workingDirectory: projectA)
        store.setSidebarMode(.hidden)
        store.toggleFilesPanel()

        store.requestLocateActiveTask()

        XCTAssertNotNil(store.pendingLocateRequest)
        XCTAssertEqual(store.sidebarMode, .full)
        // The files panel is a separate surface; locating a task must not
        // close it.
        XCTAssertEqual(store.rightSidebarContent, .files)
    }

    // MARK: - Time text

    func testShortTimeUsesRelativeUnitsAndSwitchesAtMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 20))!

        func ago(_ seconds: TimeInterval) -> String {
            SidebarListRules.shortTime(now.addingTimeInterval(-seconds), now: now, calendar: calendar)
        }

        // Copy comes from the localization table, never a literal: the sidebar
        // is translated now, and these assertions have to survive that.
        XCTAssertEqual(ago(10), YgbxTestCopy.localized("now"))
        XCTAssertEqual(ago(5 * 60), YgbxTestCopy.localized("%dm", 5))
        XCTAssertEqual(ago(3 * 3600), YgbxTestCopy.localized("%dh", 3))
        // 25 hours before 20:00 is 19:00 the evening before: the unit changes
        // at midnight, not after 24 elapsed hours. Otherwise the column would
        // mix 3小时前 with 23小时前 and read as noise.
        XCTAssertEqual(ago(25 * 3600), YgbxTestCopy.localized("1d"))
        XCTAssertEqual(ago(3 * 86_400), YgbxTestCopy.localized("%dd", 3))
        XCTAssertEqual(ago(7 * 86_400), "12/1", "a week out switches to a date")
        XCTAssertEqual(ago(40 * 86_400), "10/29")
    }

    func testDayBucketSplitsAtLocalMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10))!
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 1))!
        let yesterday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 23))!
        let older = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 12))!

        XCTAssertEqual(
            SidebarListRules.dayBucket(today, now: now, calendar: calendar),
            YgbxTestCopy.localized("Today")
        )
        XCTAssertEqual(
            SidebarListRules.dayBucket(yesterday, now: now, calendar: calendar),
            YgbxTestCopy.localized("Yesterday")
        )
        XCTAssertEqual(
            SidebarListRules.dayBucket(older, now: now, calendar: calendar),
            YgbxTestCopy.localized("Earlier")
        )
    }

    /// The 已运行 clock: nothing to show without a stamp, `mm:ss` while short,
    /// `h:mm:ss` once a run crosses the hour so the text never grows past the
    /// row's slot.
    func testElapsedClockFormatsAndStaysSilentWithoutAStamp() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        XCTAssertNil(SidebarListRules.elapsedClock(since: nil, now: now))
        XCTAssertEqual(SidebarListRules.elapsedClock(since: now, now: now), "00:00")
        XCTAssertEqual(SidebarListRules.elapsedClock(since: now.addingTimeInterval(-6), now: now), "00:06")
        XCTAssertEqual(SidebarListRules.elapsedClock(since: now.addingTimeInterval(-126), now: now), "02:06")
        XCTAssertEqual(SidebarListRules.elapsedClock(since: now.addingTimeInterval(-3_723), now: now), "1:02:03")
        // A clock that runs backwards (system sleep / clock change) floors at
        // zero rather than printing a negative time.
        XCTAssertEqual(SidebarListRules.elapsedClock(since: now.addingTimeInterval(30), now: now), "00:00")
    }

    // MARK: - Activity readout

    /// One precedence for every surface: attention > failure > running > idle,
    /// and "running" only when nothing outranks it.
    func testActivityReadoutUsesOnePrecedence() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session

        var readout = SessionActivityReadout(session: session)
        XCTAssertFalse(readout.isRunning)
        XCTAssertEqual(readout.label, YgbxTestCopy.localized("Idle"))

        session.activityState = .running
        session.syncRunningStamp()
        readout = SessionActivityReadout(session: session)
        XCTAssertTrue(readout.isRunning)
        XCTAssertNotNil(readout.runningSince)
        XCTAssertTrue(readout.label.hasPrefix(YgbxTestCopy.localized("Working")))

        // A failed command outranks running on every surface.
        session.lastCommandExit = 1
        readout = SessionActivityReadout(session: session)
        XCTAssertFalse(readout.isRunning, "a failed command must not paint as running")
        XCTAssertEqual(readout.label, YgbxTestCopy.localized("The last command failed"))

        // Attention outranks both, and stops the clock.
        session.activityState = .attention
        session.syncRunningStamp()
        readout = SessionActivityReadout(session: session)
        XCTAssertEqual(readout.state, .attention)
        XCTAssertNil(readout.runningSince, "等你处理 has no 已运行 clock")
        XCTAssertEqual(readout.label, YgbxTestCopy.localized("Waiting for you"))
    }

    /// A finished turn is not "nothing ever happened": the done stamp turns the
    /// row's grey ring into a green ✓, and the next turn clears it. Failure
    /// still outranks it, so a broken tab never wears the check.
    func testDoneTurnShowsCheckUntilTheNextTurnStarts() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session

        XCTAssertFalse(SessionActivityReadout(session: session).isDone, "a fresh tab is quiet, not done")

        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        var readout = SessionActivityReadout(session: session)
        XCTAssertEqual(session.activityState, .idle, "done does not change the three-valued state")
        XCTAssertNotNil(session.lastTurnCompletedAt)
        XCTAssertTrue(readout.isDone)
        XCTAssertEqual(readout.label, YgbxTestCopy.localized("Finished"))
        XCTAssertEqual(SidebarListRules.filterState(of: session), .done)

        // A failed command outranks the check — red ✕, not green ✓.
        session.lastCommandExit = 1
        XCTAssertFalse(SessionActivityReadout(session: session).isDone)
        session.lastCommandExit = nil

        store.applyHookEvent(agent: .claudeCode, event: .running, sessionId: session.id)
        readout = SessionActivityReadout(session: session)
        XCTAssertNil(session.lastTurnCompletedAt, "a new turn clears the check")
        XCTAssertTrue(readout.isRunning)
        XCTAssertFalse(readout.isDone)
    }

    /// The flash signature changes on a transition (and on a fresh run of the
    /// same state), stays put while nothing moves.
    func testActivitySignatureChangesOnlyOnTransitions() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session

        let idle = SessionActivityReadout(session: session).signature
        session.activityState = .running
        session.syncRunningStamp()
        let running = SessionActivityReadout(session: session).signature
        XCTAssertNotEqual(idle, running)

        // Re-firing `.running` on the next turn is not a new run.
        session.syncRunningStamp()
        XCTAssertEqual(SessionActivityReadout(session: session).signature, running)

        session.activityState = .attention
        session.syncRunningStamp()
        XCTAssertNotEqual(SessionActivityReadout(session: session).signature, running)
    }

    /// The project head's live badge counts every running tab in the tree,
    /// side tasks and background panes included.
    func testRunningTaskCountCoversTheWholeProjectTree() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        XCTAssertEqual(ws.runningTaskCount, 0)

        let main = ws.taskRows[0].session
        main.activityState = .running
        main.syncRunningStamp()
        XCTAssertEqual(ws.runningTaskCount, 1)

        store.addSideTask(to: main, in: ws)
        let side = ws.taskRows.first { $0.session.parentId == main.id }?.session
        side?.activityState = .running
        side?.syncRunningStamp()
        XCTAssertEqual(ws.runningTaskCount, 2, "a side task runs too")

        // Attention is not running — the badge counts work in flight only.
        side?.activityState = .attention
        side?.syncRunningStamp()
        XCTAssertEqual(ws.runningTaskCount, 1)
    }

    // MARK: - Persistence

    func testTimestampsRoundTripThroughStateJSON() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let session = ws.taskRows[0].session
        ws.createdAt = Date(timeIntervalSince1970: 111)
        session.createdAt = Date(timeIntervalSince1970: 222)
        session.lastActivityAt = Date(timeIntervalSince1970: 333)

        let data = try JSONEncoder().encode(PersistedWorkspace(ws))
        let decoded = try JSONDecoder().decode(PersistedWorkspace.self, from: data)

        XCTAssertEqual(decoded.createdAt, ws.createdAt)
        let tab = decoded.root.pane?.tabs.first
        XCTAssertEqual(tab?.createdAt, session.createdAt)
        XCTAssertEqual(tab?.lastActivityAt, session.lastActivityAt)
    }
}

private extension PersistedPaneNode {
    /// Test-only reach into the one-pane fixture these tests build.
    var pane: PersistedPane? {
        if case .pane(let pane) = kind { return pane }
        return nil
    }
}
