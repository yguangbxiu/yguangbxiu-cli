import AppKit
import Foundation
import Observation
import os


/// Active folder changed — menu rows scoped to the current project's saved
/// commands rebuild from it (AppDelegate observes).
extension Notification.Name {
    static let ygbxActiveWorkspaceChanged = Notification.Name("ygbx.workspace.activated")
}

extension Array {
    /// Step `direction` from `current`, wrapping at both ends. Used by tab
    /// and pane cycling. Direction can be any non-zero `Int`; positive walks
    /// forward, negative walks backward. Returns 0 for an empty array so
    /// callers can index without bounds checks (subscripting into an empty
    /// array would still trap, so guard `!isEmpty` before subscripting).
    func cyclicIndex(from current: Int, step direction: Int) -> Int {
        guard !isEmpty else { return 0 }
        return ((current + direction) % count + count) % count
    }
}

/// True iff `url` points at a directory that currently exists on disk.
func isDirectory(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
}

/// Returns `path` as a directory URL if it exists, otherwise the user's
/// home dir. The fallback prevents ygbx from spawning a shell at a deleted
/// project path (deleted between sessions, externally unmounted disk),
/// which manifests as the new tab dying with a confusing one-line error.
func resolvedSpawnCwd(_ path: String) -> URL {
    let url = URL(fileURLWithPath: path)
    return isDirectory(url) ? url : URL(fileURLWithPath: NSHomeDirectory())
}

/// ygbx's one canonical form for on-disk path identity: shells report the
/// LOGICAL cwd, workspaces may hold either spelling, so equality checks must
/// resolve symlinks (`/tmp` vs `/private/tmp`) before comparing. Shared by
/// the file tree's re-rooting and the CLI's workspace matching — a drift
/// here is "opening the same project stacks new workspaces".
func canonicalDiskPath(_ url: URL) -> URL {
    url.resolvingSymlinksInPath().standardizedFileURL
}

/// "`path` is `root` or lies inside it", on already-standardized absolute
/// paths. The sibling trap (`/a/bc` is not inside `/a/b`) lives here once;
/// so does the root-of-the-disk case, which the prefix form alone would
/// spell as `//`.
func pathIsInside(_ path: String, root: String) -> Bool {
    root == "/" ? path.hasPrefix("/") : path == root || path.hasPrefix(root + "/")
}

/// macOS keeps `/tmp`, `/var`, `/etc` as symlinks into `/private`. Foundation
/// strips that prefix when it resolves a path; the kernel's `getcwd` — what
/// an agent records — keeps it. The other spelling of a path under those
/// dirs, nil elsewhere.
func privateSpelling(of path: String) -> String? {
    ["/tmp", "/var", "/etc"].contains { pathIsInside(path, root: $0) } ? "/private" + path : nil
}

/// Trims a title string; blank or whitespace-only input collapses to `nil`.
/// Shared by the manual-rename paths and the OSC-title observer so "empty
/// means no title" stays one rule.
func normalizedTitle(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// `NSHomeDirectory()` re-resolves through Foundation on every call and cannot
/// change while the process lives. `Session.title` and `Workspace.title` both
/// compare against it, and those run on every sidebar / agent-panel row render,
/// so resolve it once — it was the single largest cost in either title.
let homeDirectoryPath = NSHomeDirectory()

/// Flattens a value that is about to become ONE line of a newline-joined
/// string. Titles arrive from OSC sequences and from hand-written
/// settings.json, and `normalizedTitle` only trims the ends — an interior
/// newline survives it. Every other render site is a `Text(...).lineLimit(1)`
/// that collapses newlines on its own; a tooltip whose line count carries
/// meaning is the one place that has to do it explicitly.
func singleLine(_ raw: String) -> String {
    raw.split(whereSeparator: \.isNewline)
        .joined(separator: " ")
        .trimmingCharacters(in: .whitespaces)
}

/// Two-state sidebar visibility: open or collapsed. `next` flips between them,
/// so one click either shows the panel or takes it away — there is no
/// intermediate width to land on.
///
/// An older build had a third `compact` state (a fixed-width, icon-only rail).
/// It is gone on purpose; `init(from:)` folds that persisted value into
/// `.full`, because a raw value the enum no longer knows would fail the whole
/// `state.json` decode and take every workspace in the window with it.
enum SidebarMode: String, Codable, Equatable, Sendable {
    case full
    case hidden

    var next: SidebarMode {
        self == .full ? .hidden : .full
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        // Unknown / retired values (only ever `compact`) restore as open:
        // visible is the recoverable outcome, losing state is not.
        self = SidebarMode(rawValue: raw) ?? .full
    }
}

/// What the right sidebar shows. It now has a single page: on-disk session
/// history, which is the one thing the left sidebar's live task list cannot
/// replace. Live agents belong to the left sidebar's 会话 view (cross-window
/// status lives in the menu bar); active-tab details are an on-demand popover
/// from the center header's `ⓘ`, not a second right-panel page.
/// Folder files live in the center column's Files / Git tab view, not here.
enum RightSidebarContent: String, Codable, Equatable, Sendable, CaseIterable {
    case history

    /// State files from builds with `"files"` / `"agents"` / `"info"` pages
    /// carry those retired values. Decode them as `.history` instead of
    /// failing the whole persisted state.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .history
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

@MainActor
@Observable
final class WorkspaceStore {
    private(set) var workspaces: [Workspace] = []
    /// Archived tasks belonging to folders whose rows are gone. Survives
    /// close/reopen and app relaunch; the global 已归档 fold lists these too.
    private(set) var closedWorkspaceArchives: [ClosedWorkspaceArchive] = []
    private(set) var activeWorkspaceId: UUID?
    /// Whether ygbx is frontmost, for the 待查看 rule "a result landing on the
    /// row you are looking at has been read". Injectable because the honest
    /// answer in a test process depends on whether some unrelated test happened
    /// to launch `NSApplication` — a real app is always frontmost when the user
    /// is reading it, a test bundle never is.
    @ObservationIgnored
    var isAppFrontmost: @MainActor () -> Bool = { NSApp?.isActive ?? true }
    /// Session id currently being dragged in any pane's tab bar. Shared across
    /// all `TabBarView` instances so target panes can show drop indicators
    /// even when the source lives in a different pane.
    private(set) var draggingTabId: UUID?
    /// Shared Git workspace state: the Files/Git top-bar actions (refresh,
    /// pull, push) and the Git tab must observe the same snapshot/busy state.
    let gitWorkspace = GitWorkspaceState()
    var sidebarMode: SidebarMode = .full
    /// Right-side agent-overview sidebar — per-window collapse state, sharing
    /// the left sidebar's two modes (full / hidden). The content is
    /// the global `AgentMonitor`; each window toggles its own panel. Defaults
    /// to hidden since it's opt-in.
    var rightSidebarMode: SidebarMode = .hidden
    /// Sidebar dimension — the prototype's 项目 / 会话 segmented control.
    /// Persisted per window, so a relaunch comes back in the same view.
    var sidebarViewDimension: SidebarViewDimension = .project
    /// Active status chip. Persisted per window.
    var sidebarFilter: SidebarTaskFilter = .all
    /// Search needle. Runtime-only, but owned by the store so hiding the
    /// sidebar or switching to the file tree does not wipe what was typed.
    var sidebarQuery = ""
    /// True while the sidebar's search field owns the keyboard. `PaneView`
    /// consults this so a click on the terminal can take focus OUT of the
    /// sidebar, while the terminal's own find bar / composer keeps its
    /// existing "don't steal my caret" behaviour.
    var sidebarSearchFocused = false
    /// What this search is allowed to look at. `⌘F` and bare typing narrow it
    /// to the folder you are in, `⌘⇧F` opens it to every folder. Runtime-only,
    /// like the query it belongs to.
    var sidebarSearchScope: SidebarSearchScope = .all
    /// Focus request for the header's field. Every `⌘F` / `⌘⇧F` / bare-typed
    /// character bumps this by one, so repeated presses re-focus even though
    /// the field itself never changed.
    private(set) var sidebarSearchFocusRequest = 0
    /// The search cursor (↑↓). While the list is narrowing this is the *only*
    /// selected state — the live current task steps back into the background
    /// until the search ends. Id rather than row index so a re-filter cannot
    /// silently slide the cursor onto a different row.
    var sidebarSearchSelectionId: UUID?
    /// Sort selection for the current dimension, plus one remembered pair per
    /// dimension — the prototype's `sortMemory`. Both dimensions start on
    /// 最近结束 ↓: "which one ended last" is what the task row tail is read
    /// for. Top-level folder order is always the shared manual drag order
    /// (`sidebarEntryOrder`); task activity never reshuffles folders.
    var sidebarSortKey: SidebarSortKey = .updated
    var sidebarSortAscending = false
    private var sidebarSortMemory: [SidebarViewDimension: SidebarSort] = [
        .project: SidebarSort(key: .updated, ascending: false),
        .conversation: SidebarSort(key: .updated, ascending: false),
    ]
    /// Folded folders in the sidebar (the disclosure next to each project
    /// row). Persisted so a relaunch keeps the same folders closed. When a
    /// state file has no saved set yet, restore folds every folder except the
    /// active one — a cold start only opens the folder whose content is on
    /// screen.
    var sidebarCollapsedFolderIds: Set<UUID> = []
    /// Main-task ids whose side-task block is folded. Runtime-only: never
    /// written to state.json, so a relaunch starts with every side-task block
    /// open (same as the old per-view state). Lives in the store so the
    /// header's 展开全部 / 收起全部 can reach every folder's task tree and a
    /// folder fold no longer forgets which task blocks were closed.
    var sidebarCollapsedTaskIds: Set<UUID> = []
    /// Pure sidebar group containers. Membership only — no workspace is
    /// created, closed, moved on disk or re-parented by any of these.
    private(set) var virtualWorkspaces: [VirtualWorkspace] = []
    /// Shared manual order for top-level folders and virtual workspaces.
    /// Real workspace ids stay in this list while they live inside a group so
    /// moving one back out returns at its old relative slot.
    private(set) var sidebarEntryOrder: [UUID] = []
    /// Manual drag order for tasks, per workspace. One flat list per folder
    /// (main tasks with their side tasks interleaved in display order).
    /// Missing ids fall back to the natural `taskRows` order, so new tasks
    /// land at the end and archived ones drop out on their own.
    private(set) var sidebarTaskOrder: [UUID: [UUID]] = [:]

    // MARK: - 侧栏渲染路径的磁盘探测缓存 (P0-2 / P0-3)

    /// The probe caches themselves live in `GitStatusCoordinator` (S-5 阶段 2);
    /// these read-only forwarders keep the store-side probes working. They are
    /// `@Observable` reads on the coordinator, so a view body that calls them
    /// is still invalidated when a probe lands.
    var gitRepoAvailability: [String: Bool] { gitStatusCoordinator.gitRepoAvailability }
    /// "workspace.id|repoRoot" → linked-worktree probe.
    var linkedWorktreeProbes: [String: LinkedWorktreeProbe] { gitStatusCoordinator.linkedWorktreeProbes }
    /// Memoized DSH history projection per workspace id.
    @ObservationIgnored var dshProjectionMemo: [UUID: DshProjectionMemo] = [:]
    /// Source of the shared DSH history scan for the sidebar projection.
    /// Production reads `AgentSessionHistory.shared` (so the projection
    /// still observes the shared scan); tests inject a fixed list + counter.
    @ObservationIgnored var dshHistoryProvider: @MainActor () -> (records: [AgentSessionRecord], generation: Int) = {
        (AgentSessionHistory.shared.records, AgentSessionHistory.shared.recordsGeneration)
    }
    /// Canonical spelling per on-disk path string (symlink resolution memo
    /// for archive path matching — `canonicalDiskPath` is a filesystem call).
    @ObservationIgnored var canonicalPathMemo: [String: String] = [:]

    var sidebarSort: SidebarSort {
        SidebarSort(key: sidebarSortKey, ascending: sidebarSortAscending)
    }

    // MARK: - 批量选择 (bulk selection)

    /// True while the sidebar is gathering tasks for a batch archive / delete.
    /// Runtime-only, like the filter and the query: a relaunch never comes back
    /// in a mode where a stray click changes what a toolbar button will do.
    /// Owned by the store rather than `SidebarView` because three surfaces read
    /// it — header bar, project tree, conversation list.
    private(set) var isBulkSelecting = false
    /// Task ids gathered so far. Ids only: the same set spans projects, and a
    /// folded project must not lose its rows' membership when it folds.
    private(set) var bulkSelection: Set<UUID> = []
    /// Where a ⇧-click range starts.
    private var bulkAnchorId: UUID?
    /// Folders with no tasks at all, gathered so they can be closed. They have
    /// no task ids to carry, and "select this folder, then delete" is the only
    /// thing such a row can mean.
    private(set) var bulkEmptyFolders: Set<UUID> = []

    /// Every task the current filter + query would put in the list, in tree
    /// order. 全选 / 反选 work off this rather than off what's on screen: a
    /// folded project's tasks are still "in the list", and a user who filtered
    /// to 已完成 then hit 全选 means the whole filtered set, not just the rows
    /// that happen to be unfolded.
    /// Memo for `bulkSelectableIds` (S-6). Cleared the moment any observable
    /// the last computation read changes — filter, query, workspace list,
    /// pane trees, session titles / pin / archive state — so repeated reads
    /// (⇧-click ranges, 全选 / 反选, the header's membership probe) never
    /// re-walk every folder.
    @ObservationIgnored private var bulkSelectableMemo: [UUID]?

    var bulkSelectableIds: [UUID] {
        if let memo = bulkSelectableMemo { return memo }
        var computed: [UUID] = []
        withObservationTracking {
            computed = SidebarSnapshot(store: self).selectableIds(in: workspaces)
        } onChange: { [weak self] in
            // Every observable read above is @MainActor, so willSet lands on
            // main by construction (same assumption as `PaneTreeHostView`).
            MainActor.assumeIsolated { self?.bulkSelectableMemo = nil }
        }
        bulkSelectableMemo = computed
        return computed
    }

    /// What the header bar's 已选 shows: gathered tasks plus gathered empty
    /// folders.
    var bulkSelectionCount: Int { bulkSelection.count + bulkEmptyFolders.count }

    /// The (session, workspace) pair behind a row id, for acting on a selection
    /// that spans folders.
    private func bulkTarget(for id: UUID) -> (session: Session, workspace: Workspace)? {
        for workspace in workspaces {
            if let row = workspace.taskRows.first(where: { $0.id == id }) {
                return (row.session, workspace)
            }
        }
        return nil
    }

    func beginBulkSelection(with id: UUID? = nil) {
        guard !isBulkSelecting else { return }
        isBulkSelecting = true
        bulkSelection = id.map { [$0] } ?? []
        bulkEmptyFolders = []
        bulkAnchorId = id
    }

    func endBulkSelection() {
        guard isBulkSelecting else { return }
        isBulkSelecting = false
        bulkSelection = []
        bulkEmptyFolders = []
        bulkAnchorId = nil
    }

    /// Row click / tick click while in the mode. `extending` is the ⇧-click
    /// range: everything between the anchor and this row joins the set, which
    /// is what makes "archive this whole run of finished tasks" two clicks.
    func toggleBulkSelection(_ id: UUID, extending: Bool = false) {
        guard isBulkSelecting else {
            beginBulkSelection(with: id)
            return
        }
        if extending, let anchor = bulkAnchorId {
            let ids = bulkSelectableIds
            if let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: id) {
                for index in min(a, b)...max(a, b) { bulkSelection.insert(ids[index]) }
                return
            }
        }
        if bulkSelection.contains(id) {
            bulkSelection.remove(id)
        } else {
            bulkSelection.insert(id)
        }
        bulkAnchorId = id
    }

    func selectAllBulk() {
        guard isBulkSelecting else { return }
        bulkSelection = Set(bulkSelectableIds)
    }

    /// 反选 — of the visible set, so ids filtered out are dropped rather than
    /// silently kept.
    func invertBulkSelection() {
        guard isBulkSelecting else { return }
        let ids = bulkSelectableIds
        bulkSelection = Set(ids.filter { !bulkSelection.contains($0) })
    }

    /// The marquee's write path: every drag tick replaces the set with
    /// "baseline ∪ covered rows", so dragging back off a row un-gathers it
    /// without losing what was already ticked before the drag began.
    func setBulkSelection(_ ids: Set<UUID>) {
        guard isBulkSelecting, bulkSelection != ids else { return }
        bulkSelection = ids
    }

    /// How many of `workspace`'s rows are gathered — the project head's badge.
    func bulkCount(for workspace: Workspace) -> Int {
        guard isBulkSelecting else { return 0 }
        return workspace.taskRows.reduce(0) { $0 + (bulkSelection.contains($1.id) ? 1 : 0) }
    }

    /// Clicking a project / worktree head gathers that whole folder (or clears
    /// it when every row is already in). The prototype's "clicking a folder
    /// does nothing" was the first thing anyone hit: with no per-row checkbox,
    /// the head is the obvious thing to click, so it has to answer.
    func toggleBulkSelection(forWorkspace workspace: Workspace) {
        guard isBulkSelecting else { return }
        let ids = workspace.taskRows.map(\.id)
        // A folder with nothing in it has no task ids to gather, but its row is
        // still a thing the user may want to close — so it joins the set by its
        // own id instead of being silently un-clickable.
        guard !ids.isEmpty else {
            if bulkEmptyFolders.contains(workspace.id) {
                bulkEmptyFolders.remove(workspace.id)
            } else {
                bulkEmptyFolders.insert(workspace.id)
            }
            return
        }
        if ids.allSatisfy({ bulkSelection.contains($0) }) {
            for id in ids { bulkSelection.remove(id) }
            bulkEmptyFolders.remove(workspace.id)
        } else {
            for id in ids { bulkSelection.insert(id) }
            bulkEmptyFolders.remove(workspace.id)
        }
        bulkAnchorId = ids.first
    }

    /// Whether an empty folder is gathered — the only state its head box has.
    func isBulkSelected(emptyFolder workspace: Workspace) -> Bool {
        bulkEmptyFolders.contains(workspace.id)
    }

    /// 批量归档. Returns how many records were kept. Tasks with no meaningful
    /// activity are closed without a record, exactly like a single archive.
    ///
    /// A batch never asks about the folders it empties: those are left open,
    /// like any other emptied folder, and closing is the user's own gesture.
    @discardableResult
    func bulkArchiveSelection() -> Int {
        let ids = Array(bulkSelection)
        var done = 0
        for id in ids {
            guard let target = bulkTarget(for: id) else { continue }
            if archiveTask(target.session, in: target.workspace) {
                done += 1
            }
        }
        endBulkSelection()
        return done
    }

    /// 批量删除. Same no-questions rule as `bulkArchiveSelection`; the caller
    /// has already confirmed that nothing here can be restored.
    @discardableResult
    func bulkDeleteSelection() -> Int {
        let ids = Array(bulkSelection)
        var done = 0
        for id in ids {
            guard let target = bulkTarget(for: id) else { continue }
            if deleteTaskRecord(target.session, in: target.workspace) {
                done += 1
            }
        }
        // Empty folders gathered before anything was deleted: closing them is
        // the whole point of letting an empty row be selectable.
        for folderId in Array(bulkEmptyFolders) {
            guard let workspace = workspaces.first(where: { $0.id == folderId }) else { continue }
            closeWorkspace(workspace)
            done += 1
        }
        endBulkSelection()
        return done
    }

    /// What a bulk request is about to touch, for the confirmation copy.
    /// Counted before anything is torn down: after the first delete the live
    /// rows are gone and the numbers would drift.
    struct BulkDeletionSummary {
        var total = 0
        var meaningfulTasks = 0
        var running = 0
        var sideTasks = 0
        /// Folders that hold no tasks and will be closed rather than "emptied".
        var emptyFolders = 0
    }

    func bulkDeletionSummary() -> BulkDeletionSummary {
        var summary = BulkDeletionSummary()
        for id in bulkSelection {
            guard let target = bulkTarget(for: id) else { continue }
            summary.total += 1
            let session = target.session
            if session.hasMeaningfulActivity {
                summary.meaningfulTasks += 1
            }
            let activity = SessionActivityReadout(session: session)
            if activity.isRunning || session.engine.needsConfirmQuit {
                summary.running += 1
            }
            // Only children that are NOT gathered themselves stay behind (they
            // move up one level). Counting a gathered child here would tell the
            // user it survives a delete that is about to remove it.
            summary.sideTasks += target.workspace.taskRows.filter {
                $0.session.parentId == id && !bulkSelection.contains($0.id)
            }.count
        }
        summary.emptyFolders = workspaces.filter { bulkEmptyFolders.contains($0.id) }.count
        return summary
    }

    /// Right sidebar's single page (on-disk session history). Kept as a
    /// persisted enum so older state files decode cleanly; there is no longer
    /// a content switcher in the panel.
    var rightSidebarContent: RightSidebarContent = .history
    /// Whether the on-demand active-session inspector popover is open.
    /// Runtime-only like the other transient overlays: a relaunch never
    /// reopens a floating detail popover, and the 2s process poll inside it
    /// stops the moment this flips false.
    var isSessionInfoPresented = false
    /// History pane's agent filter + search text. Runtime-only, but owned by
    /// the STORE, not the view: collapsing the panel (or cycling its mode)
    /// unmounts `SessionHistoryView`, and `@State` there would reset both to
    /// defaults on every reopen.
    var historyFilterAgentId: String?
    var historySearchQuery = ""
    /// The "only this workspace" checkbox: list only sessions that ran
    /// inside the active workspace (`historyWorkspaceRoot`). Off by default
    /// like the agent chip — it isn't persisted, and a preference that
    /// reset to ON would need re-flipping every launch.
    var historyFilterCurrentWorkspace = false
    /// The "show hidden" checkbox: bring sessions hidden from the pane back
    /// into the list (dimmed) so they can be restored. Runtime-only like the
    /// other history filters.
    var historyShowHidden = false
    /// The directory the checkbox would scope to, or nil when there is
    /// nothing local to scope: no workspace, or an SSH workspace (its
    /// sessions live on the remote — the local spawn dir says nothing about
    /// them). The checkbox row shows exactly when this is non-nil, so the
    /// view never restates the rule.
    var historyScopeAnchor: URL? {
        guard let workspace = active, workspace.sshRemoteHost == nil else { return nil }
        return workspace.diskPath
    }
    /// The root the History pane filters by while the checkbox is on, else
    /// nil: git's own answer for the anchor — the working-tree root above
    /// its PHYSICAL path. Physical because git resolves cwd with `getcwd`,
    /// so a symlink INTO a repo (`~/alias -> ~/repo/src`) belongs to
    /// `~/repo` even though nothing above `~/alias` holds a `.git`. NOT the
    /// anchor itself: `workingDirectory` follows the active tab's `cd`, so a
    /// session launched at the project root would vanish the moment the
    /// user cd's into `src/`. Outside any repo the workspace dir is the best
    /// root there is. Not `gitStatus.repoRoot`: that is nil until a tab's
    /// first prompt fetch lands (a restored tab may not have spawned yet)
    /// and one prompt stale across a `cd` between repos.
    var historyWorkspaceRoot: URL? {
        guard historyFilterCurrentWorkspace, let anchor = historyScopeAnchor else { return nil }
        let physical = canonicalDiskPath(anchor)
        return GitWatcher.worktreeRoot(near: physical) ?? physical
    }
    /// `historyWorkspaceRoot` in every spelling a record's cwd may carry.
    /// Most agents record the physical cwd, but Go's `os.Getwd` (Reasonix)
    /// keeps the shell's LOGICAL `$PWD`, and the kernel keeps `/private`
    /// where Foundation strips it — so beside the root itself: the logical
    /// walk's root when it resolves to the same directory (a symlink ABOVE
    /// the root, `~/code -> /Volumes/Dev/code`), the anchor's own logical
    /// path (inside the root by construction, and the only logical spelling
    /// a symlink INTO a repo has), and the `/private` form. Only roots are
    /// resolved — resolving every record would stat paths on volumes long
    /// gone. Empty when not filtering.
    var historyWorkspaceRootPaths: [String] {
        guard let root = historyWorkspaceRoot, let anchor = historyScopeAnchor else { return [] }
        var paths = [root.path]
        func add(_ path: String) {
            if !paths.contains(where: { pathIsInside(path, root: $0) }) { paths.append(path) }
        }
        if let logicalRoot = GitWatcher.worktreeRoot(near: anchor),
           canonicalDiskPath(logicalRoot).path == root.path {
            add(logicalRoot.standardizedFileURL.path)
        }
        add(anchor.standardizedFileURL.path)
        for path in paths { if let kernel = privateSpelling(of: path) { add(kernel) } }
        return paths
    }
    /// Session Info's collapsed sections, keyed by section title. Owned by the
    /// store for exactly the reason above — the page unmounts whenever the
    /// panel switches, so `@State` in the view would forget every collapse the
    /// moment the user glanced at the agents list. Persisted per window, so a
    /// habitual "Processes stays folded" survives a relaunch too.
    ///
    /// Empty by default: every section opens, and collapsing is the user's
    /// call to make (and keep).
    var collapsedInfoSections: Set<String> = []

    func toggleInfoSection(_ title: String) {
        if collapsedInfoSections.contains(title) {
            collapsedInfoSections.remove(title)
        } else {
            collapsedInfoSections.insert(title)
        }
        scheduleSave()
    }

    /// Full-mode sidebar width, user-draggable from the trailing edge.
    /// `SidebarView.fullWidth` is the floor (the design width — the sidebar
    /// can only grow); hidden is hidden, so this only applies while the
    /// sidebar is open. Persisted per window.
    var sidebarWidth: CGFloat = SidebarView.defaultWidth

    /// Full-mode right panel (Agent Panel) width, user-draggable at the
    /// terminal/panel boundary. `AgentOverviewSidebar.minWidth` is the floor
    /// and `fullWidth` is only the design default — the panel narrows as well
    /// as grows; hidden is hidden, so this applies while the panel is open.
    /// Persisted per window.
    var rightSidebarWidth: CGFloat = AgentOverviewSidebar.fullWidth

    /// True while a sidebar resize drag is in flight (either side). The
    /// terminal engines suspend size propagation until the drag ends, avoiding
    /// a SIGWINCH storm while SwiftUI updates the live frame.
    var isSidebarResizing = false

    func beginSidebarResize() {
        isSidebarResizing = true
        scheduleSave()
    }

    func endSidebarResize() {
        isSidebarResizing = false
        scheduleSave()
    }
    /// File-tree state for the sidebar's files mode. Store-owned (not view
    /// `@State`) because it holds kqueue fds needing explicit teardown and
    /// the sidebar unmounts whole while hidden — `terminate()` is the
    /// window-close backstop, `FileTreeView` pauses it via on(Dis)appear.
    let fileTree = FileTreeModel()

    /// The folder whose files the center Files / Git view is anchored at.
    /// Every gesture that points at a folder sets it — clicking its sidebar
    /// brick, one of its tasks, or switching to it — so the tree follows the
    /// last thing the user pointed at rather than only the active task's
    /// project. Runtime only: a relaunch follows the active project again.
    private(set) var focusedFolderId: UUID?

    /// The folder the files view points at, falling back to the active task's
    /// folder before the user has pointed at anything (fresh launch, first
    /// save restored).
    var selectedFolderId: UUID? { focusedFolderId ?? activeWorkspaceId }

    /// Point the files view at a folder WITHOUT activating it: clicking a
    /// folder's brick means "show me these files", not "switch my task away
    /// from the terminal I am reading".
    func focusFilesPanel(on workspaceId: UUID) {
        // While the center overlay is up it follows the pointed folder — one
        // tree, one anchor.
        if centerFilesFolderId != nil { centerFilesFolderId = workspaceId }
        guard focusedFolderId != workspaceId else { return }
        focusedFolderId = workspaceId
    }

    /// The folder the files view roots at: the PROJECT's folder, never the
    /// active task's cwd.
    ///
    /// `rootDirectory` is pinned when the project was opened and
    /// `worktreePath` when the worktree was created; `workingDirectory`
    /// follows the active tab's `cd` / OSC 7 reports (`diskPath` prefers the
    /// pinned worktree path but still falls through to it). Rooting at the
    /// drifting value made the tree jump to whatever directory the last
    /// clicked task had wandered into — including another project.
    /// A task does not own a directory; the project does.
    var fileTreeRoot: URL? {
        if let focusedFolderId,
           let focused = workspaces.first(where: { $0.id == focusedFolderId }) {
            return focused.worktreePath ?? focused.rootDirectory
        }
        guard let active else { return nil }
        return active.worktreePath ?? active.rootDirectory
    }
    /// Fired when the last workspace closes. `YgbxWindowController` wires
    /// this to close its window — a window with zero workspaces is empty.
    var onBecameEmpty: (() -> Void)?

    /// Mutate + schedule save. UI sites wrap in `withAnimation(Theme.chromeTransition)`,
    /// which animates the terminal area's width → per-frame `setFrameSize` on every
    /// surface. Suspend size propagation for the animation (same as pane zoom) so
    /// that burst doesn't SIGWINCH-wipe conda scrollback / flicker the terminal
    /// (issue #29). Gated on a real mode change above, so no-op sets don't suspend.
    func setSidebarMode(_ mode: SidebarMode) {
        guard sidebarMode != mode else { return }
        suspendSizePropagationForLayoutAnimation(active?.root.allEngines ?? [])
        sidebarMode = mode
        scheduleSave()
    }

    func setRightSidebarMode(_ mode: SidebarMode) {
        guard rightSidebarMode != mode else { return }
        suspendSizePropagationForLayoutAnimation(active?.root.allEngines ?? [])
        rightSidebarMode = mode
        scheduleSave()
    }

    /// Toggle the on-demand session inspector anchored to the center header's
    /// `ⓘ`. Runtime-only: no persistence, no layout animation.
    func toggleSessionInfo() {
        isSessionInfoPresented.toggle()
    }

    func closeSessionInfo() {
        guard isSessionInfoPresented else { return }
        isSessionInfoPresented = false
    }

    /// Switch 项目 / 会话, remembering each dimension's sort pair — the
    /// prototype's `setView` / `sortMemory`.
    func setSidebarViewDimension(_ view: SidebarViewDimension) {
        guard sidebarViewDimension != view else { return }
        sidebarSortMemory[sidebarViewDimension] = sidebarSort
        sidebarViewDimension = view
        // 会话列表是跨文件夹的一条平铺列表，"当前文件夹"在这儿没有定义。
        if view == .conversation, sidebarSearchScope != .all { sidebarSearchScope = .all }
        let remembered = sidebarSortMemory[view]
            ?? SidebarSort(key: .manual, ascending: true)
        sidebarSortKey = remembered.key
        sidebarSortAscending = remembered.ascending
        // Same contract as `setSidebarSort`: a user-driven view change lands
        // immediately, it is not the state churn the stabilizer defers.
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
    }

    /// Pick a chip. `all` restores the full list; the other three filter it.
    func setSidebarFilter(_ filter: SidebarTaskFilter) {
        guard sidebarFilter != filter else { return }
        sidebarFilter = filter
        scheduleSave()
    }

    /// Fold / unfold a folder's task tree in the sidebar. Persisted so the
    /// collapsed set survives a relaunch.
    func toggleSidebarFolderCollapsed(_ id: UUID) {
        if sidebarCollapsedFolderIds.contains(id) {
            sidebarCollapsedFolderIds.remove(id)
        } else {
            sidebarCollapsedFolderIds.insert(id)
        }
        scheduleSave()
    }

    /// Expand a folder without collapsing it (回到当前任务 / reveal flows).
    func expandSidebarFolder(_ id: UUID) {
        guard sidebarCollapsedFolderIds.remove(id) != nil else { return }
        scheduleSave()
    }

    /// Fold / unfold one main task's side-task block. Runtime-only, so no save.
    func toggleSidebarTaskCollapsed(_ id: UUID) {
        if sidebarCollapsedTaskIds.contains(id) {
            sidebarCollapsedTaskIds.remove(id)
        } else {
            sidebarCollapsedTaskIds.insert(id)
        }
    }

    /// Expand one task's side-task block without folding it (reveal flows).
    func expandSidebarTask(_ id: UUID) {
        sidebarCollapsedTaskIds.remove(id)
    }

    /// Foldable folder ids: workspaces that draw a folder block (worktrees
    /// hang under their source row and have no fold of their own).
    var sidebarFoldableFolderIds: Set<UUID> {
        let alive = Set(workspaces.map(\.id))
        return Set(workspaces.filter { workspace in
            guard let parent = workspace.worktreeParentId else { return true }
            return !alive.contains(parent)
        }.map(\.id))
    }

    /// Live task ids that currently own at least one side task.
    var sidebarFoldableTaskIds: Set<UUID> {
        var rowIds = Set<UUID>()
        var parentIds = Set<UUID>()
        for workspace in workspaces {
            let rows = workspace.taskRows
            rowIds.formUnion(rows.map(\.id))
            for row in rows {
                if let parent = row.session.parentId { parentIds.insert(parent) }
            }
        }
        return parentIds.intersection(rowIds)
    }

    /// Every fold in the project list is open: no virtual workspace, folder
    /// or side-task block is closed.
    var sidebarAllExpanded: Bool {
        virtualWorkspaces.allSatisfy { !$0.collapsed }
            && sidebarCollapsedFolderIds.isEmpty
            && sidebarCollapsedTaskIds.isDisjoint(with: sidebarFoldableTaskIds)
    }

    /// Every fold in the project list is closed. Worktree rows and the
    /// 「更多 N 项」task pager are not folds and do not count.
    var sidebarAllCollapsed: Bool {
        virtualWorkspaces.allSatisfy { $0.collapsed }
            && sidebarFoldableFolderIds.isSubset(of: sidebarCollapsedFolderIds)
            && sidebarFoldableTaskIds.isSubset(of: sidebarCollapsedTaskIds)
    }

    /// 展开全部: virtual workspaces, folders and side-task blocks all open in
    /// one action. The 「更多 N 项」pager is deliberately untouched.
    func expandAllSidebar() {
        var persistedChanged = false
        if !sidebarCollapsedFolderIds.isEmpty {
            sidebarCollapsedFolderIds.removeAll()
            persistedChanged = true
        }
        for index in virtualWorkspaces.indices where virtualWorkspaces[index].collapsed {
            virtualWorkspaces[index].collapsed = false
            persistedChanged = true
        }
        sidebarCollapsedTaskIds.removeAll()
        if persistedChanged { scheduleSave() }
    }

    /// 收起全部: every fold closes so the list shrinks to top-level entries.
    func collapseAllSidebar() {
        let folders = sidebarFoldableFolderIds
        var persistedChanged = false
        if sidebarCollapsedFolderIds != folders {
            sidebarCollapsedFolderIds = folders
            persistedChanged = true
        }
        for index in virtualWorkspaces.indices where !virtualWorkspaces[index].collapsed {
            virtualWorkspaces[index].collapsed = true
            persistedChanged = true
        }
        sidebarCollapsedTaskIds = sidebarFoldableTaskIds
        if persistedChanged { scheduleSave() }
    }

    /// Expand `workspace` and every worktree ancestor it is nested under.
    /// Callers that already `scheduleSave()` need no extra write.
    private func unfoldSidebarFolders(revealing workspace: Workspace) {
        var cursor: Workspace? = workspace
        var steps = 0
        while let current = cursor, steps <= workspaces.count {
            sidebarCollapsedFolderIds.remove(current.id)
            cursor = current.worktreeParentId.flatMap { parentId in
                workspaces.first { $0.id == parentId }
            }
            steps += 1
        }
    }

    // MARK: - 搜索（范围 / 焦点）

    /// Which folder `⌘F` and bare typing search: the folder on screen. A
    /// worktree has no folder row of its own — its tasks live in its source
    /// project's tree — so the scope resolves to that source.
    var currentSearchFolderId: UUID? {
        guard let active else { return nil }
        if let parentId = active.worktreeParentId,
           workspaces.contains(where: { $0.id == parentId }) {
            return parentId
        }
        return active.id
    }

    /// Show the sidebar, put it in the project tree and hand it the keyboard.
    /// The query is left alone: ⌘F after half-typed text should keep the
    /// needle and only re-scope it, which is what "find in here" means.
    func beginSidebarSearch(scope: SidebarSearchScope) {
        revealSidebarIfHidden()
        if sidebarViewDimension != .project { setSidebarViewDimension(.project) }
        sidebarSearchScope = scope
        sidebarSearchFocusRequest += 1
    }

    /// ⌘F — this folder and the tasks inside it.
    func beginCurrentFolderSearch() {
        guard let folderId = currentSearchFolderId else { return }
        beginSidebarSearch(scope: .folder(folderId))
    }

    /// ⌘⇧F — every folder, every live task.
    func beginGlobalSearch() {
        beginSidebarSearch(scope: .all)
    }

    /// Esc, or a jump that ends the session: needle gone, scope back to all.
    func clearSidebarSearch() {
        if !sidebarQuery.isEmpty { sidebarQuery = "" }
        sidebarSearchScope = .all
        sidebarSearchSelectionId = nil
    }

    // MARK: - 搜索结果光标

    /// The list is being narrowed by a needle or a status chip.
    var isSidebarNarrowing: Bool {
        !sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || sidebarFilter != .all
    }

    /// Every row the cursor may land on, in display order, across folders.
    /// Context parents (drawn only because a side task matched) are excluded:
    /// they are scaffolding, not results, and Enter must never open one.
    var sidebarSearchResultIds: [UUID] {
        guard isSidebarNarrowing else { return [] }
        let groups = SidebarListRules.folderGroups(
            workspaces: workspaces,
            filter: sidebarFilter,
            query: sidebarQuery,
            scope: sidebarSearchScope
        )
        return groups.ordered.flatMap { folder in
            SidebarListRules.searchHitRows(
                in: folder,
                sort: sidebarSort,
                filter: sidebarFilter,
                query: sidebarQuery
            ).map(\.id)
        }
    }

    /// The row the cursor is on. A stored id that fell out of the results is
    /// replaced by the first row, so typing always lands somewhere instead of
    /// leaving an invisible cursor.
    var resolvedSidebarSearchSelectionId: UUID? {
        guard isSidebarNarrowing else { return nil }
        let ids = sidebarSearchResultIds
        guard !ids.isEmpty else { return nil }
        if let pick = sidebarSearchSelectionId, ids.contains(pick) { return pick }
        return ids.first
    }

    /// ↑↓ — clamped at both ends, the way a Finder list behaves; wrapping
    /// would make a single extra keypress teleport across the whole tree.
    func moveSidebarSearchSelection(by delta: Int) {
        let ids = sidebarSearchResultIds
        guard !ids.isEmpty else { return }
        // The stored id, not `resolvedSidebarSearchSelectionId`: that getter
        // would rebuild the whole result list a second time just to answer the
        // same question this array already answers.
        let current = sidebarSearchSelectionId.flatMap { ids.firstIndex(of: $0) } ?? 0
        sidebarSearchSelectionId = ids[min(max(current + delta, 0), ids.count - 1)]
    }

    /// A click during a search moves the cursor to the row under the pointer.
    func selectSidebarSearchRow(_ id: UUID) {
        guard isSidebarNarrowing else { return }
        sidebarSearchSelectionId = id
    }

    /// The session behind a row id, for acting on whatever the cursor points
    /// at (searches span folders, so the id alone is not enough).
    func rowTarget(for id: UUID) -> (workspace: Workspace, row: TaskRow)? {
        for workspace in workspaces {
            if let row = workspace.taskRows.first(where: { $0.id == id }) {
                return (workspace, row)
            }
        }
        return nil
    }

    /// Enter — open the row under the search cursor. When the query only
    /// matched a folder name there is no row, and the folder itself is the
    /// destination (`focusFirstSearchHit`).
    @discardableResult
    func focusSidebarSearchSelection() -> Bool {
        if isSidebarNarrowing,
           let id = resolvedSidebarSearchSelectionId,
           let target = rowTarget(for: id) {
            focusTask(target.row.session, in: target.workspace)
            return true
        }
        return focusFirstSearchHit()
    }

    /// Enter — open the first row the current query would reach. A task is
    /// focused (which also opens its folder); a folder-name-only hit is
    /// activated.
    @discardableResult
    func focusFirstSearchHit() -> Bool {
        guard let hit = SidebarListRules.firstSearchHit(
            workspaces: workspaces,
            sort: sidebarSort,
            filter: sidebarFilter,
            query: sidebarQuery,
            scope: sidebarSearchScope
        ) else { return false }
        if let row = hit.row {
            focusTask(row.session, in: hit.workspace)
        } else {
            activateWorkspace(hit.workspace)
        }
        return true
    }

    /// Sort menu click: clicking the current key again flips its direction;
    /// clicking another key adopts that key's default direction. 手动排序 has
    /// no direction to flip.
    func setSidebarSort(_ key: SidebarSortKey) {
        if key == sidebarSortKey, key != .manual {
            sidebarSortAscending.toggle()
        } else {
            sidebarSortKey = key
            sidebarSortAscending = key.defaultAscending
        }
        sidebarSortMemory[sidebarViewDimension] = sidebarSort
        // The user just asked for a different order — show it on the spot,
        // don't make the explicit choice wait behind the churn stabilizer.
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
    }

    /// Open the rename popover on the active tab (⌘R). Sets a runtime flag the
    /// active `TabBarItem` observes; the active tab is always present in its
    /// pane's tab bar, so the popover can anchor.
    func requestRenameActiveTab() {
        active?.activeSession?.renameRequested = true
    }

    /// Open the rename popover on the active workspace's sidebar row (⌘⇧R).
    /// Parks the request for `SidebarView` to handle — the active row may be
    /// unmounted (collapsed worktree parent, or scrolled out of the
    /// `LazyVStack`), so the sidebar expands/scrolls it into view before
    /// handing off to the row via `Workspace.renameRequested`. Reveal a hidden
    /// sidebar first so `SidebarView` exists to observe the parked request.
    func requestRenameActiveWorkspace() {
        revealSidebarIfHidden()
        pendingRenameWorkspace = active
    }

    /// ⌃⌘E — the keyboard twin of the sidebar folder brick: with the center
    /// Files / Git tab view up it returns to the terminal, otherwise it opens
    /// that view at the anchored folder's Files tab.
    func toggleFilesPanel() {
        if centerFilesFolderId != nil {
            dismissCenterFiles()
            return
        }
        guard let folderId = selectedFolderId ?? activeWorkspaceId,
              workspaces.contains(where: { $0.id == folderId }) else { return }
        revealCenterFiles(on: folderId)
    }

    /// Sidebar folder-brick click: switch the CENTER column to this folder's
    /// Files / Git tab view. Clicking the same brick on the Files tab returns
    /// to the terminal; on the Git tab it switches back to Files; clicking a
    /// different folder's brick re-anchors the view to that folder. Purely a
    /// view gesture — never switches the active task or folds the folder's
    /// task list (the head row owns folding now).
    func toggleFilesPanel(on workspaceId: UUID) {
        guard workspaces.contains(where: { $0.id == workspaceId }) else { return }
        if centerFilesFolderId == workspaceId {
            if fileTreePage == .files { dismissCenterFiles() }
            else { setFileTreePage(.files) }
            return
        }
        if centerFilesFolderId != nil {
            // The panel is already up for another folder: follow the click and
            // keep whichever tab (Files / Git) the user is reading, so both
            // views stay linked to the folder the sidebar points at.
            focusFilesPanel(on: workspaceId)
            centerFilesFolderId = workspaceId
        } else {
            revealCenterFiles(on: workspaceId)
        }
    }

    /// Sidebar view-entry bar click: open `page` for `workspaceId` in the
    /// center column. Clicking the already-selected page returns to the
    /// terminal; clicking the other page switches tabs in place.
    func selectFilesPanelPage(_ page: FileTreePage, on workspaceId: UUID) {
        guard workspaces.contains(where: { $0.id == workspaceId }) else { return }
        if centerFilesFolderId == workspaceId && fileTreePage == page {
            dismissCenterFiles()
            return
        }
        focusFilesPanel(on: workspaceId)
        centerFilesFolderId = workspaceId
        if page == .git {
            if fileTreePage == .git { gitViewRefreshToken += 1 }
            else { setFileTreePage(.git) }
        } else {
            setFileTreePage(.files)
        }
    }

    /// Open the center Files / Git tab view at `workspaceId`, on the Files tab.
    private func revealCenterFiles(on workspaceId: UUID) {
        focusFilesPanel(on: workspaceId)
        centerFilesFolderId = workspaceId
        setFileTreePage(.files)
    }

    /// The folder whose Files / Git tab view is covering the CENTER column
    /// (the folder's sidebar brick opens it; a task click or Esc returns to
    /// the terminal). Runtime-only display state — a relaunch shows terminals.
    private(set) var centerFilesFolderId: UUID?

    /// The folder whose sidebar brick is lit: the folder whose files / Git
    /// tree is showing in the center column. Replaces the old purple head
    /// wash so the brick is the single "this folder's tree is on screen"
    /// signal, while the task rows drop their highlight as before.
    var filesPanelActiveFolderId: UUID? { centerFilesFolderId }

    /// Active tab of the center file view. `files` is the full directory
    /// tree; `git` shows the change tree + diff + commit bar in its place.
    /// Runtime-only display state, like `centerFilesFolderId`.
    enum FileTreePage: Equatable {
        case files, git
    }
    private(set) var fileTreePage: FileTreePage = .files
    /// Bumped after a Git mutation so the mounted Git view reloads once.
    private(set) var gitViewRefreshToken = 0

    func setFileTreePage(_ page: FileTreePage) {
        guard fileTreePage != page else { return }
        fileTreePage = page
    }

    func toggleFileTreePage() {
        setFileTreePage(fileTreePage == .files ? .git : .files)
    }

    /// Sidebar branch badge: jump straight to the Git tab for that folder
    /// instead of opening a 264px popover.
    func revealGitView(on workspaceId: UUID? = nil) {
        let target = workspaceId ?? selectedFolderId ?? activeWorkspaceId
        if let target {
            focusFilesPanel(on: target)
            centerFilesFolderId = target
        }
        if fileTreePage == .git { gitViewRefreshToken += 1 }
        else { setFileTreePage(.git) }
    }

    /// Post-mutation refresh shared by the Git view: updates the file tree's
    /// diff badges and signals the Git view to re-read status / numstat.
    func refreshGitView() {
        refreshFileTreeGitDiff()
        gitViewRefreshToken += 1
    }

    /// Leave the center Git / file overlay and return to the active task's
    /// terminal (Esc). Task-row activation also clears it directly.
    func dismissCenterFiles() {
        guard centerFilesFolderId != nil else { return }
        centerFilesFolderId = nil
    }

    private let engineFactory: @MainActor () -> any TerminalEngine
    /// Resolves per-agent launch options at spawn time. Production wires this
    /// to `YgbxSettingsModel.shared.agentOptions[id]`; tests pass a closure
    /// that returns nil so unit tests stay independent of the developer's
    /// real `~/.ygbx-cli/settings.json`.
    private let optionsProvider: @MainActor (String) -> String?
    /// Reads `YgbxSettingsModel.shared.resumeConversations` at spawn time;
    /// tests inject a static value (typically `true`) for the same reason
    /// as `optionsProvider`.
    private let resumeProvider: @MainActor () -> Bool
    /// Every live window's store (including this one) — injected by
    /// `AppDelegate` so a tab dropped here from another window can be located
    /// in the store it came from. Tests default to `{ [] }`, keeping each
    /// store window-isolated.
    /// Other window stores in this process (same window-group), used for
    /// cross-window drag/drop and external-conversation projection. Internal
    /// (not private) so `DshSidebarProjection` can ask peers which DSH
    /// conversations they already have open.
    let peerStores: @MainActor () -> [WorkspaceStore]
    /// Invoked when the user picks "Move to New Window" from a tab's
    /// right-click menu — `AppDelegate` opens a fresh window and moves the
    /// session into it. Tests default to a no-op.
    private let moveToNewWindow: @MainActor (UUID) -> Void
    /// Fired when a session enters an attention (waiting-on-you) state or a
    /// command there fails. `AppDelegate` decides whether to surface a system
    /// notification — only when the originating tab isn't currently visible.
    /// Tests default to a no-op.
    private let onSessionAlert: @MainActor (UUID, SessionAlertKind) -> Void
    /// Reports a user-chosen project folder for File → Open Recent / ⌘P.
    /// Defaults to a no-op like the other side-effecting callbacks
    /// (`onSessionAlert`, `moveToNewWindow`) — a write must never be the
    /// default a test construction silently inherits; `AppDelegate.addWindow`
    /// wires the real `RecentFolders` sink.
    private let noteRecentFolder: @MainActor (URL) -> Void
    private let persistence: any Persistence
    private let persistenceController: PersistenceController
    /// Git status fetcher, shared watcher hub, file-tree diff piggyback and
    /// the sidebar's disk-probe caches (S-5 阶段 2). The store forwards its
    /// entry points and owns the write-back into `Session`/`Workspace`.
    let gitStatusCoordinator = GitStatusCoordinator()
    /// Watches each Codex session's rollout file and republishes its latest
    /// rate-limit usage to `Session.codexUsage` for the status-bar gauge.
    /// Codex blocks the shell while running, so the file is the only live
    /// signal — torn down alongside the git-watch subscription at every
    /// close site.
    private let codexUsageMonitor = CodexUsageMonitor()
    /// Reads Kiro's per-surface ACP recording and captures the exact id
    /// returned by `session/new`, including in the current non-hookable TUI.
    private let kiroConversationMonitor = KiroConversationMonitor()

    /// Snapshot of a closed tab's reopenable state. Workspace + pane IDs
    /// are best-effort routing — if either is gone by the time the user
    /// hits ⌘⇧T, `reopenLastClosedTab` falls back to the active workspace
    /// / pane.
    private struct ClosedTabState {
        let agent: AgentTemplate
        let cwd: URL
        let customTitle: String?
        let workspaceId: UUID
        let paneId: UUID
        /// Captured conversation id so `⌘⇧T` resumes the agent session
        /// the user just closed (subject to `resumeConversations` setting).
        let conversationId: String?
    }

    /// LIFO stack of recently-closed tabs for ⌘⇧T (reopen). Capped at
    /// `closedTabHistoryLimit` so a long session doesn't unbounded-grow.
    /// Runtime-only — closed tabs do not survive an app restart.
    private var recentlyClosed: [ClosedTabState] = []
    private static let closedTabHistoryLimit = 50

    /// Set by `terminate()`. The window layer drops its controller only on
    /// the NEXT main-queue tick (releasing an NSWindow synchronously inside
    /// windowWillClose crashes AppKit), so for one tick a dead store is
    /// still reachable through `windowControllers` — anything that acts on
    /// a store from outside the UI (the CLI) must skip it, or it lands a tab
    /// in a store that is about to be dropped and reports success. Hook-socket
    /// ingress gates itself on it instead (`hookSession`).
    private(set) var isTerminated = false
    /// False while this store's window is ordered out (closed-but-alive,
    /// see `AppDelegate.shouldCloseWindow`). Sessions and agents keep
    /// running; only work that exists to paint pixels pauses — terminal
    /// rendering, git status fetches, file-tree watchers, the Session Info
    /// process poll. Not `isTerminated`: that path kills engines.
    private(set) var isOnScreen = true

    func setOnScreen(_ onScreen: Bool) {
        guard onScreen != isOnScreen, !isTerminated else { return }
        isOnScreen = onScreen
        let sessions = workspaces.flatMap { $0.root.allPanes }.flatMap(\.tabs)
        for session in sessions { session.engine.setOnScreen(onScreen) }
        if onScreen {
            fileTree.resume()
            // Everything git-related was skipped while hidden — prompts,
            // GitWatcher events, and edits from outside that touch neither
            // HEAD nor index. One fetch per session catches all of it up.
            // Dormant (never-revealed) sessions are left alone: their first
            // surface creation runs the initial fetch themselves.
            for session in sessions where session.pendingActivation == nil {
                refreshGitStatus(for: session)
            }
        } else {
            fileTree.suspend()
        }
    }

    var active: Workspace? {
        workspaces.first { $0.id == activeWorkspaceId }
    }

    init(
        persistence: any Persistence,
        engineFactory: @escaping @MainActor () -> any TerminalEngine = { LibghosttyEngine() },
        optionsProvider: @escaping @MainActor (String) -> String? = { YgbxSettingsModel.shared.agentOptions[$0] },
        resumeProvider: @escaping @MainActor () -> Bool = { YgbxSettingsModel.shared.resumeConversations },
        peerStores: @escaping @MainActor () -> [WorkspaceStore] = { [] },
        moveToNewWindow: @escaping @MainActor (UUID) -> Void = { _ in },
        onSessionAlert: @escaping @MainActor (UUID, SessionAlertKind) -> Void = { _, _ in },
        noteRecentFolder: @escaping @MainActor (URL) -> Void = { _ in },
        dshMountLedger: URL = DshMountLedger.defaultURL()
    ) {
        self.persistence = persistence
        self.persistenceController = PersistenceController(persistence: persistence)
        self.dshMountLedger = dshMountLedger
        self.engineFactory = engineFactory
        self.optionsProvider = optionsProvider
        self.resumeProvider = resumeProvider
        self.peerStores = peerStores
        self.moveToNewWindow = moveToNewWindow
        self.onSessionAlert = onSessionAlert
        self.noteRecentFolder = noteRecentFolder
        persistenceController.attach(store: self)
        gitStatusCoordinator.attach(store: self)
        gitWorkspace.store = self
        // A window whose only content is archived tasks from closed folders
        // still has state worth restoring — don't seed it with a fresh Home.
        if let saved = persistence.load(),
           !saved.workspaces.isEmpty || !(saved.closedArchives ?? []).isEmpty {
            restore(from: saved)
        } else {
            addWorkspace()
        }
    }

    // MARK: - Workspaces

    @discardableResult
    func addWorkspace(
        workingDirectory: URL? = nil,
        worktreeParent: Workspace? = nil,
        worktreeBranch: String? = nil,
        template: AgentTemplate = .terminal,
        sshRemoteHost: String? = nil,
        conversationId: String? = nil,
        forceResume: Bool = false,
        rawLaunchCommand: String? = nil,
        customTitle: String? = nil,
        activate: Bool = true,
        spawnInBackground: Bool = false,
        reuseExistingDirectory: Bool = true
    ) -> Workspace {
        // NB: the home fallback (fresh window's seed workspace) reaching
        // `noteRecentFolder` below is caught by `RecentFolders.note()`'s own
        // home exclusion — if this fallback ever becomes a configurable
        // default-projects dir, the recent list starts recording it silently.
        // `inheritedFrom` is captured HERE, before `activeWorkspaceId` moves
        // to the new workspace below — `active` later means the new one.
        let inheritedFrom = workingDirectory == nil ? active : nil
        let dir = workingDirectory
            ?? inheritedFrom?.workingDirectory
            ?? URL(fileURLWithPath: NSHomeDirectory())

        // A folder is one project. Reaching an already-open one brings that
        // project forward instead of minting a twin row whose only difference
        // is the path in its tooltip.
        //
        // Keyed on an EXPLICIT directory: `addWorkspace()` with none is the
        // programmatic "give me another workspace here" (the store's own seed,
        // tests, Duplicate), and silently returning an existing row would make
        // it a no-op. The UI paths that used to do that — ⌘N and the sidebar's
        // ＋ — now open the folder picker, so they can't duplicate either.
        if reuseExistingDirectory,
           let requested = workingDirectory,
           let existing = workspace(openAt: requested) {
            if activate { activateWorkspace(existing) }
            return existing
        }
        let pane = Pane()
        let root = PaneNode(pane: pane)
        let workspace = Workspace(workingDirectory: dir, root: root)
        workspace.worktreeParentId = worktreeParent?.id
        workspace.worktreeBranch = worktreeBranch
        workspace.sshRemoteHost = Self.normalizedSSHHost(sshRemoteHost)
        // Pin worktreePath at create time so `git worktree remove` always
        // targets the disk root, no matter where the user cd's later.
        // `.standardizedFileURL` resolves `/tmp` → `/private/tmp` etc. so
        // a later reconcile comparison against `git worktree list`
        // output (which is already realpath'd) lines up.
        if worktreeParent != nil {
            workspace.worktreePath = dir.standardizedFileURL
        }
        // A new workspace always comes up with exactly one tab. The spawn
        // arguments are forwarded so that tab can BE what the caller wanted
        // (see `localSpawn`) instead of a default shell the caller then has
        // to open a second tab beside — one `open`, one PTY.
        let session = spawnSession(
            template: template,
            initialCwd: dir,
            conversationId: conversationId,
            forceResume: forceResume,
            sshRemoteHost: workspace.sshRemoteHost,
            rawLaunchCommand: rawLaunchCommand,
            customTitle: customTitle,
            spawnInBackground: spawnInBackground
        )
        wireSessionCallbacks(engine: session.engine, session: session, workspace: workspace, codexRolloutId: session.resumedConversationId)
        pane.tabs.append(session)
        session.assignedTitle = TaskTitles.nextTitle(for: session, in: workspace)
        pane.activeTabId = session.id
        // A folder that was closed with archived tasks gets them back the
        // moment it reopens — one archive, attached to the live row again.
        adoptClosedArchives(into: workspace)
        // Worktrees insert right after their source (or after the source's
        // existing worktrees) — the sidebar renders a source's worktrees in
        // array order, so this visual grouping is load-bearing there.
        if let parent = worktreeParent,
           let parentIdx = workspaces.firstIndex(where: { $0 === parent }) {
            var insertAt = parentIdx + 1
            while insertAt < workspaces.count
                  && workspaces[insertAt].worktreeParentId == parent.id {
                insertAt += 1
            }
            workspaces.insert(workspace, at: insertAt)
        } else {
            workspaces.append(workspace)
        }
        if workspace.worktreeParentId == nil, !sidebarEntryOrder.contains(workspace.id) {
            sidebarEntryOrder.append(workspace.id)
        }
        if activate {
            activeWorkspaceId = workspace.id
            TaskMRU.shared.touch(session.id)
        }
        // Remember the project folder for Open Recent / ⌘P (issue #28) —
        // except worktree children (their dir dies with the worktree) and
        // SSH workspaces (the local cwd is not where the project lives).
        // The exclusion follows the DIRECTORY's provenance, not just this
        // call's arguments: a dir inherited from such a workspace (⌘N with
        // one active — `inheritedFrom` — or Duplicate on one — matched by
        // path) keeps its source's exclusion.
        let origin = inheritedFrom ?? workspaces.first(where: {
            $0 !== workspace && $0.workingDirectory.standardizedFileURL.path == dir.standardizedFileURL.path
        })
        if worktreeParent == nil, workspace.sshRemoteHost == nil,
           origin?.worktreeParentId == nil, origin?.sshRemoteHost == nil {
            noteRecentFolder(dir)
        }
        // Open-time truth check: the folder may already be a linked worktree
        // (`git worktree add` in any terminal) even though this call came
        // through the plain open path. Off-main, no subprocess.
        detectWorktreesOnDisk([workspace])
        scheduleSave()
        return workspace
    }

    /// One batched, subprocess-free disk probe for every plain local
    /// workspace in `candidates`, run off the main actor: a folder that
    /// `git worktree add` (or any other tool) made a linked worktree before
    /// ygbx opened it gets `detectedWorktree` set, so the sidebar's worktree
    /// mark answers "is this task in a worktree?" from git's on-disk truth
    /// instead of only the app's own create flow.
    ///
    /// Batched into a single detached task (not one per workspace) because
    /// restore calls this with the whole list at launch — the probes are
    /// cheap `stat`s + two small file reads, but N task spawns would be the
    /// expensive part. Results are dropped for workspaces closed in the
    /// meantime; worktree children and SSH folders are skipped (the first
    /// already carries the mark via `worktreeParentId`, the second can't be
    /// stat-ed locally).
    private func detectWorktreesOnDisk(_ candidates: [Workspace]) {
        let roots = candidates
            .filter { $0.worktreeParentId == nil && $0.sshRemoteHost == nil }
            .map { ($0.id, $0.rootDirectory.standardizedFileURL) }
        guard !roots.isEmpty else { return }
        Task { @MainActor in
            let answers = await Task.detached(priority: .utility) {
                roots.map { ($0.0, WorktreeDiskProbe.linkedWorktree(near: $0.1)) }
            }.value
            for (id, info) in answers {
                guard let workspace = workspaces.first(where: { $0.id == id }),
                      workspace.worktreeParentId == nil
                else { continue }
                // Same-value writes still notify @Observable; every plain row
                // reads this through `sidebarWorktreeDetail`, so a launch
                // probe answering "not a worktree" for the whole list must
                // not invalidate every row just to store nil over nil.
                guard workspace.detectedWorktree != info else { continue }
                workspace.detectedWorktree = info
            }
        }
    }

    /// Creates a git worktree of `source` and adds the resulting directory
    /// as a child workspace under it. `git worktree add` runs on a detached
    /// task so the SwiftUI sheet stays responsive; on failure the stderr
    /// goes back via the outcome so the sheet shows it inline.
    func createWorktree(
        source: Workspace,
        request: CreateWorktreeSheet.Request
    ) async -> CreateWorktreeSheet.CreateOutcome {
        switch request.kind {
        case .create(let mode, let path, let branchForDisplay):
            // repoRoot runs inside the detached task too — it is a git
            // subprocess with a 2s timeout, and on the main actor it froze
            // the UI for that long on slow/network filesystems. Ask from the
            // project's PINNED root, not the active tab's cwd: a shell that
            // `cd`-ed into another repository would otherwise create the
            // worktree in that wrong repo.
            let sourceDir = source.rootDirectory
            let failureMessage: String? = await Task.detached(priority: .userInitiated) {
                guard let repoPath = WorktreeManager.repoRoot(near: sourceDir) else {
                    return "not inside a git repository"
                }
                if case .failure(let err) = WorktreeManager.add(repoPath: repoPath, path: path, mode: mode) {
                    return err.description
                }
                return nil
            }.value
            if let failureMessage {
                return .failure(failureMessage)
            }
            let created = addWorkspace(
                workingDirectory: path,
                worktreeParent: source,
                worktreeBranch: branchForDisplay,
                template: request.template
            )
            attachExistingAsWorktree(
                created, source: source, branch: branchForDisplay, path: path
            )
            return .success
        case .adopt(let worktrees):
            // Pure sidebar materialization — no git command, the
            // directories already exist on disk. One workspace per
            // picked worktree, inserted after the source in array
            // order so sidebar grouping stays correct. A path whose
            // directory is gone is skipped (the git record may still be
            // stale); an already-open plain workspace at the same path is
            // re-parented into a worktree child instead of being silently
            // ignored by `addWorkspace`'s dedupe.
            for info in worktrees {
                guard isDirectory(info.path) else { continue }
                let adopted = addWorkspace(
                    workingDirectory: info.path,
                    worktreeParent: source,
                    worktreeBranch: info.branch,
                    template: request.template
                )
                attachExistingAsWorktree(
                    adopted, source: source, branch: info.branch, path: info.path
                )
            }
            return .success
        }
    }

    /// Turns a workspace that already existed at the target path (the
    /// `addWorkspace` dedupe path) into a proper worktree child: sets the
    /// parent link, branch and pinned path, and moves it directly after its
    /// source so the sidebar grouping stays right. No-op for a freshly
    /// created child, which already carries all three fields.
    private func attachExistingAsWorktree(
        _ workspace: Workspace,
        source: Workspace,
        branch: String?,
        path: URL
    ) {
        guard workspace.id != source.id,
              workspace.worktreeParentId != source.id
                || workspace.worktreePath == nil
        else { return }
        // A plain top-level folder re-parented here must leave the top-level
        // order too, or its id lingers as a stale entry in `sidebarEntryOrder`.
        if workspace.worktreeParentId == nil {
            sidebarEntryOrder.removeAll { $0 == workspace.id }
        }
        workspace.worktreeParentId = source.id
        workspace.worktreeBranch = branch
        workspace.worktreePath = path.standardizedFileURL
        // Worktrees render in array order right after their source, so move
        // the re-parented workspace there (a freshly created child already
        // sits at that slot and returned above).
        if let idx = workspaces.firstIndex(where: { $0 === workspace }) {
            let moved = workspaces.remove(at: idx)
            if let parentIdx = workspaces.firstIndex(where: { $0 === source }) {
                var insertAt = parentIdx + 1
                while insertAt < workspaces.count,
                      workspaces[insertAt].worktreeParentId == source.id {
                    insertAt += 1
                }
                workspaces.insert(moved, at: insertAt)
            } else {
                workspaces.append(moved)
            }
        }
        scheduleSave()
    }

    /// Worktree workspaces close through this request first so the
    /// sidebar can pop the brutalist confirm sheet before anything
    /// destructive runs. Plain workspaces skip the prompt and go
    /// straight to `closeWorkspace`. Set non-nil to mean "user asked to
    /// close this worktree, sidebar please ask them about the dir".
    /// Like every parked sheet request below, `SidebarView` empties it the
    /// moment it presents the sheet (`presentParkedSheetRequest`).
    var pendingRemovalRequest: Workspace?

    /// Create-worktree request (sidebar rows, command palette), parked by
    /// `requestCreateWorktree`.
    var pendingCreateWorktreeRequest: Workspace?

    /// SSH-workspace create request (File menu, command palette), parked by
    /// `requestCreateSSHWorkspace`. Bool because the sheet needs no payload.
    var pendingCreateSSHWorkspaceRequest = false

    /// Add-project request (sidebar ＋ button, File menu ⌘O), parked by
    /// `requestAddProject`. UUID identity-keyed like `sheetDismissRequest` so
    /// repeat requests re-fire even when the sheet is already presenting.
    var pendingAddProjectRequest: UUID?

    func requestCreateWorktree(_ workspace: Workspace) {
        pendingCreateWorktreeRequest = workspace
        revealSidebarIfHidden()
    }

    /// 回到当前任务 (⌘L / the sidebar's locate button). Parked for
    /// `SidebarView`, which owns the scroll view and the row flash: the store
    /// only says "this happened", the view decides where the row currently is.
    /// Bumped even when the sidebar is already visible so repeat presses
    /// re-scroll.
    var pendingLocateRequest: UUID?

    func requestLocateActiveTask() {
        guard active?.activeSession != nil else { return }
        revealSidebarIfHidden()
        pendingLocateRequest = UUID()
    }

    func requestCreateSSHWorkspace() {
        pendingCreateSSHWorkspaceRequest = true
        revealSidebarIfHidden()
    }

    /// Opens the unified "Add Project" sheet: open / create / clone a folder.
    func requestAddProject() {
        pendingAddProjectRequest = UUID()
        revealSidebarIfHidden()
    }

    /// `SidebarView` hosts the sheets and the ⌘⇧R rename popover and is
    /// mounted only while the sidebar is shown, so a request parked for it
    /// reveals a hidden sidebar. Not animated: the store stays SwiftUI-free;
    /// callers that want the slide wrap the request in `withAnimation`.
    private func revealSidebarIfHidden() {
        if sidebarMode == .hidden { setSidebarMode(.full) }
    }

    /// ⌘W-on-a-sheet request, parked for `SidebarView` to cancel whichever
    /// of its sheets is up (the sheet's `@State` lives in the view, so the
    /// store can only signal). Identity-keyed so repeat requests re-fire.
    /// Runtime-only.
    var sheetDismissRequest: UUID?

    func requestDismissActiveSheet() {
        sheetDismissRequest = UUID()
    }

    /// ⌘⇧R rename request, parked for `SidebarView` to act on. The active
    /// workspace's row may be unmounted — nested under a collapsed worktree
    /// parent, or scrolled out of the sidebar's `LazyVStack` — so the sidebar
    /// (not the store) has to expand/scroll it into view before the row's
    /// rename popover can anchor. Identity-keyed; cleared by the sidebar once
    /// handled.
    var pendingRenameWorkspace: Workspace?

    /// Payload for the "close source workspace, take its worktrees with
    /// it" confirm sheet. A source can't simply close on its own — its
    /// worktrees would either show as orphan rows (the sidebar fallback)
    /// or vanish silently. Either way the user's mental model breaks.
    struct CloseSourceRequest {
        let source: Workspace
        let worktrees: [Workspace]
    }

    /// Set when a top-level workspace with worktrees is being closed and
    /// the sidebar should pop the bulk confirm sheet. Plain top-level
    /// workspaces (no worktrees) close inline and never park here.
    var pendingCloseSourceRequest: CloseSourceRequest?

    /// A folder the user just closed, held open — and alive — for one beat so
    /// the window's bottom toast can hand it back.
    ///
    /// Closing a plain folder is the sidebar's most expensive reversible
    /// gesture: its tabs, their running commands, and its 已归档 records all go
    /// with it. Asking "are you sure?" before every close turns a routine tidy-up
    /// into a dialog, so the close happens immediately and this snapshot keeps
    /// the *same* workspace object (its sessions, engines and terminal state
    /// intact) for the toast's few seconds. Undo puts it back where it stood;
    /// letting the toast expire is what finally runs the teardown.
    struct PendingCloseUndo: Identifiable {
        let id = UUID()
        let workspace: Workspace
        /// The index the folder occupied, so undo restores the user's own
        /// ordering instead of appending to the end of the list.
        let index: Int
        /// Whether this folder was the active one; undo returns the user to it.
        let wasActive: Bool
        /// The folder the close handed the screen to. Undo only switches back
        /// while that successor is still active — once the user has clicked
        /// somewhere else, taking them back would be its own interruption.
        let successorId: UUID?
        /// Where the folder sat inside a virtual workspace before the close,
        /// so undoing the close hands its sidebar affiliation back too.
        let virtualWorkspaceMembership: VirtualWorkspaceMembership?
    }

    /// A workspace's slot inside one virtual workspace at a point in time.
    struct VirtualWorkspaceMembership {
        let group: VirtualWorkspace
        let groupIndex: Int
        let workspaceIndex: Int
        /// The group's own slot in the shared folder order, restored when a
        /// close emptied and removed the group.
        let entryIndex: Int
        /// The folder's own slot in the shared folder order, restored so a
        /// later move-out returns to the same relative place.
        let workspaceEntryIndex: Int
    }

    /// A reversible membership-only change (assign / move out / dissolve /
    /// rename / pin-column). Holds the exact `virtualWorkspaces` and folder
    /// order snapshots from before the change; one offer at a time, like the
    /// close undo.
    struct PendingVirtualWorkspaceUndo: Identifiable {
        let id = UUID()
        let message: String
        let snapshot: [VirtualWorkspace]
        let orderSnapshot: [UUID]
    }

    private(set) var pendingCloseUndo: PendingCloseUndo?
    private var closeUndoTimer: Task<Void, Never>?
    private(set) var pendingVirtualWorkspaceUndo: PendingVirtualWorkspaceUndo?
    private var virtualWorkspaceUndoTimer: Task<Void, Never>?
    /// Long enough to notice a mistake, short enough that a decided close is
    /// really gone. The toast draws its own countdown from the same number.
    static let closeUndoWindow: Duration = .seconds(5)
    /// The virtual-workspace undo toast uses the same five-second window.
    static let virtualWorkspaceUndoWindow: Duration = .seconds(5)

    /// Only set for the duration of the archive/delete cascade. It stops
    /// `closePane`/`closeTab` from tearing down the now-empty workspace behind
    /// the user's back — removing a folder's last task leaves the folder open,
    /// empty, ready for the next task.
    private var retainingEmptyWorkspaceId: UUID?

    /// Drop the undo offer and finish the teardown it was postponing. Called by
    /// the toast's countdown, by `terminate()`, and whenever the offer is
    /// replaced by another close.
    func commitPendingCloseUndo() {
        closeUndoTimer?.cancel()
        closeUndoTimer = nil
        guard let pending = pendingCloseUndo else { return }
        pendingCloseUndo = nil
        for pane in pending.workspace.root.allPanes {
            for tab in pane.tabs {
                // On the quit path this runs while the window is still on
                // screen, so the engine must not repaint its own exit.
                if isTerminated { silence(tab.engine) }
                tab.engine.terminate()
            }
        }
    }

    /// Hand the folder back exactly where it stood: same object, same tabs,
    /// same running commands, same 已归档 records.
    @discardableResult
    func undoCloseWorkspace() -> Workspace? {
        closeUndoTimer?.cancel()
        closeUndoTimer = nil
        guard let pending = pendingCloseUndo else { return nil }
        pendingCloseUndo = nil
        guard !isTerminated,
              !workspaces.contains(where: { $0.id == pending.workspace.id })
        else { return nil }
        workspaces.insert(pending.workspace, at: min(pending.index, workspaces.count))
        // Closing moved the folder's 已归档 records to the window-level stash;
        // undo takes them back or the restored folder would show an empty
        // 已归档 section and the same records would be listed twice.
        unstashClosedArchives(for: pending.workspace)
        // Re-closing the folder is not a membership gesture: hand its old
        // virtual workspace slot back with it.
        restoreVirtualWorkspaceMembership(
            pending.virtualWorkspaceMembership,
            workspaceId: pending.workspace.id
        )
        if pending.wasActive, activeWorkspaceId == pending.successorId {
            activeWorkspaceId = pending.workspace.id
        }
        // 撤销是「把刚才那个手势反过来」，连指着哪个文件夹一起还原：关闭时被
        // 清掉的 `focusedFolderId` 在这里复位，文件面板与侧栏选中行不会各说各话。
        focusedFolderId = pending.workspace.id
        // Watchers were stopped while the engines stayed alive. Re-arm them so
        // the row's git pill, usage gauge and conversation tracking resume
        // instead of quietly staying cold until the next prompt. A restored
        // tab that was never revealed stays dormant; its activation re-arms.
        for pane in pending.workspace.root.allPanes {
            for tab in pane.tabs where tab.pendingActivation == nil {
                updateGitWatch(for: tab)
                startCodexUsageIfNeeded(for: tab)
                startKiroConversationIfNeeded(for: tab)
            }
        }
        scheduleSave()
        // ⌘⇧W can close a folder while the sidebar is collapsed; the row has
        // to be somewhere the user can see it once they take the folder back.
        revealSidebarIfHidden()
        return pending.workspace
    }

    private func parkCloseUndo(
        for workspace: Workspace,
        at index: Int,
        wasActive: Bool,
        successorId: UUID?,
        virtualWorkspaceMembership: VirtualWorkspaceMembership?
    ) {
        // One offer at a time: a second close replaces the first, and its own
        // teardown runs immediately so parked engines cannot accumulate.
        commitPendingCloseUndo()
        pendingCloseUndo = PendingCloseUndo(
            workspace: workspace,
            index: index,
            wasActive: wasActive,
            successorId: successorId,
            virtualWorkspaceMembership: virtualWorkspaceMembership
        )
        closeUndoTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.closeUndoWindow)
            guard !Task.isCancelled else { return }
            self?.commitPendingCloseUndo()
        }
    }

    // MARK: - Virtual workspaces

    /// The one validation rule shared by creation, rename and the inline
    /// name field in the sheet. Returns a localized, user-facing message.
    func virtualWorkspaceNameError(_ raw: String, excluding groupId: UUID? = nil) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return String(localized: "Name cannot be empty", bundle: .ygbxResources)
        }
        if virtualWorkspaces.contains(where: { $0.id != groupId && $0.name == trimmed }) {
            return String(localized: "A virtual workspace with this name already exists", bundle: .ygbxResources)
        }
        return nil
    }

    /// Preflight for a destination chosen before the disk picker opens, so an
    /// invalid new-group name never opens folders first and fails afterwards.
    func virtualWorkspaceDestinationError(_ destination: VirtualWorkspaceDestination) -> String? {
        switch destination {
        case .root: return nil
        case .group(let id):
            return virtualWorkspaces.contains(where: { $0.id == id })
                ? nil
                : String(localized: "Virtual workspace no longer exists", bundle: .ygbxResources)
        case .new(let name, _):
            return virtualWorkspaceNameError(name)
        }
    }

    /// Open folders picked from disk (deduplicating against already-open
    /// directories) and file them, together with `existingIds`, into
    /// `destination` as one user-visible action.
    ///
    /// Callers must preflight `virtualWorkspaceDestinationError` first so no
    /// folder is opened for a doomed destination. Undo covers only the
    /// membership change (`pushVirtualWorkspaceUndo`), leaving newly opened
    /// workspaces and their terminals intact — undoing a group is not a close.
    @discardableResult
    func addAndFileProjects(
        urls: [URL],
        existingIds: [UUID] = [],
        to destination: VirtualWorkspaceDestination,
        activateOpened: Bool = false
    ) -> [UUID] {
        let classified = VirtualWorkspaceDiskFolder.classify(urls, workspaces: workspaces)
        var ids: [UUID] = []
        for url in classified.newURLs {
            let workspace = addWorkspace(workingDirectory: url, activate: activateOpened)
            ids.append(workspace.id)
        }
        for id in classified.existingWorkspaceIds + existingIds where !ids.contains(id) {
            ids.append(id)
        }
        guard !ids.isEmpty else { return [] }
        switch destination {
        case .root:
            break
        case .group(let groupId):
            assignWorkspaces(ids, to: groupId)
        case .new(let name, let color):
            createVirtualWorkspace(name: name, color: color, workspaceIds: ids)
        }
        return ids
    }

    /// The single commit unit for the unified "Add / File Projects" sheet.
    /// Materializes every new source (disk folders, created folders, cloned
    /// repos, SSH remotes) and files both new and already-open projects into
    /// `destination` with one membership snapshot, so the user sees one toast
    /// and one undo. Callers must preflight `virtualWorkspaceDestinationError`.
    @discardableResult
    func commitProjectIntent(
        urls: [URL],
        createURLs: [URL] = [],
        existingIds: [UUID] = [],
        sshHosts: [(host: String, customTitle: String?)] = [],
        to destination: VirtualWorkspaceDestination,
        activateOpened: Bool = false
    ) -> [UUID] {
        // `.create` rows are staged before any disk work happens; the folder
        // itself is minted here so a basket that is never submitted leaves no
        // empty directory behind. An existing path (created by another app in
        // the meantime) is opened as-is instead of overwriting anything.
        let fm = FileManager.default
        for url in createURLs {
            let destination = url.standardizedFileURL
            guard !fm.fileExists(atPath: destination.path) else { continue }
            try? fm.createDirectory(at: destination, withIntermediateDirectories: false)
        }
        let classified = VirtualWorkspaceDiskFolder.classify(
            urls + createURLs,
            workspaces: workspaces
        )
        var ids: [UUID] = []
        for url in classified.newURLs {
            let workspace = addWorkspace(workingDirectory: url, activate: activateOpened)
            ids.append(workspace.id)
        }
        for (host, customTitle) in sshHosts {
            guard let normalized = Self.normalizedSSHHost(host) else { continue }
            if let existing = workspaces.first(where: { $0.sshRemoteHost == normalized }) {
                if !ids.contains(existing.id) { ids.append(existing.id) }
                continue
            }
            let workspace = addWorkspace(
                sshRemoteHost: normalized,
                customTitle: customTitle,
                activate: activateOpened
            )
            if let customTitle {
                renameWorkspace(workspace, to: customTitle)
            }
            ids.append(workspace.id)
        }
        for id in classified.existingWorkspaceIds + existingIds where !ids.contains(id) {
            ids.append(id)
        }
        guard !ids.isEmpty else { return [] }
        switch destination {
        case .root:
            break
        case .group(let groupId):
            assignWorkspaces(ids, to: groupId)
        case .new(let name, let color):
            createVirtualWorkspace(name: name, color: color, workspaceIds: ids)
        }
        return ids
    }

    /// If a `.new` destination was already materialized by an earlier partial
    /// commit (e.g. a clone retry), reuse that group instead of failing the
    /// duplicate-name check.
    func resolvedDestination(_ destination: VirtualWorkspaceDestination) -> VirtualWorkspaceDestination {
        guard case .new(let name, _) = destination else { return destination }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = virtualWorkspaces.first(where: { $0.name == trimmed }) {
            return .group(existing.id)
        }
        return destination
    }

    /// Create a group and file `workspaceIds` into it in one atomic step.
    /// Returns nil for invalid name / empty or invalid selection.
    @discardableResult
    func createVirtualWorkspace(
        name: String,
        color: VirtualWorkspaceColor,
        workspaceIds: [UUID]
    ) -> UUID? {
        guard virtualWorkspaceNameError(name) == nil else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = assignableWorkspaceIds(workspaceIds)
        guard !ids.isEmpty else { return nil }
        let before = virtualWorkspaces
        let beforeOrder = sidebarEntryOrder
        var next = before
        for index in next.indices {
            next[index].workspaceIds.removeAll { ids.contains($0) }
        }
        next.removeAll { $0.workspaceIds.isEmpty }
        let group = VirtualWorkspace(
            id: UUID(),
            name: trimmed,
            color: color,
            collapsed: true,
            workspaceIds: ids,
            isPinned: false,
            createdAt: Date()
        )
        next.append(group)
        virtualWorkspaces = next
        removeDroppedGroupIdsFromOrder(before: before, after: next)
        // The aggregate folder joins the shared top-level order at the end.
        if !sidebarEntryOrder.contains(group.id) { sidebarEntryOrder.append(group.id) }
        pushVirtualWorkspaceUndo(
            message: String.localizedStringWithFormat(
                String(localized: "Moved %d project(s) to “%@”", bundle: .ygbxResources),
                ids.count, trimmed
            ),
            snapshot: before,
            orderSnapshot: beforeOrder
        )
        scheduleSave()
        return group.id
    }

    /// File projects into an existing group. Membership is exclusive: ids
    /// already in another group are removed from it first; groups emptied by
    /// the move disappear. The target collapses, matching drag-to-card.
    func assignWorkspaces(_ ids: [UUID], to groupId: UUID) {
        guard let targetIndex = virtualWorkspaces.firstIndex(where: { $0.id == groupId }) else { return }
        let valid = assignableWorkspaceIds(ids)
        guard !valid.isEmpty else { return }
        let alreadyThere = Set(virtualWorkspaces[targetIndex].workspaceIds)
        let moving = valid.filter { !alreadyThere.contains($0) }
        guard !moving.isEmpty else { return }
        let before = virtualWorkspaces
        let beforeOrder = sidebarEntryOrder
        var next = before
        for index in next.indices where index != targetIndex {
            next[index].workspaceIds.removeAll { moving.contains($0) }
        }
        next.removeAll { $0.workspaceIds.isEmpty }
        guard let newTargetIndex = next.firstIndex(where: { $0.id == groupId }) else { return }
        next[newTargetIndex].workspaceIds.append(contentsOf: moving)
        next[newTargetIndex].collapsed = true
        guard next != before else { return }
        virtualWorkspaces = next
        removeDroppedGroupIdsFromOrder(before: before, after: next)
        let groupName = next[newTargetIndex].name
        pushVirtualWorkspaceUndo(
            message: String.localizedStringWithFormat(
                String(localized: "Moved %d project(s) to “%@”", bundle: .ygbxResources),
                moving.count, groupName
            ),
            snapshot: before,
            orderSnapshot: beforeOrder
        )
        scheduleSave()
    }

    /// Move one project back to ungrouped (全部项目). The project stays active if it was.
    func moveOutWorkspace(_ id: UUID) {
        guard let workspace = workspaces.first(where: { $0.id == id }),
              virtualWorkspaces.contains(where: { $0.workspaceIds.contains(id) })
        else { return }
        let before = virtualWorkspaces
        let beforeOrder = sidebarEntryOrder
        var next = before
        for index in next.indices {
            next[index].workspaceIds.removeAll { $0 == id }
        }
        next.removeAll { $0.workspaceIds.isEmpty }
        virtualWorkspaces = next
        removeDroppedGroupIdsFromOrder(before: before, after: next)
        pushVirtualWorkspaceUndo(
            message: String.localizedStringWithFormat(
                String(localized: "Moved “%@” to ungrouped projects", bundle: .ygbxResources),
                workspace.title
            ),
            snapshot: before,
            orderSnapshot: beforeOrder
        )
        scheduleSave()
    }

    /// Delete only the group; every project and its sessions stay untouched.
    func dissolveVirtualWorkspace(_ groupId: UUID) {
        guard let index = virtualWorkspaces.firstIndex(where: { $0.id == groupId }) else { return }
        let group = virtualWorkspaces[index]
        let before = virtualWorkspaces
        let beforeOrder = sidebarEntryOrder
        virtualWorkspaces.remove(at: index)
        sidebarEntryOrder.removeAll { $0 == groupId }
        pushVirtualWorkspaceUndo(
            message: String.localizedStringWithFormat(
                String(localized: "Dissolved “%@” — %d project(s) returned", bundle: .ygbxResources),
                group.name, group.workspaceIds.count
            ),
            snapshot: before,
            orderSnapshot: beforeOrder
        )
        scheduleSave()
    }

    @discardableResult
    func renameVirtualWorkspace(_ groupId: UUID, to name: String) -> Bool {
        guard let index = virtualWorkspaces.firstIndex(where: { $0.id == groupId }) else { return false }
        guard virtualWorkspaceNameError(name, excluding: groupId) == nil else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard virtualWorkspaces[index].name != trimmed else { return true }
        let before = virtualWorkspaces
        let beforeOrder = sidebarEntryOrder
        virtualWorkspaces[index].name = trimmed
        pushVirtualWorkspaceUndo(
            message: String.localizedStringWithFormat(
                String(localized: "Renamed to “%@”", bundle: .ygbxResources),
                trimmed
            ),
            snapshot: before,
            orderSnapshot: beforeOrder
        )
        scheduleSave()
        return true
    }

    func toggleVirtualWorkspaceCollapsed(_ groupId: UUID) {
        guard let index = virtualWorkspaces.firstIndex(where: { $0.id == groupId }) else { return }
        virtualWorkspaces[index].collapsed.toggle()
        scheduleSave()
    }

    /// Reveal a collapsed aggregate folder (used when scrolling to / renaming
    /// one of its members). Writes through to persistence like a folder fold.
    func expandVirtualWorkspace(_ groupId: UUID) {
        guard let index = virtualWorkspaces.firstIndex(where: { $0.id == groupId }),
              virtualWorkspaces[index].collapsed
        else { return }
        virtualWorkspaces[index].collapsed = false
        scheduleSave()
    }

    func expandVirtualWorkspace(containing workspaceId: UUID) {
        guard let group = ownerVirtualWorkspace(for: workspaceId) else { return }
        expandVirtualWorkspace(group.id)
    }

    /// Pin / unpin an aggregate folder, matching `setPinned(_:for:)` for a
    /// real folder. Not a membership change, so no undo toast.
    func setPinned(_ pinned: Bool, forVirtualWorkspace groupId: UUID) {
        guard let index = virtualWorkspaces.firstIndex(where: { $0.id == groupId }),
              virtualWorkspaces[index].isPinned != pinned
        else { return }
        virtualWorkspaces[index].isPinned = pinned
        scheduleSave()
    }

    func ownerVirtualWorkspace(for workspaceId: UUID) -> VirtualWorkspace? {
        virtualWorkspaces.first { $0.workspaceIds.contains(workspaceId) }
    }

    /// Group ids with at least one project matching the query under the same
    /// rule as `SidebarListRules.projectMatches`. Drives temporary expansion
    /// only — never writes `collapsed`, never moves the search cursor.
    func virtualWorkspaceSearchExpands(for query: String) -> Set<UUID> {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var out = Set<UUID>()
        for group in virtualWorkspaces {
            let matches = SidebarListRules.matchingWorkspaces(
                in: group,
                workspaces: workspaces,
                filter: sidebarFilter,
                query: needle
            )
            if !matches.isEmpty { out.insert(group.id) }
        }
        return out
    }

    /// Drop the pending virtual-workspace undo offer without restoring.
    func commitPendingVirtualWorkspaceUndo() {
        virtualWorkspaceUndoTimer?.cancel()
        virtualWorkspaceUndoTimer = nil
        pendingVirtualWorkspaceUndo = nil
    }

    /// Restore the exact snapshot captured before the latest membership
    /// change and persist it. No-op when there is no offer.
    @discardableResult
    func undoVirtualWorkspaceChange() -> Bool {
        virtualWorkspaceUndoTimer?.cancel()
        virtualWorkspaceUndoTimer = nil
        guard let pending = pendingVirtualWorkspaceUndo else { return false }
        pendingVirtualWorkspaceUndo = nil
        let sanitized = VirtualWorkspaceRules.sanitize(pending.snapshot, workspaces: workspaces)
        let restoredOrder = VirtualWorkspaceRules.normalizedEntryOrder(
            pending.orderSnapshot,
            workspaces: workspaces,
            groups: sanitized
        )
        guard sanitized != virtualWorkspaces || restoredOrder != sidebarEntryOrder else { return false }
        virtualWorkspaces = sanitized
        sidebarEntryOrder = restoredOrder
        syncWorkspacesOrderToEntries()
        scheduleSave()
        return true
    }

    private func pushVirtualWorkspaceUndo(
        message: String,
        snapshot: [VirtualWorkspace],
        orderSnapshot: [UUID]
    ) {
        virtualWorkspaceUndoTimer?.cancel()
        let offer = PendingVirtualWorkspaceUndo(
            message: message,
            snapshot: snapshot,
            orderSnapshot: orderSnapshot
        )
        pendingVirtualWorkspaceUndo = offer
        virtualWorkspaceUndoTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.virtualWorkspaceUndoWindow)
            guard !Task.isCancelled else { return }
            guard self?.pendingVirtualWorkspaceUndo?.id == offer.id else { return }
            self?.commitPendingVirtualWorkspaceUndo()
        }
    }

    /// Existing, top-level workspaces only — worktrees follow their parent
    /// row and are never individually stored.
    private func assignableWorkspaceIds(_ ids: [UUID]) -> [UUID] {
        let assignable = Set(workspaces.filter { $0.worktreeParentId == nil }.map(\.id))
        var seen = Set<UUID>()
        return ids.filter { assignable.contains($0) && seen.insert($0).inserted }
    }

    private func virtualWorkspaceMembership(for workspaceId: UUID) -> VirtualWorkspaceMembership? {
        for (groupIndex, group) in virtualWorkspaces.enumerated() {
            if let workspaceIndex = group.workspaceIds.firstIndex(of: workspaceId) {
                return VirtualWorkspaceMembership(
                    group: group,
                    groupIndex: groupIndex,
                    workspaceIndex: workspaceIndex,
                    entryIndex: sidebarEntryOrder.firstIndex(of: group.id) ?? groupIndex,
                    workspaceEntryIndex: sidebarEntryOrder.firstIndex(of: workspaceId) ?? 0
                )
            }
        }
        return nil
    }

    private func removeDroppedGroupIdsFromOrder(
        before: [VirtualWorkspace],
        after: [VirtualWorkspace]
    ) {
        let kept = Set(after.map(\.id))
        let dropped = Set(before.map(\.id)).subtracting(kept)
        guard !dropped.isEmpty else { return }
        sidebarEntryOrder.removeAll { dropped.contains($0) }
    }

    private func removeWorkspaceFromVirtualWorkspaces(_ workspaceId: UUID) {
        let before = virtualWorkspaces
        for index in virtualWorkspaces.indices {
            virtualWorkspaces[index].workspaceIds.removeAll { $0 == workspaceId }
        }
        virtualWorkspaces.removeAll { $0.workspaceIds.isEmpty }
        removeDroppedGroupIdsFromOrder(before: before, after: virtualWorkspaces)
    }

    private func restoreVirtualWorkspaceMembership(
        _ membership: VirtualWorkspaceMembership?,
        workspaceId: UUID
    ) {
        guard let membership,
              !virtualWorkspaces.contains(where: { $0.workspaceIds.contains(workspaceId) })
        else { return }
        if let index = virtualWorkspaces.firstIndex(where: { $0.id == membership.group.id }) {
            let insertAt = min(max(0, membership.workspaceIndex), virtualWorkspaces[index].workspaceIds.count)
            virtualWorkspaces[index].workspaceIds.insert(workspaceId, at: insertAt)
        } else {
            var group = membership.group
            group.workspaceIds = [workspaceId]
            let insertAt = min(max(0, membership.groupIndex), virtualWorkspaces.count)
            virtualWorkspaces.insert(group, at: insertAt)
            if !sidebarEntryOrder.contains(group.id) {
                let orderAt = min(max(0, membership.entryIndex), sidebarEntryOrder.count)
                sidebarEntryOrder.insert(group.id, at: orderAt)
            }
        }
        if !sidebarEntryOrder.contains(workspaceId) {
            let orderAt = min(max(0, membership.workspaceEntryIndex), sidebarEntryOrder.count)
            sidebarEntryOrder.insert(workspaceId, at: orderAt)
        }
    }

    /// The unified project list read (folders + aggregate virtual workspace
    /// folders) for the sidebar, shortcuts and tests.
    func projectGroups() -> SidebarProjectGroups {
        SidebarListRules.projectEntries(
            workspaces: workspaces,
            virtualWorkspaces: virtualWorkspaces,
            manualOrder: sidebarEntryOrder,
            filter: sidebarFilter,
            query: sidebarQuery,
            scope: sidebarSearchScope
        )
    }

    /// Manual drag reorder across the mixed top-level list. Folders are
    /// always shown in this order regardless of the active task sort key, so
    /// dragging works in every mode. The dragged entry takes the target's
    /// slot; moving down lands after the target, matching the old folder-row
    /// drop semantics. Real `workspaces` order is kept in lockstep so every
    /// existing reader sees the same manual order.
    func moveSidebarEntry(_ movingId: UUID, onto targetId: UUID) {
        guard movingId != targetId,
              let from = sidebarEntryOrder.firstIndex(of: movingId),
              let to = sidebarEntryOrder.firstIndex(of: targetId)
        else { return }
        sidebarEntryOrder.remove(at: from)
        let insertAt = min(max(to, 0), sidebarEntryOrder.count)
        sidebarEntryOrder.insert(movingId, at: insertAt)
        syncWorkspacesOrderToEntries()
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
    }

    /// Whether `movingId` may be dropped before/after `targetId` in the
    /// top-level list. Pinned entries always lead their section, so a drag
    /// across the pin boundary cannot change the visible order and is
    /// refused rather than silently doing nothing.
    func canReorderSidebarEntry(_ movingId: UUID, onto targetId: UUID) -> Bool {
        guard movingId != targetId,
              sidebarEntryOrder.contains(movingId),
              sidebarEntryOrder.contains(targetId),
              let movingPinned = sidebarEntryPinned(movingId),
              let targetPinned = sidebarEntryPinned(targetId)
        else { return false }
        return movingPinned == targetPinned
    }

    /// Pin bucket of a top-level sidebar entry (real folder or virtual group).
    private func sidebarEntryPinned(_ id: UUID) -> Bool? {
        if let workspace = workspaces.first(where: { $0.id == id }) {
            return workspace.isPinned
        }
        if let group = virtualWorkspaces.first(where: { $0.id == id }) {
            return group.isPinned
        }
        return nil
    }

    /// Edge-aware top-level reorder: insert `movingId` directly before or
    /// after `targetId` in the shared manual order.
    @discardableResult
    func moveSidebarEntry(_ movingId: UUID, relativeTo targetId: UUID, placement: ReorderPlacement) -> Bool {
        guard canReorderSidebarEntry(movingId, onto: targetId),
              let from = sidebarEntryOrder.firstIndex(of: movingId)
        else { return false }
        sidebarEntryOrder.remove(at: from)
        guard let targetIndex = sidebarEntryOrder.firstIndex(of: targetId) else { return false }
        let insertAt = placement == .before ? targetIndex : targetIndex + 1
        sidebarEntryOrder.insert(movingId, at: min(max(insertAt, 0), sidebarEntryOrder.count))
        syncWorkspacesOrderToEntries()
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
        return true
    }

    /// Whether `movingId` can be sent to the bottom of the list by dropping
    /// past the last row. Only entries in the bottom-most pin bucket qualify —
    /// the trailing drop zone sits below the unpinned section.
    func canMoveSidebarEntryToEnd(_ movingId: UUID) -> Bool {
        guard sidebarEntryOrder.contains(movingId),
              let movingPinned = sidebarEntryPinned(movingId),
              let lastId = sidebarEntryOrder.last(where: { sidebarEntryPinned($0) != nil }),
              let lastPinned = sidebarEntryPinned(lastId)
        else { return false }
        guard movingPinned == lastPinned else { return false }
        // Already the last entry in its bucket — nothing to move.
        let bucket = sidebarEntryOrder.filter { sidebarEntryPinned($0) == movingPinned }
        return bucket.last != movingId
    }

    @discardableResult
    func moveSidebarEntryToEnd(_ movingId: UUID) -> Bool {
        guard canMoveSidebarEntryToEnd(movingId),
              let movingPinned = sidebarEntryPinned(movingId),
              let from = sidebarEntryOrder.firstIndex(of: movingId)
        else { return false }
        sidebarEntryOrder.remove(at: from)
        // Insert after the last entry of the same bucket.
        let lastSameBucket = sidebarEntryOrder.lastIndex { sidebarEntryPinned($0) == movingPinned }
        let insertAt = lastSameBucket.map { $0 + 1 } ?? sidebarEntryOrder.count
        sidebarEntryOrder.insert(movingId, at: min(max(insertAt, 0), sidebarEntryOrder.count))
        syncWorkspacesOrderToEntries()
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
        return true
    }

    /// Reorder one member folder inside its aggregate folder's manual order.
    func moveWorkspace(inVirtualWorkspace groupId: UUID, movingId: UUID, onto targetId: UUID) {
        guard movingId != targetId,
              let groupIndex = virtualWorkspaces.firstIndex(where: { $0.id == groupId }),
              let from = virtualWorkspaces[groupIndex].workspaceIds.firstIndex(of: movingId),
              let to = virtualWorkspaces[groupIndex].workspaceIds.firstIndex(of: targetId)
        else { return }
        virtualWorkspaces[groupIndex].workspaceIds.remove(at: from)
        let insertAt = min(max(to, 0), virtualWorkspaces[groupIndex].workspaceIds.count)
        virtualWorkspaces[groupIndex].workspaceIds.insert(movingId, at: insertAt)
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
    }

    /// Whether `movingId` may be dropped before/after `targetId` inside the
    /// group. Pinned members lead the group, so cross-bucket drags are refused.
    func canReorderWorkspace(inVirtualWorkspace groupId: UUID, movingId: UUID, onto targetId: UUID) -> Bool {
        guard movingId != targetId,
              let group = virtualWorkspaces.first(where: { $0.id == groupId }),
              group.workspaceIds.contains(movingId),
              group.workspaceIds.contains(targetId),
              let moving = workspaces.first(where: { $0.id == movingId }),
              let target = workspaces.first(where: { $0.id == targetId })
        else { return false }
        return moving.isPinned == target.isPinned
    }

    @discardableResult
    func moveWorkspace(
        inVirtualWorkspace groupId: UUID,
        movingId: UUID,
        relativeTo targetId: UUID,
        placement: ReorderPlacement
    ) -> Bool {
        guard canReorderWorkspace(inVirtualWorkspace: groupId, movingId: movingId, onto: targetId),
              let groupIndex = virtualWorkspaces.firstIndex(where: { $0.id == groupId }),
              let from = virtualWorkspaces[groupIndex].workspaceIds.firstIndex(of: movingId)
        else { return false }
        virtualWorkspaces[groupIndex].workspaceIds.remove(at: from)
        guard let targetIndex = virtualWorkspaces[groupIndex].workspaceIds.firstIndex(of: targetId) else {
            return false
        }
        let insertAt = placement == .before ? targetIndex : targetIndex + 1
        virtualWorkspaces[groupIndex].workspaceIds.insert(
            movingId,
            at: min(max(insertAt, 0), virtualWorkspaces[groupIndex].workspaceIds.count)
        )
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
        return true
    }

    func canMoveWorkspaceToEnd(inVirtualWorkspace groupId: UUID, movingId: UUID) -> Bool {
        guard let group = virtualWorkspaces.first(where: { $0.id == groupId }),
              group.workspaceIds.contains(movingId),
              let moving = workspaces.first(where: { $0.id == movingId })
        else { return false }
        let bucket = group.workspaceIds.filter { id in
            workspaces.first(where: { $0.id == id })?.isPinned == moving.isPinned
        }
        return bucket.last != movingId
    }

    @discardableResult
    func moveWorkspaceToEnd(inVirtualWorkspace groupId: UUID, movingId: UUID) -> Bool {
        guard canMoveWorkspaceToEnd(inVirtualWorkspace: groupId, movingId: movingId),
              let groupIndex = virtualWorkspaces.firstIndex(where: { $0.id == groupId }),
              let moving = workspaces.first(where: { $0.id == movingId }),
              let from = virtualWorkspaces[groupIndex].workspaceIds.firstIndex(of: movingId)
        else { return false }
        virtualWorkspaces[groupIndex].workspaceIds.remove(at: from)
        let lastSameBucket = virtualWorkspaces[groupIndex].workspaceIds.lastIndex { id in
            workspaces.first(where: { $0.id == id })?.isPinned == moving.isPinned
        }
        let insertAt = lastSameBucket.map { $0 + 1 } ?? virtualWorkspaces[groupIndex].workspaceIds.count
        virtualWorkspaces[groupIndex].workspaceIds.insert(
            movingId,
            at: min(max(insertAt, 0), virtualWorkspaces[groupIndex].workspaceIds.count)
        )
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
        return true
    }

    // MARK: - 任务手动排序（侧边栏拖动）

    /// Tasks in manual drag order for one workspace: each main task followed
    /// by its side tasks, pinned tasks first inside each bucket, unknown ids
    /// falling back to their natural `taskRows` position.
    func manualTaskOrder(for workspace: Workspace) -> [UUID] {
        let rows = workspace.taskRows
        let stored = sidebarTaskOrder[workspace.id] ?? []
        var rank: [UUID: Int] = [:]
        rank.reserveCapacity(stored.count)
        for (index, id) in stored.enumerated() { rank[id] = index }

        func ordered(_ group: [TaskRow]) -> [UUID] {
            group.enumerated()
                .sorted { lhs, rhs in
                    let lp = lhs.element.session.isPinned ? 0 : 1
                    let rp = rhs.element.session.isPinned ? 0 : 1
                    if lp != rp { return lp < rp }
                    let lr = rank[lhs.element.id] ?? Int.max
                    let rr = rank[rhs.element.id] ?? Int.max
                    if lr != rr { return lr < rr }
                    return lhs.offset < rhs.offset
                }
                .map(\.element.id)
        }

        let mains = rows.filter { !$0.isSide }
        var sidesByParent: [UUID: [TaskRow]] = [:]
        for row in rows where row.isSide {
            if let parent = row.session.parentId {
                sidesByParent[parent, default: []].append(row)
            }
        }
        var out: [UUID] = []
        out.reserveCapacity(rows.count)
        for main in ordered(mains) {
            out.append(main)
            if let sides = sidesByParent[main] {
                out.append(contentsOf: ordered(sides))
            }
        }
        return out
    }

    /// Stably reorders `rows` by the workspace's manual task order. Rows not
    /// in the stored order keep their relative position at the end; pinned
    /// partitioning is left to the caller's sort (`SidebarListRules.sortTasks`).
    func orderTasksManually(_ rows: [TaskRow], in workspace: Workspace) -> [TaskRow] {
        let stored = sidebarTaskOrder[workspace.id] ?? []
        guard !stored.isEmpty else { return rows }
        var rank: [UUID: Int] = [:]
        rank.reserveCapacity(stored.count)
        for (index, id) in stored.enumerated() { rank[id] = index }
        return rows.enumerated()
            .sorted { lhs, rhs in
                let lr = rank[lhs.element.id] ?? Int.max
                let rr = rank[rhs.element.id] ?? Int.max
                if lr != rr { return lr < rr }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Whether `movingId` may be dropped before/after `targetId` inside the
    /// folder's task tree: both live tasks of this workspace, same kind
    /// (main vs. side), side tasks sharing one parent, and same pin bucket.
    func canReorderSidebarTask(_ movingId: UUID, onto targetId: UUID, in workspace: Workspace) -> Bool {
        guard movingId != targetId,
              let moving = workspace.taskRows.first(where: { $0.id == movingId }),
              let target = workspace.taskRows.first(where: { $0.id == targetId }),
              moving.isSide == target.isSide,
              moving.session.isPinned == target.session.isPinned
        else { return false }
        if moving.isSide {
            return moving.session.parentId != nil && moving.session.parentId == target.session.parentId
        }
        return true
    }

    /// Whether `movingId` can be sent to the end of its sibling group (the
    /// trailing drop zone inside a folder's task list).
    func canMoveSidebarTaskToEnd(_ movingId: UUID, in workspace: Workspace) -> Bool {
        guard let moving = workspace.taskRows.first(where: { $0.id == movingId }) else { return false }
        let siblings = manualTaskOrder(for: workspace).filter { id in
            guard let row = workspace.taskRows.first(where: { $0.id == id }) else { return false }
            guard row.isSide == moving.isSide else { return false }
            if moving.isSide { return row.session.parentId == moving.session.parentId }
            return true
        }
        return siblings.last != movingId
    }

    @discardableResult
    func moveSidebarTask(
        _ movingId: UUID,
        relativeTo targetId: UUID,
        placement: ReorderPlacement,
        in workspace: Workspace
    ) -> Bool {
        guard canReorderSidebarTask(movingId, onto: targetId, in: workspace) else { return false }
        var order = manualTaskOrder(for: workspace)
        guard let from = order.firstIndex(of: movingId) else { return false }
        order.remove(at: from)
        guard let targetIndex = order.firstIndex(of: targetId) else { return false }
        let insertAt = placement == .before ? targetIndex : targetIndex + 1
        order.insert(movingId, at: min(max(insertAt, 0), order.count))
        commitTaskOrder(order, in: workspace)
        return true
    }

    @discardableResult
    func moveSidebarTaskToEnd(_ movingId: UUID, in workspace: Workspace) -> Bool {
        guard canMoveSidebarTaskToEnd(movingId, in: workspace) else { return false }
        var order = manualTaskOrder(for: workspace)
        guard let from = order.firstIndex(of: movingId),
              let moving = workspace.taskRows.first(where: { $0.id == movingId })
        else { return false }
        order.remove(at: from)
        let lastSibling = order.lastIndex { id in
            guard let row = workspace.taskRows.first(where: { $0.id == id }) else { return false }
            guard row.isSide == moving.isSide else { return false }
            if moving.isSide { return row.session.parentId == moving.session.parentId }
            return true
        }
        let insertAt = lastSibling.map { $0 + 1 } ?? order.count
        order.insert(movingId, at: min(max(insertAt, 0), order.count))
        commitTaskOrder(order, in: workspace)
        return true
    }

    private func commitTaskOrder(_ order: [UUID], in workspace: Workspace) {
        sidebarTaskOrder[workspace.id] = order
        // A manual drop only sticks under manual sort: switch the project
        // list over so the drop lands where the user put it instead of
        // snapping back to a date order.
        if sidebarSortKey != .manual {
            setSidebarSort(.manual)
        }
        SidebarCircuitReadCoordinator.shared.releaseOrderOverrides(projectId: workspace.id)
        scheduleSave()
    }

    /// Reorder `workspaces` so its top-level order agrees with the shared
    /// manual order, keeping every worktree directly after its parent.
    private func syncWorkspacesOrderToEntries() {
        guard !workspaces.isEmpty else { return }
        let byId = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        let allIds = Set(workspaces.map(\.id))
        var emitted = Set<UUID>()
        var result: [Workspace] = []

        func appendFamily(_ workspace: Workspace) {
            guard emitted.insert(workspace.id).inserted else { return }
            result.append(workspace)
            for child in workspaces
            where child.worktreeParentId == workspace.id && !emitted.contains(child.id) {
                emitted.insert(child.id)
                result.append(child)
            }
        }

        for id in sidebarEntryOrder {
            guard let workspace = byId[id] else { continue }
            let isTopLevel = workspace.worktreeParentId == nil
                || !allIds.contains(workspace.worktreeParentId!)
            if isTopLevel { appendFamily(workspace) }
        }
        for workspace in workspaces where !emitted.contains(workspace.id) {
            appendFamily(workspace)
        }
        if result.map(\.id) != workspaces.map(\.id) {
            workspaces = result
        }
    }

    /// UI-level close request. Callers from the sidebar (× button, right-
    /// click menu) and the ⌘⇧W menu item both funnel here so the questions
    /// only live in one place.
    ///
    /// A plain folder — no worktrees, nothing removed from disk — closes
    /// immediately and is offered back through `pendingCloseUndo`; that is the
    /// whole "close, but you get it back" contract. The two cases that touch
    /// disk or other folders keep asking first: a worktree's removal sheet and
    /// a source folder's bulk close.
    func requestCloseWorkspace(_ workspace: Workspace) {
        if workspace.worktreeParentId != nil {
            pendingRemovalRequest = workspace
            revealSidebarIfHidden()
            return
        }
        let worktrees = workspaces.filter { $0.worktreeParentId == workspace.id }
        if worktrees.isEmpty {
            closeWorkspace(workspace, parksUndo: true)
            return
        }
        pendingCloseSourceRequest = CloseSourceRequest(source: workspace, worktrees: worktrees)
        revealSidebarIfHidden()
    }

    /// Performs the deferred source-with-worktrees close from the sheet.
    /// `alsoDelete = true` runs `git worktree remove --force` + branch-d
    /// for each child before closing the source (the v0.18.x default
    /// behaviour, now opt-in via the sheet's checkbox). First failing
    /// git remove aborts and surfaces stderr. `alsoDelete = false` just
    /// drops the workspaces from the sidebar — disk untouched.
    func performCloseSource(_ request: CloseSourceRequest, alsoDelete: Bool) async -> String? {
        if alsoDelete {
            for worktree in request.worktrees {
                if let message = await removeWorktreeDirectory(worktree) {
                    return message
                }
            }
        }
        for worktree in request.worktrees { closeWorkspace(worktree) }
        closeWorkspace(request.source)
        return nil
    }

    /// Zombie-clean sidebar worktree workspaces against `git worktree list`.
    /// Runs once at app launch (AppDelegate calls it after every window's
    /// store is restored). Only handles the *removal* side — a sidebar
    /// entry whose worktree directory was deleted from disk (e.g. CLI
    /// `git worktree remove` while ygbx was closed) gets dropped.
    ///
    /// v0.19.0 removed the disk → sidebar adopt path: ygbx no longer
    /// surfaces worktrees the user created via CLI or another tool. To
    /// see them, the user explicitly goes through Create Worktree →
    /// "adopt existing worktree" mode. Reasoning: v0.18.x's auto-adopt
    /// caused noisy sidebars + scared users into not closing entries
    /// (close was destructive then). state.json + user action is now
    /// the single source of truth for what ygbx displays.
    ///
    /// Subprocess fan-out runs off the main actor in a TaskGroup so a
    /// user with N source repos doesn't pay N × ~100ms blocked on launch.
    /// Results apply back on the main actor in source order.
    func reconcileWorktrees() async {
        // Snapshot inputs on the main actor before hopping off — Workspace
        // is @MainActor so the closure can't touch its properties from
        // background tasks.
        //
        // Where to ask git: each worktree's own pinned directory, then the
        // source's cwd. Not the source's cwd alone — it follows the active
        // tab, which may sit in another repository, and asked there git
        // lists none of these worktrees: every one was dropped as a zombie.
        let inputs: [(index: Int, sourceId: UUID, askFrom: [URL])] = workspaces.enumerated().compactMap { index, source in
            guard source.worktreeParentId == nil else { return nil }
            let worktrees = workspaces.filter { $0.worktreeParentId == source.id }
            guard !worktrees.isEmpty else { return nil }
            return (index, source.id, worktrees.map(\.diskPath) + [source.rootDirectory])
        }
        guard !inputs.isEmpty else { return }

        let results: [(index: Int, sourceId: UUID, infos: [WorktreeManager.Info])] = await withTaskGroup(
            of: (index: Int, sourceId: UUID, infos: [WorktreeManager.Info])?.self
        ) { group in
            for input in inputs {
                group.addTask {
                    // Not "the first answer wins": a source's worktrees need
                    // not share one repository (each was created from where
                    // its active tab sat), and a live worktree is always on
                    // the list its own directory gives. A directory an
                    // earlier answer already listed is not asked again.
                    var infos: [WorktreeManager.Info] = []
                    var listed: Set<String> = []
                    for directory in input.askFrom where !listed.contains(directory.standardizedFileURL.path) {
                        guard case .success(let more) = WorktreeManager.list(repoPath: directory) else { continue }
                        infos += more
                        listed.formUnion(more.map { $0.path.standardizedFileURL.path })
                    }
                    return infos.isEmpty ? nil : (input.index, input.sourceId, infos)
                }
            }
            var collected: [(index: Int, sourceId: UUID, infos: [WorktreeManager.Info])] = []
            for await result in group { if let result { collected.append(result) } }
            return collected.sorted { $0.index < $1.index }
        }

        for result in results {
            guard let source = workspaces.first(where: { $0.id == result.sourceId }) else { continue }
            reconcile(source: source, diskWorktrees: result.infos)
        }
    }

    /// `internal` so tests can drive it with synthetic `diskWorktrees`
    /// without spinning up a real git repo. `reconcileWorktrees` is the
    /// production entry point.
    func reconcile(source: Workspace, diskWorktrees: [WorktreeManager.Info]) {
        let sidebar = workspaces.filter { $0.worktreeParentId == source.id }
        guard !sidebar.isEmpty else { return }

        // Every tree git lists counts, the source's own included. Carving
        // that one out takes knowing which it is, and the source's cwd
        // follows its active tab — into one of these worktrees just as
        // easily, which then dropped a live worktree as a zombie.
        //
        // A Set so the zombie check is O(M+K) (M sidebar entries, K disk
        // worktrees), not O(M×K) — the user opens ygbx a lot, every
        // microsecond on this path adds up to perceived launch latency.
        let diskByPath = Dictionary(
            diskWorktrees.map { ($0.path.standardizedFileURL.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Compare against the pinned worktreePath, not workingDirectory —
        // a sidebar row whose user cd'd to ~/Downloads still matches its
        // disk root via worktreePath. Adopt-on-discovery is deliberately
        // not handled — see method doc comment. A surviving worktree also
        // refreshes its stored branch from git's live answer, so a
        // `git switch` made while ygbx was closed shows up right away.
        var branchChanged = false
        for wt in sidebar {
            guard let info = diskByPath[wt.diskPath.standardizedFileURL.path] else {
                closeWorkspace(wt)
                continue
            }
            if let branch = info.branch, !branch.isEmpty, wt.worktreeBranch != branch {
                wt.worktreeBranch = branch
                branchChanged = true
            }
        }
        if branchChanged { scheduleSave() }
    }

    /// Runs `git worktree remove --force <path>` on a detached task. The
    /// caller closes the workspace separately — this method only touches
    /// disk. `--force` because the close-confirm sheet already gathered
    /// the user's intent; refusing on dirty state here would just bounce
    /// them back to terminal commands. Returns nil on success, otherwise
    /// the error message to surface inline in the sheet.
    func removeWorktreeDirectory(_ workspace: Workspace) async -> String? {
        guard workspace.worktreeParentId != nil else {
            return "workspace is not a worktree"
        }
        let path = workspace.diskPath
        let parentDir = workspace.worktreeParentId.flatMap { parentId in
            workspaces.first(where: { $0.id == parentId })
        }?.rootDirectory
        let normalizedPath = path.standardizedFileURL.path
        // nil = removed cleanly, or nothing on disk left to delete (repo
        // root unresolvable — parent and worktree directory already gone).
        // Same shape as createWorktree: the task hands back only the
        // failure message the sheet needs.
        let failureMessage: String? = await Task.detached(priority: .userInitiated) {
            // The repoRoot probes run in here too: each is a git subprocess
            // with a 2s timeout, and this chain can run two of them — on the
            // main actor that was a worst-case 4s UI freeze right after the
            // user confirmed the remove sheet. Ask from the worktree's own
            // pinned path FIRST: the parent's pinned root is only a fallback
            // (the source tab's cwd may have drifted into another repo).
            let repoPath = WorktreeManager.repoRoot(near: path)
                ?? parentDir.flatMap { WorktreeManager.repoRoot(near: $0) }
                ?? (isDirectory(path) ? path : nil)
            guard let repoPath else { return nil }
            // Resolve the worktree's real current branch from `git
            // worktree list` before removing — the user may have
            // `git switch`-ed inside the worktree since ygbx last
            // recorded `worktreeBranch`. Falling back to the stored
            // value would delete an outdated branch and leave the
            // truly-checked-out one orphaned.
            let realBranch: String? = {
                guard case .success(let infos) = WorktreeManager.list(repoPath: repoPath),
                      let match = infos.first(where: {
                          $0.path.standardizedFileURL.path == normalizedPath
                      })
                else { return nil }
                return match.branch
            }()
            if case .failure(let err) = WorktreeManager.remove(repoPath: repoPath, path: path, force: true) {
                return err.description
            }
            // Safe-delete the branch (only if merged) after the worktree
            // dir is gone — `git branch -d` would otherwise refuse with
            // "currently checked out at <path>". Failure on unmerged
            // branches is expected and intentionally ignored; the next
            // Create Worktree on the same name surfaces "branch exists
            // locally" then. No data-loss risk because git refuses to
            // drop unmerged commits without the upper-case `-D`.
            if let realBranch, !realBranch.isEmpty {
                _ = WorktreeManager.deleteBranchIfMerged(repoPath: repoPath, branch: realBranch)
            }
            return nil
        }.value
        if let failureMessage {
            return failureMessage
        }
        pruneRecentlyClosed(under: workspace)
        return nil
    }

    /// Drops `recentlyClosed` entries for a worktree workspace we just
    /// `git worktree remove`-d — without this, ⌘⇧T would respawn a tab
    /// at a deleted cwd and `resolvedSpawnCwd` would silently route it
    /// to `$HOME`, surfacing a "Terminal at ~" the user never closed.
    private func pruneRecentlyClosed(under workspace: Workspace) {
        let root = workspace.diskPath.standardizedFileURL.path
        recentlyClosed.removeAll { entry in
            entry.workspaceId == workspace.id
                || pathIsInside(entry.cwd.standardizedFileURL.path, root: root)
        }
    }

    /// Close a folder. `parksUndo` is the "close now, hand it back on request"
    /// path used by `requestCloseWorkspace`: the engines are *not* terminated,
    /// the same workspace object is parked in `pendingCloseUndo`, and the
    /// teardown runs only when that offer expires (or is replaced).
    func closeWorkspace(_ workspace: Workspace) {
        closeWorkspace(workspace, parksUndo: false)
    }

    private func closeWorkspace(_ workspace: Workspace, parksUndo: Bool) {
        // Same rule as `detachSession`: a folder may never leave the model
        // while the store is being torn down. Logged so a recurrence names the
        // culprit instead of dropping a project row in silence.
        guard !isTerminated else {
            NSLog("ygbx-cli: closeWorkspace blocked during teardown — %@ kept",
                  workspace.workingDirectory.path)
            return
        }
        guard let idx = workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
        // Closing the window's last folder leaves no window to host an undo
        // toast, so that close is final (and `onBecameEmpty` runs as before).
        let offersUndo = parksUndo && workspaces.count > 1
        let wasActive = activeWorkspaceId == workspace.id
        // Capture where the project sat in its virtual workspace before the
        // close drops the membership; close-undo hands that slot back.
        let membership = virtualWorkspaceMembership(for: workspace.id)
        // 已归档 records outlive the folder row: move them to the window-level
        // list before the workspace disappears, so closing a folder does not
        // silently throw its archive away.
        stashClosedArchives(for: workspace)
        for pane in workspace.root.allPanes {
            for tab in pane.tabs {
                // `keepForTransfer` is exactly "stop watching, keep the
                // session" — the undo window's engines must stay running.
                teardownSessionMonitors(tab, keepForTransfer: offersUndo)
            }
        }
        workspaces.remove(at: idx)
        // The DSH projection memo holds the filtered record list for this
        // folder; drop it with the workspace so closed ids don't accumulate.
        dshProjectionMemo.removeValue(forKey: workspace.id)
        sidebarEntryOrder.removeAll { $0 == workspace.id }
        sidebarTaskOrder.removeValue(forKey: workspace.id)
        if membership != nil { removeWorkspaceFromVirtualWorkspaces(workspace.id) }
        // A closed folder can't stay folded: drop its id so reopening it
        // later starts expanded and the saved set doesn't grow forever.
        sidebarCollapsedFolderIds.remove(workspace.id)
        // 文件面板不能再指着已经不在列表里的文件夹：`selectedFolderId` 会退回到
        // 当前任务所属的文件夹，侧栏因此始终有一行是选中态。留着旧 id 只会让
        // 侧栏关掉一个文件夹后整列都没有高亮。
        if focusedFolderId == workspace.id { focusedFolderId = nil }
        if workspaces.isEmpty {
            activeWorkspaceId = nil
        } else if activeWorkspaceId == workspace.id {
            let nextIdx = min(idx, workspaces.count - 1)
            activeWorkspaceId = workspaces[nextIdx].id
        }
        scheduleSave()
        if workspaces.isEmpty { onBecameEmpty?() }
        if offersUndo {
            parkCloseUndo(
                for: workspace,
                at: idx,
                wasActive: wasActive,
                successorId: activeWorkspaceId,
                virtualWorkspaceMembership: membership
            )
        }
    }

    func activateWorkspace(_ workspace: Workspace, markingActiveSeen: Bool = true) {
        activate(workspace, markingActiveSeen: markingActiveSeen)
    }

    /// The folder switch itself.
    ///
    /// `markingActiveSeen` is the one part a *task* gesture has to switch off.
    /// `focusTask` activates the folder and then redirects the pane to the row
    /// that was clicked, so the row the folder happened to leave active never
    /// reaches the screen — it is replaced before the next render commit. Read
    /// is "on screen", so marking that row here would settle a debt nobody
    /// looked at: its badge, wash, chip and sweep all go out at once, and the
    /// user sees the row they did *not* click stop flowing.
    private func activate(_ workspace: Workspace, markingActiveSeen: Bool) {
        guard activeWorkspaceId != workspace.id else { return }
        // 「当前文件夹」范围随人走：换到另一个文件夹后旧范围只会剩一片空白，
        // 于是把搜索收掉（词也清掉），让列表回到正常状态。
        if let scopedId = sidebarSearchScope.folderId, scopedId != workspace.id {
            clearSidebarSearch()
        }
        activeWorkspaceId = workspace.id
        // A folder switch lands the user on that folder's content: make sure
        // its tree is open instead of leaving it folded from the cold-start
        // default (or a previous collapse).
        unfoldSidebarFolders(revealing: workspace)
        // Switching folders is also pointing at one: the files panel follows.
        focusFilesPanel(on: workspace.id)
        // A plain folder switch does put that folder's active task on screen,
        // so it becomes the most recently used task for the app-wide switcher
        // and whatever result was waiting on it has now been seen.
        //
        // Only this plain path feeds the MRU: task gestures (`focusTask`,
        // `addSideTask`, dropped tabs) pass `markingActiveSeen: false` and
        // touch their exact target themselves. Touching the folder's previous
        // active task here would put a task that never reached the screen one
        // slot above the task the user actually came from, so ⌥⌘` would jump
        // to that leftover instead of back.
        if markingActiveSeen, let session = workspace.activeSession {
            // A restored folder's active task may still be dormant; a folder
            // switch is a reveal of that task (sidebar badge + status bar).
            activateSessionIfNeeded(session)
            markUnreadSeen(for: session)
            TaskMRU.shared.touch(session.id)
        }
        scheduleSave()
        // The File menu lists this project's saved commands — rebuild so a
        // project-scoped command's shortcut appears with its folder.
        NotificationCenter.default.post(name: .ygbxActiveWorkspaceChanged, object: nil)
    }

    private func restoreClosedArchives(_ persisted: [ClosedWorkspaceArchive]?) {
        guard let persisted, !persisted.isEmpty else { return }
        var merged: [ClosedWorkspaceArchive] = []
        for raw in persisted {
            var archive = raw
            archive.workingDirectoryPath = canonicalDiskPath(
                URL(fileURLWithPath: archive.workingDirectoryPath)
            ).path
            archive.tasks = archive.tasks.filter {
                $0.hasMeaningfulActivity != nil || $0.conversationId != nil
            }
            guard !archive.tasks.isEmpty else { continue }
            if let index = merged.firstIndex(where: {
                $0.workingDirectoryPath == archive.workingDirectoryPath
                    && $0.sshRemoteHost == archive.sshRemoteHost
            }) {
                var existing = merged[index]
                var ids = Set(existing.tasks.map(\.id))
                existing.tasks.append(contentsOf: archive.tasks.filter { ids.insert($0.id).inserted })
                existing.customTitle = existing.customTitle ?? archive.customTitle
                existing.isPinned = existing.isPinned ?? archive.isPinned
                merged[index] = existing
            } else {
                merged.append(archive)
            }
        }
        closedWorkspaceArchives = merged
    }

    /// Move a closing folder's archive into the window-level list, merging
    /// with an existing record for the same folder (close → reopen → close).
    private func stashClosedArchives(for workspace: Workspace) {
        guard !workspace.archivedTasks.isEmpty else { return }
        let path = canonicalDiskPath(workspace.rootDirectory).path
        let incoming = ClosedWorkspaceArchive(
            id: workspace.id,
            workingDirectoryPath: path,
            rootPath: canonicalDiskPath(workspace.rootDirectory).path,
            customTitle: workspace.customTitle,
            sshRemoteHost: workspace.sshRemoteHost,
            isPinned: workspace.isPinned ? true : nil,
            tasks: workspace.archivedTasks
        )
        if let index = closedWorkspaceArchives.firstIndex(where: {
            $0.workingDirectoryPath == path && $0.sshRemoteHost == incoming.sshRemoteHost
        }) {
            var existing = closedWorkspaceArchives[index]
            var ids = Set(existing.tasks.map(\.id))
            existing.tasks.append(contentsOf: incoming.tasks.filter { ids.insert($0.id).inserted })
            existing.customTitle = existing.customTitle ?? incoming.customTitle
            existing.isPinned = existing.isPinned ?? incoming.isPinned
            closedWorkspaceArchives[index] = existing
        } else {
            closedWorkspaceArchives.append(incoming)
        }
    }

    /// Reverse of `stashClosedArchives`, for the close-undo path: the folder
    /// comes back whole, so the records that were moved to the window-level
    /// stash have to come back with it (leaving them there would list the same
    /// archives twice, once under the folder and once in the global fold).
    private func unstashClosedArchives(for workspace: Workspace) {
        guard !workspace.archivedTasks.isEmpty else { return }
        let path = canonicalDiskPath(workspace.rootDirectory).path
        guard let index = closedWorkspaceArchives.firstIndex(where: {
            $0.workingDirectoryPath == path && $0.sshRemoteHost == workspace.sshRemoteHost
        }) else { return }
        let ids = Set(workspace.archivedTasks.map(\.id))
        var entry = closedWorkspaceArchives[index]
        entry.tasks.removeAll { ids.contains($0.id) }
        if entry.tasks.isEmpty {
            closedWorkspaceArchives.remove(at: index)
        } else {
            closedWorkspaceArchives[index] = entry
        }
    }

    /// Pull a folder's stashed archive back into a live workspace — called
    /// when the folder is reopened, so there is exactly one source for the
    /// lists and no duplicate rows.
    func adoptClosedArchives(into workspace: Workspace) {
        let path = canonicalDiskPath(workspace.rootDirectory).path
        guard let index = closedWorkspaceArchives.firstIndex(where: {
            $0.workingDirectoryPath == path && $0.sshRemoteHost == workspace.sshRemoteHost
        }) else { return }
        let closed = closedWorkspaceArchives.remove(at: index)
        var ids = Set(workspace.archivedTasks.map(\.id))
        workspace.archivedTasks.append(contentsOf: closed.tasks.filter { ids.insert($0.id).inserted })
        if workspace.customTitle == nil { workspace.customTitle = closed.customTitle }
        if closed.isPinned == true { workspace.isPinned = true }
    }

    @discardableResult
    func duplicateWorkspace(_ workspace: Workspace) -> Workspace {
        // A deliberate second row on the same folder: the dedupe that fronts
        // "open folder" must not swallow it.
        addWorkspace(workingDirectory: workspace.workingDirectory, reuseExistingDirectory: false)
    }

    /// The project already sitting on `url`, if any.
    ///
    /// Matched on `rootDirectory` — the folder the project was OPENED at — not
    /// on `workingDirectory`, which follows the active tab's `cd`: a project
    /// whose shell wandered into `src/` would otherwise stop matching its own
    /// folder and a re-open would create the duplicate this exists to prevent.
    ///
    /// Canonical paths on both sides, so `/tmp/x`, `/private/tmp/x` and a
    /// symlink to the same folder are one project. SSH workspaces are skipped:
    /// their local spawn directory says nothing about where the project lives,
    /// so a local folder of the same name is genuinely a different project.
    func workspace(openAt url: URL) -> Workspace? {
        let target = canonicalDiskPath(url).path
        return workspaces.first { workspace in
            guard workspace.sshRemoteHost == nil else { return false }
            return canonicalDiskPath(workspace.rootDirectory).path == target
        }
    }

    /// Set or clear a user-provided workspace title. Empty / whitespace input
    /// clears the override so the sidebar label resumes tracking the cwd.
    func renameWorkspace(_ workspace: Workspace, to newTitle: String) {
        let next = normalizedTitle(newTitle)
        guard workspace.customTitle != next else { return }
        workspace.customTitle = next
        scheduleSave()
    }

    /// Set or clear a workspace's tag. `nil` clears it; picking the colour a
    /// workspace already carries is treated as a clear by the caller, so the
    /// same swatch toggles.
    func setTag(_ tag: WorkspaceTag?, for workspace: Workspace) {
        guard workspace.tag != tag else { return }
        workspace.tag = tag
        scheduleSave()
    }

    /// Pin / unpin a project. A pinned project moves into the sidebar's
    /// 已置顶 group; `moveWorkspace` still orders rows inside each group, so
    /// unpinning returns the project to the position it had.
    func setPinned(_ pinned: Bool, for workspace: Workspace) {
        guard workspace.isPinned != pinned else { return }
        workspace.isPinned = pinned
        scheduleSave()
    }

    /// Pin / unpin a task. A pinned task sorts above its siblings (see
    /// `Workspace.taskRows`); the order inside each bucket is unchanged.
    func setPinned(_ pinned: Bool, for session: Session) {
        guard session.isPinned != pinned else { return }
        session.isPinned = pinned
        session.lastActivityAt = Date()
        scheduleSave()
    }

    /// A task has earned an 已归档 record only when it produced content:
    /// an agent turn, a non-navigation command, a rename, or resuming a
    /// conversation. Merely focusing a tab or typing `cd` does not. One-shot
    /// so the save only runs the first time.
    private func markMeaningfulActivity(_ session: Session) {
        guard !session.hasMeaningfulActivity else { return }
        session.hasMeaningfulActivity = true
        scheduleSave()
    }

    // MARK: - 待查看 (unread results)

    /// The one place a finished turn is booked as "unread". Every result path
    /// funnels through here — the hook socket, the `ygbx-agent:*` title marker
    /// and OSC 7501 — so the accounting can't drift between transports, and a
    /// future agent needs only its event wired, not a fourth copy of these
    /// rules.
    ///
    /// No-op while the user is actually looking at the task: a result landing
    /// on the row you are staring at is read, and counting it would leave a
    /// badge on a task nobody needs to be told about. Staying focused is
    /// deliberately not re-evaluated later — the read is the bookkeeping, and
    /// re-running it on every render would fight the increment.
    func noteTurnResultReady(for session: Session) {
        if isWatching(session) { return }
        session.unseenResultCount += 1
        scheduleSave()
    }

    /// "I have seen this task's results." Called from the two gestures that mean
    /// it — focusing a task, and switching to its folder while it is the active
    /// one — plus when the app comes back to the foreground on a task the user
    /// left open. Cleared, not decremented: the badge counts *what is waiting*,
    /// and reading the task answers all of it.
    func markUnreadSeen(for session: Session) {
        guard session.unseenResultCount > 0 else { return }
        session.unseenResultCount = 0
        scheduleSave()
    }

    /// Mark every task in this window as read — backs the menu-bar item's
    /// one-click clear. Reuses `markUnreadSeen` so each cleared task follows
    /// the same persisted path as a single read.
    func markAllUnreadSeen() {
        for workspace in workspaces {
            for pane in workspace.root.allPanes {
                for session in pane.tabs where session.unseenResultCount > 0 {
                    markUnreadSeen(for: session)
                }
            }
        }
    }

    /// Foreground return: if the window already had a task on screen when the
    /// user stepped away, the results that piled up behind that task are now
    /// read by definition. Called from `didBecomeActive`.
    func markActiveTaskSeen() {
        guard let active, let session = active.activeSession else { return }
        markUnreadSeen(for: session)
    }

    /// True while this session's output is on screen: its folder is active, it
    /// is that folder's active task, and the app is frontmost. All three are
    /// required — a key-window check alone would call an off-screen tab "read"
    /// in a second window, and dropping the folder check would do the same for
    /// a task hidden behind another project.
    private func isWatching(_ session: Session) -> Bool {
        guard let workspace = workspaces.first(where: { ws in
            ws.activeSession?.id == session.id || ws.taskRows.contains { $0.id == session.id }
        }) else { return false }
        guard activeWorkspaceId == workspace.id,
              workspace.activeSession?.id == session.id
        else { return false }
        return isAppFrontmost()
    }

    /// Reorder workspaces in the sidebar — dragged workspace takes the
    /// destination index, others shift.
    func moveWorkspace(from sourceIndex: Int, to destIndex: Int) {
        guard sourceIndex != destIndex,
              (0..<workspaces.count).contains(sourceIndex),
              (0..<workspaces.count).contains(destIndex) else { return }
        let source = workspaces[sourceIndex]
        let rootId = source.worktreeParentId ?? source.id
        let movingIndices = workspaces.indices.filter { idx in
            let ws = workspaces[idx]
            return ws.id == rootId || ws.worktreeParentId == rootId
        }
        guard !movingIndices.contains(destIndex) else { return }

        let movingIds = Set(movingIndices.map { workspaces[$0].id })
        let moving = workspaces.filter { movingIds.contains($0.id) }
        var remaining = workspaces.filter { !movingIds.contains($0.id) }
        let insertAt = min(max(destIndex, 0), remaining.count)
        remaining.insert(contentsOf: moving, at: insertAt)
        workspaces = remaining
        // Real folders changed their manual order; mirror that onto the real
        // slots of the shared folder order while aggregate folders keep their
        // own slots. (UI mixed drags go through `moveSidebarEntry` instead.)
        let groupIds = Set(virtualWorkspaces.map(\.id))
        let orderedRealIds = workspaces
            .filter { workspace in
                guard let parent = workspace.worktreeParentId else { return true }
                return !workspaces.contains { $0.id == parent }
            }
            .map(\.id)
        var realCursor = 0
        for index in sidebarEntryOrder.indices where !groupIds.contains(sidebarEntryOrder[index]) {
            if realCursor < orderedRealIds.count {
                sidebarEntryOrder[index] = orderedRealIds[realCursor]
                realCursor += 1
            }
        }
        for id in orderedRealIds where !sidebarEntryOrder.contains(id) {
            sidebarEntryOrder.append(id)
        }
        // A drag is the user stating the order: settle any armed recency move
        // so the drop lands where they placed it, not behind the settle window.
        SidebarCircuitReadCoordinator.shared.settleFolderOrders()
        scheduleSave()
    }

    /// Payload for the "Close Other Workspaces" confirm sheet — captured
    /// when at least one of the workspaces about to close is a worktree,
    /// so the sheet can show the count and make the directory deletion
    /// explicit before running it.
    struct BulkRemovalRequest {
        let keeping: Workspace
        let others: [Workspace]
        let worktreeOthers: [Workspace]

        @MainActor
        init(keeping: Workspace, others: [Workspace]) {
            self.keeping = keeping
            self.others = others
            self.worktreeOthers = others.filter { $0.worktreeParentId != nil }
        }
    }

    /// Set when `closeOtherWorkspaces` detects a worktree among the
    /// workspaces about to close; sidebar's onChange listener pops the
    /// summary sheet from here. Plain bulk closes skip this and run
    /// inline.
    var pendingCloseOthersRequest: BulkRemovalRequest?

    func closeOtherWorkspaces(keeping workspace: Workspace) {
        // Keep the workspace's worktree family intact so we never strand
        // a worktree without its source (and vice versa):
        //  - keeping a source: also keep every worktree under it
        //  - keeping a worktree: also keep its source (siblings still close)
        var keepIds: Set<UUID> = [workspace.id]
        if let parentId = workspace.worktreeParentId {
            keepIds.insert(parentId)
        } else {
            for ws in workspaces where ws.worktreeParentId == workspace.id {
                keepIds.insert(ws.id)
            }
        }
        let others = workspaces.filter { !keepIds.contains($0.id) }
        if others.contains(where: { $0.worktreeParentId != nil }) {
            pendingCloseOthersRequest = BulkRemovalRequest(keeping: workspace, others: others)
            revealSidebarIfHidden()
            return
        }
        for ws in others { closeWorkspace(ws) }
    }

    /// Performs the deferred bulk close from the confirm sheet.
    /// `alsoDelete = true` runs `git worktree remove --force` + branch-d
    /// on each worktree in the others list before closing; `alsoDelete
    /// = false` just drops them from the sidebar with disk untouched
    /// (v0.19.0 default — destructive removal is the checkbox path).
    /// First failing git remove aborts.
    func performCloseOthers(_ request: BulkRemovalRequest, alsoDelete: Bool) async -> String? {
        if alsoDelete {
            for worktree in request.worktreeOthers {
                if let message = await removeWorktreeDirectory(worktree) {
                    return message
                }
            }
        }
        for ws in request.others { closeWorkspace(ws) }
        return nil
    }

    // MARK: - Tabs

    /// `rawLaunchCommand` (the CLI's `open -e`) rides YGBX_CLI_AGENT verbatim —
    /// see `makeSessionConfig(rawLaunchCommand:)`. Only meaningful with the
    /// plain `.terminal` template; the CLI controller is its one caller.
    /// `activate` and `spawnInBackground` travel as an inverse PAIR from the
    /// CLI's --no-focus; passing `activate: false` alone gets a tab on the
    /// lazy spawn-on-reveal path (restore semantics), which for a `-e`
    /// command is exactly the dead-tab shape issue #59 was about.
    @discardableResult
    func addTab(
        in workspace: Workspace,
        pane: Pane? = nil,
        template: AgentTemplate = .terminal,
        initialCwd: URL? = nil,
        conversationId: String? = nil,
        forceResume: Bool = false,
        initialPrompt: String? = nil,
        rawLaunchCommand: String? = nil,
        customTitle: String? = nil,
        activate: Bool = true,
        spawnInBackground: Bool = false
    ) -> Session {
        // The raw channel replaces the template's own launch command inside
        // makeSessionConfig, but everything else (Session.agent identity,
        // conversation-id capture, resume persistence) would still run with
        // the template's semantics — a silent mismatch. Keep the invariant
        // executable, not a comment.
        precondition(template.isShell || rawLaunchCommand == nil,
                     "rawLaunchCommand is only valid with a shell template")
        guard let target = pane ?? workspace.activePane ?? workspace.root.firstPane else {
            preconditionFailure("workspace has no panes")
        }
        // Precedence: explicit caller cwd (`reopenLastClosedTab`,
        // right-click "Ask <agent>") > template's pinned cwd
        // (`TerminalPreset.path` via `AgentTemplate.extraCwd`) > workspace
        // cwd. `~/` is expanded; a vanished path falls back to `$HOME` via
        // `resolvedSpawnCwd`.
        let cwd = initialCwd
            ?? template.extraCwd.map { resolvedSpawnCwd(($0 as NSString).expandingTildeInPath) }
            ?? workspace.workingDirectory
        let session = spawnSession(template: template, initialCwd: cwd, conversationId: conversationId, forceResume: forceResume, initialPrompt: initialPrompt, sshRemoteHost: workspace.sshRemoteHost, rawLaunchCommand: rawLaunchCommand, customTitle: customTitle, spawnInBackground: spawnInBackground)
        wireSessionCallbacks(engine: session.engine, session: session, workspace: workspace, codexRolloutId: session.resumedConversationId)
        target.tabs.append(session)
        // Stable birth name, computed against the tasks already alive — the
        // ordinal is max+1, so deleting Terminal 1 never renames Terminal 2.
        session.assignedTitle = TaskTitles.nextTitle(for: session, in: workspace)
        // `activate: false` (CLI --no-focus) appends WITHOUT touching the
        // active-tab/pane identity — the browser's background-tab shape. The
        // file-tree override invalidation is identity-coupled, so it stays
        // inside the gate too (nothing active changed).
        if activate {
            target.activeTabId = session.id
            if workspace.activePaneId != target.id {
                workspace.activePaneId = target.id
            }
            TaskMRU.shared.touch(session.id)
        }
        scheduleSave()
        return session
    }

    @discardableResult
    func duplicateTab(_ session: Session, in workspace: Workspace) -> Session? {
        guard let pane = pane(containing: session, in: workspace) else { return nil }
        return addTab(in: workspace, pane: pane, template: session.agent, initialCwd: session.currentDirectory)
    }

    /// History-row convenience — the seam's true dependency is only the
    /// (agent, conversation, cwd) triple below, so a scanner record just
    /// forwards its three fields.
    ///
    /// Returns the Result rather than an optional on purpose: a refusal here
    /// is a CONFIGURATION problem the user has to go fix (launch options
    /// disabling persistence, an id this agent can't take), so the reason
    /// has to survive far enough to be shown. Collapsing it to nil made a
    /// history click do nothing at all, with no way to find out why.
    @discardableResult
    func resumeAgentSession(_ record: AgentSessionRecord) -> Result<Session, ResumeRefusal> {
        resumeAgentSession(
            agentId: record.agentId, conversationId: record.conversationId, cwd: record.cwd
        )
    }

    /// Resume a conversation: one live tab per conversation, spawned in the
    /// project that owns the conversation's directory, in the conversation's
    /// own cwd (a different cwd would break every file reference the
    /// conversation holds — `resolvedSpawnCwd` still falls back to `$HOME`
    /// when the directory is gone, which at least opens a resumable shell).
    /// `forceResume` because both callers (History row click, deep link) are
    /// explicit asks — the `agents.resumeConversations` setting only governs
    /// automatic relaunch-time resume.
    @discardableResult
    func resumeAgentSession(agentId: String, conversationId: String, cwd: URL) -> Result<Session, ResumeRefusal> {
        // Builtins resolve to themselves; the DSH History roster id resolves
        // to the user's own DSH TUI custom agent (or the shipped fallback) —
        // see `AgentTemplate.historyTemplate(for:)`.
        guard let template = AgentTemplate.historyTemplate(for: agentId) else {
            return .failure(.agentCannotResume)
        }
        if let refusal = Self.resumeRefusal(
            template: template, conversationId: conversationId, options: optionsProvider
        ) {
            return .failure(refusal)
        }
        // One live process per conversation: a transcript cannot be attached
        // twice. A History row used to spawn a fresh `--resume` on every tap
        // (a repeat click, or a retrying caller) even when the conversation
        // was already open — N tabs then read and append the same jsonl and
        // their messages interleave. Reveal the open tab instead, the same
        // rule the deep-link path applies via `findOpenConversation`.
        if let hit = findOpenConversation(agentId: agentId, conversationId: conversationId) {
            activateWorkspace(hit.workspace, markingActiveSeen: false)
            activateTab(hit.session, in: hit.workspace)
            return .success(hit.session)
        }
        // DSH's single-writer rule: a session a live dsh-tui outside this app
        // mounts cannot be resumed here. `spawnSession`'s planner would
        // degrade that to a FRESH session — the wrong answer to an explicit
        // History click — so refuse with the owner pid before spawning.
        if template.launchesDshTui {
            DshMountLedger.repairProvablyStaleOwners(at: dshMountLedger)
            if let owner = DshMountLedger.liveOwner(ofSession: conversationId, at: dshMountLedger) {
                return .failure(.sessionOccupied(pid: owner))
            }
        }
        let dir = resolvedSpawnCwd(cwd.path)
        // Land in the project that actually owns this directory. The old
        // rule put the tab in whatever workspace happened to be active, so a
        // conversation running in `qingqi-dsh-enterprise` showed up under an
        // unrelated `qingqi-extractor` folder.
        if let host = resumeHostWorkspace(for: dir) {
            let session = addTab(
                in: host,
                template: template,
                initialCwd: dir,
                conversationId: conversationId,
                forceResume: true
            )
            activateWorkspace(host, markingActiveSeen: false)
            activateTab(session, in: host)
            return .success(session)
        }
        // No project is open on that folder: open one there rather than
        // dropping the tab into the active workspace. `addWorkspace` seeds
        // its single tab with this resume, so no extra shell is left behind.
        let workspace = addWorkspace(
            workingDirectory: dir,
            template: template,
            conversationId: conversationId,
            forceResume: true
        )
        let session = workspace.activeSession ?? addTab(
            in: workspace,
            template: template,
            initialCwd: dir,
            conversationId: conversationId,
            forceResume: true
        )
        activateWorkspace(workspace, markingActiveSeen: false)
        activateTab(session, in: workspace)
        return .success(session)
    }

    /// The local workspace a resumed conversation belongs to: the one opened
    /// at `cwd`, or else the deepest local project whose root contains it
    /// (conversations run in a subdirectory still belong to that project).
    /// The active workspace wins ties (two rows on one folder). Nil means no
    /// local project covers the directory — the caller opens a new one there
    /// instead of reusing whatever the user was looking at. SSH workspaces
    /// are skipped because resuming would drop the local conversation id.
    func resumeHostWorkspace(for cwd: URL) -> Workspace? {
        let target = canonicalDiskPath(cwd).path
        let local = workspaces.filter { $0.sshRemoteHost == nil }
        let ordered = local.filter { $0.id == activeWorkspaceId }
            + local.filter { $0.id != activeWorkspaceId }
        var ancestor: (workspace: Workspace, depth: Int)?
        for workspace in ordered {
            let root = canonicalDiskPath(workspace.rootDirectory).path
            if root == target { return workspace }
            guard pathIsInside(target, root: root) else { continue }
            if ancestor == nil || root.count > ancestor!.depth {
                ancestor = (workspace, root.count)
            }
        }
        return ancestor?.workspace
    }

    /// Why a resume was refused, decided before any session exists.
    /// Whether a resume would be refused — WITHOUT touching any store, so
    /// callers can decide before they cause side effects. The deep-link and
    /// CLI paths ask first, because reaching `resumeAgentSession` may already
    /// have built a window to land in, and a window created for a request
    /// that then fails is one the user has to close (and one the persistence
    /// layer would otherwise restore at next launch).
    ///
    /// Everything that would make `spawnSession` silently drop the resume id
    /// lives here, so a refusal never leaves a tab that quietly started a
    /// FRESH conversation. It mirrors `spawnSession`'s conditions for THIS
    /// path specifically: `forceResume` is true, no initial prompt is passed,
    /// and `localSpawn` guarantees a local (non-SSH) workspace — so these are
    /// the only ways the id can still vanish.
    @MainActor
    static func resumeRefusal(
        agentId: String,
        conversationId: String,
        options: @MainActor (String) -> String? = { YgbxSettingsModel.shared.agentOptions[$0] }
    ) -> ResumeRefusal? {
        guard let template = AgentTemplate.historyTemplate(for: agentId) else {
            return .agentCannotResume
        }
        return resumeRefusal(template: template, conversationId: conversationId, options: options)
    }

    /// Template-level core shared by the agent-id entry above and
    /// `resumeAgentSession(agentId:conversationId:cwd:)`, which has already
    /// resolved its template (custom DSH agents included).
    @MainActor
    static func resumeRefusal(
        template: AgentTemplate,
        conversationId: String,
        options: @MainActor (String) -> String?
    ) -> ResumeRefusal? {
        guard template.supportsResume else {
            return .agentCannotResume
        }
        guard template.persistsConversation(extraOptions: options(template.id)) else {
            return .launchOptionsDisablePersistence
        }
        guard template.normalizedConversationId(conversationId) != nil else {
            return .unusableConversationId
        }
        return nil
    }

    enum ResumeRefusal: Error, Equatable {
        case agentCannotResume
        case launchOptionsDisablePersistence
        case unusableConversationId
        /// DSH single-writer: a live `dsh-tui` (pid) already mounts the
        /// session, so this app must not launch a second writer for it.
        case sessionOccupied(pid: pid_t)

        func message(agentId: String, conversationId: String) -> String {
            switch self {
            case .agentCannotResume:
                return "agent '\(agentId)' does not support resuming sessions"
            case .launchOptionsDisablePersistence:
                return "the launch options for '\(agentId)' disable session persistence, so the conversation could not be resumed"
            case .unusableConversationId:
                return "'\(conversationId)' is not a conversation id \(agentId) can resume"
            case .sessionOccupied(let pid):
                return "conversation '\(conversationId)' is open in another dsh-tui terminal (pid \(pid)); close it there first"
            }
        }
    }

    /// The workspace a LOCAL spawn may land in. An SSH workspace would wrap
    /// the launch in ygbx-cli-ssh (`makeSessionConfig(sshHost:)`) — for resume
    /// that also drops the local-only resume id — so: the active workspace
    /// if it's local, else the first local one, else a fresh workspace at
    /// `fallbackCwd` so the request can never silently no-op. One policy for
    /// both explicit-spawn front doors (History/deep-link resume, CLI open);
    /// a future exclusion (worktree children, new workspace kinds) lands in
    /// both by construction.
    /// `cwdIsConfirmed` says the caller has ALREADY established that `cwd`
    /// is a directory — off the main actor, ideally. It matters twice over:
    /// the probe it skips is a main-actor `stat` that a dead network volume
    /// freezes the whole UI on, and its `$HOME` fallback SILENTLY relocates
    /// the launch. For `ygbx-cli open -e` that means running the caller's
    /// command somewhere it never asked for — in the home directory rather
    /// than the project — and still answering "ok". A caller that has
    /// verified the path wants a failure there, not a different directory.
    ///
    /// Resume deliberately leaves this false: its recorded directory may be
    /// long gone, and opening a resumable shell at `$HOME` beats refusing.
    /// A nil `cwd` means "wherever the landing workspace already is" — the
    /// caller named no directory, so `addTab`/`addWorkspace` fall back to the
    /// workspace's own working directory rather than to some guess made here.
    /// That is what `ygbx-cli open` without `--cwd` asks for.
    func localSpawn(
        template: AgentTemplate,
        cwd: URL?,
        cwdIsConfirmed: Bool = false,
        conversationId: String? = nil,
        forceResume: Bool = false,
        rawLaunchCommand: String? = nil,
        customTitle: String? = nil,
        activate: Bool = true,
        spawnInBackground: Bool = false
    ) -> (workspace: Workspace, session: Session) {
        let dir = cwd.map { cwdIsConfirmed ? $0 : resolvedSpawnCwd($0.path) }
        if let existing = (active?.sshRemoteHost == nil ? active : nil)
            ?? workspaces.first(where: { $0.sshRemoteHost == nil }) {
            let session = addTab(
                in: existing,
                template: template,
                initialCwd: dir,
                conversationId: conversationId,
                forceResume: forceResume,
                rawLaunchCommand: rawLaunchCommand,
                customTitle: customTitle,
                activate: activate,
                spawnInBackground: spawnInBackground
            )
            return (existing, session)
        }
        // Nothing local to land in. The fresh workspace's own seed tab IS
        // the launch — adding a tab beside it would leave a blank shell and
        // a second PTY behind every such call. A background spawn keeps the
        // new workspace out of the way too: it appears in the sidebar but
        // the one the user is looking at stays active. In that case the
        // seed tab is its pane's ACTIVE tab inside a hidden workspace
        // container, so what makes it run is the engine's
        // `spawnsWhileHidden` exemption alone — PaneView's offscreen mount
        // only serves non-active tabs in existing panes.
        let workspace = addWorkspace(
            workingDirectory: dir,
            template: template,
            conversationId: conversationId,
            forceResume: forceResume,
            rawLaunchCommand: rawLaunchCommand,
            customTitle: customTitle,
            activate: activate,
            spawnInBackground: spawnInBackground
        )
        // `addWorkspace` always seeds one tab; the fallback keeps the return
        // total rather than force-unwrapping an invariant held elsewhere.
        let session = workspace.activeSession ?? addTab(
            in: workspace,
            template: template,
            initialCwd: dir,
            conversationId: conversationId,
            forceResume: forceResume,
            rawLaunchCommand: rawLaunchCommand,
            customTitle: customTitle,
            activate: activate,
            spawnInBackground: spawnInBackground
        )
        return (workspace, session)
    }

    /// The open tab already running `conversationId`, if any — so a deep link
    /// jumps to the live tab instead of spawning a duplicate `--resume` of a
    /// conversation that's already attached. `conversationId` (the persisted
    /// id, overwritten by hook-reporting agents like Claude on every new
    /// conversation) is the authority when present; `resumedConversationId`
    /// (spawn-time, written once, never updated) only counts when no
    /// persisted id exists — else a Claude tab that `/clear`ed to a new
    /// conversation would still match its old resume id and swallow the
    /// resume. Known residue this can't see: a non-reporting agent's
    /// persisted id survives the agent exiting or the resume setting being
    /// off, so a match can reveal a tab that RAN the conversation but no
    /// longer does — the safe direction (the user lands on a related tab and
    /// can resume from History) versus duplicate-resuming a live one.
    func findOpenConversation(agentId: String, conversationId: String)
        -> (workspace: Workspace, session: Session)? {
        for workspace in workspaces {
            for pane in workspace.root.allPanes {
                for session in pane.tabs {
                    // DSH History rows carry the roster id `dsh-tui` while the
                    // tab that owns the conversation runs the user's custom DSH
                    // template (a different id) — match by command family too.
                    let sameAgent = session.agent.rosterId == agentId
                        || (agentId == AgentTemplate.dshTuiHistoryID && session.agent.launchesDshTui)
                    guard sameAgent else { continue }
                    let matches = session.conversationId != nil
                        ? session.conversationId == conversationId
                        : session.resumedConversationId == conversationId
                    if matches { return (workspace, session) }
                }
            }
        }
        return nil
    }

    /// Set or clear a user-provided tab title. Empty / whitespace input clears
    /// the override so the title resumes tracking the working directory.
    func renameTab(_ session: Session, to newTitle: String) {
        let next = normalizedTitle(newTitle)
        guard session.customTitle != next else { return }
        session.customTitle = next
        session.lastActivityAt = Date()
        session.hasMeaningfulActivity = true
        scheduleSave()
    }

    // MARK: - Tasks (项目 → 任务 → 侧边任务)

    /// Focus a task from the sidebar: bring its project forward, place the
    /// keyboard in the block that owns it, and make it that block's visible
    /// tab. The sidebar's "当前" marker reads back off `activePaneId` +
    /// `pane.activeTabId`, which is exactly what clicking the block itself
    /// writes (through `activateTab`), so both directions agree by
    /// construction.
    func focusTask(_ session: Session, in workspace: Workspace, markingUnreadSeen: Bool = true) {
        // Clicking a task row means "take me back to the terminal": retire the
        // center files / Git overlay here too, not only inside `activateTab`.
        // A single-tab pane (and a click on the already-active task) never
        // reaches `activateTab`, so the overlay used to stay up over the page
        // the click was asking to reveal.
        if centerFilesFolderId != nil { centerFilesFolderId = nil }
        // The clicked row is the one going on screen, not the row this folder
        // left active — see `activate(_:markingActiveSeen:)`. The files panel
        // follows the click too: a task belongs to its folder, so pointing at
        // the task points at the folder it lives in.
        focusFilesPanel(on: workspace.id)
        activate(workspace, markingActiveSeen: false)
        // `activate` no-ops when the folder is already active; a shortcut can
        // still land on a task in a folded folder, so unfold here too.
        unfoldSidebarFolders(revealing: workspace)
        session.lastActivityAt = Date()
        // Default is immediate read (⌘L, switcher, external callers); the sidebar
        // row click passes `markingUnreadSeen: false` so its 2s dwell timer can
        // hold unread while the user actually looks at the conversation.
        if markingUnreadSeen {
            markUnreadSeen(for: session)
        }
        guard let pane = pane(containing: session, in: workspace) else { return }
        if pane.tabs.count > 1, pane.activeTabId != session.id {
            activateTab(session, in: workspace, markingUnreadSeen: markingUnreadSeen)
        }
        focusPane(pane, in: workspace)
        // Every gesture that lands the user on a task feeds the app-wide
        // switcher order, including a single-tab block where activateTab
        // never ran.
        TaskMRU.shared.touch(session.id)
        scheduleSave()
    }

    /// Row ＋ / ⌘D: split the block that owns `session` and land the new side
    /// task there. Orientation matches the keyboard split (side by side), so
    /// the button and the shortcut produce the same layout.
    @discardableResult
    func addSideTask(to session: Session, in workspace: Workspace) -> Pane? {
        guard let pane = pane(containing: session, in: workspace) else { return nil }
        activate(workspace, markingActiveSeen: false)
        // Splitting a block whose tab isn't the visible one would carve up the
        // wrong content: bring the row's task on screen first, through the
        // normal activation path so notification state stays in step.
        if pane.activeTabId != session.id {
            activateTab(session, in: workspace)
        }
        return splitPane(pane, orientation: .horizontal, in: workspace)
    }

    /// ⌘T: a new MAIN task — one more block in this page that nobody owns, so
    /// the sidebar draws it as a peer of the existing rows rather than
    /// indented under one. The block stacks under the current one (⌘D's
    /// horizontal split stays the "work side by side" gesture).
    @discardableResult
    func addMainTask(in workspace: Workspace, template: AgentTemplate = .terminal) -> Pane? {
        guard let pane = workspace.activePane ?? workspace.root.firstPane else { return nil }
        activateWorkspace(workspace)
        return splitPane(
            pane,
            orientation: .vertical,
            in: workspace,
            template: template,
            asSideTask: false
        )
    }

    /// Whether a block can be put away. Every live task can be archived now,
    /// including a folder's LAST one: the folder stays open (empty), ready for
    /// the next task, and closing it is the user's own call from the sidebar.
    /// Only a session that is no longer in this workspace's tree is
    /// ineligible — there is nothing here to archive.
    func canArchiveTask(_ session: Session, in workspace: Workspace) -> Bool {
        pane(containing: session, in: workspace) != nil
    }

    /// Archive a task: keep the record (so `--resume` can bring the
    /// conversation back) and close the block, which collapses the split and
    /// lets the remaining blocks fill the page. A task with no real content
    /// (nothing beyond keystrokes, `cd`/`ls`-style commands, or pinning) is
    /// closed WITHOUT a record — the archive is for work worth resuming. The
    /// reopen stack is skipped on purpose — an archived task has its own
    /// 已归档 section, and a ⌘⇧T entry pointing at the same conversation would
    /// restore it twice.
    @discardableResult
    func archiveTask(
        _ session: Session,
        in workspace: Workspace,
        now: Date = Date()
    ) -> Bool {
        guard canArchiveTask(session, in: workspace) else { return false }
        let displayTitle = workspace.taskTitles[session.id] ?? session.customTitle ?? session.title
        let lastTask = isLastLiveTask(session, in: workspace)
        // Only tasks with real content get a record. A fresh shell, a few
        // keystrokes, or `cd ~/code` is closed without minting one.
        if session.hasMeaningfulActivity {
            workspace.archivedTasks.append(
                ArchivedTask(session, title: displayTitle, now: now)
            )
        }
        session.archivedAt = now
        // The prototype clears the pin on archive: a row that left the list
        // must not come back pinned when the user restores it.
        session.isPinned = false
        if lastTask { retainingEmptyWorkspaceId = workspace.id }
        discardTab(session, in: workspace)
        retainingEmptyWorkspaceId = nil
        scheduleSave()
        return true
    }

    /// Bring an archived task back as a live block: same agent, same
    /// conversation (`forceResume` — the user asked for it explicitly), same
    /// cwd, and back under its original main task when that still exists.
    @discardableResult
    func restoreArchivedTask(_ task: ArchivedTask, in workspace: Workspace) -> Session? {
        guard let index = workspace.archivedTasks.firstIndex(where: { $0.id == task.id }) else { return nil }
        let template = task.agent
        // DSH single-writer: a conversation a live dsh-tui outside this app
        // still mounts cannot be resumed here. Refuse BEFORE consuming the
        // archive record, so the record stays restorable once that terminal
        // lets go (the planner would otherwise degrade the launch to a fresh
        // session).
        if template.launchesDshTui, let conversationId = task.conversationId, !conversationId.isEmpty {
            DshMountLedger.repairProvablyStaleOwners(at: dshMountLedger)
            if DshMountLedger.liveOwner(ofSession: conversationId, at: dshMountLedger) != nil {
                return nil
            }
        }
        // Land in the parent's page when the parent survived, else wherever
        // the project is pointed now.
        let pane = task.parentId
            .flatMap { workspace.root.pane(containingSessionId: $0) }
            ?? workspace.activePane
            ?? workspace.root.firstPane
        let session = addTab(
            in: workspace,
            pane: pane,
            template: template,
            initialCwd: resolvedSpawnCwd(task.currentDirectoryPath),
            conversationId: task.conversationId,
            forceResume: true
        )
        session.customTitle = task.title
        session.parentId = task.parentId
        session.kind = task.kind
        // Restored from a kept conversation: definitely a used task.
        session.hasMeaningfulActivity = true
        workspace.archivedTasks.remove(at: index)
        // The restored task is the one going on screen, not the row this folder
        // left active.
        activate(workspace, markingActiveSeen: false)
        scheduleSave()
        return session
    }

    // MARK: - Deleting records

    /// Delete a live task AND its record. Unlike `archiveTask` nothing is kept
    /// for a later restore: the block closes without minting an 已归档 entry,
    /// and `discardTab` (rather than `closeTab`) keeps it out of the ⌘⇧T
    /// reopen stack, so nothing inside the app can bring the task back. Any
    /// archive record sharing the id — a task restored and then deleted again
    /// — is dropped too. The agent's own conversation file is deliberately
    /// left alone; the History pane can still find and resume it.
    ///
    /// Callers are expected to confirm first: deleting is irreversible here.
    /// On the last live task the folder stays open (empty) — removing a task
    /// never closes a folder; that is the sidebar's own gesture, and it carries
    /// an undo.
    @discardableResult
    func deleteTaskRecord(
        _ session: Session,
        in workspace: Workspace
    ) -> Bool {
        guard pane(containing: session, in: workspace) != nil else { return false }
        let lastTask = isLastLiveTask(session, in: workspace)
        purgeArchivedRecords(id: session.id, from: workspace)
        if lastTask { retainingEmptyWorkspaceId = workspace.id }
        discardTab(session, in: workspace)
        retainingEmptyWorkspaceId = nil
        scheduleSave()
        return true
    }

    /// Permanently drop one 已归档 record. Live folders lose the row from
    /// their own archive list; a closed folder loses it from the stash, and
    /// an emptied stash goes away — which is what lets a window whose only
    /// content was archives close. The underlying agent conversation file is
    /// untouched, exactly like `deleteTaskRecord`.
    func deleteArchivedEntry(_ entry: ArchivedTaskEntry) {
        switch entry.source {
        case .live(let workspace):
            purgeArchivedRecords(id: entry.task.id, from: workspace)
        case .closed:
            // Symmetric cleanup: an id can exist in both stores while a
            // restore/merge is settling, and the row the user deleted must
            // not survive through the other list.
            for workspace in workspaces {
                workspace.archivedTasks.removeAll { $0.id == entry.task.id }
            }
            purgeClosedArchivedRecords(id: entry.task.id)
            // A window can outlive its workspaces solely to host the global
            // 已归档 fold. Once the last stashed record is gone there is
            // nothing left to show, so let the window retire.
            if workspaces.isEmpty, closedWorkspaceArchives.isEmpty {
                onBecameEmpty?()
            }
        }
        scheduleSave()
    }

    /// Remove every archived record with `id` from this window: the live
    /// workspace list plus any closed-folder stash (ids are unique, but a
    /// stale stash could still hold a duplicate).
    private func purgeArchivedRecords(id: UUID, from workspace: Workspace) {
        workspace.archivedTasks.removeAll { $0.id == id }
        purgeClosedArchivedRecords(id: id)
    }

    private func purgeClosedArchivedRecords(id: UUID) {
        for index in closedWorkspaceArchives.indices {
            closedWorkspaceArchives[index].tasks.removeAll { $0.id == id }
        }
        closedWorkspaceArchives.removeAll { $0.tasks.isEmpty }
    }

    func moveTab(from sourceIndex: Int, to destIndex: Int, in pane: Pane) {
        guard sourceIndex != destIndex,
              (0..<pane.tabs.count).contains(sourceIndex),
              (0..<pane.tabs.count).contains(destIndex) else { return }
        let tab = pane.tabs.remove(at: sourceIndex)
        pane.tabs.insert(tab, at: destIndex)
        scheduleSave()
    }

    /// Move a tab from its current pane to a different pane at a specific
    /// index. If the source pane runs out of tabs as a result, it collapses
    /// (sibling pane takes its place in the split tree). The session itself
    /// is preserved — same engine, same scrollback, same agent state.
    func moveTab(_ session: Session, to destPane: Pane, at destIndex: Int, in workspace: Workspace) {
        guard let sourcePane = workspace.root.pane(containingSessionId: session.id) else { return }
        if sourcePane.id == destPane.id { return }
        guard let sourceIndex = sourcePane.tabs.firstIndex(where: { $0.id == session.id }) else { return }
        detachSession(session, from: sourcePane, at: sourceIndex, in: workspace)
        attachSession(session, to: destPane, at: destIndex, in: workspace)
    }

    /// Removes `session` from `pane`. An emptied pane collapses — cascading
    /// to closing the workspace, and the window, when it was the last one;
    /// otherwise the active-tab crown passes to the neighbour and the
    /// workspace cwd re-syncs. Structural only: the engine keeps running, so
    /// this serves both `closeTab` (which terminates first) and a tab move
    /// (which re-homes the live session elsewhere).
    private func detachSession(_ session: Session, from pane: Pane, at idx: Int, in workspace: Workspace) {
        // Last line of defence for the whole teardown class of bugs: this is
        // the one call that actually removes a tab from the model, and every
        // "the task vanished on quit" report ends here. A store that is
        // tearing down has already persisted what it wants; nothing may mutate
        // the model after that point. Logged so a recurrence names the caller
        // instead of leaving another silent disappearance.
        guard !isTerminated else {
            NSLog("ygbx-cli: detachSession blocked during teardown — tab %@ kept",
                  session.id.uuidString)
            return
        }
        pane.tabs.remove(at: idx)
        if pane.tabs.isEmpty {
            closePane(pane, in: workspace)
            return
        }
        if pane.activeTabId == session.id {
            let next = pane.tabs[min(idx, pane.tabs.count - 1)]
            pane.activeTabId = next.id
            activateSessionIfNeeded(next)
            if workspace.activePane?.id == pane.id, workspace.workingDirectory != next.currentDirectory {
                workspace.workingDirectory = next.currentDirectory
            }
        }
        scheduleSave()
    }

    /// Inserts an existing `session` into `destPane` at `destIndex` and
    /// promotes it to the active tab + active pane.
    private func attachSession(_ session: Session, to destPane: Pane, at destIndex: Int, in workspace: Workspace) {
        let insertIndex = min(max(destIndex, 0), destPane.tabs.count)
        destPane.tabs.insert(session, at: insertIndex)
        destPane.activeTabId = session.id
        workspace.activePaneId = destPane.id
        activateSessionIfNeeded(session)
        // Promoting to active mirrors `activateTab` so the sidebar title and
        // the next tab's spawn cwd follow the new focus without waiting for
        // the next OSC 7.
        if workspace.workingDirectory != session.currentDirectory {
            workspace.workingDirectory = session.currentDirectory
        }
        scheduleSave()
    }

    /// One-shot drop handler for tab reorder gestures. Dispatches three ways:
    /// a same-pane index reorder when source == dest, a cross-pane session
    /// move within this window, or — when the session isn't in this window at
    /// all — a cross-window adoption from whichever peer store owns it.
    /// `destIndex` is the target item's current index in `destPane.tabs` (or
    /// `destPane.tabs.count` for "drop at end").
    @discardableResult
    func handleTabDrop(droppedId: UUID, to destPane: Pane, at destIndex: Int, in workspace: Workspace) -> Bool {
        if let sourcePane = workspace.root.pane(containingSessionId: droppedId),
           let session = sourcePane.tabs.first(where: { $0.id == droppedId }) {
            if sourcePane.id == destPane.id {
                guard let from = sourcePane.tabs.firstIndex(where: { $0.id == droppedId }) else { return false }
                let to = min(max(destIndex, 0), sourcePane.tabs.count - 1)
                guard from != to else { return false }
                moveTab(from: from, to: to, in: sourcePane)
            } else {
                moveTab(session, to: destPane, at: destIndex, in: workspace)
            }
            return true
        }
        // The drag started in another window: take the session from the peer
        // store that owns it, slot it in here, and re-point its engine
        // callbacks at this store so focus / title / activity events follow.
        for source in peerStores() where source !== self {
            if let session = source.surrenderSession(id: droppedId) {
                attachSession(session, to: destPane, at: destIndex, in: workspace)
                rewire(session, into: workspace)
                return true
            }
        }
        return false
    }

    /// Points a live session that just moved in from another workspace or
    /// window at `workspace`. See `wireSessionCallbacks` for the rollout id.
    private func rewire(_ session: Session, into workspace: Workspace) {
        wireSessionCallbacks(engine: session.engine, session: session, workspace: workspace, codexRolloutId: session.conversationId)
    }

    // MARK: - Tabs dropped on the sidebar

    /// A tab drag starting in this window. A drag released over nothing never
    /// reports back, so every window's leftover id goes first.
    func tabDragBegan(_ id: UUID) {
        tabDragEnded()
        draggingTabId = id
    }

    /// No tab is being dragged any more — also what the start of any other
    /// drag means: a leftover id would make workspace rows offer to take a
    /// tab while a workspace is being reordered over them.
    func tabDragEnded() {
        for store in peerStores() { store.draggingTabId = nil }
        draggingTabId = nil
    }

    /// The tab being dragged right now, out of this window or another. It
    /// can be left over from a cancelled drag, so a drop acts on its payload
    /// and only checks that payload against this.
    var tabDragInFlightId: UUID? {
        draggingTabId ?? peerStores().lazy.compactMap { $0.draggingTabId }.first
    }

    /// Whether a drop naming the tab `id` is that tab being dragged. The
    /// payload alone is only text: a string that merely spells an open tab's
    /// id — dragged out of `ygbx-cli list` output, say — must not move it.
    private func isTabBeingDragged(_ id: UUID) -> Bool {
        tabDragInFlightId == id
    }

    /// A workspace closes behind its last tab. True when that would take
    /// more with it than a tab move may: a worktree's directory on disk, or
    /// the source its worktrees are listed under.
    private func mustKeepLastTab(of workspace: Workspace) -> Bool {
        workspace.closingLastTabCascadesIntoWorktreeRemoval
            || (workspace.hasSingleTab && workspaces.contains { $0.worktreeParentId == workspace.id })
    }

    /// The window and workspace holding the tab `id` right now.
    private func tabOrigin(_ id: UUID) -> (store: WorkspaceStore, workspace: Workspace)? {
        if let here = location(ofSessionId: id) { return (self, here.workspace) }
        for peer in peerStores() where peer !== self {
            if let there = peer.location(ofSessionId: id) { return (peer, there.workspace) }
        }
        return nil
    }

    /// Whether the tab `id` may be dropped on `workspace`'s sidebar row.
    func canDropTab(_ id: UUID, onto workspace: Workspace) -> Bool {
        // A row's drop closure can outlive its workspace: the payload
        // arrives a beat after the release, and the last shell may exit then.
        guard workspaces.contains(where: { $0 === workspace }),
              let origin = tabOrigin(id), origin.workspace !== workspace else { return false }
        // A restart reopens every tab the way its workspace says, so a tab
        // that crossed between local and SSH would come back as the other kind.
        guard origin.workspace.sshRemoteHost == workspace.sshRemoteHost else { return false }
        return !origin.store.mustKeepLastTab(of: origin.workspace)
    }

    /// A tab dropped on `workspace`'s sidebar row: the live session moves to
    /// the end of that workspace's active pane, and the window goes there to
    /// show it.
    func handleTabDrop(droppedId: UUID, onto workspace: Workspace) -> Bool {
        guard isTabBeingDragged(droppedId),
              canDropTab(droppedId, onto: workspace),
              let origin = tabOrigin(droppedId),
              let destPane = workspace.activePane,
              let session = origin.store.surrenderSession(id: droppedId) else { return false }
        attachSession(session, to: destPane, at: destPane.tabs.count, in: workspace)
        rewire(session, into: workspace)
        showDroppedTab(session, in: workspace)
        return true
    }

    /// The window goes to a tab that just landed in `workspace`. On screen
    /// means seen, so whatever the inbox held for it counts as read.
    private func showDroppedTab(_ session: Session, in workspace: Workspace) {
        // The landed tab is the destination; the folder's previous row is not.
        activate(workspace, markingActiveSeen: false)
        activateTab(session, in: workspace)
    }

    /// Whether the tab `id` may be dropped on the sidebar outside every row.
    func canDropTabOnNewWorkspace(_ id: UUID) -> Bool {
        guard let origin = tabOrigin(id),
              !origin.store.mustKeepLastTab(of: origin.workspace) else { return false }
        // Alone in a workspace of this window, there is nothing to split
        // off. From another window it is a move.
        return origin.store !== self || !origin.workspace.hasSingleTab
    }

    /// A tab dropped on the sidebar outside every row: it gets a workspace of
    /// its own, shown right away like one opened from a Finder folder.
    func handleTabDropOnNewWorkspace(droppedId: UUID) -> Bool {
        guard isTabBeingDragged(droppedId),
              canDropTabOnNewWorkspace(droppedId),
              let origin = tabOrigin(droppedId) else { return false }
        let sshRemoteHost = origin.workspace.sshRemoteHost
        let cameFromWorktree = origin.workspace.worktreeParentId != nil
        guard let session = origin.store.surrenderSession(id: droppedId) else { return false }
        let pane = Pane(tabs: [session], activeTabId: session.id)
        let workspace = Workspace(workingDirectory: session.currentDirectory, root: PaneNode(pane: pane))
        // Its tabs restart the way the workspace says (see `canDropTab`).
        workspace.sshRemoteHost = sshRemoteHost
        rewire(session, into: workspace)
        workspaces.append(workspace)
        // Same exclusions as `addWorkspace`: a worktree's directory dies
        // with it, and an SSH workspace's local cwd is not the project.
        if sshRemoteHost == nil, !cameFromWorktree {
            noteRecentFolder(session.currentDirectory)
        }
        // Same open-time truth check as `addWorkspace`: a tab dragged out into
        // its own workspace can land in a linked worktree too.
        detectWorktreesOnDisk([workspace])
        showDroppedTab(session, in: workspace)
        return true
    }

    /// Removes the session with `id` from this store and returns it for
    /// another workspace or window to adopt — its engine, libghostty surface,
    /// scrollback, PTY and agent state all stay alive. Returns nil when this
    /// store doesn't own the id. `internal`, not `private`: the drop handlers
    /// call it on each peer store.
    func surrenderSession(id: UUID) -> Session? {
        guard let (workspace, pane) = location(ofSessionId: id),
              let idx = pane.tabs.firstIndex(where: { $0.id == id }) else { return nil }
        let session = pane.tabs[idx]
        teardownSessionMonitors(session, keepForTransfer: true)
        detachSession(session, from: pane, at: idx, in: workspace)
        return session
    }

    /// Routes the right-click "Move to New Window" request to `AppDelegate`,
    /// which creates a fresh window and moves the session into it.
    func moveTabToNewWindow(_ sessionId: UUID) {
        moveToNewWindow(sessionId)
    }

    func closeOtherTabs(keeping session: Session, in workspace: Workspace) {
        guard let pane = pane(containing: session, in: workspace) else { return }
        let toClose = pane.tabs.filter { $0.id != session.id }
        for tab in toClose { closeTab(tab, in: workspace) }
    }

    func closeTabsToRight(of session: Session, in workspace: Workspace) {
        guard let pane = pane(containing: session, in: workspace),
              let idx = pane.tabs.firstIndex(where: { $0.id == session.id }) else { return }
        // Snapshot direct refs — `closeTab` mutates `pane.tabs` mid-iteration.
        let toClose = Array(pane.tabs[(idx + 1)...])
        for tab in toClose { closeTab(tab, in: workspace) }
    }

    /// True when `session` shares its pane with another live tab: closing it
    /// leaves the block standing, so the close is an ordinary tab close
    /// rather than archiving the block's task.
    func hasSiblingTabs(_ session: Session, in workspace: Workspace) -> Bool {
        guard let pane = pane(containing: session, in: workspace) else { return false }
        return pane.tabs.contains { $0.id != session.id && $0.archivedAt == nil }
    }

    /// True when `session` is the only live task left in `workspace` — closing
    /// it would take the whole folder with it, which is what the close sheet
    /// warns about before anything is torn down.
    func isLastLiveTask(_ session: Session, in workspace: Workspace) -> Bool {
        let live = workspace.root.allPanes
            .flatMap(\.tabs)
            .filter { $0.archivedAt == nil }
        return live.count == 1 && live.first?.id == session.id
    }

    func closeTab(_ session: Session, in workspace: Workspace) {
        closeTab(session, in: workspace, recordHistory: true)
    }

    /// Like `closeTab` but skips the reopen-closed-tab history — for
    /// synthetic tabs the user never knowingly opened (e.g. the placeholder
    /// the new-window orchestration spawns before adopting a moved-in tab).
    /// Without this, `⌘⇧T` after a Move to New Window resurrects a phantom
    /// "terminal at ~" the user never closed.
    func discardTab(_ session: Session, in workspace: Workspace) {
        closeTab(session, in: workspace, recordHistory: false)
    }

    /// Drops the tab this store was born with, once the caller that caused
    /// the WINDOW to exist has landed the tab it actually wanted. A window
    /// built to serve one request (`ygbx-cli open`, a `ygbx-cli://resume`
    /// arriving with zero terminal windows open) comes up with a seed tab of
    /// its own; leaving it behind means one request produced two tabs and
    /// two PTYs, and the caller — which is told about exactly one id — can
    /// neither find nor clean up the other. `discardTab` rather than
    /// `closeTab` keeps a synthetic placeholder out of the reopen stack.
    ///
    /// Deliberately gated on this store still having a newborn's exact shape
    /// (one workspace, and now exactly that seed plus the caller's tab):
    /// callers derive "I built this window" from the window layer, which has
    /// a narrow window where it can hand back a controller whose window is
    /// already closing. Being wrong by leaving a blank tab behind is
    /// recoverable; being wrong by closing a real session is not.
    func discardSeedTab(keeping session: Session) {
        guard workspaces.count == 1, let workspace = workspaces.first else { return }
        let tabs = workspace.root.allPanes.flatMap(\.tabs)
        guard tabs.count == 2, let seed = tabs.first(where: { $0.id != session.id }) else { return }
        discardTab(seed, in: workspace)
    }

    private func closeTab(_ session: Session, in workspace: Workspace, recordHistory: Bool) {
        // A store that is tearing down kills its own engines; a shell that
        // exits cleanly on the way down must not be read as "the user closed
        // this tab". Without this gate ⌘Q turned every SIGHUP'd shell into a
        // closeTab — `onProcessExitedCleanly` lands here — the sidebar emptied
        // while the window was still on screen, and the flush that follows
        // `terminate()` persisted the emptied state. That is the "tasks and
        // folders disappear on quit, and the next launch has nothing" report:
        // a race between the engine's exit callback and the last write.
        guard !isTerminated else { return }
        guard let pane = pane(containing: session, in: workspace),
              let idx = pane.tabs.firstIndex(where: { $0.id == session.id }) else { return }
        // Closing the last tab of a worktree workspace cascades through
        // detachSession → closePane → closeWorkspace, which would bypass
        // the confirm sheet. Reroute here before any state mutates so
        // the sheet's cancel path can keep the tab open.
        if workspace.closingLastTabCascadesIntoWorktreeRemoval,
           workspace.id != retainingEmptyWorkspaceId {
            // Removing the folder's last task is already in flight; the
            // retaining flag means that cascade leaves the folder open, so
            // don't chain a second close out of it.
            requestCloseWorkspace(workspace)
            return
        }
        if recordHistory {
            recordClosedTab(session, pane: pane, workspace: workspace)
        }
        teardownSessionMonitors(session)
        detachSession(session, from: pane, at: idx, in: workspace)
        if session.agent.launchesDshTui {
            // A closed DSH tab's conversation returns to the sidebar as an
            // external row (unless archived) — rescan so a conversation
            // created during this run is in the cached record list.
            AgentSessionHistory.shared.refresh()
        }
    }

    private func recordClosedTab(_ session: Session, pane: Pane, workspace: Workspace) {
        recentlyClosed.append(ClosedTabState(
            agent: session.agent,
            cwd: session.currentDirectory,
            customTitle: session.customTitle,
            workspaceId: workspace.id,
            paneId: pane.id,
            conversationId: session.conversationId
        ))
        if recentlyClosed.count > Self.closedTabHistoryLimit {
            recentlyClosed.removeFirst(recentlyClosed.count - Self.closedTabHistoryLimit)
        }
    }

    /// Menu validation uses this instead of exposing the history itself.
    var canReopenClosedTab: Bool { !recentlyClosed.isEmpty }

    /// Pops the most recently closed tab off the history stack and re-spawns
    /// it. Routes back to the original workspace + pane when both still
    /// exist, falling back to the current workspace's active pane otherwise
    /// (a tab closed under a since-deleted workspace lands wherever the user
    /// is now). Returns the new session, or nil when the stack is empty.
    @discardableResult
    func reopenLastClosedTab() -> Session? {
        guard let state = recentlyClosed.popLast() else { return nil }
        guard let workspace = workspaces.first(where: { $0.id == state.workspaceId }) ?? active else {
            return nil
        }
        let pane = workspace.root.allPanes.first { $0.id == state.paneId }
            ?? workspace.activePane
            ?? workspace.root.firstPane
        // Reopening a closed agent tab resumes its conversation — never
        // attach a second `--resume` when that conversation is already live
        // in another tab; reveal that tab instead.
        if let conversationId = state.conversationId,
           let hit = findOpenConversation(agentId: state.agent.rosterId, conversationId: conversationId) {
            activate(hit.workspace, markingActiveSeen: false)
            activateTab(hit.session, in: hit.workspace)
            return hit.session
        }
        let cwd = resolvedSpawnCwd(state.cwd.path)
        let session = addTab(
            in: workspace,
            pane: pane,
            template: state.agent,
            initialCwd: cwd,
            conversationId: state.conversationId
        )
        if let custom = state.customTitle, !custom.isEmpty {
            session.customTitle = custom
        }
        activate(workspace, markingActiveSeen: false)
        activateTab(session, in: workspace)
        return session
    }

    /// Cycle the active pane's tab selection. `direction` of `+1` advances
    /// to the next tab, `-1` to the previous; both wrap at the end. Per-pane,
    /// not workspace-wide — focus shouldn't jump panes when the user is
    /// asking to step through tabs in the pane they're looking at.
    func cycleTab(in workspace: Workspace, direction: Int) {
        guard let pane = workspace.activePane,
              let active = pane.activeTab,
              let currentIdx = pane.tabs.firstIndex(where: { $0 === active })
        else { return }
        activateTab(pane.tabs[pane.tabs.cyclicIndex(from: currentIdx, step: direction)], in: workspace)
    }

    /// Step the active workspace through `workspaces` — the sidebar's order,
    /// since worktrees are inserted right after their source and dragged
    /// with it. `+1` next, `-1` previous; wraps at both ends.
    func cycleWorkspace(direction: Int) {
        guard let currentIdx = workspaces.firstIndex(where: { $0.id == activeWorkspaceId }) else { return }
        activateWorkspace(workspaces[workspaces.cyclicIndex(from: currentIdx, step: direction)])
    }

    /// `dismissesFilesOverlay` is false for pure focus bookkeeping (a terminal
    /// surface regaining first responder when a popover closes or the window
    /// becomes key again): the center files / Git overlay stays mounted then,
    /// because the user never asked to go back to the terminal. Explicit tab
    /// activation still retires it.
    func activateTab(
        _ session: Session,
        in workspace: Workspace,
        markingUnreadSeen: Bool = true,
        dismissesFilesOverlay: Bool = true
    ) {
        // Clicking a task row means "take me back to the terminal" — the
        // center files overlay (prototype's chat/files swap) retires here.
        if dismissesFilesOverlay, centerFilesFolderId != nil { centerFilesFolderId = nil }
        // Switching to a tab counts as reading any notification that pointed at
        // it — clears the inbox entry + the bell dot without an explicit click.
        NotificationInbox.shared.markRead(forSession: session.id)
        // The same gesture is what "I have seen this task's results" means, so
        // it also retires the unread guide (deferred to the 2s dwell timer when
        // `markingUnreadSeen` is false).
        if markingUnreadSeen {
            markUnreadSeen(for: session)
        }
        // 上次活动 follows the user's attention, so selecting a tab is one of
        // the moments that counts. It is the row's fallback time for a task
        // that never ended a turn — the sort itself reads the end stamp.
        session.lastActivityAt = Date()
        // `spawnsInBackground` is deliberately NOT cleared here (or anywhere):
        // activation is a model write, the offscreen mount is a NEXT-FRAME
        // view effect — an activate-then-switch-away landing inside one
        // render commit would clear the only thing that keeps the hidden
        // mount coming back, stranding a never-spawned tab (Codex P2). The
        // flag is lifelong; PaneView's active-tab exclusion is the one
        // consumer gate, so the structure closes the race with no timing.
        guard let pane = pane(containing: session, in: workspace) else { return }
        // Activating a tab is the user revealing that task: run its deferred
        // probes now instead of waiting for the next frame's surface callback.
        activateSessionIfNeeded(session)
        var changed = false
        if pane.activeTabId != session.id {
            pane.activeTabId = session.id
            changed = true
        }
        if workspace.activePaneId != pane.id {
            workspace.activePaneId = pane.id
            // Focusing a different pane while zoomed would route ⌘D /
            // ⌘T / cwd-sync at the now-hidden active pane. Auto-exit so
            // the visible pane = the active pane invariant holds.
            if let zoomed = workspace.zoomedPaneId, zoomed != pane.id {
                workspace.zoomedPaneId = nil
            }
            changed = true
        }
        if workspace.workingDirectory != session.currentDirectory {
            workspace.workingDirectory = session.currentDirectory
            changed = true
        }
        TaskMRU.shared.touch(session.id)
        if changed { scheduleSave() }
    }

    // MARK: - Panes

    /// Toggle pane zoom for the active pane (keyboard / menu entry point
    /// — `⌘⇧E` operates on whatever pane has keyboard focus).
    func toggleZoom(in workspace: Workspace) {
        guard let active = workspace.activePaneId else { return }
        toggleZoom(in: workspace, paneId: active)
    }

    /// Toggle zoom for an explicit pane — used by the per-pane button and
    /// the right-click menu, so clicking the button on a non-active pane
    /// zooms *that* pane (and activates it so subsequent ⌘D / ⌘[ / ⌘]
    /// operate on the visibly-zoomed pane).
    func toggleZoom(in workspace: Workspace, paneId: UUID) {
        guard workspace.canZoom else { return }
        // Suspend per-frame `set_size` across the workspace for the zoom animation
        // (see suspendSizePropagationForLayoutAnimation).
        suspendSizePropagationForLayoutAnimation(workspace.root.allEngines)
        workspace.activePaneId = paneId
        workspace.zoomedPaneId = workspace.isZoomed(paneId) ? nil : paneId
        scheduleSave()
    }

    /// Suspend per-frame `ghostty_surface_set_size` across `engines` for the
    /// duration of a `withAnimation(Theme.chromeTransition)` layout change (pane
    /// zoom, sidebar / agent-panel show-hide) or a run of keyboard divider
    /// moves, then end + flush once it settles.
    /// Without this, SwiftUI re-frames each surface every animation frame → a
    /// SIGWINCH burst (conda scrollback wipe) AND — since the vsync render loop is
    /// driven by those per-frame `setNeedsRender`s racing the display-link tick —
    /// visible flicker (issue #29). Refcounted begin/end (self-balanced, so
    /// overlapping animations compose; flush only when an engine's count hits 0);
    /// the local capture is robust (no shared/token state to strand). ~0.25s
    /// covers `Theme.chromeTransition`.
    private func suspendSizePropagationForLayoutAnimation(_ engines: [any TerminalEngine]) {
        guard !engines.isEmpty else { return }
        for engine in engines { engine.beginSizePropagationSuspension() }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            for engine in engines {
                engine.endSizePropagationSuspension()
                if !engine.suspendsSizePropagation { engine.flushSize() }
            }
        }
    }

    /// Splits `pane` in two. The existing pane stays as the first child of the
    /// new split; the second child is a fresh `Pane` with a single new tab
    /// inheriting the source pane's active-tab agent + cwd. Returns the new
    /// pane (now focused) or nil if `pane` isn't found.
    ///
    /// The new tab is a SIDE TASK: it points at the source block's main task
    /// (or at the source block itself when that block is already a main task),
    /// which is what makes the sidebar draw it indented under that row. One
    /// level only — splitting a side task re-parents to that side task's own
    /// main task instead of nesting deeper. `asSideTask: false` is ⌘T's shape:
    /// the same extra block, but a peer row instead of a child.
    @discardableResult
    func splitPane(
        _ pane: Pane,
        orientation: SplitOrientation,
        in workspace: Workspace,
        template: AgentTemplate? = nil,
        asSideTask: Bool = true
    ) -> Pane? {
        guard let leafNode = workspace.root.paneNode(paneId: pane.id) else { return nil }
        guard case .pane(let existing) = leafNode.content else { return nil }
        let template = template ?? existing.activeTab?.agent ?? .terminal
        let cwd = existing.activeTab?.currentDirectory ?? workspace.workingDirectory
        let newSession = spawnSession(template: template, initialCwd: cwd, sshRemoteHost: workspace.sshRemoteHost)
        newSession.assignedTitle = TaskTitles.nextTitle(for: newSession, in: workspace)
        let source = existing.activeTab
        if asSideTask {
            newSession.parentId = source.map { $0.parentId ?? $0.id }
            newSession.kind = .side
        }
        wireSessionCallbacks(engine: newSession.engine, session: newSession, workspace: workspace, codexRolloutId: newSession.resumedConversationId)
        let newPane = Pane(tabs: [newSession], activeTabId: newSession.id)
        let firstChild = PaneNode(pane: existing)
        let secondChild = PaneNode(pane: newPane)
        leafNode.content = .split(orientation: orientation, first: firstChild, second: secondChild, fraction: 0.5)
        if orientation == .horizontal {
            YgbxWindowLayout.rebalanceHorizontalSplits(
                in: workspace.root,
                alongPathTo: leafNode
            )
        }
        workspace.activePaneId = newPane.id
        TaskMRU.shared.touch(newSession.id)
        // Splitting while zoomed = "I want to see what I'm creating". Drop
        // zoom so the new pane is visible. Guarded so a no-op write
        // doesn't trigger an extra Observable invalidation.
        if workspace.zoomedPaneId != nil { workspace.zoomedPaneId = nil }
        scheduleSave()
        return newPane
    }

    /// Removes `pane` and its tabs. If it's the workspace's only pane, the
    /// whole workspace closes. Otherwise the sibling pane collapses up to
    /// take the parent split's place.
    func closePane(_ pane: Pane, in workspace: Workspace) {
        guard let leafNode = workspace.root.paneNode(paneId: pane.id) else { return }
        // An archive/delete of the folder's last task deliberately leaves an
        // empty root pane behind so the folder itself stays open, ready for the
        // next task. The flag is only set for that one synchronous cascade.
        if leafNode === workspace.root, workspace.id == retainingEmptyWorkspaceId { return }
        // Worktree last-pane cascade — route through the confirm sheet
        // before any engines get terminated, so a sheet cancel leaves
        // the user's work intact.
        if leafNode === workspace.root && workspace.worktreeParentId != nil {
            requestCloseWorkspace(workspace)
            return
        }
        if workspace.zoomedPaneId == pane.id { workspace.zoomedPaneId = nil }
        // Tear down per-session watchers before terminating engines — same
        // contract as closeTab / closeWorkspace. The non-root collapse path
        // below returns without routing through those, so without this the
        // closed pane's git + Codex/Kiro watchers (DispatchSource fds) leak.
        // Idempotent: the root path re-stops via closeWorkspace (no-op).
        for tab in pane.tabs {
            teardownSessionMonitors(tab)
        }
        // Object identity, not id equality. After `splitPane`, the workspace
        // root keeps its original id but its content becomes a `.split`, while
        // a freshly-constructed child `PaneNode(pane: existing)` reuses the
        // same `pane.id`. Comparing ids would falsely match a leaf child whose
        // pane shares an id with the root and route through `closeWorkspace`.
        if leafNode === workspace.root {
            closeWorkspace(workspace)
            return
        }
        guard let info = workspace.root.parentInfo(forPane: pane.id) else { return }
        info.parent.content = info.sibling.content
        // After collapse, focus whichever pane is now nearest.
        if workspace.activePaneId == pane.id {
            workspace.activePaneId = info.sibling.firstPane?.id
            if let session = workspace.activeSession,
               workspace.workingDirectory != session.currentDirectory {
                workspace.workingDirectory = session.currentDirectory
            }
        }
        scheduleSave()
    }

    func focusPane(_ pane: Pane, in workspace: Workspace) {
        guard workspace.root.pane(id: pane.id) != nil else { return }
        var changed = false
        if workspace.activePaneId != pane.id {
            workspace.activePaneId = pane.id
            // Same "visible-pane = active-pane" invariant as activateTab —
            // cycling focus via ⌘[ / ⌘] off the zoomed pane drops zoom.
            if let zoomed = workspace.zoomedPaneId, zoomed != pane.id {
                workspace.zoomedPaneId = nil
            }
            changed = true
        }
        if let session = pane.activeTab, workspace.workingDirectory != session.currentDirectory {
            workspace.workingDirectory = session.currentDirectory
            changed = true
        }
        if let session = pane.activeTab {
            activateSessionIfNeeded(session)
            TaskMRU.shared.touch(session.id)
        }
        if changed { scheduleSave() }
    }

    /// ⌥⌘ + arrow. No-op at the edge (no wrap). Leaving a zoomed pane drops
    /// zoom through `focusPane`, same as ⌘[ / ⌘].
    func focusPane(toward direction: PaneDirection, in workspace: Workspace) {
        guard let current = workspace.activePaneId,
              let target = workspace.root.neighbor(of: current, toward: direction)
        else { return }
        focusPane(target, in: workspace)
    }

    /// Points one ⌃⌘ + arrow press moves a divider — Ghostty's default
    /// `resize_split` amount.
    static let dividerKeyboardStep: CGFloat = 10

    /// ⌃⌘ + arrow: move the innermost divider on that axis around the active
    /// pane one step in `direction`, clamped like a drag. Ignored while
    /// zoomed (the stored fraction isn't what's on screen) and before the
    /// split has laid out (nothing on screen to move).
    func moveDivider(toward direction: PaneDirection, in workspace: Workspace) {
        guard workspace.zoomedPaneId == nil,
              let active = workspace.activePaneId,
              let node = workspace.root.nearestSplit(containingPane: active, orientation: direction.axis),
              case .split(let orientation, let first, let second, let stored) = node.content,
              node.renderedUsableLength > 0
        else { return }
        let usable = node.renderedUsableLength
        let clamp = { proposed in
            YgbxWindowLayout.clampedSplitFraction(
                proposed, orientation: orientation, first: first, second: second, usableLength: usable
            )
        }
        // Step from what's on screen (the clamped value), as a drag does.
        let step = Double(Self.dividerKeyboardStep / usable)
        let start = clamp(stored)
        let moved = clamp(start + (direction.towardFirst ? -step : step))
        guard abs(moved - start) > .ulpOfOne else { return }
        // Held arrow keys auto-repeat: suspend size propagation so a run
        // doesn't SIGWINCH per repeat (the conda scrollback wipe a divider
        // drag also guards against). The suspension settles 250ms after the
        // last press, so a held key costs two — one before auto-repeat
        // starts, one at release.
        suspendSizePropagationForLayoutAnimation(node.allEngines)
        node.setFraction(moved)
        scheduleSave()
    }

    /// Routes a hook event to the named session. On `.ended`, drops the leaf
    /// back to `.terminal` only if the agent reporting end matches the
    /// session's current agent — otherwise a Codex run inside a Claude tab
    /// (or a delayed `ended`) would wipe the still-active icon. Dropped once
    /// `terminate()` has run (`hookSession`).
    func applyHookEvent(agent: AgentTemplate, event: HookEvent, sessionId: UUID) {
        guard let session = hookSession(id: sessionId) else { return }
        let agentBefore = session.agent.id
        if event == .ended {
            // A custom agent based on this builtin shares its binary's
            // wrapper shim — the `ended` ping arrives with the builtin's
            // slug, not the custom's id. Match on the template's
            // baseAgentId snapshot (frozen at spawn time, see
            // `AgentTemplate.baseAgentId`) so a mid-run Settings edit
            // can't leave the tab pill stuck.
            if session.agent.id == agent.id || session.agent.baseAgentId == agent.id {
                // Report completion to the inbox *before* reverting to
                // Terminal, so the event still knows which agent finished
                // (handleSessionAlert reads displayAgent synchronously).
                onSessionAlert(session.id, .completed)
                session.agent = session.promotionRestoreTemplate ?? .terminal
                session.refreshModelReadout()
            }
            // A liveness marker (OSC status / sniffer) can still be live on
            // the tab — the same dual state `applyAgentStatusMarker` clears.
            // Leaving it behind kept `displayAgent` on the agent, so the tab
            // stayed in the menu-bar count forever.
            if session.transientAgent?.id == agent.id
                || session.transientAgent?.baseAgentId == agent.id {
                session.transientAgent = nil
                session.refreshModelReadout()
            }
            session.restoredDisplayAgent = nil
            session.clearPromotionTracking()
        } else if session.agent.isShell {
            // Includes the default Terminal *and* any TerminalPreset — a
            // user starting Claude inside a preset terminal should get
            // the same icon-upgrade the default Terminal does.
            let shellTemplate = session.agent
            session.agent = agent
            session.lastAgentId = agent.id
            session.restoredDisplayAgent = nil
            session.notePromotedFromShell(restoring: shellTemplate)
            // Upgraded outside `spawnSession`, so the model readout (e.g. a
            // dsh-tui started by hand in a shell tab) has to be derived here.
            session.refreshModelReadout()
        }
        // SessionStart → UserPromptSubmit on Claude (and BeforeAgent on Gemini)
        // re-fires `.running` per turn; the @Observable setter notifies every
        // sidebar/tab observer even on same-value assignment, so guard.
        // `done` is a report about the turn, not a liveness change: stamp it
        // so the row can show 已完成, and clear it the moment a new turn runs.
        if event == .done {
            let ended = Date()
            session.lastTurnCompletedAt = ended
            // The same instant is the row's 结束时间. Stamped here as well as
            // in `syncRunningStamp` because a `.done` can land on a tab that
            // was already idle — that path never crosses the transition.
            session.lastTurnEndedAt = ended
            session.celebrateDone()
            noteTurnResultReady(for: session)
        } else if event.activityState == .running {
            session.lastTurnCompletedAt = nil
            session.clearDoneCelebration()
        }
        if session.activityState != event.activityState {
            session.activityState = event.activityState
            session.syncRunningStamp()
            if event.activityState == .attention { onSessionAlert(session.id, .attention(detail: nil)) }
        }
        // Lifecycle markers update recency, but do not prove that the user
        // submitted a prompt. Startup can emit `running` and `done` for an
        // untouched conversation.
        if event != .ended {
            session.lastActivityAt = Date()
            scheduleSave()
        }
        if session.agent.id != agentBefore { scheduleSave() }
        // A non-`ended` event means the agent just (re)started — for Codex,
        // (re)point the usage watcher so a manually-typed `codex` lights up
        // and a relaunch follows the freshly-created rollout file.
        if event != .ended {
            startCodexUsageIfNeeded(for: session)
            startKiroConversationIfNeeded(for: session)
        }
    }

    func applyShellEnvironment(_ env: [String: String], sessionId: UUID) {
        guard let session = hookSession(id: sessionId) else { return }
        session.shellEnvironment = env
        refreshEnvironment(for: session)
    }

    /// Stores the conversation id reported by an agent's hook payload onto
    /// the originating Session and schedules a save so the value survives
    /// across ygbx launches. Same-value writes are dropped so we don't
    /// churn persistence on every hook firing — Claude pings `session_id`
    /// on every SessionStart / UserPromptSubmit / Stop / SessionEnd, so the
    /// dedup keeps the debounce loop quiet.
    func applyConversationId(conversationId: String, sessionId: UUID) {
        guard let session = hookSession(id: sessionId) else { return }
        guard session.conversationId != conversationId else { return }
        session.conversationId = conversationId
        // A dsh readout is keyed on the conversation id (`session-index.json`
        // carries the per-task model; the global config only the last pick),
        // so a newly reported id re-derives it. Other agents' readouts come
        // from their launch flags and stay untouched.
        if session.displayAgent.launchesDshTui {
            session.refreshModelReadout()
        }
        scheduleSave()
    }

    /// The first user prompt names the task. `customTitle` is deliberately
    /// untouched: a user rename outranks this, and clearing the rename falls
    /// back to the first line. Later prompts never overwrite it.
    func applyUserPrompt(_ prompt: String, sessionId: UUID) {
        guard let session = hookSession(id: sessionId) else { return }
        session.hasMeaningfulActivity = true
        // A submitted prompt is the user driving the tab — the turn it starts
        // may stamp 结束时间 when it stops (see `syncRunningStamp`).
        session.noteUserInput()
        session.lastActivityAt = Date()
        if session.autoTitle == nil,
           let title = TaskTitles.conversationTitle(from: prompt) {
            session.autoTitle = title
        }
        scheduleSave()
    }

    /// Routes a Claude tool-call event (PreToolUse / PostToolUse) to the
    /// originating Session's rolling `toolCallEvents` buffer. Runtime-only
    /// — no `scheduleSave()` because `toolCallEvents` isn't persisted.
    /// Unknown sessionIds (race: tab closed mid-flight) drop silently;
    /// other UI keeps rendering.
    func applyToolCallEvent(
        agent: AgentTemplate,
        toolName: String,
        identifier: String,
        event: HookToolEvent,
        success: Bool?,
        toolUseId: String?,
        sessionId: UUID
    ) {
        guard let session = hookSession(id: sessionId) else { return }

        switch event {
        case .pre:
            // A tool call can only happen after a real agent turn. The
            // lifecycle `running` marker alone is emitted while an agent is
            // starting and must not make an untouched conversation resumable.
            markMeaningfulActivity(session)
            session.recordToolCallStart(
                toolName: toolName,
                identifier: identifier,
                toolUseId: toolUseId
            )
        case .post:
            // Missing success flag (parse miss / wire malformed) defaults
            // to true — better to show the call as succeeded than to
            // falsely flag failure on a Claude that ran fine.
            session.recordToolCallEnd(
                toolName: toolName,
                identifier: identifier,
                success: success ?? true,
                toolUseId: toolUseId
            )
        }
    }

    /// The workspace + pane holding the session with `id`, or nil.
    ///
    /// Memoised (P2-4): hook traffic asks for this on every Pre/Post tool
    /// call, and one DFS per workspace per message adds up while an agent
    /// streams tools. A hit is revalidated cheaply — the pane still holds the
    /// tab and the workspace is still owned by this store — so a tab that was
    /// closed, moved to another pane or surrendered to a peer store always
    /// falls back to the tree walk. The memo is dropped wholesale past a
    /// bound so closed ids don't accumulate.
    private func location(ofSessionId id: UUID) -> (workspace: Workspace, pane: Pane)? {
        if let hit = sessionLocationMemo[id],
           hit.pane.tabs.contains(where: { $0.id == id }),
           workspaces.contains(where: { $0 === hit.workspace }) {
            return (hit.workspace, hit.pane)
        }
        for workspace in workspaces {
            if let pane = workspace.root.pane(containingSessionId: id) {
                if sessionLocationMemo.count >= 512 {
                    sessionLocationMemo.removeAll(keepingCapacity: true)
                }
                sessionLocationMemo[id] = SessionLocation(workspace: workspace, pane: pane)
                return (workspace, pane)
            }
        }
        sessionLocationMemo.removeValue(forKey: id)
        return nil
    }

    private struct SessionLocation {
        let workspace: Workspace
        let pane: Pane
    }

    @ObservationIgnored private var sessionLocationMemo: [UUID: SessionLocation] = [:]

    func takeShellCommand(sessionId: UUID, shellPID: pid_t) -> String? {
        hookSession(id: sessionId)?.takeShellCommand(shellPID: shellPID)
    }

    func findSession(id: UUID) -> Session? {
        location(ofSessionId: id)?.pane.tabs.first { $0.id == id }
    }

    /// A hook-socket message's target session, or `nil` once `terminate()`
    /// has run — from then on ygbx itself is killing the engines, so hook
    /// traffic is a teardown echo. On ⌘Q the drain waits for the SIGHUP'd
    /// agent to exit with the socket still listening, and the agent's own
    /// shutdown hook pings `ended`; applied, that reverts the tab to
    /// `.terminal` and the post-drain flush persists a plain terminal, so
    /// the next launch neither relaunches nor resumes it (#70). The OSC-2
    /// marker path needs no twin: `releaseSurface` seals the byte stream
    /// before the drain starts.
    private func hookSession(id: UUID) -> Session? {
        isTerminated ? nil : findSession(id: id)
    }

    /// Re-resolves every live session's `agent` against the current templates.
    ///
    /// `Session.agent` is a value snapshot taken at spawn, so a Settings edit
    /// to a custom agent — importing a logo, renaming it — reaches new tabs
    /// but never the ones already open. Matched by id, so a session keeps its
    /// identity; `.terminal` and sessions whose agent no longer exists are
    /// left alone. Assignment is gated on an actual change because
    /// `@Observable` notifies every tab/sidebar observer even on a same-value
    /// write, and this runs on every settings save.
    func refreshAgentTemplates() {
        let byId = Dictionary(
            AgentTemplate.all.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for workspace in workspaces {
            for pane in workspace.root.allPanes {
                for session in pane.tabs {
                    guard let fresh = byId[session.agent.id], fresh != session.agent else { continue }
                    session.agent = fresh
                }
            }
        }
    }

    func flushPersistence() {
        persistenceController.flushPersistence()
    }

    /// Tears the store down when its window closes — releases every
    /// session's libghostty surface + PTY (AppKit closing the `NSWindow`
    /// does not, and Swift 6's nonisolated `deinit` can't reach the
    /// `@MainActor` engine state) and stops background work. Does not
    /// mutate `workspaces` or persist — the caller decides slot retention.
    func terminate() {
        isTerminated = true
        persistenceController.cancelPending()
        // Stop clones still running for this window; a finished clone must
        // never land in a terminated store.
        BackgroundCloneCenter.shared.cancelAll(for: self)
        // The close-undo offer may hold a folder's engines alive; quitting is
        // not a moment to keep a process running behind a toast that will
        // never be seen again.
        commitPendingCloseUndo()
        commitPendingVirtualWorkspaceUndo()
        for workspace in workspaces {
            for pane in workspace.root.allPanes {
                for tab in pane.tabs {
                    // Detach the callbacks BEFORE the kill. ⌘Q's drain runs
                    // while the window is still on screen, so an engine that
                    // reports its exit repaints the sidebar — rows flicker to
                    // "finished", a tab can look like it closed — for a
                    // teardown the user never asked for. The state is already
                    // on disk (`flushPersistence` ran first); silencing the
                    // engine keeps the last visible frame still.
                    silence(tab.engine)
                    tab.engine.terminate()
                }
            }
        }
        gitStatusCoordinator.cancelAll()
        codexUsageMonitor.stopAll()
        kiroConversationMonitor.stopAll(removeRecords: true)
        fileTree.cancel()
    }

    /// Drops every notification a live engine can send. Used only on the way
    /// down: a terminating store has already persisted what it wants, and any
    /// callback that lands after that point can only repaint a screen that is
    /// about to disappear (or, before the `closeTab` gate, delete the tab).
    private func silence(_ engine: any TerminalEngine) {
        engine.onPwdChange = nil
        engine.onTitleChange = nil
        engine.onFocus = nil
        engine.onCommandFinished = nil
        engine.onTabStatus = nil
        engine.onProgramStatus = nil
        engine.onPTYOutput = nil
        engine.onUserInput = nil
        engine.onSearchStart = nil
        engine.onSearchEnd = nil
        engine.onSearchTotal = nil
        engine.onSearchSelected = nil
        engine.onProcessExitedCleanly = nil
        engine.onDesktopNotification = nil
        engine.onLinkHover = nil
        engine.onSelectionPoint = nil
    }

    // MARK: - Duplicate merge

    /// Collapses workspaces that sit on the SAME folder into the first one,
    /// returning a map from every dropped id to its surviving workspace.
    ///
    /// Only reachable for state written before `addWorkspace` learned to focus
    /// an already-open folder; new duplicates can't be created. Sessions are
    /// moved, not deleted: each one becomes a tab of the survivor's first pane,
    /// so no terminal — and no task row — is lost in the cleanup.
    @discardableResult
    private func mergeDuplicateWorkspaces() -> [UUID: UUID] {
        var kept: [Workspace] = []
        var remap: [UUID: UUID] = [:]
        for workspace in workspaces {
            // SSH projects live on the remote: two of them sharing a local
            // spawn directory are still two different projects.
            guard workspace.sshRemoteHost == nil,
                  let host = kept.first(where: {
                      canonicalDiskPath($0.rootDirectory).path == canonicalDiskPath(workspace.rootDirectory).path
                  })
            else {
                kept.append(workspace)
                continue
            }
            merge(workspace, into: host)
            remap[workspace.id] = host.id
        }
        workspaces = kept
        // Rewrite state.json so the next launch doesn't have to merge again.
        if !remap.isEmpty { scheduleSave() }
        return remap
    }

    private func merge(_ duplicate: Workspace, into host: Workspace) {
        guard let target = host.root.firstPane else { return }
        for pane in duplicate.root.allPanes {
            for session in pane.tabs {
                target.tabs.append(session)
                // The callbacks were wired against `duplicate`; they drive cwd
                // sync and focus, so they have to follow the session.
                wireSessionCallbacks(engine: session.engine, session: session, workspace: host, codexRolloutId: session.resumedConversationId)
            }
        }
        host.archivedTasks.append(contentsOf: duplicate.archivedTasks)
        // A pinned duplicate still means "the user pinned this folder", so the
        // survivor keeps the pin even if it was the copy that carried it.
        host.isPinned = host.isPinned || duplicate.isPinned
        // The shell may have lived in a different directory than the project
        // root (a `cd` before the save); the survivor keeps its own.
    }

    // MARK: - Internals

    private func pane(containing session: Session, in workspace: Workspace) -> Pane? {
        workspace.root.pane(containingSessionId: session.id)
    }

    /// Folds tabs that point at the same agent conversation down to one.
    ///
    /// A transcript can only have one live process attached — two tabs both
    /// resuming one conversation interleave each other's messages. Older
    /// builds wrote such duplicates into state.json (a History row spawned a
    /// fresh `--resume` on every tap) and then respawned all of them on each
    /// launch, so restore drops the extras: the workspace's active tab wins
    /// when it is one of the duplicates, otherwise the first in display
    /// order. Emptied panes are pruned, the active pane/tab pointers are
    /// repaired, and each dropped tab's engine is terminated — nothing is
    /// wired to it yet. Returns true when anything was dropped.
    @discardableResult
    func collapseDuplicateConversations(in workspace: Workspace) -> Bool {
        let activeSessionId = workspace.activeSession?.id
        var survivor: [String: UUID] = [:]
        for pane in workspace.root.allPanes {
            for tab in pane.tabs {
                guard let conversationId = tab.conversationId, !conversationId.isEmpty else { continue }
                if survivor[conversationId] == nil || tab.id == activeSessionId {
                    survivor[conversationId] = tab.id
                }
            }
        }
        var dropped: [Session] = []
        var changed = false
        for pane in workspace.root.allPanes {
            let kept = pane.tabs.filter { tab in
                guard let conversationId = tab.conversationId, !conversationId.isEmpty,
                      let keep = survivor[conversationId] else { return true }
                return tab.id == keep
            }
            guard kept.count != pane.tabs.count else { continue }
            changed = true
            dropped.append(contentsOf: pane.tabs.filter { tab in
                !kept.contains(where: { $0.id == tab.id })
            })
            pane.tabs = kept
            if !kept.contains(where: { $0.id == pane.activeTabId }) {
                pane.activeTabId = kept.first?.id
            }
        }
        guard changed else { return false }
        let keptPaneIds = Set(workspace.root.allPanes.filter { !$0.tabs.isEmpty }.map(\.id))
        if !keptPaneIds.isEmpty, let pruned = workspace.root.pruned(to: keptPaneIds) {
            workspace.root = pruned
        }
        if let activePaneId = workspace.activePaneId, !keptPaneIds.contains(activePaneId) {
            workspace.activePaneId = workspace.root.firstPane?.id
        }
        for session in dropped {
            session.engine.terminate()
        }
        return true
    }

    private func restore(from state: PersistedState) {
        let fm = FileManager.default
        restoreClosedArchives(state.closedArchives)
        for ws in state.workspaces {
            let sshHost = Self.normalizedSSHHost(ws.sshRemoteHost)
            let trace = PerfTrace.signposter?.beginInterval("restore")
            let perfSpan = PerfTracer.begin("restore")
            defer { PerfTracer.end(perfSpan) }
            guard let root = restorePane(ws.root, fm: fm, sshRemoteHost: sshHost) else {
                if let trace { PerfTrace.signposter?.endInterval("restore", trace, "skipped") }
                continue
            }
            defer {
                let tabs = root.allPanes.reduce(0) { $0 + $1.tabs.count }
                if let trace {
                    PerfTrace.signposter?.endInterval("restore", trace, "tabs=\(tabs)")
                }
            }
            let workspace = Workspace(
                id: ws.id,
                workingDirectory: URL(fileURLWithPath: ws.workingDirectoryPath),
                root: root,
                // Pre-dedupe files have no rootPath: the working directory is
                // the only candidate, and it is what those builds meant.
                rootDirectory: URL(fileURLWithPath: ws.rootPath ?? ws.workingDirectoryPath)
            )
            workspace.customTitle = ws.customTitle
            workspace.worktreeParentId = ws.worktreeParentId
            workspace.worktreeBranch = ws.worktreeBranch
            workspace.worktreePath = ws.worktreePath.map { URL(fileURLWithPath: $0) }
            workspace.sshRemoteHost = sshHost
            // Legacy archive records predate the "meaningful activity" rule.
            // Keep the ones that still point at a resumable agent
            // conversation; drop the empty shells (`cd`-only, no name) that
            // made the list meaningless.
            workspace.archivedTasks = (ws.archivedTasks ?? []).filter {
                $0.hasMeaningfulActivity != nil || $0.conversationId != nil
            }
            workspace.isPinned = ws.pinned ?? false
            workspace.createdAt = ws.createdAt ?? workspace.createdAt
            // Exactly one of the two colour fields is ever written, so each
            // maps to its own case. An unknown preset (a colour a newer ygbx
            // added, seen by an older build) restores untagged rather than
            // becoming a custom tag whose hex is the literal string `teal`,
            // which would render gray and read as a colour the user picked.
            // Both paths lose the value on the next save, since the encoder
            // re-derives every field from the model — preserving it would mean
            // echoing back unmapped fields, which isn't worth the machinery for
            // a downgrade-only case.
            if let preset = ws.tagPreset.flatMap(WorkspaceColorTag.init(rawValue:)) {
                workspace.tag = WorkspaceTag(color: .preset(preset), name: ws.tagName)
            } else if let hex = ws.tagCustomHex {
                workspace.tag = WorkspaceTag(color: .custom(hex: hex), name: ws.tagName)
            }
            // The active pane is set before collapsing: which duplicate tab
            // survives prefers the workspace's active task.
            if let id = ws.activePaneId, workspace.root.allPanes.contains(where: { $0.id == id }) {
                workspace.activePaneId = id
            } else {
                workspace.activePaneId = workspace.root.firstPane?.id
            }
            // One live tab per conversation. A state file written while
            // duplicates were possible can list N tabs on one agent
            // conversation; respawning each as `--resume` would put N
            // processes on the same transcript and mix their messages. Fold
            // them to the surviving tab and terminate the extra engines
            // before anything is wired to them.
            collapseDuplicateConversations(in: workspace)
            // Wire engines now that workspace is constructed (engines need
            // the workspace ref for cwd-sync callbacks). Probes and monitors
            // stay deferred until the tab is first revealed — see the wake-up
            // loop after the restore completes.
            for pane in workspace.root.allPanes {
                for session in pane.tabs {
                    wireSessionCallbacks(
                        engine: session.engine,
                        session: session,
                        workspace: workspace,
                        codexRolloutId: session.resumedConversationId,
                        activatesImmediately: false
                    )
                }
            }
            // Legacy rows have no birth name: freeze the name they were
            // already showing before anything can re-order them. Runs after
            // duplicate collapse so a fold cannot hand the survivor an ordinal.
            workspace.assignStableTitlesIfNeeded()
            workspaces.append(workspace)
        }
        // Fold duplicates that predate the open-time dedupe. A state.json from
        // an older build can hold two or three workspaces on one folder (every
        // "open folder" used to mint a fresh one), and the sidebar then shows
        // one project row per copy with the same name.
        let remap = mergeDuplicateWorkspaces()
        // A folder can be open again while its stashed archive still lingers
        // (close → reopen in the same state.json write window): fold it back
        // into the live workspace so the global list has one source.
        for workspace in workspaces { adoptClosedArchives(into: workspace) }
        // Pure view groups restore after duplicate workspaces were merged so
        // their ids can follow the surviving row; cleanup lives in memory and
        // does not rewrite state.json on its own.
        virtualWorkspaces = VirtualWorkspaceRules.restored(
            from: state.virtualWorkspaces,
            workspaces: workspaces,
            remap: remap
        )
        sidebarEntryOrder = VirtualWorkspaceRules.normalizedEntryOrder(
            state.sidebarFolderOrder,
            workspaces: workspaces,
            groups: virtualWorkspaces,
            remap: remap
        )
        // Task manual order survives relaunch; ids whose folder or task is
        // gone are dropped so the map never accumulates dead entries.
        if let savedTaskOrder = state.sidebarTaskOrder {
            let liveTaskIds = Dictionary(
                uniqueKeysWithValues: workspaces.map { ($0.id, Set($0.liveTaskRows.map(\.id))) }
            )
            var restored: [UUID: [UUID]] = [:]
            for (rawWorkspaceId, order) in savedTaskOrder {
                guard let workspaceId = UUID(uuidString: rawWorkspaceId),
                      let live = liveTaskIds[workspaceId]
                else { continue }
                let kept = order.filter { live.contains($0) }
                if !kept.isEmpty { restored[workspaceId] = kept }
            }
            sidebarTaskOrder = restored
        }
        // `detectedWorktree` is runtime-only, so a relaunch re-derives it:
        // one batched off-main probe for every restored plain workspace.
        // Worktrees removed while the app was closed self-heal here (the
        // folder stops answering the linked-worktree shape).
        detectWorktreesOnDisk(workspaces)
        let restoredActiveId = state.activeWorkspaceId.flatMap { remap[$0] ?? $0 }
        activeWorkspaceId = workspaces.contains(where: { $0.id == restoredActiveId })
            ? restoredActiveId
            : workspaces.first?.id
        // A relaunch starts with the active task's folder wearing the
        // selection, not with nothing selected until the first click.
        focusedFolderId = activeWorkspaceId
        sidebarMode = state.sidebarMode ?? .full
        rightSidebarMode = state.rightSidebarMode ?? .hidden
        rightSidebarContent = state.rightSidebarContent ?? .history
        sidebarWidth = state.sidebarWidth
            .map { SidebarView.clampWidth(CGFloat($0)) }
            ?? SidebarView.defaultWidth
        rightSidebarWidth = state.rightSidebarWidth
            .map { AgentOverviewSidebar.clampWidth(CGFloat($0)) }
            ?? AgentOverviewSidebar.fullWidth
        collapsedInfoSections = Set(state.collapsedInfoSections ?? [])
        // Sidebar view state (sort / dimension / filter / folded folders).
        // Unknown raw values from a newer build fall back to the defaults.
        if let saved = state.sidebarSortByDimension {
            for (rawDimension, sort) in saved {
                guard let dimension = SidebarViewDimension(rawValue: rawDimension),
                      let key = SidebarSortKey(rawValue: sort.key)
                else { continue }
                sidebarSortMemory[dimension] = SidebarSort(key: key, ascending: sort.ascending)
            }
        }
        if let raw = state.sidebarViewDimension,
           let dimension = SidebarViewDimension(rawValue: raw) {
            sidebarViewDimension = dimension
        }
        if let raw = state.sidebarFilter,
           let filter = SidebarTaskFilter(rawValue: raw) {
            sidebarFilter = filter
        }
        if let raw = state.sidebarSortKey,
           let key = SidebarSortKey(rawValue: raw) {
            sidebarSortKey = key
            sidebarSortAscending = state.sidebarSortAscending ?? key.defaultAscending
        } else if let remembered = sidebarSortMemory[sidebarViewDimension] {
            sidebarSortKey = remembered.key
            sidebarSortAscending = remembered.ascending
        }
        sidebarSortMemory[sidebarViewDimension] = sidebarSort
        if let collapsed = state.sidebarCollapsedFolderIds {
            let alive = Set(workspaces.map(\.id))
            sidebarCollapsedFolderIds = Set(collapsed).intersection(alive)
        } else {
            // No explicit fold state in this state file: a cold start opens
            // only the active folder. Other folders still get their rows in
            // the sidebar, but folded — their task trees (and the circuit
            // read work that goes with them) are not built at all.
            sidebarCollapsedFolderIds = Self.defaultCollapsedSidebarFolders(
                workspaces: workspaces,
                activeId: activeWorkspaceId
            )
        }
        // Wake each folder's active task now. The sidebar folder header paints
        // its branch / dirty badge from `activeSession?.gitStatus`, so that one
        // tab per folder cannot wait. Everything else (the other tabs in the
        // active folder included) wakes lazily: visible panes through the
        // engine's first-surface callback, hidden tabs when first activated.
        for workspace in workspaces {
            if let session = workspace.activeSession {
                activateSessionIfNeeded(session)
            }
        }
    }

    /// Cold-start fold set: every top-level folder except the one whose
    /// content is restored on screen (plus the worktree ancestors it hangs
    /// under). Kept as a pure helper so the default is testable.
    static func defaultCollapsedSidebarFolders(
        workspaces: [Workspace],
        activeId: UUID?
    ) -> Set<UUID> {
        let alive = Set(workspaces.map(\.id))
        let topLevel = workspaces.filter { workspace in
            guard let parent = workspace.worktreeParentId else { return true }
            return !alive.contains(parent)
        }
        guard !topLevel.isEmpty else { return [] }
        var open: Set<UUID> = []
        var cursor = activeId ?? topLevel.first?.id
        var steps = 0
        while let id = cursor, steps <= workspaces.count,
              let workspace = workspaces.first(where: { $0.id == id }),
              open.insert(id).inserted {
            cursor = workspace.worktreeParentId
            steps += 1
        }
        if open.isEmpty, let first = topLevel.first?.id {
            open.insert(first)
        }
        return Set(topLevel.map(\.id)).subtracting(open)
    }

    private func restorePane(_ persisted: PersistedPaneNode, fm: FileManager, sshRemoteHost: String? = nil) -> PaneNode? {
        switch persisted.kind {
        case .pane(let p):
            let pane = Pane(id: p.id)
            for tab in p.tabs {
                let agent = AgentTemplate.all.first { $0.id == tab.agentId } ?? .terminal
                let session = spawnSession(
                    template: agent,
                    initialCwd: resolvedSpawnCwd(tab.currentDirectoryPath),
                    sessionId: tab.id,
                    conversationId: tab.conversationId,
                    sshRemoteHost: sshRemoteHost
                )
                session.customTitle = tab.customTitle
                session.assignedTitle = tab.assignedTitle
                session.autoTitle = tab.autoTitle
                // Commands must never name a task. State files written by
                // builds that did keep the first command in `autoTitle` get it
                // dropped here. The old rule keyed this on "no conversation
                // id", which also threw away titles that came from a real
                // prompt on agents that never reported an id (a hook that
                // missed the launch, an agent with no id of its own) — those
                // tabs came back as bare "Terminal N" with their conversation
                // unreachable. `applyUserPrompt` is the only writer that sets a
                // prompt title today, so `hasMeaningfulActivity` is the honest
                // marker of "this build wrote it": nil means a legacy file,
                // whose `autoTitle` can only have come from a command.
                if session.conversationId == nil, tab.hasMeaningfulActivity == nil {
                    session.autoTitle = nil
                }
                session.parentId = tab.parentId
                // Unknown kinds (a raw string this build doesn't know) decode
                // to nil — the task keeps its place in the tree and simply
                // loses the 侧/审 badge.
                session.kind = tab.kind.flatMap(TaskKind.init(rawValue:))
                session.archivedAt = tab.archivedAt
                session.isPinned = tab.pinned ?? false
                // Pre-sort state files have no timestamps: the task keeps the
                // launch time, which is the only honest answer left.
                session.createdAt = tab.createdAt ?? session.createdAt
                session.lastActivityAt = tab.lastActivityAt ?? session.createdAt
                // A state file from before the 结束时间 column has no stamp;
                // the row then reads 最近活动 instead of inventing a time.
                session.lastTurnEndedAt = tab.lastTurnEndedAt
                // Pre-activity state files have no flag; a conversation id or
                // a custom name is evidence the task was used.
                // Old state has no flag: an agent conversation or a custom
                // name is evidence of real content; a bare shell is not.
                session.hasMeaningfulActivity = tab.hasMeaningfulActivity
                    ?? (tab.conversationId != nil || tab.customTitle != nil)
                // Unread results survive a relaunch — a result that landed just
                // before quitting is still unread; only reading clears it.
                session.unseenResultCount = tab.unseenResultCount ?? 0
                // The agent the row was showing when it was saved. A hand-typed
                // `claude` only ever lived in `transientAgent`, so without this
                // the task came back as an anonymous "Terminal N" with no icon
                // even though the tab itself survived. Display-only identity:
                // the shell tab is not running that agent, so it goes into
                // `restoredDisplayAgent` (not `transientAgent`, which marks a
                // live agent and inflated the menu-bar count after relaunch).
                // The tab still spawns as the shell `agentId` says.
                if let displayId = tab.displayAgentId,
                   let shown = AgentTemplate.all.first(where: { $0.id == displayId }) {
                    session.restoredDisplayAgent = shown
                    session.lastAgentId = shown.id
                    // The saved row displayed a model-backed agent (e.g. a
                    // shell tab that had upgraded to dsh-tui); re-derive the
                    // readout so it doesn't relaunch as a bare agent name.
                    session.refreshModelReadout()
                }
                // The OSC title the running program set — what named the
                // conversation in the sidebar. Runtime-only before this, so the
                // name vanished on every relaunch.
                session.terminalTitle = tab.terminalTitle
                // 「上次跑的是哪条命令」 — the only thing of the old screen that
                // can honestly survive, since the PTY is gone (see
                // `Persistence`'s header). Written for shell tasks only, and
                // stored verbatim so the bar can also put it back on the
                // prompt.
                if let text = tab.lastCommandText, !text.isEmpty {
                    session.restoredCommand = Session.RestoredCommand(
                        command: text,
                        exit: tab.lastCommandExit,
                        at: tab.lastCommandAt
                    )
                }
                pane.tabs.append(session)
            }
            pane.activeTabId = pane.tabs.contains(where: { $0.id == p.activeTabId })
                ? p.activeTabId
                : pane.tabs.first?.id
            return PaneNode(pane: pane)
        case .split(let orientation, let first, let second, let fraction):
            guard let firstChild = restorePane(first, fm: fm, sshRemoteHost: sshRemoteHost),
                  let secondChild = restorePane(second, fm: fm, sshRemoteHost: sshRemoteHost) else { return nil }
            return PaneNode(
                id: persisted.id,
                content: .split(
                    orientation: orientation,
                    first: firstChild,
                    second: secondChild,
                    fraction: fraction
                )
            )
        }
    }

    /// Spawns the engine + Session. Caller wires `onPwdChange` / `onFocus`
    /// after a workspace ref is available — `restore` builds sessions before
    /// the workspace exists, so callbacks can't capture it here.
    private func spawnSession(template: AgentTemplate, initialCwd: URL, sessionId: UUID = UUID(), conversationId: String? = nil, forceResume: Bool = false, initialPrompt: String? = nil, sshRemoteHost: String? = nil, rawLaunchCommand: String? = nil, customTitle: String? = nil, spawnInBackground: Bool = false) -> Session {
        let engine = engineFactory()
        // Before `engine.start` (and before any view mounts): the flag is
        // what lets the surface come up under a hidden mount (issue #59).
        engine.spawnsWhileHidden = spawnInBackground
        let extraOptions = optionsProvider(template.id)
        let persistsConversation = template.persistsConversation(extraOptions: extraOptions)
        // Resume gated by user setting — `resumeConversations` flips this off
        // when the user wants every agent tab to start fresh without
        // losing the persisted conversation id (it stays on disk so the
        // setting can be flipped back on later). Plain shells ignore the value
        // through `makeSessionConfig`, so we don't have to re-check here.
        // `forceResume` bypasses the gate: picking a session from the History
        // list is an explicit ask, not the automatic relaunch the setting
        // exists to switch off.
        var normalizedConversationId = persistsConversation
            ? template.normalizedConversationId(conversationId)
            : nil
        let resumeEnabled = forceResume || resumeProvider()
        var resumeId = resumeEnabled ? normalizedConversationId : nil
        // The template owns SSH composition (ygbx-cli-ssh wrapping, dropping the
        // local-only resume id, forcing a wrapped shell) — see
        // `makeSessionConfig(sshHost:)`.
        let sshHost = Self.normalizedSSHHost(sshRemoteHost)
        // A DSH TUI claims a conversation explicitly (see `DshResumePlanner`):
        // its `--continue` is a runtime lookup every tab of a launch resolves
        // to the same answer, which the CLI's mount ledger then refuses for all
        // but the first. Decide — and record — the claim before the launch, so
        // a tab either resumes its own conversation or quietly starts a new
        // one, never lands on "cannot resume session … mounted by another".
        // Remote tabs are skipped: the conversation lives on this machine, so
        // the launch drops the id anyway (M5.rrrr).
        var freshDshSession = false
        if template.launchesDshTui, sshHost == nil {
            let decision = dshLaunchDecision(
                persistedId: normalizedConversationId,
                cwd: initialCwd.path,
                resumeEnabled: resumeEnabled
            )
            if let note = DshResumePlanner.logDescription(decision) {
                NSLog("yguangbxiu-cli: dsh-tui %@", note)
            }
            switch decision {
            case .resume(let id):
                resumeId = id
            case .continueNewest:
                resumeId = nil
            case .fresh:
                resumeId = nil
                freshDshSession = true
            }
        }
        // Grok accepts a caller-assigned UUID for a fresh session. Generate it
        // before launch and persist the same value immediately, eliminating
        // the hook/file-discovery race every other agent has to solve. When
        // resume is disabled, an existing saved id deliberately gets replaced
        // with a new one so this launch starts fresh.
        let newSessionId: String?
        if persistsConversation, resumeId == nil, template.preallocatesConversationId {
            let id = UUID().uuidString
            normalizedConversationId = id
            newSessionId = id
        } else {
            newSessionId = nil
        }
        var config = template.makeSessionConfig(
            extraOptions: extraOptions,
            resumeId: resumeId,
            newSessionId: newSessionId,
            initialPrompt: initialPrompt,
            sshHost: sshHost,
            dshFreshSession: freshDshSession,
            rawLaunchCommand: rawLaunchCommand
        )
        config.workingDirectory = initialCwd.path
        // A Claude-Code-based custom agent with an env block hands `claude`
        // its endpoint / key via a per-agent Claude settings file (written by
        // `refreshClaudeCustomSettings`); `ygbxEnvironment` routes this
        // session's YGBX_CLI_HOOKS_PATH there.
        let claudeCustomId = template.baseAgentId == AgentTemplate.claudeCodeID && !template.extraEnv.isEmpty
            ? template.id : nil
        config.environment.merge(
            YgbxShellIntegration.ygbxEnvironment(for: sessionId, claudeCustomSettingsAgentId: claudeCustomId)
        ) { _, new in new }
        // Snapshot the actual launch command before starting the engine so
        // the sidebar can show concrete model + effort flags when the agent
        // command/options name them.
        let launchCommandForReadout = config.environment["YGBX_CLI_AGENT"]
            ?? rawLaunchCommand
            ?? template.initialCommand
        engine.start(config: config)
        let session = Session(
            id: sessionId,
            engine: engine,
            currentDirectory: initialCwd,
            agent: template,
            customTitle: customTitle,
            conversationId: normalizedConversationId
        )
        // Concrete model + thinking level: explicit flags on the launch
        // command win; dsh-tui carries no such flags — it keeps the choice in
        // `~/.dsh-tui/{model,effort}.json`, so read that for a dsh task.
        // Both sources are runtime-only and re-derived here on restore.
        session.refreshModelReadout(launchCommand: launchCommandForReadout)
        // Mirror the drops `makeSessionConfig` applies downstream, so the
        // field records what actually reached the command line: an SSH host
        // never carries the LOCAL resume id (M5.rrrr), a non-empty initial
        // prompt suppresses the resume fragment (M5.hh), and a template
        // without a resume strategy never emits one at all.
        let promptSuppressesResume = !(initialPrompt?.isEmpty ?? true)
        session.resumedConversationId = (sshHost == nil && !promptSuppressesResume && template.supportsResume)
            ? resumeId : nil
        // A resumed conversation or a launch with a prompt is already real
        // content; a bare fresh tab is not (a meaningful command will flip it).
        session.hasMeaningfulActivity = forceResume || !(initialPrompt?.isEmpty ?? true)
        session.spawnsInBackground = spawnInBackground
        if let sshHost {
            session.sshWorkspaceHost = sshHost
            // Optimistic: the remote shim's `running` marker confirms once
            // the connection + rc replay settle; until then the tab already
            // reads as "agent starting", matching the local launch feel.
            if !template.isShell {
                session.activityState = .running
                session.syncRunningStamp()
            }
        }
        return session
    }

    /// Trimmed, non-empty SSH destination or nil. Single gate for every
    /// entry point (create sheet, persistence restore, spawn) so a
    /// whitespace-only host can never mark a workspace remote. Same
    /// blank-collapses-to-nil rule as titles — one rule, one place.
    static func normalizedSSHHost(_ raw: String?) -> String? {
        raw.flatMap(normalizedTitle)
    }

    // MARK: - DSH session claims

    /// Where dsh-tui's mount ledger lives. Injectable so a test (or a future
    /// relocated `~/.dsh-tui`) never rewrites the real one — the repair path
    /// below is the only ygbx code that writes that file.
    private let dshMountLedger: URL

    /// What this app run has already handed out to dsh-tui tabs (`DshResumePlanner`).
    /// One per run, so the second tab of a restore sees the first one's claim
    /// instead of racing it into "mounted by another TUI terminal".
    @ObservationIgnored private var dshClaims = DshResumePlanner.Claims()

    /// Repairs the mount ledger, then decides how this tab may claim a
    /// conversation. Records the claim as a side effect.
    ///
    /// The repair runs FIRST: a record whose pid was recycled (macOS hands the
    /// dead TUI's pid to an unrelated process) reads as a live owner and would
    /// make the occupancy test refuse a session nobody is holding.
    private func dshLaunchDecision(
        persistedId: String?,
        cwd: String,
        resumeEnabled: Bool
    ) -> DshResumePlanner.Decision {
        DshMountLedger.repairProvablyStaleOwners(at: dshMountLedger)
        return DshResumePlanner.plan(
            persistedId: persistedId,
            cwd: cwd,
            resumeEnabled: resumeEnabled,
            isOccupied: { DshMountLedger.liveOwner(ofSession: $0, at: dshMountLedger) },
            claims: &dshClaims
        )
    }

    /// `codexRolloutId` is the id of the rollout file this session ALREADY
    /// has on disk, nil when none exists yet — it steers the Codex usage
    /// monitor's file resolution. Spawn-path callers pass
    /// `session.resumedConversationId` (the post-gate value `spawnSession`
    /// put on the command line — re-deriving `resumeProvider() ?
    /// conversationId : nil` would miss a forced History-list resume);
    /// `rewire` (a live tab moved in from elsewhere) passes
    /// `session.conversationId` instead, because a live Codex tab's rollout
    /// predates the monitor snapshot taken when it is wired again and would
    /// otherwise be excluded as another session's file (the id is reliable
    /// there: the monitor it had before the move backfilled it while the tab
    /// ran).
    /// `activatesImmediately` is false only on the restore path: callbacks are
    /// wired now, but the per-session probes (foreground activity, git
    /// watch/status, environment, Codex/Kiro monitors) wait until the task is
    /// actually revealed (`activateSessionIfNeeded`). A session that is
    /// already dormant stays dormant across a rewire (e.g. the duplicate-merge
    /// pass during restore), so nothing wakes a task the user never opened.
    private func wireSessionCallbacks(engine: any TerminalEngine, session: Session, workspace: Workspace, codexRolloutId: String?, activatesImmediately: Bool = true) {
        // The probe can identify an agent from the foreground process (alias /
        // symlink / absolute path — names a wrapper can't cover). That is a
        // persisted field, so the store has to hear about it.
        session.onPersistableChange = { [weak self] in self?.scheduleSave() }
        // The precise "this task is now on screen" edge for restored tabs:
        // `createSurfaceIfReady` has just spawned the shell / Metal surface.
        engine.onSurfaceCreated = { [weak self, weak session] in
            guard let self, let session else { return }
            self.activateSessionIfNeeded(session)
        }
        // Paste-time upload routing. Deliberately `sshWorkspaceHost` (spawn
        // pinned), NOT `remoteHost`: the latter is the status-bar display
        // signal with a marker→command-finished lifecycle that a remote
        // shell's own OSC 133;D can clear mid-connection.
        engine.pasteUploadHostProvider = { [weak session] in session?.sshWorkspaceHost }
        // File paths printed by an SSH shell live on the remote machine. Keep
        // ordinary web links openable, but prevent Cmd+Click from treating a
        // remote absolute path as a coincidentally-existing local file.
        engine.isRemoteSessionProvider = { [weak session] in
            session?.sshWorkspaceHost != nil || session?.remoteHost != nil
        }
        engine.onPwdChange = { [weak self, weak session, weak workspace] pwd in
            guard let session else { return }
            let url = URL(fileURLWithPath: pwd)
            // Compare against the URL's normalized path (what actually gets
            // stored) — not raw `pwd` — so a shell that reports a trailing-slash
            // cwd doesn't read as a change every prompt and defeat the gate below.
            let path = url.path
            let cwdChanged = session.currentDirectory.path != path
            if cwdChanged {
                session.currentDirectory = url
            }
            var workspaceCwdChanged = false
            if let workspace, workspace.activeSession?.id == session.id, workspace.workingDirectory.path != path {
                workspace.workingDirectory = url
                workspaceCwdChanged = true
            }
            // Git status AND the watcher hub refresh on EVERY prompt, even an
            // unchanged cwd — neither is safe to gate on cwdChanged:
            //  • refreshGitStatus: an external editor can change the working
            //    tree's uncommitted-file count without touching .git, which the
            //    watcher's fs source never sees; this per-prompt fetch (which
            //    result-dedups) is the only catch.
            //  • updateGitWatch: its per-prompt re-probe is what finally
            //    attaches a watcher when a repo is created in place
            //    (`git init` / `clone .`) with no cd. Gating it would strand
            //    that case (issue #29 review). Unchanged-cwd prompts inside a
            //    repo cost two dictionary hits, no filesystem walk.
            self?.updateGitWatch(for: session)
            self?.refreshGitStatus(for: session)
            // Environment + persistence DO only move with the cwd. venv / node
            // changes are pushed by the separate `_ygbx_env_status` precmd IPC
            // (which updates shellEnvironment → refreshEnvironment), and the only
            // state this closure persists is the two cwd fields — so on an
            // unchanged cwd both refreshEnvironment and scheduleSave are redundant.
            if cwdChanged {
                self?.refreshEnvironment(for: session)
            }
            if cwdChanged || workspaceCwdChanged {
                self?.scheduleSave()
            }
        }
        engine.onTitleChange = { [weak self, weak session] title in
            guard let session else { return }
            if session.consumeShellControlTitle(title) { return }
            // A `ygbx-command:*` title is the preexec-reported command line,
            // not a visible title. Checked first: it's by far the most frequent
            // marker (one per command). Riding this stream rather than the
            // socket is what guarantees it lands before the OSC 133;D result it
            // labels — see `CommandMarker`.
            if let command = CommandMarker.parseTitle(title) {
                session.lastCommandText = command
                // Book the replay candidate at preexec, not at OSC 133;D:
                // the command HAS run by now, whether it finishes normally,
                // gets Ctrl-C'd, or keeps running. Waiting for `D` lost fast
                // commands whenever `onUserInput` cleared `lastCommandText`
                // first, and lost replayed commands whose `eval` skipped C/D.
                session.lastExecutedCommand = command
                // ZLE stopped reading keys the moment the line was submitted;
                // a replay triggered now would land in the cooked tty window.
                // `shellCommandRunning` tells the replay widget's own marker
                // apart from a user-typed preexec (bash/fish have no `133;D`
                // to close a replay boundary).
                session.noteShellCommandStarted(fromReplayWidget: session.isReplayWidgetRunning)
                // The shell's preexec fired: a command just started. Light the
                // row on this keystroke instead of waiting up to 1.5s for the
                // CPU probe's next tick. The probe still owns the "working vs
                // quiet" decision inside long-lived commands — a TUI at its
                // input box goes quiet again on a later sample. Hook-backed
                // agents don't read `foregroundBusy`, so a `claude` launch
                // flashing it is harmless.
                if session.displayAgent.isShell, session.effectiveRemoteHost == nil {
                    session.shellCommandActive = true
                    session.resetForegroundServing()
                    if !session.foregroundBusy {
                        session.foregroundBusy = true
                        session.syncRunningStamp()
                    }
                }
                return
            }
            // A `ygbx-remote-login:*` title is an ssh-destination marker, not
            // a visible title — record the host and stop before it reaches
            // `terminalTitle`. Cleared ONLY by the wrapper's logout marker
            // below: OSC 133;D is not "ssh exited" (a remote shell's own
            // integration emits it per remote command, through the wire).
            if let host = RemoteLoginMarker.parseTitle(title) {
                session.remoteHost = host
                // The local preexec reported `ssh host`, but OSC 133 results
                // arriving after this marker belong to commands inside the
                // remote shell. Drop the local command label rather than pair
                // it with an unrelated remote exit code.
                session.lastCommandText = nil
                session.lastExecutedCommand = nil
                return
            }
            if RemoteLoginMarker.isLogoutTitle(title) {
                session.remoteHost = nil
                return
            }
            // Any `ygbx-agent:*` title is a status marker, never a visible
            // title — consume it (applying the agent state when it resolves to
            // a known agent) and stop before it reaches `terminalTitle`.
            if AgentStatusMarker.isMarkerTitle(title) {
                if let marker = AgentStatusMarker.parseTitle(title) {
                    self?.applyAgentStatusMarker(
                        agent: marker.agent,
                        event: marker.event,
                        session: session
                    )
                }
                return
            }
            // A path-shaped SET_TITLE is noise: libghostty synthesises one
            // from OSC 7, and the wrapper re-emits the cwd each prompt — both
            // are things `Session.title` already renders. Keep only what the
            // cwd can't say (`ssh`'s `user@host:dir`, a TUI's filename).
            let next = normalizedTitle(title).flatMap {
                ($0.hasPrefix("/") || $0.hasPrefix("~")) ? nil : $0
            }
            session.applyTerminalTitle(next)
            // The tab's name is what makes it recognizable after a relaunch;
            // without this the title only ever lived in memory (`scheduleSave`
            // is debounced, so a per-prompt title change costs one write).
            self?.scheduleSave()
        }
        engine.onFocus = { [weak self, weak session, weak workspace] in
            guard let self, let session, let workspace else { return }
            // The terminal surface regains first responder when a SwiftUI
            // popover (e.g. the Git branch picker) dismisses or the window
            // becomes key again. That is focus bookkeeping, not "leave the
            // Git / Files tab" — keep the center overlay mounted.
            self.activateTab(session, in: workspace, dismissesFilesOverlay: false)
        }
        engine.onCommandFinished = { [weak self, weak session] exit, duration in
            guard let session else { return }
            // OSC 133;D: the shell is back at its prompt, so the command is
            // over regardless of what the last CPU sample said. Clear the
            // activity flag immediately — without this, a short command
            // lingers as 运行中 until the next probe tick notices the shell
            // owns the foreground again. The probe will also converge here
            // on its own (readWorking → .quiet), but one tick is a visible
            // beat of stale state. Safe on remote tabs: they don't read this
            // flag, and a remote shell's own D must not clear a local agent.
            session.shellCommandActive = false
            session.clearReplayBoundaryOwnership()
            session.resetForegroundServing()
            if session.foregroundBusy {
                session.foregroundBusy = false
                session.syncRunningStamp()
            }
            // An agent promoted out of a plain shell (hook upgrade or
            // foreground sniff) that returned to the prompt without an
            // `ended` event — killed, alias-shadowed wrapper, hook-less TUI —
            // must fall back to `.terminal`. Leaving `agent` non-shell kept
            // the tab in the menu-bar count (and the agents panel) forever.
            session.revertPromotedAgentToShell()
            // A remote agent surfaced via an OSC marker (transientAgent) emits
            // no `ended` marker when the ssh drops abnormally (network loss,
            // killed connection), so command-finished stays its safety net.
            // Safe even though a REMOTE shell integration's 133;D also lands
            // here: while a remote agent runs it owns the remote foreground,
            // so no remote prompt (hence no D) can fire mid-agent.
            // `remoteHost` is different — it must survive remote-command D's
            // for the whole connection, so it's cleared by the wrapper's
            // logout marker in onTitleChange, NOT here.
            if session.transientAgent != nil {
                session.transientAgent = nil
                session.restoredDisplayAgent = nil
                session.activityState = .idle
                session.syncRunningStamp()
            } else if session.restoredDisplayAgent != nil {
                session.restoredDisplayAgent = nil
            }
            // Codex blocks the shell while it runs, so this firing means Codex
            // exited (or any other command finished) — drop the usage gauge and
            // stop watching the now-static rollout. Reliable even on an abnormal
            // codex exit where the `ended` hook never fires, since the shell
            // always returns to the prompt. stop() is unconditional (a true
            // no-op for sessions that never started a watcher) so it also frees
            // the fd when codex exited before its first `token_count` — e.g. an
            // auth failure or `codex --help`, where `codexUsage` stayed nil.
            if session.codexUsage != nil { session.codexUsage = nil }
            self?.codexUsageMonitor.stop(sessionId: session.id)
            // Kiro has returned control to the shell too, so its full ACP
            // trace is now static and can be removed after the id was saved.
            self?.kiroConversationMonitor.stop(sessionId: session.id, removeRecord: true)
            session.lastCommandExit = exit
            session.lastCommandDuration = duration
            // Inspector snapshot — taken here (completion), NOT cleared on
            // input like the pair above. Exit-less results (a shell that
            // omits the 133;D field) are skipped, matching the old
            // `lastCommandExit != nil` display gate.
            if let exit {
                // `lastCommandText` is cleared on the next keystroke, which
                // can race ahead of this async libghostty callback for a fast
                // command; fall back to the preexec-booked line so the
                // inspector / persisted 「上次」 never loses its text.
                session.lastCompletedCommand = .init(
                    text: session.lastCommandText ?? session.lastExecutedCommand,
                    exit: exit,
                    duration: duration,
                    finishedAt: Date()
                )
                if exit == 0 {
                    session.celebrateDone()
                } else {
                    session.clearDoneCelebration()
                }
                // 原型 07「▶ 运行」: write the exit code + duration back to the
                // saved command that was launched, so its editor shows the
                // last run in place.
                if let runId = session.consumePendingSavedRun(
                    matching: session.lastCompletedCommand?.text ?? session.lastCommandText
                ) {
                    let completed = session.lastCompletedCommand
                    SavedCommandStore.shared.noteRun(
                        id: runId,
                        command: completed?.text ?? session.lastCommandText ?? "",
                        exitCode: exit,
                        duration: duration,
                        at: completed?.finishedAt ?? Date()
                    )
                }
            }
            // A non-zero exit on a backgrounded tab is worth a nudge;
            // AppDelegate gates on visibility + the notifications setting.
            if let exit, exit != 0 { self?.onSessionAlert(session.id, .failure) }
            // A finished command may have changed the working tree (commit /
            // git add / file edits) or installed a venv / dropped an .nvmrc.
            // Refresh so the bar doesn't lie.
            self?.refreshGitStatus(for: session)
            self?.refreshEnvironment(for: session)
            session.lastActivityAt = Date()
            // A finished command never names the task — `pwd`, `ls` and even
            // `npm test` are what the shell ran, not what the task is about.
            // Names come from the agent conversation's first prompt (below,
            // via `applyUserPrompt`); a shell-only task keeps its stable birth
            // name ("Terminal N") until the user renames it by hand.
            // Navigation / printing commands leave nothing to resume: only a
            // command that did real work marks the task for the archive.
            if CommandMeaningfulness.isMeaningful(session.lastCommandText) {
                self?.markMeaningfulActivity(session)
            }
            self?.scheduleSave()
        }
        // OSC 7501 Program Status — a public protocol dsh-tui emits by default
        // (no env var), also Gradle / Tuist / opentui. `blocked` is the "waiting
        // on you" state (ABCD question / approval / auth) the byte stream can't
        // infer. It outranks the private 21337 declaration but never a hook:
        // only shell tabs with no remote host read declarations. The byte stream
        // is untrusted, so ProgramStatusMarker yields only a bounded phase plus
        // a sanitized one-line hint — never arbitrary text as a state.
        engine.onProgramStatus = { [weak self, weak session] update in
            // `usesHookLifecycle` rather than `isShell`: a bare custom agent
            // (dsh-tui) has no hooks, so its OSC declarations are the only
            // liveness signal it will ever send.
            guard let session,
                  session.displayAgent.isShell || !session.usesHookLifecycle,
                  session.effectiveRemoteHost == nil
            else { return }
            let before = session.displayActivityState
            session.programStatusPhase = update.phase
            session.programStatusMessage = update.message
            // A turn-end declaration stamps the same green ✓ / red mark a hook
            // `.done` does; the next working/idle report clears it, matching
            // the hook path's "report about the turn, not liveness" semantics.
            switch update.phase {
            case .some(.done), .some(.error):
                let ended = Date()
                session.lastTurnCompletedAt = ended
                session.lastTurnEndedAt = ended
                // A TUI that declares its own turn end is reporting a result
                // exactly like a hook `done` is — same booking, same badge.
                session.celebrateDone()
                self?.noteTurnResultReady(for: session)
            case .some(.working):
                session.lastTurnCompletedAt = nil
                session.clearDoneCelebration()
            default:
                break
            }
            session.syncRunningStamp()
            let after = session.displayActivityState
            // A fresh "needs your input" state deserves the same nudge a hook's
            // attention gets — on the transition only, not on every OSC repeat.
            if case .attention = after,
               before != .attention,
               case .blocked = update.phase
            {
                // Carry the program's own hint ("等待回答：…") so the banner
                // and inbox can say what's being waited on, not just that
                // something is. Nil detail keeps every other attention path
                // (hook/CPU) byte-for-byte identical.
                self?.onSessionAlert(session.id, .attention(detail: session.programStatusMessage))
            }
            session.lastActivityAt = Date()
        }
        // OSC 21337 tab-status (dsh-tui with DSH_TUI_TAB_STATUS=1). A direct
        // declaration from the program beats CPU observation but never beats a
        // hook: only shell tabs with no remote host read this, so a hook-backed
        // agent (Claude/Codex) and a remote session keep their own truth. The
        // byte stream is untrusted, so TabStatusMarker only ever yields a
        // bounded known value — never arbitrary text into the UI.
        engine.onTabStatus = { [weak self, weak session] update in
            guard let session,
                  session.displayAgent.isShell || !session.usesHookLifecycle,
                  session.effectiveRemoteHost == nil
            else { return }
            let before = session.displayActivityState
            session.tabStatusPhase = update.phase
            session.syncRunningStamp()
            let after = session.displayActivityState
            // A new "waiting on you" phase is worth the same nudge a hook's
            // attention gets — but only on the transition, not on every OSC
            // repeat (dsh-tui re-emits on each phase change, still guard).
            if case .attention = after,
               before != .attention,
               update.phase == .waiting
            {
                self?.onSessionAlert(session.id, .attention(detail: nil))
            }
            session.lastActivityAt = Date()
        }
        // Observation layer: PTY output is a direct, CLI-agnostic "it's working"
        // signal — no hook, no agent update. Lights the row on the output edge
        // so streaming text reads 运行中 immediately; the CPU probe still owns
        // quiet fall-back. `notePTYOutput` guards out hooks / remote / 21337.
        engine.onPTYOutput = { [weak session] in
            session?.notePTYOutput()
        }
        engine.onUserInput = { [weak session] in
            // A keystroke is the user driving this tab: the run it starts is a
            // turn, so its end may stamp 结束时间 (see `syncRunningStamp`). Noted
            // before the command-dot guard below, which only cares about an
            // earlier failure.
            guard let session else { return }
            session.noteUserInput()
            // The user is driving this tab now: the 「上次命令」 bar belongs to
            // the previous run, and leaving it up would read as current state.
            session.dismissRestoredCommand()
            // libghostty exposes no command-START, so a keystroke (the first
            // character of the next command) is when we clear a stale
            // command-failure dot — covers any command, agent or manual.
            guard session.lastCommandExit != nil else { return }
            session.lastCommandExit = nil
            session.lastCommandDuration = nil
            // Do not let a failed/missing command hook pair the next OSC 133
            // result with stale text from the previous command. Its preexec
            // report will repopulate this before the new result arrives.
            session.lastCommandText = nil
        }
        engine.onProcessExitedCleanly = { [weak self, weak session, weak workspace] in
            guard let self, let session, let workspace else { return }
            self.closeTab(session, in: workspace)
        }
        engine.onDesktopNotification = { [weak self, weak session] title, body in
            guard let self, let session else { return }
            self.onSessionAlert(session.id, .programNotification(title: title, body: body))
        }
        engine.onLinkHover = { [weak session] url in
            session?.hoveredLinkURL = url
        }
        engine.onSelectionPoint = { [weak session] point in
            guard let session, session.selectionAnchor != point else { return }
            session.selectionAnchor = point
        }
        engine.onSearchStart = { [weak session] needle in
            guard let session else { return }
            session.searchActive = true
            session.searchNeedle = needle
            session.searchTotal = 0
            session.searchSelected = -1
        }
        engine.onSearchEnd = { [weak session] in
            guard let session else { return }
            session.searchActive = false
            session.searchNeedle = ""
            session.searchTotal = 0
            session.searchSelected = -1
        }
        engine.onSearchTotal = { [weak session] total in
            guard let session, session.searchTotal != total else { return }
            session.searchTotal = total
        }
        engine.onSearchSelected = { [weak session] selected in
            guard let session, session.searchSelected != selected else { return }
            session.searchSelected = selected
        }
        if !activatesImmediately || session.pendingActivation != nil {
            // Restored (or still-dormant) session: remember the rollout id the
            // monitors need and wake on first reveal.
            session.pendingActivation = Session.PendingActivation(codexRolloutId: codexRolloutId)
            return
        }
        session.pendingActivation = nil
        activateSession(session, codexRolloutId: codexRolloutId)
    }

    /// Runs the deferred per-session setup the first time a restored task is
    /// revealed (surface created, tab activated, folder switched to, …).
    /// Idempotent: an already-activated session carries no pending marker.
    private func activateSessionIfNeeded(_ session: Session) {
        guard let pending = session.pendingActivation else { return }
        session.pendingActivation = nil
        activateSession(session, codexRolloutId: pending.codexRolloutId)
    }

    /// The per-session probes that used to run for every restored tab inside
    /// `wireSessionCallbacks`. Split out so restore can defer them until the
    /// task is actually on screen.
    private func activateSession(_ session: Session, codexRolloutId: String?) {
        let trace = PerfTrace.signposter?.beginInterval("activate")
        let perfSpan = PerfTracer.begin("activate")
        defer {
            PerfTracer.end(perfSpan)
            if let trace { PerfTrace.signposter?.endInterval("activate", trace) }
        }
        // Started once per live session rather than at spawn time: this is the
        // single point every topology funnels through (fresh tab, restore,
        // rewire between workspaces), and the probe is idempotent. It only
        // matters for shell tabs whose program posts no hooks (dsh-tui) — see
        // `Session.displayActivityState`.
        session.startForegroundActivityProbe()
        // Initial refresh — without these, the status bar stays empty until
        // the user `cd`s or runs a command. Both fetchers silently hide
        // results for non-applicable cwds, so the calls are harmless.
        updateGitWatch(for: session)
        refreshGitStatus(for: session)
        refreshEnvironment(for: session)
        startCodexUsageIfNeeded(
            for: session,
            resumingConversationId: codexRolloutId
        )
        startKiroConversationIfNeeded(for: session)
    }

    private func applyAgentStatusMarker(agent: AgentTemplate, event: HookEvent, session: Session) {
        // Same rule as `hookSession`: once the store is tearing down, an
        // agent's `ended` marker is a teardown echo, not a liveness change.
        // Applied, it reverted the tab to `.terminal` and the next save
        // persisted a plain terminal — one of the ways a ⌘Q turned an agent
        // task into an anonymous "Terminal N".
        guard !isTerminated else { return }
        let agentBefore = session.agent.id
        if event == .ended {
            if session.transientAgent?.id == agent.id || session.transientAgent?.baseAgentId == agent.id {
                // Remote agent done — inbox completion before clearing, so
                // displayAgent still resolves to the remote agent.
                onSessionAlert(session.id, .completed)
                session.transientAgent = nil
                session.refreshModelReadout()
            }
            if session.agent.id == agent.id || session.agent.baseAgentId == agent.id {
                session.agent = session.promotionRestoreTemplate ?? .terminal
                session.refreshModelReadout()
            }
            session.restoredDisplayAgent = nil
            session.clearPromotionTracking()
        } else if session.agent.isShell {
            session.transientAgent = agent
            session.lastAgentId = agent.id
            session.restoredDisplayAgent = nil
            // Marker-driven upgrade outside `spawnSession` — same readout
            // derivation the hook path gets.
            session.refreshModelReadout()
        }

        // `done` is a report about the turn, not a liveness change: stamp it
        // so the row can show 已完成, and clear it the moment a new turn runs.
        if event == .done {
            let ended = Date()
            session.lastTurnCompletedAt = ended
            // The same instant is the row's 结束时间. Stamped here as well as
            // in `syncRunningStamp` because a `.done` can land on a tab that
            // was already idle — that path never crosses the transition.
            session.lastTurnEndedAt = ended
            session.celebrateDone()
            noteTurnResultReady(for: session)
        } else if event.activityState == .running {
            session.lastTurnCompletedAt = nil
            session.clearDoneCelebration()
        }
        if session.activityState != event.activityState {
            session.activityState = event.activityState
            session.syncRunningStamp()
            if event.activityState == .attention { onSessionAlert(session.id, .attention(detail: nil)) }
        }
        // Lifecycle markers update recency, but they do not prove that the
        // user ever submitted a prompt. An untouched agent session can emit
        // `running`/`done` during startup, so leave meaningful-activity to a
        // user prompt, a tool call, an explicit resume, or real shell work.
        if event != .ended {
            session.lastActivityAt = Date()
            scheduleSave()
        }
        if session.agent.id != agentBefore { scheduleSave() }
    }

    private func refreshGitStatus(for session: Session) {
        gitStatusCoordinator.refreshGitStatus(for: session)
    }

    /// Keeps a workspace's stored worktree branch in step with git's live
    /// answer. A tab inside a worktree (or a folder detected as one) reports
    /// its checked-out branch via `gitStatus`; copying it onto the workspace
    /// means `git switch` inside the worktree updates the sidebar tooltip,
    /// dock title and persisted state without waiting for a hover probe.
    func syncWorktreeBranch(for session: Session, status: GitStatus) {
        guard let repoRoot = status.repoRoot, !repoRoot.isEmpty,
              let branch = status.branch, !branch.isEmpty,
              let workspace = location(ofSessionId: session.id)?.workspace
        else { return }
        // Memoized spelling (`canonicalPathCached`) — this runs on the main
        // thread inside the git status callback, so repeat resolutions of the
        // same root / workspace path must not hit the filesystem again.
        let root = canonicalPathCached(URL(fileURLWithPath: repoRoot))
        if workspace.worktreeParentId != nil {
            if canonicalPathCached(workspace.diskPath) == root,
               workspace.worktreeBranch != branch {
                workspace.worktreeBranch = branch
                scheduleSave()
            }
        } else if let detected = workspace.detectedWorktree,
                  canonicalPathCached(detected.root) == root,
                  detected.branch != branch {
            workspace.detectedWorktree = WorktreeDiskProbe.LinkedWorktree(
                root: detected.root, mainRepo: detected.mainRepo, branch: branch
            )
        }
    }

    /// Fetches per-file `+/−` counts for the file tree's current root and
    /// pushes them into the model. Forwarded to `GitStatusCoordinator`.
    func refreshFileTreeGitDiff() {
        gitStatusCoordinator.refreshFileTreeGitDiff()
    }

    /// Diff pill's click-time refresh. Forwarded to `GitStatusCoordinator`.
    func applyDiffSnapshot(_ diff: GitDiffSnapshot, for session: Session, cwdPath: String) {
        gitStatusCoordinator.applyDiffSnapshot(diff, for: session, cwdPath: cwdPath)
    }

    /// Starts (or re-points) the Codex usage watcher for a Codex session.
    /// No-op for every other agent. Called on session wire-up (covers a tab
    /// launched as Codex or restored as one) and on the `running` lifecycle
    /// event (covers a manually-typed `codex`, and a relaunch that opens a
    /// fresh rollout file). `start` is idempotent for an unchanged resolution.
    private func startCodexUsageIfNeeded(
        for session: Session,
        resumingConversationId: String? = nil
    ) {
        let key = session.displayAgent.rosterId
        guard key == AgentTemplate.codex.id else { return }
        // Resolve CODEX_HOME from the session's live shell env (a Dock-launched
        // ygbx doesn't inherit it; the codex child does). The monitor snapshots
        // existing rollouts on this first call to tell this session's own file
        // apart from a prior/concurrent run's.
        let root = CodexUsageMonitor.sessionsRoot(shellEnv: session.shellEnvironment)
        codexUsageMonitor.start(
            sessionId: session.id,
            cwd: session.currentDirectory,
            sessionsRoot: root,
            resumingConversationId: resumingConversationId,
            conversationUpdate: { [weak self, weak session] id in
                guard let self, let session else { return }
                self.applyConversationId(conversationId: id, sessionId: session.id)
            },
            turnUpdate: { [weak session] turn in
                session?.applyCodexTurn(turn)
            }
        ) { [weak session] usage in
            guard let session, session.codexUsage != usage else { return }
            session.codexUsage = usage
        }
    }

    // MARK: - Git watcher hub (forwarded to GitStatusCoordinator)

    /// (Re)subscribes a session to the shared watcher for its cwd's gitdir.
    private func updateGitWatch(for session: Session) {
        gitStatusCoordinator.updateGitWatch(for: session)
    }

    /// Test-only probe: the shared-watcher invariants (one watcher per
    /// gitdir, subscriber counting) have no UI-observable surface.
    var gitWatchHubStats: (watchers: Int, subscriptions: Int) {
        gitStatusCoordinator.gitWatchHubStats
    }

    /// Test-only probe for the number of actual status fetch batches (after
    /// both the shared-repo fan-in and fetcher's same-lane coalescing).
    var gitStatusDispatchCount: Int { gitStatusCoordinator.gitStatusDispatchCount }

    /// Test-only probe for the two freshness lanes touched by a click-time
    /// diff snapshot. The session lane must advance; the shared lane must not.
    func gitStatusLaneTokens(for session: Session) -> (session: Int, shared: Int?) {
        gitStatusCoordinator.gitStatusLaneTokens(for: session)
    }

    /// Close-site teardown: drops the session's subscription, and the shared
    /// watcher with it when this was the last subscriber.
    private func removeGitWatch(sessionId: UUID) {
        gitStatusCoordinator.removeGitWatch(sessionId: sessionId)
    }

    /// Every monitor a live session holds, torn down in one place — the
    /// close paths used to hand-copy this block, and a missed line leaked
    /// kqueue fds with no UI surface. `keepForTransfer` is the cross-window
    /// surrender variant: the destination store re-wires the session, so
    /// the engine stays alive and agent records survive.
    private func teardownSessionMonitors(_ session: Session, keepForTransfer: Bool = false) {
        removeGitWatch(sessionId: session.id)
        codexUsageMonitor.stop(sessionId: session.id)
        kiroConversationMonitor.stop(sessionId: session.id, removeRecord: !keepForTransfer)
        if !keepForTransfer { session.engine.terminate() }
    }

    private func refreshEnvironment(for session: Session) {
        let pid = session.engine.foregroundPid
        let env: ProjectEnvironment
        if session.shellEnvironment.isEmpty {
            env = EnvironmentDetector.detect(cwd: session.currentDirectory, pid: pid)
        } else {
            env = EnvironmentDetector.extract(
                shellEnv: session.shellEnvironment,
                cwd: session.currentDirectory,
                allowProjectFallback: false
            )
        }
        guard session.environment != env else { return }
        session.environment = env
    }

    /// Debounced persistence of the whole snapshot — every mutation site
    /// funnels here. Delegates to `PersistenceController` (S-5 阶段 3), which
    /// owns the debounce task, the snapshot builder and the flush path.
    func scheduleSave() {
        persistenceController.scheduleSave()
    }

    /// Test probe: the debounce task armed by `scheduleSave()`.
    var pendingSave: Task<Void, Never>? { persistenceController.pendingSave }

    /// Value captured for `PersistenceController.snapshot()`. Reads only
    /// main-actor state; building `PersistedState` from it happens in
    /// `PersistenceController.makeSnapshot(from:)`.
    var persistenceSnapshotSource: PersistenceSnapshotSource {
        PersistenceSnapshotSource(
            workspaces: workspaces,
            activeWorkspaceId: activeWorkspaceId,
            sidebarMode: sidebarMode,
            rightSidebarMode: rightSidebarMode,
            rightSidebarContent: rightSidebarContent,
            sidebarWidth: sidebarWidth,
            rightSidebarWidth: rightSidebarWidth,
            collapsedInfoSections: collapsedInfoSections,
            sidebarSort: sidebarSort,
            sidebarSortMemory: sidebarSortMemory,
            sidebarViewDimension: sidebarViewDimension,
            sidebarFilter: sidebarFilter,
            sidebarCollapsedFolderIds: sidebarCollapsedFolderIds,
            closedArchives: closedWorkspaceArchives,
            virtualWorkspaces: virtualWorkspaces,
            sidebarEntryOrder: sidebarEntryOrder,
            sidebarTaskOrder: sidebarTaskOrder
        )
    }

    /// Counts + live terminal pids for one performance-monitor sampling tick.
    /// Runs on the main actor every 2 s, so it walks `liveTaskRows` directly:
    /// no pinned re-ordering / filter passes of `taskRows` and no title
    /// dictionary — attribution labels are resolved only for terminals that
    /// actually have a live pid.
    func perfWorkloadContext() -> PerfWorkloadContext {
        var context = PerfWorkloadContext()
        for workspace in workspaces {
            context.folders += 1
            for row in workspace.liveTaskRows {
                let session = row.session
                context.tasks += 1
                if session.activityState == .running { context.runningTasks += 1 }
                guard let pid = session.engine.foregroundPid, pid > 0 else { continue }
                context.liveTerminals += 1
                context.sessions.append(PerfSessionRef(
                    title: TaskTitles.displayName(for: session),
                    agentId: session.agent.id,
                    foregroundPid: pid
                ))
            }
        }
        return context
    }

    private func startKiroConversationIfNeeded(for session: Session) {
        let key = session.displayAgent.rosterId
        guard key == AgentTemplate.kiro.id else { return }
        let path = YgbxShellIntegration.kiroACPRecordPath(for: session.id)
        kiroConversationMonitor.start(sessionId: session.id, path: path) { [weak self, weak session] id in
            guard let self, let session else { return }
            self.applyConversationId(conversationId: id, sessionId: session.id)
        }
    }
}
