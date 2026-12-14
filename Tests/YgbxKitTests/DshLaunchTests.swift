import XCTest
@testable import YgbxKit

/// End-to-end through the spawn path: what a DSH TUI tab actually launches with.
///
/// The bug this pins: every dsh-tui tab used to be replayed as
/// `dsh-tui --continue`, a runtime lookup for "the newest session in this
/// folder". Restoring two tabs of one folder therefore resolved both to the
/// SAME conversation 36 ms apart and dsh-tui's mount ledger refused the second
/// writer, leaving a tab on `cannot resume session … mounted by another TUI
/// terminal`. A launch must now name its own conversation, or start one.
@MainActor
final class DshLaunchTests: XCTestCase {
    private var directory: URL!
    private var ledger: URL!
    private let cwd = URL(fileURLWithPath: "/tmp/ygbx-dsh-launch/project")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-launch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        ledger = directory.appendingPathComponent("session-mounts.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Fixtures

    private func makeStore(resume: Bool = true) -> WorkspaceStore {
        WorkspaceStore(
            persistence: InMemoryPersistence(),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { resume },
            dshMountLedger: ledger
        )
    }

    /// A user-defined DSH TUI agent, i.e. exactly what the bug's reporter had:
    /// no base agent, so no inherited resume strategy, and the command carries
    /// its own `--continue`.
    private func dshTemplate(_ command: String = "dsh-tui --continue") -> AgentTemplate {
        AgentTemplate.fromCustom(CustomAgentData(id: "dsh", command: command))
    }

    private func launchLine(_ session: Session) -> String? {
        (session.engine as? TestEngine)?.startedConfigs.last?.environment["YGBX_CLI_AGENT"]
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

    private func workspace(_ store: WorkspaceStore) -> Workspace {
        guard let workspace = store.workspaces.first else { preconditionFailure("store has no workspace") }
        return workspace
    }

    // MARK: - Claims

    /// The headline reproduction: two dsh-tui tabs in one folder. The first may
    /// take the ambiguous `--continue`, the second must start its own session
    /// instead of resolving to the first one's conversation.
    func testTwoDshTabsInOneFolderDoNotResolveToOneConversation() {
        let store = makeStore()
        let ws = workspace(store)

        let first = store.addTab(in: ws, template: dshTemplate(), initialCwd: cwd)
        XCTAssertEqual(launchLine(first), "dsh-tui --continue")

        let second = store.addTab(in: ws, template: dshTemplate(), initialCwd: cwd)
        XCTAssertEqual(
            launchLine(second), "dsh-tui",
            "the second tab must not race the first for the same newest session"
        )
    }

    /// A tab that knows its conversation resumes that exact id — which is what
    /// makes several tabs of one folder safe: no runtime lookup, no convergence.
    func testKnownIdsResumeExactly() {
        let store = makeStore()
        let ws = workspace(store)

        let a = store.addTab(
            in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "aaa-111"
        )
        XCTAssertEqual(launchLine(a), "dsh-tui --resume aaa-111")
        XCTAssertEqual(a.conversationId, "aaa-111")
        XCTAssertEqual(a.resumedConversationId, "aaa-111")

        let b = store.addTab(
            in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "bbb-222"
        )
        XCTAssertEqual(launchLine(b), "dsh-tui --resume bbb-222")
    }

    /// Two tabs that saved the same id cannot both mount it. The second starts
    /// fresh rather than dying on the CLI's refusal.
    func testTheSameIdIsResumedOnlyOnce() {
        let store = makeStore()
        let ws = workspace(store)

        _ = store.addTab(in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "same")
        let second = store.addTab(in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "same")

        XCTAssertEqual(launchLine(second), "dsh-tui")
    }

    /// A conversation a live TUI outside ygbx still mounts is not attempted at
    /// all — the launch degrades instead of showing the refusal page.
    func testConversationHeldByALiveTuiStartsFresh() throws {
        try writeLedger(owners: [(pid: Int(getpid()), sessions: ["busy-1"])])
        let store = makeStore()
        let ws = workspace(store)

        let session = store.addTab(
            in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "busy-1"
        )

        XCTAssertEqual(launchLine(session), "dsh-tui")
        XCTAssertEqual(session.conversationId, "busy-1", "the id stays for a later relaunch")
    }

    /// A record left behind by a crashed TUI (pid since recycled, owner gone)
    /// must not keep a conversation unresumable.
    func testStaleOwnerDoesNotBlockTheResume() throws {
        try writeLedger(owners: [(pid: 999_999, sessions: ["free-1"])])
        let store = makeStore()
        let ws = workspace(store)

        let session = store.addTab(
            in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "free-1"
        )

        XCTAssertEqual(launchLine(session), "dsh-tui --resume free-1")
    }

    /// "Reopen and continue the conversation" turned off: the saved id is kept
    /// on disk but must not steer this launch — only the command's own
    /// `--continue` remains, and it still obeys the one-per-folder rule.
    func testResumeSettingOffLeavesTheCommandInCharge() {
        let store = makeStore(resume: false)
        let ws = workspace(store)

        let first = store.addTab(
            in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "saved-1"
        )
        XCTAssertEqual(launchLine(first), "dsh-tui --continue")
        XCTAssertEqual(first.conversationId, "saved-1")

        let second = store.addTab(
            in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "saved-2"
        )
        XCTAssertEqual(launchLine(second), "dsh-tui")
    }

    /// A remote tab resumes nothing: the conversation lives on this machine, so
    /// the ssh composition drops the local id.
    func testRemoteDshTabsDoNotResumeALocalConversation() {
        let store = makeStore()
        let ws = workspace(store)
        ws.sshRemoteHost = "example.com"

        let remote = store.addTab(in: ws, template: dshTemplate(), initialCwd: cwd, conversationId: "local-1")

        XCTAssertEqual(remote.sshWorkspaceHost, "example.com")
        XCTAssertEqual(remote.resumedConversationId, nil)
        let line = launchLine(remote) ?? ""
        XCTAssertTrue(line.hasPrefix("ygbx-cli-ssh "), "expected the ssh composition, got \(line)")
        XCTAssertFalse(line.contains("--resume"), "a local id must not follow the connection")
    }

    /// The tracker keeps the id it already knew when the ledger names several
    /// (a backgrounded agent-view session stays mounted beside the live one):
    /// flipping the resume target on every snapshot is worse than a stale one.
    func testLedgerIdentityPrefersTheKnownSession() {
        XCTAssertEqual(Session.preferredDshSessionId(["a", "b"], keeping: "b"), "b")
        XCTAssertEqual(
            Session.preferredDshSessionId(["b", "a"], keeping: "gone"), "a",
            "deterministic when the known one is gone"
        )
        XCTAssertNil(Session.preferredDshSessionId([], keeping: "a"))
    }
}
