import SwiftUI

/// Finder-style tag strip for the workspace context menu — a clear slot then
/// one swatch per colour. The active swatch also clears when clicked, so the
/// strip toggles whichever way the user reaches for.
private struct ColorTagStrip: View {
    let current: WorkspaceTag?
    let onPick: (WorkspaceTag?) -> Void

    /// One slot per thing the strip can light, so "which is selected" and
    /// "which is hovered" are the same vocabulary. The clear slot used to be a
    /// nil inside an optional, which made every read spell the nesting.
    private enum Slot: Equatable {
        case clear
        case preset(WorkspaceColorTag)
        case custom
    }

    @State private var hovered: Slot?

    /// Keyed on how the tag was made, not on its colour — a picked colour that
    /// happens to equal a preset is still the user's tag and must not collapse
    /// into that preset's swatch, and asking "which preset is active" would
    /// answer nil for a custom tag and light the clear slot alongside it.
    private var lit: Slot {
        guard let current else { return .clear }
        return current.color.preset.map(Slot.preset) ?? .custom
    }

    var body: some View {
        HStack(spacing: 7) {
            clearSwatch
            ForEach(WorkspaceColorTag.allCases, id: \.self) { swatch($0) }
            if let current, lit == .custom {
                circle(current.swatchColor, slot: .custom, help: current.hashLabel ?? "Custom color") {
                    onPick(nil)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.space2 + 2)
        .padding(.vertical, 7)
    }

    private var clearSwatch: some View {
        circle(nil, slot: .clear, help: "No color") { onPick(nil) }
    }

    private func swatch(_ preset: WorkspaceColorTag) -> some View {
        // Picking the colour a row already carries clears it — the same gesture
        // both sets and unsets, so there's no dead click. A preset drops any
        // name the tag had: the swatches are the unnamed tags.
        circle(preset.color, slot: .preset(preset), help: preset.title) {
            onPick(lit == .preset(preset) ? nil : WorkspaceTag(preset: preset))
        }
    }

    /// One swatch. A nil fill draws the clear slot: an outlined circle with a
    /// slash through it. `line.diagonal` is the slash alone — `nosign` carries
    /// its own circle and would nest a second ring inside this one.
    @ViewBuilder
    private func circle(
        _ fill: Color?,
        slot: Slot,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Group {
            if let fill {
                Circle().fill(fill)
            } else {
                Circle()
                    .strokeBorder(Theme.chromeMuted, lineWidth: 1.5)
                    .overlay(
                        Image(systemName: "line.diagonal")
                            .font(Theme.sidebarSystem(size: 9, weight: .medium))
                            .foregroundStyle(Theme.chromeMuted)
                            // Mirrored: the stock glyph leans the other way.
                            .scaleEffect(x: -1)
                    )
            }
        }
        .modifier(SwatchChrome(isSelected: lit == slot, isHovered: hovered == slot))
        .onHover { hovered = $0 ? slot : nil }
        .onTapGesture(perform: action)
        .help(help)
    }
}

/// Editor behind "Custom Tag…" — the system colour picker plus a name. Seeded
/// through `.popover(item:)` with `PopoverPresentation`, per the popover rule
/// in CLAUDE.md: click-time data has to ride the presentation itself.
private struct TagEditor: View {
    let onSave: (WorkspaceTag) -> Void
    /// The preset this editor opened on, if any — lets save tell "left the
    /// colour alone" apart from "picked this exact colour".
    private let seededPreset: WorkspaceColorTag?

    @State private var color: Color
    @State private var name: String

    init(seed: WorkspaceTag?, onSave: @escaping (WorkspaceTag) -> Void) {
        self.onSave = onSave
        self.seededPreset = seed?.color.preset
        _color = State(initialValue: seed?.swatchColor ?? WorkspaceColorTag.blue.color)
        _name = State(initialValue: seed?.name ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space3) {
            HStack(spacing: Theme.space2) {
                // The stock well is a rounded rect; clipped to a circle it
                // matches the swatch strip this editor is reached from, so the
                // panel doesn't introduce a second shape for "a tag colour".
                ColorPicker("", selection: $color, supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 19, height: 19)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Theme.chromeHairline, lineWidth: 1))
                Text(String(localized: "color", bundle: .ygbxResources))
                    .font(Theme.sidebarMono(11.5))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer(minLength: 0)
            }
            YgbxRenameField(placeholder: "name (optional)", text: $name, onSubmit: save)
            HStack {
                Spacer(minLength: 0)
                BracketButton("save", action: save)
            }
        }
        .padding(Theme.space3)
        .frame(width: 240)
        .background(Theme.chromeBackground)
        .onAppear(perform: parkColorPanelNearYgbx)
    }

    /// `NSColorPanel` is a system-wide singleton ygbx has never positioned, so
    /// it opens wherever macOS last left it — in practice pinned to a corner of
    /// the screen, nowhere near the row that summoned it. Park it over the
    /// window's right half instead: the editor popover hangs off a sidebar row
    /// so it always sits on the LEFT, and a centred panel covered it. Only while
    /// the panel is off screen — once it's up the user may have parked it
    /// somewhere deliberately and we shouldn't yank it back.
    private func parkColorPanelNearYgbx() {
        let panel = NSColorPanel.shared
        guard !panel.isVisible, let window = NSApp.keyWindow else { return }
        let size = panel.frame.size
        // Left edge at the window's midpoint: the popover hangs off a sidebar
        // row so it occupies the left of the window, and this clears it without
        // shoving the panel out to the far edge.
        var origin = NSPoint(
            x: window.frame.midX,
            y: window.frame.midY - size.height / 2
        )
        // Keep it fully on screen for a window pushed against the right edge.
        if let visible = window.screen?.visibleFrame {
            origin.x = min(origin.x, visible.maxX - size.width)
            origin.x = max(origin.x, visible.minX)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        panel.setFrameOrigin(origin)
    }

    private func save() {
        let hex = NSColor(color).hexString ?? WorkspaceColorTag.gray.hex
        onSave(.edited(seededPreset: seededPreset, pickedHex: hex, name: name))
    }
}

/// Shared swatch sizing + selection ring, so the clear slot and the colour
/// swatches can't drift apart in size or alignment.
private struct SwatchChrome: ViewModifier {
    let isSelected: Bool
    let isHovered: Bool

    func body(content: Content) -> some View {
        content
            .frame(width: 15, height: 15)
            .overlay {
                if isSelected {
                    Circle()
                        .stroke(Theme.chromeForeground, lineWidth: 1.5)
                        .padding(-3)
                }
            }
            .opacity(isHovered ? 0.7 : 1)
            .contentShape(Circle().inset(by: -3))
    }
}

/// Width policy for the sidebar folder name + git branch pair. Both sides
/// clamp to their own [min, max] range so a long branch can never squeeze the
/// folder name out (or vice versa); overflow truncates with an ellipsis.
enum SidebarRowNameMetrics {
    static let titleMinWidth: CGFloat = 48
    static let titleMaxWidth: CGFloat = 168
    static let branchMinWidth: CGFloat = 36
    static let branchMaxWidth: CGFloat = 104
    static let spacing: CGFloat = 6

    static func widths(
        available: CGFloat?,
        titleIdeal: CGFloat,
        branchIdeal: CGFloat?
    ) -> (title: CGFloat, branch: CGFloat?) {
        let titlePref = clamp(titleIdeal, lower: titleMinWidth, upper: titleMaxWidth)
        guard let branchIdeal else {
            guard let available, available.isFinite else { return (titlePref, nil) }
            return (Swift.min(titlePref, Swift.max(available, titleMinWidth)), nil)
        }
        let branchPref = clamp(branchIdeal, lower: branchMinWidth, upper: branchMaxWidth)
        guard let available, available.isFinite else { return (titlePref, branchPref) }
        let needed = titlePref + spacing + branchPref
        if needed <= available { return (titlePref, branchPref) }
        let floor = titleMinWidth + spacing + branchMinWidth
        guard available > floor else { return (titleMinWidth, branchMinWidth) }
        let deficit = needed - available
        let titleFlex = titlePref - titleMinWidth
        let branchFlex = branchPref - branchMinWidth
        let totalFlex = titleFlex + branchFlex
        guard totalFlex > 0 else { return (titleMinWidth, branchMinWidth) }
        let title = titlePref - deficit * (titleFlex / totalFlex)
        let branch = branchPref - deficit * (branchFlex / totalFlex)
        return (Swift.max(titleMinWidth, title), Swift.max(branchMinWidth, branch))
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, lower), upper)
    }
}

/// Lays out the folder name and its optional branch mark with independent
/// clamped widths instead of letting a `fixedSize` branch starve the name.
struct SidebarNameBranchLayout: Layout {
    var spacing: CGFloat = SidebarRowNameMetrics.spacing

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = resolvedWidths(available: proposal.width, subviews: subviews)
        let titleHeight = subviews.isEmpty
            ? 0
            : subviews[0].sizeThatFits(ProposedViewSize(width: widths.title, height: nil)).height
        let branchHeight = subviews.count > 1
            ? subviews[1].sizeThatFits(ProposedViewSize(width: widths.branch ?? 0, height: nil)).height
            : 0
        var total = widths.title
        if let branch = widths.branch { total += spacing + branch }
        return CGSize(width: total, height: Swift.max(titleHeight, branchHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let widths = resolvedWidths(available: bounds.width, subviews: subviews)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: widths.title, height: bounds.height)
        )
        if subviews.count > 1, let branch = widths.branch {
            subviews[1].place(
                at: CGPoint(x: bounds.minX + widths.title + spacing, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: branch, height: bounds.height)
            )
        }
    }

    private func resolvedWidths(
        available: CGFloat?,
        subviews: Subviews
    ) -> (title: CGFloat, branch: CGFloat?) {
        guard !subviews.isEmpty else { return (0, nil) }
        let titleIdeal = subviews[0].sizeThatFits(.unspecified).width
        let branchIdeal = subviews.count > 1
            ? subviews[1].sizeThatFits(.unspecified).width
            : nil
        return SidebarRowNameMetrics.widths(
            available: available,
            titleIdeal: titleIdeal,
            branchIdeal: branchIdeal
        )
    }
}

struct SidebarWorkspaceRow: View {
    /// One virtual workspace a project can be put into straight from its
    /// context menu (membership only, instant + 5s undo).
    struct VirtualWorkspaceTarget: Identifiable, Equatable {
        let id: UUID
        let name: String
        let color: VirtualWorkspaceColor
    }

    /// Disclosure state for a source workspace that owns worktree children.
    /// `toggle` is wired by the sidebar's parent — the row only renders the
    /// chevron and forwards the click.
    struct WorktreeDisclosure {
        let isCollapsed: Bool
        let toggle: () -> Void
    }

    /// 文件夹行上的定时任务摘要：规则数 + 是否有失败/未执行。
    struct ScheduledBadge: Equatable {
        let count: Int
        let hasFailed: Bool
        let hasMissed: Bool
    }

    let workspace: Workspace
    let isActive: Bool
    let canCloseOthers: Bool
    let onActivate: () -> Void
    /// Fired by the folder brick next to the fold chevron: opens the center
    /// Files / Git tab view at this folder, or returns to the terminal when
    /// this folder's Files tab is already up. Separate from `onActivate`
    /// because showing a folder's files must not move the task you are
    /// reading, and separate from the row tap, which folds.
    var onToggleFilesPanel: (() -> Void)? = nil
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onDuplicate: () -> Void
    let onRename: (String) -> Void
    let onSetTag: (WorkspaceTag?) -> Void
    var disclosure: WorktreeDisclosure? = nil
    /// Non-nil for source (top-level, non-worktree) workspaces — the
    /// right-click menu surfaces a "Create Worktree…" entry that the
    /// sidebar wires to a sheet. Nil on worktree rows so worktree
    /// nesting stays disabled.
    var onCreateWorktree: (() -> Void)? = nil
    /// Non-nil for worktree rows — jumps the active selection back to the
    /// source workspace this worktree was forked from. Cheap navigation
    /// shortcut when the user is deep in a worktree and wants the main
    /// repo's tab back.
    var onGoToSource: (() -> Void)? = nil
    /// Groups this project can be put into directly from its ⋮ menu. Empty for
    /// worktree rows and when no other group exists.
    var virtualWorkspaceTargets: [VirtualWorkspaceTarget] = []
    /// Non-nil on top-level project rows: files this project into the chosen
    /// group immediately (no sheet).
    var onMoveToVirtualWorkspaceGroup: ((UUID) -> Void)? = nil
    /// Non-nil on an owned top-level project row: moves it back to the
    /// ungrouped project list.
    var onMoveOutOfVirtualWorkspace: (() -> Void)? = nil
    /// Non-nil on top-level project rows: opens the small "New Virtual
    /// Workspace" sheet with this project pre-filled.
    var onMoveToNewVirtualWorkspace: (() -> Void)? = nil
    /// Non-nil on worktree workspace rows: the pointer entering / leaving the
    /// row asks `SidebarWorktreeHover` to verify the directory still exists
    /// (debounced, cached, off-main — never a poll).
    var onWorktreeHover: ((Bool) -> Void)? = nil
    /// Non-nil on top-level project rows: the head's pin toggles the 已置顶
    /// grouping (`.project-head .act[data-pin-project]` in the prototype).
    /// Worktree rows leave it nil — a worktree is nested under its source, so
    /// there is no group for it to move to.
    var onTogglePin: (() -> Void)? = nil
    /// Non-nil on project rows: the row's `+` opens the folder `+` wheel (or
    /// adds a task directly). The argument is the tap location in
    /// `SidebarTitleHintSpace`, so the wheel can anchor on the button; the
    /// context menu passes nil (no anchor → plain new task). Kept as a
    /// callback so the row stays store-free like the rest of its actions.
    var onAddTask: ((CGPoint?) -> Void)? = nil
    /// True while the center Files / Git tab view is showing THIS folder's
    /// tree — only the folder brick lifts to the active wash and hairline,
    /// so the head row stays quiet while the task rows go quiet too (one
    /// highlight at a time).
    var filesPanelActive: Bool = false
    /// Action of the head's branch mark: opens the center Git view directly.
    /// The row stays store-free, so the caller injects the closure; nil keeps
    /// the mark a no-op decoration.
    var onOpenGitView: (() -> Void)? = nil
    /// Non-nil while the sidebar is gathering tasks: clicking the head gathers
    /// this folder instead of folding / activating it. Handled by the caller's
    /// `bulkSelectable` overlay.
    ///
    /// `bulkCount` is how many of its tasks are in the set — 0 in the normal
    /// state, so the head wears no extra chrome. `bulkSelecting` draws the
    /// leading box even at 0 (an empty box is the affordance).
    var bulkCount: Int = 0
    var bulkSelecting: Bool = false
    /// A folder with no tasks gathers by its own id; its box is either off or
    /// fully on (there is no partial state to show).
    var bulkWorkspaceSelected: Bool = false
    /// `⌥⌘N` chip, shown only while ⌘ is held. Nil on rows that are not
    /// entries in the folder list the shortcut counts (worktrees).
    var keyLabel: String? = nil
    /// 定时任务徽标（规则数 + 异常色标）；nil/0 不显示。
    var scheduledBadge: SidebarWorkspaceRow.ScheduledBadge? = nil
    /// 右键菜单「该文件夹的定时任务」列表（已带展示所需字段）。
    var scheduledRules: [ScheduledTaskMenuSummary] = []
    /// 右键「设置定时任务…」：新建一条以该目录为目标的规则。
    var onOpenScheduledTasks: (() -> Void)? = nil
    /// 点击行上 ◷ 徽标：打开设置页并按该文件夹筛选规则。
    var onOpenScheduledFolder: (() -> Void)? = nil
    /// 右键菜单点某条已有规则：打开设置页并选中该规则。
    var onEditScheduledRule: ((UUID) -> Void)? = nil
    /// True when the folder holds any task that is running / blocked / unread
    /// / failed (v4 `flow-loop`): turns on the cold sheen, hairline glint and
    /// glyph breath. Idle folders keep a completely still head.

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("sidebar.circuitStaticMotion") private var staticMotion = false

    @State private var isHovered = false
    @State private var isFoldHovered = false
    @State private var isBrickHovered = false
    /// The row carries ONE tooltip region (the ancestor `.help` always wins
    /// over a nested one on a badge), so while the pointer sits on a head
    /// badge this holds that badge's meaning and the row help swaps to it.
    @State private var hoveredBadgeHelp: String?

    private func setBadgeHelp(_ inside: Bool, _ text: String) {
        if inside {
            hoveredBadgeHelp = text
        } else if hoveredBadgeHelp == text {
            hoveredBadgeHelp = nil
        }
    }
    /// A click that lands on a row action is not a request to fold the row.
    /// SwiftUI can deliver the ancestor's tap after the button's; this short
    /// gate keeps the two from firing together.
    @State private var rowTapSuppressedUntil: Date = .distantPast

    private func suppressRowTap() {
        rowTapSuppressedUntil = Date().addingTimeInterval(0.25)
    }
    @State private var isContextMenuOpen = false
    @State private var showsVirtualWorkspaceTargets = false
    @State private var isVirtualWorkspaceTargetsRowHovered = false
    @State private var isRenameOpen = false
    @State private var pendingRename = ""
    @State private var tagEditorSeed: PopoverPresentation<WorkspaceTag?>?

    var body: some View {
        // ONE walk per render for the whole head row (P2-2): the readout,
        // the unread count, the header summary's sessions and the bulk
        // total all read this snapshot instead of walking the tree again.
        let stats = workspace.sidebarHeadStats
        // Snapshot for the row tooltip: the same agent list this render shows
        // on the head badge, so the tooltip always explains the badge on screen.
        let readout = (agents: stats.agents, state: stats.state, hasCommandFailure: stats.hasCommandFailure)
        let unread = stats.unseenCount
        fullBody(stats: stats)
        .background(rowBackground)
        // `.selbox` on a project head: 全选 = tick, 部分 = dash, 未选 = empty.
        // Indicator only — the whole head is the click target.
        .overlay(alignment: .leading) {
            if bulkSelecting {
                let total = stats.sessions.count
                BulkCheckBox(
                    isChecked: total > 0 ? bulkCount == total : bulkWorkspaceSelected,
                    isPartial: total > 0 && bulkCount > 0 && bulkCount < total,
                    help: total > 0
                        ? String.localizedStringWithFormat(
                            String(localized: "Click to select every task in “%@”", bundle: .ygbxResources),
                            workspace.title)
                        : String.localizedStringWithFormat(
                            String(localized: "Click to select the empty “%@”, ready to delete", bundle: .ygbxResources),
                            workspace.title)
                )
                .padding(.leading, 4)
            }
        }
        .contentShape(Rectangle())
        // `.project-head` — the whole head folds / unfolds its task tree, the
        // same gesture as the leading chevron. The brick next to the chevron
        // owns the center column's Files / Git view; a worktree row has no task list of
        // its own, so it still activates its workspace.
        .onTapGesture {
            guard Date() >= rowTapSuppressedUntil else { return }
            SidebarFocus.shared.sidebarTookFocus()
            if let disclosure {
                disclosure.toggle()
            } else if workspace.worktreeParentId != nil {
                onActivate()
            }
        }
        .onHover { hovering in
            isHovered = hovering
            onWorktreeHover?(hovering)
        }
        .overlay(RightClickCatcher { _ in isContextMenuOpen = true })
        .popover(isPresented: $isContextMenuOpen, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 0) {
                if let onAddTask {
                    YgbxMenuRow(title: "New task in project", shortcut: "⌘T", systemName: "plus") {
                        isContextMenuOpen = false
                        onAddTask(nil)
                    }
                    YgbxMenuDivider()
                }
                if let onTogglePin {
                    YgbxMenuRow(title: workspace.isPinned ? "Unpin project" : "Pin project") {
                        isContextMenuOpen = false
                        onTogglePin()
                    }
                    YgbxMenuDivider()
                }
                if let onOpenScheduledTasks {
                    YgbxMenuRow(title: "Set Scheduled Task…", systemName: "clock") {
                        isContextMenuOpen = false
                        onOpenScheduledTasks()
                    }
                    if scheduledRules.isEmpty {
                        Text(String(localized: "No scheduled tasks in this folder", bundle: .ygbxResources))
                            .font(Theme.mono(9.5))
                            .foregroundStyle(Theme.chromeFaint)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    } else {
                        Text(String.localizedStringWithFormat(
                            String(localized: "Scheduled tasks in this folder (%d)", bundle: .ygbxResources),
                            scheduledRules.count
                        ))
                        .font(Theme.mono(9))
                        .tracking(0.6)
                        .foregroundStyle(Theme.chromeFaint)
                        .padding(.horizontal, 10)
                        .padding(.top, 3)
                        .padding(.bottom, 2)
                        ForEach(scheduledRules) { rule in
                            YgbxMenuRow(
                                title: rule.name.isEmpty
                                    ? String(localized: "Untitled rule", bundle: .ygbxResources)
                                    : rule.name,
                                localizesTitle: false,
                                leading: {
                                    Text(verbatim: rule.time)
                                        .font(Theme.mono(10))
                                        .monospacedDigit()
                                        .foregroundStyle(Theme.chromeMuted)
                                }
                            ) {
                                isContextMenuOpen = false
                                onEditScheduledRule?(rule.id)
                            }
                        }
                    }
                    YgbxMenuDivider()
                }
                YgbxMenuRow(
                    title: workspace.worktreeParentId == nil ? "Close Workspace" : "Close Worktree…",
                    shortcut: workspace.worktreeParentId == nil ? "⌘⇧W" : nil
                ) {
                    isContextMenuOpen = false
                    onClose()
                }
                YgbxMenuRow(title: "Close Other Workspaces", isDisabled: !canCloseOthers) {
                    isContextMenuOpen = false
                    onCloseOthers()
                }
                YgbxMenuDivider()
                YgbxMenuRow(title: "Rename Workspace…", shortcut: "⌘⇧R") {
                    isContextMenuOpen = false
                    beginRename(deferred: true)
                }
                YgbxMenuRow(title: "Duplicate Workspace") {
                    isContextMenuOpen = false
                    onDuplicate()
                }
                if let onCreateWorktree {
                    YgbxMenuRow(title: "Create Worktree…") {
                        isContextMenuOpen = false
                        // Defer one runloop tick so the menu popover finishes
                        // dismissing before the sheet anchors — back-to-back
                        // popovers/sheets off the same view glitch otherwise.
                        DispatchQueue.main.async { onCreateWorktree() }
                    }
                }
                if let onGoToSource {
                    YgbxMenuRow(title: "Go to Source Workspace") {
                        isContextMenuOpen = false
                        onGoToSource()
                    }
                }
                if let onMoveOutOfVirtualWorkspace {
                    YgbxMenuRow(title: "Move Out of Virtual Workspace", systemName: "arrow.up.forward.square") {
                        isContextMenuOpen = false
                        showsVirtualWorkspaceTargets = false
                        onMoveOutOfVirtualWorkspace()
                    }
                }
                if onMoveToVirtualWorkspaceGroup != nil || onMoveToNewVirtualWorkspace != nil {
                    Button {
                        withAnimation(.easeOut(duration: 0.12)) {
                            showsVirtualWorkspaceTargets.toggle()
                        }
                    } label: {
                        HStack(spacing: Theme.space2) {
                            MenuRowGlyph(systemName: "square.stack", tint: Theme.chromeMuted)
                            Text(verbatim: onMoveOutOfVirtualWorkspace != nil
                                 ? String(localized: "Move to Another Virtual Workspace", bundle: .ygbxResources)
                                 : String(localized: "Put in Virtual Workspace", bundle: .ygbxResources))
                                .font(Theme.display(12.5, weight: .regular))
                                .foregroundStyle(Theme.chromeForeground)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.chromeFaint)
                                .rotationEffect(.degrees(showsVirtualWorkspaceTargets ? 90 : 0))
                        }
                        .padding(.horizontal, Theme.space2 + 2)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .menuRowHover(isVirtualWorkspaceTargetsRowHovered)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isVirtualWorkspaceTargetsRowHovered = $0 }
                    if showsVirtualWorkspaceTargets {
                        ForEach(virtualWorkspaceTargets) { target in
                            VirtualWorkspaceTargetMenuRow(target: target) {
                                isContextMenuOpen = false
                                showsVirtualWorkspaceTargets = false
                                onMoveToVirtualWorkspaceGroup?(target.id)
                            }
                        }
                        if let onMoveToNewVirtualWorkspace {
                            YgbxMenuRow(title: "New Virtual Workspace…", systemName: "plus") {
                                isContextMenuOpen = false
                                showsVirtualWorkspaceTargets = false
                                DispatchQueue.main.async { onMoveToNewVirtualWorkspace() }
                            }
                        }
                    }
                }
                YgbxMenuDivider()
                ColorTagStrip(current: workspace.tag) { tag in
                    isContextMenuOpen = false
                    onSetTag(tag)
                }
                YgbxMenuRow(title: workspace.tag == nil ? "Custom Tag…" : "Edit Tag…") {
                    isContextMenuOpen = false
                    let current = workspace.tag
                    // One tick so the context popover finishes dismissing before
                    // the editor anchors on the same row.
                    DispatchQueue.main.async {
                        tagEditorSeed = PopoverPresentation(value: current)
                    }
                }
                YgbxMenuDivider()
                RevealInFinderMenuRow(url: workspace.workingDirectory) { isContextMenuOpen = false }
            }
            .padding(Theme.space1)
            .frame(minWidth: 240)
            .background(Theme.chromeBackground)
        }
        .popover(item: $tagEditorSeed, arrowEdge: .trailing) { seed in
            TagEditor(seed: seed.value) { tag in
                tagEditorSeed = nil
                onSetTag(tag)
            }
        }
        .popover(isPresented: $isRenameOpen, arrowEdge: .trailing) {
            YgbxRenameField(placeholder: "Workspace title", text: $pendingRename) {
                onRename(pendingRename)
                isRenameOpen = false
            }
        }
        .onChange(of: isContextMenuOpen) { _, isOpen in
            if !isOpen { showsVirtualWorkspaceTargets = false }
        }
        .help(hoveredBadgeHelp ?? workspace.sidebarTooltip(agents: readout.agents, unseen: unread))
        .onChange(of: workspace.renameRequested) { _, requested in
            if requested { consumeRenameRequest() }
        }
        .onAppear {
            // ⌘⇧R may reveal a hidden sidebar; this row then mounts with the
            // flag already set, after onChange's window has passed — onAppear
            // catches that case.
            if workspace.renameRequested { consumeRenameRequest() }
        }
    }

    /// Consume the `Workspace.renameRequested` flag (the ⌘⇧R menu command) and
    /// open the rename popover — shared by onChange (row already mounted) and
    /// onAppear (row just mounted after a hidden sidebar was revealed).
    private func consumeRenameRequest() {
        workspace.renameRequested = false
        beginRename(deferred: false)
    }

    /// Seed the edit field from the current title and open the rename popover.
    /// `deferred` waits one runloop tick — needed from the context menu, where
    /// that popover is mid-dismiss and back-to-back popovers off the same
    /// anchor glitch; the ⌘⇧R path opens synchronously. Skips when already
    /// open so a re-trigger mid-edit can't wipe what the user is typing.
    private func beginRename(deferred: Bool) {
        guard !isRenameOpen else { return }
        pendingRename = workspace.customTitle ?? workspace.title
        if deferred {
            DispatchQueue.main.async { isRenameOpen = true }
        } else {
            isRenameOpen = true
        }
    }

    private func scheduledBadgeView(_ badge: ScheduledBadge, isWorktreeRow: Bool) -> some View {
        let tint: Color = badge.hasFailed
            ? Theme.activityFailure
            : (badge.hasMissed ? Theme.activityAttention : Theme.chromeMuted)
        let help = String.localizedStringWithFormat(
            String(localized: "%d scheduled tasks in this folder — click to filter", bundle: .ygbxResources),
            badge.count
        )
        return Button {
            suppressRowTap()
            onOpenScheduledFolder?()
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "clock")
                    .font(.system(size: 10, weight: .medium))
                Text(verbatim: "\(badge.count)")
                    .font(Theme.sidebarMono(10, weight: .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.12)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.30), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .onHover { setBadgeHelp($0, help) }
    }

    /// Head branch mark data for a project row. A linked worktree (created
    /// by the app or detected on disk) reads `sidebarWorktreeDetail` — whose
    /// branch is live when a tab in that worktree has reported, and whose
    /// dirty count comes from a session whose git `repoRoot` matches the
    /// worktree root. A plain main repo falls back to the active session's
    /// git branch (`gitStatus.branch`) + uncommitted count. Nil ⟹ no repo /
    /// no branch ⟹ the mark is not rendered at all (prototype: non-git shows
    /// zero element).
    private var projectBranchMark: (branch: String, dirty: Int)? {
        if let detail = workspace.sidebarWorktreeDetail {
            guard !detail.branch.isEmpty else { return nil }
            let dirty = workspace.liveGitStatus(
                covering: URL(fileURLWithPath: detail.path)
            )?.uncommittedCount ?? 0
            return (detail.branch, max(0, dirty))
        }
        // Main working tree: `sidebarWorktreeDetail` is nil (it only exists
        // for linked worktrees), but the session git-status lane still knows
        // the checked-out branch and the dirty count. Prefer a status whose
        // repoRoot covers the project root so a tab cd'd into another repo
        // can't paint its branch here.
        let status = workspace.liveGitStatus(covering: workspace.rootDirectory)
            ?? workspace.activeSession?.gitStatus
        guard let branch = status?.branch, !branch.isEmpty else {
            return nil
        }
        return (branch, max(0, status?.uncommittedCount ?? 0))
    }

    /// Folder name: one line, tail-truncated inside the width clamped by
    /// `SidebarNameBranchLayout`.
    private func rowTitle(isWorktreeRow: Bool) -> some View {
        Text(workspace.title)
            .font(.system(size: isWorktreeRow ? 13 : 15, weight: .semibold))
            .kerning(isWorktreeRow ? 0 : 0.145)
            .foregroundStyle(Color(nsColor: CircuitPalette.text))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// `.h-branch`: bare-text wt monospace branch right after the name (no
    /// capsule — the status badges own that visual layer), amber dot when the
    /// worktree is dirty. Click = jump straight into the center Git view. Its
    /// width is clamped by `SidebarNameBranchLayout`; long names truncate with
    /// an ellipsis instead of squeezing the folder name.
    private func branchMarkButton(_ mark: (branch: String, dirty: Int)) -> some View {
        Button {
            suppressRowTap()
            onOpenGitView?()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 10, weight: .medium))
                Text(mark.branch)
                    .font(Theme.sidebarMono(11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if mark.dirty > 0 {
                    Circle()
                        .fill(Color(nsColor: CircuitPalette.amber))
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(Color(nsColor: CircuitPalette.wt))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: branchMarkAccessibilityLabel(branch: mark.branch, dirty: mark.dirty)))
    }

    /// `.brick`: the 26×26 project-colour tile tinted by the folder's dominant
    /// status with a 16pt folder glyph. It doubles as the button that anchors
    /// the center Files / Git tab view at this folder — one folder icon per
    /// row, nothing extra next to `+`. When the files are on screen its wash
    /// and hairline lift; the rest of the head stays quiet.
    @ViewBuilder
    private func folderBadge(
        tone: CircuitTone?,
        isActive: Bool,
        action: (() -> Void)?
    ) -> some View {
        let tint = CircuitPalette.color(for: tone ?? .muted)
        let wash = isBrickHovered ? 0.22 : 0.15
        let hairline = isBrickHovered ? 0.48 : 0.28
        // While this folder's Files / Git view is on screen the brick switches
        // from its project-status tint to the accent palette: accent wash,
        // accent glyph and a bright inset ring, unmistakably "on".
        let tile = ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? GitChrome.accent.opacity(0.22) : tint.opacity(wash))
            CircuitFolderGlyph(
                tone: tone,
                size: 15,
                overrideColor: isActive ? GitChrome.accentStrong : nil
            )
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isActive ? GitChrome.accent.opacity(0.82) : tint.opacity(hairline),
                    lineWidth: isActive ? 1.5 : 1
                )
        }
        .frame(width: 24, height: 24)
        .shadow(color: isActive ? GitChrome.accent.opacity(0.24) : .clear, radius: 3)
        .contentShape(Rectangle())
        let help = isActive
            ? String(localized: "Hide Project Files", bundle: .ygbxResources)
            : String(localized: "Show Project Files", bundle: .ygbxResources)
        if let action {
            Button {
                suppressRowTap()
                SidebarFocus.shared.sidebarTookFocus()
                action()
            } label: {
                tile
            }
            .buttonStyle(.plain)
            .onHover { isBrickHovered = $0 }
            .help(help)
            .accessibilityLabel(Text(verbatim: help))
            .animation(.easeOut(duration: 0.14), value: isActive)
        } else {
            tile.accessibilityHidden(true)
        }
    }

    /// `.fold-btn`: the leading chevron folds the folder's task list; the
    /// whole head row performs the same fold. 16×26 hit strip keeps the head
    /// height.
    private func foldButton(collapsed: Bool, toggle: @escaping () -> Void) -> some View {
        let help = collapsed
            ? String(localized: "Expand tasks", bundle: .ygbxResources)
            : String(localized: "Collapse tasks", bundle: .ygbxResources)
        return Button {
            suppressRowTap()
            SidebarFocus.shared.sidebarTookFocus()
            toggle()
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(
                    isFoldHovered
                        ? Color(nsColor: CircuitPalette.text)
                        : Color(nsColor: CircuitPalette.muted)
                )
                .rotationEffect(.degrees(collapsed ? -90 : 0))
                .frame(width: 16, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            isFoldHovered
                                ? Color(nsColor: CircuitPalette.text).opacity(0.06)
                                : Color.clear
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isFoldHovered = $0 }
        .help(help)
        .accessibilityLabel(Text(verbatim: help))
        .animation(.easeOut(duration: 0.16), value: collapsed)
    }

    private func branchMarkAccessibilityLabel(branch: String, dirty: Int) -> String {
        let name = String.localizedStringWithFormat(
            String(localized: "Branch %@", bundle: .ygbxResources),
            branch
        )
        guard dirty > 0 else { return name }
        let count = String.localizedStringWithFormat(
            String(localized: "%d uncommitted changes", bundle: .ygbxResources),
            dirty
        )
        return "\(name) · \(count)"
    }

    /// 文件夹头的 ＋ / 钉操作常驻占位、只在 悬停 ∪ 已钉 ∪ 批量 时显现。
    private var actionsRevealed: Bool {
        isHovered || workspace.isPinned || bulkSelecting || bulkCount > 0
    }

    private func foldChevron(size: CGFloat, collapsed: Bool) -> some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color(nsColor: CircuitPalette.muted))
            .rotationEffect(.degrees(collapsed ? -90 : 0))
            .frame(width: size, height: size)
    }

    /// `.head-rail`: the leftmost 3px strip encoding fold state — expanded is
    /// a full-height wt bar, collapsed a short muted segment (colour + shape,
    /// 0.16s). Decoration only: the head row and the chevron own the fold.
    private func foldRail(collapsed: Bool) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 3,
            topTrailingRadius: 3,
            style: .continuous
        )
        .fill(collapsed
            ? Color(nsColor: CircuitPalette.muted).opacity(0.4)
            : Color(nsColor: CircuitPalette.wt).opacity(0.85))
        .frame(width: 3)
        .padding(.vertical, collapsed ? 14 : 6)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.16), value: collapsed)
        .accessibilityHidden(true)
    }

    /// Folder-head clip / inner-hairline shape — top corners rounded, bottom
    /// corners rounded only when the folder is collapsed (flush with tasks otherwise).
    private func headShape(collapsed: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 10,
            bottomLeadingRadius: collapsed ? 10 : 0,
            bottomTrailingRadius: collapsed ? 10 : 0,
            topTrailingRadius: 10,
            style: .continuous
        )
    }

    /// `.proj-head` from the prototype: a 46pt heavy title strip of
    /// [fold chevron · folder tile · name · status badge · actions] over a top-lit
    /// fill. The tile — not a bare chevron — is what separates a folder from
    /// an agent glyph; the chevron keeps its own slot instead of sitting on
    /// top of the folder. Worktree child rows keep their compact 32pt style.
    ///
    /// The avatar, the path subtitle and the activity dot are gone on purpose
    /// — the prototype puts all three on the TASK rows, where they distinguish
    /// something. On a project row an agent glyph and a folder looked the same,
    /// which is exactly what made "which of these is a project?" unanswerable.
    /// The path still reaches the user through the row tooltip.
    private func fullBody(stats: Workspace.SidebarHeadStats) -> some View {
        let sessions = stats.sessions
        let summary = SidebarCircuitModel.headerSummary(sessions: sessions)
        let isCollapsed = disclosure?.isCollapsed == true
        let isWorktreeRow = workspace.worktreeParentId != nil
        let showsKeyHint = keyLabel != nil && SidebarKeyHints.shared.isShowing && !bulkSelecting
        let profileColor = summary.map { CircuitPalette.color(for: $0.tone) }

        return HStack(spacing: isWorktreeRow ? 8 : 10) {
            HStack(spacing: isWorktreeRow ? 6 : 8) {
                if let disclosure, isWorktreeRow {
                    // Worktree children keep the combined button: chevron and
                    // glyph fold together — a nested row has no file brick.
                    Button {
                        suppressRowTap()
                        disclosure.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            foldChevron(size: 12, collapsed: disclosure.isCollapsed)
                            CircuitFolderGlyph(tone: summary?.tone, size: 17)
                        }
                        // Grow the hit strip without growing the row: a plain
                        // vertical padding would push the 46pt head taller and
                        // shift the circuit wiring geometry.
                        .contentShape(Rectangle().inset(by: -5))
                    }
                    .buttonStyle(.plain)
                    .animation(.easeOut(duration: 0.16), value: disclosure.isCollapsed)
                } else if let disclosure {
                    // Project head: the chevron (and the rest of the row)
                    // folds; the brick opens the center Files / Git tab view.
                    foldButton(collapsed: disclosure.isCollapsed, toggle: disclosure.toggle)
                    folderBadge(
                        tone: summary?.tone,
                        isActive: filesPanelActive,
                        action: onToggleFilesPanel
                    )
                } else if isWorktreeRow {
                    CircuitFolderGlyph(tone: summary?.tone, size: 17)
                } else {
                    folderBadge(
                        tone: summary?.tone,
                        isActive: filesPanelActive,
                        action: onToggleFilesPanel
                    )
                }

                if isWorktreeRow {
                    SidebarNameBranchLayout(spacing: SidebarRowNameMetrics.spacing) {
                        rowTitle(isWorktreeRow: true)
                        if let mark = projectBranchMark {
                            branchMarkButton(mark)
                        } else if workspace.sidebarWorktreeDetail != nil {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color(nsColor: CircuitPalette.wt))
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SidebarNameBranchLayout(spacing: SidebarRowNameMetrics.spacing) {
                        rowTitle(isWorktreeRow: false)
                        if let mark = projectBranchMark {
                            branchMarkButton(mark)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                if !isWorktreeRow, !bulkSelecting {
                    // `≡` hover hint: the whole head is a drag source, but
                    // nothing used to say so. Reserved width → no layout shift.
                    ReorderGrip(visible: isHovered)
                }
                if bulkCount > 0 { BulkCountBadge(count: bulkCount) }
                if let summary, let profileColor {
                    Text(summary.badgeText)
                        .font(Theme.sidebarMono(11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(summary.isSolidAmber ? Color(nsColor: CircuitPalette.onAmber) : profileColor)
                        .padding(.horizontal, isWorktreeRow ? 7 : 8)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(
                                summary.isSolidAmber ? Color(nsColor: CircuitPalette.amber) : profileColor.opacity(0.12)
                            )
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                summary.isSolidAmber ? Color.clear : profileColor.opacity(0.24),
                                lineWidth: 1
                            )
                        )
                        .fixedSize()
                        .accessibilityLabel(summary.tooltip)
                        .help(summary.tooltip)
                        .onHover { setBadgeHelp($0, summary.tooltip) }
                }
                // `.project-acts`: pin toggle / new task — always visible so the
                // folder head keeps its direct actions (not just the right-click menu).
                if let scheduledBadge, scheduledBadge.count > 0 {
                    scheduledBadgeView(scheduledBadge, isWorktreeRow: isWorktreeRow)
                }
                HStack(spacing: 1) {
                    if let onTogglePin {
                        HoverableIconButton(
                            systemName: workspace.isPinned ? "pin.fill" : "pin",
                            fontSize: isWorktreeRow ? 10 : 11,
                            size: isWorktreeRow ? 20 : 22,
                            help: workspace.isPinned ? "Unpin project" : "Pin project",
                            action: { suppressRowTap(); onTogglePin() },
                            activeTint: workspace.isPinned ? Color(nsColor: CircuitPalette.violet) : nil
                        )
                    } else if workspace.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(nsColor: CircuitPalette.text).opacity(0.7))
                            .frame(width: isWorktreeRow ? 20 : 22, height: isWorktreeRow ? 20 : 22)
                            .accessibilityLabel(Text(String(localized: "Pinned", bundle: .ygbxResources)))
                    }
                    if let onAddTask {
                        FolderPlusAnchorButton(
                            size: isWorktreeRow ? 20 : 22,
                            help: "New task in project"
                        ) { location in
                            suppressRowTap()
                            onAddTask(location)
                        }
                    }
                }
                .fixedSize()
                // 悬停 / 已钉 / 批量时显现；占位固定，只切透明度，避免名称宽度抖动。
                .opacity(actionsRevealed ? 1 : 0)
                .allowsHitTesting(actionsRevealed)
                .animation(.easeOut(duration: 0.15), value: actionsRevealed)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 10)
        .padding(.trailing, isWorktreeRow ? 6 : 6)
        .padding(.vertical, isWorktreeRow ? 5 : 6)
        .frame(minHeight: isWorktreeRow ? 30 : 40)
        .overlay(alignment: .leading) {
            // The fold-state rail lives on project heads only; bulk-select
            // mode hands the leading edge to the checkbox.
            if let disclosure, !isWorktreeRow, !bulkSelecting {
                foldRail(collapsed: disclosure.isCollapsed)
            }
        }
        .background {
            let headBase = isWorktreeRow ? CircuitPalette.projBg : CircuitPalette.projHead
            return ZStack {
                Color(nsColor: headBase)
                // Folder heads stay quiet — the brick alone carries the
                // files-panel highlight, while the active task row keeps its
                // normal selection treatment.
                if isHovered && !bulkSelecting && bulkCount == 0 {
                    Color(nsColor: CircuitPalette.text).opacity(0.045)
                }
                if bulkCount > 0 || (bulkSelecting && bulkWorkspaceSelected) {
                    Theme.sidebarSelectedCardFill
                }
                if !isWorktreeRow {
                    SidebarCircuitHeaderFlow(
                        profile: summary?.profile,
                        collapsed: isCollapsed,
                        animated: !reduceMotion && !staticMotion,
                        light: colorScheme == .light
                    )
                }
            }
            .overlay(alignment: .top) {
                if !isWorktreeRow {
                    Rectangle()
                        .fill(Color(nsColor: CircuitPalette.projHl))
                        .frame(height: 1)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(headShape(collapsed: isCollapsed))
        }
        .overlay(alignment: .bottom) {
            if !isCollapsed && !isWorktreeRow {
                Rectangle()
                    .fill(Color(nsColor: CircuitPalette.headLine))
                    .frame(height: 1)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            if showsKeyHint, let keyLabel {
                SidebarKeyHintChip(text: keyLabel)
                    .padding(.trailing, 5)
            }
        }
        .animation(.easeOut(duration: 0.14), value: summary)
    }

    /// Row fill plus the user's colour tag — the tag stripe is drawn behind
    /// the head card so collapsing/re-expanding the sidebar never drops a
    /// marker the user placed.
    private var rowBackground: some View {
        // `fullBody` paints its own `.project-head` gradient; adding a row
        // fill behind it would double the tint (and turn the active project
        // into a filled block, while the prototype marks it with a 2pt edge
        // only).
        Color.clear.workspaceTagStripe(workspace.tag)
    }
}

/// One target group row inside the workspace context menu's inline submenu.
private struct VirtualWorkspaceTargetMenuRow: View {
    let target: SidebarWorkspaceRow.VirtualWorkspaceTarget
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.space2) {
                Circle()
                    .fill(target.color.accentColor)
                    .frame(width: 7, height: 7)
                    .frame(width: MenuRowGlyph.columnWidth)
                Text(verbatim: target.name)
                    .font(Theme.display(12.5, weight: .regular))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.space2 + 2)
            .padding(.vertical, 6)
            .padding(.leading, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuRowHover(isHovered)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
