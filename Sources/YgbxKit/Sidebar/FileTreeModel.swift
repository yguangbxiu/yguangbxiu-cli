import Darwin
import Foundation
import os

// MARK: - Values + listing (nonisolated so tests reach them without the main actor)

/// One filesystem entry in the sidebar file tree.
struct FileNode: Identifiable, Equatable, Sendable {
    let url: URL
    let name: String
    /// False for symlinks even when they point at a directory — the tree
    /// never expands through links, which is what keeps symlink cycles from
    /// being representable at all.
    let isDirectory: Bool
    let isSymlink: Bool

    /// Path-stable identity: a refresh keeps rows for surviving entries,
    /// while a rename is a new node (old row out, new row in).
    var id: String { url.path }
}

/// One visible row after flattening the expanded tree for the `LazyVStack`.
struct FileTreeRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case entry(FileNode)
        /// Non-interactive "no access" note under an expanded-but-unlistable
        /// directory. The message lives at the render site — the model only
        /// carries the state.
        case placeholder
    }

    let kind: Kind
    /// 0 = direct child of the root; drives the row's leading indent.
    let depth: Int
    /// Whether this row's directory is showing its children — baked into the
    /// row (rather than queried off the model) so expanding an *empty*
    /// directory still produces a row diff and the chevron animates.
    let isExpanded: Bool
    let id: String
}

/// Snapshot of paths ignored by git for one tree root, produced by
/// `git ls-files --others --ignored --exclude-standard --directory -z`.
/// `isRepo == false` means the root isn't inside a git work tree — the tree
/// then shows everything and hides the ignore-toggle chip.
struct GitIgnoreSnapshot: Equatable, Sendable {
    var isRepo = false
    /// Relative paths (no trailing slash) of ignored directories / files.
    var ignoredDirs: Set<String> = []
    var ignoredFiles: Set<String> = []
    /// Number of top-level ignored entries (an ignored directory counts once).
    var count: Int { ignoredDirs.count + ignoredFiles.count }
    var isEmpty: Bool { ignoredDirs.isEmpty && ignoredFiles.isEmpty }

    /// Whether a path relative to the tree root is ignored. Any descendant of
    /// an ignored directory is ignored too (git's `--directory` output only
    /// names the directory itself).
    func isIgnored(relativePath: String) -> Bool {
        if ignoredFiles.contains(relativePath) || ignoredDirs.contains(relativePath) { return true }
        guard !ignoredDirs.isEmpty else { return false }
        var path = relativePath
        while let slash = path.lastIndex(of: "/") {
            path = String(path[..<slash])
            if ignoredDirs.contains(path) { return true }
        }
        return false
    }

    /// Absolute-path convenience for model rows / scan closures.
    func isIgnored(absolutePath: String, rootPath: String) -> Bool {
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard absolutePath.hasPrefix(prefix) else { return false }
        return isIgnored(relativePath: String(absolutePath.dropFirst(prefix.count)))
    }
}

/// Runs git for the tree's ignore snapshot and parses its output. Kept
/// nonisolated so the parser unit-tests without a repo.
enum FileTreeGitIgnore {
    /// `--directory` prints ignored directories as `dir/` without walking
    /// them, so `node_modules` / `.build` cost one line instead of thousands.
    nonisolated static func fetch(root: URL) -> GitIgnoreSnapshot {
        let result = WorktreeManager.runGit([
            "-C", root.path, "--no-optional-locks", "ls-files",
            "--others", "--ignored", "--exclude-standard", "--directory", "-z",
        ], timeout: 3)
        guard case .success(let output) = result else { return GitIgnoreSnapshot() }
        let parsed = parse(output)
        return GitIgnoreSnapshot(isRepo: true, ignoredDirs: parsed.dirs, ignoredFiles: parsed.files)
    }

    nonisolated static func parse(_ output: String) -> (dirs: Set<String>, files: Set<String>) {
        var dirs = Set<String>()
        var files = Set<String>()
        for token in output.split(separator: "\0", omittingEmptySubsequences: true) {
            var path = String(token)
            if path.hasSuffix("/") {
                path.removeLast()
                if !path.isEmpty { dirs.insert(path) }
            } else if !path.isEmpty {
                files.insert(path)
            }
        }
        return (dirs, files)
    }
}

enum FileTreeLister {
    /// Entries never shown. Other dotfiles stay visible — developers live in
    /// `.env` / `.gitignore` — but `.git` is plumbing and `.DS_Store` is
    /// Finder noise.
    static let hiddenNames: Set<String> = [".git", ".DS_Store"]

    /// Shallow listing of one directory: `hiddenNames` filtered, directories
    /// first, Finder-style natural sort within each group. Throws on a
    /// missing/unreadable directory so callers can tell "empty" from
    /// "gone" — the model routes root failures to `rootError` and child
    /// failures to a placeholder row.
    static func children(of directory: URL) throws -> [FileNode] {
        // POSIX `readdir` instead of `contentsOfDirectory` + per-entry
        // `resourceValues`: `d_type` gives directory / symlink / file without
        // a stat syscall per entry, roughly halving the cost of big folders
        // (node_modules, dist, generated code). `d_type` is only unknown on
        // exotic filesystems, where `lstat` fills in.
        guard let handle = opendir(directory.path) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        defer { closedir(handle) }
        let base = directory.path.hasSuffix("/")
            ? String(directory.path.dropLast())
            : directory.path
        var nodes: [FileNode] = []
        nodes.reserveCapacity(64)
        while let entry = readdir(handle) {
            var nameBuf = entry.pointee.d_name
            let name: String = withUnsafePointer(to: &nameBuf) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." || hiddenNames.contains(name) { continue }
            let type = Int32(entry.pointee.d_type)
            var isDirectory = type == DT_DIR
            var isSymlink = type == DT_LNK
            if type == DT_UNKNOWN || type == DT_WHT {
                var st = stat()
                if lstat(base + "/" + name, &st) == 0 {
                    let mode = st.st_mode & S_IFMT
                    isSymlink = mode == S_IFLNK
                    isDirectory = mode == S_IFDIR && !isSymlink
                } else {
                    isDirectory = false
                    isSymlink = false
                }
            }
            nodes.append(FileNode(
                // `directory` is already canonical (root is resolved once and
                // children are built from it), so ids share one prefix and
                // path comparisons hold.
                url: URL(fileURLWithPath: base + "/" + name),
                name: name,
                isDirectory: isDirectory,
                isSymlink: isSymlink
            ))
        }
        nodes.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return nodes
    }

    /// Failure placeholder for batch listings.
    struct ListingFailure: Error {}

    /// Thread-safe slot buffer for `concurrentPerform` directory batches.
    private final class BatchBox: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [Result<[FileNode], Error>?]
        init(count: Int) { slots = Array(repeating: nil, count: count) }
        func set(_ value: Result<[FileNode], Error>, at index: Int) {
            lock.lock()
            slots[index] = value
            lock.unlock()
        }
        func collect() -> [Result<[FileNode], Error>] {
            lock.lock()
            defer { lock.unlock() }
            return slots.map { $0 ?? .failure(ListingFailure()) }
        }
    }

    /// Lists a batch of directories with bounded concurrency (up to
    /// `maxConcurrency` lanes, results in input order). Used by the whole-tree
    /// walks — flat list, docs tree, expand-all, subtree refresh — so they
    /// finish several times sooner on repos with many folders.
    static func childrenBatch(
        _ dirs: [URL],
        maxConcurrency: Int = 4
    ) -> [Result<[FileNode], Error>] {
        guard !dirs.isEmpty else { return [] }
        let workers = min(max(1, maxConcurrency), dirs.count)
        if workers == 1 {
            return dirs.map { dir in Result { try children(of: dir) } }
        }
        let box = BatchBox(count: dirs.count)
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var index = worker
            while index < dirs.count {
                box.set(Result { try children(of: dirs[index]) }, at: index)
                index += workers
            }
        }
        return box.collect()
    }

    /// Result of an off-main expand cascade, merged back on the main actor.
    struct SubtreeListing: Sendable {
        var listed: [String: [FileNode]] = [:]
        var failed: Set<String> = []
    }

    /// Bounds for the Files panel's "expand all folders": a huge repo must
    /// not turn one toolbar click into an unbounded walk. Directories past
    /// either cap simply stay collapsed.
    static let expandAllMaxDirectories = 256
    static let expandAllMaxEntries = 4000

    struct ExpandAllListing: Sendable {
        var listed: [String: [FileNode]] = [:]
        var failed: Set<String> = []
        /// Every successfully (or unsuccessfully) opened directory except
        /// the root — the target set for `expandedDirs`.
        var expanded: Set<String> = []
    }

    /// Breadth-first listing of every directory under `root`, bounded by
    /// directory / entry caps. Off-main; the root itself is listed first so
    /// even a capped walk still populates the top levels.
    static func expandAll(
        root: URL,
        maxDirectories: Int = expandAllMaxDirectories,
        maxEntries: Int = expandAllMaxEntries,
        isHidden: (FileNode) -> Bool = { _ in false },
        isCancelled: () -> Bool = { false }
    ) -> ExpandAllListing {
        var result = ExpandAllListing()
        var queue: [URL] = [root]
        var head = 0
        var entries = 0
        let rootPath = root.path
        while head < queue.count,
              result.listed.count + result.failed.count < maxDirectories,
              entries < maxEntries {
            if isCancelled() { return ExpandAllListing() }
            let end = min(queue.count, head + 4)
            let batch = Array(queue[head..<end])
            head = end
            let outcomes = childrenBatch(batch)
            for (offset, outcome) in outcomes.enumerated() {
                guard result.listed.count + result.failed.count < maxDirectories,
                      entries < maxEntries else { break }
                let dir = batch[offset]
                switch outcome {
                case .success(let children):
                    result.listed[dir.path] = children
                    entries += children.count
                    for child in children where child.isDirectory && !isHidden(child) {
                        queue.append(child.url)
                    }
                case .failure:
                    result.failed.insert(dir.path)
                }
            }
        }
        result.expanded = Set(result.listed.keys).union(result.failed)
        result.expanded.remove(rootPath)
        return result
    }

    /// Off-main cascade for a newly expanded directory: lists `start`, then
    /// every previously-expanded directory that just became visible beneath
    /// it (outermost first — each level's listing feeds the walk). Pure; the
    /// model merges the result on the main actor and drops it if superseded.
    static func listSubtree(
        start: URL,
        expanded: Set<String>,
        isCancelled: () -> Bool = { false }
    ) -> SubtreeListing {
        var result = SubtreeListing()
        // Level-by-level so sibling expanded directories list in parallel
        // (a re-activated tree with many open folders used to walk them one
        // by one on the visible listing lane).
        var level: [URL] = [start]
        while !level.isEmpty {
            if isCancelled() { return SubtreeListing() }
            let outcomes = childrenBatch(level)
            var next: [URL] = []
            for (offset, outcome) in outcomes.enumerated() {
                let dir = level[offset]
                switch outcome {
                case .success(let children):
                    result.listed[dir.path] = children
                    for child in children where child.isDirectory && expanded.contains(child.url.path) {
                        next.append(child.url)
                    }
                case .failure:
                    result.failed.insert(dir.path)
                }
            }
            level = next
        }
        return result
    }

    /// Bounds for the flat (non-tree) file list: every file under the root in
    /// one bounded walk so the toggle can never trigger an unbounded scan.
    static let flatListMaxEntries = 4000
    static let flatListMaxDepth = 12

    /// Depth-first walk collecting every file under `root` (hidden names and
    /// symlinks skipped), bounded by entry / depth caps. Sorted by file name
    /// then full path so the flat list reads alphabetically regardless of
    /// directory.
    static func scanFlat(
        root: URL,
        maxEntries: Int = flatListMaxEntries,
        maxDepth: Int = flatListMaxDepth,
        isHidden: (FileNode) -> Bool = { _ in false },
        isCancelled: () -> Bool = { false }
    ) -> [FileNode] {
        var files: [FileNode] = []
        var level: [(dir: URL, depth: Int)] = [(root, 0)]
        while !level.isEmpty, files.count < maxEntries {
            if isCancelled() { return [] }
            let outcomes = childrenBatch(level.map(\.dir))
            var next: [(dir: URL, depth: Int)] = []
            for (offset, outcome) in outcomes.enumerated() {
                let depth = level[offset].depth
                guard case .success(let children) = outcome else { continue }
                for child in children where !isHidden(child) {
                    if child.isDirectory {
                        if depth + 1 < maxDepth {
                            next.append((child.url, depth + 1))
                        }
                    } else if files.count < maxEntries {
                        files.append(child)
                    }
                }
            }
            level = next
        }
        return files.sorted { lhs, rhs in
            if lhs.name != rhs.name {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return lhs.url.path.localizedStandardCompare(rhs.url.path) == .orderedAscending
        }
    }

    /// Flattens the expanded tree into the visible-row array. Recursing views
    /// inside a `LazyVStack` would defeat its laziness, so the tree shape is
    /// resolved here and the view renders a flat list.
    static func flatten(
        root: URL,
        childrenByDir: [String: [FileNode]],
        expandedDirs: Set<String>,
        failedDirs: Set<String>,
        isHidden: (FileNode) -> Bool = { _ in false }
    ) -> [FileTreeRow] {
        var rows: [FileTreeRow] = []
        // Children pushed in reverse so pop order matches display order.
        var stack: [(FileNode, Int)] =
            (childrenByDir[root.path] ?? []).filter { !isHidden($0) }.reversed().map { ($0, 0) }
        while let (node, depth) = stack.popLast() {
            let path = node.url.path
            let isExpanded = node.isDirectory && expandedDirs.contains(path)
            rows.append(FileTreeRow(kind: .entry(node), depth: depth, isExpanded: isExpanded, id: path))
            guard isExpanded else { continue }
            if failedDirs.contains(path) {
                rows.append(FileTreeRow(
                    kind: .placeholder,
                    depth: depth + 1,
                    isExpanded: false,
                    id: path + "/__placeholder__"
                ))
                continue
            }
            for child in (childrenByDir[path] ?? []).filter({ !isHidden($0) }).reversed() {
                stack.append((child, depth + 1))
            }
        }
        return rows
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "ico", "bmp", "tiff",
    ]

    static func symbolName(for node: FileNode) -> String {
        if node.isDirectory { return "folder.fill" }
        if imageExtensions.contains(node.url.pathExtension.lowercased()) { return "photo" }
        return "doc.text"
    }
}

// MARK: - Model

/// Sidebar file-tree state for one window: lazy per-directory listings,
/// ephemeral expansion, and kqueue watchers on the visible directories.
/// Owned by `WorkspaceStore` (not view `@State`) because the watchers hold
/// fds that need explicit teardown and the sidebar unmounts whole while
/// hidden — `FileTreeView` pauses via `activate`/`deactivate`, and
/// `WorkspaceStore.terminate()` calls `cancel()` as the window-close
/// backstop.
@MainActor
@Observable
final class FileTreeModel {
    private(set) var rootURL: URL?
    private(set) var rows: [FileTreeRow] = []
    /// Per-file `+/−` counts from the same `git diff … HEAD` the status bar
    /// aggregates, keyed by the row id (absolute standardized path). Pushed
    /// by `WorkspaceStore` on the status bar's own refresh triggers so the
    /// two can't drift.
    private(set) var gitDiff: [String: GitFileDiff] = [:]
    /// Subtree totals for every ancestor directory of a changed file —
    /// rendered only on COLLAPSED directory rows, so each change surfaces
    /// exactly once along the visible frontier (expanded dirs let their
    /// children carry the numbers).
    private(set) var gitDiffDirTotals: [String: GitFileDiff] = [:]
    /// True when the root itself can't be listed (deleted / unreadable).
    /// Recovers on the next `activate`/`setRoot`, or via the root watcher
    /// if the directory reappears at the same path.
    private(set) var rootError = false
    /// The first root listing is in flight. Cached trees stay visible during
    /// later refreshes, so this is only user-visible when a new root has no
    /// rows yet.
    private(set) var isLoading = false
    var selectedId: String?

    /// "Docs only" filter (prototype `fvDocOnly`): only Markdown / HTML files
    /// plus the directories that contain them. Backed by a bounded pruned-tree
    /// scan so lazy listing never has to walk every directory twice.
    private(set) var docsOnly = false
    /// Number of Markdown / HTML files under the current root — the filter
    /// chip's count (prototype `fvDocCount`).
    private(set) var docCount = 0
    /// Flat (non-tree) list mode: every file under the root as one sorted
    /// list with its relative directory shown beside the name. Purely a
    /// display toggle — selection, preview and watchers stay unchanged.
    private(set) var isFlatList = false
    /// Git-ignored entries for the current root (`git ls-files --others
    /// --ignored --exclude-standard --directory`). Empty / `isRepo == false`
    /// outside a git work tree — then nothing is filtered and the toggle chip
    /// stays hidden.
    private(set) var ignoreSnapshot = GitIgnoreSnapshot()
    /// Show git-ignored files / folders in the tree. Git repos default to
    /// hiding them; the eye chip in the search row flips this.
    private(set) var showIgnored = false
    private var ignoreScanVersion = 0
    private let liveIgnoreScanVersion = OSAllocatedUnfairLock(initialState: 0)
    private(set) var flatNodes: [FileNode] = []
    private(set) var isScanningFlat = false
    private var flatScanVersion = 0
    private let liveFlatScanVersion = OSAllocatedUnfairLock(initialState: 0)
    /// A docs-only scan is in flight and no cached tree is available yet.
    private(set) var isScanningDocs = false
    private var docTree: [FileTreeSearch.DocNode] = []
    private var hasDocScan = false
    /// Directories the user expanded inside the docs-only pruned tree. Empty
    /// by default, so the docs view also starts fully collapsed.
    private var docExpandedDirs: Set<String> = []
    private var docScanVersion = 0
    private let liveDocScanVersion = OSAllocatedUnfairLock(initialState: 0)
    /// Last query handed to `runSearch`; replayed when the docs-only filter
    /// flips so results stay scoped to the current filter without the view
    /// re-issuing the query.
    private var currentSearchQuery = ""
    /// Selection revealed while its ancestor listing is still in flight; keeps
    /// `rebuildRows` from dropping it before the row can appear.
    private var pendingRevealSelection: String?

    /// Listing cache, keyed by directory path. Retained across collapse so
    /// `flatten` has data, but every directory is re-listed at the moment it
    /// becomes visible again — kqueue only reports future changes, so a
    /// cache that sat hidden may be stale.
    private var childrenByDir: [String: [FileNode]] = [:]
    private var expandedDirs: Set<String> = []
    /// Expansion recency — newest last. Decides which directories keep their
    /// watcher when the `maxWatchedDirectories` cap bites.
    private var expansionOrder: [String] = []
    /// Expanded directories whose last listing threw; rendered as one
    /// placeholder row. Re-listing is retried whenever the dir is expanded
    /// again or its parent refreshes.
    private var failedDirs: Set<String> = []
    private var watchers: [String: DirectoryWatcher] = [:]
    /// False while the tree isn't showing (workspaces mode / sidebar hidden)
    /// — no watchers run and refreshes are skipped; caches survive.
    private var isMounted = false
    /// True while the window is ordered out (closed-but-alive): the Files
    /// page stays mounted, so `deactivate` never fires — this is the second
    /// reason to drop watchers. Orthogonal to the mount token on purpose:
    /// the view's later `deactivate(token:)` must still match.
    private var isSuspended = false
    private var isActive: Bool { isMounted && !isSuspended }
    /// Bumped by every `activate`; lets a stale `deactivate` be ignored.
    private var activationToken = 0
    /// Cross-thread active mount identity. A queued listing must not touch
    /// disk after the Files page has unmounted, even when its root/version
    /// are otherwise still current.
    private let liveActivationToken = OSAllocatedUnfairLock(initialState: 0)
    /// Root identity epoch — bumped by `resetState`, snapshotted by every
    /// listing, so work launched under the previous root can
    /// never merge into the new root's caches.
    private var rootEpoch = 0
    /// Cross-thread mirror of `rootEpoch` (Codex review): the MainActor
    /// epoch guard alone only stops the MERGE — a queued listing would
    /// still walk the old root's 10k/50k directories to completion on the
    /// shared serial queue, delaying every newer request behind dead
    /// work. The runner's work closure reads this before walking and bails
    /// when the root already moved.
    private let liveRootEpoch = OSAllocatedUnfairLock(initialState: 0)
    /// Latest scheduled listing version per directory. Results merge only
    /// where their version is still current. PER-DIRECTORY on purpose: a
    /// global token would let expanding B drop A's still-flying listing (A
    /// stuck "expanded but empty").
    private var dirListVersions: [String: Int] = [:]
    private var nextDirListVersion = 0
    /// Cross-thread mirror used before queued work starts. Repeated watcher
    /// refreshes for the same subtree coalesce here instead of making the
    /// serial queue walk obsolete 10k/50k-entry directories first.
    private let liveDirListVersions = OSAllocatedUnfairLock(initialState: [String: Int]())

    /// Serial background lane for every filesystem listing. Serial keeps a
    /// burst of watcher events / expands from stacking N concurrent large-
    /// directory walks on the cooperative pool; the version mirror above
    /// drops superseded queued work before it starts.
    private static let listingQueue = DispatchQueue(label: "ygbx-cli.file-tree-listing", qos: .userInitiated)

    /// Separate lane for whole-tree scans (docs tree, flat list, search,
    /// expand-all). Keeping them off `listingQueue` means the visible tree's
    /// root listing / folder expansion can never queue behind a 20k-entry
    /// walk — the UI stays responsive while background scans run.
    private static let scanQueue = DispatchQueue(label: "ygbx-cli.file-tree-scan", qos: .utility)

    /// Lowest-priority lane for the speculative docs-tree scan: never queued
    /// in front of a search / flat-list / expand-all the user just asked for.
    private static let docsScanQueue = DispatchQueue(label: "ygbx-cli.file-tree-docs", qos: .utility)

    /// How listings execute. Production uses `listingQueue`; tests inject a
    /// synchronous runner so model assertions stay deterministic.
    var listingRunner: (
        _ work: @escaping @Sendable () -> FileTreeLister.SubtreeListing,
        _ apply: @escaping @MainActor (FileTreeLister.SubtreeListing) -> Void
    ) -> Void = { work, apply in
        listingQueue.async {
            let result = work()
            DispatchQueue.main.async { apply(result) }
        }
    }

    /// Roots must resolve symlinks: shells report the *logical* cwd over
    /// OSC 7, but `contentsOfDirectory(at:)` refuses to traverse a URL whose
    /// last component is a symlink (ENOTDIR) — verified on macOS 15/26; an
    /// `isDirectory: true` hint does NOT help — which would strand the tree
    /// on "Folder unavailable" for any symlinked project dir. Resolving also
    /// realpaths the prefix, and the trailing `.standardizedFileURL` strips
    /// `/private` the same way child listings do, so root and child keys
    /// converge on one canonical form (`canonicalDiskPath`, shared with the
    /// CLI's workspace matching).
    private static func canonicalRoot(_ url: URL) -> URL {
        canonicalDiskPath(url)
    }

    /// Root + 63 most recently expanded directories. Keeps the fd budget
    /// trivial next to the default 256 soft limit; over-cap directories
    /// still refresh whenever they're re-listed on expansion.
    static let maxWatchedDirectories = 64

    /// Number of live kqueue watchers — exposed for tests.
    var watchedDirectoryCount: Int { watchers.count }

    /// Whether the tree is the mounted, visible surface right now — the
    /// authoritative "is it showing" predicate, maintained by the mount
    /// lifecycle itself (activate/deactivate). Callers gating side work
    /// (the git-diff fetch) read this instead of re-deriving sidebar
    /// content+mode+visibility shallowly.
    var isShowing: Bool { isActive }

    /// Entering files mode (or the sidebar remounting). Shows any cached rows
    /// immediately, schedules an off-main refresh of the visible subtree,
    /// and arms watchers.
    /// Returns an activation token; `deactivate(token:)` ignores stale tokens
    /// so an animated unmount's late `onDisappear` can't kill the watchers a
    /// newer mount just armed (the shared-state clobber M5.mmmm refcounted).
    @discardableResult
    func activate(root: URL?) -> Int {
        activationToken += 1
        let token = activationToken
        liveActivationToken.withLock { $0 = token }
        isMounted = true
        let root = root.map(Self.canonicalRoot)
        if rootURL?.path != root?.path {
            resetState(to: root)
        }
        scheduleListing(start: rootURL)
        scheduleIgnoreScan()
        rebuildRows()
        // The docs tree scan is deferred until the root listing lands (see
        // `applyListing`): the first paint only waits for one directory read,
        // never a whole-repo walk.
        if isFlatList, rootURL != nil { scheduleFlatScan() }
        return token
    }

    /// Leaving files mode (toggle back / sidebar hidden). Drops every
    /// watcher; caches and expansion survive so re-entry is instant.
    /// Pass the token `activate` returned to make the call a no-op when a
    /// newer activation superseded it; nil deactivates unconditionally.
    func deactivate(token: Int? = nil) {
        if let token, token != activationToken { return }
        isMounted = false
        liveActivationToken.withLock { $0 = 0 }
        isLoading = false
        isSearching = false
        searchVersion += 1
        let version = searchVersion
        liveSearchVersion.withLock { $0 = version }
        cancelAllWatchers()
    }

    /// Window ordered out: drop the kqueue watchers (up to 64 fds) and stop
    /// re-listing on disk churn nobody can see. Rows and expansion survive.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        isLoading = false
        cancelAllWatchers()
    }

    /// Window back on screen: re-arm and re-list, exactly like a fresh mount.
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        guard isMounted else { return }
        scheduleListing(start: rootURL)
        scheduleIgnoreScan()
        rebuildRows()
    }

    /// Full teardown for `WorkspaceStore.terminate()`.
    func cancel() {
        deactivate()
        resetState(to: nil)
        rows = []
    }

    /// Active-workspace switch or cwd drift. Same path is a no-op; a new
    /// path clears expansion/caches/selection and re-lists.
    func setRoot(_ url: URL?) {
        let url = url.map(Self.canonicalRoot)
        guard rootURL?.path != url?.path else { return }
        resetState(to: url)
        guard isActive else {
            // Keep the model self-consistent while paused — the old root's
            // rows must not survive under the new `rootURL`.
            if !rows.isEmpty { rows = [] }
            return
        }
        scheduleListing(start: rootURL)
        scheduleIgnoreScan()
        rebuildRows()
        if isFlatList, rootURL != nil { scheduleFlatScan() }
    }

    /// Switch between the tree and the flat file list. Entering flat mode
    /// kicks off a bounded off-main scan; leaving it restores the tree with
    /// its expansion state untouched.
    func setFlatList(_ enabled: Bool) {
        guard isFlatList != enabled else { return }
        isFlatList = enabled
        if enabled {
            scheduleFlatScan()
        } else {
            flatScanVersion += 1
            let version = flatScanVersion
            liveFlatScanVersion.withLock { $0 = version }
            isScanningFlat = false
        }
        rebuildRows()
    }

    /// How flat-list scans execute; tests inject a synchronous runner.
    var flatScanRunner: (
        _ work: @escaping @Sendable () -> [FileNode],
        _ apply: @escaping @MainActor ([FileNode]) -> Void
    ) -> Void = { work, apply in
        scanQueue.async {
            let result = work()
            DispatchQueue.main.async { apply(result) }
        }
    }

    private func scheduleFlatScan() {
        guard let root = rootURL, !rootError else {
            flatNodes = []
            isScanningFlat = false
            return
        }
        flatScanVersion += 1
        let version = flatScanVersion
        liveFlatScanVersion.withLock { $0 = version }
        let epoch = rootEpoch
        let liveEpoch = liveRootEpoch
        let liveVersion = liveFlatScanVersion
        let hiddenCheck = makeHiddenCheck()
        isScanningFlat = true
        flatScanRunner({
            let cancelled: () -> Bool = {
                liveEpoch.withLock({ $0 }) != epoch || liveVersion.withLock({ $0 }) != version
            }
            guard !cancelled() else { return [] }
            return FileTreeLister.scanFlat(root: root, isHidden: hiddenCheck, isCancelled: cancelled)
        }, { [weak self] nodes in
            self?.applyFlatScan(nodes, epoch: epoch, version: version)
        })
    }

    private func applyFlatScan(_ nodes: [FileNode], epoch: Int, version: Int) {
        guard epoch == rootEpoch, version == flatScanVersion else { return }
        isScanningFlat = false
        flatNodes = nodes
        if isFlatList { rebuildRows() }
    }

    /// Toggle the "Docs only" filter. Enabling switches to the cached pruned
    /// doc tree with every directory collapsed (same default as the normal
    /// tree); disabling restores the normal lazy tree with its previous
    /// expansion state untouched.
    func setDocsOnly(_ enabled: Bool) {
        guard docsOnly != enabled else { return }
        docsOnly = enabled
        docExpandedDirs.removeAll()
        if enabled && !hasDocScan { scheduleDocScan() }
        rebuildRows()
        if !currentSearchQuery.isEmpty { runSearch(currentSearchQuery) }
    }

    /// True when at least one folder is open (normal or docs-only tree) —
    /// drives the toolbar fold toggle's icon / action.
    var hasExpandedDirectories: Bool {
        if isFlatList { return false }
        return docsOnly ? !docExpandedDirs.isEmpty : !expandedDirs.isEmpty
    }

    /// A fold toggle exists when something is expanded or a closed folder
    /// row is visible to open.
    var canToggleFoldAll: Bool {
        if isFlatList { return false }
        if hasExpandedDirectories { return true }
        return rows.contains { row in
            guard case .entry(let node) = row.kind else { return false }
            return node.isDirectory
        }
    }

    /// One toolbar button for "collapse all" / "expand all": when any folder
    /// is open it closes them all (selection stays pinned — see
    /// `rebuildRows`); when everything is collapsed it expands the whole tree
    /// off-main (bounded by `FileTreeLister.expandAll` caps). Docs-only mode
    /// uses its in-memory pruned tree and expands instantly.
    func toggleFoldAll() {
        guard rootURL != nil, !rootError, isActive, !isFlatList else { return }
        if docsOnly {
            if docExpandedDirs.isEmpty {
                docExpandedDirs = Set(Self.docDirectoryPaths(docTree))
            } else {
                docExpandedDirs.removeAll()
            }
            rebuildRows()
            return
        }
        if !expandedDirs.isEmpty {
            expandedDirs.removeAll()
            expansionOrder.removeAll()
            expandAllVersion += 1
            isExpandingAll = false
            rebuildRows()
            return
        }
        guard !isExpandingAll, let root = rootURL else { return }
        isExpandingAll = true
        expandAllVersion += 1
        let version = expandAllVersion
        let epoch = rootEpoch
        let token = activationToken
        let liveEpoch = liveRootEpoch
        let liveToken = liveActivationToken
        let hiddenCheck = makeHiddenCheck()
        expandAllRunner({
            let cancelled: () -> Bool = {
                liveEpoch.withLock({ $0 }) != epoch || liveToken.withLock({ $0 }) != token
            }
            guard !cancelled() else { return FileTreeLister.ExpandAllListing() }
            return FileTreeLister.expandAll(root: root, isHidden: hiddenCheck, isCancelled: cancelled)
        }, { [weak self] result in
            self?.applyExpandAll(result, epoch: epoch, token: token, version: version)
        })
    }

    private func applyExpandAll(
        _ result: FileTreeLister.ExpandAllListing,
        epoch: Int,
        token: Int,
        version: Int
    ) {
        guard epoch == rootEpoch, version == expandAllVersion else { return }
        isExpandingAll = false
        guard isActive, token == activationToken,
              liveActivationToken.withLock({ $0 }) == token,
              !docsOnly,
              rootURL != nil
        else { return }
        let paths = Set(result.listed.keys).union(result.failed)
        nextDirListVersion += 1
        let listVersion = nextDirListVersion
        for path in paths { dirListVersions[path] = listVersion }
        liveDirListVersions.withLock { versions in
            for path in paths { versions[path] = listVersion }
        }
        expandedDirs = result.expanded
        // Deepest first so `syncWatchers`' reversed prefix prioritises the
        // shallow directories when there are more than the watcher cap.
        expansionOrder = expandedDirs.sorted { lhs, rhs in
            let ld = lhs.split(separator: "/").count
            let rd = rhs.split(separator: "/").count
            return ld != rd ? ld > rd : lhs < rhs
        }
        applyListing(
            FileTreeLister.SubtreeListing(listed: result.listed, failed: result.failed),
            epoch: epoch,
            version: listVersion
        )
        rebuildRows()
    }

    /// Toggle showing git-ignored entries (prototype eye chip). Flipping it
    /// invalidates every derived view — rows, docs tree/count, flat list and
    /// the active search — so all of them read the same filtered tree.
    func setShowIgnored(_ enabled: Bool) {
        guard showIgnored != enabled else { return }
        showIgnored = enabled
        if docsOnly || hasDocScan || isScanningDocs { scheduleDocScan() }
        if isFlatList { scheduleFlatScan() }
        rebuildRows()
        if !currentSearchQuery.isEmpty { runSearch(currentSearchQuery) }
    }

    var isGitRepository: Bool { ignoreSnapshot.isRepo }
    var ignoredCount: Int { ignoreSnapshot.isRepo ? ignoreSnapshot.count : 0 }

    /// Whether `node` is hidden by the active git-ignore filter.
    func isHiddenByIgnoredFilter(_ node: FileNode) -> Bool {
        guard ignoreSnapshot.isRepo, !showIgnored, let rootPath = rootURL?.path else { return false }
        return ignoreSnapshot.isIgnored(absolutePath: node.url.path, rootPath: rootPath)
    }

    /// Whether `node` is git-ignored regardless of the toggle — drives the
    /// dimmed row + 「忽略」 tag while ignored entries are shown.
    func isIgnoredNode(_ node: FileNode) -> Bool {
        guard ignoreSnapshot.isRepo, let rootPath = rootURL?.path else { return false }
        return ignoreSnapshot.isIgnored(absolutePath: node.url.path, rootPath: rootPath)
    }

    /// Hidden-predicate snapshot for one background walk (search / docs /
    /// flat / expand-all) so the whole walk sees one consistent filter.
    private func makeHiddenCheck() -> @Sendable (FileNode) -> Bool {
        guard ignoreSnapshot.isRepo, !showIgnored, let rootPath = rootURL?.path else {
            return { @Sendable _ in false }
        }
        let snapshot = ignoreSnapshot
        return { @Sendable node in snapshot.isIgnored(absolutePath: node.url.path, rootPath: rootPath) }
    }

    private static func docDirectoryPaths(_ nodes: [FileTreeSearch.DocNode]) -> [String] {
        var out: [String] = []
        for item in nodes where item.node.isDirectory {
            out.append(item.node.url.path)
            out.append(contentsOf: docDirectoryPaths(item.children))
        }
        return out
    }

    func toggleExpanded(_ node: FileNode) {
        guard node.isDirectory else { return }
        let path = node.url.path
        if docsOnly {
            if docExpandedDirs.contains(path) {
                docExpandedDirs.remove(path)
            } else {
                docExpandedDirs.insert(path)
            }
            rebuildRows()
            return
        }
        if expandedDirs.contains(path) {
            expandedDirs.remove(path)
            expansionOrder.removeAll { $0 == path }
            rebuildRows()
            return
        }
        // Not in `expandedDirs` ⟹ not in `expansionOrder` — the two are
        // kept in lockstep — so a plain append suffices.
        expandedDirs.insert(path)
        expansionOrder.append(path)
        // The row expands immediately; children appear when the background
        // listing lands.
        scheduleListing(start: node.url)
        rebuildRows()
    }

    // MARK: - Fuzzy search (files panel top bar)

    /// Best matches for the last `runSearch` query (empty when no query or a
    /// scan is still in flight for the first time).
    private(set) var searchHits: [FileTreeSearch.Hit] = []
    /// Parsed form of the active search query (path-direct vs fuzzy). The
    /// view uses it to render the path-mode meta strip / outside-project
    /// fallback without re-parsing on every body pass.
    private(set) var searchPathInfo: FilePathQuery = .none
    /// A scan is queued/running for the current query.
    private(set) var isSearching = false
    private var searchVersion = 0
    /// "Expand all folders" walk is in flight (toolbar button disables).
    private(set) var isExpandingAll = false
    private var expandAllVersion = 0
    /// How expand-all walks execute; tests inject a synchronous runner.
    var expandAllRunner: (
        _ work: @escaping @Sendable () -> FileTreeLister.ExpandAllListing,
        _ apply: @escaping @MainActor (FileTreeLister.ExpandAllListing) -> Void
    ) -> Void = { work, apply in
        scanQueue.async {
            let result = work()
            DispatchQueue.main.async { apply(result) }
        }
    }
    private let liveSearchVersion = OSAllocatedUnfairLock(initialState: 0)

    /// How scans execute. Production shares the listing lane (a search walk
    /// must not stack behind nothing, nor race the visible tree's fds);
    /// tests inject a synchronous runner.
    var searchRunner: (
        _ work: @escaping @Sendable () -> [FileTreeSearch.Hit],
        _ apply: @escaping @MainActor ([FileTreeSearch.Hit]) -> Void
    ) -> Void = { work, apply in
        scanQueue.async {
            let result = work()
            DispatchQueue.main.async { apply(result) }
        }
    }

    /// How docs-only scans execute. Same pattern as `searchRunner`: production
    /// uses the shared listing lane, tests inject a synchronous runner.
    var docScanRunner: (
        _ work: @escaping @Sendable () -> FileTreeSearch.DocScan,
        _ apply: @escaping @MainActor (FileTreeSearch.DocScan) -> Void
    ) -> Void = { work, apply in
        docsScanQueue.async {
            let result = work()
            DispatchQueue.main.async { apply(result) }
        }
    }

    /// How the git-ignore snapshot is fetched. Tests inject a synchronous
    /// runner returning a synthetic snapshot instead of spawning git.
    var gitIgnoreRunner: (
        _ work: @escaping @Sendable () -> GitIgnoreSnapshot,
        _ apply: @escaping @MainActor (GitIgnoreSnapshot) -> Void
    ) -> Void = { work, apply in
        scanQueue.async {
            let snapshot = work()
            DispatchQueue.main.async { apply(snapshot) }
        }
    }

    /// The actual snapshot lookup — tests swap this for a synthetic snapshot.
    var gitIgnoreFetcher: @Sendable (URL) -> GitIgnoreSnapshot = { FileTreeGitIgnore.fetch(root: $0) }

    /// Refresh the ignore snapshot off-main (activation, root switch, root
    /// watcher events). Version + epoch guards drop stale results.
    private func scheduleIgnoreScan() {
        guard isActive, let root = rootURL, !rootError else { return }
        ignoreScanVersion += 1
        let version = ignoreScanVersion
        liveIgnoreScanVersion.withLock { $0 = version }
        let epoch = rootEpoch
        let liveEpoch = liveRootEpoch
        let liveVersion = liveIgnoreScanVersion
        let fetcher = gitIgnoreFetcher
        gitIgnoreRunner({
            let cancelled: () -> Bool = {
                liveEpoch.withLock({ $0 }) != epoch || liveVersion.withLock({ $0 }) != version
            }
            guard !cancelled() else { return GitIgnoreSnapshot() }
            return fetcher(root)
        }, { [weak self] snapshot in
            self?.applyIgnoreSnapshot(snapshot, epoch: epoch, version: version)
        })
    }

    private func applyIgnoreSnapshot(_ snapshot: GitIgnoreSnapshot, epoch: Int, version: Int) {
        guard epoch == rootEpoch, version == ignoreScanVersion, isActive else { return }
        guard ignoreSnapshot != snapshot else { return }
        ignoreSnapshot = snapshot
        if docsOnly || hasDocScan || isScanningDocs { scheduleDocScan() }
        if isFlatList { scheduleFlatScan() }
        rebuildRows()
        if !currentSearchQuery.isEmpty { runSearch(currentSearchQuery) }
    }

    /// Point the search at `query`; empty clears the results without a scan.
    /// Superseded scans drop before touching disk (same version-mirror trick
    /// as `scheduleListing`) so fast typing never queues dead walks.
    func runSearch(_ query: String) {
        searchVersion += 1
        let version = searchVersion
        liveSearchVersion.withLock { $0 = version }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        currentSearchQuery = trimmed
        let repoRoot = rootURL?.standardizedFileURL.path ?? ""
        searchPathInfo = trimmed.isEmpty ? .none : FilePathQuery.parse(trimmed, repoRoot: repoRoot)
        guard !trimmed.isEmpty, let root = rootURL, !rootError else {
            searchHits = []
            isSearching = false
            return
        }
        if searchPathInfo.mode == .outside {
            searchHits = []
            isSearching = false
            return
        }
        isSearching = true
        let epoch = rootEpoch
        let activeToken = activationToken
        let liveActivation = liveActivationToken
        let liveEpoch = liveRootEpoch
        let liveSearch = liveSearchVersion
        let docsOnlySnapshot = docsOnly
        let hiddenCheck = makeHiddenCheck()
        searchRunner({
            let cancelled: () -> Bool = {
                liveActivation.withLock({ $0 }) != activeToken
                    || liveEpoch.withLock({ $0 }) != epoch
                    || liveSearch.withLock({ $0 }) != version
            }
            guard !cancelled() else { return [] }
            let perfSpan = PerfTracer.begin("filetree.search")
            defer { PerfTracer.end(perfSpan) }
            return FileTreeSearch.scan(
                root: root,
                query: trimmed,
                docsOnly: docsOnlySnapshot,
                isHidden: hiddenCheck,
                isCancelled: cancelled
            )
        }, { [weak self] hits in
            self?.applySearch(hits, epoch: epoch, version: version)
        })
    }

    private func applySearch(_ hits: [FileTreeSearch.Hit], epoch: Int, version: Int) {
        guard epoch == rootEpoch, version == searchVersion, isActive else { return }
        isSearching = false
        searchHits = hits
    }

    /// Expand every ancestor of `url` (root → target) and select it — the
    /// search result's "click to locate in the tree" (prototype `ftReveal`).
    /// Directories already expanded keep their listings; the cascade starts
    /// at the topmost newly expanded one, so nothing visible is re-walked.
    func reveal(_ url: URL) {
        guard let root = rootURL else { return }
        let rootPath = root.path
        let target = url.standardizedFileURL.path
        guard target.hasPrefix(rootPath + "/") else { return }
        // Revealing a git-ignored file (e.g. "locate current file" on an
        // ignored preview) flips the filter on so its row can actually show.
        if ignoreSnapshot.isRepo, !showIgnored,
           ignoreSnapshot.isIgnored(absolutePath: target, rootPath: rootPath) {
            setShowIgnored(true)
        }
        if isFlatList {
            selectedId = target
            pendingRevealSelection = nil
            rebuildRows()
            return
        }
        if docsOnly {
            // The doc tree starts collapsed; expand the ancestor chain so the
            // revealed row is actually visible.
            var dir = (target as NSString).deletingLastPathComponent
            while dir.hasPrefix(rootPath + "/") {
                docExpandedDirs.insert(dir)
                dir = (dir as NSString).deletingLastPathComponent
            }
            selectedId = target
            rebuildRows()
            return
        }
        // Root → leaf chain of directories strictly between root and target.
        var chain: [String] = []
        var dir = (target as NSString).deletingLastPathComponent
        while dir.hasPrefix(rootPath + "/") {
            chain.append(dir)
            dir = (dir as NSString).deletingLastPathComponent
        }
        chain.reverse()
        var firstNew: String?
        for path in chain where !expandedDirs.contains(path) {
            expandedDirs.insert(path)
            expansionOrder.append(path)
            if firstNew == nil { firstNew = path }
        }
        selectedId = target
        if let firstNew {
            scheduleListing(start: URL(fileURLWithPath: firstNew))
            pendingRevealSelection = rows.contains(where: { $0.id == target }) ? nil : target
        } else {
            // Nothing new to list — the cached tree is authoritative now.
            pendingRevealSelection = nil
        }
        rebuildRows()
    }

    private func applyListing(
        _ listing: FileTreeLister.SubtreeListing,
        epoch: Int,
        version: Int
    ) {
        guard epoch == rootEpoch, isActive else { return }
        var changed = false
        var needsPrune = false
        let rootPath = rootURL?.path
        for (path, children) in listing.listed {
            guard dirListVersions[path] == version else { continue }
            let previous = childrenByDir[path]
            if previous != children {
                childrenByDir[path] = children
                changed = true
                if let previous {
                    let kept = Set(children.map(\.id))
                    if previous.contains(where: { !kept.contains($0.id) }) {
                        needsPrune = true
                    }
                }
            }
            if failedDirs.remove(path) != nil { changed = true }
            if path == rootPath {
                if rootError { rootError = false; changed = true }
                isLoading = false
            }
        }
        for path in listing.failed {
            guard dirListVersions[path] == version else { continue }
            if childrenByDir.removeValue(forKey: path) != nil { changed = true }
            needsPrune = true
            if path == rootPath {
                if !rootError { rootError = true; changed = true }
                isLoading = false
                failedDirs.remove(path)
            } else if failedDirs.insert(path).inserted {
                changed = true
            }
        }
        // Re-expanding or refreshing a cached directory usually lands an
        // identical listing — skip the prune walk, row rebuild, and watcher
        // re-sync entirely then.
        guard changed else {
            resolvePendingRevealSelection(after: listing)
            return
        }
        if needsPrune { pruneUnreachable() }
        // The docs tree is a lazy scan: it only runs while the Docs filter is
        // actually on (or when the user flips it on). Opening the file tree
        // never pays for a whole-repo walk.
        if let rootPath,
           listing.listed[rootPath] != nil || listing.failed.contains(rootPath) {
            if docsOnly {
                scheduleDocScan()
            } else if hasDocScan || isScanningDocs {
                invalidateDocScan()
            }
            if isFlatList { scheduleFlatScan() }
        }
        rebuildRows()
        resolvePendingRevealSelection(after: listing)
    }

    /// A reveal request is resolved once its target row shows up, or once
    /// the target's direct parent listing comes back authoritatively without
    /// it (deleted / failed path → drop the selection like any vanished file).
    private func resolvePendingRevealSelection(after listing: FileTreeLister.SubtreeListing) {
        guard let pending = pendingRevealSelection else { return }
        if rows.contains(where: { $0.id == pending }) {
            pendingRevealSelection = nil
            return
        }
        let parent = (pending as NSString).deletingLastPathComponent
        guard listing.listed[parent] != nil || listing.failed.contains(parent) else { return }
        pendingRevealSelection = nil
        if selectedId == pending { selectedId = nil }
        rebuildRows()
    }

    /// Latest per-file diff for the current root. Filters to paths under the
    /// root and pre-computes ancestor-directory totals; no-ops when nothing
    /// changed so the per-prompt refresh doesn't re-render the tree.
    func applyGitDiff(_ diffs: [String: GitFileDiff]) {
        // No root ⟹ the diff dicts are already empty: `resetState` (the only
        // rootURL writer) clears them in the same synchronous call.
        guard let rootPath = rootURL?.path else { return }
        let prefix = rootPath + "/"
        var files: [String: GitFileDiff] = [:]
        var totals: [String: GitFileDiff] = [:]
        for (path, counts) in diffs where path.hasPrefix(prefix) {
            files[path] = counts
            var dir = (path as NSString).deletingLastPathComponent
            while dir != rootPath, dir.hasPrefix(prefix) {
                var t = totals[dir] ?? GitFileDiff(insertions: 0, deletions: 0)
                t.insertions += counts.insertions
                t.deletions += counts.deletions
                totals[dir] = t
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        if files != gitDiff { gitDiff = files }
        if totals != gitDiffDirTotals { gitDiffDirTotals = totals }
    }

    /// Watcher callback (also driven directly by tests): re-list this visible
    /// directory and its expanded descendants on the background lane.
    func refresh(dirPath: String) {
        guard isActive, let rootPath = rootURL?.path else { return }
        guard dirPath == rootPath || childrenByDir[dirPath] != nil || expandedDirs.contains(dirPath)
        else { return }
        if dirPath == rootPath { scheduleIgnoreScan() }
        scheduleListing(start: URL(fileURLWithPath: dirPath))
    }

    /// Force an immediate re-list of the visible tree + derived scans after a
    /// local mutation (rename / move to trash) instead of waiting for kqueue.
    func refreshNow() {
        guard isActive else { return }
        scheduleListing(start: rootURL)
        scheduleIgnoreScan()
        if isFlatList { scheduleFlatScan() }
        if docsOnly || hasDocScan || isScanningDocs { scheduleDocScan() }
    }

    /// Keep selection / expansion / cached listings aligned after an in-app
    /// rename (file or folder) before the fresh listing lands.
    func noteRenamed(from oldURL: URL, to newURL: URL) {
        guard let rootPath = rootURL?.standardizedFileURL.path else { return }
        let oldPath = oldURL.standardizedFileURL.path
        let newPath = newURL.standardizedFileURL.path
        guard oldPath.hasPrefix(rootPath + "/"), newPath.hasPrefix(rootPath + "/") else { return }
        func remap(_ path: String) -> String? {
            if path == oldPath { return newPath }
            if path.hasPrefix(oldPath + "/") { return newPath + String(path.dropFirst(oldPath.count)) }
            return nil
        }
        if let selected = selectedId, let mapped = remap(selected) { selectedId = mapped }
        if let pending = pendingRevealSelection, let mapped = remap(pending) { pendingRevealSelection = mapped }
        expandedDirs = Set(expandedDirs.map { remap($0) ?? $0 })
        expansionOrder = expansionOrder.map { remap($0) ?? $0 }
        docExpandedDirs = Set(docExpandedDirs.map { remap($0) ?? $0 })
        childrenByDir = childrenByDir.filter { key, _ in
            !(key == oldPath || key.hasPrefix(oldPath + "/"))
        }
        failedDirs = failedDirs.filter { !($0 == oldPath || $0.hasPrefix(oldPath + "/")) }
        childrenByDir.removeValue(forKey: (oldPath as NSString).deletingLastPathComponent)
        refreshNow()
        rebuildRows()
    }

    /// Drop selection / expansion / cache for a path removed locally (moved to
    /// the Trash) before the watcher-driven refresh arrives.
    func noteDeleted(_ url: URL) {
        guard let rootPath = rootURL?.standardizedFileURL.path else { return }
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return }
        if let selected = selectedId, selected == path || selected.hasPrefix(path + "/") {
            selectedId = nil
        }
        if let pending = pendingRevealSelection, pending == path || pending.hasPrefix(path + "/") {
            pendingRevealSelection = nil
        }
        expandedDirs = expandedDirs.filter { !($0 == path || $0.hasPrefix(path + "/")) }
        expansionOrder = expansionOrder.filter { expandedDirs.contains($0) }
        docExpandedDirs = docExpandedDirs.filter { !($0 == path || $0.hasPrefix(path + "/")) }
        childrenByDir = childrenByDir.filter { key, _ in
            !(key == path || key.hasPrefix(path + "/"))
        }
        failedDirs = failedDirs.filter { !($0 == path || $0.hasPrefix(path + "/")) }
        childrenByDir.removeValue(forKey: (path as NSString).deletingLastPathComponent)
        refreshNow()
        rebuildRows()
    }

    // MARK: Internals

    private func resetState(to url: URL?) {
        rootEpoch += 1
        let epoch = rootEpoch
        liveRootEpoch.withLock { $0 = epoch }
        dirListVersions.removeAll()
        liveDirListVersions.withLock { $0.removeAll() }
        nextDirListVersion = 0
        rootURL = url
        rootError = false
        isLoading = false
        selectedId = nil
        childrenByDir.removeAll()
        expandedDirs.removeAll()
        expansionOrder.removeAll()
        failedDirs.removeAll()
        gitDiff.removeAll()
        gitDiffDirTotals.removeAll()
        ignoreScanVersion += 1
        let ignoreVersion = ignoreScanVersion
        liveIgnoreScanVersion.withLock { $0 = ignoreVersion }
        ignoreSnapshot = GitIgnoreSnapshot()
        showIgnored = false
        searchHits = []
        isSearching = false
        currentSearchQuery = ""
        searchPathInfo = .none
        searchVersion += 1
        let searchV = searchVersion
        liveSearchVersion.withLock { $0 = searchV }
        invalidateDocScan()
        docExpandedDirs.removeAll()
        flatScanVersion += 1
        let flatVersion = flatScanVersion
        liveFlatScanVersion.withLock { $0 = flatVersion }
        flatNodes = []
        isScanningFlat = false
        pendingRevealSelection = nil
        expandAllVersion += 1
        isExpandingAll = false
    }

    /// Drops the cached docs tree and cancels any in-flight docs scan, so the
    /// next Docs-filter toggle rescans lazily instead of reusing stale data.
    private func invalidateDocScan() {
        docScanVersion += 1
        let version = docScanVersion
        liveDocScanVersion.withLock { $0 = version }
        docTree = []
        docCount = 0
        hasDocScan = false
        isScanningDocs = false
    }

    /// Off-main scan of the pruned Markdown / HTML tree. Version + root epoch
    /// guards drop stale results the same way `scheduleListing` does.
    private func scheduleDocScan() {
        guard let root = rootURL, !rootError else {
            docTree = []
            docCount = 0
            hasDocScan = false
            isScanningDocs = false
            return
        }
        docScanVersion += 1
        let version = docScanVersion
        liveDocScanVersion.withLock { $0 = version }
        let epoch = rootEpoch
        let liveEpoch = liveRootEpoch
        let liveVersion = liveDocScanVersion
        let hiddenCheck = makeHiddenCheck()
        isScanningDocs = true
        docScanRunner({
            let cancelled: () -> Bool = {
                liveEpoch.withLock({ $0 }) != epoch || liveVersion.withLock({ $0 }) != version
            }
            guard !cancelled() else { return FileTreeSearch.DocScan(tree: [], count: 0) }
            return FileTreeSearch.scanDocs(root: root, isHidden: hiddenCheck, isCancelled: cancelled)
        }, { [weak self] scan in
            self?.applyDocScan(scan, epoch: epoch, version: version)
        })
    }

    private func applyDocScan(_ scan: FileTreeSearch.DocScan, epoch: Int, version: Int) {
        guard epoch == rootEpoch, version == docScanVersion else { return }
        isScanningDocs = false
        docTree = scan.tree
        docCount = scan.count
        hasDocScan = true
        if docsOnly { rebuildRows() }
    }

    /// Schedule one directory plus every expanded descendant beneath it.
    /// All filesystem calls stay on `listingQueue`; only version-checked
    /// cache/state merging returns to the main actor.
    private func scheduleListing(start: URL?) {
        guard let start, let rootPath = rootURL?.path else { return }
        let startPath = start.path
        let prefix = startPath.hasSuffix("/") ? startPath : startPath + "/"
        let expandedSnapshot = expandedDirs
        var affectedPaths = Set(expandedSnapshot.filter { $0.hasPrefix(prefix) })
        affectedPaths.insert(startPath)
        let affectedSnapshot = affectedPaths

        nextDirListVersion += 1
        let version = nextDirListVersion
        for path in affectedSnapshot { dirListVersions[path] = version }
        liveDirListVersions.withLock { versions in
            for path in affectedSnapshot { versions[path] = version }
        }
        if startPath == rootPath, childrenByDir[rootPath] == nil {
            isLoading = true
        }

        let epoch = rootEpoch
        let activeToken = activationToken
        let liveActivation = liveActivationToken
        let liveEpoch = liveRootEpoch
        let liveVersions = liveDirListVersions
        listingRunner({
            let cancelled: () -> Bool = {
                liveActivation.withLock({ $0 }) != activeToken
                    || liveEpoch.withLock({ $0 }) != epoch
                    || liveVersions.withLock({ $0[startPath] }) != version
            }
            guard !cancelled() else { return FileTreeLister.SubtreeListing() }
            let perfSpan = PerfTracer.begin("filetree.list")
            defer { PerfTracer.end(perfSpan) }
            return FileTreeLister.listSubtree(
                start: start,
                expanded: expandedSnapshot,
                isCancelled: cancelled
            )
        }, { [weak self] listing in
            self?.applyListing(listing, epoch: epoch, version: version)
        })
    }

    /// Drops cache/expansion/failure state for directories no longer
    /// reachable from the root through the current cache — a deleted
    /// subtree must not keep stale rows (or, via `syncWatchers`, fds) alive.
    private func pruneUnreachable() {
        // No root ⟹ every cache is already empty (only `resetState` clears
        // them, and it nils the root in the same call; nothing populates a
        // cache without a root). So there's nothing to prune here.
        guard let rootPath = rootURL?.path else { return }
        var reachable: Set<String> = [rootPath]
        var stack: [String] = [rootPath]
        while let dir = stack.popLast() {
            for child in childrenByDir[dir] ?? [] where child.isDirectory {
                let path = child.url.path
                if reachable.insert(path).inserted {
                    stack.append(path)
                }
            }
        }
        childrenByDir = childrenByDir.filter { reachable.contains($0.key) }
        expandedDirs = expandedDirs.filter { reachable.contains($0) }
        expansionOrder = expansionOrder.filter { expandedDirs.contains($0) }
        failedDirs = failedDirs.filter { reachable.contains($0) }
        dirListVersions = dirListVersions.filter { reachable.contains($0.key) }
        let reachableSnapshot = reachable
        liveDirListVersions.withLock { versions in
            versions = versions.filter { reachableSnapshot.contains($0.key) }
        }
    }

    /// Aligns live watchers with what's on screen: the root, plus the most
    /// recently expanded visible directories under the cap. `start()` is
    /// idempotent and retries a failed attach, so re-syncing also heals a
    /// watcher whose directory briefly disappeared.
    private func syncWatchers() {
        guard isActive, let rootPath = rootURL?.path else {
            cancelAllWatchers()
            return
        }
        var desired: Set<String> = [rootPath]
        if !rootError {
            // The visible expanded dirs are exactly the expanded directory
            // rows just emitted — `rebuildRows` tail-calls syncWatchers, so
            // `rows` is always fresh here and no separate tree walk is
            // needed.
            let visible = Set(rows.compactMap { row -> String? in
                guard case .entry(let node) = row.kind, node.isDirectory, row.isExpanded
                else { return nil }
                return node.url.path
            })
            desired.formUnion(
                expansionOrder.reversed()
                    .filter { visible.contains($0) }
                    .prefix(Self.maxWatchedDirectories - 1)
            )
        }
        for (path, watcher) in watchers where !desired.contains(path) {
            watcher.cancel()
            watchers.removeValue(forKey: path)
        }
        for path in desired {
            if let existing = watchers[path] {
                existing.start()
            } else {
                let watcher = DirectoryWatcher(directory: URL(fileURLWithPath: path)) { [weak self] in
                    self?.refresh(dirPath: path)
                }
                watcher.start()
                watchers[path] = watcher
            }
        }
    }

    /// Drop every live watcher (each owns a kqueue fd) — shared by
    /// `deactivate()` and the no-root guard in `syncWatchers()`.
    private func cancelAllWatchers() {
        for watcher in watchers.values { watcher.cancel() }
        watchers.removeAll()
    }

    private func rebuildRows() {
        // Tail-calling syncWatchers here is the single ordering-enforcement
        // point: the watcher set is derived from `rows`, so the wrong order
        // (sync against stale rows) is unrepresentable at call sites.
        defer { syncWatchers() }
        guard let root = rootURL, !rootError else {
            if !rows.isEmpty { rows = [] }
            if selectedId != nil { selectedId = nil }
            pendingRevealSelection = nil
            return
        }
        let newRows: [FileTreeRow]
        if isFlatList {
            let nodes = (docsOnly ? flatNodes.filter { FileTreeSearch.isDocName($0.name) } : flatNodes)
                .filter { !isHiddenByIgnoredFilter($0) }
            newRows = nodes.map {
                FileTreeRow(kind: .entry($0), depth: 0, isExpanded: false, id: $0.id)
            }
        } else if docsOnly {
            newRows = flattenDocRows(depth: 0, nodes: docTree)
        } else {
            newRows = FileTreeLister.flatten(
                root: root,
                childrenByDir: childrenByDir,
                expandedDirs: expandedDirs,
                failedDirs: failedDirs,
                isHidden: makeHiddenCheck()
            )
        }
        // Skip the assign when nothing changed — `.DS_Store` churn fires the
        // watcher even though the entry is filtered, and an equal-array set
        // would re-render every visible row.
        if newRows != rows { rows = newRows }
        if let selected = selectedId, !newRows.contains(where: { $0.id == selected }) {
            // Hidden under a collapsed folder is not deletion: keep the
            // selection (and preview) pinned to the file so re-expanding or
            // "locate current file" lands back on it. A deleted / filtered-out
            // path is gone from the cached tree and clears as before.
            let heldByReveal = pendingRevealSelection == selected
            if !heldByReveal && !selectionExistsInKnownTree(selected) {
                selectedId = nil
            }
        }
        if let pending = pendingRevealSelection, newRows.contains(where: { $0.id == pending }) {
            pendingRevealSelection = nil
        }
        if selectedId == nil { pendingRevealSelection = nil }
    }

    /// Whether `path` still exists in the tree data we hold — even when its
    /// row is not currently visible because an ancestor is collapsed (or a
    /// docs-only directory is closed).
    private func selectionExistsInKnownTree(_ path: String) -> Bool {
        // Hidden by the git-ignore filter is treated like filtered-out: the
        // row vanished from the effective tree, so selection falls back to
        // the default visible file instead of pinning an invisible row.
        if ignoreSnapshot.isRepo, !showIgnored, let rootPath = rootURL?.path,
           ignoreSnapshot.isIgnored(absolutePath: path, rootPath: rootPath) {
            return false
        }
        if isFlatList { return flatNodes.contains { $0.id == path } }
        if docsOnly { return docTreeContains(path, nodes: docTree) }
        guard let rootPath = rootURL?.path, path.hasPrefix(rootPath + "/") else { return false }
        let parent = (path as NSString).deletingLastPathComponent
        return childrenByDir[parent]?.contains(where: { $0.id == path }) == true
    }

    private func docTreeContains(_ path: String, nodes: [FileTreeSearch.DocNode]) -> Bool {
        for item in nodes {
            if item.node.url.path == path { return true }
            if item.node.isDirectory, docTreeContains(path, nodes: item.children) { return true }
        }
        return false
    }

    /// Flattens the pruned docs tree. Directories start collapsed and expand
    /// only when the user opened them in docs-only mode (`docExpandedDirs`).
    private func flattenDocRows(depth: Int, nodes: [FileTreeSearch.DocNode]) -> [FileTreeRow] {
        var out: [FileTreeRow] = []
        for item in nodes {
            let node = item.node
            // The docs scan already prunes ignored entries; re-check here so
            // flipping the ignore toggle hides rows on the same frame.
            if isHiddenByIgnoredFilter(node) { continue }
            let isExpanded = node.isDirectory && docExpandedDirs.contains(node.url.path)
            out.append(FileTreeRow(kind: .entry(node), depth: depth, isExpanded: isExpanded, id: node.url.path))
            if isExpanded {
                out.append(contentsOf: flattenDocRows(depth: depth + 1, nodes: item.children))
            }
        }
        return out
    }
}
