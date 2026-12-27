import Foundation

/// Parses `git show` patches into per-file summaries and reads whole-file
/// content for the diff card's full-file mode. Pure string/data parsing
/// plus the few git/disk reads it owns; split out of `GitWorkspaceModel` so
/// patch-format edge cases stay isolated from git orchestration.
enum GitPatchParser {
    /// One file touched by a commit: status bucket, path (new name for
    /// renames), +/- totals and the parsed diff lines shown when the file is
    /// selected in the commit detail card.
    struct CommitFile: Equatable, Sendable, Identifiable {
        var code: Character
        var path: String
        var oldPath: String?
        var insertions: Int
        var deletions: Int
        var isBinary: Bool = false
        var lines: [GitDiffParser.Line]
        var id: String { path }
        var totals: GitChangeTree.Totals {
            GitChangeTree.Totals(insertions: insertions, deletions: deletions)
        }
    }

    /// Whole-file text read for the "full file" display mode.
    enum FileContent: Equatable, Sendable {
        case missing
        case binary
        case text([String])
    }

    /// Patch text for one commit — `--format=` suppresses the commit header
    /// because the detail card renders sha / subject / author itself.
    /// `--first-parent` makes merge commits diff against their first parent
    /// (a plain `git show` prints nothing for a clean merge).
    nonisolated static func commitPatch(repo: String, sha: String) -> String {
        git([
            "-c", "core.quotePath=false",
            "-C", repo, "--no-optional-locks",
            "show", "--first-parent", "--no-color", "--unified=3", "--format=", sha,
        ], timeout: 10) ?? ""
    }

    /// Splits a full `git show --format=` patch into per-file entries. The
    /// status comes from `new file mode` / `deleted file mode` / `rename from`,
    /// the path from `rename to` / `+++` / `---` (binary and mode-only chunks
    /// fall back to `Binary files …` / `diff --git`), and the +/- counts are
    /// counted from the parsed hunk lines so the file list totals always match
    /// the diff body.
    nonisolated static func parseCommitFiles(_ patch: String) -> [CommitFile] {
        var files: [CommitFile] = []
        var chunk: [String] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            if let file = parseCommitFileChunk(chunk) { files.append(file) }
            chunk = []
        }
        for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).hasSuffix("\r") ? String(String(raw).dropLast()) : String(raw)
            if line.hasPrefix("diff --git ") { flush() }
            if !chunk.isEmpty || line.hasPrefix("diff --git ") {
                chunk.append(line)
            }
        }
        flush()
        return files
    }

    private nonisolated static func parseCommitFileChunk(_ lines: [String]) -> CommitFile? {
        guard let first = lines.first, first.hasPrefix("diff --git ") else { return nil }
        var code: Character = "M"
        var minusPath: String?
        var plusPath: String?
        var renameFrom: String?
        var renameTo: String?
        var copyFrom: String?
        var copyTo: String?
        var binaryOld: String?
        var binaryNew: String?
        var isBinary = false
        for line in lines {
            if line.hasPrefix("@@") { break }
            if line.hasPrefix("new file mode ") {
                code = "A"
            } else if line.hasPrefix("deleted file mode ") {
                code = "D"
            } else if line.hasPrefix("rename from ") {
                renameFrom = unquoteGitPath(String(line.dropFirst("rename from ".count)))
                code = "R"
            } else if line.hasPrefix("rename to ") {
                renameTo = unquoteGitPath(String(line.dropFirst("rename to ".count)))
                code = "R"
            } else if line.hasPrefix("copy from ") {
                copyFrom = unquoteGitPath(String(line.dropFirst("copy from ".count)))
                code = "C"
            } else if line.hasPrefix("copy to ") {
                copyTo = unquoteGitPath(String(line.dropFirst("copy to ".count)))
                code = "C"
            } else if line.hasPrefix("--- ") {
                minusPath = diffHeaderPath(String(line.dropFirst(4)), prefix: "a/")
            } else if line.hasPrefix("+++ ") {
                plusPath = diffHeaderPath(String(line.dropFirst(4)), prefix: "b/")
            } else if line.hasPrefix("Binary files ") {
                isBinary = true
                if let pair = parseBinaryFilesLine(line) {
                    binaryOld = pair.old
                    binaryNew = pair.new
                }
            } else if line.hasPrefix("GIT binary patch") {
                isBinary = true
            }
        }
        var oldPath: String?
        var newPath: String?
        if let renameTo {
            newPath = renameTo
            oldPath = renameFrom
        } else if let copyTo {
            newPath = copyTo
            oldPath = copyFrom
        } else {
            newPath = plusPath ?? binaryNew ?? minusPath ?? binaryOld
            if code == "D" { oldPath = minusPath ?? binaryOld }
        }
        if newPath == nil || newPath?.isEmpty == true {
            if let pair = parseDiffGitHeader(first) {
                newPath = pair.new
                oldPath = pair.old
            }
        }
        guard let path = newPath, !path.isEmpty else { return nil }
        let parsed = GitDiffParser.parse(lines.joined(separator: "\n"))
        let insertions = parsed.filter { $0.kind == .add }.count
        let deletions = parsed.filter { $0.kind == .del }.count
        return CommitFile(
            code: code,
            path: path,
            oldPath: oldPath,
            insertions: insertions,
            deletions: deletions,
            isBinary: isBinary,
            lines: parsed
        )
    }

    // MARK: Full file content (for the "full file" diff display mode)

    /// Whole file at a commit — the final state after that change.
    nonisolated static func commitFileContent(repo: String, sha: String, path: String) -> FileContent {
        guard case .success(let out) = WorktreeManager.runGit([
            "-c", "core.quotePath=false",
            "-C", repo, "--no-optional-locks",
            "show", "\(sha):\(path)",
        ], timeout: 10) else { return .missing }
        return parseFileContent(out)
    }

    /// Current working-tree file content — the final state on disk.
    nonisolated static func worktreeFileContent(repo: String, path: String) -> FileContent {
        let url = URL(fileURLWithPath: repo).appendingPathComponent(path)
        guard let data = try? Data(contentsOf: url) else { return .missing }
        return parseFileContent(data)
    }

    nonisolated static func parseFileContent(_ raw: String) -> FileContent {
        if raw.contains("\u{0}") { return .binary }
        return .text(splitFileLines(raw))
    }

    nonisolated static func parseFileContent(_ data: Data) -> FileContent {
        if data.contains(0) { return .binary }
        guard let text = String(data: data, encoding: .utf8) else { return .binary }
        return parseFileContent(text)
    }

    private nonisolated static func splitFileLines(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasSuffix("\n") { text.removeLast() }
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// `+++ b/path` / `--- a/path` headers. Git appends a trailing tab when
    /// the path contains spaces, and C-quotes paths with special characters.
    private nonisolated static func diffHeaderPath(_ raw: String, prefix: String) -> String? {
        var value = raw.hasSuffix("\t") ? String(raw.dropLast()) : raw
        value = unquoteGitPath(value)
        guard !value.isEmpty, value != "/dev/null" else { return nil }
        return value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
    }

    private nonisolated static func parseBinaryFilesLine(_ line: String) -> (old: String?, new: String?)? {
        guard line.hasPrefix("Binary files "), line.hasSuffix(" differ") else { return nil }
        let body = String(line.dropFirst("Binary files ".count).dropLast(" differ".count))
        guard let range = body.range(of: " and ") else { return nil }
        let left = unquoteGitPath(String(body[..<range.lowerBound]))
        let right = unquoteGitPath(String(body[range.upperBound...]))
        func clean(_ value: String, prefix: String) -> String? {
            guard value != "/dev/null", !value.isEmpty else { return nil }
            return value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
        }
        return (clean(left, prefix: "a/"), clean(right, prefix: "b/"))
    }

    /// Fallback for chunks without `---` / `+++` lines (mode-only changes):
    /// parse `diff --git a/<p> b/<p>`, preferring a split where both sides
    /// name the same path so spaces inside the path stay intact.
    private nonisolated static func parseDiffGitHeader(_ line: String) -> (old: String?, new: String?)? {
        guard line.hasPrefix("diff --git ") else { return nil }
        let body = String(line.dropFirst("diff --git ".count))
        if body.first == "\"" {
            let tokens = splitQuotedTokens(body)
            guard tokens.count >= 2 else { return nil }
            let old = diffHeaderPath(tokens[0], prefix: "a/")
            let new = diffHeaderPath(tokens[1], prefix: "b/")
            return (old, new)
        }
        let marker = " b/"
        var searchStart = body.startIndex
        while let range = body.range(of: marker, range: searchStart..<body.endIndex) {
            let left = String(body[..<range.lowerBound])
            let right = String(body[range.upperBound...])
            if left.hasPrefix("a/") {
                let path = String(left.dropFirst(2))
                if path == right { return (path, path) }
            }
            searchStart = body.index(after: range.lowerBound)
        }
        if let range = body.range(of: marker) {
            let left = String(body[..<range.lowerBound])
            let right = String(body[range.upperBound...])
            let old = left.hasPrefix("a/") ? String(left.dropFirst(2)) : left
            return (old, right)
        }
        return nil
    }

    private nonisolated static func splitQuotedTokens(_ body: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in body {
            if !inQuotes {
                guard ch == "\"" else { continue }
                inQuotes = true
                current = "\""
                continue
            }
            current.append(ch)
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                tokens.append(current)
                current = ""
                inQuotes = false
            }
        }
        return tokens
    }

    /// Decodes git's C-style quoted paths (`"b/foo\tbar"` → `b/foo\tbar`).
    private nonisolated static func unquoteGitPath(_ raw: String) -> String {
        guard raw.count >= 2, raw.first == "\"", raw.last == "\"" else { return raw }
        let chars = Array(raw.dropFirst().dropLast())
        var bytes: [UInt8] = []
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            guard ch == "\\", index + 1 < chars.count else {
                bytes.append(contentsOf: Array(String(ch).utf8))
                index += 1
                continue
            }
            let next = chars[index + 1]
            switch next {
            case "n": bytes.append(0x0A); index += 2
            case "t": bytes.append(0x09); index += 2
            case "r": bytes.append(0x0D); index += 2
            case "\\": bytes.append(0x5C); index += 2
            case "\"": bytes.append(0x22); index += 2
            case "a": bytes.append(0x07); index += 2
            case "b": bytes.append(0x08); index += 2
            case "f": bytes.append(0x0C); index += 2
            case "v": bytes.append(0x0B); index += 2
            case "0"..."7":
                var digits = ""
                var cursor = index + 1
                while cursor < chars.count, digits.count < 3,
                      let digit = chars[cursor].wholeNumberValue, digit < 8 {
                    digits.append(chars[cursor])
                    cursor += 1
                }
                if let value = UInt8(digits, radix: 8) {
                    bytes.append(value)
                    index = cursor
                } else {
                    bytes.append(contentsOf: Array(String(next).utf8))
                    index += 2
                }
            default:
                bytes.append(contentsOf: Array(String(next).utf8))
                index += 2
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private nonisolated static func git(_ args: [String], timeout: TimeInterval) -> String? {
        guard case .success(let out) = WorktreeManager.runGit(args, timeout: timeout) else { return nil }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
