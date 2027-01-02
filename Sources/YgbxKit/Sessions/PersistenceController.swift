import Foundation

/// Everything `PersistenceController.snapshot` needs to build a
/// `PersistedState`. A plain value captured on the main actor from the store,
/// so snapshot construction no longer reaches into `WorkspaceStore` from
/// another file (and S-3 can later hand this value to a background task).
struct PersistenceSnapshotSource {
    var workspaces: [Workspace]
    var activeWorkspaceId: UUID?
    var sidebarMode: SidebarMode
    var rightSidebarMode: SidebarMode
    var rightSidebarContent: RightSidebarContent
    var sidebarWidth: CGFloat
    var rightSidebarWidth: CGFloat
    var collapsedInfoSections: Set<String>
    var sidebarSort: SidebarSort
    var sidebarSortMemory: [SidebarViewDimension: SidebarSort]
    var sidebarViewDimension: SidebarViewDimension
    var sidebarFilter: SidebarTaskFilter
    var sidebarCollapsedFolderIds: Set<UUID>
    var closedArchives: [ClosedWorkspaceArchive]
    var virtualWorkspaces: [VirtualWorkspace]
    var sidebarEntryOrder: [UUID]
    var sidebarTaskOrder: [UUID: [UUID]]
}

/// Owns a store's debounced persistence pipeline (S-5 阶段 3):
/// `scheduleSave` coalesces mutation bursts into one write, `flushPersistence`
/// drains a pending save synchronously for close / quit, and `snapshot()`
/// builds the `PersistedState` that goes to disk.
///
/// Extracted from `WorkspaceStore` so a later S-3 step (off-main snapshot
/// construction / per-window sharding) stays local to this file; the store
/// keeps `scheduleSave()` / `flushPersistence()` as thin forwarding entry
/// points.
@MainActor
final class PersistenceController {
    private let persistence: any Persistence
    /// Debounce before a scheduled save writes. Injectable so tests can drive
    /// it without waiting a full second.
    private let debounceNanoseconds: UInt64
    /// Set once by the owning store right after construction. Weak: the store
    /// owns this controller, so the reference must not form a cycle.
    private weak var store: WorkspaceStore?
    private(set) var pendingSave: Task<Void, Never>?

    init(persistence: any Persistence, debounceNanoseconds: UInt64 = 1_000_000_000) {
        self.persistence = persistence
        self.debounceNanoseconds = debounceNanoseconds
    }

    func attach(store: WorkspaceStore) {
        self.store = store
    }

    /// Debounced persistence of the whole snapshot — every mutation site
    /// funnels here. A torn-down store never re-arms: after a red-button close
    /// `removeWindow` has dropped the slot, and a late AppKit notification or
    /// a click on the still-visible dead window would otherwise upsert it
    /// back. ⌘Q's drain loses nothing to this — its post-drain
    /// `flushPersistence` is ungated and snapshots the live state.
    func scheduleSave() {
        guard let store, !store.isTerminated else { return }
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self, weak store] in
            try? await Task.sleep(nanoseconds: self?.debounceNanoseconds ?? 1_000_000_000)
            guard let self, store != nil, !Task.isCancelled,
                  let state = self.snapshot() else { return }
            self.persistence.save(state)
        }
    }

    /// Cancels a pending debounced save without writing (store teardown).
    func cancelPending() {
        pendingSave?.cancel()
        pendingSave = nil
    }

    /// Writes the live state now and waits for it to reach disk. The write
    /// itself runs off-main (P1-2); `flush()` waits so a closing window's
    /// state lands before the process can exit.
    func flushPersistence() {
        cancelPending()
        // A missing store means the window is already gone — never write a
        // placeholder state over the real one on disk.
        if let state = snapshot() {
            persistence.save(state)
        }
        persistence.flush()
    }

    /// Builds the persisted state from the store's live state. Main-actor only:
    /// it reads `@Observable` model objects. Returns nil once the store is
    /// gone, so callers skip the save instead of writing an empty state.
    func snapshot() -> PersistedState? {
        guard let store else { return nil }
        return Self.makeSnapshot(from: store.persistenceSnapshotSource)
    }

    /// Pure transformation of the captured source into the on-disk shape.
    static func makeSnapshot(from source: PersistenceSnapshotSource) -> PersistedState {
        let defaultSort = SidebarSort(key: .updated, ascending: false)
        let isDefaultSort = source.sidebarSort == defaultSort
        let rememberedSorts = source.sidebarSortMemory.filter { $0.value != defaultSort }
        let sortByDimension: [String: PersistedSidebarSort]? = rememberedSorts.isEmpty
            ? nil
            : Dictionary(uniqueKeysWithValues: rememberedSorts.map { dimension, sort in
                (
                    dimension.rawValue,
                    PersistedSidebarSort(key: sort.key.rawValue, ascending: sort.ascending)
                )
            })
        let persistedGroups = persistedVirtualWorkspaces(source.virtualWorkspaces)
        let persistedOrder: [UUID]? = persistedGroups == nil
            ? nil
            : VirtualWorkspaceRules.normalizedEntryOrder(
                source.sidebarEntryOrder,
                workspaces: source.workspaces,
                groups: source.virtualWorkspaces
            )
        let liveWorkspaceIds = Set(source.workspaces.map(\.id))
        let persistedTaskOrder: [String: [UUID]]? = {
            var out: [String: [UUID]] = [:]
            for (workspaceId, order) in source.sidebarTaskOrder where liveWorkspaceIds.contains(workspaceId) && !order.isEmpty {
                out[workspaceId.uuidString] = order
            }
            return out.isEmpty ? nil : out
        }()
        return PersistedState(
            workspaces: source.workspaces.map(PersistedWorkspace.init),
            activeWorkspaceId: source.activeWorkspaceId,
            sidebarMode: source.sidebarMode,
            rightSidebarMode: source.rightSidebarMode,
            rightSidebarContent: source.rightSidebarContent,
            sidebarWidth: Double(source.sidebarWidth),
            rightSidebarWidth: Double(source.rightSidebarWidth),
            collapsedInfoSections: source.collapsedInfoSections.isEmpty
                ? nil
                : source.collapsedInfoSections.sorted(),
            sidebarSortKey: isDefaultSort ? nil : source.sidebarSort.key.rawValue,
            sidebarSortAscending: isDefaultSort ? nil : source.sidebarSort.ascending,
            sidebarSortByDimension: sortByDimension,
            sidebarViewDimension: source.sidebarViewDimension == .project
                ? nil
                : source.sidebarViewDimension.rawValue,
            sidebarFilter: source.sidebarFilter == .all ? nil : source.sidebarFilter.rawValue,
            sidebarCollapsedFolderIds: source.sidebarCollapsedFolderIds.isEmpty
                ? nil
                : source.sidebarCollapsedFolderIds.sorted { $0.uuidString < $1.uuidString },
            closedArchives: source.closedArchives.isEmpty
                ? nil
                : source.closedArchives,
            virtualWorkspaces: persistedGroups,
            sidebarFolderOrder: persistedOrder,
            sidebarTaskOrder: persistedTaskOrder
        )
    }

    /// On-disk virtual workspaces: groups sorted by uuid string for a stable
    /// file, each group's `workspaceIds` kept in user order. Omitted entirely
    /// while none exist so unused state files stay byte-identical.
    private static func persistedVirtualWorkspaces(
        _ virtualWorkspaces: [VirtualWorkspace]
    ) -> [PersistedVirtualWorkspace]? {
        let groups = virtualWorkspaces
            .filter { !$0.workspaceIds.isEmpty }
            .sorted { $0.id.uuidString < $1.id.uuidString }
            .map { group in
                PersistedVirtualWorkspace(
                    id: group.id,
                    name: group.name,
                    color: group.color.rawValue,
                    collapsed: group.collapsed,
                    workspaceIds: group.workspaceIds,
                    pinned: group.isPinned ? true : nil,
                    createdAt: group.createdAt
                )
            }
        return groups.isEmpty ? nil : groups
    }
}
