import XCTest
@testable import YgbxKit

/// The replay is built from the SAME plan segments delivery uses, so these
/// tests pin the shared behaviour: repeats expand into that many steps, a
/// submit step always terminates the timeline, and the catalog covers every
/// key the parser recognises (no key is missing from the cheat sheet).
final class SavedCommandReplayTests: XCTestCase {

    func testFiveTabsBecomeFiveKeySteps() {
        let steps = SavedCommandReplay.steps(for: "{{tab:5}}")
        XCTAssertEqual(steps.count, 5)
        XCTAssertTrue(steps.allSatisfy { $0.role == .key && $0.glyph == "⇥" })
        XCTAssertEqual(steps.map(\.labelArgs).compactMap { $0.dropLast().last }, ["1", "2", "3", "4", "5"])
        XCTAssertEqual(Set(steps.map(\.labelArgs).compactMap { $0.last }), ["5"])
    }

    func testFillAndTextBecomeSteps() {
        let steps = SavedCommandReplay.steps(for: "git checkout {{branch}}{{tab}}")
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps[0].role, .type)
        XCTAssertEqual(steps[0].lineAfter, "git checkout ")
        XCTAssertEqual(steps[1].role, .fill)
        XCTAssertEqual(steps[1].labelArgs, ["{{branch}}", "main"])
        XCTAssertEqual(steps[1].lineAfter, "git checkout main")
        XCTAssertEqual(steps[2].role, .key)
    }

    func testDefaultValueIsUsedAsExample() {
        let steps = SavedCommandReplay.steps(for: "echo {{branch:hotfix}}")
        XCTAssertEqual(steps[1].labelArgs, ["{{branch:hotfix}}", "hotfix"])
        XCTAssertEqual(steps[1].lineAfter, "echo hotfix")
    }

    func testEnterAddsSubmitThenDoneAndClearsTheLine() {
        let steps = SavedCommandReplay.steps(for: "ls{{enter}}")
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps[1].role, .submit)
        XCTAssertEqual(steps[1].glyph, "⏎")
        XCTAssertEqual(steps[2].role, .done)
        XCTAssertEqual(steps[2].lineAfter, "")
    }

    func testBackspaceChangesTheLineInTheTimeline() {
        let steps = SavedCommandReplay.steps(for: "abcd{{backspace:2}}")
        let keySteps = steps.filter { $0.role == .key }
        XCTAssertEqual(keySteps.count, 2)
        XCTAssertEqual(keySteps[0].lineAfter, "abc")
        XCTAssertEqual(keySteps[1].lineAfter, "ab")
    }

    func testInvalidCommandYieldsOneErrorStep() {
        let steps = SavedCommandReplay.steps(for: "{{tab:abc}}")
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].labelKey, "replayInvalidCommand %@")
        XCTAssertFalse(steps[0].labelArgs[0].isEmpty)
    }

    func testPlainTextHasOneStep() {
        let steps = SavedCommandReplay.steps(for: "git status")
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].role, .type)
        XCTAssertEqual(steps[0].lineAfter, "git status")
    }

    func testIDsAreSequential() {
        let steps = SavedCommandReplay.steps(for: "echo {{branch}}{{tab:3}}{{enter}}")
        XCTAssertEqual(steps.map(\.id), Array(0..<steps.count))
    }

    // MARK: - Catalog reuse

    func testCatalogCoversEveryParserKey() {
        let catalogKeys = SavedCommandVariableCatalog.keys.compactMap { entry -> SavedCommandKey? in
            if case .key(let key) = entry { return key }
            return nil
        }
        XCTAssertEqual(catalogKeys, SavedCommandKey.allCases)
    }

    func testCatalogHasFillExamplesAndSubmitIsEnter() {
        XCTAssertEqual(SavedCommandVariableCatalog.fillExamples.count, 2)
        let submits = SavedCommandVariableCatalog.keys.filter(SavedCommandVariableCatalog.isSubmit)
        XCTAssertEqual(submits.count, 1)
        XCTAssertEqual(submits.first, .key(.enter))
    }

    func testEveryCatalogEntryHasAHintKey() {
        let all = SavedCommandVariableCatalog.fillExamples + SavedCommandVariableCatalog.keys
        for entry in all {
            XCTAssertFalse(SavedCommandVariableCatalog.hintKey(for: entry).isEmpty)
        }
    }

    func testVariableNameRuleIsSharedWithTheFillForm() {
        for name in ["branch", "tabNo", "my_var", "A1"] {
            XCTAssertTrue(SavedCommandPlan.isValidVariableName(name))
            XCTAssertEqual(SavedCommandVariables.fields(in: "{{\(name)}}").map(\.name), [name])
        }
        for bad in ["", "a-b", "a b", "中文"] {
            XCTAssertFalse(SavedCommandPlan.isValidVariableName(bad))
            XCTAssertTrue(SavedCommandVariables.fields(in: "{{\(bad)}}").isEmpty)
        }
    }
}

@MainActor
final class SavedCommandPlacementDeliveryTests: XCTestCase {
    private func freshSession() -> (Session, TestEngine) {
        let engine = TestEngine()
        let session = Session(engine: engine, currentDirectory: URL(fileURLWithPath: "/tmp"), agent: .terminal)
        return (session, engine)
    }

    func testFillQueuesForAFreshTabAndTypesAtTheFirstPrompt() async throws {
        let (session, engine) = freshSession()
        session.pendingSavedCommandGrace = .milliseconds(10)
        XCTAssertFalse(session.canTypeIntoTerminal)

        // `.newTab`: the fresh tab's shell has not handshaked yet.
        XCTAssertTrue(CommandInsert.fill(
            "git status", on: session, allowingAgentForeground: true, queueIfNotReady: true
        ))
        XCTAssertTrue(session.hasPendingSavedCommand)
        XCTAssertTrue(engine.sentInputs.isEmpty, "nothing may be typed before the prompt arrives")

        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        // A shell that has not announced ZLE yet gets a short grace window —
        // its first `available` may be a zsh whose `zle` marker is still to come.
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertFalse(session.hasPendingSavedCommand)
        XCTAssertEqual(engine.sentInputs, ["git status"])
    }

    func testFillWithoutQueueStillRefusesAFreshTab() {
        let (session, engine) = freshSession()
        // Existing `.currentSplit` behaviour is unchanged: a tab that cannot
        // take input is refused (and beeps), not queued.
        XCTAssertFalse(CommandInsert.fill("git status", on: session, allowingAgentForeground: true))
        XCTAssertFalse(session.hasPendingSavedCommand)
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    func testQueuedSavedCommandWaitsForZleOnShellsThatAnnounceIt() {
        let (session, engine) = freshSession()
        engine.foregroundPid = 123
        session.queueSavedCommand("pnpm test")

        // `available` (precmd) is not enough for zsh's ZLE: the text would be
        // echoed in cooked mode and swallowed. A `.zle` marker releases it.
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(session.hasPendingSavedCommand)
        XCTAssertTrue(engine.sentInputs.isEmpty)

        _ = session.consumeShellControlTitle("ygbx-shell-control:zle:123")
        XCTAssertFalse(session.hasPendingSavedCommand)
        XCTAssertEqual(engine.sentInputs, ["pnpm test"])
    }

    func testQueuedSavedCommandExpiresSoItNeverLandsAtALaterPrompt() {
        let (session, engine) = freshSession()
        session.pendingSavedCommandLifetime = .zero
        engine.foregroundPid = 123
        session.queueSavedCommand("echo stale")

        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertFalse(session.hasPendingSavedCommand)
        XCTAssertTrue(engine.sentInputs.isEmpty)
    }

    func testDeliverQueuesAFilledCommandAndTypesKeysAtThePrompt() async throws {
        let (session, engine) = freshSession()
        session.pendingSavedCommandGrace = .milliseconds(10)
        XCTAssertTrue(CommandInsert.deliver(
            "ls {{tab}}{{enter}}", values: [:], on: session, queueIfNotReady: true
        ))
        XCTAssertTrue(session.hasPendingSavedCommand)
        XCTAssertTrue(engine.sentInputs.isEmpty)

        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(session.hasPendingSavedCommand)
        XCTAssertEqual(engine.sentInputs, ["ls "])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.tab, .enter])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.count), [1, 1])
    }

    // MARK: - Directory dimension (07 运行位置·目录)

    func testDirectoryPrefixNilForAnyOrSameDirectory() {
        let (session, _) = freshSession() // /tmp
        let workspace = Workspace(
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            root: PaneNode(pane: Pane())
        )
        let any = SavedCommand(title: "A", command: "ls", scope: .global, directory: .any)
        XCTAssertNil(CommandInsert.directoryPrefix(for: any, on: session, workspace: workspace))

        let project = SavedCommand(title: "P", command: "ls", scope: .global, directory: .project)
        XCTAssertNil(CommandInsert.directoryPrefix(for: project, on: session, workspace: workspace),
                     "already in the project root: no cd prefix")

        let other = SavedCommand(
            title: "D", command: "ls", scope: .global, directory: .directory("/var/tmp")
        )
        XCTAssertEqual(
            CommandInsert.directoryPrefix(for: other, on: session, workspace: workspace),
            "cd '/var/tmp' && "
        )
    }

    func testShellQuotedPathEscapesSingleQuotes() {
        XCTAssertEqual(CommandInsert.shellQuoted("/tmp/a b"), "'/tmp/a b'")
        XCTAssertEqual(CommandInsert.shellQuoted("/tmp/it's"), "'/tmp/it'\\''s'")
    }

    func testPreparedTextOnlyPrependsWhenPrefixGiven() {
        XCTAssertEqual(CommandInsert.preparedText("git status", prefix: nil), "git status")
        XCTAssertEqual(
            CommandInsert.preparedText("git status", prefix: "cd '/proj' && "),
            "cd '/proj' && git status"
        )
    }

    // MARK: - Run (07 运行结果)

    func testRunTypesAndPressesReturnOnReadyShell() {
        let (session, engine) = freshSession()
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        let id = UUID()
        XCTAssertTrue(CommandInsert.run("echo hi", on: session, runId: id))
        XCTAssertEqual(engine.sentInputs, ["echo hi"])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.enter])
        XCTAssertEqual(session.pendingSavedRunId, id)
    }

    func testRunWithKeyTokensPressesThemAndAddsReturnOnlyWhenNeeded() {
        let (session, engine) = freshSession()
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")

        // Already submits itself: no extra Return.
        XCTAssertTrue(CommandInsert.run("ls {{tab}}{{enter}}", on: session))
        XCTAssertEqual(engine.sentInputs, ["ls "])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.tab, .enter])

        // Tab only: a Return is appended so ▶ Run really runs.
        let (second, secondEngine) = freshSession()
        secondEngine.foregroundPid = 123
        _ = second.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(CommandInsert.run("ls {{tab}}", on: second))
        XCTAssertEqual(secondEngine.sentVirtualKeys.map(\.key), [.tab, .enter])
    }

    func testRunQueuesOnFreshTabAndRunsWhenPromptArrives() async throws {
        let (session, engine) = freshSession()
        session.pendingSavedCommandGrace = .milliseconds(10)
        let id = UUID()
        XCTAssertTrue(CommandInsert.run("make build", on: session, queueIfNotReady: true, runId: id))
        XCTAssertTrue(session.hasPendingSavedCommand)
        XCTAssertTrue(engine.sentInputs.isEmpty)

        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(session.hasPendingSavedCommand)
        XCTAssertEqual(engine.sentInputs, ["make build"])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.enter])
        XCTAssertEqual(session.pendingSavedRunId, id)
    }

    func testRunRefusesWhenAnAgentTUIHoldsTheForeground() {
        let (session, engine) = freshSession()
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        // An agent TUI now owns the terminal: typing is allowed (fill-only
        // sends text to its composer), but ▶ Run must not submit it as an
        // agent prompt.
        engine.foregroundPid = 456
        session.foregroundAgentDetector = { _ in true }
        XCTAssertTrue(session.canTypeIntoTerminal)
        XCTAssertFalse(session.canRunShellCommand)
        XCTAssertFalse(CommandInsert.run("git push", on: session, runId: UUID()))
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertTrue(engine.sentVirtualKeys.isEmpty)
        XCTAssertNil(session.pendingSavedRunId)
    }

    func testPendingRunOnlyRecordsTheMatchingCommand() {
        let (session, _) = freshSession()
        let id = UUID()
        session.armPendingSavedRun(id: id, expectedText: "make build")
        // An unrelated command finishing consumes the arm and is ignored.
        XCTAssertNil(session.consumePendingSavedRun(matching: "git status"))
        XCTAssertNil(session.pendingSavedRunId)
        XCTAssertNil(session.consumePendingSavedRun(matching: "make build"))

        // Same command text → recorded.
        session.armPendingSavedRun(id: id, expectedText: "make build")
        XCTAssertEqual(session.consumePendingSavedRun(matching: "make build"), id)
        XCTAssertNil(session.pendingSavedRunId)
    }

    func testPendingRunExpires() {
        let (session, _) = freshSession()
        let id = UUID()
        let now = ContinuousClock.now
        session.armPendingSavedRun(id: id, expectedText: "swift test", now: now)
        XCTAssertNil(session.consumePendingSavedRun(
            matching: "swift test",
            now: now + .seconds(3601)
        ))
        XCTAssertNil(session.pendingSavedRunId)
    }

    func testRunWithEnterTokenPairsAgainstTheTypedLine() {
        let (session, engine) = freshSession()
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        let id = UUID()
        XCTAssertTrue(CommandInsert.run("make build{{enter}}", on: session, runId: id))
        XCTAssertEqual(engine.sentInputs, ["make build"])
        XCTAssertEqual(session.pendingSavedRunId, id)
        XCTAssertEqual(session.consumePendingSavedRun(matching: "make build"), id)
    }

    func testRunWithEditingKeyLeavesTheRunUnpaired() {
        let (session, engine) = freshSession()
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        let id = UUID()
        XCTAssertTrue(CommandInsert.run("ls {{tab}}{{enter}}", on: session, runId: id))
        // Tab completion rewrites the line, so the finish cannot be matched
        // to the saved command; leave the run unpaired instead of guessing.
        XCTAssertNil(session.pendingSavedRunId)
        XCTAssertNil(session.consumePendingSavedRun(matching: "ls file"))
    }

    func testBlankSpecificFolderFallsBackToProjectRoot() {
        let (session, _) = freshSession() // /tmp
        let workspace = Workspace(
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            root: PaneNode(pane: Pane()),
            rootDirectory: URL(fileURLWithPath: "/proj")
        )
        let command = SavedCommand(
            title: "Blank", command: "ls", scope: .global, directory: .directory("  ")
        )
        XCTAssertEqual(
            CommandInsert.resolvedDirectory(for: command, session: session, workspace: workspace),
            URL(fileURLWithPath: "/proj")
        )
        // Blank behaves like .project: the tab sits in /tmp while the project
        // root is /proj, so the current-split prefix is the same cd.
        XCTAssertEqual(
            CommandInsert.directoryPrefix(for: command, on: session, workspace: workspace),
            "cd '/proj' && "
        )
    }

    func testRunFillsVariablesBeforeTyping() {
        let (session, engine) = freshSession()
        engine.foregroundPid = 123
        _ = session.consumeShellControlTitle("ygbx-shell-control:available:123")
        XCTAssertTrue(CommandInsert.run("git checkout {{branch}}", values: ["branch": "main"], on: session))
        XCTAssertEqual(engine.sentInputs, ["git checkout main"])
    }

    func testDefaultPlacementKeepsTheChosenTab() {
        let (session, _) = freshSession()
        let command = SavedCommand(title: "Pull", command: "git pull", scope: .global)
        XCTAssertEqual(command.placement, .currentSplit)
    }
}
