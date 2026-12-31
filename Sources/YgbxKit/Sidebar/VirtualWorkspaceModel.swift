import Foundation
import SwiftUI

/// The identity colour of a virtual workspace. Raw values are the on-disk
/// strings; unknown values written by a newer build fall back to `.violet`.
enum VirtualWorkspaceColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case violet, blue, green, orange

    var id: String { rawValue }

    /// Accent colour for the card rail / capsule / icon plate. Reuses the
    /// existing sidebar flow palette so light and eye-care themes follow the
    /// same tokens as the rest of the sidebar.
    @MainActor
    var accentColor: Color {
        switch self {
        case .violet: return Theme.sidebarFlowInput
        case .blue: return Theme.sidebarFlowRunning
        case .green: return Theme.sidebarFlowDone
        case .orange: return Theme.sidebarFlowApproval
        }
    }

    /// Human-readable colour name (used as swatch help / accessibility label).
    var title: String {
        switch self {
        case .violet: return String(localized: "Violet", bundle: .ygbxResources)
        case .blue: return String(localized: "Blue", bundle: .ygbxResources)
        case .green: return String(localized: "Green", bundle: .ygbxResources)
        case .orange: return String(localized: "Orange", bundle: .ygbxResources)
        }
    }
}

/// A pure sidebar view group. Holds no folder of its own and never touches
/// workspaces or sessions — only which project ids are shown under it.
struct VirtualWorkspace: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var color: VirtualWorkspaceColor
    var collapsed: Bool
    var workspaceIds: [UUID]
    /// Same 已置顶 semantics as a real folder: pinned aggregate folders sit in
    /// the pinned group above 全部项目.
    var isPinned: Bool
    /// Creation stamp for the shared 创建顺序 sort.
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        color: VirtualWorkspaceColor = .violet,
        collapsed: Bool = true,
        workspaceIds: [UUID] = [],
        isPinned: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.collapsed = collapsed
        self.workspaceIds = workspaceIds
        self.isPinned = isPinned
        self.createdAt = createdAt
    }
}

/// Aggregated status for a virtual workspace card: counts are tasks, not
/// projects, and the precedence is attention > failure > running > unread >
/// done > idle. `flowKind == nil` is the idle (or empty) state.
struct VirtualWorkspaceAggregate: Equatable, Sendable {
    var attentionCount = 0
    var failureCount = 0
    var runningCount = 0
    var unreadCount = 0
    var doneCount = 0
    var idleCount = 0

    var totalTaskCount: Int {
        attentionCount + failureCount + runningCount + unreadCount + doneCount + idleCount
    }

    var flowKind: StatusFlowKind? {
        StatusFlowKind.forRow(
            isRunning: runningCount > 0,
            isAttention: attentionCount > 0,
            hasFailure: failureCount > 0,
            hasUnread: unreadCount > 0,
            isSelected: false,
            isDone: doneCount > 0
        )
    }

    /// Human-readable tooltip / accessibility summary, e.g. `2 个待处理 · 1 个运行中`.
    var summaryText: String {
        guard totalTaskCount > 0 else {
            return String(localized: "All idle", bundle: .ygbxResources)
        }
        if attentionCount > 0, runningCount > 0,
           failureCount == 0, unreadCount == 0, doneCount == 0 {
            return String.localizedStringWithFormat(
                String(localized: "Contains %d needs-you · %d running", bundle: .ygbxResources),
                attentionCount, runningCount
            )
        }
        var parts: [String] = []
        if attentionCount > 0 {
            parts.append(String.localizedStringWithFormat(
                String(localized: "%d needs-you", bundle: .ygbxResources), attentionCount
            ))
        }
        if failureCount > 0 {
            parts.append(String.localizedStringWithFormat(
                String(localized: "%d failed tasks", bundle: .ygbxResources), failureCount
            ))
        }
        if runningCount > 0 {
            parts.append(String.localizedStringWithFormat(
                String(localized: "%d running", bundle: .ygbxResources), runningCount
            ))
        }
        if unreadCount > 0 {
            parts.append(String.localizedStringWithFormat(
                String(localized: "%d unread", bundle: .ygbxResources), unreadCount
            ))
        }
        if doneCount > 0 {
            parts.append(String.localizedStringWithFormat(
                String(localized: "%d done", bundle: .ygbxResources), doneCount
            ))
        }
        return parts.isEmpty
            ? String(localized: "All idle", bundle: .ygbxResources)
            : parts.joined(separator: " · ")
    }
}

/// Where an "add project" action lands after the folder is opened. The same
/// destination drives the Add Project sheet, the virtual-workspace editor and
/// Finder-folder drops onto an aggregate card, so opening a folder and filing
/// it into a group is always one commit.
enum VirtualWorkspaceDestination: Equatable, Sendable {
    case root
    case group(UUID)
    case new(name: String, color: VirtualWorkspaceColor)
}

/// Pure validation for folders picked from disk to be opened AND filed into a
/// virtual workspace in the same step. Kept free of SwiftUI so every rule is
/// unit-testable without a window.
@MainActor
enum VirtualWorkspaceDiskFolder {
    struct Classification: Equatable, Sendable {
        /// Directories not yet open in the sidebar.
        var newURLs: [URL] = []
        /// Directories already open — file the existing workspace instead of
        /// minting a duplicate row.
        var existingWorkspaceIds: [UUID] = []
        /// Paths that do not exist or are not directories.
        var invalidPaths: [String] = []
    }

    static func classify(
        _ urls: [URL],
        workspaces: [Workspace],
        fileManager: FileManager = .default
    ) -> Classification {
        var byPath: [String: UUID] = [:]
        for workspace in workspaces
        where workspace.worktreeParentId == nil && workspace.sshRemoteHost == nil {
            byPath[canonicalDiskPath(workspace.rootDirectory).path] = workspace.id
        }
        var result = Classification()
        var seen = Set<String>()
        for raw in urls {
            let url = canonicalDiskPath(raw)
            let path = url.path
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
                result.invalidPaths.append(path)
                continue
            }
            guard seen.insert(path).inserted else { continue }
            if let existing = byPath[path] {
                if !result.existingWorkspaceIds.contains(existing) {
                    result.existingWorkspaceIds.append(existing)
                }
            } else {
                result.newURLs.append(url)
            }
        }
        return result
    }
}

/// One candidate in the P1 smart-cleanup sheet.
struct VirtualWorkspaceSuggestion: Identifiable {
    let workspace: Workspace
    let idleDays: Int
    var id: UUID { workspace.id }
}

/// Pure rules for virtual workspaces: restoration cleanup, aggregation and
/// the P1 smart-cleanup candidate list. Kept free of SwiftUI state so unit
/// tests can exercise every rule without mounting a window.
@MainActor
enum VirtualWorkspaceRules {
    static var defaultName: String {
        String(localized: "Virtual Workspace", bundle: .ygbxResources)
    }

    /// The fixed bucket the P1 "smart cleanup" action files long-unused
    /// projects into. Existing group is reused; otherwise it is created.
    static var suggestionsGroupName: String {
        String(localized: "Rarely Used Projects", bundle: .ygbxResources)
    }

    static let suggestionsThresholdDays = 30
    static let secondsPerDay: TimeInterval = 86_400
    static let suggestionsIdleInterval: TimeInterval = TimeInterval(suggestionsThresholdDays) * secondsPerDay

    // MARK: - Restoration cleanup

    /// Drop dangling / duplicate workspace ids, duplicate group ids, empty
    /// groups and blank names. First claim wins globally, so a workspace can
    /// never be listed under two groups.
    static func sanitize(
        _ groups: [VirtualWorkspace],
        aliveWorkspaceIds: Set<UUID>
    ) -> [VirtualWorkspace] {
        var seenGroupIds = Set<UUID>()
        var claimed = Set<UUID>()
        var out: [VirtualWorkspace] = []
        for raw in groups {
            guard seenGroupIds.insert(raw.id).inserted else { continue }
            var group = raw
            let trimmed = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
            group.name = trimmed.isEmpty ? defaultName : trimmed
            var ids: [UUID] = []
            for id in raw.workspaceIds where aliveWorkspaceIds.contains(id) {
                if claimed.insert(id).inserted { ids.append(id) }
            }
            guard !ids.isEmpty else { continue }
            group.workspaceIds = ids
            out.append(group)
        }
        return out
    }

    static func sanitize(_ groups: [VirtualWorkspace], workspaces: [Workspace]) -> [VirtualWorkspace] {
        // Worktrees follow their parent row and can never be stored alone.
        let alive = Set(workspaces.filter { $0.worktreeParentId == nil }.map(\.id))
        return sanitize(groups, aliveWorkspaceIds: alive)
    }

    static func restored(
        from persisted: [PersistedVirtualWorkspace]?,
        workspaces: [Workspace],
        remap: [UUID: UUID] = [:]
    ) -> [VirtualWorkspace] {
        guard let persisted else { return [] }
        let decoded: [VirtualWorkspace] = persisted.map { raw in
            let ids = raw.workspaceIds.map { remap[$0] ?? $0 }
            let color = raw.color.flatMap(VirtualWorkspaceColor.init(rawValue:)) ?? .violet
            return VirtualWorkspace(
                id: raw.id,
                name: raw.name,
                color: color,
                collapsed: raw.collapsed ?? true,
                workspaceIds: ids,
                isPinned: raw.pinned ?? false,
                createdAt: raw.createdAt ?? Date()
            )
        }
        return sanitize(decoded, workspaces: workspaces)
    }

    /// The single manual-order list shared by real top-level folders and
    /// virtual workspaces. Unknown / stale ids are dropped, missing folders
    /// and groups are appended in their own order, and duplicates collapse to
    /// their first occurrence.
    static func normalizedEntryOrder(
        _ candidate: [UUID]?,
        workspaces: [Workspace],
        groups: [VirtualWorkspace],
        remap: [UUID: UUID] = [:]
    ) -> [UUID] {
        let allIds = Set(workspaces.map(\.id))
        let topLevelIds = workspaces
            .filter { workspace in
                guard let parent = workspace.worktreeParentId else { return true }
                return !allIds.contains(parent)
            }
            .map(\.id)
        let groupIds = groups.map(\.id)
        let valid = Set(topLevelIds + groupIds)
        var seen = Set<UUID>()
        var out: [UUID] = []
        for raw in candidate ?? [] {
            let id = remap[raw] ?? raw
            if valid.contains(id), seen.insert(id).inserted { out.append(id) }
        }
        for id in topLevelIds where seen.insert(id).inserted { out.append(id) }
        for id in groupIds where seen.insert(id).inserted { out.append(id) }
        return out
    }

    // MARK: - Aggregate status

    static func aggregate(for group: VirtualWorkspace, in workspaces: [Workspace]) -> VirtualWorkspaceAggregate {
        let byId = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        let members = group.workspaceIds.compactMap { byId[$0] }
        return aggregate(for: members)
    }

    static func aggregate(for workspaces: [Workspace]) -> VirtualWorkspaceAggregate {
        var result = VirtualWorkspaceAggregate()
        for workspace in workspaces {
            for row in workspace.taskRows {
                switch SidebarRowStatus(session: row.session) {
                case .approval, .input:
                    result.attentionCount += 1
                case .failure:
                    result.failureCount += 1
                case .serving, .running:
                    result.runningCount += 1
                case .unread:
                    result.unreadCount += 1
                case .done:
                    result.doneCount += 1
                case .idle:
                    result.idleCount += 1
                }
            }
        }
        return result
    }

    // MARK: - P1 smart cleanup suggestions

    /// Most recent task activity in the project; an empty folder falls back
    /// to when it was opened. Purely local — no disk scan, no network.
    static func lastActivityDate(for workspace: Workspace) -> Date {
        var latest: Date?
        for row in workspace.taskRows {
            let session = row.session
            latest = max(latest ?? .distantPast, session.lastActivityAt)
            if let ended = session.lastTurnEndedAt {
                latest = max(latest ?? .distantPast, ended)
            }
            if let completed = session.lastTurnCompletedAt {
                latest = max(latest ?? .distantPast, completed)
            }
        }
        return latest ?? workspace.createdAt
    }

    static func idleDays(for workspace: Workspace, now: Date = Date()) -> Int {
        let interval = now.timeIntervalSince(lastActivityDate(for: workspace))
        return max(0, Int(interval / secondsPerDay))
    }

    /// Projects unused for 30+ days that do not belong to any virtual
    /// workspace yet. Never applied automatically.
    static func suggestions(
        workspaces: [Workspace],
        groups: [VirtualWorkspace],
        now: Date = Date()
    ) -> [VirtualWorkspaceSuggestion] {
        let owned = SidebarListRules.ownedWorkspaceIds(in: groups)
        return workspaces
            .filter { $0.worktreeParentId == nil && !owned.contains($0.id) }
            .compactMap { workspace -> VirtualWorkspaceSuggestion? in
                let interval = now.timeIntervalSince(lastActivityDate(for: workspace))
                guard interval >= suggestionsIdleInterval else { return nil }
                let days = max(suggestionsThresholdDays, Int(interval / secondsPerDay))
                return VirtualWorkspaceSuggestion(workspace: workspace, idleDays: days)
            }
            .sorted { lhs, rhs in
                if lhs.idleDays != rhs.idleDays { return lhs.idleDays > rhs.idleDays }
                return lhs.workspace.title.localizedCaseInsensitiveCompare(rhs.workspace.title) == .orderedAscending
            }
    }

    /// Compact meta for a project row inside an expanded card: task count and
    /// the most recent activity time.
    static func metaText(for workspace: Workspace, now: Date = Date()) -> String {
        let count = workspace.taskRows.count
        let time = SidebarListRules.shortTime(lastActivityDate(for: workspace), now: now)
        if count > 0 {
            let taskText = String.localizedStringWithFormat(
                String(localized: "%d task(s)", bundle: .ygbxResources), count
            )
            return "\(taskText) · \(time)"
        }
        return time
    }
}
