import Foundation

/// What a side task exists for. Main tasks carry no kind — the absence of a
/// parent is what makes them the owner of a page. Persisted as a raw string
/// (`PersistedTab.kind`) so a state.json written by a build that knows more
/// kinds still decodes instead of failing the whole restore.
enum TaskKind: String, Codable, Sendable, CaseIterable {
    /// A block split out of a main task to work in parallel.
    case side
    /// A block split out to review what the main task did.
    case review

    /// Compact marker drawn in the pane header and the sidebar row. One
    /// character by contract: the badge is 13pt tall beside a 27pt header, so
    /// the translation has to stay a single letter (侧 / 审 in Chinese, S / R
    /// in English) rather than spell the word out.
    var badge: String {
        switch self {
        case .side: return String(localized: "S", bundle: .ygbxResources)
        case .review: return String(localized: "R", bundle: .ygbxResources)
        }
    }
}

/// One row of the sidebar's 项目 → 任务 → 侧边任务 tree. Rows are the single
/// description of "what is in this project" for both the sidebar and the
/// pane header — the middle area renders one block per row, so a row and a
/// block can never disagree about what exists.
///
/// Identity is a stored `id` (not `Identifiable`): `Session.id` is main-actor
/// isolated, and conforming a main-actor struct to a non-isolated protocol
/// would let `id` be read off the actor.
@MainActor
struct TaskRow {
    let session: Session
    /// The pane that holds `session` right now — the block this row selects,
    /// focuses, or archives. Captured per row because a session can move
    /// between panes and the tree is rebuilt on every render.
    let paneId: UUID
    /// `true` for a side task (one level only, nested under its main task).
    let isSide: Bool
    /// The session's id, captured at construction for `ForEach` identity.
    let id: UUID

    init(session: Session, paneId: UUID, isSide: Bool) {
        self.session = session
        self.paneId = paneId
        self.isSide = isSide
        self.id = session.id
    }
}

/// A task whose PTY is gone but whose conversation is worth keeping. Lives on
/// the workspace rather than in the pane tree: archiving collapses the block,
/// and a collapsed block has no tab to carry the record. Restoring replays it
/// through the same `--resume` path as the History pane.
struct ArchivedTask: Identifiable, Equatable, Codable {
    /// The archived session's id. Reused as the id of the restored session so
    /// anything that referred to the task (a reminder, a deep link) still
    /// lands on it.
    let id: UUID
    var agentId: String
    var conversationId: String?
    var currentDirectoryPath: String
    /// Title captured at archive time — the live title tracks the cwd, which
    /// will have moved on by the time the row is restored.
    var title: String?
    var parentId: UUID?
    var kind: TaskKind?
    /// True when the record was minted from a task with real content. Legacy
    /// records (pre-rule) have nil and are dropped on load unless they carry a
    /// resumable agent conversation.
    var hasMeaningfulActivity: Bool?
    var archivedAt: Date

    @MainActor
    init(_ session: Session, title: String? = nil, now: Date = Date()) {
        self.id = session.id
        self.agentId = session.agent.id
        self.conversationId = session.conversationId
        self.currentDirectoryPath = session.currentDirectory.path
        self.title = title ?? session.customTitle ?? session.title
        self.parentId = session.parentId
        self.kind = session.kind
        self.hasMeaningfulActivity = session.hasMeaningfulActivity ? true : nil
        self.archivedAt = now
    }

    init(
        id: UUID,
        agentId: String,
        conversationId: String? = nil,
        currentDirectoryPath: String,
        title: String? = nil,
        parentId: UUID? = nil,
        kind: TaskKind? = nil,
        hasMeaningfulActivity: Bool? = nil,
        archivedAt: Date
    ) {
        self.id = id
        self.agentId = agentId
        self.conversationId = conversationId
        self.currentDirectoryPath = currentDirectoryPath
        self.title = title
        self.parentId = parentId
        self.kind = kind
        self.hasMeaningfulActivity = hasMeaningfulActivity
        self.archivedAt = archivedAt
    }
}

extension ArchivedTask {
    /// Row/detail title: the title captured at archive time, or the folder
    /// name when the record predates titles (or carries an empty one). The
    /// sidebar row and the detail popover share this so they can never
    /// disagree about what a record is called.
    var displayTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        let folder = (currentDirectoryPath as NSString).lastPathComponent
        return folder.isEmpty ? currentDirectoryPath : folder
    }
}

@MainActor
extension ArchivedTask {
    /// The agent this record resumes as. `restoreArchivedTask` uses the same
    /// lookup, so the glyph shown on an archive row cannot disagree with the
    /// conversation that actually comes back. DSH records resolve through
    /// `historyTemplate(for:)` — the user's own DSH TUI custom agent, or the
    /// shipped `dsh-tui` fallback for external conversations archived from the
    /// sidebar. An unknown id (a custom agent since removed from Settings)
    /// falls back to Terminal — the same rule restore already uses.
    var agent: AgentTemplate {
        if let builtin = AgentTemplate.builtin(id: agentId) { return builtin }
        if agentId == AgentTemplate.dshTuiHistoryID {
            return AgentTemplate.historyTemplate(for: agentId) ?? .terminal
        }
        return AgentTemplate.all.first { $0.id == agentId } ?? .terminal
    }
}

extension Workspace {
    /// Every live (non-archived) session in the split tree, in the order the
    /// blocks appear on screen. DFS order is display order: `splitPane` keeps
    /// the source block as the first child, so reading panes left-to-right /
    /// top-to-bottom matches the tree walk.
    var liveTaskRows: [TaskRow] {
        var rows: [TaskRow] = []
        for pane in root.allPanes {
            for session in pane.tabs where session.archivedAt == nil {
                rows.append(TaskRow(
                    session: session,
                    paneId: pane.id,
                    isSide: session.parentId != nil
                ))
            }
        }
        return rows
    }

    /// The sidebar's flat, display-ordered row list: every main task followed
    /// immediately by its own side tasks (one level — a side task never
    /// parents another). A side task whose main task is gone is promoted to
    /// main rather than dropped, so a stranded row can't vanish from the UI
    /// while its block is still on screen.
    ///
    /// Pinned rows lead their own sibling list — pinned mains before unpinned
    /// mains, pinned side tasks before unpinned side tasks — matching the
    /// prototype's `sortTasks` (`.task-row.pinned`). The partition is stable,
    /// so the manual order still decides within each bucket and unpinning a
    /// row returns it exactly where it was.
    var taskRows: [TaskRow] {
        let rows = liveTaskRows
        // Single pass: bucket sides under their parent (or into the orphan
        // tail when the parent is not a live main row). The old shape
        // re-filtered the whole list for every main row — O(n²) per call,
        // and the sidebar calls this once per row.
        var mains: [TaskRow] = []
        var mainIds = Set<UUID>()
        mainIds.reserveCapacity(rows.count)
        for row in rows where !row.isSide {
            mains.append(row)
            mainIds.insert(row.id)
        }
        var sidesByParent: [UUID: [TaskRow]] = [:]
        var orphans: [TaskRow] = []
        for row in rows {
            guard let parentId = row.session.parentId else { continue }
            if mainIds.contains(parentId) {
                sidesByParent[parentId, default: []].append(row)
            } else {
                orphans.append(row)
            }
        }
        var out: [TaskRow] = []
        out.reserveCapacity(rows.count)
        for row in pinnedFirst(mains) {
            out.append(row)
            if let sides = sidesByParent[row.id] {
                out.append(contentsOf: pinnedFirst(sides))
            }
        }
        out.append(contentsOf: pinnedFirst(orphans))
        return out
    }

    /// Stable partition: pinned rows first, everything else in its original
    /// relative order.
    private func pinnedFirst(_ rows: [TaskRow]) -> [TaskRow] {
        rows.filter { $0.session.isPinned } + rows.filter { !$0.session.isPinned }
    }

    /// The live row for a session, or nil when the session isn't in this
    /// workspace (or is archived).
    func taskRow(for sessionId: UUID) -> TaskRow? {
        taskRows.first { $0.id == sessionId }
    }
}

/// Display names for task rows.
///
/// `Session.title` falls back to the cwd's last path component, which for a
/// task that never left the project root is the PROJECT's name — so a project
/// with three tasks drew four identical rows. The rules here are the same
/// fallback chain with one substitution: a task still sitting at the project
/// root is named after its agent instead, and duplicates get an ordinal
/// ("Terminal 1", "Terminal 2") the way Finder numbers windows.
///
/// Lives beside the tree rather than in the sidebar so the pane header reads
/// the same name as the row it belongs to.
@MainActor
enum TaskTitles {
    /// Stable display names. A row shows, in order: the user's rename, the
    /// first prompt of an agent conversation, the title a program reported
    /// over OSC, the name it was born with, and finally the agent label.
    /// Commands are deliberately absent: `pwd` or `ls` is what the shell ran,
    /// not what the task is about, so a shell-only task keeps its birth name.
    /// No positional re-numbering — that is what made Terminal 2 rename
    /// itself when Terminal 1 was deleted.
    static func titles(for rows: [TaskRow], in workspace: Workspace) -> [UUID: String] {
        var titles: [UUID: String] = [:]
        for row in rows {
            titles[row.id] = displayName(for: row.session)
        }
        return titles
    }

    static func displayName(for session: Session) -> String {
        if let custom = session.customTitle, !custom.isEmpty { return custom }
        if let auto = session.autoTitle, !auto.isEmpty { return auto }
        // A program-reported title still has to say something: DSH sets its
        // OSC title to just the brand glyphs ("✦ 🐋") until a session gets a
        // name — showing that alone leaves a card with no readable title.
        if let reported = session.terminalTitle, hasReadableText(reported) { return reported }
        if let assigned = session.assignedTitle, !assigned.isEmpty { return assigned }
        return session.displayAgent.title
    }

    /// At least one letter or digit (CJK counts as letters) — emoji and
    /// decorative symbols alone do not make a title.
    private static func hasReadableText(_ title: String) -> Bool {
        title.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    /// First user prompt → a task title. Collapses whitespace, stops at the
    /// first sentence terminator, and caps at 54 characters. Returns nil for
    /// blank input so the stable birth name stays in place.
    static func conversationTitle(from prompt: String) -> String? {
        let collapsed = prompt
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }

        var end = collapsed.endIndex
        var index = collapsed.startIndex
        while index < collapsed.endIndex {
            let character = collapsed[index]
            if "。！？!?\n".contains(character) {
                end = index
                break
            }
            if character == "." {
                let next = collapsed.index(after: index)
                if next == collapsed.endIndex || collapsed[next].isWhitespace {
                    end = index
                    break
                }
            }
            index = collapsed.index(after: index)
        }
        var title = String(collapsed[..<end])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count > 54 {
            title = String(title.prefix(54)) + "…"
        }
        return title.isEmpty ? nil : title
    }
    /// The name a brand-new task is born with. Terminal tasks always get a
    /// number ("Terminal 8"); agents keep their bare label for the first of
    /// their kind and get a number after that. The ordinal is
    /// max(existing)+1, never count-based, so deleting a task can't hand its
    /// number to a later one.
    static func nextTitle(for session: Session, in workspace: Workspace) -> String {
        let base = session.displayAgent.title
        let siblings = workspace.root.allPanes
            .flatMap(\.tabs)
            .filter { $0.id != session.id }
            .compactMap(\.assignedTitle)

        var maxOrdinal = 0
        for title in siblings {
            if title == base {
                maxOrdinal = max(maxOrdinal, 1)
            } else if title.hasPrefix(base + " "),
                      let ordinal = Int(title.dropFirst(base.count + 1)) {
                maxOrdinal = max(maxOrdinal, ordinal)
            }
        }

        if session.displayAgent.isShell {
            return "\(base) \(maxOrdinal + 1)"
        }
        return maxOrdinal == 0 ? base : "\(base) \(maxOrdinal + 1)"
    }

    /// The pre-stability naming, kept for one-time migration: freeze whatever
    /// each restored row was showing before this build, so upgrading does not
    /// visibly rename anything.
    static func legacyTitles(for rows: [TaskRow], in workspace: Workspace) -> [UUID: String] {
        let rootPath = workspace.rootDirectory.standardizedFileURL.path
        var bases: [UUID: String] = [:]
        for row in rows {
            bases[row.id] = legacyBase(for: row.session, rootPath: rootPath)
        }

        var totals: [String: Int] = [:]
        for base in bases.values { totals[base, default: 0] += 1 }

        var seen: [String: Int] = [:]
        var titles: [UUID: String] = [:]
        for row in rows {
            guard let base = bases[row.id] else { continue }
            if totals[base, default: 0] > 1 {
                let ordinal = (seen[base] ?? 0) + 1
                seen[base] = ordinal
                titles[row.id] = "\(base) \(ordinal)"
            } else {
                titles[row.id] = base
            }
        }
        return titles
    }

    private static func legacyBase(for session: Session, rootPath: String) -> String {
        if let custom = session.customTitle, !custom.isEmpty { return custom }
        if let reported = session.terminalTitle, !reported.isEmpty { return reported }
        let cwd = session.currentDirectory.standardizedFileURL.path
        if cwd != rootPath {
            let last = session.currentDirectory.lastPathComponent
            if !last.isEmpty { return last }
        }
        return session.displayAgent.title
    }
}

@MainActor
extension Workspace {
    /// Every live row's display name, deduplicated across siblings.
    var taskTitles: [UUID: String] { TaskTitles.titles(for: taskRows, in: self) }

    /// One-time freeze after restore: give every legacy row the name it was
    /// already showing. After this, deleting a sibling can never re-number it.
    func assignStableTitlesIfNeeded() {
        let rows = taskRows
        let missing = rows.filter { $0.session.assignedTitle == nil }
        guard !missing.isEmpty else { return }
        let legacy = TaskTitles.legacyTitles(for: rows, in: self)
        for row in missing {
            row.session.assignedTitle = legacy[row.id]
                ?? TaskTitles.displayName(for: row.session)
        }
    }
}

// MARK: - Pages

/// A page is one main task plus the side tasks split off from it — the unit
/// the prototype shows at a time (`pagePanes()` there).
///
/// The split tree stays the single source of truth for layout; a page is a
/// VIEW over it: prune the tree to the panes that belong to one main task and
/// you get that page's arrangement. Sibling main tasks therefore no longer
/// share the screen — they are separate pages, switched from the sidebar.
@MainActor
extension Workspace {
    /// The page a session lives on: its main task's id, or its own id when it
    /// IS a main task.
    ///
    /// The parent may be GONE — closing the main task's tab leaves its side
    /// tasks pointing at a dead id. They keep that id as their page key on
    /// purpose: the survivors stay together on one page instead of scattering
    /// into one page each the moment their parent is closed.
    func pageMainId(for session: Session) -> UUID {
        session.parentId ?? session.id
    }

    /// Pane ids on the page owned by `mainId`.
    ///
    /// Membership is decided per PANE, never per tab: a pane holding several
    /// tabs (legacy state, or a tab dropped in) can be claimed by only one
    /// page, or the same pane would be mounted twice and the second copy would
    /// steal the surface. The pane belongs to the page of the task it currently
    /// SHOWS.
    func pagePaneIds(_ mainId: UUID) -> Set<UUID> {
        var ids: Set<UUID> = []
        for pane in root.allPanes {
            guard let owner = pane.activeTab ?? pane.tabs.first else { continue }
            if pageMainId(for: owner) == mainId { ids.insert(pane.id) }
        }
        return ids
    }

    /// The page the user is on — the page of the active task. Falls back to the
    /// first page so a workspace always renders something.
    var activePageId: UUID? {
        if let session = activeSession { return pageMainId(for: session) }
        return taskRows.first { !$0.isSide }?.id
    }

    /// Every live page id in row order. Keyed on `pageMainId`, not on "rows
    /// that look like main tasks": side tasks whose parent was closed are
    /// promoted to top-level ROWS (the sidebar must still show them) but must
    /// not become pages of their own. Cheap enough to read per render; the
    /// pruned trees are built separately so a lazy host can ask only for the
    /// pages it actually mounts.
    var pageIds: [UUID] {
        var order: [UUID] = []
        var seen: Set<UUID> = []
        for row in taskRows {
            let pageId = pageMainId(for: row.session)
            if seen.insert(pageId).inserted { order.append(pageId) }
        }
        return order
    }

    /// One page's pruned split tree, or nil when its panes are gone. A page
    /// with a single pane yields that pane node itself (identical to `root`'s
    /// leaf), so a one-pane page renders exactly as before.
    func pageTree(for pageId: UUID) -> (id: UUID, root: PaneNode)? {
        guard let pruned = root.pruned(to: pagePaneIds(pageId)) else { return nil }
        return (pageId, pruned)
    }

    /// Every live page in row order, each with its pruned tree. Kept for
    /// callers that need the whole list (tests, page lookups); the workspace
    /// view builds only the pages that have been visited.
    var pages: [(id: UUID, root: PaneNode)] {
        pageIds.compactMap { pageTree(for: $0) }
    }
}

extension PaneNode {
    /// This tree with every pane outside `ids` removed. Split nodes with one
    /// surviving side collapse into that side, so the result never has an
    /// empty half. Returns the SAME node objects — the caller must not mutate
    /// the result (it is a view, not a copy).
    func pruned(to ids: Set<UUID>) -> PaneNode? {
        switch content {
        case .pane(let pane):
            return ids.contains(pane.id) ? self : nil
        case .split(_, let first, let second, _):
            let keptFirst = first.pruned(to: ids)
            let keptSecond = second.pruned(to: ids)
            switch (keptFirst, keptSecond) {
            case (nil, nil): return nil
            case (let only?, nil): return only
            case (nil, let only?): return only
            case (_?, _?): return self
            }
        }
    }
}

/// Where an archived row can be restored back into: a live project, or a
/// folder that was closed (the record is stashed at window level until the
/// user restores it).
@MainActor
enum ArchivedTaskSource {
    case live(Workspace)
    case closed(workspacePath: String)
}

/// One archived record plus its folder — the sidebar's single global 已归档
/// fold lists these across every project and across closed folders, so a row
/// carries both a display title and where to restore it.
@MainActor
struct ArchivedTaskEntry {
    let task: ArchivedTask
    let workspaceTitle: String
    let workspacePath: String
    let source: ArchivedTaskSource
}

@MainActor
extension WorkspaceStore {
    /// Every archived task in the window, newest first: live projects plus
    /// folders that were closed but kept their archive.
    var archivedTaskEntries: [ArchivedTaskEntry] {
        let live = workspaces.flatMap { workspace in
            workspace.archivedTasks.map { task in
                ArchivedTaskEntry(
                    task: task,
                    workspaceTitle: workspace.title,
                    workspacePath: canonicalDiskPath(workspace.rootDirectory).path,
                    source: .live(workspace)
                )
            }
        }
        let closed = closedWorkspaceArchives.flatMap { archive in
            archive.tasks.map { task in
                ArchivedTaskEntry(
                    task: task,
                    workspaceTitle: archive.displayTitle,
                    workspacePath: archive.workingDirectoryPath,
                    source: .closed(workspacePath: archive.workingDirectoryPath)
                )
            }
        }
        return (live + closed).sorted { $0.task.archivedAt > $1.task.archivedAt }
    }

    /// Restore from either source. A closed folder is reopened first (its
    /// stashed archive is adopted by `addWorkspace`), then the task is brought
    /// back into that live workspace.
    func restoreArchivedEntry(_ entry: ArchivedTaskEntry) {
        switch entry.source {
        case .live(let workspace):
            _ = restoreArchivedTask(entry.task, in: workspace)
        case .closed(let workspacePath):
            restoreClosedArchivedTask(entry.task, workspacePath: workspacePath)
        }
    }

    private func restoreClosedArchivedTask(_ task: ArchivedTask, workspacePath path: String) {
        let url = URL(fileURLWithPath: path)
        let existing = workspaces.first {
            canonicalDiskPath($0.rootDirectory).path == path
        }
        let workspace: Workspace
        var seed: Session?
        if let existing {
            workspace = existing
            adoptClosedArchives(into: workspace)
        } else {
            workspace = addWorkspace(workingDirectory: url)
            seed = workspace.activeSession
        }
        if !workspace.archivedTasks.contains(where: { $0.id == task.id }) {
            workspace.archivedTasks.append(task)
        }
        guard let restored = restoreArchivedTask(task, in: workspace) else { return }
        // Reopening a folder mints a seed shell; once the archived task is
        // back, drop the seed so the folder holds exactly what the user asked
        // for. There is a surviving tab, so this cannot close the folder.
        if let seed, seed.id != restored.id {
            discardTab(seed, in: workspace)
        }
        scheduleSave()
    }
}
