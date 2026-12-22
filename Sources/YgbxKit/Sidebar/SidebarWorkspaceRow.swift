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
    var folderActive: Bool = false

    @State private var isHovered = false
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
        // "Cannot move until you answer" is the more perishable debt of the two,
        // and the one a folded folder must not hide. Counted here as well so the
        // head can speak for it.
        let blocked = workspace.attentionTaskCount
        fullBody(runningCount: workspace.runningTaskCount, unread: unread, blocked: blocked)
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
        .help(workspace.sidebarTooltip(agents: readout.agents, unseen: unread))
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

    /// `.project-head` from the prototype: a 48pt card of
    /// [fold chevron · folder tile · name · count · actions] over a top-lit
    /// fill. The tile — not a bare chevron — is what separates a folder from
    /// an agent glyph; the chevron keeps its own slot instead of sitting on
    /// top of the folder.
    ///
    /// The avatar, the path subtitle and the activity dot are gone on purpose
    /// — the prototype puts all three on the TASK rows, where they distinguish
    /// something. On a project row an agent glyph and a folder looked the same,
    /// which is exactly what made "which of these is a project?" unanswerable.
    /// The path still reaches the user through the row tooltip.
    private func fullBody(runningCount: Int, unread: Int, blocked: Int) -> some View {
        // One signal capsule + the tally in the head: blocked > unread > running.
        let signal = blocked > 0 ? 3 : (unread > 0 ? 2 : (runningCount > 0 ? 1 : 0))
        let showsKeyHint = keyLabel != nil && SidebarKeyHints.shared.isShowing && !bulkSelecting
        return HStack(spacing: 7) {
            // Two marks: the fold chevron owns a 12pt slot, the folder is a
            // neutral outline glyph in its 20pt slot (v4).
            HStack(spacing: 4) {
                if let disclosure {
                    Image(systemName: "chevron.down")
                        .font(Theme.sidebarSystem(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.chromeMuted)
                        .rotationEffect(.degrees(disclosure.isCollapsed ? -90 : 0))
                        .frame(width: 12, height: 12)
                } else {
                    Color.clear.frame(width: 12, height: 12)
                }
                SidebarFolderGlyph(active: folderActive)
            }
            .allowsHitTesting(false)

            Text(workspace.title)
                .font(Theme.sidebarDisplay(13.5, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
                .truncationMode(.tail)

            // Worktree rows answer "is this a worktree?" with the same cyan
            // mark task rows use; branch + path are in its tooltip and
            // clicking asks to remove the worktree.
            if let detail = workspace.sidebarWorktreeDetail {
                SidebarWorktreeMark(
                    detail: detail,
                    // Only an app-created worktree child has a removal action;
                    // a discovered worktree row keeps plain-folder close
                    // semantics and its mark must not promise a removal.
                    onTap: (bulkSelecting || workspace.worktreeParentId == nil) ? nil : {
                        suppressRowTap()
                        onClose()
                    }
                )
            }

            Spacer(minLength: 0)

            if bulkCount > 0 { BulkCountBadge(count: bulkCount) }
            if signal == 1 { liveBadge(runningCount) }
            if signal == 2 { UnreadBadge(count: unread) }
            if signal == 3 { AttentionBadge(count: blocked) }

            // `.project-count` — a plain muted mono tally (no capsule); the
            // folder head reads as a quiet title line, not a toolbar.
            Text(verbatim: "\(workspace.taskRows.count)")
                .font(Theme.sidebarMono(10))
                .foregroundStyle(Theme.chromeMuted.opacity(0.86))
                .padding(.horizontal, 2)

            // `.project-acts` (v4 refined): ghost actions, invisible at rest
            // and revealed on header hover; a pinned folder keeps only its
            // blue-tinted pin visible.
            HStack(spacing: 2) {
                if let onTogglePin {
                    SidebarGlassButton(
                        systemName: "pin",
                        help: workspace.isPinned
                            ? String(localized: "Unpin project", bundle: .ygbxResources)
                            : String(localized: "Pin project", bundle: .ygbxResources),
                        isOn: workspace.isPinned,
                        reveals: isHovered,
                        action: { suppressRowTap(); onTogglePin() }
                    )
                }
                if onCreateWorktree != nil {
                    SidebarGlassButton(
                        systemName: "arrow.triangle.branch",
                        help: "Create worktree",
                        reveals: isHovered,
                        action: { suppressRowTap(); onCreateWorktree?() }
                    )
                }
                if onAddTask != nil {
                    SidebarGlassButton(
                        systemName: "plus",
                        help: String.localizedStringWithFormat(
                            String(localized: "New task in “%@”", bundle: .ygbxResources),
                            workspace.title),
                        reveals: isHovered,
                        action: { suppressRowTap(); onAddTask?() }
                    )
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(minHeight: Theme.sidebarFolderRowHeight)
        .background {
            ZStack(alignment: .leading) {
                if isSelected || bulkCount > 0 || (bulkSelecting && bulkWorkspaceSelected) {
                    Theme.sidebarSelectedCardFill
                }
                FolderHeaderBackdrop(
                    active: folderActive,
                    isPinned: workspace.isPinned,
                    isHovered: isHovered,
                    showsHairline: disclosure?.isCollapsed != true
                )
            }
        }
        .overlay(alignment: .trailing) {
            if showsKeyHint, let keyLabel {
                SidebarKeyHintChip(text: keyLabel)
                    .padding(.trailing, 5)
            }
        }
        // Current folder (v4): a short cool-blue pill on the leading edge,
        // always on while it is the active workspace — no violet bar/outline.
        .overlay(alignment: .leading) {
            if isActive {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Theme.sidebarGlintCore, Theme.sidebarIce],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3, height: 15)
                    .shadow(color: Theme.sidebarIce.opacity(0.55), radius: 4)
                    .padding(.leading, 1)
                    .allowsHitTesting(false)
            }
        }
    }

    /// `.proj-live` — blue capsule with a live spinner and the count. Same
    /// glyph language as a running row, one size down, so "in progress" is
    /// one visual idea across the whole sidebar.
    private func liveBadge(_ count: Int) -> some View {
        let label = String.localizedStringWithFormat(
            String(localized: "%d tasks running", bundle: .ygbxResources), count
        )
        return HStack(spacing: 4) {
            // v4 refined: static 5pt dot + muted blue capsule (no spinner).
            Circle()
                .fill(Theme.runningWire)
                .frame(width: 5, height: 5)
            Text(verbatim: "\(count)")
                .font(Theme.sidebarMono(9, weight: .semibold))
                .monospacedDigit()
        }
        .foregroundStyle(Theme.runningWire)
        .padding(.horizontal, 5)
        .frame(height: 15)
        .background(Capsule().fill(Theme.runningWire.opacity(0.08)))
        .overlay(Capsule().strokeBorder(Theme.runningWire.opacity(0.24), lineWidth: 1))
        .help(label)
        .accessibilityLabel(label)
    }

    /// Subtitle below the workspace title. Source workspaces show their
    /// cwd path (tilde-abbreviated); worktree rows show the branch glyph
    /// + branch name — more informative than the path (which is usually
    /// `<repo>-<branch>` and just repeats the title) and the inline glyph
    /// makes the worktree-vs-source distinction obvious without any
    /// extra chrome. Cwd path still reaches the user via the row-level
    /// `.help(...)` tooltip.
    @ViewBuilder
    private var subtitleRow: some View {
        if let branch = workspace.worktreeBranch, !branch.isEmpty {
            // Worktree row's brand mark — a solid-filled rounded square
            // with the branch glyph reverse-cut in `chromeBackground`.
            // The solid-fill-over-tint approach reads cleanly against
            // both light and dark themes (no opacity haze on the glyph)
            // and gives the worktree row the same visual weight a tab
            // pill carries — distinct from source rows without needing
            // an extra column or stripe.
            subtitleBadge(glyph: "arrow.triangle.branch", glyphSize: 6, text: branch)
        } else if let branch = workspace.detectedWorktree?.branch, !branch.isEmpty {
            // A worktree discovered on disk (created outside ygbx): same
            // badge language, branch read live from the worktree's HEAD.
            subtitleBadge(glyph: "arrow.triangle.branch", glyphSize: 6, text: branch)
        } else if let host = workspace.sshRemoteHost {
            // SSH workspace — same badge language, network glyph. The host
            // replaces the local path: these tabs live on the remote.
            subtitleBadge(glyph: "network", glyphSize: 7, text: host)
        } else {
            Text((workspace.workingDirectory.path as NSString).abbreviatingWithTildeInPath)
                .font(Theme.sidebarMono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    /// Shared subtitle badge: solid rounded tile with a reverse-cut glyph +
    /// mono label — the worktree-branch and ssh-host rows differ only in
    /// glyph and text.
    private func subtitleBadge(glyph: String, glyphSize: CGFloat, text: String) -> some View {
        let badgeColor = Theme.chromeForeground.opacity(0.82)
        return HStack(spacing: 6) {
            Image(systemName: glyph)
                .font(Theme.sidebarSystem(size: glyphSize, weight: .semibold))
                .foregroundStyle(Theme.chromeBackground)
                .frame(width: 12, height: 12)
                .background(badgeColor, in: RoundedRectangle(cornerRadius: 3))
            Text(text)
                .font(Theme.sidebarMono(10.5, weight: .medium))
                .foregroundStyle(badgeColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    /// Trailing hover icon strip min width — accommodates each optional
    /// hover button (chevron, create-worktree) plus the always-present
    /// close × slot so the trailing edge doesn't shift when a hover
    /// icon appears.
    private var trailingHoverMinWidth: CGFloat {
        var width: CGFloat = 20
        if disclosure != nil { width += 22 }
        if onCreateWorktree != nil { width += 22 }
        return width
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
