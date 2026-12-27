import AppKit
import SwiftUI

// MARK: - State + copy (testable without SwiftUI)

/// In-place guard-rail decisions for the Git view. Each one is rendered
/// directly underneath the action that triggered it, never as a bottom bar.
enum GitPending: Equatable, Sendable {
    case pullThenPush(branch: String, behind: Int, ahead: Int)
    case stashSwitch(target: String, dirty: Int)
    case stashCreate(name: String, dirty: Int)
    case stashTrack(remote: String, local: String, dirty: Int)
    case mergeDirty(source: String, dirty: Int)
    case rebaseDirty(source: String, dirty: Int)
    case deleteBranch(name: String)
    case forceDeleteBranch(name: String, message: String)
    case deleteRemoteBranch(remote: String)
    case mergeAborted(message: String)
}

/// Left card of the Git tab: commit history (default) or working-tree changes.
enum GitLeftTab: Equatable, Sendable {
    case history
    case changes
}

/// Scope of the History search: every field or committer only.
enum GitHistorySearchScope: Equatable, Sendable {
    case all
    case author
}

/// Collapsible groups inside the branch list panel.
enum GitBranchSection: Hashable, Sendable {
    case local
    case remote
    case worktrees
}

enum GitNoticeTone: Equatable, Sendable {
    case success, error
}

struct GitNotice: Equatable, Sendable {
    var tone: GitNoticeTone
    var text: String
}

/// Chinese labels for the Git view. Keys are the English base strings;
/// `zh-Hans.lproj/Localizable.strings` holds the translations.
enum GitCopy {
    static func localized(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: .ygbxResources)
    }

    static func pendingMessage(_ pending: GitPending) -> String {
        switch pending {
        case .pullThenPush(let branch, let behind, _):
            return String(
                format: localized("origin/%@ has %d new commits — a plain push would be rejected (non-fast-forward)."),
                branch, behind
            )
        case .stashSwitch(let target, let dirty):
            return String(
                format: localized("%d uncommitted changes block switching to %@. Stash them and switch?"),
                dirty, target
            )
        case .stashCreate(let name, let dirty):
            return String(
                format: localized("%d uncommitted changes block creating %@. Stash them and create?"),
                dirty, name
            )
        case .stashTrack(let remote, _, let dirty):
            return String(
                format: localized("%d uncommitted changes block checking out %@. Stash them and check out?"),
                dirty, remote
            )
        case .mergeDirty(_, let dirty):
            return String(
                format: localized("%d uncommitted changes may break the merge. Commit first?"),
                dirty
            )
        case .rebaseDirty(let source, let dirty):
            return String(
                format: localized("%d uncommitted changes block rebasing onto %@. Commit first?"),
                dirty, source
            )
        case .deleteBranch(let name):
            return String(
                format: localized("Delete branch \"%@\"? This cannot be undone."),
                name
            )
        case .forceDeleteBranch(let name, _):
            return String(
                format: localized("Branch \"%@\" is not fully merged. Force delete it?"),
                name
            )
        case .deleteRemoteBranch(let remote):
            return String(
                format: localized("Delete remote branch %@? The deletion is pushed to the remote."),
                remote
            )
        case .mergeAborted(let message):
            return message
        }
    }

    static func collapsedHint(total: Int, tracked: Int, untracked: Int) -> String {
        String(
            format: localized("Grouped by directory (tracked %d · untracked %d) · Click \"Expand all\" or ⌘E to view %d files"),
            tracked, untracked, total
        )
    }

    /// Human status label shown beside the code badge in the diff header —
    /// makes tracked (`A/M/D/R/…`) vs untracked (`?`) explicit instead of
    /// relying on the colour bucket alone.
    static func changeStatusLabel(_ code: Character) -> String {
        switch code {
        case "A": return localized("Added")
        case "M": return localized("Modified")
        case "D": return localized("Deleted")
        case "R": return localized("Renamed")
        case "C": return localized("Copied")
        case "U": return localized("Conflicted")
        case "S": return localized("Submodule")
        case "?": return localized("Untracked")
        default: return String(code)
        }
    }

    /// Short-lived, neutral (non-error) explanation when a folder has no git
    /// repository and the Git view cannot be opened. Shared by the dimmed tab,
    /// the ⌘⇧G shortcut and the async fallback so all three read identically.
    @MainActor
    static func showRepositoryUnavailableNotice() {
        ReplayNotice.show(
            String(
                localized: "Git view unavailable — this folder is not a Git repository",
                bundle: .ygbxResources
            ),
            systemName: "arrow.triangle.branch"
        )
    }
}

@MainActor
@Observable
final class GitWorkspaceState {
    /// Weak back-reference so the shared top-bar Git actions (refresh / pull /
    /// push) and the Git tab drive one state object without a retain cycle.
    weak var store: WorkspaceStore?
    var viewState: GitWorkspaceModel.GitViewState? {
        didSet {
            // The tree is a pure function of `viewState.changes`; rebuilding it
            // in every computed-property read repeated the O(n log n) build
            // for each `rows` / `allFiles` / `allDirs` access per body pass.
            cachedNodes = viewState.map { GitChangeTree.build($0.changes) } ?? []
            rebuildHistory()
        }
    }
    @ObservationIgnored private var cachedNodes: [GitChangeTree.Node] = []
    var isLoading = false
    var isBusy = false
    var isRefreshing = false
    /// A diff read is in flight for `diffLoadedPath` / the upcoming path.
    var isLoadingDiff = false
    /// Empty by default: the Git change tree starts folded to directory totals.
    var expandedDirs: Set<String> = []
    var selectedPaths: Set<String> = []
    var activePath: String?
    var diffLines: [GitDiffParser.Line] = []
    var diffRaw = ""
    var message = ""
    var messageInvalid = false
    var notice: GitNotice?
    var pending: GitPending?
    /// Left card page — history is the default (commit history first).
    var leftTab: GitLeftTab = .history
    /// Changes list layout: directory tree (default) or flat file list.
    var changesFlat = false
    /// History / Changes search fields (independent per card).
    var historyQuery = ""
    var historyScope: GitHistorySearchScope = .all
    var fileQuery = ""
    struct HistorySearchHit: Identifiable {
        let commit: GitWorkspaceModel.CommitEntry
        let indices: [String: Set<Int>]
        var id: String { commit.sha }
    }
    var historySearchActive: Bool {
        !historyQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var historySearchHits: [HistorySearchHit] {
        guard historySearchActive else { return [] }
        return commits.compactMap { commit in
            let fields: [(key: String, text: String)]
            switch historyScope {
            case .author:
                fields = [("author", commit.author)]
            case .all:
                var f: [(key: String, text: String)] = [
                    ("subject", commit.subject),
                    ("sha", commit.shortSHA),
                    ("shaFull", commit.sha),
                    ("author", commit.author),
                ]
                for (i, ref) in commit.refs.enumerated() {
                    f.append(("ref\(i)", ref))
                }
                fields = f
            }
            guard let indices = GitTextSearch.match(query: historyQuery, fields: fields) else {
                return nil
            }
            return HistorySearchHit(commit: commit, indices: indices)
        }
    }
    var fileSearchActive: Bool {
        !fileQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func fileSearchIndices(for path: String) -> [String: Set<Int>]? {
        guard fileSearchActive else { return [:] }
        let base = URL(fileURLWithPath: path).lastPathComponent
        let dir = (path as NSString).deletingLastPathComponent
        return GitTextSearch.match(query: fileQuery, fields: [
            ("base", base),
            ("dir", dir),
        ])
    }
    var filteredChanges: [GitChangeTree.Change] {
        guard fileSearchActive else { return changes }
        return changes.filter { fileSearchIndices(for: $0.path) != nil }
    }
    /// Commit whose detail card is showing (first commit on load).
    var activeCommitSHA: String?
    var commitDiffLines: [GitDiffParser.Line] = []
    var commitDiffRaw = ""
    var isLoadingCommit = false
    private var commitToken = 0
    private var commitLoadedSHA: String?
    /// Pages appended after the snapshot's first page (lazy history).
    private(set) var moreCommits: [GitWorkspaceModel.CommitEntry] = []
    private(set) var hasMoreCommits = false
    private(set) var isLoadingMoreCommits = false
    private var moreCommitsToken = 0
    /// A commit paired with its lane-graph geometry, rebuilt whenever the
    /// loaded history changes.
    struct HistoryRow: Identifiable {
        let commit: GitWorkspaceModel.CommitEntry
        let graph: GitCommitGraph.Row
        var id: String { commit.sha }
    }
    private(set) var historyRows: [HistoryRow] = []
    private(set) var historyLaneCount = 1
    var branchPickerOpen = false
    /// Groups folded inside the branch list; remote / worktrees start folded
    /// so the panel opens compact instead of dumping every ref at once.
    var collapsedBranchSections: Set<GitBranchSection> = [.remote, .worktrees]
    func toggleBranchSection(_ section: GitBranchSection) {
        if collapsedBranchSections.contains(section) {
            collapsedBranchSections.remove(section)
        } else {
            collapsedBranchSections.insert(section)
        }
    }
    var branchFilter = ""
    var highlightedBranch: String?
    var creatingBranch = false
    var newBranchName = ""
    /// Optional start point for the new-branch field (create branch at a commit).
    var newBranchStartPoint: String?
    var renamingBranch: String?
    var renameBranchText = ""
    /// Select every change on first load so the commit bar works immediately.
    var selectionInitialized = false
    /// Last known ahead/behind per branch so switching never inherits the
    /// previous branch's sync counts.
    var syncByBranch: [String: (ahead: Int, behind: Int)] = [:]
    /// Repo whose change tree was last loaded — switching projects resets
    /// the expansion state so the new change tree starts fully collapsed.
    private var loadedRepoPath: String?
    /// `reload()` requested while a fetch was already in flight: run once more
    /// when it finishes so a post-mutation refresh is never silently dropped.
    private var reloadPending = false
    /// Monotonic guards for out-of-order async results.
    private var diffToken = 0
    private var diffLoadedPath: String?
    /// Latest repository availability for `checkedRepoPath`, established by
    /// either the cheap Files-page probe or a full Git-view fetch. `nil` path
    /// means no check has landed yet.
    private(set) var checkedRepoPath: String?
    private(set) var hasUsableRepository = false
    private var probeToken = 0
    private var fetchToken = 0

    var snapshot: GitWorkspaceModel.Snapshot? { viewState?.snapshot }
    var changes: [GitChangeTree.Change] { viewState?.changes ?? [] }
    var nodes: [GitChangeTree.Node] { cachedNodes }
    var rows: [GitChangeTree.Row] {
        changesFlat
            ? GitChangeTree.flatRows(changes)
            : GitChangeTree.flatten(nodes: nodes, expandedDirs: expandedDirs)
    }
    var commits: [GitWorkspaceModel.CommitEntry] {
        (viewState?.snapshot.commits ?? []) + moreCommits
    }
    private func rebuildHistory() {
        let commits = self.commits
        let graph = GitCommitGraph.layout(commits)
        historyRows = zip(commits, graph).map { HistoryRow(commit: $0.0, graph: $0.1) }
        historyLaneCount = min(
            max(graph.map(\.laneCount).max() ?? 1, 1),
            GitCommitGraph.maxVisibleLanes
        )
    }
    var remoteBranches: [GitWorkspaceModel.RemoteBranchEntry] { viewState?.snapshot.remoteBranches ?? [] }
    var worktrees: [GitWorkspaceModel.WorktreeEntry] { viewState?.snapshot.worktrees ?? [] }
    var activeCommit: GitWorkspaceModel.CommitEntry? {
        commits.first(where: { $0.sha == activeCommitSHA })
    }
    var allFiles: [String] { GitChangeTree.allFilePaths(in: nodes) }
    var allDirs: Set<String> { GitChangeTree.allDirPaths(in: nodes) }
    var allExpanded: Bool { !allDirs.isEmpty && allDirs.isSubset(of: expandedDirs) }

    func toggleExpandAll() {
        if allExpanded {
            expandedDirs.removeAll()
        } else {
            expandedDirs = allDirs
        }
    }

    func toggleDir(_ path: String) {
        if expandedDirs.contains(path) { expandedDirs.remove(path) }
        else { expandedDirs.insert(path) }
    }

    func pruneSelection() {
        let valid = Set(allFiles)
        selectedPaths.formIntersection(valid)
        if let active = activePath, !valid.contains(active) {
            activePath = allFiles.first
        }
    }

    func syncCounts(for branch: String) -> (ahead: Int, behind: Int) {
        if let cached = syncByBranch[branch] { return cached }
        return (snapshot?.ahead ?? 0, snapshot?.behind ?? 0)
    }

    func rememberSync() {
        guard let snap = snapshot, snap.error == nil else { return }
        syncByBranch[snap.branch] = (snap.ahead, snap.behind)
    }

    var repoDir: URL {
        guard let store else { return URL(fileURLWithPath: NSHomeDirectory()) }
        if let root = store.fileTreeRoot { return root }
        guard let id = store.selectedFolderId,
              let ws = store.workspaces.first(where: { $0.id == id })
        else { return URL(fileURLWithPath: NSHomeDirectory()) }
        if let detailPath = ws.sidebarWorktreeDetail?.path, !detailPath.isEmpty {
            return URL(fileURLWithPath: detailPath)
        }
        return ws.worktreePath ?? ws.rootDirectory
    }

    /// True only after a check proved the folder currently shown in the tree
    /// has no usable git repository — the Git tab is unavailable for it.
    var isGitUnavailableForCurrentFolder: Bool {
        Self.shouldDisableGitTab(
            checkedPath: checkedRepoPath,
            available: hasUsableRepository,
            currentPath: repoDir.path
        )
    }

    nonisolated static func shouldDisableGitTab(
        checkedPath: String?,
        available: Bool,
        currentPath: String
    ) -> Bool {
        guard let checkedPath, !available else { return false }
        return checkedPath == currentPath
    }

    /// A snapshot error means "not a git repository (or git is unavailable)".
    /// That is a normal state for a plain folder, not an error to display:
    /// the Git view falls back to the Files page instead.
    nonisolated static func shouldFallBackToFiles(on state: GitWorkspaceModel.GitViewState) -> Bool {
        state.snapshot.error != nil
    }

    /// Cheap check from the Files page: one `rev-parse` so the Git tab can be
    /// disabled with an explanation before the user ever opens it.
    func probeRepository() async {
        guard !isLoading else { return }
        let dir = repoDir
        probeToken += 1
        let token = probeToken
        let available = await Task.detached(priority: .userInitiated) {
            GitWorkspaceModel.hasRepository(near: dir)
        }.value
        guard token == probeToken else { return }
        checkedRepoPath = dir.path
        hasUsableRepository = available
    }

    /// Leave the Git tab when the folder is not a usable repository: clear
    /// every Git-tab remnant so the next repository starts clean. Returns
    /// whether the user was actually on the Git page (only then is a notice
    /// warranted — refreshing from Files needs no explanation).
    @MainActor
    @discardableResult
    func fallBackToFilesForMissingRepository() -> Bool {
        checkedRepoPath = repoDir.path
        hasUsableRepository = false
        let wasOnGitPage = store?.fileTreePage == .git
        clearForNonRepository()
        store?.setFileTreePage(.files)
        return wasOnGitPage
    }

    private func clearForNonRepository() {
        viewState = nil
        loadedRepoPath = nil
        expandedDirs.removeAll()
        selectedPaths.removeAll()
        activePath = nil
        diffLines = []
        diffRaw = ""
        diffLoadedPath = nil
        isLoadingDiff = false
        notice = nil
        pending = nil
        branchPickerOpen = false
        branchFilter = ""
        highlightedBranch = nil
        creatingBranch = false
        newBranchName = ""
        newBranchStartPoint = nil
        renamingBranch = nil
        renameBranchText = ""
        historyQuery = ""
        historyScope = .all
        fileQuery = ""
        message = ""
        messageInvalid = false
        selectionInitialized = false
        activeCommitSHA = nil
        commitDiffLines = []
        commitDiffRaw = ""
        commitLoadedSHA = nil
        isLoadingCommit = false
        commitToken += 1
        moreCommits = []
        hasMoreCommits = false
        isLoadingMoreCommits = false
        moreCommitsToken += 1
        rebuildHistory()
    }

    // MARK: Top-bar Git actions (shared with FileTreeView.pageBar)

    func refresh() async {
        guard !isRefreshing, !isBusy else { return }
        isRefreshing = true
        store?.refreshGitView()
        await reload()
        isRefreshing = false
    }

    func pull() {
        runOperation {
            GitWorkspaceModel.pull(
                repo: $0.repoPath, branch: $0.branch, hasUpstream: $0.hasUpstream
            )
        }
    }

    func tapPush() {
        guard let snap = snapshot, !isBusy else { return }
        let counts = syncCounts(for: snap.branch)
        if snap.hasUpstream, counts.behind > 0 {
            pending = .pullThenPush(branch: snap.branch, behind: counts.behind, ahead: counts.ahead)
            return
        }
        runOperation {
            GitWorkspaceModel.push(
                repo: $0.repoPath, branch: $0.branch, hasUpstream: $0.hasUpstream, ahead: $0.ahead
            )
        }
    }

    func runOperation(
        _ work: @escaping @Sendable (GitWorkspaceModel.Snapshot) -> GitWorkspaceModel.Outcome
    ) {
        guard let snap = snapshot, snap.error == nil, !isBusy else { return }
        isBusy = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { work(snap) }.value
            notice = GitNotice(tone: outcome.ok ? .success : .error, text: outcome.message)
            if outcome.ok || outcome.committed {
                store?.refreshGitView()
                await reload()
            }
            isBusy = false
        }
    }

    func reload() async {
        if isLoading {
            // A refresh requested mid-fetch (mutation finished while a stale
            // read was in flight) must not be dropped — run once more after.
            reloadPending = true
            return
        }
        isLoading = true
        repeat {
            reloadPending = false
            await fetchOnce()
        } while reloadPending
        isLoading = false
    }

    private func fetchOnce() async {
        let dir = repoDir
        let selectedId = store?.selectedFolderId
        let fallback = store?.workspaces.first(where: { $0.id == selectedId })?
            .sidebarWorktreeDetail?.branch ?? ""
        fetchToken += 1
        let token = fetchToken
        // A full fetch is authoritative — drop any probe still in flight.
        probeToken += 1
        let state = await Task.detached(priority: .userInitiated) {
            GitWorkspaceModel.fetchGitViewState(near: dir, fallbackBranch: fallback)
        }.value
        // A project switch or a newer fetch supersedes this result: never let
        // a stale "not a repository" bounce the user out of the new project.
        guard token == fetchToken, dir == repoDir else { return }
        checkedRepoPath = dir.path
        hasUsableRepository = state.snapshot.error == nil
        guard !Self.shouldFallBackToFiles(on: state) else {
            if fallBackToFilesForMissingRepository() {
                GitCopy.showRepositoryUnavailableNotice()
            }
            return
        }
        viewState = state
        moreCommits = []
        hasMoreCommits = state.snapshot.hasMoreCommits
        isLoadingMoreCommits = false
        moreCommitsToken += 1
        rebuildHistory()
        let repoPath = state.snapshot.repoPath
        if loadedRepoPath != repoPath {
            loadedRepoPath = repoPath
            expandedDirs.removeAll()
            // Search fields are per-repository: a query typed for one project
            // must not silently filter the next one.
            historyQuery = ""
            historyScope = .all
            fileQuery = ""
        }
        rememberSync()
        if !selectionInitialized {
            selectedPaths = Set(allFiles)
            selectionInitialized = true
        } else {
            pruneSelection()
        }
        if activePath == nil { activePath = allFiles.first }
        await loadDiff()
        if activeCommitSHA == nil || !state.snapshot.commits.contains(where: { $0.sha == activeCommitSHA }) {
            activeCommitSHA = state.snapshot.commits.first?.sha
            commitLoadedSHA = nil
        }
        if leftTab == .history { await loadCommit() }
    }

    func selectLeftTab(_ tab: GitLeftTab) {
        leftTab = tab
        if tab == .history {
            if activeCommitSHA == nil { activeCommitSHA = commits.first?.sha }
            Task { await loadCommit() }
        } else {
            Task { await loadDiff() }
        }
    }

    func selectCommit(_ sha: String) {
        activeCommitSHA = sha
        Task { await loadCommit() }
    }

    /// Appends the next page of commit history on demand — the History card
    /// never pulls the whole log up front.
    func loadMoreCommits() {
        guard !isLoadingMoreCommits, hasMoreCommits,
              let snap = snapshot, snap.error == nil else { return }
        isLoadingMoreCommits = true
        moreCommitsToken += 1
        let token = moreCommitsToken
        let repo = snap.repoPath
        let skip = commits.count
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                GitWorkspaceModel.fetchCommitPage(repo: repo, skip: skip)
            }.value
            guard token == moreCommitsToken, snapshot?.repoPath == repo else { return }
            isLoadingMoreCommits = false
            let known = Set(commits.map(\.sha))
            moreCommits.append(contentsOf: page.entries.filter { !known.contains($0.sha) })
            hasMoreCommits = page.hasMore && !page.entries.isEmpty
            rebuildHistory()
        }
    }

    func loadCommit() async {
        commitToken += 1
        let token = commitToken
        guard let snap = snapshot, snap.error == nil, let sha = activeCommitSHA else {
            isLoadingCommit = false
            commitLoadedSHA = nil
            commitDiffLines = []
            commitDiffRaw = ""
            return
        }
        if commitLoadedSHA != sha {
            commitDiffLines = []
            commitDiffRaw = ""
        }
        isLoadingCommit = true
        let repo = snap.repoPath
        let raw = await Task.detached(priority: .userInitiated) {
            GitWorkspaceModel.commitPatch(repo: repo, sha: sha)
        }.value
        guard token == commitToken, activeCommitSHA == sha, snapshot?.repoPath == repo else { return }
        isLoadingCommit = false
        commitLoadedSHA = sha
        commitDiffRaw = raw
        commitDiffLines = GitDiffParser.parse(raw)
    }

    func loadDiff() async {
        diffToken += 1
        let token = diffToken
        guard let snap = snapshot, snap.error == nil, let path = activePath else {
            isLoadingDiff = false
            diffLoadedPath = nil
            diffLines = []
            diffRaw = ""
            return
        }
        if diffLoadedPath != path {
            // Switching files: never leave the previous file's diff on screen
            // while the new read is in flight.
            diffLines = []
            diffRaw = ""
        }
        isLoadingDiff = true
        let code = changes.first(where: { $0.path == path })?.code ?? "M"
        let repo = snap.repoPath
        let raw = await Task.detached(priority: .userInitiated) {
            GitWorkspaceModel.diffText(repo: repo, path: path, code: code)
        }.value
        // Drop stale reads: a newer selection / reload bumped the token (or
        // the path changed while we were waiting) — its result wins.
        guard token == diffToken, activePath == path, snapshot?.repoPath == repo else { return }
        isLoadingDiff = false
        diffLoadedPath = path
        diffRaw = raw
        diffLines = code == "?" ? GitDiffParser.untrackedPreview(raw) : GitDiffParser.parse(raw)
    }
}

// MARK: - View

/// The Git tab: a single branch row (branch capsule + pull / push group) above
/// a card layout — changes card with the commit area embedded at its foot,
/// diff card, clean-state card — and an inline, searchable branch list that
/// expands in document flow below the branch row (never a floating popover).
/// Below 680pt the cards collapse into one column with list → diff drill-in;
/// the sidebar toggle and view switcher live in the shared top bar.
struct GitWorkspaceView: View {
    let store: WorkspaceStore
    var treeWidth: CGFloat = 300
    @Binding var treeCollapsed: Bool
    var narrow: Bool = false
    let onClose: () -> Void

    private var git: GitWorkspaceState { store.gitWorkspace }
    private func gitBinding<V>(
        _ keyPath: ReferenceWritableKeyPath<GitWorkspaceState, V>
    ) -> Binding<V> {
        Binding(
            get: { store.gitWorkspace[keyPath: keyPath] },
            set: { store.gitWorkspace[keyPath: keyPath] = $0 }
        )
    }
    @State private var hoveredBranch: String?
    @State private var hoveredRemoteBranch: String?
    @State private var detailOpen = false
    @FocusState private var branchFilterFocused: Bool
    @FocusState private var newBranchFocused: Bool
    @FocusState private var renameBranchFocused: Bool
    @FocusState private var historySearchFocused: Bool
    @FocusState private var fileSearchFocused: Bool
    @FocusState private var commitMessageFocused: Bool

    private var branch: String { git.snapshot?.branch ?? "" }
    private var dirty: Int { git.changes.count }
    private var syncCounts: (ahead: Int, behind: Int) {
        git.syncCounts(for: branch)
    }

    var body: some View {
        VStack(spacing: 0) {
            branchRow
            if let pending = git.pending, case .pullThenPush = pending {
                inlineConfirm(pending)
                    .padding(.horizontal, narrow ? 10 : 14)
                    .padding(.bottom, 10)
            }
            if git.branchPickerOpen {
                branchPanel
            }
            cardsArea
        }
        .task { await git.reload() }
        .onChange(of: store.gitViewRefreshToken) { _, _ in
            Task { await git.reload() }
        }
        .onChange(of: store.fileTreeRoot?.path) { _, _ in
            Task { await git.reload() }
        }
        .onChange(of: git.activePath) { _, newPath in
            Task { await git.loadDiff() }
            if newPath == nil { detailOpen = false }
        }
        .onChange(of: git.branchPickerOpen) { _, open in
            if !open {
                hoveredBranch = nil
                hoveredRemoteBranch = nil
            }
        }
        .task(id: git.notice) { await autoDismissNotice() }
        .overlay(alignment: .bottom) { noticeToast }
        .background {
            Button(action: focusActiveSearch) { EmptyView() }
                .keyboardShortcut("f", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onKeyPress(.escape, phases: .down) { _ in handleEscape() }
    }

    private func focusActiveSearch() {
        if git.leftTab == .history {
            historySearchFocused = true
        } else {
            fileSearchFocused = true
        }
    }

    private func escapeHistorySearch() {
        if !git.historyQuery.isEmpty {
            git.historyQuery = ""
        } else if git.historyScope == .author {
            git.historyScope = .all
        } else {
            historySearchFocused = false
        }
    }

    private func escapeFileSearch() {
        if !git.fileQuery.isEmpty {
            git.fileQuery = ""
        } else {
            fileSearchFocused = false
        }
    }

    private func filterByAuthor(_ author: String) {
        git.historyQuery = author
        git.historyScope = .author
        historySearchFocused = true
    }

    @MainActor
    private func autoDismissNotice() async {
        guard git.notice != nil else { return }
        try? await Task.sleep(nanoseconds: 3_600_000_000)
        guard !Task.isCancelled else { return }
        if git.notice != nil { git.notice = nil }
    }

    /// Esc precedence: clear branch search → collapse the branch list →
    /// dismiss an inline confirmation → return from diff detail to the change
    /// list (narrow) → return to the Files tab.
    private func handleEscape() -> KeyPress.Result {
        if git.renamingBranch != nil {
            cancelRename()
            return .handled
        }
        if !git.branchFilter.isEmpty {
            git.branchFilter = ""
            git.highlightedBranch = nil
            return .handled
        }
        if git.branchPickerOpen {
            collapseBranchList()
            return .handled
        }
        if git.pending != nil {
            git.pending = nil
            return .handled
        }
        if git.leftTab == .history {
            if git.historySearchActive {
                git.historyQuery = ""
                return .handled
            }
            if git.historyScope == .author {
                git.historyScope = .all
                return .handled
            }
        }
        if git.leftTab == .changes, git.fileSearchActive {
            git.fileQuery = ""
            return .handled
        }
        if narrow && detailOpen {
            detailOpen = false
            return .handled
        }
        onClose()
        return .handled
    }

    private func toggleBranchList() {
        if git.branchPickerOpen {
            collapseBranchList()
            return
        }
        git.branchPickerOpen = true
        git.pending = nil
        git.branchFilter = ""
        git.highlightedBranch = nil
        git.creatingBranch = false
        git.newBranchName = ""
        git.newBranchStartPoint = nil
        git.renamingBranch = nil
        git.renameBranchText = ""
    }

    private func collapseBranchList() {
        git.branchPickerOpen = false
        git.branchFilter = ""
        git.highlightedBranch = nil
        git.creatingBranch = false
        git.newBranchName = ""
        git.newBranchStartPoint = nil
        git.renamingBranch = nil
        git.renameBranchText = ""
        git.pending = nil
        branchFilterFocused = false
        newBranchFocused = false
        renameBranchFocused = false
        hoveredBranch = nil
        hoveredRemoteBranch = nil
    }

    // MARK: Branch row

    private var branchRow: some View {
        let counts = syncCounts
        let snap = git.snapshot
        let branchName = branch.isEmpty ? "—" : branch
        let upstream = snap?.hasUpstream ?? false
        let remote = upstream ? "origin/\(branchName)" : GitCopy.localized("No upstream")
        let synced = upstream && counts.ahead == 0 && counts.behind == 0
        // Below ~344pt the labelled pull/push buttons would push the row past
        // the left column seam; fall back to the icon + count compact form.
        let compactSync = narrow || treeWidth < 344
        return HStack(spacing: 8) {
            Button { toggleBranchList() } label: {
                branchCapsuleLabel(branchName, remote: remote, synced: synced)
            }
            .buttonStyle(.plain)
            .help(GitCopy.localized("Expand or collapse branch list"))

            syncGroup(counts: counts, upstream: upstream, compact: compactSync)
            Spacer(minLength: 0)
        }
        // Keep the row inside the left column so its right edge never crosses
        // the seam the sidebar toggle sits on. The outer full-width frame is
        // what left-aligns that column-width cluster (a VStack centres a
        // merely max-width-constrained child).
        .frame(maxWidth: treeWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, narrow ? 10 : 14)
        .padding(.bottom, 10)
    }

    private func branchCapsuleLabel(_ branchName: String, remote: String, synced: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(GitChrome.accent)
            Text(verbatim: branchName)
                .font(Theme.mono(12.5, weight: .semibold))
                .foregroundStyle(GitChrome.ink)
                .lineLimit(1)
            Text(verbatim: "→")
                .font(Theme.mono(12))
                .foregroundStyle(GitChrome.faint)
            Text(verbatim: remote)
                .font(Theme.mono(11.5))
                .foregroundStyle(GitChrome.faint)
                .lineLimit(1)
                .truncationMode(.middle)
            if synced {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(GitChrome.mint)
                    .help(String(format: GitCopy.localized("Synced with %@"), remote))
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(GitChrome.faint)
                .rotationEffect(.degrees(git.branchPickerOpen ? 180 : 0))
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(GitChrome.card)
                .shadow(color: Color.black.opacity(0.05), radius: 1.5, x: 0, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    git.branchPickerOpen ? GitChrome.accentStrong : GitChrome.line,
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private enum SyncTone {
        case soft, primary, ghost
    }

    private func syncGroup(
        counts: (ahead: Int, behind: Int),
        upstream: Bool,
        compact: Bool
    ) -> some View {
        HStack(spacing: 2) {
            syncButton(
                title: GitCopy.localized("Pull"),
                systemName: "arrow.down",
                count: counts.behind,
                tone: counts.behind > 0 ? .soft : .ghost,
                disabled: git.isBusy || git.isRefreshing || !upstream,
                compact: compact
            ) { git.pull() }
            syncButton(
                title: GitCopy.localized("Push"),
                systemName: "arrow.up",
                count: counts.ahead,
                tone: counts.ahead > 0 ? .primary : .ghost,
                disabled: git.isBusy || git.isRefreshing,
                compact: compact
            ) { git.tapPush() }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(GitChrome.card)
                .shadow(color: Color.black.opacity(0.05), radius: 1.5, x: 0, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(GitChrome.line, lineWidth: 1)
        )
    }

    private func syncButton(
        title: String,
        systemName: String,
        count: Int,
        tone: SyncTone,
        disabled: Bool,
        compact: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let active = tone != .ghost
        let foreground: Color = {
            switch tone {
            case .primary: return GitChrome.onAccent
            case .soft: return GitChrome.accentStrong
            case .ghost: return GitChrome.dim
            }
        }()
        let background: Color = {
            switch tone {
            case .primary: return GitChrome.accentStrong
            case .soft: return GitChrome.accentSoft
            case .ghost: return .clear
            }
        }()
        return Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 11, weight: .semibold))
                if !compact {
                    Text(verbatim: title)
                        .font(Theme.display(12, weight: .semibold))
                }
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(Theme.mono(11, weight: .bold))
                        .opacity(0.92)
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(background))
            .opacity(disabled ? 0.42 : (active ? 1 : 0.8))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(title)
    }

    // MARK: Cards

    @ViewBuilder
    private var cardsArea: some View {
        Group {
            if git.snapshot == nil || git.snapshot?.error != nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if narrow {
                if detailOpen {
                    detailCard
                } else {
                    leftCard
                }
            } else if treeCollapsed {
                detailCard
            } else {
                HStack(alignment: .top, spacing: 12) {
                    leftCard
                        .frame(width: treeWidth)
                    detailCard
                }
            }
        }
        .padding(.horizontal, narrow ? 10 : 14)
        .padding(.bottom, narrow ? 10 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var leftCard: some View {
        if git.leftTab == .history {
            historyCard
        } else {
            changesCard
        }
    }

    @ViewBuilder
    private var detailCard: some View {
        if git.leftTab == .history {
            commitDetailCard
        } else {
            diffCard
        }
    }

    // MARK: Left card tabs (History first, default)

    private var gitLeftTabs: some View {
        HStack(spacing: 1) {
            leftTabButton(.history, title: GitCopy.localized("History"), count: git.commits.count)
            leftTabButton(.changes, title: GitCopy.localized("Changes"), count: dirty)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(GitChrome.track))
    }

    private func leftTabButton(_ tab: GitLeftTab, title: String, count: Int) -> some View {
        let active = git.leftTab == tab
        return Button {
            git.selectLeftTab(tab)
            if narrow { detailOpen = false }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: title)
                    .font(Theme.display(11.5, weight: .semibold))
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(Theme.mono(10, weight: .bold))
                        .opacity(0.8)
                }
            }
            .foregroundStyle(active ? GitChrome.ink : GitChrome.dim)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? GitChrome.trackOn : Color.clear)
                    .shadow(color: Color.black.opacity(active ? 0.12 : 0), radius: 1.5, x: 0, y: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private var cleanContent: some View {
        let snap = git.snapshot
        let counts = syncCounts
        let upstream = snap?.hasUpstream ?? false
        let synced = upstream && counts.ahead == 0 && counts.behind == 0
        let subtitle: String = {
            if synced {
                return String(format: GitCopy.localized("Synced with %@ · no changes to commit"), "origin/\(branch)")
            }
            return GitCopy.localized("No changes to commit")
        }()
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(GitChrome.mint.opacity(0.16))
                    Image(systemName: "checkmark")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(GitChrome.mint)
                }
                .frame(width: 52, height: 52)
                Text(GitCopy.localized("Working tree clean"))
                    .font(Theme.display(16, weight: .semibold))
                    .foregroundStyle(GitChrome.ink)
                Text(verbatim: subtitle)
                    .font(Theme.display(12))
                    .foregroundStyle(GitChrome.faint)
                    .multilineTextAlignment(.center)
                GitActionButton(
                    title: GitCopy.localized("Refresh"),
                    style: .ghost,
                    isDisabled: git.isRefreshing
                ) { Task { await git.refresh() } }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: History card

    private var historyCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                gitLeftTabs
                Spacer(minLength: 4)
                if !branch.isEmpty {
                    Text(verbatim: branch)
                        .font(Theme.mono(10.5))
                        .foregroundStyle(GitChrome.faint)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)

            historySearchBar
            if git.historySearchActive {
                historySearchMeta
            }

            if git.historyRows.isEmpty {
                Text(GitCopy.localized("No commits yet"))
                    .font(Theme.display(12.5))
                    .foregroundStyle(GitChrome.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if git.historySearchActive {
                let hits = git.historySearchHits
                if hits.isEmpty {
                    VStack(spacing: 0) {
                        searchEmptyState(title: GitCopy.localized("No matching commits")) {
                            git.historyQuery = ""
                            historySearchFocused = true
                        }
                        if git.hasMoreCommits {
                            loadMoreCommitsButton
                                .padding(.horizontal, 6)
                                .padding(.bottom, 8)
                        }
                    }
                } else {
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 0) {
                            ForEach(hits) { hit in
                                commitSearchRow(hit)
                            }
                            if git.hasMoreCommits {
                                loadMoreCommitsButton
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(git.historyRows) { row in
                            commitRow(row)
                        }
                        if git.hasMoreCommits {
                            loadMoreCommitsButton
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .gitCard()
    }

    private var loadMoreCommitsButton: some View {
        Button {
            git.loadMoreCommits()
        } label: {
            HStack(spacing: 6) {
                if git.isLoadingMoreCommits {
                    ProgressView().controlSize(.mini)
                }
                Text(GitCopy.localized("Load more commits"))
                    .font(Theme.display(11.5, weight: .medium))
                    .foregroundStyle(GitChrome.accentStrong)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(git.isLoadingMoreCommits)
        .help(GitCopy.localized("Load more commits"))
        .hoverCursor(.pointingHand)
        .padding(.top, 4)
    }

    private var historySearchBar: some View {
        let placeholder = git.historyScope == .author
            ? GitCopy.localized("Search committer… (fuzzy)")
            : GitCopy.localized("Search commits / SHA / committer…")
        return HStack(spacing: 6) {
            searchField(
                placeholder: placeholder,
                text: gitBinding(\.historyQuery),
                focused: $historySearchFocused,
                escape: escapeHistorySearch
            )
            Button {
                git.historyScope = git.historyScope == .author ? .all : .author
                historySearchFocused = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "person")
                        .font(.system(size: 10, weight: .semibold))
                    Text(GitCopy.localized("Committer"))
                        .font(Theme.display(10.5, weight: .semibold))
                }
                .foregroundStyle(git.historyScope == .author ? GitChrome.accentStrong : GitChrome.dim)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(git.historyScope == .author ? GitChrome.accentSoft : GitChrome.hover)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            git.historyScope == .author
                                ? GitChrome.accentStrong.opacity(0.32)
                                : Color.clear,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .help(GitCopy.localized("Search committers only"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
        }
    }

    private var historySearchMeta: some View {
        HStack(spacing: 6) {
            Text(verbatim: String(format: GitCopy.localized("Found %d commits"), git.historySearchHits.count))
                .font(Theme.mono(10.5))
                .foregroundStyle(GitChrome.faint)
            if git.historyScope == .author {
                Text(verbatim: "· " + GitCopy.localized("By committer"))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(GitChrome.accentStrong)
            }
            Spacer(minLength: 4)
            Button {
                git.historyQuery = ""
                historySearchFocused = true
            } label: {
                Text(GitCopy.localized("Clear"))
                    .font(Theme.display(11, weight: .semibold))
                    .foregroundStyle(GitChrome.accentStrong)
            }
            .buttonStyle(.plain)
            .help(GitCopy.localized("Clear search"))
        }
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 3)
    }

    private func commitSearchRow(_ hit: GitWorkspaceState.HistorySearchHit) -> some View {
        let commit = hit.commit
        let isActive = commit.sha == git.activeCommitSHA
        return HStack(alignment: .top, spacing: 8) {
            ZStack {
                Circle()
                    .fill(GitChrome.accent)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(GitChrome.accent.opacity(0.22), lineWidth: 2))
            }
            .frame(width: 12, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(highlightAttr(commit.subject, indices: hit.indices["subject"]))
                    .font(Theme.display(12.5, weight: .medium))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    ForEach(Array(commit.refs.enumerated()), id: \.offset) { idx, ref in
                        let colors = refColors(ref)
                        Text(highlightAttr(ref, indices: hit.indices["ref\(idx)"]))
                            .font(Theme.mono(9.5, weight: .semibold))
                            .foregroundStyle(colors.foreground)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(colors.fill)
                            )
                            .lineLimit(1)
                    }
                    Text(highlightAttr(commit.shortSHA, indices: hit.indices["sha"]))
                        .font(Theme.mono(10.5, weight: .semibold))
                        .foregroundStyle(GitChrome.accentStrong)
                    Button {
                        filterByAuthor(commit.author)
                    } label: {
                        Text(highlightAttr(commit.author, indices: hit.indices["author"]))
                            .font(Theme.mono(10.5))
                            .foregroundStyle(GitChrome.faint)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(GitCopy.localized("Filter by committer"))
                }
                .lineLimit(1)
            }
            .padding(.top, 5)
            Spacer(minLength: 4)
            Text(verbatim: commit.relativeDate)
                .font(Theme.mono(10))
                .foregroundStyle(GitChrome.faint)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, 6)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? GitChrome.accentSoft : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            git.selectCommit(commit.sha)
            if narrow { detailOpen = true }
        }
        .contextMenu { commitContextMenu(commit) }
        .help(commit.subject)
    }

    @ViewBuilder
    private func commitContextMenu(_ commit: GitWorkspaceModel.CommitEntry) -> some View {
        Button {
            copyToPasteboard(commit.sha, label: commit.shortSHA)
        } label: {
            Label(GitCopy.localized("Copy commit SHA"), systemImage: "doc.on.doc")
        }
        Button {
            beginCreateBranch(from: commit)
        } label: {
            Label(GitCopy.localized("Create branch here…"), systemImage: "arrow.triangle.branch")
        }
        Divider()
        Button {
            performCherryPick(commit)
        } label: {
            Label(GitCopy.localized("Cherry-pick onto current branch"), systemImage: "arrow.down.to.line")
        }
        Button {
            performRevert(commit)
        } label: {
            Label(GitCopy.localized("Revert this commit"), systemImage: "arrow.uturn.backward")
        }
    }

    private let commitGraphLaneWidth: CGFloat = 12
    private let commitRowHeight: CGFloat = 48
    private let commitNodeY: CGFloat = 15

    private func laneColor(_ lane: Int) -> Color {
        let palette: [Color] = [
            GitChrome.accent, GitChrome.violet, GitChrome.mint, GitChrome.amber, GitChrome.red,
        ]
        let index = ((lane % palette.count) + palette.count) % palette.count
        return palette[index]
    }

    private var remoteNames: Set<String> {
        Set(git.remoteBranches.compactMap { GitWorkspaceModel.remoteName(forRemoteBranch: $0.name) })
    }

    private func refColors(_ ref: String) -> (foreground: Color, fill: Color) {
        if ref.hasPrefix("tag: ") {
            return (GitChrome.amber, GitChrome.amber.opacity(0.14))
        }
        if let slash = ref.firstIndex(of: "/"), remoteNames.contains(String(ref[..<slash])) {
            return (GitChrome.mint, GitChrome.mint.opacity(0.14))
        }
        return (GitChrome.accentStrong, GitChrome.accent.opacity(0.14))
    }

    /// Attributed text with matched character runs painted in accent-soft.
    private func highlightAttr(_ text: String, indices: Set<Int>?) -> AttributedString {
        var attr = AttributedString(text)
        guard let indices, !indices.isEmpty else { return attr }
        var pos = attr.startIndex
        var offset = 0
        for _ in text {
            let next = attr.index(afterCharacter: pos)
            if indices.contains(offset) {
                attr[pos..<next].backgroundColor = GitChrome.accent.opacity(0.28)
            }
            pos = next
            offset += 1
        }
        return attr
    }

    private func highlightTokens(_ text: String, query: String) -> AttributedString {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return AttributedString(text)
        }
        var set = Set<Int>()
        for token in GitTextSearch.tokenize(query) {
            if let idx = GitTextSearch.fuzzyIndices(token, in: text) {
                set.formUnion(idx)
            }
        }
        return highlightAttr(text, indices: set)
    }

    private func searchField(
        placeholder: String,
        text: Binding<String>,
        focused: FocusState<Bool>.Binding,
        escape: @escaping () -> Void
    ) -> some View {
        let isFocused = focused.wrappedValue
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(GitChrome.faint)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(Theme.display(12))
                .foregroundStyle(GitChrome.ink)
                .focused(focused)
                .onKeyPress(.escape, phases: .down) { _ in
                    escape()
                    return .handled
                }
            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(GitChrome.dim)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(GitChrome.hover)
                        )
                }
                .buttonStyle(.plain)
                .help(GitCopy.localized("Clear search"))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused ? GitChrome.card : GitChrome.inset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isFocused ? GitChrome.accentStrong : GitChrome.line, lineWidth: 1)
        )
    }

    private func searchEmptyState(
        title: String,
        clear: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(GitChrome.faint.opacity(0.55))
            Text(verbatim: title)
                .font(Theme.display(12))
                .foregroundStyle(GitChrome.faint)
            Button(action: clear) {
                Text(GitCopy.localized("Clear search"))
                    .font(Theme.display(11.5, weight: .semibold))
                    .foregroundStyle(GitChrome.accentStrong)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(GitChrome.accentSoft)
                    )
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 24)
    }

    /// One row's slice of the lane graph: pass-through verticals, converging
    /// curves into the node, merge-parent curves leaving it, and the dot.
    private func commitGraphCell(_ graph: GitCommitGraph.Row) -> some View {
        let lanes = max(git.historyLaneCount, 1)
        let laneWidth = commitGraphLaneWidth
        let nodeY = commitNodeY
        return Canvas { context, size in
            func x(_ lane: Int) -> CGFloat {
                let clamped = min(max(lane, 0), lanes - 1)
                return laneWidth / 2 + CGFloat(clamped) * laneWidth
            }
            func y(_ anchor: Double) -> CGFloat {
                if anchor < 0.25 { return 0 }
                if anchor < 0.75 { return nodeY }
                return size.height
            }
            for edge in graph.edges {
                let start = CGPoint(x: x(edge.fromLane), y: y(edge.fromAnchor))
                let end = CGPoint(x: x(edge.toLane), y: y(edge.toAnchor))
                var path = Path()
                path.move(to: start)
                if abs(start.x - end.x) < 0.01 {
                    path.addLine(to: end)
                } else {
                    let dy = end.y - start.y
                    path.addCurve(
                        to: end,
                        control1: CGPoint(x: start.x, y: start.y + dy * 0.55),
                        control2: CGPoint(x: end.x, y: end.y - dy * 0.55)
                    )
                }
                context.stroke(
                    path,
                    with: .color(laneColor(edge.colorLane)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
            }
            let cx = x(graph.lane)
            let cy = nodeY
            let color = laneColor(graph.lane)
            if graph.isMerge {
                // Outline-only ring: the converging/diverging edges stay visible
                // through the centre so the junction reads as closed.
                let ring = CGRect(x: cx - 4.2, y: cy - 4.2, width: 8.4, height: 8.4)
                context.stroke(
                    Path(ellipseIn: ring),
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.8)
                )
            } else {
                let halo = CGRect(x: cx - 5.6, y: cy - 5.6, width: 11.2, height: 11.2)
                context.fill(Path(ellipseIn: halo), with: .color(color.opacity(0.20)))
                let dot = CGRect(x: cx - 3.6, y: cy - 3.6, width: 7.2, height: 7.2)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
        .frame(width: CGFloat(lanes) * laneWidth, height: commitRowHeight)
    }

    private func commitRow(_ row: GitWorkspaceState.HistoryRow) -> some View {
        let commit = row.commit
        let isActive = commit.sha == git.activeCommitSHA
        return HStack(alignment: .top, spacing: 8) {
            commitGraphCell(row.graph)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: commit.subject)
                    .font(Theme.display(12.5, weight: .medium))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    ForEach(commit.refs, id: \.self) { ref in
                        let colors = refColors(ref)
                        Text(verbatim: ref)
                            .font(Theme.mono(9.5, weight: .semibold))
                            .foregroundStyle(colors.foreground)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(colors.fill)
                            )
                            .lineLimit(1)
                    }
                    Text(verbatim: commit.shortSHA)
                        .font(Theme.mono(10.5, weight: .semibold))
                        .foregroundStyle(GitChrome.accentStrong)
                    Button {
                        filterByAuthor(commit.author)
                    } label: {
                        Text(verbatim: commit.author)
                            .font(Theme.mono(10.5))
                            .foregroundStyle(GitChrome.faint)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(GitCopy.localized("Filter by committer"))
                }
                .lineLimit(1)
            }
            .padding(.top, 6)
            Spacer(minLength: 4)
            Text(verbatim: commit.relativeDate)
                .font(Theme.mono(10))
                .foregroundStyle(GitChrome.faint)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, 7)
        }
        .padding(.horizontal, 8)
        .frame(height: commitRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? GitChrome.accentSoft : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            git.selectCommit(commit.sha)
            if narrow { detailOpen = true }
        }
        .contextMenu { commitContextMenu(commit) }
        .help(commit.subject)
    }

    // MARK: Commit detail card

    private var commitDetailCard: some View {
        VStack(spacing: 0) {
            commitDetailHeader
            if git.isLoadingCommit && git.commitDiffLines.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if git.activeCommit == nil {
                Text(GitCopy.localized("Select a commit"))
                    .font(Theme.display(12))
                    .foregroundStyle(GitChrome.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if git.commitDiffLines.isEmpty {
                Text(GitCopy.localized("No changes in this commit"))
                    .font(Theme.display(12))
                    .foregroundStyle(GitChrome.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(git.commitDiffLines.enumerated()), id: \.offset) { _, line in
                            diffLine(line)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .gitCard()
    }

    private var commitDetailHeader: some View {
        let commit = git.activeCommit
        return HStack(spacing: 7) {
            if narrow {
                Button {
                    detailOpen = false
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(GitChrome.dim)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(GitChrome.hover))
                }
                .buttonStyle(.plain)
                .help(GitCopy.localized("Back to changes"))
            }
            if let commit {
                Text(verbatim: commit.shortSHA)
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(GitChrome.accentStrong)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(GitChrome.accentSoft))
                Text(verbatim: commit.subject)
                    .font(Theme.display(12.5, weight: .semibold))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(verbatim: "\(commit.author) · \(commit.relativeDate)")
                    .font(Theme.mono(10.5))
                    .foregroundStyle(GitChrome.faint)
                    .lineLimit(1)
                    .fixedSize()
                GitInlineIconButton(
                    systemName: "doc.on.doc",
                    help: GitCopy.localized("Copy commit SHA")
                ) {
                    copyToPasteboard(commit.sha, label: commit.shortSHA)
                }
            } else {
                Text(GitCopy.localized("Select a commit"))
                    .font(Theme.display(12.5, weight: .semibold))
                    .foregroundStyle(GitChrome.dim)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .overlay(alignment: .bottom) {
            Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
        }
    }

    // MARK: Changes card

    private var changesCard: some View {
        VStack(spacing: 0) {
            changesHeader
            if dirty == 0 {
                cleanContent
            } else {
                changesSearchBar
                if git.fileSearchActive {
                    changesSearchMeta
                }
                changesList
                commitArea
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .gitCard()
    }

    private var changesSearchBar: some View {
        HStack(spacing: 6) {
            searchField(
                placeholder: GitCopy.localized("Search files / paths… (fuzzy)"),
                text: gitBinding(\.fileQuery),
                focused: $fileSearchFocused,
                escape: escapeFileSearch
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
        }
    }

    private var changesSearchMeta: some View {
        HStack(spacing: 6) {
            Text(verbatim: String(format: GitCopy.localized("Found %d files"), git.filteredChanges.count))
                .font(Theme.mono(10.5))
                .foregroundStyle(GitChrome.faint)
            if !git.changesFlat {
                Text(verbatim: "· " + GitCopy.localized("Matching folders expanded"))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(GitChrome.faint)
            }
            Spacer(minLength: 4)
            Button {
                git.fileQuery = ""
                fileSearchFocused = true
            } label: {
                Text(GitCopy.localized("Clear"))
                    .font(Theme.display(11, weight: .semibold))
                    .foregroundStyle(GitChrome.accentStrong)
            }
            .buttonStyle(.plain)
            .help(GitCopy.localized("Clear search"))
        }
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 3)
    }

    /// One section of the changes card: tracked changes and untracked files
    /// are rendered under their own header instead of one mixed list.
    private struct ChangeSection: Identifiable {
        let id: String
        let title: String
        let note: String?
        let count: Int
        let rows: [GitChangeTree.Row]
    }

    private var displayedChangeSections: [ChangeSection] {
        let source = git.fileSearchActive ? git.filteredChanges : git.changes
        let split = GitWorkspaceModel.splitChanges(source)
        func rows(_ changes: [GitChangeTree.Change]) -> [GitChangeTree.Row] {
            guard !changes.isEmpty else { return [] }
            if git.changesFlat { return GitChangeTree.flatRows(changes) }
            let nodes = GitChangeTree.build(changes)
            let dirs = git.fileSearchActive
                ? GitChangeTree.allDirPaths(in: nodes)
                : git.expandedDirs
            return GitChangeTree.flatten(nodes: nodes, expandedDirs: dirs)
        }
        var sections: [ChangeSection] = []
        if !split.tracked.isEmpty {
            sections.append(ChangeSection(
                id: "tracked",
                title: GitCopy.localized("Tracked"),
                note: nil,
                count: split.tracked.count,
                rows: rows(split.tracked)
            ))
        }
        if !split.untracked.isEmpty {
            sections.append(ChangeSection(
                id: "untracked",
                title: GitCopy.localized("Untracked"),
                note: GitCopy.localized("Staged automatically on commit"),
                count: split.untracked.count,
                rows: rows(split.untracked)
            ))
        }
        return sections
    }

    private var changesHeader: some View {
        let allSelected = dirty > 0 && git.selectedPaths.count == dirty
        let partial = !allSelected && !git.selectedPaths.isEmpty
        let expandLabel = git.allExpanded
            ? GitCopy.localized("Collapse all")
            : GitCopy.localized("Expand all")
        return HStack(spacing: 6) {
            Button {
                if allSelected { git.selectedPaths.removeAll() }
                else { git.selectedPaths = Set(git.allFiles) }
            } label: {
                Image(systemName: allSelected ? "checkmark.square.fill" : (partial ? "minus.square.fill" : "square"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(allSelected || partial ? GitChrome.accentStrong : GitChrome.faint)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .disabled(dirty == 0)
            .help(GitCopy.localized("Select all"))

            gitLeftTabs

            Spacer(minLength: 4)

            if dirty > 0 {
                changesFlatToggle
                if !git.changesFlat {
                    Button {
                        git.toggleExpandAll()
                    } label: {
                        Text(verbatim: expandLabel)
                            .font(Theme.display(12, weight: .medium))
                            .foregroundStyle(GitChrome.accentStrong)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("e", modifiers: .command)
                    .help(GitCopy.localized("Expand or collapse all directories (⌘E)"))
                    .hoverCursor(.pointingHand)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
    }

    private var changesFlatToggle: some View {
        HStack(spacing: 1) {
            flatIconButton(
                systemName: "list.bullet.indent",
                active: !git.changesFlat,
                help: GitCopy.localized("Tree view")
            ) { git.changesFlat = false }
            flatIconButton(
                systemName: "list.bullet",
                active: git.changesFlat,
                help: GitCopy.localized("Flat list")
            ) { git.changesFlat = true }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(GitChrome.track))
    }

    private func flatIconButton(
        systemName: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? GitChrome.ink : GitChrome.faint)
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(active ? GitChrome.trackOn : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var changesList: some View {
        let sections = displayedChangeSections
        return Group {
            if git.fileSearchActive && sections.isEmpty {
                searchEmptyState(title: GitCopy.localized("No matching changed files")) {
                    git.fileQuery = ""
                    fileSearchFocused = true
                }
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                            if index > 0 {
                                Rectangle()
                                    .fill(GitChrome.lineSoft)
                                    .frame(height: 1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                            }
                            changeSectionHeader(section)
                            ForEach(section.rows) { row in
                                changeRow(row)
                            }
                        }
                        if dirty > 0 && !git.allExpanded && !git.changesFlat && !git.fileSearchActive {
                            let split = GitWorkspaceModel.splitChanges(git.changes)
                            Text(GitCopy.collapsedHint(
                                total: dirty,
                                tracked: split.tracked.count,
                                untracked: split.untracked.count
                            ))
                                .font(Theme.display(11))
                                .foregroundStyle(GitChrome.faint)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                                .padding(.bottom, 4)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Section header above each tracked / untracked group: status dot,
    /// title, optional note, and a right-aligned count.
    private func changeSectionHeader(_ section: ChangeSection) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(section.id == "untracked" ? GitChrome.accent : GitChrome.amber)
                .frame(width: 6, height: 6)
            Text(section.title)
                .font(Theme.display(11, weight: .semibold))
                .foregroundStyle(GitChrome.faint)
            if let note = section.note {
                Text(note)
                    .font(Theme.display(11))
                    .foregroundStyle(GitChrome.faint.opacity(0.8))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(verbatim: "\(section.count)")
                .font(Theme.mono(10, weight: .medium))
                .foregroundStyle(GitChrome.faint)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
    }

    @ViewBuilder
    private func changeRow(_ row: GitChangeTree.Row) -> some View {
        let indent = CGFloat(row.depth) * 12
        let isActive = row.idPath == git.activePath
        HStack(spacing: 6) {
            switch row.kind {
            case .dir(let node):
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(GitChrome.faint)
                    .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                    .frame(width: 11)
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(GitChrome.accent)
                    .frame(width: 14)
                Text(highlightTokens(node.name, query: git.fileQuery))
                    .font(Theme.display(12.5))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                diffTotals(row.totals)
            case .file(let change):
                let match = git.fileSearchIndices(for: change.path)
                Button {
                    if git.selectedPaths.contains(change.path) {
                        git.selectedPaths.remove(change.path)
                    } else {
                        git.selectedPaths.insert(change.path)
                    }
                } label: {
                    Image(systemName: git.selectedPaths.contains(change.path)
                          ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(git.selectedPaths.contains(change.path)
                                         ? GitChrome.accentStrong : GitChrome.faint)
                }
                .buttonStyle(.plain)
                .frame(width: 16)
                Text(verbatim: String(change.code))
                    .font(Theme.mono(10.5, weight: .semibold))
                    .foregroundStyle(codeColor(change.code))
                    .frame(width: 11)
                Text(highlightAttr(URL(fileURLWithPath: change.path).lastPathComponent, indices: match?["base"]))
                    .font(Theme.display(12.5))
                    .foregroundStyle(isActive ? GitChrome.ink : GitChrome.ink.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(change.path)
                if git.changesFlat {
                    let dir = (change.path as NSString).deletingLastPathComponent
                    if !dir.isEmpty {
                        Text(highlightAttr(dir, indices: match?["dir"]))
                            .font(Theme.mono(10))
                            .foregroundStyle(GitChrome.faint)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)
                if change.code == "?" {
                    Text(GitCopy.localized("Untracked"))
                        .font(Theme.display(9.5, weight: .medium))
                        .foregroundStyle(GitChrome.accentStrong)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(GitChrome.accentSoft)
                        )
                        .fixedSize()
                } else {
                    diffTotals(row.totals)
                }
            }
        }
        .padding(.leading, 8 + indent)
        .padding(.trailing, 10)
        .frame(height: 31)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isActive ? GitChrome.accentSoft : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            switch row.kind {
            case .dir(let node):
                if !git.fileSearchActive { git.toggleDir(node.path) }
            case .file(let change):
                git.activePath = change.path
                if narrow { detailOpen = true }
            }
        }
    }

    private func diffTotals(_ totals: GitChangeTree.Totals) -> some View {
        HStack(spacing: 5) {
            if totals.insertions > 0 {
                Text(verbatim: "+\(totals.insertions)")
                    .font(Theme.mono(11))
                    .foregroundStyle(GitChrome.mint)
            }
            if totals.deletions > 0 {
                Text(verbatim: "−\(totals.deletions)")
                    .font(Theme.mono(11))
                    .foregroundStyle(GitChrome.red)
            }
            if totals.insertions == 0 && totals.deletions == 0 {
                Text(verbatim: "±")
                    .font(Theme.mono(11))
                    .foregroundStyle(GitChrome.faint)
            }
        }
        .fixedSize()
    }

    private var commitArea: some View {
        let selected = git.selectedPaths.count
        let meta: String = {
            if git.fileSearchActive {
                return String(
                    format: GitCopy.localized("Filtered %d / %d"),
                    git.filteredChanges.count, dirty
                )
            }
            return selected == dirty
                ? String(format: GitCopy.localized("All %d selected"), dirty)
                : String(format: GitCopy.localized("Selected %d / %d"), selected, dirty)
        }()
        return VStack(alignment: .leading, spacing: 7) {
            TextField(
                GitCopy.localized("Commit message… (⌘↵ commit selected)"),
                text: gitBinding(\.message),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(Theme.display(12.5))
            .lineLimit(1...4)
            .focused($commitMessageFocused)
            .disabled(git.isBusy)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(GitChrome.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        commitMessageFocused ? GitChrome.accentStrong.opacity(0.55) : GitChrome.line,
                        lineWidth: 1
                    )
            )
            .onChange(of: git.message) { _, _ in git.messageInvalid = false }
            .onKeyPress(.return, phases: .down) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                runCommit(andPush: press.modifiers.contains(.shift))
                return .handled
            }

            if git.messageInvalid {
                Text(GitCopy.localized("Enter a commit message first."))
                    .font(Theme.display(11))
                    .foregroundStyle(GitChrome.red)
            }

            HStack(spacing: 8) {
                Text(verbatim: meta)
                    .font(Theme.display(11.5))
                    .foregroundStyle(GitChrome.dim)
                    .lineLimit(1)
                Spacer(minLength: 4)
                GitActionButton(
                    title: GitCopy.localized("Commit & Push"),
                    style: .ghost,
                    isDisabled: git.isBusy || selected == 0
                ) { runCommit(andPush: true) }
                GitActionButton(
                    title: GitCopy.localized("Commit"),
                    style: .primary,
                    isDisabled: git.isBusy || selected == 0
                ) { runCommit(andPush: false) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(GitChrome.inset)
        .overlay(alignment: .top) {
            Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
        }
    }

    private func runCommit(andPush: Bool) {
        let trimmed = git.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            git.messageInvalid = true
            commitMessageFocused = true
            return
        }
        guard let snap = git.snapshot, !git.isBusy, !git.selectedPaths.isEmpty else { return }
        git.messageInvalid = false
        git.isBusy = true
        let paths = git.selectedPaths.sorted()
        let behind = syncCounts.behind
        let hasUpstream = snap.hasUpstream
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                GitWorkspaceModel.commitSelected(
                    repo: snap.repoPath, message: trimmed, paths: paths,
                    andPush: andPush, behind: behind, hasUpstream: hasUpstream
                )
            }.value
            git.notice = GitNotice(tone: outcome.ok ? .success : .error, text: outcome.message)
            if outcome.ok || outcome.committed {
                git.message = ""
                git.selectedPaths.removeAll()
                store.refreshGitView()
                await git.reload()
            }
            git.isBusy = false
        }
    }

    // MARK: Diff card

    private var diffCard: some View {
        VStack(spacing: 0) {
            diffHeader
            if (git.isLoading || git.isLoadingDiff) && git.diffLines.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if git.activePath == nil {
                diffEmptyState
            } else if git.diffLines.isEmpty && git.diffRaw.isEmpty {
                diffEmptyText
            } else {
                ScrollView(showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(git.diffLines.enumerated()), id: \.offset) { _, line in
                            diffLine(line)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .gitCard()
    }

    private var diffHeader: some View {
        HStack(spacing: 7) {
            if narrow {
                Button {
                    detailOpen = false
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(GitChrome.dim)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(GitChrome.hover))
                }
                .buttonStyle(.plain)
                .help(GitCopy.localized("Back to changes"))
            }
            if let path = git.activePath,
               let change = git.changes.first(where: { $0.path == path }) {
                Text(verbatim: String(change.code))
                    .font(Theme.mono(10.5, weight: .semibold))
                    .foregroundStyle(codeColor(change.code))
                    .frame(width: 18, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(codeColor(change.code).opacity(0.14))
                    )
                Text(verbatim: GitCopy.changeStatusLabel(change.code))
                    .font(Theme.display(10, weight: .medium))
                    .foregroundStyle(change.code == "?" ? GitChrome.accentStrong : GitChrome.dim)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(change.code == "?" ? GitChrome.accentSoft : GitChrome.inset)
                    )
                    .fixedSize()
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(Theme.display(13, weight: .semibold))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                let dir = (path as NSString).deletingLastPathComponent
                if !dir.isEmpty {
                    Text(verbatim: dir)
                        .font(Theme.mono(11))
                        .foregroundStyle(GitChrome.faint)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(path)
                }
                Spacer(minLength: 4)
                diffTotals(GitChangeTree.Totals(
                    insertions: change.insertions, deletions: change.deletions
                ))
            } else {
                Text(GitCopy.localized("Diff"))
                    .font(Theme.display(13, weight: .semibold))
                    .foregroundStyle(GitChrome.dim)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
    }

    private var diffEmptyState: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(GitChrome.accentSoft)
                Image(systemName: "doc.text")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(GitChrome.accentStrong)
            }
            .frame(width: 48, height: 48)
            Text(GitCopy.localized("Select a changed file to view its diff"))
                .font(Theme.display(13, weight: .semibold))
                .foregroundStyle(GitChrome.ink)
            Text(GitCopy.localized("Clean working tree — nothing to preview"))
                .font(Theme.display(11.5))
                .foregroundStyle(GitChrome.faint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var diffEmptyText: some View {
        Text(GitCopy.localized("No diff available for this file"))
            .font(Theme.display(12))
            .foregroundStyle(GitChrome.faint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func diffLine(_ line: GitDiffParser.Line) -> some View {
        switch line.kind {
        case .meta:
            if line.text.hasPrefix("@@") {
                Text(verbatim: line.text)
                    .font(Theme.mono(11))
                    .foregroundStyle(GitChrome.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(GitChrome.inset.opacity(0.72))
            } else if !isNoiseMeta(line.text) {
                Text(verbatim: line.text)
                    .font(Theme.mono(11))
                    .foregroundStyle(GitChrome.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(height: 22)
            }
        case .context, .add, .del:
            let tint: Color = line.kind == .add ? GitChrome.mint : (line.kind == .del ? GitChrome.red : GitChrome.faint)
            let background: Color = line.kind == .add
                ? GitChrome.mint.opacity(0.10)
                : (line.kind == .del ? GitChrome.red.opacity(0.10) : Color.clear)
            let sign = line.kind == .add ? "+" : (line.kind == .del ? "−" : " ")
            let number = line.newNumber ?? line.oldNumber
            HStack(spacing: 0) {
                Text(verbatim: number.map(String.init) ?? "")
                    .font(Theme.mono(11))
                    .foregroundStyle(GitChrome.faint)
                    .frame(width: 42, alignment: .trailing)
                Text(verbatim: sign)
                    .font(Theme.mono(12, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 20)
                Text(verbatim: line.text)
                    .font(Theme.mono(12))
                    .foregroundStyle(GitChrome.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.trailing, 10)
            }
            .frame(minHeight: 21)
            .background(background)
        }
    }

    private func isNoiseMeta(_ text: String) -> Bool {
        text.hasPrefix("diff --git ") || text.hasPrefix("index ")
            || text.hasPrefix("--- ") || text.hasPrefix("+++ ")
            || text.hasPrefix("new file mode ") || text.hasPrefix("deleted file mode ")
            || text.hasPrefix("\\ No newline")
    }

    // MARK: Inline branch list (expands in flow under the branch row)

    private var branchPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(GitChrome.faint)
                TextField(GitCopy.localized("Search branches / worktrees…"), text: gitBinding(\.branchFilter))
                    .textFieldStyle(.plain)
                    .font(Theme.display(12.5))
                    .foregroundStyle(GitChrome.ink)
                    .focused($branchFilterFocused)
                    .onAppear { branchFilterFocused = true }
                    .onKeyPress(.escape, phases: .down) { _ in handleEscape() }
                    .onKeyPress(.downArrow, phases: .down) { _ in moveBranchHighlight(1); return .handled }
                    .onKeyPress(.upArrow, phases: .down) { _ in moveBranchHighlight(-1); return .handled }
                    .onKeyPress(.return, phases: .down) { _ in
                        if let name = git.highlightedBranch ?? filteredBranches.first?.name {
                            tapBranch(name)
                        }
                        return .handled
                    }
                Text(verbatim: "↑↓↵")
                    .font(Theme.mono(10))
                    .foregroundStyle(GitChrome.faint)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .overlay(alignment: .bottom) {
                Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
            }

            // A pending confirmation normally renders under its own branch row.
            // Without a visible row (the row is filtered out, or the target is a
            // brand-new branch name that is not listed yet) it would otherwise
            // have no view at all — keep the prompt reachable at the top instead.
            if let pending = git.pending, !pendingRowVisible(pending) {
                inlineConfirm(pending)
                    .padding(10)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if filteredBranches.isEmpty && filteredRemoteBranches.isEmpty && filteredWorktrees.isEmpty {
                        Text(GitCopy.localized("No matching branches or worktrees"))
                            .font(Theme.display(12.5))
                            .foregroundStyle(GitChrome.faint)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else {
                        if !filteredBranches.isEmpty {
                            branchSectionHeader(
                                .local,
                                title: GitCopy.localized("Local branches"),
                                count: filteredBranches.count
                            )
                            if isSectionExpanded(.local) {
                                ForEach(filteredBranches, id: \.name) { entry in
                                    branchListRow(entry)
                                }
                            }
                        }
                        if !filteredRemoteBranches.isEmpty {
                            branchSectionHeader(
                                .remote,
                                title: GitCopy.localized("Remote branches"),
                                count: filteredRemoteBranches.count
                            )
                            if isSectionExpanded(.remote) {
                                ForEach(filteredRemoteBranches, id: \.name) { entry in
                                    remoteBranchRow(entry)
                                }
                            }
                        }
                        if !filteredWorktrees.isEmpty {
                            branchSectionHeader(
                                .worktrees,
                                title: GitCopy.localized("Worktrees"),
                                count: filteredWorktrees.count
                            )
                            if isSectionExpanded(.worktrees) {
                                ForEach(filteredWorktrees) { entry in
                                    worktreeRow(entry)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 300)

            if git.creatingBranch {
                HStack(spacing: 6) {
                    TextField(
                        git.newBranchStartPoint.map {
                            String(format: GitCopy.localized("Branch name from %@…"), String($0.prefix(7)))
                        } ?? GitCopy.localized("Branch name…"),
                        text: gitBinding(\.newBranchName)
                    )
                        .textFieldStyle(.plain)
                        .font(Theme.mono(12))
                        .foregroundStyle(GitChrome.ink)
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(GitChrome.card))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(GitChrome.accentStrong, lineWidth: 1)
                        )
                        .focused($newBranchFocused)
                        .onAppear {
                            branchFilterFocused = false
                            newBranchFocused = true
                        }
                        .onKeyPress(.return, phases: .down) { _ in
                            submitNewBranch()
                            return .handled
                        }
                    Button { submitNewBranch() } label: {
                        Text(GitCopy.localized("Create"))
                            .font(Theme.display(12, weight: .semibold))
                            .foregroundStyle(GitChrome.accentStrong)
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                    }
                    .buttonStyle(.plain)
                    .disabled(git.isBusy || git.newBranchName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .overlay(alignment: .top) {
                    Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
                }
            } else {
                HStack(spacing: 6) {
                    Button {
                        git.creatingBranch = true
                        git.newBranchName = ""
                        git.newBranchStartPoint = nil
                        git.renamingBranch = nil
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                            Text(GitCopy.localized("New branch"))
                                .font(Theme.display(12.5, weight: .semibold))
                        }
                        .foregroundStyle(GitChrome.accentStrong)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(GitCopy.localized("New branch"))
                    Button {
                        performFetch()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(GitCopy.localized("Fetch"))
                                .font(Theme.display(12.5, weight: .medium))
                        }
                        .foregroundStyle(GitChrome.dim)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(git.isBusy || git.isRefreshing)
                    .help(GitCopy.localized("Fetch all remotes"))
                    Spacer(minLength: 4)
                    Text(GitCopy.localized("Esc to collapse"))
                        .font(Theme.mono(10))
                        .foregroundStyle(GitChrome.faint)
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .overlay(alignment: .top) {
                    Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
                }
            }
        }
        .gitCard()
        // The branch list only occupies the left column (right edge stops at
        // the seam where the sidebar toggle sits), never the full page width.
        .frame(maxWidth: narrow ? .infinity : treeWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, narrow ? 10 : 14)
        .padding(.bottom, 10)
        .onChange(of: git.branchFilter) { _, _ in git.highlightedBranch = nil }
        .onKeyPress(.escape, phases: .down) { _ in handleEscape() }
    }

    private var filteredBranches: [GitWorkspaceModel.BranchEntry] {
        let query = git.branchFilter.trimmingCharacters(in: .whitespaces).lowercased()
        return (git.snapshot?.branches ?? []).filter { entry in
            query.isEmpty || entry.name.lowercased().contains(query)
        }
    }

    private var filteredRemoteBranches: [GitWorkspaceModel.RemoteBranchEntry] {
        let query = git.branchFilter.trimmingCharacters(in: .whitespaces).lowercased()
        return git.remoteBranches.filter { entry in
            query.isEmpty || entry.name.lowercased().contains(query)
        }
    }

    private var filteredWorktrees: [GitWorkspaceModel.WorktreeEntry] {
        let query = git.branchFilter.trimmingCharacters(in: .whitespaces).lowercased()
        return git.worktrees.filter { entry in
            query.isEmpty
                || entry.branch.lowercased().contains(query)
                || entry.path.lowercased().contains(query)
        }
    }

    /// While a search query is active every matching group stays open so hits
    /// are never hidden behind a folded header.
    private var branchSearchActive: Bool {
        !git.branchFilter.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func isSectionExpanded(_ section: GitBranchSection) -> Bool {
        branchSearchActive || !git.collapsedBranchSections.contains(section)
    }

    private func branchSectionHeader(
        _ section: GitBranchSection,
        title: String,
        count: Int
    ) -> some View {
        let expanded = isSectionExpanded(section)
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                git.toggleBranchSection(section)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(GitChrome.faint)
                    .frame(width: 10)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(verbatim: title)
                    .font(Theme.display(10.5, weight: .semibold))
                    .foregroundStyle(GitChrome.faint)
                Text(verbatim: "\(count)")
                    .font(Theme.mono(10, weight: .semibold))
                    .foregroundStyle(GitChrome.faint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(GitChrome.inset))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(expanded
            ? GitCopy.localized("Collapse group")
            : GitCopy.localized("Expand group"))
        .accessibilityLabel(title)
    }

    private func remoteBranchRow(_ entry: GitWorkspaceModel.RemoteBranchEntry) -> some View {
        let hovering = hoveredRemoteBranch == entry.name
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    if !git.isBusy { tapRemoteBranch(entry.name) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(GitChrome.faint)
                            .frame(width: 15)
                        Text(verbatim: entry.name)
                            .font(Theme.mono(12, weight: .medium))
                            .foregroundStyle(GitChrome.dim)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if !hovering {
                            Text(verbatim: entry.lastActivity)
                                .font(Theme.mono(10.5))
                                .foregroundStyle(GitChrome.faint)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .frame(height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(git.isBusy)
                .help(String(format: GitCopy.localized("Checkout %@ as a local branch"), entry.name))

                remoteBranchActionsMenu(entry)
                    .padding(.trailing, 6)
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering ? GitChrome.hover : Color.clear)
            )
            .onHover { inside in
                hoveredRemoteBranch = inside
                    ? entry.name
                    : (hoveredRemoteBranch == entry.name ? nil : hoveredRemoteBranch)
            }
            .contextMenu { remoteBranchMenuItems(entry) }

            if let pending = git.pending, pendingTarget(pending) == entry.name {
                inlineConfirm(pending)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
            }
        }
    }

    private func branchMenuLabel() -> some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(GitChrome.dim)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(GitChrome.hover))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func localBranchActionsMenu(_ entry: GitWorkspaceModel.BranchEntry) -> some View {
        Menu {
            localBranchMenuItems(entry)
        } label: {
            branchMenuLabel()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(GitCopy.localized("Branch actions"))
        .accessibilityLabel(GitCopy.localized("Branch actions"))
    }

    private func remoteBranchActionsMenu(_ entry: GitWorkspaceModel.RemoteBranchEntry) -> some View {
        Menu {
            remoteBranchMenuItems(entry)
        } label: {
            branchMenuLabel()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(GitCopy.localized("Branch actions"))
        .accessibilityLabel(GitCopy.localized("Branch actions"))
    }

    @ViewBuilder
    private func localBranchMenuItems(_ entry: GitWorkspaceModel.BranchEntry) -> some View {
        let isCurrent = entry.name == branch
        Button {
            if !isCurrent { tapBranch(entry.name) }
        } label: {
            Label(GitCopy.localized("Switch to this branch"), systemImage: "arrow.right.circle")
        }
        .disabled(isCurrent || git.isBusy)
        Button {
            tapMergeBranch(entry.name)
        } label: {
            Label(GitCopy.localized("Merge into current branch"), systemImage: "arrow.triangle.merge")
        }
        .disabled(isCurrent || git.isBusy)
        Button {
            tapRebaseBranch(entry.name)
        } label: {
            Label(GitCopy.localized("Rebase current onto this"), systemImage: "arrow.triangle.branch")
        }
        .disabled(isCurrent || git.isBusy)
        Divider()
        Button {
            beginRename(entry.name)
        } label: {
            Label(GitCopy.localized("Rename branch"), systemImage: "pencil")
        }
        .disabled(git.isBusy)
        Button {
            copyToPasteboard(entry.name, label: entry.name)
        } label: {
            Label(GitCopy.localized("Copy branch name"), systemImage: "doc.on.doc")
        }
        if !isCurrent {
            Divider()
            Button(role: .destructive) {
                git.creatingBranch = false
                git.renamingBranch = nil
                git.pending = .deleteBranch(name: entry.name)
            } label: {
                Label(GitCopy.localized("Delete branch"), systemImage: "trash")
            }
            .disabled(git.isBusy)
        }
    }

    @ViewBuilder
    private func remoteBranchMenuItems(_ entry: GitWorkspaceModel.RemoteBranchEntry) -> some View {
        Button {
            tapRemoteBranch(entry.name)
        } label: {
            Label(GitCopy.localized("Checkout as local branch"), systemImage: "arrow.down.to.line")
        }
        .disabled(git.isBusy)
        Button {
            tapMergeBranch(entry.name)
        } label: {
            Label(GitCopy.localized("Merge into current branch"), systemImage: "arrow.triangle.merge")
        }
        .disabled(git.isBusy)
        Button {
            copyToPasteboard(entry.name, label: entry.name)
        } label: {
            Label(GitCopy.localized("Copy branch name"), systemImage: "doc.on.doc")
        }
        Divider()
        Button(role: .destructive) {
            git.creatingBranch = false
            git.renamingBranch = nil
            git.pending = .deleteRemoteBranch(remote: entry.name)
        } label: {
            Label(GitCopy.localized("Delete remote branch"), systemImage: "trash")
        }
        .disabled(git.isBusy)
    }

    private func worktreeRow(_ entry: GitWorkspaceModel.WorktreeEntry) -> some View {
        let tag: String = entry.isCurrent
            ? GitCopy.localized("Current")
            : (entry.isMain ? GitCopy.localized("Main") : GitCopy.localized("Worktree"))
        return HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 11.5))
                .foregroundStyle(GitChrome.accent)
                .frame(width: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.branch)
                    .font(Theme.mono(12, weight: .semibold))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: abbreviatedPath(entry.path))
                    .font(Theme.mono(10))
                    .foregroundStyle(GitChrome.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            Text(verbatim: tag)
                .font(Theme.mono(9.5, weight: .semibold))
                .foregroundStyle(entry.isCurrent ? GitChrome.accentStrong : GitChrome.faint)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(entry.isCurrent ? GitChrome.accentSoft : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(entry.isCurrent ? Color.clear : GitChrome.line, lineWidth: 1)
                )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .help(entry.path)
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func moveBranchHighlight(_ delta: Int) {
        let names = filteredBranches.map(\.name)
        guard !names.isEmpty else {
            git.highlightedBranch = nil
            return
        }
        if let current = git.highlightedBranch, let idx = names.firstIndex(of: current) {
            git.highlightedBranch = names[(idx + delta + names.count) % names.count]
        } else {
            git.highlightedBranch = delta > 0 ? names.first : names.last
        }
    }

    private func branchListRow(_ entry: GitWorkspaceModel.BranchEntry) -> some View {
        let isCurrent = entry.name == branch
        let isActive = git.highlightedBranch == entry.name
        let hovering = hoveredBranch == entry.name
        let counts = syncCounts
        let isRenaming = git.renamingBranch == entry.name
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                if isRenaming {
                    HStack(spacing: 6) {
                        Image(systemName: isCurrent ? "checkmark" : "arrow.triangle.branch")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isCurrent ? GitChrome.accentStrong : GitChrome.faint)
                            .frame(width: 15)
                        TextField(GitCopy.localized("Branch name…"), text: gitBinding(\.renameBranchText))
                            .textFieldStyle(.plain)
                            .font(Theme.mono(12))
                            .foregroundStyle(GitChrome.ink)
                            .focused($renameBranchFocused)
                            .onAppear {
                                branchFilterFocused = false
                                renameBranchFocused = true
                            }
                            .onKeyPress(.return, phases: .down) { _ in
                                submitRename(entry.name)
                                return .handled
                            }
                            .onKeyPress(.escape, phases: .down) { _ in
                                cancelRename()
                                return .handled
                            }
                        Button {
                            submitRename(entry.name)
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(GitChrome.accentStrong)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .disabled(
                            git.isBusy
                                || git.renameBranchText.trimmingCharacters(in: .whitespaces).isEmpty
                        )
                        Button {
                            cancelRename()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(GitChrome.faint)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 38)
                } else {
                    Button {
                        if !git.isBusy { tapBranch(entry.name) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isCurrent ? "checkmark" : "arrow.triangle.branch")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(isCurrent ? GitChrome.accentStrong : GitChrome.faint)
                                .frame(width: 15)
                            Text(verbatim: entry.name)
                                .font(Theme.mono(12, weight: isCurrent ? .bold : .medium))
                                .foregroundStyle(GitChrome.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if isCurrent {
                                if counts.ahead > 0 {
                                    Text(verbatim: "↑\(counts.ahead)")
                                        .font(Theme.mono(10.5, weight: .semibold))
                                        .foregroundStyle(GitChrome.accent)
                                }
                                if counts.behind > 0 {
                                    Text(verbatim: "↓\(counts.behind)")
                                        .font(Theme.mono(10.5, weight: .semibold))
                                        .foregroundStyle(GitChrome.mint)
                                }
                            }
                            Spacer(minLength: 4)
                            if !hovering {
                                Text(verbatim: entry.lastActivity)
                                    .font(Theme.mono(10.5))
                                    .foregroundStyle(GitChrome.faint)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 8)
                        .frame(height: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(git.isBusy)

                    if hovering && !isCurrent {
                        Button {
                            tapMergeBranch(entry.name)
                        } label: {
                            Text(GitCopy.localized("Merge"))
                                .font(Theme.display(11, weight: .semibold))
                                .foregroundStyle(GitChrome.accentStrong)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(GitChrome.accentSoft)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(git.isBusy)
                    }
                    localBranchActionsMenu(entry)
                        .padding(.trailing, 6)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((hovering || isActive) ? GitChrome.hover : Color.clear)
            )
            .onHover { inside in
                hoveredBranch = inside ? entry.name : (hoveredBranch == entry.name ? nil : hoveredBranch)
            }
            .contextMenu { localBranchMenuItems(entry) }

            if let pending = git.pending, pendingTarget(pending) == entry.name {
                inlineConfirm(pending)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
            }
        }
    }

    private func pendingTarget(_ pending: GitPending) -> String? {
        switch pending {
        case .stashSwitch(let target, _): return target
        case .stashTrack(let remote, _, _): return remote
        case .mergeDirty(let source, _): return source
        case .rebaseDirty(let source, _): return source
        case .deleteBranch(let name): return name
        case .forceDeleteBranch(let name, _): return name
        case .deleteRemoteBranch(let remote): return remote
        default: return nil
        }
    }

    /// Whether the pending prompt will be rendered inline under its own row;
    /// when the row is filtered out or folded away the panel shows it on top.
    private func pendingRowVisible(_ pending: GitPending) -> Bool {
        guard let target = pendingTarget(pending) else { return false }
        if isSectionExpanded(.local), filteredBranches.contains(where: { $0.name == target }) {
            return true
        }
        if isSectionExpanded(.remote), filteredRemoteBranches.contains(where: { $0.name == target }) {
            return true
        }
        return false
    }

    private func tapMergeBranch(_ source: String) {
        guard git.snapshot != nil, !git.isBusy else { return }
        if dirty > 0 {
            git.pending = .mergeDirty(source: source, dirty: dirty)
        } else {
            performMerge(source: source)
        }
    }

    private func tapBranch(_ name: String) {
        guard let snap = git.snapshot, !git.isBusy else { return }
        if name == snap.branch {
            collapseBranchList()
            return
        }
        if dirty > 0 {
            git.pending = .stashSwitch(target: name, dirty: dirty)
        } else {
            performSwitch(name, stash: false)
        }
    }

    /// Clicking a remote branch checks it out: reuses the same-named local
    /// branch when it already exists, otherwise creates a tracking branch.
    private func tapRemoteBranch(_ remote: String) {
        guard let snap = git.snapshot, !git.isBusy else { return }
        let local = GitWorkspaceModel.localBranchName(forRemoteBranch: remote)
        if snap.branches.contains(where: { $0.name == local }) {
            if local == snap.branch {
                collapseBranchList()
                return
            }
            if dirty > 0 {
                git.pending = .stashSwitch(target: local, dirty: dirty)
            } else {
                performSwitch(local, stash: false)
            }
            return
        }
        if dirty > 0 {
            git.pending = .stashTrack(remote: remote, local: local, dirty: dirty)
        } else {
            performCheckoutRemote(remote, local: local, stash: false)
        }
    }

    private func tapRebaseBranch(_ source: String) {
        guard git.snapshot != nil, !git.isBusy else { return }
        if dirty > 0 {
            git.pending = .rebaseDirty(source: source, dirty: dirty)
        } else {
            performRebase(source: source)
        }
    }

    private func beginRename(_ name: String) {
        git.creatingBranch = false
        git.newBranchName = ""
        git.newBranchStartPoint = nil
        git.pending = nil
        git.renamingBranch = name
        git.renameBranchText = name
    }

    private func cancelRename() {
        git.renamingBranch = nil
        git.renameBranchText = ""
        renameBranchFocused = false
    }

    private func submitRename(_ old: String) {
        let new = git.renameBranchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, !git.isBusy else { return }
        cancelRename()
        guard new != old else { return }
        git.runOperation { GitWorkspaceModel.renameBranch(repo: $0.repoPath, from: old, to: new) }
    }

    private func beginCreateBranch(from commit: GitWorkspaceModel.CommitEntry) {
        if !git.branchPickerOpen { toggleBranchList() }
        git.creatingBranch = true
        git.newBranchName = ""
        git.newBranchStartPoint = commit.sha
        git.renamingBranch = nil
        git.pending = nil
    }

    private func submitNewBranch() {
        let name = git.newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !git.isBusy else { return }
        let startPoint = git.newBranchStartPoint
        if dirty > 0 {
            git.pending = .stashCreate(name: name, dirty: dirty)
        } else {
            performCreateBranch(name, stash: false, startPoint: startPoint)
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        git.notice = GitNotice(tone: .success, text: GitCopy.localized("Copied to the clipboard."))
    }

    // MARK: Inline confirm + feedback

    @ViewBuilder
    private func inlineConfirm(_ pending: GitPending) -> some View {
        let isRed: Bool = {
            switch pending {
            case .mergeAborted, .deleteBranch, .forceDeleteBranch, .deleteRemoteBranch:
                return true
            default:
                return false
            }
        }()
        let tint = isRed ? GitChrome.red : GitChrome.amber
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: GitCopy.pendingMessage(pending))
                .font(Theme.display(11.5))
                .foregroundStyle(GitChrome.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                switch pending {
                case .pullThenPush:
                    confirmButton(GitCopy.localized("Pull then push"), style: .amber) {
                        git.pending = nil
                        git.runOperation { GitWorkspaceModel.pullThenPush(repo: $0.repoPath, branch: $0.branch) }
                    }
                case .stashSwitch(let target, _):
                    confirmButton(GitCopy.localized("Stash & switch"), style: .amber) {
                        git.pending = nil
                        performSwitch(target, stash: true)
                    }
                case .stashCreate(let name, _):
                    confirmButton(GitCopy.localized("Stash & create"), style: .amber) {
                        let startPoint = git.newBranchStartPoint
                        git.pending = nil
                        performCreateBranch(name, stash: true, startPoint: startPoint)
                    }
                case .stashTrack(let remote, let local, _):
                    confirmButton(GitCopy.localized("Stash & checkout"), style: .amber) {
                        git.pending = nil
                        performCheckoutRemote(remote, local: local, stash: true)
                    }
                case .mergeDirty(let source, _):
                    confirmButton(GitCopy.localized("Go to commit"), style: .amber) {
                        git.selectLeftTab(.changes)
                        collapseBranchList()
                        commitMessageFocused = true
                    }
                    confirmButton(GitCopy.localized("Merge anyway"), style: .plain) {
                        git.pending = nil
                        performMerge(source: source)
                    }
                case .rebaseDirty(let source, _):
                    confirmButton(GitCopy.localized("Go to commit"), style: .amber) {
                        git.selectLeftTab(.changes)
                        collapseBranchList()
                        commitMessageFocused = true
                    }
                    confirmButton(GitCopy.localized("Rebase anyway"), style: .plain) {
                        git.pending = nil
                        performRebase(source: source)
                    }
                case .deleteBranch(let name):
                    confirmButton(GitCopy.localized("Delete"), style: .danger) {
                        git.pending = nil
                        performDeleteBranch(name, force: false)
                    }
                case .forceDeleteBranch(let name, _):
                    confirmButton(GitCopy.localized("Force delete"), style: .danger) {
                        git.pending = nil
                        performDeleteBranch(name, force: true)
                    }
                case .deleteRemoteBranch(let remote):
                    confirmButton(GitCopy.localized("Delete"), style: .danger) {
                        git.pending = nil
                        performDeleteRemote(remote)
                    }
                case .mergeAborted:
                    confirmButton(GitCopy.localized("Got it"), style: .plain) {
                        git.pending = nil
                    }
                }
                confirmButton(GitCopy.localized("Cancel"), style: .plain) {
                    git.pending = nil
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.30), lineWidth: 1)
        )
    }

    private func confirmButton(
        _ title: String,
        style: GitButtonStyle,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.display(11, weight: .medium))
                .foregroundStyle(confirmForeground(style))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(confirmFill(style))
                )
        }
        .buttonStyle(.plain)
        .disabled(git.isBusy)
    }

    private func confirmForeground(_ style: GitButtonStyle) -> Color {
        switch style {
        case .amber: return Color(nsColor: CircuitPalette.onAmber)
        case .danger: return GitChrome.red
        case .plain: return GitChrome.ink
        }
    }

    private func confirmFill(_ style: GitButtonStyle) -> Color {
        switch style {
        case .amber: return GitChrome.amber
        case .danger: return GitChrome.red.opacity(0.18)
        case .plain: return GitChrome.hover
        }
    }

    private enum GitButtonStyle { case plain, amber, danger }

    @ViewBuilder
    private var noticeToast: some View {
        if let notice = git.notice {
            HStack(spacing: 6) {
                Image(systemName: notice.tone == .error ? "xmark.octagon.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(notice.tone == .error ? GitChrome.red : GitChrome.mint)
                Text(verbatim: notice.text)
                    .font(Theme.display(11.5))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(GitChrome.card)
                    .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 3)
            )
            .overlay(Capsule(style: .continuous).strokeBorder(GitChrome.line, lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .transition(.opacity)
        }
    }

    // MARK: Git actions

    private func performSwitch(_ target: String, stash: Bool) {
        collapseBranchList()
        git.runOperation { GitWorkspaceModel.switchBranch(repo: $0.repoPath, to: target, stash: stash) }
    }

    private func performCreateBranch(_ name: String, stash: Bool, startPoint: String? = nil) {
        collapseBranchList()
        git.runOperation {
            GitWorkspaceModel.createBranch(
                repo: $0.repoPath, name: name, startPoint: startPoint, stash: stash
            )
        }
    }

    private func performCheckoutRemote(_ remote: String, local: String, stash: Bool) {
        collapseBranchList()
        git.runOperation {
            GitWorkspaceModel.checkoutRemoteBranch(
                repo: $0.repoPath, remoteBranch: remote, localName: local, stash: stash
            )
        }
    }

    private func performDeleteBranch(_ name: String, force: Bool) {
        guard let snap = git.snapshot, !git.isBusy else { return }
        git.pending = nil
        git.isBusy = true
        let repo = snap.repoPath
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                GitWorkspaceModel.deleteBranch(repo: repo, name: name, force: force)
            }.value
            if outcome.requiresForce {
                git.pending = .forceDeleteBranch(name: name, message: outcome.message)
            } else {
                git.notice = GitNotice(tone: outcome.ok ? .success : .error, text: outcome.message)
                if outcome.ok {
                    store.refreshGitView()
                    await git.reload()
                }
            }
            git.isBusy = false
        }
    }

    private func performDeleteRemote(_ remote: String) {
        git.pending = nil
        git.runOperation { GitWorkspaceModel.deleteRemoteBranch(repo: $0.repoPath, remoteBranch: remote) }
    }

    private func performFetch() {
        git.runOperation { GitWorkspaceModel.fetchAll(repo: $0.repoPath) }
    }

    private func performMerge(source: String) {
        guard let snap = git.snapshot, !git.isBusy else { return }
        git.pending = nil
        git.isBusy = true
        let repo = snap.repoPath
        let branch = snap.branch
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                GitWorkspaceModel.merge(repo: repo, into: branch, source: source)
            }.value
            if outcome.ok {
                git.notice = GitNotice(tone: .success, text: outcome.message)
            } else {
                git.pending = .mergeAborted(message: outcome.message)
            }
            store.refreshGitView()
            await git.reload()
            git.isBusy = false
        }
    }

    private func performRebase(source: String) {
        guard let snap = git.snapshot, !git.isBusy else { return }
        git.pending = nil
        git.isBusy = true
        let repo = snap.repoPath
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                GitWorkspaceModel.rebase(repo: repo, onto: source)
            }.value
            if outcome.ok {
                git.notice = GitNotice(tone: .success, text: outcome.message)
            } else {
                git.pending = .mergeAborted(message: outcome.message)
            }
            store.refreshGitView()
            await git.reload()
            git.isBusy = false
        }
    }

    private func performCherryPick(_ commit: GitWorkspaceModel.CommitEntry) {
        git.runOperation {
            GitWorkspaceModel.cherryPick(repo: $0.repoPath, sha: commit.sha)
        }
    }

    private func performRevert(_ commit: GitWorkspaceModel.CommitEntry) {
        git.runOperation {
            GitWorkspaceModel.revert(repo: $0.repoPath, sha: commit.sha)
        }
    }

    // MARK: Small pieces

    private func codeColor(_ code: Character) -> Color {
        switch code {
        case "M": return GitChrome.amber
        case "A": return GitChrome.mint
        case "?": return GitChrome.accent
        case "D", "U": return GitChrome.red
        case "R": return GitChrome.violet
        default: return GitChrome.dim
        }
    }
}

private extension GitChangeTree.Row {
    var idPath: String? {
        switch kind {
        case .dir(let node): return node.path
        case .file(let change): return change.path
        }
    }
}
