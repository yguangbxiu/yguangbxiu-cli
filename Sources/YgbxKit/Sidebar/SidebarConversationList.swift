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

    var body: some View {
        let groups = groupedEntries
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
                                store: store
                            )
                            .id(entry.row.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Data

    private struct Group {
        let label: String?
        let entries: [SidebarConversationEntry]
    }

    private var allEntries: [SidebarConversationEntry] {
        var out: [SidebarConversationEntry] = []
        for workspace in store.workspaces {
            let titles = workspace.taskTitles
            for row in workspace.taskRows {
                let parentTitle = row.session.parentId
                    .flatMap { parentId in workspace.taskRows.first { $0.id == parentId } }
                    .map { titles[$0.id] ?? $0.session.title }
                out.append(SidebarConversationEntry(
                    workspace: workspace,
                    row: row,
                    parentTitle: parentTitle
                ))
            }
        }
        return out.filter { entry in
            SidebarListRules.matches(store.sidebarFilter, session: entry.row.session)
                && SidebarListRules.matchesConversation(query: store.sidebarQuery, entry: entry)
        }
    }

    private var groupedEntries: [Group] {
        let sorted = SidebarListRules.sortConversation(allEntries, sort: store.sidebarSort)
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
        store.activeWorkspaceId == entry.workspace.id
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
    let store: WorkspaceStore

    @State private var isHovered = false

    /// 悬浮全名卡片的输入，含义与任务树行完全一致。
    @State private var titleWidths = SidebarTitleWidths()
    @State private var rowRect: CGRect = .zero

    private var titleFont: Font {
        Theme.sidebarDisplay(13, weight: isSelected || activity.isRunning || hasUnread ? .medium : .regular)
    }

    private var session: Session { entry.row.session }
    private var activity: SessionActivityReadout { SessionActivityReadout(session: session) }
    /// Same debt as a task row in the tree — this list is where a user browses
    /// *across* folders, so it has to answer "which one" on its own.
    private var hasUnread: Bool { session.unseenResultCount > 0 }

    /// Blocked on the user — the same "someone has to answer this" state the
    /// tree's rows show, so the flat list cannot quietly drop it.
    private var isAttention: Bool { activity.state == .attention }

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
        HStack(alignment: .top, spacing: 13) {
            // The same composite mark a task row uses: agent glyph in a weak
            // rounded square + separated status pip, so both dimensions read
            // identically. The gather box borrows this slot in 批量 mode.
            AgentStatusMark(session: session, size: Theme.sidebarPrimaryMarkSize)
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
                            isSelected || activity.isRunning || hasUnread
                                ? Theme.chromeForeground
                                : Theme.chromeForeground.opacity(isHovered ? 0.85 : 0.74)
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
        .padding(14)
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
            // Same two layers as a tree row: the state's fill, then the band.
            // The band rides an overlay below (above the text, like the tree)
            // so only the fill is built here.
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(fill)
                if isAttention {
                    AttentionRowWash()
                } else if hasUnread, !isSelected {
                    UnreadRowWash()
                }
                if isBulkChecked {
                    BulkRowFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        // Same border rhythm as the tree rows: short dashes around the card,
        // breathing tint instead of a fill sweep that merged neighbouring rows.
        .overlay {
            Group {
                if isAttention {
                    StatusFlowBorder(kind: .attention)
                } else if activity.hasFailure {
                    StatusFlowBorder(kind: .failure)
                } else if hasUnread, !isSelected {
                    StatusFlowBorder(kind: .unread)
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    isSelected ? Theme.taskSelection.opacity(0.5) : .clear,
                    lineWidth: 1
                )
        )
        .overlay(alignment: .leading) {
            if isBulkChecked {
                BulkRowBar()
            } else if isSelected {
                Rectangle()
                    .fill(Theme.taskSelection)
                    .frame(width: Theme.sidebarSelectionBarWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
            } else if hasUnread {
                UnreadRowBar()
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
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Theme.activitySuccess.opacity(isFlashing ? 0.6 : 0), lineWidth: 2)
                .allowsHitTesting(false)
                .animation(isFlashing ? nil : .easeOut(duration: 1.05), value: isFlashing)
        }
        // `.st-flash` — a status change flashes this row in its new state's
        // colour, exactly like the task rows it mirrors.
        .activityFlash(signature: activity.signature, tint: activity.tint, cornerRadius: 6)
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
        entry.workspace.taskTitles[entry.row.id] ?? session.title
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
        [entry.workspace.title, session.displayAgent.title, activity.label]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Selection wins (it is where you are), then the running wash — the same
    /// reading order as a task row.
    private var fill: Color {
        if isSelected { return Theme.taskSelection.opacity(0.18) }
        if activity.isRunning {
            return Theme.activityRunning.opacity(isHovered ? 0.13 : 0.09)
        }
        if hasUnread { return Theme.taskUnread.opacity(isHovered ? 0.14 : 0.10) }
        if isHovered { return Theme.chromeForeground.opacity(0.045) }
        return .clear
    }

    private var meta: some View {
        HStack(spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(Theme.sidebarSystem(size: 11))
                Text(entry.workspace.title)
                    .font(Theme.sidebarMono(10.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.taskSelection.opacity(0.75))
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
