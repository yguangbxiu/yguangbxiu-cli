import SwiftUI

/// The right panel's files page: a header naming the active workspace's root,
/// then the flattened file tree. Mounted by `AgentOverviewSidebar` while
/// `store.rightSidebarContent == .files`; the left sidebar is a task list and
/// never swaps itself for files.
struct FileTreeView: View {
    let store: WorkspaceStore
    let model: FileTreeModel

    @State private var activationToken = 0

    var body: some View {
        VStack(spacing: 0) {
            if let root = model.rootURL {
                header(root: root)
                Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            }
            content
        }
        .onAppear {
            activationToken = model.activate(root: store.fileTreeRoot)
            store.refreshFileTreeGitDiff()
        }
        // Tokened: an animated unmount's late onDisappear must not deactivate
        // the model a newer mount just activated (frozen-tree race).
        .onDisappear { model.deactivate(token: activationToken) }
        // Follows the active PROJECT's pinned folder (`worktreePath ??
        // rootDirectory`). A task's `cd` / OSC 7 drift no longer re-roots the
        // tree — only switching projects does.
        .onChange(of: store.fileTreeRoot?.path) { _, newPath in
            model.setRoot(newPath.map { URL(fileURLWithPath: $0) })
            store.refreshFileTreeGitDiff()
        }
    }

    private func header(root: URL) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.chromeMuted)
                Text(root.lastPathComponent)
                    .font(Theme.display(12.5, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text((root.path as NSString).abbreviatingWithTildeInPath)
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.chromeFaint.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.leading, 17.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 14pt matches the rows' own leading (8pt scroll inset + 6pt row
        // inset), so the header name and every depth-0 name share one axis.
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, 9)
        .padding(.bottom, 7)
        .help(root.path)
    }

    @ViewBuilder
    private var content: some View {
        if store.active == nil {
            emptyState("square.dashed", "No active workspace")
        } else if model.isLoading {
            loadingState
        } else if model.rootError {
            emptyState("folder.badge.questionmark", "Folder unavailable")
        } else if model.rows.isEmpty {
            emptyState("folder", "Empty folder")
        } else {
            ScrollView(showsIndicators: false) {
                // spacing 0 keeps the indent guides visually continuous down
                // the column; each row carries its own hover/selected fill.
                LazyVStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        FileTreeRowView(row: row, model: model, store: store)
                    }
                }
                .padding(.horizontal, Theme.space2)
                .padding(.top, Theme.space1)
                .padding(.bottom, Theme.space2)
            }
            // Fresh scroll position when the tree re-roots — offsets from
            // the previous workspace's tree are meaningless here.
            .id(model.rootURL?.path)
        }
    }

    private var loadingState: some View {
        ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyState(_ symbol: String, _ message: String) -> some View {
        VStack(spacing: Theme.space2) {
            Image(systemName: symbol)
                .font(Theme.sidebarSystem(size: 22, weight: .light))
                .foregroundStyle(Theme.chromeFaint)
            Text(message)
                .font(Theme.sidebarDisplay(12))
                .foregroundStyle(Theme.chromeMuted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, Theme.space4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One flattened tree row — indent guides by depth, chevron for directories,
/// icon, name. Single click selects (and toggles a directory); double click
/// opens a file with its default app; drag carries the file/folder URL so a
/// drop onto a terminal pane inserts its escaped path (same path as a Finder
/// drag — the pane's `performDragOperation` reads the same `.fileURL`); right
/// click opens the ygbx popover menu.
private struct FileTreeRowView: View {
    let row: FileTreeRow
    let model: FileTreeModel
    let store: WorkspaceStore

    @State private var isHovered = false
    @State private var isContextMenuOpen = false
    @State private var lastDirectoryToggle: Date = .distantPast

    /// Per-level indent, and the two fixed lanes every row reserves before its
    /// name: the disclosure chevron and the file/folder glyph. The chevron
    /// gets a lane of its own — drawing it over the glyph (a ZStack with a
    /// negative offset, as the old left-sidebar version did) reads as a stray
    /// "v" glued to the folder.
    private static let indentPerLevel: CGFloat = 12
    private static let chevronColumn: CGFloat = 14
    private static let iconColumn: CGFloat = 16
    /// 8pt scroll inset + this = the header's 14pt leading.
    private static let rowInset: CGFloat = 6

    var body: some View {
        switch row.kind {
        case .entry(let node):
            entryRow(node)
        case .placeholder:
            placeholderRow()
        }
    }

    /// One 1pt guide per ancestor level, full row height, on each ancestor
    /// chevron's centre. `opacity` keeps them a texture, not a grid: at panel
    /// width a hard line per level competes with the names.
    @ViewBuilder
    private func indentGuides(_ depth: Int) -> some View {
        ZStack(alignment: .leading) {
            ForEach(0..<depth, id: \.self) { index in
                Rectangle()
                    .fill(Theme.chromeHairline.opacity(0.7))
                    .frame(width: 1)
                    .offset(
                        x: Self.rowInset
                            + CGFloat(index) * Self.indentPerLevel
                            + Self.chevronColumn / 2
                    )
            }
        }
    }

    /// The shared row frame: the caller's leading columns + label (the label
    /// fills the remaining width itself), depth indentation, and the common
    /// padding recipe. The indent
    /// guides draw in a full-height *background* — as HStack siblings they'd
    /// stop at the content height and leave a gap across the vertical
    /// padding of every row, rendering as dashes instead of continuous
    /// lines. Row-kind-specific modifiers (hover fill, gestures, drag) chain
    /// onto the result at the `entryRow` call site.
    private func rowShell<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) {
            content()
        }
        .frame(height: 28)
        .padding(.leading, Self.rowInset + CGFloat(row.depth) * Self.indentPerLevel)
        .padding(.trailing, Self.rowInset)
        .background(alignment: .leading) { indentGuides(row.depth) }
    }

    private func entryRow(_ node: FileNode) -> some View {
        let isSelected = model.selectedId == row.id
        return rowShell {
            // Lane 1: disclosure chevron — directories only, and in its own
            // lane. Files leave it empty so every name starts on one axis.
            ZStack {
                if node.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(chevronColor(selected: isSelected))
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                }
            }
            .frame(width: Self.chevronColumn)
            // Lane 2: glyph. Stroke folders rather than the old filled blob:
            // at the panel's 190–210pt of text width a solid folder outweighed
            // the name it merely labelled.
            Image(systemName: rowSymbol(node))
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(iconColor(node, selected: isSelected))
                .frame(width: Self.iconColumn)
            // The name takes ALL remaining width (truncating internally) and
            // the badge is fixedSize — during a panel-width drag every frame's
            // layout is then a pure function of the row width. A Spacer + two
            // negotiating Texts re-split compression per frame, which visibly
            // judders the right-pinned badge.
            Text(node.name)
                .font(Theme.display(12))
                .foregroundStyle(nameColor(selected: isSelected))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            diffBadge(node)
        }
        .animation(.easeOut(duration: 0.15), value: row.isExpanded)
        .hoverableRowBackground(isActive: isSelected, isHovered: isHovered)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        // Drag carries the raw file URL (public.file-url). The terminal pane's
        // `performDragOperation` reads exactly this and backslash-escapes the
        // path, so a tree drag lands identically to a Finder drag.
        .onDrag {
            NSItemProvider(object: node.url as NSURL)
        } preview: {
            dragPreview(node)
        }
        // count:2 must attach before count:1 or the double never recognizes.
        // A double-click on a file also fires the single handler on its
        // first click — select-then-open, same as Finder.
        .onTapGesture(count: 2) {
            if !node.isDirectory { NSWorkspace.shared.open(node.url) }
        }
        .onTapGesture {
            model.selectedId = row.id
            guard node.isDirectory else { return }
            // Whether the single-tap fires once or twice for a double-click
            // varies across macOS releases; swallow a second toggle inside
            // the double-click window so a Finder-habit double-click reads
            // as "expand", never an open-shut flicker.
            let now = Date()
            guard now.timeIntervalSince(lastDirectoryToggle) > NSEvent.doubleClickInterval else { return }
            lastDirectoryToggle = now
            withAnimation(.easeOut(duration: 0.12)) {
                model.toggleExpanded(node)
            }
        }
        .onHover { isHovered = $0 }
        .overlay(RightClickCatcher { _ in isContextMenuOpen = true })
        .popover(isPresented: $isContextMenuOpen, arrowEdge: .trailing) {
            contextMenu(node)
        }
        .help(node.url.path)
    }

    /// Folders ship as `folder.fill` in the shared lister (the drag chip and
    /// the old sidebar both wanted a solid mark). The row wants the outline:
    /// a filled folder at this width is a grey lozenge the name has to fight.
    private func rowSymbol(_ node: FileNode) -> String {
        node.isDirectory ? "folder" : FileTreeLister.symbolName(for: node)
    }

    /// Chevron tint: quiet at rest, present on hover, legible when selected.
    private func chevronColor(selected: Bool) -> Color {
        if selected { return Theme.chromeForeground.opacity(0.7) }
        return isHovered ? Theme.chromeMuted : Theme.chromeFaint.opacity(0.9)
    }

    /// Glyph tint — folders read as containers, files as leaves, the selected
    /// row promotes to full foreground. No hue; ygbx's chrome stays monochrome.
    private func iconColor(_ node: FileNode, selected: Bool) -> Color {
        if selected { return Theme.chromeForeground }
        if node.isDirectory { return Theme.chromeMuted }
        return isHovered ? Theme.chromeForeground.opacity(0.75) : Theme.chromeMuted.opacity(0.8)
    }

    private func nameColor(selected: Bool) -> Color {
        if selected { return Theme.chromeForeground }
        return Theme.chromeForeground.opacity(isHovered ? 0.95 : 0.86)
    }

    /// Compact chip shown under the cursor while dragging — icon + name on the
    /// chrome surface, so the drag reads as "this file" rather than a snapshot
    /// of the whole hover-highlighted row.
    private func dragPreview(_ node: FileNode) -> some View {
        HStack(spacing: Theme.space1) {
            Image(systemName: rowSymbol(node))
                .font(.system(size: 11))
                .foregroundStyle(Theme.chromeForeground.opacity(0.8))
            Text(node.name)
                .font(Theme.display(12))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
        }
        .padding(.horizontal, Theme.space2)
        .padding(.vertical, Theme.space1)
        .background(Theme.chromeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.chromeHairline, lineWidth: 1))
    }

    private func contextMenu(_ node: FileNode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !node.isDirectory {
                YgbxMenuRow(title: "Open") {
                    isContextMenuOpen = false
                    NSWorkspace.shared.open(node.url)
                }
            }
            RevealInFinderMenuRow(url: node.url) { isContextMenuOpen = false }
            YgbxMenuDivider()
            YgbxMenuRow(title: "Copy Path") {
                isContextMenuOpen = false
                writeToGeneralPasteboard(node.url.path)
            }
            // Same escape + paste path as dropping a file from Finder onto a
            // pane, so the two can't drift.
            YgbxMenuRow(
                title: "Insert Path into Terminal",
                isDisabled: store.active?.activeSession == nil
            ) {
                isContextMenuOpen = false
                store.active?.activeSession?.engine
                    .paste(YgbxShellIntegration.backslashEscape(node.url.path))
            }
        }
        .padding(Theme.space1)
        .frame(minWidth: 220)
        .background(Theme.chromeBackground)
    }

    /// Muted, non-interactive note under an expanded-but-unlistable
    /// directory, indented to match its parent's children.
    private func placeholderRow() -> some View {
        rowShell {
            Color.clear.frame(width: Self.iconColumn, height: 1)
            Text(String(localized: "no access", bundle: .ygbxResources))
                .font(Theme.display(11.5))
                .foregroundStyle(Theme.chromeFaint)
                .lineLimit(1)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Trailing `+X −Y` for a changed file — same tokens and typographic
    /// minus as the status bar's diff segment, so the two read as one
    /// system (the per-file numbers sum to the bar's totals). Collapsed
    /// directories show their subtree total; expanded ones stay quiet and
    /// let the visible children carry the numbers. Binary files (numstat
    /// reports no line counts) show a muted ±.
    @ViewBuilder
    private func diffBadge(_ node: FileNode) -> some View {
        let counts = node.isDirectory
            ? (row.isExpanded ? nil : model.gitDiffDirTotals[row.id])
            : model.gitDiff[row.id]
        if let counts {
            DiffCountBadge(insertions: counts.insertions, deletions: counts.deletions, fontSize: 9.5)
                .opacity(0.8)
                .padding(.leading, 6)
        }
    }
}
