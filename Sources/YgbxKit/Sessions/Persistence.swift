import Foundation
import os
import YgbxHookKit

/// On-disk shape of `WorkspaceStore`. Just the metadata — engine state
/// (scrollback, in-flight processes) can't survive PTY exit, so a restored
/// workspace re-spawns a fresh `LibghosttyEngine` per leaf and lands it in
/// the saved cwd via `TerminalSessionConfig.workingDirectory`.
struct PersistedState: Codable, Equatable {
    var workspaces: [PersistedWorkspace]
    var activeWorkspaceId: UUID?
    var sidebarMode: SidebarMode?
    var rightSidebarMode: SidebarMode?
    /// Retired: the left sidebar used to swap its list for the file tree.
    /// Files live in the center column's Files / Git view now, and old files'
    /// `sidebarContent` key is ignored on decode (Codable drops unknown keys).
    /// Optional so state.json files written before the History pane existed
    /// still decode (nil → `.agents`).
    var rightSidebarContent: RightSidebarContent?
    /// Optional so pre-resizable-sidebar state files decode (nil → the
    /// design width). Clamped on restore, not trusted from disk.
    var sidebarWidth: Double?
    /// Optional so pre-resizable-right-panel state files decode (nil → the
    /// design width). Clamped on restore, not trusted from disk.
    var rightSidebarWidth: Double?
    /// Session Info's collapsed section titles. Optional so state files
    /// written before the inspector existed decode (nil → nothing collapsed);
    /// stored sorted so the saved file is byte-stable across saves.
    var collapsedInfoSections: [String]?
    /// Sidebar view state — sort, dimension, filter and folded folders. Raw
    /// strings (not typed enums) so a value written by a newer build degrades
    /// to the default instead of failing the whole state decode. Omitted while
    /// at the default so a state file untouched by these controls keeps the
    /// exact bytes older builds wrote.
    var sidebarSortKey: String?
    var sidebarSortAscending: Bool?
    /// Each sidebar dimension (项目 / 会话) remembers its own sort pair;
    /// only entries differing from the default 最近结束 ↓ are written.
    var sidebarSortByDimension: [String: PersistedSidebarSort]?
    var sidebarViewDimension: String?
    var sidebarFilter: String?
    /// Folded project rows in the sidebar, sorted by uuid string for a
    /// byte-stable file; ids of folders that no longer exist are dropped on
    /// restore.
    var sidebarCollapsedFolderIds: [UUID]?
    /// Archived tasks whose folder was closed. They stay in the window's
    /// global 已归档 fold and can reopen the folder on restore; without this
    /// the archive vanished with the workspace. Optional so pre-fold state
    /// files decode.
    var closedArchives: [ClosedWorkspaceArchive]? = nil
    /// Pure sidebar group containers. Optional + omitted while empty so a
    /// state file from before virtual workspaces — or one where the feature
    /// was never used — decodes and writes exactly as it did before.
    var virtualWorkspaces: [PersistedVirtualWorkspace]? = nil
    /// Shared manual order for top-level folders and virtual workspaces.
    /// Written only while `virtualWorkspaces` is non-nil, so a state without
    /// virtual workspaces keeps its older bytes.
    var sidebarFolderOrder: [UUID]? = nil
    /// Manual drag order for tasks, keyed by workspace UUID string. Omitted
    /// while empty so state files untouched by task drags stay byte-identical.
    var sidebarTaskOrder: [String: [UUID]]? = nil
}

/// On-disk shape of one virtual workspace. `color` and `collapsed` are
/// optional + raw so unknown / malformed values degrade to `.violet` / true
/// instead of failing the whole `state.json` decode.
struct PersistedVirtualWorkspace: Codable, Equatable {
    var id: UUID
    var name: String
    var color: String?
    var collapsed: Bool?
    var workspaceIds: [UUID]
    var pinned: Bool?
    var createdAt: Date?

    init(
        id: UUID,
        name: String,
        color: String?,
        collapsed: Bool?,
        workspaceIds: [UUID],
        pinned: Bool? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.collapsed = collapsed
        self.workspaceIds = workspaceIds
        self.pinned = pinned
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, color, collapsed, workspaceIds, pinned, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color)
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed)
        workspaceIds = (try c.decodeIfPresent([UUID].self, forKey: .workspaceIds)) ?? []
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
    }
}

struct PersistedSidebarSort: Codable, Equatable {
    var key: String
    var ascending: Bool
}

/// One closed folder's archived tasks, kept after the workspace row is gone.
/// `workingDirectoryPath` is canonical, so reopening the same folder adopts
/// these records back into the new workspace.
struct ClosedWorkspaceArchive: Codable, Equatable, Identifiable {
    var id: UUID
    var workingDirectoryPath: String
    var rootPath: String?
    var customTitle: String?
    var sshRemoteHost: String?
    var isPinned: Bool?
    var tasks: [ArchivedTask]

    /// What the 已归档 row shows as the folder name.
    var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        let last = (workingDirectoryPath as NSString).lastPathComponent
        return last.isEmpty ? workingDirectoryPath : last
    }
}

/// Root of the multi-window `state.json`. Each `PersistedWindow` is one
/// ygbx window's `WorkspaceStore`; array order is window restore order.
struct PersistedApp: Codable, Equatable {
    var windows: [PersistedWindow]
}

struct PersistedWindow: Codable, Equatable {
    var id: UUID
    var state: PersistedState
}

struct PersistedWorkspace: Codable, Equatable {
    var id: UUID
    var workingDirectoryPath: String
    var root: PersistedPaneNode
    var activePaneId: UUID?
    var customTitle: String?
    /// nil = top-level workspace; non-nil = this is a git worktree whose
    /// source workspace persisted with this id. Decoded with
    /// `decodeIfPresent` so pre-worktree `state.json` files still load.
    var worktreeParentId: UUID?
    var worktreeBranch: String?
    /// Disk root captured at worktree-create time. Separate from
    /// `workingDirectoryPath` so the latter can drift with OSC 7 cwd
    /// reports without breaking close/reconcile path lookups.
    var worktreePath: String?
    /// SSH destination of an SSH workspace. Decoded as optional so state
    /// files written before the field restore as plain local workspaces.
    var sshRemoteHost: String?
    /// The workspace's tag. Exactly one of `tagPreset` (a `WorkspaceColorTag`
    /// raw value) and `tagCustomHex` is set, which keeps "the user picked this
    /// themselves" in the file rather than re-deriving it by comparing colours.
    /// Flat optionals rather than a nested object so a hand-edited or truncated
    /// `state.json` degrades one field at a time instead of failing the restore.
    var tagPreset: String?
    var tagCustomHex: String?
    var tagName: String?
    /// Sidebar 置顶 marker. Written only while true, so a project that was
    /// never pinned keeps writing the same bytes it did before the field
    /// existed, and a pre-pin state.json decodes as unpinned.
    var pinned: Bool?
    /// When the project was opened. Optional so state files written before
    /// the sort menu existed still decode (nil → restore falls back to now).
    var createdAt: Date?
    /// Tasks archived out of this workspace's pages: PTY gone, conversation
    /// kept. Optional so state.json files written before the task tree
    /// existed still decode (nil → nothing archived), and omitted from the
    /// file while empty so an untouched workspace writes the same bytes as
    /// before.
    var archivedTasks: [ArchivedTask]?
    /// The folder the project was opened at. Absent whenever it equals
    /// `workingDirectoryPath` (the common case) and absent in every file a
    /// pre-dedupe build wrote, in which case the restore falls back to the
    /// working directory.
    var rootPath: String?

    @MainActor
    init(_ ws: Workspace) {
        self.id = ws.id
        self.workingDirectoryPath = ws.workingDirectory.path
        self.root = PersistedPaneNode(ws.root)
        self.activePaneId = ws.activePaneId
        self.customTitle = ws.customTitle
        self.worktreeParentId = ws.worktreeParentId
        self.worktreeBranch = ws.worktreeBranch
        self.worktreePath = ws.worktreePath?.path
        self.sshRemoteHost = ws.sshRemoteHost
        self.tagPreset = ws.tag?.color.preset?.rawValue
        self.tagCustomHex = ws.tag?.color.customHex
        self.tagName = ws.tag?.name
        self.pinned = ws.isPinned ? true : nil
        self.createdAt = ws.createdAt
        self.archivedTasks = ws.archivedTasks.isEmpty ? nil : ws.archivedTasks
        // Omitted while it matches the working directory: that is the shape
        // every pre-dedupe state.json has, and writing a second identical path
        // would be noise in a file users occasionally read by hand.
        self.rootPath = ws.rootDirectory.standardizedFileURL.path == ws.workingDirectory.standardizedFileURL.path
            ? nil
            : ws.rootDirectory.path
    }

    init(id: UUID, workingDirectoryPath: String, root: PersistedPaneNode, activePaneId: UUID? = nil, customTitle: String? = nil, worktreeParentId: UUID? = nil, worktreeBranch: String? = nil, worktreePath: String? = nil, sshRemoteHost: String? = nil, tagPreset: String? = nil, tagCustomHex: String? = nil, tagName: String? = nil, pinned: Bool? = nil, createdAt: Date? = nil, archivedTasks: [ArchivedTask]? = nil, rootPath: String? = nil) {
        self.id = id
        self.workingDirectoryPath = workingDirectoryPath
        self.root = root
        self.activePaneId = activePaneId
        self.customTitle = customTitle
        self.worktreeParentId = worktreeParentId
        self.worktreeBranch = worktreeBranch
        self.worktreePath = worktreePath
        self.sshRemoteHost = sshRemoteHost
        self.tagPreset = tagPreset
        self.tagCustomHex = tagCustomHex
        self.tagName = tagName
        self.pinned = pinned
        self.createdAt = createdAt
        self.archivedTasks = archivedTasks
        self.rootPath = rootPath
    }

    private enum CodingKeys: String, CodingKey {
        case id, workingDirectoryPath, root, activePaneId, customTitle
        case worktreeParentId, worktreeBranch, worktreePath, sshRemoteHost, tagPreset, tagCustomHex, tagName
        case archivedTasks, rootPath, pinned, createdAt
        // Legacy keys
        case tabs, activeTabId
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(workingDirectoryPath, forKey: .workingDirectoryPath)
        try c.encode(root, forKey: .root)
        try c.encodeIfPresent(activePaneId, forKey: .activePaneId)
        try c.encodeIfPresent(customTitle, forKey: .customTitle)
        try c.encodeIfPresent(worktreeParentId, forKey: .worktreeParentId)
        try c.encodeIfPresent(worktreeBranch, forKey: .worktreeBranch)
        try c.encodeIfPresent(worktreePath, forKey: .worktreePath)
        try c.encodeIfPresent(sshRemoteHost, forKey: .sshRemoteHost)
        try c.encodeIfPresent(tagPreset, forKey: .tagPreset)
        try c.encodeIfPresent(tagCustomHex, forKey: .tagCustomHex)
        try c.encodeIfPresent(tagName, forKey: .tagName)
        try c.encodeIfPresent(pinned, forKey: .pinned)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(archivedTasks, forKey: .archivedTasks)
        try c.encodeIfPresent(rootPath, forKey: .rootPath)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        workingDirectoryPath = try c.decode(String.self, forKey: .workingDirectoryPath)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        worktreeParentId = try c.decodeIfPresent(UUID.self, forKey: .worktreeParentId)
        worktreeBranch = try c.decodeIfPresent(String.self, forKey: .worktreeBranch)
        worktreePath = try c.decodeIfPresent(String.self, forKey: .worktreePath)
        sshRemoteHost = try c.decodeIfPresent(String.self, forKey: .sshRemoteHost)
        tagPreset = try c.decodeIfPresent(String.self, forKey: .tagPreset)
        tagCustomHex = try c.decodeIfPresent(String.self, forKey: .tagCustomHex)
        tagName = try c.decodeIfPresent(String.self, forKey: .tagName)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        archivedTasks = try c.decodeIfPresent([ArchivedTask].self, forKey: .archivedTasks)
        rootPath = try c.decodeIfPresent(String.self, forKey: .rootPath)
        if let root = try c.decodeIfPresent(PersistedPaneNode.self, forKey: .root) {
            self.root = root
            self.activePaneId = try c.decodeIfPresent(UUID.self, forKey: .activePaneId)
        } else {
            // Legacy schema: flat `tabs: [PersistedTab]`. Wrap into a single Pane.
            let legacy = try c.decode([PersistedTab].self, forKey: .tabs)
            let activeTabId = try c.decodeIfPresent(UUID.self, forKey: .activeTabId)
            let pane = PersistedPane(
                id: UUID(),
                tabs: legacy,
                activeTabId: activeTabId
            )
            self.root = PersistedPaneNode(id: pane.id, kind: .pane(pane))
            self.activePaneId = pane.id
        }
    }
}

struct PersistedPaneNode: Codable, Equatable {
    var id: UUID
    var kind: PersistedPaneKind
}

indirect enum PersistedPaneKind: Equatable {
    case pane(PersistedPane)
    case split(orientation: SplitOrientation, first: PersistedPaneNode, second: PersistedPaneNode, fraction: Double)
}

extension PersistedPaneNode {
    @MainActor
    init(_ node: PaneNode) {
        self.id = node.id
        switch node.content {
        case .pane(let pane):
            self.kind = .pane(PersistedPane(pane))
        case .split(let orientation, let first, let second, let fraction):
            self.kind = .split(
                orientation: orientation,
                first: PersistedPaneNode(first),
                second: PersistedPaneNode(second),
                fraction: fraction
            )
        }
    }
}

extension PersistedPaneKind: Codable {
    private enum CodingKeys: String, CodingKey { case pane, split }

    private struct SplitPayload: Codable, Equatable {
        var orientation: SplitOrientation
        var first: PersistedPaneNode
        var second: PersistedPaneNode
        var fraction: Double
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let p):
            try c.encode(p, forKey: .pane)
        case .split(let orient, let first, let second, let fraction):
            try c.encode(
                SplitPayload(orientation: orient, first: first, second: second, fraction: fraction),
                forKey: .split
            )
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let pane = try c.decodeIfPresent(PersistedPane.self, forKey: .pane) {
            self = .pane(pane)
        } else if let payload = try c.decodeIfPresent(SplitPayload.self, forKey: .split) {
            self = .split(
                orientation: payload.orientation,
                first: payload.first,
                second: payload.second,
                fraction: payload.fraction
            )
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .pane, in: c,
                debugDescription: "PersistedPaneKind requires either pane or split"
            )
        }
    }
}

struct PersistedPane: Codable, Equatable {
    var id: UUID
    var tabs: [PersistedTab]
    var activeTabId: UUID?

    @MainActor
    init(_ pane: Pane) {
        self.id = pane.id
        self.tabs = pane.tabs.map(PersistedTab.init)
        self.activeTabId = pane.activeTabId
    }

    init(id: UUID, tabs: [PersistedTab], activeTabId: UUID? = nil) {
        self.id = id
        self.tabs = tabs
        self.activeTabId = activeTabId
    }
}

struct PersistedTab: Codable, Equatable {
    var id: UUID
    var agentId: String
    var currentDirectoryPath: String
    var customTitle: String?
    /// Stable birth name ("Terminal 3"). Optional so older state files decode;
    /// restore mints one from the names they were already showing.
    var assignedTitle: String?
    /// First-prompt title; optional so older state files decode. A user rename
    /// still lives in `customTitle` and outranks it.
    var autoTitle: String?
    /// Optional — only Claude reports it today. Decoded with
    /// `decodeIfPresent` so state.json files written by pre-resume ygbx
    /// versions still load.
    var conversationId: String?
    /// The main task this tab was split out of. Absent on every tab a
    /// pre-task-tree build wrote, and absent on main tasks, so it stays a
    /// plain optional (no migration, no default).
    var parentId: UUID?
    /// `TaskKind` raw value ("side" / "review"). A string rather than the
    /// enum so an unknown kind written by a newer build degrades to "no
    /// badge" instead of failing the decode and dropping the workspace.
    var kind: String?
    /// Archive timestamp. A tab restored with this set was archived but never
    /// pruned from disk — it restores into `Workspace.archivedTasks`, not
    /// into a pane.
    var archivedAt: Date?
    /// 置顶 marker for the task row. Optional, written only while true, so a
    /// state.json from before pinning decodes as unpinned.
    var pinned: Bool?
    /// Task timestamps for 创建顺序 / 最近结束. Optional so pre-sort state
    /// files decode; restore falls back to the launch time.
    var createdAt: Date?
    var lastActivityAt: Date?
    /// When the last turn ended — what the row's tail column shows and what
    /// 最近结束 sorts by. Optional so a state.json written before this column
    /// existed decodes (the row falls back to 最近活动); persisted because a
    /// relaunch must not reset every row to "no end yet".
    var lastTurnEndedAt: Date?
    /// True once the task produced meaningful content (non-navigation
    /// command / agent turn / rename / resumed conversation). Absent = empty;
    /// the archive skips those tasks.
    var hasMeaningfulActivity: Bool?
    /// Turns that finished while the task was off screen, i.e. results the user
    /// has not looked at yet. Optional and written only while non-zero, so a
    /// state.json from before the unread guide decodes as "nothing unread".
    /// Restoring it is intentional: a result that landed just before a relaunch
    /// is still unread — a relaunch is not a read.
    var unseenResultCount: Int?
    /// The agent the row was SHOWING when the tab was saved, written only when
    /// it differs from `agentId`. A hand-typed `claude` in a plain terminal
    /// lives in `transientAgent`, which is deliberately runtime-only — so a
    /// relaunch turned that task back into an anonymous "Terminal N" with no
    /// icon. Restoring it as `restoredDisplayAgent` (display-only) keeps the
    /// identity without changing how the tab spawns, and without counting the
    /// idle shell as a live agent.
    var displayAgentId: String?
    /// The OSC title the running program set (Claude names the tab after the
    /// conversation). Runtime-only until now, which is why the conversation's
    /// name vanished on relaunch even though the tab itself survived.
    var terminalTitle: String?
    /// Last completed command, verbatim — the line the restored pane shows as
    /// 「上次」 and what its 填入 button types back in. Absent for agent tasks
    /// (their screen belongs to `conversationId` + `--resume`) and for a shell
    /// that never finished a command. Optional so pre-restore state files
    /// decode as "nothing".
    ///
    /// 明文，原样保存：这一行存在的意义就是重启后能重跑，脱敏会让它变成
    /// `export TOKEN=***` 这种跑错的命令。`state.json` 本来就是明文文件，
    /// 不再为它加一层改写/开关。
    var lastCommandText: String?
    var lastCommandExit: Int?
    var lastCommandAt: Date?

    @MainActor
    init(_ session: Session) {
        self.id = session.id
        self.agentId = session.agent.id
        self.currentDirectoryPath = session.currentDirectory.path
        self.customTitle = session.customTitle
        self.assignedTitle = session.assignedTitle
        self.autoTitle = session.autoTitle
        self.conversationId = session.conversationId
        self.parentId = session.parentId
        self.kind = session.kind?.rawValue
        self.archivedAt = session.archivedAt
        self.pinned = session.isPinned ? true : nil
        self.createdAt = session.createdAt
        self.lastActivityAt = session.lastActivityAt
        self.lastTurnEndedAt = session.lastTurnEndedAt
        self.hasMeaningfulActivity = session.hasMeaningfulActivity ? true : nil
        self.unseenResultCount = session.unseenResultCount > 0 ? session.unseenResultCount : nil
        // `transientAgent` is already cleared by the time most saves happen
        // (the agent exited), so fall back to the last id the tab ever had:
        // the row then keeps its icon and name instead of reading "Terminal N".
        if session.displayAgent.id != session.agent.id {
            self.displayAgentId = session.displayAgent.id
        } else if let last = session.lastAgentId, last != session.agent.id {
            self.displayAgentId = last
        } else {
            self.displayAgentId = nil
        }
        self.terminalTitle = session.terminalTitle
        // 上次命令 —— 只对纯 shell 任务。agent 任务的画面属于
        // `conversationId` + `--resume`，把 `claude` / `dsh-tui --continue`
        // 存成「上次命令」只是在 resumed UI 旁边重复噪音。
        //
        // 原样落盘：这一行唯一的用途就是重启后填回终端重跑，任何改写都会
        // 让重跑跑出别的命令（`state.json` 一直是明文文件）。
        self.lastCommandText = nil
        self.lastCommandExit = nil
        self.lastCommandAt = nil
        if session.agent.isShell {
            if let done = session.lastCompletedCommand,
               let text = done.text?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                self.lastCommandText = text
                self.lastCommandExit = done.exit
                self.lastCommandAt = done.finishedAt
            } else if let restored = session.restoredCommand, !restored.command.isEmpty {
                // 本进程还没有跑完任何命令（刚重启），把上一次进程留下的记录
                // 原样写回去。不这么做，重启后的第一次保存就会把它写成空，
                // 下次启动再没有东西可显示、可重跑。
                self.lastCommandText = restored.command
                self.lastCommandExit = restored.exit
                self.lastCommandAt = restored.at
            }
        }
    }

    init(
        id: UUID,
        agentId: String,
        currentDirectoryPath: String,
        customTitle: String? = nil,
        assignedTitle: String? = nil,
        autoTitle: String? = nil,
        conversationId: String? = nil,
        parentId: UUID? = nil,
        kind: String? = nil,
        archivedAt: Date? = nil,
        pinned: Bool? = nil,
        createdAt: Date? = nil,
        lastActivityAt: Date? = nil,
        lastTurnEndedAt: Date? = nil,
        hasMeaningfulActivity: Bool? = nil,
        unseenResultCount: Int? = nil,
        displayAgentId: String? = nil,
        terminalTitle: String? = nil,
        lastCommandText: String? = nil,
        lastCommandExit: Int? = nil,
        lastCommandAt: Date? = nil
    ) {
        self.id = id
        self.agentId = agentId
        self.currentDirectoryPath = currentDirectoryPath
        self.customTitle = customTitle
        self.assignedTitle = assignedTitle
        self.autoTitle = autoTitle
        self.conversationId = conversationId
        self.parentId = parentId
        self.kind = kind
        self.archivedAt = archivedAt
        self.pinned = pinned
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.lastTurnEndedAt = lastTurnEndedAt
        self.hasMeaningfulActivity = hasMeaningfulActivity
        self.unseenResultCount = unseenResultCount
        self.displayAgentId = displayAgentId
        self.terminalTitle = terminalTitle
        self.lastCommandText = lastCommandText
        self.lastCommandExit = lastCommandExit
        self.lastCommandAt = lastCommandAt
    }
}

@MainActor
protocol Persistence {
    func load() -> PersistedState?
    func save(_ state: PersistedState)
    /// Blocks until every queued save has reached disk. Default: nothing is
    /// queued (in-memory test doubles).
    func flush()
}

extension Persistence {
    func flush() {}
}

/// Immutable snapshot of what one save writes, handed to the IO queue.
private struct PersistenceWriteRequest: @unchecked Sendable {
    let windows: [PersistedWindow]
    let removedWindowIds: Set<UUID>
}

/// Hand-off from the persistence IO queue back to the main actor: the merged
/// window list of the most recent completed write (this process's windows
/// plus other processes' slots kept on disk).
private final class PersistenceMergedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [PersistedWindow]?

    func store(_ windows: [PersistedWindow]) {
        lock.lock()
        pending = windows
        lock.unlock()
    }

    func take() -> [PersistedWindow]? {
        lock.lock()
        defer { lock.unlock() }
        let value = pending
        pending = nil
        return value
    }
}

/// Owns the single `state.json` for the whole app. Holds every window's
/// `PersistedState` in memory (ordered) and writes the file synchronously
/// on each change. `WorkspaceStore`s never touch this directly — each gets
/// a `WindowPersistence` scoped to its own `windowId`.
@MainActor
final class AppPersistence {
    /// The real `state.json`. Tests inject a temp path via `init(fileURL:)`.
    /// Resolved once: it used to run `createDirectory` on every access
    /// (P3), and the default argument of `init(fileURL:)` asked for it on
    /// each construction.
    static let defaultFileURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = support.appendingPathComponent(YgbxHookKit.supportDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }()

    private let fileURL: URL
    private var windows: [PersistedWindow]
    /// Serial queue owning every disk read / write of state.json (P1-2):
    /// encoding, the cross-process merge read, backup rotation and the
    /// atomic write all run here instead of on the main thread.
    private let ioQueue = DispatchQueue(label: "ygbx.persistence.state", qos: .utility)
    private let mergedBox = PersistenceMergedBox()

    init(fileURL: URL = AppPersistence.defaultFileURL) {
        let trace = PerfTrace.signposter?.beginInterval("decode")
        let perfSpan = PerfTracer.begin("decode")
        defer { PerfTracer.end(perfSpan) }
        self.fileURL = fileURL
        windows = Self.loadFromDisk(from: fileURL)
        if let trace {
            PerfTrace.signposter?.endInterval("decode", trace, "windows=\(self.windows.count)")
        }
    }

    /// Window ids in restore order — `AppDelegate` rebuilds one window each.
    var windowIds: [UUID] {
        adoptPendingMerged()
        return windows.map(\.id)
    }

    func state(for id: UUID) -> PersistedState? {
        adoptPendingMerged()
        return windows.first { $0.id == id }?.state
    }

    /// Upserts a window's state — a new id appends (so a `⌘⇧N` window
    /// restores last) — and writes the file. The write is synchronous:
    /// `WorkspaceStore.scheduleSave` already debounces upstream, and a
    /// closing window must reach disk before the process can exit.
    func setWindow(_ id: UUID, state: PersistedState) {
        adoptPendingMerged()
        if let idx = windows.firstIndex(where: { $0.id == id }) {
            windows[idx].state = state
        } else {
            windows.append(PersistedWindow(id: id, state: state))
        }
        writeToDisk()
    }

    func removeWindow(_ id: UUID) {
        adoptPendingMerged()
        windows.removeAll { $0.id == id }
        removedWindowIds.insert(id)
        writeToDisk()
    }

    /// Blocks until every queued save has reached disk, then adopts windows
    /// merged in from another process. Called on quit / window close so a
    /// closing window's state reaches disk before the process can exit.
    func flush() {
        // Bounded wait: a hung disk (or a huge state.json) must not freeze
        // quit / window close forever. The write keeps running on `ioQueue`;
        // if it does finish after the timeout, its merged result is simply
        // adopted on the next access.
        let group = DispatchGroup()
        ioQueue.async(group: group) {}
        if group.wait(timeout: .now() + Self.flushTimeout) == .timedOut {
            NSLog("ygbx.persistence: flush timed out after %.1fs — exiting without waiting further",
                  Self.flushTimeout)
        }
        adoptPendingMerged()
    }

    /// Upper bound on how long a quit / close may wait for the last write.
    nonisolated static let flushTimeout: TimeInterval = 2.0

    /// Picks up windows another copy of the app added on disk, merged in by
    /// the most recent completed write.
    private func adoptPendingMerged() {
        guard let merged = mergedBox.take() else { return }
        let mine = Set(windows.map(\.id))
        for window in merged where !mine.contains(window.id) && !removedWindowIds.contains(window.id) {
            windows.append(window)
        }
    }

    /// Windows this process closed on purpose. `writeToDisk` merges whatever
    /// another copy of the app left on disk back in; without this set a window
    /// closed here would be resurrected by the next save.
    private var removedWindowIds: Set<UUID> = []

    /// Read-modify-write: two copies of the app can point at one support
    /// directory (the `/Applications` bundle and `dist`, or a `swift run`
    /// binary), and each holds only the windows it loaded at launch. Writing
    /// the in-memory array verbatim erased every window the other process had
    /// added since — the "my other window's folders and tasks vanished" case.
    /// Merging keeps this process authoritative for its own slots while
    /// preserving the ones it never knew about.
    private func writeToDisk() {
        let request = PersistenceWriteRequest(
            windows: windows,
            removedWindowIds: removedWindowIds
        )
        let fileURL = self.fileURL
        let box = mergedBox
        ioQueue.async {
            let merged = Self.performWrite(request, to: fileURL)
            if let merged { box.store(merged) }
        }
    }

    /// The disk half of a save — pure value in, value out, run off-main on
    /// `ioQueue`. Returns the merged window list (this process's windows
    /// followed by other processes' slots that were kept) so the main actor
    /// can adopt them, or nil when nothing could be encoded or written.
    private nonisolated static func performWrite(
        _ request: PersistenceWriteRequest,
        to fileURL: URL
    ) -> [PersistedWindow]? {
        let perfSpan = PerfTracer.begin("state.save")
        defer { PerfTracer.end(perfSpan) }
        var merged = request.windows
        let mine = Set(merged.map(\.id))
        // Read + decode the file ONCE: the same snapshot feeds both the
        // cross-process merge and the backup rotation. It used to be read and
        // decoded twice per save (write merge, then rotateBackup's validation).
        var existingData: Data?
        var existingIsValid = false
        if let onDiskData = try? Data(contentsOf: fileURL) {
            existingData = onDiskData
            if let onDisk = decodeWindows(onDiskData) {
                existingIsValid = true
                merged.append(contentsOf: onDisk.filter {
                    !mine.contains($0.id) && !request.removedWindowIds.contains($0.id)
                })
            }
        }
        let encoder = JSONEncoder()
        // Sorted keys keep the payload byte-stable for the equality gate
        // below; pretty printing only cost time and bytes on every save.
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(PersistedApp(windows: merged)) else { return nil }
        // A debounced save can fire with no observable change (frame ticks,
        // same-value notifications). The encoder is deterministic, so an
        // identical payload would only churn the backup and rewrite the file.
        if existingIsValid, existingData == data { return merged }
        rotateBackup(existingData: existingData, existingIsValid: existingIsValid, fileURL: fileURL)
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return nil
        }
        return merged
    }

    /// Keeps the previous `state.json` as `state.json.bak` before it is
    /// replaced. The write path is whole-file, so without this a single bad
    /// load (or a decode regression) turns the user's last good state into
    /// the file that gets overwritten on the very next save — which is how a
    /// relaunch can lose every workspace at once with nothing left to recover
    /// from.
    ///
    /// The file is validated on every rotation rather than trusted because it
    /// was ours a moment ago: a second copy of the app, a sync client or a
    /// crash can all replace it between two saves, and rotating garbage would
    /// trade a good backup for a bad one. `writeToDisk` already read and
    /// decoded the file for the merge, so it hands that snapshot in instead of
    /// paying the read + decode a second time.
    private nonisolated static func rotateBackup(
        existingData: Data?,
        existingIsValid: Bool,
        fileURL: URL
    ) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }
        guard let existingData, existingIsValid else {
            quarantineUnreadableFile(at: fileURL)
            return
        }
        let backup = backupURL(for: fileURL)
        try? fm.removeItem(at: backup)
        try? existingData.write(to: backup, options: .atomic)
    }

    /// `state.json` → `state.json.bak`, in the same directory (a rename inside
    /// one volume is atomic and the file is what the recovery path looks for).
    nonisolated static func backupURL(for fileURL: URL) -> URL {
        fileURL.appendingPathExtension("bak")
    }

    /// Moves an unreadable `state.json` aside instead of letting the next save
    /// overwrite it. Timestamped so repeated launches can never clobber the
    /// evidence of an earlier failure.
    nonisolated static func quarantineUnreadableFile(at fileURL: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        var target = fileURL.appendingPathExtension("corrupt-\(stamp)")
        var attempt = 2
        while fm.fileExists(atPath: target.path) {
            target = fileURL.appendingPathExtension("corrupt-\(stamp)-\(attempt)")
            attempt += 1
        }
        try? fm.moveItem(at: fileURL, to: target)
    }

    /// Reads `state.json`, accepting both the current `{windows:[…]}` shape
    /// and the legacy bare `PersistedState` (pre-multi-window) — a legacy
    /// file migrates to one window. An unreadable file is quarantined and the
    /// sibling `state.json.bak` (the last state that was written successfully)
    /// is tried before giving up, so a single corrupt write is recoverable.
    nonisolated static func loadFromDisk(from url: URL) -> [PersistedWindow] {
        if let data = try? Data(contentsOf: url) {
            if let windows = decodeWindows(data) {
                return windows
            }
            // Unreadable: move it aside so the next save can't overwrite the
            // only copy, then fall through to the backup.
            quarantineUnreadableFile(at: url)
        }
        let backup = backupURL(for: url)
        guard let data = try? Data(contentsOf: backup),
              let windows = decodeWindows(data)
        else { return [] }
        // Promote the copy we recovered from. Without this every launch reads
        // `.bak` (the next save finds no `state.json` to rotate and starts the
        // cycle over), so a single bad write stays load-bearing forever.
        try? data.write(to: url, options: .atomic)
        return windows
    }

    /// Id given to the single window of a pre-multi-window `state.json`. A
    /// constant rather than a fresh `UUID()` per decode: `writeToDisk` re-reads
    /// the file to merge the windows another copy of the app added, so a new id
    /// on every decode would look like a second window and be written back —
    /// the next launch would restore the same state twice.
    nonisolated static let legacyWindowId = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    /// Both accepted on-disk shapes, or nil when neither parses. Shared by the
    /// load path and the backup-rotation guard so "decodes" has one meaning.
    nonisolated static func decodeWindows(_ data: Data) -> [PersistedWindow]? {
        let decoder = JSONDecoder()
        if let app = try? decoder.decode(PersistedApp.self, from: data) {
            return app.windows
        }
        if let legacy = try? decoder.decode(PersistedState.self, from: data) {
            return [PersistedWindow(id: legacyWindowId, state: legacy)]
        }
        return nil
    }
}

/// A `Persistence` scoped to one window's slice of the shared `state.json`.
/// `WorkspaceStore` uses it like any `Persistence` and never knows it's one
/// window among several.
@MainActor
final class WindowPersistence: Persistence {
    let windowId: UUID
    let app: AppPersistence

    init(windowId: UUID, app: AppPersistence) {
        self.windowId = windowId
        self.app = app
    }

    func load() -> PersistedState? { app.state(for: windowId) }
    func save(_ state: PersistedState) {
        app.setWindow(windowId, state: state)
    }

    func flush() {
        app.flush()
    }
}
