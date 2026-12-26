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

struct SidebarWorkspaceRow: View {
    /// Disclosure state for a source workspace that owns worktree children.
    /// `toggle` is wired by the sidebar's parent — the row only renders the
    /// chevron and forwards the click.
    struct WorktreeDisclosure {
        let isCollapsed: Bool
        let toggle: () -> Void
    }

    let workspace: Workspace
    let isActive: Bool
    /// The folder the files panel is pointing at — the sidebar's selection.
    /// Distinct from `isActive`: clicking a folder points the panel at it
    /// without moving the task you are reading, so the two can disagree.
    let isSelected: Bool
    let canCloseOthers: Bool
    let onActivate: () -> Void
    /// Fired on every click of the row: the files panel points at this
    /// folder, without activating it. Separate from `onActivate` because
    /// folding a folder open must not move the user's terminal.
    var onFocusFiles: (() -> Void)? = nil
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
    /// Non-nil on worktree workspace rows: the pointer entering / leaving the
    /// row asks `SidebarWorktreeHover` to verify the directory still exists
    /// (debounced, cached, off-main — never a poll).
    var onWorktreeHover: ((Bool) -> Void)? = nil
    /// Non-nil on top-level project rows: the head's pin toggles the 已置顶
    /// grouping (`.project-head .act[data-pin-project]` in the prototype).
    /// Worktree rows leave it nil — a worktree is nested under its source, so
    /// there is no group for it to move to.
    var onTogglePin: (() -> Void)? = nil
    /// Non-nil on project rows: the row's `+` opens a new task in this project
    /// (`.project-head .act-add` in the prototype). Kept as a callback so the
    /// row stays store-free like the rest of its actions.
    var onAddTask: (() -> Void)? = nil
    /// Non-nil on project rows: the folder brick toggles this project's files
    /// in the right panel (prototype `.f-ico` left-click). Folding moved to the
    /// chevron + the left status rail, so the brick is free to own the file
    /// view — the one control whose click never folds or activates.
    var onToggleFiles: (() -> Void)? = nil
    /// True while the files panel shows THIS folder — the brick wears the wt
    /// wash and a breathing halo, doubling as the "click back to the list"
    /// reminder (prototype `.f-ico.is-active::after`).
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
    /// True when the folder holds any task that is running / blocked / unread
    /// / failed (v4 `flow-loop`): turns on the cold sheen, hairline glint and
    /// glyph breath. Idle folders keep a completely still head.

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("sidebar.circuitStaticMotion") private var staticMotion = false

    @State private var isHovered = false
    @State private var brickHaloBreath = false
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
    @State private var isRenameOpen = false
    @State private var pendingRename = ""
    @State private var tagEditorSeed: PopoverPresentation<WorkspaceTag?>?

    var body: some View {
        // Snapshot for the row tooltip: the same agent list this render shows
        // on the head badge, so the tooltip always explains the badge on screen.
        let readout = workspace.sidebarReadout
        // Counted once per render: the head badge, the guide layers and the
        // tooltip all read this answer, and each one walking the tree again
        // would make one redraw cost four.
        let unread = workspace.unseenResultCount
        fullBody()
        .background(rowBackground)
        // `.selbox` on a project head: 全选 = tick, 部分 = dash, 未选 = empty.
        // Indicator only — the whole head is the click target.
        .overlay(alignment: .leading) {
            if bulkSelecting {
                let total = workspace.taskRows.count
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
        // `.project-head` toggles from anywhere on the row — the 17pt chevron
        // was the only hit target and was too easy to miss. Action buttons
        // (pin / branch / ＋) keep their own hit areas. A worktree row has no
        // disclosure, so it still activates on click.
        .onTapGesture {
            guard Date() >= rowTapSuppressedUntil else { return }
            SidebarFocus.shared.sidebarTookFocus()
            // "Show me this folder's files" — the panel follows the click even
            // when the click only folds the folder open.
            onFocusFiles?()
            if let disclosure {
                disclosure.toggle()
            } else {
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
                        onAddTask()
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

    /// Head branch mark data for a project row. Two sources: a linked worktree
    /// reads the disk-truth `sidebarWorktreeDetail`; a plain main repo has no
    /// worktree detail, so it falls back to the active session's git branch
    /// (`gitStatus.branch`) + uncommitted count. Nil ⟹ no repo / no branch ⟹
    /// the mark is not rendered at all (prototype: non-git shows zero element).
    private var projectBranchMark: (branch: String, dirty: Int)? {
        guard workspace.worktreeParentId == nil else { return nil }
        if let detail = workspace.sidebarWorktreeDetail, !detail.branch.isEmpty {
            let dirty = workspace.activeSession?.gitStatus.filesChanged ?? 0
            return (detail.branch, max(0, dirty))
        }
        // Main working tree: `sidebarWorktreeDetail` is nil (it only exists
        // for linked worktrees), but the session git-status lane still knows
        // the checked-out branch and the dirty count.
        guard let branch = workspace.activeSession?.gitStatus.branch, !branch.isEmpty else {
            return nil
        }
        let dirty = workspace.activeSession?.gitStatus.filesChanged ?? 0
        return (branch, max(0, dirty))
    }

    /// `.f-ico` from the prototype: a 26×26 rounded tile tinted by the folder's dominant status
    /// (15% wash + 28% hairline), with a 16pt folder glyph inside. While the
    /// files panel shows this folder (`active`), the tile switches to the wt
    /// accent and breathes a halo — the "click me back" reminder.
    private func folderBadge(tone: CircuitTone?, active: Bool = false) -> some View {
        let tint = active ? Color(nsColor: CircuitPalette.wt) : CircuitPalette.color(for: tone ?? .muted)
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(active ? 0.22 : 0.15))
            CircuitFolderGlyph(tone: tone, size: 16)
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(active ? 0.55 : 0.28), lineWidth: 1)
        }
        .frame(width: 26, height: 26)
        .overlay {
            if active { brickHalo(tint: tint) }
        }
        .animation(.easeOut(duration: 0.16), value: active)
        .accessibilityHidden(true)
    }

    /// `.is-active::after`'s 1.9s breath — opacity + scale only. Static motion
    /// / reduce motion degrade it to a constant ring so the reminder survives
    /// without any running animation.
    private func brickHalo(tint: Color) -> some View {
        let still = reduceMotion || staticMotion
        return RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(tint, lineWidth: 1.2)
            .opacity(still ? 0.5 : (brickHaloBreath ? 0.25 : 0.75))
            .scaleEffect(still ? 1.08 : (brickHaloBreath ? 1.16 : 0.98))
            .animation(
                still ? nil : .easeInOut(duration: 1.9).repeatForever(autoreverses: true),
                value: brickHaloBreath
            )
            .onAppear { if !still { brickHaloBreath = true } }
            .allowsHitTesting(false)
    }

    /// The brick as the files toggle (prototype `.f-ico` left-click: same
    /// folder open → collapse; otherwise open / follow-switch).
    @ViewBuilder
    private func brickButton(tone: CircuitTone?) -> some View {
        let badge = folderBadge(tone: tone, active: filesPanelActive)
        if let onToggleFiles {
            HoverableIconButton(
                size: 30,
                help: filesPanelActive
                    ? String(
                        format: String(localized: "Hide %@ files, back to the terminal", bundle: .ygbxResources),
                        workspace.title
                    )
                    : String(
                        format: String(localized: "Show %@ files", bundle: .ygbxResources),
                        workspace.title
                    ),
                action: {
                    suppressRowTap()
                    onToggleFiles()
                },
                activePlate: false
            ) { badge }
        } else {
            badge
        }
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

    private func foldChevron(size: CGFloat, collapsed: Bool) -> some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Color(nsColor: CircuitPalette.muted))
            .rotationEffect(.degrees(collapsed ? -90 : 0))
            .frame(width: size, height: size)
    }

    /// `.head-rail`: the leftmost 3px strip encoding fold state — expanded is
    /// a full-height wt bar, collapsed a short muted segment (colour + shape,
    /// 0.16s). Tapping it folds, same semantics as the whole row.
    private func foldRail(collapsed: Bool, toggle: @escaping () -> Void) -> some View {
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
        .padding(.vertical, collapsed ? 17 : 9)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            SidebarFocus.shared.sidebarTookFocus()
            toggle()
        }
        .animation(.easeOut(duration: 0.16), value: collapsed)
        .accessibilityHidden(true)
    }

    /// `.proj-head` from the prototype: a 46pt heavy title strip of
    /// [fold chevron · folder tile · name · count · actions] over a top-lit
    /// fill. The tile — not a bare chevron — is what separates a folder from
    /// an agent glyph; the chevron keeps its own slot instead of sitting on
    /// top of the folder. Worktree child rows keep their compact 32pt style.
    ///
    /// The avatar, the path subtitle and the activity dot are gone on purpose
    /// — the prototype puts all three on the TASK rows, where they distinguish
    /// something. On a project row an agent glyph and a folder looked the same,
    /// which is exactly what made "which of these is a project?" unanswerable.
    /// The path still reaches the user through the row tooltip.
    private func fullBody() -> some View {
        let sessions = workspace.taskRows.map(\.session)
        let summary = SidebarCircuitModel.headerSummary(sessions: sessions)
        let taskCount = workspace.taskRows.count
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
                } else if disclosure != nil {
                    // Project head has NO standalone chevron (prototype final:
                    // the 3px status rail encodes fold state, the row/rail
                    // click folds, the freed slot goes to the name + branch
                    // mark). The brick is its own button — the files toggle.
                    brickButton(tone: summary?.tone)
                } else if isWorktreeRow {
                    CircuitFolderGlyph(tone: summary?.tone, size: 17)
                } else {
                    brickButton(tone: summary?.tone)
                }

                Text(workspace.title)
                    .font(.system(size: isWorktreeRow ? 12 : 14.5, weight: isWorktreeRow ? .semibold : .bold))
                    .kerning(isWorktreeRow ? 0 : 0.145)
                    .foregroundStyle(Color(nsColor: CircuitPalette.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)

                if workspace.sidebarWorktreeDetail != nil, isWorktreeRow {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Color(nsColor: CircuitPalette.wt))
                        .accessibilityHidden(true)
                } else if let mark = projectBranchMark {
                    // `.h-branch`: bare-text wt monospace branch right after
                    // the name (no capsule — the status badges own that visual
                    // layer), amber dot when the worktree is dirty. Click =
                    // jump straight into the center Git view.
                    Button {
                        suppressRowTap()
                        onOpenGitView?()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 9.5, weight: .medium))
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
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: branchMarkAccessibilityLabel(branch: mark.branch, dirty: mark.dirty)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                if bulkCount > 0 { BulkCountBadge(count: bulkCount) }
                if let summary, let profileColor {
                    Text(summary.badgeText)
                        .font(Theme.sidebarMono(isWorktreeRow ? 11 : 11.5, weight: .semibold))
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
                let countHelp = String.localizedStringWithFormat(
                    String(localized: "%d tasks", bundle: .ygbxResources),
                    taskCount
                )
                Text(verbatim: "\(taskCount)")
                    .font(Theme.sidebarMono(isWorktreeRow ? 11 : 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: CircuitPalette.muted).opacity(isWorktreeRow ? 0.82 : 0.92))
                    .padding(.horizontal, 2)
                    .fixedSize()
                    .accessibilityLabel(countHelp)
                    .help(countHelp)
                    .onHover { setBadgeHelp($0, countHelp) }
                // `.project-acts`: pin toggle / create worktree / new task — always visible so the
                // folder head keeps its direct actions (not just the right-click menu).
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
                    if let onCreateWorktree {
                        HoverableIconButton(
                            systemName: "arrow.triangle.branch",
                            fontSize: 10,
                            size: isWorktreeRow ? 20 : 22,
                            help: "Create worktree",
                            action: { suppressRowTap(); onCreateWorktree() }
                        )
                    }
                    if let onAddTask {
                        HoverableIconButton(
                            systemName: "plus",
                            fontSize: 11,
                            size: isWorktreeRow ? 20 : 22,
                            help: "New task in project",
                            action: { suppressRowTap(); onAddTask() }
                        )
                    }
                }
                .fixedSize()
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 10)
        .padding(.trailing, isWorktreeRow ? 11 : 12)
        .padding(.vertical, isWorktreeRow ? 6 : 10)
        .frame(minHeight: isWorktreeRow ? 32 : 46)
        .overlay(alignment: .leading) {
            // The fold-state rail lives on project heads only; bulk-select
            // mode hands the leading edge to the checkbox.
            if let disclosure, !isWorktreeRow, !bulkSelecting {
                foldRail(collapsed: disclosure.isCollapsed, toggle: disclosure.toggle)
            }
        }
        .background {
            ZStack {
                Color(nsColor: isWorktreeRow ? CircuitPalette.projBg : CircuitPalette.projHead)
                if isSelected || bulkCount > 0 || (bulkSelecting && bulkWorkspaceSelected) {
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
            .clipShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: 12,
                    bottomLeadingRadius: isCollapsed ? 12 : 0,
                    bottomTrailingRadius: isCollapsed ? 12 : 0,
                    topTrailingRadius: 12,
                    style: .continuous
                )
            )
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
