import Foundation

/// Discards working-tree changes safely: tracked paths restore from HEAD,
/// staged-new paths (and the new side of a rename) leave the index and go to
/// the Trash, untracked files go to the Trash. Kept separate from
/// `GitWorkspaceModel`'s git command orchestration so the pure plan and the
/// filesystem mutation stay easy to read and test on their own.
enum GitRollback {
    /// One working-tree change considered for rollback.
    struct RollbackItem: Equatable, Sendable {
        var path: String
        var code: Character
        var oldPath: String? = nil
    }

    /// How a set of working changes is undone: tracked paths restore from
    /// HEAD, staged-new paths (and the new side of a rename) leave the index
    /// and the Trash, untracked files go straight to the Trash (recoverable).
    struct RollbackPlan: Equatable, Sendable {
        var restoreTracked: [String] = []
        var unstageNew: [String] = []
        var trashUntracked: [String] = []
    }

    nonisolated static func rollbackPlan(items: [RollbackItem]) -> RollbackPlan {
        var plan = RollbackPlan()
        for item in items {
            switch item.code {
            case "?":
                plan.trashUntracked.append(item.path)
            case "A":
                plan.unstageNew.append(item.path)
            case "R":
                // A rename has two sides: put the original path back from
                // HEAD and remove the new path from the index / worktree.
                if let old = item.oldPath, !old.isEmpty, old != item.path {
                    plan.restoreTracked.append(old)
                    plan.unstageNew.append(item.path)
                } else {
                    plan.restoreTracked.append(item.path)
                }
            default:
                plan.restoreTracked.append(item.path)
            }
        }
        return plan
    }

    /// Repo-relative path that cannot escape the repository (`..`, absolute
    /// paths, empty segments). Substring ".." in a filename is allowed.
    private nonisolated static func isSafeRollbackPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.contains { $0.isEmpty || $0 == ".." || $0 == "." }
    }

    /// Discards the given working changes. Tracked files come back from HEAD;
    /// new/untracked files are moved to the Trash so the action stays
    /// recoverable. Per-path so one failure does not abort the rest.
    nonisolated static func rollbackChanges(repo: String, items: [RollbackItem]) -> GitWorkspaceModel.Outcome {
        guard !items.isEmpty else { return GitWorkspaceModel.Outcome(ok: false, message: "Nothing to roll back.") }
        let plan = rollbackPlan(items: items)
        var failures: [String] = []
        var rolledBack = 0
        for path in plan.restoreTracked {
            guard isSafeRollbackPath(path) else { failures.append("\(path): invalid path"); continue }
            if case .failure = WorktreeManager.runGit(
                ["-C", repo, "checkout", "HEAD", "--", path], timeout: 20
            ) {
                // HEAD may be unborn (fresh repo): fall back to the index.
                if case .failure(let fallback) = WorktreeManager.runGit(
                    ["-C", repo, "checkout", "--", path], timeout: 20
                ) {
                    failures.append("\(path): \(GitWorkspaceModel.summarize(fallback.description))")
                    continue
                }
            }
            rolledBack += 1
        }
        for path in plan.unstageNew {
            guard isSafeRollbackPath(path) else { failures.append("\(path): invalid path"); continue }
            if case .failure(let error) = WorktreeManager.runGit(
                ["-C", repo, "rm", "-f", "--cached", "--ignore-unmatch", "--", path], timeout: 20
            ) {
                failures.append("\(path): \(GitWorkspaceModel.summarize(error.description))")
                continue
            }
            if trashRepoFile(repo: repo, path: path) {
                rolledBack += 1
            } else {
                failures.append("\(path): could not move to Trash")
            }
        }
        for path in plan.trashUntracked {
            guard isSafeRollbackPath(path) else { failures.append("\(path): invalid path"); continue }
            if trashRepoFile(repo: repo, path: path) {
                rolledBack += 1
            } else {
                failures.append("\(path): could not move to Trash")
            }
        }
        if !failures.isEmpty {
            return GitWorkspaceModel.Outcome(ok: false, message: "Rollback failed: \(failures.joined(separator: "; "))")
        }
        return GitWorkspaceModel.Outcome(
            ok: true,
            message: "Rolled back \(rolledBack) file\(rolledBack == 1 ? "" : "s")."
        )
    }

    private nonisolated static func trashRepoFile(repo: String, path: String) -> Bool {
        let url = URL(fileURLWithPath: repo).appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }

}
