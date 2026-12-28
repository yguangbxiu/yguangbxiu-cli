import XCTest
@testable import YgbxKit

/// 待查看 — the bookkeeping behind the sidebar's unread guide.
///
/// The guide's *look* has no renderer here; what these pin is the accounting
/// that makes the look mean something: what counts as a result, what counts as
/// having read it, and that neither a fold nor a relaunch loses the answer.
@MainActor
final class UnreadResultTests: XCTestCase {
    private func tempDir(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-unread-\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Two folders: `background` is behind, `foreground` is active, so anything
    /// happening in the first is definitively off screen.
    private func makeTwoFolders() -> (store: WorkspaceStore, background: Workspace, foreground: Workspace) {
        let store = makeTestStore()
        // A test bundle is never the frontmost app, but a person reading the
        // sidebar always is — pin the answer so the visible/unread rule is
        // tested on its own terms instead of inheriting whatever `NSApp` state
        // an earlier test in the file left behind.
        store.isAppFrontmost = { true }
        let background = store.addWorkspace(workingDirectory: tempDir("bg"), activate: false)
        let foreground = store.addWorkspace(workingDirectory: tempDir("fg"), activate: true)
        return (store, background, foreground)
    }

    private func engine(for session: Session) -> TestEngine {
        guard let engine = session.engine as? TestEngine else {
            preconditionFailure("expected a TestEngine-backed session")
        }
        return engine
    }

    // MARK: - What counts

    func testCodexResumeAndNextTurn() throws {
        let (store, background, _) = makeTwoFolders()
        let session = try XCTUnwrap(background.activeSession)
        store.applyHookEvent(agent: .codex, event: .idle, sessionId: session.id)
        let completed = Date().addingTimeInterval(-1500)
        session.applyCodexTurn(CodexTurn(phase: .completed, timestamp: completed))
        engine(for: session).emitUserInput()
        XCTAssertEqual(SidebarRowStatus(session: session), .done)
        XCTAssertEqual(session.lastTurnEndedAt, completed)
        XCTAssertEqual(session.unseenResultCount, 0)
        XCTAssertNil(session.runningSince)

        let started = CodexTurn(phase: .started, timestamp: Date())
        session.applyCodexTurn(started)
        XCTAssertEqual(SidebarRowStatus(session: session), .running)
        XCTAssertNil(session.lastTurnCompletedAt)
        store.applyHookEvent(agent: .codex, event: .done, sessionId: session.id)
        session.applyCodexTurn(started)
        XCTAssertEqual(SidebarRowStatus(session: session), .unread)
        XCTAssertEqual(session.unseenResultCount, 1)
    }

    func testDoneOnAnOffscreenTaskCounts() throws {
        let (store, background, _) = makeTwoFolders()
        let session = try XCTUnwrap(background.activeSession)

        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        XCTAssertEqual(session.unseenResultCount, 1)

        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        XCTAssertEqual(session.unseenResultCount, 2, "two finished turns are two things to read")
    }

    func testDoneOnTheVisibleTaskIsNotUnread() throws {
        let (store, _, foreground) = makeTwoFolders()
        let session = try XCTUnwrap(foreground.activeSession)

        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        XCTAssertEqual(
            session.unseenResultCount, 0,
            "a result landing on the row you are looking at has been read"
        )
    }

    func testProgramStatusDoneBooksAResultToo() throws {
        // The store has to outlive the emit: `noteTurnResultReady` is reached
        // through its weak self, so dropping the last reference first would
        // silently lose the count (the session would still stamp its ✓, which
        // is exactly why this test used to fail only when run in file order).
        let (store, background, _) = makeTwoFolders()
        let session = try XCTUnwrap(background.activeSession)

        withExtendedLifetime(store) {
            engine(for: session).emitProgramStatus(.done)
            XCTAssertEqual(session.unseenResultCount, 1, "a TUI's own turn end is the same event")

            engine(for: session).emitProgramStatus(.error)
            XCTAssertEqual(session.unseenResultCount, 2)
        }
    }

    func testAttentionAndRunningDoNotCount() throws {
        let (store, background, _) = makeTwoFolders()
        let session = try XCTUnwrap(background.activeSession)

        store.applyHookEvent(agent: .claudeCode, event: .attention, sessionId: session.id)
        store.applyHookEvent(agent: .claudeCode, event: .running, sessionId: session.id)
        XCTAssertEqual(session.unseenResultCount, 0, "only a finished turn is a result")
    }

    // MARK: - What clears it

    func testFocusingTheTaskClearsIt() throws {
        let (store, background, _) = makeTwoFolders()
        let session = try XCTUnwrap(background.activeSession)
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        XCTAssertEqual(session.unseenResultCount, 2)

        store.focusTask(session, in: background)
        XCTAssertEqual(session.unseenResultCount, 0, "opening the task is the read")
    }

    func testActivatingTheFolderClearsItsActiveTask() throws {
        let (store, background, _) = makeTwoFolders()
        let session = try XCTUnwrap(background.activeSession)
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        XCTAssertEqual(session.unseenResultCount, 1)

        store.activateWorkspace(background)
        XCTAssertEqual(session.unseenResultCount, 0, "the folder switch put the task on screen")
    }

    /// A task-jump gesture (`revealTab`) switches folder before focusing its
    /// own target: the folder's previously-active task never reached the
    /// screen, so `markingActiveSeen: false` must leave its unread alone.
    func testActivatingFolderForATaskJumpDoesNotClearItsPreviousTask() throws {
        let (store, background, _) = makeTwoFolders()
        let sitting = try XCTUnwrap(background.activeSession)
        let target = store.addTab(
            in: background,
            template: .terminal,
            customTitle: "jump target",
            activate: false
        )
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: sitting.id)
        XCTAssertEqual(sitting.unseenResultCount, 1)

        store.activateWorkspace(background, markingActiveSeen: false)
        store.activateTab(target, in: background)

        XCTAssertEqual(sitting.unseenResultCount, 1)
        XCTAssertEqual(target.unseenResultCount, 0)
    }

    func testReturningToTheForegroundClearsTheActiveTask() throws {
        let (store, _, foreground) = makeTwoFolders()
        let session = try XCTUnwrap(foreground.activeSession)
        session.unseenResultCount = 3  // as if it had piled up while ygbx was hidden

        store.markActiveTaskSeen()
        XCTAssertEqual(session.unseenResultCount, 0)
    }

    func testReadingOneTaskLeavesItsSiblingsAlone() throws {
        let (store, background, _) = makeTwoFolders()
        let session = try XCTUnwrap(background.activeSession)
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)

        store.activateWorkspace(background)
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: session.id)
        XCTAssertEqual(
            session.unseenResultCount, 0,
            "the folder switch read the first result; the second lands while it is visible"
        )
    }

    /// Clicking one task in a folder you are *not* in.
    ///
    /// The folder brings up whatever task it had left active for a single
    /// render commit, then the click redirects the pane to its own row. That
    /// first task never reached the screen, so its results are still unread —
    /// and clearing them is how the row you did *not* click used to lose its
    /// badge, wash and sweep the moment you clicked its sibling.
    func testFocusingOneTaskDoesNotClearTheFoldersPreviousTask() throws {
        let (store, background, _) = makeTwoFolders()
        let sitting = try XCTUnwrap(background.activeSession)
        let clicked = store.addTab(
            in: background,
            template: .terminal,
            customTitle: "让用户选择",
            activate: false
        )
        clicked.activityState = .attention
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: sitting.id)
        XCTAssertEqual(sitting.unseenResultCount, 1)

        store.focusTask(clicked, in: background)

        XCTAssertEqual(
            sitting.unseenResultCount, 1,
            "the row the folder left active was replaced before it rendered"
        )
        XCTAssertEqual(background.activeSession?.id, clicked.id, "the clicked row is on screen")
    }

    /// Same rule for the other gestures that activate a folder *for* a row:
    /// splitting / restoring / dropping a tab all land on a task of their own,
    /// so the folder's previous row must keep its debt.
    func testSplittingATaskDoesNotClearTheFoldersPreviousTask() throws {
        let (store, background, _) = makeTwoFolders()
        let sitting = try XCTUnwrap(background.activeSession)
        let clicked = store.addTab(
            in: background,
            template: .terminal,
            activate: false
        )
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: sitting.id)

        store.addSideTask(to: clicked, in: background)

        XCTAssertEqual(
            sitting.unseenResultCount, 1,
            "the split lands on the clicked row's block, not on the folder's old row"
        )
    }

    // MARK: - Project aggregate

    func testProjectCountIncludesSideTasks() throws {
        let (store, background, foreground) = makeTwoFolders()
        let main = try XCTUnwrap(background.activeSession)
        store.addSideTask(to: main, in: background)
        XCTAssertEqual(background.taskRows.count, 2, "a side task should have been split out")

        store.activateWorkspace(foreground)  // nothing in `background` is on screen now

        for row in background.taskRows {
            engine(for: row.session).emitProgramStatus(.done)
        }

        XCTAssertEqual(main.unseenResultCount, 1)
        XCTAssertEqual(
            background.unseenResultCount, 2,
            "the folder head must count folded rows and side tasks, not just the visible one"
        )
    }

    // MARK: - Persistence

    func testUnreadSurvivesARelaunch() throws {
        let dir = tempDir("restore")
        let tab = PersistedTab(
            id: UUID(),
            agentId: "terminal",
            currentDirectoryPath: dir.path,
            unseenResultCount: 2
        )
        let pane = PersistedPane(id: UUID(), tabs: [tab], activeTabId: tab.id)
        let node = PersistedPaneNode(id: pane.id, kind: .pane(pane))
        let workspace = PersistedWorkspace(
            id: UUID(),
            workingDirectoryPath: dir.path,
            root: node
        )
        let state = PersistedState(workspaces: [workspace], activeWorkspaceId: workspace.id)
        // Round-trip through JSON so the decoder actually sees the raw value.
        let decoded = try JSONDecoder().decode(
            PersistedState.self,
            from: JSONEncoder().encode(state)
        )

        let store = makeTestStore(persistence: InMemoryPersistence(initial: decoded))
        let restored = try XCTUnwrap(store.active?.activeSession)
        XCTAssertEqual(
            restored.unseenResultCount, 2,
            "quitting is not reading — the badge is still owed"
        )
    }

    func testPersistedTabOmitsAZeroCount() {
        let blank = PersistedTab(id: UUID(), agentId: "terminal", currentDirectoryPath: "/tmp")
        XCTAssertNil(blank.unseenResultCount, "a read task should not write the key")

        let session = Session(
            id: UUID(),
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.unseenResultCount = 0
        XCTAssertNil(PersistedTab(session).unseenResultCount)

        session.unseenResultCount = 2
        XCTAssertEqual(PersistedTab(session).unseenResultCount, 2)
    }
}
