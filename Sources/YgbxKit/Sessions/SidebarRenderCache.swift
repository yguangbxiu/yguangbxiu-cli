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
///
/// The caches and probe scheduling moved to `GitStatusCoordinator` (S-5 阶段 2);
/// the store keeps these forwarders so views and tests stay on the same API.
@MainActor
extension WorkspaceStore {
    /// See `GitStatusCoordinator.probeTTL`.
    nonisolated static let probeTTL: TimeInterval = GitStatusCoordinator.probeTTL

    /// See `GitStatusCoordinator.isProbeFresh(_:now:)`.
    nonisolated static func isProbeFresh(_ at: Date?, now: Date = Date()) -> Bool {
        GitStatusCoordinator.isProbeFresh(at, now: now)
    }

    /// Whether `workspace` can offer 创建 worktree. Forwarded to
    /// `GitStatusCoordinator`.
    func canCreateWorktree(for workspace: Workspace) -> Bool {
        gitStatusCoordinator.canCreateWorktree(for: workspace)
    }

    /// Worktree detail for one task row. Forwarded to `GitStatusCoordinator`.
    func worktreeDetail(for session: Session, in workspace: Workspace) -> SidebarWorktreeDetail? {
        gitStatusCoordinator.worktreeDetail(for: session, in: workspace)
    }
}
