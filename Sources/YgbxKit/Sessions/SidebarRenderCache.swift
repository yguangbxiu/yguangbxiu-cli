import Foundation

/// Result of the off-main linked-worktree probe for one
/// `(workspace, session.gitStatus.repoRoot)` pair. `rootIsDistinct` mirrors
/// the old synchronous guard: a repo root that canonicalizes to the
/// workspace's own root is never a "task cd'd into another worktree".
struct LinkedWorktreeProbe: Equatable, Sendable {
    let linked: WorktreeDiskProbe.LinkedWorktree?
    let rootIsDistinct: Bool
}

/// Memo for one workspace's DSH history projection (P0-3). Reused while the
/// shared scan generation, the open-conversation set, the archived ids and
/// the workspace's canonical root paths all stay the same.
struct DshProjectionMemo {
    let recordsGeneration: Int
    let open: Set<String>
    let archived: Set<String>
    let roots: [String]
    let result: [AgentSessionRecord]
}

/// Off-main disk facts the sidebar's render path needs (P0-2). Views read the
/// synchronous answer; a miss schedules a detached probe and returns the
/// neutral value until the probe lands — the observable write then re-renders
/// the row. No view body touches the filesystem itself any more.
@MainActor
extension WorkspaceStore {
    /// How long an off-main disk probe answer stays authoritative. After it
    /// expires the stale value is still shown while a fresh probe runs, so a
    /// runtime `git init` / external `git worktree remove` converges within
    /// one TTL without a restart and without flicker.
    nonisolated static let probeTTL: TimeInterval = 30

    // MARK: - 创建 worktree 的可用性 (canCreateWorktree)

    /// Whether `workspace` can offer 创建 worktree: a top-level folder whose
    /// root sits inside a git repository (`GitWatcher.findGitDir`). Probed
    /// off-main and cached per folder path; a miss answers false until the
    /// probe lands. Replaces the per-render `findGitDir` walk that stat-ed
    /// and read the ancestor chain inside the view body.
    func canCreateWorktree(for workspace: Workspace) -> Bool {
        guard workspace.worktreeParentId == nil else { return false }
        let key = workspace.rootDirectory.standardizedFileURL.path
        if let known = gitRepoAvailability[key] {
            if Self.isProbeFresh(gitRepoAvailabilityAt[key]) { return known }
            scheduleGitRepoProbe(key: key, root: workspace.rootDirectory)
            return known
        }
        scheduleGitRepoProbe(key: key, root: workspace.rootDirectory)
        return false
    }

    /// Missing timestamp (legacy / first write) counts as fresh only if no
    /// value exists; a present value with no timestamp is treated as stale.
    nonisolated static func isProbeFresh(_ at: Date?, now: Date = Date()) -> Bool {
        guard let at else { return false }
        return now.timeIntervalSince(at) < probeTTL
    }

    private func scheduleGitRepoProbe(key: String, root: URL) {
        guard !gitRepoProbeInFlight.contains(key) else { return }
        gitRepoProbeInFlight.insert(key)
        Task { @MainActor [weak self] in
            let hasRepo = await Task.detached(priority: .utility) {
                GitWatcher.findGitDir(near: root) != nil
            }.value
            guard let self else { return }
            self.gitRepoProbeInFlight.remove(key)
            self.gitRepoAvailabilityAt[key] = Date()
            if self.gitRepoAvailability[key] != hasRepo {
                self.gitRepoAvailability[key] = hasRepo
            }
        }
    }

    // MARK: - 任务行的工作区详情 (worktreeDetail)

    /// Worktree detail for one task row: the workspace's own worktree when
    /// it is one, otherwise a linked worktree the task's shell `cd`-ed into
    /// (git's own toplevel for that tab, confirmed by the on-disk shape).
    /// Same answer as the old synchronous `Workspace.worktreeDetail(for:)`,
    /// but the disk probe (symlink resolution + `.git` pointer read) runs
    /// off-main and is cached per `(workspace, repoRoot)`; a miss returns nil
    /// until the probe lands.
    func worktreeDetail(for session: Session, in workspace: Workspace) -> SidebarWorktreeDetail? {
        if let detail = workspace.sidebarWorktreeDetail { return detail }
        guard let repoRoot = session.gitStatus.repoRoot, !repoRoot.isEmpty else { return nil }
        let key = "\(workspace.id.uuidString)|\(repoRoot)"
        guard let probe = linkedWorktreeProbes[key] else {
            scheduleLinkedWorktreeProbe(
                key: key,
                repoRoot: repoRoot,
                workspaceRoot: workspace.rootDirectory
            )
            return nil
        }
        if !Self.isProbeFresh(linkedWorktreeProbeAt[key]) {
            // Stale answer: kick a refresh but keep showing it until it lands.
            scheduleLinkedWorktreeProbe(
                key: key,
                repoRoot: repoRoot,
                workspaceRoot: workspace.rootDirectory
            )
        }
        guard probe.rootIsDistinct, let linked = probe.linked else { return nil }
        let branch = session.gitStatus.branch ?? linked.branch ?? ""
        return SidebarWorktreeDetail(branch: branch, path: linked.root.path)
    }

    private func scheduleLinkedWorktreeProbe(key: String, repoRoot: String, workspaceRoot: URL) {
        guard !linkedWorktreeProbeInFlight.contains(key) else { return }
        linkedWorktreeProbeInFlight.insert(key)
        Task { @MainActor [weak self] in
            let probe = await Task.detached(priority: .utility) {
                let rootURL = URL(fileURLWithPath: repoRoot).standardizedFileURL
                let distinct = canonicalDiskPath(rootURL).path != canonicalDiskPath(workspaceRoot).path
                let linked = distinct ? WorktreeDiskProbe.linkedWorktree(near: rootURL) : nil
                return LinkedWorktreeProbe(linked: linked, rootIsDistinct: distinct)
            }.value
            guard let self else { return }
            self.linkedWorktreeProbeInFlight.remove(key)
            self.linkedWorktreeProbeAt[key] = Date()
            if self.linkedWorktreeProbes[key] != probe {
                self.linkedWorktreeProbes[key] = probe
            }
        }
    }
}
