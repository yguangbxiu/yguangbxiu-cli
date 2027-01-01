import Foundation
import Observation

/// Owns a store's git-status pipeline (S-5 阶段 2): the shared
/// `GitStatusFetcher`, the per-gitdir `GitWatcher` hub (fan-in + subscriber
/// tracking), the per-session cwd → gitdir cache, the file-tree diff
/// piggyback, and the sidebar's off-main disk-probe caches
/// (`gitRepoAvailability` / `linkedWorktreeProbes`, TTL 30s).
///
/// Extracted from `WorkspaceStore`; the store keeps the entry points
/// (`refreshGitStatus`, `updateGitWatch`, `refreshFileTreeGitDiff`,
/// `applyDiffSnapshot`, `canCreateWorktree`, `worktreeDetail`, …) as thin
/// forwarding methods and owns the write-back into `Session`/`Workspace`
/// (`syncWorktreeBranch`).
///
/// `@Observable` on purpose: views read the probe caches through the store's
/// forwarders during body evaluation, and the probe completion must still
/// invalidate them (P0-2's re-render contract).
@MainActor
@Observable
final class GitStatusCoordinator {
    /// Set once by the owning store right after construction. Weak: the store
    /// owns this coordinator, so the reference must not form a cycle.
    @ObservationIgnored private weak var store: WorkspaceStore?

    @ObservationIgnored private let gitStatusFetcher = GitStatusFetcher()

    // MARK: - 侧栏渲染路径的磁盘探测缓存 (P0-2 / P0-3)

    /// folder root path → "root sits inside a git repo". Probed off-main;
    /// see `canCreateWorktree(for:)`.
    var gitRepoAvailability: [String: Bool] = [:]
    /// When each `gitRepoAvailability` answer was probed — entries older than
    /// `probeTTL` are re-probed (so a runtime `git init` / removed `.git`
    /// shows up without a restart).
    @ObservationIgnored var gitRepoAvailabilityAt: [String: Date] = [:]
    @ObservationIgnored var gitRepoProbeInFlight: Set<String> = []
    /// "workspace.id|repoRoot" → linked-worktree probe. See
    /// `worktreeDetail(for:in:)`.
    var linkedWorktreeProbes: [String: LinkedWorktreeProbe] = [:]
    /// When each `linkedWorktreeProbes` answer was probed (TTL refresh).
    @ObservationIgnored var linkedWorktreeProbeAt: [String: Date] = [:]
    @ObservationIgnored var linkedWorktreeProbeInFlight: Set<String> = []

    /// How long an off-main disk probe answer stays authoritative. After it
    /// expires the stale value is still shown while a fresh probe runs, so a
    /// runtime `git init` / external `git worktree remove` converges within
    /// one TTL without a restart and without flicker.
    nonisolated static let probeTTL: TimeInterval = 30

    /// Missing timestamp (legacy / first write) counts as fresh only if no
    /// value exists; a present value with no timestamp is treated as stale.
    nonisolated static func isProbeFresh(_ at: Date?, now: Date = Date()) -> Bool {
        guard let at else { return false }
        return now.timeIntervalSince(at) < probeTTL
    }

    func attach(store: WorkspaceStore) {
        self.store = store
    }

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

    // MARK: - Git status refresh

    func refreshGitStatus(for session: Session) {
        guard let store else { return }
        // Off screen nothing paints the result; `setOnScreen(true)` refetches.
        guard store.isOnScreen else { return }
        if let gitDir = sessionGitWatch[session.id]?.gitDir,
           gitWatches[gitDir]?.subscribers.contains(session.id) == true {
            scheduleGitStatusRefresh(for: gitDir)
        } else {
            gitStatusFetcher.fetch(id: session.id.uuidString, cwd: session.currentDirectory) { [weak self, weak session] status in
                guard let session, session.gitStatus != status else { return }
                session.gitStatus = status
                self?.store?.syncWorktreeBranch(for: session, status: status)
            }
        }
        // Piggyback the file tree's per-file diff on the SAME triggers that
        // refresh the status bar (spawn / every prompt / command finished /
        // GitWatcher) — single chokepoint, so the tree's +/− badges and the
        // status bar's totals can never drift.
        refreshFileTreeGitDiff(ifVisibleFor: [session.id])
    }

    // MARK: - File tree diff piggyback

    /// Stable dedup key for the tree's diff fetch: the tree is a per-store
    /// singleton, so a NEWER fetch must invalidate ANY older in-flight one —
    /// keying by workspace id would let a slow pre-switch fetch land after
    /// the new workspace's fresh result and blank its badges for a beat.
    @ObservationIgnored private let fileTreeDiffFetchKey = "file-tree"

    /// Piggyback gate shared by every status-refresh path: refresh the
    /// tree's diff only while it is showing AND one of the event's sessions
    /// can be on screen (in the active workspace's pane tree).
    /// `refreshFileTreeGitDiff()` stays callable directly for the tree's
    /// own mount/root-change hooks.
    private func refreshFileTreeGitDiff(ifVisibleFor ids: some Sequence<UUID>) {
        guard let store else { return }
        guard store.fileTree.isShowing, let activeRoot = store.active?.root,
              ids.contains(where: { activeRoot.pane(containingSessionId: $0) != nil }) else { return }
        refreshFileTreeGitDiff()
    }

    /// Fetches per-file `+/−` counts for the file tree's current root and
    /// pushes them into the model. Also called by `FileTreeView` on mount
    /// and root change (the chokepoint above can't see those). Gated on the
    /// model's own mounted predicate — zero git cost while the tree isn't
    /// on screen (workspaces mode, hidden sidebar).
    func refreshFileTreeGitDiff() {
        guard let store else { return }
        guard store.fileTree.isShowing, let root = store.fileTree.rootURL else { return }
        gitStatusFetcher.fetchFileDiffs(id: fileTreeDiffFetchKey, cwd: root) { [weak self] diffs in
            self?.store?.fileTree.applyGitDiff(diffs)
        }
    }

    /// Diff pill's click-time refresh: the popover's numstat snapshot carries
    /// fresher totals than the last prompt-driven fetch, so fold them in
    /// through the same seams a fetch result uses — mark any in-flight fetch
    /// stale (a slower, older one must not overwrite this newer result) and
    /// re-run the file-tree badge piggyback so tree badges and pill totals
    /// can't drift (the M5.qqqq sums-by-construction invariant).
    func applyDiffSnapshot(_ diff: GitDiffSnapshot, for session: Session, cwdPath: String) {
        // Ignore a result whose world moved while git was in flight: the cwd
        // changed, or the snapshot's repo isn't the one the pill currently
        // shows (mid-`cd` across repos — the pill's branch/root still belong
        // to the old repo; let the in-flight prompt fetch land the coherent
        // new status instead of folding foreign totals into it).
        guard session.currentDirectory.path == cwdPath,
              session.gitStatus.repoRoot == diff.repoRoot else { return }
        var refreshed = session.gitStatus
        refreshed.filesChanged = diff.filesChanged
        refreshed.insertions = diff.insertions
        refreshed.deletions = diff.deletions
        if refreshed != session.gitStatus {
            // Shared broadcasts snapshot this lane and skip only this session
            // when the token moves; the other subscribers must still receive
            // the in-flight repo result.
            gitStatusFetcher.invalidateInFlight(id: session.id.uuidString)
            session.gitStatus = refreshed
        }
        // Outside the totals gate: the file-level distribution can change
        // while totals stay equal (revert a line here, add one there) — the
        // tree's badges must follow the popover's rows regardless. The
        // invalidate lifts the tree lane's 50ms coalescing window so this
        // edge-triggered refresh can never be stood in for by an older poll.
        gitStatusFetcher.invalidateInFlight(id: fileTreeDiffFetchKey)
        refreshFileTreeGitDiff(ifVisibleFor: [session.id])
    }

    // MARK: - Git watcher hub

    /// One watcher per session — refreshes git status when `.git/HEAD` or
    /// `.git/index` changes from any source (agent subprocess, external
    /// terminal, file-level git ops). The OSC 7 / OSC 133 paths only see
    /// the outer shell, so an agent running its own subprocess shell never
    /// trips them; the filesystem layer catches everyone.
    ///
    /// One watcher per RESOLVED gitdir, shared by every session whose cwd
    /// lives in that repo. `findGitDir` resolves a worktree's `.git` pointer
    /// file to its own `.git/worktrees/<name>/`, so two worktrees of one
    /// repo never share an entry — their HEAD/index events can't cross-
    /// pollinate. Replaces per-session watchers: ten same-repo tabs used to
    /// mean ten fd pairs and, on one commit, ten independent debounces each
    /// forking its own git pair (fork storm + GCD worker pileup).
    /// Reference type on purpose: subscriber mutation is in-place, and the
    /// watcher + subscriber set live and die together under one key.
    private final class GitWatch {
        let watcher: GitWatcher
        var subscribers: Set<UUID> = []
        /// Prompt/spawn bursts from same-repo tabs collapse into one shared
        /// status fetch. The watcher already debounces disk events; this task
        /// covers UI-originated triggers that otherwise arrive per session.
        var pendingStatusRefresh: Task<Void, Never>?
        init(watcher: GitWatcher) { self.watcher = watcher }
    }
    @ObservationIgnored private var gitWatches: [String: GitWatch] = [:]
    /// Slightly wider than GitStatusFetcher's 50ms same-lane coalescing
    /// window: a trigger arriving just after dispatch gets a guaranteed
    /// follow-up fetch instead of being swallowed by the previous batch.
    @ObservationIgnored private static let sharedGitRefreshDelay = Duration.milliseconds(60)
    /// Per-session (cwd → resolved gitdir) cache so the per-prompt hub call
    /// skips the findGitDir directory walk while the cwd is unchanged.
    @ObservationIgnored private var sessionGitWatch: [UUID: (cwdPath: String, gitDir: String?)] = [:]

    /// (Re)subscribes a session to the shared watcher for its cwd's gitdir.
    /// Runs on every prompt — that per-prompt retry is what attaches a
    /// watcher once a repo appears in place — but the common unchanged-cwd
    /// prompt costs two dictionary hits and no filesystem walk.
    func updateGitWatch(for session: Session) {
        let cwdPath = session.currentDirectory.path
        let cached = sessionGitWatch[session.id]
        if let cached, cached.cwdPath == cwdPath, let gitDir = cached.gitDir {
            // Same repo as last prompt: just confirm the shared watcher
            // still holds live kqueue fds (gitdir deleted then recreated) —
            // the per-prompt retry the old per-session watch() provided. A
            // cached "not a repo" falls through and re-probes instead: the
            // git-init-in-place attach path.
            if let watcher = gitWatches[gitDir]?.watcher, !watcher.isAttached {
                watcher.watch(cwd: session.currentDirectory)
            }
            return
        }
        let resolved = GitWatcher.findGitDir(near: session.currentDirectory)
        let gitDir = resolved?.path
        sessionGitWatch[session.id] = (cwdPath, gitDir)
        // A cd WITHIN the same repo keeps the subscription (and the fds) —
        // the old per-session watcher tore down + reopened both fds here.
        guard cached?.gitDir != gitDir else { return }
        if let previous = cached?.gitDir {
            unsubscribeGitWatch(sessionId: session.id, from: previous)
        }
        if let gitDir, let resolved {
            // A direct non-repo fetch may still be in flight from the old
            // cwd. Moving onto the shared repo lane must make that result
            // stale, otherwise a late EMPTY status can erase the repo state.
            gitStatusFetcher.invalidateInFlight(id: session.id.uuidString)
            subscribeGitWatch(session: session, to: gitDir, resolvedGitDir: resolved)
        }
    }

    private func subscribeGitWatch(session: Session, to gitDir: String, resolvedGitDir: URL) {
        let entry: GitWatch
        if let existing = gitWatches[gitDir] {
            entry = existing
        } else {
            let watcher = GitWatcher { [weak self] in
                self?.scheduleGitStatusRefresh(for: gitDir)
            }
            watcher.watch(cwd: session.currentDirectory, resolvedGitDir: resolvedGitDir)
            entry = GitWatch(watcher: watcher)
            gitWatches[gitDir] = entry
        }
        entry.subscribers.insert(session.id)
    }

    private func unsubscribeGitWatch(sessionId: UUID, from gitDir: String) {
        guard let entry = gitWatches[gitDir] else { return }
        entry.subscribers.remove(sessionId)
        if entry.subscribers.isEmpty {
            let removed = gitWatches.removeValue(forKey: gitDir)
            removed?.pendingStatusRefresh?.cancel()
            removed?.watcher.cancel()
        }
    }

    /// Test-only probe: the shared-watcher invariants (one watcher per
    /// gitdir, subscriber counting) have no UI-observable surface.
    var gitWatchHubStats: (watchers: Int, subscriptions: Int) {
        (gitWatches.count, gitWatches.values.reduce(0) { $0 + $1.subscribers.count })
    }

    /// Test-only probe for the number of actual status fetch batches (after
    /// both the shared-repo fan-in and fetcher's same-lane coalescing).
    var gitStatusDispatchCount: Int { gitStatusFetcher.statusDispatchCount }

    /// Test-only probe for the two freshness lanes touched by a click-time
    /// diff snapshot. The session lane must advance; the shared lane must not.
    func gitStatusLaneTokens(for session: Session) -> (session: Int, shared: Int?) {
        let sessionToken = gitStatusFetcher.currentToken(id: session.id.uuidString)
        let sharedToken = sessionGitWatch[session.id]?.gitDir.map {
            gitStatusFetcher.currentToken(id: $0)
        }
        return (sessionToken, sharedToken)
    }

    /// Close-site teardown: drops the session's subscription, and the shared
    /// watcher with it when this was the last subscriber.
    func removeGitWatch(sessionId: UUID) {
        guard let gitDir = sessionGitWatch.removeValue(forKey: sessionId)?.gitDir else { return }
        unsubscribeGitWatch(sessionId: sessionId, from: gitDir)
    }

    /// Store teardown: cancel every pending shared refresh and close the
    /// kqueue fds, then forget all subscriptions and per-session caches.
    func cancelAll() {
        for entry in gitWatches.values {
            entry.pendingStatusRefresh?.cancel()
            entry.watcher.cancel()
        }
        gitWatches.removeAll()
        sessionGitWatch.removeAll()
    }

    /// Collects prompt/spawn/watcher triggers for one gitdir. Keeping the
    /// pending task on the shared entry makes fan-in explicit: N tabs can
    /// request refresh independently while only one batch reaches git.
    private func scheduleGitStatusRefresh(for gitDir: String) {
        guard let entry = gitWatches[gitDir], entry.pendingStatusRefresh == nil else { return }
        entry.pendingStatusRefresh = Task { @MainActor [weak self, weak entry] in
            try? await Task.sleep(for: Self.sharedGitRefreshDelay)
            guard !Task.isCancelled, let self, let entry,
                  self.gitWatches[gitDir] === entry else { return }
            entry.pendingStatusRefresh = nil
            self.performSharedGitStatusRefresh(gitDir)
        }
    }

    /// Shared-watcher fan-out. ONE git run per repo event/prompt burst, its result
    /// broadcast to every subscribed session — same gitdir means same HEAD
    /// and same working tree, so their statuses are identical by
    /// construction. This is what turns "ten tabs on one repo, one commit"
    /// from ten fetches (twenty forks) into one fetch. The gitdir path
    /// doubles as the fetch lane key. Every new trigger waits 60ms after the
    /// prior dispatch, beyond the fetcher's 50ms coalescing window, so a
    /// genuinely later burst cannot be swallowed by the previous batch.
    private func performSharedGitStatusRefresh(_ gitDir: String) {
        guard let store else { return }
        // GitWatcher-driven path; the prompt-driven one is gated in
        // `refreshGitStatus`. Off screen nothing paints the result.
        guard let entry = gitWatches[gitDir], store.isOnScreen else { return }
        var anchor: Session?
        for id in entry.subscribers {
            guard let session = store.findSession(id: id) else { continue }
            // Skip sessions whose cwd was deleted under them (shell still
            // parked there): `git -C <gone>` fails and would broadcast an
            // EMPTY status over every healthy tab. Their own prompt fetch
            // reports the empty state where it belongs (Codex review P2).
            if isDirectory(session.currentDirectory) { anchor = session; break }
        }
        guard let anchor else { return }
        // Snapshot each subscriber's own lane at dispatch: a newer
        // out-of-band result (the click-time diff snapshot) advances that
        // lane, and this shared older result must not overwrite it.
        let laneStamps = Dictionary(uniqueKeysWithValues: entry.subscribers.map { id in
            (id, gitStatusFetcher.currentToken(id: id.uuidString))
        })
        gitStatusFetcher.fetch(id: gitDir, cwd: anchor.currentDirectory) { [weak self] status in
            // Re-read the subscriber set at completion (sessions that closed
            // mid-fetch drop out), then broadcast in ONE pane-tree pass
            // instead of a per-id tree search.
            guard let self, let store = self.store,
                  let ids = self.gitWatches[gitDir]?.subscribers else { return }
            for workspace in store.workspaces {
                for pane in workspace.root.allPanes {
                    for tab in pane.tabs where ids.contains(tab.id) && tab.gitStatus != status {
                        if let stamp = laneStamps[tab.id],
                           self.gitStatusFetcher.currentToken(id: tab.id.uuidString) != stamp {
                            continue
                        }
                        tab.gitStatus = status
                        store.syncWorktreeBranch(for: tab, status: status)
                    }
                }
            }
        }
        refreshFileTreeGitDiff(ifVisibleFor: entry.subscribers)
    }
}
