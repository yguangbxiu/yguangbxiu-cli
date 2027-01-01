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
        let dotGit = path.appendingPathComponent(".git")
        var gitIsDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: dotGit.path, isDirectory: &gitIsDirectory) else { return false }
        // A plain `.git` directory is a main working tree, not a linked
        // worktree — but presence only asks "is the marker still there".
        if gitIsDirectory.boolValue { return true }
        // A linked worktree's `.git` is a pointer file into the main repo's
        // `.git/worktrees/<name>`. A dangling pointer (main repo moved or
        // deleted) means git no longer treats this directory as a worktree,
        // so a leftover file alone must not keep the sidebar row alive.
        guard let gitDir = resolveGitDir(pointerFile: dotGit, relativeTo: path) else { return false }
        var targetIsDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: gitDir.path, isDirectory: &targetIsDirectory)
            && targetIsDirectory.boolValue
    }

    /// What `linkedWorktree(near:)` reports about a directory that sits in a
    /// git *linked* worktree (one produced by `git worktree add`, from any
    /// tool — not just ygbx's own create flow).
    struct LinkedWorktree: Equatable, Sendable {
        /// Top-level dir of the linked worktree (where the `.git` pointer
        /// file lives).
        let root: URL
        /// Main working tree the worktree hangs off — the dir owning the
        /// `<main>/.git/worktrees/<name>` private gitdir.
        let mainRepo: URL
        /// Branch checked out in the worktree, read live from its `HEAD`.
        /// Nil for a detached HEAD or an unreadable file — the worktree
        /// fact stands on its own; the branch only enriches the tooltip.
        let branch: String?
    }

    /// Subprocess-free worktree detection: walk up to the nearest `.git`
    /// entry, and decide from its SHAPE. A directory means the main working
    /// tree (or a plain repo) — not a linked worktree. A pointer file whose
    /// `gitdir:` resolves under `<main>/.git/worktrees/<name>` is git's
    /// on-disk signature for a linked worktree, written by `git worktree
    /// add` and kept correct across `git worktree move`. Submodules share the
    /// pointer-file shape but live under `.git/modules/…`, so the layout
    /// check rejects them without a second probe.
    ///
    /// Cost is a handful of `stat`s plus two small file reads — safe to run
    /// off the main thread on open/restore and on row hover, never a git
    /// subprocess.
    static func linkedWorktree(near cwd: URL, fileManager: FileManager = .default) -> LinkedWorktree? {
        guard let root = worktreeRoot(near: cwd, fileManager: fileManager) else { return nil }
        let dotGit = root.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return nil }
        guard let gitDir = resolveGitDir(pointerFile: dotGit, relativeTo: root),
              let mainRepo = mainRepoDir(forLinkedGitDir: gitDir)
        else { return nil }
        return LinkedWorktree(
            root: root,
            mainRepo: mainRepo,
            branch: branchName(inGitDir: gitDir)
        )
    }

    /// Nearest ancestor of `cwd` (inclusive) holding a `.git` entry. Mirrors
    /// `GitWatcher.worktreeRoot` but takes an injectable `FileManager` for
    /// tests.
    static func worktreeRoot(near cwd: URL, fileManager: FileManager) -> URL? {
        var dir = cwd.standardizedFileURL
        while dir.path != "/" {
            if fileManager.fileExists(atPath: dir.appendingPathComponent(".git").path) {
                return dir
            }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    /// Parses a `.git` pointer file (`gitdir: <path>`, optionally relative —
    /// submodules write `gitdir: ../.git/modules/foo`). Resolves against the
    /// pointer's own directory, never the process cwd.
    static func resolveGitDir(pointerFile: URL, relativeTo base: URL) -> URL? {
        guard let contents = try? String(contentsOf: pointerFile, encoding: .utf8),
              let line = contents.split(whereSeparator: \.isNewline)
                  .first(where: { $0.hasPrefix("gitdir: ") })
        else { return nil }
        let raw = String(line.dropFirst("gitdir: ".count))
            .trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        // Force `base` to be a directory URL before resolving: a path URL
        // without the trailing slash (e.g. a workspace restored from
        // state.json) would otherwise resolve `../` against its parent and
        // land one level too high.
        if raw.hasPrefix("/") {
            return URL(fileURLWithPath: raw).standardizedFileURL
        }
        let baseDir = URL(fileURLWithPath: base.path, isDirectory: true)
        return baseDir.appendingPathComponent(raw).standardizedFileURL
    }

    /// `<main>/.git/worktrees/<name>` ⇔ linked worktree; returns `<main>`.
    /// Bare repositories put the same directory directly under the git dir
    /// (`<bare>.git/worktrees/<name>`), where the git dir itself is the main
    /// repo. Anything else (submodule `modules/<path>` trees, relocated
    /// pointers) returns nil.
    static func mainRepoDir(forLinkedGitDir gitDir: URL, fileManager: FileManager = .default) -> URL? {
        let worktreesDir = gitDir.deletingLastPathComponent()
        guard worktreesDir.lastPathComponent == "worktrees" else { return nil }
        let mainGitDir = worktreesDir.deletingLastPathComponent()
        if mainGitDir.lastPathComponent == ".git" {
            let main = mainGitDir.deletingLastPathComponent()
            return main.path == "/" ? nil : main
        }
        // Bare repository: its git dir is the repo folder itself.
        let head = mainGitDir.appendingPathComponent("HEAD").path
        let objects = mainGitDir.appendingPathComponent("objects").path
        if fileManager.fileExists(atPath: head),
           fileManager.fileExists(atPath: objects) {
            return mainGitDir
        }
        return nil
    }

    /// Branch name from `<gitdir>/HEAD` — `ref: refs/heads/<branch>` → the
    /// branch (slashes kept); a raw hash (detached) or unreadable file → nil.
    static func branchName(inGitDir gitDir: URL) -> String? {
        guard let contents = try? String(
            contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8
        ) else { return nil }
        let line = contents.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        guard let line, line.hasPrefix("ref: refs/heads/") else { return nil }
        let branch = String(line.dropFirst("ref: refs/heads/".count))
        return branch.isEmpty ? nil : branch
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
    /// Test seam for the detection lane — defaults to
    /// `WorktreeDiskProbe.linkedWorktree(near:)`.
    var detectProbe: (@Sendable (URL) -> WorktreeDiskProbe.LinkedWorktree?)?
    /// Test seam — defaults to `Date()`.
    var clock: () -> Date = Date.init

    /// Lanes share the debounce/TTL/cancel machinery but cache independently:
    /// a presence re-check and a "did this folder turn into a worktree"
    /// re-check answer different questions about different paths.
    private func key(_ lane: Lane, _ id: UUID) -> String { "\(lane):\(id.uuidString)" }
    private enum Lane: Hashable { case presence, detection }

    private var tasks: [String: Task<Void, Never>] = [:]
    private var tokens: [String: UUID] = [:]
    private var lastChecked: [String: Date] = [:]

    init() {}

    func hoverStarted(id: UUID, path: URL, onMissing: @escaping @MainActor (UUID) -> Void) {
        let probe = self.probe ?? { WorktreeDiskProbe.isPresent(at: $0) }
        schedule(
            key: key(.presence, id),
            path: path,
            work: probe,
            onDone: { present in if !present { onMissing(id) } }
        )
    }

    /// Detection lane: on hover, re-answers "is `path` inside a linked
    /// worktree?" off-main, with the same debounce + TTL + cancel-on-leave
    /// guarantees as the presence lane. `onResult` fires on main with the
    /// fresh answer (nil = plain directory / main repo / submodule); hovers
    /// inside the TTL reuse the cached answer and report nothing.
    func hoverDetect(
        id: UUID,
        path: URL,
        onResult: @escaping @MainActor (WorktreeDiskProbe.LinkedWorktree?) -> Void
    ) {
        let probe = self.detectProbe ?? { WorktreeDiskProbe.linkedWorktree(near: $0) }
        schedule(key: key(.detection, id), path: path, work: probe, onDone: onResult)
    }

    func hoverEnded(id: UUID) {
        for lane in [Lane.presence, .detection] {
            let k = key(lane, id)
            tasks[k]?.cancel()
            tasks[k] = nil
            tokens[k] = nil
        }
    }

    /// Clears every cached answer and pending probe (tests / teardown).
    func reset() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        tokens.removeAll()
        lastChecked.removeAll()
    }

    /// Shared dispatch: skip inside the TTL cache, coalesce with an in-flight
    /// probe, sleep the debounce, run `work` at utility priority, and deliver
    /// on main only if this exact dispatch still owns the lane.
    private func schedule<T: Sendable>(
        key k: String,
        path: URL,
        work: @escaping @Sendable (URL) -> T,
        onDone: @escaping @MainActor (T) -> Void
    ) {
        if let last = lastChecked[k], clock().timeIntervalSince(last) < ttl {
            return
        }
        if tasks[k] != nil { return }

        let token = UUID()
        tokens[k] = token
        let delay = max(0, debounce)
        tasks[k] = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            let answer = await Task.detached(priority: .utility) { work(path) }.value
            guard !Task.isCancelled, let self else { return }
            self.complete(key: k, token: token, onDone: onDone, answer: answer)
        }
    }

    private func complete<T: Sendable>(
        key k: String,
        token: UUID,
        onDone: @MainActor (T) -> Void,
        answer: T
    ) {
        guard tokens[k] == token else { return }
        tokens[k] = nil
        tasks[k] = nil
        lastChecked[k] = clock()
        onDone(answer)
    }
}

/// Wires a workspace's hover into `WorktreeHoverMonitor`, in one of two lanes:
/// an app-created worktree gets the existence re-check that closes a vanished
/// row straight from the sidebar (no confirm sheet or `git worktree remove` —
/// the row is already gone from disk); a plain local workspace gets the
/// detection re-check, which surfaces the worktree mark when the folder
/// became a linked worktree after it was opened (`git worktree add` run in
/// the terminal, a tool outside ygbx creating it). Both lanes are
/// debounce + TTL cached, so the sidebar still never polls or watches git.
@MainActor
enum SidebarWorktreeHover {
    static func update(
        workspace: Workspace,
        store: WorkspaceStore,
        hovering: Bool,
        monitor: WorktreeHoverMonitor = .shared
    ) {
        if workspace.worktreeParentId == nil, workspace.sshRemoteHost == nil {
            if hovering {
                monitor.hoverDetect(
                    id: workspace.id,
                    path: workspace.rootDirectory
                ) { [weak workspace] info in
                    guard let workspace, workspace.worktreeParentId == nil,
                          workspace.detectedWorktree != info else { return }
                    workspace.detectedWorktree = info
                }
            } else {
                monitor.hoverEnded(id: workspace.id)
            }
            return
        }
        guard workspace.worktreeParentId != nil else { return }
        if hovering {
            monitor.hoverStarted(id: workspace.id, path: workspace.diskPath) { [weak store, weak workspace] _ in
                guard let store, let workspace,
                      workspace.worktreeParentId != nil,
                      store.workspaces.contains(where: { $0.id == workspace.id })
                else { return }
                let label: String = {
                    if let branch = workspace.sidebarWorktreeDetail?.branch, !branch.isEmpty {
                        return branch
                    }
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
