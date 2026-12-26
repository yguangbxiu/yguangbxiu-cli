import Foundation
import AppKit
import SwiftUI

/// Sidebar circuit 2-second dwell-to-read coordinator.
///
/// Replaces immediate `markUnreadSeen` on row click with prototype `resetReadTimer`:
/// a single cancellable one-shot `DispatchWorkItem` (never `setInterval`/Timer.publish),
/// armed only while the task is actively watched (selected, on-screen, app frontmost and not hidden).
/// When the timer fires, `unread` clears and `CircuitOrderBook` pins `deferAnchors` so the row stays
/// where it is until selection moves away — then `settleDeferredOrders` restores urgency order.
@MainActor
@Observable
final class SidebarCircuitReadCoordinator {
    static let shared = SidebarCircuitReadCoordinator()

    private final class ResourceBag: @unchecked Sendable {
        var timer: DispatchWorkItem?
        var orderTimer: DispatchWorkItem?
        var tokens: [NSObjectProtocol] = []
        deinit {
            timer?.cancel()
            orderTimer?.cancel()
            let center = NotificationCenter.default
            for token in tokens { center.removeObserver(token) }
        }
    }

    private nonisolated let bag = ResourceBag()
    private var timer: DispatchWorkItem? {
        get { bag.timer }
        set { bag.timer = newValue }
    }
    /// One-shot wake-up for the earliest armed order commit (tasks or folders).
    private var orderTimer: DispatchWorkItem? {
        get { bag.orderTimer }
        set { bag.orderTimer = newValue }
    }
    private var observers: [NSObjectProtocol] {
        get { bag.tokens }
        set { bag.tokens = newValue }
    }

    private(set) var book = CircuitOrderBook()
    /// Flat-list stabilizers keyed by group ("folders.pinned" / "folders.others" / "conversations").
    private(set) var folderOrders: [String: SidebarOrderStabilizer] = [:]
    private weak var storeRef: WorkspaceStore?
    private weak var sessionRef: Session?
    private weak var workspaceRef: Workspace?

    /// Injectable so tests can simulate app blur/hide deterministically without sleeping 2s.
    var isAppFrontmostOverride: (() -> Bool)? = nil

    init(observeLifecycle: Bool = true) {
        guard observeLifecycle else { return }
        let center = NotificationCenter.default
        let resumeNames: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didUnhideNotification,
        ]
        for name in resumeNames {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resetReadTimer()
                }
            })
        }
        let pauseNames: [Notification.Name] = [
            NSApplication.didResignActiveNotification,
            NSApplication.didHideNotification,
        ]
        for name in pauseNames {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.clearReadTimer()
                }
            })
        }
    }

    // MARK: - Pure order facade for views

    func displayedIDs(projectId: UUID, baseIDs: [UUID], tiers: [UUID: Int], pinnedIDs: Set<UUID> = []) -> [UUID] {
        book.displayedIDs(projectId: projectId, baseIDs: baseIDs, tiers: tiers, pinnedIDs: pinnedIDs)
    }

    func syncProjectTiers(
        projectId: UUID,
        baseIDs: [UUID],
        tiers: [UUID: Int],
        pinnedIDs: Set<UUID>,
        selectedId: UUID?
    ) {
        var next = book
        next.noteTiers(
            projectId: projectId,
            baseIDs: baseIDs,
            newTiers: tiers,
            selectedId: selectedId,
            pinnedIDs: pinnedIDs
        )
        book = next
        armOrderCommitTimer()
    }

    // MARK: - Flat list (folders / 会话) stabilization

    /// Display order for one flat group — pure read, safe from a view body.
    func displayedFolderOrder(group: String, computed: [UUID]) -> [UUID] {
        folderOrders[group]?.display(computed) ?? computed
    }

    /// The folder order the sidebar actually draws (per-group stabilizers applied),
    /// so `⌥⌘N` counts the rows on screen, not the raw recency order.
    func displayedFolders(
        _ groups: SidebarListRules.FolderGroups,
        stabilize: Bool
    ) -> [Workspace] {
        guard stabilize else { return groups.ordered }
        let byId = Dictionary(uniqueKeysWithValues: groups.ordered.map { ($0.id, $0) })
        let pinned = displayedFolderOrder(
            group: "folders.pinned", computed: groups.pinned.map(\.workspace.id)
        )
        let others = displayedFolderOrder(
            group: "folders.others", computed: groups.others.map(\.workspace.id)
        )
        return (pinned + others).compactMap { byId[$0] }
    }

    /// Records the latest computed order for a group. Call from `.task(id:)`,
    /// not from body: it mutates observable state.
    func syncFolderOrder(group: String, computed: [UUID]) {
        var st = folderOrders[group] ?? SidebarOrderStabilizer()
        let before = st
        st.sync(computed, now: Date())
        if st != before {
            var next = folderOrders
            next[group] = st
            folderOrders = next
        }
        armOrderCommitTimer()
    }

    /// Release every flat-list stabilizer so the next render shows the computed
    /// truth. User-driven changes (sort toggle, drag reorder) call this: the
    /// drag's order must land where the user placed it, not behind a settle
    /// window armed by some earlier recency event.
    func settleFolderOrders() {
        clearFolderOrder(groups: Array(folderOrders.keys))
    }

    /// Reset one or more groups: drop armed moves and forget the frozen order.
    /// An empty stabilizer passes the computed order through and re-arms from
    /// the next sync.
    func clearFolderOrder(groups: [String]) {
        var next = folderOrders
        var touched = false
        for key in groups {
            guard let st = next[key], st.pendingTarget != nil || !st.committed.isEmpty else { continue }
            next[key] = SidebarOrderStabilizer()
            touched = true
        }
        if touched {
            folderOrders = next
            armOrderCommitTimer()
        }
    }

    /// One-shot re-render when the earliest armed order becomes due.
    private func armOrderCommitTimer() {
        orderTimer?.cancel()
        orderTimer = nil
        let now = Date()
        var deadlines: [Date] = []
        if let due = book.nextPendingDeadline { deadlines.append(due) }
        for st in folderOrders.values {
            if let due = st.pendingDue { deadlines.append(due) }
        }
        guard let due = deadlines.min() else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.commitPendingOrders()
            }
        }
        orderTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due.timeIntervalSince(now)), execute: item)
    }

    private func commitPendingOrders() {
        orderTimer = nil
        let now = Date()
        var changed = false
        var next = book
        if next.applyPendingOrders(now: now) { changed = true }
        var nextFolders = folderOrders
        for key in Array(nextFolders.keys) where nextFolders[key]?.applyPending(now: now) == true {
            changed = true
        }
        if changed {
            book = next
            folderOrders = nextFolders
        }
        armOrderCommitTimer()
    }

    // MARK: - Selection & dwell timer

    func selectTask(_ session: Session, in workspace: Workspace, store: WorkspaceStore) {
        settleAndSelect(session.id)
        store.focusTask(session, in: workspace, markingUnreadSeen: false)
        storeRef = store
        sessionRef = session
        workspaceRef = workspace
        resetReadTimer()
    }

    /// Called when the active tab changes outside `selectTask` (center pane click, ⌘1..9, locate…).
    func externalActiveChange(to session: Session?, in workspace: Workspace, store: WorkspaceStore) {
        if sessionRef === session, book.selectedId == session?.id { return }
        settleAndSelect(session?.id)
        storeRef = store
        sessionRef = session
        workspaceRef = workspace
        resetReadTimer()
    }

    func settleAndSelect(_ id: UUID?) {
        var next = book
        next.setSelected(id)
        book = next
    }

    /// Release a project's read-deferred order so an explicit pin reorder lands immediately.
    func settleOrder(projectId: UUID) {
        var next = book
        next.clearDeferredOrder(projectId: projectId)
        book = next
    }

    func clearReadTimer() {
        timer?.cancel()
        timer = nil
    }

    func isWatching(session: Session, workspace: Workspace) -> Bool {
        if let provider = isAppFrontmostOverride {
            if !provider() { return false }
        } else {
            guard NSApplication.shared.isActive, !NSApplication.shared.isHidden else { return false }
        }
        return book.selectedId == session.id
            && sessionRef === session
            && workspace.activeSession?.id == session.id
    }

    /// Prototype `resetReadTimer`: clears old timeout and arms a single 2s one-shot.
    func resetReadTimer() {
        clearReadTimer()
        guard let session = sessionRef, let workspace = workspaceRef,
              session.unseenResultCount > 0,
              isWatching(session: session, workspace: workspace)
        else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.fireReadTimer()
            }
        }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + SidebarCircuitModel.minReadDwellSeconds, execute: item)
    }

    /// Executes the timeout body; separated for deterministic unit tests.
    func fireReadTimer() {
        timer = nil
        guard let session = sessionRef, let workspace = workspaceRef, let store = storeRef,
              session.unseenResultCount > 0,
              isWatching(session: session, workspace: workspace)
        else { return }

        store.markUnreadSeen(for: session)

        // Prototype `handleStateChange(current, true)`: clear unread while keeping DOM position
        // until `setSelected` moves on.
        let topLevel = topLevelSortedIDs(in: workspace, store: store)
        var newTiers: [UUID: Int] = [:]
        for row in workspace.taskRows {
            newTiers[row.id] = SidebarCircuitModel.tier(for: SidebarCircuitModel.profile(for: row.session))
        }
        var next = book
        next.noteExplicitStateChange(
            projectId: workspace.id,
            baseIDs: topLevel,
            newTiers: newTiers,
            selectedId: session.id,
            tierChanged: true,
            taskId: session.id,
            pinnedIDs: Set(topLevelRows(in: workspace).filter { $0.session.isPinned }.map(\.id))
        )
        book = next
        armOrderCommitTimer()
    }

    private func topLevelRows(in workspace: Workspace) -> [TaskRow] {
        let all = workspace.taskRows
        let liveMainIds = Set(all.compactMap { $0.session.parentId == nil ? $0.id : nil })
        return all.filter { row in
            guard let pid = row.session.parentId else { return true }
            return !liveMainIds.contains(pid)
        }
    }

    private func topLevelSortedIDs(in workspace: Workspace, store: WorkspaceStore) -> [UUID] {
        SidebarListRules.sortTasks(topLevelRows(in: workspace), sort: store.sidebarSort).map(\.id)
    }

    var hasPendingTimerForTesting: Bool { timer != nil }
}
