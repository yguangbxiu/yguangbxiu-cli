import Foundation

extension Notification.Name {
    /// Posted when the task switcher is already open and its shortcut is
    /// pressed again: the open panel advances its selection one row.
    static let ygbxTaskSwitcherAdvance = Notification.Name("ygbx.taskSwitcher.advance")
}

/// How urgently a task wants the user, in the order ⌥⌘N walks them.
/// Declaration order is priority: waiting for the user first, then unread
/// results, failures, running work, and finally quiet tasks.
enum TaskSwitchPriority: Int, Comparable, Sendable {
    case attention = 0
    case unread = 1
    case failed = 2
    case running = 3
    case idle = 4

    static func < (lhs: TaskSwitchPriority, rhs: TaskSwitchPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

extension SidebarRowStatus {
    var switchPriority: TaskSwitchPriority {
        switch self {
        case .approval, .input: return .attention
        case .unread: return .unread
        case .failure: return .failed
        case .running, .serving: return .running
        case .done, .idle: return .idle
        }
    }
}

/// App-wide most-recently-used task order. One instance shared by every
/// window's `WorkspaceStore`; memory only (a relaunch rebuilds from the
/// first switch), keyed by session id. Stale ids are pruned whenever the
/// switcher reads the live task list, so archiving a task cannot leave a
/// ghost entry behind.
@MainActor
final class TaskMRU {
    static let shared = TaskMRU()

    private(set) var order: [UUID] = []
    private var touchedAt: [UUID: Date] = [:]
    /// Long enough to cover a busy day of tasks, short enough that a leaked
    /// id cannot grow the list without bound.
    private let capacity = 50

    init() {}

    func touch(_ sessionId: UUID, at date: Date = Date()) {
        order.removeAll { $0 == sessionId }
        order.insert(sessionId, at: 0)
        if order.count > capacity {
            order.removeLast(order.count - capacity)
        }
        touchedAt[sessionId] = date
    }

    func lastTouchedAt(_ sessionId: UUID) -> Date? { touchedAt[sessionId] }

    /// Drop ids that no longer name a live task. Called on every switcher
    /// read with the ids the caller actually found.
    func prune(keeping validIds: Set<UUID>) {
        guard order.contains(where: { !validIds.contains($0) })
            || touchedAt.keys.contains(where: { !validIds.contains($0) })
        else { return }
        order.removeAll { !validIds.contains($0) }
        touchedAt = touchedAt.filter { validIds.contains($0.key) }
    }

    func reset() {
        order.removeAll()
        touchedAt.removeAll()
    }
}

/// One live task as the switcher sees it — title, project, agent and status
/// resolved once so the panel, the MRU jump and the attention jump all read
/// the same facts.
@MainActor
struct TaskSwitchEntry: Identifiable, Equatable {
    let id: UUID
    let windowId: UUID
    let workspaceId: UUID
    let title: String
    let projectTitle: String
    let agent: AgentTemplate
    let status: SidebarRowStatus
    let lastFocusedAt: Date
    let isCurrent: Bool

    var priority: TaskSwitchPriority { status.switchPriority }

    var subtitle: String {
        "\(projectTitle) · \(status.label)"
    }
}

@MainActor
enum TaskSwitchIndex {
    /// One window's store, keyed by the id palette items route back to.
    struct WindowTasks {
        let windowId: UUID
        let store: WorkspaceStore
    }

    /// Every live task across every window, in stable display order:
    /// windows in the caller's order, workspaces in store order, tasks in
    /// the sidebar's own row order (main tasks followed by their side tasks).
    static func entries(
        windows: [WindowTasks],
        currentSessionId: UUID?,
        mru: TaskMRU = .shared
    ) -> [TaskSwitchEntry] {
        var out: [TaskSwitchEntry] = []
        for window in windows {
            let store = window.store
            for workspace in store.workspaces {
                let rows = workspace.taskRows
                let titles = TaskTitles.titles(for: rows, in: workspace)
                for row in rows {
                    let session = row.session
                    out.append(TaskSwitchEntry(
                        id: session.id,
                        windowId: window.windowId,
                        workspaceId: workspace.id,
                        title: titles[row.id] ?? TaskTitles.displayName(for: session),
                        projectTitle: workspace.title,
                        agent: session.displayAgent,
                        status: status(of: session),
                        lastFocusedAt: mru.lastTouchedAt(session.id) ?? session.lastActivityAt,
                        isCurrent: session.id == currentSessionId
                    ))
                }
            }
        }
        mru.prune(keeping: Set(out.map(\.id)))
        return out
    }

    /// The status word the switcher shows, with the priority order ⌥⌘N
    /// walks: waiting on the user, then unread results, failures, running
    /// work, and finally quiet tasks. Deliberately its own precedence rather
    /// than `SidebarRowStatus(session:)`'s — an unread result outranks a
    /// failed command here because reading it is what the user owes first.
    static func status(of session: Session) -> SidebarRowStatus {
        let activity = SessionActivityReadout(session: session)
        if activity.state == .attention {
            let kind = AgentStatusPresentation.attentionKind(from: session.programStatusPhase)
            return kind == .question ? .input : .approval
        }
        if session.unseenResultCount > 0 { return .unread }
        if activity.hasFailure { return .failure }
        if activity.state == .running { return activity.isServing ? .serving : .running }
        if activity.isDone { return .done }
        return .idle
    }

    /// Panel order: the current task pinned to the top, then most recently
    /// used first, then anything the MRU has not seen yet in stable order.
    static func mruOrdered(
        _ entries: [TaskSwitchEntry],
        mru: TaskMRU = .shared
    ) -> [TaskSwitchEntry] {
        let current = entries.filter(\.isCurrent)
        let rest = entries.filter { !$0.isCurrent }
        var rank: [UUID: Int] = [:]
        for (index, id) in mru.order.enumerated() where rank[id] == nil {
            rank[id] = index
        }
        let orderedRest = rest.enumerated().sorted { lhs, rhs in
            let l = rank[lhs.element.id] ?? Int.max
            let r = rank[rhs.element.id] ?? Int.max
            if l != r { return l < r }
            return lhs.offset < rhs.offset
        }.map(\.element)
        return current + orderedRest
    }

    /// Switch to the task the user was on before the current one. In MRU order
    /// the current task sits first, so the second row is the answer; when
    /// the MRU has no history yet the stable order supplies a neighbour so
    /// the shortcut still does something on a fresh launch.
    static func previousTask(
        in entries: [TaskSwitchEntry],
        currentSessionId: UUID?,
        mru: TaskMRU = .shared
    ) -> TaskSwitchEntry? {
        let ordered = mruOrdered(entries, mru: mru)
        guard ordered.count > 1 else { return nil }
        if let first = ordered.first, first.isCurrent {
            return ordered.dropFirst().first
        }
        if let idx = ordered.firstIndex(where: { $0.id == currentSessionId }) {
            return ordered[(idx + 1) % ordered.count]
        }
        return ordered.first
    }

    /// ⌥⌘N: the next task that wants attention, cycling through the
    /// neediest tier first (attention → unread → failed → running). Quiet
    /// tasks are skipped; nil means nothing is waiting on the user.
    static func nextAttention(
        in entries: [TaskSwitchEntry],
        currentSessionId: UUID?
    ) -> TaskSwitchEntry? {
        let sorted = entries.enumerated().sorted { lhs, rhs in
            if lhs.element.priority != rhs.element.priority {
                return lhs.element.priority < rhs.element.priority
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        guard !sorted.isEmpty else { return nil }
        let start = sorted.firstIndex(where: { $0.id == currentSessionId }).map {
            ($0 + 1) % sorted.count
        } ?? 0
        for step in 0..<sorted.count {
            let candidate = sorted[(start + step) % sorted.count]
            if candidate.id == currentSessionId { continue }
            if candidate.priority != .idle { return candidate }
        }
        return nil
    }

    /// Panel rows for the task switcher. They reuse the `.tab` palette kind
    /// so `sessionId(from:)` stays the single way back to the session; the
    /// switcher routes them through `activateTask` instead of the palette's
    /// workspace/tab jump.
    static func paletteItems(
        from entries: [TaskSwitchEntry],
        now: Date = Date()
    ) -> [PaletteItem] {
        entries.map { entry in
            PaletteItem(
                id: "task-\(entry.id.uuidString)",
                title: entry.title,
                subtitle: entry.subtitle,
                kind: .tab(sessionId: entry.id, workspaceId: entry.workspaceId, windowId: entry.windowId),
                symbol: entry.agent.symbol,
                iconAsset: entry.agent.iconAsset,
                keywords: [entry.projectTitle],
                group: nil,
                badge: entry.isCurrent ? String(localized: "Current", bundle: .ygbxResources) : nil,
                trailing: SidebarListRules.shortTime(entry.lastFocusedAt, now: now)
            )
        }
    }

    static func sessionId(from item: PaletteItem) -> UUID? {
        if case .tab(let sessionId, _, _) = item.kind { return sessionId }
        return nil
    }
}
