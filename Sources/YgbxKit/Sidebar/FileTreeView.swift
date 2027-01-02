import SwiftUI
import AppKit

/// The center column's Files / Git tab view: a three-column layout (prototype
/// `.fv-body`) — narrow tree pane on the left (project identity + branch,
/// search with an inline Docs filter, tree), preview in the middle (image /
/// Markdown / HTML / JSON / plain text with Source / Pretty switch + copy +
/// dismissible outline), outline on the right. Backed by the store-owned
/// `FileTreeModel`.
struct FileTreeView: View {
    let store: WorkspaceStore
    let model: FileTreeModel

    @State private var activationToken = 0
    @State private var query = ""
    @State private var preview = FilePreviewModel()
    @State private var treeCollapsed = false
    @State private var activeOutlineId: String?
    @State private var outlineScrollTarget: OutlineScrollTarget?
    @State private var htmlScrollRequest: HTMLScrollRequest?
    @State private var treeDragStartWidth: CGFloat?
    @State private var isTreeResizeHovering = false
    @State private var pendingPreviewTarget: PendingPreviewTarget?
    @State private var showingUnsavedPrompt = false
    @State private var restoringSelection = false
    @AppStorage("fileTree.treePaneWidth") private var treePaneWidth: Double = 348
    @State private var searchFocused = false
    @State private var docsFilterHovered = false
    @State private var ignoreFilterHovered = false
    @State private var outlineHidden = false
    @State private var locateRequest: LocateRequest?
    @State private var locateToken = 0
    /// Inline rename state shared by tree rows (path = absolute file URL).
    @State private var renamingPath: String?
    @State private var renameText = ""
    /// Pending inline danger confirmation (Move to Trash from the file tree).
    @State private var pendingDanger: FileInlineConfirmation?

    private struct PendingPreviewTarget: Equatable {
        let url: URL?
    }

    /// One "locate current file in tree" click. Carries a token so clicking
    /// again while the request is still pending (or for the same row) still
    /// re-scrolls; consumed once the row is visible.
    private struct LocateRequest: Equatable {
        let id: String
        let token: Int
    }

    private enum PendingResolution {
        case save, discard, cancel
    }

    private static let treePaneMinWidth: CGFloat = 320
    /// Absolute ceiling for the draggable left column. The live ceiling is
    /// smaller when the window cannot spare this much: `maxTreePaneWidth`
    /// always leaves `companionPaneMinWidth` for the preview / diff card.
    private static let treePaneMaxWidth: CGFloat = 720
    private static let companionPaneMinWidth: CGFloat = 320
    /// Room the right-hand card must keep when the left column is dragged.
    static func maxTreePaneWidth(for totalWidth: CGFloat) -> CGFloat {
        let usable = totalWidth - stagePadding * 2
        let dynamic = usable - cardGap - companionPaneMinWidth
        return min(treePaneMaxWidth, max(treePaneMinWidth, dynamic))
    }

    /// Single clamp for dragging and restoring: floor `treePaneMinWidth`,
    /// ceiling `maxTreePaneWidth(for:)`, whole points so mono badges do not
    /// shimmer on sub-pixel boundaries during a drag.
    static func clampTreePaneWidth(_ width: CGFloat, maxWidth: CGFloat) -> CGFloat {
        min(max(width, treePaneMinWidth), max(treePaneMinWidth, maxWidth)).rounded()
    }
    private static let outlinePaneWidth: CGFloat = 156
    /// Cards-on-canvas geometry shared with the prototypes.
    private static let cardGap: CGFloat = 12
    private static let stagePadding: CGFloat = 14
    private static let narrowBreakpoint: CGFloat = 680

    var body: some View {
        fullBody
        .background(GitChrome.canvas)
        .overlay(alignment: .top) {
            if let pending = pendingDanger {
                FileInlineConfirmCard(
                    confirmation: pending,
                    onConfirm: confirmDanger,
                    onCancel: { pendingDanger = nil }
                )
                .padding(.top, 64)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .onAppear {
            activationToken = model.activate(root: store.fileTreeRoot)
            selectDefaultFileIfNeeded()
            syncPreviewToSelection()
            scheduleBackgroundGitSync(reloadIfNeeded: true)
        }
        // Tokened: an animated unmount's late onDisappear must not deactivate
        // the model a newer mount just activated (frozen-tree race).
        .onDisappear {
            preview.flushIfDirty()
            model.deactivate(token: activationToken)
        }
        // Follows the active PROJECT's pinned folder (`worktreePath ??
        // rootDirectory`). A task's `cd` / OSC 7 drift no longer re-roots the
        // tree — only switching projects does.
        .onChange(of: store.fileTreeRoot?.path) { _, newPath in
            model.setRoot(newPath.map { URL(fileURLWithPath: $0) })
            // A query aimed at the previous project must not haunt the next.
            query = ""
            renamingPath = nil
            pendingDanger = nil
            activeOutlineId = nil
            outlineScrollTarget = nil
            htmlScrollRequest = nil
            selectDefaultFileIfNeeded()
            syncPreviewToSelection()
            scheduleBackgroundGitSync(reloadIfNeeded: store.gitWorkspace.snapshot == nil)
        }
        .onChange(of: query) { _, q in
            model.runSearch(q)
        }
        .onChange(of: store.gitViewRefreshToken) { _, _ in
            Task { await store.gitWorkspace.probeRepository(force: true) }
        }
        // HEAD changes from the terminal land in the session's git status
        // first; refresh the cheap probe so the header chip stays in step.
        .onChange(of: sessionBranchForCurrentFolder) { _, _ in
            Task { await store.gitWorkspace.probeRepository(force: true) }
        }
        .onChange(of: model.selectedId) { _, _ in
            if restoringSelection {
                restoringSelection = false
                return
            }
            activeOutlineId = nil
            outlineScrollTarget = nil
            htmlScrollRequest = nil
            syncPreviewToSelection()
        }
        .onChange(of: model.rows) { _, _ in
            selectDefaultFileIfNeeded()
        }
        .onChange(of: model.docsOnly) { _, _ in
            selectDefaultFileIfNeeded()
        }
        .onChange(of: preview.outline) { _, items in
            if activeOutlineId == nil { activeOutlineId = items.first?.id }
        }
        .onChange(of: preview.url) { _, _ in
            outlineHidden = false
        }
        .onChange(of: preview.saveCount) { _, _ in
            store.refreshFileTreeGitDiff()
        }
        .confirmationDialog(
            String(localized: "Unsaved changes", bundle: .ygbxResources),
            isPresented: unsavedPromptBinding,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Save", bundle: .ygbxResources)) {
                resolvePendingPreview(.save)
            }
            Button(String(localized: "Discard Changes", bundle: .ygbxResources), role: .destructive) {
                resolvePendingPreview(.discard)
            }
            Button(String(localized: "Cancel", bundle: .ygbxResources), role: .cancel) {
                resolvePendingPreview(.cancel)
            }
            .keyboardShortcut(.cancelAction)
        } message: {
            Text(String(
                format: String(localized: "Save changes to %@ before switching files?", bundle: .ygbxResources),
                preview.url?.lastPathComponent ?? ""
            ))
        }
        .onKeyPress(KeyEquivalent("g"), phases: .down) { press in
            guard press.modifiers.contains(.command), press.modifiers.contains(.shift) else { return .ignored }
            if store.fileTreePage == .files && isGitTabUnavailable {
                GitCopy.showRepositoryUnavailableNotice()
                return .handled
            }
            store.toggleFileTreePage()
            return .handled
        }
    }

    /// Git subprocesses (numstat diff, repo probe, full snapshot) are useful
    /// but not needed to paint the tree. Starting them a beat after the page
    /// appears keeps the click → first frame path free of competing git I/O.
    private func scheduleBackgroundGitSync(reloadIfNeeded: Bool) {
        Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            store.refreshFileTreeGitDiff()
            await store.gitWorkspace.probeRepository()
            if reloadIfNeeded, store.gitWorkspace.snapshot == nil {
                await store.gitWorkspace.reload()
            }
        }
    }

    /// Dismissing the dialog without a choice (Esc / click outside) behaves
    /// like Cancel: keep the dirty file open and restore the tree selection.
    private var unsavedPromptBinding: Binding<Bool> {
        Binding(
            get: { showingUnsavedPrompt },
            set: { newValue in
                showingUnsavedPrompt = newValue
                if !newValue { cancelPendingPreviewSwitch() }
            }
        )
    }

    // MARK: - Layout

    private var fullBody: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < Self.narrowBreakpoint
            let isGit = store.fileTreePage == .git
            // Only the single-column narrow layout puts the toggle back in
            // flow; every two-pane / clean state keeps it pinned to the seam
            // so it never jumps between states.
            let inlineToggle = narrow
            let maxTreeWidth = Self.maxTreePaneWidth(for: geo.size.width)
            let treeWidth = Self.clampTreePaneWidth(CGFloat(treePaneWidth), maxWidth: maxTreeWidth)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    pageBar(narrow: narrow, inlineToggle: inlineToggle, treeWidth: treeWidth)
                    if isGit {
                        GitWorkspaceView(
                            store: store,
                            treeWidth: treeWidthBinding(maxWidth: maxTreeWidth),
                            treeCollapsed: $treeCollapsed,
                            narrow: narrow
                        ) {
                            store.setFileTreePage(.files)
                        }
                    } else {
                        filesBody(treeWidth: treeWidth, maxTreeWidth: maxTreeWidth)
                    }
                }
                if !inlineToggle {
                    // Sidebar toggle sits centered on the seam between the two
                    // card columns (left card width + half the 12pt gap).
                    sidebarToggleButton
                        .offset(x: treeWidth + 3, y: 11)
                }
            }
        }
    }

    /// Shared top bar above both pages: `[Files | Git n] [refresh]` filling
    /// the left column, with the sidebar toggle pinned over the column seam.
    /// Project actions live as inline icons in the Files tree header beside
    /// the project name instead of the bar.
    private func pageBar(narrow: Bool, inlineToggle: Bool, treeWidth: CGFloat) -> some View {
        let gitState = store.gitWorkspace
        let stretch = !inlineToggle
        let clusterWidth = max(treeWidth - 17, 0)
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                pageSwitcher(stretch: stretch)
                refreshButton(gitState)
            }
            .frame(width: stretch ? clusterWidth : nil, alignment: .leading)
            if inlineToggle {
                sidebarToggleButton
            }
            Spacer(minLength: 0)
            if store.centerFilesFolderId != nil {
                // Quiet keyboard reminder: ⌃⌘E or Esc returns to the terminal
                // — task rows in the sidebar are the pointer route.
                HStack(spacing: 5) {
                    Text(verbatim: ShortcutAction.toggleProjectFiles.currentHint)
                        .font(Theme.mono(10, weight: .semibold))
                        .foregroundStyle(GitChrome.dim)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                                .strokeBorder(GitChrome.line, lineWidth: 1)
                        )
                    Text(String(localized: "Back to Terminal", bundle: .ygbxResources))
                        .font(Theme.mono(10.5))
                        .foregroundStyle(GitChrome.faint)
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, narrow ? 10 : Self.stagePadding)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    private func refreshButton(_ gitState: GitWorkspaceState) -> some View {
        GitCardIconButton(
            systemName: "arrow.clockwise",
            help: String(localized: "Refresh Git status (⌘R)", bundle: .ygbxResources),
            spinning: gitState.isRefreshing,
            isDisabled: gitState.isRefreshing || gitState.isBusy,
            shortcut: "r"
        ) {
            Task { await gitState.refresh() }
        }
    }

    private var sidebarToggleButton: some View {
        GitCardIconButton(
            systemName: "sidebar.left",
            help: String(
                localized: treeCollapsed ? "Expand center sidebar" : "Collapse center sidebar",
                bundle: .ygbxResources
            ),
            active: treeCollapsed
        ) {
            withAnimation(Theme.chromeTransition) { treeCollapsed.toggle() }
        }
    }

    /// Project actions trigger (`⋯`) at the trailing edge of the Files tree
    /// header, beside the folder name. Quiet in-card chrome (matches the
    /// branch chip height) instead of the top bar's 34pt card button.
    private func filesBody(treeWidth: CGFloat, maxTreeWidth: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if !treeCollapsed {
                treePane
                    .frame(width: treeWidth)
                    .frame(maxHeight: .infinity)
                    .gitCard()
                treeResizer(treeWidth: treeWidth, maxTreeWidth: maxTreeWidth)
            }
            previewCard
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gitCard()
        }
        .padding(.horizontal, Self.stagePadding)
        .padding(.bottom, Self.stagePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var previewCard: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                previewHeader
                Rectangle().fill(GitChrome.lineSoft).frame(height: 1)
                previewBody
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsOutline {
                Rectangle().fill(GitChrome.lineSoft).frame(width: 1)
                FileOutlineView(
                    items: preview.outline,
                    activeId: activeOutlineId,
                    onClose: { withAnimation(.easeOut(duration: 0.15)) { outlineHidden = true } }
                ) { item in
                    activateOutline(item)
                }
                .frame(width: Self.outlinePaneWidth)
            }
        }
    }

    /// Read/write view of the shared left-column width: the Git tab drags the
    /// same persisted width as the Files tree resizer.
    private func treeWidthBinding(maxWidth: CGFloat) -> Binding<CGFloat> {
        Binding(
            get: { Self.clampTreePaneWidth(CGFloat(treePaneWidth), maxWidth: maxWidth) },
            set: { proposed in
                treePaneWidth = Double(Self.clampTreePaneWidth(proposed, maxWidth: maxWidth))
            }
        )
    }

    /// Draggable splitter between the tree card and the preview card: an
    /// invisible hit lane in the card gap, wt accent on hover / drag,
    /// persisted width.
    private func treeResizer(treeWidth: CGFloat, maxTreeWidth: CGFloat) -> some View {
        ZStack {
            if isTreeResizeHovering || treeDragStartWidth != nil {
                Capsule()
                    .fill(Color(nsColor: CircuitPalette.wt).opacity(0.85))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
            Color.clear
                .contentShape(Rectangle())
        }
        .frame(width: Self.cardGap)
        .hoverCursor(.resizeLeftRight)
        .onHover { isTreeResizeHovering = $0 }
        .gesture(treeResizeGesture(treeWidth: treeWidth, maxTreeWidth: maxTreeWidth))
    }

    private func treeResizeGesture(treeWidth: CGFloat, maxTreeWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if treeDragStartWidth == nil {
                    treeDragStartWidth = treeWidth
                }
                let proposed = (treeDragStartWidth ?? treeWidth) + value.translation.width
                let clamped = Self.clampTreePaneWidth(proposed, maxWidth: maxTreeWidth)
                treePaneWidth = Double(clamped)
            }
            .onEnded { _ in
                treeDragStartWidth = nil
            }
    }

    private var treePane: some View {
        VStack(spacing: 0) {
            treeHeader
            Rectangle()
                .fill(GitChrome.lineSoft)
                .frame(height: 1)
            HStack(spacing: 6) {
                searchField
                listModeToggle
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            treeContent
        }
    }

    // MARK: - Tree header (project identity + branch + actions)

    /// Repo boundary of the folder the tree points at. Used to keep cached
    /// branch fallbacks from borrowing a branch from a different repository.
    private var treeRepoRootPath: String? {
        guard let root = model.rootURL ?? store.fileTreeRoot else { return nil }
        return GitWatcher.worktreeRoot(near: root)?.path
    }

    /// Live branch from the selected folder's active session (updated by
    /// `GitWatcher` on HEAD changes, commits and branch switches).
    private var sessionBranchForCurrentFolder: String? {
        guard let id = store.selectedFolderId,
              let workspace = store.workspaces.first(where: { $0.id == id }),
              let status = workspace.activeSession?.gitStatus,
              let branch = status.branch, !branch.isEmpty,
              let rootPath = treeRepoRootPath
        else { return nil }
        guard status.repoRoot == nil || status.repoRoot == rootPath else { return nil }
        return branch
    }

    /// Disk-truth branch for a linked worktree, before any status fetch lands.
    private var worktreeDetailBranchForCurrentFolder: String? {
        guard let id = store.selectedFolderId,
              let workspace = store.workspaces.first(where: { $0.id == id }),
              workspace.worktreeParentId != nil,
              let detail = workspace.sidebarWorktreeDetail, !detail.branch.isEmpty,
              let rootPath = treeRepoRootPath,
              URL(fileURLWithPath: detail.path).standardizedFileURL.path == rootPath
        else { return nil }
        return detail.branch
    }

    /// Current branch of the folder shown in the tree — including plain main
    /// repositories, not just linked worktrees. Once the cheap probe has
    /// landed for this folder its result (including "no repository") is
    /// authoritative; before that, repo-scoped cached state fills the gap.
    private var currentBranch: String? {
        let git = store.gitWorkspace
        if git.checkedRepoPath == git.repoDir.path {
            let branch = git.currentFolderBranch ?? git.snapshotBranchForCurrentFolder
            return branch?.isEmpty == true ? nil : branch
        }
        return git.snapshotBranchForCurrentFolder
            ?? sessionBranchForCurrentFolder
            ?? worktreeDetailBranchForCurrentFolder
    }

    private var treeHeader: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GitChrome.accent)
                Text(model.rootURL?.lastPathComponent ?? String(localized: "Files", bundle: .ygbxResources))
                    .font(Theme.display(13, weight: .semibold))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let branch = currentBranch {
                    Button {
                        store.revealGitView(on: store.selectedFolderId)
                    } label: {
                        branchChip(branch)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Open Git view", bundle: .ygbxResources))
                    .accessibilityLabel(Text(verbatim: String.localizedStringWithFormat(
                        String(localized: "Branch %@", bundle: .ygbxResources),
                        branch
                    )))
                }
                Spacer(minLength: 4)
                if let root = model.rootURL {
                    fullHeaderActions(root)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 13)
        .padding(.bottom, 10)
    }

    /// Two flat tabs: the full directory tree and the Git workspace.
    /// `⌘⇧G` flips between them; the badge mirrors the status bar's count.
    private var gitDirtyCount: Int {
        max(store.active?.activeSession?.gitStatus.filesChanged ?? 0, store.fileTree.gitDiff.count)
    }

    /// Known-unavailable after a repository check for the current folder:
    /// the Git tab stays dimmed with an explanation instead of opening and
    /// bouncing back after an async fetch.
    private var isGitTabUnavailable: Bool {
        store.gitWorkspace.isGitUnavailableForCurrentFolder
    }

    private func pageSwitcher(stretch: Bool) -> some View {
        HStack(spacing: 2) {
            pageTab(String(localized: "Files", bundle: .ygbxResources), page: .files, badge: nil, stretch: stretch)
            pageTab(
                String(localized: "Git", bundle: .ygbxResources),
                page: .git,
                badge: gitDirtyCount,
                stretch: stretch,
                isDisabled: isGitTabUnavailable,
                help: isGitTabUnavailable
                    ? String(localized: "Git view unavailable — this folder is not a Git repository", bundle: .ygbxResources)
                    : nil
            )
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(GitChrome.track)
        )
        .frame(maxWidth: stretch ? .infinity : nil, alignment: .leading)
        .fixedSize(horizontal: !stretch, vertical: false)
    }

    private func pageTab(
        _ title: String,
        page: WorkspaceStore.FileTreePage,
        badge: Int?,
        stretch: Bool,
        isDisabled: Bool = false,
        help: String? = nil
    ) -> some View {
        let active = store.fileTreePage == page
        return Button {
            // Keep the button hit-testable so clicking it (or hovering for its
            // tooltip) explains why the Git tab is unavailable.
            guard !isDisabled else {
                if page == .git { GitCopy.showRepositoryUnavailableNotice() }
                return
            }
            guard store.fileTreePage != page else { return }
            withAnimation(.easeOut(duration: 0.12)) { store.setFileTreePage(page) }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(Theme.display(12.5, weight: .semibold))
                if let badge, badge > 0 {
                    Text(verbatim: "\(badge)")
                        .font(Theme.mono(10.5, weight: .bold))
                        .foregroundStyle(GitChrome.amber)
                }
            }
            .foregroundStyle(active ? GitChrome.ink : GitChrome.dim)
            .padding(.horizontal, 13)
            .frame(height: 28)
            .frame(minWidth: stretch ? 58 : 58, maxWidth: stretch ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(active ? GitChrome.trackOn : Color.clear)
                    .shadow(color: Color.black.opacity(active ? 0.12 : 0), radius: 1.5, x: 0, y: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .opacity(isDisabled ? 0.42 : 1)
        }
        .buttonStyle(.plain)
        .help(help ?? title)
        .accessibilityLabel(title)
    }

    private func branchChip(_ branch: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 10, weight: .semibold))
            Text(branch)
                .font(Theme.mono(11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(GitChrome.accentStrong)
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(GitChrome.accentSoft)
        )
        .help(branch)
    }

    /// Quiet icon actions at the trailing edge of the full tree header, right
    /// of the folder name: locate the current file in the tree, then Show in
    /// Finder / Open in IDE / Copy Path (the former `⋯` popover menu).
    private func fullHeaderActions(_ root: URL) -> some View {
        HStack(spacing: 1) {
            // One state-aware button: any open folder → collapse all; all
            // closed → expand all (bounded off-main walk).
            GitInlineIconButton(
                systemName: model.hasExpandedDirectories
                    ? "rectangle.compress.vertical"
                    : "rectangle.expand.vertical",
                help: model.hasExpandedDirectories
                    ? String(localized: "Collapse all folders", bundle: .ygbxResources)
                    : String(localized: "Expand all folders", bundle: .ygbxResources),
                isDisabled: !model.canToggleFoldAll || model.isExpandingAll
            ) {
                model.toggleFoldAll()
            }
            if preview.url != nil {
                GitInlineIconButton(
                    systemName: "scope",
                    help: String(localized: "Locate in file tree", bundle: .ygbxResources)
                ) {
                    locateCurrentFile()
                }
            }
            GitInlineIconButton(
                systemName: "tray",
                help: String(localized: "Show in Finder", bundle: .ygbxResources)
            ) {
                NSWorkspace.shared.activateFileViewerSelecting([root])
            }
            GitInlineIconButton(
                systemName: "chevron.left.forwardslash.chevron.right",
                help: String(localized: "Open in IDE", bundle: .ygbxResources)
            ) {
                openInPreferredIDE(root)
            }
            GitInlineIconButton(
                systemName: "doc.on.doc",
                help: String(localized: "Copy Path", bundle: .ygbxResources)
            ) {
                writeToGeneralPasteboard(root.path)
            }
        }
    }

    /// Opens the repo with the user's editor of record: last "Open in" pick
    /// when it is still installed, else the first installed editor.
    private func openInPreferredIDE(_ root: URL) {
        FileOperations.openInPreferredIDE(root)
    }

    // MARK: - Search + docs filter

    /// One control for search + the Docs filter: the input and the Docs
    /// toggle share a single rounded field so the pane has one compact row
    /// instead of a search box with a second bordered chip stacked under it.
    private var searchField: some View {
        let height: CGFloat = 34
        let radius: CGFloat = 10
        let border = searchFocused
            ? GitChrome.accentStrong.opacity(0.55)
            : GitChrome.line

        return HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(searchFocused ? GitChrome.accentStrong : GitChrome.faint)
                .padding(.leading, 10)

            YgbxSearchField(
                placeholder: String(localized: "Search files / content / paths…", bundle: .ygbxResources),
                text: $query,
                font: YgbxSearchField.displayFont(12.5),
                textColor: NSColor(GitChrome.ink),
                placeholderColor: NSColor(GitChrome.faint),
                isFocused: $searchFocused,
                onSubmit: { submitTreeSearch() },
                onEscape: { query = "" }
            )
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            .padding(.leading, 6)
            .padding(.trailing, 4)

            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(GitChrome.faint)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Clear search", bundle: .ygbxResources))
                .padding(.trailing, 2)
            }

            Rectangle()
                .fill(GitChrome.line)
                .frame(width: 1, height: 16)
                .padding(.trailing, 3)

            docsFilterButton(
                height: height,
                radius: radius,
                accent: GitChrome.accentStrong,
                accentSoft: GitChrome.accentSoft,
                faint: GitChrome.faint,
                hover: GitChrome.hover
            )
            .padding(.trailing, 3)

            // Git repos hide `.gitignore`d entries by default; this eye chip
            // (icon + hidden count) is the only way back to them.
            if model.isGitRepository {
                Rectangle()
                    .fill(GitChrome.line)
                    .frame(width: 1, height: 16)
                    .padding(.trailing, 3)
                ignoreFilterButton(
                    height: height,
                    radius: radius,
                    accent: GitChrome.accentStrong,
                    accentSoft: GitChrome.accentSoft,
                    faint: GitChrome.faint,
                    hover: GitChrome.hover
                )
                .padding(.trailing, 3)
            }
        }
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(GitChrome.inset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    private func docsFilterButton(
        height: CGFloat,
        radius: CGFloat,
        accent: Color,
        accentSoft: Color,
        faint: Color,
        hover: Color
    ) -> some View {
        let help = String(localized: "Show only Markdown / HTML documents", bundle: .ygbxResources)
        return Button {
            toggleDocsFilter()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                    .font(.system(size: 10.5, weight: .medium))
                Text(String(localized: "Docs", bundle: .ygbxResources))
                    .font(Theme.display(11, weight: model.docsOnly ? .semibold : .medium))
                if model.docCount > 0 {
                    Text(verbatim: "\(model.docCount)")
                        .font(Theme.mono(10, weight: .medium))
                        .opacity(0.72)
                }
            }
            .foregroundStyle(model.docsOnly ? accent : faint)
            .padding(.horizontal, 8)
            .frame(height: height - 8)
            .background(
                RoundedRectangle(cornerRadius: radius - 3, style: .continuous)
                    .fill(model.docsOnly ? accentSoft : (docsFilterHovered ? hover : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: radius - 3, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { docsFilterHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(model.docsOnly ? .isSelected : [])
    }

    private func toggleDocsFilter() {
        let next = !model.docsOnly
        withAnimation(.easeOut(duration: 0.15)) {
            model.setDocsOnly(next)
        }
        selectDefaultFileIfNeeded()
    }

    /// Compact eye chip for git-ignored entries: closed-eye + hidden count at
    /// rest, open-eye highlighted while ignored items are shown. Hidden on
    /// non-git folders (the model reports `isGitRepository == false`).
    private func ignoreFilterButton(
        height: CGFloat,
        radius: CGFloat,
        accent: Color,
        accentSoft: Color,
        faint: Color,
        hover: Color
    ) -> some View {
        let hiddenCount = model.ignoredCount
        let help: String = model.showIgnored
            ? String(
                format: String(localized: "Showing %d git-ignored items · Click to hide", bundle: .ygbxResources),
                hiddenCount
            )
            : String(
                format: String(localized: "Hidden %d git-ignored files / folders · Click to show", bundle: .ygbxResources),
                hiddenCount
            )
        return Button {
            toggleIgnoredFilter()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: model.showIgnored ? "eye" : "eye.slash")
                    .font(.system(size: 10.5, weight: .medium))
                if hiddenCount > 0 {
                    Text(verbatim: "\(hiddenCount)")
                        .font(Theme.mono(10, weight: .medium))
                        .opacity(0.72)
                }
            }
            .foregroundStyle(model.showIgnored ? accent : faint)
            .padding(.horizontal, 7)
            .frame(height: height - 8)
            .background(
                RoundedRectangle(cornerRadius: radius - 3, style: .continuous)
                    .fill(model.showIgnored ? accentSoft : (ignoreFilterHovered ? hover : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: radius - 3, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { ignoreFilterHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(model.showIgnored ? .isSelected : [])
    }

    private func toggleIgnoredFilter() {
        withAnimation(.easeOut(duration: 0.15)) {
            model.setShowIgnored(!model.showIgnored)
        }
        selectDefaultFileIfNeeded()
    }

    /// Tree ⇄ flat-list switch beside the search box. Only changes how the
    /// same files are displayed; selection / preview / watchers stay intact.
    private var listModeToggle: some View {
        HStack(spacing: 1) {
            listModeButton(
                systemName: "list.bullet.indent",
                active: !model.isFlatList,
                help: String(localized: "Tree view", bundle: .ygbxResources)
            ) { model.setFlatList(false) }
            listModeButton(
                systemName: "list.bullet",
                active: model.isFlatList,
                help: String(localized: "Flat list", bundle: .ygbxResources)
            ) { model.setFlatList(true) }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).fill(GitChrome.track)
        )
    }

    private func listModeButton(
        systemName: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? GitChrome.ink : GitChrome.faint)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .fill(active ? GitChrome.trackOn : Color.clear)
                        .shadow(color: Color.black.opacity(active ? 0.12 : 0), radius: 1.5, x: 0, y: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - Tree content

    /// True while the tree has nothing to show yet and a listing is on the
    /// way — including the one-frame window before `onAppear` activates the
    /// model for a new root. Drives the loading skeleton so the page switch
    /// responds instantly instead of flashing "Empty folder".
    private var isTreeLoading: Bool {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return model.isSearching && model.searchHits.isEmpty
        }
        guard store.active != nil else { return false }
        if store.fileTreeRoot != nil, model.rootURL == nil { return true }
        if model.isLoading { return true }
        if model.docsOnly, model.isScanningDocs, model.rows.isEmpty { return true }
        if model.isFlatList, model.isScanningFlat, model.rows.isEmpty { return true }
        return false
    }

    @ViewBuilder
    private var treeContent: some View {
        Group {
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResults
            } else if store.active == nil {
                emptyState("square.dashed", String(localized: "No active workspace", bundle: .ygbxResources))
            } else if isTreeLoading {
                loadingState
            } else if model.rootError {
                emptyState("folder.badge.questionmark", String(localized: "Folder unavailable", bundle: .ygbxResources))
            } else if model.rows.isEmpty {
                if model.isGitRepository, !model.showIgnored, model.ignoredCount > 0 {
                    emptyState(
                        "eye.slash",
                        String(localized: "No visible files (git-ignored items hidden)", bundle: .ygbxResources)
                    )
                } else {
                    emptyState(
                        model.docsOnly ? "doc.text" : "folder",
                        model.docsOnly
                            ? String(localized: "No Markdown / HTML documents", bundle: .ygbxResources)
                            : String(localized: "Empty folder", bundle: .ygbxResources)
                    )
                }
            } else {
                treeList
            }
        }
        .animation(.easeOut(duration: 0.16), value: isTreeLoading)
    }

    /// The expanded tree. `ScrollViewReader` + the `selectedId` hop is the
    /// search reveal landing: picking a hit expands its ancestors and this
    /// scrolls the freshly visible row into view.
    private var treeList: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                // spacing 0 keeps the indent guides visually continuous down
                // the column; each row carries its own hover/selected fill.
                LazyVStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        FileTreeRowView(
                            row: row,
                            model: model,
                            store: store,
                            dirtyFileURL: preview.isDirty ? preview.url : nil,
                            flatDir: flatDirectory(for: row),
                            isRenaming: renamingPath == row.id,
                            renameText: $renameText,
                            onRenameSubmit: commitTreeRename,
                            onRenameCancel: cancelTreeRename,
                            contextHandler: treeContextHandler()
                        )
                            .id(row.id)
                    }
                }
                .padding(.horizontal, Theme.space2)
                .padding(.top, Theme.space1)
                .padding(.bottom, Theme.space2)
            }
            .onChange(of: locateRequest) { _, _ in
                consumeLocateRequest(proxy: proxy, rows: model.rows)
            }
            .onChange(of: model.rows) { _, rows in
                consumeLocateRequest(proxy: proxy, rows: rows)
            }
            .onAppear {
                // The tree mounts after search clears / root loads; land on the
                // current selection (default README or a revealed search hit).
                if locateRequest != nil {
                    consumeLocateRequest(proxy: proxy, rows: model.rows)
                } else if let id = model.selectedId {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            // Fresh scroll position when the tree re-roots — offsets from
            // the previous workspace's tree are meaningless here.
            .id(model.rootURL?.path)
        }
    }

    /// In flat-list mode each row shows its relative directory beside the
    /// name; tree rows return nil so nothing changes there.
    private func flatDirectory(for row: FileTreeRow) -> String? {
        guard model.isFlatList, case .entry(let node) = row.kind, !node.isDirectory,
              let root = model.rootURL
        else { return nil }
        let rootPath = root.standardizedFileURL.path
        let path = node.url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return nil }
        let rel = String(path.dropFirst(rootPath.count + 1))
        let dir = (rel as NSString).deletingLastPathComponent
        return dir.isEmpty ? nil : dir
    }

    /// Scroll the requested row into view once it is actually present; the
    /// ancestors may still be listing (async) after `reveal`.
    private func consumeLocateRequest(proxy: ScrollViewProxy, rows: [FileTreeRow]) {
        guard let request = locateRequest, rows.contains(where: { $0.id == request.id }) else { return }
        proxy.scrollTo(request.id, anchor: .center)
        locateRequest = nil
    }

    /// Reveal the previewed file in the tree: leave a search / non-doc filter
    /// that hides it, reopen the collapsed tree pane, expand its ancestors
    /// (`model.reveal`) and scroll the row into view.
    private func locateCurrentFile() {
        guard let url = preview.url ?? model.selectedId.map({ URL(fileURLWithPath: $0) }) else { return }
        if !query.isEmpty {
            query = ""
            searchFocused = false
        }
        if model.docsOnly && !FileTreeSearch.isDocName(url.lastPathComponent) {
            withAnimation(.easeOut(duration: 0.15)) { model.setDocsOnly(false) }
        }
        if treeCollapsed {
            withAnimation(Theme.chromeTransition) { treeCollapsed = false }
        }
        locateToken += 1
        locateRequest = LocateRequest(id: url.standardizedFileURL.path, token: locateToken)
        model.reveal(url)
    }

    /// Search results: path-direct matches (with path meta strip), fuzzy name
    /// / content hits, and the outside-project fallback state.
    @ViewBuilder
    private var searchResults: some View {
        let info = model.searchPathInfo
        if info.mode == .outside {
            FilePathOutsideState(
                info: info,
                projectRoot: model.rootURL?.path ?? store.fileTreeRoot?.path ?? "",
                onSearchBase: { base in
                    query = base
                    searchFocused = true
                },
                onClear: {
                    query = ""
                    searchFocused = true
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.isSearching && model.searchHits.isEmpty {
            loadingState
        } else if model.searchHits.isEmpty {
            emptyState(
                "magnifyingglass",
                model.docsOnly
                    ? String(localized: "No matching documents", bundle: .ygbxResources)
                    : String(localized: "No matching files", bundle: .ygbxResources)
            )
        } else {
            let handler = treeContextHandler()
            let root = model.rootURL ?? store.fileTreeRoot
            let changeByPath = Dictionary(
                store.gitWorkspace.changes.map { ($0.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            VStack(spacing: 0) {
                if info.mode == .path {
                    FilePathSearchMeta(
                        info: info,
                        matchedCount: model.searchHits.count,
                        showsExpandedNote: false,
                        onClear: {
                            query = ""
                            searchFocused = true
                        }
                    )
                }
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(model.searchHits) { hit in
                            let target = treeContextTarget(
                                for: hit.node,
                                root: root,
                                changeByPath: changeByPath
                            )
                            FileSearchHitRow(
                                hit: hit,
                                query: query,
                                contextTarget: target,
                                contextHandler: handler,
                                onPick: {
                                    locateToken += 1
                                    locateRequest = LocateRequest(
                                        id: hit.node.url.standardizedFileURL.path,
                                        token: locateToken
                                    )
                                    model.reveal(hit.node.url)
                                    query = ""
                                }
                            )
                        }
                    }
                    .padding(.horizontal, Theme.space2)
                    .padding(.vertical, Theme.space1)
                }
            }
        }
    }

    /// Return opens / reveals the top match; Esc still clears via the field.
    private func submitTreeSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let root = model.rootURL?.path ?? store.fileTreeRoot?.path ?? ""
        let info = FilePathQuery.parse(trimmed, repoRoot: root)
        if info.mode == .outside { return }
        guard let hit = model.searchHits.first else {
            if !model.isSearching {
                ReplayNotice.show(
                    String(localized: "No matching files", bundle: .ygbxResources),
                    systemName: "magnifyingglass"
                )
            }
            return
        }
        locateToken += 1
        locateRequest = LocateRequest(id: hit.node.url.standardizedFileURL.path, token: locateToken)
        model.reveal(hit.node.url)
        query = ""
    }

    private var loadingState: some View {
        FileTreeLoadingSkeleton()
    }

    private func emptyState(_ symbol: String, _ message: String) -> some View {
        VStack(spacing: Theme.space2) {
            Image(systemName: symbol)
                .font(Theme.sidebarSystem(size: 22, weight: .light))
                .foregroundStyle(Theme.chromeFaint)
            Text(message)
                .font(Theme.sidebarDisplay(12))
                .foregroundStyle(Theme.chromeMuted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, Theme.space4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Preview header

    /// The file can show a side outline right now (before the user's
    /// temporary dismissal).
    private var outlineAvailable: Bool {
        preview.url != nil
            && preview.mode == .pretty
            && (preview.kind == .markdown || preview.kind == .html)
            && !preview.outline.isEmpty
    }

    private var showsOutline: Bool {
        outlineAvailable && !outlineHidden
    }

    private var previewHeader: some View {
        HStack(spacing: 7) {
            if let url = preview.url {
                Image(systemName: previewSymbol(preview.kind))
                    .font(.system(size: 12))
                    .foregroundStyle(GitChrome.dim)
                Text(url.lastPathComponent)
                    .font(Theme.display(13, weight: .semibold))
                    .foregroundStyle(GitChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if preview.isDirty {
                    Text("*")
                        .font(Theme.display(13, weight: .bold))
                        .foregroundStyle(GitChrome.amber)
                        .help(String(localized: "Unsaved changes", bundle: .ygbxResources))
                }
                Text(relativeDirectory(of: url))
                    .font(Theme.mono(11))
                    .foregroundStyle(GitChrome.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(String(localized: "No file selected", bundle: .ygbxResources))
                    .font(Theme.display(13, weight: .semibold))
                    .foregroundStyle(GitChrome.dim)
                Spacer(minLength: 0)
            }

            if preview.isRenderable && preview.url != nil {
                modeToggle
            }
            if outlineAvailable && outlineHidden {
                HoverableIconButton(
                    systemName: "list.bullet",
                    fontSize: 11,
                    size: 24,
                    help: String(localized: "Show outline", bundle: .ygbxResources)
                ) {
                    withAnimation(.easeOut(duration: 0.15)) { outlineHidden = false }
                }
            }
            if preview.canCopySource && preview.url != nil {
                HoverableIconButton(systemName: "doc.on.doc", fontSize: 11, size: 24, help: String(localized: "Copy Source", bundle: .ygbxResources)) {
                    writeToGeneralPasteboard(preview.displayedText)
                }
            }
            if preview.isDirty {
                editActions
            }
            if let saveError = preview.saveError {
                Text(saveError)
                    .font(Theme.display(10))
                    .foregroundStyle(GitChrome.amber)
                    .lineLimit(1)
                    .help(saveError)
            }
            if preview.url != nil {
                Text(preview.kind.tagLabel)
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(GitChrome.faint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .strokeBorder(GitChrome.line, lineWidth: 1)
                    )
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
    }

    /// Save / discard controls shown while a source file has unsaved edits.
    /// ⌘S is also handled inside the NSTextView so it works with the caret in
    /// the editor, not just when a button has focus.
    private var editActions: some View {
        HStack(spacing: 4) {
            Button {
                preview.revert()
            } label: {
                Text(String(localized: "Discard Changes", bundle: .ygbxResources))
                    .font(Theme.display(10.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Theme.chromeHover, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }
            .buttonStyle(.plain)
            .help(String(localized: "Discard unsaved changes", bundle: .ygbxResources))

            Button {
                preview.save()
            } label: {
                Text(String(localized: "Save", bundle: .ygbxResources))
                    .font(Theme.display(10.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: CircuitPalette.wt))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Color(nsColor: CircuitPalette.wt).opacity(0.16),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut("s", modifiers: .command)
            .help(String(localized: "Save file (⌘S)", bundle: .ygbxResources))
        }
    }

    private var modeToggle: some View {
        HStack(spacing: 1) {
            modeButton(.source, title: String(localized: "Source", bundle: .ygbxResources))
            modeButton(.pretty, title: String(localized: "Pretty", bundle: .ygbxResources))
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(Theme.chromeBackground.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
    }

    private func modeButton(_ mode: FilePreviewMode, title: String) -> some View {
        let active = preview.mode == mode
        return Button {
            preview.setMode(mode)
        } label: {
            Text(title)
                .font(Theme.display(10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color(nsColor: CircuitPalette.wt) : Theme.chromeMuted)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(active ? Theme.chromeActive : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .strokeBorder(
                            active ? Color(nsColor: CircuitPalette.wt).opacity(0.25) : Color.clear,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func previewSymbol(_ kind: FilePreviewKind) -> String {
        switch kind {
        case .image: return "photo"
        case .html, .json: return "chevron.left.forwardslash.chevron.right"
        case .markdown, .text: return "doc.text"
        }
    }

    private func relativeDirectory(of url: URL) -> String {
        guard let root = model.rootURL else { return "" }
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else {
            return url.deletingLastPathComponent().path
        }
        let rel = String(path.dropFirst(rootPath.count + 1))
        let dir = (rel as NSString).deletingLastPathComponent
        return dir.isEmpty ? String(localized: "Project root", bundle: .ygbxResources) : dir
    }

    // MARK: - Preview body

    @ViewBuilder
    private var previewBody: some View {
        if preview.isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = preview.errorMessage {
            emptyState("doc.badge.ellipsis", error)
        } else if preview.url == nil {
            emptyState("doc.text", String(localized: "Select a file to preview", bundle: .ygbxResources))
        } else {
            previewContent
                .id(preview.url?.path)
        }
    }

    @ViewBuilder
    private var previewContent: some View {
        switch preview.kind {
        case .image:
            ImagePreviewView(
                image: preview.image,
                caption: "\(preview.url?.lastPathComponent ?? "")\(preview.imageInfo.map { " · \($0)" } ?? "")"
            )
        case .markdown:
            if preview.mode == .source {
                sourceEditor
            } else {
                MarkdownPreviewView(
                    blocks: preview.blocks,
                    scrollTarget: outlineScrollTarget,
                    onActiveHeading: { id in
                        guard let id, activeOutlineId != id else { return }
                        activeOutlineId = id
                    }
                )
            }
        case .html:
            if preview.mode == .source {
                sourceEditor
            } else if let url = preview.url {
                HTMLPreviewView(fileURL: url, scrollRequest: htmlScrollRequest)
            }
        case .json:
            if preview.mode == .source {
                sourceEditor
            } else if let pretty = preview.jsonPretty {
                JSONPrettyPreviewView(pretty: pretty)
            } else {
                sourceEditor
            }
        case .text:
            sourceEditor
        }
    }

    private var sourceEditor: some View {
        VStack(spacing: 0) {
            if preview.truncated {
                Text(String(localized: "File truncated — showing the first 512 KB (read-only)", bundle: .ygbxResources))
                    .font(Theme.display(10.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 5)
                    .background(Theme.chromeHover)
            }
            SourceEditorView(
                text: preview.displayedText,
                editable: preview.isEditable,
                onEdit: { preview.setDraft($0) },
                onSave: { preview.save() }
            )
        }
    }

    private func activateOutline(_ item: FilePreviewOutlineItem) {
        activeOutlineId = item.id
        if preview.kind == .html {
            let index = Int(item.id.replacingOccurrences(of: "html-", with: "")) ?? 0
            htmlScrollRequest = HTMLScrollRequest(index: index, token: (htmlScrollRequest?.token ?? 0) + 1)
        } else {
            outlineScrollTarget = OutlineScrollTarget(id: item.id, token: (outlineScrollTarget?.token ?? 0) + 1)
        }
    }

    // MARK: - Unified file context menu (tree)

    /// Build the shared menu target for a Files-panel node, resolving the
    /// working-tree change (if any) so "View Diff" appears only for changed
    /// files and routes to the Git changes card. Search results pass a
    /// precomputed change map so N hits don't each scan every change.
    private func treeContextTarget(
        for node: FileNode,
        root: URL?,
        changeByPath: [String: GitChangeTree.Change]
    ) -> FileContextTarget {
        let fallbackRoot = root ?? node.url.deletingLastPathComponent()
        var change: GitChangeTree.Change?
        if !node.isDirectory {
            let rootPath = fallbackRoot.standardizedFileURL.path
            let path = node.url.standardizedFileURL.path
            if path.hasPrefix(rootPath + "/") {
                change = changeByPath[String(path.dropFirst(rootPath.count + 1))]
            }
        }
        return FileContextTarget.treeEntry(
            node,
            root: fallbackRoot,
            workingChange: change
        )
    }

    private func treeContextHandler() -> FileContextHandler {
        FileContextHandler(
            canInsertPath: store.active?.activeSession != nil,
            onViewDiff: { target in openDiffInGit(target) },
            onRename: { target in beginTreeRename(target) },
            onRollback: { _ in },
            onTrash: { target in pendingDanger = .trash(target: target) },
            onNotice: { message in
                ReplayNotice.show(message, systemName: "checkmark")
            },
            insertPath: { path in
                store.active?.activeSession?.engine.paste(
                    YgbxShellIntegration.backslashEscape(path)
                )
            }
        )
    }

    /// "View Diff" from a Files-tree row jumps to the Git changes card with
    /// that file selected (clearing a stale changes filter if needed).
    private func openDiffInGit(_ target: FileContextTarget) {
        guard target.kind == .treeFile else { return }
        let git = store.gitWorkspace
        // A stale Changes search/filter from an earlier visit could hide the
        // selected change in the list we are about to reveal.
        if git.fileSearchActive,
           !git.filteredChanges.contains(where: { $0.path == target.relativePath }) {
            git.fileQuery = ""
        }
        git.leftTab = .changes
        git.activePath = target.relativePath
        store.revealGitView()
    }

    private func beginTreeRename(_ target: FileContextTarget) {
        // Moving the file (or a folder containing it) that the preview has
        // unsaved edits for would leave the editor pointing at a stale path.
        if preview.isDirty, let dirtyPath = preview.url?.standardizedFileURL.path {
            let targetPath = target.url.standardizedFileURL.path
            if dirtyPath == targetPath
                || (target.isDirectory && dirtyPath.hasPrefix(targetPath + "/")) {
                ReplayNotice.show(
                    FileRenameError.previewDirty.localizedMessage,
                    systemName: "exclamationmark.triangle"
                )
                return
            }
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            query = ""
            model.reveal(target.url)
        }
        renameText = target.name
        renamingPath = target.url.standardizedFileURL.path
    }

    private func cancelTreeRename() {
        renamingPath = nil
        renameText = ""
    }

    private func commitTreeRename() {
        guard let path = renamingPath else { return }
        let name = renameText
        renamingPath = nil
        renameText = ""
        let url = URL(fileURLWithPath: path)
        guard name != url.lastPathComponent else { return }
        do {
            let newURL = try FileOperations.rename(url, to: name)
            model.noteRenamed(from: url, to: newURL)
            store.refreshGitView()
            ReplayNotice.show(
                String(
                    format: String(localized: "Renamed %@ to %@", bundle: .ygbxResources),
                    url.lastPathComponent, newURL.lastPathComponent
                ),
                systemName: "pencil"
            )
        } catch let error as FileRenameError {
            if error != .unchanged {
                ReplayNotice.show(error.localizedMessage, systemName: "exclamationmark.triangle")
            }
        } catch {
            ReplayNotice.show(
                String(
                    format: String(localized: "Rename failed: %@", bundle: .ygbxResources),
                    error.localizedDescription
                ),
                systemName: "exclamationmark.triangle"
            )
        }
    }

    private func confirmDanger() {
        guard let pending = pendingDanger else { return }
        pendingDanger = nil
        guard case .trash(let target) = pending else { return }
        do {
            try FileOperations.trash(target.url)
            model.noteDeleted(target.url)
            store.refreshGitView()
            ReplayNotice.show(
                String(
                    format: String(localized: "Moved %@ to the Trash", bundle: .ygbxResources),
                    target.name
                ),
                systemName: "trash"
            )
        } catch {
            ReplayNotice.show(
                String(
                    format: String(localized: "Move to Trash failed: %@", bundle: .ygbxResources),
                    error.localizedDescription
                ),
                systemName: "exclamationmark.triangle"
            )
        }
    }

    // MARK: - Selection sync

    /// Load the preview for the current selection. A dirty draft blocks the
    /// switch until the user chooses Save / Discard / Cancel; the tree
    /// selection is restored on Cancel.
    private func syncPreviewToSelection() {
        let target = model.selectedId.map { URL(fileURLWithPath: $0) }
        if preview.isDirty,
           target?.standardizedFileURL.path != preview.url?.standardizedFileURL.path {
            pendingPreviewTarget = PendingPreviewTarget(url: target)
            showingUnsavedPrompt = true
            return
        }
        preview.load(url: target)
    }

    private func resolvePendingPreview(_ resolution: PendingResolution) {
        guard let pending = pendingPreviewTarget else { return }
        switch resolution {
        case .save:
            preview.save()
            if preview.saveError != nil {
                // Write failed (read-only / gone): keep the draft on screen.
                cancelPendingPreviewSwitch()
                return
            }
        case .discard:
            preview.revert()
        case .cancel:
            cancelPendingPreviewSwitch()
            return
        }
        pendingPreviewTarget = nil
        showingUnsavedPrompt = false
        preview.load(url: pending.url)
    }

    private func cancelPendingPreviewSwitch() {
        if let current = preview.url, model.selectedId != current.path {
            restoringSelection = true
            model.selectedId = current.path
        }
        pendingPreviewTarget = nil
        showingUnsavedPrompt = false
    }

    /// Prototype default: README.md at the project root wins, otherwise the
    /// first visible file. Keeps an existing selection when it is still valid
    /// under the current filter.
    private func selectDefaultFileIfNeeded() {
        guard let root = model.rootURL else { return }
        if let current = model.selectedId, FileManager.default.fileExists(atPath: current) {
            let isDoc = FileTreeSearch.isDocName((current as NSString).lastPathComponent)
            if !model.docsOnly || isDoc { return }
        }
        var isDir: ObjCBool = false
        let readme = root.appendingPathComponent("README.md")
        if FileManager.default.fileExists(atPath: readme.path, isDirectory: &isDir), !isDir.boolValue {
            model.selectedId = readme.path
            return
        }
        if let first = model.rows.lazy.compactMap({ row -> String? in
            guard case .entry(let node) = row.kind, !node.isDirectory else { return nil }
            return node.id
        }).first {
            model.selectedId = first
        }
    }
}

/// One fuzzy-search result. Name hits keep the single-line layout (icon, name
/// with matched characters promoted to wt bold, relative directory pinned
/// trailing). Content hits add a second line: `L<line>` + highlighted snippet.
/// Click reveals the hit in the tree and selects it for preview.
private struct FileSearchHitRow: View {
    let hit: FileTreeSearch.Hit
    let query: String
    let contextTarget: FileContextTarget
    let contextHandler: FileContextHandler
    let onPick: () -> Void

    @State private var isHovered = false

    var body: some View {
        Group {
            if hit.isContentMatch {
                VStack(alignment: .leading, spacing: 2) {
                    topRow
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("L\(hit.contentLine ?? 0)")
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeFaint)
                        snippetText
                            .font(Theme.mono(10.5))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.leading, 22)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            } else {
                topRow
                    .padding(.horizontal, 6)
                    .frame(height: 26)
            }
        }
        .background(isHovered ? Theme.chromeHover : .clear)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
        .onHover { isHovered = $0 }
        .contextMenu {
            FileContextMenuContent(target: contextTarget, handler: contextHandler)
        }
        .help(hit.node.url.path)
    }

    private var topRow: some View {
        HStack(spacing: 6) {
            Image(systemName: hit.node.isDirectory ? "folder" : FileTreeLister.symbolName(for: hit.node))
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(hit.node.isDirectory
                    ? Color(nsColor: CircuitPalette.wt)
                    : Theme.chromeMuted)
                .frame(width: 16)
            highlightedName
                .font(Theme.display(12))
                .lineLimit(1)
                .padding(.leading, 4)
            Spacer(minLength: 10)
            dirLabel
                .font(Theme.mono(10))
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    /// Path-direct hits carry offsets into the full relative path; fuzzy name
    /// hits leave `pathIndices` nil and highlight via the greedy subsequence.
    private var dirLabel: Text {
        guard let pathIndices = hit.pathIndices, !hit.relDir.isEmpty else {
            return Text(hit.relDir.isEmpty ? "/" : hit.relDir)
                .foregroundStyle(Theme.chromeFaint)
        }
        var out = Text("")
        for (index, character) in hit.relDir.enumerated() {
            let piece = Text(String(character))
            out = out + (pathIndices.contains(index)
                ? piece.foregroundStyle(Color(nsColor: CircuitPalette.wt)).fontWeight(.bold)
                : piece.foregroundStyle(Theme.chromeFaint))
        }
        return out
    }

    /// Per-character assembly of the greedy match (`FileTreeSearch` walks the
    /// same subsequence for score and indices, so this always highlights a
    /// valid match of the query).
    private var highlightedName: Text {
        let matched: Set<Int>
        if let pathIndices = hit.pathIndices {
            let nameStart = hit.relDir.isEmpty ? 0 : hit.relDir.count + 1
            matched = Set(pathIndices.compactMap { index -> Int? in
                let local = index - nameStart
                return (local >= 0 && local < hit.node.name.count) ? local : nil
            })
        } else {
            matched = FileTreeSearch.matchedIndices(query: query, text: hit.node.name)
        }
        var out = Text("")
        for (i, ch) in hit.node.name.enumerated() {
            let piece = Text(String(ch))
            out = out + (matched.contains(i)
                ? piece.foregroundStyle(Color(nsColor: CircuitPalette.wt)).fontWeight(.bold)
                : piece.foregroundStyle(Theme.chromeForeground))
        }
        return out
    }

    private var snippetText: Text {
        guard let snippet = hit.snippet else { return Text("") }
        guard let range = snippet.range(of: query, options: [.caseInsensitive]) else {
            return Text(snippet).foregroundStyle(Theme.chromeMuted)
        }
        let before = String(snippet[..<range.lowerBound])
        let match = String(snippet[range])
        let after = String(snippet[range.upperBound...])
        return Text(before).foregroundStyle(Theme.chromeMuted)
            + Text(match).foregroundStyle(Color(nsColor: CircuitPalette.wt)).fontWeight(.bold)
            + Text(after).foregroundStyle(Theme.chromeMuted)
    }
}

/// One flattened tree row — indent guides by depth, chevron for directories,
/// icon, name. Single click selects a file (or toggles a directory without
/// stealing the preview selection); double click opens a file with its default
/// app; drag carries the file/folder URL so a drop onto a terminal pane inserts
/// its escaped path (same path as a Finder drag — the pane's
/// `performDragOperation` reads the same `.fileURL`); right click opens the
/// ygbx popover menu.
private struct FileTreeRowView: View {
    let row: FileTreeRow
    let model: FileTreeModel
    let store: WorkspaceStore
    /// The file with unsaved inline edits, marked with `*` in the tree.
    let dirtyFileURL: URL?
    /// Relative directory shown beside the name in flat-list mode.
    var flatDir: String? = nil
    /// Inline rename state (owned by `FileTreeView`, keyed by absolute path).
    var isRenaming: Bool = false
    var renameText: Binding<String> = .constant("")
    var onRenameSubmit: () -> Void = {}
    var onRenameCancel: () -> Void = {}
    /// Shared context-menu handler built by `FileTreeView`.
    var contextHandler: FileContextHandler? = nil

    @State private var isHovered = false
    @State private var lastDirectoryToggle: Date = .distantPast

    /// Per-level indent, and the two fixed lanes every row reserves before its
    /// name: the disclosure chevron and the file/folder glyph. The chevron
    /// gets a lane of its own — drawing it over the glyph (a ZStack with a
    /// negative offset, as the old left-sidebar version did) reads as a stray
    /// "v" glued to the folder.
    private static let indentPerLevel: CGFloat = 12
    private static let chevronColumn: CGFloat = 14
    private static let iconColumn: CGFloat = 16
    /// 8pt scroll inset + this = the header's 14pt leading.
    private static let rowInset: CGFloat = 6

    var body: some View {
        switch row.kind {
        case .entry(let node):
            entryRow(node)
        case .placeholder:
            placeholderRow()
        }
    }

    /// One 1pt guide per ancestor level, full row height, on each ancestor
    /// chevron's centre. `opacity` keeps them a texture, not a grid: at panel
    /// width a hard line per level competes with the names.
    @ViewBuilder
    private func indentGuides(_ depth: Int, active: Bool) -> some View {
        ZStack(alignment: .leading) {
            ForEach(0..<depth, id: \.self) { index in
                Rectangle()
                    .fill(active
                          ? Color(nsColor: CircuitPalette.cyan).opacity(0.32)
                          : Theme.chromeHairline.opacity(0.7))
                    .frame(width: 1)
                    .offset(
                        x: Self.rowInset
                            + CGFloat(index) * Self.indentPerLevel
                            + Self.chevronColumn / 2
                    )
            }
        }
    }

    /// The shared row frame: the caller's leading columns + label (the label
    /// fills the remaining width itself), depth indentation, and the common
    /// padding recipe. The indent
    /// guides draw in a full-height *background* — as HStack siblings they'd
    /// stop at the content height and leave a gap across the vertical
    /// padding of every row, rendering as dashes instead of continuous
    /// lines. Row-kind-specific modifiers (hover fill, gestures, drag) chain
    /// onto the result at the `entryRow` call site.
    private func rowShell<Content: View>(
        selected: Bool = false,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        HStack(spacing: 0) {
            content()
        }
        .frame(height: 28)
        .padding(.leading, Self.rowInset + CGFloat(row.depth) * Self.indentPerLevel)
        .padding(.trailing, Self.rowInset)
        .background(alignment: .leading) { indentGuides(row.depth, active: selected || isHovered) }
        .overlay(alignment: .leading) {
            // Selected-row accent bar (file-tree polish): a quiet 2pt edge
            // that marks the row without competing with the selection fill.
            if selected {
                Capsule()
                    .fill(Color(nsColor: CircuitPalette.cyan).opacity(0.85))
                    .frame(width: 2, height: 16)
                    .offset(x: 1)
            }
        }
    }

    private func entryRow(_ node: FileNode) -> some View {
        let isSelected = model.selectedId == row.id
        let isIgnored = model.isIgnoredNode(node)
        return rowShell(selected: isSelected) {
            // Lane 1: disclosure chevron — directories only, and in its own
            // lane. Files leave it empty so every name starts on one axis.
            ZStack {
                if node.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(chevronColor(selected: isSelected))
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                }
            }
            .frame(width: Self.chevronColumn)
            // Lane 2: glyph. Stroke folders rather than the old filled blob:
            // at the panel's 190–210pt of text width a solid folder outweighed
            // the name it merely labelled.
            Image(systemName: rowSymbol(node))
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(iconColor(node, selected: isSelected, ignored: isIgnored))
                .frame(width: Self.iconColumn)
            // The name takes ALL remaining width (truncating internally) and
            // the badge is fixedSize — during a panel-width drag every frame's
            // layout is then a pure function of the row width. A Spacer + two
            // negotiating Texts re-split compression per frame, which visibly
            // judders the right-pinned badge.
            HStack(spacing: 0) {
                if isRenaming {
                    InlineRenameField(
                        text: renameText,
                        font: Theme.display(12),
                        onSubmit: onRenameSubmit,
                        onCancel: onRenameCancel
                    )
                    .padding(.leading, 2)
                    .layoutPriority(1)
                } else {
                    Text(node.name)
                        .font(Theme.display(12, weight: nameWeight(node: node, selected: isSelected)))
                        .foregroundStyle(nameColor(selected: isSelected, ignored: isIgnored))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 4)
                        .layoutPriority(1)
                    if dirtyFileURL?.standardizedFileURL.path == node.url.standardizedFileURL.path {
                        Text("*")
                            .font(Theme.display(12, weight: .bold))
                            .foregroundStyle(Color(nsColor: CircuitPalette.amber))
                            .padding(.leading, 2)
                            .fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let flatDir {
                Text(verbatim: flatDir)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.leading, 6)
            }
            if isIgnored {
                ignoredTag
            } else {
                diffBadge(node)
            }
        }
        .animation(.easeOut(duration: 0.15), value: row.isExpanded)
        .hoverableRowBackground(isActive: isSelected, isHovered: isHovered)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .contentShape(Rectangle())
        // Drag carries the raw file URL (public.file-url). The terminal pane's
        // `performDragOperation` reads exactly this and backslash-escapes the
        // path, so a tree drag lands identically to a Finder drag.
        .onDrag {
            NSItemProvider(object: node.url as NSURL)
        } preview: {
            dragPreview(node)
        }
        // count:2 must attach before count:1 or the double never recognizes.
        // A double-click on a file also fires the single handler on its
        // first click — select-then-open, same as Finder.
        .onTapGesture(count: 2) {
            if !node.isDirectory { NSWorkspace.shared.open(node.url) }
        }
        .onTapGesture {
            if node.isDirectory {
                // Whether the single-tap fires once or twice for a double-click
                // varies across macOS releases; swallow a second toggle inside
                // the double-click window so a Finder-habit double-click reads
                // as "expand", never an open-shut flicker.
                let now = Date()
                guard now.timeIntervalSince(lastDirectoryToggle) > NSEvent.doubleClickInterval else { return }
                lastDirectoryToggle = now
                withAnimation(.easeOut(duration: 0.12)) {
                    model.toggleExpanded(node)
                }
            } else {
                model.selectedId = row.id
            }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            if let contextHandler {
                FileContextMenuContent(
                    target: contextTarget(node),
                    handler: contextHandler
                )
            }
        }
        .help(node.url.path)
    }

    /// Folders ship as `folder.fill` in the shared lister (the drag chip and
    /// the old sidebar both wanted a solid mark). The row wants the outline:
    /// a filled folder at this width is a grey lozenge the name has to fight.
    private func rowSymbol(_ node: FileNode) -> String {
        node.isDirectory ? "folder" : FileTreeLister.symbolName(for: node)
    }

    /// Chevron tint: quiet at rest, present on hover, legible when selected.
    private func chevronColor(selected: Bool) -> Color {
        if selected { return Theme.chromeForeground.opacity(0.7) }
        return isHovered ? Theme.chromeMuted : Theme.chromeFaint.opacity(0.9)
    }

    /// Glyph tint — folders stay chrome-muted; files carry a quiet type hue
    /// (source = amber, docs = mint, markup = violet, images = red, plain =
    /// muted). Selected rows promote to full foreground so the selection reads
    /// first. `FileTypeTint` holds the extension mapping.
    private func iconColor(_ node: FileNode, selected: Bool, ignored: Bool = false) -> Color {
        if selected { return Theme.chromeForeground }
        if ignored { return Theme.chromeFaint.opacity(0.85) }
        if node.isDirectory { return Theme.chromeMuted }
        if let tint = FileTypeTint.tint(forName: node.name) {
            return tint.opacity(isHovered ? 0.95 : 0.85)
        }
        return isHovered ? Theme.chromeForeground.opacity(0.75) : Theme.chromeMuted.opacity(0.8)
    }

    /// Directories carry the weight (containers read first); the selected row
    /// steps up one weight so the active name stands out.
    private func nameWeight(node: FileNode, selected: Bool) -> Font.Weight {
        if node.isDirectory { return .semibold }
        return selected ? .semibold : .regular
    }

    private func nameColor(selected: Bool, ignored: Bool = false) -> Color {
        if selected { return Theme.chromeForeground }
        if ignored { return Theme.chromeMuted.opacity(isHovered ? 0.95 : 0.82) }
        return Theme.chromeForeground.opacity(isHovered ? 0.95 : 0.86)
    }

    /// Small 「忽略」 pill shown at the trailing edge of git-ignored rows when
    /// the eye toggle is on — replaces the diff badge (ignored files never
    /// carry one).
    private var ignoredTag: some View {
        Text(String(localized: "Ignored", bundle: .ygbxResources))
            .font(Theme.mono(10, weight: .medium))
            .foregroundStyle(Theme.chromeFaint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).fill(Theme.chromeHover))
            .padding(.leading, 6)
            .fixedSize()
    }

    /// Compact chip shown under the cursor while dragging — icon + name on the
    /// chrome surface, so the drag reads as "this file" rather than a snapshot
    /// of the whole hover-highlighted row.
    private func dragPreview(_ node: FileNode) -> some View {
        HStack(spacing: Theme.space1) {
            Image(systemName: rowSymbol(node))
                .font(.system(size: 11))
                .foregroundStyle(Theme.chromeForeground.opacity(0.8))
            Text(node.name)
                .font(Theme.display(12))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
        }
        .padding(.horizontal, Theme.space2)
        .padding(.vertical, Theme.space1)
        .background(Theme.chromeBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.chromeHairline, lineWidth: 1))
    }

    /// Target handed to the shared menu: a Files-tree node plus its working
    /// change (when the Git state already knows one) so View Diff can appear.
    private func contextTarget(_ node: FileNode) -> FileContextTarget {
        let root = model.rootURL ?? store.fileTreeRoot ?? node.url.deletingLastPathComponent()
        return FileContextTarget.treeEntry(
            node,
            root: root,
            changes: store.gitWorkspace.changes
        )
    }

    /// Muted, non-interactive note under an expanded-but-unlistable
    /// directory, indented to match its parent's children.
    private func placeholderRow() -> some View {
        rowShell {
            Color.clear.frame(width: Self.iconColumn, height: 1)
            Text(String(localized: "no access", bundle: .ygbxResources))
                .font(Theme.display(11.5))
                .foregroundStyle(Theme.chromeFaint)
                .lineLimit(1)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Trailing `+X −Y` for a changed file — same tokens and typographic
    /// minus as the status bar's diff segment, so the two read as one
    /// system (the per-file numbers sum to the bar's totals). Collapsed
    /// directories show their subtree total; expanded ones stay quiet and
    /// let the visible children carry the numbers. Binary files (numstat
    /// reports no line counts) show a muted ±.
    @ViewBuilder
    private func diffBadge(_ node: FileNode) -> some View {
        let counts = node.isDirectory
            ? (row.isExpanded ? nil : model.gitDiffDirTotals[row.id])
            : model.gitDiff[row.id]
        if let counts {
            DiffCountBadge(insertions: counts.insertions, deletions: counts.deletions, fontSize: 9.5)
                .opacity(0.8)
                .padding(.leading, 6)
        }
    }
}

/// Immediate feedback while the root listing is in flight: a small status line
/// plus shimmering placeholder rows, so switching to the Files tab visibly
/// reacts on the first frame instead of sitting blank until the disk answers.
/// Reduce Motion keeps the skeleton static (no sweeping highlight).
private struct FileTreeLoadingSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let widths: [CGFloat] = [132, 104, 158, 88, 146, 118, 96]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(String(localized: "Loading files…", bundle: .ygbxResources))
                    .font(Theme.display(11.5))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(widths.enumerated()), id: \.offset) { index, width in
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .fill(Theme.chromeHairline)
                            .frame(width: 12, height: 12)
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .fill(Theme.chromeHairline)
                            .frame(width: width, height: 9)
                            .opacity(1 - Double(index % 3) * 0.14)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 26)
                    .padding(.horizontal, 8)
                }
            }
            .overlay {
                if !reduceMotion {
                    FileTreeShimmerBand()
                        .allowsHitTesting(false)
                        .mask(
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                                        .frame(width: width + 19, height: 9)
                                        .padding(.horizontal, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(height: 26)
                                }
                            }
                            .padding(.top, 4)
                        )
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Sweeping highlight for the loading skeleton, driven by a Core Animation
/// layer instead of a SwiftUI `repeatForever` animation. SwiftUI animation
/// values are evaluated on the main thread and re-enter the hosting view's
/// graph every frame (the same reason the sidebar activity marks moved to CA),
/// which competes with the very listing the skeleton is waiting for.
private struct FileTreeShimmerBand: NSViewRepresentable {
    final class Host: MotionVisibilityHostView {
        private let band = CAGradientLayer()
        private var isAnimating = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            layer?.masksToBounds = true
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.opacity = 0
            layer?.addSublayer(band)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var isFlipped: Bool { true }

        func configure(animated: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let ink = NSColor(Theme.chromeForeground).withAlphaComponent(0.10).cgColor
            band.colors = [NSColor.clear.cgColor, ink, NSColor.clear.cgColor]
            CATransaction.commit()
            guard animated != isAnimating else { return }
            isAnimating = animated
            restart()
        }

        override func layout() {
            super.layout()
            let bandWidth = max(1, bounds.width * 0.45)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: bounds.height)
            band.position = CGPoint(x: -bandWidth / 2, y: bounds.midY)
            CATransaction.commit()
            restart()
        }

        private func restart() {
            band.removeAnimation(forKey: "sweep")
            guard isAnimating, bounds.width > 0 else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                band.opacity = 0
                CATransaction.commit()
                return
            }
            let bandWidth = band.bounds.width
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -bandWidth / 2
            sweep.toValue = bounds.width + bandWidth / 2
            sweep.duration = 1.15
            sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .linear)
            sweep.isRemovedOnCompletion = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.opacity = 1
            CATransaction.commit()
            band.add(sweep, forKey: "sweep")
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.configure(animated: true)
        return view
    }

    func updateNSView(_ nsView: Host, context: Context) {
        nsView.configure(animated: true)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }
}

/// Quiet per-type hue for file glyphs in the tree (file-tree polish). Pure
/// extension → color mapping so category coverage is unit-testable.
enum FileTypeTint {
    private static let code: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "go", "rs",
        "java", "kt", "kts", "c", "cc", "cpp", "h", "hpp", "m", "mm", "rb",
        "php", "cs", "sh", "bash", "zsh", "fish", "lua", "scala", "dart",
        "json", "yaml", "yml", "toml", "xml", "plist", "sql", "gradle",
    ]
    private static let docs: Set<String> = ["md", "markdown", "txt", "rst", "strings", "pdf"]
    private static let markup: Set<String> = ["html", "htm", "css", "scss", "sass", "less", "vue", "svelte"]
    private static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "bmp", "heic", "tiff"]

    static func category(forName name: String) -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { return nil }
        if code.contains(ext) { return "code" }
        if docs.contains(ext) { return "docs" }
        if markup.contains(ext) { return "markup" }
        if images.contains(ext) { return "images" }
        return nil
    }

    @MainActor
    static func tint(forName name: String) -> Color? {
        switch category(forName: name) {
        case "code": return Color(nsColor: CircuitPalette.amber)
        case "docs": return Color(nsColor: CircuitPalette.mint)
        case "markup": return Color(nsColor: CircuitPalette.violet)
        case "images": return Color(nsColor: CircuitPalette.red)
        default: return nil
        }
    }
}
