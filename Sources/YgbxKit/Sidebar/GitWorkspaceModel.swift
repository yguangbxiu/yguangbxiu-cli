import Foundation

/// Pure data, parsing and git orchestration behind `GitWorkspaceView`.
/// Everything is nonisolated so the parsers unit-test without a view and the
/// runners can be called from detached tasks. All subprocess work goes
/// through `WorktreeManager.runGit` (blocking, stderr-preserving) — callers
/// must already be off the main actor.
enum GitWorkspaceModel {
    struct ChangedFile: Equatable, Sendable {
        /// Display class: M / A / D / ? (untracked) / R / U — the prototype's
        /// `.fs` colour buckets (M amber, A mint, D red, rest muted).
        var code: Character
        var path: String
    }

    struct BranchEntry: Equatable, Sendable {
        var name: String
        var isCurrent: Bool
        var upstream: String?
        /// `%(committerdate:relative)` — "2 hours ago".
        var lastActivity: String
        var shortSHA: String
    }

    struct Snapshot: Equatable, Sendable {
        var branch: String = ""
        var repoPath: String = ""
        var files: [ChangedFile] = []
        var ahead: Int = 0
        var behind: Int = 0
        var hasUpstream: Bool = false
        var branches: [BranchEntry] = []
        /// Non-nil when the directory is not a usable git repo.
        var error: String? = nil

        var dirty: Int { files.count }
    }

    struct Outcome: Equatable, Sendable {
        var ok: Bool
        var message: String
        /// True when a commit landed even though a follow-up step (push) failed —
        /// the host must still clear the message / selection and reload.
        var committed: Bool = false
    }

    struct GitViewState: Equatable, Sendable {
        var snapshot: Snapshot
        var changes: [GitChangeTree.Change]
    }

    /// `git branch --format` atoms, tab-separated. `%(HEAD)` prints `*` on
    /// the checked-out row; upstream is empty for branches that lack one.
    static let branchFormat =
        "%(refname:short)%09%(HEAD)%09%(upstream:short)%09%(committerdate:relative)%09%(objectname:short)"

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
            if xy == "??" {
                code = "?"
            } else {
                let x = xy.first ?? " "
                let y = xy.count > 1 ? xy[xy.index(after: xy.startIndex)] : " "
                if x == "R" || x == "C" || y == "R" || y == "C" {
                    if let arrow = path.range(of: " -> ") {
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
            files.append(ChangedFile(code: code, path: path))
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
            if xy == "??" {
                code = "?"
            } else {
                let x = xy.first ?? " "
                let y = xy.count > 1 ? xy[xy.index(after: xy.startIndex)] : " "
                if x == "R" || x == "C" || y == "R" || y == "C" {
                    code = "R"
                    // `-z` emits the original path as the next NUL token.
                    if index < tokens.count { index += 1 }
                } else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                    code = "U"
                } else {
                    code = x != " " ? x : y
                }
            }
            files.append(ChangedFile(code: code, path: path))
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
        return Snapshot(
            branch: branch,
            repoPath: top,
            files: parsePorcelain(statusOut),
            ahead: ab?.ahead ?? 0,
            behind: ab?.behind ?? 0,
            hasUpstream: ab != nil,
            branches: parseBranchFormat(branchOut)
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
                insertions: insertions, deletions: deletions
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
            let msg = summarize(e.description)
            if msg.localizedCaseInsensitiveContains("non-fast-forward") || msg.localizedCaseInsensitiveContains("rejected") {
                return Outcome(ok: false, message: "Push rejected (non-fast-forward): \(msg) — update first.")
            }
            return Outcome(ok: false, message: "Push failed: \(msg)")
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
            return Outcome(ok: false, message: "\(head); \(pushed.message)", committed: true)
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

    nonisolated static func createBranch(repo: String, name: String, stash: Bool) -> Outcome {
        if stash,
           case .failure(let e) = WorktreeManager.runGit(
               ["-C", repo, "stash", "push", "-u", "-m", "ygbx: create \(name)"],
               timeout: 30
           ) {
            return Outcome(ok: false, message: "Stash failed: \(summarize(e.description))")
        }
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "checkout", "-b", name], timeout: 30) {
            return Outcome(ok: false, message: "Create branch failed: \(summarize(e.description))")
        }
        return Outcome(ok: true, message: "Created and switched to \(name)")
    }

    /// Merge with the conflict guard-rail: any non-zero exit gets a
    /// `merge --abort` so the tree never sits mid-conflict from this view.
    nonisolated static func merge(repo: String, into branch: String, source: String) -> Outcome {
        let count = commitsAhead(repo: repo, source: source) ?? 0
        if case .failure(let e) = WorktreeManager.runGit(["-C", repo, "merge", "--no-edit", source], timeout: 60) {
            _ = WorktreeManager.runGit(["-C", repo, "merge", "--abort"], timeout: 15)
            return Outcome(ok: false, message:
                "Merge aborted — \(source) conflicts with \(branch); the working tree is untouched. \(summarize(e.description))")
        }
        let sha = git(["-C", repo, "--no-optional-locks", "rev-parse", "--short", "HEAD"], timeout: 3) ?? "?"
        return Outcome(ok: true, message: "Merged \(count) commit\(count == 1 ? "" : "s") from \(source) into \(branch) (\(sha))")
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

    private nonisolated static func untrackedLineCount(repo: String, path: String) -> Int {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: repo).appendingPathComponent(path)),
              data.count <= 512 * 1024,
              let text = String(data: data, encoding: .utf8)
        else { return 0 }
        return text.split(separator: "\n", omittingEmptySubsequences: false).count
    }
}
