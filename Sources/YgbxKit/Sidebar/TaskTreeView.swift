import SwiftUI
import AppKit

/// Frame + circuit state reported by each laid-out row in `CircuitRowSpace.name`.
struct CircuitRowFrame: Equatable {
    let id: UUID
    let rect: CGRect
    let profile: CircuitProfile?
    let isFocus: Bool
    let isHovered: Bool
    let iconXRel: CGFloat
}

struct CircuitRowFramePreference: PreferenceKey {
    static let defaultValue: [UUID: CircuitRowFrame] = [:]
    static func reduce(value: inout [UUID: CircuitRowFrame], nextValue: () -> [UUID: CircuitRowFrame]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

enum CircuitRowSpace {
    static let name = "ygbx.sidebar.circuit.rows"
}

/// Project → task → side-task tree rendered with the circuit prototype's card grammar.
/// Data, context menus, drag/bulk selection, pin, key hints and task titles all reuse the existing store.
struct TaskTreeView: View, @MainActor Equatable {
    @Bindable var workspace: Workspace
    let store: WorkspaceStore
    var flashingId: UUID? = nil
    var locatePulse: Int = 0
    var searchSelectionId: UUID? = nil
    var listViewportHeight: CGFloat = 0
    /// DSH history conversations projected into this project's task list
    /// (unopened, unarchived — resolved by the caller from the shared scan).
    /// Part of the value so the `.equatable()` gate re-renders when the scan
    /// updates.
    var externalDshRecords: [AgentSessionRecord] = []

    @State private var visibleLimit = SidebarCircuitModel.maxVisibleTasks
    @State private var showsEarlierRecords = false
    @State private var circuitRowFrames: [UUID: CircuitRowFrame] = [:]

    private let readCoordinator = SidebarCircuitReadCoordinator.shared

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("sidebar.circuitStaticMotion") private var staticMotion = false

    private var taskLimit: Int { YgbxSettingsModel.shared.sidebarVisibleTasks }

    /// Parent-driven re-renders (sidebar selection, files-panel toggle, right
    /// panel open/close) pass identical inputs; skipping body avoids re-running
    /// `circuitMainRows` + the circuit schedule for every group. Every data
    /// change the body actually reads is `@Observable` (store / workspace), so
    /// it still invalidates this view on its own.
    static func == (lhs: TaskTreeView, rhs: TaskTreeView) -> Bool {
        lhs.workspace === rhs.workspace
            && lhs.store === rhs.store
            && lhs.flashingId == rhs.flashingId
            && lhs.locatePulse == rhs.locatePulse
            && lhs.searchSelectionId == rhs.searchSelectionId
            && lhs.listViewportHeight == rhs.listViewportHeight
            && lhs.externalDshRecords == rhs.externalDshRecords
    }

    var body: some View {
        let window = YgbxSettingsModel.shared.sidebarTaskWindow
        let limit = taskLimit
        let mainInfo = circuitMainRows(window: window)
        let orderedMain = mainInfo.rows
        let rowCounts = orderedMain.map { row in
            store.sidebarCollapsedTaskIds.contains(row.id) ? 1 : 1 + (mainInfo.children[row.id]?.count ?? 0)
        }
        let externalPartition = externalDshPartition(window: window)
        let earlierTotal = mainInfo.earlierCount + externalPartition.earlierCount
        let revealsEarlier = showsEarlierRecords && earlierTotal > 0
        let externalRecords = projectedExternalRows(externalPartition.visible)
        // The folder's visible-task cap counts live families and projected DSH
        // conversations together: a folder never shows more than the limit
        // (default 5) unless the user expands it, so history rows cannot push
        // a folder past its configured size. "查看更早的记录" lifts the fold.
        let familyCounts = rowCounts + Array(repeating: 1, count: externalRecords.count)
        let fold = SidebarListRules.foldedFamilies(
            rowCounts: familyCounts,
            limit: revealsEarlier ? familyCounts.count : visibleLimit,
            isNarrowing: isNarrowing
        )
        let visibleSplit = SidebarListRules.splitVisibleFamilies(
            foldFamilyCount: fold.familyCount,
            liveFamilyCount: orderedMain.count
        )
        let visibleFamilies = orderedMain.prefix(visibleSplit.liveFamilies).map { row in
            taskFamily(
                row,
                children: mainInfo.children[row.id] ?? [],
                titles: mainInfo.titles,
                needle: mainInfo.needle
            )
        }
        let visibleExternalRows = Array(externalRecords.prefix(visibleSplit.historyRows))
        let visibleRows = visibleFamilies.flatMap { [$0.row] + $0.kids }
        let visibleIds = visibleRows.map(\.id)
        let keyLabels = workspace.id == store.activeWorkspaceId
            ? SidebarKeyHints.labels(for: visibleIds, folder: false)
            : [:]

        // Urgency focus ladder across visible tasks in this folder; auto-advances when the focused
        // task's state is resolved (approval -> running/done -> next waiting task becomes focus).
        let profilesById = Dictionary(uniqueKeysWithValues: visibleRows.map { row -> (UUID, CircuitProfile?) in
            (row.id, SidebarCircuitModel.profile(for: row.session))
        })
        let focusId = SidebarCircuitModel.focusID(among: visibleIds, profiles: profilesById, stableOrder: mainInfo.baseIDs)

        // Shared beat schedule computed from real laid-out row rects (motes, washes, halo share it 1:1).
        let visibleFrameInputs: [(id: UUID, profile: CircuitProfile?, rect: CGRect, iconXRel: CGFloat)] = visibleIds.compactMap { id in
            guard let rf = circuitRowFrames[id] else { return nil }
            return (id: id, profile: rf.profile, rect: rf.rect, iconXRel: rf.iconXRel)
        }
        let scheduleBundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0, rows: visibleFrameInputs, speed: YgbxSettingsModel.shared.flowSpeed
        )
        let treeItems: [SidebarCircuitTreeLayer.RowItem] = visibleIds.compactMap { id in
            guard let rf = circuitRowFrames[id] else { return nil }
            let isF = id == focusId
            return SidebarCircuitTreeLayer.RowItem(
                id: id, rowRect: rf.rect, profile: rf.profile,
                isFocus: isF, isHovered: rf.isHovered, iconXRel: rf.iconXRel
            )
        }
        let animated = !reduceMotion && !staticMotion
        let tierSyncSignature = Self.signatureString(
            baseIDs: mainInfo.baseIDs,
            tiers: mainInfo.tiers,
            pinnedIDs: mainInfo.pinnedIDs,
            active: workspace.activeSession?.id
        )

        VStack(alignment: .leading, spacing: 3) {
            ForEach(visibleFamilies, id: \.row.id) { family in
                mainTask(
                    family.row,
                    kids: family.kids,
                    hasChildren: family.hasChildren,
                    childCount: family.childCount,
                    keyLabels: keyLabels,
                    focusId: focusId,
                    scheduleBundle: scheduleBundle,
                    titles: mainInfo.titles,
                    needle: mainInfo.needle
                )
            }
            if !store.isBulkSelecting {
                taskEndDropZone
            }
            // DSH history conversations: mixed straight into the project's
            // task list after the live tasks, in the same card grammar.
            // Clicking one resumes it into a real tab; archiving moves it to
            // 已归档 (see SidebarDshHistoryRow). They obey the same task time
            // window as live rows, so older ones fold behind the footer below.
            ForEach(visibleExternalRows, id: \.id) { record in
                DshHistoryTaskRow(record: record, workspace: workspace, store: store)
            }
            if fold.hiddenTasks > 0, visibleLimit == limit {
                SidebarShowMoreRow(
                    title: String.localizedStringWithFormat(
                        String(localized: "More %d tasks", bundle: .ygbxResources),
                        fold.hiddenTasks
                    )
                ) {
                    visibleLimit += 1
                }
            } else if visibleLimit > limit, !isNarrowing, !revealsEarlier, familyCounts.count > limit {
                SidebarShowMoreRow(
                    title: String(localized: "Collapse extra tasks", bundle: .ygbxResources)
                ) {
                    visibleLimit = limit
                }
                .onGeometryChange(for: Int.self) { [total = familyCounts.count, listViewportHeight] proxy in
                    SidebarListRules.taskLimitToFillViewport(
                        current: fold.familyCount,
                        total: total,
                        footerY: proxy.frame(in: .named(BulkListSpace.name)).minY,
                        viewportHeight: listViewportHeight
                    )
                } action: { target in
                    if visibleLimit > limit, target > visibleLimit {
                        visibleLimit = target
                    }
                }
            }
            if !isNarrowing, earlierTotal > 0 {
                if revealsEarlier {
                    SidebarShowMoreRow(title: collapseEarlierTitle(window)) {
                        showsEarlierRecords = false
                        visibleLimit = limit
                    }
                } else {
                    SidebarEarlierRecordsRow(window: window, hiddenCount: earlierTotal) {
                        showsEarlierRecords = true
                        visibleLimit = max(visibleLimit, mainInfo.familyCount)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Armed moves commit at most once per settle window; glide the rows into
        // their new slots instead of teleporting. The value is the visible id
        // order, so hover/clock re-renders that keep the order animate nothing.
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.28),
            value: visibleIds
        )
        // Prototype `.tasks { padding: 5px 6px 9px 5px }`: cards span the wire gutter,
        // trunkX = 18 sits centered between card left edge (5) and mark left edge (31).
        .padding(.top, SidebarCircuitModel.tasksInsetTop)
        .padding(.bottom, SidebarCircuitModel.tasksInsetBottom)
        .padding(.leading, SidebarCircuitModel.tasksInsetLeading)
        .padding(.trailing, SidebarCircuitModel.tasksInsetTrailing)
        .background(alignment: .topLeading) { groupTrough }
        .coordinateSpace(.named(CircuitRowSpace.name))
        .onPreferenceChange(CircuitRowFramePreference.self) { frames in
            if frames != circuitRowFrames { circuitRowFrames = frames }
        }
        .task(id: tierSyncSignature) {
            readCoordinator.syncProjectTiers(
                projectId: workspace.id,
                baseIDs: mainInfo.baseIDs,
                tiers: mainInfo.tiers,
                pinnedIDs: mainInfo.pinnedIDs,
                selectedId: workspace.activeSession?.id
            )
        }
        // `⌘N` registry tracks only rows actually drawn.
        .task(id: visibleIds) {
            SidebarKeyHints.shared.setTaskOrder(visibleIds, for: workspace.id)
        }
        .onDisappear {
            SidebarKeyHints.shared.clearTaskOrder(for: workspace.id)
        }
        // Wires, motes and icon halos draw above row fills; the tree layer masks out each 24pt
        // mark disc so the wire terminates inside the card's own "socket" (prototype z1 < z5).
        .overlay(alignment: .topLeading) {
            SidebarCircuitTreeFlowView(
                style: YgbxSettingsModel.shared.particleStyle,
                rows: treeItems,
                schedule: scheduleBundle.schedule,
                radius: scheduleBundle.radius,
                yStart: 0,
                animated: animated,
                light: colorScheme == .light
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: flashingId) { _, id in
            revealFlashRow(id)
        }
        .onChange(of: locatePulse) { _, _ in
            revealFlashRow(flashingId)
        }
        .onChange(of: workspace.activeSession?.id) { _, id in
            revealHiddenActiveTask(id)
            let session = id.flatMap { sid in workspace.taskRows.first { $0.id == sid }?.session }
            readCoordinator.externalActiveChange(to: session, in: workspace, store: store)
        }
        .onChange(of: window) { _, _ in
            showsEarlierRecords = false
            visibleLimit = taskLimit
        }
        .onChange(of: taskLimit) { _, newLimit in
            if !showsEarlierRecords { visibleLimit = newLimit }
        }
        .onAppear {
            if !showsEarlierRecords { visibleLimit = taskLimit }
            revealFlashRow(flashingId)
        }
    }

    /// Prototype `.tasks::before`: shallow recessed trough (`inset 2px 2px 4px 2px`, radius 10)
    /// behind all task cards and the circuit wire — the lowest layer of the task group.
    private var groupTrough: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: CircuitPalette.groupBg))
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color(nsColor: CircuitPalette.groupInsetShadow),
                        Color(nsColor: CircuitPalette.groupInsetShadow).opacity(0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 3)
                Spacer(minLength: 0)
            }
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: CircuitPalette.groupLine), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.top, 2)
        .padding(.leading, 2)
        .padding(.bottom, 4)
        .padding(.trailing, 2)
    }

    private static func signatureString(
        baseIDs: [UUID],
        tiers: [UUID: Int],
        pinnedIDs: Set<UUID>,
        active: UUID?
    ) -> String {
        var parts = baseIDs.map { "\($0.uuidString.prefix(8)):\(tiers[$0] ?? 4)" }
        parts.append("pin:\(pinnedIDs.map { String($0.uuidString.prefix(8)) }.sorted().joined(separator: ","))")
        parts.append("sel:\(active?.uuidString ?? "-")")
        return parts.joined(separator: "|")
    }

    // MARK: - Rows & ordering

    private var isNarrowing: Bool {
        !store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || store.sidebarFilter != .all
    }

    private func circuitMainRows(window: SidebarTaskWindow) -> (
        rows: [TaskRow],
        tiers: [UUID: Int],
        baseIDs: [UUID],
        pinnedIDs: Set<UUID>,
        children: [UUID: [TaskRow]],
        earlierCount: Int,
        familyCount: Int,
        titles: [UUID: String],
        needle: String
    ) {
        // One walk of the tree and one title pass per body: `title(for:)` used
        // to rebuild `workspace.taskTitles` (and `taskRows`) for every row.
        let allRows = workspace.taskRows
        let titles = TaskTitles.titles(for: allRows, in: workspace)
        // Normalised once per body (P2-1): `matchesRow` used to trim and
        // lowercase the query for every row it tested.
        let needle = store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fold = SidebarListRules.timeWindowFold(
            rows: allRows,
            activeId: workspace.activeSession?.id,
            window: window,
            revealEarlier: showsEarlierRecords || isNarrowing
        )
        let all = fold.rows
        var children: [UUID: [TaskRow]] = [:]
        for row in all {
            if let parent = row.session.parentId {
                children[parent, default: []].append(row)
            }
        }
        let liveMainIds = Set(all.compactMap { $0.session.parentId == nil ? $0.id : nil })
        let topLevel = all.filter { row in
            guard let parentId = row.session.parentId else { return true }
            return !liveMainIds.contains(parentId)
        }
        let visible = isNarrowing
            ? topLevel.filter { row in
                matches(row, titles: titles, needle: needle)
                    || children[row.id]?.contains(where: { matches($0, titles: titles, needle: needle) }) == true
            }
            : topLevel
        // Native sort (pin + created/updated/manual) defines within-tier order; urgency tier floats
        // actionable rows to the top, and `CircuitOrderBook` holds defer anchors while reading.
        // Manual order (the drag order) is applied before the sort, and the urgency float is
        // switched off in manual mode so a dragged row stays exactly where the user dropped it.
        let manuallyOrdered = store.sidebarSortKey == .manual
            ? store.orderTasksManually(visible, in: workspace)
            : visible
        let baseSorted = SidebarListRules.sortTasks(manuallyOrdered, sort: store.sidebarSort)
        let baseIDs = baseSorted.map(\.id)
        let manualMode = store.sidebarSortKey == .manual
        var tiers: [UUID: Int] = [:]
        for row in baseSorted {
            tiers[row.id] = manualMode
                ? 4
                : SidebarCircuitModel.tier(for: SidebarCircuitModel.profile(for: row.session))
        }
        let pinnedIDs = Set(visible.filter { $0.session.isPinned }.map(\.id))
        let displayed = readCoordinator.displayedIDs(
            projectId: workspace.id,
            baseIDs: baseIDs,
            tiers: tiers,
            pinnedIDs: pinnedIDs
        )
        let byID = Dictionary(uniqueKeysWithValues: baseSorted.map { ($0.id, $0) })
        return (
            displayed.compactMap { byID[$0] },
            tiers,
            baseIDs,
            pinnedIDs,
            children,
            fold.earlierCount,
            fold.familyCount,
            titles,
            needle
        )
    }

    private var mainRows: [TaskRow] {
        circuitMainRows(window: YgbxSettingsModel.shared.sidebarTaskWindow).rows
    }

    /// Apply the sidebar's task time window to the project's projected DSH
    /// conversations, mirroring the live-row fold: `visible` holds the ones
    /// inside the window (all of them once the earlier-records window is
    /// lifted by "查看更早的记录" or a narrowing search), and `earlierCount`
    /// is how many fell outside so the footer can count them.
    private func externalDshPartition(window: SidebarTaskWindow) -> (
        visible: [AgentSessionRecord], earlierCount: Int
    ) {
        guard !store.isBulkSelecting, store.sidebarFilter == .all else {
            return ([], 0)
        }
        let liftsWindow = showsEarlierRecords || isNarrowing
        return DshSidebarProjection.windowPartition(
            externalDshRecords, window: window, revealEarlier: liftsWindow
        )
    }

    /// Projected DSH conversations visible under the current sidebar search:
    /// hidden while a status chip is active (they have no live state to
    /// answer a chip) and while bulk-selecting (they cannot be bulk-checked),
    /// narrowed by the same query as live tasks.
    private func projectedExternalRows(_ visible: [AgentSessionRecord]) -> [AgentSessionRecord] {
        let needle = store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return visible }
        return visible.filter {
            $0.title.lowercased().contains(needle) || $0.cwdPath.lowercased().contains(needle)
        }
    }

    private func matches(_ row: TaskRow, titles: [UUID: String], needle: String) -> Bool {
        SidebarListRules.matchesRow(
            filter: store.sidebarFilter,
            needle: needle,
            title: title(for: row, titles: titles),
            session: row.session
        )
    }

    private func isContextRow(_ row: TaskRow, titles: [UUID: String], needle: String) -> Bool {
        isNarrowing && !matches(row, titles: titles, needle: needle)
    }

    private func revealFlashRow(_ id: UUID?) {
        guard let id, let row = workspace.taskRows.first(where: { $0.id == id }) else { return }
        if let parentId = row.session.parentId {
            store.expandSidebarTask(parentId)
        }
        expandFoldIfHidden(sessionId: id)
    }

    private func expandFoldIfHidden(sessionId: UUID) {
        guard !isNarrowing else { return }
        let parentId = workspace.taskRows.first { $0.id == sessionId }?.session.parentId
        func targetIndex(in rows: [TaskRow]) -> Int? {
            rows.firstIndex(where: { $0.id == sessionId || $0.id == parentId })
        }
        var rows = mainRows
        var index = targetIndex(in: rows)
        if index == nil, !showsEarlierRecords {
            showsEarlierRecords = true
            rows = mainRows
            index = targetIndex(in: rows)
        }
        guard let index else { return }
        visibleLimit = max(visibleLimit, index + 1)
    }

    private func collapseEarlierTitle(_ window: SidebarTaskWindow) -> String {
        String.localizedStringWithFormat(
            String(localized: "Collapse earlier records · Only showing %@", bundle: .ygbxResources),
            window.inlineTitle
        )
    }

    private func revealHiddenActiveTask(_ id: UUID?) {
        guard let id else { return }
        expandFoldIfHidden(sessionId: id)
    }

    private struct TaskFamily {
        let row: TaskRow
        let kids: [TaskRow]
        let hasChildren: Bool
        /// Total direct children (ignoring collapse/filter), mirroring the
        /// folder head's "N tasks" count which counts everything it holds.
        let childCount: Int
    }

    private func taskFamily(
        _ row: TaskRow,
        children: [TaskRow],
        titles: [UUID: String],
        needle: String
    ) -> TaskFamily {
        let collapsed = store.sidebarCollapsedTaskIds.contains(row.id) && !isNarrowing
        let visible = isNarrowing ? children.filter { matches($0, titles: titles, needle: needle) } : children
        let manuallyOrdered = store.sidebarSortKey == .manual
            ? store.orderTasksManually(visible, in: workspace)
            : visible
        let kids = collapsed ? [] : SidebarListRules.sortTasks(manuallyOrdered, sort: store.sidebarSort)
        return TaskFamily(row: row, kids: kids, hasChildren: !children.isEmpty, childCount: children.count)
    }

    @ViewBuilder
    private func mainTask(
        _ row: TaskRow,
        kids: [TaskRow],
        hasChildren: Bool,
        childCount: Int,
        keyLabels: [UUID: String],
        focusId: UUID?,
        scheduleBundle: SidebarCircuitModel.ScheduleBundle,
        titles: [UUID: String],
        needle: String
    ) -> some View {
        let collapsed = store.sidebarCollapsedTaskIds.contains(row.id) && !isNarrowing
        let rowTitle = title(for: row, titles: titles)
        reorderableTaskRow(
            TaskRowView(
                row: row,
                title: rowTitle,
                depth: 0,
                hasChildren: hasChildren,
                kidsCount: childCount,
                isKidsCollapsed: collapsed,
                onToggleKids: { toggleKids(row.id) },
                workspace: workspace,
                store: store,
                isFlashing: flashingId == row.id,
                locatePulse: locatePulse,
                isContext: isContextRow(row, titles: titles, needle: needle),
                keyLabel: keyLabels[row.id],
                searchSelectionId: searchSelectionId,
                isFocus: row.id == focusId,
                fxPlan: scheduleBundle.schedule.plans[row.id],
                scheduleBeatMs: scheduleBundle.schedule.beatMs
            ),
            rowId: row.id,
            previewTitle: rowTitle
        )
        .id(row.id)
        if !kids.isEmpty && !collapsed {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(kids, id: \.id) { kid in
                    let kidTitle = title(for: kid, titles: titles)
                    reorderableTaskRow(
                        TaskRowView(
                            row: kid,
                            title: kidTitle,
                            depth: 1,
                            hasChildren: false,
                            isKidsCollapsed: false,
                            onToggleKids: {},
                            workspace: workspace,
                            store: store,
                            isFlashing: flashingId == kid.id,
                            locatePulse: locatePulse,
                            isContext: false,
                            keyLabel: keyLabels[kid.id],
                            searchSelectionId: searchSelectionId,
                            isFocus: kid.id == focusId,
                            fxPlan: scheduleBundle.schedule.plans[kid.id],
                            scheduleBeatMs: scheduleBundle.schedule.beatMs
                        ),
                        rowId: kid.id,
                        previewTitle: kidTitle
                    )
                    .id(kid.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Reorder namespace of this folder's task tree.
    private var taskReorderNamespace: String {
        SidebarReorderNamespace.tasks(workspace.id)
    }

    /// Wires one task row into the shared reorder component: whole-row drag
    /// source (compact preview + source dimming) and a drop target whose
    /// insertion line follows the pointer's half of the row. Disabled while
    /// bulk-selecting, where the row is a marquee start point instead.
    @ViewBuilder
    private func reorderableTaskRow<Content: View>(
        _ content: Content,
        rowId: UUID,
        previewTitle: String
    ) -> some View {
        let namespace = taskReorderNamespace
        let idString = rowId.uuidString
        if store.isBulkSelecting {
            content
        } else {
            content
                .reorderDragSource(namespace: namespace, id: idString) {
                    ReorderDragPreview(title: previewTitle, systemName: "checklist")
                }
                .reorderSourceDimming(namespace: namespace, id: idString)
                .reorderDropTarget(
                    namespace: namespace,
                    id: idString,
                    axis: .vertical,
                    accepts: { snapshot in
                        guard snapshot.namespace == namespace,
                              let movingId = UUID(uuidString: snapshot.id)
                        else { return false }
                        return store.canReorderSidebarTask(movingId, onto: rowId, in: workspace)
                    },
                    onDrop: { snapshot, edge in
                        guard let movingId = UUID(uuidString: snapshot.id) else { return false }
                        return withAnimation(.easeInOut(duration: 0.18)) {
                            store.moveSidebarTask(
                                movingId,
                                relativeTo: rowId,
                                placement: edge.placement,
                                in: workspace
                            )
                        }
                    }
                )
        }
    }

    /// Trailing "drop past the last task" catcher: appends to the end of the
    /// dragged task's sibling group (main tasks or the same parent's side tasks).
    private var taskEndDropZone: some View {
        let namespace = taskReorderNamespace
        return ReorderEndDropZone(
            namespace: namespace,
            accepts: { snapshot in
                guard snapshot.namespace == namespace,
                      let movingId = UUID(uuidString: snapshot.id)
                else { return false }
                return store.canMoveSidebarTaskToEnd(movingId, in: workspace)
            },
            onDrop: { snapshot in
                guard let movingId = UUID(uuidString: snapshot.id) else { return false }
                return withAnimation(.easeInOut(duration: 0.18)) {
                    store.moveSidebarTaskToEnd(movingId, in: workspace)
                }
            }
        )
    }

    private func toggleKids(_ id: UUID) {
        withAnimation(.easeOut(duration: 0.16)) {
            store.toggleSidebarTaskCollapsed(id)
        }
    }

    // MARK: - Row titles

    private func title(for row: TaskRow, titles: [UUID: String]) -> String {
        titles[row.id] ?? row.session.title
    }
}

// MARK: - Prototype `.more-btn`

private struct SidebarShowMoreRow: View {
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.sidebarMono(10, weight: .medium))
                .foregroundStyle(Color(nsColor: isHovered ? CircuitPalette.text : CircuitPalette.muted))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Color(nsColor: CircuitPalette.elev) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .hoverCursor(.pointingHand)
        .padding(.top, 4)
        .padding(.bottom, 1)
    }
}

/// Footer row that states the folder's cutoff and offers to fold earlier
/// records back in. Two visual halves: a quiet caption ("Showing only the
/// last 7 days") and a brighter action ("View earlier records (12) ›").
private struct SidebarEarlierRecordsRow: View {
    let window: SidebarTaskWindow
    let hiddenCount: Int
    let action: () -> Void

    @State private var isHovered = false

    private var cutoffLabel: String {
        String.localizedStringWithFormat(
            String(localized: "Showing only %@", bundle: .ygbxResources),
            window.inlineTitle
        )
    }

    private var actionLabel: String {
        String.localizedStringWithFormat(
            String(localized: "View earlier records (%d)", bundle: .ygbxResources),
            hiddenCount
        )
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(cutoffLabel)
                    .foregroundStyle(Color(nsColor: CircuitPalette.muted))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text(actionLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color(nsColor: isHovered ? CircuitPalette.text : CircuitPalette.wt))
            }
            .font(Theme.sidebarMono(10, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color(nsColor: CircuitPalette.elev) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .hoverCursor(.pointingHand)
        .help(String(localized: "Show all records, including earlier ones", bundle: .ygbxResources))
        .padding(.top, 2)
        .padding(.bottom, 1)
    }
}

// MARK: - Circuit task row

private struct TaskRowView: View {
    let row: TaskRow
    let title: String
    let depth: Int
    let hasChildren: Bool
    /// Number of direct side tasks; shown as a count chip like the folder head's task count.
    var kidsCount: Int = 0
    let isKidsCollapsed: Bool
    let onToggleKids: () -> Void
    @Bindable var workspace: Workspace
    let store: WorkspaceStore
    var isFlashing = false
    var locatePulse: Int = 0
    var isContext = false
    var keyLabel: String? = nil
    var searchSelectionId: UUID? = nil
    var isFocus = false
    var fxPlan: SidebarCircuitModel.SlotPlan? = nil
    var scheduleBeatMs: Double = 300

    private let readCoordinator = SidebarCircuitReadCoordinator.shared

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("sidebar.circuitStaticMotion") private var staticMotion = false

    @State private var isHovered = false
    @State private var rowTapSuppressedUntil: Date = .distantPast
    @State private var isContextMenuOpen = false
    @State private var isRenameOpen = false
    @State private var pendingRename = ""
    @State private var showsCommands = false
    @State private var titleWidths = SidebarTitleWidths()
    @State private var rowRect: CGRect = .zero

    private func suppressRowTap() {
        rowTapSuppressedUntil = Date().addingTimeInterval(0.25)
    }

    private var session: Session { row.session }
    private var activity: SessionActivityReadout { SessionActivityReadout(session: session) }
    private var hasUnread: Bool { session.unseenResultCount > 0 }
    private var circuitProfile: CircuitProfile? { SidebarCircuitModel.profile(for: session) }
    private var presentation: CircuitRowPresentation { SidebarCircuitModel.presentation(for: session, isFocus: isFocus) }

    /// Status-mark motion follows the same gates as the circuit effects: off for stationary rows,
    /// Reduce Motion / eco static mode, or when the user turned both particle and scan styles off.
    private var markAnimated: Bool {
        guard circuitProfile != nil, fxPlan != nil else { return false }
        guard !reduceMotion, !staticMotion else { return false }
        let settings = YgbxSettingsModel.shared
        return settings.particleStyle != .off || settings.scanStyle != .off
    }

    private var isNarrowing: Bool {
        !store.sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || store.sidebarFilter != .all
    }

    private var isSelected: Bool {
        guard !isNarrowing else { return false }
        // The center Files / Git tab view is its folder's turn to hold the
        // single highlight — task rows go quiet until a task click returns
        // to the terminal.
        guard store.centerFilesFolderId == nil else { return false }
        guard store.activeWorkspaceId == workspace.id else { return false }
        guard workspace.activePaneId == row.paneId else { return false }
        return workspace.root.pane(id: row.paneId)?.activeTabId == row.id
    }

    private var isSearchPick: Bool { isNarrowing && searchSelectionId == row.id }
    private var showsSelection: Bool { isSelected || isSearchPick }
    private var isBulkSelecting: Bool { store.isBulkSelecting }
    private var isBulkChecked: Bool { store.bulkSelection.contains(row.id) }

    private var leadingPad: CGFloat { SidebarCircuitModel.rowLeadingPad + CGFloat(depth) * 10 }
    private var iconXRel: CGFloat { leadingPad + SidebarCircuitModel.markSize / 2 }

    private var rowSurfaceNS: NSColor {
        if showsSelection { return Theme.taskSelectionStyle.fillNS }
        return CircuitPalette.rowSurface(
            profile: circuitProfile,
            isFocus: isFocus,
            isSelected: false,
            isHovered: isHovered
        )
    }

    private var titleFont: Font {
        .system(
            size: 13,
            weight: hasUnread && presentation.profile != nil ? .semibold
                : (showsSelection ? .medium : .regular)
        )
    }

    private var titleColor: Color {
        hasUnread ? Color(nsColor: CircuitPalette.text) : Color(nsColor: CircuitPalette.taskText)
    }

    private var showsKeyHint: Bool {
        keyLabel != nil && SidebarKeyHints.shared.isShowing && !isBulkSelecting
    }

    /// Worktree detail for this task: the workspace's own worktree, or a
    /// linked worktree the task's shell `cd`-ed into (git's own toplevel for
    /// the tab, confirmed on disk). A plain subdirectory of the project is
    /// NOT a worktree — the old `cwd != rootDirectory` check lit the glyph
    /// for every `cd src/`.
    private var worktreeDetail: SidebarWorktreeDetail? {
        store.worktreeDetail(for: session, in: workspace)
    }

    private var hasWorktreeMarker: Bool { worktreeDetail != nil }

    private var modelLineText: String {
        if let readout = session.modelReadout, !readout.model.isEmpty {
            return SidebarCircuitModel.shortModelName(readout.model)
        }
        return session.displayAgent.isShell
            ? String(localized: "Command line", bundle: .ygbxResources)
            : session.displayAgent.title
    }

    // MARK: Subviews (split to keep SwiftUI type-check fast)

    private var lineOne: some View {
        let pres = presentation
        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .background { SidebarTitleWidthProbe(title: title, font: titleFont) }
                    .onPreferenceChange(SidebarTitleWidthPreference.self) { widths in
                        if widths != titleWidths { titleWidths = widths }
                    }

                if session.isPinned && !isBulkSelecting {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(nsColor: CircuitPalette.muted).opacity(0.85))
                        .accessibilityHidden(true)
                }

                if hasChildren && !isBulkSelecting {
                    // Container grammar shared with the folder head (`.proj-head`):
                    // fold chevron always visible + a plain muted monospaced count.
                    // The chevron rotates with the same 0.16s ease as the folder's
                    // disclosure; keeping it visible when expanded marks the row as
                    // collapsible and stops a bare digit reading as title text.
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(nsColor: CircuitPalette.muted))
                        .rotationEffect(.degrees(isKidsCollapsed ? -90 : 0))
                        .accessibilityHidden(true)
                    Text(verbatim: "\(kidsCount)")
                        .font(Theme.sidebarMono(10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color(nsColor: CircuitPalette.muted).opacity(0.92))
                        .fixedSize()
                        .accessibilityLabel(kidsCountHelp)
                }

                if hasUnread && pres.profile != nil {
                    Circle()
                        .fill(CircuitPalette.color(for: pres.tone))
                        .frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(0)

            // `.task-time` — one fixed column at the trailing edge: the
            // 已运行 stopwatch for a live row, 结束多久 otherwise (idle rows
            // included: 刚刚 / 昨天 / 前天 / 3天前 / 12/5). Selection trades it
            // for the action cluster to the right of the row.
            if !(isSelected && !isBulkSelecting), !showsKeyHint {
                timeSlot
            }
        }
    }

    private var lineTwo: some View {
        HStack(spacing: 3) {
            if let detail = worktreeDetail {
                CircuitWorktreeSlot(hasWorktree: true)
                    .help(detail.tooltip())
            } else {
                CircuitWorktreeSlot(hasWorktree: false)
            }
            CircuitBrandSlot(template: session.displayAgent)
            Text(modelLineText)
                .font(Theme.sidebarMono(11))
                .foregroundStyle(Color(nsColor: CircuitPalette.muted))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)
            CircuitEffortLabel(effort: session.modelReadout?.effort)
                .padding(.leading, 1)
        }
        .frame(minHeight: 18)
    }

    /// One column, two states. Both are mono digits in a fixed 50pt frame so
    /// the right edge lines up down the whole list; a live run and a quiet row
    /// never change the column's geometry.
    @ViewBuilder
    private var timeSlot: some View {
        if activity.isRunning, let since = session.runningSince {
            RunningClock(since: since, size: 10.5)
                .frame(width: Theme.sidebarMetaColumnWidth, alignment: .trailing)
                .help(activity.label)
        } else {
            RelativeTimeLabel(
                date: SidebarListRules.endTime(of: session),
                width: Theme.sidebarMetaColumnWidth,
                size: 10.5
            )
            .help(timeHelp)
        }
    }

    /// Selected-row actions (pin / archive / delete), matching the prototype's right-side action cluster.
    private var rowActions: some View {
        HStack(spacing: 2) {
            HoverableIconButton(
                systemName: session.isPinned ? "pin.fill" : "pin",
                fontSize: 10.5,
                size: 22,
                help: session.isPinned ? "Unpin task" : "Pin task",
                action: {
                    suppressRowTap()
                    readCoordinator.settleOrder(projectId: workspace.id)
                    store.setPinned(!session.isPinned, for: session)
                },
                activeTint: session.isPinned ? Color(nsColor: CircuitPalette.violet) : nil
            )
            if store.canArchiveTask(session, in: workspace) {
                HoverableIconButton(
                    systemName: "archivebox",
                    fontSize: 10.5,
                    size: 22,
                    help: "Archive task",
                    action: {
                        suppressRowTap()
                        store.archiveTask(session, in: workspace)
                    }
                )
            }
            HoverableIconButton(
                systemName: "trash",
                fontSize: 10.5,
                size: 22,
                help: "Delete record",
                action: {
                    suppressRowTap()
                    requestDeleteRecord()
                }
            )
        }
        .fixedSize()
    }

    private var rowBackdrop: some View {
        let pres = presentation
        let strokeColor: Color = showsSelection
            ? Theme.sidebarSelectedCardStroke
            : (isHovered
                ? Color(nsColor: CircuitPalette.text).opacity(0.13)
                : Color(nsColor: CircuitPalette.taskLine))
        let strokeWidth: CGFloat = showsSelection ? 2 : 1
        let shadows = showsSelection ? CircuitPalette.taskShadowSel : CircuitPalette.taskShadow
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: rowSurfaceNS))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(strokeColor, lineWidth: strokeWidth)
                )
                .modifier(CircuitShadowStack(specs: shadows))
            if isBulkChecked {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.taskSelectionStyle.fill.opacity(0.45))
            }
            SidebarCircuitRowFXView(
                profile: pres.profile,
                isFocus: pres.isFocus,
                isHovered: isHovered,
                plan: fxPlan,
                animated: !reduceMotion && !staticMotion,
                light: colorScheme == .light,
                style: YgbxSettingsModel.shared.scanStyle,
                xIconRel: iconXRel
            )
            .allowsHitTesting(false)

            if showsSelection {
                // Selection owns the leading rail: a status hue here would
                // compete with the "you are here" signal on attention/fail rows.
                UnevenRoundedRectangle(
                    topLeadingRadius: 0, bottomLeadingRadius: 0,
                    bottomTrailingRadius: 3, topTrailingRadius: 3
                )
                .fill(Theme.sidebarSelectionAccent)
                .frame(width: 3.5)
                .padding(.vertical, 4)
                .allowsHitTesting(false)
            } else if pres.accentBarWidth > 0 {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0, bottomLeadingRadius: 0,
                    bottomTrailingRadius: 3, topTrailingRadius: 3
                )
                .fill(CircuitPalette.color(for: pres.tone))
                .frame(width: pres.accentBarWidth)
                .padding(.vertical, pres.isFocus ? 5 : 9)
                .allowsHitTesting(false)
            }
        }
    }

    private var circuitFrameReport: some View {
        let profile = circuitProfile
        let focus = presentation.isFocus
        return GeometryReader { proxy in
            Color.clear.preference(
                key: CircuitRowFramePreference.self,
                value: [
                    row.id: CircuitRowFrame(
                        id: row.id,
                        // Quantize to the whole-point grid: SwiftUI re-reports the frame on every
                        // body pass (hover, clock tick, sibling state), and sub-pixel layout
                        // jitter would change the mote FlightKey each pass → removeAllAnimations
                        // + rebuild → the stream never completes a flight and reads as intermittent.
                        rect: SidebarCircuitModel.quantized(proxy.frame(in: .named(CircuitRowSpace.name))),
                        profile: profile,
                        isFocus: focus,
                        isHovered: isHovered,
                        iconXRel: iconXRel
                    )
                ]
            )
        }
    }

    private var bulkFrameReport: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: BulkRowFramePreference.self,
                value: [row.id: proxy.frame(in: .named(BulkListSpace.name))]
            )
        }
    }

    private var titleHintAnchorReport: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: SidebarTitleAnchorPreference.self,
                value: proxy.frame(in: .named(SidebarTitleHintSpace.name))
            )
        }
    }

    private func updateTitleHint(hovering: Bool) {
        guard hovering,
              !isBulkSelecting,
              !isContextMenuOpen,
              !isRenameOpen,
              !SidebarKeyHints.shared.isShowing,
              titleWidths.isTruncated,
              rowRect != .zero
        else {
            SidebarTitleHint.shared.hide(owner: row.id)
            return
        }
        SidebarTitleHint.shared.schedule(
            SidebarTitleHintContent(owner: row.id, title: singleLine(title), meta: titleHintMeta),
            anchor: rowRect
        )
    }

    private var titleHintMeta: String {
        [workspace.title, session.displayAgent.title, session.modelReadout?.text ?? "", activity.label]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    var body: some View {
        let surface = Color(nsColor: rowSurfaceNS)
        HStack(alignment: .center, spacing: 8) {
            CircuitMarkView(
                presentation: presentation,
                rowSurface: surface,
                fxPlan: fxPlan,
                beatMs: scheduleBeatMs,
                isHovered: isHovered,
                animated: markAnimated,
                light: colorScheme == .light
            )
            // The mark is the row's only status affordance now; hovering it spells the state out.
            .overlay {
                Color.clear
                    .contentShape(Circle())
                    .help(presentation.stateText)
            }
            VStack(alignment: .leading, spacing: 2) {
                lineOne
                lineTwo
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isBulkSelecting {
                // Reserved-width `≡` hint: the whole row is a drag source,
                // but nothing used to signal that.
                ReorderGrip(visible: isHovered && !isSelected)
            }
            if isSelected && !isBulkSelecting {
                rowActions
            }
        }
        .padding(.leading, leadingPad)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background { rowBackdrop }
        .background { if isBulkSelecting { bulkFrameReport } }
        .background { titleHintAnchorReport }
        .onPreferenceChange(SidebarTitleAnchorPreference.self) { rect in
            if rect != rowRect { rowRect = rect }
            SidebarTitleHint.shared.follow(owner: row.id, anchor: rect)
        }
        .background { circuitFrameReport }
        // ⌘N key hint chip (native shortcut affordance kept).
        .overlay(alignment: .trailing) {
            if showsKeyHint, let keyLabel {
                SidebarKeyHintChip(text: keyLabel)
                    .padding(.trailing, 5)
            }
        }
        // Bulk selection box on leading edge while gathering (native mode kept).
        .overlay(alignment: .leading) {
            if isBulkSelecting {
                BulkCheckBox(
                    isChecked: isBulkChecked,
                    help: isBulkChecked
                        ? String(localized: "Deselect", bundle: .ygbxResources)
                        : String(localized: "Select this task", bundle: .ygbxResources),
                    action: {
                        suppressRowTap()
                        store.toggleBulkSelection(row.id)
                    }
                )
                .padding(.leading, 4)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(surface).padding(-3))
            }
        }
        // Locate highlight pulse (`⌘L` / 回到当前任务).
        .locateHighlight(active: isFlashing, pulse: locatePulse, cornerRadius: 8)
        .activityFlash(signature: activity.signature, tint: activity.tint, cornerRadius: 8)
        .opacity(isContext ? 0.62 : 1)
        // Status flips (approval → running → quiet) repaint the card fill,
        // stroke and mark colour. Cross-fade them so a state change reads as a
        // transition instead of a hard colour snap.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: presentation)
        .contentShape(Rectangle())
        .onTapGesture {
            guard Date() >= rowTapSuppressedUntil else { return }
            SidebarFocus.shared.sidebarTookFocus()
            store.selectSidebarSearchRow(row.id)
            if isBulkSelecting {
                store.toggleBulkSelection(
                    row.id,
                    extending: NSEvent.modifierFlags.contains(.shift)
                )
                return
            }
            // Prototype click: open immediately, mark read after 2s actively watched.
            readCoordinator.selectTask(session, in: workspace, store: store)
            if hasChildren, !isNarrowing {
                onToggleKids()
            }
        }
        .onHover { hovering in
            isHovered = hovering
            updateTitleHint(hovering: hovering)
        }
        .hoverCursor(.pointingHand)
        .onChange(of: title) { _, _ in
            if isHovered { updateTitleHint(hovering: true) }
        }
        .overlay {
            if !isBulkSelecting {
                RightClickCatcher { _ in isContextMenuOpen = true }
            }
        }
        .popover(isPresented: $isContextMenuOpen, arrowEdge: .trailing) {
            if showsCommands { commandsMenu } else { contextMenu }
        }
        .onChange(of: isContextMenuOpen) { _, open in
            if !open { showsCommands = false }
        }
        .popover(isPresented: $isRenameOpen, arrowEdge: .trailing) {
            YgbxRenameField(
                placeholder: String(localized: "Task name", bundle: .ygbxResources),
                text: $pendingRename
            ) {
                store.renameTab(row.session, to: pendingRename)
                isRenameOpen = false
            }
        }
        .help(tooltip)
    }

    // MARK: - Saved commands & context menu (native features preserved)

    private var quickCommands: [SavedCommand] {
        let store = SavedCommandStore.shared
        return Array(
            store.ordered(
                store.visible(
                    projectPath: workspace.rootDirectory.path,
                    cwd: row.session.currentDirectory.path
                )
            ).prefix(5)
        )
    }

    private var commandsMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showsCommands = false
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: "‹")
                    Text(String(localized: "Back", bundle: .ygbxResources))
                    Spacer(minLength: 0)
                }
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)

            YgbxMenuDivider()

            if quickCommands.isEmpty {
                Text(String(localized: "No saved commands yet.", bundle: .ygbxResources))
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                ForEach(quickCommands) { command in
                    SavedCommandMenuRow(command: command) {
                        isContextMenuOpen = false
                        insertSavedCommand(command)
                    }
                }
            }

            YgbxMenuDivider()
            YgbxMenuRow(
                title: "View All…",
                shortcut: ShortcutAction.savedCommands.currentHint
            ) {
                isContextMenuOpen = false
                NSApp.sendAction(#selector(AppDelegate.handleShowSavedCommands), to: nil, from: nil)
            }
            YgbxMenuRow(title: "Manage Saved Commands…") {
                isContextMenuOpen = false
                NSApp.sendAction(#selector(AppDelegate.handleManageSavedCommands), to: nil, from: nil)
            }
        }
        .padding(Theme.space1)
        .frame(minWidth: 272)
        .background(Theme.chromeBackground)
    }

    private func saveCurrentCommand() {
        guard let command = row.session.saveableCommand else { return }
        let projectPath = workspace.rootDirectory.path
        let projectTitle = workspace.title
        DispatchQueue.main.async {
            SavedCommandSheetPresenter.presentSave(
                command: command,
                projectPath: projectPath,
                projectTitle: projectTitle
            )
        }
    }

    private func insertSavedCommand(_ command: SavedCommand) {
        let (session, isFreshTab) = CommandInsert.placementTarget(
            for: command, session: row.session, workspace: workspace, store: store
        )
        let prefix = isFreshTab ? nil : CommandInsert.directoryPrefix(
            for: command, on: session, workspace: workspace
        )
        if command.needsFillSheet {
            DispatchQueue.main.async {
                SavedCommandSheetPresenter.presentVariables(command: command, projectTitle: workspace.title) { filled, values in
                    guard CommandInsert.deliver(
                        CommandInsert.preparedText(filled, prefix: prefix),
                        values: values, on: session, queueIfNotReady: isFreshTab
                    ) else {
                        NSSound.beep()
                        return
                    }
                    SavedCommandStore.shared.noteUse(id: command.id)
                }
            }
            return
        }
        guard CommandInsert.fill(
            CommandInsert.preparedText(command.command, prefix: prefix),
            on: session, allowingAgentForeground: true, queueIfNotReady: isFreshTab
        ) else {
            NSSound.beep()
            return
        }
        SavedCommandStore.shared.noteUse(id: command.id)
    }

    private var contextMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            YgbxMenuRow(
                title: row.session.isPinned ? "Unpin task" : "Pin task",
                systemName: row.session.isPinned ? "pin.slash" : "pin"
            ) {
                isContextMenuOpen = false
                readCoordinator.settleOrder(projectId: workspace.id)
                store.setPinned(!row.session.isPinned, for: row.session)
            }
            YgbxMenuRow(title: "Rename task…", systemName: "pencil") {
                isContextMenuOpen = false
                beginRename()
            }
            YgbxMenuRow(title: "New side task in a split", shortcut: ShortcutAction.splitRight.currentHint, systemName: "rectangle.split.2x1") {
                isContextMenuOpen = false
                store.addSideTask(to: row.session, in: workspace)
            }
            if hasChildren {
                YgbxMenuRow(
                    title: isKidsCollapsed ? "Expand side tasks" : "Collapse side tasks",
                    systemName: isKidsCollapsed ? "chevron.down" : "chevron.right"
                ) {
                    isContextMenuOpen = false
                    onToggleKids()
                }
            }
            if let command = row.session.saveableCommand {
                ReplayCommandMenuRow(command: command) {
                    isContextMenuOpen = false
                    ConfirmReplayCommand.replay(command: command, on: row.session)
                }
            }
            let quick = quickCommands
            YgbxMenuRow(
                title: quick.isEmpty
                    ? String(localized: "Saved Commands (none yet)", bundle: .ygbxResources)
                    : String.localizedStringWithFormat(
                        String(localized: "Saved Commands %d ›", bundle: .ygbxResources),
                        quick.count
                    ),
                localizesTitle: false,
                isDisabled: quick.isEmpty,
                systemName: "terminal"
            ) {
                showsCommands = true
            }
            YgbxMenuRow(
                title: "Save as Saved Command…",
                isDisabled: row.session.saveableCommand == nil,
                systemName: "bookmark"
            ) {
                isContextMenuOpen = false
                saveCurrentCommand()
            }
            if store.canArchiveTask(row.session, in: workspace) {
                YgbxMenuRow(title: "Archive task", systemName: "archivebox") {
                    isContextMenuOpen = false
                    store.archiveTask(row.session, in: workspace)
                }
            }
            YgbxMenuRow(title: "Delete record", titleColor: Theme.activityFailure, systemName: "trash") {
                isContextMenuOpen = false
                requestDeleteRecord()
            }
        }
        .padding(Theme.space1)
        .frame(minWidth: 280)
        .background(Theme.chromeBackground)
    }

    private func requestDeleteRecord() {
        if !session.hasMeaningfulActivity {
            store.deleteTaskRecord(session, in: workspace)
            return
        }
        var reasons = [String(
            localized: "The task closes now and is not archived — this cannot be undone.",
            bundle: .ygbxResources
        )]
        if session.engine.needsConfirmQuit {
            reasons.append(String(localized: "Running processes are terminated too.", bundle: .ygbxResources))
        }
        if store.isLastLiveTask(session, in: workspace) {
            reasons.append(String.localizedStringWithFormat(
                String(localized: "This is the last task in “%@”; the folder stays, empty.", bundle: .ygbxResources),
                workspace.title
            ))
        }
        ConfirmDeleteRecord.request(title: title, reasons: reasons) { [weak store, weak workspace, weak session] in
            guard let store, let workspace, let session else { return }
            store.deleteTaskRecord(session, in: workspace)
        }
    }

    private func beginRename() {
        guard !isRenameOpen else { return }
        pendingRename = row.session.customTitle ?? title
        isRenameOpen = true
    }

    private var timeHelp: String {
        if let ended = session.lastTurnEndedAt {
            return String.localizedStringWithFormat(
                String(localized: "Ended %@", bundle: .ygbxResources),
                SidebarListRules.fullTime(ended)
            )
        }
        return String.localizedStringWithFormat(
            String(localized: "Last active %@", bundle: .ygbxResources),
            SidebarListRules.fullTime(session.lastActivityAt)
        )
    }

    private var kidsCountHelp: String {
        String.localizedStringWithFormat(
            String(localized: "%d side tasks", bundle: .ygbxResources),
            kidsCount
        )
    }

    private var tooltip: String {
        var lines = [singleLine(title)]
        lines.append(presentation.stateText)
        if activity.isRunning {
            let format = activity.isServing
                ? String(localized: "Resident for %@", bundle: .ygbxResources)
                : String(localized: "Running for %@", bundle: .ygbxResources)
            lines.append(String.localizedStringWithFormat(
                format,
                SidebarListRules.elapsedClock(since: session.runningSince) ?? "—"
            ))
        } else {
            lines.append(timeHelp)
        }
        if session.unseenResultCount > 0 {
            lines.append(
                session.unseenResultCount == 1
                    ? String(localized: "1 result to review", bundle: .ygbxResources)
                    : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources),
                        session.unseenResultCount
                    )
            )
        }
        if session.isPinned {
            lines.append(String(localized: "Pinned", bundle: .ygbxResources))
        }
        if let kind = session.kind {
            lines.append(kind == .review
                ? String(localized: "Review task", bundle: .ygbxResources)
                : String(localized: "Side task", bundle: .ygbxResources))
        }
        if hasChildren {
            lines.append(kidsCountHelp)
        }
        lines.append(session.displayAgent.title)
        if let readout = session.modelReadout {
            lines.append(readout.text)
        }
        lines.append(session.currentDirectory.path)
        return lines.joined(separator: "\n")
    }
}
