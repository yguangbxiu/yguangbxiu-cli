import Foundation

/// Read-only derived view of the sidebar list state (S-5 阶段 1 / S-6).
///
/// Captures the filter + normalized query once and answers the derived
/// questions — which task ids the current filter would list
/// (`selectableIds(in:)`) and a folder's head stats (`headStats(for:)`) —
/// without re-reading the store per call. Fresh per use: build it where you
/// are about to ask, not across a suspension point.
@MainActor
struct SidebarSnapshot {
    let filter: SidebarTaskFilter
    /// Query trimmed + lowercased once, matching `SidebarListRules.matchesRow(query:)`.
    let needle: String
    /// Query trimmed (original case) — for rules that fold case themselves.
    let query: String
    /// Which sidebar dimension is showing (项目 / 会话).
    let viewDimension: SidebarViewDimension
    /// The folders as captured when the snapshot was built.
    let workspaces: [Workspace]

    init(store: WorkspaceStore) {
        self.init(
            filter: store.sidebarFilter,
            query: store.sidebarQuery,
            viewDimension: store.sidebarViewDimension,
            workspaces: store.workspaces
        )
    }

    init(
        filter: SidebarTaskFilter,
        query: String,
        viewDimension: SidebarViewDimension = .project,
        workspaces: [Workspace] = []
    ) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filter = filter
        self.query = trimmed
        self.needle = trimmed.lowercased()
        self.viewDimension = viewDimension
        self.workspaces = workspaces
    }

    /// Same answer as `WorkspaceStore.isSidebarNarrowing`.
    var isNarrowing: Bool { !needle.isEmpty || filter != .all }

    /// Live counts for the two status chips that report work in flight —
    /// 运行中 and 待处理. `scopedFolderId` is `store.sidebarSearchScope.folderId`:
    /// in folder scope the chips must count only that folder, or a filter tap
    /// lands on an empty list while the chip still reports work elsewhere.
    func filterCounts(scopedFolderId: UUID?) -> [SidebarTaskFilter: Int] {
        var counts: [SidebarTaskFilter: Int] = [:]
        for workspace in workspaces {
            if let scopedFolderId, workspace.id != scopedFolderId { continue }
            for row in workspace.taskRows {
                counts[SidebarListRules.filterState(of: row.session), default: 0] += 1
            }
        }
        return counts
    }

    /// One folder's rows that the current filter + query would list, in tree
    /// order. Rows and titles are computed once for the whole pass.
    func selectableIds(in workspace: Workspace) -> [UUID] {
        let rows = workspace.taskRows
        let titles = TaskTitles.titles(for: rows, in: workspace)
        var out: [UUID] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            let title = titles[row.id] ?? row.session.title
            if SidebarListRules.matchesRow(
                filter: filter,
                needle: needle,
                title: title,
                session: row.session
            ) {
                out.append(row.id)
            }
        }
        return out
    }

    /// Every folder's selectable ids, in folder order.
    func selectableIds(in workspaces: [Workspace]) -> [UUID] {
        var out: [UUID] = []
        for workspace in workspaces {
            out.append(contentsOf: selectableIds(in: workspace))
        }
        return out
    }

    /// The folder head's readout — one tree walk (P2-2's `sidebarHeadStats`).
    func headStats(for workspace: Workspace) -> Workspace.SidebarHeadStats {
        workspace.sidebarHeadStats
    }
}
