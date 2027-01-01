import XCTest
@testable import YgbxKit

/// DSH history conversations projected into the sidebar task tree ("直接混入"):
/// per-project filtering, exclusion of open/archived conversations, archiving
/// into the app archive list and restoring through the DSH resume path.
@MainActor
final class DshSidebarProjectionTests: XCTestCase {
    private var directory: URL!
    private var projectA: URL!
    private var projectB: URL!
    private var ledger: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-sidebar-\(UUID().uuidString)", isDirectory: true)
        projectA = directory.appendingPathComponent("ProjectA", isDirectory: true)
        projectB = directory.appendingPathComponent("ProjectB", isDirectory: true)
        try FileManager.default.createDirectory(at: projectA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectB, withIntermediateDirectories: true)
        ledger = directory.appendingPathComponent("session-mounts.json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        projectA = nil
        projectB = nil
        ledger = nil
    }

    // MARK: - Fixtures

    private func makeStore() -> WorkspaceStore {
        WorkspaceStore(
            persistence: InMemoryPersistence(),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true },
            dshMountLedger: ledger
        )
    }

    private func dshTemplate() -> AgentTemplate {
        AgentTemplate.fromCustom(
            CustomAgentData(id: "test-dsh", title: "Test DSH", command: "dsh-tui --continue")
        )
    }

    private func record(_ id: String, title: String, cwd: URL) -> AgentSessionRecord {
        AgentSessionRecord(
            agentId: AgentTemplate.dshTuiHistoryID,
            conversationId: id,
            title: title,
            cwd: cwd,
            lastActivity: Date()
        )
    }

    private func writeLedger(owners: [(pid: Int, sessions: [String])]) throws {
        let document: [String: Any] = [
            "version": 1,
            "owners": owners.map { owner in
                [
                    "pid": owner.pid,
                    "startedAt": Int(Date().timeIntervalSince1970 * 1000),
                    "sessionIds": owner.sessions,
                ]
            },
        ]
        try JSONSerialization.data(withJSONObject: document).write(to: ledger)
    }

    // MARK: - Projection filtering

    func testExternalConversationsFilterByProjectOpenAndArchived() throws {
        let store = makeStore()
        let wsA = store.addWorkspace(workingDirectory: projectA)
        let wsB = store.addWorkspace(workingDirectory: projectB)
        let sub = projectA.appendingPathComponent("packages/team", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let a1 = record("a1", title: "First A", cwd: projectA)
        let a2 = record("a2", title: "Second A", cwd: sub)
        let b1 = record("b1", title: "Only B", cwd: projectB)
        let all = [a1, a2, b1]

        XCTAssertEqual(
            store.externalDshConversations(in: wsA, records: all).map(\.conversationId),
            ["a1", "a2"],
            "same project (incl. subdirectories), not the other project"
        )
        XCTAssertEqual(
            store.externalDshConversations(in: wsB, records: all).map(\.conversationId),
            ["b1"]
        )

        // A conversation open in a live DSH tab must not repeat as an external row.
        let open = store.addTab(
            in: wsA, template: dshTemplate(), initialCwd: projectA, conversationId: "a1"
        )
        XCTAssertEqual(open.conversationId, "a1")
        XCTAssertEqual(
            store.externalDshConversations(in: wsA, records: all).map(\.conversationId),
            ["a2"]
        )

        // Archiving an external conversation moves it to the app archive list.
        let archived = store.archiveExternalDshConversation(a2, in: wsA)
        XCTAssertEqual(archived.agentId, AgentTemplate.dshTuiHistoryID)
        XCTAssertEqual(archived.conversationId, "a2")
        XCTAssertEqual(archived.title, "Second A")
        XCTAssertEqual(archived.currentDirectoryPath, sub.path)
        XCTAssertEqual(wsA.archivedTasks.count, 1)
        XCTAssertTrue(store.externalDshConversations(in: wsA, records: all).isEmpty)
        XCTAssertEqual(wsB.archivedTasks.count, 0, "archiving stays inside its own workspace")

        // Idempotent: a second archive of the same conversation does not stack.
        let again = store.archiveExternalDshConversation(a2, in: wsA)
        XCTAssertEqual(again.id, archived.id)
        XCTAssertEqual(wsA.archivedTasks.count, 1)

        // It lands in the sidebar's global 已归档 entries with its project name.
        let entry = store.archivedTaskEntries.first { $0.task.id == archived.id }
        XCTAssertEqual(entry?.workspaceTitle, wsA.title)
        XCTAssertEqual(entry?.task.displayTitle, "Second A")
    }

    // MARK: - Archive → restore round trip

    func testArchivedExternalConversationRestoresIntoDshTab() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let rec = record("conv-restore", title: "Restore me", cwd: projectA)
        let task = store.archiveExternalDshConversation(rec, in: ws)
        XCTAssertEqual(store.externalDshConversations(in: ws, records: [rec]).count, 0)

        let session = try XCTUnwrap(store.restoreArchivedTask(task, in: ws))

        XCTAssertTrue(session.agent.launchesDshTui)
        XCTAssertEqual(session.conversationId, "conv-restore")
        XCTAssertEqual(session.resumedConversationId, "conv-restore")
        let line = try XCTUnwrap(
            (session.engine as? TestEngine)?.startedConfigs.last?.environment["YGBX_CLI_AGENT"]
        )
        XCTAssertTrue(line.contains("--resume conv-restore"), "unexpected launch line: \(line)")
        XCTAssertFalse(line.contains("--continue"), "the template's --continue must be stripped: \(line)")
        XCTAssertTrue(ws.archivedTasks.isEmpty, "restoring consumes the archive record")
        XCTAssertTrue(
            store.externalDshConversations(in: ws, records: [rec]).isEmpty,
            "the restored live tab owns the conversation now — no duplicate external row"
        )
    }

    func testRestoreRefusesWhenSessionIsMountedElsewhere() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let rec = record("conv-busy", title: "Busy", cwd: projectA)
        let task = store.archiveExternalDshConversation(rec, in: ws)
        let tabsBefore = ws.root.allPanes.flatMap(\.tabs).count
        // A live process (our pid stands in for another terminal) mounts it.
        try writeLedger(owners: [(pid: Int(ProcessInfo.processInfo.processIdentifier), sessions: ["conv-busy"])])

        XCTAssertNil(store.restoreArchivedTask(task, in: ws))

        XCTAssertEqual(ws.archivedTasks.map(\.id), [task.id], "a refused restore keeps the archive record")
        XCTAssertEqual(ws.root.allPanes.flatMap(\.tabs).count, tabsBefore, "no fresh DSH tab may be spawned")
        XCTAssertTrue(
            store.externalDshConversations(in: ws, records: [rec]).isEmpty,
            "still archived — not shown as an external row while the archive record exists"
        )
    }

    func testArchivedTaskAgentResolvesDshHistoryTemplate() {
        let task = ArchivedTask(
            id: UUID(),
            agentId: AgentTemplate.dshTuiHistoryID,
            conversationId: "conv-1",
            currentDirectoryPath: "/tmp/project",
            archivedAt: Date()
        )
        XCTAssertTrue(task.agent.launchesDshTui)
        XCTAssertTrue(task.agent.supportsResume)

        let builtinTask = ArchivedTask(
            id: UUID(),
            agentId: AgentTemplate.claudeCodeID,
            conversationId: "conv-2",
            currentDirectoryPath: "/tmp/project",
            archivedAt: Date()
        )
        XCTAssertEqual(builtinTask.agent.id, AgentTemplate.claudeCodeID)
    }

    // MARK: - Visible-count fold

    func testFolderVisibleLimitCountsLiveFamiliesAndHistoryRowsTogether() {
        // 2 live + 5 history with the default 5 cap: the live families take
        // their slots first, history fills the rest.
        let shared = SidebarListRules.splitVisibleFamilies(foldFamilyCount: 5, liveFamilyCount: 2)
        XCTAssertEqual(shared.liveFamilies, 2)
        XCTAssertEqual(shared.historyRows, 3)

        // 5 live already fill the cap: no history row sneaks past the limit.
        let full = SidebarListRules.splitVisibleFamilies(foldFamilyCount: 5, liveFamilyCount: 5)
        XCTAssertEqual(full.liveFamilies, 5)
        XCTAssertEqual(full.historyRows, 0)

        // Folded live families also hide the history tail behind the same cap.
        let capped = SidebarListRules.splitVisibleFamilies(foldFamilyCount: 3, liveFamilyCount: 5)
        XCTAssertEqual(capped.liveFamilies, 3)
        XCTAssertEqual(capped.historyRows, 0)

        // Expanded folder ("查看更早的记录" / More): every row shows.
        let expanded = SidebarListRules.splitVisibleFamilies(foldFamilyCount: 7, liveFamilyCount: 5)
        XCTAssertEqual(expanded.liveFamilies, 5)
        XCTAssertEqual(expanded.historyRows, 2)
    }

    // MARK: - Time window

    func testWindowPartitionFoldsEarlierConversationsUntilRevealed() {
        let now = Date()
        func stamp(_ daysAgo: Double) -> Date { now.addingTimeInterval(-daysAgo * 86_400) }
        let recentA = AgentSessionRecord(
            agentId: AgentTemplate.dshTuiHistoryID, conversationId: "recent-a",
            title: "Recent A", cwd: projectA, lastActivity: stamp(1)
        )
        let old = AgentSessionRecord(
            agentId: AgentTemplate.dshTuiHistoryID, conversationId: "old",
            title: "Old", cwd: projectA, lastActivity: stamp(10)
        )
        let recentB = AgentSessionRecord(
            agentId: AgentTemplate.dshTuiHistoryID, conversationId: "recent-b",
            title: "Recent B", cwd: projectA, lastActivity: stamp(2)
        )
        let all = [recentA, old, recentB]

        let folded = DshSidebarProjection.windowPartition(
            all, window: .sevenDays, revealEarlier: false, now: now
        )
        XCTAssertEqual(folded.visible.map(\.conversationId), ["recent-a", "recent-b"], "order preserved")
        XCTAssertEqual(folded.earlierCount, 1)

        let lifted = DshSidebarProjection.windowPartition(
            all, window: .sevenDays, revealEarlier: true, now: now
        )
        XCTAssertEqual(lifted.visible.map(\.conversationId), ["recent-a", "old", "recent-b"])
        XCTAssertEqual(lifted.earlierCount, 1, "count stays reported so the footer can collapse back")

        let open = DshSidebarProjection.windowPartition(
            all, window: .allTime, revealEarlier: false, now: now
        )
        XCTAssertEqual(open.visible.count, 3)
        XCTAssertEqual(open.earlierCount, 0)
    }

    // MARK: - Stable ids & search matching

    func testStableArchiveID() {
        let uuid = "6d27070a-2126-4859-8491-bee6c34e13db"
        XCTAssertEqual(
            DshSidebarProjection.stableArchiveID(agentId: AgentTemplate.dshTuiHistoryID, conversationId: uuid),
            UUID(uuidString: uuid),
            "a UUID conversation id is used as-is"
        )
        XCTAssertEqual(
            DshSidebarProjection.stableArchiveID(
                agentId: AgentTemplate.dshTuiHistoryID, conversationId: "session-\(uuid)"
            ),
            UUID(uuidString: uuid),
            "the hidden-session prefix unwraps to the same UUID"
        )
        let first = DshSidebarProjection.stableArchiveID(
            agentId: AgentTemplate.dshTuiHistoryID, conversationId: "odd/id"
        )
        let second = DshSidebarProjection.stableArchiveID(
            agentId: AgentTemplate.dshTuiHistoryID, conversationId: "odd/id"
        )
        let other = DshSidebarProjection.stableArchiveID(
            agentId: AgentTemplate.dshTuiHistoryID, conversationId: "other/id"
        )
        XCTAssertEqual(first, second, "deterministic for non-UUID ids")
        XCTAssertNotEqual(first, other)
        let bytes = withUnsafeBytes(of: first.uuid) { Array($0) }
        XCTAssertEqual(bytes[6] >> 4, 5, "v5-style version nibble")
        XCTAssertEqual(bytes[8] >> 6, 2, "RFC 4122 variant bits")
    }

    func testMatchesExternalConversation() {
        let store = makeStore()
        let wsA = store.addWorkspace(workingDirectory: projectA)
        let rec = record("a1", title: "Tokenizer 讨论", cwd: projectA)
        XCTAssertTrue(
            DshSidebarProjection.matchesExternalConversation(
                workspace: wsA, query: "tokenizer", records: [rec]
            )
        )
        XCTAssertTrue(
            DshSidebarProjection.matchesExternalConversation(
                workspace: wsA, query: projectA.lastPathComponent.lowercased(), records: [rec]
            ),
            "matches the cwd path too"
        )
        XCTAssertFalse(
            DshSidebarProjection.matchesExternalConversation(
                workspace: wsA, query: "unrelated", records: [rec]
            )
        )
        XCTAssertFalse(
            DshSidebarProjection.matchesExternalConversation(
                workspace: wsA, query: "   ", records: [rec]
            )
        )
    }

    // MARK: - Projection memo (P0-3)

    /// The per-workspace projection memo must refresh whenever one of its
    /// inputs changes: a new scan generation, a DSH tab opening, an archive
    /// landing — and must keep answering the same while nothing changed.
    func testExternalConversationsMemoRefreshesWhenInputsChange() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let a1 = record("a1", title: "First A", cwd: projectA)
        let a2 = record("a2", title: "Second A", cwd: projectA)
        var records = [a1, a2]
        var generation = 0
        store.dshHistoryProvider = { (records, generation) }

        XCTAssertEqual(store.externalDshConversations(in: ws).map(\.conversationId), ["a1", "a2"])
        XCTAssertEqual(
            store.externalDshConversations(in: ws).map(\.conversationId),
            ["a1", "a2"],
            "unchanged inputs reuse the memo"
        )

        records = [a2]
        generation += 1
        XCTAssertEqual(
            store.externalDshConversations(in: ws).map(\.conversationId),
            ["a2"],
            "a new scan generation invalidates the memo"
        )

        _ = store.addTab(in: ws, template: dshTemplate(), initialCwd: projectA, conversationId: "a2")
        XCTAssertTrue(
            store.externalDshConversations(in: ws).isEmpty,
            "a live DSH tab hides its conversation without a rescan"
        )

        records = [a1, a2]
        generation += 1
        XCTAssertEqual(store.externalDshConversations(in: ws).map(\.conversationId), ["a1"])
        store.archiveExternalDshConversation(a1, in: ws)
        XCTAssertTrue(
            store.externalDshConversations(in: ws).isEmpty,
            "archiving hides the conversation without a rescan"
        )
    }

    func testWorkspaceRootPathsContainTheProjectPath() {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: projectA)
        let paths = DshSidebarProjection.workspaceRootPaths(ws)
        XCTAssertTrue(paths.contains(canonicalDiskPath(projectA).path))
    }
}
