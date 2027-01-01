import XCTest
@testable import YgbxKit

/// DSH transcript projection (phase 2, read-only in-app reading): raw
/// append-origin events → user prompts, assistant text/reasoning/tool calls,
/// matched tool results.
final class DshTranscriptParserTests: XCTestCase {
    // zstd fixture (same frames as DshSessionStoreTests): header, fallback
    // title, user message, assistant text, renamed title.
    private static let zstdTranscriptBase64 =
        "KLUv/QRYXQQA4skfH1ClVgcEQZCUet9qWS3eyKZoWAhFKIzU5ndAY2ad3gOBgK90C13P65sny0NDbtxRold0ZAN8XruGHd4jno5L6JeXGTHf0RePjEhkNHL9OpgjwbK0hDWlDQhN0XdhuR1L5uhLYoyxtNZaSSmlknL9viOmkhtHh8+bk+f1HB99gAMAgVm4RNqWJs3SBwYotS/9BFh1AwBixxgcYGvbVIzdv/7/3+jvG94TLlnQJKPBMaAIwAkuAoD33hWWi9YyOR5hVrnDK3scDR8pVALPjiKUkcy6BJqfTY53+OxEjlIqrERYahkOS+F12T4a4B3lo2vrbQHTLLPy8dp49F0CAF4R7nBQUFUzwa8otS/9BFhdBACCCR4eYEXbBhZW9cpiEy0S4/cfIVwEGRbZq/lzIAkGDusEgXdlaWvp+XbQJC3r+Ph+1PEMtsd3ZanFm7wm6xgfE+/dGLbtWGV3NK9anvgG0Ebke2kvlrzJp07KEUEICBmggwoGdPLKqD6efEP5eFUkZmUEq+ye1xbQbwIFAD6COJ4Y/yE/1ahDKYIZDHf6+Ci1L/0EWJUDAKIHGBpwTdo1kDGJxG4aFCqxQKoq1i9FRdI+V329F4C1FmJZ5WMVA4o+8yH5w/ma1yVhM2NRbo7Jrw2dVTnu5oxHhe2clA4hoVQwJHROJbltcG7k2pwL3E1FcMVvsos+JxO5mwUAqlH8UXwwThGB4OFVzPd6KfMotS/9BFhFAwAyRxcacGl1VJ4V4ceTg6JSEXqd/kUiUzeMF04P/0xGjNHvuji9HEMYpm94S6I2BUJalQ9+UKpvgPWm3J/TMK1WLZtzkHSOhBIiSCj9xtbmSCtXGz+xbAMuYapXp69YrGECAEAgyOGgoGhszYY="

    // MARK: - Fixtures

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-transcript-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private static func jsonLine(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func writePlainLog(root: URL, id: String, lines: [String]) throws -> URL {
        let dir = root.appendingPathComponent("--tmp-proj--", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("session.v4.jsonl")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func writeZstdLog(root: URL, id: String, base64: String) throws -> URL {
        let dir = root.appendingPathComponent("--tmp-proj--", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("session.v4.jsonl.zstd")
        try XCTUnwrap(Data(base64Encoded: base64)).write(to: url)
        return url
    }

    private func record(conversationId: String, title: String = "record title", cwd: String = "/tmp/proj") -> AgentSessionRecord {
        AgentSessionRecord(
            agentId: AgentTemplate.dshTuiHistoryID,
            conversationId: conversationId,
            title: title,
            cwd: URL(fileURLWithPath: cwd),
            lastActivity: Date()
        )
    }

    private static func header(id: String, cwd: String = "/tmp/proj") -> [String: Any] {
        [
            "type": "session", "version": 4, "id": id, "createdAt": 1798717407556,
            "cwd": cwd, "isSeeded": false, "delegationDepth": 0, "agentPreset": "standard",
        ]
    }

    private static func userMessage(seq: Int, text: String, sourceKind: String = "user") -> [String: Any] {
        [
            "type": "user/message",
            "seq": seq,
            "time": 1798717407000 + seq,
            "data": [
                "content": [["type": "text", "text": text]],
                "source": ["kind": sourceKind],
                "role": "user",
                "id": "u-\(seq)",
            ],
            "surfaceOp": "append",
        ]
    }

    private static func assistantMessage(seq: Int, blocks: [[String: Any]], interrupted: Bool? = nil) -> [String: Any] {
        var data: [String: Any] = [
            "turn": 1,
            "step": seq,
            "message": ["role": "assistant", "content": blocks],
        ]
        if let interrupted { data["interrupted"] = interrupted }
        return ["type": "assistant/message", "seq": seq, "time": 1798717407000 + seq, "data": data]
    }

    private static func toolResult(
        seq: Int, callId: String, text: String, isError: Bool = false, includeErrorField: Bool = false
    ) -> [String: Any] {
        var data: [String: Any] = [
            "turn": 1,
            "step": seq,
            "message": [
                "role": "tool",
                "source": ["kind": "tool", "callId": callId],
                "toolCallId": callId,
                "content": [["type": "text", "text": text]],
                "isError": isError,
                "id": "tr-\(seq)",
            ],
        ]
        if includeErrorField { data["error"] = "EACCES" }
        return ["type": "tool/result", "seq": seq, "time": 1798717407000 + seq, "data": data]
    }

    // MARK: - End-to-end projection

    func testTranscriptProjectsUserAssistantReasoningToolsAndResults() throws {
        let root = try makeRoot()
        let id = "11111111-2222-3333-4444-555555555555"
        let lines: [String] = [
            Self.jsonLine(Self.header(id: id)),
            Self.jsonLine(Self.userMessage(seq: 1, text: "<system-reminder>env</system-reminder>", sourceKind: "runtime-context")),
            Self.jsonLine(["type": "session/title", "seq": 2, "time": 1798717407002,
                           "data": ["title": "Early title", "messageSeqs": [3], "source": ["kind": "fallback"]]]),
            Self.jsonLine([
                "type": "user/message", "seq": 3, "time": 1798717407003,
                "data": [
                    "content": [
                        ["type": "text", "text": "First prompt"],
                        ["type": "image", "attachment": ["attachmentId": "sha256:a", "name": "a.png"]],
                        ["type": "image", "attachment": ["attachmentId": "sha256:b", "name": "b.png"]],
                    ],
                    "source": ["kind": "user"], "role": "user", "id": "u-3",
                ],
                "surfaceOp": "append",
            ]),
            Self.jsonLine(Self.assistantMessage(seq: 11, blocks: [
                ["type": "reasoning", "text": "Let me check."],
                ["type": "tool-call", "id": "call_1", "name": "bash",
                 "arguments": #"{"description":"List files","command":"ls -la"}"#],
            ])),
            Self.jsonLine(Self.toolResult(seq: 12, callId: "call_1", text: "a.txt\nb.txt")),
            Self.jsonLine(Self.assistantMessage(seq: 13, blocks: [
                ["type": "text", "text": "⏵ 整理结果\n\nDone: a.txt and b.txt."],
            ])),
            Self.jsonLine(["type": "session/title", "seq": 14, "time": 1798717407014,
                           "data": ["title": "Final title", "messageSeqs": [], "source": ["kind": "user"]]]),
            Self.jsonLine(Self.assistantMessage(seq: 15, blocks: [
                ["type": "text", "text": "⏵ 状态行"],
            ])),
            Self.jsonLine(Self.assistantMessage(seq: 16, blocks: [
                ["type": "tool-call", "id": "call_2", "name": "read",
                 "arguments": #"{"file_path":"/tmp/secret"}"#],
            ])),
            Self.jsonLine(Self.toolResult(seq: 17, callId: "call_2", text: "permission denied", isError: true)),
            Self.jsonLine(Self.toolResult(seq: 18, callId: "call_missing", text: "orphan output")),
        ]
        try writePlainLog(root: root, id: id, lines: lines)

        let transcript = try XCTUnwrap(DshTranscriptLoader.load(record: record(conversationId: id), root: root))
        XCTAssertEqual(transcript.title, "Final title", "last session/title wins")
        XCTAssertEqual(transcript.cwd, "/tmp/proj")
        XCTAssertFalse(transcript.truncated)
        XCTAssertEqual(transcript.entries.count, 6)

        // 0 — human prompt (injected context skipped), with its image count.
        guard case .user(let userText, let imageCount) = transcript.entries[0].kind else {
            return XCTFail("expected a user entry first")
        }
        XCTAssertEqual(userText, "First prompt")
        XCTAssertEqual(imageCount, 2)
        XCTAssertEqual(transcript.entries[0].id, 3)
        XCTAssertEqual(transcript.entries[0].time, Date(timeIntervalSince1970: 1_798_717_407.003))

        // 1 — assistant step with reasoning + tool call, result matched by id.
        guard case .assistant(let text1, let reasoning1, let calls1, let interrupted1) = transcript.entries[1].kind else {
            return XCTFail("expected an assistant entry")
        }
        XCTAssertEqual(text1, "")
        XCTAssertEqual(reasoning1, "Let me check.")
        XCTAssertFalse(interrupted1)
        XCTAssertEqual(calls1.count, 1)
        XCTAssertEqual(calls1[0].id, "call_1")
        XCTAssertEqual(calls1[0].name, "bash")
        XCTAssertEqual(calls1[0].summary, "List files")
        XCTAssertTrue(
            calls1[0].arguments.contains("\n") && calls1[0].arguments.contains("\"command\"")
                && calls1[0].arguments.contains("ls -la"),
            "arguments are pretty-printed: \(calls1[0].arguments)"
        )
        XCTAssertEqual(calls1[0].result?.text, "a.txt\nb.txt")
        XCTAssertEqual(calls1[0].result?.isError, false)

        // 2 — assistant answer: the ⏵ status line is stripped when an answer follows.
        guard case .assistant(let text2, _, let calls2, _) = transcript.entries[2].kind else {
            return XCTFail("expected the answer entry")
        }
        XCTAssertEqual(text2, "Done: a.txt and b.txt.")
        XCTAssertTrue(calls2.isEmpty)

        // 3 — a status-line-only reply stays visible, as in dsh-tui.
        guard case .assistant(let text3, _, _, _) = transcript.entries[3].kind else {
            return XCTFail("expected the status-line-only entry")
        }
        XCTAssertEqual(text3, "⏵ 状态行")

        // 4 — failing tool call: isError surfaced, file_path used as the hint.
        guard case .assistant(_, _, let calls4, _) = transcript.entries[4].kind else {
            return XCTFail("expected the failing tool entry")
        }
        XCTAssertEqual(calls4.count, 1)
        XCTAssertEqual(calls4[0].name, "read")
        XCTAssertEqual(calls4[0].summary, "/tmp/secret")
        XCTAssertEqual(calls4[0].result?.isError, true)
        XCTAssertEqual(calls4[0].result?.text, "permission denied")

        // 5 — unmatched result stays visible as its own entry.
        guard case .toolResult(let orphan) = transcript.entries[5].kind else {
            return XCTFail("expected an orphan tool result entry")
        }
        XCTAssertEqual(orphan.text, "orphan output")
        XCTAssertEqual(orphan.isError, false)

        // messageCount counts dialogue entries (user + assistant), not orphan results.
        XCTAssertEqual(transcript.messageCount, 5)
    }

    func testInjectedContextAndCompactionCheckpointsAreNotDialogue() throws {
        let root = try makeRoot()
        let id = "22222222-2222-3333-4444-555555555555"
        var checkpoint = Self.userMessage(seq: 5, text: "This is an automatically generated checkpoint")
        checkpoint["surfaceOp"] = ["op": "replace", "startSeq": 1, "endSeq": 4]
        var checkpointData = checkpoint["data"] as! [String: Any]
        checkpointData["source"] = ["kind": "compact-checkpoint"]
        checkpoint["data"] = checkpointData
        // A synthetic user message recorded with a replace surfaceOp is not
        // dialogue even if it claims source.kind == "user".
        var syntheticUser = Self.userMessage(seq: 6, text: "synthetic replacement")
        syntheticUser["surfaceOp"] = ["op": "replace", "startSeq": 1, "endSeq": 5]

        let lines: [String] = [
            Self.jsonLine(Self.header(id: id)),
            Self.jsonLine(Self.userMessage(seq: 1, text: "agent rules", sourceKind: "agent-instructions")),
            Self.jsonLine(Self.userMessage(seq: 2, text: "skill catalog", sourceKind: "skill-catalog")),
            Self.jsonLine(Self.userMessage(seq: 3, text: "time context", sourceKind: "time-context")),
            Self.jsonLine(Self.userMessage(seq: 4, text: "a real prompt")),
            Self.jsonLine(checkpoint),
            Self.jsonLine(syntheticUser),
        ]
        try writePlainLog(root: root, id: id, lines: lines)

        let transcript = try XCTUnwrap(DshTranscriptLoader.load(record: record(conversationId: id), root: root))
        XCTAssertEqual(transcript.entries.count, 1)
        guard case .user(let text, _) = transcript.entries[0].kind else {
            return XCTFail("expected only the real prompt")
        }
        XCTAssertEqual(text, "a real prompt")
    }

    func testInterruptedAssistantMessageIsFlagged() throws {
        let root = try makeRoot()
        let id = "33333333-2222-3333-4444-555555555555"
        try writePlainLog(root: root, id: id, lines: [
            Self.jsonLine(Self.header(id: id)),
            Self.jsonLine(Self.userMessage(seq: 1, text: "go")),
            Self.jsonLine(Self.assistantMessage(seq: 2, blocks: [
                ["type": "reasoning", "text": "partial thought"],
            ], interrupted: true)),
        ])
        let transcript = try XCTUnwrap(DshTranscriptLoader.load(record: record(conversationId: id), root: root))
        guard case .assistant(_, let reasoning, _, let interrupted) = transcript.entries[1].kind else {
            return XCTFail("expected an assistant entry")
        }
        XCTAssertEqual(reasoning, "partial thought")
        XCTAssertTrue(interrupted)
    }

    func testLongToolResultIsCappedAndReportsFullLength() throws {
        let root = try makeRoot()
        let id = "44444444-2222-3333-4444-555555555555"
        let longOutput = String(repeating: "x", count: DshTranscriptParser.toolResultCharacterLimit + 50)
        try writePlainLog(root: root, id: id, lines: [
            Self.jsonLine(Self.header(id: id)),
            Self.jsonLine(Self.userMessage(seq: 1, text: "run it")),
            Self.jsonLine(Self.assistantMessage(seq: 2, blocks: [
                ["type": "tool-call", "id": "call_long", "name": "bash", "arguments": #"{"command":"yes"}"#],
            ])),
            Self.jsonLine(Self.toolResult(seq: 3, callId: "call_long", text: longOutput)),
        ])
        let transcript = try XCTUnwrap(DshTranscriptLoader.load(record: record(conversationId: id), root: root))
        guard case .assistant(_, _, let calls, _) = transcript.entries[1].kind,
              let result = calls[0].result else {
            return XCTFail("expected a matched tool result")
        }
        XCTAssertEqual(result.text.count, DshTranscriptParser.toolResultCharacterLimit)
        XCTAssertEqual(result.characterCount, longOutput.count)
        XCTAssertTrue(result.isTruncated)
    }

    // MARK: - Zstd + loader

    func testLoaderReadsZstdTranscript() throws {
        let root = try makeRoot()
        let id = "11111111-2222-3333-4444-555555555555"
        try writeZstdLog(root: root, id: id, base64: Self.zstdTranscriptBase64)

        let transcript = try XCTUnwrap(DshTranscriptLoader.load(record: record(conversationId: id), root: root))
        XCTAssertEqual(transcript.title, "renamed title")
        XCTAssertEqual(transcript.cwd, "/tmp/proj")
        XCTAssertEqual(transcript.entries.count, 2)
        guard case .user(let prompt, _) = transcript.entries[0].kind,
              case .assistant(let answer, _, _, _) = transcript.entries[1].kind else {
            return XCTFail("unexpected entry kinds")
        }
        XCTAssertEqual(prompt, "first user prompt")
        XCTAssertEqual(answer, "an answer")
    }

    func testLoaderFallsBackToRecordTitleWhenLogHasNone() throws {
        let root = try makeRoot()
        let id = "55555555-2222-3333-4444-555555555555"
        try writePlainLog(root: root, id: id, lines: [
            Self.jsonLine(Self.header(id: id)),
            Self.jsonLine(Self.userMessage(seq: 1, text: "hello")),
        ])
        let transcript = try XCTUnwrap(DshTranscriptLoader.load(
            record: record(conversationId: id, title: "record title"), root: root
        ))
        XCTAssertEqual(transcript.title, "record title")
    }

    func testLoaderReturnsNilWhenLogIsMissing() throws {
        let root = try makeRoot()
        XCTAssertNil(DshTranscriptLoader.load(record: record(conversationId: "does-not-exist"), root: root))
    }

    func testLogFileLookupFindsConversationInAnyProjectDirectory() throws {
        let root = try makeRoot()
        // Project directories carry encoded cwd names; the lookup must not
        // depend on knowing that encoding — the session directory names the id.
        let project = root.appendingPathComponent("--some-other-encoded-project--", isDirectory: true)
        let dir = project.appendingPathComponent("conv-lookup", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("session.v4.jsonl")
        try Self.jsonLine(Self.header(id: "conv-lookup")).write(to: log, atomically: true, encoding: .utf8)

        XCTAssertEqual(
            AgentSessionScanner.dshLogFile(root: root, conversationId: "conv-lookup")?
                .resolvingSymlinksInPath().path,
            log.resolvingSymlinksInPath().path
        )
        XCTAssertNil(AgentSessionScanner.dshLogFile(root: root, conversationId: "missing"))
        XCTAssertNil(AgentSessionScanner.dshLogFile(root: root, conversationId: "../escape"))
        XCTAssertNil(AgentSessionScanner.dshLogFile(root: root, conversationId: ""))
    }
}

// MARK: - Formatting helpers

final class DshTranscriptFormattingTests: XCTestCase {
    func testStrippingStatusLine() {
        XCTAssertEqual(
            DshTranscriptFormatting.strippingStatusLine("⏵ 查看目录\n\n结果如下"),
            "结果如下"
        )
        XCTAssertEqual(
            DshTranscriptFormatting.strippingStatusLine("\n\n⏵ 只看状态\n正文"),
            "正文"
        )
        XCTAssertEqual(
            DshTranscriptFormatting.strippingStatusLine("⏵ 只有状态行"),
            "⏵ 只有状态行",
            "a status-line-only reply stays visible"
        )
        XCTAssertEqual(
            DshTranscriptFormatting.strippingStatusLine("普通回复\n第二行"),
            "普通回复\n第二行"
        )
    }

    func testToolCallSummaryPrefersStructuredHints() {
        XCTAssertEqual(
            DshTranscriptFormatting.toolCallSummary(
                name: "bash", arguments: #"{"command":"ls -la","description":"List files"}"#
            ),
            "List files"
        )
        XCTAssertEqual(
            DshTranscriptFormatting.toolCallSummary(name: "bash", arguments: #"{"command":"git status"}"#),
            "git status"
        )
        XCTAssertEqual(
            DshTranscriptFormatting.toolCallSummary(name: "read", arguments: #"{"file_path":"/tmp/a b.txt"}"#),
            "/tmp/a b.txt"
        )
        XCTAssertEqual(
            DshTranscriptFormatting.toolCallSummary(name: "grep", arguments: #"{"pattern":"TODO"}"#),
            "TODO"
        )
        let long = String(repeating: "y", count: DshTranscriptFormatting.toolCallSummaryLimit + 20)
        XCTAssertEqual(
            DshTranscriptFormatting.toolCallSummary(name: "tool", arguments: long).count,
            DshTranscriptFormatting.toolCallSummaryLimit
        )
        XCTAssertEqual(DshTranscriptFormatting.toolCallSummary(name: "tool", arguments: "   "), "")
    }

    func testDisplayArgumentsPrettyPrintsJSONAndCapsLongInput() throws {
        let pretty = DshTranscriptFormatting.displayArguments(#"{"b":2,"a":{"c":1}}"#)
        XCTAssertTrue(pretty.text.contains("\n"), "JSON containers are pretty-printed")
        let aIndex = try XCTUnwrap(pretty.text.range(of: "\"a\""))
        let bIndex = try XCTUnwrap(pretty.text.range(of: "\"b\""))
        XCTAssertLessThan(aIndex.lowerBound, bIndex.lowerBound, "keys are sorted")
        XCTAssertEqual(pretty.characterCount, #"{"b":2,"a":{"c":1}}"#.count)

        let raw = DshTranscriptFormatting.displayArguments("not json at all")
        XCTAssertEqual(raw.text, "not json at all")

        let longRaw = String(repeating: "z", count: DshTranscriptParser.toolArgumentsCharacterLimit + 10)
        let capped = DshTranscriptFormatting.displayArguments(longRaw)
        XCTAssertEqual(capped.text.count, DshTranscriptParser.toolArgumentsCharacterLimit)
        XCTAssertEqual(capped.characterCount, longRaw.count)
    }

    func testContentTextJoinsTextBlocksAndCountsImages() {
        let content: [[String: Any]] = [
            ["type": "text", "text": "  hello  "],
            ["type": "image"],
            ["type": "text", "text": "world"],
            ["type": "image"],
        ]
        let result = DshTranscriptFormatting.contentText(content)
        XCTAssertEqual(result.text, "hello\n\nworld")
        XCTAssertEqual(result.imageCount, 2)
        XCTAssertEqual(DshTranscriptFormatting.contentText("  bare  ").text, "bare")
        XCTAssertEqual(DshTranscriptFormatting.contentText(nil).text, "")
    }
}
