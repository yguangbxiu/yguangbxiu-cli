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

    init(store: WorkspaceStore) {
        self.init(filter: store.sidebarFilter, query: store.sidebarQuery)
    }

    init(filter: SidebarTaskFilter, query: String) {
        self.filter = filter
        self.needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
