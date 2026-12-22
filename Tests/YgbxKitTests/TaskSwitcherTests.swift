import XCTest
@testable import YgbxKit

@MainActor
final class TaskSwitcherTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func setUp() {
        super.setUp()
        TaskMRU.shared.reset()
    }

    override func tearDown() {
        TaskMRU.shared.reset()
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-task-switcher-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirs.append(url)
        return url
    }

    private func entry(
        _ id: UUID,
        title: String = "task",
        project: String = "proj",
        status: SidebarRowStatus = .idle,
        current: Bool = false,
        at date: Date = Date(timeIntervalSince1970: 0)
    ) -> TaskSwitchEntry {
        TaskSwitchEntry(
            id: id,
            windowId: UUID(),
            workspaceId: UUID(),
            title: title,
            projectTitle: project,
            agent: .terminal,
            status: status,
            lastFocusedAt: date,
            isCurrent: current
        )
    }

    // MARK: - TaskMRU

    func testMRUTouchMovesToFrontAndDeduplicates() {
        let mru = TaskMRU()
        let a = UUID(), b = UUID(), c = UUID()
        mru.touch(a)
        mru.touch(b)
        mru.touch(c)
        XCTAssertEqual(mru.order, [c, b, a])
        mru.touch(a)
        XCTAssertEqual(mru.order, [a, c, b])
    }

    func testMRUPruneDropsClosedTasks() {
        let mru = TaskMRU()
        let live = UUID(), closed = UUID()
        mru.touch(live)
        mru.touch(closed)
        mru.prune(keeping: [live])
        XCTAssertEqual(mru.order, [live])
        XCTAssertNil(mru.lastTouchedAt(closed))
        XCTAssertNotNil(mru.lastTouchedAt(live))
    }

    // MARK: - Index

    func testEntriesWalkEveryWindowInDisplayOrder() {
        let store = makeTestStore()
        let first = store.workspaces[0]
        let firstSession = first.taskRows[0].session
        let second = store.addWorkspace(workingDirectory: makeTempDir())
        let secondSession = second.taskRows[0].session
        let windowId = UUID()

        let entries = TaskSwitchIndex.entries(
            windows: [.init(windowId: windowId, store: store)],
            currentSessionId: firstSession.id,
            mru: TaskMRU()
        )

        XCTAssertEqual(entries.map(\.id), [firstSession.id, secondSession.id])
        XCTAssertEqual(entries[0].projectTitle, first.title)
        XCTAssertEqual(entries[1].projectTitle, second.title)
        XCTAssertTrue(entries[0].isCurrent)
        XCTAssertFalse(entries[1].isCurrent)
        XCTAssertTrue(entries.allSatisfy { $0.windowId == windowId })
    }

    func testEntriesSpansMultipleWindows() {
        let storeA = makeTestStore()
        let storeB = makeTestStore()
        let a = storeA.workspaces[0].taskRows[0].session
        let b = storeB.workspaces[0].taskRows[0].session
        let windowA = UUID(), windowB = UUID()

        let entries = TaskSwitchIndex.entries(
            windows: [
                .init(windowId: windowA, store: storeA),
                .init(windowId: windowB, store: storeB)
            ],
            currentSessionId: b.id,
            mru: TaskMRU()
        )

        XCTAssertEqual(entries.map(\.id), [a.id, b.id])
        XCTAssertEqual(entries.map(\.windowId), [windowA, windowB])
        XCTAssertFalse(entries[0].isCurrent)
        XCTAssertTrue(entries[1].isCurrent)
    }

    func testStatusPrecedenceFollowsAttentionUnreadFailureRunningIdle() {
        let store = makeTestStore()
        let workspace = store.workspaces[0]
        let agent = AgentTemplate.builtin.first { $0.id == AgentTemplate.claudeCodeID }!
        let session = store.addTab(in: workspace, template: agent)

        session.activityState = .attention
        session.unseenResultCount = 1
        session.lastCommandExit = 1
        XCTAssertEqual(TaskSwitchIndex.status(of: session), .approval)
        XCTAssertEqual(TaskSwitchIndex.status(of: session).switchPriority, .attention)

        session.activityState = .idle
        XCTAssertEqual(TaskSwitchIndex.status(of: session), .unread)

        session.unseenResultCount = 0
        XCTAssertEqual(TaskSwitchIndex.status(of: session), .failure)

        session.lastCommandExit = nil
        session.activityState = .running
        XCTAssertEqual(TaskSwitchIndex.status(of: session), .running)

        session.activityState = .idle
        XCTAssertEqual(TaskSwitchIndex.status(of: session), .idle)
    }

    // MARK: - MRU ordering and previous task

    func testMRUOrderPinsCurrentThenMostRecentThenStableOrder() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let entries = [entry(a, current: true), entry(b), entry(c), entry(d)]
        let mru = TaskMRU()
        mru.touch(a)
        mru.touch(c)
        mru.touch(b)

        let ordered = TaskSwitchIndex.mruOrdered(entries, mru: mru)
        XCTAssertEqual(ordered.map(\.id), [a, b, c, d])
    }

    func testPreviousTaskPingPongsBetweenTheTwoMostRecentTasks() {
        let a = UUID(), b = UUID(), c = UUID()
        let mru = TaskMRU()
        mru.touch(c)
        mru.touch(a)
        mru.touch(b)
        // Current is b, so the last used task is a.
        let entries = [entry(a), entry(b, current: true), entry(c)]
        XCTAssertEqual(
            TaskSwitchIndex.previousTask(in: entries, currentSessionId: b, mru: mru)?.id,
            a
        )

        // Switching to a puts it on top of the MRU, so pressing again lands
        // back on b — repeated presses toggle the two most recent tasks.
        mru.touch(a)
        let afterSwitch = [entry(a, current: true), entry(b), entry(c)]
        XCTAssertEqual(
            TaskSwitchIndex.previousTask(in: afterSwitch, currentSessionId: a, mru: mru)?.id,
            b
        )
    }

    func testPreviousTaskFallsBackToStableNeighbourWithoutHistory() {
        let a = UUID(), b = UUID(), c = UUID()
        let entries = [entry(a, current: true), entry(b), entry(c)]
        let mru = TaskMRU()
        mru.touch(a)
        XCTAssertEqual(
            TaskSwitchIndex.previousTask(in: entries, currentSessionId: a, mru: mru)?.id,
            b
        )
    }

    func testPreviousTaskIsNilWithOnlyOneTask() {
        let a = UUID()
        XCTAssertNil(TaskSwitchIndex.previousTask(
            in: [entry(a, current: true)],
            currentSessionId: a,
            mru: TaskMRU()
        ))
    }

    // MARK: - Attention walk

    func testNextAttentionWalksPriorityOrderAndSkipsQuietTasks() {
        let current = UUID(), attentionA = UUID(), attentionB = UUID()
        let unread = UUID(), failed = UUID(), running = UUID(), idle = UUID()
        let entries = [
            entry(current, status: .idle, current: true),
            entry(attentionA, status: .input),
            entry(attentionB, status: .approval),
            entry(unread, status: .unread),
            entry(failed, status: .failure),
            entry(running, status: .running),
            entry(idle, status: .idle)
        ]

        func next(from currentId: UUID) -> UUID? {
            TaskSwitchIndex.nextAttention(in: entries, currentSessionId: currentId)?.id
        }

        XCTAssertEqual(next(from: current), attentionA)
        XCTAssertEqual(next(from: attentionA), attentionB)
        XCTAssertEqual(next(from: attentionB), unread)
        XCTAssertEqual(next(from: unread), failed)
        XCTAssertEqual(next(from: failed), running)
        // Wraps past the idle tasks back to the neediest one.
        XCTAssertEqual(next(from: running), attentionA)
    }

    func testNextAttentionIsNilWhenNothingIsWaiting() {
        let current = UUID(), idle = UUID()
        let entries = [
            entry(current, status: .idle, current: true),
            entry(idle, status: .idle)
        ]
        XCTAssertNil(TaskSwitchIndex.nextAttention(in: entries, currentSessionId: current))
    }

    // MARK: - Palette mapping

    func testPaletteItemsCarryTaskIdentityStatusAndCurrentBadge() {
        let a = UUID(), b = UUID()
        let now = Date(timeIntervalSince1970: 10_000)
        let entries = [
            entry(a, title: "重构登录流程", project: "ygbx-cli", status: .idle, current: true, at: now),
            entry(b, title: "修复支付超时", project: "api-gateway", status: .input, at: now.addingTimeInterval(-120))
        ]
        let items = TaskSwitchIndex.paletteItems(from: entries, now: now)

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, "重构登录流程")
        XCTAssertEqual(items[0].subtitle, "ygbx-cli · \(SidebarRowStatus.idle.label)")
        XCTAssertEqual(items[0].badge, YgbxTestCopy.localized("Current"))
        XCTAssertEqual(items[0].trailing, YgbxTestCopy.localized("now"))
        XCTAssertEqual(TaskSwitchIndex.sessionId(from: items[0]), a)
        XCTAssertEqual(items[1].badge, nil)
        XCTAssertEqual(TaskSwitchIndex.sessionId(from: items[1]), b)
        XCTAssertTrue(items.allSatisfy { $0.group == nil })
    }

    // MARK: - Palette matching for the task mode

    func testTaskModeQueryDoesNotOfferSaveDraft() {
        let id = UUID()
        let item = TaskSwitchIndex.paletteItems(from: [entry(id, title: "Fix login timeout", project: "ygbx")])
        let miss = PaletteIndex.match(
            query: "zzzzz",
            in: item,
            limit: 20,
            offersSaveDraft: false
        )
        XCTAssertTrue(miss.isEmpty, "a task query with no hit must not grow a command draft row")
    }

    // MARK: - Shortcuts

    func testTaskSwitcherShortcutDefaults() {
        XCTAssertEqual(ShortcutAction.taskSwitcher.defaultBinding, ShortcutBinding(key: "p", modifiers: [.command, .option]))
        XCTAssertEqual(ShortcutAction.switchLastTask.defaultBinding, ShortcutBinding(key: "`", modifiers: [.command, .option]))
        XCTAssertEqual(ShortcutAction.nextAttentionTask.defaultBinding, ShortcutBinding(key: "n", modifiers: [.command, .option]))
        XCTAssertEqual(ShortcutAction.switchLastTask.defaultBinding.display, "⌥⌘`")
        XCTAssertEqual(ShortcutAction.taskSwitcher.defaultBinding.display, "⌥⌘P")
        XCTAssertEqual(ShortcutAction.nextAttentionTask.defaultBinding.display, "⌥⌘N")
    }

    // MARK: - MRU updates from the store

    func testFocusTaskAndActivateTabRecordMRU() {
        let store = makeTestStore()
        let workspace = store.workspaces[0]
        let first = workspace.taskRows[0].session
        let second = store.addTab(in: workspace, template: .terminal)

        store.focusTask(first, in: workspace)
        XCTAssertEqual(TaskMRU.shared.order.first, first.id)
        store.focusTask(second, in: workspace)
        XCTAssertEqual(TaskMRU.shared.order.first, second.id)
        XCTAssertEqual(TaskMRU.shared.order.dropFirst().first, first.id)
    }

    /// Switching task to another folder must not promote that folder's
    /// previous active task ahead of the task the user came from: only the
    /// clicked target was ever on screen.
    func testFocusTaskAcrossFoldersDoesNotPromoteTransientActiveTask() {
        let store = makeTestStore()
        let source = store.workspaces[0]
        let cameFrom = source.taskRows[0].session

        let other = store.addWorkspace(workingDirectory: makeTempDir(), activate: false)
        let leftover = other.taskRows[0].session
        let target = store.addTab(in: other, template: .terminal, activate: false)

        TaskMRU.shared.reset()
        TaskMRU.shared.touch(cameFrom.id)
        store.focusTask(target, in: other)

        XCTAssertEqual(TaskMRU.shared.order, [target.id, cameFrom.id])
        XCTAssertFalse(TaskMRU.shared.order.contains(leftover.id))
        XCTAssertEqual(
            TaskSwitchIndex.previousTask(
                in: [
                    TaskSwitchEntry(
                        id: target.id, windowId: UUID(), workspaceId: other.id,
                        title: "target", projectTitle: other.title, agent: .terminal,
                        status: .idle, lastFocusedAt: Date(), isCurrent: true
                    ),
                    TaskSwitchEntry(
                        id: cameFrom.id, windowId: UUID(), workspaceId: source.id,
                        title: "source", projectTitle: source.title, agent: .terminal,
                        status: .idle, lastFocusedAt: Date(), isCurrent: false
                    ),
                    TaskSwitchEntry(
                        id: leftover.id, windowId: UUID(), workspaceId: other.id,
                        title: "leftover", projectTitle: other.title, agent: .terminal,
                        status: .idle, lastFocusedAt: Date(), isCurrent: false
                    ),
                ],
                currentSessionId: target.id,
                mru: .shared
            )?.id,
            cameFrom.id
        )
    }
}
