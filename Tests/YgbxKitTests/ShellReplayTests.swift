import XCTest
@testable import YgbxKit

/// The sidebar「重放」execution path: run now at a prompt, queue while an
/// agent/command holds the foreground, release on the next `available` marker.
@MainActor
final class ShellReplayTests: XCTestCase {
    private func fixture() -> (Session, TestEngine) {
        let engine = TestEngine()
        engine.foregroundPid = 123
        let session = Session(engine: engine, currentDirectory: URL(fileURLWithPath: "/tmp"), agent: .terminal)
        // Replay queueing is independent of how the shell is woken; pin the
        // legacy key path so the existing PTY assertions stay meaningful.
        session.shellWakeSender = { _ in false }
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        return (session, engine)
    }

    // MARK: - Run now

    func testReplayRunsImmediatelyWhenShellIsAtPrompt() {
        let (session, engine) = fixture()
        XCTAssertEqual(session.requestReplay("npm test"), .executedNow)
        XCTAssertFalse(session.hasQueuedReplay)
        // Text never touches the PTY; the hook fetches it over the socket.
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testReplayNormalizesCommandBeforeRunning() {
        let (session, engine) = fixture()
        XCTAssertEqual(session.requestReplay("\nnpm test\n"), .executedNow)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        // normalizedShellCommand trims newlines (the protocol's rule), not spaces.
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testSuccessfulFetchIsTheReplayReceipt() {
        // The UI watches this count to tell "the shell ran it" from "the
        // trigger never reached the shell" — only a completed fetch counts.
        let (session, _) = fixture()
        XCTAssertEqual(session.shellCommandFetchCount, 0)
        XCTAssertEqual(session.requestReplay("npm test"), .executedNow)
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
        XCTAssertEqual(session.shellCommandFetchCount, 1)
        // No pending command left: a refused fetch must not count as a receipt.
        XCTAssertNil(session.takeShellCommand(shellPID: 123))
        XCTAssertEqual(session.shellCommandFetchCount, 1)
    }

    // MARK: - Queue while busy

    func testReplayQueuesWhenAgentOwnsTheForeground() {
        let (session, engine) = fixture()
        // A foreground program other than our shell control hook owns the PTY.
        engine.foregroundPid = 456
        XCTAssertEqual(session.requestReplay("npm test"), .queued)
        XCTAssertTrue(session.hasQueuedReplay)
        // Nothing was sent to the terminal while busy.
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    func testReplayQueuesWhenACommandIsAlreadyRunning() {
        let (session, engine) = fixture()
        XCTAssertTrue(session.runShellCommand("make lint"))
        XCTAssertEqual(session.requestReplay("npm test"), .queued)
        XCTAssertTrue(session.hasQueuedReplay)
    }

    func testQueuedReplayReleasesWhenShellReturnsToPrompt() {
        let (session, engine) = fixture()
        engine.foregroundPid = 456 // agent owns the foreground
        XCTAssertEqual(session.requestReplay("npm test"), .queued)
        XCTAssertTrue(engine.sentInputs.isEmpty)

        // Agent exits; shell prints a fresh prompt → `available` marker.
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")

        XCTAssertFalse(session.hasQueuedReplay)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testQueuedReplayWaitsIfForegroundPidHasNotCaughtUp() {
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        XCTAssertEqual(session.requestReplay("npm test"), .queued)

        // An `available` marker can arrive a hair before the foreground pid
        // flips back. The drain re-checks `canRunShellCommand`, so it must not
        // fire into the agent; the command stays queued.
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(session.hasQueuedReplay)
        XCTAssertTrue(engine.sentInputs.isEmpty)

        // The next marker after the pid settles releases it.
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertFalse(session.hasQueuedReplay)
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testNewestQueuedReplayWins() {
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        XCTAssertEqual(session.requestReplay("first"), .queued)
        XCTAssertEqual(session.requestReplay("second"), .queued)
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "second")
    }

    func testFinishedMarkerDoesNotReleaseQueuedReplay() {
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        XCTAssertEqual(session.requestReplay("npm test"), .queued)
        // `finished` only ends an in-flight command; it is not a prompt.
        _ = session.consumeShellControlTitle("ygbx-shell-control:finished:123")
        XCTAssertTrue(session.hasQueuedReplay)
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    // MARK: - Menu visibility while busy

    func testMenuTextSourceSurvivesABusyShell() {
        // The sidebar offers replay from `saveableCommand` (no prompt gate),
        // precisely so the row stays available while an agent owns the
        // foreground. Once clicked, `requestReplay` queues it.
        let (session, engine) = fixture()
        session.lastCompletedCommand = .init(text: "npm test", exit: 0, duration: 1)
        engine.foregroundPid = 456
        XCTAssertNil(session.rerunnableShellCommand) // old gated source is hidden
        XCTAssertEqual(session.saveableCommand, "npm test") // new menu source is not
        XCTAssertEqual(session.requestReplay(session.saveableCommand!), .queued)
    }

    // MARK: - Refusals

    func testReplayIsUnavailableWithoutShellIntegration() {
        let engine = TestEngine()
        engine.foregroundPid = 123
        let session = Session(engine: engine, currentDirectory: URL(fileURLWithPath: "/tmp"), agent: .terminal)
        XCTAssertEqual(session.requestReplay("npm test"), .unavailable)
    }

    func testReplayRefusesRemoteShell() {
        let (session, _) = fixture()
        session.remoteHost = "server"
        XCTAssertEqual(session.requestReplay("npm test"), .unavailable)
        XCTAssertFalse(session.hasQueuedReplay)
    }

    func testReplayRefusesProtocolInvalidText() {
        let (session, _) = fixture()
        XCTAssertEqual(session.requestReplay("npm test\u{0}"), .unavailable)
        XCTAssertEqual(session.requestReplay("\n\n"), .unavailable)
    }

    // MARK: - ZLE ready marker (zsh)

    func testZleMarkerIsParsedAndScopedToTheShell() {
        XCTAssertEqual(ShellCommandIntegration.parseTitle("ygbx-shell-control:zle:123")?.event, .zle)
        XCTAssertEqual(ShellCommandIntegration.parseTitle("ygbx-shell-control:zle:123")?.pid, 123)
        XCTAssertNil(ShellCommandIntegration.parseTitle("ygbx-shell-control:zle:0"))
    }

    func testZleShellDoesNotTriggerBetweenAvailableAndZle() {
        // The bug: `available` fires in precmd, before the prompt is drawn and
        // before ZLE switches the tty to raw mode. A trigger written there is
        // echoed as a literal `^X^_` and dropped when ZLE changes modes, so the
        // replay did nothing and left `^X^_` on screen.
        let (session, engine) = fixture()
        // Learn that this shell announces ZLE (first prompt's line-init).
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")

        // New prompt cycle: precmd's `available`, zle-line-init not yet run.
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertEqual(session.requestReplay("npm run dev:first -- --env test"), .queued)
        XCTAssertTrue(engine.sentInputs.isEmpty, "must not write ^X^_ while the tty is still cooked")
        XCTAssertTrue(session.hasQueuedReplay)
        // Also blocks the direct path (pills / CLI verbs).
        XCTAssertFalse(session.runShellCommand("npm test"))

        // zle-line-init: tty is raw, ZLE is reading keys → safe to trigger.
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        XCTAssertFalse(session.hasQueuedReplay)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm run dev:first -- --env test")
    }

    func testZleShellRunsImmediatelyOnceZleIsReady() {
        let (session, engine) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        XCTAssertEqual(session.requestReplay("npm test"), .executedNow)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testSubmittedCommandClosesTheZleWindow() {
        // preexec reported the submitted line; until the next zle-line-init a
        // replay must wait instead of landing between Enter and the child
        // taking the foreground.
        let (session, engine) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        session.noteShellCommandStarted()
        XCTAssertEqual(session.requestReplay("npm test"), .queued)
        XCTAssertTrue(engine.sentInputs.isEmpty)

        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(engine.sentInputs.isEmpty, "available alone is precmd, not ready")
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testWidgetReturningRestoresZleReady() {
        // The widget prints `finished` and returns to ZLE, which resumes
        // reading keys — no new line-init fires, so `finished` re-opens it.
        let (session, engine) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        XCTAssertEqual(session.requestReplay("npm test"), .executedNow)
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
        _ = session.consumeShellControlTitle("ygbx-shell-control:finished:123")
        XCTAssertEqual(session.requestReplay("npm run dev"), .executedNow)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence, ShellCommandIntegration.keySequence])
    }

    func testShellWithoutZleMarkerKeepsTheAvailableFallback() {
        // bash / fish / an older wrapper rc never send `zle`; they must keep
        // working exactly as before (`available` releases the queue).
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        XCTAssertEqual(session.requestReplay("npm test"), .queued)
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertFalse(session.hasQueuedReplay)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    // MARK: - Replay activity boundary

    func testReplayOpensCommandBoundaryForTheForegroundProbe() {
        let (session, _) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        XCTAssertEqual(session.requestReplay("npm run dev:first -- --env test"), .executedNow)
        XCTAssertFalse(session.shellCommandActive)
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm run dev:first -- --env test")
        // The widget's eval bypasses preexec: the fetch itself opens the
        // boundary so a quiet long-running process still reads 运行中/常驻
        // instead of settling back to idle after outputWorkingHold.
        XCTAssertTrue(session.shellCommandActive)
        XCTAssertTrue(session.foregroundBusy)
        XCTAssertEqual(session.displayActivityState, .running)

        _ = session.consumeShellControlTitle("ygbx-shell-control:finished:123")
        XCTAssertFalse(session.shellCommandActive)
        XCTAssertFalse(session.foregroundBusy)
        XCTAssertEqual(session.displayActivityState, .idle)
    }

    func testSubmittedLineTakesOverFromAnAbandonedReplayBoundary() {
        // A widget that never printed `finished` (interrupted) must not let
        // its replay flag close the next real command's preexec boundary.
        let (session, _) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        XCTAssertEqual(session.requestReplay("npm test"), .executedNow)
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")

        session.noteShellCommandStarted()
        session.shellCommandActive = true
        _ = session.consumeShellControlTitle("ygbx-shell-control:finished:123")
        XCTAssertTrue(session.shellCommandActive, "finished must not clear a preexec-owned boundary")
    }

    // MARK: - Stop-and-replay (foreground interrupt)

    func testInterruptingReplaySendsCtrlCAndQueues() {
        let (session, engine) = fixture()
        engine.foregroundPid = 456 // an agent / command owns the foreground
        XCTAssertEqual(session.requestReplay("npm test", interruptingForeground: true), .interrupting)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.interruptSequence])
        XCTAssertTrue(session.hasQueuedReplay)
    }

    func testInterruptingReplayRunsNowIfShellIsAtPrompt() {
        // The busy check raced: by the answer the shell is free again, so the
        // interrupt is pointless and the plain immediate path must win.
        let (session, engine) = fixture()
        XCTAssertEqual(session.requestReplay("npm test", interruptingForeground: true), .executedNow)
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
    }

    func testInterruptingReplayNeverAimsAtTheShellItself() {
        // Busy only in the cooked precmd window (foreground IS the shell):
        // Ctrl-C would just paint `^C` on the prompt, so it stays a plain queue.
        let (session, engine) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        session.noteShellCommandStarted() // shellZleReady false, foreground still 123
        XCTAssertFalse(session.canRunShellCommand)
        XCTAssertEqual(session.requestReplay("npm test", interruptingForeground: true), .queued)
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    func testInterruptEscalatesToTerminatorWhenCtrlCIgnored() async {
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        var killed: [pid_t] = []
        session.replayInterruptEscalationDelay = .milliseconds(40)
        session.replayForegroundTerminator = { killed.append($0) }
        XCTAssertEqual(session.requestReplay("npm test", interruptingForeground: true), .interrupting)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(killed, [456])
        XCTAssertTrue(session.hasQueuedReplay) // still waiting for the prompt
    }

    func testInterruptEscalationSkippedWhenPromptReturnsFirst() async {
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        var killed: [pid_t] = []
        session.replayInterruptEscalationDelay = .milliseconds(120)
        session.replayForegroundTerminator = { killed.append($0) }
        XCTAssertEqual(session.requestReplay("npm test", interruptingForeground: true), .interrupting)

        // Ctrl-C worked: the shell is back at the prompt and the queue drains.
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertFalse(session.hasQueuedReplay)
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")

        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(killed.isEmpty, "a released replay must never SIGTERM the recycled pid")
    }

    func testInterruptEscalationSkippedWhenTargetChanged() async {
        // The target exited on its own and a NEW process took the foreground
        // while the replay still waits (e.g. the user started something).
        // Escalation must not fire at the old pid, and must not re-aim either.
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        var killed: [pid_t] = []
        session.replayInterruptEscalationDelay = .milliseconds(40)
        session.replayForegroundTerminator = { killed.append($0) }
        XCTAssertEqual(session.requestReplay("npm test", interruptingForeground: true), .interrupting)
        engine.foregroundPid = 789
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(killed.isEmpty)
    }

    // MARK: - Idle queue

    func testDrainIsANoOpWhenNothingIsQueued() {
        let (session, engine) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertFalse(session.hasQueuedReplay)
    }
}
