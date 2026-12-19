import Foundation

/// Cheap on-disk presence check for a git worktree. Two `stat` calls and no
/// git subprocess: a worktree directory that `git worktree remove` (or the
/// Finder) deleted fails the directory check, and one whose `.git` pointer is
/// gone is no longer an attached worktree either.
enum WorktreeDiskProbe {
    static func isPresent(at path: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        return fileManager.fileExists(atPath: path.appendingPathComponent(".git").path)
    }
}

/// Hover-triggered worktree existence check.
///
/// The sidebar deliberately does not poll or watch git: a worktree is only
/// inspected after the pointer rests on its row for `debounce` seconds. The
/// probe runs on a utility task off the main actor, each workspace has at most
/// one probe in flight, and a present result is cached for `ttl` so sweeping
/// the pointer across rows costs no repeated filesystem work. Leaving the row
/// before the debounce ends cancels the probe outright.
@MainActor
final class WorktreeHoverMonitor {
    static let shared = WorktreeHoverMonitor()

    /// How long a positive ("still on disk") answer is reused.
    var ttl: TimeInterval = 4
    /// Dwell required before touching the filesystem.
    var debounce: TimeInterval = 0.12
    /// Test seam — defaults to `WorktreeDiskProbe.isPresent(at:)`.
    var probe: (@Sendable (URL) -> Bool)?
    /// Test seam — defaults to `Date()`.
    var clock: () -> Date = Date.init

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var tokens: [UUID: UUID] = [:]
    private var lastChecked: [UUID: Date] = [:]
    private var callbacks: [UUID: @MainActor (UUID) -> Void] = [:]

    init() {}

    func hoverStarted(id: UUID, path: URL, onMissing: @escaping @MainActor (UUID) -> Void) {
        callbacks[id] = onMissing
        if let last = lastChecked[id], clock().timeIntervalSince(last) < ttl {
            return
        }
        if tasks[id] != nil { return }

        let token = UUID()
        tokens[id] = token
        let probe = self.probe ?? { WorktreeDiskProbe.isPresent(at: $0) }
        let delay = max(0, debounce)
        tasks[id] = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            let present = await Task.detached(priority: .utility) { probe(path) }.value
            guard !Task.isCancelled, let self else { return }
            self.complete(id: id, token: token, present: present)
        }
    }

    func hoverEnded(id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        tokens[id] = nil
        callbacks[id] = nil
    }

    /// Clears every cached answer and pending probe (tests / teardown).
    func reset() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        tokens.removeAll()
        lastChecked.removeAll()
        callbacks.removeAll()
    }

    private func complete(id: UUID, token: UUID, present: Bool) {
        guard tokens[id] == token else { return }
        tokens[id] = nil
        tasks[id] = nil
        lastChecked[id] = clock()
        let callback = callbacks[id]
        callbacks[id] = nil
        if !present { callback?(id) }
    }
}

/// Wires a worktree workspace's hover into `WorktreeHoverMonitor` and closes a
/// vanished worktree straight from the sidebar with a short notice. The row
/// is already gone from disk, so no confirm sheet or `git worktree remove` is
/// involved — this only drops the stale sidebar entry.
@MainActor
enum SidebarWorktreeHover {
    static func update(
        workspace: Workspace,
        store: WorkspaceStore,
        hovering: Bool,
        monitor: WorktreeHoverMonitor = .shared
    ) {
        guard workspace.worktreeParentId != nil else { return }
        if hovering {
            monitor.hoverStarted(id: workspace.id, path: workspace.diskPath) { [weak store, weak workspace] _ in
                guard let store, let workspace,
                      workspace.worktreeParentId != nil,
                      store.workspaces.contains(where: { $0.id == workspace.id })
                else { return }
                let label: String = {
                    if let branch = workspace.worktreeBranch, !branch.isEmpty { return branch }
                    return workspace.title
                }()
                store.closeWorkspace(workspace)
                ReplayNotice.show(
                    String.localizedStringWithFormat(
                        String(localized: "Worktree no longer exists — removed from sidebar: %@", bundle: .ygbxResources),
                        label
                    ),
                    systemName: "arrow.triangle.branch"
                )
            }
        } else {
            monitor.hoverEnded(id: workspace.id)
        }
    }
}
