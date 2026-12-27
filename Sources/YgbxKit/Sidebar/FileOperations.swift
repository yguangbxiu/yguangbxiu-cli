import AppKit
import Foundation

// MARK: - Rename validation / filesystem operations

/// Why a rename request was rejected (or how it failed). The message is what
/// the host shows as an inline toast/notice.
enum FileRenameError: Error, Equatable {
    case emptyName
    case containsSeparator
    case unchanged
    case alreadyExists(String)
    case previewDirty
    case failed(String)

    var localizedMessage: String {
        switch self {
        case .emptyName:
            return String(localized: "Name can't be empty", bundle: .ygbxResources)
        case .containsSeparator:
            return String(localized: "Name can't contain “/”", bundle: .ygbxResources)
        case .unchanged:
            return String(localized: "Name is unchanged", bundle: .ygbxResources)
        case .alreadyExists(let name):
            return String(
                format: String(localized: "An item named “%@” already exists", bundle: .ygbxResources),
                name
            )
        case .previewDirty:
            return String(
                localized: "Save or discard edits before renaming this file",
                bundle: .ygbxResources
            )
        case .failed(let message):
            return String(
                format: String(localized: "Rename failed: %@", bundle: .ygbxResources),
                message
            )
        }
    }
}

/// Shared filesystem / app-handoff operations behind the unified file context
/// menu. Both the Git workspace (changes tree + commit file list) and the
/// Files panel call these instead of each re-implementing them.
@MainActor
enum FileOperations {
    /// Open a file / folder with its default macOS association.
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// Open with the user's preferred editor — same resolution rule the Files
    /// panel header uses: last "Open in" pick when still installed, else the
    /// first installed editor, else the system default handler.
    static func openInPreferredIDE(_ url: URL) {
        let settings = YgbxSettingsModel.shared
        let editors = OpenInResolver.installedFileLinkApps()
        guard let app = OpenInApp.effectiveDefault(
            lastUsedId: settings.lastOpenInAppId,
            visible: editors
        ) else {
            NSWorkspace.shared.open(url)
            return
        }
        if !OpenInResolver.open(url: url, with: app) {
            NSWorkspace.shared.open(url)
        }
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copyToPasteboard(_ text: String) {
        writeToGeneralPasteboard(text)
    }

    static func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Pure-ish validation (reads the directory to detect collisions) so the
    /// inline rename field and tests share one rule set.
    nonisolated static func validateRename(
        _ rawName: String,
        for url: URL,
        fileManager: FileManager = .default
    ) -> FileRenameError? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .emptyName }
        if name == "." || name == ".." || name.contains("/") || name.contains("\\") {
            return .containsSeparator
        }
        if name == url.lastPathComponent { return .unchanged }
        let dest = url.deletingLastPathComponent().appendingPathComponent(name)
        if fileManager.fileExists(atPath: dest.path),
           dest.path.lowercased() != url.path.lowercased() {
            return .alreadyExists(name)
        }
        return nil
    }

    /// Rename in place; returns the new URL. A case-only rename on a
    /// case-insensitive volume goes through a temporary sibling so the move
    /// is not rejected as "already exists".
    nonisolated static func rename(
        _ url: URL,
        to rawName: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        if let issue = validateRename(rawName, for: url, fileManager: fileManager) {
            throw issue
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = url.deletingLastPathComponent()
        let dest = dir.appendingPathComponent(name)
        if dest.path == url.path { return dest }
        do {
            if fileManager.fileExists(atPath: dest.path) {
                let temp = dir.appendingPathComponent(".ygbx-rename-\(UUID().uuidString)")
                try fileManager.moveItem(at: url, to: temp)
                do {
                    try fileManager.moveItem(at: temp, to: dest)
                } catch {
                    try? fileManager.moveItem(at: temp, to: url)
                    throw error
                }
            } else {
                try fileManager.moveItem(at: url, to: dest)
            }
        } catch let error as FileRenameError {
            throw error
        } catch {
            throw FileRenameError.failed(error.localizedDescription)
        }
        return dest
    }
}

// MARK: - Unified context-menu target + action table

/// A file / folder as seen by the unified context menu. The same target type
/// feeds the Git changes tree, the commit file list and the Files tree, so
/// rows only differ in the capability flags they carry.
struct FileContextTarget: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case workingChange
        case workingChangeDir
        case commitFile
        case treeFile
        case treeDir
    }

    var kind: Kind
    var name: String
    /// Absolute URL on disk (repo root + relative path / file-tree node URL).
    var url: URL
    /// Project / repository root that relative paths are calculated against.
    var rootURL: URL
    /// Repository-relative path for Git targets, root-relative for tree rows.
    var relativePath: String
    var isDirectory: Bool = false
    /// Working-tree status code (`M/A/D/?/R/U`) when known.
    var changeCode: Character? = nil
    /// Commit SHA when this row comes from a commit's file list.
    var commitSHA: String? = nil
    /// Whether the path exists on disk right now (deleted rows are false).
    var existsOnDisk: Bool = true
    /// Whether a Files-tree row currently has uncommitted Git changes.
    var hasWorkingChange: Bool = false

    var isDeleted: Bool {
        if changeCode == "D" { return true }
        return !existsOnDisk
    }

    static func workingChange(
        _ change: GitChangeTree.Change,
        repoRoot: URL,
        fileManager: FileManager = .default
    ) -> FileContextTarget {
        let url = repoRoot.appendingPathComponent(change.path)
        let exists = change.code != "D" && fileManager.fileExists(atPath: url.path)
        return FileContextTarget(
            kind: .workingChange,
            name: URL(fileURLWithPath: change.path).lastPathComponent,
            url: url,
            rootURL: repoRoot,
            relativePath: change.path,
            isDirectory: false,
            changeCode: change.code,
            existsOnDisk: exists
        )
    }

    static func workingChangeDir(path: String, repoRoot: URL) -> FileContextTarget {
        let url = repoRoot.appendingPathComponent(path)
        return FileContextTarget(
            kind: .workingChangeDir,
            name: URL(fileURLWithPath: path).lastPathComponent,
            url: url,
            rootURL: repoRoot,
            relativePath: path,
            isDirectory: true,
            existsOnDisk: true
        )
    }

    static func commitFile(
        _ file: GitWorkspaceModel.CommitFile,
        sha: String,
        repoRoot: URL,
        fileManager: FileManager = .default
    ) -> FileContextTarget {
        let url = repoRoot.appendingPathComponent(file.path)
        let exists = file.code != "D" && fileManager.fileExists(atPath: url.path)
        return FileContextTarget(
            kind: .commitFile,
            name: URL(fileURLWithPath: file.path).lastPathComponent,
            url: url,
            rootURL: repoRoot,
            relativePath: file.path,
            isDirectory: false,
            changeCode: file.code,
            commitSHA: sha,
            existsOnDisk: exists
        )
    }

    /// Resolve the working-tree change for a Files-tree node against the Git
    /// state's change list, then build the shared target.
    static func treeEntry(
        _ node: FileNode,
        root: URL,
        changes: [GitChangeTree.Change]
    ) -> FileContextTarget {
        var change: GitChangeTree.Change?
        if !node.isDirectory {
            let rootPath = root.standardizedFileURL.path
            let path = node.url.standardizedFileURL.path
            if path.hasPrefix(rootPath + "/") {
                let rel = String(path.dropFirst(rootPath.count + 1))
                change = changes.first { $0.path == rel }
            }
        }
        return treeEntry(node, root: root, workingChange: change)
    }

    static func treeEntry(
        _ node: FileNode,
        root: URL,
        workingChange: GitChangeTree.Change?
    ) -> FileContextTarget {
        let rootPath = root.standardizedFileURL.path
        let path = node.url.standardizedFileURL.path
        let relative: String
        if path.hasPrefix(rootPath + "/") {
            relative = String(path.dropFirst(rootPath.count + 1))
        } else {
            relative = node.name
        }
        return FileContextTarget(
            kind: node.isDirectory ? .treeDir : .treeFile,
            name: node.name,
            url: node.url,
            rootURL: root,
            relativePath: relative,
            isDirectory: node.isDirectory,
            changeCode: workingChange?.code,
            existsOnDisk: true,
            hasWorkingChange: workingChange != nil
        )
    }
}

/// One row in the unified file context menu. Availability lives here (pure,
/// testable) so each host only supplies the side effects it owns.
enum FileContextAction: String, CaseIterable, Equatable {
    case viewDiff
    case open
    case openInIDE
    case reveal
    case copyPath
    case copyRelativePath
    case insertPath
    case rename
    case rollback
    case trash

    var group: Int {
        switch self {
        case .viewDiff, .open, .openInIDE, .reveal: return 0
        case .copyPath, .copyRelativePath, .insertPath: return 1
        case .rename, .rollback, .trash: return 2
        }
    }

    var isDestructive: Bool {
        self == .rollback || self == .trash
    }

    var systemImage: String {
        switch self {
        case .viewDiff: return "arrow.left.arrow.right"
        case .open: return "doc"
        case .openInIDE: return "chevron.left.forwardslash.chevron.right"
        case .reveal: return "tray"
        case .copyPath, .copyRelativePath: return "doc.on.doc"
        case .insertPath: return "terminal"
        case .rename: return "pencil"
        case .rollback: return "arrow.uturn.backward"
        case .trash: return "trash"
        }
    }

    func title(for target: FileContextTarget) -> String {
        switch self {
        case .viewDiff:
            return String(localized: "View Diff", bundle: .ygbxResources)
        case .open:
            return String(localized: "Open File", bundle: .ygbxResources)
        case .openInIDE:
            return String(localized: "Open in IDE", bundle: .ygbxResources)
        case .reveal:
            return String(localized: "Reveal in Finder", bundle: .ygbxResources)
        case .copyPath:
            return String(localized: "Copy Path", bundle: .ygbxResources)
        case .copyRelativePath:
            return String(localized: "Copy Relative Path", bundle: .ygbxResources)
        case .insertPath:
            return String(localized: "Insert Path into Terminal", bundle: .ygbxResources)
        case .rename:
            return String(localized: "Rename…", bundle: .ygbxResources)
        case .rollback:
            return target.kind == .workingChangeDir
                ? String(localized: "Rollback Folder Changes", bundle: .ygbxResources)
                : String(localized: "Rollback Changes", bundle: .ygbxResources)
        case .trash:
            return String(localized: "Move to Trash", bundle: .ygbxResources)
        }
    }

    func isAvailable(for target: FileContextTarget, canInsertPath: Bool) -> Bool {
        switch self {
        case .viewDiff:
            switch target.kind {
            case .workingChange, .commitFile: return true
            case .treeFile: return target.hasWorkingChange
            case .workingChangeDir, .treeDir: return false
            }
        case .open:
            switch target.kind {
            case .workingChange, .commitFile, .treeFile:
                return !target.isDeleted
            case .workingChangeDir, .treeDir:
                return false
            }
        case .openInIDE:
            switch target.kind {
            case .workingChange, .workingChangeDir, .treeFile, .treeDir:
                return !target.isDeleted
            case .commitFile:
                return false
            }
        case .reveal:
            return !target.isDeleted
        case .copyPath, .copyRelativePath:
            return true
        case .insertPath:
            return target.kind != .commitFile && canInsertPath
        case .rename:
            switch target.kind {
            case .workingChange, .treeFile, .treeDir:
                return !target.isDeleted
            case .workingChangeDir, .commitFile:
                return false
            }
        case .rollback:
            return target.kind == .workingChange || target.kind == .workingChangeDir
        case .trash:
            return target.kind == .treeFile || target.kind == .treeDir
        }
    }

    static func items(for target: FileContextTarget, canInsertPath: Bool) -> [FileContextAction] {
        allCases.filter { $0.isAvailable(for: target, canInsertPath: canInsertPath) }
    }
}

/// Host-supplied side effects + generic operations for the unified menu.
/// Generic actions (open / IDE / Finder / copy / insert) execute through
/// `FileOperations`; host-specific ones (diff navigation, inline rename,
/// rollback, trash, feedback) are closures so both panels share the table.
@MainActor
struct FileContextHandler {
    var canInsertPath: Bool
    var onViewDiff: (FileContextTarget) -> Void
    var onRename: (FileContextTarget) -> Void
    var onRollback: (FileContextTarget) -> Void
    var onTrash: (FileContextTarget) -> Void
    var onNotice: (String) -> Void
    var insertPath: (String) -> Void

    init(
        canInsertPath: Bool,
        onViewDiff: @escaping (FileContextTarget) -> Void,
        onRename: @escaping (FileContextTarget) -> Void,
        onRollback: @escaping (FileContextTarget) -> Void,
        onTrash: @escaping (FileContextTarget) -> Void,
        onNotice: @escaping (String) -> Void,
        insertPath: @escaping (String) -> Void
    ) {
        self.canInsertPath = canInsertPath
        self.onViewDiff = onViewDiff
        self.onRename = onRename
        self.onRollback = onRollback
        self.onTrash = onTrash
        self.onNotice = onNotice
        self.insertPath = insertPath
    }

    func perform(_ action: FileContextAction, target: FileContextTarget) {
        guard action.isAvailable(for: target, canInsertPath: canInsertPath) else { return }
        switch action {
        case .viewDiff:
            onViewDiff(target)
        case .open:
            FileOperations.open(target.url)
        case .openInIDE:
            FileOperations.openInPreferredIDE(target.url)
        case .reveal:
            FileOperations.reveal(target.url)
        case .copyPath:
            FileOperations.copyToPasteboard(target.url.path)
            onNotice(String(localized: "Copied to the clipboard.", bundle: .ygbxResources))
        case .copyRelativePath:
            FileOperations.copyToPasteboard(target.relativePath)
            onNotice(String(localized: "Copied to the clipboard.", bundle: .ygbxResources))
        case .insertPath:
            insertPath(target.url.path)
        case .rename:
            onRename(target)
        case .rollback:
            onRollback(target)
        case .trash:
            onTrash(target)
        }
    }
}

// MARK: - Inline danger confirmation

/// One pending destructive confirmation (rollback / trash). Shared by the Git
/// and Files panels so both render the same inline red-state card.
enum FileInlineConfirmation: Identifiable, Equatable {
    case rollbackFile(target: FileContextTarget)
    case rollbackFolder(target: FileContextTarget, count: Int)
    case trash(target: FileContextTarget)

    var id: String {
        switch self {
        case .rollbackFile(let target): return "rollback-file:\(target.url.path)"
        case .rollbackFolder(let target, _): return "rollback-folder:\(target.url.path)"
        case .trash(let target): return "trash:\(target.url.path)"
        }
    }

    var title: String {
        switch self {
        case .rollbackFile(let target):
            return String(
                format: String(localized: "Discard uncommitted changes to “%@”?", bundle: .ygbxResources),
                target.name
            )
        case .rollbackFolder(let target, let count):
            return String(
                format: String(
                    localized: "Discard %d uncommitted changes in “%@”?",
                    bundle: .ygbxResources
                ),
                count, target.name
            )
        case .trash(let target):
            if target.kind == .treeDir {
                return String(
                    format: String(localized: "Move folder “%@” to the Trash?", bundle: .ygbxResources),
                    target.name
                )
            }
            return String(
                format: String(localized: "Move “%@” to the Trash?", bundle: .ygbxResources),
                target.name
            )
        }
    }

    var message: String {
        switch self {
        case .rollbackFile:
            return String(
                localized: "The file's uncommitted changes will be discarded and cannot be undone.",
                bundle: .ygbxResources
            )
        case .rollbackFolder:
            return String(
                localized: "All uncommitted changes in this folder will be discarded and cannot be undone.",
                bundle: .ygbxResources
            )
        case .trash(let target):
            if target.kind == .treeDir {
                return String(
                    localized: "The folder and its files will be moved to the Trash.",
                    bundle: .ygbxResources
                )
            }
            return String(
                localized: "The file will be moved to the Trash.",
                bundle: .ygbxResources
            )
        }
    }

    var confirmLabel: String {
        switch self {
        case .rollbackFile, .rollbackFolder:
            return String(localized: "Rollback", bundle: .ygbxResources)
        case .trash:
            return String(localized: "Move to Trash", bundle: .ygbxResources)
        }
    }
}
