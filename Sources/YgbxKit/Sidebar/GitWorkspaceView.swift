import AppKit
import SwiftUI

// MARK: - State + copy (testable without SwiftUI)

/// In-place guard-rail decisions for the Git view. Each one is rendered
/// directly underneath the action that triggered it, never as a bottom bar.
enum GitPending: Equatable, Sendable {
    case pullThenPush(branch: String, behind: Int, ahead: Int)
    case stashSwitch(target: String, dirty: Int)
    case stashCreate(name: String, dirty: Int)
    case mergeDirty(source: String, dirty: Int)
    case mergeAborted(message: String)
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
        case .mergeDirty(_, let dirty):
            return String(
                format: localized("%d uncommitted changes may break the merge. Commit first?"),
                dirty
            )
        case .mergeAborted(let message):
            return message
        }
    }

    static func collapsedHint(_ count: Int) -> String {
        String(
            format: localized("Grouped by directory · Click \"Expand all\" or ⌘E to view %d files"),
            count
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
    var branchPickerOpen = false
    var branchFilter = ""
    var highlightedBranch: String?
    var creatingBranch = false
    var newBranchName = ""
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

    var snapshot: GitWorkspaceModel.Snapshot? { viewState?.snapshot }
    var changes: [GitChangeTree.Change] { viewState?.changes ?? [] }
    var nodes: [GitChangeTree.Node] { cachedNodes }
    var rows: [GitChangeTree.Row] { GitChangeTree.flatten(nodes: nodes, expandedDirs: expandedDirs) }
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
        let state = await Task.detached(priority: .userInitiated) {
            GitWorkspaceModel.fetchGitViewState(near: dir, fallbackBranch: fallback)
        }.value
        viewState = state
        let repoPath = state.snapshot.repoPath
        if loadedRepoPath != repoPath {
            loadedRepoPath = repoPath
            expandedDirs.removeAll()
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
    @State private var detailOpen = false
    @FocusState private var branchFilterFocused: Bool
    @FocusState private var newBranchFocused: Bool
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
            if !open { hoveredBranch = nil }
        }
        .task(id: git.notice) { await autoDismissNotice() }
        .overlay(alignment: .bottom) { noticeToast }
        .onKeyPress(.escape, phases: .down) { _ in handleEscape() }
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
    }

    private func collapseBranchList() {
        git.branchPickerOpen = false
        git.branchFilter = ""
        git.highlightedBranch = nil
        git.creatingBranch = false
        git.newBranchName = ""
        git.pending = nil
        branchFilterFocused = false
        newBranchFocused = false
        hoveredBranch = nil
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

            if let error = snap?.error {
                Text(verbatim: error)
                    .font(Theme.display(11.5))
                    .foregroundStyle(GitChrome.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                syncGroup(counts: counts, upstream: upstream, compact: compactSync)
            }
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
            if git.snapshot == nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if dirty == 0 && git.snapshot?.error == nil {
                cleanCard
            } else if narrow {
                if detailOpen {
                    diffCard
                } else {
                    changesCard
                }
            } else if treeCollapsed {
                diffCard
            } else {
                HStack(alignment: .top, spacing: 12) {
                    changesCard
                        .frame(width: treeWidth)
                    diffCard
                }
            }
        }
        .padding(.horizontal, narrow ? 10 : 14)
        .padding(.bottom, narrow ? 10 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var cleanCard: some View {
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
        .gitCard()
    }

    // MARK: Changes card

    private var changesCard: some View {
        VStack(spacing: 0) {
            changesHeader
            changesList
            if dirty > 0 {
                commitArea
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .gitCard()
    }

    private var changesHeader: some View {
        let allSelected = dirty > 0 && git.selectedPaths.count == dirty
        let partial = !allSelected && !git.selectedPaths.isEmpty
        let expandLabel = git.allExpanded
            ? GitCopy.localized("Collapse all")
            : GitCopy.localized("Expand all")
        return HStack(spacing: 8) {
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

            // Everything right of the checkbox is one hit target: the title,
            // count, blank space and the trailing label all toggle expand /
            // collapse. The checkbox keeps its own select-all action.
            Button {
                git.toggleExpandAll()
            } label: {
                HStack(spacing: 8) {
                    Text(GitCopy.localized("Changes"))
                        .font(Theme.display(13, weight: .semibold))
                        .foregroundStyle(GitChrome.ink)
                    if dirty > 0 {
                        Text(verbatim: "\(dirty)")
                            .font(Theme.mono(10.5, weight: .bold))
                            .foregroundStyle(GitChrome.amber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(GitChrome.amber.opacity(0.14)))
                    }
                    Spacer(minLength: 4)
                    if dirty > 0 {
                        Text(verbatim: expandLabel)
                            .font(Theme.display(12, weight: .medium))
                            .foregroundStyle(GitChrome.accentStrong)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(dirty == 0)
            .keyboardShortcut("e", modifiers: .command)
            .help(GitCopy.localized("Expand or collapse all directories (⌘E)"))
            .hoverCursor(dirty > 0 ? .pointingHand : .arrow)
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
    }

    private var changesList: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(git.rows) { row in
                    changeRow(row)
                }
                if dirty > 0 && !git.allExpanded {
                    Text(GitCopy.collapsedHint(dirty))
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
                Text(node.name)
                    .font(Theme.display(12.5))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                diffTotals(row.totals)
            case .file(let change):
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
                Text(URL(fileURLWithPath: change.path).lastPathComponent)
                    .font(Theme.display(12.5))
                    .foregroundStyle(isActive ? GitChrome.ink : GitChrome.ink.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(change.path)
                Spacer(minLength: 4)
                diffTotals(row.totals)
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
                git.toggleDir(node.path)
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
        let meta: String = selected == dirty
            ? String(format: GitCopy.localized("All %d selected"), dirty)
            : String(format: GitCopy.localized("Selected %d / %d"), selected, dirty)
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
                TextField(GitCopy.localized("Search branches…"), text: gitBinding(\.branchFilter))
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
            if let pending = git.pending {
                let target = pendingTarget(pending)
                if target == nil || !filteredBranches.contains(where: { $0.name == target }) {
                    inlineConfirm(pending)
                        .padding(10)
                }
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    if filteredBranches.isEmpty {
                        Text(GitCopy.localized("No matching branches"))
                            .font(Theme.display(12.5))
                            .foregroundStyle(GitChrome.faint)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(filteredBranches, id: \.name) { entry in
                            branchListRow(entry)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 244)

            if git.creatingBranch {
                HStack(spacing: 6) {
                    TextField(GitCopy.localized("Branch name…"), text: gitBinding(\.newBranchName))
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
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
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
                        if !(hovering && !isCurrent) {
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

                if !isCurrent && hovering {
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
                    .padding(.trailing, 8)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((hovering || isActive) ? GitChrome.hover : Color.clear)
            )
            .onHover { inside in
                hoveredBranch = inside ? entry.name : (hoveredBranch == entry.name ? nil : hoveredBranch)
            }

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
        case .mergeDirty(let source, _): return source
        default: return nil
        }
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

    private func submitNewBranch() {
        let name = git.newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !git.isBusy else { return }
        if dirty > 0 {
            git.pending = .stashCreate(name: name, dirty: dirty)
        } else {
            performCreateBranch(name, stash: false)
        }
    }

    // MARK: Inline confirm + feedback

    @ViewBuilder
    private func inlineConfirm(_ pending: GitPending) -> some View {
        let isRed: Bool = {
            if case .mergeAborted = pending { return true }
            return false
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
                        git.pending = nil
                        performCreateBranch(name, stash: true)
                    }
                case .mergeDirty(let source, _):
                    confirmButton(GitCopy.localized("Go to commit"), style: .amber) {
                        collapseBranchList()
                        commitMessageFocused = true
                    }
                    confirmButton(GitCopy.localized("Merge anyway"), style: .plain) {
                        git.pending = nil
                        performMerge(source: source)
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
                .foregroundStyle(style == .amber ? Color(nsColor: CircuitPalette.onAmber) : GitChrome.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(style == .amber ? GitChrome.amber : GitChrome.hover)
                )
        }
        .buttonStyle(.plain)
        .disabled(git.isBusy)
    }

    private enum GitButtonStyle { case plain, amber }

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

    private func performCreateBranch(_ name: String, stash: Bool) {
        collapseBranchList()
        git.runOperation { GitWorkspaceModel.createBranch(repo: $0.repoPath, name: name, stash: stash) }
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

    // MARK: Small pieces

    private func codeColor(_ code: Character) -> Color {
        switch code {
        case "M": return GitChrome.amber
        case "A", "?": return GitChrome.mint
        case "D", "U": return GitChrome.red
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
