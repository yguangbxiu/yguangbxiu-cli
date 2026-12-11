import SwiftUI

/// Bundles every modal sheet the sidebar can show so they share one
/// `.sheet(item:)` modifier. `.sheet(isPresented:)` per state would race
/// when switching directly between modes (create → confirm-remove).
private enum SidebarSheet: Identifiable {
    case createSSHWorkspace
    case createWorktree(Workspace)
    case confirmRemoveWorktree(Workspace)
    case confirmCloseOthers(WorkspaceStore.BulkRemovalRequest)
    case confirmCloseSource(WorkspaceStore.CloseSourceRequest)
    case confirmCloseFolderAfterTask(WorkspaceStore.LastTaskFolderCloseRequest)

    var id: String {
        switch self {
        case .createSSHWorkspace: return "create-ssh-workspace"
        case .createWorktree(let ws): return "create-\(ws.id.uuidString)"
        case .confirmRemoveWorktree(let ws): return "remove-\(ws.id.uuidString)"
        case .confirmCloseOthers(let req): return "close-others-\(req.keeping.id.uuidString)"
        case .confirmCloseSource(let req): return "close-source-\(req.source.id.uuidString)"
        case .confirmCloseFolderAfterTask(let req): return "after-task-\(req.id.uuidString)"
        }
    }
}

struct SidebarView: View {
    /// Floor for the user-draggable width. Raised from 220 when the header
    /// gained its fourth action (批量选择): at 220 the two segment labels
    /// (项目 / 会话) wrapped to one character per line, which reads as a bug
    /// rather than as a narrow sidebar. 252 is the measured minimum that keeps
    /// both labels on one line beside four 26pt buttons.
    static let fullWidth: CGFloat = 252
    /// Width a fresh window opens at. The breathing prototype is 306px wide;
    /// 280 keeps most of that room after the shared 44pt meta column and 24pt
    /// mark. 252 remains the hard floor for a dragged sidebar.
    static let defaultWidth: CGFloat = 280
    /// Ceiling for the user-draggable width (`fullWidth` is the
    /// floor — the sidebar only grows from its design width).
    static let maxWidth: CGFloat = 480

    /// Single source for the width policy — floor `fullWidth`, ceiling
    /// `maxWidth`, and whole points (fractional widths land row text on
    /// per-frame-shifting sub-pixel boundaries → the mono diff badges
    /// visibly shimmer during a drag). Shared by the drag gesture and the
    /// state.json restore path so the two can't diverge.
    static func clampWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, fullWidth), maxWidth).rounded()
    }

    // Trailing-edge resize drag. Mirrors the split divider's suspend pattern:
    // begin once per drag (gated), capture the engines so onEnded / the
    // handle's onDisappear end the SAME set.
    @State private var resizeDragStartWidth: CGFloat?
    @State private var sidebarResizeSuspended = false
    @State private var sidebarSuspendedEngines: [any TerminalEngine] = []
    @Bindable var store: WorkspaceStore
    /// Id of the workspace currently being dragged. Set by `.onDrag`, cleared
    /// on drop. Lets each row compute whether the drag origin is above or
    /// below it so the drop indicator can flip edges.
    @State private var draggingWorkspaceId: UUID?
    @State private var dropHover = SidebarDropHover()
    /// Source workspace ids whose worktree subtree the user collapsed.
    /// Default behaviour is expanded — only ids the user explicitly closed
    /// land here. Ephemeral by design: a ygbx relaunch always shows every
    /// worktree on first paint so nothing is hidden by stale state.
    @State private var collapsedParents: Set<UUID> = []
    /// Task row currently doing the prototype's `.task-flash` pulse — set by
    /// 回到当前任务, cleared by its own timer.
    @State private var flashTaskId: UUID?
    @State private var flashResetTask: Task<Void, Never>?
    /// Set only by `presentParkedSheetRequest`; cleared by
    /// `dismissCurrentSheet` or by SwiftUI itself (Esc / ⌘.).
    @State private var sheet: SidebarSheet?

    // MARK: - 批量选择 marquee

    /// Laid-out row boxes, reported only while the mode is on. The marquee
    /// hit-tests against these instead of guessing row heights.
    @State private var bulkRowFrames: [UUID: CGRect] = [:]
    @State private var bulkDragStart: CGPoint?
    @State private var bulkDragCurrent: CGPoint?
    /// What was already gathered when the drag began — every tick recomputes
    /// "baseline ∪ covered", so sliding back off a row un-gathers it.
    @State private var bulkDragBaseline: Set<UUID> = []

    /// Invisible trailing-edge strip that widens the sidebar by drag. A width
    /// drag re-frames every libghostty NSView per frame → SIGWINCH storm
    /// (conda scrollback-wipe, issue #29) without the divider-style
    /// suspension.
    private var resizeHandle: some View {
        DividerHandle(orientation: .horizontal)
            .frame(width: 7)
            .gesture(resizeGesture)
            .onDisappear {
                // Backstop: ⌘⌃S mid-drag unmounts the handle before onEnded
                // can fire — end the captured engines so the suspension
                // refcount stays balanced (mirrors the split divider).
                resizeDragStartWidth = nil
                if sidebarResizeSuspended {
                    sidebarResizeSuspended = false
                    for engine in sidebarSuspendedEngines { engine.endSizePropagationSuspension() }
                    sidebarSuspendedEngines = []
                }
                store.endSidebarResize()
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if resizeDragStartWidth == nil {
                    resizeDragStartWidth = store.sidebarWidth
                    store.beginSidebarResize()
                }
                let proposed = (resizeDragStartWidth ?? store.sidebarWidth) + value.translation.width
                let clamped = Self.clampWidth(proposed)
                guard abs(clamped - store.sidebarWidth) > .ulpOfOne else { return }
                if !sidebarResizeSuspended {
                    sidebarResizeSuspended = true
                    sidebarSuspendedEngines = store.active?.root.allEngines ?? []
                    for engine in sidebarSuspendedEngines { engine.beginSizePropagationSuspension() }
                }
                store.sidebarWidth = clamped
            }
            .onEnded { _ in
                resizeDragStartWidth = nil
                // End + flush once — only when the engine's refcount hits 0
                // (a concurrent zoom / status-bar suspension flushes on ITS
                // own release).
                if sidebarResizeSuspended {
                    sidebarResizeSuspended = false
                    for engine in sidebarSuspendedEngines {
                        engine.endSizePropagationSuspension()
                        if !engine.suspendsSizePropagation { engine.flushSize() }
                    }
                    sidebarSuspendedEngines = []
                }
                store.endSidebarResize()
                store.flushPersistence()
            }
    }

    /// Whether the file tree is the mounted middle surface (files mode — the
    /// workspace list shows otherwise). Single source for the body's content
    /// switch and the folder-drop rejection below: the drop zone must reject
    /// exactly while the tree — whose rows vend `public.file-url` drags — is
    /// what's on screen.
    private var fileTreeIsMounted: Bool {
        store.sidebarContent == .files
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header: 项目 / 会话, locate / sort / open folder, search, status
            // chips. Files mode gives the tree the whole column — it can't
            // host the strip.
            if !fileTreeIsMounted {
                SidebarHeader(
                    store: store,
                    onLocate: { store.requestLocateActiveTask() },
                    onOpenFolder: chooseFolder
                )
            }
            // The file tree and its footer toggle are only meaningful in
            // workspaces mode; files mode gives the tree the whole column.
            if fileTreeIsMounted {
                FileTreeView(store: store, model: store.fileTree)
            } else {
                ScrollViewReader { proxy in
                    list(proxy: proxy)
                }
            }
            Spacer(minLength: 0)
            footer()
        }
        .frame(width: store.sidebarWidth)
        .glassChromeBackground()
        .overlay(alignment: .trailing) { resizeHandle }
        .overlay {
            // Inset from the sidebar edges so the splitter / titlebar don't
            // clip it.
            NewWorkspaceDropOutline(store: store, hover: dropHover)
                .padding(Theme.space2)
        }
        // Files are silently ignored — `GhosttySurfaceView` already handles
        // "drop a file path at the cursor" inside a pane (M5.kk). The outline
        // lights up for any URL drag (SwiftUI's `.dropDestination` can't
        // pre-filter file-vs-folder); file drags release as no-ops.
        .dropDestination(for: URL.self) { urls, _ in
            handleDroppedURLs(urls, tabOpensWorkspace: true)
        } isTargeted: { dropHover.outsideList = $0 && !fileTreeIsMounted }
        .sheet(item: $sheet) { current in
            switch current {
            case .createSSHWorkspace:
                CreateSSHWorkspaceSheet(
                    create: { host in
                        store.addWorkspace(sshRemoteHost: host)
                        dismissCurrentSheet()
                    },
                    dismiss: dismissCurrentSheet
                )
            case .createWorktree(let source):
                CreateWorktreeSheet(
                    source: source,
                    launchTemplates: AgentTemplate.visibleOrdered(model: YgbxSettingsModel.shared),
                    defaultLaunchTemplate: AgentTemplate.defaultLaunchTemplate(model: YgbxSettingsModel.shared)
                        ?? .terminal,
                    // Include every workspace's diskPath, not just worktree
                    // children — if the user opened a worktree directory as
                    // a top-level workspace (Finder drop / ⌘O), adopting it
                    // again would spawn a duplicate row pointing at the same
                    // dir. Source workspaces (the repo root) also belong in
                    // the exclusion set because the adopt picker already
                    // drops them via `sourceRootKey`; including them here is
                    // belt-and-suspenders against multi-source ⌘O scenarios.
                    alreadyAdoptedPaths: Set(
                        store.workspaces.map { $0.diskPath.standardizedFileURL.path }
                    ),
                    create: { request in
                        await store.createWorktree(source: source, request: request)
                    },
                    dismiss: dismissCurrentSheet
                )
            case .confirmRemoveWorktree(let workspace):
                ConfirmRemoveWorktreeSheet(
                    workspace: workspace,
                    confirm: { alsoDelete in
                        if alsoDelete {
                            if let message = await store.removeWorktreeDirectory(workspace) {
                                return .failure(message)
                            }
                        }
                        store.closeWorkspace(workspace)
                        return .success
                    },
                    dismiss: dismissCurrentSheet
                )
            case .confirmCloseOthers(let request):
                ConfirmBulkCloseSheet(
                    statusLabel: String(localized: "CLOSE-OTHERS", bundle: .ygbxResources),
                    headlineText: String.localizedStringWithFormat(
                        String(localized: "keeping %@", bundle: .ygbxResources),
                        request.keeping.title
                    ),
                    subtitleText: bulkSubtitle(
                        closingCount: request.others.count,
                        worktreeCount: request.worktreeOthers.count
                    ),
                    worktreesAmong: request.worktreeOthers,
                    confirm: { alsoDelete in
                        if let message = await store.performCloseOthers(request, alsoDelete: alsoDelete) {
                            return .failure(message)
                        }
                        return .success
                    },
                    dismiss: dismissCurrentSheet
                )
            case .confirmCloseSource(let request):
                ConfirmBulkCloseSheet(
                    statusLabel: String(localized: "CLOSE-WORKSPACE", bundle: .ygbxResources),
                    headlineText: String.localizedStringWithFormat(
                        String(localized: "closing %@", bundle: .ygbxResources),
                        request.source.title
                    ),
                    subtitleText: bulkSubtitle(
                        closingCount: request.worktrees.count + 1,
                        worktreeCount: request.worktrees.count
                    ),
                    worktreesAmong: request.worktrees,
                    confirm: { alsoDelete in
                        if let message = await store.performCloseSource(request, alsoDelete: alsoDelete) {
                            return .failure(message)
                        }
                        return .success
                    },
                    dismiss: dismissCurrentSheet
                )
            case .confirmCloseFolderAfterTask(let request):
                ConfirmCloseFolderSheet(
                    request: request,
                    confirm: {
                        store.confirmCloseAfterLastTask()
                        dismissCurrentSheet()
                    },
                    dismiss: {
                        store.keepFolderAfterLastTask()
                        dismissCurrentSheet()
                    }
                )
            }
        }
        // onChange takes a request made while the sidebar is up; onAppear
        // one parked while it was hidden.
        .onChange(of: store.pendingRemovalRequest?.id) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCreateWorktreeRequest?.id) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCreateSSHWorkspaceRequest) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCloseOthersRequest?.keeping.id) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCloseSourceRequest?.source.id) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingLastTaskFolderClose?.id) { _, _ in presentParkedSheetRequest() }
        .onAppear { presentParkedSheetRequest() }
        // ⌘W while a sheet is key (AppDelegate can't reach the sheet's
        // `@State` directly) — cancel it exactly like its cancel button.
        .onChange(of: store.sheetDismissRequest) { _, _ in
            dismissCurrentSheet()
        }
    }

    /// Present whatever the store parked and empty its slot in the same step
    /// (the `revealWorkspaceForRename` shape). Esc / ⌘. dismiss through
    /// SwiftUI without running any ygbx code, so a slot left for the
    /// dismissal to clear would stay filled, and the next same-value request
    /// would never fire onChange.
    private func presentParkedSheetRequest() {
        if store.pendingCreateSSHWorkspaceRequest {
            store.pendingCreateSSHWorkspaceRequest = false
            sheet = .createSSHWorkspace
        }
        if let workspace = store.pendingCreateWorktreeRequest {
            store.pendingCreateWorktreeRequest = nil
            sheet = .createWorktree(workspace)
        }
        if let workspace = store.pendingRemovalRequest {
            store.pendingRemovalRequest = nil
            sheet = .confirmRemoveWorktree(workspace)
        }
        if let request = store.pendingCloseOthersRequest {
            store.pendingCloseOthersRequest = nil
            sheet = .confirmCloseOthers(request)
        }
        if let request = store.pendingCloseSourceRequest {
            store.pendingCloseSourceRequest = nil
            sheet = .confirmCloseSource(request)
        }
        if let request = store.pendingLastTaskFolderClose {
            store.pendingLastTaskFolderClose = nil
            sheet = .confirmCloseFolderAfterTask(request)
        }
    }

    private func dismissCurrentSheet() {
        sheet = nil
    }

    /// Shared subtitle string between the two bulk-close flows — folds
    /// pluralisation into one place so the count never reads as
    /// "1 workspaces" or "1 worktrees".
    private func bulkSubtitle(closingCount: Int, worktreeCount: Int) -> String {
        String.localizedStringWithFormat(
            String(
                localized: "%d workspace(s) will close · %d worktree(s)",
                bundle: .ygbxResources
            ),
            closingCount,
            worktreeCount
        )
    }

    /// True when `workspace` is a top-level source workspace *and* its
    /// cwd is inside a git repo. Worktree rows are excluded (worktree
    /// nesting isn't supported); non-git workspaces (e.g. `~/Downloads`
    /// opened as a workspace) hide the menu item so users never see an
    /// option that can only error.
    private func canCreateWorktree(from workspace: Workspace) -> Bool {
        guard workspace.worktreeParentId == nil else { return false }
        return GitWatcher.findGitDir(near: workspace.workingDirectory) != nil
    }

    /// The header's ＋ — "new project" is "pick a folder", because a project
    /// IS a folder. Opening one that is already open focuses it instead of
    /// adding a second identical row (`addWorkspace` dedupes per directory).
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.title = String(localized: "Open Folder", bundle: .ygbxResources)
        panel.message = String(localized: "Choose a folder to open as a workspace.", bundle: .ygbxResources)
        for url in panel.runModal() == .OK ? panel.urls : [] {
            store.addWorkspace(workingDirectory: url)
        }
    }

    /// Pinned bottom bar. Two segments toggling between the workspace list
    /// and the active workspace's file tree.
    @ViewBuilder
    private func footer() -> some View {
        Rectangle().fill(Theme.chromeSeparator).frame(height: 1)
        HStack(spacing: Theme.chromeControlSpacing) {
            segment(.workspaces, systemName: "rectangle.stack", help: "Workspaces")
            segment(.files, systemName: "folder", help: "Files")
            Spacer(minLength: 0)
        }
        // The first segment is 26pt wide; align its centre to the shared
        // sidebar axis while preserving the button's generous hit target.
        .padding(.leading, Theme.sidebarLeadingIconCenterX - Theme.chromeFooterSegmentWidth / 2)
        .padding(.trailing, Theme.chromeBarEdgeInset)
        .padding(.vertical, Theme.chromeBottomBarVerticalPadding)
    }

    private func segment(_ content: SidebarContent, systemName: String, help: String) -> some View {
        FooterSegment(
            systemName: systemName,
            isActive: store.sidebarContent == content,
            help: help
        ) {
            withAnimation(Theme.chromeTransition) {
                switch content {
                case .files:
                    // This segment means "show THIS project's folder", so it
                    // goes through `revealFileTree()` with no root: that drops
                    // any temporary repo root the diff pill's "Show in File
                    // Tree" parked on the store. Cleared only when the sidebar
                    // left files mode before, so clicking the one obvious way
                    // back did nothing while the tree sat on the repo root.
                    store.revealFileTree()
                case .workspaces:
                    store.setSidebarContent(.workspaces)
                }
            }
        }
    }

    /// URLs released on the sidebar. Finder folders open as workspaces. A tab
    /// (it names itself with a URL too, see `TabDrag`) gets a workspace of
    /// its own — unless it was released inside the workspace list, where
    /// just missing a row should do nothing.
    private func handleDroppedURLs(_ urls: [URL], tabOpensWorkspace: Bool) -> Bool {
        // The file tree's rows vend public.file-url drags (a folder row
        // looks exactly like a Finder drag) and the tree renders inside
        // this very drop zone — reject drops while it's mounted so a
        // tree drag released over the sidebar bounces back instead of
        // minting a workspace. Everywhere the workspace LIST shows —
        // workspaces mode, any window — Finder folders still land.
        guard !fileTreeIsMounted else { return false }
        if let tabId = urls.lazy.compactMap(TabDrag.tabId(from:)).first {
            defer { store.tabDragEnded() }
            guard tabOpensWorkspace else { return false }
            return withAnimation(.easeInOut(duration: 0.18)) {
                store.handleTabDropOnNewWorkspace(droppedId: tabId)
            }
        }
        let folders = urls.filter(isDirectory)
        guard !folders.isEmpty else { return false }
        for folder in folders {
            store.addWorkspace(workingDirectory: folder)
        }
        return true
    }

    /// True while the header is narrowing the list — search text or a status
    /// chip. Projects force-expand and worktrees step aside, like the
    /// prototype's `openByQuery`.
    private var isNarrowing: Bool {
        !store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || store.sidebarFilter != .all
    }

    private func list(proxy: ScrollViewProxy) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 3) {
                if store.sidebarViewDimension == .conversation {
                    SidebarConversationList(store: store, flashingId: flashTaskId)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    projectRows
                }
                // One 已归档 fold for the whole window, below whichever list
                // is showing — not one inside every project.
                SidebarArchiveSection(store: store)
            }
            // Source-list rows use an 8pt hover-fill inset. Their own 8pt
            // content inset then places the 20pt mark at x = 16...36. The
            // 40pt header already owns the vertical separation above the
            // source list, so don't double that gap with extra top padding.
            .padding(.horizontal, Theme.space2)
            .padding(.bottom, Theme.space2)
            // The gaps and margins around the rows. Same as the rest of the
            // sidebar for Finder folders; for a tab, see `handleDroppedURLs`.
            .dropDestination(for: URL.self) { urls, _ in
                handleDroppedURLs(urls, tabOpensWorkspace: false)
            } isTargeted: { dropHover.insideList = $0 }
        }
        // 批量选择: rows report their boxes in this space, and the marquee
        // gesture draws in the same one — mixing spaces would put the band a
        // scroll-offset away from the rows it is covering.
        .coordinateSpace(.named(BulkListSpace.name))
        .onPreferenceChange(BulkRowFramePreference.self) { frames in
            if frames != bulkRowFrames { bulkRowFrames = frames }
        }
        .simultaneousGesture(bulkMarqueeGesture)
        .overlay(alignment: .topLeading) { bulkMarqueeLayer }
        // ⌘⇧R parks the active workspace on the store; reveal its row so the
        // row's own rename popover can open. onChange catches a request made
        // while the sidebar is up; onAppear catches one parked while the
        // sidebar was hidden (SidebarView mounts only after the reveal).
        .onChange(of: store.pendingRenameWorkspace?.id) { _, _ in
            revealWorkspaceForRename(using: proxy)
        }
        // 回到当前任务 parks a token; scroll + flash happen here because the
        // scroll view lives here. onChange for a visible sidebar, onAppear for
        // one the request just revealed.
        .onChange(of: store.pendingLocateRequest) { _, _ in
            performLocate(using: proxy)
        }
        // ↑↓ walks the results; the list has to follow, or the cursor moves
        // off screen and the gesture reads as "nothing happened".
        .onChange(of: store.sidebarSearchSelectionId) { _, id in
            guard let id else { return }
            DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
        }
        // A new needle resolves to the first result; bring it into view too.
        .onChange(of: store.sidebarQuery) { _, _ in
            guard store.isSidebarNarrowing,
                  let id = store.resolvedSidebarSearchSelectionId else { return }
            DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
        }
        .onAppear {
            revealWorkspaceForRename(using: proxy)
            performLocate(using: proxy)
        }
        // Keyboard / palette / inbox selection can land on a row that's
        // scrolled away or folded under a collapsed source — bring it on
        // screen, including when the list remounts (sidebar shown again,
        // files → workspaces).
        .background {
            ActiveWorkspaceRevealer(store: store) { reveal($0, using: proxy) }
        }
    }

    // MARK: - 项目 dimension

    /// The project tree: pinned group, then 全部项目. Sorting happens inside
    /// each group so pinning stays the one thing that crosses the boundary.
    @ViewBuilder
    private var projectRows: some View {
        // `.group-label` — pinned projects (and their worktrees) in 已置顶,
        // the rest in 全部项目. Manual order is preserved inside a group;
        // 创建顺序 / 最近结束 re-sort it. The grouping lives in
        // `SidebarListRules` because `⌥⌘N` counts the same rows: one order,
        // two readers.
        let groups = SidebarListRules.folderGroups(
            workspaces: store.workspaces,
            sort: store.sidebarSort,
            filter: store.sidebarFilter,
            query: store.sidebarQuery,
            scope: store.sidebarSearchScope
        )
        // ⌘-hold chips. Folders count top to bottom across both groups, so
        // `⌥⌘3` is the third row on screen whatever the grouping did.
        let folderLabels = SidebarKeyHints.labels(for: groups.ordered.map(\.id), folder: true)
        // Resolved once per render: narrowing hands the selected chrome to this
        // id, and every folder's tree receives the same answer.
        let searchPick = store.resolvedSidebarSearchSelectionId

        if groups.visibleIsEmpty && (groups.isNarrowing || groups.topLevelCount == 0) {
            SidebarEmptyLabel(text: "没有匹配的任务")
        } else {
            if !groups.pinned.isEmpty {
                SidebarGroupLabel(title: "已置顶")
                ForEach(groups.pinned, id: \.workspace.id) { entry in
                    workspaceTree(
                        parent: entry.workspace,
                        parentIndex: entry.index,
                        keyLabel: folderLabels[entry.workspace.id],
                        searchPick: searchPick
                    )
                }
            }
            if !groups.others.isEmpty {
                SidebarGroupLabel(title: "全部项目")
                ForEach(groups.others, id: \.workspace.id) { entry in
                    workspaceTree(
                        parent: entry.workspace,
                        parentIndex: entry.index,
                        keyLabel: folderLabels[entry.workspace.id],
                        searchPick: searchPick
                    )
                }
            }
        }
    }

    // MARK: - 批量选择

    /// Drag across rows to gather them. `simultaneousGesture`, not `gesture`:
    /// a plain click still has to select / open the row underneath, and the
    /// 4pt threshold is what separates the two.
    ///
    /// Mouse-dragging a ScrollView on macOS does not scroll it (that's the
    /// wheel / trackpad), so the band never fights the list for the drag.
    private var bulkMarqueeGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(BulkListSpace.name))
            .onChanged { value in
                guard store.isBulkSelecting else { return }
                if bulkDragStart == nil {
                    bulkDragStart = value.startLocation
                    bulkDragBaseline = store.bulkSelection
                }
                bulkDragCurrent = value.location
                let rect = Self.marqueeRect(from: value.startLocation, to: value.location)
                guard rect.width > 2 || rect.height > 2 else { return }
                var next = bulkDragBaseline
                for (id, frame) in bulkRowFrames where frame.intersects(rect) {
                    next.insert(id)
                }
                store.setBulkSelection(next)
            }
            .onEnded { _ in
                bulkDragStart = nil
                bulkDragCurrent = nil
                bulkDragBaseline = []
            }
    }

    private static func marqueeRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    @ViewBuilder
    private var bulkMarqueeLayer: some View {
        if store.isBulkSelecting,
           let start = bulkDragStart,
           let current = bulkDragCurrent {
            let rect = Self.marqueeRect(from: start, to: current)
            BulkMarquee(rect: rect)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }

    /// 回到当前任务: expand, scroll to the active task and flash its row.
    private func performLocate(using proxy: ScrollViewProxy) {
        guard store.pendingLocateRequest != nil else { return }
        store.pendingLocateRequest = nil
        guard let workspace = store.active, let session = workspace.activeSession else { return }

        collapsedParents.remove(workspace.id)

        flashResetTask?.cancel()
        flashTaskId = session.id
        flashResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.15))
            guard !Task.isCancelled else { return }
            flashTaskId = nil
        }
        // One runloop tick so the project (and a just-expanded side task) is
        // laid out before scrolling to its row — the prototype's 30ms delay.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            proxy.scrollTo(session.id, anchor: .center)
        }
    }

    @ViewBuilder
    private func workspaceTree(
        parent: Workspace,
        parentIndex: Int,
        keyLabel: String?,
        searchPick: UUID?
    ) -> some View {
        let worktrees = store.workspaces.filter { $0.worktreeParentId == parent.id }
        let hasWorktrees = !worktrees.isEmpty
        // Search / filter force the project open (`openByQuery`), and the
        // worktree rows step aside: the prototype has no worktree rows, and a
        // filtered tree must not show nested projects that matched nothing.
        let isCollapsed = collapsedParents.contains(parent.id) && !isNarrowing
        // Tasks are the project's primary children now, so the disclosure has
        // to exist for them too — a project with one task and no worktree used
        // to show no chevron at all, which made its task row look like part of
        // the project row.
        let hasTasks = !parent.taskRows.isEmpty

        // canCreateWorktree walks the fs (`findGitDir`) — hoist once so
        // the two callbacks don't each stat the same ancestor chain.
        let canCreate = canCreateWorktree(from: parent)

        // One container per folder so the unread veil can cover the folder as a
        // whole — head, tasks, worktrees — instead of only its head. The 3pt
        // spacing matches the list's own, so wrapping changes no rhythm.
        VStack(alignment: .leading, spacing: 3) {
            DraggableWorkspaceRow(
                workspace: parent,
                store: store,
                myIndex: parentIndex,
                draggingId: $draggingWorkspaceId,
                disclosure: (hasWorktrees || hasTasks)
                    ? SidebarWorkspaceRow.WorktreeDisclosure(
                        isCollapsed: isCollapsed,
                        toggle: { toggleCollapsed(parent.id) }
                    )
                    : nil,
                onCreateWorktree: canCreate ? { store.requestCreateWorktree(parent) } : nil,
                onTogglePin: { store.setPinned(!parent.isPinned, for: parent) },
                keyLabel: keyLabel
            )

            if !isCollapsed {
                // 项目 → 任务 → 侧边任务, then the archive fold: the middle area
                // renders one block per row in this exact order.
                TaskTreeView(
                    workspace: parent,
                    store: store,
                    flashingId: flashTaskId,
                    searchSelectionId: searchPick
                )

                if hasWorktrees && !isNarrowing {
                    ForEach(worktrees) { worktree in
                        SidebarWorkspaceRow(
                            workspace: worktree,
                            isActive: worktree.id == store.activeWorkspaceId,
                            canCloseOthers: store.workspaces.count > 1,
                            onActivate: { store.activateWorkspace(worktree) },
                            onClose: { store.requestCloseWorkspace(worktree) },
                            onCloseOthers: { store.closeOtherWorkspaces(keeping: worktree) },
                            onDuplicate: { store.duplicateWorkspace(worktree) },
                            onRename: { store.renameWorkspace(worktree, to: $0) },
                            onSetTag: { store.setTag($0, for: worktree) },
                            onGoToSource: { store.activateWorkspace(parent) },
                            onAddTask: store.isBulkSelecting ? nil : { store.addMainTask(in: worktree) },
                            bulkCount: store.bulkCount(for: worktree),
                            bulkSelecting: store.isBulkSelecting,
                            bulkWorkspaceSelected: store.isBulkSelected(emptyFolder: worktree)
                        )
                        .modifier(TabDropTarget(workspace: worktree, store: store))
                        .bulkSelectable(
                            store.isBulkSelecting
                                ? { store.toggleBulkSelection(forWorkspace: worktree) }
                                : nil
                        )
                        // Source-list hierarchy should be visible without decoding a
                        // badge: worktree children sit one rhythm step inside their
                        // source workspace while keeping the row itself lightweight.
                        .padding(.leading, Theme.space3)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // `.proj-scan` — the head's sweep carried down the folder at a fifth of
        // the strength, so the light crosses one folder block instead of a strip
        // of chrome on its head. Skipped entirely when nothing inside needs the
        // user; tinted orange when the thing that needs them is a blocked task
        // rather than an unread result.
        .overlay {
            let blocked = parent.attentionTaskCount
            if parent.unseenResultCount > 0 || blocked > 0 {
                ProjectUnreadVeil(tint: blocked > 0 ? Theme.activityAttention : Theme.taskUnread)
            }
        }
    }

    private func toggleCollapsed(_ id: UUID) {
        withAnimation(.easeOut(duration: 0.12)) {
            if collapsedParents.contains(id) {
                collapsedParents.remove(id)
            } else {
                collapsedParents.insert(id)
            }
        }
    }

    /// Bring the active workspace's row into the view hierarchy so its rename
    /// popover can anchor, then hand off to the row via `renameRequested`. The
    /// row may be unmounted — nested under a collapsed worktree parent, or
    /// scrolled out of the LazyVStack's realized window. Without this the ⌘⇧R
    /// flag would sit unconsumed and then fire stale when the user later
    /// scrolled to / expanded that row.
    private func revealWorkspaceForRename(using proxy: ScrollViewProxy) {
        guard let workspace = store.pendingRenameWorkspace else { return }
        store.pendingRenameWorkspace = nil
        workspace.renameRequested = true
        reveal(workspace, anchor: .center, using: proxy)
    }

    /// Expand a collapsed source workspace hiding the row, then scroll to it.
    /// A nil anchor scrolls the minimum needed, so a row that's already fully
    /// visible doesn't move the list.
    private func reveal(_ workspace: Workspace, anchor: UnitPoint? = nil, using proxy: ScrollViewProxy) {
        if let parentId = workspace.worktreeParentId, collapsedParents.contains(parentId) {
            collapsedParents.remove(parentId)
        }
        // Defer so a just-expanded subtree is laid out before scrolling to a
        // row that may have only now been inserted.
        DispatchQueue.main.async {
            proxy.scrollTo(workspace.id, anchor: anchor)
        }
    }
}

/// `.group-label` — 已置顶 / 全部项目: an 11pt caps label with the
/// prototype's .1em tracking, followed by a hairline that runs to the
/// content edge. Lives in the list's own 8pt gutter, so the label's left
/// edge lines up with the rows' fill.
struct SidebarGroupLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(Theme.sidebarDisplay(11, weight: .bold))
                .tracking(0.95)
                .foregroundStyle(Theme.chromeFaint)
            Rectangle()
                .fill(Theme.chromeForeground.opacity(0.07))
                .frame(height: 1)
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

/// `.empty` — one muted line where the tree would be, when search or a chip
/// leaves nothing to show.
struct SidebarEmptyLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.sidebarDisplay(11))
            .foregroundStyle(Theme.chromeFaint)
            .frame(maxWidth: .infinity)
            .padding(.top, 18)
            .padding(.bottom, 10)
            .padding(.horizontal, 10)
    }
}

/// Drag source + drop target with a direction-aware edge indicator —
/// `top` when origin is below (dragging up), `bottom` when origin is above
/// (dragging down), so the line always shows where the dropped row will land.
private struct DraggableWorkspaceRow: View {
    @Bindable var workspace: Workspace
    @Bindable var store: WorkspaceStore
    let myIndex: Int
    @Binding var draggingId: UUID?
    /// Non-nil only for source workspaces that own at least one worktree.
    /// Worktree rows themselves render via `SidebarWorkspaceRow` directly,
    /// without this wrapper: they can't be reordered, and take a dropped tab
    /// through `TabDropTarget`.
    var disclosure: SidebarWorkspaceRow.WorktreeDisclosure? = nil
    var onCreateWorktree: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
    var onGoToSource: (() -> Void)? = nil
    /// `⌥⌘N` chip for this folder — nil on worktrees, which are nested rows
    /// rather than entries in the folder list the keys count.
    var keyLabel: String? = nil

    @State private var isTargeted = false

    var body: some View {
        // While gathering, the row is a marquee start point, not a drag source:
        // an AppKit drag session would swallow the mouse and the band would
        // never appear over a project head.
        if store.isBulkSelecting {
            rowBase
        } else {
            rowBase
                .onDrag {
                    store.tabDragEnded()
                    draggingId = workspace.id
                    return NSItemProvider(object: workspace.id.uuidString as NSString)
                }
                .dropDestination(for: String.self) { dropped, _ in
                    defer { draggingId = nil }
                    guard let id = dropped.first.flatMap(UUID.init) else { return false }
                    guard let from = store.workspaces.firstIndex(where: { $0.id == id }) else {
                        return store.dropTab(id, onto: workspace)
                    }
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.moveWorkspace(from: from, to: myIndex)
                    }
                    return true
                } isTargeted: { isTargeted = $0 }
        }
    }

    private var rowBase: some View {
        let originIndex: Int? = {
            guard let id = draggingId, id != workspace.id else { return nil }
            return store.workspaces.firstIndex(where: { $0.id == id })
        }()
        let dragsDownward = (originIndex ?? Int.max) < myIndex
        let edge: Alignment = dragsDownward ? .bottom : .top
        let isSelfDrag = draggingId == workspace.id
        // A tab over this row goes INTO the workspace; only another workspace
        // reorders. Nil when the drag isn't a tab.
        let takesTab = isTargeted ? store.draggedTabFits(workspace) : nil

        return SidebarWorkspaceRow(
            workspace: workspace,
            isActive: workspace.id == store.activeWorkspaceId,
            canCloseOthers: store.workspaces.count > 1,
            onActivate: { store.activateWorkspace(workspace) },
            onClose: { store.requestCloseWorkspace(workspace) },
            onCloseOthers: { store.closeOtherWorkspaces(keeping: workspace) },
            onDuplicate: { store.duplicateWorkspace(workspace) },
            onRename: { store.renameWorkspace(workspace, to: $0) },
            onSetTag: { store.setTag($0, for: workspace) },
            // While gathering the head is one target: no chevron to fold, no
            // pin / ＋ to mis-click. The overlay below turns any click on it
            // into "gather this folder".
            disclosure: store.isBulkSelecting ? nil : disclosure,
            onCreateWorktree: store.isBulkSelecting ? nil : onCreateWorktree,
            onGoToSource: onGoToSource,
            onTogglePin: store.isBulkSelecting ? nil : onTogglePin,
            onAddTask: store.isBulkSelecting ? nil : { store.addMainTask(in: workspace) },
            bulkCount: store.bulkCount(for: workspace),
            bulkSelecting: store.isBulkSelecting,
            bulkWorkspaceSelected: store.isBulkSelected(emptyFolder: workspace),
            keyLabel: keyLabel
        )
        .dropIndicator(active: isTargeted && !isSelfDrag && takesTab == nil, on: edge)
        .overlay { DropZoneOutline(shape: Theme.chromeSelectionShape, isActive: takesTab == true) }
        .bulkSelectable(
            store.isBulkSelecting
                ? { store.toggleBulkSelection(forWorkspace: workspace) }
                : nil
        )
    }
}

/// Lets a row that isn't a `DraggableWorkspaceRow` — a worktree under its
/// source — take a dropped tab too.
private struct TabDropTarget: ViewModifier {
    let workspace: Workspace
    let store: WorkspaceStore

    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                DropZoneOutline(shape: Theme.chromeSelectionShape, isActive: isTargeted && store.draggedTabFits(workspace) == true)
            }
            .dropDestination(for: String.self) { dropped, _ in
                guard let id = dropped.first.flatMap(UUID.init) else { return false }
                return store.dropTab(id, onto: workspace)
            } isTargeted: { isTargeted = $0 }
    }
}

/// "Releasing here does something": tinted fill + hairline stroke. Always in
/// the view tree (alpha-driven) so the fade can animate.
private struct DropZoneOutline: View {
    let shape: RoundedRectangle
    let isActive: Bool

    var body: some View {
        shape
            .fill(Theme.chromeActive)
            .overlay { shape.strokeBorder(Theme.chromeForeground.opacity(0.55), lineWidth: 1) }
            .opacity(isActive ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: isActive)
            .allowsHitTesting(false)
    }
}

/// Which of the sidebar's two URL drop zones a drag is over. The zones write
/// it and only `NewWorkspaceDropOutline` reads it: as `@State` read by
/// `SidebarView.body`, every crossing would re-run each row closure (see
/// `ActiveWorkspaceRevealer`).
@MainActor
@Observable
private final class SidebarDropHover {
    /// Over the sidebar but not the workspace list.
    var outsideList = false
    /// Over the list's gaps and margins. Kept apart because a tab released
    /// there, between rows, opens nothing.
    var insideList = false
}

/// The sidebar-wide outline: releasing here opens a workspace.
private struct NewWorkspaceDropOutline: View {
    let store: WorkspaceStore
    let hover: SidebarDropHover

    var body: some View {
        DropZoneOutline(shape: RoundedRectangle(cornerRadius: 8), isActive: opensWorkspace)
    }

    private var opensWorkspace: Bool {
        guard hover.outsideList || hover.insideList else { return false }
        // A tab says what it is through the store; any other URL drag here
        // comes from Finder. Read only while something hovers, so a drag
        // elsewhere in the app re-renders nothing here.
        guard let tabId = store.tabDragInFlightId else { return true }
        return hover.outsideList && store.canDropTabOnNewWorkspace(tabId)
    }
}

private extension WorkspaceStore {
    /// Whether the tab being dragged may land on `workspace`'s row; nil when
    /// no tab is being dragged.
    func draggedTabFits(_ workspace: Workspace) -> Bool? {
        tabDragInFlightId.map { canDropTab($0, onto: workspace) }
    }

    /// A drop on `workspace`'s row that turned out to be a tab.
    func dropTab(_ id: UUID, onto workspace: Workspace) -> Bool {
        defer { tabDragEnded() }
        return withAnimation(.easeInOut(duration: 0.18)) {
            handleTabDrop(droppedId: id, onto: workspace)
        }
    }
}

/// Calls `reveal` with the active workspace on mount and whenever it changes.
/// Its own leaf so only it reads `activeWorkspaceId`: hung on the list, that
/// read would re-run every row closure (each one's `findGitDir` walk) on
/// every switch.
private struct ActiveWorkspaceRevealer: View {
    let store: WorkspaceStore
    let reveal: (Workspace) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: store.activeWorkspaceId, initial: true) { _, _ in
                if let workspace = store.active { reveal(workspace) }
            }
    }
}
