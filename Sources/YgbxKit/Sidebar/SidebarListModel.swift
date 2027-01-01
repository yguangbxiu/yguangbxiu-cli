import Foundation

/// Where a sidebar search is allowed to look.
///
/// `.all` is the header field's own behaviour — every folder, every task.
/// `.folder(id)` is what `⌘F` and bare typing mean: only that folder and the
/// tasks inside it, because "find" in a source list is scoped to what the user
/// is looking at. The scope is stored as an id rather than "current" so the
/// filter is a pure function of state; the store re-points it when the user
/// picks another folder.
enum SidebarSearchScope: Equatable {
    case all
    case folder(UUID)

    var folderId: UUID? {
        if case .folder(let id) = self { return id }
        return nil
    }
}

/// The sidebar's two dimensions — the prototype's 项目 / 会话 segmented
/// control. `project` is the folder tree; `conversation` is one flat list of
/// every task across every project.
enum SidebarViewDimension: String, CaseIterable, Identifiable {
    case project
    case conversation

    var id: String { rawValue }
    var title: String {
        switch self {
        case .project: return String(localized: "Projects", bundle: .ygbxResources)
        case .conversation: return String(localized: "Sessions", bundle: .ygbxResources)
        }
    }
}

/// The prototype's four status chips. The app has no separate "done" state —
/// an agent that is neither running nor waiting on the user is quiet, which is
/// the closest honest reading of `done`; failure counts as `attention` so a
/// broken command never hides behind 已完成.
enum SidebarTaskFilter: String, CaseIterable, Identifiable {
    case all
    case running
    case attention
    case done
    case unread

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return String(localized: "All", bundle: .ygbxResources)
        case .running: return String(localized: "Running", bundle: .ygbxResources)
        case .attention: return String(localized: "Needs you", bundle: .ygbxResources)
        case .done: return String(localized: "Finished", bundle: .ygbxResources)
        case .unread: return String(localized: "Unread", bundle: .ygbxResources)
        }
    }
}

enum SidebarSortKey: String, CaseIterable, Identifiable {
    case created
    case updated
    case manual

    var id: String { rawValue }
    var title: String {
        switch self {
        case .created: return String(localized: "Created", bundle: .ygbxResources)
        case .updated: return String(localized: "Last finished", bundle: .ygbxResources)
        case .manual: return String(localized: "Manual order", bundle: .ygbxResources)
        }
    }

    /// Prototype `DEFAULT_DIR`: creation reads oldest-first, recency
    /// newest-first, manual has no direction.
    var defaultAscending: Bool {
        switch self {
        case .created: return true
        case .updated: return false
        case .manual: return true
        }
    }
}

struct SidebarSort: Equatable {
    var key: SidebarSortKey
    var ascending: Bool

    /// What the sort button's direction arrow shows — manual has none.
    var directionGlyph: String {
        guard key != .manual else { return "" }
        return ascending ? "↑" : "↓"
    }
}

/// One row of the 会话 dimension: a task, the project it belongs to, and its
/// parent task's title (nil for a main task) so the `↳` branch mark can be
/// drawn without walking the tree again.
@MainActor
struct SidebarConversationEntry {
    let workspace: Workspace
    let row: TaskRow
    let parentTitle: String?
    /// The row's display name, resolved once when the entry list is built.
    /// Reading `workspace.taskTitles` from the row body rebuilt the whole
    /// dictionary per row.
    var title: String? = nil
}

/// Pure list rules behind the sidebar header — filter, search, sort and the
/// relative-time text. Kept out of the views so the prototype's semantics are
/// testable without mounting SwiftUI.
@MainActor
enum SidebarListRules {
    // MARK: - Status / filter

    /// Which chip a task answers to. Precedence mirrors the row's status dot:
    /// attention (or a failed command) before running, quiet last.
    /// `displayActivityState` keeps the chips agreeing with the dots for tabs
    /// the process probe is the only witness on (dsh-tui in a shell tab).
    static func filterState(of session: Session) -> SidebarTaskFilter {
        let state = session.displayActivityState
        if state == .attention { return .attention }
        if (session.lastCommandExit ?? 0) != 0 { return .attention }
        if state == .running { return .running }
        return .done
    }

    static func matches(_ filter: SidebarTaskFilter, session: Session) -> Bool {
        if filter == .all { return true }
        if filter == .unread { return session.unseenResultCount > 0 }
        return filterState(of: session) == filter
    }

    // MARK: - Query

    /// Task-level search: the prototype's `queryMatch` matches the task title
    /// and its agent name. Project-name matches are handled by
    /// `projectMatches` because they keep the project visible with no rows.
    static func matches(query: String, title: String, session: Session) -> Bool {
        matches(
            needle: query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            title: title,
            session: session
        )
    }

    /// `matches(query:title:session:)` with the needle already trimmed and
    /// lowercased. A narrowing scan compares thousands of times per keystroke;
    /// normalising the needle there, once, is the difference between one
    /// allocation and one per row.
    private static func matches(needle: String, title: String, session: Session) -> Bool {
        guard !needle.isEmpty else { return true }
        if title.lowercased().contains(needle) { return true }
        if session.displayAgent.title.lowercased().contains(needle) { return true }
        if let readout = session.modelReadout {
            if readout.model.lowercased().contains(needle) { return true }
            if let effort = readout.effort?.lowercased(), effort.contains(needle) { return true }
        }
        return false
    }

    /// Conversation-level search follows the prototype's `conversationHTML`:
    /// task title, project name, parent title — not the agent.
    static func matchesConversation(query: String, entry: SidebarConversationEntry) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        var hay = [entry.row.session.title, entry.workspace.title]
        if let parentTitle = entry.parentTitle { hay.append(parentTitle) }
        if let readout = entry.row.session.modelReadout { hay.append(readout.text) }
        return hay.joined(separator: " ").lowercased().contains(needle)
    }

    /// A row must satisfy BOTH the chip and the needle. The caller keeps a
    /// parent row visible when only one of its side tasks matches, mirroring
    /// the prototype's `visibleTask`.
    static func matchesRow(
        filter: SidebarTaskFilter,
        query: String,
        title: String,
        session: Session
    ) -> Bool {
        matchesRow(
            filter: filter,
            needle: query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            title: title,
            session: session
        )
    }

    /// `matchesRow(filter:query:...)` with the needle already trimmed and
    /// lowercased, for callers that test many rows against one query.
    static func matchesRow(
        filter: SidebarTaskFilter,
        needle: String,
        title: String,
        session: Session
    ) -> Bool {
        matches(filter, session: session) && matches(needle: needle, title: title, session: session)
    }

    /// Whether a project earns a row while the header is narrowing. A project
    /// name hit keeps the project visible with an empty task list (the
    /// prototype does the same); otherwise at least one task must match.
    static func projectMatches(
        workspace: Workspace,
        filter: SidebarTaskFilter,
        query: String
    ) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty, workspace.title.lowercased().contains(needle) {
            return true
        }
        // `.project` stays visible when it has no live tasks at all (only the
        // archive fold) — the prototype's `(empty && !query)` branch.
        let rows = workspace.taskRows
        if rows.isEmpty, needle.isEmpty { return true }
        let titles = TaskTitles.titles(for: rows, in: workspace)
        if rows.contains(where: { row in
            matchesRow(
                filter: filter,
                needle: needle,
                title: titles[row.id] ?? row.session.title,
                session: row.session
            )
        }) { return true }
        // DSH history conversations projected under the folder count as tasks
        // for search too — otherwise typing their title would hide the
        // project row before the projected row could be shown.
        return filter == .all && DshSidebarProjection.matchesExternalConversation(
            workspace: workspace, query: query
        )
    }

    // MARK: - Sorting

    /// The clock the time column shows, and the one the conversation day
    /// buckets use. A live run has no end yet, so it answers with its latest
    /// activity — the event stream keeps that fresh, which reads as "now" and
    /// lands the row in Today's bucket.
    ///
    /// Ordering deliberately does NOT use this clock: see `recencyKey`. A
    /// fresh `lastActivityAt` on every hook event would make two folders that
    /// are both running swap places on every tool call. Display can afford
    /// that freshness; a list's order cannot.
    static func endTime(of session: Session) -> Date {
        if session.displayActivityState == .running {
            // The probe can flip a TUI to running without an agent event
            // landing on `lastActivityAt`, so take whichever stamp is newer:
            // a live row reads "now" either way.
            return max(session.lastActivityAt, session.runningSince ?? .distantPast)
        }
        return session.lastTurnEndedAt ?? session.lastActivityAt
    }

    /// The stable sort key behind 最近结束. Both fields are chosen so a busy
    /// event stream can never reorder the list under the user's cursor:
    /// - `tier` holds a live run ahead of quiet work in ↓ (and behind it in ↑,
    ///   the way `endTime ≈ now` used to place it). "What is happening now"
    ///   stays on top without borrowing the volatile display clock.
    /// - `anchor` is a stable clock: a run's `runningSince`, which
    ///   `syncRunningStamp()` sets once and keeps for the whole run (re-fired
    ///   `.running` hooks are idempotent), instead of the event-driven
    ///   `lastActivityAt`. Two concurrently running folders therefore hold
    ///   their relative order across every tool call and only move at a real
    ///   turn boundary — a start or an end, both rare and explainable.
    struct RecencyKey {
        /// 1 = running, 0 = quiet.
        let tier: Int
        let anchor: Date
    }

    static func recencyKey(of session: Session) -> RecencyKey {
        // tier 读粘滞运行态,不直接跟展示态:常驻服务在两条日志之间 CPU 归零,
        // 展示态的 working/quiet 翻转会把文件夹在列表里来回挪。`||` 保留
        // displayActivityState 兜底,兼容 hook 直接报 running / 测试直接设
        // activityState 的路径——那些状态的权威本就是 running,不会抖。
        let running = session.sortTierIsRunning || session.displayActivityState == .running
        return RecencyKey(
            tier: running ? 1 : 0,
            anchor: running
                // 粘滞起点整段运行内不变;runningSince 每次 working 翻转会重置,
                // 会带着列表抖动,只作没有粘滞态时的兜底。
                ? (session.sortTierSince ?? session.runningSince ?? session.lastActivityAt)
                : (session.lastTurnEndedAt ?? session.lastActivityAt)
        )
    }

    /// Tier first, then the stable anchor, then the caller's original order.
    /// The tie-break never flips with direction, so toggling the sort arrow
    /// on equal keys cannot reshuffle the rows either.
    private static func orderedByRecency<Element>(
        _ list: [Element],
        key: (Element) -> RecencyKey,
        ascending: Bool
    ) -> [Element] {
        list.enumerated().sorted { lhs, rhs in
            let left = key(lhs.element)
            let right = key(rhs.element)
            if left.tier != right.tier {
                return ascending ? left.tier < right.tier : left.tier > right.tier
            }
            if left.anchor != right.anchor {
                return ascending ? left.anchor < right.anchor : left.anchor > right.anchor
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Sort one sibling list. Pinned rows always lead, then the chosen key;
    /// manual keeps the caller's order (which is already pinned-first and is
    /// what the pane tree decided).
    static func sortTasks(_ rows: [TaskRow], sort: SidebarSort) -> [TaskRow] {
        let pinned = rows.filter { $0.session.isPinned }
        let rest = rows.filter { !$0.session.isPinned }
        switch sort.key {
        case .manual:
            return pinned + rest
        case .created:
            return ordered(pinned, date: { $0.session.createdAt }, ascending: sort.ascending)
                + ordered(rest, date: { $0.session.createdAt }, ascending: sort.ascending)
        case .updated:
            return orderedByRecency(pinned, key: { recencyKey(of: $0.session) }, ascending: sort.ascending)
                + orderedByRecency(rest, key: { recencyKey(of: $0.session) }, ascending: sort.ascending)
        }
    }

    /// The folder list as the sidebar draws it: 已置顶 first, then 全部项目.
    /// Folder order is always the caller's order (the shared manual drag
    /// order) — task activity must never reshuffle folders. `index` is the
    /// workspace's position in `store.workspaces`, which is what a drag
    /// reorders.
    ///
    /// One function for both readers: the tree renders these groups, and the
    /// `⌥⌘N` menu command counts them, so "folder 2" cannot mean one row on
    /// screen and another to the keyboard.
    struct FolderGroups {
        var pinned: [(index: Int, workspace: Workspace)]
        var others: [(index: Int, workspace: Workspace)]
        var topLevelCount: Int
        var isNarrowing: Bool

        var visibleIsEmpty: Bool { pinned.isEmpty && others.isEmpty }

        /// Display order, top to bottom — the order `⌥⌘1…⌥⌘9` counts in.
        var ordered: [Workspace] { pinned.map(\.workspace) + others.map(\.workspace) }
    }

    static func folderGroups(
        workspaces: [Workspace],
        filter: SidebarTaskFilter,
        query: String,
        scope: SidebarSearchScope = .all
    ) -> FolderGroups {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // A workspace is "top-level" either because it has no parent, or
        // because its parent is gone — defensive fallback so a bug that
        // strands a worktree still surfaces the row instead of vanishing it.
        let parentIds = Set(workspaces.map(\.id))
        let topLevel = workspaces.enumerated().filter { _, workspace in
            guard let parentId = workspace.worktreeParentId else { return true }
            return !parentIds.contains(parentId)
        }
        let narrowing = !needle.isEmpty || filter != .all
        var visible = topLevel.filter { _, workspace in
            !narrowing
                || projectMatches(workspace: workspace, filter: filter, query: needle)
        }

        // Scoped search (⌘F / bare typing): the folder you are in stays on
        // screen even when its own name misses — it is the frame of the
        // search, and its tasks are what the query is narrowing. Only while
        // narrowing: pressing ⌘F with nothing typed must not collapse the
        // whole tree to one folder before the user has asked for anything.
        if narrowing, let scopedId = scope.folderId {
            visible = visible.filter { $0.element.id == scopedId }
        }

        func group(_ pinned: Bool) -> [(index: Int, workspace: Workspace)] {
            visible
                .filter { $0.element.isPinned == pinned }
                .map { (index: $0.offset, workspace: $0.element) }
        }

        return FolderGroups(
            pinned: group(true),
            others: group(false),
            topLevelCount: topLevel.count,
            isNarrowing: narrowing
        )
    }

    /// A folder's rows split into the top-level ones and, once, the child list
    /// hanging under each of them.
    ///
    /// A row is top-level either because it has no parent, or because its
    /// parent is gone — defensive, so a stranded worktree still surfaces. Both
    /// the unfolded order and the narrowing scan need this split, and rebuilding
    /// it per parent was the search's hot loop (O(rows²) for every folder, on
    /// every keystroke), so it is built once here.
    private static func familySplit(
        _ all: [TaskRow]
    ) -> (topLevel: [TaskRow], kids: [UUID: [TaskRow]]) {
        let liveMainIds = Set(all.compactMap { $0.session.parentId == nil ? $0.id : nil })
        var kids: [UUID: [TaskRow]] = [:]
        var topLevel: [TaskRow] = []
        topLevel.reserveCapacity(all.count)
        for row in all {
            guard let parentId = row.session.parentId, liveMainIds.contains(parentId) else {
                topLevel.append(row)
                continue
            }
            kids[parentId, default: []].append(row)
        }
        return (topLevel, kids)
    }

    /// A folder's rows in the order the tree draws them, ignoring folds.
    ///
    /// `TaskTreeView` owns what is *visible* (it holds the fold state), so this
    /// is deliberately the unfolded order: it exists for "Enter jumps to the
    /// first hit", where the target may well be folded away and the jump opens
    /// the fold anyway. Sort rules are the same `sortTasks` the tree uses.
    static func displayRows(in workspace: Workspace, sort: SidebarSort) -> [TaskRow] {
        let all = workspace.taskRows
        let families = familySplit(all)
        var rows: [TaskRow] = []
        rows.reserveCapacity(all.count)
        for main in sortTasks(families.topLevel, sort: sort) {
            rows.append(main)
            rows.append(contentsOf: sortTasks(families.kids[main.id] ?? [], sort: sort))
        }
        return rows
    }

    /// What one narrowing pass produces: the rows the tree draws, and the
    /// subset of those the ↑↓ cursor may land on.
    struct NarrowedRows {
        /// Everything on screen, context parents included.
        var drawn: [TaskRow] = []
        /// Real hits only — the scaffolding a context parent provides is not a
        /// result, so the cursor steps over it.
        var hits: [TaskRow] = []
    }

    /// One pass over a folder's rows for a narrowing search.
    ///
    /// Narrowing forces every fold open (`TaskTreeView.isNarrowing`), which is
    /// what makes this list the same order the keyboard walks: a top-level task
    /// is drawn when it matches **or** one of its side tasks does (the
    /// prototype's `.ctx` context row), and only matching side tasks are listed
    /// under it. Keep this in step with `TaskTreeView.mainRows` / `sideRows` —
    /// the search cursor's ↑↓ is only trustworthy while both agree.
    ///
    /// One pass, not three: the earlier shape re-walked the folder once per
    /// parent *and* re-tested every drawn row to get the hits, with a string
    /// lowercase inside the inner loop.
    private static func scan(
        in workspace: Workspace,
        sort: SidebarSort,
        filter: SidebarTaskFilter,
        query: String
    ) -> NarrowedRows {
        // Normalised once per keystroke instead of once per comparison.
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let titles = workspace.taskTitles
        func isHit(_ row: TaskRow) -> Bool {
            matches(filter, session: row.session)
                && matches(needle: needle, title: titles[row.id] ?? row.session.title, session: row.session)
        }
        let families = familySplit(workspace.taskRows)
        var out = NarrowedRows()
        for main in sortTasks(families.topLevel, sort: sort) {
            let mainHit = isHit(main)
            let sideHits = sortTasks((families.kids[main.id] ?? []).filter(isHit), sort: sort)
            guard mainHit || !sideHits.isEmpty else { continue }
            out.drawn.append(main)
            out.drawn.append(contentsOf: sideHits)
            if mainHit { out.hits.append(main) }
            out.hits.append(contentsOf: sideHits)
        }
        return out
    }

    /// The rows a narrowing search actually draws, in order — context parents
    /// included, which is why this is not the same list the cursor walks.
    static func narrowedRows(
        in workspace: Workspace,
        sort: SidebarSort,
        filter: SidebarTaskFilter,
        query: String
    ) -> [TaskRow] {
        scan(in: workspace, sort: sort, filter: filter, query: query).drawn
    }

    /// The rows the ↑↓ cursor may land on: real hits only.
    ///
    /// `narrowedRows` is what the tree *draws*, and that includes the context
    /// parent of a matching side task. A context row is scaffolding — it did
    /// not match anything, so stopping on it (and letting Enter open it) would
    /// hand the user a result they never searched for. The cursor walks hits;
    /// the scaffolding stays visible behind it. Same pass as `narrowedRows`, so
    /// the two can never disagree about order either.
    static func searchHitRows(
        in workspace: Workspace,
        sort: SidebarSort,
        filter: SidebarTaskFilter,
        query: String
    ) -> [TaskRow] {
        scan(in: workspace, sort: sort, filter: filter, query: query).hits
    }

    /// The first thing Enter should open, in the same order the list shows it.
    /// A task wins over a folder: when a folder's name matches but none of its
    /// tasks do, the folder is still the right destination.
    static func firstSearchHit(
        workspaces: [Workspace],
        sort: SidebarSort,
        filter: SidebarTaskFilter,
        query: String,
        scope: SidebarSearchScope
    ) -> (workspace: Workspace, row: TaskRow?)? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let needleLower = needle.lowercased()
        let folders = folderGroups(
            workspaces: workspaces,
            filter: filter,
            query: query,
            scope: scope
        ).ordered
        for folder in folders {
            let titles = folder.taskTitles
            if let row = displayRows(in: folder, sort: sort).first(where: { row in
                matchesRow(
                    filter: filter,
                    needle: needleLower,
                    title: titles[row.id] ?? row.session.title,
                    session: row.session
                )
            }) {
                return (folder, row)
            }
        }
        // 文件夹名 itself matched: the tree keeps that row with an empty task
        // list, so Enter means "go there".
        for folder in folders where filter == .all {
            if folder.title.lowercased().contains(needleLower) {
                return (folder, nil)
            }
        }
        return nil
    }

    static func sortConversation(_ entries: [SidebarConversationEntry], sort: SidebarSort) -> [SidebarConversationEntry] {
        // The prototype forces 最近结束 ↓ in the 会话 dimension when the
        // remembered key is 手动排序 — there is no manual order to honour
        // across projects.
        let effective = sort.key == .manual
            ? SidebarSort(key: .updated, ascending: false)
            : sort
        let pinned = entries.filter { $0.row.session.isPinned }
        let rest = entries.filter { !$0.row.session.isPinned }
        switch effective.key {
        case .created:
            return ordered(pinned, date: { $0.row.session.createdAt }, ascending: effective.ascending)
                + ordered(rest, date: { $0.row.session.createdAt }, ascending: effective.ascending)
        case .updated, .manual:
            return orderedByRecency(pinned, key: { recencyKey(of: $0.row.session) }, ascending: effective.ascending)
                + orderedByRecency(rest, key: { recencyKey(of: $0.row.session) }, ascending: effective.ascending)
        }
    }

    private static func ordered<Element>(
        _ list: [Element],
        date: (Element) -> Date,
        ascending: Bool
    ) -> [Element] {
        list.enumerated().sorted { lhs, rhs in
            let left = date(lhs.element)
            let right = date(rhs.element)
            if left == right { return lhs.offset < rhs.offset }
            return ascending ? left < right : left > right
        }.map(\.element)
    }

    /// Fold a project's task families to the first `limit` MAIN tasks — the
    /// rows the user counts as tasks. A family is taken whole (its side rows
    /// come along), and the returned hidden count includes those side rows so
    /// 更多 N reports exactly how many rows are still folded.
    static func foldedFamilies(
        rowCounts: [Int],
        limit: Int = 5,
        isNarrowing: Bool
    ) -> (familyCount: Int, hiddenTasks: Int) {
        let total = rowCounts.reduce(0, +)
        guard !isNarrowing, rowCounts.count > limit else {
            return (rowCounts.count, 0)
        }
        let shown = rowCounts.prefix(limit).reduce(0, +)
        return (limit, total - shown)
    }

    /// Split one combined visibility fold between live task families (drawn
    /// first) and projected DSH history rows (drawn after them). The folder's
    /// visible-task cap counts both, so a project with five live tasks shows
    /// no history rows until the user expands the folder — and a project with
    /// two live tasks still shows three history rows.
    static func splitVisibleFamilies(
        foldFamilyCount: Int,
        liveFamilyCount: Int
    ) -> (liveFamilies: Int, historyRows: Int) {
        let live = min(max(0, foldFamilyCount), max(0, liveFamilyCount))
        return (live, max(0, foldFamilyCount - live))
    }

    // MARK: - Task history window

    /// Whether one task row belongs to the folder's default history window.
    ///
    /// Rows older than the window are folded away, but a row the user is
    /// actively using must never vanish: pinned, currently selected, running
    /// and attention-waiting tasks always stay. `endTime` is the same clock
    /// the row's trailing time column shows, so the visible cutoff and the
    /// printed age can never disagree.
    static func isRowWithinTaskWindow(
        _ row: TaskRow,
        activeId: UUID?,
        window: SidebarTaskWindow,
        now: Date = Date()
    ) -> Bool {
        guard let cutoff = window.cutoff(now: now) else { return true }
        let session = row.session
        if session.isPinned || row.id == activeId { return true }
        if session.displayActivityState != .idle { return true }
        return endTime(of: session) >= cutoff
    }

    /// Apply a folder's history window to its task rows while preserving
    /// whole families (a main task plus its side tasks), mirroring the count
    /// fold: a family is kept when its main task or any side task is inside
    /// the window, and hidden rows are counted with side tasks included so
    /// the earlier-records row reports exactly how many rows are still folded.
    ///
    /// `revealEarlier` lifts the window (for "view earlier records"); the
    /// returned `earlierCount` still reports how many rows the window excludes
    /// so the caller can offer collapsing back. `familyCount` is the number of
    /// top-level families in `rows`, used when revealing earlier records to
    /// show every family without leaving old ones behind a count fold.
    static func timeWindowFold(
        rows: [TaskRow],
        activeId: UUID?,
        window: SidebarTaskWindow,
        revealEarlier: Bool,
        now: Date = Date()
    ) -> (rows: [TaskRow], earlierCount: Int, familyCount: Int) {
        let families = familySplit(rows)
        guard window.days != nil else {
            return (rows, 0, families.topLevel.count)
        }
        var includedIds = Set<UUID>()
        includedIds.reserveCapacity(rows.count)
        var earlierCount = 0
        for main in families.topLevel {
            let kids = families.kids[main.id] ?? []
            let family = [main] + kids
            let isInside = family.contains {
                isRowWithinTaskWindow($0, activeId: activeId, window: window, now: now)
            }
            if isInside {
                for row in family { includedIds.insert(row.id) }
            } else {
                earlierCount += family.count
            }
        }
        guard !revealEarlier else {
            return (rows, earlierCount, families.topLevel.count)
        }
        let visible = rows.filter { includedIds.contains($0.id) }
        return (visible, earlierCount, families.topLevel.count)
    }

    /// Fill the space down to one row beyond the viewport. The measured footer
    /// moves after layout, so tall families naturally delay the next load.
    nonisolated static func taskLimitToFillViewport(
        current: Int, total: Int, footerY: CGFloat, viewportHeight: CGFloat
    ) -> Int {
        guard current < total, viewportHeight > 0, viewportHeight.isFinite,
              footerY.isFinite, footerY >= 0 else { return current }
        let estimatedRowHeight: CGFloat = 56
        let gap = viewportHeight + estimatedRowHeight - footerY
        guard gap > 0 else { return current }
        let additional = min(CGFloat(total - current), ceil(gap / estimatedRowHeight))
        return current + Int(additional)
    }

    // MARK: - Time text

    /// The 已运行 stopwatch beside a running row: `mm:ss`, rolling up to
    /// `h:mm:ss` once a run passes the hour. `nil` when the session has no
    /// running stamp, so callers can leave the clock out entirely rather than
    /// print a zero for a task that is not running.
    static func elapsedClock(since: Date?, now: Date = Date()) -> String? {
        guard let since else { return nil }
        let total = max(0, Int(now.timeIntervalSince(since)))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// The row tail's time: now / 12m / 2h / 1d / 2d / 3d / 12/5 / 2025/12.
    /// The unit changes at midnight instead of counting hours forever — nobody
    /// converts "23h" in their head, and a column mixing 1h with 23h reads as
    /// noise. English stays at three characters because the label's column is
    /// 50pt wide (`RelativeTimeLabel`), so the translations are the compact
    /// forms, not the long ones.
    static func shortTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let diff = max(0, now.timeIntervalSince(date))
        let minutes = Int(diff / 60)
        if minutes < 1 { return String(localized: "now", bundle: .ygbxResources) }
        if minutes < 60 {
            return String.localizedStringWithFormat(
                String(localized: "%dm", bundle: .ygbxResources), minutes
            )
        }
        let today = calendar.startOfDay(for: now)
        if date >= today {
            return String.localizedStringWithFormat(
                String(localized: "%dh", bundle: .ygbxResources), Int(diff / 3600)
            )
        }
        let start = calendar.startOfDay(for: date)
        let days = max(1, calendar.dateComponents([.day], from: start, to: today).day ?? 1)
        if days == 1 {
            return String(localized: "1d", bundle: .ygbxResources)
        }
        if days == 2 {
            return String(localized: "2d", bundle: .ygbxResources)
        }
        if days < 7 {
            return String.localizedStringWithFormat(
                String(localized: "%dd", bundle: .ygbxResources), days
            )
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        if parts.year == calendar.component(.year, from: now) {
            return "\(parts.month ?? 1)/\(parts.day ?? 1)"
        }
        return "\(parts.year ?? 0)/\(parts.month ?? 1)"
    }

    /// Absolute time, for tooltips only: the row itself never mixes two
    /// formats in one column.
    static func fullTime(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d",
            c.year ?? 0, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0
        )
    }

    /// The prototype's `dayBucket`, anchored to local midnight.
    static func dayBucket(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        if date >= today { return String(localized: "Today", bundle: .ygbxResources) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), date >= yesterday {
            return String(localized: "Yesterday", bundle: .ygbxResources)
        }
        return String(localized: "Earlier", bundle: .ygbxResources)
    }

    // MARK: - Virtual workspaces (pure list projections)

    /// Every project id claimed by any virtual workspace. Ownership is
    /// exclusive; this is the set the regular 已置顶 / 全部项目 list hides.
    static func ownedWorkspaceIds(in groups: [VirtualWorkspace]) -> Set<UUID> {
        var out = Set<UUID>()
        for group in groups { out.formUnion(group.workspaceIds) }
        return out
    }

    /// Workspaces not owned by any virtual workspace, preserving input order.
    static func unownedWorkspaces(
        _ workspaces: [Workspace],
        groups: [VirtualWorkspace]
    ) -> [Workspace] {
        let owned = ownedWorkspaceIds(in: groups)
        return workspaces.filter { !owned.contains($0.id) }
    }

    /// Member folders in display order: pinned members lead, and each bucket
    /// keeps the group's manual drag order. Mirrors top-level semantics —
    /// 已置顶 sits above 全部项目, and unpinning returns a folder to the slot
    /// it held — without touching the persisted `workspaceIds` order.
    static func orderedMembers(_ members: [Workspace]) -> [Workspace] {
        let pinned = members.filter(\.isPinned)
        guard !pinned.isEmpty else { return members }
        return pinned + members.filter { !$0.isPinned }
    }

    /// Projects inside one virtual workspace, narrowed by the same
    /// `projectMatches` rule the regular folder list uses (project name /
    /// task title / filter chip), in display order (pinned members first,
    /// then the group's own manual order). Used both by the visible card
    /// list and by search auto-expansion so they cannot drift.
    static func matchingWorkspaces(
        in group: VirtualWorkspace,
        workspaces: [Workspace],
        filter: SidebarTaskFilter,
        query: String
    ) -> [Workspace] {
        let byId = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        let matched = group.workspaceIds.compactMap { byId[$0] }.filter {
            projectMatches(workspace: $0, filter: filter, query: query)
        }
        return orderedMembers(matched)
    }
}

// MARK: - Unified project list (folders + virtual workspaces)

/// One row / block in the project dimension's top-level list. Real folders
/// and virtual workspaces share this type so pinning, sorting, search
/// filtering and manual drag order treat them as the same kind of entry.
@MainActor
enum SidebarProjectEntry {
    case workspace(index: Int, workspace: Workspace)
    case virtualWorkspace(VirtualWorkspace)

    var id: UUID {
        switch self {
        case .workspace(_, let workspace): return workspace.id
        case .virtualWorkspace(let group): return group.id
        }
    }

    var isPinned: Bool {
        switch self {
        case .workspace(_, let workspace): return workspace.isPinned
        case .virtualWorkspace(let group): return group.isPinned
        }
    }

    var createdAt: Date {
        switch self {
        case .workspace(_, let workspace): return workspace.createdAt
        case .virtualWorkspace(let group): return group.createdAt
        }
    }

    var workspace: Workspace? {
        if case .workspace(_, let workspace) = self { return workspace }
        return nil
    }

    var virtualWorkspace: VirtualWorkspace? {
        if case .virtualWorkspace(let group) = self { return group }
        return nil
    }
}

@MainActor
struct SidebarProjectGroups {
    var pinned: [SidebarProjectEntry]
    var others: [SidebarProjectEntry]
    var topLevelCount: Int
    var isNarrowing: Bool

    var visibleIsEmpty: Bool { pinned.isEmpty && others.isEmpty }

    var ordered: [SidebarProjectEntry] { pinned + others }
}

extension SidebarListRules {
    /// The single project-list read used by the tree, shortcut hints and
    /// `⌥⌘1…9`. Virtual workspaces are aggregate folders: they sit in the
    /// same pinned / all-projects groups and are filtered by the same search
    /// scope. Member folders do not also appear at the root — they render
    /// inside their aggregate folder instead.
    ///
    /// Top-level order is always `manualOrder` (the shared drag order); the
    /// header sort key only orders tasks inside folders and the 会话 list.
    static func projectEntries(
        workspaces: [Workspace],
        virtualWorkspaces: [VirtualWorkspace],
        manualOrder: [UUID],
        filter: SidebarTaskFilter,
        query: String,
        scope: SidebarSearchScope = .all
    ) -> SidebarProjectGroups {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let narrowing = !needle.isEmpty || filter != .all
        let allIds = Set(workspaces.map(\.id))
        let topLevelReal = workspaces.enumerated().filter { _, workspace in
            guard let parent = workspace.worktreeParentId else { return true }
            return !allIds.contains(parent)
        }
        let owned = ownedWorkspaceIds(in: virtualWorkspaces)
        let realById = Dictionary(
            uniqueKeysWithValues: topLevelReal
                .filter { !owned.contains($0.element.id) }
                .map { ($0.element.id, (index: $0.offset, workspace: $0.element)) }
        )
        let groupById = Dictionary(uniqueKeysWithValues: virtualWorkspaces.map { ($0.id, $0) })

        // Build in the shared manual order first; append anything the caller's
        // order has not learned about yet in its natural order.
        var entries: [SidebarProjectEntry] = []
        var seen = Set<UUID>()
        for id in manualOrder {
            if let real = realById[id] {
                entries.append(.workspace(index: real.index, workspace: real.workspace))
                seen.insert(id)
            } else if let group = groupById[id] {
                entries.append(.virtualWorkspace(group))
                seen.insert(id)
            }
        }
        for (index, workspace) in topLevelReal where !owned.contains(workspace.id) {
            if seen.insert(workspace.id).inserted {
                entries.append(.workspace(index: index, workspace: workspace))
            }
        }
        for group in virtualWorkspaces where seen.insert(group.id).inserted {
            entries.append(.virtualWorkspace(group))
        }

        let visible: [SidebarProjectEntry]
        if !narrowing {
            visible = entries
        } else {
            let needleLower = needle.lowercased()
            let scopedId = scope.folderId
            visible = entries.filter { entry in
                switch entry {
                case .workspace(_, let workspace):
                    guard projectMatches(workspace: workspace, filter: filter, query: needle) else {
                        return false
                    }
                    if let scopedId { return workspace.id == scopedId }
                    return true
                case .virtualWorkspace(let group):
                    let members = matchingWorkspaces(
                        in: group,
                        workspaces: workspaces,
                        filter: filter,
                        query: needle
                    )
                    let groupNameHit = !needleLower.isEmpty
                        && group.name.lowercased().contains(needleLower)
                    if let scopedId {
                        guard group.workspaceIds.contains(scopedId) else { return false }
                        return members.contains { $0.id == scopedId } || groupNameHit
                    }
                    return groupNameHit || !members.isEmpty
                }
            }
        }

        let pinned = visible.filter(\.isPinned)
        let others = visible.filter { !$0.isPinned }
        return SidebarProjectGroups(
            pinned: pinned,
            others: others,
            topLevelCount: topLevelReal.count + virtualWorkspaces.count,
            isNarrowing: narrowing
        )
    }
}
