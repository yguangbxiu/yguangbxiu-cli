import XCTest
@testable import YgbxKit

@MainActor
private final class FakeCloneRunner: CloneRunning {
    private(set) var started = false
    private(set) var cancelled = false
    let onFinish: (GitCloneRunner.Outcome) -> Void

    init(onFinish: @escaping (GitCloneRunner.Outcome) -> Void) {
        self.onFinish = onFinish
    }

    func start() { started = true }
    func cancel() { cancelled = true }
    func finish(_ outcome: GitCloneRunner.Outcome) { onFinish(outcome) }
}

@MainActor
final class BackgroundCloneTests: XCTestCase {
    private var tempRoots: [URL] = []

    override func tearDown() {
        for url in tempRoots { try? FileManager.default.removeItem(at: url) }
        tempRoots.removeAll()
        super.tearDown()
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-bg-clone-\(UUID().uuidString)")
        tempRoots.append(url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeStore() -> WorkspaceStore {
        WorkspaceStore(
            persistence: InMemoryPersistence(),
            engineFactory: { TestEngine() },
            optionsProvider: { _ in nil },
            resumeProvider: { true }
        )
    }

    private func makeRequest(parent: URL, name: String) -> AddProjectModel.CloneRequest {
        AddProjectModel.CloneRequest(
            url: "https://example.com/org/\(name).git",
            parent: parent,
            directoryName: name
        )
    }

    private func harness() -> (
        center: BackgroundCloneCenter,
        runners: () -> [FakeCloneRunner],
        notices: () -> [BackgroundCloneCenter.Notice]
    ) {
        let center = BackgroundCloneCenter()
        var runners: [FakeCloneRunner] = []
        var notices: [BackgroundCloneCenter.Notice] = []
        center.runnerFactory = { _, _, _, onFinish in
            let runner = FakeCloneRunner(onFinish: onFinish)
            runners.append(runner)
            return runner
        }
        center.deliver = { notices.append($0) }
        return (center, { runners }, { notices })
    }

    func testEnqueueDoesNotBlockAndCommitRunsOnCompletion() {
        let store = makeStore()
        let parent = tempDir()
        let request = makeRequest(parent: parent, name: "repo")
        let item = ProjectIntentRules.makeClone(request)
        let h = harness()

        h.center.enqueue([item], into: store, destination: .root)

        // The sheet has closed; git is running in the background.
        XCTAssertEqual(h.runners().count, 1)
        XCTAssertTrue(h.runners()[0].started)
        XCTAssertEqual(h.notices().count, 1)
        XCTAssertEqual(h.notices()[0].systemName, "arrow.down.circle")
        XCTAssertTrue(h.notices()[0].message.contains("repo"))
        XCTAssertNil(h.notices()[0].title)

        // No extra workspace exists until the clone actually finishes.
        let destination = request.destination
        XCTAssertFalse(store.workspaces.contains {
            $0.diskPath.standardizedFileURL.path == destination.path
        })

        try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        h.runners()[0].finish(.success(destination))

        XCTAssertTrue(store.workspaces.contains {
            $0.diskPath.standardizedFileURL.path == destination.path
        })
        XCTAssertEqual(h.notices().count, 2)
        let done = h.notices()[1]
        XCTAssertEqual(done.systemName, "checkmark.circle")
        XCTAssertEqual(done.title, String(localized: "Clone complete", bundle: .ygbxResources))
        XCTAssertTrue(done.body?.contains("repo") == true)
    }

    func testFailureNotifiesWithoutAddingWorkspace() {
        let store = makeStore()
        let parent = tempDir()
        let request = makeRequest(parent: parent, name: "broken")
        let item = ProjectIntentRules.makeClone(request)
        let h = harness()

        h.center.enqueue([item], into: store, destination: .root)
        h.runners()[0].finish(.failure("fatal: repository not found"))

        XCTAssertFalse(store.workspaces.contains {
            $0.diskPath.standardizedFileURL.path == request.destination.path
        })
        XCTAssertEqual(h.notices().count, 2)
        let failed = h.notices()[1]
        XCTAssertEqual(failed.systemName, "exclamationmark.triangle")
        XCTAssertEqual(failed.title, String(localized: "Clone failed", bundle: .ygbxResources))
        XCTAssertTrue(failed.body?.contains("repository not found") == true)
    }

    func testMultipleClonesRunSequentiallyAndAnnounceBatchStart() {
        let store = makeStore()
        let parent = tempDir()
        let first = makeRequest(parent: parent, name: "one")
        let second = makeRequest(parent: parent, name: "two")
        let items = [ProjectIntentRules.makeClone(first), ProjectIntentRules.makeClone(second)]
        let h = harness()

        h.center.enqueue(items, into: store, destination: .root)
        XCTAssertEqual(h.runners().count, 1)
        XCTAssertTrue(h.notices()[0].message.contains("2"))

        let firstDest = first.destination
        let secondDest = second.destination
        try? FileManager.default.createDirectory(at: firstDest, withIntermediateDirectories: true)
        h.runners()[0].finish(.success(firstDest))
        XCTAssertEqual(h.runners().count, 2)
        XCTAssertTrue(h.runners()[1].started)

        try? FileManager.default.createDirectory(at: secondDest, withIntermediateDirectories: true)
        h.runners()[1].finish(.success(secondDest))

        let paths = Set(store.workspaces.map { $0.diskPath.standardizedFileURL.path })
        XCTAssertTrue(paths.contains(firstDest.path))
        XCTAssertTrue(paths.contains(secondDest.path))
        XCTAssertEqual(h.notices().count, 3)
    }

    func testNewGroupDestinationIsCreatedOnceAcrossClones() {
        let store = makeStore()
        let parent = tempDir()
        let first = makeRequest(parent: parent, name: "alpha")
        let second = makeRequest(parent: parent, name: "beta")
        let items = [ProjectIntentRules.makeClone(first), ProjectIntentRules.makeClone(second)]
        let h = harness()

        h.center.enqueue(
            items,
            into: store,
            destination: .new(name: "Fresh Group", color: .violet)
        )

        let firstDest = first.destination
        try? FileManager.default.createDirectory(at: firstDest, withIntermediateDirectories: true)
        h.runners()[0].finish(.success(firstDest))
        let secondDest = second.destination
        try? FileManager.default.createDirectory(at: secondDest, withIntermediateDirectories: true)
        h.runners()[1].finish(.success(secondDest))

        let groups = store.virtualWorkspaces.filter { $0.name == "Fresh Group" }
        XCTAssertEqual(groups.count, 1)
        let paths = Set(store.workspaces.map { $0.diskPath.standardizedFileURL.path })
        let firstId = store.workspaces.first { $0.diskPath.standardizedFileURL.path == firstDest.path }?.id
        let secondId = store.workspaces.first { $0.diskPath.standardizedFileURL.path == secondDest.path }?.id
        XCTAssertTrue(paths.contains(firstDest.path))
        XCTAssertTrue(paths.contains(secondDest.path))
        XCTAssertTrue(firstId.map { groups[0].workspaceIds.contains($0) } == true)
        XCTAssertTrue(secondId.map { groups[0].workspaceIds.contains($0) } == true)
    }

    func testCancelAllStopsCurrentAndDropsQueuedClonesForThatStore() {
        let store = makeStore()
        let parent = tempDir()
        let items = [
            ProjectIntentRules.makeClone(makeRequest(parent: parent, name: "keep")),
            ProjectIntentRules.makeClone(makeRequest(parent: parent, name: "drop")),
        ]
        let h = harness()

        h.center.enqueue(items, into: store, destination: .root)
        XCTAssertEqual(h.runners().count, 1)

        h.center.cancelAll(for: store)
        XCTAssertTrue(h.runners()[0].cancelled)
        h.runners()[0].finish(.cancelled)

        // The queued clone was dropped, so no second runner ever starts.
        XCTAssertEqual(h.runners().count, 1)
        XCTAssertTrue(store.workspaces.allSatisfy {
            !$0.diskPath.path.hasSuffix("/keep") && !$0.diskPath.path.hasSuffix("/drop")
        })
        // Start notice only; cancellation is silent.
        XCTAssertEqual(h.notices().count, 1)
    }
}
