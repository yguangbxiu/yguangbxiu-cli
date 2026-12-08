import Foundation

/// The sidebar's two dimensions — the prototype's 项目 / 会话 segmented
/// control. `project` is the folder tree; `conversation` is one flat list of
/// every task across every project.
enum SidebarViewDimension: String, CaseIterable, Identifiable {
    case project
    case conversation

    var id: String { rawValue }
    var title: String {
        switch self {
        case .project: return "项目"
        case .conversation: return "会话"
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
        case .all: return "全部"
        case .running: return "运行中"
        case .attention: return "待处理"
        case .done: return "已完成"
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
        case .created: return "创建顺序"
        case .updated: return "最近结束"
        case .manual: return "手动排序"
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
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        if title.lowercased().contains(needle) { return true }
        return session.displayAgent.title.lowercased().contains(needle)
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

    /// The one time a row's tail shows, and the one time 最近结束 sorts by:
    /// when the last turn *ended*. A live run has no end yet, so it answers
    /// with its latest activity — the event stream keeps that fresh, which is
    /// what holds a running task at the top of the list where it belongs.
    ///
    /// Display and ordering deliberately share this function: two clocks that
    /// disagree would make the column look wrong even when both are right.
    static func endTime(of session: Session) -> Date {
        if session.displayActivityState == .running {
            // The probe can flip a TUI to running without an agent event
            // landing on `lastActivityAt`, so take whichever stamp is newer:
            // a live row belongs at the top of the list either way.
            return max(session.lastActivityAt, session.runningSince ?? .distantPast)
        }
        return session.lastTurnEndedAt ?? session.lastActivityAt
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
            return ordered(pinned, date: { endTime(of: $0.session) }, ascending: sort.ascending)
                + ordered(rest, date: { endTime(of: $0.session) }, ascending: sort.ascending)
        }
    }

    /// Sort projects inside one already-chosen group (已置顶 / 全部项目).
    /// Manual leaves the drag order alone; the other keys move rows by the
    /// project's creation or its newest ended turn.
    static func sortProjects(_ list: [Workspace], sort: SidebarSort) -> [Workspace] {
        switch sort.key {
        case .manual:
            return list
        case .created:
            return ordered(list, date: \.createdAt, ascending: sort.ascending)
        case .updated:
            return ordered(
                list,
                date: { project in
                    project.taskRows.map { endTime(of: $0.session) }.max() ?? project.createdAt
                },
                ascending: sort.ascending
            )
        }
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
            return ordered(pinned, date: { endTime(of: $0.row.session) }, ascending: effective.ascending)
                + ordered(rest, date: { endTime(of: $0.row.session) }, ascending: effective.ascending)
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
        isNarrowing: Bool,
        showsAll: Bool
    ) -> (familyCount: Int, hiddenTasks: Int) {
        let total = rowCounts.reduce(0, +)
        guard !isNarrowing, !showsAll, rowCounts.count > limit else {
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

    /// The row tail's time: 刚刚 / 12分前 / 2小时前 / 昨天 / 3天前 / 12/5 / 2025/12.
    /// The unit changes at midnight instead of counting hours forever — nobody
    /// converts "23 小时前" in their head, and a column mixing 1小时前 with
    /// 23小时前 reads as noise.
    static func shortTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let diff = max(0, now.timeIntervalSince(date))
        let minutes = Int(diff / 60)
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes)分前" }
        let today = calendar.startOfDay(for: now)
        if date >= today { return "\(Int(diff / 3600))小时前" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), date >= yesterday {
            return "昨天"
        }
        let start = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        if days < 7 { return "\(days)天前" }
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
        if date >= today { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), date >= yesterday {
            return "昨天"
        }
        return "更早"
    }
}
