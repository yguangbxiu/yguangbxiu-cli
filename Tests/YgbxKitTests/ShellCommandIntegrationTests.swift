import XCTest
@testable import YgbxKit

@MainActor
final class ShellCommandIntegrationTests: XCTestCase {
    private func fixture() -> (Session, TestEngine) {
        let engine = TestEngine()
        engine.foregroundPid = 123
        let session = Session(engine: engine, currentDirectory: URL(fileURLWithPath: "/tmp"), agent: .terminal)
        // Pin the legacy key path so the PTY assertions below stay meaningful;
        // the FIFO wake path is covered separately.
        session.shellWakeSender = { _ in false }
        session.consumeShellControlTitle("ygbx-shell-control:available:123")
        return (session, engine)
    }

    func testCommandIsFetchedOnceWithoutSendingItsTextToTheTerminal() {
        let (session, engine) = fixture()
        XCTAssertTrue(session.runShellCommand("nvm use v22\r"))
        session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "nvm use v22")
        XCTAssertNil(session.takeShellCommand(shellPID: 123))
        session.consumeShellControlTitle("ygbx-shell-control:finished:123")
        XCTAssertNil(session.takeShellCommand(shellPID: 123))
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
    }

    func testCommandCannotBeReplacedWhileWaitingOrExecuting() {
        let (session, _) = fixture()
        XCTAssertTrue(session.runShellCommand("nvm use v22"))
        XCTAssertFalse(session.runShellCommand("nvm use v20"))
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "nvm use v22")
        XCTAssertFalse(session.runShellCommand("nvm use v20"))
        session.consumeShellControlTitle("ygbx-shell-control:finished:123")
        XCTAssertTrue(session.runShellCommand("nvm use v20"))
    }

    func testBusyOrRemoteTerminalCannotRunOrFetchACommand() {
        let (session, engine) = fixture()
        engine.foregroundPid = 456
        XCTAssertFalse(session.runShellCommand("nvm use v22"))
        engine.foregroundPid = 123
        XCTAssertTrue(session.runShellCommand("nvm use v22"))
        engine.foregroundPid = 456
        XCTAssertNil(session.takeShellCommand(shellPID: 123))
        engine.foregroundPid = 123
        session.remoteHost = "server"
        XCTAssertNil(session.takeShellCommand(shellPID: 123))
        XCTAssertFalse(session.runShellCommand("nvm use v20"))
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
    }

    func testProxyUnsetDoesNotSendCommandTextOrConsumeSubsequentUserInput() throws {
        let (session, engine) = fixture()
        let command = try XCTUnwrap(ProxyInfo.unsetCommand(for: "https_proxy"))
        XCTAssertTrue(session.runShellCommand(command))
        engine.sendInput("X")
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "_ygbx_unset_proxy https_proxy HTTPS_PROXY")
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence, "X"])
    }

    func testUnknownShellDoesNotFallBackToTypingTheCommand() {
        let (session, engine) = fixture()
        session.shellControlPID = nil
        XCTAssertFalse(session.runShellCommand("nvm use v22"))
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    func testDelayedFetchCancelsWithoutTypingCommandText() {
        let (session, engine) = fixture()
        let now = ContinuousClock.now
        XCTAssertTrue(session.runShellCommand("nvm use v22", now: now))
        XCTAssertNil(session.takeShellCommand(shellPID: 123, now: now + .seconds(2)))
        XCTAssertNil(session.takeShellCommand(shellPID: 123, now: now))
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
    }

    func testDifferentShellCannotClaimPendingCommand() {
        let (session, engine) = fixture()
        XCTAssertTrue(session.runShellCommand("nvm use v22"))
        XCTAssertNil(session.takeShellCommand(shellPID: 456))
        session.consumeShellControlTitle("ygbx-shell-control:available:456")
        engine.foregroundPid = 456
        XCTAssertNil(session.takeShellCommand(shellPID: 456))
    }

    func testFailedFetchCompletionDiscardsThePendingCommand() {
        let (session, _) = fixture()
        XCTAssertTrue(session.runShellCommand("nvm use v22"))
        session.consumeShellControlTitle("ygbx-shell-control:finished:123")
        XCTAssertNil(session.takeShellCommand(shellPID: 123))
        XCTAssertTrue(session.runShellCommand("nvm use v20"))
    }

    func testMarkersRequireKnownEventAndPositivePid() {
        for title in ["ordinary title", "ygbx-shell-control:finished:0", "ygbx-shell-control:finished:-1", "ygbx-shell-control:ready:123", "ygbx-shell-control:available:123:extra", "ygbx-shell-control:available::123"] {
            XCTAssertNil(ShellCommandIntegration.parseTitle(title))
        }
        XCTAssertEqual(ShellCommandIntegration.parseTitle("ygbx-shell-control:available:123")?.pid, 123)
    }

    // MARK: - zle -F FIFO wake (root-cause fix for the stray ^X^_ replay)

    func testFIFOWakeWritesNothingToThePTY() {
        let engine = TestEngine()
        engine.foregroundPid = 123
        let session = Session(engine: engine, currentDirectory: URL(fileURLWithPath: "/tmp"), agent: .terminal)
        var woken: [pid_t] = []
        session.shellWakeSender = { pid in woken.append(pid); return true }
        session.consumeShellControlTitle("ygbx-shell-control:available:123")

        XCTAssertTrue(session.runShellCommand("npm test"))
        XCTAssertEqual(woken, [123])
        XCTAssertTrue(engine.sentInputs.isEmpty, "no control key may reach the PTY")
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testFallbackKeyIsUsedWhenFIFOWakeFails() {
        let engine = TestEngine()
        engine.foregroundPid = 123
        let session = Session(engine: engine, currentDirectory: URL(fileURLWithPath: "/tmp"), agent: .terminal)
        session.shellWakeSender = { _ in false }
        session.consumeShellControlTitle("ygbx-shell-control:available:123")

        XCTAssertTrue(session.runShellCommand("npm test"))
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
    }

    func testControlFIFOPathIsPerUIDAndShell() {
        let path = ShellCommandIntegration.controlFIFOPath(shellPID: 123)
        XCTAssertTrue(path.hasSuffix("ygbx-control-\(getuid())-123"), path)
    }

    func testWakeReturnsFalseWithoutAListener() {
        XCTAssertFalse(ShellCommandIntegration.wake(shellPID: pid_t.max))
    }

    func testZshBridgeRegistersZleFDListenerAndKeepsKeyFallback() {
        let rc = ShellCommandIntegration.zsh
        XCTAssertTrue(rc.contains("zle -F"), "zsh must install the fd wake listener")
        XCTAssertTrue(rc.contains("mkfifo"), "zsh must create the matching FIFO")
        XCTAssertTrue(rc.contains("ygbx-control-"), "FIFO path must match the app side")
        XCTAssertTrue(rc.contains("bindkey"), "legacy key stays as a fallback")
    }

    func testStoreRoutesFetchAndControlMarkersWithoutChangingTabTitle() throws {
        let store = makeTestStore()
        defer { store.terminate() }
        let session = try XCTUnwrap(store.active?.activeSession)
        let engine = try XCTUnwrap(session.engine as? TestEngine)
        session.shellWakeSender = { _ in false }
        engine.foregroundPid = 123
        engine.emitTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(session.runShellCommand("nvm use v22"))
        XCTAssertNil(store.takeShellCommand(sessionId: UUID(), shellPID: 123))
        XCTAssertEqual(store.takeShellCommand(sessionId: session.id, shellPID: 123), "nvm use v22")
        engine.emitTitle("ygbx-shell-control:finished:123")
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertTrue(session.canRunShellCommand)
        XCTAssertNil(session.terminalTitle)
        XCTAssertNil(session.lastCommandText)
    }

    // MARK: - 重新执行上一条命令 (sidebar row's rerun item)

    func testRerunOffersTheLastCompletedCommandAndSendsOnlyTheMarker() throws {
        let (session, engine) = fixture()
        session.lastCompletedCommand = .init(text: "npm test\n", exit: 1, duration: 3)
        let command = try XCTUnwrap(session.rerunnableShellCommand)
        // Shell-reported text is trimmed the same way every other caller's is.
        XCTAssertEqual(command, "npm test")
        XCTAssertTrue(session.runShellCommand(command))
        // The text never reaches the PTY — the shell fetches it over the socket.
        XCTAssertEqual(engine.sentInputs, [ShellCommandIntegration.keySequence])
        XCTAssertEqual(session.takeShellCommand(shellPID: 123), "npm test")
    }

    func testRerunIsNotOfferedWithoutACompletedCommand() {
        let (session, _) = fixture()
        XCTAssertNil(session.rerunnableShellCommand)
        // A snapshot whose shell never reported the text (a remote command, or a
        // result that arrived before the first CommandMarker) has nothing to run.
        session.lastCompletedCommand = .init(text: nil, exit: 1, duration: 3)
        XCTAssertNil(session.rerunnableShellCommand)
    }

    func testRerunIsNotOfferedWhileTheShellIsBusyOrRemote() {
        let (session, engine) = fixture()
        session.lastCompletedCommand = .init(text: "npm test", exit: 0, duration: 1)
        XCTAssertNotNil(session.rerunnableShellCommand)
        // An agent (or any foreground program) owns the terminal: no menu row.
        engine.foregroundPid = 456
        XCTAssertNil(session.rerunnableShellCommand)
        engine.foregroundPid = 123
        // Remote shells never take injected commands.
        session.remoteHost = "server"
        XCTAssertNil(session.rerunnableShellCommand)
        session.remoteHost = nil
        // A command already in flight blocks a second one.
        XCTAssertTrue(session.runShellCommand("make lint"))
        XCTAssertNil(session.rerunnableShellCommand)
    }

    func testRerunIsNotOfferedWithoutShellIntegration() {
        let engine = TestEngine()
        engine.foregroundPid = 123
        let session = Session(engine: engine, currentDirectory: URL(fileURLWithPath: "/tmp"), agent: .terminal)
        session.lastCompletedCommand = .init(text: "npm test", exit: 0, duration: 1)
        // No `ygbx-shell-control:available` ever arrived — there is no hook to
        // answer the fetch, so the item must stay hidden rather than beep.
        XCTAssertNil(session.rerunnableShellCommand)
    }

    func testRerunIsNotOfferedForTextTheProtocolWouldReject() {
        let (session, _) = fixture()
        session.lastCompletedCommand = .init(text: "npm test\u{0}", exit: 0, duration: 1)
        XCTAssertNil(session.rerunnableShellCommand)
        session.lastCompletedCommand = .init(text: "\n\n", exit: 0, duration: 1)
        XCTAssertNil(session.rerunnableShellCommand)
    }

    // MARK: - Replay widget emits the command boundary

    /// `eval` bypasses preexec and `zle reset-prompt` skips precmd_functions,
    /// so the zsh widget must emit `133;C`, the `ygbx-command:` title, AND the
    /// matching `133;D` itself: no C means libghostty's D fires no
    /// command_finished action, and no title means no replay candidate.
    func testZshReplayWidgetEmitsCommandBoundaryBeforeEval() {
        let s = ShellCommandIntegration.zsh
        let marker = #"printf '\e]133;C\a'"#
        let title = #"printf '\e]2;\#(CommandMarker.titlePrefix)%s\a'"#
        let evalLine = #"eval "$_ygbx_control_text""#
        let done = #"printf '\e]133;D;%s\a' "$_ygbx_control_status""#
        guard let markerRange = s.range(of: marker),
              let titleRange = s.range(of: title),
              let evalRange = s.range(of: evalLine),
              let doneRange = s.range(of: done)
        else {
            XCTFail("zsh replay widget is missing its command boundary or eval")
            return
        }
        XCTAssertLessThan(markerRange.lowerBound, evalRange.lowerBound)
        XCTAssertLessThan(titleRange.lowerBound, evalRange.lowerBound)
        XCTAssertLessThan(evalRange.upperBound, doneRange.lowerBound)
        XCTAssertTrue(s.contains("${_ygbx_control_text//[[:cntrl:]]/ }"))
        XCTAssertTrue(s.contains(":0:\(CommandMarker.maxLength)}"))
    }

    func testBashAndFishReplayWidgetsEmitCommandMarker() {
        XCTAssertTrue(ShellCommandIntegration.bash.contains(CommandMarker.titlePrefix))
        XCTAssertTrue(ShellCommandIntegration.fish.contains(CommandMarker.titlePrefix))
    }

    // MARK: - Replay row styling and spacing

    /// The replay row must not add a blank line before the command. Bash
    /// (`bind -x`) already advances to a fresh line before the widget prints,
    /// so its printf must not start with `\n`; zsh prints inline on the
    /// prompt row when the buffer is empty (see the inline test below) and
    /// uses `\e[K` to clear stale right-prompt/autosuggestion tails. Fish
    /// does not advance on its own — its leading newline stays.
    func testReplayRowPrintsWithoutLeadingBlankLine() {
        let styledZsh = #"printf '\#(ShellCommandIntegration.replayStyle)%s\#(ShellCommandIntegration.replayStyleReset)\e[K\n'"#
        XCTAssertTrue(ShellCommandIntegration.zsh.contains(styledZsh))
        let styledBash = #"printf '\#(ShellCommandIntegration.replayStyle)%s\#(ShellCommandIntegration.replayStyleReset)\n'"#
        XCTAssertTrue(ShellCommandIntegration.bash.contains(styledBash))
        // No leading newline in the zsh/bash row printf.
        XCTAssertFalse(ShellCommandIntegration.zsh.contains(#"printf '\n"#))
        XCTAssertFalse(ShellCommandIntegration.bash.contains(#"printf '\n"#))
        XCTAssertTrue(ShellCommandIntegration.fish.contains(
            #"printf '\n\#(ShellCommandIntegration.replayStyle)%s\#(ShellCommandIntegration.replayStyleReset)\n'"#
        ))
    }

    /// On an empty input line the zsh replay prints at the cursor so the
    /// command sits on the prompt row itself (`❯ cmd`) — no empty prompt
    /// row or blank line ahead of it. The FIFO wake must invoke the widget
    /// through `zle` so BUFFER/CURSOR are visible (a bare call read them as
    /// empty and broke the empty-prompt/draft split and draft restoration).
    func testZshReplayPrintsInlineOnEmptyPromptAndKeepsDraftFallback() {
        let zsh = ShellCommandIntegration.zsh
        XCTAssertTrue(zsh.contains("if [[ -z $_ygbx_control_buffer ]]; then"))
        XCTAssertTrue(zsh.contains("_ygbx_control_inline=1"))
        XCTAssertTrue(zsh.contains("zle _ygbx_shell_control"))
        XCTAssertTrue(zsh.contains(#"printf '\e[A'"#))
    }

    /// `zle reset-prompt` repositions from the pre-printf display and clears
    /// the rows just printed, wiping the replay row and output of fast
    /// commands. `zle -I` + the widget return already triggers a fresh prompt
    /// repaint below the output, restoring any draft buffer.
    func testZshReplayWidgetDoesNotCallResetPromptAfterPrinting() {
        XCTAssertFalse(ShellCommandIntegration.zsh.contains("\n            zle reset-prompt\n"))
    }

    /// Bold white on a vivid magenta tile with an explicit reset before the
    /// newline: the old bare `%s` printed the command in the default
    /// foreground (indistinguishable from output) and could inherit a theme
    /// palette entry with weak contrast. Truecolor keeps it legible on both
    /// light and dark themes and the reset keeps the style out of the output.
    func testReplayRowStyleIsHighContrastAndResetsBeforeOutput() {
        XCTAssertEqual(ShellCommandIntegration.replayStyle, #"\e[1;38;2;255;255;255;48;2;217;27;118m"#)
        XCTAssertEqual(ShellCommandIntegration.replayStyleReset, #"\e[0m"#)
        let wrapped = "\(ShellCommandIntegration.replayStyle)%s\(ShellCommandIntegration.replayStyleReset)"
        for snippet in [ShellCommandIntegration.zsh, ShellCommandIntegration.bash, ShellCommandIntegration.fish] {
            XCTAssertTrue(snippet.contains(wrapped))
        }
    }
}
