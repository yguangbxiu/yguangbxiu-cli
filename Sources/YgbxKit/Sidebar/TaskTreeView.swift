import AppKit
import SwiftUI

/// The sidebar's 项目 → 任务 → 侧边任务 rows. The 已归档 fold is global now —
/// it lives at the bottom of `SidebarView`, not inside each project.
///
/// Metrics come straight from `prototype-gui-v3.html`:
///  • the list hangs off a 1px rail (`.project-tasks`: margin-left 17,
///    padding-left 9), and side tasks hang off a second rail inside it
///    (`.task-children`: margin-left 8, padding-left 7);
///  • a task row is a 27pt strip: 7pt status dot, 11.5pt title, a green
///    当前 pill, then badges — with the action cluster overlaid on the
///    trailing edge, so revealing it never re-truncates the title.
///
/// Rows come from `Workspace.taskRows` — a walk of the split tree — not from
/// a list kept alongside it. That is what makes "中间区 N 块 = 左侧 N 行" a
/// property of the code rather than a promise.
struct TaskTreeView: View {
    @Bindable var workspace: Workspace
    let store: WorkspaceStore
    /// Task row the sidebar's 回到当前任务 is pulsing; nil the rest of the time.
    var flashingId: UUID? = nil
    /// The search cursor (see `WorkspaceStore.resolvedSidebarSearchSelectionId`).
    /// Passed down instead of read per row so one render resolves it once.
    var searchSelectionId: UUID? = nil
    /// Height of the sidebar scroll viewport, reported by `SidebarView`. The
    /// load-more row compares its y in `BulkListSpace` against this to know
    /// when scrolling has reached the folded remainder.
    var listViewportHeight: CGFloat = 0

    /// Which main tasks have their side tasks folded away. Ephemeral by
    /// design (like `SidebarView.collapsedParents`).
    @State private var collapsedKids: Set<UUID> = []
    /// Projects with more than `taskLimit` main tasks start folded to the
    /// first five. 更多 N reveals one more page (and scrolling to the end
    /// reveals further pages); 收起 folds back to the first page.
    @State private var visiblePageCount = 1
    /// Scroll bookkeeping for the load-more row. A plain class on purpose: the
    /// row reports on every scroll frame and none of those writes should
    /// invalidate the view.
    @State private var showMoreTracker = TaskListShowMoreTracker()

    /// How many main task rows a folded project keeps on screen per page.
    private static let taskLimit = 5

    /// Frames and flow state of the wire-target rows currently laid out —
    /// running, waiting on you, failed or unread — reported by the rows
    /// themselves in `SidebarUnreadWire.rowSpaceName`. See `folderWire`.
    @State private var wireRowFrames: [UUID: WireRowFrame] = [:]
    /// The selected (or search-cursor) row's rect in the same space — drives
    /// the single quiet full-width card drawn behind the rows and the wire.
    @State private var selectedRowFrame: CGRect = .zero

    /// Where the trunk starts, in this view's space: the top edge. The folder
    /// head sits one 3pt stack gap plus a 5pt well offset above it; starting at
    /// the view's top edge makes the trunk emerge from under the head card.
    private static let headBottomOffset: CGFloat = 0

    var body: some View {
        let families = taskFamilies
        let rowCounts = families.map { 1 + $0.kids.count }
        let totalRows = rowCounts.reduce(0, +)
        let fold = SidebarListRules.foldedFamilies(
            rowCounts: rowCounts,
            limit: Self.taskLimit * visiblePageCount,
            isNarrowing: isNarrowing
        )
        let visibleFamilies = Array(families.prefix(fold.familyCount))
        // Display order, flattened: a family is its main row followed by the
        // side rows actually drawn under it. This is the list `⌘1…⌘9` counts,
        // and the one published to `SidebarKeyHints`, so a folded row is not
        // just unnumbered — it is unreachable, which is the point.
        let visibleIds = visibleFamilies.flatMap { [$0.row.id] + $0.kids.map(\.id) }
        // Only the active folder wears chips: numbering restarts in every
        // folder, so painting `⌘2` on a folder whose `⌘2` would not fire there
        // would be a lie. `⌘N` always means "the Nth row of where I am".
        let keyLabels = workspace.id == store.activeWorkspaceId
            ? SidebarKeyHints.labels(for: visibleIds, folder: false)
            : [:]

        VStack(alignment: .leading, spacing: 2) {
            ForEach(visibleFamilies, id: \.row.id) { family in
                mainTask(family.row, kids: family.kids, keyLabels: keyLabels)
            }
            if fold.hiddenTasks > 0 {
                SidebarShowMoreRow(
                    systemName: "chevron.down",
                    title: String.localizedStringWithFormat(
                        String(localized: "More %d tasks", bundle: .ygbxResources),
                        fold.hiddenTasks
                    )
                ) {
                    loadNextTaskPage()
                }
                .background { showMoreAnchorReport }
            }
            if visiblePageCount > 1, !isNarrowing, totalRows > Self.taskLimit {
                SidebarShowMoreRow(
                    systemName: "chevron.up",
                    title: String(localized: "Show less", bundle: .ygbxResources)
                ) {
                    collapseTaskPages()
                }
            }
            addTaskRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // `.project-tasks` (v4) — flat list: the single folder container in
        // `SidebarView` is the surface, tasks sit straight on it below the
        // head. The leading padding only reserves the gutter for the trunk.
        .padding(.leading, Theme.sidebarTaskWellInset)
        .padding(.bottom, 6)
        .padding(.leading, Theme.sidebarTaskWellGutter)
        // Rows report their frames here so the wire is drawn against real
        // laid-out positions. Declared on each project's tree, so a `.named`
        // lookup resolves to the nearest one — every folder gets its own space.
        .coordinateSpace(.named(SidebarUnreadWire.rowSpaceName))
        .onPreferenceChange(UnreadRowFramePreference.self) { frames in
            if frames != wireRowFrames { wireRowFrames = frames }
        }
        .onPreferenceChange(SidebarSelectedRowFramePreference.self) { rect in
            if rect != selectedRowFrame { selectedRowFrame = rect }
        }
        .onPreferenceChange(TaskListShowMoreAnchorPreference.self) { minY in
            handleShowMorePosition(minY, hasHiddenRows: fold.hiddenTasks > 0)
        }
        // The one quiet full-width card (v4): spans the folder container's
        // inner width and wraps the trunk, the rounded branch and the landing
        // into the tile — drawn behind the rows and the wire, above the
        // container fill.
        .background {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    if selectedRowFrame.height > 2 {
                        let cardHeight = max(0, selectedRowFrame.height - 2)
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Theme.sidebarSelectedCardFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(Theme.sidebarSelectedCardStroke, lineWidth: 1.5)
                            )
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(Theme.sidebarSelectionAccent)
                                    .frame(width: 3)
                                    .padding(.vertical, 8)
                                    .padding(.leading, 3)
                            }
                            .frame(width: max(0, proxy.size.width - 10), height: cardHeight)
                            .offset(x: 5, y: selectedRowFrame.minY + 1)
                            .allowsHitTesting(false)
                    }
                    // Row scan bands + whole-perimeter flowing border, drawn
                    // above the selected card but below every row's content.
                    SidebarRowFlowLayer(frames: Array(wireRowFrames.values))
                }
            }
        }
        // Keep the `⌘N` registry in step with what is actually drawn: this runs
        // whenever the visible set changes (更多 N, a folded side task, a new
        // task), and the menu command resolves digits against the same list.
        .task(id: visibleIds) {
            SidebarKeyHints.shared.setTaskOrder(visibleIds, for: workspace.id)
        }
        // A folded folder stops drawing its tree, so its list of visible rows is
        // no longer the truth: drop it, or ⌘N keeps reaching into a folder the
        // sidebar is hiding (and the chips stay claimable for rows that are gone).
        .onDisappear {
            SidebarKeyHints.shared.clearTaskOrder(for: workspace.id)
        }
        // `.flow-wire` — trunk down the rail, a rounded branch into each wire
        // target: unread, blocked or running. Drawn last so it sits above the
        // rows and the scan veil, and it never intercepts a click. Rows that
        // are folded or not realized have no frame, so their branch simply is
        // not drawn — the prototype's "folded folders get no wires" rule,
        // obtained from the measurements themselves.
        .overlay(alignment: .topLeading) {
            ProjectUnreadWire(geometry: folderWire)
        }
        // Locate may land on a side task whose parent is folded; opening that
        // fold here is what gives the scroll target a row to land on.
        .onChange(of: flashingId) { _, id in
            revealFlashRow(id)
        }
        // Selecting a task that is currently behind 更多 (会话 view, ⌘L, a
        // deep link) opens the fold so the current row is visible. A plain
        // launch does not: the project stays at five until asked.
        .onChange(of: workspace.activeSession?.id) { _, id in
            revealHiddenActiveTask(id)
        }
        .onAppear { revealFlashRow(flashingId) }
    }

    /// The wire's geometry for the rows currently on screen. Each row carries
    /// its own `StatusFlowKind`, so a folder can show a blue running branch
    /// beside a gold unread one without either colour winning the whole wire.
    /// Sorted by y inside the geometry, so dictionary order never leaks in.
    private var folderWire: UnreadWireGeometry {
        UnreadWireGeometry(
            wireFrames: Array(wireRowFrames.values),
            headBottom: Self.headBottomOffset
        )
    }

    // MARK: - Rows

    private var isNarrowing: Bool {
        !store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || store.sidebarFilter != .all
    }

    private var mainRows: [TaskRow] {
        let all = workspace.taskRows
        // A row is top-level when it has no parent OR its parent is gone.
        // `TaskRow.isSide` only knows the former, so a side task whose main
        // was just archived would otherwise disappear from the tree even
        // though its block is still on screen.
        let liveMainIds = Set(all.compactMap { $0.session.parentId == nil ? $0.id : nil })
        let topLevel = all.filter { row in
            guard let parentId = row.session.parentId else { return true }
            return !liveMainIds.contains(parentId)
        }
        let visible = isNarrowing
            ? topLevel.filter { row in
                matches(row) || allSideRows(of: row).contains(where: matches)
            }
            : topLevel
        return SidebarListRules.sortTasks(visible, sort: store.sidebarSort)
    }

    /// Side tasks belonging to `row`, in display order (filtered + sorted when
    /// the header is narrowing).
    private func sideRows(of row: TaskRow) -> [TaskRow] {
        let kids = allSideRows(of: row)
        let visible = isNarrowing ? kids.filter(matches) : kids
        return SidebarListRules.sortTasks(visible, sort: store.sidebarSort)
    }

    private func allSideRows(of row: TaskRow) -> [TaskRow] {
        workspace.taskRows.filter { $0.session.parentId == row.id }
    }

    private func matches(_ row: TaskRow) -> Bool {
        SidebarListRules.matchesRow(
            filter: store.sidebarFilter,
            query: store.sidebarQuery,
            title: title(for: row),
            session: row.session
        )
    }

    /// A parent shown only because a child matched gets the prototype's
    /// `.ctx` treatment (opacity .62) — without it the extra row would look
    /// like it matched the query itself.
    private func isContextRow(_ row: TaskRow) -> Bool {
        isNarrowing && !matches(row)
    }

    private func revealFlashRow(_ id: UUID?) {
        guard let id,
              let row = workspace.taskRows.first(where: { $0.id == id })
        else { return }
        if let parentId = row.session.parentId {
            collapsedKids.remove(parentId)
        }
        expandFoldIfHidden(sessionId: id)
    }

    /// Open enough pages to bring `sessionId` (or its main task) into view
    /// when it sits past the current page.
    private func expandFoldIfHidden(sessionId: UUID) {
        guard !isNarrowing else { return }
        let all = mainRows
        guard all.count > Self.taskLimit else { return }
        let mainId = workspace.taskRows.first { $0.id == sessionId }?.session.parentId ?? sessionId
        guard let index = all.firstIndex(where: { $0.id == mainId }) else { return }
        let neededPages = index / Self.taskLimit + 1
        guard neededPages > visiblePageCount else { return }
        showMoreTracker.gate.disarm()
        visiblePageCount = neededPages
    }

    private func revealHiddenActiveTask(_ id: UUID?) {
        guard let id else { return }
        expandFoldIfHidden(sessionId: id)
    }

    /// One more batch behind 更多 N — clicking never dumps the whole list.
    private func loadNextTaskPage() {
        showMoreTracker.gate.disarm()
        withAnimation(.easeOut(duration: 0.14)) {
            visiblePageCount += 1
        }
    }

    /// Fold back to the first page.
    private func collapseTaskPages() {
        showMoreTracker.gate.disarm()
        withAnimation(.easeOut(duration: 0.14)) {
            visiblePageCount = 1
        }
    }

    /// The 更多 row's y in the sidebar's scroll space. Scrolling down moves it
    /// up (smaller y); inserting rows above pushes it down (larger y).
    private var showMoreAnchorReport: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: TaskListShowMoreAnchorPreference.self,
                value: proxy.frame(in: .named(BulkListSpace.name)).minY
            )
        }
    }

    /// Scroll-to-load for the folded remainder. The gate decides when a
    /// downward scroll has reached the 更多 row; the first page stays an
    /// explicit fold, so auto-load only runs once 更多 has been opened.
    private func handleShowMorePosition(_ minY: CGFloat, hasHiddenRows: Bool) {
        guard hasHiddenRows else {
            showMoreTracker.gate.reset()
            return
        }
        if showMoreTracker.gate.observe(
            minY: minY,
            viewportHeight: listViewportHeight,
            canAutoLoad: visiblePageCount > 1
        ) {
            visiblePageCount += 1
        }
    }

    /// A main task and the side rows that would be drawn under it — the unit
    /// 更多-count works with, so a parent is never separated from its
    /// children by the fold.
    private struct TaskFamily {
        let row: TaskRow
        let kids: [TaskRow]
    }

    private var taskFamilies: [TaskFamily] {
        mainRows.map { row in
            let collapsed = collapsedKids.contains(row.id) && !isNarrowing
            return TaskFamily(row: row, kids: collapsed ? [] : sideRows(of: row))
        }
    }

    @ViewBuilder
    private func mainTask(_ row: TaskRow, kids: [TaskRow], keyLabels: [UUID: String]) -> some View {
        let collapsed = collapsedKids.contains(row.id) && !isNarrowing
        TaskRowView(
            row: row,
            title: title(for: row),
            depth: 0,
            hasChildren: !allSideRows(of: row).isEmpty,
            isKidsCollapsed: collapsed,
            onToggleKids: { toggleKids(row.id) },
            workspace: workspace,
            store: store,
            isFlashing: flashingId == row.id,
            isContext: isContextRow(row),
            keyLabel: keyLabels[row.id],
            searchSelectionId: searchSelectionId
        )
        .id(row.id)
        if !kids.isEmpty && !collapsed {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(kids, id: \.id) { kid in
                    TaskRowView(
                        row: kid,
                        title: title(for: kid),
                        depth: 1,
                        hasChildren: false,
                        isKidsCollapsed: false,
                        onToggleKids: {},
                        workspace: workspace,
                        store: store,
                        isFlashing: flashingId == kid.id,
                        isContext: false,
                        keyLabel: keyLabels[kid.id],
                        searchSelectionId: searchSelectionId
                    )
                    .id(kid.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 0)
            // `.task-children`' rail — a touch stronger than the project's.
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Theme.chromeForeground.opacity(0.12))
                    .frame(width: 1)
            }
            .padding(.leading, 8)
        }
    }

    private func toggleKids(_ id: UUID) {
        withAnimation(.easeOut(duration: 0.16)) {
            if collapsedKids.contains(id) {
                collapsedKids.remove(id)
            } else {
                collapsedKids.insert(id)
            }
        }
    }

    /// 「＋ 新建任务」— `.add-task-row` / `.add-task-btn`.
    private var addTaskRow: some View {
        Button {
            store.addMainTask(in: workspace)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(Theme.sidebarSystem(size: 9, weight: .medium))
                    .frame(width: 11, height: 11)
                Text(String(localized: "New task", bundle: .ygbxResources))
                    .font(Theme.sidebarDisplay(10.5))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.chromeMuted)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(String(localized: "New task (⌘T)", bundle: .ygbxResources))
        .padding(.top, 4)
        .padding(.trailing, 5)
        .padding(.leading, 1)
    }

    // MARK: - Row titles

    /// Forwarder kept for the tests: the rules live in `TaskTitles`, beside
    /// the tree, so the pane header can use them too.
    static func displayTitles(for rows: [TaskRow], in workspace: Workspace) -> [UUID: String] {
        TaskTitles.titles(for: rows, in: workspace)
    }

    private func title(for row: TaskRow) -> String {
        workspace.taskTitles[row.id] ?? row.session.title
    }
}

/// Scroll bookkeeping for the load-more row. Plain class (not `@Observable`):
/// it is written on every scroll frame, and only the page flip should
/// re-render the tree.
@MainActor
private final class TaskListShowMoreTracker {
    var gate = TaskFoldScrollGate()
}

/// The 更多 row's y in the sidebar scroll space (`BulkListSpace`).
private struct TaskListShowMoreAnchorPreference: PreferenceKey {
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

/// One task row — `.task-row` from the prototype.
/// `.add-task-btn`-style quiet row used by 更多 N / 收起. Kept inside the
/// task column so it lines up with the titles above it.
private struct SidebarShowMoreRow: View {
    let systemName: String
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(Theme.sidebarSystem(size: 8, weight: .semibold))
                    .frame(width: 9)
                Text(title)
                    .font(Theme.sidebarDisplay(10.5))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovered ? Theme.taskSelection : Theme.chromeFaint)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(isHovered ? Theme.chromeForeground.opacity(0.04) : .clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .hoverCursor(.pointingHand)
    }
}

private struct TaskRowView: View {
    let row: TaskRow
    let title: String
    /// 0 = main task, 1 = side task. Drives `.task-row`'s inline
    /// `padding-left: 4 + depth * 10`.
    let depth: Int
    let hasChildren: Bool
    let isKidsCollapsed: Bool
    let onToggleKids: () -> Void
    @Bindable var workspace: Workspace
    let store: WorkspaceStore
    /// `.task-flash` — the green pulse 回到当前任务 leaves on the row.
    var isFlashing = false
    /// `.task-row.ctx` — shown only because a side task matched the search,
    /// so the parent reads as context rather than as a hit.
    var isContext = false
    /// `⌘N` chip while ⌘ is held — nil when this row is not one of the active
    /// folder's numbered rows.
    var keyLabel: String? = nil
    /// The search cursor, when the list is narrowed. Same id as the row means
    /// this row wears the selected chrome instead of the live current task.
    var searchSelectionId: UUID? = nil

    @State private var isHovered = false
    /// A click on a trailing action must not also select + fold the row.
    @State private var rowTapSuppressedUntil: Date = .distantPast

    private func suppressRowTap() {
        rowTapSuppressedUntil = Date().addingTimeInterval(0.25)
    }
    @State private var isContextMenuOpen = false
    @State private var isRenameOpen = false
    @State private var pendingRename = ""
    /// The task menu's in-place drill-down: 「常用命令 5 ›」 swaps the same
    /// popover to the quick list instead of nesting a second flyout.
    @State private var showsCommands = false

    /// 悬浮全名卡片的两个输入：标题想要多宽 / 实际分到多宽，以及这一行在窗口
    /// 内容坐标系里的位置。都来自 preference，取值相等时不会再次回调。
    @State private var titleWidths = SidebarTitleWidths()
    @State private var rowRect: CGRect = .zero

    /// One font value for both the row and its measuring probe — the probe has
    /// to measure the face the title is actually drawn in, including the
    /// medium weight a selected / running / unread row takes.
    private var titleFont: Font {
        Theme.sidebarDisplay(13, weight: .medium)
    }

    /// Title ink: the prototype lifts task titles slightly off pure foreground
    /// so rows read calm, not poster-black (still full contrast in dark).
    private var titleColor: Color {
        Theme.chromeForeground.opacity(0.94)
    }

    /// Search / filter force children open; the row click leaves the fold
    /// state alone so clearing the query restores what the user had.
    private var isNarrowing: Bool {
        !store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || store.sidebarFilter != .all
    }

    /// The live current task. Deliberately silent while the list is narrowing:
    /// the search cursor is the selected state then, and two violet bars in one
    /// list would make both unreadable.
    private var isSelected: Bool {
        guard !isNarrowing else { return false }
        guard store.activeWorkspaceId == workspace.id else { return false }
        guard workspace.activePaneId == row.paneId else { return false }
        return workspace.root.pane(id: row.paneId)?.activeTabId == row.id
    }

    /// The search cursor — same chrome as "current", but owned by the keyboard
    /// (↑↓) and by a click while the list is narrowed.
    private var isSearchPick: Bool {
        isNarrowing && searchSelectionId == row.id
    }

    /// One rule for the fill, the bar, the ring, the title weight and the
    /// unread marks: whoever is selected wins, and during a search that is the
    /// pick, not the background current task.
    private var showsSelection: Bool { isSelected || isSearchPick }

    /// 批量选择 — the row's membership, read straight off the store so the
    /// tree, the conversation list and the header bar can never disagree.
    private var isBulkSelecting: Bool { store.isBulkSelecting }
    private var isBulkChecked: Bool { store.bulkSelection.contains(row.id) }

    private var activity: SessionActivityReadout { SessionActivityReadout(session: session) }

    /// "Running" in the sense the row paints, which is the mark's precedence:
    /// attention and failure outrank running, so the row tint must agree with
    /// the glyph — otherwise one row would claim two states at once.
    private var isRunningRow: Bool { activity.isRunning }

    private var session: Session { row.session }

    /// 待查看 — a finished turn this row still owes you. Deliberately *not*
    /// derived from `activity.isDone`: done is a status, unread is a debt, and
    /// only the debt survives the read.
    private var hasUnread: Bool { session.unseenResultCount > 0 }

    /// Whether this row is waiting on an answer (待输入) rather than an
    /// approval. Reads the same OSC 7501 phase the status mark uses, so the
    /// wire's violet question never disagrees with the glyph's dotted ring.
    private var isInputRow: Bool {
        activity.state == .attention
            && AgentStatusPresentation.attentionKind(from: session.programStatusPhase) == .question
    }

    /// The single flow decision for this row — the wire and the border both
    /// read it, so one row cannot flow in two states at once.
    private var rowFlowKind: StatusFlowKind? {
        StatusFlowKind.forRow(
            isRunning: isRunningRow,
            isServing: activity.isServing,
            isAttention: isAttentionRow,
            isInput: isInputRow,
            hasFailure: activity.hasFailure,
            hasUnread: hasUnread,
            isSelected: showsSelection,
            isDone: activity.showsDoneFlow
        )
    }

    /// Leading padding before the avatar tile: chevron lane + depth indent.
    private var leadingInset: CGFloat {
        Theme.sidebarChevronLane + CGFloat(depth) * Theme.sidebarIndentStep
    }

    /// v4 status for this row: drives the avatar tile, the second-line glyph +
    /// word and the branch flow kind. One decision, no per-surface drift.
    private var rowStatus: SidebarRowStatus {
        SidebarRowStatus(session: session).resolvedForSelection(
            isSelected: showsSelection,
            isDone: activity.isDone
        )
    }
    private var isShellAgent: Bool { session.displayAgent.isShell }
    private var agentName: String {
        isShellAgent
            ? String(localized: "Command line", bundle: .ygbxResources)
            : session.displayAgent.title
    }

    /// The row's rect in the tree's space, handed to the folder's wire. Every
    /// row reports (v4: wires are always drawn; idle rows get a static branch
    /// with `kind == nil`). The branch's end is this row's avatar tile left.
    /// Pulled out of `body` as its own view: inlined, the `GeometryReader` plus
    /// `preference(key:value:)` inside a body that already carries twenty
    /// modifiers tips the type checker over its time budget.
    private var wireFrameReport: some View {
        GeometryReader { proxy in
            let rect = proxy.frame(in: .named(SidebarUnreadWire.rowSpaceName))
            return Color.clear.preference(
                key: UnreadRowFramePreference.self,
                value: [row.id: WireRowFrame(
                    id: row.id,
                    frame: rect,
                    kind: rowFlowKind,
                    tileLeft: rect.minX + leadingInset
                )]
            )
        }
    }

    /// The selected row's rect — draws the single quiet full-width card behind
    /// the rows and the wire. Empty for every other row.
    private var selectedFrameReport: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: SidebarSelectedRowFramePreference.self,
                value: showsSelection ? proxy.frame(in: .named(SidebarUnreadWire.rowSpaceName)) : .zero
            )
        }
    }

    /// The row's rect in the window-content space the hover card lays out in.
    /// Its own view for the same reason as `wireFrameReport`: a `GeometryReader`
    /// inlined into `body` pushes the type checker over its budget.
    private var titleHintAnchorReport: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: SidebarTitleAnchorPreference.self,
                value: proxy.frame(in: .named(SidebarTitleHintSpace.name))
            )
        }
    }

    /// Hover in/out for the full-name card. Only a title the row could not fit
    /// raises one — an untruncated row stays quiet — and never while another
    /// overlay (menu, rename field, ⌘ chips, 批量 gather) owns the row.
    private func updateTitleHint(hovering: Bool) {
        guard hovering,
              !isBulkSelecting,
              !isContextMenuOpen,
              !isRenameOpen,
              !SidebarKeyHints.shared.isShowing,
              titleWidths.isTruncated,
              rowRect != .zero
        else {
            SidebarTitleHint.shared.hide(owner: row.id)
            return
        }
        SidebarTitleHint.shared.schedule(
            SidebarTitleHintContent(
                owner: row.id,
                title: singleLine(title),
                meta: titleHintMeta
            ),
            anchor: rowRect
        )
    }

    /// `文件夹 · agent · 状态` — the context a bare title cannot carry once it
    /// is a card floating over the list.
    private var titleHintMeta: String {
        [workspace.title, session.displayAgent.title, session.modelReadout?.text ?? "", activity.label]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// The prototype hands `commitWires` only the rows that are unread *and*
    /// not selected, and `unreadPip` returns nothing for the selected row: the
    /// row you are sitting on is where the wire started, not a destination, and
    /// a branch into it would cross the violet selection bar. One rule for the
    /// wash, the chip, the bar and the wire — otherwise the row would claim to
    /// be both "current" and "waiting for you".
    private var showsUnreadMarks: Bool { hasUnread && !showsSelection }

    /// Blocked on the user: the row is asking a question (a choice prompt), or
    /// a tool is waiting for approval. Outranks running in the mark, so the
    /// sweep has to follow the mark or the row would flow in one state's colour
    /// while showing another state's glyph.
    private var isAttentionRow: Bool { activity.state == .attention }

    /// The row's fill — also the colour the hover controls fade in over.
    /// v4: unselected rows are flat (no state wash, no border). Selection is
    /// the single full-width card drawn by `TaskTreeView`; a gathered row gets
    /// the same quiet slate fill so "picked for archiving" stays legible.
    private var fill: Color {
        if showsSelection { return .clear }
        if isBulkChecked { return Theme.sidebarSelectedCardFill }
        if isHovered { return Theme.chromeForeground.opacity(0.035) }
        return .clear
    }

    @ViewBuilder
    private var rowBackground: some View {
        if !showsSelection {
            if isBulkChecked {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Theme.sidebarSelectedCardFill)
            } else if isHovered {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.chromeForeground.opacity(0.035))
            }
        }
    }

    /// Second line (v5): worktree mark first, then who runs the task. The
    /// state itself now lives on the avatar tile's border / glow and on the
    /// wire, so this line reads as `[worktree] · Claude Code` (or the quiet
    /// dashed worktree placeholder for a plain project task).
    private var statusMetaLine: some View {
        HStack(spacing: 5) {
            SidebarWorktreeMark(
                detail: workspace.sidebarWorktreeDetail,
                onTap: workspace.worktreeParentId != nil && !isBulkSelecting
                    ? { suppressRowTap(); store.requestCloseWorkspace(workspace) }
                    : nil,
                onHoverChange: { hovering in
                    SidebarWorktreeHover.update(workspace: workspace, store: store, hovering: hovering)
                }
            )
            .allowsHitTesting(!isBulkSelecting)
            if let readout = session.modelReadout {
                SidebarModelReadoutView(readout: readout)
            } else {
                Text(agentName)
                    .font(Theme.sidebarMono(9.5))
                    .foregroundStyle(Theme.chromeFaint)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .lineLimit(1)
    }

    /// ⌘-hold: the row trades its clock / unread pip / action cluster for the
    /// chip that jumps here (`.show-keys` in the prototype). Read from one
    /// place so the four slots cannot disagree.
    private var showsKeyHint: Bool {
        keyLabel != nil && SidebarKeyHints.shared.isShowing && !isBulkSelecting
    }

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            // v4: neutral glass avatar tile answers only "who is running";
            // state moved to the second line (glyph + word + · + agent).
            AgentAvatarTile(
                session: session,
                size: Theme.sidebarPrimaryMarkSize,
                isSelected: showsSelection,
                status: rowStatus,
                isHovered: isHovered,
                flowActive: rowFlowKind != nil
            )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(titleFont)
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            // The same string is laid out twice: `Text` keeps
                            // the width it was given, the probe reports the
                            // width it wanted. The hover card only appears when
                            // the two disagree.
                            .background {
                                SidebarTitleWidthProbe(title: title, font: titleFont)
                            }
                            .onPreferenceChange(SidebarTitleWidthPreference.self) { widths in
                                if widths != titleWidths { titleWidths = widths }
                            }

                        // `.task-pin` — follows the title instead of sitting at
                        // a fixed leading offset.
                        if row.session.isPinned && !isBulkSelecting {
                            Image(systemName: "pin")
                                .font(Theme.sidebarSystem(size: 9, weight: .medium))
                                .foregroundStyle(Theme.taskSelection)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // The numeral is only worth its space when more than one
                    // result is waiting; the folder badge keeps the count.
                    if showsUnreadMarks, SidebarUnreadGuide.showsRowCount(session.unseenResultCount) {
                        UnreadCountChip(count: session.unseenResultCount)
                            .opacity(isHovered || showsKeyHint ? 0 : 1)
                            .animation(.easeOut(duration: 0.12), value: isHovered)
                    }

                    // `.task-time` — one fixed column at the trailing edge:
                    // the 已运行 stopwatch for a live row, 结束多久 otherwise.
                    timeSlot
                        .opacity((isHovered && !isBulkSelecting) || showsKeyHint ? 0 : 1)
                        .animation(.easeOut(duration: 0.12), value: isHovered)
                }
                statusMetaLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // `.task-row` — the chevron owns its own lane at the leading edge, and
        // the tile starts after it. Before this the chevron was painted on top
        // of the agent glyph, which read as "two things in 24pt".
        .padding(.leading, leadingInset)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: Theme.sidebarRowHeight)
        .background { rowBackground }
        // Marquee target while gathering: the row's own box, in the list's
        // space, so the rubber band hits what the eye sees.
        .background {
            if isBulkSelecting {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: BulkRowFramePreference.self,
                        value: [row.id: proxy.frame(in: .named(BulkListSpace.name))]
                    )
                }
            }
        }
        // Where this row sits in the window, for the full-name card.
        .background { titleHintAnchorReport }
        .onPreferenceChange(SidebarTitleAnchorPreference.self) { rect in
            if rect != rowRect { rowRect = rect }
            SidebarTitleHint.shared.follow(owner: row.id, anchor: rect)
        }
        // Report this row's rect so the folder's wire always has a branch
        // (v4: static for idle rows, flowing for stateful ones), and report the
        // selection rect for the single quiet card drawn in `TaskTreeView`.
        .background { wireFrameReport }
        .background { selectedFrameReport }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .trailing) {
            hoverActions.revealed(isHovered && !isBulkSelecting && !showsKeyHint)
        }
        // `.key-hint` — where the clock was, 5pt in from the trailing edge, so
        // the chip is the only thing on the row's right side while ⌘ is held.
        .overlay(alignment: .trailing) {
            if showsKeyHint, let keyLabel {
                SidebarKeyHintChip(text: keyLabel)
                    .padding(.trailing, 5)
            }
        }
        // Chevron and pin are painted into the rail, not laid out before the
        // title: a pinned row must not push its title out of the shared column.
        .overlay(alignment: .leading) {
            if !isBulkSelecting, hasChildren {
                let showsChevron = isHovered || isKidsCollapsed
                Image(systemName: "chevron.right")
                    .font(Theme.sidebarSystem(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isKidsCollapsed ? 0 : 90))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(width: 12, height: 14)
                    .background(
                        showsChevron
                            ? RoundedRectangle(cornerRadius: 3).fill(Theme.chromeBackground.opacity(0.92))
                            : nil
                    )
                    .opacity(showsChevron ? 1 : 0)
                    .padding(.leading, CGFloat(depth) * Theme.sidebarIndentStep)
                    .allowsHitTesting(false)
            }
        }
        // `.selbox` — sits exactly where the chevron was, so entering the mode
        // never moves the title; the row itself is still a target, the box is
        // the part users recognise as "this is selectable".
        .overlay(alignment: .leading) {
            if isBulkSelecting {
                BulkCheckBox(
                    isChecked: isBulkChecked,
                    help: isBulkChecked
                        ? String(localized: "Deselect", bundle: .ygbxResources)
                        : String(localized: "Select this task", bundle: .ygbxResources),
                    action: {
                        suppressRowTap()
                        store.toggleBulkSelection(row.id)
                    }
                )
                .padding(.leading, CGFloat(depth) * Theme.sidebarIndentStep)
            }
        }
        // `.task-row.flash` — a green inset ring that fades out after the
        // locate jump. Kept as an overlay so it never nudges the layout.
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Theme.activitySuccess.opacity(isFlashing ? 0.6 : 0), lineWidth: 2)
                .allowsHitTesting(false)
                // Appear at full strength, then fade — the prototype's
                // 0% → 70% → 100% ring, not a slow fade-in.
                .animation(isFlashing ? nil : .easeOut(duration: 1.05), value: isFlashing)
        }
        // `.st-flash` — status transitions get their own one-second ring in
        // the colour of the state the row just became, so the change is
        // findable even when the user is looking at another pane.
        .activityFlash(signature: activity.signature, tint: activity.tint, cornerRadius: 10)
        .opacity(isContext ? 0.62 : 1)
        .contentShape(Rectangle())
        // The whole row is the disclosure target: clicking anywhere except the
        // trailing action buttons selects the task AND folds/unfolds its side
        // tasks. Filtering forces children open, so leave the fold alone then.
        .onTapGesture {
            guard Date() >= rowTapSuppressedUntil else { return }
            // 点过侧栏就算侧栏拿到了键盘：⌘F 因此按「搜当前文件夹」解释（见
            // `AppDelegate.handleFind`）。终端一点就把这个标记收回去。
            SidebarFocus.shared.sidebarTookFocus()
            // 收窄期间点哪一行，光标就到哪一行：选中态归搜索，不归"当前任务"。
            store.selectSidebarSearchRow(row.id)
            // While gathering, a click gathers — that is the mode. The row's
            // own "open this task" remains one ⇧-free way out: the tick's
            // neighbour in the header (取消) or Esc-free cancel button.
            if isBulkSelecting {
                store.toggleBulkSelection(
                    row.id,
                    extending: NSEvent.modifierFlags.contains(.shift)
                )
                return
            }
            store.focusTask(row.session, in: workspace)
            if hasChildren, !isNarrowing {
                onToggleKids()
            }
        }
        .onHover { hovering in
            isHovered = hovering
            updateTitleHint(hovering: hovering)
        }
        .hoverCursor(.pointingHand)
        .onChange(of: title) { _, _ in
            // A rename under the pointer has to re-answer "is it clipped now".
            if isHovered { updateTitleHint(hovering: true) }
        }
        .overlay {
            if !isBulkSelecting {
                RightClickCatcher { _ in isContextMenuOpen = true }
            }
        }
        .popover(isPresented: $isContextMenuOpen, arrowEdge: .trailing) {
            if showsCommands { commandsMenu } else { contextMenu }
        }
        .onChange(of: isContextMenuOpen) { _, open in
            // Reset on close so the next right-click starts at the verbs, not
            // on last time's command list.
            if !open { showsCommands = false }
        }
        .popover(isPresented: $isRenameOpen, arrowEdge: .trailing) {
            YgbxRenameField(
                placeholder: String(localized: "Task name", bundle: .ygbxResources),
                text: $pendingRename
            ) {
                store.renameTab(row.session, to: pendingRename)
                isRenameOpen = false
            }
        }
        .help(tooltip)
    }

    /// The live cluster's tooltip — the clock is the only thing here that
    /// needs wording; the bar has none by design.
    private var runningHelp: String { activity.label }

    /// `.task-time` — one column, two states. Both are 11pt mono digits with a
    /// fixed 54pt frame so the right edge lines up down the whole list; a live
    /// run and a finished turn never change the column's geometry.
    private var timeSlot: some View {
        Group {
            if isRunningRow {
                RunningClock(since: session.runningSince, size: 10.5)
                    .frame(width: Theme.sidebarMetaColumnWidth, alignment: .trailing)
                    .help(runningHelp)
            } else {
                RelativeTimeLabel(date: SidebarListRules.endTime(of: session), width: Theme.sidebarMetaColumnWidth, size: 10.5)
                    .help(timeHelp)
            }
        }
    }

    /// The tooltip behind the column. A task that never ended a turn (a shell
    /// tab that only sat at its prompt) falls back to 最近活动 — saying
    /// "结束于" there would be a time for a turn that never ran.
    private var timeHelp: String {
        if let ended = session.lastTurnEndedAt {
            return String.localizedStringWithFormat(
                String(localized: "Ended %@", bundle: .ygbxResources),
                SidebarListRules.fullTime(ended)
            )
        }
        return String.localizedStringWithFormat(
            String(localized: "Last active %@", bundle: .ygbxResources),
            SidebarListRules.fullTime(session.lastActivityAt)
        )
    }

    /// `.task-acts` — overlaid, not inline: revealing them must not re-truncate
    /// the title. The gradient leading edge is the prototype's shadow mask,
    /// expressed in the row's own fill so it works on every theme.
    ///
    /// Gone entirely in 批量 mode: the entry point is the header's checklist
    /// button, and a row that still offered 归档/删除 next to a "gather" click
    /// is exactly how a delete gets clicked when a selection was meant.
    @ViewBuilder
    private var hoverActions: some View {
        if !isBulkSelecting {
            HStack(spacing: 1) {
                // `.task-act[data-pin-task]` leads the cluster; `.on` keeps the
                // pin violet while the row is already pinned.
                HoverableIconButton(
                    systemName: "pin",
                    fontSize: 9,
                    size: 18,
                    help: row.session.isPinned
                        ? String(localized: "Unpin task", bundle: .ygbxResources)
                        : String(localized: "Pin task", bundle: .ygbxResources),
                    action: { suppressRowTap(); store.setPinned(!row.session.isPinned, for: row.session) },
                    activeTint: row.session.isPinned ? Theme.taskSelection : nil
                )
                if store.canArchiveTask(row.session, in: workspace) {
                    HoverableIconButton(
                        systemName: "archivebox",
                        fontSize: 9,
                        size: 18,
                        help: String(localized: "Archive task", bundle: .ygbxResources),
                        action: { suppressRowTap(); store.archiveTask(row.session, in: workspace) }
                    )
                }
                // Deleting the record is the one action here that cannot be undone
                // (⌘⇧T only reopens closed tabs), so it asks first in
                // `requestDeleteRecord`. The glyph stays in the same muted tier as
                // pin/archive/＋: the confirmation sheet is where the destructive
                // red belongs, not in a row of otherwise identical icon buttons.
                // It sits before ＋ so the outermost target is never the risky one.
                HoverableIconButton(
                    systemName: "trash",
                    fontSize: 9,
                    size: 18,
                    help: String(localized: "Delete record (cannot be undone)", bundle: .ygbxResources),
                    action: { suppressRowTap(); requestDeleteRecord() }
                )
                HoverableIconButton(
                    systemName: "plus",
                    fontSize: 9,
                    size: 18,
                    help: String(localized: "New side task in a split (⌘D)", bundle: .ygbxResources),
                    action: { suppressRowTap(); store.addSideTask(to: row.session, in: workspace) }
                )
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 1)
            // `.task-acts`' opaque plate + big left shadow: the cluster sits on
            // its own copy of the sidebar surface so no title, 当前 pill or agent
            // badge shows through behind the buttons.
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Theme.chromeBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5).fill(fill)
                    }
            )
            .shadow(color: Theme.chromeBackground.opacity(0.85), radius: 6, x: -10, y: 0)
        }
    }

    /// This row's project-scoped quick list. Filtered by the row's own
    /// workspace (not the globally selected folder) and capped at five: the
    /// popover is a menu, not a scrolling browser.
    private var quickCommands: [SavedCommand] {
        let store = SavedCommandStore.shared
        return Array(
            store.ordered(
                store.visible(
                    projectPath: workspace.rootDirectory.path,
                    cwd: row.session.currentDirectory.path
                )
            ).prefix(5)
        )
    }

    /// In-place drill-down from 「常用命令 N ›」. Same popover, different
    /// content — no nested flyout to position or dismiss.
    private var commandsMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showsCommands = false
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: "‹")
                    Text(String(localized: "Back", bundle: .ygbxResources))
                    Spacer(minLength: 0)
                }
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)

            YgbxMenuDivider()

            if quickCommands.isEmpty {
                Text(String(localized: "No saved commands yet.", bundle: .ygbxResources))
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                ForEach(quickCommands) { command in
                    SavedCommandMenuRow(command: command) {
                        isContextMenuOpen = false
                        insertSavedCommand(command)
                    }
                }
            }

            YgbxMenuDivider()
            YgbxMenuRow(
                title: "View All…",
                shortcut: ShortcutAction.savedCommands.currentHint
            ) {
                isContextMenuOpen = false
                NSApp.sendAction(#selector(AppDelegate.handleShowSavedCommands), to: nil, from: nil)
            }
            YgbxMenuRow(title: "Manage Saved Commands…") {
                isContextMenuOpen = false
                NSApp.sendAction(#selector(AppDelegate.handleManageSavedCommands), to: nil, from: nil)
            }
        }
        .padding(Theme.space1)
        .frame(minWidth: 272)
        .background(Theme.chromeBackground)
    }

    private func saveCurrentCommand() {
        guard let command = row.session.saveableCommand else { return }
        // Deferred: the sheet must attach after this popover finishes its own
        // dismissal, the same reason `beginRename` defers from this menu.
        let projectPath = workspace.rootDirectory.path
        let projectTitle = workspace.title
        DispatchQueue.main.async {
            SavedCommandSheetPresenter.presentSave(
                command: command,
                projectPath: projectPath,
                projectTitle: projectTitle
            )
        }
    }

    private func insertSavedCommand(_ command: SavedCommand) {
        let session = row.session
        if command.needsFillSheet {
            DispatchQueue.main.async {
                SavedCommandSheetPresenter.presentVariables(command: command, projectTitle: workspace.title) { filled, values in
                    guard CommandInsert.deliver(filled, values: values, on: session) else {
                        NSSound.beep()
                        return
                    }
                    SavedCommandStore.shared.noteUse(id: command.id)
                }
            }
            return
        }
        guard CommandInsert.fill(command.command, on: session, allowingAgentForeground: true) else {
            NSSound.beep()
            return
        }
        SavedCommandStore.shared.noteUse(id: command.id)
    }

    /// The six verbs on one task row, each led by the same glyph its hover
    /// button uses (`pin` / `archivebox` / `trash`) so a user who learned the
    /// row's icon cluster does not have to re-read the menu. The three verbs
    /// with no hover button borrow the shape of their outcome: `pencil` edits
    /// the name, `rectangle.split.2x1` is the split the row will be born into,
    /// and `arrow.clockwise` is the round trip of one more run.
    private var contextMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            YgbxMenuRow(
                title: row.session.isPinned ? "Unpin task" : "Pin task",
                systemName: row.session.isPinned ? "pin.slash" : "pin"
            ) {
                isContextMenuOpen = false
                store.setPinned(!row.session.isPinned, for: row.session)
            }
            YgbxMenuRow(title: "Rename task…", systemName: "pencil") {
                isContextMenuOpen = false
                beginRename()
            }
            YgbxMenuRow(title: "New side task in a split", shortcut: ShortcutAction.splitRight.currentHint, systemName: "rectangle.split.2x1") {
                isContextMenuOpen = false
                store.addSideTask(to: row.session, in: workspace)
            }
            // Replay is offered whenever there is a command to replay — NOT
            // gated on the shell being at a prompt. An agent or a running
            // command no longer hides the row: `saveableCommand` carries the
            // text without the prompt gate, and `Session.requestReplay` queues
            // the run until the shell reports `available` again. Runs in place
            // without pulling the task on screen; the row's status dot and the
            // terminal output are the feedback.
            if let command = row.session.saveableCommand {
                ReplayCommandMenuRow(command: command) {
                    isContextMenuOpen = false
                    ConfirmReplayCommand.replay(command: command, on: row.session)
                }
            }
            let quick = quickCommands
            YgbxMenuRow(
                title: quick.isEmpty
                    ? String(localized: "Saved Commands (none yet)", bundle: .ygbxResources)
                    : String.localizedStringWithFormat(
                        String(localized: "Saved Commands %d ›", bundle: .ygbxResources),
                        quick.count
                    ),
                localizesTitle: false,
                isDisabled: quick.isEmpty,
                systemName: "terminal"
            ) {
                showsCommands = true
            }
            YgbxMenuRow(
                title: "Save as Saved Command…",
                isDisabled: row.session.saveableCommand == nil,
                systemName: "bookmark"
            ) {
                isContextMenuOpen = false
                saveCurrentCommand()
            }
            if store.canArchiveTask(row.session, in: workspace) {
                YgbxMenuRow(title: "Archive task", systemName: "archivebox") {
                    isContextMenuOpen = false
                    store.archiveTask(row.session, in: workspace)
                }
            }
            YgbxMenuRow(title: "Delete record", titleColor: Theme.activityFailure, systemName: "trash") {
                isContextMenuOpen = false
                requestDeleteRecord()
            }
        }
        .padding(Theme.space1)
        .frame(minWidth: 280)
        .background(Theme.chromeBackground)
    }

    /// `deleteTaskRecord` closes the block for good — no 已归档 entry and no
    /// ⌘⇧T entry — so spell out what that costs before the sheet's button
    /// does it. The last-task / running-process notes come from the same
    /// state `ConfirmCloseTab` reads, so the two dialogs can't disagree.
    private func requestDeleteRecord() {
        var reasons = [String(
            localized: "The task closes now and is not archived — this cannot be undone.",
            bundle: .ygbxResources
        )]
        if session.engine.needsConfirmQuit {
            reasons.append(String(localized: "Running processes are terminated too.", bundle: .ygbxResources))
        }
        if store.isLastLiveTask(session, in: workspace) {
            // No follow-up question any more: the folder stays (empty) either
            // way, and closing it is the sidebar's own gesture — the one that
            // comes with an undo.
            reasons.append(workspace.worktreeParentId != nil
                ? String(localized: "This is the worktree's last task; deleting it leaves the worktree empty — close it whenever you like.", bundle: .ygbxResources)
                : String.localizedStringWithFormat(
                    String(localized: "This is the last task in “%@”; the folder stays, empty.", bundle: .ygbxResources),
                    workspace.title
                ))
        }
        ConfirmDeleteRecord.request(title: title, reasons: reasons) { [weak store, weak workspace, weak session] in
            guard let store, let workspace, let session else { return }
            store.deleteTaskRecord(session, in: workspace)
        }
    }

    private func beginRename() {
        guard !isRenameOpen else { return }
        pendingRename = row.session.customTitle ?? title
        isRenameOpen = true
    }

    private var tooltip: String {
        var lines = [singleLine(title)]
        lines.append(activity.label)
        // The agent badge lost its slot to the time column, so the tooltip is
        // now the only place a row names its agent without leaving the list.
        if isRunningRow {
            let format = activity.isServing
                ? String(localized: "Resident for %@", bundle: .ygbxResources)
                : String(localized: "Running for %@", bundle: .ygbxResources)
            lines.append(String.localizedStringWithFormat(
                format,
                SidebarListRules.elapsedClock(since: session.runningSince) ?? "—"
            ))
        } else {
            lines.append(timeHelp)
        }
        // The pip says "something is waiting", never how much — the tooltip is
        // the only place the count can be read without opening the task.
        if session.unseenResultCount > 0 {
            lines.append(
                session.unseenResultCount == 1
                    ? String(localized: "1 result to review", bundle: .ygbxResources)
                    : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources),
                        session.unseenResultCount
                    )
            )
        }
        if session.isPinned {
            lines.append(String(localized: "Pinned", bundle: .ygbxResources))
        }
        if let kind = session.kind {
            lines.append(kind == .review
                ? String(localized: "Review task", bundle: .ygbxResources)
                : String(localized: "Side task", bundle: .ygbxResources))
        }
        // The tooltip still carries the agent brand (the avatar tile cannot
        // name it), and adds the concrete model + thinking level the second
        // line shows — matching the prototype's row tooltip.
        lines.append(session.displayAgent.title)
        if let readout = session.modelReadout {
            lines.append(readout.text)
        }
        lines.append(session.currentDirectory.path)
        return lines.joined(separator: "\n")
    }
}
