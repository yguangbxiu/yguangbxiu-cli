import XCTest
@testable import YgbxKit

final class SidebarModelReadoutTests: XCTestCase {
    // MARK: - dsh-tui config (no model flags on its launch command)

    private func writeDshConfig(
        home: URL,
        model: String?,
        effort: String?
    ) throws {
        let dir = home.appendingPathComponent(
            DshModelConfigReadout.configFolderName, isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let model {
            try "{ \"provider\": \"tokenhub-v3\", \"model\": \"\(model)\" }"
                .write(to: dir.appendingPathComponent("model.json"), atomically: true, encoding: .utf8)
        }
        if let effort {
            try "{ \"effort\": \"\(effort)\" }"
                .write(to: dir.appendingPathComponent("effort.json"), atomically: true, encoding: .utf8)
        }
    }

    func testDshConfigReadsModelAndEffort() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-readout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try writeDshConfig(home: home, model: "deepseek-v4.1-flash-1214", effort: "high")

        let readout = DshModelConfigReadout.read(home: home)
        XCTAssertEqual(readout?.model, "deepseek-v4.1-flash-1214")
        XCTAssertEqual(readout?.effort, "high")
        XCTAssertEqual(readout?.text, "deepseek-v4.1-flash-1214 high")
    }

    func testDshConfigModelOnlyOmitsEffort() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-readout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try writeDshConfig(home: home, model: "deepseek-v4.1-flash", effort: nil)

        let readout = DshModelConfigReadout.read(home: home)
        XCTAssertEqual(readout?.model, "deepseek-v4.1-flash")
        XCTAssertNil(readout?.effort)
        XCTAssertEqual(readout?.text, "deepseek-v4.1-flash")
    }

    func testDshConfigReturnsNilWithoutModel() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-readout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        // No config at all — the sidebar keeps showing the agent name.
        XCTAssertNil(DshModelConfigReadout.read(home: home))

        try writeDshConfig(home: home, model: nil, effort: "high")
        XCTAssertNil(DshModelConfigReadout.read(home: home))
    }

    private func writeSessionIndex(home: URL, entries: [String: Any]) throws {
        let dir = home.appendingPathComponent(
            DshModelConfigReadout.configFolderName, isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let doc: [String: Any] = ["version": 1, "entries": entries]
        let data = try JSONSerialization.data(withJSONObject: doc)
        try data.write(to: dir.appendingPathComponent("session-index.json"))
    }

    func testDshConfigPrefersPerConversationModel() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-readout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try writeDshConfig(home: home, model: "global-last-pick", effort: "high")
        try writeSessionIndex(home: home, entries: [
            "cid-a": ["derived": ["model": "task-a-model"]],
            "cid-b": ["derived": ["title": "no model yet"]]
        ])

        // A known conversation reads its own model; effort stays global.
        let perTask = try XCTUnwrap(DshModelConfigReadout.read(home: home, conversationId: "cid-a"))
        XCTAssertEqual(perTask.model, "task-a-model")
        XCTAssertEqual(perTask.effort, "high")
        // Unknown id, entry without a model, and no id at all all fall back to
        // the global config (a fresh session predates its index entry).
        XCTAssertEqual(
            DshModelConfigReadout.read(home: home, conversationId: "cid-missing")?.model,
            "global-last-pick"
        )
        XCTAssertEqual(
            DshModelConfigReadout.read(home: home, conversationId: "cid-b")?.model,
            "global-last-pick"
        )
        XCTAssertEqual(
            DshModelConfigReadout.read(home: home)?.model,
            "global-last-pick"
        )
    }

    func testDshSessionIndexCacheFollowsFileRewrites() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-index-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try writeSessionIndex(home: home, entries: [
            "cid-a": ["derived": ["model": "first-model"]]
        ])
        XCTAssertEqual(
            DshModelConfigReadout.read(home: home, conversationId: "cid-a")?.model,
            "first-model"
        )
        // A live dsh-tui rewrite (a new conversation, a model switch) must
        // invalidate the cached map on the next read. The replacement is
        // longer so size + mtime both move even on coarse clocks.
        try writeSessionIndex(home: home, entries: [
            "cid-a": ["derived": ["model": "second-longer-model"]],
            "cid-b": ["derived": ["model": "task-b-model"]]
        ])
        XCTAssertEqual(
            DshModelConfigReadout.read(home: home, conversationId: "cid-a")?.model,
            "second-longer-model"
        )
        XCTAssertEqual(
            DshModelConfigReadout.read(home: home, conversationId: "cid-b")?.model,
            "task-b-model"
        )
        // Deleting the index drops the entry (and the cache), so the global
        // fallback takes over again.
        try FileManager.default.removeItem(
            at: home.appendingPathComponent(DshModelConfigReadout.configFolderName, isDirectory: true)
                .appendingPathComponent("session-index.json")
        )
        XCTAssertNil(DshModelConfigReadout.read(home: home, conversationId: "cid-b"))
    }

    func testParsesModelAndEffortFromStandardFlags() {
        let readout = SidebarModelReadout.parse(
            command: "dsh-tui --continue --model deepseek-v4.1-flash --effort max"
        )
        XCTAssertEqual(readout?.model, "deepseek-v4.1-flash")
        XCTAssertEqual(readout?.effort, "max")
        XCTAssertEqual(readout?.text, "deepseek-v4.1-flash max")
    }

    func testParsesEqualsFormsAndLowercasesEffort() {
        let readout = SidebarModelReadout.parse(
            command: "claude --model=claude-opus-4-5 --reasoning-effort=HIGH"
        )
        XCTAssertEqual(readout?.model, "claude-opus-4-5")
        XCTAssertEqual(readout?.effort, "high")
    }

    func testParsesCodexShortModelAndReasoningConfig() {
        let readout = SidebarModelReadout.parse(
            command: "codex -m gpt-5.2-codex -c model_reasoning_effort=\"xhigh\""
        )
        XCTAssertEqual(readout?.model, "gpt-5.2-codex")
        XCTAssertEqual(readout?.effort, "xhigh")
    }

    func testParsesThinkingAliasesAndQuotedShellTokens() {
        let readout = SidebarModelReadout.parse(
            command: "agent --model \"deepseek-v4.1-flash\" --thinking max"
        )
        XCTAssertEqual(readout?.model, "deepseek-v4.1-flash")
        XCTAssertEqual(readout?.effort, "max")
    }

    func testReturnsNilWhenNoConcreteModelWasNamed() {
        XCTAssertNil(SidebarModelReadout.parse(command: nil))
        XCTAssertNil(SidebarModelReadout.parse(command: ""))
        XCTAssertNil(SidebarModelReadout.parse(command: "dsh-tui --continue"))
        XCTAssertNil(SidebarModelReadout.parse(command: "agent --effort max"))
    }

    func testModelOnlyOmitsEffort() {
        let readout = SidebarModelReadout.parse(command: "claude --model opus")
        XCTAssertEqual(readout?.model, "opus")
        XCTAssertNil(readout?.effort)
        XCTAssertEqual(readout?.text, "opus")
    }

    @MainActor
    func testRefreshFollowsLaunchCommandFirst() {
        let session = Session(
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.refreshModelReadout(launchCommand: "dsh-tui --model deepseek-v4.1-flash --effort max")
        XCTAssertEqual(session.modelReadout?.text, "deepseek-v4.1-flash max")
        // A plain shell with no model source keeps the agent-name fallback.
        session.refreshModelReadout(launchCommand: "zsh")
        XCTAssertNil(session.modelReadout)
    }

    @MainActor
    func testRefreshDerivesForShellToDshUpgrade() {
        // The user's real dsh-tui settings on disk decide the exact text here;
        // what this pins is the wiring: upgrading a shell tab to a DSH TUI
        // outside `spawnSession` must (re-)derive the readout instead of
        // leaving the row on the bare agent name.
        let dsh = AgentTemplate(
            id: "dsh-tui",
            title: "DSH TUI",
            symbol: "sparkles",
            iconAsset: nil,
            tintHex: nil,
            initialCommand: "dsh-tui --continue"
        )
        let session = Session(
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.agent = dsh
        session.refreshModelReadout()
        XCTAssertEqual(session.modelReadout, DshModelConfigReadout.read())
        // Reverting to the shell drops the readout again.
        session.agent = .terminal
        session.refreshModelReadout()
        XCTAssertNil(session.modelReadout)
    }

    func testShellTokensRespectQuotes() {
        XCTAssertEqual(
            SidebarModelReadout.shellTokens("a --model \"my model\" 'x y'"),
            ["a", "--model", "my model", "x y"]
        )
    }

    func testSelectionDropsUnreadToActualState() {
        XCTAssertEqual(
            SidebarRowStatus.unread.resolvedForSelection(isSelected: true, isDone: true),
            .done
        )
        XCTAssertEqual(
            SidebarRowStatus.unread.resolvedForSelection(isSelected: true, isDone: false),
            .idle
        )
        XCTAssertEqual(
            SidebarRowStatus.unread.resolvedForSelection(isSelected: false, isDone: true),
            .unread
        )
        // Live states are not settled by looking.
        XCTAssertEqual(
            SidebarRowStatus.running.resolvedForSelection(isSelected: true, isDone: false),
            .running
        )
    }

    func testStateRingOnlyOnLiveStates() {
        XCTAssertTrue(SidebarRowStatus.running.showsStateRing)
        XCTAssertTrue(SidebarRowStatus.approval.showsStateRing)
        XCTAssertTrue(SidebarRowStatus.input.showsStateRing)
        XCTAssertTrue(SidebarRowStatus.unread.showsStateRing)
        XCTAssertTrue(SidebarRowStatus.failure.showsStateRing)
        XCTAssertTrue(SidebarRowStatus.done.showsStateRing)
        XCTAssertFalse(SidebarRowStatus.idle.showsStateRing)
    }

    @MainActor
    func testCompletedRunKeepsCalmFlowAndWire() {
        // A shell command finishing while watched has no unseen debt, yet it
        // must not fall back to a dead idle row: done carries its own green
        // flow kind and reports a wire branch.
        XCTAssertEqual(
            StatusFlowKind.forRow(
                isRunning: false, isAttention: false, hasFailure: false,
                hasUnread: false, isSelected: true, isDone: true
            ),
            .done
        )
        // Circuit rule: a watched finish with no unseen result is stationary
        // (no trunk branch, no motes, no wash); an unseen finish still flows.
        XCTAssertNil(
            SidebarCircuitModel.profile(
                isAttention: false, isQuestion: false, hasFailure: false,
                hasUnread: false, isRunning: false, isServing: false, isDone: true
            )
        )
        XCTAssertEqual(
            SidebarCircuitModel.profile(
                isAttention: false, isQuestion: false, hasFailure: false,
                hasUnread: true, isRunning: false, isServing: false, isDone: true
            ),
            .unread
        )
        // Unread still outranks done when the finished result is unseen.
        XCTAssertEqual(
            StatusFlowKind.forRow(
                isRunning: false, isAttention: false, hasUnread: true,
                isSelected: false, isDone: true
            ),
            .unread
        )
        XCTAssertEqual(StatusFlowKind.done.beam, Theme.sidebarFlowDone)
        XCTAssertEqual(StatusFlowKind.done.dash.reduce(0, +), 32)
        XCTAssertFalse(StatusFlowKind.done.showsSpark)
    }

    @MainActor
    func testSuccessfulShellCompletionCountsAsDone() {
        let session = Session(
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        XCTAssertFalse(SessionActivityReadout(session: session).isDone)
        let finishedAt = Date()
        session.lastCompletedCommand = .init(
            text: "npm run dev", exit: 0, duration: 1.0, finishedAt: finishedAt
        )
        let readout = SessionActivityReadout(session: session)
        XCTAssertTrue(readout.isDone)
        XCTAssertEqual(readout.completedAt, finishedAt)
        XCTAssertEqual(SidebarRowStatus(session: session), .done)
        XCTAssertEqual(SidebarRowStatus(session: session).flowKind, .done)
        // A failed shell command must not turn into a green done row.
        session.lastCompletedCommand = .init(
            text: "false", exit: 2, duration: 0.1, finishedAt: finishedAt
        )
        XCTAssertFalse(SessionActivityReadout(session: session).isDone)
    }

    func testPerStateMotionTablesAreDistinctAndSumToFullLoop() {
        let kinds: [StatusFlowKind] = [.running, .attention, .input, .unread, .failure, .done]
        var ringCycles = Set<TimeInterval>()
        var borderCycles = Set<TimeInterval>()
        var scanCycles = Set<TimeInterval>()
        for kind in kinds {
            let ring = SidebarFlowMotion.tileRingStyle(for: kind)
            let ringSum = ring.dash.reduce(0, +)
            // Pattern period must divide the 100-unit loop so the lap has no seam.
            XCTAssertEqual((100 / ringSum).rounded(), 100 / ringSum, accuracy: 0.0001, "\(kind)")
            let border = SidebarFlowMotion.rowBorderStyle(for: kind)
            let borderSum = border.dash.reduce(0, +)
            XCTAssertEqual((100 / borderSum).rounded(), 100 / borderSum, accuracy: 0.0001, "\(kind)")
            ringCycles.insert(ring.cycle)
            borderCycles.insert(border.cycle)
            scanCycles.insert(SidebarFlowMotion.rowScanCycle(for: kind))
        }
        XCTAssertEqual(ringCycles.count, kinds.count)
        XCTAssertEqual(borderCycles.count, kinds.count)
        XCTAssertEqual(scanCycles.count, kinds.count)

        // Urgency order: failure quickest, running calmest.
        XCTAssertEqual(SidebarFlowMotion.rowScanCycle(for: .failure), 1.3, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.rowScanCycle(for: .attention), 1.9, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.rowScanCycle(for: .unread), 2.6, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.rowScanCycle(for: .input), 3.0, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.rowScanCycle(for: .running), 3.4, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.rowScanCycle(for: .done), 3.6, accuracy: 0.0001)
    }

    @MainActor
    func testDoneFlowSettlesAfterBoundedCelebrationWindow() async {
        let session = Session(
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.lastCompletedCommand = .init(
            text: "npm test", exit: 0, duration: 1.0, finishedAt: Date()
        )
        session.celebrateDone(duration: 0.05)

        let celebrating = SessionActivityReadout(session: session)
        XCTAssertTrue(celebrating.isDone)
        XCTAssertTrue(celebrating.showsDoneFlow)
        XCTAssertEqual(
            StatusFlowKind.forRow(
                isRunning: false, isAttention: false, hasFailure: false,
                hasUnread: false, isSelected: true, isDone: celebrating.showsDoneFlow
            ),
            .done
        )

        try? await Task.sleep(nanoseconds: 350_000_000)

        let settled = SessionActivityReadout(session: session)
        // The green ✓ / static border stay forever; only the flow stops.
        XCTAssertTrue(settled.isDone)
        XCTAssertFalse(settled.showsDoneFlow, "settled done must stop mounting animated layers")
        XCTAssertEqual(SidebarRowStatus(session: session), .done)
        XCTAssertNil(StatusFlowKind.forRow(
            isRunning: false, isAttention: false, hasFailure: false,
            hasUnread: false, isSelected: true, isDone: settled.showsDoneFlow
        ))
    }

    @MainActor
    func testNewRunCancelsDoneCelebrationImmediately() {
        let session = Session(
            engine: TestEngine(),
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.lastCompletedCommand = .init(
            text: "npm test", exit: 0, duration: 1.0, finishedAt: Date()
        )
        session.celebrateDone(duration: 60)
        XCTAssertTrue(SessionActivityReadout(session: session).showsDoneFlow)

        session.clearDoneCelebration()
        let readout = SessionActivityReadout(session: session)
        XCTAssertFalse(readout.showsDoneFlow)
        XCTAssertTrue(readout.isDone, "cancelling the flow must not erase the finished state")
    }

    @MainActor
    func testSettledDoneFolderDropsOutOfActiveAnimationSet() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-done-settle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: root)
        let session = try XCTUnwrap(workspace.taskRows.first?.session)
        session.lastCompletedCommand = .init(
            text: "npm test", exit: 0, duration: 1.0, finishedAt: Date()
        )
        session.celebrateDone(duration: 0.05)
        XCTAssertTrue(workspace.sidebarFolderActive, "the celebration window drives folder motion")

        try? await Task.sleep(nanoseconds: 350_000_000)

        XCTAssertTrue(SessionActivityReadout(session: session).isDone)
        XCTAssertFalse(SessionActivityReadout(session: session).showsDoneFlow)
        XCTAssertFalse(
            workspace.sidebarFolderActive,
            "a settled done folder must unmount folder/row/trunk animations"
        )
        XCTAssertEqual(SidebarRowStatus(session: session), .done)
    }

    func testStepCadenceQuantisesApprovalAndFailure() {
        XCTAssertEqual(
            SidebarFlowMotion.flowProgress(0.12, steps: nil),
            0.12, accuracy: 0.0001
        )
        XCTAssertEqual(
            SidebarFlowMotion.flowProgress(0.24, steps: 4),
            0.0, accuracy: 0.0001
        )
        XCTAssertEqual(
            SidebarFlowMotion.flowProgress(0.26, steps: 4),
            0.25, accuracy: 0.0001
        )
        XCTAssertEqual(
            SidebarFlowMotion.flowProgress(0.99, steps: 5),
            0.8, accuracy: 0.0001
        )
    }
}
