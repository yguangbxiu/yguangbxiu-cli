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

            SidebarFilterChips(
                selection: store.sidebarFilter,
                counts: filterCounts
            ) { filter in
                store.setSidebarFilter(filter)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }

    /// Live counts for the two chips that report work in flight — 运行中 and
    /// 待处理 (attention + failed command). 全部 / 已完成 stay unnumbered: once
    /// the two actionable counts are known, a total and a remainder are noise.
    private var filterCounts: [SidebarTaskFilter: Int] {
        var counts: [SidebarTaskFilter: Int] = [:]
        for workspace in store.workspaces {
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
                help: "回到当前任务（⌘L）",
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
                help: "打开本地文件夹",
                action: onOpenFolder
            )
        }
    }

    private var sortHelp: String {
        let sort = store.sidebarSort
        let direction = sort.key == .manual ? "" : " \(sort.directionGlyph)"
        return "排序：\(sort.key.title)\(direction)"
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
                .font(Theme.display(11.5))
                .foregroundStyle(
                    isOn
                        ? Theme.sidebarAccentText
                        : (isHovered ? Theme.chromeForeground : Theme.chromeMuted)
                )
                .padding(.horizontal, 10)
                .frame(height: 25)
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
private struct SidebarSearchField: View {
    @Bindable var store: WorkspaceStore
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("搜索项目 / 任务 / Agent…", text: $store.sidebarQuery)
            .textFieldStyle(.plain)
            .font(Theme.display(11.5))
            .foregroundStyle(Theme.chromeForeground)
            .focused($isFocused)
            .padding(.leading, 10)
            .padding(.trailing, 26)
            .frame(height: 30)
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
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.chromeFaint)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                    .help("清空搜索")
                    .padding(.trailing, 5)
                }
            }
            .onExitCommand { isFocused = false }
            // PaneView keeps the keyboard in text controls by default; this
            // flag is how it tells the sidebar's field apart from the
            // terminal's own search bar, so clicking the pane can leave it.
            .onChange(of: isFocused) { _, focused in
                store.sidebarSearchFocused = focused
            }
            .onDisappear { store.sidebarSearchFocused = false }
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
                    title: filter.title,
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
    let title: String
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
                Text(title)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(Theme.mono(9, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(countTint)
                }
            }
            .font(Theme.display(10.5))
            .foregroundStyle(
                isOn
                    ? Theme.sidebarChipText
                    : (isHovered ? Theme.chromeMuted : Theme.chromeFaint)
            )
            .padding(.horizontal, 8)
            .frame(height: 23)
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

    private var chipHelp: String {
        guard count > 0 else { return title }
        return "\(count) 个任务\(title == SidebarTaskFilter.running.title ? "正在执行" : "等待你处理")"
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
            Text("排序方式")
                .font(Theme.display(10, weight: .bold))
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

            Text("再次点击当前项切换升降序")
                .font(Theme.display(9.5))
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
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.taskSelection)
                    .opacity(isOn ? 1 : 0)
                    .frame(width: 14, alignment: .leading)
                Text(key.title)
                    .font(Theme.display(11.5))
                    .foregroundStyle(isOn || isHovered ? Theme.chromeForeground : Theme.chromeMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(direction)
                    .font(Theme.mono(10))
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
