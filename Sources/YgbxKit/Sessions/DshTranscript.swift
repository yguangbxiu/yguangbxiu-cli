import Foundation

// MARK: - Transcript model

/// One DSH conversation read from its append-only event log for the in-app
/// read-only transcript sheet.
///
/// The projection follows the official `dsh-session` contract for a
/// human-facing transcript: it walks the raw **append-origin** events (never
/// `session.surface`, where compaction replacements shadow history):
///   * human `user/message` events (`source.kind == "user"`), with injected
///     context events (`agent-instructions`, `runtime-context`, `time-context`,
///     `skill-catalog`, …) left out — they are harness plumbing, not dialogue;
///   * `assistant/message` events: visible text, reasoning, and tool calls;
///   * `tool/result` events matched to their call by `toolCallId` (an
///     unmatched result stays visible as its own entry).
///
/// Nothing here writes to the store: this is a read-only view of one log.
struct DshTranscript: Equatable, Sendable {
    struct ToolResult: Equatable, Sendable {
        /// Display-capped result text (`characterCount` holds the full length).
        let text: String
        let isError: Bool
        let imageCount: Int
        /// Length of the full result text before the display cap.
        let characterCount: Int

        var isTruncated: Bool { text.count < characterCount }
    }

    struct ToolCall: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        /// One-line hint (description / command / path …) shown collapsed.
        let summary: String
        /// Pretty-printed arguments, capped for display.
        let arguments: String
        let argumentCharacterCount: Int
        var result: ToolResult?

        var areArgumentsTruncated: Bool { arguments.count < argumentCharacterCount }
    }

    struct Entry: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case user(text: String, imageCount: Int)
            case assistant(text: String, reasoning: String, toolCalls: [ToolCall], interrupted: Bool)
            /// A `tool/result` whose call was never recorded (or fell outside
            /// the decoded prefix) — still shown, collapsed, as its own entry.
            case toolResult(ToolResult)
        }
        /// Event `seq` (stable, unique within the log).
        let id: Int
        let time: Date?
        let kind: Kind
    }

    let title: String
    let cwd: String
    let entries: [Entry]
    /// True when the log hit `DshSessionStore.decompressedByteLimit` mid-read.
    let truncated: Bool

    /// Count of dialogue turns shown: user prompts + assistant replies.
    var messageCount: Int {
        entries.reduce(0) { count, entry in
            switch entry.kind {
            case .user, .assistant: return count + 1
            case .toolResult: return count
            }
        }
    }
}

// MARK: - Formatting helpers

/// Pure text shaping shared by the transcript parser and its tests.
enum DshTranscriptFormatting {
    /// Longest summary hint kept for a collapsed tool-call row.
    static let toolCallSummaryLimit = 96

    /// DSH's system prompt asks the model to open every reply with a status
    /// line (`⏵ …`). `dsh-tui` keeps such a line out of the transcript body
    /// when a real answer follows, and keeps it when it is the whole reply —
    /// mirrored here so the sheet reads like the TUI.
    static func strippingStatusLine(_ text: String) -> String {
        let leading = text.drop(while: { $0.isNewline })
        guard let newline = leading.firstIndex(where: { $0.isNewline }) else { return text }
        let firstLine = leading[..<newline]
        guard firstLine.hasPrefix("⏵") else { return text }
        let rest = leading[newline...].drop(while: { $0.isNewline })
        return rest.isEmpty ? text : String(rest)
    }

    /// Arguments shown in the expanded tool call: pretty-printed JSON when the
    /// string is a JSON container, the raw text otherwise — capped for display.
    static func displayArguments(_ raw: String) -> (text: String, characterCount: Int) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", 0) }
        let total = trimmed.count
        let capped = String(trimmed.prefix(DshTranscriptParser.toolArgumentsCharacterLimit))
        guard capped.count == total,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data)
        else { return (capped, total) }
        guard object is [String: Any] || object is [Any] else { return (capped, total) }
        guard let pretty = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), let text = String(data: pretty, encoding: .utf8) else {
            return (capped, total)
        }
        return (text, total)
    }

    /// Collapsed-row hint for a tool call: the arguments' own description /
    /// command / path when present, else the flattened arguments text.
    static func toolCallSummary(name: String, arguments: String) -> String {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        var hint: String?
        if let data = trimmed.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for key in ["description", "command", "file_path", "path", "pattern", "query", "url", "name", "prompt"] {
                if let value = object[key] as? String {
                    let flattened = singleLine(value).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !flattened.isEmpty {
                        hint = flattened
                        break
                    }
                }
            }
        }
        let base = hint ?? singleLine(trimmed)
        guard !base.isEmpty else { return "" }
        return String(base.prefix(toolCallSummaryLimit))
    }

    /// Text + image count from a DSH message `content` payload (block array or
    /// bare string). Shared by human prompts and tool results.
    static func contentText(_ content: Any?) -> (text: String, imageCount: Int) {
        if let string = content as? String {
            return (string.trimmingCharacters(in: .whitespacesAndNewlines), 0)
        }
        guard let blocks = content as? [[String: Any]] else { return ("", 0) }
        var parts: [String] = []
        var images = 0
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                if let raw = block["text"] as? String {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { parts.append(trimmed) }
                }
            case "image":
                images += 1
            default:
                break
            }
        }
        return (parts.joined(separator: "\n\n"), images)
    }
}

// MARK: - Parser

/// Walks one DSH session log's JSONL lines and projects them into a
/// `DshTranscript`. Tolerant like the session-list reader: malformed lines,
/// unknown events and unknown content blocks are skipped, never fatal.
struct DshTranscriptParser {
    /// Display caps — one pathological `apply_patch` or `bash` output must not
    /// be able to freeze a SwiftUI `Text`. Full lengths are kept on the model
    /// so the UI can say what was cut.
    static let toolResultCharacterLimit = 30_000
    static let toolArgumentsCharacterLimit = 20_000
    static let reasoningCharacterLimit = 80_000
    static let assistantTextCharacterLimit = 200_000

    private static let relevantMarkers = [
        "user/message", "user\\/message",
        "assistant/message", "assistant\\/message",
        "tool/result", "tool\\/result",
        "session/title", "session\\/title",
    ].map { Data($0.utf8) }

    private var started = false
    private var cwd: String?
    private var lastTitle: String?
    private var entries: [DshTranscript.Entry] = []
    private var lastSeq = -1
    /// callId → (entry index, call index inside that assistant entry).
    private var callLocations: [String: (entry: Int, call: Int)] = [:]

    mutating func consume(_ line: Data) {
        guard !line.isEmpty else { return }
        if !started {
            started = true
            if let object = AgentSessionScanner.jsonObject(line),
               object["type"] as? String == "session" {
                let raw = (object["cwd"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                cwd = (raw?.isEmpty ?? true) ? nil : raw
                lastSeq = 0
                return
            }
        }
        guard Self.contains(line, any: Self.relevantMarkers),
              let object = AgentSessionScanner.jsonObject(line),
              let type = object["type"] as? String
        else { return }
        let seq = (object["seq"] as? Int) ?? (lastSeq + 1)
        switch type {
        case "user/message":
            consumeUserMessage(object, seq: seq)
        case "assistant/message":
            consumeAssistantMessage(object, seq: seq)
        case "tool/result":
            consumeToolResult(object, seq: seq)
        case "session/title":
            if let data = object["data"] as? [String: Any],
               let title = data["title"] as? String {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lastTitle = trimmed }
            }
        default:
            break
        }
        if seq > lastSeq { lastSeq = seq }
    }

    /// Final value once every line has been consumed. `fallbackTitle` /
    /// `fallbackCwd` come from the History record so the sheet has a heading
    /// even when the log itself carries no title or cwd.
    func finish(fallbackTitle: String, fallbackCwd: String, truncated: Bool) -> DshTranscript {
        let title = lastTitle.map(AgentSessionScanner.cleanedTitle) ?? fallbackTitle
        let resolvedCwd = cwd ?? fallbackCwd
        return DshTranscript(title: title, cwd: resolvedCwd, entries: entries, truncated: truncated)
    }

    private static func contains(_ line: Data, any markers: [Data]) -> Bool {
        markers.contains { line.range(of: $0) != nil }
    }

    private static func time(_ raw: Any?) -> Date? {
        guard let milliseconds = (raw as? NSNumber)?.doubleValue else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    private mutating func consumeUserMessage(_ object: [String: Any], seq: Int) {
        guard let data = object["data"] as? [String: Any],
              let source = data["source"] as? [String: Any],
              source["kind"] as? String == "user"
        else { return }
        // Surface replacements (compaction checkpoints) are not dialogue the
        // user typed; the human prompt itself is an append-origin event.
        if let surfaceOp = object["surfaceOp"] as? [String: Any],
           surfaceOp["op"] as? String == "replace" {
            return
        }
        let (text, images) = DshTranscriptFormatting.contentText(data["content"])
        guard !text.isEmpty || images > 0 else { return }
        entries.append(.init(
            id: seq,
            time: Self.time(object["time"]),
            kind: .user(text: String(text.prefix(Self.assistantTextCharacterLimit)), imageCount: images)
        ))
    }

    private mutating func consumeAssistantMessage(_ object: [String: Any], seq: Int) {
        guard let data = object["data"] as? [String: Any],
              let message = data["message"] as? [String: Any],
              let blocks = message["content"] as? [[String: Any]]
        else { return }
        var textParts: [String] = []
        var reasoningParts: [String] = []
        var calls: [DshTranscript.ToolCall] = []
        // Call ids that name a real event id (not a synthetic stand-in), so
        // only those can be matched by a later `tool/result`.
        var callIDsWithRealID: [Int] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                guard let raw = block["text"] as? String else { continue }
                let shaped = DshTranscriptFormatting.strippingStatusLine(raw)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !shaped.isEmpty { textParts.append(shaped) }
            case "reasoning":
                guard let raw = block["text"] as? String else { continue }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { reasoningParts.append(trimmed) }
            case "tool-call":
                let name = (block["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "tool"
                let arguments = (block["arguments"] as? String) ?? ""
                let rawID = (block["id"] as? String) ?? ""
                let callID: String
                if rawID.isEmpty {
                    callID = "call-\(seq)-\(calls.count)"
                } else {
                    callID = rawID
                    callIDsWithRealID.append(calls.count)
                }
                let shown = DshTranscriptFormatting.displayArguments(arguments)
                calls.append(.init(
                    id: callID,
                    name: name,
                    summary: DshTranscriptFormatting.toolCallSummary(name: name, arguments: arguments),
                    arguments: shown.text,
                    argumentCharacterCount: shown.characterCount,
                    result: nil
                ))
            default:
                break
            }
        }
        guard !textParts.isEmpty || !reasoningParts.isEmpty || !calls.isEmpty else { return }
        let entryIndex = entries.count
        entries.append(.init(
            id: seq,
            time: Self.time(object["time"]),
            kind: .assistant(
                text: String(textParts.joined(separator: "\n\n").prefix(Self.assistantTextCharacterLimit)),
                reasoning: String(reasoningParts.joined(separator: "\n\n").prefix(Self.reasoningCharacterLimit)),
                toolCalls: calls,
                interrupted: data["interrupted"] as? Bool ?? false
            )
        ))
        for index in callIDsWithRealID {
            callLocations[calls[index].id] = (entryIndex, index)
        }
    }

    private mutating func consumeToolResult(_ object: [String: Any], seq: Int) {
        guard let data = object["data"] as? [String: Any],
              let message = data["message"] as? [String: Any],
              let callID = message["toolCallId"] as? String
        else { return }
        let (contentText, images) = DshTranscriptFormatting.contentText(message["content"])
        var fullText = contentText
        if fullText.isEmpty, let error = data["error"] {
            fullText = Self.describe(error)
        }
        let isError = (message["isError"] as? Bool ?? false) || data["error"] != nil
        let total = fullText.count
        let result = DshTranscript.ToolResult(
            text: String(fullText.prefix(Self.toolResultCharacterLimit)),
            isError: isError,
            imageCount: images,
            characterCount: total
        )
        if let location = callLocations[callID], location.entry < entries.count,
           case .assistant(let text, let reasoning, var calls, let interrupted) = entries[location.entry].kind,
           location.call < calls.count {
            calls[location.call].result = result
            let existing = entries[location.entry]
            entries[location.entry] = .init(
                id: existing.id,
                time: existing.time,
                kind: .assistant(text: text, reasoning: reasoning, toolCalls: calls, interrupted: interrupted)
            )
            return
        }
        entries.append(.init(id: seq, time: Self.time(object["time"]), kind: .toolResult(result)))
    }

    private static func describe(_ error: Any) -> String {
        if let string = error as? String { return string }
        if let data = try? JSONSerialization.data(withJSONObject: error, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(describing: error)
    }
}

// MARK: - Loader

/// Reads one conversation's log into a `DshTranscript` (off-main friendly:
/// plain value in, plain value out; never touches the store).
enum DshTranscriptLoader {
    static func load(record: AgentSessionRecord, root: URL? = nil) -> DshTranscript? {
        let rootURL = root ?? AgentSessionScanner.defaultDshSessionsRoot()
        guard let file = AgentSessionScanner.dshLogFile(root: rootURL, conversationId: record.conversationId) else {
            return nil
        }
        var parser = DshTranscriptParser()
        let outcome = DshLogLineReader.forEachLine(at: file) { parser.consume($0) }
        return parser.finish(
            fallbackTitle: record.title,
            fallbackCwd: record.cwd.path,
            truncated: outcome == .truncated
        )
    }
}
