import Foundation
import SwiftUI

/// One presentation request for the sidebar's single `.sheet(item:)` host.
/// Every entry (sidebar ＋ / ⌘O, aggregate-card ＋, project row "Move to…")
/// opens the same unified sheet; `initial` only pre-fills destination / source.
struct ProjectIntentRequest: Identifiable, Equatable {
    enum Initial: Equatable {
        /// Sidebar ＋ / ⌘O / menu: ungrouped, choose page.
        case addProject
        /// Aggregate card ＋ / right-click: destination pre-set to that group.
        case group(UUID)
        /// Project row "Move to Virtual Workspace…": new group, source pre-set
        /// to existing projects with the triggering item checked and staged.
        case newGroup(preselected: [UUID])
    }

    let id: UUID
    let initial: Initial

    init(_ initial: Initial) {
        self.id = UUID()
        self.initial = initial
    }
}

/// The five peer sources in the unified "Add / File Projects" sheet. Switching
/// tabs never drops staged items — the staging list is the single commit unit.
enum ProjectIntentSource: String, CaseIterable, Identifiable {
    case existing
    case disk
    case newFolder
    case clone
    case ssh

    var id: String { rawValue }

    var title: String {
        switch self {
        case .existing: return String(localized: "Existing projects", bundle: .ygbxResources)
        case .disk: return String(localized: "Local folders", bundle: .ygbxResources)
        case .newFolder: return String(localized: "New folder", bundle: .ygbxResources)
        case .clone: return String(localized: "Clone Git", bundle: .ygbxResources)
        case .ssh: return String(localized: "SSH remote", bundle: .ygbxResources)
        }
    }

    var systemName: String {
        switch self {
        case .existing: return "checkmark.square"
        case .disk: return "folder.badge.plus"
        case .newFolder: return "plus.square"
        case .clone: return "arrow.branch"
        case .ssh: return "terminal"
        }
    }
}

/// What the commit will do for one staged row. `assign` only changes sidebar
/// membership; the other four materialize a real project (terminal / SSH).
enum ProjectIntentKind: String, Equatable, Sendable {
    case assign
    case open
    case create
    case clone
    case ssh

    var badge: String {
        switch self {
        case .assign: return String(localized: "File project", bundle: .ygbxResources)
        case .open: return String(localized: "Open", bundle: .ygbxResources)
        case .create: return String(localized: "Create", bundle: .ygbxResources)
        case .clone: return String(localized: "Clone", bundle: .ygbxResources)
        case .ssh: return String(localized: "SSH", bundle: .ygbxResources)
        }
    }

    @MainActor
    var accent: Color {
        switch self {
        case .assign: return Theme.chromeMuted
        case .open: return Theme.sidebarFlowRunning
        case .create: return Theme.sidebarFlowDone
        case .clone: return Theme.sidebarFlowInput
        case .ssh: return Theme.sidebarFlowApproval
        }
    }
}

/// One entry in the unified staging basket. Pure value type so deduplication,
/// downgrading and commit planning stay unit-testable without SwiftUI.
struct ProjectIntentItem: Identifiable, Equatable, Sendable {
    let id: UUID
    var kind: ProjectIntentKind
    var name: String
    /// Normalized identity key: canonical disk path, or `ssh://<host>`.
    var path: String
    var displayPath: String
    /// Only for `.assign` (already-open project).
    var workspaceId: UUID?
    /// Target URL for `.open` / `.create` / `.clone`.
    var diskURL: URL?
    /// Only for `.clone`; carries branch / shallow / submodule options.
    var cloneRequest: AddProjectModel.CloneRequest?
    /// Only for `.ssh`.
    var sshHost: String?
    var customTitle: String?

    /// Case-insensitive canonical path key; callers normalize before staging.
    var dedupKey: String { path.lowercased() }
}

/// Pure rules shared by all five sources of the unified sheet.
@MainActor
enum ProjectIntentRules {
    struct StageOutcome: Equatable {
        var item: ProjectIntentItem?
        var duplicate: Bool = false
        var invalid: Bool = false
        var downgradedToAssign: Bool = false
    }

    /// Canonical key for a disk URL (symlinks resolved).
    static func diskKey(_ url: URL) -> String {
        canonicalDiskPath(url).path
    }

    static func sshKey(_ host: String) -> String {
        "ssh://" + (WorkspaceStore.normalizedSSHHost(host) ?? host.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func makeAssign(_ workspace: Workspace) -> ProjectIntentItem {
        let key = workspace.sshRemoteHost == nil
            ? diskKey(workspace.rootDirectory)
            : sshKey(workspace.sshRemoteHost ?? "")
        return ProjectIntentItem(
            id: UUID(),
            kind: .assign,
            name: workspace.title,
            path: key,
            displayPath: workspace.sshRemoteHost == nil
                ? (workspace.diskPath.path as NSString).abbreviatingWithTildeInPath
                : (workspace.sshRemoteHost ?? ""),
            workspaceId: workspace.id
        )
    }

    /// Validates a directory URL picked from disk / Finder drop and turns it
    /// into an `.open` row, or an `.assign` row if that folder is already open.
    static func classifyDiskURL(
        _ raw: URL,
        workspaces: [Workspace],
        fileManager: FileManager = .default
    ) -> StageOutcome {
        let url = canonicalDiskPath(raw)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return StageOutcome(invalid: true)
        }
        if let existing = workspaces.first(where: { workspace in
            guard workspace.worktreeParentId == nil, workspace.sshRemoteHost == nil else { return false }
            return diskKey(workspace.rootDirectory) == url.path
        }) {
            return StageOutcome(item: makeAssign(existing), downgradedToAssign: true)
        }
        return StageOutcome(item: ProjectIntentItem(
            id: UUID(),
            kind: .open,
            name: url.lastPathComponent,
            path: url.path,
            displayPath: (url.path as NSString).abbreviatingWithTildeInPath,
            diskURL: url
        ))
    }

    static func makeNewFolder(_ check: AddProjectModel.NameCheck) -> ProjectIntentItem {
        ProjectIntentItem(
            id: UUID(),
            kind: .create,
            name: check.name,
            path: check.destination.path,
            displayPath: (check.destination.path as NSString).abbreviatingWithTildeInPath,
            diskURL: check.destination
        )
    }

    static func makeClone(_ request: AddProjectModel.CloneRequest) -> ProjectIntentItem {
        let destination = request.destination
        return ProjectIntentItem(
            id: UUID(),
            kind: .clone,
            name: request.directoryName,
            path: destination.path,
            displayPath: (destination.path as NSString).abbreviatingWithTildeInPath,
            diskURL: destination,
            cloneRequest: request
        )
    }

    static func makeSSH(host: String, displayName: String?) -> ProjectIntentItem {
        let normalized = WorkspaceStore.normalizedSSHHost(host) ?? host
        let title = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProjectIntentItem(
            id: UUID(),
            kind: .ssh,
            name: title?.isEmpty == false ? title! : normalized,
            path: sshKey(normalized),
            displayPath: normalized,
            sshHost: normalized,
            customTitle: title?.isEmpty == false ? title : nil
        )
    }

    /// Applies the single deduplication rule for every source: a path already
    /// in `staged` or already open in `workspaces` is rejected / downgraded,
    /// never staged twice under two different kinds.
    static func stage(
        _ candidate: ProjectIntentItem,
        staged: [ProjectIntentItem],
        workspaces: [Workspace]
    ) -> StageOutcome {
        if staged.contains(where: { $0.dedupKey == candidate.dedupKey }) {
            return StageOutcome(duplicate: true)
        }
        switch candidate.kind {
        case .assign:
            return StageOutcome(item: candidate)
        case .open, .create, .clone:
            if let existing = workspaces.first(where: { workspace in
                guard workspace.worktreeParentId == nil, workspace.sshRemoteHost == nil else { return false }
                return diskKey(workspace.rootDirectory).lowercased() == candidate.dedupKey
            }) {
                return StageOutcome(item: makeAssign(existing), downgradedToAssign: true)
            }
            return StageOutcome(item: candidate)
        case .ssh:
            if let existing = workspaces.first(where: { workspace in
                guard let host = workspace.sshRemoteHost else { return false }
                return sshKey(host).lowercased() == candidate.dedupKey
            }) {
                return StageOutcome(item: makeAssign(existing), downgradedToAssign: true)
            }
            return StageOutcome(item: candidate)
        }
    }

    /// Applies `stage` for a batch of disk URLs and returns the accepted rows
    /// plus the count of skipped / downgraded ones.
    static func stageDiskURLs(
        _ urls: [URL],
        staged: [ProjectIntentItem],
        workspaces: [Workspace],
        fileManager: FileManager = .default
    ) -> (items: [ProjectIntentItem], invalid: Int, duplicate: Int, downgraded: Int) {
        var result = staged
        var added: [ProjectIntentItem] = []
        var invalid = 0
        var duplicate = 0
        var downgraded = 0
        for url in urls {
            let classified = classifyDiskURL(url, workspaces: workspaces, fileManager: fileManager)
            if classified.invalid {
                invalid += 1
                continue
            }
            guard let candidate = classified.item else { continue }
            let outcome = stage(candidate, staged: result, workspaces: workspaces)
            if outcome.duplicate {
                duplicate += 1
            } else if let item = outcome.item {
                result.append(item)
                added.append(item)
                if classified.downgradedToAssign || outcome.downgradedToAssign { downgraded += 1 }
            }
        }
        return (added, invalid, duplicate, downgraded)
    }

    /// Language-independent counts, safe for assertions and business rules.
    static func counts(_ items: [ProjectIntentItem]) -> [ProjectIntentKind: Int] {
        var result: [ProjectIntentKind: Int] = [:]
        for item in items { result[item.kind, default: 0] += 1 }
        return result
    }

    /// Compact summary shown above the staging list, e.g. `打开 2 · 创建 1 · 克隆 1`.
    static func summary(_ items: [ProjectIntentItem]) -> String {
        let counts = self.counts(items)
        let order: [ProjectIntentKind] = [.open, .create, .clone, .ssh, .assign]
        let labels: [ProjectIntentKind: String] = [
            .open: String(localized: "Open", bundle: .ygbxResources),
            .create: String(localized: "Create", bundle: .ygbxResources),
            .clone: String(localized: "Clone", bundle: .ygbxResources),
            .ssh: String(localized: "SSH", bundle: .ygbxResources),
            .assign: String(localized: "File only", bundle: .ygbxResources),
        ]
        return order.compactMap { kind in
            guard let count = counts[kind], count > 0 else { return nil }
            return "\(labels[kind] ?? kind.rawValue) \(count)"
        }
        .joined(separator: " · ")
    }
}
