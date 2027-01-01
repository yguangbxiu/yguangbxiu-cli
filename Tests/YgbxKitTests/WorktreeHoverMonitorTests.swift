import XCTest
@testable import YgbxKit

/// Hover-triggered worktree presence checks: debounced, serialized off-main,
/// cached for a short TTL, and never a timer/poll.
@MainActor
final class WorktreeHoverMonitorTests: XCTestCase {
    private final class ProbeRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        func record() {
            lock.lock()
            calls += 1
            lock.unlock()
        }
        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }
    }

    func testDiskProbeRequiresDirectoryAndGitMarker() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-worktree-probe-\(UUID().uuidString)", isDirectory: true)
        let worktree = root.appendingPathComponent("wt", isDirectory: true)
        let main = root.appendingPathComponent("repo", isDirectory: true)
        let gitDir = main.appendingPathComponent(".git/worktrees/wt", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // No `.git` marker yet — not an attached worktree.
        XCTAssertFalse(WorktreeDiskProbe.isPresent(at: worktree))
        try Data("gitdir: \(gitDir.path)\n".utf8)
            .write(to: worktree.appendingPathComponent(".git"))
        XCTAssertTrue(WorktreeDiskProbe.isPresent(at: worktree))

        // A dangling pointer (main repo's gitdir gone) no longer counts.
        try FileManager.default.removeItem(at: main)
        XCTAssertFalse(WorktreeDiskProbe.isPresent(at: worktree))

        // `git worktree remove` deletes the whole directory.
        try FileManager.default.removeItem(at: worktree)
        XCTAssertFalse(WorktreeDiskProbe.isPresent(at: worktree))
    }

    func testHoverProbesThenReportsMissingAndCachesTheAnswer() async {
        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0
        monitor.ttl = 60
        let recorder = ProbeRecorder()
        monitor.probe = { _ in
            recorder.record()
            return false
        }

        let id = UUID()
        let missing = expectation(description: "missing reported")
        var reported: UUID?
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/gone")) { got in
            reported = got
            missing.fulfill()
        }
        await fulfillment(of: [missing], timeout: 1)
        XCTAssertEqual(recorder.count, 1)
        XCTAssertEqual(reported, id)

        // Re-entering inside the TTL reuses the cached answer without another stat.
        let cached = expectation(description: "cache hit does not re-probe")
        cached.isInverted = true
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/gone")) { _ in cached.fulfill() }
        await fulfillment(of: [cached], timeout: 0.15)
        XCTAssertEqual(recorder.count, 1)
    }

    func testLeavingBeforeDebounceCancelsTheProbe() async {
        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0.2
        monitor.ttl = 60
        let recorder = ProbeRecorder()
        monitor.probe = { _ in
            recorder.record()
            return false
        }
        let id = UUID()
        let missed = expectation(description: "cancelled hover reports nothing")
        missed.isInverted = true
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/gone")) { _ in missed.fulfill() }
        monitor.hoverEnded(id: id)
        await fulfillment(of: [missed], timeout: 0.4)
        XCTAssertEqual(recorder.count, 0)

        // A later hover starts a fresh probe (the cancelled one left no cache).
        let second = expectation(description: "later hover probes")
        monitor.probe = { _ in
            recorder.record()
            return true
        }
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/gone")) { _ in }
        second.fulfill()
        await fulfillment(of: [second], timeout: 0.05)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(recorder.count, 1)
    }

    func testPresentResultIsCachedUntilTTLExpires() async {
        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0
        monitor.ttl = 4
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        monitor.clock = { now }
        let recorder = ProbeRecorder()
        monitor.probe = { _ in
            recorder.record()
            return true
        }
        let id = UUID()
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/live")) { _ in }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(recorder.count, 1)
        monitor.hoverEnded(id: id)

        // Inside TTL: cached.
        now = now.addingTimeInterval(2)
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/live")) { _ in }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(recorder.count, 1)
        monitor.hoverEnded(id: id)

        // After TTL: checks disk again.
        now = now.addingTimeInterval(3)
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/live")) { _ in }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(recorder.count, 2)
    }

    func testDuplicateHoverStartCoalescesInFlightProbe() async {
        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0.05
        monitor.ttl = 60
        let recorder = ProbeRecorder()
        let gate = DispatchSemaphore(value: 0)
        monitor.probe = { _ in
            recorder.record()
            gate.wait()
            return true
        }
        let id = UUID()
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/live")) { _ in }
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/live")) { _ in }
        monitor.hoverStarted(id: id, path: URL(fileURLWithPath: "/tmp/live")) { _ in }
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(recorder.count, 1)
        gate.signal()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(recorder.count, 1)
    }

    func testHoverOnMissingWorktreeClosesSidebarEntry() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-worktree-hover-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = root.appendingPathComponent("repo", isDirectory: true)
        let worktreeDir = root.appendingPathComponent("repo-feat", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktreeDir, withIntermediateDirectories: true)
        try Data("gitdir: /tmp/repo/.git/worktrees/feat\n".utf8)
            .write(to: worktreeDir.appendingPathComponent(".git"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = makeTestStore()
        let source = store.addWorkspace(workingDirectory: sourceDir)
        let worktree = store.addWorkspace(
            workingDirectory: worktreeDir,
            worktreeParent: source,
            worktreeBranch: "feat/v5",
            activate: false
        )
        XCTAssertNotNil(worktree.sidebarWorktreeDetail)
        XCTAssertNil(source.sidebarWorktreeDetail)

        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0
        monitor.ttl = 60
        monitor.probe = { _ in false }

        // A plain project's hover never probes.
        SidebarWorktreeHover.update(workspace: source, store: store, hovering: true, monitor: monitor)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(store.workspaces.contains { $0.id == source.id })

        // A vanished worktree is dropped from the sidebar on hover.
        SidebarWorktreeHover.update(workspace: worktree, store: store, hovering: true, monitor: monitor)
        let deadline = Date().addingTimeInterval(2)
        while store.workspaces.contains(where: { $0.id == worktree.id }), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(store.workspaces.contains { $0.id == worktree.id })
        XCTAssertTrue(store.workspaces.contains { $0.id == source.id })
    }

    /// Polls until `condition` holds (off the main actor's turn so detached
    /// probe work can land), failing the test on timeout.
    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "condition not met within \(timeout)s")
    }

    // MARK: - Linked-worktree disk probe (subprocess-free ground truth)

    /// Builds the on-disk shape `git worktree add` leaves: a worktree dir
    /// whose `.git` is a pointer file into `<main>/.git/worktrees/<name>`.
    /// Returns (mainRepo, worktreeDir); `headContents` lands in the private
    /// gitdir's HEAD file.
    private func makeSyntheticWorktree(
        root: URL,
        branchHead: String = "ref: refs/heads/feat/v5\n",
        pointer: ((URL) -> String)? = nil
    ) throws -> (main: URL, worktree: URL) {
        let main = root.appendingPathComponent("repo", isDirectory: true)
        let gitDir = main.appendingPathComponent(".git/worktrees/feat", isDirectory: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try Data(branchHead.utf8).write(to: gitDir.appendingPathComponent("HEAD"))
        let worktree = root.appendingPathComponent("repo-feat", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let pointerText = pointer?(main) ?? "gitdir: \(gitDir.path)\n"
        try Data(pointerText.utf8).write(to: worktree.appendingPathComponent(".git"))
        return (main, worktree)
    }

    func testLinkedWorktreeProbeDetectsPointerFileLayout() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, worktree) = try makeSyntheticWorktree(root: root)

        let info = WorktreeDiskProbe.linkedWorktree(near: worktree)
        XCTAssertEqual(info?.root.path, worktree.standardizedFileURL.path)
        XCTAssertEqual(info?.mainRepo.path, main.standardizedFileURL.path)
        XCTAssertEqual(info?.branch, "feat/v5")

        // A cwd nested inside the worktree still walks up to its `.git`.
        let nested = worktree.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        XCTAssertEqual(
            WorktreeDiskProbe.linkedWorktree(near: nested)?.root.path,
            worktree.standardizedFileURL.path
        )
    }

    func testLinkedWorktreeProbeResolvesRelativePointer() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, worktree) = try makeSyntheticWorktree(root: root) { _ in
            "gitdir: ../repo/.git/worktrees/feat\n"
        }
        let info = WorktreeDiskProbe.linkedWorktree(near: worktree)
        XCTAssertEqual(info?.mainRepo.path, main.standardizedFileURL.path)
        XCTAssertEqual(info?.branch, "feat/v5")
    }

    /// A path URL rebuilt without `isDirectory` (as restored workspaces are)
    /// must still resolve a relative `gitdir:` against its own directory, not
    /// its parent.
    func testLinkedWorktreeProbeResolvesRelativePointerWithoutDirectoryFlag() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, worktree) = try makeSyntheticWorktree(root: root) { _ in
            "gitdir: ../repo/.git/worktrees/feat\n"
        }
        let plainPathURL = URL(fileURLWithPath: worktree.path, isDirectory: false)
        XCTAssertFalse(plainPathURL.hasDirectoryPath)
        let info = WorktreeDiskProbe.linkedWorktree(near: plainPathURL)
        XCTAssertEqual(info?.root.path, worktree.standardizedFileURL.path)
        XCTAssertEqual(info?.mainRepo.path, main.standardizedFileURL.path)
        XCTAssertEqual(info?.branch, "feat/v5")
    }

    func testLinkedWorktreeProbeDetachedHeadStillDetects() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, worktree) = try makeSyntheticWorktree(
            root: root, branchHead: "abc123def456abc123def456abc123def456ab\n"
        )
        let info = WorktreeDiskProbe.linkedWorktree(near: worktree)
        XCTAssertNotNil(info)
        XCTAssertNil(info?.branch)
    }

    func testLinkedWorktreeProbeSupportsBareMainRepoLayout() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-bare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Bare repo: the git dir itself holds HEAD + objects and worktrees/.
        let bare = root.appendingPathComponent("repo.git", isDirectory: true)
        let gitDir = bare.appendingPathComponent("worktrees/feat", isDirectory: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bare.appendingPathComponent("objects"), withIntermediateDirectories: true)
        try Data("ref: refs/heads/main\n".utf8).write(to: bare.appendingPathComponent("HEAD"))
        try Data("ref: refs/heads/feat/bare\n".utf8).write(to: gitDir.appendingPathComponent("HEAD"))
        let worktree = root.appendingPathComponent("repo-feat", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try Data("gitdir: \(gitDir.path)\n".utf8).write(to: worktree.appendingPathComponent(".git"))

        let info = WorktreeDiskProbe.linkedWorktree(near: worktree)
        XCTAssertEqual(info?.mainRepo.standardizedFileURL.path, bare.standardizedFileURL.path)
        XCTAssertEqual(info?.branch, "feat/bare")
    }

    func testLinkedWorktreeProbeRejectsMainRepoAndSubmoduleShapes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, _) = try makeSyntheticWorktree(root: root)

        // The main working tree's `.git` is a directory — not a linked worktree.
        XCTAssertNil(WorktreeDiskProbe.linkedWorktree(near: main))

        // A submodule shares the pointer-file shape but lives under
        // `.git/modules/…`, so the layout check must reject it.
        let moduleDir = main.appendingPathComponent(".git/modules/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: moduleDir, withIntermediateDirectories: true)
        try Data("ref: refs/heads/main\n".utf8).write(to: moduleDir.appendingPathComponent("HEAD"))
        let submodule = root.appendingPathComponent("repo/vendor/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: submodule, withIntermediateDirectories: true)
        try Data("gitdir: ../../.git/modules/lib\n".utf8)
            .write(to: submodule.appendingPathComponent(".git"))
        XCTAssertNil(WorktreeDiskProbe.linkedWorktree(near: submodule))
    }

    func testLinkedWorktreeProbeOutsideRepoIsNil() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-probe-\(UUID().uuidString)", isDirectory: true)
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(WorktreeDiskProbe.linkedWorktree(near: plain))
    }

    // MARK: - Hover detection lane

    func testHoverDetectSetsDetectedWorktreeOnPlainWorkspace() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-hover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, worktree) = try makeSyntheticWorktree(root: root)

        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: worktree)
        // The open-time probe is async; let it settle before driving hover.
        try await waitUntil { workspace.detectedWorktree != nil }
        XCTAssertEqual(workspace.detectedWorktree?.mainRepo.path, main.standardizedFileURL.path)
        XCTAssertNotNil(workspace.sidebarWorktreeDetail)

        // Stale detection clears when the folder stops answering the shape.
        workspace.detectedWorktree = nil
        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0
        monitor.ttl = 60
        monitor.detectProbe = { _ in nil }
        SidebarWorktreeHover.update(workspace: workspace, store: store, hovering: true, monitor: monitor)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(workspace.detectedWorktree)

        // Hover re-detection marks a plain workspace as a worktree. The
        // folder has no `.git` at all, so the open-time probe settles on nil
        // first and only the hover seam can flip it.
        let plainDir = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        let plain = store.addWorkspace(workingDirectory: plainDir, activate: false)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(plain.detectedWorktree)
        let detect = WorktreeDiskProbe.LinkedWorktree(
            root: worktree, mainRepo: main, branch: "feat/v5"
        )
        monitor.detectProbe = { _ in detect }
        SidebarWorktreeHover.update(workspace: plain, store: store, hovering: true, monitor: monitor)
        try await waitUntil { plain.detectedWorktree != nil }
        XCTAssertNotNil(plain.sidebarWorktreeDetail)
    }

    /// End-to-end against real git: a worktree created outside ygbx
    /// (`git worktree add` in any terminal) and opened as a plain folder
    /// must still surface the worktree mark + branch.
    func testAddWorkspaceDetectsRealGitWorktree() async throws {
        guard GitStatusFetcher.runGit(["--version"]) != nil else {
            throw XCTSkip("git unavailable")
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-real-\(UUID().uuidString)", isDirectory: true)
        let repoDir = root.appendingPathComponent("repo", isDirectory: true)
        let wtDir = root.appendingPathComponent("repo-feat", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        guard GitStatusFetcher.runGit(["-C", repoDir.path, "init", "--initial-branch=main"], timeout: 5) != nil,
              GitStatusFetcher.runGit([
                  "-C", repoDir.path,
                  "-c", "user.email=test@example.com", "-c", "user.name=Test",
                  "commit", "--allow-empty", "-m", "init", "--no-gpg-sign",
              ], timeout: 5) != nil,
              GitStatusFetcher.runGit(
                  ["-C", repoDir.path, "worktree", "add", "-b", "feat/ext", wtDir.path], timeout: 10
              ) != nil
        else { throw XCTSkip("git worktree add failed") }

        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: wtDir)
        try await waitUntil { workspace.detectedWorktree != nil }
        XCTAssertEqual(workspace.detectedWorktree?.branch, "feat/ext")
        XCTAssertEqual(workspace.sidebarWorktreeDetail?.branch, "feat/ext")
        XCTAssertTrue(workspace.sidebarTooltip(agents: []).contains("branch feat/ext"))
    }

    func testAppCreatedWorktreeChildrenSkipDetectionLane() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-wt-hover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, worktree) = try makeSyntheticWorktree(root: root)

        let store = makeTestStore()
        let source = store.addWorkspace(workingDirectory: main)
        let child = store.addWorkspace(
            workingDirectory: worktree, worktreeParent: source,
            worktreeBranch: "feat/v5", activate: false
        )
        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0
        monitor.ttl = 60
        monitor.probe = { _ in true }
        let detectRan = ProbeRecorder()
        monitor.detectProbe = { _ in detectRan.record(); return nil }
        SidebarWorktreeHover.update(workspace: child, store: store, hovering: true, monitor: monitor)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(detectRan.count, 0, "worktree children keep the presence lane only")
        XCTAssertNotNil(child.sidebarWorktreeDetail)
    }

    func testPresentWorktreeSurvivesHover() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-worktree-hover-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = root.appendingPathComponent("repo", isDirectory: true)
        let worktreeDir = root.appendingPathComponent("repo-feat", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktreeDir, withIntermediateDirectories: true)
        try Data("gitdir: /tmp/repo/.git/worktrees/feat\n".utf8)
            .write(to: worktreeDir.appendingPathComponent(".git"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = makeTestStore()
        let source = store.addWorkspace(workingDirectory: sourceDir)
        let worktree = store.addWorkspace(
            workingDirectory: worktreeDir,
            worktreeParent: source,
            worktreeBranch: "feat/v5",
            activate: false
        )
        let monitor = WorktreeHoverMonitor()
        monitor.debounce = 0
        monitor.ttl = 60
        monitor.probe = { _ in true }
        SidebarWorktreeHover.update(workspace: worktree, store: store, hovering: true, monitor: monitor)
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertTrue(store.workspaces.contains { $0.id == worktree.id })
    }
}