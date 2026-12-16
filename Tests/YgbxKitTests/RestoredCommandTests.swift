import XCTest
@testable import YgbxKit

/// 「上次命令」这一层的规则：明文落盘、重启后能填回、以及落盘/读回。
@MainActor
final class RestoredCommandTests: XCTestCase {

    // MARK: - 敏感形状扫描（只服务于「保存为常用命令」的提示，不改写文本）

    func testPlainCommandIsUntouched() {
        let result = CommandRedactor.redact("npm run build")
        XCTAssertEqual(result.text, "npm run build")
        XCTAssertFalse(result.didRedact)
    }

    func testAssignmentFormIsFlagged() {
        let result = CommandRedactor.redact("export GITHUB_TOKEN=abc123 && ./deploy.sh")
        XCTAssertEqual(result.text, "export GITHUB_TOKEN=*** && ./deploy.sh")
        XCTAssertTrue(result.didRedact)
    }

    func testQuotedValueKeepsItsQuotes() {
        let result = CommandRedactor.redact(#"app --password="hunter2""#)
        XCTAssertEqual(result.text, #"app --password="***""#)
        XCTAssertTrue(result.didRedact)
    }

    func testSpaceSeparatedLongFlagIsFlagged() {
        let result = CommandRedactor.redact("tool --token abcdef123456 --verbose")
        XCTAssertEqual(result.text, "tool --token *** --verbose")
        XCTAssertTrue(result.didRedact)
    }

    func testAuthorizationHeaderIsFlagged() {
        let result = CommandRedactor.redact(#"curl -H "Authorization: Bearer abc123xyz" https://x.dev"#)
        XCTAssertFalse(result.text.contains("abc123xyz"))
        XCTAssertTrue(result.didRedact)
    }

    func testBearerTokenIsFlagged() {
        let result = CommandRedactor.redact("curl -H 'X-Other: 1' -H \"Authorization: Bearer sk-live-9999\" u")
        XCTAssertFalse(result.text.contains("sk-live-9999"))
    }

    func testURLPasswordIsFlagged() {
        let result = CommandRedactor.redact("psql postgres://alice:s3cret@db.local:5432/app")
        XCTAssertEqual(result.text, "psql postgres://alice:***@db.local:5432/app")
        XCTAssertTrue(result.didRedact)
    }

    func testKnownKeyShapeIsFlaggedAnywhere() {
        let result = CommandRedactor.redact("openai key sk-abcdefghijklmnopqrstuvwx leaked")
        XCTAssertFalse(result.text.contains("sk-abcdefghijklmnopqrstuvwx"))
        XCTAssertTrue(result.didRedact)
    }

    /// `mkdir -p` must survive: bare `-p` is a path flag far more often than a
    /// password.
    func testParentFlagIsNotMistakenForPassword() {
        let result = CommandRedactor.redact("mkdir -p src/app")
        XCTAssertEqual(result.text, "mkdir -p src/app")
        XCTAssertFalse(result.didRedact)
    }

    func testMySQLDashPIsFlagged() {
        let result = CommandRedactor.redact("mysql -u root -pS3cret appdb")
        XCTAssertEqual(result.text, "mysql -u root -p*** appdb")
        XCTAssertTrue(result.didRedact)
    }

    func testScanningIsIdempotent() {
        let once = CommandRedactor.redact("export API_KEY=abc --token=zzz")
        let twice = CommandRedactor.redact(once.text)
        XCTAssertEqual(twice.text, once.text)
    }

    // MARK: - PersistedTab

    private func shellSession() -> Session {
        Session(
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
    }

    func testShellTaskPersistsTheCommandVerbatim() {
        let session = shellSession()
        session.lastCompletedCommand = .init(
            text: "npm run build",
            exit: 0,
            duration: 1,
            finishedAt: Date(timeIntervalSince1970: 1_000)
        )

        let tab = PersistedTab(session)
        XCTAssertEqual(tab.lastCommandText, "npm run build")
        XCTAssertEqual(tab.lastCommandExit, 0)
        XCTAssertEqual(tab.lastCommandAt, Date(timeIntervalSince1970: 1_000))
    }

    /// 明文是这一层的定义：命不命中敏感形状都照原样存，否则重启后的
    /// 「填入」会把 `export TOKEN=***` 这种跑错的命令交给 shell。
    func testSensitiveCommandIsPersistedVerbatim() {
        let session = shellSession()
        session.lastCompletedCommand = .init(
            text: "export TOKEN=abc123",
            exit: 0,
            duration: 1,
            finishedAt: Date()
        )

        let tab = PersistedTab(session)
        XCTAssertEqual(tab.lastCommandText, "export TOKEN=abc123")
    }

    func testAgentTaskPersistsNothing() {
        guard let agent = AgentTemplate.all.first(where: { !$0.isShell }) else {
            return XCTFail("expected at least one non-shell template")
        }
        let session = Session(
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: agent
        )
        session.lastCompletedCommand = .init(
            text: "claude --resume abc",
            exit: 0,
            duration: 1,
            finishedAt: Date()
        )

        let tab = PersistedTab(session)
        XCTAssertNil(tab.lastCommandText)
    }

    func testFieldsSurviveEncodeDecodeAndStayOptionalForOldFiles() throws {
        let tab = PersistedTab(
            id: UUID(),
            agentId: "terminal",
            currentDirectoryPath: "/tmp",
            lastCommandText: "make deploy",
            lastCommandExit: 2,
            lastCommandAt: Date(timeIntervalSince1970: 500)
        )
        let decoded = try JSONDecoder().decode(
            PersistedTab.self,
            from: JSONEncoder().encode(tab)
        )
        XCTAssertEqual(decoded, tab)

        // A state.json written before this feature has none of the keys: it
        // must decode as "nothing to restore", not fail the workspace.
        let legacy = """
        {"id":"\(UUID().uuidString)","agentId":"terminal","currentDirectoryPath":"/tmp"}
        """
        let legacyTab = try JSONDecoder().decode(
            PersistedTab.self,
            from: Data(legacy.utf8)
        )
        XCTAssertNil(legacyTab.lastCommandText)
    }

    /// 重启后本进程还没有跑完任何命令，第一次保存必须把上一次进程留下的
    /// 记录写回去——否则它会被写成空，再重启一次就什么都不剩。
    func testRestoredRecordIsWrittenBackByTheFirstSave() {
        let tabId = UUID()
        let tab = PersistedTab(
            id: tabId,
            agentId: AgentTemplate.terminal.id,
            currentDirectoryPath: "/tmp",
            lastCommandText: "npm run build",
            lastCommandExit: 0,
            lastCommandAt: Date(timeIntervalSince1970: 1_000)
        )
        let pane = PersistedPane(id: UUID(), tabs: [tab], activeTabId: tabId)
        let initial = PersistedState(
            workspaces: [PersistedWorkspace(
                id: UUID(),
                workingDirectoryPath: "/tmp",
                root: PersistedPaneNode(id: pane.id, kind: .pane(pane))
            )],
            activeWorkspaceId: nil
        )
        let persistence = InMemoryPersistence(initial: initial)
        let store = makeTestStore(persistence: persistence)

        XCTAssertEqual(
            store.workspaces.first?.root.allPanes.first?.tabs.first?.restoredCommand?.command,
            "npm run build",
            "restore must populate the in-memory snapshot"
        )

        store.flushPersistence()

        guard case .pane(let savedPane)? = persistence.saved?.workspaces.first?.root.kind,
              let savedTab = savedPane.tabs.first
        else { return XCTFail("no pane saved") }
        XCTAssertEqual(savedTab.lastCommandText, "npm run build")
        XCTAssertEqual(savedTab.lastCommandExit, 0)
    }

    // MARK: - Restored bar gating

    func testRestoredCommandIsAlwaysRerunnable() {
        let session = shellSession()
        session.restoredCommand = .init(
            command: "export TOKEN=abc123",
            exit: 0,
            at: nil
        )
        XCTAssertEqual(session.restoredRerunCommand, "export TOKEN=abc123")
    }

    func testDismissedRestoredCommandIsNotOffered() {
        let session = shellSession()
        session.restoredCommand = .init(
            command: "npm run build",
            exit: 0,
            at: nil
        )
        XCTAssertEqual(session.restoredRerunCommand, "npm run build")

        session.dismissRestoredCommand()
        XCTAssertNil(session.restoredRerunCommand)
    }

    /// The sidebar row reads `rerunnableShellCommand`, which after a relaunch
    /// has no live snapshot — the restored text is the fallback that keeps
    /// 「重新执行」 honest instead of silently absent.
    func testSidebarRerunFallsBackToRestoredCommand() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 42
        session.restoredCommand = .init(
            command: "npm run build",
            exit: 0,
            at: nil
        )
        XCTAssertEqual(session.rerunnableShellCommand, "npm run build")
    }

    /// 重启恢复后，新 shell 还没跑完任何命令，右键的「重放」只能靠落盘的那条。
    func testSidebarReplaySourceSurvivesRelaunch() {
        let session = shellSession()
        session.restoredCommand = .init(
            command: "npm run build",
            exit: 0,
            at: nil
        )
        XCTAssertEqual(session.saveableCommand, "npm run build")
    }

    /// 重启后用户敲了第一个键（dismiss 掉「上次」条）、但新命令还没完成时，
    /// 「重放上条命令」仍应指向落盘的那条 —— 此时运行时快照还没产生。
    func testSidebarReplaySourceSurvivesFirstKeystrokeAfterRelaunch() {
        let session = shellSession()
        session.restoredCommand = .init(
            command: "npm run build",
            exit: 0,
            at: nil
        )
        session.dismissRestoredCommand()
        XCTAssertNil(session.lastCompletedCommand)
        XCTAssertEqual(session.saveableCommand, "npm run build")
    }

    // MARK: - 填入终端（不执行）

    /// 用户明确要求：命令只放进输入行，回车自己按。所以必须走 `sendInput`
    /// 的纯文本路径，**绝不能**带上 control-protocol 的那个 key sequence —
    /// 那一条会让 shell 立刻执行。
    func testFillTypesTheCommandWithoutRunningIt() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 42
        session.restoredCommand = .init(
            command: "npm run build",
            exit: 0,
            at: nil
        )

        XCTAssertTrue(CommandInsert.fill("npm run build", on: session))
        XCTAssertEqual(engine.sentInputs, ["npm run build"])
        XCTAssertFalse(engine.sentInputs.contains(ShellCommandIntegration.keySequence))
    }

    func testInsertRefusesWhenTheShellIsNotAtItsPrompt() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        // 前台不是那个 shell（agent 占着，或 integration 还没握手）。
        session.shellControlPID = 42
        engine.foregroundPid = 7

        XCTAssertFalse(session.insertCommand("npm run build"))
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    /// 多行命令会在到达时被执行（换行就是回车），所以整条拒绝比截断安全。
    func testInsertRefusesMultiLineText() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 42

        XCTAssertFalse(session.insertCommand("rm -rf build\nrm -rf dist"))
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    // MARK: - 智能体前台填入

    /// 常用命令是任意文本，智能体 TUI 占着前台时它的输入框同样是可编辑的
    /// 输入行——「只填不跑、回车用户自己按」在智能体对话里照样成立。
    func testSavedCommandTypesIntoAgentForeground() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 7
        session.foregroundAgentDetector = { $0 == 7 }

        XCTAssertTrue(CommandInsert.fill("请继续", on: session, allowingAgentForeground: true))
        XCTAssertEqual(engine.sentInputs, ["请继续"])
        XCTAssertFalse(engine.sentInputs.contains(ShellCommandIntegration.keySequence))
    }

    /// 状态胶囊 / 上次命令条 / 重新执行这类 shell 命令仍走严格 gate：
    /// 不能把 `nvm use 18` 之类敲进智能体的一句话里。
    func testShellCommandFillStillRefusesAgentForeground() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 7
        session.foregroundAgentDetector = { $0 == 7 }

        XCTAssertFalse(CommandInsert.fill("nvm use 18", on: session))
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    /// 前台是普通命令 / 未知程序时，常用命令也不能塞进去——那会把文本喂给
    /// 一个会直接处理它的程序。
    func testSavedCommandRefusesUnknownForegroundProgram() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 7
        session.foregroundAgentDetector = { _ in false }

        XCTAssertFalse(CommandInsert.fill("请继续", on: session, allowingAgentForeground: true))
        XCTAssertFalse(session.insertCommand("请继续", allowingAgentForeground: true))
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    /// 带变量 / 按键的常用命令（`deliver`）共用同一道 `canTypeIntoTerminal`
    /// gate：智能体前台下文本与按键照常送达，未知程序前全拒。
    func testSavedCommandDeliverRespectsAgentForeground() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 7
        session.foregroundAgentDetector = { $0 == 7 }

        XCTAssertTrue(CommandInsert.deliver(
            "git checkout {{branch}}{{tab}}",
            values: ["branch": "main"],
            on: session
        ))
        XCTAssertEqual(engine.sentInputs, ["git checkout main"])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.tab])

        // 换成未知前台程序：同一段文本与按键一个字节都不能发出去。
        let blockedEngine = TestEngine()
        let blocked = Session(
            engine: blockedEngine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        blocked.shellControlPID = 42
        blockedEngine.foregroundPid = 7
        blocked.foregroundAgentDetector = { _ in false }
        XCTAssertFalse(CommandInsert.deliver(
            "git checkout {{branch}}{{tab}}",
            values: ["branch": "main"],
            on: blocked
        ))
        XCTAssertTrue(blockedEngine.sentInputs.isEmpty)
        XCTAssertTrue(blockedEngine.sentVirtualKeys.isEmpty)
    }
}
