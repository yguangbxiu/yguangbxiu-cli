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
            isNarrowing: false,
            showsAll: false
        )
        XCTAssertEqual(folded.familyCount, 5)
        XCTAssertEqual(folded.hiddenTasks, 2)

        let opened = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            isNarrowing: false,
            showsAll: true
        )
        XCTAssertEqual(opened.familyCount, 7)
        XCTAssertEqual(opened.hiddenTasks, 0)

        let searching = SidebarListRules.foldedFamilies(
            rowCounts: counts,
            isNarrowing: true,
            showsAll: false
        )
        XCTAssertEqual(searching.familyCount, 7, "search / filter never hides a match")
        XCTAssertEqual(searching.hiddenTasks, 0)
    }

    func testTaskFoldTakesAWholeFamilyAndCountsEveryRow() {
        // Five main tasks are shown; the sixth family (1 main + 2 side rows)
        // stays behind 更多, and the hidden count includes its side rows.
        let result = SidebarListRules.foldedFamilies(
            rowCounts: [1, 1, 1, 1, 1, 3],
            limit: 5,
            isNarrowing: false,
            showsAll: false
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
            isNarrowing: false,
            showsAll: false
        )
        XCTAssertEqual(folded.familyCount, 5)
        XCTAssertEqual(folded.hiddenTasks, 0)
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
