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

    // MARK: - Idle queue

    func testDrainIsANoOpWhenNothingIsQueued() {
        let (session, engine) = fixture()
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertFalse(session.hasQueuedReplay)
    }
}
