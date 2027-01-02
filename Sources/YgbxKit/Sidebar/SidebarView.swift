import SwiftUI

/// Bundles every modal sheet the sidebar can show so they share one
/// `.sheet(item:)` modifier. `.sheet(isPresented:)` per state would race
/// when switching directly between modes (create → confirm-remove).
private enum SidebarSheet: Identifiable {
    case projectIntent(ProjectIntentRequest)
    case virtualWorkspace(VirtualWorkspaceSheetRequest)
    case createSSHWorkspace
    case createWorktree(Workspace)
    case confirmRemoveWorktree(Workspace)
    case confirmCloseOthers(WorkspaceStore.BulkRemovalRequest)
    case confirmCloseSource(WorkspaceStore.CloseSourceRequest)

    var id: String {
        switch self {
        case .projectIntent(let request): return "project-intent-\(request.id.uuidString)"
        case .virtualWorkspace(let request): return "virtual-workspace-\(request.id.uuidString)"
        case .createSSHWorkspace: return "create-ssh-workspace"
        case .createWorktree(let ws): return "create-\(ws.id.uuidString)"
        case .confirmRemoveWorktree(let ws): return "remove-\(ws.id.uuidString)"
        case .confirmCloseOthers(let req): return "close-others-\(req.keeping.id.uuidString)"
        case .confirmCloseSource(let req): return "close-source-\(req.source.id.uuidString)"
        }
    }
}

struct SidebarView: View, @MainActor Equatable {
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
    @State private var dropHover = SidebarDropHover()
    /// Folded folders come from the store (`sidebarCollapsedFolderIds`) so the
    /// set persists across relaunch; default is everything expanded.
    /// Task row currently doing the prototype's `.task-flash` pulse — set by
    /// 回到当前任务, cleared by its own timer.
    @State private var flashTaskId: UUID?
    /// Incremented on every locate request so repeat presses re-trigger the
    /// row's highlight pulse even when `flashTaskId` is unchanged.
    @State private var locatePulse = 0
    @State private var flashResetTask: Task<Void, Never>?
    /// Set only by `presentParkedSheetRequest`; cleared by
    /// `dismissCurrentSheet` or by SwiftUI itself (Esc / ⌘.).
    @State private var sheet: SidebarSheet?
    /// Height of the sidebar's scroll viewport. Handed to each task tree so
    /// its 更多 row knows when scrolling has reached the visible bottom edge.
    @State private var listViewportHeight: CGFloat = 0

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

    var body: some View {
        VStack(spacing: 0) {
            // Header: 项目 / 会话, locate / sort / open folder, search, status
            // chips.
            SidebarHeader(
                store: store,
                onLocate: { store.requestLocateActiveTask() },
                onOpenFolder: chooseFolder
            )
            // The column is a task list, never a file tree — files open in the
            // center column's Files / Git tab view via each folder's brick.
            ScrollViewReader { proxy in
                list(proxy: proxy)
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
        } isTargeted: { dropHover.outsideList = $0 }
        .sheet(item: $sheet) { current in
            switch current {
            case .projectIntent(let request):
                ProjectIntentSheet(
                    store: store,
                    request: request,
                    initialParent: store.active?.workingDirectory.deletingLastPathComponent()
                        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("IdeaProjects"),
                    dismiss: dismissCurrentSheet
                )
            case .virtualWorkspace(let request):
                VirtualWorkspaceSheet(
                    store: store,
                    request: request,
                    dismiss: dismissCurrentSheet
                )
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
            }
        }
        // onChange takes a request made while the sidebar is up; onAppear
        // one parked while it was hidden.
        .onChange(of: store.pendingRemovalRequest?.id) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCreateWorktreeRequest?.id) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCreateSSHWorkspaceRequest) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingAddProjectRequest) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCloseOthersRequest?.keeping.id) { _, _ in presentParkedSheetRequest() }
        .onChange(of: store.pendingCloseSourceRequest?.source.id) { _, _ in presentParkedSheetRequest() }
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
        if store.pendingAddProjectRequest != nil {
            store.pendingAddProjectRequest = nil
            sheet = .projectIntent(ProjectIntentRequest(.addProject))
        }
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
    }

    private func dismissCurrentSheet() {
        sheet = nil
    }

    private func openProjectIntentSheet(_ request: ProjectIntentRequest) {
        sheet = .projectIntent(request)
    }

    private func openVirtualWorkspaceSheet(_ request: VirtualWorkspaceSheetRequest) {
        sheet = .virtualWorkspace(request)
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

    /// The folder row's `+` (anchor = the tap location in
    /// `SidebarTitleHintSpace`) opens the folder wheel anchored there; the
    /// context menu passes nil and keeps adding a Terminal task directly.
    private func addTaskOrWheel(from anchor: CGPoint?, in workspace: Workspace) {
        guard let anchor else {
            store.addMainTask(in: workspace)
            return
        }
        FolderPlusWheelPresenter.shared.plusClicked(
            workspace: workspace,
            anchor: anchor,
            store: store
        )
    }

    /// The header's ＋ — "add project" opens the unified open / create / clone
    /// sheet. Opening a folder that is already open focuses it instead of
    /// adding a second identical row (`addWorkspace` dedupes per directory).
    private func chooseFolder() {
        store.requestAddProject()
    }

    /// Pinned bottom bar. The workspace-list ↔ file-tree switch moved to the
    /// window's top strip (`ContentView.topStrip`), where one folder glyph
    /// owns both directions; what is left here is the command shelf's door,
    /// pinned to the trailing edge as it has always been.
    @ViewBuilder
    private func footer() -> some View {
        Rectangle().fill(Theme.chromeSeparator).frame(height: 1)
        HStack(spacing: Theme.chromeControlSpacing) {
            Spacer(minLength: 0)
            // Mouse-visible door to the command shelf. The header has no room
            // for a fifth 26pt button at the 252pt minimum width, and a
            // permanent sidebar section would cost the task list height.
            FooterSegment(
                systemName: "terminal",
                isActive: false,
                help: String(localized: "Saved Commands…", bundle: .ygbxResources)
            ) {
                NSApp.sendAction(#selector(AppDelegate.handleShowSavedCommands), to: nil, from: nil)
            }
        }
        .padding(.horizontal, Theme.chromeBarEdgeInset)
        .padding(.vertical, Theme.chromeBottomBarVerticalPadding)
    }

    /// URLs released on the sidebar. Finder folders open as workspaces. A tab
    /// (it names itself with a URL too, see `TabDrag`) gets a workspace of
    /// its own — unless it was released inside the workspace list, where
    /// just missing a row should do nothing.
    private func handleDroppedURLs(_ urls: [URL], tabOpensWorkspace: Bool) -> Bool {
        // Finder folders land as workspaces. (The file tree used to render
        // inside this drop zone and had to be rejected here; it lives in the
        // center column now, so nothing inside the sidebar vends file URLs.)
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
    private func list(proxy: ScrollViewProxy) -> some View {
        let snapshot = SidebarSnapshot(store: store)
        return ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 2) {
                if snapshot.viewDimension == .conversation {
                    SidebarConversationList(
                        store: store,
                        flashingId: flashTaskId,
                        locatePulse: locatePulse
                    )
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    projectRows(snapshot: snapshot)
                }
                // One 已归档 fold for the whole window, below whichever list
                // is showing — not one inside every project.
                SidebarArchiveSection(store: store)
            }
            // Prototype `.projects-scroll` (6pt horizontal + 2px `.proj` margin = 8pt visual inset).
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .padding(.bottom, 8)
            // The gaps and margins around the rows. Same as the rest of the
            // sidebar for Finder folders; for a tab, see `handleDroppedURLs`.
            .dropDestination(for: URL.self) { urls, _ in
                handleDroppedURLs(urls, tabOpensWorkspace: false)
            } isTargeted: { dropHover.insideList = $0 }
            // Long reorder lists scroll while a drag hovers the viewport edge.
            .reorderAutoScroll()
        }
        // 批量选择: rows report their boxes in this space, and the marquee
        // gesture draws in the same one — mixing spaces would put the band a
        // scroll-offset away from the rows it is covering.
        .coordinateSpace(.named(BulkListSpace.name))
        .onPreferenceChange(BulkRowFramePreference.self) { frames in
            if frames != bulkRowFrames { bulkRowFrames = frames }
        }
        // The scroll viewport height, read once per resize. Task trees compare
        // their 更多 row's y in `BulkListSpace` against it to scroll-load.
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { listViewportHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, height in
                        listViewportHeight = height
                    }
            }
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

    /// The project tree: pinned group, then 全部项目. Virtual workspaces are
    /// aggregate folders in the same list — same pin groups, same manual drag
    /// order — so one read (`store.projectGroups()`) feeds the tree, key
    /// hints, and shortcuts. Folder order never follows task activity.
    @ViewBuilder
    private func projectRows(snapshot: SidebarSnapshot) -> some View {
        let groups = store.projectGroups()
        let pinnedShown = groups.pinned
        let othersShown = groups.others
        // ⌘-hold chips. Entries count top to bottom across both groups, so
        // `⌥⌘3` is the third row on screen whatever the grouping did — read
        // the *displayed* order, or the chips would point at different rows
        // than the keys open.
        let folderLabels = SidebarKeyHints.labels(
            for: (pinnedShown + othersShown).map(\.id),
            folder: true
        )
        // Resolved once per render: narrowing hands the selected chrome to this
        // id, and every folder's tree receives the same answer.
        let searchPick = store.resolvedSidebarSearchSelectionId
        // Conversations already open in a DSH tab — one walk of every store's
        // tabs per render instead of one per folder (P0-3).
        let openDshIds = store.openDshConversationIds()
        // One pass over every workspace and over the scheduled task store
        // (P2-3): each folder row used to re-filter `store.workspaces` for
        // its worktrees and the whole task/alert lists for its badge.
        let worktreesByParent = Self.worktreesByParent(in: snapshot.workspaces)
        let scheduledStore = ScheduledTaskStore.shared
        let scheduledSnapshot = SidebarScheduledSnapshot(
            tasks: scheduledStore.tasks,
            alerts: scheduledStore.alerts
        )

        if groups.visibleIsEmpty && (groups.isNarrowing || groups.topLevelCount == 0) {
            SidebarEmptyLabel(text: String(localized: "No matching tasks", bundle: .ygbxResources))
        } else {
            Group {
                if !pinnedShown.isEmpty {
                    SidebarGroupLabel(title: String(localized: "Pinned", bundle: .ygbxResources))
                    ForEach(pinnedShown, id: \.id) { entry in
                        projectEntryRow(
                            entry,
                            snapshot: snapshot,
                            keyLabel: folderLabels[entry.id],
                            searchPick: searchPick,
                            openDshIds: openDshIds,
                            worktreesByParent: worktreesByParent,
                            scheduledSnapshot: scheduledSnapshot
                        )
                    }
                }
                if !othersShown.isEmpty {
                    SidebarGroupLabel(title: String(localized: "All projects", bundle: .ygbxResources))
                    ForEach(othersShown, id: \.id) { entry in
                        projectEntryRow(
                            entry,
                            snapshot: snapshot,
                            keyLabel: folderLabels[entry.id],
                            searchPick: searchPick,
                            openDshIds: openDshIds,
                            worktreesByParent: worktreesByParent,
                            scheduledSnapshot: scheduledSnapshot
                        )
                    }
                }
                // Trailing drop catcher: drag past the last folder to send it
                // to the end of the list. Without it the bottom slot is only
                // reachable by hitting the last folder head, and the area
                // below it is filled with that folder's tasks.
                ReorderEndDropZone(
                    namespace: SidebarReorderNamespace.entries,
                    accepts: { snapshot in
                        guard snapshot.namespace == SidebarReorderNamespace.entries,
                              let id = UUID(uuidString: snapshot.id)
                        else { return false }
                        return store.canMoveSidebarEntryToEnd(id)
                    },
                    onDrop: { snapshot in
                        guard let id = UUID(uuidString: snapshot.id) else { return false }
                        return withAnimation(.easeInOut(duration: 0.18)) {
                            store.moveSidebarEntryToEnd(id)
                        }
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func projectEntryRow(
        _ entry: SidebarProjectEntry,
        snapshot: SidebarSnapshot,
        keyLabel: String?,
        searchPick: UUID?,
        openDshIds: Set<String>,
        worktreesByParent: [UUID: [Workspace]],
        scheduledSnapshot: SidebarScheduledSnapshot
    ) -> some View {
        switch entry {
        case .workspace(_, let workspace):
            workspaceTree(
                parent: workspace,
                snapshot: snapshot,
                keyLabel: keyLabel,
                searchPick: searchPick,
                virtualGroupId: nil,
                openDshIds: openDshIds,
                worktreesByParent: worktreesByParent,
                scheduledSnapshot: scheduledSnapshot
            )
        case .virtualWorkspace(let group):
            virtualWorkspaceTree(
                group: group,
                snapshot: snapshot,
                keyLabel: keyLabel,
                searchPick: searchPick,
                openDshIds: openDshIds,
                worktreesByParent: worktreesByParent,
                scheduledSnapshot: scheduledSnapshot
            )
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

    /// 回到当前任务: clear any filter hiding the row, expand, scroll to the
    /// active task and pulse its highlight so the eye lands on the right row.
    private func performLocate(using proxy: ScrollViewProxy) {
        guard store.pendingLocateRequest != nil else { return }
        store.pendingLocateRequest = nil
        guard let workspace = store.active, let session = workspace.activeSession else { return }

        store.expandSidebarFolder(workspace.id)
        store.expandVirtualWorkspace(containing: workspace.id)
        // A narrowed list hides the selection cue and can filter out the
        // target entirely; locate means "show me where I am", so clear it.
        if store.isSidebarNarrowing {
            store.clearSidebarSearch()
            store.setSidebarFilter(.all)
        }

        locatePulse += 1
        flashResetTask?.cancel()
        flashTaskId = session.id
        flashResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            flashTaskId = nil
        }
        // Layout settles across two ticks when a project or folded side task
        // just expanded; scroll on both so the pulse lands on a visible row.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            proxy.scrollTo(session.id, anchor: .center)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            proxy.scrollTo(session.id, anchor: .center)
        }
    }

    /// One aggregate folder: the head is a folder-like row in the shared
    /// project list, and expanding it mounts each member folder through the
    /// ordinary `workspaceTree` — tasks, worktrees, context menus, closing,
    /// renaming, file panel, drag/drop and shortcuts all stay intact.
    @ViewBuilder
    private func virtualWorkspaceTree(
        group: VirtualWorkspace,
        snapshot: SidebarSnapshot,
        keyLabel: String?,
        searchPick: UUID?,
        openDshIds: Set<String>,
        worktreesByParent: [UUID: [Workspace]],
        scheduledSnapshot: SidebarScheduledSnapshot
    ) -> some View {
        let query = snapshot.query
        let narrowing = snapshot.isNarrowing
        let needleLower = snapshot.needle
        let byId = Dictionary(uniqueKeysWithValues: snapshot.workspaces.map { ($0.id, $0) })
        let allMembers = SidebarListRules.orderedMembers(group.workspaceIds.compactMap { byId[$0] })
        let matching = narrowing
            ? SidebarListRules.matchingWorkspaces(
                in: group,
                workspaces: snapshot.workspaces,
                filter: snapshot.filter,
                query: query
            )
            : allMembers
        let groupNameHit = !needleLower.isEmpty && group.name.lowercased().contains(needleLower)
        let scopedId = narrowing ? store.sidebarSearchScope.folderId : nil
        let resolution: (visible: Bool, members: [Workspace]) = {
            if !narrowing { return (true, allMembers) }
            if let scopedId {
                let scopedMembers = matching.filter { $0.id == scopedId }
                let isVisible = group.workspaceIds.contains(scopedId)
                    && (!scopedMembers.isEmpty || groupNameHit)
                return (isVisible, scopedMembers)
            }
            // Group-name-only hits show just the aggregate head, mirroring a
            // folder-name hit that keeps the folder row with no task hits.
            return (groupNameHit || !matching.isEmpty, matching)
        }()
        if resolution.visible {
            // Member folders lead with pinned members first, then keep the
            // group's own manual drag order; activity inside them never
            // reshuffles the list.
            let sortedMembers = resolution.members
            // Narrowing forces aggregate folders open just like a regular
            // folder block; the persisted `collapsed` value is never written.
            let isOpen = !sortedMembers.isEmpty && (narrowing || !group.collapsed)
            VirtualWorkspaceFolderView(
                store: store,
                group: group,
                isOpen: isOpen,
                isNarrowing: narrowing,
                query: query,
                keyLabel: keyLabel,
                onToggle: {
                    withAnimation(.easeOut(duration: 0.12)) {
                        store.toggleVirtualWorkspaceCollapsed(group.id)
                    }
                },
                onOpenSheet: { openProjectIntentSheet($0) },
                onDropDiskURLs: { urls in
                    store.addAndFileProjects(urls: urls, to: .group(group.id), activateOpened: false)
                }
            ) {
                ForEach(sortedMembers) { member in
                    workspaceTree(
                        parent: member,
                        snapshot: snapshot,
                        keyLabel: nil,
                        searchPick: searchPick,
                        virtualGroupId: group.id,
                        openDshIds: openDshIds,
                        worktreesByParent: worktreesByParent,
                        scheduledSnapshot: scheduledSnapshot
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func workspaceTree(
        parent: Workspace,
        snapshot: SidebarSnapshot,
        keyLabel: String?,
        searchPick: UUID?,
        virtualGroupId: UUID?,
        openDshIds: Set<String>,
        worktreesByParent: [UUID: [Workspace]],
        scheduledSnapshot: SidebarScheduledSnapshot
    ) -> some View {
        let worktrees = worktreesByParent[parent.id] ?? []
        let hasWorktrees = !worktrees.isEmpty
        // Search / filter force the project open (`openByQuery`), and the
        // worktree rows step aside: the prototype has no worktree rows, and a
        // filtered tree must not show nested projects that matched nothing.
        let isCollapsed = store.sidebarCollapsedFolderIds.contains(parent.id) && !snapshot.isNarrowing
        // Tasks are the project's primary children now, so the disclosure has
        // to exist for them too — a project with one task and no worktree used
        // to show no chevron at all, which made its task row look like part of
        // the project row. Projected DSH history conversations count as
        // children too: they render inside this folder's task list.
        let externalDshRecords = store.externalDshConversations(in: parent, openIds: openDshIds)
        let hasTasks = !parent.taskRows.isEmpty || !externalDshRecords.isEmpty

        // Probed off-main and cached (P0-2): the render path no longer walks
        // the ancestor chain for `.git` on every folder redraw.
        let canCreate = store.canCreateWorktree(for: parent)
        let scheduled = scheduledInfo(for: parent, snapshot: scheduledSnapshot)
        let parentPath = parent.diskPath.path
        // Direct "put in virtual workspace" targets for the row's ⋮ menu:
        // every other group, so an ungrouped project can jump straight into
        // any group and a grouped one can change groups without a sheet.
        let workspaceMoveTargets: [SidebarWorkspaceRow.VirtualWorkspaceTarget] = parent.worktreeParentId == nil
            ? store.virtualWorkspaces.compactMap { group in
                if let virtualGroupId, group.id == virtualGroupId { return nil }
                return SidebarWorkspaceRow.VirtualWorkspaceTarget(
                    id: group.id,
                    name: group.name,
                    color: group.color
                )
            }
            : []

        // One folder block per workspace (v4): neutral rounded container that
        // Project group card holds the folder head strip and the task tree.
        VStack(alignment: .leading, spacing: 0) {
            DraggableWorkspaceRow(
                workspace: parent,
                store: store,
                scopeGroupId: virtualGroupId,
                disclosure: (hasWorktrees || hasTasks)
                    ? SidebarWorkspaceRow.WorktreeDisclosure(
                        isCollapsed: isCollapsed,
                        toggle: {
                            // 点文件夹行只展开 / 收起任务树；若右侧正显示文件树，
                            // 回到终端（与原型 backToTerminal 一致）。
                            store.dismissCenterFiles()
                            store.focusFilesPanel(on: parent.id)
                            toggleCollapsed(parent.id)
                        }
                    )
                    : nil,
                onCreateWorktree: canCreate ? { store.requestCreateWorktree(parent) } : nil,
                onTogglePin: { store.setPinned(!parent.isPinned, for: parent) },
                virtualWorkspaceTargets: workspaceMoveTargets,
                onMoveToVirtualWorkspaceGroup: parent.worktreeParentId == nil
                    ? { targetId in
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.assignWorkspaces([parent.id], to: targetId)
                        }
                    }
                    : nil,
                onMoveOutOfVirtualWorkspace: virtualGroupId != nil
                    ? { store.moveOutWorkspace(parent.id) }
                    : nil,
                onMoveToNewVirtualWorkspace: parent.worktreeParentId == nil
                    ? { openProjectIntentSheet(ProjectIntentRequest(.newGroup(preselected: [parent.id]))) }
                    : nil,
                keyLabel: keyLabel,
                scheduledBadge: scheduled.badge,
                scheduledRules: scheduled.rules,
                scheduledFolderPath: parent.sshRemoteHost == nil ? parentPath : nil,
                onOpenScheduledTasks: parent.sshRemoteHost == nil ? {
                    ScheduledTaskRoute.openSettings(folder: parentPath, startsNewRule: true)
                } : nil,
                onEditScheduledRule: parent.sshRemoteHost == nil ? { ruleId in
                    ScheduledTaskRoute.openSettings(folder: parentPath, ruleId: ruleId)
                } : nil
            )

            if !isCollapsed {
                // 文件夹头下方、第一个任务上方：轻量的「文件」入口。
                // 展开文件夹只亮出入口，右侧仍是终端；点它才把右侧切到
                // 该文件夹的文件视图，此时任务区淡化，一次只亮一处。
                if !store.isBulkSelecting {
                    FolderViewEntryBar(workspace: parent, store: store)
                }

                // 项目 → 任务 → 侧边任务, then the archive fold: the middle area
                // renders one block per row in this exact order.
                TaskTreeView(
                    workspace: parent,
                    store: store,
                    flashingId: flashTaskId,
                    locatePulse: locatePulse,
                    searchSelectionId: searchPick,
                    listViewportHeight: listViewportHeight,
                    externalDshRecords: externalDshRecords
                )
                .equatable()
                .opacity(store.centerFilesFolderId == parent.id ? 0.62 : 1)

                if hasWorktrees && !snapshot.isNarrowing {
                    ForEach(worktrees) { worktree in
                        let worktreeScheduled = scheduledInfo(for: worktree, snapshot: scheduledSnapshot)
                        let worktreePath = worktree.diskPath.path
                        SidebarWorkspaceRow(
                            workspace: worktree,
                            isActive: worktree.id == store.activeWorkspaceId,
                            canCloseOthers: snapshot.workspaces.count > 1,
                            onActivate: { store.activateWorkspace(worktree) },
                            onClose: { store.requestCloseWorkspace(worktree) },
                            onCloseOthers: { store.closeOtherWorkspaces(keeping: worktree) },
                            onDuplicate: { store.duplicateWorkspace(worktree) },
                            onRename: { store.renameWorkspace(worktree, to: $0) },
                            onSetTag: { store.setTag($0, for: worktree) },
                            onGoToSource: { store.activateWorkspace(parent) },
                            onWorktreeHover: { hovering in
                                SidebarWorktreeHover.update(workspace: worktree, store: store, hovering: hovering)
                            },
                            onAddTask: store.isBulkSelecting ? nil : { anchor in
                                addTaskOrWheel(from: anchor, in: worktree)
                            },
                            bulkCount: store.bulkCount(for: worktree),
                            bulkSelecting: store.isBulkSelecting,
                            bulkWorkspaceSelected: store.isBulkSelected(emptyFolder: worktree),
                            scheduledBadge: worktreeScheduled.badge,
                            scheduledRules: worktreeScheduled.rules,
                            onOpenScheduledTasks: worktree.sshRemoteHost == nil ? {
                                ScheduledTaskRoute.openSettings(folder: worktreePath, startsNewRule: true)
                            } : nil,
                            onOpenScheduledFolder: worktree.sshRemoteHost == nil ? {
                                ScheduledTaskRoute.openSettings(folder: worktreePath, startsNewRule: false)
                            } : nil,
                            onEditScheduledRule: worktree.sshRemoteHost == nil ? { ruleId in
                                ScheduledTaskRoute.openSettings(folder: worktreePath, ruleId: ruleId)
                            } : nil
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
                        .padding(.trailing, 4)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Prototype `.proj`: rounded group tray (`--proj-bg`, 1px `--proj-line`, radius 13,
        // dual-layer `--proj-shadow`). Folder head sits flush at top with its own `--proj-head`
        // surface, 1px top highlight and bottom rule.
        .background(Color(nsColor: CircuitPalette.projBg))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: CircuitPalette.projLine), lineWidth: 1)
        )
        .padding(.top, 2)
        .padding(.horizontal, 3)
        .padding(.bottom, 8)
    }

    private func toggleCollapsed(_ id: UUID) {
        withAnimation(.easeOut(duration: 0.12)) {
            store.toggleSidebarFolderCollapsed(id)
        }
    }

    private func scheduledInfo(
        for workspace: Workspace,
        snapshot: SidebarScheduledSnapshot
    ) -> (badge: SidebarWorkspaceRow.ScheduledBadge?, rules: [ScheduledTaskMenuSummary]) {
        guard workspace.sshRemoteHost == nil else { return (nil, []) }
        let path = workspace.diskPath.path
        var sessionIds = Set<UUID>()
        for pane in workspace.root.allPanes {
            for tab in pane.tabs { sessionIds.insert(tab.id) }
        }
        // 一次性规则执行成功后不再占着文件夹徽标/右键规则列表。
        let matched = snapshot
            .rules(folderPath: path, sessionIds: sessionIds)
            .filter { !$0.isFinishedOnce() }
        guard !matched.isEmpty else { return (nil, []) }
        let ids = Set(matched.map(\.id))
        let alerts = snapshot.alerts(ruleIds: ids)
        let badge = SidebarWorkspaceRow.ScheduledBadge(
            count: matched.count,
            hasFailed: alerts.contains { $0.kind == .failed },
            hasMissed: alerts.contains { $0.kind == .missed }
        )
        let rules = matched.map { task in
            ScheduledTaskMenuSummary(id: task.id, time: task.time, name: ScheduledTaskDisplay.ruleName(task))
        }
        return (badge, rules)
}

/// Per-render index over the scheduled task store (P2-3). `scheduledInfo`
/// used to run `ScheduledTaskFolderIndex.rules` over the entire task list and
/// filter the entire alert list for every folder row; the snapshot buckets
/// both by target path / task id / rule id once per render, preserving the
/// store's order.
private struct SidebarScheduledSnapshot {
    private let tasks: [ScheduledTask]
    private let byPath: [String: [Int]]
    private let byTaskId: [UUID: [Int]]
    private let alerts: [ScheduledTaskAlert]
    private let alertIndicesByRule: [UUID: [Int]]

    init(tasks: [ScheduledTask], alerts: [ScheduledTaskAlert]) {
        self.tasks = tasks
        self.alerts = alerts
        var byPath: [String: [Int]] = [:]
        var byTaskId: [UUID: [Int]] = [:]
        for (index, task) in tasks.enumerated() {
            switch task.target {
            case .folder:
                let path = ScheduledTaskPaths.standardized(task.folder)
                guard !path.isEmpty else { continue }
                byPath[path, default: []].append(index)
            case .task:
                guard let id = UUID(uuidString: task.taskId) else { continue }
                byTaskId[id, default: []].append(index)
            }
        }
        self.byPath = byPath
        self.byTaskId = byTaskId
        var alertIndicesByRule: [UUID: [Int]] = [:]
        for (index, alert) in alerts.enumerated() {
            alertIndicesByRule[alert.ruleId, default: []].append(index)
        }
        self.alertIndicesByRule = alertIndicesByRule
    }

    /// Same membership and ordering as `ScheduledTaskFolderIndex.rules`:
    /// rules targeting the folder itself, or any task (`sessionIds`) inside it.
    func rules(folderPath: String, sessionIds: Set<UUID>) -> [ScheduledTask] {
        let path = ScheduledTaskPaths.standardized(folderPath)
        guard !path.isEmpty else { return [] }
        var indices = Set(byPath[path] ?? [])
        for id in sessionIds {
            if let hits = byTaskId[id] { indices.formUnion(hits) }
        }
        guard !indices.isEmpty else { return [] }
        return indices.sorted().map { tasks[$0] }
    }

    /// Alerts for the given rules in the store's original order (iterating
    /// `ruleIds` directly would make the result depend on Set hash order).
    func alerts(ruleIds: Set<UUID>) -> [ScheduledTaskAlert] {
        var indices: [Int] = []
        for id in ruleIds {
            if let list = alertIndicesByRule[id] { indices.append(contentsOf: list) }
        }
        guard indices.count > 1 else { return indices.map { alerts[$0] } }
        return indices.sorted().map { alerts[$0] }
    }
}

    private static func worktreesByParent(in workspaces: [Workspace]) -> [UUID: [Workspace]] {
        var out: [UUID: [Workspace]] = [:]
        for workspace in workspaces {
            if let parentId = workspace.worktreeParentId {
                out[parentId, default: []].append(workspace)
            }
        }
        return out
    }

    // MARK: - Equatable

    // SwiftUI re-evaluates a child's body every time its parent's body runs,
    // even when the child's inputs are identical. ContentView re-renders on
    // every chrome state change (right panel open/close, undo toast, window
    // layout), and re-running the sidebar body walks every project's task tree
    // (`circuitMainRows`, sorting, circuit schedules) — measured ~50ms with 73
    // running agents, which sat directly in front of the file-tree switch.
    // `store` is `@Observable`: anything the sidebar body actually reads still
    // invalidates it on its own, so equality here only skips parent-driven
    // re-renders.
    static func == (lhs: SidebarView, rhs: SidebarView) -> Bool {
        lhs.store === rhs.store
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
        if let parentId = workspace.worktreeParentId {
            store.expandSidebarFolder(parentId)
        }
        store.expandVirtualWorkspace(containing: workspace.id)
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
/// Reorder namespaces of the sidebar's three draggable lists. A drag only
/// reorders inside its own namespace; the one deliberate cross-namespace move
/// (a top-level folder dropped onto a virtual group) is opted into by the
/// target's `accepts` closure.
enum SidebarReorderNamespace {
    /// Top-level folders and virtual workspaces, one shared manual order.
    static let entries = "sidebar.entries"
    /// Member folders of one virtual workspace.
    static func members(_ groupId: UUID) -> String {
        "sidebar.members.\(groupId.uuidString)"
    }
    /// Tasks of one folder's task tree.
    static func tasks(_ workspaceId: UUID) -> String {
        "sidebar.tasks.\(workspaceId.uuidString)"
    }
}

private struct DraggableWorkspaceRow: View {
    @Bindable var workspace: Workspace
    @Bindable var store: WorkspaceStore
    /// Non-nil when this folder renders inside an aggregate virtual workspace;
    /// drag/drop then reorders inside that group instead of the top level.
    var scopeGroupId: UUID? = nil
    /// Non-nil only for source workspaces that own at least one worktree.
    /// Worktree rows themselves render via `SidebarWorkspaceRow` directly,
    /// without this wrapper: they can't be reordered, and take a dropped tab
    /// through `TabDropTarget`.
    var disclosure: SidebarWorkspaceRow.WorktreeDisclosure? = nil
    var onCreateWorktree: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
    var onGoToSource: (() -> Void)? = nil
    /// Groups this project can be put into directly from its context menu.
    var virtualWorkspaceTargets: [SidebarWorkspaceRow.VirtualWorkspaceTarget] = []
    var onMoveToVirtualWorkspaceGroup: ((UUID) -> Void)? = nil
    var onMoveOutOfVirtualWorkspace: (() -> Void)? = nil
    var onMoveToNewVirtualWorkspace: (() -> Void)? = nil
    /// `⌥⌘N` chip for this folder — nil on worktrees, which are nested rows
    /// rather than entries in the folder list the keys count.
    var keyLabel: String? = nil
    var scheduledBadge: SidebarWorkspaceRow.ScheduledBadge? = nil
    var scheduledRules: [ScheduledTaskMenuSummary] = []
    var scheduledFolderPath: String? = nil
    var onOpenScheduledTasks: (() -> Void)? = nil
    var onEditScheduledRule: ((UUID) -> Void)? = nil

    @State private var dropState = ReorderDropState()

    var body: some View {
        // While gathering, the row is a marquee start point, not a drag source:
        // an AppKit drag session would swallow the mouse and the band would
        // never appear over a project head.
        if store.isBulkSelecting {
            rowBase
        } else {
            rowBase
                .reorderDragSource(
                    namespace: namespace,
                    id: workspace.id.uuidString
                ) {
                    ReorderDragPreview(title: workspace.title, systemName: "folder")
                }
                .reorderSourceDimming(namespace: namespace, id: workspace.id.uuidString)
                .reorderDropTarget(
                    namespace: namespace,
                    id: workspace.id.uuidString,
                    axis: .vertical,
                    state: dropState,
                    accepts: { snapshot in acceptsDrop(snapshot) },
                    onDrop: { snapshot, edge in performDrop(snapshot, edge: edge) },
                    acceptsForeignString: {
                        store.tabDragInFlightId.map { store.canDropTab($0, onto: workspace) } ?? false
                    },
                    onForeignStringDrop: { strings in
                        guard let id = strings.first.flatMap(UUID.init) else { return false }
                        return store.dropTab(id, onto: workspace)
                    }
                )
        }
    }

    /// Reorder namespace this folder lives in: the group's member list when
    /// nested inside an aggregate folder, the shared top-level list otherwise.
    private var namespace: String {
        scopeGroupId.map { SidebarReorderNamespace.members($0) } ?? SidebarReorderNamespace.entries
    }

    /// Whether the drag in flight may land on this folder head. Same list →
    /// reorder within the list's pin bucket; a top-level folder dropped on a
    /// member of an aggregate folder joins that group. A drag from another
    /// list (or across the pinned boundary) is refused so no misleading
    /// indicator is ever shown.
    private func acceptsDrop(_ snapshot: ReorderDragSnapshot) -> Bool {
        guard let draggedId = UUID(uuidString: snapshot.id), draggedId != workspace.id else { return false }
        if snapshot.namespace == namespace {
            if let scope = scopeGroupId {
                return store.canReorderWorkspace(inVirtualWorkspace: scope, movingId: draggedId, onto: workspace.id)
            }
            return store.canReorderSidebarEntry(draggedId, onto: workspace.id)
        }
        if snapshot.namespace == SidebarReorderNamespace.entries, let scope = scopeGroupId {
            guard let dragged = store.workspaces.first(where: { $0.id == draggedId }),
                  dragged.worktreeParentId == nil,
                  store.ownerVirtualWorkspace(for: draggedId) == nil
            else { return false }
            return store.ownerVirtualWorkspace(for: workspace.id)?.id == scope
        }
        return false
    }

    private func performDrop(_ snapshot: ReorderDragSnapshot, edge: ReorderDropEdge) -> Bool {
        guard let draggedId = UUID(uuidString: snapshot.id) else { return false }
        if snapshot.namespace == namespace {
            if let scope = scopeGroupId {
                return withAnimation(.easeInOut(duration: 0.18)) {
                    store.moveWorkspace(
                        inVirtualWorkspace: scope,
                        movingId: draggedId,
                        relativeTo: workspace.id,
                        placement: edge.placement
                    )
                }
            }
            return withAnimation(.easeInOut(duration: 0.18)) {
                store.moveSidebarEntry(draggedId, relativeTo: workspace.id, placement: edge.placement)
            }
        }
        if snapshot.namespace == SidebarReorderNamespace.entries, let scope = scopeGroupId {
            withAnimation(.easeInOut(duration: 0.18)) {
                store.assignWorkspaces([draggedId], to: scope)
            }
            return true
        }
        return false
    }

    private var rowBase: some View {
        return SidebarWorkspaceRow(
            workspace: workspace,
            isActive: workspace.id == store.activeWorkspaceId,
            canCloseOthers: store.workspaces.count > 1,
            onActivate: { store.activateWorkspace(workspace) },
            onToggleFilesPanel: {
                withAnimation(Theme.chromeTransition) {
                    store.toggleFilesPanel(on: workspace.id)
                }
            },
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
            virtualWorkspaceTargets: virtualWorkspaceTargets,
            onMoveToVirtualWorkspaceGroup: store.isBulkSelecting ? nil : onMoveToVirtualWorkspaceGroup,
            onMoveOutOfVirtualWorkspace: store.isBulkSelecting ? nil : onMoveOutOfVirtualWorkspace,
            onMoveToNewVirtualWorkspace: store.isBulkSelecting ? nil : onMoveToNewVirtualWorkspace,
            onTogglePin: store.isBulkSelecting ? nil : onTogglePin,
            onAddTask: store.isBulkSelecting ? nil : { anchor in
                if let anchor {
                    FolderPlusWheelPresenter.shared.plusClicked(
                        workspace: workspace,
                        anchor: anchor,
                        store: store
                    )
                } else {
                    store.addMainTask(in: workspace)
                }
            },
            filesPanelActive: store.filesPanelActiveFolderId == workspace.id,
            onOpenGitView: { store.revealGitView(on: workspace.id) },
            bulkCount: store.bulkCount(for: workspace),
            bulkSelecting: store.isBulkSelecting,
            bulkWorkspaceSelected: store.isBulkSelected(emptyFolder: workspace),
            keyLabel: keyLabel,
            scheduledBadge: scheduledBadge,
            scheduledRules: scheduledRules,
            onOpenScheduledTasks: onOpenScheduledTasks,
            onOpenScheduledFolder: scheduledFolderPath.map { path in
                { ScheduledTaskRoute.openSettings(folder: path, startsNewRule: false) }
            },
            onEditScheduledRule: onEditScheduledRule
        )
        .overlay {
            DropZoneOutline(
                shape: Theme.chromeSelectionShape,
                isActive: dropState.isForeignTargeted
            )
        }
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
        DropZoneOutline(shape: RoundedRectangle(cornerRadius: 10), isActive: opensWorkspace)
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
