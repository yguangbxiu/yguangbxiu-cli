import AppKit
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
    @State private var overflowOpen = false
    @State private var locateButtonLit = false
    @State private var locateLitTask: Task<Void, Never>?
    /// Measured width of the header row (already inside the horizontal padding)
    /// and of the 项目 / 会话 switch — together they decide how many action
    /// buttons fit before the trailing ones fall into `…`.
    @State private var rowWidth: CGFloat = 0
    @State private var segmentWidth: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SidebarDimensionSwitch(selection: store.sidebarViewDimension) { view in
                    withAnimation(.easeOut(duration: 0.12)) {
                        store.setSidebarViewDimension(view)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { segmentWidth = $0 }
                Spacer(minLength: 0)
                actions(availableWidth: actionsAvailableWidth)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            SidebarSearchField(store: store)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            // 批量选择 takes the tabs' place rather than pushing them down.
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
            .padding(.bottom, 4)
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
        if summary.meaningfulTasks == 0, summary.emptyFolders == 0 {
            store.bulkDeleteSelection()
            return
        }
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

    /// Width the trailing action cluster may occupy: the measured row minus
    /// the segmented switch and the 8pt gap between them. Falls back to the
    /// sidebar's own width on the very first frame before layout reports.
    private var actionsAvailableWidth: CGFloat {
        let row = rowWidth > 0 ? rowWidth : store.sidebarWidth - 20
        let segment = segmentWidth > 0 ? segmentWidth : 92
        return max(0, row - segment - 8)
    }

    /// Header actions in priority order, left to right. 会话 is a flat list
    /// with no folders or task trees, so the two fold buttons step out there.
    private var actionOrder: [SidebarHeaderAction] {
        SidebarHeaderAction.allCases.filter { action in
            guard store.sidebarViewDimension == .conversation else { return true }
            return action != .expandAll && action != .collapseAll
        }
    }

    /// Fold buttons do nothing while the list is narrowed (folds are forced
    /// open for search / filters) or while bulk-selecting rows.
    private var foldControlsDisabled: Bool {
        store.isSidebarNarrowing || store.isBulkSelecting
    }

    /// `.side-actions` — 26pt buttons, 3pt apart. Buttons that no longer fit
    /// drop into a trailing `…` menu from the right, so the default 280pt
    /// width keeps its width and the narrowest sidebar still shows 定位 plus
    /// 展开 / 收起.
    @ViewBuilder
    private func actions(availableWidth: CGFloat) -> some View {
        let order = actionOrder
        let visibleCount = SidebarHeaderFit.visibleCount(
            availableWidth: availableWidth,
            itemCount: order.count
        )
        let visible = Array(order.prefix(visibleCount))
        let overflow = Array(order.dropFirst(visibleCount))
        HStack(spacing: SidebarHeaderFit.actionSpacing) {
            ForEach(visible) { action in
                actionButton(action)
            }
            if !overflow.isEmpty {
                overflowButton(overflow)
            }
        }
        .popover(isPresented: $sortMenuOpen, arrowEdge: .top) {
            SidebarSortMenu(store: store)
                .padding(6)
                .frame(width: 172)
                .background(Theme.chromeBackground)
        }
        .onChange(of: overflow.isEmpty) { _, empty in
            if empty { overflowOpen = false }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: SidebarHeaderAction) -> some View {
        switch action {
        case .locate:
            HoverableIconButton(
                systemName: "scope",
                fontSize: 13,
                size: 26,
                help: String(localized: "Back to the current task (⌘L)", bundle: .ygbxResources),
                action: locate,
                activeTint: locateButtonLit ? Theme.taskSelectionStyle.locateHighlight : nil
            )
        case .expandAll:
            HoverableIconButton(
                systemName: "rectangle.expand.vertical",
                fontSize: 13,
                size: 26,
                help: String(localized: "Expand all folders and tasks", bundle: .ygbxResources),
                action: { withAnimation(.easeOut(duration: 0.12)) { store.expandAllSidebar() } },
                isEnabled: !foldControlsDisabled && !store.sidebarAllExpanded
            )
        case .collapseAll:
            HoverableIconButton(
                systemName: "rectangle.compress.vertical",
                fontSize: 13,
                size: 26,
                help: String(localized: "Collapse all folders and tasks", bundle: .ygbxResources),
                action: { withAnimation(.easeOut(duration: 0.12)) { store.collapseAllSidebar() } },
                isEnabled: !foldControlsDisabled && !store.sidebarAllCollapsed
            )
        case .sort:
            HoverableIconButton(
                systemName: "arrow.up.arrow.down",
                fontSize: 13,
                size: 26,
                help: sortHelp,
                action: {
                    overflowOpen = false
                    sortMenuOpen.toggle()
                },
                activeTint: store.sidebarSortKey == .manual ? nil : Theme.taskSelection,
                activePlate: false
            )
        case .addProject:
            HoverableIconButton(
                systemName: "folder.badge.plus",
                fontSize: 13,
                size: 26,
                help: String(localized: "Add a project (open, create, clone, or virtual workspace)", bundle: .ygbxResources),
                action: onOpenFolder
            )
        case .bulkSelect:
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
                action: toggleBulkSelection,
                activeTint: store.isBulkSelecting ? Theme.bulkSelectInk : nil,
                activePlate: false
            ) {
                BulkToggleGlyph()
            }
        case .staticMotion:
            // 省电静态 (prototype motion toggle): turns off motes, washes and header bands
            // while keeping wires, accents, pills and badges fully legible.
            HoverableIconButton(
                systemName: staticMotion ? "play.circle" : "leaf",
                fontSize: 12,
                size: 26,
                help: String(localized: "Static motion mode", bundle: .ygbxResources),
                action: { staticMotion.toggle() },
                activeTint: staticMotion ? Color(nsColor: CircuitPalette.mint) : nil,
                activePlate: false
            )
        }
    }

    /// Trailing `…` — holds the actions that did not fit. It lights up when
    /// any action it hides is currently on (non-manual sort, bulk selecting,
    /// static motion) so the state is not lost inside the menu.
    private func overflowButton(_ overflow: [SidebarHeaderAction]) -> some View {
        let lit = overflowHasActiveAction(overflow)
        return HoverableIconButton(
            systemName: "ellipsis",
            fontSize: 13,
            size: 26,
            help: String(localized: "More actions", bundle: .ygbxResources),
            action: {
                sortMenuOpen = false
                overflowOpen.toggle()
            },
            activeTint: lit ? Theme.taskSelection : nil,
            activePlate: false
        )
        .popover(isPresented: $overflowOpen, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(overflow) { action in
                    overflowRow(action)
                }
            }
            .padding(6)
            .frame(width: 172)
            .background(Theme.chromeBackground)
        }
    }

    @ViewBuilder
    private func overflowRow(_ action: SidebarHeaderAction) -> some View {
        switch action {
        case .locate:
            SidebarOverflowMenuRow(title: String(localized: "Back to the current task (⌘L)", bundle: .ygbxResources)) {
                overflowOpen = false
                locate()
            }
        case .expandAll:
            SidebarOverflowMenuRow(
                title: String(localized: "Expand all folders and tasks", bundle: .ygbxResources),
                isEnabled: !foldControlsDisabled && !store.sidebarAllExpanded
            ) {
                overflowOpen = false
                withAnimation(.easeOut(duration: 0.12)) { store.expandAllSidebar() }
            }
        case .collapseAll:
            SidebarOverflowMenuRow(
                title: String(localized: "Collapse all folders and tasks", bundle: .ygbxResources),
                isEnabled: !foldControlsDisabled && !store.sidebarAllCollapsed
            ) {
                overflowOpen = false
                withAnimation(.easeOut(duration: 0.12)) { store.collapseAllSidebar() }
            }
        case .sort:
            SidebarOverflowMenuRow(title: sortHelp) {
                overflowOpen = false
                // Let the overflow popover finish dismissing before the sort
                // popover asks AppKit for the same anchor window.
                DispatchQueue.main.async { sortMenuOpen = true }
            }
        case .addProject:
            SidebarOverflowMenuRow(title: String(localized: "Add a project", bundle: .ygbxResources)) {
                overflowOpen = false
                onOpenFolder()
            }
        case .bulkSelect:
            SidebarOverflowMenuRow(
                title: store.isBulkSelecting
                    ? String(localized: "Exit bulk selection", bundle: .ygbxResources)
                    : String(localized: "Select tasks in bulk", bundle: .ygbxResources)
            ) {
                overflowOpen = false
                toggleBulkSelection()
            }
        case .staticMotion:
            SidebarOverflowMenuRow(title: String(localized: "Static motion mode", bundle: .ygbxResources)) {
                overflowOpen = false
                staticMotion.toggle()
            }
        }
    }

    private func overflowHasActiveAction(_ overflow: [SidebarHeaderAction]) -> Bool {
        overflow.contains { action in
            switch action {
            case .sort: return store.sidebarSortKey != .manual
            case .bulkSelect: return store.isBulkSelecting
            case .staticMotion: return staticMotion
            case .locate, .expandAll, .collapseAll, .addProject: return false
            }
        }
    }

    private func locate() {
        onLocate()
        locateButtonLit = true
        locateLitTask?.cancel()
        locateLitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            locateButtonLit = false
        }
    }

    private func toggleBulkSelection() {
        if store.isBulkSelecting {
            store.endBulkSelection()
        } else {
            // Gather the row you are on so the mode has something to show from
            // its first frame — but only when that row is inside the current
            // filter, otherwise the bar would count a row the list isn't drawing.
            let active = store.active?.activeSession?.id
            let visible = active.map { store.bulkSelectableIds.contains($0) } ?? false
            store.beginBulkSelection(with: visible ? active : nil)
        }
    }

    @AppStorage("sidebar.circuitStaticMotion") private var staticMotion = false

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
    @State private var isFocused = false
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
        YgbxSearchField(
            placeholder: placeholder,
            text: $store.sidebarQuery,
            font: YgbxSearchField.displayFont(11.5 * Theme.sidebarFontScale, weight: .medium),
            textColor: NSColor(Theme.chromeForeground),
            placeholderColor: NSColor(Theme.chromeFaint),
            isFocused: $isFocused,
            onSubmit: { jumpToFirstHit() },
            onEscape: { escape() }
        )
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            .padding(.leading, 10)
            .padding(.trailing, 26)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Theme.chromeForeground.opacity(0.032))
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

/// Prototype `.filter-tabs`: 全部 / 待处理 / 未读 / 运行 — plain 12px text with a 2px inset bottom bar on the
/// active tab and a 1px bottom rule across the strip. No capsule fills.
private struct SidebarFilterChips: View {
    let selection: SidebarTaskFilter
    let counts: [SidebarTaskFilter: Int]
    let onSelect: (SidebarTaskFilter) -> Void

    private static let tabs: [SidebarTaskFilter] = [.all, .attention, .unread, .running]

    var body: some View {
        HStack(spacing: 18) {
            ForEach(Self.tabs) { filter in
                FilterUnderlineTab(
                    title: label(for: filter),
                    isOn: filter == selection,
                    help: help(for: filter)
                ) {
                    onSelect(filter)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .padding(.top, 4)
        .padding(.bottom, 7)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(nsColor: CircuitPalette.projLine))
                .frame(height: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(for filter: SidebarTaskFilter) -> String {
        if filter == .running { return String(localized: "Run", bundle: .ygbxResources) }
        return filter.title
    }

    private func help(for filter: SidebarTaskFilter) -> String {
        let count = filter == .attention ? (counts[.attention] ?? 0) : (filter == .running ? (counts[.running] ?? 0) : 0)
        guard count > 0 else { return label(for: filter) }
        return "\(label(for: filter)) · \(count)"
    }
}

private struct FilterUnderlineTab: View {
    let title: String
    let isOn: Bool
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: isOn || isHovered ? CircuitPalette.text : CircuitPalette.muted))
                    .lineLimit(1)
                Rectangle()
                    .fill(isOn ? Color(nsColor: CircuitPalette.text) : Color.clear)
                    .frame(height: 2)
                    .offset(y: 1)
            }
            .padding(.top, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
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

/// Which header action sits at which priority slot. `allCases` order is the
/// left-to-right order the bar draws and the order buttons fall into `…` from
/// the right when the sidebar is too narrow.
enum SidebarHeaderAction: CaseIterable, Identifiable, Equatable {
    case locate
    case expandAll
    case collapseAll
    case sort
    case addProject
    case bulkSelect
    case staticMotion

    var id: Self { self }
}

/// Pure fit rule for the header's trailing action cluster: given the width
/// left after the segmented switch, how many of `itemCount` buttons stay on
/// the bar before the rest move into the `…` button (which itself takes one
/// 26pt slot when anything overflows).
enum SidebarHeaderFit {
    static let actionWidth: CGFloat = 26
    static let actionSpacing: CGFloat = 3

    /// How many actions stay on the bar before the trailing ones move into
    /// `…` (which takes one slot itself when anything overflows). Purely a
    /// fit rule: a wide sidebar shows every action, a narrow one folds only
    /// what does not fit.
    static func visibleCount(availableWidth: CGFloat, itemCount: Int) -> Int {
        guard itemCount > 0 else { return 0 }
        for count in stride(from: itemCount, through: 0, by: -1) {
            let hasOverflow = count < itemCount
            let slots = count + (hasOverflow ? 1 : 0)
            guard slots > 0 else { continue }
            let needed = CGFloat(slots) * actionWidth + CGFloat(slots - 1) * actionSpacing
            if needed <= availableWidth + 0.01 { return count }
        }
        return 0
    }
}

/// One labelled row inside the header's `…` popover. Same grammar as the sort
/// menu rows: 27pt tall, 6pt radius, hover plate only.
private struct SidebarOverflowMenuRow: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.sidebarDisplay(11.5))
                .foregroundStyle(isHovered && isEnabled ? Theme.chromeForeground : Theme.chromeMuted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 27)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHovered && isEnabled ? Theme.chromeHover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 && isEnabled }
    }
}
