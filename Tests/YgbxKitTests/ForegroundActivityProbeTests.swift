import XCTest
import Darwin
@testable import YgbxKit

/// The CLI-agnostic liveness path: a shell tab whose program posts no hooks
/// (dsh-tui today) has to read as "running" from the PTY foreground alone, and
/// that signal must never overrule an agent that *does* report.
@MainActor
final class ForegroundActivityProbeTests: XCTestCase {
    private let project = URL(fileURLWithPath: "/tmp/foreground-probe-project")

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }

    private func makeSession() -> Session {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession else {
            preconditionFailure("expected a seeded shell session")
        }
        return session
    }

    // MARK: - Shell names

    func testShellNamesRecogniseEveryShellYgbxSpawns() {
        for name in ["zsh", "bash", "fish", "nu", "sh", "login", "-zsh", "ZSH"] {
            XCTAssertTrue(ForegroundShellNames.isShell(name), "\(name) should read as a shell")
        }
    }

    func testProgramNamesAreNotMistakenForShells() {
        // `dsh-tui` arrives as its shebang interpreter, `node` — the case this
        // whole probe exists for.
        for name in ["node", "dsh-tui", "dsh", "vim", "less", "python3", "", "-"] {
            XCTAssertFalse(ForegroundShellNames.isShell(name), "\(name) should not read as a shell")
        }
    }

    // MARK: - Reading

    func testMissingOrDeadPidHasNoOpinion() {
        XCTAssertEqual(ForegroundActivityProbe.read(foregroundPid: nil), .unknown)
        XCTAssertEqual(ForegroundActivityProbe.read(foregroundPid: 0), .unknown)
        // A pid that cannot exist: the kernel answers nothing, so the caller
        // keeps whatever state it had rather than guessing "idle".
        XCTAssertEqual(ForegroundActivityProbe.read(foregroundPid: 99_999_999), .unknown)
    }

    func testTheTestProcessItselfReadsAsBusy() {
        // Same sysctl path the probe uses in production, against a pid that
        // definitely exists and definitely isn't a shell.
        XCTAssertEqual(ForegroundActivityProbe.read(foregroundPid: getpid()), .busy)
    }

    // MARK: - Composition with hook state

    func testShellTabWithAForegroundProgramReadsRunning() {
        let session = makeSession()
        XCTAssertTrue(session.displayAgent.isShell)
        XCTAssertEqual(session.displayActivityState, .idle)

        session.foregroundBusy = true
        XCTAssertEqual(session.displayActivityState, .running)

        session.foregroundBusy = false
        XCTAssertEqual(session.displayActivityState, .idle)
    }

    func testHookStateAlwaysWinsOverTheProbe() {
        let session = makeSession()
        session.foregroundBusy = true

        session.activityState = .attention
        XCTAssertEqual(session.displayActivityState, .attention, "等你处理 must survive the probe")

        session.activityState = .running
        XCTAssertEqual(session.displayActivityState, .running)
    }

    func testHookBackedAgentIgnoresTheProbe() {
        // A Claude tab sitting at its prompt still holds the foreground. If the
        // probe were consulted there, every idle agent would read as running.
        let session = makeSession()
        session.agent = .claudeCode
        session.foregroundBusy = true

        XCTAssertEqual(session.displayActivityState, .idle)
    }

    func testRemoteTabsStayOutOfTheProbe() {
        // The foreground process on a remote tab is `ssh` itself; trusting it
        // would pin every connected ssh workspace at "running".
        let session = makeSession()
        session.foregroundBusy = true
        session.remoteHost = "dev@build-box"
        XCTAssertEqual(session.displayActivityState, .idle)

        session.remoteHost = nil
        session.sshWorkspaceHost = "build-box"
        XCTAssertEqual(session.displayActivityState, .idle)

        // A remote agent's own marker still wins over the exclusion.
        session.activityState = .running
        XCTAssertEqual(session.displayActivityState, .running)
    }

    // MARK: - Consumers

    func testWorkspaceReadoutAndChipsFollowTheProbe() {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession else {
            return XCTFail("expected a seeded session")
        }

        XCTAssertEqual(workspace.sidebarReadout.state, .idle)
        XCTAssertEqual(SidebarListRules.filterState(of: session), .done)

        session.foregroundBusy = true
        XCTAssertEqual(workspace.sidebarReadout.state, .running)
        XCTAssertEqual(SidebarListRules.filterState(of: session), .running)
    }

    // MARK: - OSC 133 command boundary

    func testCommandMarkerLightsTheRowImmediatelyWithoutWaitingForTheProbe() {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession,
              let engine = session.engine as? TestEngine
        else { return XCTFail("expected a TestEngine-backed session") }

        XCTAssertEqual(session.displayActivityState, .idle)
        XCTAssertNil(session.runningSince)

        // preexec reported a command via `ygbx-command:` — the row must be
        // running on that boundary, not one 1.5s probe tick later.
        engine.emitTitle(CommandMarker.titlePrefix + "npm test")
        XCTAssertEqual(session.displayActivityState, .running)
        XCTAssertNotNil(session.runningSince, "the 已运行 clock starts at the command boundary")
    }

    func testCommandFinishedClearsTheRowImmediately() {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession,
              let engine = session.engine as? TestEngine
        else { return XCTFail("expected a TestEngine-backed session") }

        engine.emitTitle(CommandMarker.titlePrefix + "npm test")
        XCTAssertEqual(session.displayActivityState, .running)

        engine.emitCommandFinished(exit: 0, duration: 1.2)
        XCTAssertEqual(session.displayActivityState, .idle)
        XCTAssertNil(session.runningSince, "a finished command must not show a stale clock")
    }

    func testCommandBoundaryNeverOverrulesAHookBackedAgent() {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession,
              let engine = session.engine as? TestEngine
        else { return XCTFail("expected a TestEngine-backed session") }

        session.agent = .claudeCode
        session.activityState = .attention
        engine.emitTitle(CommandMarker.titlePrefix + "claude")
        engine.emitCommandFinished(exit: 0, duration: 0.5)

        XCTAssertEqual(session.displayActivityState, .attention, "hook state is authoritative")
    }

    func testCommandBoundaryStaysOutOfRemoteTabs() {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession,
              let engine = session.engine as? TestEngine
        else { return XCTFail("expected a TestEngine-backed session") }

        session.remoteHost = "dev@build-box"
        engine.emitTitle(CommandMarker.titlePrefix + "npm test")
        XCTAssertEqual(session.displayActivityState, .idle)
    }

    func testAQuietProbeStillReturnsALongCommandToIdle() {
        // The whole point of keeping the probe as a second writer: a TUI that
        // takes the foreground at preexec must not spin forever just because
        // the boundary lit it. A quiet sample takes it back to idle mid-command.
        let session = makeSession()
        XCTAssertTrue(session.displayAgent.isShell)
        session.foregroundBusy = true  // what the CommandMarker just set
        XCTAssertEqual(session.displayActivityState, .running)

        // readWorking returns .quiet for a foreground program burning no CPU;
        // the poll loop mirrors that by clearing the shared flag.
        XCTAssertEqual(ForegroundActivityProbe.readWorking(foregroundPid: nil), .quiet)
        session.foregroundBusy = false
        XCTAssertEqual(session.displayActivityState, .idle)
    }

    // MARK: - OSC 21337 tab-status declaration

    private func makeWiredSession() -> (Session, TestEngine) {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession,
              let engine = session.engine as? TestEngine
        else { preconditionFailure("expected a TestEngine-backed session") }
        return (session, engine)
    }

    func testWorkingDeclarationDrivesRunningWithoutCpuProbe() {
        let (session, engine) = makeWiredSession()
        XCTAssertEqual(session.displayActivityState, .idle)

        engine.emitTabStatus(.working)
        XCTAssertEqual(session.displayActivityState, .running)
        XCTAssertNotNil(session.runningSince, "declaration starts the 已运行 clock")
    }

    func testWaitingDeclarationMapsToAttention() {
        let (session, engine) = makeWiredSession()
        engine.emitTabStatus(.waiting)
        XCTAssertEqual(session.displayActivityState, .attention)
    }

    func testIdleDeclarationSuppressesStaleObservation() {
        let (session, engine) = makeWiredSession()
        session.foregroundBusy = true  // stale CPU/boundary reading
        engine.emitTabStatus(.idle)
        XCTAssertEqual(session.displayActivityState, .idle, "explicit idle outranks observation")
        XCTAssertNil(session.runningSince)
    }

    func testClearedDeclarationFallsBackToObservation() {
        let (session, engine) = makeWiredSession()
        engine.emitTabStatus(.working)
        XCTAssertEqual(session.displayActivityState, .running)

        engine.emitTabStatus(nil)  // dsh-tui exit CLEAR
        XCTAssertNil(session.tabStatusPhase)
        XCTAssertEqual(session.displayActivityState, .idle)
        // observation takes back over
        session.foregroundBusy = true
        XCTAssertEqual(session.displayActivityState, .running)
    }

    func testDeclarationNeverOverrulesAHookBackedAgent() {
        let (session, engine) = makeWiredSession()
        session.agent = .claudeCode
        session.activityState = .attention
        engine.emitTabStatus(.working)
        XCTAssertEqual(session.displayActivityState, .attention, "hook state is authoritative")
        XCTAssertNil(session.tabStatusPhase, "hook-backed agent ignores the declaration")
    }

    func testDeclarationStaysOutOfRemoteTabs() {
        let (session, engine) = makeWiredSession()
        session.remoteHost = "dev@build-box"
        engine.emitTabStatus(.waiting)
        XCTAssertNil(session.tabStatusPhase)
        XCTAssertEqual(session.displayActivityState, .idle)
    }

    // MARK: - OSC 7501 program status declaration

    func testWorking7501DrivesRunning() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.working)
        XCTAssertEqual(session.displayActivityState, .running)
        XCTAssertNotNil(session.runningSince)
        XCTAssertNil(session.lastTurnCompletedAt, "a new turn clears the previous done stamp")
    }

    func testBlockedQuestionMapsToAttentionWithSanitizedMessage() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.blocked(kind: .question), message: "等待回答：选择哪种方案？")
        XCTAssertEqual(session.displayActivityState, .attention)
        XCTAssertEqual(session.programStatusMessage, "等待回答：选择哪种方案？")
        XCTAssertNil(session.runningSince)
    }

    func testAttentionTooltipSurfacesTheProgramMessage() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.blocked(kind: .question), message: "等待回答：选哪种方案？")
        let readout = SessionActivityReadout(session: session)
        XCTAssertEqual(
            readout.label,
            YgbxTestCopy.localized("Waiting for you · %@", "等待回答：选哪种方案？")
        )
        XCTAssertEqual(readout.detail, "等待回答：选哪种方案？")
    }

    func testAttentionTooltipHasNoHintWithoutMessage() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.blocked(kind: .permission))
        XCTAssertEqual(
            SessionActivityReadout(session: session).label,
            YgbxTestCopy.localized("Waiting for you")
        )
    }

    func testBlockedPermissionAndAuthAlsoMapToAttention() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.blocked(kind: .permission))
        XCTAssertEqual(session.displayActivityState, .attention)
        engine.emitProgramStatus(.blocked(kind: .auth))
        XCTAssertEqual(session.displayActivityState, .attention)
    }

    func test7501Outranks21337Declaration() {
        let (session, engine) = makeWiredSession()
        engine.emitTabStatus(.idle)  // private 21337 says idle
        engine.emitProgramStatus(.blocked(kind: .question))  // public 7501 says waiting
        XCTAssertEqual(session.displayActivityState, .attention, "7501 outranks 21337")
    }

    func testClear7501FallsBackTo21337ThenObservation() {
        let (session, engine) = makeWiredSession()
        engine.emitTabStatus(.working)
        engine.emitProgramStatus(.blocked(kind: .question))
        XCTAssertEqual(session.displayActivityState, .attention)

        engine.emitProgramStatus(nil)  // state=clear
        XCTAssertNil(session.programStatusPhase)
        XCTAssertEqual(session.displayActivityState, .running, "21337 takes back over")
    }

    func testDone7501StampsCompletionButReadsIdle() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.working)
        engine.emitProgramStatus(.done)
        XCTAssertEqual(session.displayActivityState, .idle)
        XCTAssertNotNil(session.lastTurnCompletedAt, "done stamps the green ✓")
        XCTAssertNil(session.runningSince)
    }

    func testError7501AlsoStampsCompletion() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.error)
        XCTAssertEqual(session.displayActivityState, .idle)
        XCTAssertNotNil(session.lastTurnCompletedAt)
    }

    func test7501NeverOverrulesAHookBackedAgent() {
        let (session, engine) = makeWiredSession()
        session.agent = .claudeCode
        session.activityState = .attention
        engine.emitProgramStatus(.blocked(kind: .question), message: "should be ignored")
        XCTAssertEqual(session.displayActivityState, .attention, "hook state is authoritative")
        XCTAssertNil(session.programStatusPhase, "hook-backed agent ignores the declaration")
        XCTAssertNil(session.programStatusMessage)
    }

    func test7501StaysOutOfRemoteTabs() {
        let (session, engine) = makeWiredSession()
        session.remoteHost = "dev@build-box"
        engine.emitProgramStatus(.blocked(kind: .question))
        XCTAssertNil(session.programStatusPhase)
        XCTAssertEqual(session.displayActivityState, .idle)
    }

    func testPTYOutputIsIgnoredUnder7501Declaration() {
        let (session, engine) = makeWiredSession()
        engine.emitProgramStatus(.working)
        engine.emitPTYOutput()
        XCTAssertFalse(session.foregroundBusy, "a live 7501 declaration owns the state")
    }

    // MARK: - 结束时间 vs launch noise

    /// A relaunched tab is quiet, not "just finished": the persisted turn end
    /// must survive the program booting. dsh-tui paints its first frame and the
    /// CPU probe catches that as a run, so this edge used to book a turn end at
    /// launch time — every restored dsh row read 刚刚 instead of 昨天.
    func testLaunchBlipDoesNotRewriteThePersistedTurnEnd() {
        let (session, _) = makeWiredSession()
        let yesterday = Date().addingTimeInterval(-86_400)
        session.lastTurnEndedAt = yesterday

        // Probe catches the program starting, then finds it quiet.
        session.foregroundBusy = true
        session.syncRunningStamp()
        session.foregroundBusy = false
        session.syncRunningStamp()

        XCTAssertEqual(session.lastTurnEndedAt, yesterday, "a run nobody drove is not a turn")
        XCTAssertEqual(SidebarListRules.endTime(of: session), yesterday)
        XCTAssertEqual(
            SidebarListRules.shortTime(SidebarListRules.endTime(of: session)),
            "昨天",
            "the row must keep reading 昨天 after a relaunch"
        )
    }

    /// The same launch transient through the declaration path: dsh-tui declares
    /// `working` while it resumes a session and `idle` once it is up.
    func testLaunchDeclarationDoesNotRewriteThePersistedTurnEnd() {
        let (session, engine) = makeWiredSession()
        let yesterday = Date().addingTimeInterval(-86_400)
        session.lastTurnEndedAt = yesterday

        engine.emitProgramStatus(.working)
        XCTAssertEqual(session.displayActivityState, .running)
        engine.emitProgramStatus(.idle)

        XCTAssertEqual(session.lastTurnEndedAt, yesterday)
    }

    /// The gate must not cost a real turn its stamp: a keystroke is the user
    /// driving the tab, so the run that follows still ends in 结束时间.
    func testAUserDrivenRunStillStampsItsEnd() throws {
        let (session, engine) = makeWiredSession()
        let yesterday = Date().addingTimeInterval(-86_400)
        session.lastTurnEndedAt = yesterday

        engine.emitUserInput()
        engine.emitProgramStatus(.working)
        engine.emitProgramStatus(.idle)

        let ended = try XCTUnwrap(session.lastTurnEndedAt)
        XCTAssertGreaterThan(ended, yesterday)
        XCTAssertLessThan(abs(ended.timeIntervalSinceNow), 5)
    }

    /// One keystroke drives one run. Once that turn has ended, an unattended
    /// blip (a redraw, a resumed `working` declaration) must not keep pushing
    /// the row back to 刚刚.
    func testOneKeystrokeDrivesOneRun() {
        let (session, engine) = makeWiredSession()
        engine.emitUserInput()
        engine.emitProgramStatus(.working)
        engine.emitProgramStatus(.idle)
        let stamped = session.lastTurnEndedAt

        engine.emitProgramStatus(.working)
        engine.emitProgramStatus(.idle)
        XCTAssertEqual(session.lastTurnEndedAt, stamped, "nothing drove the second run")
    }

    // MARK: - PTY output observation layer

    func testPTYOutputLightsTheRowImmediately() {
        let (session, engine) = makeWiredSession()
        XCTAssertEqual(session.displayActivityState, .idle)
        engine.emitPTYOutput()
        XCTAssertEqual(session.displayActivityState, .running)
        XCTAssertNotNil(session.runningSince)
    }

    func testPTYOutputIsIgnoredUnderADeclaration() {
        let (session, engine) = makeWiredSession()
        engine.emitTabStatus(.idle)
        engine.emitPTYOutput()
        // The declaration owns the state; observation must not light it.
        XCTAssertEqual(session.displayActivityState, .idle)
        XCTAssertFalse(session.foregroundBusy)
    }

    func testPTYOutputIsIgnoredForHookAgentAndRemoteTab() {
        let (hooked, hookEngine) = makeWiredSession()
        hooked.agent = .claudeCode
        hookEngine.emitPTYOutput()
        XCTAssertFalse(hooked.foregroundBusy)

        let (remote, remoteEngine) = makeWiredSession()
        remote.remoteHost = "dev@box"
        remoteEngine.emitPTYOutput()
        XCTAssertFalse(remote.foregroundBusy)
    }

    // MARK: - The poll loop

    func testWiredSessionStartsTheProbeAndFollowsTheForeground() async throws {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: project)
        guard let session = workspace.activeSession,
              let engine = session.engine as? TestEngine
        else {
            return XCTFail("expected a TestEngine-backed session")
        }

        // The test process stands in for "a program owns the foreground": it
        // is alive and its kernel name is not a shell.
        engine.foregroundPid = getpid()

        // The probe reads "working" from CPU movement, not from ownership
        // alone (a TUI holds the PTY forever at its input box). A sleeping
        // test would look exactly like such an idle TUI, so burn CPU between
        // polls — ~80ms of every 100ms clears the 6% entry bar comfortably.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.foregroundBusy {
            let spinUntil = Date().addingTimeInterval(0.08)
            var churn = 0.0
            while Date() < spinUntil { churn += sin(churn) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session.foregroundBusy, "the probe should have found the working foreground program")
        XCTAssertEqual(session.displayActivityState, .running)

        engine.foregroundPid = nil
        let cleared = Date().addingTimeInterval(6)
        while Date() < cleared, session.foregroundBusy {
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(session.foregroundBusy, "a vanished foreground program must clear the state")
    }

    // MARK: - The CPU gate

    /// "Owns the foreground" is not "working": the heuristic's thresholds are
    /// what keeps a TUI at its prompt from spinning forever. Pure decision, so
    /// this needs no sleeping and no real process.
    func testWorkingShareThresholdsHaveHysteresis() {
        // 1.5s tick, 60ms of CPU — 4%: under the 5% entry bar, so a screen that
        // is mostly static never enters 运行中…
        XCTAssertFalse(ForegroundActivityProbe.isWorking(
            cpuDeltaNanos: 60_000_000, wall: 1.5, wasWorking: false
        ))
        // …but above the 2% hold bar, so a mid-reply pause keeps the row lit.
        XCTAssertTrue(ForegroundActivityProbe.isWorking(
            cpuDeltaNanos: 60_000_000, wall: 1.5, wasWorking: true
        ))
        // 90ms — 6%: enters from idle too.
        XCTAssertTrue(ForegroundActivityProbe.isWorking(
            cpuDeltaNanos: 90_000_000, wall: 1.5, wasWorking: false
        ))
        // A streaming reply: 300ms per 1.5s = 20%.
        XCTAssertTrue(ForegroundActivityProbe.isWorking(
            cpuDeltaNanos: 300_000_000, wall: 1.5, wasWorking: false
        ))
        // An idle TUI — measured at 0.0% on a real dsh-tui; 1% is already
        // generous, and stays quiet even while the last state was working.
        XCTAssertFalse(ForegroundActivityProbe.isWorking(
            cpuDeltaNanos: 15_000_000, wall: 1.5, wasWorking: true
        ))
        // A zero-length window has no share to compute — keep the last answer.
        XCTAssertTrue(ForegroundActivityProbe.isWorking(
            cpuDeltaNanos: 0, wall: 0, wasWorking: true
        ))
    }

    /// The reported bug, end to end: a foreground program that owns the PTY
    /// but burns no CPU (a TUI sitting at its input box) must stop reading as
    /// "working" after the first sample — otherwise the row spins forever.
    func testIdleForegroundProgramStopsAfterTheFirstSample() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }

        let pid = child.processIdentifier
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, now: Date()),
            .working,
            "the launch itself is activity"
        )
        // `sleep` moves no CPU: the very next sample must call it quiet.
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, now: Date()),
            .quiet,
            "a foreground program that is not doing anything must not keep 运行中 lit"
        )
    }

    /// A command the user submitted is still running after the CPU settles
    /// (server, build, `sleep`, waiting on the network): the open OSC 133 /
    /// preexec boundary keeps it working until the shell reports D.
    func testOpenCommandBoundaryKeepsAQuietForegroundProgramRunning() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }

        let pid = child.processIdentifier
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, commandInFlight: true, now: Date()),
            .working
        )
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, commandInFlight: true, now: Date()),
            .quietCommand,
            "a quiet command inside an open boundary is still running, reported as quietCommand so Session can settle it into 常驻"
        )
        // Without an open boundary the same reading is quiet (TUI at prompt).
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, now: Date().addingTimeInterval(0.5)),
            .quiet
        )
    }

    /// The flicker bug, end to end: a foreground service between log lines
    /// (0% CPU, no open command boundary) must stay working while its output
    /// is fresh — otherwise every sample flips the row running→idle→running
    /// and the sidebar tears down + remounts the scan bands on each burst.
    /// Once the logging truly stops the row settles back to idle.
    func testFreshOutputKeepsALowCpuForegroundProgramWorking() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }

        let pid = child.processIdentifier
        let t0 = Date()
        _ = ForegroundActivityProbe.readWorking(foregroundPid: pid, now: t0)
        Thread.sleep(forTimeInterval: 0.4)
        // A "log burst" 3s ago: inside `outputWorkingHold`, past the CPU gate.
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(
                foregroundPid: pid,
                lastOutputAt: t0.addingTimeInterval(3),
                now: t0.addingTimeInterval(3.4)
            ),
            .working,
            "fresh PTY output is the program working, even at 0% CPU with no boundary"
        )
        // The same sample once the output goes stale: quiet again.
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(
                foregroundPid: pid,
                lastOutputAt: t0.addingTimeInterval(3),
                now: t0.addingTimeInterval(3 + ForegroundActivityProbe.outputWorkingHold + 0.5)
            ),
            .quiet,
            "a service that stopped logging settles to idle"
        )
    }

    /// Regression: a shell script in the foreground (`bash build-app.sh`) is a
    /// shell process, but it is executing a submitted command — not parked at
    /// an interactive prompt. It must stay running (and fall to quietCommand
    /// while silent) so the sidebar flow never restarts per output burst.
    func testForegroundShellScriptStaysRunningWithCommandBoundary() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Two commands so the shell cannot exec-optimize itself away: the
        // foreground pid really is a shell process, like `bash build-app.sh`.
        child.arguments = ["-c", "sleep 5; sleep 5"]
        try child.run()
        defer { child.terminate() }

        let pid = child.processIdentifier
        let t0 = Date()
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, commandInFlight: true, now: t0),
            .working,
            "a foreground shell script inside an open boundary is a running command"
        )
        Thread.sleep(forTimeInterval: 0.4)
        // Silent stretch (compiling): stays in flight as quietCommand instead of flickering idle.
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, commandInFlight: true, now: Date()),
            .quietCommand,
            "a silent foreground shell script stays running as quietCommand (常驻 once quiet)"
        )
        // Same shell process with no command boundary and no output → prompt/idle.
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(foregroundPid: pid, now: Date().addingTimeInterval(0.5)),
            .quiet,
            "a shell with no open boundary and no output reads as idle"
        )
        // A shell script without integration: canonical tty + fresh output stays working.
        XCTAssertEqual(
            ForegroundActivityProbe.readWorking(
                foregroundPid: pid,
                lastOutputAt: t0.addingTimeInterval(3),
                now: t0.addingTimeInterval(3.4)
            ),
            .working,
            "fresh output from a foreground shell script counts as working"
        )
    }

    // MARK: - 常驻运行 sub-state

    func testServingThresholdIsPureAndHoldBased() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
        XCTAssertFalse(ForegroundActivityProbe.isServing(quietSince: nil, now: t0))
        XCTAssertFalse(ForegroundActivityProbe.isServing(
            quietSince: t0, now: t0.addingTimeInterval(ForegroundActivityProbe.servingThreshold - 0.1)
        ))
        XCTAssertTrue(ForegroundActivityProbe.isServing(
            quietSince: t0, now: t0.addingTimeInterval(ForegroundActivityProbe.servingThreshold)
        ))
    }

    @MainActor
    func testServingStaysRunningButPresentsCalmlyAndClearsOnOutput() {
        let session = makeSession()
        session.shellCommandActive = true
        session.foregroundBusy = true
        session.foregroundServing = true
        session.syncRunningStamp()

        let readout = SessionActivityReadout(session: session)
        XCTAssertEqual(readout.state, .running, "常驻 is still a running state")
        XCTAssertTrue(readout.isRunning)
        XCTAssertTrue(readout.isServing)
        XCTAssertEqual(SidebarRowStatus(session: session), .serving)
        XCTAssertEqual(SidebarRowStatus(session: session).flowKind, .serving)
        XCTAssertEqual(
            StatusFlowKind.forRow(isRunning: true, isServing: true, isAttention: false),
            .serving
        )
        // 常驻 keeps flowing exactly like 运行中 — the scan/flow must never
        // stop and restart on the probe's quiet/active flips (prototype rule:
        // running is an always-on conveyor).
        XCTAssertEqual(
            SidebarCircuitModel.profile(
                isAttention: false, isQuestion: false, hasFailure: false,
                hasUnread: false, isRunning: true, isServing: true, isDone: false
            ),
            SidebarCircuitModel.profile(
                isAttention: false, isQuestion: false, hasFailure: false,
                hasUnread: false, isRunning: true, isServing: false, isDone: false
            )
        )
        XCTAssertEqual(
            SidebarFlowMotion.rowScanCycle(for: .serving),
            SidebarFlowMotion.rowScanCycle(for: .running)
        )

        // Fresh output means active work again, not 常驻.
        session.notePTYOutput()
        XCTAssertFalse(session.foregroundServing)
        XCTAssertTrue(session.foregroundBusy)
        XCTAssertEqual(SidebarRowStatus(session: session), .running)
        XCTAssertEqual(SessionActivityReadout(session: session).state, .running)
    }

    @MainActor
    func testCommandFinishWiringDrivesBoundedCelebration() {
        let (session, engine) = makeWiredSession()

        engine.emitCommandFinished(exit: 0, duration: 1.0)
        XCTAssertEqual(session.lastCompletedCommand?.exit, 0)
        XCTAssertTrue(session.doneFlowActive)
        XCTAssertTrue(SessionActivityReadout(session: session).showsDoneFlow)

        // The next command's preexec cancels the previous celebration at once.
        engine.emitTitle(CommandMarker.titlePrefix + "npm run dev")
        XCTAssertFalse(session.doneFlowActive)

        engine.emitCommandFinished(exit: 0, duration: 0.5)
        XCTAssertTrue(session.doneFlowActive)

        // A failed command must clear it and must not leave a green ✓.
        engine.emitCommandFinished(exit: 2, duration: 0.5)
        XCTAssertFalse(session.doneFlowActive)
        XCTAssertFalse(SessionActivityReadout(session: session).isDone)
    }

    func testPreexecOpensAndFinishClosesTheShellCommandBoundary() {
        let (session, engine) = makeWiredSession()
        XCTAssertTrue(session.displayAgent.isShell)
        XCTAssertFalse(session.shellCommandActive)

        engine.emitTitle(CommandMarker.titlePrefix + "npm run dev")
        XCTAssertTrue(session.shellCommandActive)
        XCTAssertEqual(session.displayActivityState, .running)

        engine.emitCommandFinished(exit: 0, duration: 5.0)
        XCTAssertFalse(session.shellCommandActive)
        XCTAssertEqual(session.displayActivityState, .idle)
        XCTAssertNil(session.runningSince)
    }

    // MARK: - Interactive prompt vs quiet command (tty mode + output hold)

    func testWaitingAtPromptOnlyYieldsForQuietNonCanonicalTTY() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        // `sleep`, a server, a build, a network wait: canonical tty → stays working.
        XCTAssertFalse(ForegroundActivityProbe.isWaitingAtPrompt(
            commandInFlight: true, cpuWorking: false, terminalNonCanonical: false,
            lastOutputAt: nil, now: now
        ))
        // vim / less / python REPL idle at its prompt: non-canonical + no CPU + no output.
        XCTAssertTrue(ForegroundActivityProbe.isWaitingAtPrompt(
            commandInFlight: true, cpuWorking: false, terminalNonCanonical: true,
            lastOutputAt: nil, now: now
        ))
        // A redrawing TUI (top/htop) with fresh output stays working between frames.
        XCTAssertFalse(ForegroundActivityProbe.isWaitingAtPrompt(
            commandInFlight: true, cpuWorking: false, terminalNonCanonical: true,
            lastOutputAt: now.addingTimeInterval(-0.5), now: now
        ))
        // Once the output settles, the prompt goes quiet.
        XCTAssertTrue(ForegroundActivityProbe.isWaitingAtPrompt(
            commandInFlight: true, cpuWorking: false, terminalNonCanonical: true,
            lastOutputAt: now.addingTimeInterval(-(ForegroundActivityProbe.interactiveOutputHold + 0.2)),
            now: now
        ))
        // Burning CPU always wins; no command boundary means the legacy CPU gate applies.
        XCTAssertFalse(ForegroundActivityProbe.isWaitingAtPrompt(
            commandInFlight: true, cpuWorking: true, terminalNonCanonical: true,
            lastOutputAt: nil, now: now
        ))
        XCTAssertFalse(ForegroundActivityProbe.isWaitingAtPrompt(
            commandInFlight: false, cpuWorking: false, terminalNonCanonical: true,
            lastOutputAt: nil, now: now
        ))
    }

    func testTerminalModeReadingDistinguishesCanonicalFromRawTTY() throws {
        var master: Int32 = 0
        var slave: Int32 = 0
        XCTAssertEqual(openpty(&master, &slave, nil, nil, nil), 0)
        defer {
            close(master)
            close(slave)
        }
        guard let rawName = ttyname(slave) else {
            XCTFail("openpty slave has no tty name")
            return
        }
        let path = String(cString: rawName)
        XCTAssertFalse(
            ForegroundActivityProbe.terminalIsNonCanonical(ttyPath: path),
            "a fresh pty starts canonical (cooked)"
        )
        var attributes = termios()
        XCTAssertEqual(tcgetattr(slave, &attributes), 0)
        attributes.c_lflag &= ~tcflag_t(ICANON)
        XCTAssertEqual(tcsetattr(slave, TCSANOW, &attributes), 0)
        XCTAssertTrue(
            ForegroundActivityProbe.terminalIsNonCanonical(ttyPath: path),
            "clearing ICANON is what ZLE / readline / vim do while reading keys"
        )
    }

    @MainActor
    func testPTYOutputTimestampIsRecordedAndResetOnNewCommand() {
        let session = makeSession()
        XCTAssertNil(session.lastPTYOutputAt)
        session.notePTYOutput()
        XCTAssertNotNil(session.lastPTYOutputAt)
        session.noteShellCommandStarted()
        XCTAssertNil(session.lastPTYOutputAt, "a new command must not inherit the previous output stamp")
    }

    /// Typing a command in an integrated shell echoes/redraws keystrokes as PTY
    /// output. With no command boundary open that is NOT work — otherwise every
    /// keystroke flashed 运行中 and restarted the sidebar flow until the wake-up
    /// probe cleared it 150ms later. Inside a submitted command the same output
    /// still lights the row.
    @MainActor
    func testPromptTypingEchoDoesNotLightTheRowInAnIntegratedShell() {
        let session = makeSession()
        session.shellControlPID = 12_345
        session.shellCommandActive = false
        session.notePTYOutput()
        XCTAssertFalse(session.foregroundBusy, "keystroke echo at the prompt must not flash running")
        XCTAssertNil(session.lastPTYOutputAt)

        session.shellCommandActive = true
        session.notePTYOutput()
        XCTAssertTrue(session.foregroundBusy, "output inside an open command boundary lights the row")
        XCTAssertNotNil(session.lastPTYOutputAt)
    }

    /// No foreground pid (the shell owns the PTY, or the program exited) reads
    /// as quiet — never as "still working".
    func testNoForegroundPidReadsQuiet() {
        XCTAssertEqual(ForegroundActivityProbe.readWorking(foregroundPid: nil), .quiet)
        XCTAssertEqual(ForegroundActivityProbe.readWorking(foregroundPid: 0), .quiet)
        // A pid that no longer exists: the program exited, the tab is quiet.
        XCTAssertEqual(ForegroundActivityProbe.readWorking(foregroundPid: 99_999_999), .quiet)
    }
}
