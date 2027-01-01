import AppKit
import SwiftUI

/// The sidebar's 会话 dimension — one flat list of every task across every
/// project, grouped exactly like `conversationHTML` in `prototype-gui-v3.html`:
/// pinned first under 已置顶, then 今天 / 昨天 / 更早 while the sort is
/// 最近结束 ↓, otherwise one 全部会话 group. Each row carries the project it
/// belongs to, its agent mark and the time its last turn ended.
struct SidebarConversationList: View {
    @Bindable var store: WorkspaceStore
    let flashingId: UUID?
    let locatePulse: Int

    private let readCoordinator = SidebarCircuitReadCoordinator.shared

    var body: some View {
        // One sort per render: the drawn order, the sync signature and the
        // armed target all read from the same list.
        let computed = SidebarListRules.sortConversation(allEntries, sort: store.sidebarSort)
        let groups = groupedEntries(computed)
        if groups.isEmpty {
            SidebarEmptyLabel(text: String(localized: "No matching sessions", bundle: .ygbxResources))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: 0) {
                        if let label = group.label {
                            SidebarGroupLabel(title: label)
                        }
                        ForEach(group.entries, id: \.row.id) { entry in
                            SidebarConversationRow(
                                entry: entry,
                                isSelected: isSelected(entry),
                                isFlashing: flashingId == entry.row.id,
                                locatePulse: locatePulse,
                                store: store
                            )
                            .id(entry.row.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // Recency reorders glide: armed moves commit after the settle
            // window, then rows slide instead of teleporting.
            .animation(
                isStabilizing ? .easeInOut(duration: 0.3) : nil,
                value: groups.flatMap { $0.entries.map { $0.row.id } }
            )
            .task(id: ConversationSyncSignature(
                stabilize: isStabilizing, ids: computed.map(\.row.id)
            )) {
                if isStabilizing {
                    readCoordinator.syncFolderOrder(
                        group: Self.groupKey, computed: computed.map(\.row.id)
                    )
                } else {
                    readCoordinator.clearFolderOrder(groups: [Self.groupKey])
                }
            }
        }
    }

    private static let groupKey = "conversations"

    /// 最近结束 is the only state-driven key here; manual/created order and a
    /// narrowing filter are user-driven and must land on the spot.
    private var isStabilizing: Bool {
        store.sidebarSortKey == .updated
            && store.sidebarFilter == .all
            && store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private struct ConversationSyncSignature: Equatable {
        var stabilize: Bool
        var ids: [UUID]
    }

    // MARK: - Data

    private struct Group {
        let label: String?
        let entries: [SidebarConversationEntry]
    }

    private var allEntries: [SidebarConversationEntry] {
        var out: [SidebarConversationEntry] = []
        for workspace in store.workspaces {
            let rows = workspace.taskRows
            let titles = TaskTitles.titles(for: rows, in: workspace)
            var rowsById: [UUID: TaskRow] = [:]
            rowsById.reserveCapacity(rows.count)
            for row in rows { rowsById[row.id] = row }
            for row in rows {
                let parentTitle = row.session.parentId
                    .flatMap { rowsById[$0] }
                    .map { titles[$0.id] ?? $0.session.title }
                out.append(SidebarConversationEntry(
                    workspace: workspace,
                    row: row,
                    parentTitle: parentTitle,
                    title: titles[row.id] ?? row.session.title
                ))
            }
        }
        return out.filter { entry in
            SidebarListRules.matches(store.sidebarFilter, session: entry.row.session)
                && SidebarListRules.matchesConversation(query: store.sidebarQuery, entry: entry)
        }
    }

    private func groupedEntries(_ computed: [SidebarConversationEntry]) -> [Group] {
        // Hold the previous committed order while a recency reorder is still
        // inside its settle window; membership changes pass straight through.
        let sorted: [SidebarConversationEntry]
        if isStabilizing, !computed.isEmpty {
            let byId = Dictionary(uniqueKeysWithValues: computed.map { ($0.row.id, $0) })
            let shown = readCoordinator.displayedFolderOrder(
                group: Self.groupKey, computed: computed.map(\.row.id)
            )
            sorted = shown.count == computed.count ? shown.compactMap { byId[$0] } : computed
        } else {
            sorted = computed
        }
        guard !sorted.isEmpty else { return [] }
        // The prototype's `grouped` reads the RAW key: 手动排序 falls back to
        // 最近结束 for ordering but still draws a single 全部会话 group.
        let groupedByDay = store.sidebarSortKey == .updated && !store.sidebarSortAscending
        let hasPinned = sorted.contains { $0.row.session.isPinned }

        var groups: [Group] = []
        var currentBucket = ""
        var currentLabel: String?
        var currentEntries: [SidebarConversationEntry] = []

        func flush() {
            guard !currentEntries.isEmpty else { return }
            groups.append(Group(label: currentLabel, entries: currentEntries))
            currentEntries = []
        }

        for entry in sorted {
            let pinned = entry.row.session.isPinned
            let bucket = pinned
                ? "pinned"
                : (groupedByDay
                    ? SidebarListRules.dayBucket(SidebarListRules.endTime(of: entry.row.session))
                    : "all")
            if bucket != currentBucket {
                flush()
                currentBucket = bucket
                if pinned {
                    currentLabel = String(localized: "Pinned", bundle: .ygbxResources)
                } else if groupedByDay {
                    currentLabel = bucket
                } else {
                    currentLabel = hasPinned
                        ? String(localized: "All sessions", bundle: .ygbxResources)
                        : nil
                }
            }
            currentEntries.append(entry)
        }
        flush()
        return groups
    }

    private func isSelected(_ entry: SidebarConversationEntry) -> Bool {
        // Same single-highlight rule as the project tree: while the center
        // file tree is up, its folder owns the highlight and task rows rest.
        store.centerFilesFolderId == nil
            && store.activeWorkspaceId == entry.workspace.id
            && entry.workspace.activeSession?.id == entry.row.id
    }
}

/// `.conv-item` — one agent/status mark, title line and a mono meta line with
/// the project, then the end time on the trailing edge. The agent identity is
/// carried by the leading mark, so it is not repeated in the meta line.
private struct SidebarConversationRow: View {
    let entry: SidebarConversationEntry
    let isSelected: Bool
    let isFlashing: Bool
    let locatePulse: Int
    let store: WorkspaceStore

    @State private var isHovered = false

    /// 悬浮全名卡片的输入，含义与任务树行完全一致。
    @State private var titleWidths = SidebarTitleWidths()
    @State private var rowRect: CGRect = .zero

    private var titleFont: Font {
        Theme.sidebarDisplay(13.5, weight: isSelected || activity.isRunning || hasUnread ? .medium : .regular)
    }

    private var session: Session { entry.row.session }
    private var activity: SessionActivityReadout { SessionActivityReadout(session: session) }
    /// Same debt as a task row in the tree — this list is where a user browses
    /// *across* folders, so it has to answer "which one" on its own.
    private var hasUnread: Bool { session.unseenResultCount > 0 }

    /// Blocked on the user — the same "someone has to answer this" state the
    /// tree's rows show, so the flat list cannot quietly drop it.
    private var isAttention: Bool { activity.state == .attention }

    /// v4 single state decision shared by the glyph, the word and the tile.
    private var rowStatus: SidebarRowStatus {
        SidebarRowStatus(session: session).resolvedForSelection(
            isSelected: isSelected,
            isDone: activity.isDone
        )
    }
    private var agentName: String {
        session.displayAgent.isShell
            ? String(localized: "Command line", bundle: .ygbxResources)
            : session.displayAgent.title
    }

    /// 批量选择 — same store-backed membership as a tree row, so switching
    /// dimensions mid-gather keeps every tick where it was.
    private var isBulkSelecting: Bool { store.isBulkSelecting }
    private var isBulkChecked: Bool { store.bulkSelection.contains(entry.row.id) }

    /// A click on the gather box must not also run the row's own tap: that one
    /// toggles the same id again, so a tick would immediately un-tick itself.
    /// The tree row carries the same guard; without it here the mode looked
    /// dead in the 会话 list only.
    @State private var rowTapSuppressedUntil: Date = .distantPast

    private func suppressRowTap() {
        rowTapSuppressedUntil = Date().addingTimeInterval(0.25)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // v4: the same neutral glass avatar tile a task row uses; the
            // gather box borrows this slot in 批量 mode.
            AgentAvatarTile(
                session: session,
                size: Theme.sidebarPrimaryMarkSize,
                isSelected: isSelected,
                status: rowStatus,
                isHovered: isHovered,
                flowActive: rowStatus == .done ? activity.showsDoneFlow : rowStatus != .idle
            )
            .opacity(isBulkSelecting ? 0 : 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    // Only a side task that still HAS a parent gets the ↳;
                    // a promoted orphan is a top-level row now.
                    if entry.parentTitle != nil {
                        Text(verbatim: "↳")
                            .font(Theme.sidebarDisplay(9))
                            .foregroundStyle(Theme.chromeFaint)
                    }
                    Text(title)
                        .font(titleFont)
                        .foregroundStyle(
                            isSelected
                                ? Theme.chromeForeground
                                : Theme.chromeForeground.opacity(isHovered ? 0.88 : 0.78)
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // Same two-width comparison as a tree row: only a title
                        // the row genuinely clipped earns a card.
                        .background {
                            SidebarTitleWidthProbe(title: title, font: titleFont)
                        }
                        .onPreferenceChange(SidebarTitleWidthPreference.self) { widths in
                            if widths != titleWidths { titleWidths = widths }
                        }
                }

                meta
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background {
            if isBulkSelecting {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: BulkRowFramePreference.self,
                        value: [entry.row.id: proxy.frame(in: .named(BulkListSpace.name))]
                    )
                }
            }
        }
        // Where this row sits in the window, for the full-name card.
        .background { titleHintAnchorReport }
        .onPreferenceChange(SidebarTitleAnchorPreference.self) { rect in
            if rect != rowRect { rowRect = rect }
            SidebarTitleHint.shared.follow(owner: entry.row.id, anchor: rect)
        }
        .background {
            // v4: flat rows. The selected row wears the same cool-slate card as
            // the task tree (radius 11, 1.5px hairline, leading accent bar), a
            // gathered row gets the quiet fill, and hover is a neutral
            // lightening — no violet bar, no state wash, no flowing frame.
            ZStack {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Theme.sidebarSelectedCardFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Theme.sidebarSelectedCardStroke, lineWidth: 2)
                        )
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(Theme.sidebarSelectionAccent)
                                .frame(width: 3)
                                .padding(.vertical, 8)
                                .padding(.leading, 3)
                        }
                } else if isBulkChecked {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Theme.taskSelectionStyle.fill.opacity(0.45))
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.chromeForeground.opacity(0.035))
                }
            }
        }
        // Same 14pt box as a tree row, on the dot's slot.
        .overlay(alignment: .leading) {
            if isBulkSelecting {
                BulkCheckBox(
                    isChecked: isBulkChecked,
                    help: isBulkChecked
                        ? String(localized: "Deselect", bundle: .ygbxResources)
                        : String(localized: "Select this task", bundle: .ygbxResources),
                    action: {
                        suppressRowTap()
                        store.toggleBulkSelection(entry.row.id)
                    }
                )
                .padding(.leading, 4)
            }
        }
        .locateHighlight(active: isFlashing, pulse: locatePulse, cornerRadius: 10)
        // `.st-flash` — a status change flashes this row in its new state's
        // colour, exactly like the task rows it mirrors.
        .activityFlash(signature: activity.signature, tint: activity.tint, cornerRadius: 10)
        .contentShape(Rectangle())
        .onTapGesture {
            guard Date() >= rowTapSuppressedUntil else { return }
            if store.isBulkSelecting {
                store.toggleBulkSelection(
                    entry.row.id,
                    extending: NSEvent.modifierFlags.contains(.shift)
                )
                return
            }
            store.focusTask(session, in: entry.workspace)
        }
        .onHover { hovering in
            isHovered = hovering
            updateTitleHint(hovering: hovering)
        }
        .hoverCursor(.pointingHand)
        .onChange(of: title) { _, _ in
            if isHovered { updateTitleHint(hovering: true) }
        }
        .help("\(title) · \(entry.workspace.title) · \(activity.label)")
    }

    private var title: String {
        entry.title ?? session.title
    }

    /// The row's rect in the window-content space the hover card lays out in.
    private var titleHintAnchorReport: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: SidebarTitleAnchorPreference.self,
                value: proxy.frame(in: .named(SidebarTitleHintSpace.name))
            )
        }
    }

    /// Only a clipped title raises a card, and never while 批量选择 or a menu
    /// owns the row — the same rule the task tree applies.
    private func updateTitleHint(hovering: Bool) {
        guard hovering,
              !isBulkSelecting,
              !SidebarKeyHints.shared.isShowing,
              titleWidths.isTruncated,
              rowRect != .zero
        else {
            SidebarTitleHint.shared.hide(owner: entry.row.id)
            return
        }
        SidebarTitleHint.shared.schedule(
            SidebarTitleHintContent(
                owner: entry.row.id,
                title: singleLine(title),
                meta: titleHintMeta
            ),
            anchor: rowRect
        )
    }

    private var titleHintMeta: String {
        [entry.workspace.title, session.displayAgent.title, session.modelReadout?.text ?? "", activity.label]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var meta: some View {
        HStack(spacing: 5) {
            // v5: the state moved to the avatar tile's border; the meta line
            // leads with the worktree mark (has / has-not) before the project.
            SidebarWorktreeMark(
                detail: store.worktreeDetail(for: session, in: entry.workspace),
                onTap: entry.workspace.worktreeParentId != nil && !isBulkSelecting
                    ? { suppressRowTap(); store.requestCloseWorkspace(entry.workspace) }
                    : nil,
                onHoverChange: { hovering in
                    SidebarWorktreeHover.update(workspace: entry.workspace, store: store, hovering: hovering)
                }
            )
            .opacity(isBulkSelecting ? 0 : 1)
            .allowsHitTesting(!isBulkSelecting)

            if let readout = session.modelReadout {
                SidebarModelReadoutView(readout: readout)
                    .opacity(isBulkSelecting ? 0 : 1)
            }

            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(Theme.sidebarSystem(size: 10.5))
                Text(entry.workspace.title)
                    .font(Theme.sidebarMono(10.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.chromeFaint)
            .frame(minWidth: 0)

            Spacer(minLength: 4)

            // The flowing border identifies the row; the numeral only appears
            // when more than one result is waiting. The column stays put.
            if hasUnread, SidebarUnreadGuide.showsRowCount(session.unseenResultCount) {
                UnreadCountChip(count: session.unseenResultCount)
            }
            // One slot, two states: 结束多久 for a quiet row, the 已运行
            // stopwatch for a live one. Selection no longer swaps it for a
            // 当前 pill — the row's own tint already says "you are here", and
            // the row you are sitting on is exactly the one you want a time for.
            if activity.isRunning {
                RunningClock(since: activity.runningSince, size: 11)
            } else {
                RelativeTimeLabel(date: SidebarListRules.endTime(of: session), width: nil, size: 11)
            }
        }
        .lineLimit(1)
    }
}
