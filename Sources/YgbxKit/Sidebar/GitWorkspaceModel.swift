import Foundation

/// Pure data, parsing and git orchestration behind `GitWorkspaceView`.
/// Everything is nonisolated so the parsers unit-test without a view and the
/// runners can be called from detached tasks. All subprocess work goes
/// through `WorktreeManager.runGit` (blocking, stderr-preserving) — callers
/// must already be off the main actor. Commit-patch / full-file parsing lives
/// in `GitPatchParser`; working-tree rollback lives in `GitRollback`.
enum GitWorkspaceModel {
    struct ChangedFile: Equatable, Sendable {
        /// Display class: M / A / D / ? (untracked) / R / U — the prototype's
        /// `.fs` colour buckets (M amber, A mint, D red, rest muted).
        var code: Character
        var path: String
        /// Original path for a rename/copy (nil otherwise); lets rollback put
        /// a renamed file back where HEAD expects it.
        var oldPath: String? = nil
    }

    struct BranchEntry: Equatable, Sendable {
        var name: String
        var isCurrent: Bool
        var upstream: String?
        /// `%(committerdate:relative)` — "2 hours ago".
        var lastActivity: String
        var shortSHA: String
    }

    struct RemoteBranchEntry: Equatable, Sendable {
        /// `origin/feat/x` as printed by `%(refname:short)`.
        var name: String
        var lastActivity: String
        var shortSHA: String
    }

    struct WorktreeEntry: Equatable, Sendable, Identifiable {
        var path: String
        var branch: String
        var isMain: Bool
        var isDetached: Bool
        var isCurrent: Bool
        var id: String { path }
    }

    struct CommitEntry: Equatable, Sendable, Identifiable {
        var sha: String
        var shortSHA: String
        var author: String
        var relativeDate: String
        var parents: [String]
        var refs: [String]
        var subject: String
        var id: String { sha }
        var isMerge: Bool { parents.count > 1 }
    }

    struct Snapshot: Equatable, Sendable {
        var branch: String = ""
        var repoPath: String = ""
        var files: [ChangedFile] = []
        var ahead: Int = 0
        var behind: Int = 0
        var hasUpstream: Bool = false
        var branches: [BranchEntry] = []
        var remoteBranches: [RemoteBranchEntry] = []
        var worktrees: [WorktreeEntry] = []
        /// First page of commit history; more pages load on demand.
        var commits: [CommitEntry] = []
        var hasMoreCommits: Bool = false
        /// Non-nil when the directory is not a usable git repo.
        var error: String? = nil
        /// Recently checked-out local branches (newest first, current branch
        /// pinned first), derived from the reflog and capped at 6 so the branch
        /// panel can show a top "Recent branches" section.
        var recentBranches: [String] = []

        var dirty: Int { files.count }
    }

    struct Outcome: Equatable, Sendable {
        var ok: Bool
        var message: String
        /// True when a commit landed even though a follow-up step (push) failed —
        /// the host must still clear the message / selection and reload.
        var committed: Bool = false
        /// True when a guarded `branch -d` refused because the branch is not
        /// fully merged — the host offers a force delete instead of a dead end.
        var requiresForce: Bool = false
        /// Full diagnostic text for failures (command, exit status, raw git
        /// stderr); the Git view keeps it behind a “Show details” toggle.
        var detail: String? = nil
    }

    /// Structured `git push` failure: the actionable lines git prints after
    /// the `To <remote>` header, plus the untouched stderr for the details
    /// panel. Parsing exists because the generic `summarize` keeps only that
    /// header line, which hides the actual rejection reason.
    struct PushFailure: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case nonFastForward
            case rejected
            case authentication
            case network
            case other
        }

        var kind: Kind
        /// Rejected ref lines, remote messages and error/fatal lines in the
        /// order git printed them (never the bare `To <remote>` header).
        var reasons: [String]
        /// Full stderr as printed by git, preserved for the details panel.
        var raw: String
        var exitCode: Int32

        static func parse(stderr: String, exitCode: Int32) -> PushFailure {
            let raw = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let lines = stderr
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let lowered = raw.lowercased()

            let authMarkers = [
                "permission denied", "authentication failed", "could not read username",
                "could not read password", "terminal prompts disabled",
                "host key verification failed", "access denied",
                "invalid username or password", "returned error: 401",
                "returned error: 403", "http basic: access denied",
            ]
            let networkMarkers = [
                "could not resolve host", "connection refused", "connection timed out",
                "operation timed out", "network is unreachable", "unable to access",
                "failed to connect", "remote end hung up unexpectedly", "early eof",
                "rpc failed", "ssl", "tls", "timed out",
            ]
            let isNonFastForward = lowered.contains("non-fast-forward")
                || lowered.contains("fetch first")
                || lowered.contains("stale info")
                || lowered.contains("remote contains work that you do not")
                || lowered.contains("tip of your current branch is behind")
            let isAuth = authMarkers.contains { lowered.contains($0) }
            let isNetwork = networkMarkers.contains { lowered.contains($0) }
            let isRejectedLine = {
                (line: String) in
                line.localizedCaseInsensitiveContains("[rejected]")
                    || line.localizedCaseInsensitiveContains("[remote rejected]")
                    || line.localizedCaseInsensitiveContains("[remote failure]")
            }

            let kind: Kind
            if isNonFastForward {
                kind = .nonFastForward
            } else if isAuth {
                kind = .authentication
            } else if isNetwork {
                kind = .network
            } else if lines.contains(where: isRejectedLine)
                || lowered.contains("failed to push some refs") {
                kind = .rejected
            } else {
                kind = .other
            }

            var specific: [String] = []
            var generic: [String] = []
            func appendUnique(_ line: String, to target: inout [String]) {
                if !target.contains(line) { target.append(line) }
            }
            for line in lines {
                let lower = line.lowercased()
                if lower.hasPrefix("to ") || lower.hasPrefix("hint:") { continue }
                if lower.hasPrefix("remote:") {
                    let message = line.dropFirst("remote:".count)
                        .trimmingCharacters(in: .whitespaces)
                    // Git prints object-transfer progress with a `remote:`
                    // prefix on stderr ("remote: Resolving deltas: 100% ...")
                    // even for a failing push. Those lines describe work, not
                    // why it failed, so they must not become the first reason.
                    let messageLower = message.lowercased()
                    let isProgress = Self.remoteProgressPrefixes.contains {
                        messageLower.hasPrefix($0)
                    }
                    if !message.isEmpty, !isProgress { appendUnique(line, to: &specific) }
                    continue
                }
                if isRejectedLine(line) {
                    appendUnique(line, to: &specific)
                    continue
                }
                if lower.hasPrefix("error:") || lower.hasPrefix("fatal:") {
                    if lower.contains("failed to push some refs") {
                        appendUnique(line, to: &generic)
                    } else {
                        appendUnique(line, to: &specific)
                    }
                    continue
                }
                if authMarkers.contains(where: { lower.contains($0) })
                    || networkMarkers.contains(where: { lower.contains($0) }) {
                    appendUnique(line, to: &specific)
                }
            }

            var reasons = specific
            if reasons.isEmpty { reasons = generic }
            if reasons.isEmpty {
                if raw.isEmpty {
                    reasons = ["git exited with status \(exitCode)"]
                } else {
                    reasons = [lines.first {
                        let lower = $0.lowercased()
                        return !lower.hasPrefix("to ") && !lower.hasPrefix("hint:")
                    } ?? raw]
                }
            }
            return PushFailure(kind: kind, reasons: reasons, raw: raw, exitCode: exitCode)
        }

        /// Localized one-line summary for the toast; always carries the first
        /// concrete reason so the message is useful before expanding details.
        var message: String {
            let reason = Self.clip(reasons.first ?? raw)
            switch kind {
            case .nonFastForward:
                return String(
                    format: String(
                        localized: "Push rejected: the remote has new commits — pull first, then push again. (%@)",
                        bundle: .ygbxResources
                    ),
                    reason
                )
            case .authentication:
                return String(
                    format: String(
                        localized: "Push failed: authentication failed — check your SSH key or git credentials. (%@)",
                        bundle: .ygbxResources
                    ),
                    reason
                )
            case .network:
                return String(
                    format: String(
                        localized: "Push failed: network error — check your connection or remote URL. (%@)",
                        bundle: .ygbxResources
                    ),
                    reason
                )
            case .rejected:
                return String(
                    format: String(localized: "Push rejected by the remote: %@", bundle: .ygbxResources),
                    reason
                )
            case .other:
                return String(
                    format: String(localized: "Push failed: %@", bundle: .ygbxResources),
                    reason
                )
            }
        }

        /// Copyable diagnostic block: the exact command, exit status and the
        /// complete git output (including hints) for troubleshooting.
        func detail(repo: String, branch: String, hasUpstream: Bool) -> String {
            let command = hasUpstream
                ? "git -C \(Self.shellQuoted(repo)) push"
                : "git -C \(Self.shellQuoted(repo)) push --set-upstream origin \(Self.shellQuoted(branch))"
            var blocks = ["$ \(command)", "exit status: \(exitCode)"]
            if !raw.isEmpty {
                blocks.append("")
                blocks.append(raw)
            }
            return blocks.joined(separator: "\n")
        }

        private static func clip(_ line: String, limit: Int = 240) -> String {
            line.count > limit ? String(line.prefix(limit)) + "…" : line
        }

        /// `remote:`-prefixed git progress lines that describe transfer work
        /// rather than a push failure reason.
        private static let remoteProgressPrefixes = [
            "enumerating objects:", "counting objects:", "compressing objects:",
            "writing objects:", "receiving objects:", "resolving deltas:",
            "unpacking objects:", "delta compression using", "total ",
        ]

        private static func shellQuoted(_ value: String) -> String {
            let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./-:@")
            if !value.isEmpty, value.allSatisfy({ safe.contains($0) }) { return value }
            return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }

    struct GitViewState: Equatable, Sendable {
        var snapshot: Snapshot
        var changes: [GitChangeTree.Change]
    }

    /// `git branch --format` atoms, tab-separated. `%(HEAD)` prints `*` on
    /// the checked-out row; upstream is empty for branches that lack one.
    static let branchFormat =
        "%(refname:short)%09%(HEAD)%09%(upstream:short)%09%(committerdate:relative)%09%(objectname:short)"

    /// Remote branches: `%(symref)` is non-empty for `origin/HEAD` and is
    /// skipped so only real remote refs are listed.
    static let remoteBranchFormat =
        "%(refname:short)%09%(symref)%09%(committerdate:relative)%09%(objectname:short)"

    /// Commit log: full sha, short sha, author, relative date, parents,
    /// decoration (`HEAD -> main, origin/main`), subject.
    static let logFormat =
        "%H%x09%h%x09%an%x09%ar%x09%P%x09%D%x09%s"

    /// Splits porcelain changes into tracked (`A/M/D/R/U/...`) and untracked
    /// (`?`) buckets — the changes card renders them as two sections so an
    /// untracked file never reads like a staged addition.
    nonisolated static func splitChanges(
        _ changes: [GitChangeTree.Change]
    ) -> (tracked: [GitChangeTree.Change], untracked: [GitChangeTree.Change]) {
        var tracked: [GitChangeTree.Change] = []
        var untracked: [GitChangeTree.Change] = []
        for change in changes {
            if change.code == "?" {
                untracked.append(change)
            } else {
                tracked.append(change)
            }
        }
        return (tracked, untracked)
    }

    // MARK: Pure parsers

    /// `git status --porcelain` (v1) entries. Production runs with `-z`
    /// (NUL-separated raw paths: no C-style quoting for spaces / non-ASCII,
    /// and a rename's original path is its own trailing field); the line
    /// form is still accepted for plain-text samples. Renames keep the new
    /// name; `??` maps to `?`; unmerged pairs map to `U`; everything else
    /// keeps the first non-blank status column.
    nonisolated static func parsePorcelain(_ output: String) -> [ChangedFile] {
        if output.contains("\0") { return parsePorcelainZ(output) }
        var files: [ChangedFile] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            guard line.count >= 4 else { continue }
            let xy = String(line.prefix(2))
            var path = String(line.dropFirst(3))
            if path.hasSuffix("\r") { path.removeLast() }
            let code: Character
            var oldPath: String?
            if xy == "??" {
                code = "?"
            } else {
                let x = xy.first ?? " "
                let y = xy.count > 1 ? xy[xy.index(after: xy.startIndex)] : " "
                if x == "R" || x == "C" || y == "R" || y == "C" {
                    if let arrow = path.range(of: " -> ") {
                        if x == "R" || y == "R" {
                            oldPath = String(path[..<arrow.lowerBound])
                        }
                        path = String(path[arrow.upperBound...])
                    }
                    code = "R"
                } else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                    code = "U"
                } else {
                    code = x != " " ? x : y
                }
            }
            guard !path.isEmpty else { continue }
            files.append(ChangedFile(code: code, path: path, oldPath: oldPath))
        }
        return files
    }

    private nonisolated static func parsePorcelainZ(_ output: String) -> [ChangedFile] {
        var files: [ChangedFile] = []
        let tokens = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var index = 0
        while index < tokens.count {
            let entry = tokens[index]
            index += 1
            guard entry.count >= 4 else { continue }
            let xy = String(entry.prefix(2))
            let path = String(entry.dropFirst(3))
            guard !path.isEmpty else { continue }
            let code: Character
            var oldPath: String?
            if xy == "??" {
                code = "?"
            } else {
                let x = xy.first ?? " "
                let y = xy.count > 1 ? xy[xy.index(after: xy.startIndex)] : " "
                if x == "R" || x == "C" || y == "R" || y == "C" {
                    code = "R"
                    // `-z` emits the original path as the next NUL token.
                    if index < tokens.count {
                        if x == "R" || y == "R" { oldPath = tokens[index] }
                        index += 1
                    }
                } else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                    code = "U"
                } else {
                    code = x != " " ? x : y
                }
            }
            files.append(ChangedFile(code: code, path: path, oldPath: oldPath))
        }
        return files
    }

    /// `git rev-list --left-right --count HEAD...@{upstream}` prints
    /// `ahead<TAB>behind`. Nil for anything unparseable — the caller treats
    /// that as "no upstream" and degrades to 0/0.
    nonisolated static func parseAheadBehind(_ output: String) -> (ahead: Int, behind: Int)? {
        let parts = output
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        guard parts.count == 2, let ahead = Int(parts[0]), let behind = Int(parts[1]) else {
            return nil
        }
        return (ahead, behind)
    }

    /// Maximum number of recently-used branches kept / shown by the branch
    /// list's top section ("Recent branches").
    static let recentBranchLimit = 6

    /// Derive recently used local branches from `git reflog` subjects
    /// (`checkout: moving from <old> to <new>`). The checked-out branch is
    /// always first, then destinations newest→oldest, deduplicated and limited
    /// to branches that still exist locally.
    nonisolated static func parseRecentBranches(
        reflog: String,
        currentBranch: String,
        localBranches: [String],
        limit: Int = recentBranchLimit
    ) -> [String] {
        let valid = Set(localBranches)
        var result: [String] = []
        func append(_ name: String) {
            guard !name.isEmpty, valid.contains(name), !result.contains(name) else { return }
            result.append(name)
        }
        append(currentBranch)
        for raw in reflog.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("checkout: moving from "),
                  let separator = line.range(of: " to ", options: .backwards)
            else { continue }
            append(String(line[separator.upperBound...]).trimmingCharacters(in: .whitespaces))
            if result.count >= limit { break }
        }
        return Array(result.prefix(limit))
    }

    /// Rows of `branch --format=branchFormat`. Malformed / short rows drop.
    nonisolated static func parseBranchFormat(_ output: String) -> [BranchEntry] {
        var entries: [BranchEntry] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard let name = fields.first, !name.isEmpty else { continue }
            entries.append(BranchEntry(
                name: name,
                isCurrent: fields.count > 1 && fields[1] == "*",
                upstream: fields.count > 2 && !fields[2].isEmpty ? fields[2] : nil,
                lastActivity: fields.count > 3 ? fields[3] : "",
                shortSHA: fields.count > 4 ? fields[4] : ""
            ))
        }
        return entries
    }

    /// Rows of `branch -r --format=remoteBranchFormat`. Symbolic refs
    /// (`origin/HEAD`) and malformed rows drop.
    nonisolated static func parseRemoteBranchFormat(_ output: String) -> [RemoteBranchEntry] {
        var entries: [RemoteBranchEntry] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard let name = fields.first, !name.isEmpty else { continue }
            if fields.count > 1, !fields[1].isEmpty { continue }
            if name.hasSuffix("/HEAD") { continue }
            entries.append(RemoteBranchEntry(
                name: name,
                lastActivity: fields.count > 2 ? fields[2] : "",
                shortSHA: fields.count > 3 ? fields[3] : ""
            ))
        }
        return entries
    }

    /// `git worktree list --porcelain` records separated by blank lines.
    /// The first record is always the main worktree.
    nonisolated static func parseWorktreeList(_ output: String, currentPath: String? = nil) -> [WorktreeEntry] {
        var entries: [WorktreeEntry] = []
        var path = ""
        var branch = ""
        var detached = false
        var bare = false
        var prunable = false
        func flush() {
            guard !path.isEmpty else { return }
            if prunable || bare {
                path = ""
                branch = ""
                detached = false
                bare = false
                prunable = false
                return
            }
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            let current = currentPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == standardized
            entries.append(WorktreeEntry(
                path: path,
                branch: branch.isEmpty ? (detached ? "HEAD" : "") : branch,
                isMain: entries.isEmpty,
                isDetached: detached,
                isCurrent: current
            ))
            path = ""
            branch = ""
            detached = false
            bare = false
            prunable = false
        }
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                flush()
                path = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            } else if line == "detached" {
                detached = true
            } else if line == "bare" {
                bare = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                prunable = true
            }
        }
        flush()
        return entries.filter { !$0.path.isEmpty }
    }

    /// Commit history page size — the snapshot carries one page and the
    /// History card appends further pages on demand.
    static let commitPageSize = 30

    struct CommitPage: Equatable, Sendable {
        var entries: [CommitEntry]
        var hasMore: Bool
    }

    /// One lazily requested page of commit history. Fetches `count + 1` rows
    /// to learn whether another page exists.
    nonisolated static func fetchCommitPage(
        repo: String,
        skip: Int,
        count: Int = commitPageSize
    ) -> CommitPage {
        let out = git([
            "-C", repo, "--no-optional-locks", "log",
            "--topo-order",
            "--skip=\(max(0, skip))", "-n", "\(count + 1)",
            "--format=\(logFormat)",
        ], timeout: 10) ?? ""
        let parsed = parseLog(out)
        return CommitPage(entries: Array(parsed.prefix(count)), hasMore: parsed.count > count)
    }

    /// Rows of `log --format=logFormat`: newest first. Rows with fewer than
    /// the six metadata fields drop; the subject keeps any extra tabs.
    nonisolated static func parseLog(_ output: String) -> [CommitEntry] {
        var entries: [CommitEntry] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6, !fields[0].isEmpty else { continue }
            let subject = fields.count > 6 ? fields[6...].joined(separator: "\t") : ""
            let parents = fields[4].split(separator: " ").map(String.init)
            let refs = fields[5]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { $0.replacingOccurrences(of: "HEAD -> ", with: "HEAD → ") }
            entries.append(CommitEntry(
                sha: fields[0],
                shortSHA: fields[1],
                author: fields[2],
                relativeDate: fields[3],
                parents: parents,
                refs: refs,
                subject: subject
            ))
        }
        return entries
    }

    /// `git diff --numstat` rows: `insertions<TAB>deletions<TAB>path`.
    /// `-` in either count means a binary file (0 / 0). Production parses the
    /// `-z` form (`a\td\tpath\0`, or `a\td\t\0old\0new\0` for a rename) so
    /// paths keep their spaces / non-ASCII bytes.
    nonisolated static func parseNumstat(_ output: String) -> [String: (insertions: Int, deletions: Int)] {
        if output.contains("\0") { return parseNumstatZ(output) }
        var stats: [String: (insertions: Int, deletions: Int)] = [:]
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let parts = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3 else { continue }
            let path = parts.dropFirst(2).joined(separator: "\t")
            guard !path.isEmpty else { continue }
            stats[path] = (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
        }
        return stats
    }

    private nonisolated static func parseNumstatZ(_ output: String) -> [String: (insertions: Int, deletions: Int)] {
        var stats: [String: (insertions: Int, deletions: Int)] = [:]
        let tokens = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            let parts = token.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3 else { continue }
            let counts = (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
            var path = parts.dropFirst(2).joined(separator: "\t")
            if path.isEmpty {
                // Rename: `add\tdel\t\0old\0new\0` — counts belong to the new path.
                guard index + 1 < tokens.count else { break }
                path = tokens[index + 1]
                index += 2
            }
            guard !path.isEmpty else { continue }
            stats[path] = counts
        }
        return stats
    }

    /// First non-empty line of a git stderr blob, clipped — the Git view
    /// shows one error line, not a stack of hints.
    nonisolated static func summarize(_ error: String) -> String {
        let line = error
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? error
        return line.count > 140 ? String(line.prefix(140)) + "…" : line
    }

    // MARK: Git runs (blocking — call off-main)

    /// Cheap Files-page probe: repository availability plus the checked-out
    /// branch. The Files tree header uses the branch to show the current
    /// branch chip without waiting for a full Git snapshot. Detached HEAD
    /// resolves to its short SHA (matching `fetchSnapshot`), an unborn HEAD
    /// to its symbolic ref; a non-repo returns `(false, nil)`.
    nonisolated static func probeRepository(near dir: URL) -> (available: Bool, branch: String?) {
        guard let top = git(["-C", dir.path, "--no-optional-locks", "rev-parse", "--show-toplevel"], timeout: 3) else {
            return (false, nil)
        }
        if let head = git(["-C", top, "--no-optional-locks", "rev-parse", "--abbrev-ref", "HEAD"], timeout: 3),
           !head.isEmpty, head != "HEAD" {
            return (true, head)
        }
        let branch = git(["-C", top, "--no-optional-locks", "rev-parse", "--short", "HEAD"], timeout: 3)
            ?? git(["-C", top, "--no-optional-locks", "symbolic-ref", "--short", "HEAD"], timeout: 3)
        return (true, branch)
    }

    nonisolated static func fetchSnapshot(near dir: URL, fallbackBranch: String) -> Snapshot {
        guard let top = git(["-C", dir.path, "--no-optional-locks", "rev-parse", "--show-toplevel"], timeout: 3) else {
            return Snapshot(
                branch: fallbackBranch,
                repoPath: dir.path,
                error: "Not a git repository (or git is unavailable)."
            )
        }
        var branch = git(["-C", top, "--no-optional-locks", "rev-parse", "--abbrev-ref", "HEAD"], timeout: 3)
            ?? fallbackBranch
        if branch == "HEAD" {
            branch = git(["-C", top, "--no-optional-locks", "rev-parse", "--short", "HEAD"], timeout: 3) ?? "HEAD"
        }
        let statusOut = git(["-C", top, "--no-optional-locks", "status", "--porcelain", "-z"], timeout: 8) ?? ""
        let ab = git([
            "-C", top, "--no-optional-locks", "rev-list", "--left-right", "--count", "HEAD...@{upstream}",
        ], timeout: 3).flatMap(parseAheadBehind)
        let branchOut = git([
            "-C", top, "--no-optional-locks", "branch", "--sort=-committerdate", "--format=\(branchFormat)",
        ], timeout: 5) ?? ""
        let remoteOut = git([
            "-C", top, "--no-optional-locks", "branch", "-r", "--sort=-committerdate",
            "--format=\(remoteBranchFormat)",
        ], timeout: 5) ?? ""
        let worktreeOut = git([
            "-C", top, "--no-optional-locks", "worktree", "list", "--porcelain",
        ], timeout: 5) ?? ""
        let reflogOut = git([
            "-C", top, "--no-optional-locks", "reflog", "-n", "40", "--format=%gs",
        ], timeout: 5) ?? ""
        // Fetch one extra row: its presence tells the UI there is another
        // page without a separate `rev-list --count`.
        let logOut = git([
            "-C", top, "--no-optional-locks", "log",
            "--topo-order",
            "-n", "\(commitPageSize + 1)",
            "--format=\(logFormat)",
        ], timeout: 5) ?? ""
        let parsedCommits = parseLog(logOut)
        let parsedBranches = parseBranchFormat(branchOut)
        return Snapshot(
            branch: branch,
            repoPath: top,
            files: parsePorcelain(statusOut),
            ahead: ab?.ahead ?? 0,
            behind: ab?.behind ?? 0,
            hasUpstream: ab != nil,
            branches: parsedBranches,
            remoteBranches: parseRemoteBranchFormat(remoteOut),
            worktrees: parseWorktreeList(worktreeOut, currentPath: top),
            commits: Array(parsedCommits.prefix(commitPageSize)),
            hasMoreCommits: parsedCommits.count > commitPageSize,
            recentBranches: parseRecentBranches(
                reflog: reflogOut,
                currentBranch: branch,
                localBranches: parsedBranches.map(\.name)
            )
        )
    }

    /// One off-main call for the Git view: status + branch + ahead/behind +
    /// numstat, plus an approximate line count for untracked files.
    nonisolated static func fetchGitViewState(near dir: URL, fallbackBranch: String) -> GitViewState {
        let snap = fetchSnapshot(near: dir, fallbackBranch: fallbackBranch)
        guard snap.error == nil else {
            return GitViewState(snapshot: snap, changes: [])
        }
        // Compare against HEAD so staged-only edits (the common case after
        // `git add`) still carry their +/- counts; a fresh repo with no HEAD
        // falls back to the index.
        let numstat = git(
            ["-C", snap.repoPath, "--no-optional-locks", "diff", "HEAD", "--numstat", "-z"],
            timeout: 10
        ) ?? git(
            ["-C", snap.repoPath, "--no-optional-locks", "diff", "--cached", "--numstat", "-z"],
            timeout: 10
        ) ?? ""
        let stats = parseNumstat(numstat)
        let changes = snap.files.map { file -> GitChangeTree.Change in
            let counts = stats[file.path]
            var insertions = counts?.insertions ?? 0
            let deletions = counts?.deletions ?? 0
            // Untracked files have no diff against HEAD; count their lines so
            // the tree still shows a meaningful `+N`.
            if file.code == "?" {
                insertions = untrackedLineCount(repo: snap.repoPath, path: file.path)
            }
            return GitChangeTree.Change(
                code: file.code, path: file.path,
                insertions: insertions, deletions: deletions,
                oldPath: file.oldPath
            )
        }
        return GitViewState(snapshot: snap, changes: changes)
    }

    /// Update = fetch + recount; only ff when there is actually something to
    /// take. A failed `pull --ff-only` (diverged branch) degrades to its
    /// stderr summary instead of silently merging.
    nonisolated static func pull(repo: String, branch: String, hasUpstream: Bool) -> Outcome {
        guard hasUpstream else {
            return Outcome(ok: false, message: "Branch \(branch) has no upstream — nothing to pull.")
        }
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "fetch", "--quiet"], timeout: 90) {
            return Outcome(ok: false, message: "Fetch failed: \(summarize(e.description))")
        }
        guard let ab = git([
            "-C", repo, "--no-optional-locks", "rev-list", "--left-right", "--count", "HEAD...@{upstream}",
        ], timeout: 3).flatMap(parseAheadBehind) else {
            return Outcome(ok: false, message: "Branch \(branch) has no upstream — nothing to pull.")
        }
        if ab.behind == 0 {
            return Outcome(ok: true, message: "Already up to date — origin/\(branch) has no new commits.")
        }
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "pull", "--ff-only"], timeout: 90) {
            return Outcome(ok: false, message: "Fast-forward failed: \(summarize(e.description))")
        }
        return Outcome(ok: true, message: "Pulled \(ab.behind) commit\(ab.behind == 1 ? "" : "s") from origin/\(branch).")
    }

    nonisolated static func push(repo: String, branch: String, hasUpstream: Bool, ahead: Int) -> Outcome {
        let args: [String] = hasUpstream
            ? ["-C", repo, "push", "--quiet"]
            : ["-C", repo, "push", "--quiet", "--set-upstream", "origin", branch]
        if case .failure(let e) = WorktreeManager.runGit(args, timeout: 90) {
            let failure = PushFailure.parse(stderr: e.stderr, exitCode: e.exitCode)
            return Outcome(
                ok: false,
                message: failure.message,
                detail: failure.detail(repo: repo, branch: branch, hasUpstream: hasUpstream)
            )
        }
        return Outcome(ok: true, message: "Pushed \(ahead) commit\(ahead == 1 ? "" : "s") to origin/\(branch).")
    }

    /// Guard-rail path: behind remote ⇒ a plain push would be rejected, so
    /// pull --ff-only first, then push.
    nonisolated static func pullThenPush(repo: String, branch: String) -> Outcome {
        let pulled = pull(repo: repo, branch: branch, hasUpstream: true)
        guard pulled.ok else { return pulled }
        let ahead = git(["-C", repo, "--no-optional-locks", "rev-list", "--count", "@{upstream}..HEAD"], timeout: 3)
            .flatMap(Int.init) ?? 0
        let pushed = push(repo: repo, branch: branch, hasUpstream: true, ahead: ahead)
        guard pushed.ok else { return pushed }
        return Outcome(ok: true, message: "Synced \(branch): pushed \(ahead) commit\(ahead == 1 ? "" : "s") after fast-forwarding.")
    }

    nonisolated static func aheadBehind(repo: String) -> (ahead: Int, behind: Int)? {
        git([
            "-C", repo, "--no-optional-locks", "rev-list", "--left-right", "--count", "HEAD...@{upstream}",
        ], timeout: 3).flatMap(parseAheadBehind)
    }

    /// Commit ONLY the selected paths, never `add -A`. `git add -- <paths>`
    /// stages untracked files, then `git commit -m … -- <paths>` restricts the
    /// commit to those paths even when unrelated changes were already staged.
    nonisolated static func commitSelected(
        repo: String,
        message: String,
        paths: [String],
        andPush: Bool,
        behind: Int,
        hasUpstream: Bool
    ) -> Outcome {
        guard !paths.isEmpty else {
            return Outcome(ok: false, message: "No files selected.")
        }
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "add", "--"] + paths, timeout: 30) {
            return Outcome(ok: false, message: "git add failed: \(summarize(e.description))")
        }
        if case .failure(let e) = WorktreeManager.runGit(
            ["-C", repo, "commit", "-m", message, "--"] + paths, timeout: 30
        ) {
            return Outcome(ok: false, message: summarize(e.description))
        }
        let sha = git(["-C", repo, "--no-optional-locks", "rev-parse", "--short", "HEAD"], timeout: 3) ?? "?"
        let head = "Committed \(paths.count) file\(paths.count == 1 ? "" : "s") (\(sha))"
        guard andPush else {
            let firstLine = message.split(separator: "\n").first.map(String.init) ?? message
            let clipped = firstLine.count > 24 ? String(firstLine.prefix(24)) + "…" : firstLine
            return Outcome(ok: true, message: "\(head): \"\(clipped)\"")
        }
        if behind > 0 {
            return Outcome(
                ok: true,
                message: "\(head); push skipped — origin has \(behind) new commit\(behind == 1 ? "" : "s"), update first",
                committed: true
            )
        }
        let ahead = aheadBehind(repo: repo)?.ahead ?? 1
        let pushed = push(repo: repo, branch: currentBranch(repo: repo), hasUpstream: hasUpstream, ahead: ahead)
        guard pushed.ok else {
            // The commit already landed — the host must clear the draft and
            // reload so the tree does not keep showing committed files.
            return Outcome(
                ok: false,
                message: "\(head); \(pushed.message)",
                committed: true,
                detail: pushed.detail
            )
        }
        return pushed
    }

    /// Diff text for a single changed path. Untracked files return their raw
    /// text (the view renders it as additions); everything else diffs against
    /// HEAD (so staged changes show up too, falling back to the index when
    /// HEAD is unborn).
    nonisolated static func diffText(repo: String, path: String, code: Character) -> String {
        if code == "?" {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: repo).appendingPathComponent(path)),
                  data.count <= 512 * 1024,
                  let text = String(data: data, encoding: .utf8)
            else { return "" }
            return text
        }
        if let diff = git([
            "-C", repo, "--no-optional-locks", "diff", "HEAD", "--no-color", "--unified=3", "--", path,
        ], timeout: 10) {
            return diff
        }
        return git([
            "-C", repo, "--no-optional-locks", "diff", "--cached", "--no-color", "--unified=3", "--", path,
        ], timeout: 10) ?? ""
    }

    nonisolated static func switchBranch(repo: String, to branch: String, stash: Bool) -> Outcome {
        if stash,
           case .failure(let e) = WorktreeManager.runGit(
               ["-C", repo, "stash", "push", "-u", "-m", "ygbx: switch to \(branch)"],
               timeout: 30
           ) {
            return Outcome(ok: false, message: "Stash failed: \(summarize(e.description))")
        }
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "checkout", branch], timeout: 30) {
            let note = stash ? " (changes were stashed — `git stash pop` to restore)" : ""
            return Outcome(ok: false, message: "Checkout failed: \(summarize(e.description))\(note)")
        }
        return Outcome(ok: true, message: "Switched to \(branch)"
            + (stash ? " — changes stashed; run `git stash pop` to restore" : ""))
    }

    nonisolated static func createBranch(
        repo: String,
        name: String,
        startPoint: String? = nil,
        stash: Bool
    ) -> Outcome {
        if stash,
           case .failure(let e) = WorktreeManager.runGit(
               ["-C", repo, "stash", "push", "-u", "-m", "ygbx: create \(name)"],
               timeout: 30
           ) {
            return Outcome(ok: false, message: "Stash failed: \(summarize(e.description))")
        }
        var args = ["-C", repo, "checkout", "-b", name]
        if let startPoint, !startPoint.isEmpty { args.append(startPoint) }
        if case .failure(let e) = WorktreeManager.runGit(args, timeout: 30) {
            return Outcome(ok: false, message: "Create branch failed: \(summarize(e.description))")
        }
        return Outcome(ok: true, message: "Created and switched to \(name)")
    }

    /// Rename a local branch. `git branch -m` also renames the checked-out
    /// branch, keeping its upstream configuration attached.
    nonisolated static func renameBranch(repo: String, from old: String, to new: String) -> Outcome {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Outcome(ok: false, message: "Enter a new branch name.")
        }
        guard trimmed != old else {
            return Outcome(ok: true, message: "Branch name unchanged.")
        }
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "branch", "-m", old, trimmed], timeout: 30) {
            return Outcome(ok: false, message: "Rename failed: \(summarize(e.description))")
        }
        return Outcome(ok: true, message: "Renamed \(old) → \(trimmed)")
    }

    /// Delete a local branch. The guarded form (`-d`) refuses unmerged
    /// branches; the caller then offers a force delete (`-D`).
    nonisolated static func deleteBranch(repo: String, name: String, force: Bool) -> Outcome {
        let flag = force ? "-D" : "-d"
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "branch", flag, name], timeout: 30) {
            let msg = summarize(e.description)
            let unmerged = !force && (msg.localizedCaseInsensitiveContains("not fully merged")
                || msg.localizedCaseInsensitiveContains("not merged"))
            return Outcome(
                ok: false,
                message: unmerged ? "Branch \(name) is not fully merged." : "Delete branch failed: \(msg)",
                requiresForce: unmerged
            )
        }
        return Outcome(ok: true, message: "Deleted branch \(name).")
    }

    /// Delete a remote-tracking branch on its remote (`git push <remote>
    /// --delete <branch>`). `origin/feat/x` splits at the first slash into
    /// remote `origin` and branch `feat/x`.
    nonisolated static func deleteRemoteBranch(repo: String, remoteBranch: String) -> Outcome {
        guard let remote = remoteName(forRemoteBranch: remoteBranch),
              let branch = remoteBranchName(forRemoteBranch: remoteBranch)
        else {
            return Outcome(ok: false, message: "Invalid remote branch: \(remoteBranch)")
        }
        if case .failure(let e) = WorktreeManager.runGit(
            ["-C", repo, "push", remote, "--delete", branch], timeout: 90
        ) {
            return Outcome(ok: false, message: "Delete remote branch failed: \(summarize(e.description))")
        }
        return Outcome(ok: true, message: "Deleted remote branch \(remoteBranch).")
    }

    /// Check out a remote branch as a new local branch tracking it.
    nonisolated static func checkoutRemoteBranch(
        repo: String,
        remoteBranch: String,
        localName: String,
        stash: Bool
    ) -> Outcome {
        if stash,
           case .failure(let e) = WorktreeManager.runGit(
               ["-C", repo, "stash", "push", "-u", "-m", "ygbx: checkout \(remoteBranch)"],
               timeout: 30
           ) {
            return Outcome(ok: false, message: "Stash failed: \(summarize(e.description))")
        }
        if case .failure(let e) = WorktreeManager.runGit(
            ["-C", repo, "checkout", "-b", localName, "--track", remoteBranch], timeout: 30
        ) {
            let note = stash ? " (changes were stashed — `git stash pop` to restore)" : ""
            return Outcome(ok: false, message: "Checkout failed: \(summarize(e.description))\(note)")
        }
        return Outcome(ok: true, message: "Checked out \(localName) tracking \(remoteBranch)")
    }

    /// `origin/feat/x` → `feat/x` (the default local branch name for checkout).
    nonisolated static func localBranchName(forRemoteBranch name: String) -> String {
        remoteBranchName(forRemoteBranch: name) ?? name
    }

    /// `origin/feat/x` → `origin`.
    nonisolated static func remoteName(forRemoteBranch name: String) -> String? {
        guard let slash = name.firstIndex(of: "/") else { return nil }
        let remote = String(name[..<slash])
        return remote.isEmpty ? nil : remote
    }

    /// `origin/feat/x` → `feat/x`.
    nonisolated static func remoteBranchName(forRemoteBranch name: String) -> String? {
        guard let slash = name.firstIndex(of: "/") else { return nil }
        let branch = String(name[name.index(after: slash)...])
        return branch.isEmpty ? nil : branch
    }

    /// Rebase the checked-out branch onto `target`. Any non-zero exit aborts
    /// the rebase so the tree never sits mid-conflict from this view.
    nonisolated static func rebase(repo: String, onto target: String) -> Outcome {
        let current = currentBranch(repo: repo)
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "rebase", target], timeout: 90) {
            _ = WorktreeManager.runGit(["-C", repo, "rebase", "--abort"], timeout: 15)
            return Outcome(
                ok: false,
                message: "Rebase aborted — \(current) could not be rebased onto \(target); the working tree is untouched. \(summarize(e.description))"
            )
        }
        return Outcome(ok: true, message: "Rebased \(current) onto \(target).")
    }

    /// Fetch every remote and prune deleted remote-tracking refs.
    nonisolated static func fetchAll(repo: String) -> Outcome {
        if case .failure(let e) = WorktreeManager.runGit(
            ["-C", repo, "fetch", "--all", "--prune"], timeout: 120
        ) {
            return Outcome(ok: false, message: "Fetch failed: \(summarize(e.description))")
        }
        return Outcome(ok: true, message: "Fetched all remotes.")
    }

    /// Cherry-pick one commit onto the checked-out branch; conflicts abort.
    nonisolated static func cherryPick(repo: String, sha: String) -> Outcome {
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "cherry-pick", sha], timeout: 60) {
            _ = WorktreeManager.runGit(["-C", repo, "cherry-pick", "--abort"], timeout: 15)
            return Outcome(
                ok: false,
                message: "Cherry-pick aborted — conflicts; the working tree is untouched. \(summarize(e.description))"
            )
        }
        return Outcome(ok: true, message: "Cherry-picked \(shortSHA(repo: repo, sha: sha)).")
    }

    /// Revert one commit on the checked-out branch; conflicts abort.
    nonisolated static func revert(repo: String, sha: String) -> Outcome {
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "revert", "--no-edit", sha], timeout: 60) {
            _ = WorktreeManager.runGit(["-C", repo, "revert", "--abort"], timeout: 15)
            return Outcome(
                ok: false,
                message: "Revert aborted — conflicts; the working tree is untouched. \(summarize(e.description))"
            )
        }
        return Outcome(ok: true, message: "Reverted \(shortSHA(repo: repo, sha: sha)).")
    }

    /// Merge arbitrary `source` into local branch `target` (`a → b`), checking
    /// out the target first when it is not the current branch. Any conflict
    /// aborts the merge and restores the previously checked-out branch so the
    /// working tree is left untouched.
    nonisolated static func mergeBranches(repo: String, source: String, into target: String) -> Outcome {
        guard !source.isEmpty, !target.isEmpty else {
            return Outcome(ok: false, message: "Choose a source and target branch.")
        }
        guard source != target else {
            return Outcome(ok: false, message: "Source and target branches must differ.")
        }
        let original = currentBranch(repo: repo)
        let willSwitch = target != original
        if willSwitch {
            if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "checkout", target], timeout: 30) {
                return Outcome(ok: false, message: "Checkout \(target) failed: \(summarize(e.description))")
            }
        }
        let count = commitsAhead(repo: repo, source: source) ?? 0
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "merge", "--no-edit", source], timeout: 60) {
            _ = WorktreeManager.runGit(["-C", repo, "merge", "--abort"], timeout: 15)
            if willSwitch, !original.isEmpty {
                _ = WorktreeManager.runGit(["-C", repo, "checkout", original], timeout: 30)
            }
            return Outcome(ok: false, message:
                "Merge aborted — \(source) conflicts with \(target); the working tree is untouched. \(summarize(e.description))")
        }
        let sha = git(["-C", repo, "--no-optional-locks", "rev-parse", "--short", "HEAD"], timeout: 3) ?? "?"
        var message = "Merged \(count) commit\(count == 1 ? "" : "s") from \(source) into \(target) (\(sha))"
        if willSwitch { message += " — switched to \(target)" }
        return Outcome(ok: true, message: message)
    }

    /// Merge with the conflict guard-rail: any non-zero exit gets a
    /// `merge --abort` so the tree never sits mid-conflict from this view.
    nonisolated static func merge(repo: String, into branch: String, source: String) -> Outcome {
        mergeBranches(repo: repo, source: source, into: branch)
    }

    nonisolated static func commitsAhead(repo: String, source: String) -> Int? {
        git(["-C", repo, "--no-optional-locks", "rev-list", "--count", "HEAD..\(source)"], timeout: 5)
            .flatMap(Int.init)
    }

    private nonisolated static func git(_ args: [String], timeout: TimeInterval) -> String? {
        guard case .success(let out) = WorktreeManager.runGit(args, timeout: timeout) else { return nil }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func currentBranch(repo: String) -> String {
        git(["-C", repo, "--no-optional-locks", "rev-parse", "--abbrev-ref", "HEAD"], timeout: 3) ?? ""
    }

    private nonisolated static func shortSHA(repo: String, sha: String) -> String {
        git(["-C", repo, "--no-optional-locks", "rev-parse", "--short", sha], timeout: 3)
            ?? (sha.count > 7 ? String(sha.prefix(7)) : sha)
    }

    private nonisolated static func untrackedLineCount(repo: String, path: String) -> Int {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: repo).appendingPathComponent(path)),
              data.count <= 512 * 1024,
              let text = String(data: data, encoding: .utf8)
        else { return 0 }
        return text.split(separator: "\n", omittingEmptySubsequences: false).count
    }
}
