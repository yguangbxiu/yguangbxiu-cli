import SwiftUI

/// The sidebar's header strip — everything above the tree in
/// `prototype-gui-v3.html`: the 项目 / 会话 segmented control, the three
/// action buttons (locate / sort / open folder), the search field and the
/// four status chips, shown above the workspace list.
struct SidebarHeader: View {
    @Bindable var store: WorkspaceStore
    /// Scroll + flash are view concerns, so the header asks the sidebar to
    /// perform them instead of reaching into the scroll view itself.
    let onLocate: () -> Void
    let onOpenFolder: () -> Void

    @State private var sortMenuOpen = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SidebarDimensionSwitch(selection: store.sidebarViewDimension) { view in
                    withAnimation(.easeOut(duration: 0.12)) {
                        store.setSidebarViewDimension(view)
                    }
                }
                Spacer(minLength: 0)
                actions
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            SidebarSearchField(store: store)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            // 批量选择 takes the chips' place rather than pushing them down:
            // the chips stay laid out (invisible, inert) so the list below
            // never jumps when the mode opens or closes.
            ZStack(alignment: .center) {
                SidebarFilterChips(
                    selection: store.sidebarFilter,
                    counts: filterCounts
                ) { filter in
                    store.setSidebarFilter(filter)
                }
                .opacity(store.isBulkSelecting ? 0 : 1)
                .allowsHitTesting(!store.isBulkSelecting)

                if store.isBulkSelecting {
                    SidebarBulkBar(
                        count: store.bulkSelectionCount,
                        onArchive: archiveSelection,
                        onDelete: confirmDeleteSelection,
                        onSelectAll: { store.selectAllBulk() },
                        onInvert: { store.invertBulkSelection() },
                        onCancel: { store.endBulkSelection() }
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }

    // MARK: - 批量选择

    /// Archiving keeps the record, so it needs no question — the mode ends and
    /// the rows leave the list.
    private func archiveSelection() {
        store.bulkArchiveSelection()
    }

    /// Deleting is final inside the app: spell out what the batch is about to
    /// take with it before anything is torn down. Counted first — after the
    /// first delete the live rows are gone and the numbers would drift.
    private func confirmDeleteSelection() {
        let summary = store.bulkDeletionSummary()
        let itemCount = summary.total + summary.emptyFolders
        guard itemCount > 0 else { return }
        var reasons: [String] = []
        if summary.total > 0 {
            reasons.append(String.localizedStringWithFormat(
                String(localized: "Selected %d records will be deleted. They are not archived and cannot be restored.", bundle: .ygbxResources),
                summary.total
            ))
        }
        if summary.emptyFolders > 0 {
            reasons.append(String.localizedStringWithFormat(
                String(localized: "%d empty folders will close and leave the sidebar.", bundle: .ygbxResources),
                summary.emptyFolders
            ))
        }
        if summary.running > 0 {
            reasons.append(String.localizedStringWithFormat(
                String(localized: "%d of those tasks are running; their processes are terminated too.", bundle: .ygbxResources),
                summary.running
            ))
        }
        if summary.sideTasks > 0 {
            reasons.append(String.localizedStringWithFormat(
                String(localized: "Their %d side tasks move up one level; they are not deleted.", bundle: .ygbxResources),
                summary.sideTasks
            ))
        }
        if summary.total > 0 {
            reasons.append(String(localized: "Agent conversation files are kept and stay in History.", bundle: .ygbxResources))
        }
        ConfirmDeleteRecord.request(
            title: String.localizedStringWithFormat(
                String(localized: "%d items", bundle: .ygbxResources),
                itemCount
            ),
            reasons: reasons,
            isBulk: true
        ) {
            store.bulkDeleteSelection()
        }
    }

    /// Live counts for the two chips that report work in flight — 运行中 and
    /// 待处理 (attention + failed command). 全部 / 已完成 stay unnumbered: once
    /// the two actionable counts are known, a total and a remainder are noise.
    private var filterCounts: [SidebarTaskFilter: Int] {
        var counts: [SidebarTaskFilter: Int] = [:]
        // 当前文件夹范围下，chips 报的也必须是这个文件夹的数——否则筛选
        // 一按就空，而芯片上的数字还在说别处有活。
        let scopedId = store.sidebarSearchScope.folderId
        for workspace in store.workspaces {
            if let scopedId, workspace.id != scopedId { continue }
            for row in workspace.taskRows {
                counts[SidebarListRules.filterState(of: row.session), default: 0] += 1
            }
        }
        return counts
    }

    /// `.side-actions` — 26pt buttons, 4pt apart. The sort button stays
    /// violet while a non-manual sort is on, exactly like `.icon-btn.has-sort`.
    private var actions: some View {
        HStack(spacing: 4) {
            HoverableIconButton(
                systemName: "scope",
                fontSize: 13,
                size: 26,
                help: String(localized: "Back to the current task (⌘L)", bundle: .ygbxResources),
                action: onLocate
            )
            HoverableIconButton(
                systemName: "arrow.up.arrow.down",
                fontSize: 13,
                size: 26,
                help: sortHelp,
                action: { sortMenuOpen.toggle() },
                activeTint: store.sidebarSortKey == .manual ? nil : Theme.taskSelection,
                activePlate: false
            )
            .popover(isPresented: $sortMenuOpen, arrowEdge: .top) {
                SidebarSortMenu(store: store)
                    .padding(6)
                    .frame(width: 172)
                    .background(Theme.chromeBackground)
            }
            HoverableIconButton(
                systemName: "folder.badge.plus",
                fontSize: 13,
                size: 26,
                help: String(localized: "Open a local folder", bundle: .ygbxResources),
                action: onOpenFolder
            )
            // 批量选择's one permanent entry point. It lives here rather than
            // on the rows so the mode is findable without hovering, and so a
            // task row never carries an extra checkbox in its resting state.
            // The glyph is the prototype's own path data (two ticks + two
            // bars), not SF's `checklist` — see `BulkToggleGlyph`.
            HoverableIconButton(
                size: 26,
                help: store.isBulkSelecting
                    ? String(localized: "Exit bulk selection", bundle: .ygbxResources)
                    : String(localized: "Select tasks in bulk", bundle: .ygbxResources),
                action: {
                    if store.isBulkSelecting {
                        store.endBulkSelection()
                    } else {
                        // Gather the row you are on so the mode has something to
                        // show from its first frame — but only when that row is
                        // inside the current filter, otherwise the bar would
                        // count a row the list isn't drawing.
                        let active = store.active?.activeSession?.id
                        let visible = active.map { store.bulkSelectableIds.contains($0) } ?? false
                        store.beginBulkSelection(with: visible ? active : nil)
                    }
                },
                activeTint: store.isBulkSelecting ? Theme.bulkSelectInk : nil,
                activePlate: false
            ) {
                BulkToggleGlyph()
            }
        }
    }

    private var sortHelp: String {
        let sort = store.sidebarSort
        let direction = sort.key == .manual ? "" : " \(sort.directionGlyph)"
        return String.localizedStringWithFormat(
            String(localized: "Sort: %@", bundle: .ygbxResources),
            sort.key.title + direction
        )
    }
}

/// `.segmented` — 8pt container, 2pt padding, 25pt buttons. The active pill
/// is the prototype's violet tint with the lighter violet label.
private struct SidebarDimensionSwitch: View {
    let selection: SidebarViewDimension
    let onSelect: (SidebarViewDimension) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SidebarViewDimension.allCases) { dimension in
                SidebarSegmentButton(
                    title: dimension.title,
                    isOn: dimension == selection
                ) {
                    onSelect(dimension)
                }
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.chromeForeground.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
    }
}

private struct SidebarSegmentButton: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.sidebarDisplay(11.5))
                .foregroundStyle(
                    isOn
                        ? Theme.sidebarAccentText
                        : (isHovered ? Theme.chromeForeground : Theme.chromeMuted)
                )
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isOn ? Theme.taskSelection.opacity(0.16) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// `.side-search` — 30pt field, 7pt radius, violet focus ring.
///
/// Three ways in, one field: `⌘F` (this folder), `⌘⇧F` (all folders) and bare
/// typing after the sidebar was clicked. All three go through the store's
/// `sidebarSearchFocusRequest`, so the field never has to know which gesture
/// asked for the keyboard — only that a new request arrived.
private struct SidebarSearchField: View {
    @Bindable var store: WorkspaceStore
    @FocusState private var isFocused: Bool
    /// The last focus request this field acted on; requests are a counter so
    /// pressing ⌘F twice with no typing in between still re-focuses.
    @State private var handledFocusRequest = 0

    /// The folder a scoped search is pinned to, or nil for 全部.
    private var scopedFolderTitle: String? {
        guard let id = store.sidebarSearchScope.folderId else { return nil }
        return store.workspaces.first { $0.id == id }?.title
    }

    private var placeholder: String {
        scopedFolderTitle == nil
            ? String(localized: "Search projects / tasks / agents…", bundle: .ygbxResources)
            : String(localized: "Search in this folder…", bundle: .ygbxResources)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            field
            if let scopedFolderTitle {
                scopeChip(scopedFolderTitle)
            }
        }
    }

    private var field: some View {
        TextField(placeholder, text: $store.sidebarQuery)
            .textFieldStyle(.plain)
            .font(Theme.sidebarDisplay(11.5))
            .foregroundStyle(Theme.chromeForeground)
            .focused($isFocused)
            .padding(.leading, 10)
            .padding(.trailing, 26)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Theme.chromeForeground.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        isFocused ? Theme.taskSelection.opacity(0.55) : Theme.chromeHairline,
                        lineWidth: 1
                    )
            )
            .shadow(
                color: isFocused ? Theme.taskSelection.opacity(0.08) : .clear,
                radius: 3
            )
            .overlay(alignment: .trailing) {
                if !store.sidebarQuery.isEmpty {
                    Button {
                        store.sidebarQuery = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(Theme.sidebarSystem(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.chromeFaint)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                    .help(String(localized: "Clear search", bundle: .ygbxResources))
                    .padding(.trailing, 5)
                }
            }
            .onExitCommand { escape() }
            .onSubmit { jumpToFirstHit() }
            .onChange(of: store.sidebarSearchFocusRequest) { _, request in
                requestFocus(request)
            }
            .onAppear { requestFocus(store.sidebarSearchFocusRequest) }
            // PaneView keeps the keyboard in text controls by default; this
            // flag is how it tells the sidebar's field apart from the
            // terminal's own search bar, so clicking the pane can leave it.
            .onChange(of: isFocused) { _, focused in
                store.sidebarSearchFocused = focused
                if focused { SidebarFocus.shared.sidebarTookFocus() }
            }
            .onDisappear { store.sidebarSearchFocused = false }
    }

    /// 「仅：<文件夹> · 搜索全部」— without this the user has no way of telling
    /// a folder-scoped search from a global one, and would read the smaller
    /// result set as a bug.
    private func scopeChip(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "folder")
                .font(Theme.sidebarSystem(size: 8.5, weight: .medium))
            Text(title)
                .font(Theme.sidebarDisplay(10.5))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 2)
            Button {
                store.sidebarSearchScope = .all
            } label: {
                Text(String(localized: "Search all", bundle: .ygbxResources))
                    .font(Theme.sidebarDisplay(10.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(String(localized: "Search every folder (⌘⇧F)", bundle: .ygbxResources))
        }
        .foregroundStyle(Theme.taskSelection)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(Capsule().fill(Theme.taskSelection.opacity(0.12)))
        .overlay(Capsule().strokeBorder(Theme.taskSelection.opacity(0.28), lineWidth: 1))
    }

    private func requestFocus(_ request: Int) {
        guard request > handledFocusRequest else { return }
        handledFocusRequest = request
        isFocused = true
    }

    /// Esc: first press clears the needle, second leaves the field — the same
    /// two-step every macOS search field has. Leaving also drops the scope so
    /// the next ⌘F starts from "this folder" again.
    private func escape() {
        if !store.sidebarQuery.isEmpty {
            store.sidebarQuery = ""
            return
        }
        isFocused = false
        store.sidebarSearchScope = .all
        SidebarFocus.shared.releaseFocus()
    }

    /// Enter: open the row under the search cursor (↑↓ moved it), then leave
    /// search mode so the tree is readable again around the task that just
    /// came up. Without a row to land on — a folder-name-only hit — the first
    /// match decides.
    private func jumpToFirstHit() {
        guard store.focusSidebarSearchSelection() else { return }
        store.clearSidebarSearch()
        isFocused = false
        store.requestLocateActiveTask()
    }
}

/// `.filter-chips` — 23pt pills on a 4pt grid, wrapping like the prototype's
/// `flex-wrap` (at the 220pt sidebar width four chips can land on one line
/// or spill onto a second, depending on the language's glyph widths).
private struct SidebarFilterChips: View {
    let selection: SidebarTaskFilter
    let counts: [SidebarTaskFilter: Int]
    let onSelect: (SidebarTaskFilter) -> Void

    var body: some View {
        ChipFlowLayout(spacing: 4, lineSpacing: 4) {
            ForEach(SidebarTaskFilter.allCases) { filter in
                // Only the two actionable chips report a number; 全部 and
                // 已完成 stay quiet so the row reads as "what needs doing".
                let counted = filter == .running || filter == .attention
                let count = counted ? (counts[filter] ?? 0) : 0
                SidebarChip(
                    filter: filter,
                    isOn: filter == selection,
                    count: count,
                    showsLiveGlyph: filter == .running && count > 0,
                    countTint: filter == .attention ? Theme.activityAttentionInk : Theme.sidebarChipAccent
                ) {
                    onSelect(filter)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SidebarChip: View {
    let filter: SidebarTaskFilter
    let isOn: Bool
    /// Shown only for the actionable chips — see `SidebarHeader.filterCounts`.
    var count: Int = 0
    /// 运行中 carries the same spinning arc the rows use, so the chip reads
    /// as "work in flight" before its number is read.
    var showsLiveGlyph = false
    var countTint: Color = Theme.sidebarChipAccent
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if showsLiveGlyph {
                    ActivitySpinner(side: 7)
                }
                Text(filter.title)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(Theme.sidebarMono(9, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(countTint)
                }
            }
            .font(Theme.sidebarDisplay(10.5))
            .foregroundStyle(
                isOn
                    ? Theme.sidebarChipText
                    : (isHovered ? Theme.chromeMuted : Theme.chromeFaint)
            )
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                Capsule().fill(isOn ? Theme.sidebarChipAccent.opacity(0.12) : .clear)
            )
            .overlay(
                Capsule().strokeBorder(
                    isOn
                        ? Theme.sidebarChipAccent.opacity(0.35)
                        : (isHovered ? Theme.chromeForeground.opacity(0.14) : Theme.chromeHairline),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(chipHelp)
    }

    private var title: String { filter.title }

    private var chipHelp: String {
        guard count > 0 else { return title }
        // Switch on the filter, never on the (translated) display title: the
        // old comparison silently stopped matching the moment the copy changed.
        return filter == .running
            ? String.localizedStringWithFormat(
                String(localized: "%d tasks running", bundle: .ygbxResources), count
            )
            : String.localizedStringWithFormat(
                String(localized: "%d tasks waiting for you", bundle: .ygbxResources), count
            )
    }
}

/// `.sort-menu` — title, one row per key with a violet tick and direction,
/// then the "click again to flip" footnote.
private struct SidebarSortMenu: View {
    @Bindable var store: WorkspaceStore

    private var keys: [SidebarSortKey] {
        // `.sort-menu.is-conv .sort-item[data-key="manual"] { display: none }`
        store.sidebarViewDimension == .conversation
            ? [.created, .updated]
            : [.created, .updated, .manual]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "Sort by", bundle: .ygbxResources))
                .font(Theme.sidebarDisplay(10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(Theme.chromeFaint)
                .padding(.horizontal, 8)
                .padding(.top, 5)
                .padding(.bottom, 7)

            ForEach(keys) { key in
                SidebarSortMenuRow(
                    key: key,
                    sort: store.sidebarSort,
                    isOn: key == store.sidebarSortKey
                ) {
                    store.setSidebarSort(key)
                }
            }

            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(height: 1)
                .padding(.top, 4)

            Text(String(localized: "Click the current item again to flip the direction", bundle: .ygbxResources))
                .font(Theme.sidebarDisplay(9.5))
                .foregroundStyle(Theme.chromeFaint)
                .lineSpacing(1.5)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)
        }
    }
}

private struct SidebarSortMenuRow: View {
    let key: SidebarSortKey
    let sort: SidebarSort
    let isOn: Bool
    let action: () -> Void

    @State private var isHovered = false

    /// The prototype shows the current direction on the active row and the
    /// key's DEFAULT direction on the others — so an inactive row still hints
    /// which way it would sort.
    private var direction: String {
        guard key != .manual else { return "" }
        if isOn { return sort.directionGlyph }
        return key.defaultAscending ? "↑" : "↓"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text("✓")
                    .font(Theme.sidebarSystem(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.taskSelection)
                    .opacity(isOn ? 1 : 0)
                    .frame(width: 14, alignment: .leading)
                Text(key.title)
                    .font(Theme.sidebarDisplay(11.5))
                    .foregroundStyle(isOn || isHovered ? Theme.chromeForeground : Theme.chromeMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(direction)
                    .font(Theme.sidebarMono(10))
                    .foregroundStyle(Theme.taskSelection)
                    .opacity(isOn ? 1 : (isHovered ? 0.55 : 0))
            }
            .padding(.horizontal, 8)
            .frame(height: 27)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isOn ? Theme.taskSelection.opacity(0.1) : (isHovered ? Theme.chromeHover : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Left-aligned flow layout used by the chip row. SwiftUI has no wrapping
/// HStack; this keeps the chips on as many lines as the sidebar width needs
/// instead of clipping the fourth pill.
private struct ChipFlowLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
