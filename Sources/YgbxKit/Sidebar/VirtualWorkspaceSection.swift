import AppKit
import SwiftUI

/// One aggregate folder in the project list. It is deliberately the same
/// species as a real folder block: a 46pt head with fold / pin / plus actions
/// in the pinned or all-projects group, followed by its member folder blocks
/// (rendered by the caller with the normal `workspaceTree`, so tasks,
/// worktrees, menus, closing, renaming and dropping tabs all keep their
/// ordinary behaviour).
struct VirtualWorkspaceFolderView<Content: View>: View {
    @Bindable var store: WorkspaceStore
    let group: VirtualWorkspace
    let isOpen: Bool
    let isNarrowing: Bool
    let query: String
    let keyLabel: String?
    let onToggle: () -> Void
    let onOpenSheet: (ProjectIntentRequest) -> Void
    /// Finder folders dropped on the aggregate head open as real workspaces
    /// and join this group in the same commit.
    let onDropDiskURLs: ([URL]) -> Void
    @ViewBuilder let content: () -> Content

    @State private var isHeaderHovered = false
    @State private var isFoldHovered = false
    @State private var dropState = ReorderDropState()
    @State private var isDiskDropTargeted = false
    @State private var isContextMenuOpen = false
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var renameError: String?
    @State private var tapSuppressedUntil = Date.distantPast
    @FocusState private var renameFocused: Bool

    private var accent: Color { group.color.accentColor }

    private var aggregate: VirtualWorkspaceAggregate {
        VirtualWorkspaceRules.aggregate(for: group, in: store.workspaces)
    }

    private var countText: String {
        String.localizedStringWithFormat(
            String(localized: "%d project(s)", bundle: .ygbxResources),
            group.workspaceIds.count
        )
    }

    private var toggleHelp: String {
        isOpen
            ? String(localized: "Collapse virtual workspace", bundle: .ygbxResources)
            : String(localized: "Expand virtual workspace", bundle: .ygbxResources)
    }

    private var showsKeyHint: Bool {
        keyLabel != nil && SidebarKeyHints.shared.isShowing && !store.isBulkSelecting
    }

    /// A dragged top-level entry can land on this aggregate folder when it is
    /// a top-level unowned folder (stored into the group) or another virtual
    /// workspace (reordered in the shared top-level order).
    private func acceptsDrop(_ snapshot: ReorderDragSnapshot) -> Bool {
        guard snapshot.namespace == SidebarReorderNamespace.entries,
              let id = UUID(uuidString: snapshot.id),
              id != group.id
        else { return false }
        if store.virtualWorkspaces.contains(where: { $0.id == id }) {
            return store.canReorderSidebarEntry(id, onto: group.id)
        }
        guard let workspace = store.workspaces.first(where: { $0.id == id }) else { return false }
        return workspace.worktreeParentId == nil && store.ownerVirtualWorkspace(for: id) == nil
    }

    /// True while the drag in flight is another virtual group — that drop
    /// reorders the top-level list, so it gets an insertion line. A folder
    /// drop files into the group instead, shown as the accent border.
    private var draggedEntryIsVirtualGroup: Bool {
        guard let snapshot = ReorderDragSession.shared.snapshot,
              snapshot.namespace == SidebarReorderNamespace.entries,
              let id = UUID(uuidString: snapshot.id)
        else { return false }
        return store.virtualWorkspaces.contains { $0.id == id }
    }

    private var dropActive: Bool {
        if isDiskDropTargeted { return true }
        return dropState.isActive && !draggedEntryIsVirtualGroup
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isRenaming, let renameError {
                Text(verbatim: renameError)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.activityFailure)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if isOpen {
                content()
                    .padding(.leading, 12)
                    .padding(.top, 2)
                    .background(alignment: .topLeading) {
                        GeometryReader { geo in
                            Rectangle()
                                .fill(Theme.chromeHairline)
                                .frame(width: 1, height: max(0, geo.size.height - 16))
                                .offset(x: 5, y: 2)
                        }
                    }
                // Drop past the last member to move it to the end of the group.
                ReorderEndDropZone(
                    namespace: SidebarReorderNamespace.members(group.id),
                    accepts: { snapshot in
                        guard snapshot.namespace == SidebarReorderNamespace.members(group.id),
                              let id = UUID(uuidString: snapshot.id)
                        else { return false }
                        return store.canMoveWorkspaceToEnd(inVirtualWorkspace: group.id, movingId: id)
                    },
                    onDrop: { snapshot in
                        guard let id = UUID(uuidString: snapshot.id) else { return false }
                        return withAnimation(.easeInOut(duration: 0.18)) {
                            store.moveWorkspaceToEnd(inVirtualWorkspace: group.id, movingId: id)
                        }
                    }
                )
            }
        }
        .padding(.bottom, isOpen ? 0 : 8)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                foldButton
                iconPlate
                if isRenaming {
                    renameField
                } else {
                    highlightedText(
                        group.name,
                        query: query,
                        base: Color(nsColor: CircuitPalette.text),
                        accent: accent
                    )
                    .font(.system(size: 15, weight: .semibold))
                    .kerning(0.1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                if !store.isBulkSelecting {
                    ReorderGrip(visible: isHeaderHovered)
                }
                countCapsule
                aggregateDot
                if !store.isBulkSelecting {
                    pinButton
                    addButton
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 40)
        .background(headerBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    dropActive ? accent : Color(nsColor: CircuitPalette.projLine),
                    lineWidth: dropActive ? 1.5 : 1
                )
        }
        .modifier(CircuitShadowStack(specs: CircuitPalette.projShadow))
        .contentShape(Rectangle())
        .onTapGesture {
            guard Date() >= tapSuppressedUntil, !isRenaming else { return }
            onToggle()
        }
        .onHover { isHeaderHovered = $0 }
        .overlay(RightClickCatcher { _ in
            if !isRenaming { isContextMenuOpen = true }
        })
        .overlay(alignment: .trailing) {
            if showsKeyHint, let keyLabel {
                SidebarKeyHintChip(text: keyLabel)
                    .padding(.trailing, 6)
            }
        }
        .popover(isPresented: $isContextMenuOpen, arrowEdge: .trailing) {
            contextMenu
        }
        .overlay(alignment: .top) {
            if dropState.isActive, draggedEntryIsVirtualGroup, let edge = dropState.edge {
                ReorderInsertionLine(edge: edge, axis: .vertical)
                    .allowsHitTesting(false)
            }
        }
        .reorderDragSource(
            namespace: SidebarReorderNamespace.entries,
            id: group.id.uuidString
        ) {
            ReorderDragPreview(title: group.name, systemName: "rectangle.stack")
        }
        .reorderSourceDimming(namespace: SidebarReorderNamespace.entries, id: group.id.uuidString)
        .reorderDropTarget(
            namespace: SidebarReorderNamespace.entries,
            id: group.id.uuidString,
            axis: .vertical,
            indicator: false,
            state: dropState,
            accepts: { snapshot in acceptsDrop(snapshot) },
            onDrop: { snapshot, edge in
                guard let id = UUID(uuidString: snapshot.id) else { return false }
                if store.virtualWorkspaces.contains(where: { $0.id == id }) {
                    return withAnimation(.easeInOut(duration: 0.18)) {
                        store.moveSidebarEntry(id, relativeTo: group.id, placement: edge.placement)
                    }
                }
                withAnimation(.easeInOut(duration: 0.18)) {
                    store.assignWorkspaces([id], to: group.id)
                }
                return true
            }
        )
        .dropDestination(for: URL.self) { urls, _ in
            // A dragged tab also vends a URL; keep it on the tab-drop path.
            guard urls.lazy.compactMap(TabDrag.tabId(from:)).first == nil else { return false }
            let folders = urls.filter(isDirectory)
            guard !folders.isEmpty else { return false }
            withAnimation(.easeInOut(duration: 0.18)) {
                onDropDiskURLs(folders)
            }
            return true
        } isTargeted: { targeted in
            isDiskDropTargeted = targeted
        }
        .padding(.top, 2)
        .padding(.horizontal, 3)
    }

    private var headerBackground: some View {
        ZStack(alignment: .leading) {
            Color(nsColor: CircuitPalette.projHead)
            Rectangle()
                .fill(accent.opacity(0.85))
                .frame(width: 3)
            if isHeaderHovered, !isRenaming {
                Color(nsColor: CircuitPalette.text).opacity(0.045)
            }
            if isNarrowing, !query.isEmpty {
                accent.opacity(0.08)
            }
        }
    }

    private var foldButton: some View {
        Button {
            suppressTap()
            SidebarFocus.shared.sidebarTookFocus()
            onToggle()
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isFoldHovered ? Color(nsColor: CircuitPalette.text) : Color(nsColor: CircuitPalette.muted))
                .rotationEffect(.degrees(isOpen ? 0 : -90))
                .frame(width: 16, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isFoldHovered ? Color(nsColor: CircuitPalette.text).opacity(0.06) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isFoldHovered = $0 }
        .help(toggleHelp)
        .accessibilityLabel(Text(verbatim: toggleHelp))
        .animation(.easeOut(duration: 0.14), value: isOpen)
    }

    private var iconPlate: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(accent.opacity(0.15))
            Image(systemName: "square.stack")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(accent)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(accent.opacity(0.28), lineWidth: 1)
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private var countCapsule: some View {
        Text(verbatim: countText)
            .font(Theme.sidebarMono(11, weight: .semibold))
            .foregroundStyle(accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(accent.opacity(0.12)))
            .overlay(Capsule().strokeBorder(accent.opacity(0.32), lineWidth: 1))
            .fixedSize()
            .help(countText)
            .accessibilityLabel(Text(verbatim: countText))
    }

    private var aggregateDot: some View {
        let tint = aggregate.flowKind?.beam ?? Theme.sidebarFlowQueued
        let help = aggregate.summaryText
        return Circle()
            .fill(tint)
            .frame(width: 5, height: 5)
            .frame(width: 9, height: 20)
            .contentShape(Rectangle())
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: help))
    }

    private var pinButton: some View {
        HoverableIconButton(
            systemName: group.isPinned ? "pin.fill" : "pin",
            fontSize: 11,
            size: 22,
            help: group.isPinned ? "Unpin project" : "Pin project",
            action: {
                suppressTap()
                store.setPinned(!group.isPinned, forVirtualWorkspace: group.id)
            },
            activeTint: group.isPinned ? accent : nil
        )
    }

    private var addButton: some View {
        HoverableIconButton(
            systemName: "plus",
            fontSize: 11,
            size: 22,
            help: String(localized: "Put workspaces into this virtual workspace", bundle: .ygbxResources),
            action: {
                suppressTap()
                DispatchQueue.main.async { onOpenSheet(ProjectIntentRequest(.group(group.id))) }
            }
        )
    }

    private var renameField: some View {
        TextField(String(localized: "name", bundle: .ygbxResources), text: $renameText)
            .textFieldStyle(.plain)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Theme.chromeForeground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Theme.chromeBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(accent.opacity(0.85), lineWidth: 1)
            )
            .focused($renameFocused)
            .onSubmit { commitRename() }
            .onExitCommand { cancelRename() }
            .onAppear {
                renameFocused = true
                DispatchQueue.main.async {
                    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                        editor.selectAll(nil)
                    }
                }
            }
            .accessibilityLabel(Text(String(localized: "name", bundle: .ygbxResources)))
    }

    private var contextMenu: some View {
        let addTitle = String.localizedStringWithFormat(
            String(localized: "Put workspaces into “%@”…", bundle: .ygbxResources),
            group.name
        )
        return VStack(alignment: .leading, spacing: 0) {
            YgbxMenuRow(title: addTitle, localizesTitle: false, systemName: "square.stack") {
                isContextMenuOpen = false
                DispatchQueue.main.async { onOpenSheet(ProjectIntentRequest(.group(group.id))) }
            }
            YgbxMenuRow(title: "Rename Virtual Workspace…", systemName: "pencil") {
                isContextMenuOpen = false
                DispatchQueue.main.async { beginRename() }
            }
            YgbxMenuRow(
                title: group.isPinned ? "Unpin project" : "Pin project",
                systemName: group.isPinned ? "pin.slash" : "pin"
            ) {
                isContextMenuOpen = false
                store.setPinned(!group.isPinned, forVirtualWorkspace: group.id)
            }
            YgbxMenuDivider()
            YgbxMenuRow(
                title: "Dissolve Virtual Workspace",
                titleColor: Theme.activityFailure,
                systemName: "trash"
            ) {
                isContextMenuOpen = false
                store.dissolveVirtualWorkspace(group.id)
            }
        }
        .padding(Theme.space1)
        .frame(minWidth: 220)
        .background(Theme.chromeBackground)
    }

    private func suppressTap() {
        tapSuppressedUntil = Date().addingTimeInterval(0.25)
    }

    private func beginRename() {
        renameText = group.name
        renameError = nil
        isRenaming = true
        renameFocused = true
    }

    private func commitRename() {
        if let error = store.virtualWorkspaceNameError(renameText, excluding: group.id) {
            renameError = error
            return
        }
        if store.renameVirtualWorkspace(group.id, to: renameText) {
            isRenaming = false
            renameError = nil
            renameFocused = false
        } else {
            renameError = store.virtualWorkspaceNameError(renameText, excluding: group.id)
        }
    }

    private func cancelRename() {
        isRenaming = false
        renameError = nil
        renameFocused = false
    }
}

// MARK: - Highlight helper

/// Highlights the first case-insensitive occurrence of the search needle in
/// a row name, matching the prototype's `<mark>` treatment without needing
/// attributed-string bridging.
private func highlightedText(
    _ text: String,
    query: String,
    base: Color,
    accent: Color
) -> Text {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty,
          let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive])
    else {
        return Text(text).foregroundColor(base)
    }
    let before = String(text[..<range.lowerBound])
    let hit = String(text[range])
    let after = String(text[range.upperBound...])
    return Text(before).foregroundColor(base)
        + Text(hit).foregroundColor(accent).bold()
        + Text(after).foregroundColor(base)
}
