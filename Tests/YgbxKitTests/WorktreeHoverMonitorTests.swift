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
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // No `.git` marker yet — not an attached worktree.
        XCTAssertFalse(WorktreeDiskProbe.isPresent(at: worktree))
        try Data("gitdir: /tmp/repo/.git/worktrees/wt\n".utf8)
            .write(to: worktree.appendingPathComponent(".git"))
        XCTAssertTrue(WorktreeDiskProbe.isPresent(at: worktree))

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