import Foundation

@MainActor
@Observable
final class Workspace: Identifiable {
    let id: UUID
    /// Project root. New tabs spawn here; the active pane's active tab's OSC 7
    /// reports keep this in sync — `cd` in any visible terminal updates the
    /// workspace, the next new pane / tab inherits the latest path.
    var workingDirectory: URL
    /// The folder this project was opened at, pinned at creation.
    ///
    /// Distinct from `workingDirectory`, which follows the active tab's `cd`:
    /// after a shell wanders into `src/`, `workingDirectory` no longer answers
    /// "is this folder already open?" — and that is exactly the question
    /// `WorkspaceStore.addWorkspace` asks before minting a second row for the
    /// same directory.
    var rootDirectory: URL

    /// Single split tree per workspace. Always non-nil; a fresh workspace
    /// holds one Pane with one Session.
    var root: PaneNode
    /// Currently focused leaf-pane id. Splits/closes update this so cwd
    /// tracking and ⌘D act on what the user is looking at.
    var activePaneId: UUID?
    /// When non-nil, `PaneTreeView` renders only this pane and hides the
    /// rest of the split tree (pane zoom). Runtime-only — never persisted,
    /// so a ygbx relaunch never strands the user in zoom. `closePane` /
    /// `splitPane` clear this automatically when the zoomed pane changes
    /// shape.
    var zoomedPaneId: UUID?

    /// Is `paneId` the currently zoomed pane?
    func isZoomed(_ paneId: UUID) -> Bool { zoomedPaneId == paneId }

    /// True when ⌘⇧E / the zoom button has something to do — either there
    /// are multiple panes to choose between, or the workspace is already
    /// zoomed (so toggling un-zooms).
    var canZoom: Bool { root.hasMultiplePanes || zoomedPaneId != nil }
    /// Empty / whitespace input via `renameWorkspace` clears this back to
    /// `nil` so the sidebar label resumes tracking the cwd.
    var customTitle: String? = nil

    /// Set by `SidebarView` once it has brought this workspace's row into the
    /// view hierarchy (the ⌘⇧R flow, parked on
    /// `WorkspaceStore.pendingRenameWorkspace`). The row's `SidebarWorkspaceRow`
    /// observes it — onChange while already mounted, onAppear for a row that
    /// just mounted after the sidebar expanded/scrolled to it — opens its
    /// rename popover, and resets the flag. Runtime-only.
    var renameRequested = false

    /// When non-nil, this workspace is a git worktree whose source workspace
    /// has this id. Sidebar groups worktrees under their source via a
    /// disclosure triangle. Set at creation and never changes for the
    /// workspace's lifetime — re-parenting a worktree is not a supported op.
    var worktreeParentId: UUID? = nil
    /// Branch the worktree was created on, shown next to its sidebar row.
    /// Captured at creation; the pane status bar still owns the live branch
    /// readout if the user checks out something else inside the worktree.
    var worktreeBranch: String? = nil
    /// Ground-truth worktree state read from disk for a workspace ygbx did
    /// NOT create through its own worktree flow — the folder was opened (or
    /// restored) as a plain project while `git worktree add` had already made
    /// it a linked worktree. Populated by the subprocess-free
    /// `WorktreeDiskProbe.linkedWorktree`, once off-main at open/restore and
    /// again on row hover; nil means "probe says this is not a worktree".
    /// Runtime-only: never persisted, re-probed on the next launch, so a
    /// `git worktree remove` outside the app self-heals.
    ///
    /// Deliberately separate from `worktreeParentId`: the parent link is what
    /// arms the sidebar grouping and the close-cascades-into-removal flows,
    /// and a folder discovered as a worktree on its own keeps plain-project
    /// close semantics — only the truth of the mark (and its tooltip) uses
    /// this.
    var detectedWorktree: WorktreeDiskProbe.LinkedWorktree? = nil
    /// Disk root of this worktree, captured at creation. Distinct from
    /// `workingDirectory` because the latter follows OSC 7 cwd reports —
    /// `cd ~/Downloads` inside a worktree tab drifts `workingDirectory`
    /// off the worktree, but `worktreePath` stays pinned to the directory
    /// `git worktree add` produced. The close / reconcile paths must use
    /// this, not `workingDirectory`, so `git worktree remove` doesn't
    /// target the wrong path.
    var worktreePath: URL? = nil

    /// SSH destination this workspace connects to (`user@host` or bare
    /// `host`). Non-nil marks an SSH workspace: every new plain-terminal tab
    /// auto-connects there, and agent tabs launch their agent on the remote
    /// through the ygbx-cli-ssh wrapper. Set at creation, persisted, and never
    /// mutated afterwards — a remote project stays one cohesive workspace
    /// instead of each new tab dropping back to the local machine.
    var sshRemoteHost: String? = nil

    /// User-assigned marker drawn as a stripe down the row's leading edge, in
    /// both sidebar modes. Nil for every workspace until the user sets one from
    /// the row's right-click menu — the value of a marker here comes from most
    /// rows *not* having one, so nothing assigns these automatically. A named
    /// tag also adds a `#name` line to the row's tooltip. Persisted as a hex
    /// string plus an optional name; a malformed colour falls back to gray
    /// rather than failing the restore.
    var tag: WorkspaceTag? = nil

    /// User pinned this project into the sidebar's 已置顶 group. Pinning is
    /// the only thing that lifts a row across the group boundary; the manual
    /// order decided in `WorkspaceStore.moveWorkspace` still orders rows
    /// *inside* each group, so unpinning drops the project back where it was.
    /// Persisted as an optional flag (absent = not pinned).
    var isPinned: Bool = false

    /// When the project was opened. Persisted so 创建顺序 is stable; a
    /// restored project keeps the day it was first opened, not the launch day.
    var createdAt: Date

    /// Tasks archived out of this project's pages, oldest first (the sidebar
    /// sorts newest-first for display). A record outlives its session: the
    /// block is collapsed and its PTY terminated, so this is the only place
    /// the conversation id can wait for a `--resume`. Persisted on the
    /// workspace rather than the pane tree because a collapsed pane has no
    /// tab left to carry it.
    var archivedTasks: [ArchivedTask] = []

    /// Single source of truth for "where the worktree actually lives on
    /// disk." For worktree workspaces `worktreePath` wins (pinned at
    /// create time); upgraded state.json files written before the field
    /// existed fall through to `workingDirectory` and behave as before.
    /// Use this everywhere `git worktree remove` / `reconcile` /
    /// confirm-sheet subtitle needs the disk root.
    var diskPath: URL { worktreePath ?? workingDirectory }

    /// True when closing this workspace's one remaining tab would cascade
    /// into worktree removal (`closeTab` reroutes to the workspace-removal
    /// confirm sheet instead of closing the tab). One predicate for the
    /// store's reroute AND the CLI's refusal — a drift between the two is
    /// either a refused closeable tab or a "closed" answer for a parked
    /// confirmation. (`closePane` has its own, DIFFERENT pane-level cascade
    /// condition; this models only the closeTab shape.)
    var closingLastTabCascadesIntoWorktreeRemoval: Bool {
        worktreeParentId != nil && hasSingleTab
    }

    var hasSingleTab: Bool {
        root.allPanes.count == 1 && root.allPanes.first?.tabs.count == 1
    }

    var title: String {
        if let custom = customTitle, !custom.isEmpty { return custom }
        // SSH workspaces are "about" their remote, not the local cwd the
        // connection happened to spawn from. (`normalizedSSHHost` gates every
        // write, so non-nil implies non-blank.) They mirror the active tab's
        // OSC title so the row shows the host the remote shell reports.
        if let host = sshRemoteHost {
            if let reported = activeSession?.terminalTitle, !reported.isEmpty { return reported }
            return host
        }
        // LOCAL workspaces do NOT mirror the tab title. An agent rewrites the
        // OSC title to its own conversation name ("模型功能优化建议"), and a
        // project row that follows it renames the folder out from under the
        // user — the folder is the folder. The conversation name still reaches
        // the user on the task row and the block header, which is where it
        // belongs.
        // Named after the folder the project was OPENED at, not after wherever
        // its shell has `cd`-ed to since. The drifting path is still what the
        // tab and the tooltip report; the project's own label is its root.
        if rootDirectory.path == homeDirectoryPath { return "Home" }
        let last = rootDirectory.lastPathComponent
        return last.isEmpty ? rootDirectory.path : last
    }

    /// Sidebar row hover text (issue #43): what this workspace is, who is
    /// running in it, and where it lives. The row is a single truncated line,
    /// so without it a hover can name a project but never the tab inside it —
    /// the whole gap when several workspaces share one agent's icon.
    ///
    /// Mirrors `SidebarWorkspaceRow.subtitleRow`'s branch → host → cwd
    /// precedence; keep the two in step. The branch and host lines carry a
    /// word prefix because the row's glyph badge — what makes a bare `main`
    /// read as a branch — has no equivalent inside a tooltip. A worktree keeps
    /// its path too: `subtitleRow` omits the path from the visible row
    /// *because* this tooltip carries it.
    ///
    /// `agents` is the caller's `sidebarReadout` array — deliberately the same
    /// snapshot that drew the icons and the `+N` badge in this render pass, so
    /// the tooltip always explains the badge actually on screen.
    ///
    /// `unseen` is the caller's already-computed `unseenResultCount`: walking
    /// the tree again here would be the fourth pass of one render.
    func sidebarTooltip(agents: [AgentTemplate], unseen: Int = 0) -> String {
        // The tooltip leads with the tab's reported title, not the project
        // name: the row's own label is the folder name, so this is the only
        // text that tells two projects running the same agent apart
        // (issue #43).
        var titleLine = singleLine(activeSession?.terminalTitle ?? title)
        var locationLines: [String] = []
        if let detail = sidebarWorktreeDetail {
            // Created and detected worktrees share the live detail: the
            // branch comes from the newest git status read when one matches
            // the worktree root, falling back to the stored/creation value.
            // Detached HEADs lose the branch line only.
            var lines: [String] = [detail.path]
            if !detail.branch.isEmpty {
                lines.insert("branch \(singleLine(detail.branch))", at: 0)
            }
            locationLines = lines
        } else if let host = sshRemoteHost {
            // An un-renamed SSH workspace whose remote reported no title is
            // already named after its host, so a location line would echo
            // line 1 — fold them together instead.
            if titleLine == host { titleLine = "ssh \(host)" } else { locationLines = ["ssh \(host)"] }
        } else {
            locationLines = [workingDirectory.path]
        }
        // Naming the agents only earns a line when the row shows a `+N` badge:
        // the badge says how many but never who.
        let agentLine = agents.count > 1
            ? [agents.map { singleLine($0.title) }.joined(separator: ", ")]
            : []
        // The stripe shows a tag's colour but can't show its name.
        let tagLine = tag?.hashLabel.map { [$0] } ?? []
        // The badge says how many results are waiting but never which task; on
        // a folded project no row can answer that, so the tooltip does.
        let unreadLine = unseen > 0
            ? [unseen == 1
                ? String(localized: "1 result to review", bundle: .ygbxResources)
                : String.localizedStringWithFormat(
                    String(localized: "%d results to review", bundle: .ygbxResources), unseen)]
            : []
        return ([titleLine] + tagLine + agentLine + unreadLine + locationLines).joined(separator: "\n")
    }

    /// Newest git status read for any tab in this workspace whose repository
    /// root covers `directory`. Prefers the active tab so the visible shell
    /// wins, then any sibling tab that reported the same repository. Matching
    /// on git's own `repoRoot` keeps a tab that `cd`-ed into a different repo
    /// from painting its branch/dirty count onto this workspace's row.
    func liveGitStatus(covering directory: URL) -> GitStatus? {
        var ordered: [Session] = []
        if let active = activeSession { ordered.append(active) }
        for pane in root.allPanes {
            for tab in pane.tabs where !ordered.contains(where: { $0.id == tab.id }) {
                ordered.append(tab)
            }
        }
        // Fast path: identical spelling — no symlink resolution (`canonicalDiskPath`
        // is a filesystem call, and this runs in row bodies). The canonical
        // pass below still handles `/tmp` vs `/private/tmp` style drift.
        let direct = directory.standardizedFileURL.path
        for session in ordered {
            guard let repoRoot = session.gitStatus.repoRoot, !repoRoot.isEmpty else { continue }
            let rootPath = URL(fileURLWithPath: repoRoot).standardizedFileURL.path
            if rootPath == direct || pathIsInside(direct, root: rootPath) {
                return session.gitStatus
            }
        }
        let target = canonicalDiskPath(directory).path
        for session in ordered {
            guard let repoRoot = session.gitStatus.repoRoot, !repoRoot.isEmpty else { continue }
            let rootPath = canonicalDiskPath(URL(fileURLWithPath: repoRoot)).path
            if rootPath == target || pathIsInside(target, root: rootPath) {
                return session.gitStatus
            }
        }
        return nil
    }

    var activePane: Pane? {
        if let id = activePaneId, let pane = root.pane(id: id) { return pane }
        return root.firstPane
    }

    var activeSession: Session? { activePane?.activeTab }

    /// Everything a project head row reads from the task tree, gathered in
    /// ONE walk (P2-2). The head used to call `sidebarReadout`,
    /// `unseenResultCount`, `taskRows.count` and `headerSummary(taskRows)`
    /// separately, so one redraw walked the pane tree four times.
    struct SidebarHeadStats {
        let agents: [AgentTemplate]
        let state: SessionActivityState
        let hasCommandFailure: Bool
        let runningCount: Int
        let attentionCount: Int
        let unseenCount: Int
        /// Live tabs in DFS order (every tab in the tree that is not
        /// archived) — the project head's session list for `headerSummary`.
        let sessions: [Session]
    }

    /// One tree walk for the project head row. The walk runs to completion
    /// (no short-circuit) so each field reflects the whole tree —
    /// short-circuiting on attention previously left `hasFailure` false when
    /// a sibling pane held a non-zero exit.
    var sidebarHeadStats: SidebarHeadStats {
        var seen: Set<String> = []
        var agents: [AgentTemplate] = []
        var state: SessionActivityState = .idle
        var hasFailure = false
        var running = 0
        var attention = 0
        var unseen = 0
        var sessions: [Session] = []
        walk(root) { pane in
            for tab in pane.tabs {
                let agent = tab.displayAgent
                if !agent.isShell, !seen.contains(agent.id) {
                    seen.insert(agent.id)
                    agents.append(agent)
                }
                if let exit = tab.lastCommandExit, exit != 0 { hasFailure = true }
                unseen += tab.unseenResultCount
                // `displayActivityState`: a shell tab running an unintegrated
                // CLI (dsh-tui) reports through the process probe, not hooks.
                switch tab.displayActivityState {
                case .attention:
                    state = .attention
                    attention += 1
                case .running:
                    running += 1
                    if state != .attention { state = .running }
                default:
                    break
                }
                if tab.archivedAt == nil { sessions.append(tab) }
            }
        } shouldStop: { false }
        return SidebarHeadStats(
            agents: agents,
            state: state,
            hasCommandFailure: hasFailure,
            runningCount: running,
            attentionCount: attention,
            unseenCount: unseen,
            sessions: sessions
        )
    }

    /// Distinct non-terminal agents and aggregated activity. Thin view over
    /// `sidebarHeadStats` so the fields keep their existing names.
    var sidebarReadout: (agents: [AgentTemplate], state: SessionActivityState, hasCommandFailure: Bool) {
        let stats = sidebarHeadStats
        return (stats.agents, stats.state, stats.hasCommandFailure)
    }

    var distinctAgents: [AgentTemplate] { sidebarReadout.agents }
    var activityState: SessionActivityState { sidebarReadout.state }
    /// True when any tab's last command exited non-zero. Sidebar uses this
    /// (with attention > failure > running > idle precedence) so a
    /// background-pane failure surfaces at the workspace level too.
    var hasCommandFailure: Bool { sidebarReadout.hasCommandFailure }

    /// How many live tasks in this project are executing right now. The project
    /// head draws it as a small blue live badge so a **collapsed** project still
    /// tells the user work is happening inside — the rows that would say so are
    /// folded away. Walks the whole tree, side tasks included.
    var runningTaskCount: Int { sidebarHeadStats.runningCount }

    /// How many results inside this folder the user has not looked at yet.
    /// Walks the whole tree — side tasks included, folded or not — because the
    /// project head is the one surface that survives a folded project: if the
    /// count only read visible rows, collapsing a folder would hide the very
    /// thing the badge exists to report.
    var unseenResultCount: Int { sidebarHeadStats.unseenCount }

    /// How many tasks inside this folder are **blocked on the user**: waiting
    /// for an answer, a choice, or an approval (`SessionActivityState.attention`).
    ///
    /// Separate from `unseenResultCount` because the two are different debts —
    /// "a result is waiting to be read" vs "this task cannot move until you
    /// answer" — but the folder head has to announce both: a collapsed folder
    /// whose only signal is a blocked task must not look idle.
    var attentionTaskCount: Int { sidebarHeadStats.attentionCount }

    private func walk(_ node: PaneNode, visit: (Pane) -> Void, shouldStop: () -> Bool) {
        switch node.content {
        case .pane(let p):
            visit(p)
        case .split(_, let a, let b, _):
            walk(a, visit: visit, shouldStop: shouldStop)
            if shouldStop() { return }
            walk(b, visit: visit, shouldStop: shouldStop)
        }
    }

    init(
        id: UUID = UUID(),
        workingDirectory: URL,
        root: PaneNode,
        rootDirectory: URL? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.workingDirectory = workingDirectory
        self.rootDirectory = rootDirectory ?? workingDirectory
        self.root = root
        self.createdAt = createdAt
        self.activePaneId = root.firstPane?.id
    }
}
