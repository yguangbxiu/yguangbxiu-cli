import XCTest
@testable import YgbxKit

/// DSH session-store reader (History list side): the official persistence
/// backend's zstd-framed JSONL logs under `~/.dsh/sessions`.
final class DshSessionStoreTests: XCTestCase {
    // Fixtures generated with zstd 1.5.7 (the version vendored in CZstd):
    // each line compressed as its OWN frame, concatenated the way DSH's
    // append-only writer lays a log down:
    //   frame 1  header
    //   frame 2  session/title "first title" (fallback)
    //   frame 3  user/message (source.kind=user) "first user prompt"
    //   frame 4  assistant/message
    //   frame 5  session/title "renamed title" (user rename appended last)
    private static let fullZstdLogBase64 =
        "KLUv/QRYXQQA4skfH1ClVgcEQZCUet9qWS3eyKZoWAhFKIzU5ndAY2ad3gOBgK90C13P65sny0NDbtxRold0ZAN8XruGHd4jno5L6JeXGTHf0RePjEhkNHL9OpgjwbK0hDWlDQhN0XdhuR1L5uhLYoyxtNZaSSmlknL9viOmkhtHh8+bk+f1HB99gAMAgVm4RNqWJs3SBwYotS/9BFh1AwBixxgcYGvbVIzdv/7/3+jvG94TLlnQJKPBMaAIwAkuAoD33hWWi9YyOR5hVrnDK3scDR8pVALPjiKUkcy6BJqfTY53+OxEjlIqrERYahkOS+F12T4a4B3lo2vrbQHTLLPy8dp49F0CAF4R7nBQUFUzwa8otS/9BFhdBACCCR4eYEXbBhZW9cpiEy0S4/cfIVwEGRbZq/lzIAkGDusEgXdlaWvp+XbQJC3r+Ph+1PEMtsd3ZanFm7wm6xgfE+/dGLbtWGV3NK9anvgG0Ebke2kvlrzJp07KEUEICBmggwoGdPLKqD6efEP5eFUkZmUEq+ye1xbQbwIFAD6COJ4Y/yE/1ahDKYIZDHf6+Ci1L/0EWJUDAKIHGBpwTdo1kDGJxG4aFCqxQKoq1i9FRdI+V329F4C1FmJZ5WMVA4o+8yH5w/ma1yVhM2NRbo7Jrw2dVTnu5oxHhe2clA4hoVQwJHROJbltcG7k2pwL3E1FcMVvsos+JxO5mwUAqlH8UXwwThGB4OFVzPd6KfMotS/9BFhFAwAyRxcacGl1VJ4V4ceTg6JSEXqd/kUiUzeMF04P/0xGjNHvuji9HEMYpm94S6I2BUJalQ9+UKpvgPWm3J/TMK1WLZtzkHSOhBIiSCj9xtbmSCtXGz+xbAMuYapXp69YrGECAEAgyOGgoGhszYY="
    // Same first four frames + only the first 8 bytes of a fifth frame
    // (a rename "never decoded") — a torn final frame after a crash.
    private static let tornTailZstdLogBase64 =
        "KLUv/QRYXQQA4skfH1ClVgcEQZCUet9qWS3eyKZoWAhFKIzU5ndAY2ad3gOBgK90C13P65sny0NDbtxRold0ZAN8XruGHd4jno5L6JeXGTHf0RePjEhkNHL9OpgjwbK0hDWlDQhN0XdhuR1L5uhLYoyxtNZaSSmlknL9viOmkhtHh8+bk+f1HB99gAMAgVm4RNqWJs3SBwYotS/9BFh1AwBixxgcYGvbVIzdv/7/3+jvG94TLlnQJKPBMaAIwAkuAoD33hWWi9YyOR5hVrnDK3scDR8pVALPjiKUkcy6BJqfTY53+OxEjlIqrERYahkOS+F12T4a4B3lo2vrbQHTLLPy8dp49F0CAF4R7nBQUFUzwa8otS/9BFhdBACCCR4eYEXbBhZW9cpiEy0S4/cfIVwEGRbZq/lzIAkGDusEgXdlaWvp+XbQJC3r+Ph+1PEMtsd3ZanFm7wm6xgfE+/dGLbtWGV3NK9anvgG0Ebke2kvlrzJp07KEUEICBmggwoGdPLKqD6efEP5eFUkZmUEq+ye1xbQbwIFAD6COJ4Y/yE/1ahDKYIZDHf6+Ci1L/0EWEUDADJHFxpwaXVUnhXhx5ODolIRep3+RSJTN4wXTg//TEaM0e+6OL0cQximb3hLojYFQlqVD35Qqm+A9abcn9MwrVYtm3OQdI6EEiJIKP3G1uZIK1cbP7FsAy5hqlenr1isYQIAQCDI4aCgaGzNhii1L/0EWGUD"
    // Header frame only: a session created and abandoned before any prompt.
    private static let headerOnlyZstdLogBase64 =
        "KLUv/QRYXQQA4skfH1ClVgcEQZCUet9qWS3eyKZoWAhFKIzU5ndAY2ad3gOBgK90C13P65sny0NDbtxRold0ZAN8XruGHd4jno5L6JeXGTHf0RePjEhkNHL9OpgjwbK0hDWlDQhN0XdhuR1L5uhLYoyxtNZaSSmlknL9viOmkhtHh8+bk+f1HB99gAMAgVm4RNqWJs3SBwY="

    private let headerLine = #"{"type":"session","version":4,"id":"11111111-2222-3333-4444-555555555555","createdAt":1798717407556,"cwd":"/tmp/proj","isSeeded":false,"delegationDepth":0,"agentPreset":"standard"}"#

    // MARK: - Fixtures

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func sessionDir(root: URL, project: String = "--tmp-proj--", id: String) -> URL {
        root.appendingPathComponent(project, isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    @discardableResult
    private func writePlainLog(
        root: URL,
        id: String,
        name: String = "session.v4.jsonl",
        lines: [String],
        mtime: Date? = nil,
        project: String = "--tmp-proj--"
    ) throws -> URL {
        let dir = sessionDir(root: root, project: project, id: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        if let mtime {
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        }
        return url
    }

    @discardableResult
    private func writeZstdLog(
        root: URL,
        id: String,
        name: String = "session.v4.jsonl.zstd",
        base64: String,
        mtime: Date? = nil,
        project: String = "--tmp-proj--"
    ) throws -> URL {
        let dir = sessionDir(root: root, project: project, id: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try XCTUnwrap(Data(base64Encoded: base64)).write(to: url)
        if let mtime {
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        }
        return url
    }

    private func plainSessionLines(
        id: String,
        cwd: String = "/tmp/proj",
        title: String? = "a stored title",
        userText: String? = "a human prompt",
        extraHeader: [String: Any] = [:]
    ) -> [String] {
        var header: [String: Any] = [
            "type": "session",
            "version": 4,
            "id": id,
            "createdAt": 1798717407556,
            "cwd": cwd,
            "isSeeded": false,
            "delegationDepth": 0,
            "agentPreset": "standard",
        ]
        for (key, value) in extraHeader { header[key] = value }
        var lines = [Self.jsonLine(header)]
        if let userText {
            lines.append(Self.jsonLine([
                "type": "user/message",
                "seq": 1,
                "time": 1798717407500,
                "data": [
                    "content": [["type": "text", "text": userText]],
                    "source": ["kind": "user"],
                    "role": "user",
                    "id": "u1",
                ],
                "surfaceOp": "append",
            ]))
        }
        if let title {
            lines.append(Self.jsonLine([
                "type": "session/title",
                "seq": 2,
                "time": 1798717407600,
                "data": ["title": title, "messageSeqs": [1], "source": ["kind": "provider"]],
            ]))
        }
        return lines
    }

    private static func jsonLine(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Zstd logs

    func testZstdLogDecodesHeaderAndLastTitleWins() throws {
        let root = try makeRoot()
        let mtime = Date(timeIntervalSince1970: 1_798_717_500)
        try writeZstdLog(root: root, id: "11111111-2222-3333-4444-555555555555", base64: Self.fullZstdLogBase64, mtime: mtime)

        let records = AgentSessionScanner.collectDsh(root: root)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.agentId, AgentTemplate.dshTuiHistoryID)
        XCTAssertEqual(record.conversationId, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(record.title, "renamed title", "the last session/title appended by /rename must win")
        XCTAssertEqual(record.cwd.path, "/tmp/proj")
        XCTAssertEqual(record.lastActivity, mtime)
    }

    func testTornFinalFrameKeepsRecoverablePrefix() throws {
        let root = try makeRoot()
        try writeZstdLog(root: root, id: "22222222-2222-3333-4444-555555555555", base64: Self.tornTailZstdLogBase64)

        let record = try XCTUnwrap(AgentSessionScanner.collectDsh(root: root).first)
        XCTAssertEqual(
            record.title, "renamed title",
            "a torn trailing frame must not corrupt the decoded prefix; its own partial title never decodes"
        )
        XCTAssertEqual(record.cwd.path, "/tmp/proj")
    }

    func testHeaderOnlyZstdLogIsNotAConversation() throws {
        let root = try makeRoot()
        try writeZstdLog(root: root, id: "33333333-2222-3333-4444-555555555555", base64: Self.headerOnlyZstdLogBase64)

        XCTAssertTrue(AgentSessionScanner.collectDsh(root: root).isEmpty)
    }

    func testZstdStreamHandlesByteAtATimeFeeding() throws {
        // Frame/chunk boundaries must not matter: feed the concatenated frames
        // one byte per call and expect the same five logical lines.
        let stream = try XCTUnwrap(DshZstdStream())
        var output: [UInt8] = []
        for byte in try XCTUnwrap(Data(base64Encoded: Self.fullZstdLogBase64)) {
            let ok = stream.decompress(Data([byte])) { chunk in
                output.append(contentsOf: chunk)
                return true
            }
            XCTAssertTrue(ok)
        }
        let text = String(decoding: output, as: UTF8.self)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 5)
        XCTAssertTrue(text.contains("\"renamed title\""))
        XCTAssertTrue(text.contains("\"first user prompt\""))
    }

    // MARK: - Plain JSONL logs (compression: none)

    func testPlainJSONLLogIsReadLikeZstd() throws {
        let root = try makeRoot()
        try writePlainLog(root: root, id: "44444444-2222-3333-4444-555555555555", lines: plainSessionLines(id: "44444444-2222-3333-4444-555555555555"))

        let record = try XCTUnwrap(AgentSessionScanner.collectDsh(root: root).first)
        XCTAssertEqual(record.conversationId, "44444444-2222-3333-4444-555555555555")
        XCTAssertEqual(record.title, "a stored title")
        XCTAssertEqual(record.cwd.path, "/tmp/proj")
    }

    // MARK: - Filtering rules

    func testSubagentHiddenEmptyAndInjectedOnlySessionsAreSkipped() throws {
        let root = try makeRoot()
        // Subagent run: resumable-looking but not a conversation of its own.
        try writePlainLog(root: root, id: "sub-1", lines: plainSessionLines(
            id: "sub-1", extraHeader: ["origin": "subagent", "parentSession": "parent-1", "delegationDepth": 1]
        ))
        // Session hidden by DSH (launch artifact from another entry point).
        try writePlainLog(root: root, id: "hidden-1", lines: plainSessionLines(
            id: "hidden-1", extraHeader: ["hidden": true]
        ))
        // Header only: created and abandoned before a prompt.
        try writePlainLog(root: root, id: "empty-1", lines: [headerLine])
        // Only injected context events (no source.kind == "user").
        try writePlainLog(root: root, id: "injected-1", lines: [headerLine] + [
            Self.jsonLine([
                "type": "user/message", "seq": 1,
                "data": [
                    "content": [["type": "text", "text": "<env>runtime context</env>"]],
                    "source": ["kind": "runtime-context"],
                    "role": "user", "id": "ctx-1",
                ],
            ]),
            Self.jsonLine([
                "type": "user/message", "seq": 2,
                "data": [
                    "content": [["type": "text", "text": "agent instructions"]],
                    "source": ["kind": "agent-instructions"],
                    "role": "user", "id": "ctx-2",
                ],
            ]),
        ])
        // The only real conversation.
        try writePlainLog(root: root, id: "real-1", lines: plainSessionLines(id: "real-1"))

        let records = AgentSessionScanner.collectDsh(root: root)
        XCTAssertEqual(records.map(\.conversationId), ["real-1"])
    }

    func testForkIsListed() throws {
        // `/fork` (and rewind copies) record parentSession without origin:
        // DSH lists them as their own conversation in the session family, so
        // History does too.
        let root = try makeRoot()
        try writePlainLog(root: root, id: "fork-1", lines: plainSessionLines(
            id: "fork-1", extraHeader: ["parentSession": "parent-1"]
        ))
        let record = try XCTUnwrap(AgentSessionScanner.collectDsh(root: root).first)
        XCTAssertEqual(record.conversationId, "fork-1")
    }

    func testTitleFallsBackToFirstHumanMessageNotInjectedContext() throws {
        let root = try makeRoot()
        try writePlainLog(root: root, id: "fallback-1", lines: [headerLine] + [
            Self.jsonLine([
                "type": "user/message", "seq": 1,
                "data": [
                    "content": [["type": "text", "text": "injected skill catalog"]],
                    "source": ["kind": "skill-catalog"],
                    "role": "user", "id": "ctx-1",
                ],
            ]),
            Self.jsonLine([
                "type": "user/message", "seq": 2,
                "data": [
                    "content": [
                        ["type": "text", "text": "  first human prompt  "],
                        ["type": "text", "text": "second block"],
                    ],
                    "source": ["kind": "user"],
                    "role": "user", "id": "u1",
                ],
                "surfaceOp": "append",
            ]),
        ])
        let record = try XCTUnwrap(AgentSessionScanner.collectDsh(root: root).first)
        XCTAssertEqual(record.title, "first human prompt")
    }

    func testTitleFallsBackToFirstUserMessageWhenNoTitleEvent() throws {
        let root = try makeRoot()
        try writePlainLog(root: root, id: "untitled-1", lines: plainSessionLines(id: "untitled-1", title: nil))
        let record = try XCTUnwrap(AgentSessionScanner.collectDsh(root: root).first)
        XCTAssertEqual(record.title, "a human prompt")
        XCTAssertEqual(record.conversationId, "untitled-1")
    }

    func testSessionWithoutCwdIsSkipped() throws {
        // A record with no directory to resume in would break every file
        // reference in the conversation — skip it like Claude's reader does.
        let root = try makeRoot()
        try writePlainLog(root: root, id: "no-cwd", lines: [
            Self.jsonLine(["type": "session", "version": 4, "id": "no-cwd", "createdAt": 1]),
            Self.jsonLine([
                "type": "user/message", "seq": 1,
                "data": [
                    "content": [["type": "text", "text": "hello"]],
                    "source": ["kind": "user"], "role": "user", "id": "u1",
                ],
            ]),
        ])
        XCTAssertTrue(AgentSessionScanner.collectDsh(root: root).isEmpty)
    }

    // MARK: - Generation selection / directory hygiene

    func testHighestGenerationWins() throws {
        let root = try makeRoot()
        // Old v3 generation with a stale title next to the current v4 zstd one.
        try writePlainLog(root: root, id: "gen-1", name: "session.v3.jsonl",
                          lines: plainSessionLines(id: "gen-1", title: "old generation"))
        try writeZstdLog(root: root, id: "gen-1", base64: Self.fullZstdLogBase64)

        let record = try XCTUnwrap(AgentSessionScanner.collectDsh(root: root).first)
        XCTAssertEqual(record.title, "renamed title", "the highest generation is the canonical log")

        // A future generation is still attempted (tolerant read): ids, cwd
        // and titles are structural, so the row keeps working across bumps.
        try writePlainLog(root: root, id: "gen-future", name: "session.v4.jsonl",
                          lines: plainSessionLines(id: "gen-future", title: "v4 title"))
        try writePlainLog(root: root, id: "gen-future", name: "session.v5.jsonl",
                          lines: plainSessionLines(id: "gen-future", title: "v5 title"))
        let future = AgentSessionScanner.collectDsh(root: root).first { $0.conversationId == "gen-future" }
        XCTAssertEqual(future?.title, "v5 title")
    }

    func testDeletePendingDirsAndLockFilesAreIgnored() throws {
        let root = try makeRoot()
        try writePlainLog(root: root, id: "live-1", lines: plainSessionLines(id: "live-1"))
        // DSH renames a session directory to `<id>~deleting-<token>` before
        // removing it; its own listing skips those leftovers.
        try writePlainLog(root: root, id: "gone-1~deleting-abc123", lines: plainSessionLines(id: "gone-1"))
        // session.lock sits beside the log and is not a log.
        let dir = sessionDir(root: root, id: "live-1")
        try Data().write(to: dir.appendingPathComponent("session.lock"))

        let records = AgentSessionScanner.collectDsh(root: root)
        XCTAssertEqual(records.map(\.conversationId), ["live-1"])
    }

    func testNewestSessionsComeFirstAndRespectPerAgentCap() throws {
        let root = try makeRoot()
        let base = Date(timeIntervalSince1970: 1_798_000_000)
        for index in 0..<3 {
            try writePlainLog(
                root: root, id: "order-\(index)",
                lines: plainSessionLines(id: "order-\(index)"),
                mtime: base.addingTimeInterval(TimeInterval(index))
            )
        }
        let records = AgentSessionScanner.collectDsh(root: root)
        XCTAssertEqual(records.map(\.conversationId), ["order-2", "order-1", "order-0"])
    }

    // MARK: - Scanner roster integration

    func testScannerRosterIncludesDshAndFindsRecordByConversationId() throws {
        XCTAssertTrue(AgentSessionScanner.supportedAgentIds.contains(AgentTemplate.dshTuiHistoryID))
        let root = try makeRoot()
        try writePlainLog(root: root, id: "find-me", lines: plainSessionLines(id: "find-me", title: "find me"))

        let scanned = AgentSessionScanner.scan(roots: [AgentTemplate.dshTuiHistoryID: root])
        XCTAssertEqual(scanned.map(\.conversationId), ["find-me"])
        XCTAssertEqual(scanned.first?.agentId, AgentTemplate.dshTuiHistoryID)

        let found = AgentSessionScanner.findRecord(
            agentId: AgentTemplate.dshTuiHistoryID, conversationId: "find-me", root: root
        )
        XCTAssertEqual(found?.title, "find me")
        XCTAssertNil(
            AgentSessionScanner.findRecord(agentId: AgentTemplate.dshTuiHistoryID, conversationId: "absent", root: root)
        )
    }

    func testDefaultRootFollowsDshEnvironmentOverrides() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        XCTAssertEqual(
            AgentSessionScanner.defaultDshSessionsRoot(environment: [:], home: home).path,
            "/Users/example/.dsh/sessions"
        )
        XCTAssertEqual(
            AgentSessionScanner.defaultDshSessionsRoot(
                environment: ["DSH_HOME": "/opt/dsh"], home: home
            ).path,
            "/opt/dsh/sessions"
        )
        XCTAssertEqual(
            AgentSessionScanner.defaultDshSessionsRoot(
                environment: ["DSH_HOME": "/opt/dsh", "DSH_TUI_SESSION_ROOT": "~/alt-sessions"], home: home
            ).path,
            "/Users/example/alt-sessions",
            "DSH_TUI_SESSION_ROOT is dsh-tui's own override and outranks DSH_HOME"
        )
    }
}

// MARK: - History template resolution

final class DshHistoryTemplateTests: XCTestCase {
    func testDshTuiStaysOutOfBuiltinRosterAndResolvesThroughHistory() {
        // DSH TUI is a custom agent: the README table (which pins builtins)
        // must not grow a row for it, while History resolves its roster id.
        XCTAssertNil(AgentTemplate.builtin(id: AgentTemplate.dshTuiHistoryID))
        XCTAssertFalse(AgentTemplate.builtin.contains { $0.id == AgentTemplate.dshTuiHistoryID })
    }

    func testFallbackTemplateLaunchesDshAndResumesByExactId() {
        let template = AgentTemplate.dshTuiFallback
        XCTAssertTrue(template.launchesDshTui)
        XCTAssertTrue(template.supportsResume)
        XCTAssertEqual(template.effectiveResumeStrategy, .arguments(["--resume"]))
        XCTAssertEqual(
            template.makeSessionConfig(resumeId: "11111111-2222-3333-4444-555555555555")
                .environment["YGBX_CLI_AGENT"],
            "dsh-tui --resume 11111111-2222-3333-4444-555555555555"
        )
        XCTAssertEqual(
            template.makeSessionConfig().environment["YGBX_CLI_AGENT"],
            "dsh-tui --continue"
        )
    }

    func testHistoryTemplatePrefersTheUsersOwnDshCustomAgent() {
        let customDsh = CustomAgentData(id: "my-dsh", title: "My DSH", command: "dsh-tui --continue --model x")
        let customOther = CustomAgentData(id: "custom-claude", command: "claude", baseAgentId: "claude-code")
        let resolved = AgentTemplate.dshHistoryTemplate(customAgents: [customOther, customDsh])
        XCTAssertEqual(resolved.id, "my-dsh")
        XCTAssertEqual(resolved.title, "My DSH")
        XCTAssertTrue(resolved.launchesDshTui)

        XCTAssertEqual(
            AgentTemplate.dshHistoryTemplate(customAgents: [customOther]).id,
            AgentTemplate.dshTuiHistoryID,
            "no DSH custom agent configured: fall back to the shipped dsh-tui template"
        )
        XCTAssertEqual(AgentTemplate.dshHistoryTemplate(customAgents: []).id, AgentTemplate.dshTuiHistoryID)
    }

    @MainActor
    func testHistoryTemplateResolvesBuiltinsAndRejectsUnknown() {
        XCTAssertEqual(AgentTemplate.historyTemplate(for: AgentTemplate.claudeCodeID)?.id, AgentTemplate.claudeCodeID)
        XCTAssertEqual(AgentTemplate.historyTemplate(for: "no-such-agent"), nil)
        let dsh = AgentTemplate.historyTemplate(for: AgentTemplate.dshTuiHistoryID)
        XCTAssertNotNil(dsh)
        XCTAssertTrue(dsh?.launchesDshTui == true)
    }

    @MainActor
    func testResumeRefusalAcceptsDshRosterId() {
        XCTAssertNil(
            WorkspaceStore.resumeRefusal(
                agentId: AgentTemplate.dshTuiHistoryID,
                conversationId: "11111111-2222-3333-4444-555555555555",
                options: { _ in nil }
            )
        )
        XCTAssertEqual(
            WorkspaceStore.resumeRefusal(
                agentId: "no-such-agent", conversationId: "x", options: { _ in nil }
            ),
            .agentCannotResume
        )
    }

    func testOccupiedRefusalMessageNamesTheOwnerPid() {
        let message = WorkspaceStore.ResumeRefusal.sessionOccupied(pid: 4242)
            .message(agentId: AgentTemplate.dshTuiHistoryID, conversationId: "conv-1")
        XCTAssertTrue(message.contains("conv-1"))
        XCTAssertTrue(message.contains("4242"))
        XCTAssertTrue(message.contains("dsh-tui"))
    }
}

// MARK: - History resume into a DSH tab

@MainActor
final class DshHistoryResumeTests: XCTestCase {
    private let cwd = URL(fileURLWithPath: "/tmp/ygbx-dsh-history/project")
    private var directory: URL!
    private var ledger: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        ledger = directory.appendingPathComponent("session-mounts.json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        ledger = nil
    }

    private func makeStore() -> WorkspaceStore {
        WorkspaceStore(
            persistence: InMemoryPersistence(),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true },
            dshMountLedger: ledger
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

    private func launchLine(_ session: Session) -> String? {
        (session.engine as? TestEngine)?.startedConfigs.last?.environment["YGBX_CLI_AGENT"]
    }

    private func record(conversationId: String, cwd: URL? = nil) -> AgentSessionRecord {
        AgentSessionRecord(
            agentId: AgentTemplate.dshTuiHistoryID,
            conversationId: conversationId,
            title: "a DSH conversation",
            cwd: cwd ?? self.cwd,
            lastActivity: Date()
        )
    }

    func testResumeDshHistoryRecordLaunchesExactResumeCommand() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: cwd)
        let conversationId = "11111111-2222-3333-4444-555555555555"

        let session = try store.resumeAgentSession(record(conversationId: conversationId)).get()

        XCTAssertTrue(session.agent.launchesDshTui)
        XCTAssertEqual(session.conversationId, conversationId)
        XCTAssertEqual(session.resumedConversationId, conversationId)
        XCTAssertEqual(session.currentDirectory.standardizedFileURL, cwd.standardizedFileURL)
        let line = try XCTUnwrap(launchLine(session))
        XCTAssertTrue(line.contains("--resume \(conversationId)"), "unexpected launch line: \(line)")
        XCTAssertFalse(line.contains("--continue"), "the template's --continue must be stripped: \(line)")
        XCTAssertEqual(store.active?.activeSession?.id, session.id, "resumed tab becomes active")
        XCTAssertTrue(ws.root.allPanes.flatMap(\.tabs).contains { $0.id == session.id })
    }

    func testResumeDshHistoryRecordRefusesWhenSessionIsMountedElsewhere() throws {
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: cwd)
        let conversationId = "22222222-2222-3333-4444-555555555555"
        // A live process (our own pid stands in for another terminal) mounts
        // the session in dsh-tui's cross-process ledger.
        try writeLedger(owners: [(pid: Int(getpid()), sessions: [conversationId])])
        let tabsBefore = ws.root.allPanes.flatMap(\.tabs).count

        let outcome = store.resumeAgentSession(record(conversationId: conversationId))

        guard case .failure(let refusal) = outcome else {
            return XCTFail("expected an occupancy refusal, got \(outcome)")
        }
        XCTAssertEqual(refusal, .sessionOccupied(pid: getpid()))
        XCTAssertEqual(
            ws.root.allPanes.flatMap(\.tabs).count, tabsBefore,
            "a refused resume must not spawn a fresh DSH session instead"
        )
        XCTAssertTrue(
            ws.root.allPanes.flatMap(\.tabs).allSatisfy { $0.agent.launchesDshTui == false },
            "no DSH tab may be created for a session another terminal owns"
        )
    }

    func testResumeDshHistoryRevealsOpenDshTabAcrossCustomAgentId() throws {
        // A DSH tab runs the user's custom template (id "my-dsh"), while the
        // History record carries the roster id "dsh-tui": the already-open
        // tab must still be revealed rather than refused as "mounted by pid".
        let store = makeStore()
        let ws = store.addWorkspace(workingDirectory: cwd)
        let customDsh = AgentTemplate.fromCustom(
            CustomAgentData(id: "my-dsh", title: "My DSH", command: "dsh-tui --continue")
        )
        let conversationId = "33333333-2222-3333-4444-555555555555"
        let existing = store.addTab(in: ws, template: customDsh, initialCwd: cwd, conversationId: conversationId)
        let tabsBefore = ws.root.allPanes.flatMap(\.tabs).count
        let startsBefore = (existing.engine as? TestEngine)?.startedConfigs.count
        try writeLedger(owners: [(pid: Int(getpid()), sessions: [conversationId])])

        let returned = try store.resumeAgentSession(record(conversationId: conversationId)).get()

        XCTAssertEqual(returned.id, existing.id, "must reveal the open DSH tab, not spawn or refuse")
        XCTAssertEqual(ws.root.allPanes.flatMap(\.tabs).count, tabsBefore)
        XCTAssertEqual((existing.engine as? TestEngine)?.startedConfigs.count, startsBefore)
        XCTAssertEqual(store.active?.activeSession?.id, existing.id)
    }
}
