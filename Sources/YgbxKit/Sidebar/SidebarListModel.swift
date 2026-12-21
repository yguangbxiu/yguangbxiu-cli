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

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return String(localized: "All", bundle: .ygbxResources)
        case .running: return String(localized: "Running", bundle: .ygbxResources)
        case .attention: return String(localized: "Needs you", bundle: .ygbxResources)
        case .done: return String(localized: "Finished", bundle: .ygbxResources)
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
        filter == .all || filterState(of: session) == filter
    }

    // MARK: - Query

    /// Task-level search: the prototype's `queryMatch` matches the task title
    /// and its agent name. Project-name matches are handled by
    /// `matchesProject` because they keep the project visible with no rows.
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

    /// Project-level search: the project name, any live task title, or any
    /// task's agent name. Returned separately from row matching so a hit on
    /// the folder name still surfaces the project (with an empty task list).
    static func matchesProject(query: String, workspace: Workspace) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        if workspace.title.lowercased().contains(needle) { return true }
        let titles = workspace.taskTitles
        return workspace.taskRows.contains { row in
            let title = titles[row.id] ?? row.session.title
            return matches(query: needle, title: title, session: row.session)
        }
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
        matches(filter, session: session) && matches(query: query, title: title, session: session)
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
        if workspace.taskRows.isEmpty, needle.isEmpty { return true }
        let titles = workspace.taskTitles
        return workspace.taskRows.contains { row in
            matchesRow(
                filter: filter,
                query: query,
                title: titles[row.id] ?? row.session.title,
                session: row.session
            )
        }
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

    /// A project counts as running when any task in it runs; its anchor is the
    /// newest run start, so a quiet task finishing cannot drag a running
    /// project down the list.
    static func recencyKey(of project: Workspace) -> RecencyKey {
        var newestRun: Date?
        var newestQuiet: Date?
        for row in project.taskRows {
            let key = recencyKey(of: row.session)
            if key.tier == 1 {
                newestRun = max(newestRun ?? .distantPast, key.anchor)
            } else {
                newestQuiet = max(newestQuiet ?? .distantPast, key.anchor)
            }
        }
        if let newestRun { return RecencyKey(tier: 1, anchor: newestRun) }
        return RecencyKey(tier: 0, anchor: newestQuiet ?? project.createdAt)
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

    /// Sort projects inside one already-chosen group (已置顶 / 全部项目).
    /// Manual leaves the drag order alone; the other keys move rows by the
    /// project's creation or its stable recency key.
    static func sortProjects(_ list: [Workspace], sort: SidebarSort) -> [Workspace] {
        switch sort.key {
        case .manual:
            return list
        case .created:
            return ordered(list, date: \.createdAt, ascending: sort.ascending)
        case .updated:
            return orderedByRecency(list, key: { recencyKey(of: $0) }, ascending: sort.ascending)
        }
    }

    /// The folder list as the sidebar draws it: 已置顶 first, then 全部项目,
    /// each group sorted on its own. `index` is the workspace's position in
    /// `store.workspaces`, which is what a drag reorders.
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
        sort: SidebarSort,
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
            let entries = visible.filter { $0.element.isPinned == pinned }
            let sorted = sortProjects(entries.map(\.element), sort: sort)
            var indexById: [UUID: Int] = [:]
            for entry in entries { indexById[entry.element.id] = entry.offset }
            return sorted.map { (indexById[$0.id] ?? 0, $0) }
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
        let folders = folderGroups(
            workspaces: workspaces,
            sort: sort,
            filter: filter,
            query: query,
            scope: scope
        ).ordered
        for folder in folders {
            let titles = folder.taskTitles
            if let row = displayRows(in: folder, sort: sort).first(where: { row in
                matchesRow(
                    filter: filter,
                    query: needle,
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
            if folder.title.lowercased().contains(needle.lowercased()) {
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
    /// 更多 N reports exactly how many rows are still folded. `limit` grows one
    /// page at a time as the user opens / scrolls past 更多 N.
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

    /// The row tail's time: now / 12m / 2h / 1d / 3d / 12/5 / 2025/12. The unit
    /// changes at midnight instead of counting hours forever — nobody converts
    /// "23h" in their head, and a column mixing 1h with 23h reads as noise.
    /// English stays at three characters because the label's column is 46pt
    /// wide (`RelativeTimeLabel`), so the translations are the compact forms,
    /// not the long ones.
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
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), date >= yesterday {
            return String(localized: "1d", bundle: .ygbxResources)
        }
        let start = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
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
}

/// Scroll gate for the task fold's 更多 row. Pure value type so the
/// "click opens one batch, scrolling opens the rest" rule is testable without
/// mounting SwiftUI.
///
/// `minY` is the 更多 row's y in the sidebar scroll space: scrolling down
/// moves it up (smaller), inserting rows above pushes it down (larger).
struct TaskFoldScrollGate: Equatable {
    /// How far below the viewport edge the row may sit and still count as
    /// reached — about one row of look-ahead.
    static let loadLead: CGFloat = 60

    private(set) var lastMinY: CGFloat = .infinity
    private(set) var armed = false

    mutating func reset() {
        lastMinY = .infinity
        armed = false
    }

    /// Stop auto-load until the next downward scroll. Used whenever a page was
    /// opened by a click / locate / collapse rather than by scrolling.
    mutating func disarm() {
        armed = false
    }

    /// Feed the current row position. Returns true when the next page should
    /// be loaded. Arming only on a downward scroll keeps a click on 更多 to one
    /// batch (rows inserted above only push the row down); `canAutoLoad` keeps
    /// the first page an explicit fold.
    mutating func observe(
        minY: CGFloat,
        viewportHeight: CGFloat,
        canAutoLoad: Bool
    ) -> Bool {
        guard viewportHeight > 0, minY.isFinite else {
            reset()
            return false
        }
        let previous = lastMinY
        lastMinY = minY
        if previous.isFinite {
            if minY < previous - 2 {
                armed = true
            } else if minY > previous + 2 {
                armed = false
            }
        }
        let inLoadZone = minY >= 0 && minY <= viewportHeight + Self.loadLead
        guard armed, canAutoLoad, inLoadZone else { return false }
        armed = false
        return true
    }
}
