import XCTest
@testable import YgbxKit

/// The task tree's contract: one block per live session, side tasks parented
/// one level deep, and archiving that keeps the conversation without keeping
/// the block.
@MainActor
final class TaskTreeTests: XCTestCase {
    private let project = URL(fileURLWithPath: "/tmp/task-tree-project")

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }

    private func makeStore() -> WorkspaceStore {
        makeTestStore()
    }

    private func firstPane(_ ws: Workspace) -> Pane {
        guard let pane = ws.root.firstPane else { preconditionFailure("expected a pane") }
        return pane
    }

    // MARK: - Tree shape

    func testFreshProjectHasExactlyOneMainRow() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let rows = ws.taskRows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.isSide, false)
        XCTAssertEqual(rows.first?.paneId, firstPane(ws).id)
    }

    func testSplitPaneCreatesASideTaskParentedToTheMainTask() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab

        let newPane = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = newPane?.activeTab

        XCTAssertNotNil(side)
        XCTAssertEqual(side?.parentId, main?.id)
        XCTAssertEqual(side?.kind, .side)
        XCTAssertEqual(ws.taskRows.map(\.id), [main?.id, side?.id].compactMap { $0 })
    }

    func testSplittingASideTaskReparentsToTheSameMainTask() {
        // 子任务只有一层: a split of a side task becomes a sibling, not a
        // grandchild — otherwise the sidebar would grow a third level the
        // design explicitly rules out.
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab
        let sidePane = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)

        let grandchildPane = store.splitPane(sidePane!, orientation: .horizontal, in: ws)
        let grandchild = grandchildPane?.activeTab

        XCTAssertEqual(grandchild?.parentId, main?.id)
        XCTAssertNotEqual(grandchild?.parentId, sidePane?.activeTab?.id)
        XCTAssertEqual(ws.taskRows.filter(\.isSide).count, 2)
    }

    func testTaskRowsKeepSideTasksNextToTheirMainTask() {
        // DFS order alone interleaves splits (main, side2, side1). The row
        // list regroups so a main task is always followed by its own side
        // tasks — the order the sidebar draws.
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)

        // Split the main block again: its node is now a split, so the new
        // pane lands inside the first child and DFS alone would put it
        // between the first side task and the second.
        let mainPane = ws.root.allPanes.first { $0.activeTab?.id == main?.id }
        _ = store.splitPane(mainPane!, orientation: .vertical, in: ws)

        let rows = ws.taskRows
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.id, main?.id)
        XCTAssertEqual(rows.dropFirst().filter(\.isSide).count, 2)
        XCTAssertTrue(
            rows.dropFirst().allSatisfy { $0.session.parentId == main?.id },
            "every side row belongs to the main task, even after the main block is split"
        )
    }

    func testAddMainTaskStartsAPeerRow() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let peer = store.addMainTask(in: ws)?.activeTab

        XCTAssertNotNil(peer)
        XCTAssertNil(peer?.parentId)
        XCTAssertEqual(ws.taskRows.filter { !$0.isSide }.count, 2)
    }

    // MARK: - Pinning

    func testPinnedMainTaskLeadsTheMainBucket() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        let peer = store.addMainTask(in: ws)!.activeTab!
        XCTAssertEqual(ws.taskRows.map(\.id), [main.id, peer.id])

        store.setPinned(true, for: peer)
        XCTAssertEqual(ws.taskRows.map(\.id), [peer.id, main.id], "a pinned main task leads its siblings")

        store.setPinned(false, for: peer)
        XCTAssertEqual(ws.taskRows.map(\.id), [main.id, peer.id], "unpinning returns the manual order")
    }

    func testPinnedSideTaskLeadsItsSiblingsUnderTheSameParent() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let mainPane = ws.root.allPanes.first { $0.activeTab?.id == main.id }!
        _ = store.splitPane(mainPane, orientation: .vertical, in: ws)

        let sideIds = ws.taskRows.filter(\.isSide).map(\.id)
        XCTAssertEqual(sideIds.count, 2)
        let target = ws.taskRows.first { $0.id == sideIds.last }!.session

        store.setPinned(true, for: target)
        XCTAssertEqual(
            ws.taskRows.map(\.id),
            [main.id, target.id, sideIds.first!],
            "the pinned side task leads its own bucket and stays under its main task"
        )
    }

    func testPinnedFlagsRoundTripAndRestore() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let side = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)!.activeTab!
        store.setPinned(true, for: ws)
        store.setPinned(true, for: side)

        let data = try JSONEncoder().encode(PersistedWorkspace(ws))
        let decoded = try JSONDecoder().decode(PersistedWorkspace.self, from: data)
        XCTAssertEqual(decoded.pinned, true, "a pinned project writes the flag")

        let state = PersistedState(
            workspaces: [decoded],
            activeWorkspaceId: ws.id,
            sidebarMode: .full
        )
        let restored = WorkspaceStore(
            persistence: InMemoryPersistence(initial: state),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true }
        )

        XCTAssertEqual(restored.workspaces.first?.isPinned, true)
        XCTAssertEqual(
            restored.workspaces.first?.taskRows.first { $0.id == side.id }?.session.isPinned,
            true
        )
    }

    func testArchivingAPinnedSideTaskClearsThePin() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        store.setPinned(true, for: side)

        XCTAssertTrue(store.archiveTask(side, in: ws))

        XCTAssertFalse(side.isPinned, "an archived task must not come back pinned")
    }

    func testFocusTaskActivatesTheOwningBlock() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab
        let sidePane = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)!

        store.focusTask(main!, in: ws)
        XCTAssertEqual(ws.activePaneId, firstPane(ws).id)

        store.focusTask(sidePane.activeTab!, in: ws)
        XCTAssertEqual(ws.activePaneId, sidePane.id)
    }

    // MARK: - Archive / restore

    func testFirstPromptNamesTheTaskAndNeverOverwritesARename() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let session = ws.taskRows[0].session

        store.applyUserPrompt("修复登录跳转失败。顺便补一下回归测试", sessionId: session.id)
        XCTAssertEqual(ws.taskTitles[session.id], "修复登录跳转失败")

        store.applyUserPrompt("第二句不应该改名字", sessionId: session.id)
        XCTAssertEqual(ws.taskTitles[session.id], "修复登录跳转失败", "only the opening prompt names the task")

        store.renameTab(session, to: "登录问题")
        XCTAssertEqual(ws.taskTitles[session.id], "登录问题", "a user rename outranks the prompt title")

        store.renameTab(session, to: "")
        XCTAssertEqual(ws.taskTitles[session.id], "修复登录跳转失败", "clearing the rename falls back to the first prompt")
    }

    func testConversationTitleTakesTheFirstSentenceAndCapsIt() {
        XCTAssertEqual(
            TaskTitles.conversationTitle(from: "Fix the login bug. Also add tests."),
            "Fix the login bug"
        )
        XCTAssertEqual(
            TaskTitles.conversationTitle(from: "第一句。第二句"),
            "第一句"
        )
        XCTAssertNil(TaskTitles.conversationTitle(from: "   \n  "))

        let long = String(repeating: "a", count: 100)
        let title = TaskTitles.conversationTitle(from: long)
        XCTAssertEqual(title?.count, 55, "54 characters plus the ellipsis")
        XCTAssertTrue(title?.hasSuffix("…") == true)
    }

    func testLastLiveTaskDetection() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        XCTAssertTrue(store.isLastLiveTask(main, in: ws))

        let side = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)!.activeTab!
        XCTAssertFalse(store.isLastLiveTask(main, in: ws))
        XCTAssertFalse(store.isLastLiveTask(side, in: ws))

        side.hasMeaningfulActivity = true
        store.archiveTask(side, in: ws)
        XCTAssertTrue(store.isLastLiveTask(main, in: ws), "the survivor becomes the last task again")
    }

    func testLastTaskCanBeArchivedAndFolderStaysOpenUntilAsked() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        main.hasMeaningfulActivity = true

        XCTAssertTrue(store.canArchiveTask(main, in: ws), "even a folder's only task is archiveable now")
        XCTAssertTrue(store.archiveTask(main, in: ws))

        XCTAssertTrue(store.workspaces.contains { $0.id == ws.id }, "the empty folder is not closed behind the user's back")
        XCTAssertEqual(ws.root.allPanes.flatMap(\.tabs).count, 0)
        XCTAssertTrue(ws.archivedTasks.contains { $0.id == main.id })
        let request = store.pendingLastTaskFolderClose
        XCTAssertEqual(request?.id, ws.id)
        XCTAssertEqual(request?.action, .archived)
        XCTAssertEqual(request?.taskTitle, "Terminal 1")
        XCTAssertEqual(request?.folderTitle, project.lastPathComponent)
    }

    func testKeepingTheFolderAfterArchivingItsLastTaskLeavesItOpen() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        main.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(main, in: ws))

        store.keepFolderAfterLastTask()

        XCTAssertNil(store.pendingLastTaskFolderClose)
        XCTAssertTrue(store.workspaces.contains { $0.id == ws.id })
        XCTAssertTrue(store.closedWorkspaceArchives.isEmpty)
        XCTAssertEqual(store.archivedTaskEntries.count, 1, "the archive is still reachable from the global fold")
    }

    func testClosingTheFolderAfterArchivingItsLastTaskStashesTheArchive() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        main.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(main, in: ws))

        store.confirmCloseAfterLastTask()

        XCTAssertNil(store.pendingLastTaskFolderClose)
        XCTAssertFalse(store.workspaces.contains { $0.id == ws.id })
        XCTAssertEqual(store.closedWorkspaceArchives.count, 1)
        XCTAssertEqual(store.archivedTaskEntries.count, 1)
    }

    // MARK: - Archive row identity (glyph + time)

    /// The archive row shows the agent glyph straight off `ArchivedTask.agent`.
    /// That lookup must match the one restore uses, or the row would show one
    /// agent and bring back another. Terminal is the honest fallback for an
    /// id no longer in Settings.
    func testArchivedTaskResolvesItsAgentAndFallsBackToTerminal() {
        let known = AgentTemplate.builtin.first { !$0.isShell }!
        let at = Date(timeIntervalSince1970: 1000)
        let knownTask = ArchivedTask(
            id: UUID(),
            agentId: known.id,
            currentDirectoryPath: "/tmp",
            archivedAt: at
        )
        XCTAssertEqual(knownTask.agent.id, known.id)
        XCTAssertEqual(knownTask.agent.iconAsset, known.iconAsset)
        XCTAssertEqual(knownTask.archivedAt, at)

        let orphan = ArchivedTask(
            id: UUID(),
            agentId: "agent-removed-from-settings",
            currentDirectoryPath: "/tmp",
            archivedAt: at
        )
        XCTAssertEqual(orphan.agent.id, AgentTemplate.terminal.id)
    }

    /// Archiving stamps the time the row displays; a restored task must carry
    /// the record's agent, not the folder's current default.
    func testArchiveKeepsTheAgentAndTimeTheRowDisplays() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let task = firstPane(ws).activeTab!
        task.hasMeaningfulActivity = true
        let agentId = task.agent.id
        let at = Date(timeIntervalSince1970: 2000)

        XCTAssertTrue(store.archiveTask(task, in: ws, now: at))
        let entry = try XCTUnwrap(store.archivedTaskEntries.first)
        XCTAssertEqual(entry.task.agentId, agentId)
        XCTAssertEqual(entry.task.agent.id, agentId)
        XCTAssertEqual(entry.task.archivedAt, at)
    }

    func testDeletingTheLastTaskAlsoAsksWhetherToCloseTheFolder() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!

        XCTAssertTrue(store.deleteTaskRecord(main, in: ws))

        XCTAssertTrue(store.workspaces.contains { $0.id == ws.id })
        XCTAssertEqual(ws.root.allPanes.flatMap(\.tabs).count, 0)
        XCTAssertTrue(ws.archivedTasks.isEmpty)
        XCTAssertEqual(store.pendingLastTaskFolderClose?.action, .deleted)
        XCTAssertFalse(store.canReopenClosedTab, "a deleted last task stays out of the reopen stack")

        store.confirmCloseAfterLastTask()
        XCTAssertFalse(store.workspaces.contains { $0.id == ws.id })
        XCTAssertTrue(store.closedWorkspaceArchives.isEmpty, "deleting leaves no archive to stash")
    }

    func testArchivingTheLastWorktreeTaskAsksThenRoutesToTheRemovalSheet() {
        let store = makeStore()
        let source = store.addWorkspace(workingDirectory: project)
        let worktree = store.addWorkspace(
            workingDirectory: project.appendingPathComponent("wt"),
            worktreeParent: source,
            worktreeBranch: "feat/last-task"
        )
        let task = firstPane(worktree).activeTab!

        XCTAssertTrue(store.archiveTask(task, in: worktree))
        XCTAssertEqual(store.pendingLastTaskFolderClose?.id, worktree.id)
        XCTAssertTrue(store.workspaces.contains { $0.id == worktree.id })

        store.confirmCloseAfterLastTask()

        XCTAssertNil(store.pendingLastTaskFolderClose)
        XCTAssertEqual(store.pendingRemovalRequest?.id, worktree.id, "the worktree's own removal confirm still runs")
        XCTAssertTrue(store.workspaces.contains { $0.id == worktree.id }, "nothing is removed until that sheet confirms")
    }

    func testMainTaskCanBeArchivedWhenAnotherBlockRemains() {
        // Prototype parity: 归档 is offered on every row, not just side tasks,
        // as long as the project still has a block to show afterwards.
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        let peer = store.addMainTask(in: ws)!.activeTab!
        main.hasMeaningfulActivity = true

        XCTAssertTrue(store.canArchiveTask(main, in: ws))
        XCTAssertTrue(store.archiveTask(main, in: ws))

        XCTAssertTrue(ws.archivedTasks.contains { $0.id == main.id })
        XCTAssertEqual(ws.taskRows.map(\.id), [peer.id])
        XCTAssertEqual(ws.activeSession?.id, peer.id, "focus lands on the surviving block")
        XCTAssertNil(store.pendingLastTaskFolderClose, "a folder that still has a task needs no close question")
    }

    func testArchiveTaskKeepsTheRecordAndCollapsesTheBlock() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        let sideTitle = TaskTreeView.displayTitles(for: ws.taskRows, in: ws)[side.id]
        let panesBefore = ws.root.allPanes.count
        side.hasMeaningfulActivity = true

        XCTAssertTrue(store.archiveTask(side, in: ws))

        XCTAssertEqual(ws.root.allPanes.count, panesBefore - 1, "the block collapses")
        XCTAssertNil(ws.taskRows.first { $0.id == side.id }, "an archived task leaves the live tree")
        XCTAssertEqual(ws.archivedTasks.count, 1)
        XCTAssertEqual(ws.archivedTasks.first?.id, side.id)
        XCTAssertEqual(ws.archivedTasks.first?.title, sideTitle)
        XCTAssertEqual(ws.archivedTasks.first?.kind, .side)
    }

    func testArchivingATaskThatWasNeverUsedLeavesNoRecord() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        XCTAssertFalse(side.hasMeaningfulActivity)

        XCTAssertTrue(store.archiveTask(side, in: ws))

        XCTAssertTrue(ws.archivedTasks.isEmpty, "a never-touched task is closed, not archived")
        XCTAssertNil(ws.taskRows.first { $0.id == side.id })
    }

    func testGlobalArchiveGathersEveryProjectNewestFirst() {
        let store = makeStore()
        let secondDir = project.appendingPathComponent("b")
        try? FileManager.default.createDirectory(at: secondDir, withIntermediateDirectories: true)
        let a = store.addWorkspace(workingDirectory: project)
        let b = store.addWorkspace(workingDirectory: secondDir)

        _ = store.splitPane(firstPane(a), orientation: .horizontal, in: a)
        _ = store.splitPane(firstPane(b), orientation: .horizontal, in: b)
        let older = a.taskRows.first(where: \.isSide)!.session
        let newer = b.taskRows.first(where: \.isSide)!.session
        older.hasMeaningfulActivity = true
        newer.hasMeaningfulActivity = true

        store.archiveTask(older, in: a, now: Date(timeIntervalSince1970: 100))
        store.archiveTask(newer, in: b, now: Date(timeIntervalSince1970: 200))

        let entries = store.archivedTaskEntries
        XCTAssertEqual(entries.count, 2, "one list across projects")
        XCTAssertEqual(entries.first?.task.id, newer.id, "newest first")
        XCTAssertEqual(
            entries.first?.workspacePath,
            canonicalDiskPath(secondDir).path
        )

        store.restoreArchivedEntry(entries.first!)
        XCTAssertEqual(store.archivedTaskEntries.count, 1)
    }

    func testClosingAFolderKeepsItsArchiveAndRestoreReopensIt() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let workspaceCountBefore = store.workspaces.count
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        side.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(side, in: ws))
        XCTAssertEqual(ws.archivedTasks.count, 1)

        store.closeWorkspace(ws)

        XCTAssertFalse(store.workspaces.contains { $0.id == ws.id })
        XCTAssertEqual(store.workspaces.count, workspaceCountBefore - 1)
        XCTAssertEqual(store.closedWorkspaceArchives.count, 1, "the folder's archive outlives the row")
        let entries = store.archivedTaskEntries
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.workspaceTitle, project.lastPathComponent)
        guard let source = entries.first?.source, case .closed = source else {
            return XCTFail("a closed folder's entry must not point at a dead workspace")
        }

        store.restoreArchivedEntry(entries.first!)

        XCTAssertEqual(store.workspaces.count, workspaceCountBefore, "restoring reopens the folder")
        let reopened = store.workspaces.first { $0.workingDirectory.standardizedFileURL.path == project.standardizedFileURL.path }
        XCTAssertEqual(reopened?.taskRows.count, 1, "the seed shell is replaced by the restored task")
        XCTAssertTrue(store.archivedTaskEntries.isEmpty)
        XCTAssertTrue(store.closedWorkspaceArchives.isEmpty)
    }

    func testClosedArchiveRoundTripsThroughStateJSON() throws {
        let archive = ClosedWorkspaceArchive(
            id: UUID(),
            workingDirectoryPath: project.path,
            rootPath: project.path,
            customTitle: "收藏夹",
            sshRemoteHost: nil,
            isPinned: true,
            tasks: [
                ArchivedTask(
                    id: UUID(),
                    agentId: "claude",
                    conversationId: "11111111-2222-3333-4444-555555555555",
                    currentDirectoryPath: project.path,
                    title: "被关掉的项目里的会话",
                    hasMeaningfulActivity: true,
                    archivedAt: Date(timeIntervalSince1970: 100)
                ),
            ]
        )
        let state = PersistedState(
            workspaces: [],
            activeWorkspaceId: nil,
            sidebarMode: .full,
            closedArchives: [archive]
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedState.self, from: data)

        XCTAssertEqual(decoded.closedArchives, [archive])

        let store = WorkspaceStore(
            persistence: InMemoryPersistence(initial: decoded),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true }
        )
        XCTAssertEqual(store.archivedTaskEntries.count, 1, "a closed folder's archive is visible after relaunch")
        XCTAssertEqual(store.archivedTaskEntries.first?.workspaceTitle, "收藏夹")
    }

    func testDeletingAnArchivedEntryRemovesTheRecord() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        side.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(side, in: ws))
        XCTAssertEqual(store.archivedTaskEntries.count, 1)

        // Delete rather than restore: the record is gone from the app, not
        // merely un-expanded, and nothing else in the folder is touched.
        store.deleteArchivedEntry(store.archivedTaskEntries[0])

        XCTAssertTrue(ws.archivedTasks.isEmpty)
        XCTAssertTrue(store.archivedTaskEntries.isEmpty)
        XCTAssertEqual(ws.taskRows.count, 1, "the archive never held the live block")
    }

    func testDeletingAClosedFoldersArchiveDropsItsStash() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        side.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(side, in: ws))
        store.closeWorkspace(ws)
        XCTAssertEqual(store.closedWorkspaceArchives.count, 1)

        store.deleteArchivedEntry(try! XCTUnwrap(store.archivedTaskEntries.first))

        XCTAssertTrue(store.closedWorkspaceArchives.isEmpty, "an emptied stash is dropped with its last record")
        XCTAssertTrue(store.archivedTaskEntries.isEmpty)
    }

    func testDeletingALiveTaskRecordKeepsNoArchiveOrReopenEntry() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        side.hasMeaningfulActivity = true

        XCTAssertTrue(store.deleteTaskRecord(side, in: ws))

        XCTAssertNil(ws.taskRows.first { $0.id == side.id }, "the block leaves the tree")
        XCTAssertTrue(ws.archivedTasks.isEmpty, "deleting must not mint an 已归档 record")
        XCTAssertFalse(store.canReopenClosedTab, "⌘⇧T must not resurrect a deleted record")
    }

    func testRestoreArchivedTaskLandsBackUnderItsParent() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        side.hasMeaningfulActivity = true
        store.archiveTask(side, in: ws)
        let record = ws.archivedTasks[0]

        let restored = store.restoreArchivedTask(record, in: ws)

        XCTAssertNotNil(restored)
        XCTAssertEqual(restored?.parentId, main.id)
        XCTAssertEqual(restored?.kind, .side)
        XCTAssertEqual(restored?.customTitle, record.title)
        XCTAssertTrue(ws.archivedTasks.isEmpty, "restoring consumes the record")
        XCTAssertEqual(ws.taskRows.count, 2)
    }

    // MARK: - Row titles

    func testRowTitlesNeverRepeatTheProjectName() {
        // `Session.title` falls back to the cwd's last path component, which at
        // the project root IS the project name — three tasks used to draw four
        // identical rows. Rows at the root are named after their agent instead.
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.addMainTask(in: ws)

        let titles = TaskTreeView.displayTitles(for: ws.taskRows, in: ws)

        XCTAssertEqual(Set(titles.values), ["Terminal 1", "Terminal 2"])
        XCTAssertFalse(titles.values.contains(ws.title))
    }

    func testRowTitleStaysStableWhenTheCwdChanges() {
        // A task's name is fixed at creation; `cd src` must not rename it.
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let sub = project.appendingPathComponent("src")
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let moved = store.addTab(in: ws, template: .terminal, initialCwd: sub)

        XCTAssertEqual(TaskTreeView.displayTitles(for: ws.taskRows, in: ws)[moved.id], "Terminal 2")

        moved.currentDirectory = project.appendingPathComponent("elsewhere")
        XCTAssertEqual(
            TaskTreeView.displayTitles(for: ws.taskRows, in: ws)[moved.id],
            "Terminal 2",
            "the birth name does not follow the cwd"
        )
    }

    func testDeletingATaskDoesNotRenumberItsSiblings() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let first = ws.taskRows[0].session
        let second = store.addMainTask(in: ws)!.activeTab!
        let third = store.addMainTask(in: ws)!.activeTab!

        XCTAssertEqual(TaskTreeView.displayTitles(for: ws.taskRows, in: ws)[second.id], "Terminal 2")
        XCTAssertEqual(TaskTreeView.displayTitles(for: ws.taskRows, in: ws)[third.id], "Terminal 3")

        first.hasMeaningfulActivity = true
        XCTAssertTrue(store.archiveTask(first, in: ws))

        let afterDelete = TaskTreeView.displayTitles(for: ws.taskRows, in: ws)
        XCTAssertEqual(afterDelete[second.id], "Terminal 2", "deleting Terminal 1 must not rename Terminal 2")
        XCTAssertEqual(afterDelete[third.id], "Terminal 3")

        let fourth = store.addMainTask(in: ws)!.activeTab!
        XCTAssertEqual(fourth.assignedTitle, "Terminal 4", "new tasks take max+1, never a freed number")
    }

    func testCustomTitleBeatsTheGeneratedOne() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let session = ws.taskRows[0].session
        store.renameTab(session, to: "跑回归")

        let titles = TaskTreeView.displayTitles(for: ws.taskRows, in: ws)

        XCTAssertEqual(titles[session.id], "跑回归")
    }

    // MARK: - Pages

    func testSiblingTasksLiveOnSeparatePagesInsteadOfOneSplit() {
        // The prototype shows one task's page at a time. Before pages existed,
        // a second main task added a vertical split and both tasks shared the
        // screen top/bottom.
        let store = makeStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        let first = workspace.taskRows[0].session
        let second = store.addMainTask(in: workspace)!.activeTab!

        XCTAssertEqual(workspace.pages.count, 2)
        XCTAssertTrue(workspace.pages.allSatisfy { $0.root.allPanes.count == 1 })

        store.focusTask(first, in: workspace)
        XCTAssertEqual(workspace.activePageId, first.id)

        store.focusTask(second, in: workspace)
        XCTAssertEqual(workspace.activePageId, second.id)
    }

    func testASideTaskSharesItsParentPage() {
        let store = makeStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        let main = workspace.taskRows[0].session
        let side = store.addSideTask(to: main, in: workspace)!.activeTab!

        XCTAssertEqual(workspace.pages.count, 1, "a side task is not its own page")
        XCTAssertEqual(workspace.pages[0].root.allPanes.count, 2, "it splits inside the page")
        XCTAssertEqual(workspace.activePageId, main.id, "focusing a side task keeps its page")
        _ = side
    }

    // MARK: - Project titles

    func testProjectRowKeepsTheFolderNameWhenAnAgentRenamesTheTab() {
        // A running agent rewrites the terminal's OSC title to its own
        // conversation name. The project row must not follow it — that renamed
        // the folder out from under the user mid-task.
        let store = makeStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        workspace.activeSession?.terminalTitle = "模型功能优化建议"

        XCTAssertEqual(workspace.title, "task-tree-project")
    }

    func testSSHProjectStillMirrorsTheRemoteTitle() {
        // The local spawn directory of an SSH workspace says nothing about the
        // remote, so there the reported title IS the right name.
        let store = makeStore()
        let workspace = store.addWorkspace(workingDirectory: project, sshRemoteHost: "dev@box")
        workspace.activeSession?.terminalTitle = "dev@box: ~/app"

        XCTAssertEqual(workspace.title, "dev@box: ~/app")
    }

    // MARK: - Opening the same folder twice

    func testAddingAWorkspaceWithoutADirectoryStillMakesANewRow() {
        // The dedupe is keyed on an explicit directory. `addWorkspace()` with
        // none is the programmatic "another one here" that the store's seed,
        // Duplicate and the tests rely on — the UI paths that used to call it
        // (⌘N, the sidebar ＋) open the folder picker instead.
        let store = makeStore()
        let baseline = store.workspaces.count
        _ = store.addWorkspace(workingDirectory: project)

        let second = store.addWorkspace()

        XCTAssertNotNil(second)
        XCTAssertEqual(store.workspaces.count, baseline + 2)
    }

    func testOpeningAnAlreadyOpenFolderFocusesItInsteadOfDuplicating() {
        // A fresh store seeds one workspace at $HOME, so counts are relative.
        let store = makeStore()
        let baseline = store.workspaces.count
        let first = store.addWorkspace(workingDirectory: project)
        _ = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp"))

        let again = store.addWorkspace(workingDirectory: project)

        XCTAssertEqual(store.workspaces.count, baseline + 2, "the second open must not add a row")
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(store.activeWorkspaceId, first.id, "it brings the project forward")
    }

    func testDedupeStillMatchesAfterTheShellWanderedIntoASubdirectory() {
        // `workingDirectory` follows the active tab's `cd`; the project root is
        // what "is this folder open?" has to compare against.
        let store = makeStore()
        let baseline = store.workspaces.count
        let workspace = store.addWorkspace(workingDirectory: project)
        workspace.workingDirectory = project.appendingPathComponent("src")

        let again = store.addWorkspace(workingDirectory: project)

        XCTAssertEqual(store.workspaces.count, baseline + 1)
        XCTAssertEqual(again.id, workspace.id)
    }

    func testDuplicateWorkspaceStillMakesASecondRowOnPurpose() {
        let store = makeStore()
        let baseline = store.workspaces.count
        let workspace = store.addWorkspace(workingDirectory: project)

        let copy = store.duplicateWorkspace(workspace)

        XCTAssertEqual(store.workspaces.count, baseline + 2)
        XCTAssertNotEqual(copy.id, workspace.id)
    }

    func testASymlinkedSpellingOfTheSameFolderIsNotANewProject() throws {
        let store = makeStore()
        let baseline = store.workspaces.count
        let workspace = store.addWorkspace(workingDirectory: project)

        let link = FileManager.default.temporaryDirectory
            .appendingPathComponent("task-tree-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
        defer { try? FileManager.default.removeItem(at: link) }

        let again = store.addWorkspace(workingDirectory: link)

        XCTAssertEqual(store.workspaces.count, baseline + 1)
        XCTAssertEqual(again.id, workspace.id)
    }

    func testRestoreMergesWorkspacesOnTheSameFolder() {
        // Legacy state: every "open folder" used to mint a new workspace, so a
        // file can hold several rows for one directory. Restoring folds them
        // into the first one instead of drawing three identical projects.
        let dir = project.path
        func makeWorkspace(tabCount: Int) -> PersistedWorkspace {
            let tabs = (0..<tabCount).map { _ in
                PersistedTab(id: UUID(), agentId: "terminal", currentDirectoryPath: dir)
            }
            let pane = PersistedPane(id: UUID(), tabs: tabs, activeTabId: tabs[0].id)
            return PersistedWorkspace(
                id: UUID(),
                workingDirectoryPath: dir,
                root: PersistedPaneNode(id: pane.id, kind: .pane(pane))
            )
        }
        let first = makeWorkspace(tabCount: 2)
        let second = makeWorkspace(tabCount: 1)
        let state = PersistedState(
            workspaces: [first, second],
            activeWorkspaceId: second.id,
            sidebarMode: .full
        )

        let store = WorkspaceStore(
            persistence: InMemoryPersistence(initial: state),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true }
        )

        XCTAssertEqual(store.workspaces.count, 1, "one folder is one project")
        XCTAssertEqual(store.workspaces[0].root.allPanes.first?.tabs.count, 3, "no session is lost")
        XCTAssertEqual(store.activeWorkspaceId, store.workspaces[0].id, "the active id follows the merge")
    }

    // MARK: - Persistence

    func testLegacyEmptyArchiveRecordsAreDroppedOnRestore() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let empty = ArchivedTask(
            id: UUID(),
            agentId: "terminal",
            currentDirectoryPath: project.path,
            title: "~",
            archivedAt: Date()
        )
        let conversation = ArchivedTask(
            id: UUID(),
            agentId: "claude",
            conversationId: "11111111-2222-3333-4444-555555555555",
            currentDirectoryPath: project.path,
            title: "真正的会话",
            archivedAt: Date()
        )
        var snapshot = PersistedWorkspace(ws)
        snapshot.archivedTasks = [empty, conversation]
        let state = PersistedState(
            workspaces: [snapshot],
            activeWorkspaceId: ws.id,
            sidebarMode: .full
        )
        let restored = WorkspaceStore(
            persistence: InMemoryPersistence(initial: state),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true }
        )

        XCTAssertEqual(
            restored.workspaces.first?.archivedTasks.map(\.id),
            [conversation.id],
            "a legacy shell archive with no content is dropped; an agent conversation survives"
        )
    }

    func testArchivedTasksRoundTripThroughStateJSON() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        _ = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)
        let side = ws.taskRows.first(where: \.isSide)!.session
        side.hasMeaningfulActivity = true
        store.archiveTask(side, in: ws)

        let data = try JSONEncoder().encode(PersistedWorkspace(ws))
        let decoded = try JSONDecoder().decode(PersistedWorkspace.self, from: data)

        XCTAssertEqual(decoded.archivedTasks?.count, 1)
        XCTAssertEqual(decoded.archivedTasks?.first?.parentId, ws.root.allPanes.first?.activeTab?.id)
    }

    func testTaskFieldsRoundTripThroughStateJSON() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: project)
        let main = firstPane(ws).activeTab!
        let side = store.splitPane(firstPane(ws), orientation: .horizontal, in: ws)!.activeTab!
        side.kind = .review

        let data = try JSONEncoder().encode(PersistedWorkspace(ws))
        let decoded = try JSONDecoder().decode(PersistedWorkspace.self, from: data)
        let tabs = decoded.root.allTabs

        XCTAssertEqual(tabs.count, 2)
        XCTAssertNil(tabs.first { $0.id == main.id }?.parentId)
        XCTAssertEqual(tabs.first { $0.id == side.id }?.parentId, main.id)
        XCTAssertEqual(tabs.first { $0.id == side.id }?.kind, "review")
    }
}

private extension PersistedPaneNode {
    /// Every tab under this node, in tree order — the persistence assertions
    /// only care which fields survived, not how the split is shaped.
    var allTabs: [PersistedTab] {
        switch kind {
        case .pane(let pane): return pane.tabs
        case .split(_, let first, let second, _): return first.allTabs + second.allTabs
        }
    }
}
