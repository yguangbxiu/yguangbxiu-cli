import CryptoKit
import Foundation

/// Projects DSH history conversations into the sidebar task tree as external
/// rows (mixed directly under the owning project): conversations of a project
/// that are neither open in a tab nor archived in the app show up like tasks;
/// clicking one resumes it into a real tab, archiving one records an app-side
/// `ArchivedTask`. The DSH store itself stays read-only — archiving never
/// touches `~/.dsh/sessions`, so DSH's own `/resume` keeps seeing everything.
@MainActor
extension WorkspaceStore {
    /// Conversations the sidebar shows as external rows for `workspace`:
    /// DSH history sessions whose cwd lies inside the project, minus those
    /// already open in a tab (this window or a peer) and those archived in the
    /// app. `records` is injectable for tests; views pass the shared scan
    /// (default argument) so observation of `AgentSessionHistory.shared`
    /// drives re-renders.
    func externalDshConversations(
        in workspace: Workspace,
        records: [AgentSessionRecord]? = nil
    ) -> [AgentSessionRecord] {
        let source = records ?? AgentSessionHistory.shared.records
        let roots = DshSidebarProjection.workspaceRootPaths(workspace)
        let open = openDshConversationIds()
        let archived = archivedDshConversationIds(in: workspace)
        return source.filter { record in
            record.agentId == AgentTemplate.dshTuiHistoryID
                && roots.contains { pathIsInside(record.cwdPath, root: $0) }
                && !open.contains(record.conversationId)
                && !archived.contains(record.conversationId)
        }
    }

    /// Conversation ids currently driven by a live DSH tab in this window or
    /// a peer window (archived tabs are no longer in any pane).
    func openDshConversationIds() -> Set<String> {
        var ids = Set<String>()
        var stores: [WorkspaceStore] = [self]
        stores.append(contentsOf: peerStores().filter { $0 !== self })
        for store in stores {
            for workspace in store.workspaces {
                for pane in workspace.root.allPanes {
                    for session in pane.tabs
                    where session.archivedAt == nil && session.agent.launchesDshTui {
                        for id in [session.conversationId, session.resumedConversationId] {
                            if let id, !id.isEmpty { ids.insert(id) }
                        }
                    }
                }
            }
        }
        return ids
    }

    /// Conversation ids already archived for this project — live archive
    /// records plus closed-folder records for the same folder path. Any agent
    /// is accepted: archiving a live DSH tab stores the user's custom agent id
    /// (not the `dsh-tui` roster id), and the conversation id is the stable key.
    func archivedDshConversationIds(in workspace: Workspace) -> Set<String> {
        var ids = Set<String>()
        func collect(_ tasks: [ArchivedTask]) {
            for task in tasks {
                if let id = task.conversationId, !id.isEmpty { ids.insert(id) }
            }
        }
        collect(workspace.archivedTasks)
        let path = canonicalDiskPath(workspace.rootDirectory).path
        for archive in closedWorkspaceArchives
        where canonicalDiskPath(URL(fileURLWithPath: archive.workingDirectoryPath)).path == path {
            collect(archive.tasks)
        }
        return ids
    }

    /// Archive an external DSH conversation into the app's own archive list.
    /// Writes only app state (`workspace.archivedTasks`); the DSH log stays
    /// untouched. Idempotent per conversation — a second archive of the same
    /// conversation returns the existing record instead of stacking duplicates.
    @discardableResult
    func archiveExternalDshConversation(
        _ record: AgentSessionRecord,
        in workspace: Workspace,
        now: Date = Date()
    ) -> ArchivedTask {
        if let existing = workspace.archivedTasks.first(where: {
            $0.agentId == AgentTemplate.dshTuiHistoryID && $0.conversationId == record.conversationId
        }) {
            return existing
        }
        let task = ArchivedTask(
            id: DshSidebarProjection.stableArchiveID(
                agentId: record.agentId, conversationId: record.conversationId
            ),
            agentId: record.agentId,
            conversationId: record.conversationId,
            currentDirectoryPath: record.cwd.path,
            title: record.title.isEmpty ? nil : record.title,
            hasMeaningfulActivity: true,
            archivedAt: now
        )
        workspace.archivedTasks.append(task)
        scheduleSave()
        return task
    }
}

/// Pure helpers behind the sidebar projection — no store state.
enum DshSidebarProjection {
    /// Paths a DSH session's cwd may carry for `workspace`: the git work tree
    /// root (same scope the History pane filters by) plus the folder's own
    /// path spelling, in physical and `/private` forms.
    @MainActor
    static func workspaceRootPaths(_ workspace: Workspace) -> [String] {
        let physical = canonicalDiskPath(workspace.rootDirectory)
        let root = (GitWatcher.worktreeRoot(near: physical) ?? physical).standardizedFileURL.path
        var paths = [root]
        func add(_ path: String) {
            if !paths.contains(where: { pathIsInside(path, root: $0) }) { paths.append(path) }
        }
        add(physical.path)
        for path in paths {
            if let kernel = privateSpelling(of: path) { add(kernel) }
        }
        return paths
    }

    /// Does any DSH history record of `workspace` match the sidebar search?
    /// Keeps a folder row visible while narrowing when only a projected
    /// conversation matches the query. `records` is injectable for tests.
    @MainActor
    static func matchesExternalConversation(
        workspace: Workspace,
        query: String,
        records: [AgentSessionRecord]? = nil
    ) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return false }
        let roots = workspaceRootPaths(workspace)
        let source = records ?? AgentSessionHistory.shared.records
        return source.contains { record in
            record.agentId == AgentTemplate.dshTuiHistoryID
                && roots.contains { pathIsInside(record.cwdPath, root: $0) }
                && (record.title.lowercased().contains(needle)
                    || record.cwdPath.lowercased().contains(needle))
        }
    }

    /// Apply the sidebar's task time window to projected conversations, the
    /// same way `SidebarListRules.timeWindowFold` applies it to live tasks: a
    /// conversation whose last activity is older than the cutoff is folded
    /// behind "查看更早的记录" (counted in `earlierCount`) until the caller
    /// lifts the window, and the order of `records` is preserved.
    static func windowPartition(
        _ records: [AgentSessionRecord],
        window: SidebarTaskWindow,
        revealEarlier: Bool,
        now: Date = Date()
    ) -> (visible: [AgentSessionRecord], earlierCount: Int) {
        var recent: [AgentSessionRecord] = []
        var earlier = 0
        recent.reserveCapacity(records.count)
        for record in records {
            if window.includes(date: record.lastActivity, now: now) {
                recent.append(record)
            } else {
                earlier += 1
            }
        }
        return (revealEarlier ? records : recent, earlier)
    }

    /// Stable UUID for an archived external conversation: a UUID-shaped id is
    /// used as-is (`session-<uuid>` unwrapped), anything else hashes into a
    /// deterministic v5-style UUID so repeated archives map to one record.
    static func stableArchiveID(agentId: String, conversationId: String) -> UUID {
        if let uuid = UUID(uuidString: conversationId) { return uuid }
        if conversationId.hasPrefix("session-"),
           let uuid = UUID(uuidString: String(conversationId.dropFirst("session-".count))) {
            return uuid
        }
        var bytes = Array(SHA256.hash(data: Data("\(agentId):\(conversationId)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let tuple: uuid_t = (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: tuple)
    }
}
