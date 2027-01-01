import CZstd
import Foundation

// MARK: - DSH session store reader

/// Read-only reader for the official DSH session store
/// (`~/.dsh/sessions/<project>/<session-id>/session.vN.jsonl[.zstd]`).
///
/// DSH — and `dsh-tui`, which is what this app's DSH tabs run in their PTY —
/// persists every conversation through the official JSONL backend
/// (`@deepseek-ai/dsh-session-persistence-jsonl`): an append-only event log
/// written as concatenated Zstandard frames, the first frame holding only the
/// session header. `dsh tui`, `dsh web` and `dsh desktop` all read that one
/// root, so the History pane can list DSH conversations the same way it lists
/// Claude's or Codex's — including ones started outside this app.
///
/// **Read-only by construction.** DSH enforces a single writer per session
/// (`session.lock` + the mount ledger) and validates every event on open;
/// this reader never writes, renames or deletes anything under the root.
///
/// The fields a row needs follow `dsh-tui`'s own session list:
///   * header (`type == "session"`): `id`, `cwd`, `origin`, `parentSession`,
///     `hidden`;
///   * title: the LAST non-empty `session/title` event, falling back to the
///     first human `user/message` (`source.kind == "user"`). A `/rename`
///     appends a fresh `session/title` at the end of the log, so the whole
///     stream is decoded to keep last-wins — a torn final frame (crash)
///     keeps every line decoded before it;
///   * subagent runs (`origin == "subagent"`), hidden sessions and sessions
///     with no human prompt are not conversations the History list shows.
enum DshSessionStore {
    /// Decompressed bytes read per session log before giving up. The largest
    /// log on a busy machine is a few MB compressed; this only guards against
    /// a corrupt header/stream expanding without bound.
    static let decompressedByteLimit = 64 * 1024 * 1024
}

/// Parses one DSH session log's JSONL lines into the fields a History row needs.
/// Pure value type so fixture tests can drive it without files.
struct DshSessionLogParser {
    struct Header: Equatable {
        var id: String
        var cwd: String?
        var origin: String?
        var parentSession: String?
        var hidden: Bool
        var version: Int?
    }

    private(set) var header: Header?
    /// Last non-empty `session/title` — a later `/rename` wins.
    private(set) var lastTitle: String?
    /// First human prompt text, the title fallback.
    private(set) var firstUserText: String?
    /// A `user/message` with `source.kind == "user"` was seen. Injected
    /// context events (`agent-instructions`, `runtime-context`, `time-context`,
    /// `skill-catalog`, …) carry other source kinds and do not count.
    private(set) var hasHumanMessage = false

    /// Byte gates for the JSON parse. Both spellings of the type value are
    /// accepted: DSH's `JSON.stringify` writes `session/title`, while
    /// `JSONSerialization` (test fixtures, re-serialised logs) escapes the
    /// slash as `session\/title` — both are the same JSON string.
    private static let titleMarkers = [
        Data("session/title".utf8), Data("session\\/title".utf8),
    ]
    private static let userMarkers = [
        Data("user/message".utf8), Data("user\\/message".utf8),
    ]

    mutating func consume(_ line: Data) {
        guard !line.isEmpty else { return }
        // Once the header is in, only `session/title` lines (always, for
        // last-wins renames) and lines that could still be the first human
        // prompt need a JSON parse. Big assistant/tool lines are skipped by a
        // byte-marker gate instead of being decoded one by one.
        if header != nil, !shouldInspect(line) { return }
        guard let object = AgentSessionScanner.jsonObject(line),
              let type = object["type"] as? String
        else { return }
        switch type {
        case "session":
            guard header == nil,
                  let id = object["id"] as? String, !id.isEmpty
            else { return }
            let cwd = (object["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            header = Header(
                id: id,
                cwd: cwd,
                origin: object["origin"] as? String,
                parentSession: object["parentSession"] as? String,
                hidden: object["hidden"] as? Bool ?? false,
                version: object["version"] as? Int
            )
        case "session/title":
            guard let data = object["data"] as? [String: Any],
                  let title = data["title"] as? String
            else { return }
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { lastTitle = trimmed }
        case "user/message":
            guard let data = object["data"] as? [String: Any],
                  let source = data["source"] as? [String: Any],
                  source["kind"] as? String == "user"
            else { return }
            hasHumanMessage = true
            if firstUserText == nil {
                firstUserText = Self.firstText(in: data["content"])
            }
        default:
            break
        }
    }

    private func shouldInspect(_ line: Data) -> Bool {
        if Self.contains(line, any: Self.titleMarkers) { return true }
        // Keep looking for a human prompt until one WITH text is found: a
        // first human message carrying only non-text blocks must not hide a
        // later text-bearing one from the title fallback.
        if !hasHumanMessage || firstUserText == nil,
           Self.contains(line, any: Self.userMarkers) { return true }
        return false
    }

    private static func contains(_ line: Data, any markers: [Data]) -> Bool {
        markers.contains { line.range(of: $0) != nil }
    }

    /// First non-empty `text` block (or bare string) of a `user/message`
    /// payload — the same text `dsh-tui` uses for its title fallback.
    static func firstText(in content: Any?) -> String? {
        if let raw = content as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let blocks = content as? [[String: Any]] else { return nil }
        for block in blocks where block["type"] as? String == "text" {
            guard let raw = block["text"] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// The resumable conversation this log describes, or nil for records the
    /// History list must not show (subagent runs, hidden sessions, sessions
    /// with no human prompt, or logs with no usable cwd/id).
    func makeRecord(agentId: String, mtime: Date) -> AgentSessionRecord? {
        guard let header, let cwd = header.cwd else { return nil }
        if header.origin == "subagent" || header.hidden { return nil }
        guard hasHumanMessage else { return nil }
        let title = lastTitle ?? firstUserText ?? ""
        return AgentSessionRecord(
            agentId: agentId,
            conversationId: header.id,
            title: AgentSessionScanner.cleanedTitle(title),
            cwd: URL(fileURLWithPath: cwd),
            lastActivity: mtime
        )
    }
}

// MARK: - Zstandard frame stream (CZstd)

/// Streaming decoder over concatenated Zstandard frames — the physical layout
/// of DSH's session logs (a header frame followed by one frame per append
/// batch). `ZSTD_decompressStream` restarts a frame automatically once the
/// previous one completes, so one context decodes the whole file.
final class DshZstdStream {
    private let context: OpaquePointer
    private var output = [UInt8](repeating: 0, count: 128 * 1024)

    init?() {
        guard let context = ZSTD_createDStream() else { return nil }
        let initialized = ZSTD_initDStream(context)
        guard ZSTD_isError(initialized) == 0 else {
            ZSTD_freeDStream(context)
            return nil
        }
        self.context = context
    }

    deinit {
        ZSTD_freeDStream(context)
    }

    /// Feeds one compressed chunk and hands every decompressed run to `emit`.
    /// Returns false when `emit` asked to stop, or when the stream is corrupt
    /// (e.g. a torn final frame after a crash) — callers keep what was already
    /// emitted, which is exactly the recoverable prefix.
    func decompress(_ chunk: Data, emit: (UnsafeRawBufferPointer) -> Bool) -> Bool {
        chunk.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress, raw.count > 0 else { return true }
            var input = ZSTD_inBuffer(src: base, size: raw.count, pos: 0)
            while input.pos < input.size {
                let previousInputPos = input.pos
                var produced = 0
                var stop = false
                var ok = true
                output.withUnsafeMutableBytes { outRaw in
                    var outputBuffer = ZSTD_outBuffer(
                        dst: outRaw.baseAddress, size: outRaw.count, pos: 0
                    )
                    let result = ZSTD_decompressStream(context, &outputBuffer, &input)
                    if ZSTD_isError(result) != 0 {
                        ok = false
                        stop = true
                        return
                    }
                    produced = outputBuffer.pos
                    if outputBuffer.pos > 0 {
                        let bytes = UnsafeRawBufferPointer(
                            start: outRaw.baseAddress, count: outputBuffer.pos
                        )
                        if !emit(bytes) {
                            // Halt the whole read: the consumer either hit its
                            // byte budget or no longer wants data.
                            ok = false
                            stop = true
                        }
                    }
                }
                if stop { return ok }
                // Defensive: no input consumed and no output produced would
                // spin forever on a stuck frame.
                if input.pos == previousInputPos, produced == 0 { return false }
            }
            return true
        }
    }
}

// MARK: - Line streaming

/// Reassembles complete lines from arbitrary decompressed chunk boundaries.
struct DshLineAccumulator {
    private var pending = Data()

    mutating func append(_ bytes: UnsafeRawBufferPointer, onLine: (Data) -> Void) {
        guard !bytes.isEmpty else { return }
        pending.append(contentsOf: bytes)
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            if newline > start {
                onLine(pending.subdata(in: start..<newline))
            }
            start = newline + 1
        }
        if start > pending.startIndex {
            pending = pending.subdata(in: start..<pending.endIndex)
        }
    }

    /// Flushes a trailing line that had no newline (plain logs written without
    /// one). A torn JSON line simply fails to parse downstream.
    mutating func flush(onLine: (Data) -> Void) {
        guard !pending.isEmpty else { return }
        onLine(pending)
        pending = Data()
    }
}

/// How much of a log the line reader managed to hand out.
enum DshLogReadOutcome: Equatable {
    /// EOF reached (a torn trailing frame may still have cut the tail short).
    case complete
    /// Stopped at `DshSessionStore.decompressedByteLimit`.
    case truncated
    /// The file could not be opened, or a frame failed to decode.
    case corrupt
}

/// Streams the logical lines of one DSH log file — zstd frames or plain JSONL
/// (`compression: 'none'` roots) — without ever loading the whole file.
enum DshLogLineReader {
    static let chunkSize = 128 * 1024

    @discardableResult
    static func forEachLine(at url: URL, onLine: (Data) -> Void) -> DshLogReadOutcome {
        if url.pathExtension.lowercased() == "zstd" {
            return readZstd(at: url, onLine: onLine)
        }
        return readPlain(at: url, onLine: onLine)
    }

    @discardableResult
    static func readZstd(at url: URL, onLine: (Data) -> Void) -> DshLogReadOutcome {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .corrupt }
        defer { try? handle.close() }
        guard let stream = DshZstdStream() else { return .corrupt }
        var accumulator = DshLineAccumulator()
        var produced = 0
        var failed = false
        var hitLimit = false
        while true {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            let ok = stream.decompress(chunk) { bytes in
                guard produced < DshSessionStore.decompressedByteLimit else { return false }
                produced += bytes.count
                accumulator.append(bytes, onLine: onLine)
                return produced < DshSessionStore.decompressedByteLimit
            }
            if !ok {
                failed = true
                hitLimit = produced >= DshSessionStore.decompressedByteLimit
                break
            }
        }
        accumulator.flush(onLine: onLine)
        if hitLimit { return .truncated }
        return failed ? .corrupt : .complete
    }

    @discardableResult
    static func readPlain(at url: URL, onLine: (Data) -> Void) -> DshLogReadOutcome {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .corrupt }
        defer { try? handle.close() }
        var accumulator = DshLineAccumulator()
        var read = 0
        while read < DshSessionStore.decompressedByteLimit {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            read += chunk.count
            chunk.withUnsafeBytes { bytes in
                accumulator.append(bytes, onLine: onLine)
            }
        }
        accumulator.flush(onLine: onLine)
        if read >= DshSessionStore.decompressedByteLimit,
           let more = try? handle.read(upToCount: 1), !more.isEmpty {
            return .truncated
        }
        return .complete
    }
}

// MARK: - AgentSessionScanner integration

extension AgentSessionScanner {
    /// Default DSH session-store root the way DSH resolves it:
    /// `DSH_TUI_SESSION_ROOT` (dsh-tui's own override) >
    /// `$DSH_HOME/sessions` > `~/.dsh/sessions`. A Dock-launched app has no
    /// login-shell environment, so the fallback is the common case; the env
    /// overrides only help when the variables happen to be inherited.
    static func defaultDshSessionsRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = environment["DSH_TUI_SESSION_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: expandHome(override, home: home), isDirectory: true)
        }
        if let dshHome = environment["DSH_HOME"], !dshHome.isEmpty {
            return URL(fileURLWithPath: expandHome(dshHome, home: home), isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
        }
        return home
            .appendingPathComponent(".dsh", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    private static func expandHome(_ path: String, home: URL) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") {
            return home.path + "/" + path.dropFirst(2)
        }
        return path
    }

    /// One session log's file name → (`generation`, `compressed`):
    /// `session.jsonl[.zstd]` is generation 0, `session.vN.jsonl[.zstd]` is N.
    /// Anything else (`session.lock`, temp files) is not a log.
    static func dshLogName(_ name: String) -> (generation: Int, compressed: Bool)? {
        var stem = name
        var compressed = false
        if stem.hasSuffix(".zstd") {
            compressed = true
            stem.removeLast(5)
        }
        guard stem.hasSuffix(".jsonl") else { return nil }
        stem.removeLast(6)
        if stem == "session" { return (0, compressed) }
        let prefix = "session.v"
        guard stem.hasPrefix(prefix) else { return nil }
        let digits = stem.dropFirst(prefix.count)
        guard let generation = Int(digits), generation >= 0, String(generation) == digits else {
            return nil
        }
        return (generation, compressed)
    }

    /// The highest canonical generation in one session directory, preferring
    /// the compressed encoding when both exist for the same generation.
    static func dshLogFile(inSessionDirectory dir: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }
        var best: (url: URL, generation: Int, compressed: Bool)?
        for entry in entries {
            guard let parsed = dshLogName(entry.lastPathComponent) else { continue }
            if let current = best {
                if parsed.generation < current.generation { continue }
                if parsed.generation == current.generation,
                   !(parsed.compressed && !current.compressed) { continue }
            }
            best = (entry, parsed.generation, parsed.compressed)
        }
        return best?.url
    }

    /// `<root>/<project-dir>/<session-dir>/<session log>` for every live
    /// session directory; `~deleting-` leftovers (DSH's delete-pending rename)
    /// are skipped exactly like DSH's own listing does.
    static func dshSessionFiles(under root: URL) -> [(item: URL, mtime: Date)] {
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [(item: URL, mtime: Date)] = []
        for project in projects {
            guard let sessions = try? fm.contentsOfDirectory(
                at: project, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for sessionDir in sessions {
                if sessionDir.lastPathComponent.contains("~deleting-") { continue }
                guard let file = dshLogFile(inSessionDirectory: sessionDir),
                      let mtime = try? file.resourceValues(
                          forKeys: [.contentModificationDateKey]
                      ).contentModificationDate
                else { continue }
                result.append((file, mtime))
            }
        }
        return result
    }

    /// The canonical log of one conversation id by looking for its
    /// `<session-id>` directory under the store's project directories.
    /// Conversation ids surfaced by the scanner are UUIDs or `session-<uuid>`
    /// — path-safe, and DSH writes them as the session directory name
    /// unchanged. Nil when no such directory holds a canonical log.
    static func dshLogFile(root: URL, conversationId: String) -> URL? {
        guard !conversationId.isEmpty,
              !conversationId.contains("/"),
              conversationId != ".", conversationId != ".."
        else { return nil }
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }
        for project in projects {
            let dir = project.appendingPathComponent(conversationId, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            if let file = dshLogFile(inSessionDirectory: dir) { return file }
        }
        return nil
    }

    static func collectDsh(root: URL) -> [AgentSessionRecord] {
        let selected = Array(
            dshSessionFiles(under: root)
                .sorted { $0.mtime != $1.mtime ? $0.mtime > $1.mtime : $0.item.path < $1.item.path }
                .prefix(perAgentCap)
        )
        guard !selected.isEmpty else { return [] }
        // Decompressing the newest 150 logs dominates a scan on a busy machine
        // (hundreds of MB of JSONL), and every file is independent: parse the
        // selection concurrently and restore table order from the slot index so
        // equal-mtime records tie-break deterministically.
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var slots: [Int: AgentSessionRecord] = [:]
            func add(_ index: Int, _ record: AgentSessionRecord) {
                lock.lock()
                slots[index] = record
                lock.unlock()
            }
            var ordered: [AgentSessionRecord] {
                lock.lock()
                defer { lock.unlock() }
                return slots.sorted { $0.key < $1.key }.map(\.value)
            }
        }
        let collector = Collector()
        DispatchQueue.concurrentPerform(iterations: selected.count) { index in
            let entry = selected[index]
            if let record = dshRecord(file: entry.item, mtime: entry.mtime) {
                collector.add(index, record)
            }
        }
        return collector.ordered
    }

    /// Parse one session log into a History record (see `DshSessionLogParser`
    /// for the field rules). Tolerant by contract: an unreadable file, a
    /// corrupt stream or a header-only launch artifact yields nil, never an error.
    static func dshRecord(file: URL, mtime: Date) -> AgentSessionRecord? {
        var parser = DshSessionLogParser()
        DshLogLineReader.forEachLine(at: file) { parser.consume($0) }
        return parser.makeRecord(agentId: AgentTemplate.dshTuiHistoryID, mtime: mtime)
    }
}
