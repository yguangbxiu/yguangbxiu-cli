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

    /// Which main tasks have their side tasks folded away. Ephemeral by
    /// design (like `SidebarView.collapsedParents`).
    @State private var collapsedKids: Set<UUID> = []
    /// Projects with more than `taskLimit` main tasks start folded to the
    /// first five; 更多 N opens the rest, 收起 puts them away again.
    @State private var showsAllTasks = false

    /// How many main task rows a folded project keeps on screen.
    private static let taskLimit = 5

    /// Frames of the unread rows currently laid out, reported by the rows
    /// themselves in `SidebarUnreadWire.rowSpaceName`. See `unreadWire`.
    @State private var unreadRowFrames: [UUID: CGRect] = [:]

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
            limit: Self.taskLimit,
            isNarrowing: isNarrowing,
            showsAll: showsAllTasks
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
                    withAnimation(.easeOut(duration: 0.14)) { showsAllTasks = true }
                }
            }
            if showsAllTasks, !isNarrowing, totalRows > Self.taskLimit {
                SidebarShowMoreRow(
                    systemName: "chevron.up",
                    title: String(localized: "Show less", bundle: .ygbxResources)
                ) {
                    withAnimation(.easeOut(duration: 0.14)) { showsAllTasks = false }
                }
            }
            addTaskRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // `.project-tasks` — a recessed well, not another flat strip. The
        // padding here is inside the panel; the gutter added after the
        // background is outside it, so the wire can run down the gutter.
        .padding(.leading, Theme.sidebarTaskWellInset)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 9)
                .fill(Theme.sidebarTaskWellFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(Theme.sidebarTaskWellStroke, lineWidth: 1)
                )
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Theme.taskSelection.opacity(0.2))
                        .frame(width: 1)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .padding(.leading, Theme.sidebarTaskWellGutter)
        .padding(.top, 5)
        // Rows report their frames here so the wire is drawn against real
        // laid-out positions. Declared on each project's tree, so a `.named`
        // lookup resolves to the nearest one — every folder gets its own space.
        .coordinateSpace(.named(SidebarUnreadWire.rowSpaceName))
        .onPreferenceChange(UnreadRowFramePreference.self) { frames in
            // Only unread rows report, and a row that just became read stops
            // reporting, so the dictionary is already the wire's target list.
            if frames != unreadRowFrames { unreadRowFrames = frames }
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
        // `.flow-wire` — trunk down the rail, a rounded branch into each unread
        // row. Drawn last so it sits above the rows and the scan veil, and it
        // never intercepts a click. Rows that are folded or not realized have no
        // frame, so their branch simply is not drawn — the prototype's "folded
        // folders get no wires" rule, obtained from the measurements themselves.
        .overlay(alignment: .topLeading) {
            ProjectUnreadWire(geometry: unreadWire, tint: guideTint, beam: guideBeam, sparkColor: guideSpark)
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

    /// The wire's colour. One tint for the whole wire, chosen by the folder's
    /// most urgent signal — the head uses the same rule, so the light leaving
    /// the head matches the light arriving at the rows. Gold means "results are
    /// waiting"; orange means "something in here is blocked on you".
    private var guideTint: Color {
        workspace.attentionTaskCount > 0 ? Theme.activityAttention : Theme.taskUnread
    }

    private var guideBeam: Color {
        workspace.attentionTaskCount > 0 ? Theme.activityAttentionBeam : Theme.taskUnreadBeam
    }

    private var guideSpark: Color {
        workspace.attentionTaskCount > 0
            ? Theme.activityAttentionBeam
            : Theme.unreadWireSpark
    }

    /// The wire's geometry for the rows currently on screen. Sorted by y inside
    /// the geometry, so dictionary order never leaks into the path.
    private var unreadWire: UnreadWireGeometry {
        UnreadWireGeometry(
            rowFrames: unreadRowFrames.map { (id: $0.key, frame: $0.value) },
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

    /// Open 更多 when `sessionId` (or its main task) sits past the first five.
    private func expandFoldIfHidden(sessionId: UUID) {
        guard !showsAllTasks, !isNarrowing else { return }
        let all = mainRows
        guard all.count > Self.taskLimit else { return }
        let mainId = workspace.taskRows.first { $0.id == sessionId }?.session.parentId ?? sessionId
        guard let index = all.firstIndex(where: { $0.id == mainId }),
              index >= Self.taskLimit
        else { return }
        showsAllTasks = true
    }

    private func revealHiddenActiveTask(_ id: UUID?) {
        guard let id else { return }
        expandFoldIfHidden(sessionId: id)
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
        Theme.sidebarDisplay(13, weight: showsSelection || isRunningRow || hasUnread ? .medium : .regular)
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

    /// The row's rect in the tree's space, handed to the folder's wire.
    /// Pulled out of `body` as its own view: inlined, the `GeometryReader` plus
    /// `preference(key:value:)` inside a body that already carries twenty
    /// modifiers tips the type checker over its time budget.
    private var wireFrameReport: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: UnreadRowFramePreference.self,
                value: [row.id: proxy.frame(in: .named(SidebarUnreadWire.rowSpaceName))]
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
        [workspace.title, session.displayAgent.title, activity.label]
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

    /// Which rows the folder's wire points at: anything that needs the user —
    /// an unread result *or* a task blocked on an answer — except the row they
    /// are sitting on. Selection is where the wire started, not a destination,
    /// and a branch into the selected row would cross the violet selection bar.
    private var reportsWireFrame: Bool { (hasUnread || isAttentionRow) && !showsSelection }

    /// The row's fill — also the colour the hover controls fade in over.
    private var fill: Color {
        if showsSelection { return Theme.taskSelection.opacity(0.16) }
        if isRunningRow { return Theme.activityRunning.opacity(0.14) }
        if isHovered { return Theme.chromeForeground.opacity(0.045) }
        return .clear
    }

    /// Background precedence: running (live) → selected (you are here) →
    /// unread (owes you) → hover. Unread's wash is a gradient anchored on the
    /// leading edge so it reads as the same light as the folder's, only dimmer.
    @ViewBuilder
    private var rowBackground: some View {
        ZStack {
            if isRunningRow {
                runningTint
            } else if isAttentionRow {
                AttentionRowWash()
            } else if showsUnreadMarks {
                UnreadRowWash()
            } else {
                fill
            }
            // Gathered wins the fill: a running or unread row can also be
            // picked for archiving, and the mode's whole job is to show what
            // the next click will act on.
            if isBulkChecked {
                BulkRowFill()
            }
        }
    }

    /// The row's state voice: short dashes travel around the *border* and the
    /// outline breathes. Replaces the old fill sweep, which blurred into one
    /// continuous wash when several need-attention rows sat together.
    /// Attention and failure are not settled by clicking, so they keep flowing
    /// even on the current row; an unread debt is settled, so it does not.
    @ViewBuilder
    private var rowFlow: some View {
        if isAttentionRow {
            StatusFlowBorder(kind: .attention)
        } else if activity.hasFailure {
            StatusFlowBorder(kind: .failure)
        } else if showsUnreadMarks {
            StatusFlowBorder(kind: .unread)
        }
    }

    /// `.task-row.run` — a cool wash anchored on the leading edge, so a running
    /// row is separable from a merely selected one at a glance.
    private var runningTint: LinearGradient {
        LinearGradient(
            colors: [
                Theme.activityRunning.opacity(isHovered ? 0.20 : 0.14),
                Theme.activityRunning.opacity(isHovered ? 0.06 : 0.03),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// ⌘-hold: the row trades its clock / unread pip / action cluster for the
    /// chip that jumps here (`.show-keys` in the prototype). Read from one
    /// place so the four slots cannot disagree.
    private var showsKeyHint: Bool {
        keyLabel != nil && SidebarKeyHints.shared.isShowing && !isBulkSelecting
    }

    var body: some View {
        HStack(spacing: 7) {
            statusMark

            // `.task-title { flex: 1 }` — the title takes the slack so the
            // time column rides the trailing edge instead of hugging the text.
            // A running row lifts its title to the foreground tier so "this
            // one is alive" survives even before the clock is read.
            HStack(spacing: 4) {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(
                        showsSelection || isRunningRow || hasUnread
                            ? Theme.chromeForeground
                            : Theme.chromeForeground.opacity(0.74)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // The same string is laid out twice: `Text` keeps the width
                    // it was given, the probe reports the width it wanted. The
                    // hover card only appears when the two disagree.
                    .background {
                        SidebarTitleWidthProbe(title: title, font: titleFont)
                    }
                    .onPreferenceChange(SidebarTitleWidthPreference.self) { widths in
                        if widths != titleWidths { titleWidths = widths }
                    }

                // `.task-pin` — follows the title instead of sitting at a fixed
                // leading offset. A pinned row must not push its title out of
                // the shared column, and the pin belongs to the words it marks.
                if row.session.isPinned && !isBulkSelecting {
                    Image(systemName: "pin")
                        .font(Theme.sidebarSystem(size: 9, weight: .medium))
                        .foregroundStyle(Theme.taskSelection)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // The row's flowing border already says "this one". The numeral is
            // only worth its space when more than one result is waiting; the
            // folder badge keeps the count either way.
            if showsUnreadMarks, SidebarUnreadGuide.showsRowCount(session.unseenResultCount) {
                UnreadCountChip(count: session.unseenResultCount)
                    .opacity(isHovered || showsKeyHint ? 0 : 1)
                    .animation(.easeOut(duration: 0.12), value: isHovered)
            }

            // `.task-time` — the row's one time, in a fixed 46pt column at the
            // trailing edge: 结束多久 for a quiet row, the 已运行 stopwatch for
            // a live one. Selection no longer replaces it with a 当前 pill —
            // the leading 2pt bar and the fill already say "you are here", and
            // the row you are sitting on is exactly the one you want a time for.
            timeSlot
                .opacity((isHovered && !isBulkSelecting) || showsKeyHint ? 0 : 1)
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        // `.task-row` — the chevron owns its own lane at the leading edge, and
        // the mark starts after it. Before this the chevron was painted on top
        // of the agent glyph, which read as "two things in 24pt".
        .padding(.leading, Theme.sidebarChevronLane + CGFloat(depth) * Theme.sidebarIndentStep)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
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
        // The band, above the content and clipped to the row's rounded shape.
        // Selection does not silence it: unlike a debt, being blocked on an
        // answer is not settled by clicking the row.
        .overlay { rowFlow }
        // Report this row's rect while it needs the user, so the folder's wire
        // has a real landing point. A background GeometryReader, not an
        // `anchorPreference`: it reports the row's own box in the tree's space,
        // which is what the prototype reads off `getBoundingClientRect`.
        .background {
            if reportsWireFrame { wireFrameReport }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        // `.task-row.selected`'s inset 2pt bar, and — same geometry — the
        // unread bar. One slot, one meaning: selection is where you are, unread
        // is where you are owed, and selecting a row settles the debt anyway.
        .overlay(alignment: .leading) {
            if isBulkChecked {
                BulkRowBar()
            } else if showsSelection {
                Rectangle()
                    .fill(Theme.taskSelection)
                    .frame(width: Theme.sidebarSelectionBarWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
            } else if showsUnreadMarks {
                UnreadRowBar()
            }
        }
        // The ring is drawn above every state wash, so a running or unread row
        // still reads as the current task at a glance.
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Theme.taskSelection.opacity(showsSelection ? 0.5 : 0), lineWidth: 1)
                .allowsHitTesting(false)
        }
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
                Image(systemName: "chevron.right")
                    .font(Theme.sidebarSystem(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isKidsCollapsed ? 0 : 90))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(width: 12, height: 12)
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
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Theme.activitySuccess.opacity(isFlashing ? 0.6 : 0), lineWidth: 2)
                .allowsHitTesting(false)
                // Appear at full strength, then fade — the prototype's
                // 0% → 70% → 100% ring, not a slow fade-in.
                .animation(isFlashing ? nil : .easeOut(duration: 1.05), value: isFlashing)
        }
        // `.st-flash` — status transitions get their own one-second ring in
        // the colour of the state the row just became, so the change is
        // findable even when the user is looking at another pane.
        .activityFlash(signature: activity.signature, tint: activity.tint, cornerRadius: 6)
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

    /// One leading mark instead of a status dot + agent badge: the agent's
    /// glyph fills a 30pt rounded square and the state sits in a separated
    /// pip at its bottom-right. Shell tabs have no agent identity and fall
    /// back to the plain `ActivityMark` inside the same 30pt slot.
    private var statusMark: some View {
        AgentStatusMark(session: session, size: Theme.sidebarPrimaryMarkSize)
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
                RunningClock(since: session.runningSince, size: 11)
                    .frame(width: Theme.sidebarMetaColumnWidth, alignment: .trailing)
                    .help(runningHelp)
            } else {
                RelativeTimeLabel(date: SidebarListRules.endTime(of: session), width: Theme.sidebarMetaColumnWidth, size: 11)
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
        if SavedCommandVariables.hasVariables(command.command) {
            DispatchQueue.main.async {
                SavedCommandSheetPresenter.presentVariables(command: command, projectTitle: workspace.title) { filled in
                    guard CommandInsert.fill(filled, on: session) else {
                        NSSound.beep()
                        return
                    }
                    SavedCommandStore.shared.noteUse(id: command.id)
                }
            }
            return
        }
        guard CommandInsert.fill(command.command, on: session) else {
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
            // Absent, not disabled, whenever the shell has nothing to hand back:
            // a dead tab, an agent owning the foreground, a command still
            // running, or no completed-command snapshot all make the row a
            // promise this action can't keep. `rerunnableShellCommand` is the
            // one gate — it carries the text, so the row exists exactly when
            // there is something to run. Runs in place without pulling the task
            // on screen: the whole point is not having to go there, and the
            // row's own status dot plus the normal failure alert are the
            // feedback. A race that empties the pending slot (deadline passed)
            // still beeps rather than closing the menu on a silent no-op.
            if let command = row.session.rerunnableShellCommand {
                // 不再把命令写进菜单标题：菜单浮在侧栏上，长命令既挤又只露半截。
                // 命令真正的落点是终端输入行——`CommandInsert.fill` 只填不执行，
                // 用户在那里看到全文、能改、能 ⌃C，回车仍由他自己按。
                YgbxMenuRow(title: "Type the last command again", systemName: "arrow.clockwise") {
                    isContextMenuOpen = false
                    CommandInsert.fill(command, on: row.session)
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
        .frame(minWidth: 200)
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
            lines.append(String.localizedStringWithFormat(
                String(localized: "Running for %@", bundle: .ygbxResources),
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
        lines.append(session.displayAgent.title)
        lines.append(session.currentDirectory.path)
        return lines.joined(separator: "\n")
    }
}
