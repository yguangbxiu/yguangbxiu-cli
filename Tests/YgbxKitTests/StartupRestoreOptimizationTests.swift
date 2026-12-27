import XCTest
@testable import YgbxKit

/// Covers the cold-start optimizations: restored tabs stay dormant until
/// revealed (no git / env / probe / monitor setup for tasks the user never
/// opens), and sidebar view state (sort / dimension / filter / folded
/// folders) survives a relaunch.
@MainActor
final class StartupRestoreOptimizationTests: XCTestCase {
    private func tempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-startup-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func engine(_ session: Session) -> TestEngine {
        guard let engine = session.engine as? TestEngine else {
            preconditionFailure("expected TestEngine")
        }
        return engine
    }

    private func session(_ id: UUID, in store: WorkspaceStore) -> Session? {
        store.workspaces.flatMap { $0.root.allPanes }.flatMap(\.tabs).first { $0.id == id }
    }

    // MARK: - Deferred activation

    func testRestoredTabsStayDormantUntilRevealed() throws {
        let dirA = try tempDir("a")
        let dirB = try tempDir("b")

        // Seed a state through a live store: folder A (active) has two tabs,
        // folder B (background) has two tabs.
        let seedPersistence = InMemoryPersistence()
        let seed = makeTestStore(persistence: seedPersistence)
        let wsA = seed.addWorkspace(workingDirectory: dirA)
        let aActive = try XCTUnwrap(wsA.activeSession)
        let aHidden = seed.addTab(in: wsA, activate: false)
        let aOther = seed.addTab(in: wsA, activate: false)
        let wsB = seed.addWorkspace(workingDirectory: dirB)
        let bActive = try XCTUnwrap(wsB.activeSession)
        let bHidden = seed.addTab(in: wsB, activate: false)
        seed.activateWorkspace(wsA)
        seed.flushPersistence()
        let state = try XCTUnwrap(seedPersistence.saved)

        let restored = makeTestStore(persistence: InMemoryPersistence(initial: state))
        let rA = try XCTUnwrap(restored.workspaces.first { $0.id == wsA.id })
        let rB = try XCTUnwrap(restored.workspaces.first { $0.id == wsB.id })
        let sAActive = try XCTUnwrap(session(aActive.id, in: restored))
        let sAHidden = try XCTUnwrap(session(aHidden.id, in: restored))
        let sAOther = try XCTUnwrap(session(aOther.id, in: restored))
        let sBActive = try XCTUnwrap(session(bActive.id, in: restored))
        let sBHidden = try XCTUnwrap(session(bHidden.id, in: restored))

        // Each folder's active task is woken at restore: the folder header's
        // branch / dirty badge reads its git status.
        XCTAssertNil(sAActive.pendingActivation)
        XCTAssertNil(sBActive.pendingActivation)
        // Every other restored task waits for its first reveal.
        XCTAssertNotNil(sAHidden.pendingActivation)
        XCTAssertNotNil(sAOther.pendingActivation)
        XCTAssertNotNil(sBHidden.pendingActivation)

        // (1) The engine's first-surface callback is the reveal edge for a
        // visible pane.
        engine(sAHidden).onSurfaceCreated?()
        XCTAssertNil(sAHidden.pendingActivation)

        // (2) Explicit tab activation (sidebar click / ⌘1) wakes the task
        // without waiting for a render pass.
        restored.activateTab(sAOther, in: rA)
        XCTAssertNil(sAOther.pendingActivation)

        // (3) Folder switch wakes only the folder's active task; its hidden
        // tabs stay dormant until activated.
        restored.activateWorkspace(rB)
        XCTAssertNil(sBActive.pendingActivation)
        XCTAssertNotNil(sBHidden.pendingActivation)
        restored.activateTab(sBHidden, in: rB)
        XCTAssertNil(sBHidden.pendingActivation)
    }

    func testSetOnScreenDoesNotWakeDormantTabs() throws {
        let dirA = try tempDir("a")
        let seedPersistence = InMemoryPersistence()
        let seed = makeTestStore(persistence: seedPersistence)
        let ws = seed.addWorkspace(workingDirectory: dirA)
        let hidden = seed.addTab(in: ws, activate: false)
        seed.flushPersistence()
        let state = try XCTUnwrap(seedPersistence.saved)

        let restored = makeTestStore(persistence: InMemoryPersistence(initial: state))
        let sHidden = try XCTUnwrap(session(hidden.id, in: restored))
        XCTAssertNotNil(sHidden.pendingActivation)
        restored.setOnScreen(false)
        restored.setOnScreen(true)
        XCTAssertNotNil(sHidden.pendingActivation, "a hide/show cycle must not wake untouched tasks")
    }

    func testDuplicateMergeKeepsRestoredTabsDormant() throws {
        let dir = try tempDir("dup")
        let seedPersistence = InMemoryPersistence()
        let seed = makeTestStore(persistence: seedPersistence)
        if let home = seed.workspaces.first { seed.closeWorkspace(home) }
        seed.addWorkspace(workingDirectory: dir, reuseExistingDirectory: false)
        let duplicate = seed.addWorkspace(workingDirectory: dir, reuseExistingDirectory: false)
        let duplicateTab = try XCTUnwrap(duplicate.activeSession)
        seed.flushPersistence()
        let state = try XCTUnwrap(seedPersistence.saved)
        XCTAssertEqual(state.workspaces.count, 2, "fixture must hold a legacy duplicate pair")

        let restored = makeTestStore(persistence: InMemoryPersistence(initial: state))
        XCTAssertEqual(restored.workspaces.count, 1, "duplicates fold into one folder on restore")
        let merged = try XCTUnwrap(session(duplicateTab.id, in: restored))
        XCTAssertNotNil(
            merged.pendingActivation,
            "rewiring a duplicate during restore must not wake a task the user never opened"
        )
    }

    // MARK: - Sidebar view state persistence

    func testSidebarViewStateAndFoldedFoldersSurviveRestore() throws {
        let dirA = try tempDir("view-a")
        let dirB = try tempDir("view-b")
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        let a = store.addWorkspace(workingDirectory: dirA)
        _ = store.addWorkspace(workingDirectory: dirB)

        store.setSidebarSort(.manual)                    // project dimension
        store.setSidebarViewDimension(.conversation)
        store.setSidebarSort(.created)
        store.setSidebarSort(.created)                   // flip → 创建时间 ↓
        store.setSidebarFilter(.unread)
        store.toggleSidebarFolderCollapsed(a.id)
        store.flushPersistence()
        let saved = try XCTUnwrap(persistence.saved)

        XCTAssertEqual(saved.sidebarViewDimension, "conversation")
        XCTAssertEqual(saved.sidebarFilter, "unread")
        XCTAssertEqual(saved.sidebarSortKey, "created")
        XCTAssertEqual(saved.sidebarSortAscending, false)
        XCTAssertEqual(saved.sidebarCollapsedFolderIds, [a.id])

        let restored = makeTestStore(persistence: InMemoryPersistence(initial: saved))
        XCTAssertEqual(restored.sidebarViewDimension, .conversation)
        XCTAssertEqual(restored.sidebarFilter, .unread)
        XCTAssertEqual(restored.sidebarSortKey, .created)
        XCTAssertFalse(restored.sidebarSortAscending)
        XCTAssertEqual(restored.sidebarCollapsedFolderIds, [a.id])

        // Each dimension keeps its own remembered sort across the relaunch.
        restored.setSidebarViewDimension(.project)
        XCTAssertEqual(restored.sidebarSortKey, .manual)
        restored.setSidebarViewDimension(.conversation)
        XCTAssertEqual(restored.sidebarSortKey, .created)
        XCTAssertFalse(restored.sidebarSortAscending)

        // Expanding persists too, and closing a folder drops its id.
        restored.expandSidebarFolder(a.id)
        XCTAssertTrue(restored.sidebarCollapsedFolderIds.isEmpty)
        let b = try XCTUnwrap(restored.workspaces.first { $0.id != a.id })
        restored.toggleSidebarFolderCollapsed(b.id)
        XCTAssertEqual(restored.sidebarCollapsedFolderIds, [b.id])
        restored.closeWorkspace(b)
        XCTAssertTrue(restored.sidebarCollapsedFolderIds.isEmpty)
    }

    func testColdStartOpensOnlyTheActiveFolder() throws {
        let dirA = try tempDir("fold-a")
        let dirB = try tempDir("fold-b")
        let dirC = try tempDir("fold-c")
        let seedPersistence = InMemoryPersistence()
        let seed = makeTestStore(persistence: seedPersistence)
        // Start from an empty list so the fixture holds exactly A/B/C.
        for workspace in seed.workspaces { seed.closeWorkspace(workspace) }
        let a = seed.addWorkspace(workingDirectory: dirA)
        let b = seed.addWorkspace(workingDirectory: dirB)
        let c = seed.addWorkspace(workingDirectory: dirC)
        seed.activateWorkspace(b)
        seed.flushPersistence()
        let state = try XCTUnwrap(seedPersistence.saved)
        XCTAssertNil(state.sidebarCollapsedFolderIds, "a fresh store has no explicit fold state")

        // A state file from before fold persistence existed: the cold start
        // opens only the folder whose content is restored on screen.
        let restoredPersistence = InMemoryPersistence(initial: state)
        let restored = makeTestStore(persistence: restoredPersistence)
        XCTAssertEqual(restored.activeWorkspaceId, b.id)
        XCTAssertEqual(restored.sidebarCollapsedFolderIds, [a.id, c.id])

        // The default fold set is what gets written back on the next save,
        // so the next launch starts from the same layout.
        restored.flushPersistence()
        XCTAssertEqual(
            Set(restoredPersistence.saved?.sidebarCollapsedFolderIds ?? []),
            [a.id, c.id]
        )

        // Switching folders unfolds the destination (and only that one).
        restored.activateWorkspace(c)
        XCTAssertEqual(restored.sidebarCollapsedFolderIds, [a.id])
        // A task gesture (global switcher / shortcut) unfolds its folder too.
        let aSession = try XCTUnwrap(session(try XCTUnwrap(a.activeSession).id, in: restored))
        restored.focusTask(aSession, in: try XCTUnwrap(restored.workspaces.first { $0.id == a.id }))
        XCTAssertTrue(restored.sidebarCollapsedFolderIds.isEmpty)
    }

    func testSingleFolderColdStartStaysExpanded() throws {
        let dir = try tempDir("fold-one")
        let seedPersistence = InMemoryPersistence()
        let seed = makeTestStore(persistence: seedPersistence)
        for workspace in seed.workspaces { seed.closeWorkspace(workspace) }
        _ = seed.addWorkspace(workingDirectory: dir)
        seed.flushPersistence()
        let restored = makeTestStore(
            persistence: InMemoryPersistence(initial: try XCTUnwrap(seedPersistence.saved))
        )
        XCTAssertTrue(restored.sidebarCollapsedFolderIds.isEmpty)
    }

    func testStaleFoldedFolderIdsAreDroppedOnRestore() throws {
        let dir = try tempDir("stale")
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        let ws = store.addWorkspace(workingDirectory: dir)
        store.toggleSidebarFolderCollapsed(ws.id)
        store.flushPersistence()
        var state = try XCTUnwrap(persistence.saved)
        let ghost = UUID()
        state.sidebarCollapsedFolderIds = [ws.id, ghost]

        let restored = makeTestStore(persistence: InMemoryPersistence(initial: state))
        XCTAssertEqual(restored.sidebarCollapsedFolderIds, [ws.id])
    }

    func testDefaultViewStateIsOmittedFromSnapshot() throws {
        let dir = try tempDir("defaults")
        let persistence = InMemoryPersistence()
        let store = makeTestStore(persistence: persistence)
        for workspace in store.workspaces { store.closeWorkspace(workspace) }
        _ = store.addWorkspace(workingDirectory: dir)
        store.flushPersistence()
        let state = try XCTUnwrap(persistence.saved)

        // A store that never touched these controls writes the same bytes as
        // builds before the fields existed.
        XCTAssertNil(state.sidebarSortKey)
        XCTAssertNil(state.sidebarSortAscending)
        XCTAssertNil(state.sidebarSortByDimension)
        XCTAssertNil(state.sidebarViewDimension)
        XCTAssertNil(state.sidebarFilter)
        XCTAssertNil(state.sidebarCollapsedFolderIds)

        let restored = makeTestStore(persistence: InMemoryPersistence(initial: state))
        XCTAssertEqual(restored.sidebarViewDimension, .project)
        XCTAssertEqual(restored.sidebarFilter, .all)
        XCTAssertEqual(restored.sidebarSortKey, .updated)
        XCTAssertFalse(restored.sidebarSortAscending)
        XCTAssertTrue(restored.sidebarCollapsedFolderIds.isEmpty)
    }
}
