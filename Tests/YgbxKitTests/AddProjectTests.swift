import XCTest
@testable import YgbxKit

final class AddProjectTests: XCTestCase {
    private var tempRoots: [URL] = []

    override func tearDown() {
        for url in tempRoots { try? FileManager.default.removeItem(at: url) }
        tempRoots.removeAll()
        super.tearDown()
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-add-project-\(UUID().uuidString)")
        tempRoots.append(url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Name validation

    func testCheckNameRejectsEmptyDotSeparatorsAndPadding() {
        let parent = tempDir()
        XCTAssertEqual(AddProjectModel.checkName("", in: parent).issue, .empty)
        XCTAssertEqual(AddProjectModel.checkName("   ", in: parent).issue, .empty)
        XCTAssertEqual(AddProjectModel.checkName(".", in: parent).issue, .dot)
        XCTAssertEqual(AddProjectModel.checkName("..", in: parent).issue, .dot)
        XCTAssertEqual(AddProjectModel.checkName("a/b", in: parent).issue, .separatorOrControl)
        XCTAssertEqual(AddProjectModel.checkName("a\\b", in: parent).issue, .separatorOrControl)
        XCTAssertEqual(AddProjectModel.checkName("a\nb", in: parent).issue, .separatorOrControl)
        XCTAssertEqual(AddProjectModel.checkName(" repo", in: parent).issue, .padded)
        XCTAssertEqual(AddProjectModel.checkName("repo ", in: parent).issue, .padded)
    }

    func testCheckNameDetectsExistingDirectoryWithoutTouchingIt() {
        let parent = tempDir()
        try? FileManager.default.createDirectory(at: parent.appendingPathComponent("taken"), withIntermediateDirectories: true)
        let existing = AddProjectModel.checkName("taken", in: parent)
        XCTAssertEqual(existing.issue, .alreadyExists)
        XCTAssertTrue(existing.exists)
        XCTAssertEqual(existing.destination.lastPathComponent, "taken")

        let fresh = AddProjectModel.checkName("fresh", in: parent)
        XCTAssertNil(fresh.issue)
        XCTAssertEqual(fresh.destination.path, parent.appendingPathComponent("fresh").path)
    }

    func testCreateFolderCreatesOnceAndRefusesOverwrite() {
        let parent = tempDir()
        let check = AddProjectModel.checkName("new-project", in: parent)
        guard case .success(let created) = AddProjectModel.createFolder(check) else {
            return XCTFail("expected folder creation to succeed")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))

        // Marker file proves a second call never wipes an existing directory.
        let marker = created.appendingPathComponent("keep.txt")
        XCTAssertTrue(FileManager.default.createFile(atPath: marker.path, contents: Data("keep".utf8)))
        let second = AddProjectModel.checkName("new-project", in: parent)
        XCTAssertEqual(second.issue, .alreadyExists)
        if case .failure = AddProjectModel.createFolder(second) {
            // expected
        } else {
            XCTFail("creating a folder over an existing one must fail")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    // MARK: - Repository URL parsing

    func testValidRepositoryURLs() {
        for url in [
            "https://github.com/org/repo.git",
            "http://git.internal.local/org/repo",
            "ssh://git@github.com/org/repo.git",
            "git@github.com:org/repo.git",
            "file:///tmp/repos/repo.git",
        ] {
            XCTAssertTrue(AddProjectModel.isValidRepositoryURL(url), "should accept \(url)")
        }
        for bad in ["", "   ", "not a url", "https://", "git@host:", "https://github.com/org/repo with space"] {
            XCTAssertFalse(AddProjectModel.isValidRepositoryURL(bad), "should reject \(bad)")
        }
    }

    func testSuggestedDirectoryName() {
        XCTAssertEqual(
            AddProjectModel.suggestedDirectoryName(from: "git@github.com:yguangbxiu/yguangbxiu-cli.git"),
            "yguangbxiu-cli"
        )
        XCTAssertEqual(
            AddProjectModel.suggestedDirectoryName(from: "https://github.com/org/repo/"),
            "repo"
        )
        XCTAssertEqual(
            AddProjectModel.suggestedDirectoryName(from: "https://github.com/org/my+repo.git"),
            "my-repo"
        )
        XCTAssertNil(AddProjectModel.suggestedDirectoryName(from: "not a url"))
    }

    // MARK: - Clone arguments & progress

    func testCloneArgumentsAndShellCommand() {
        let parent = URL(fileURLWithPath: "/tmp/projects with spaces")
        let request = AddProjectModel.CloneRequest(
            url: "git@github.com:org/my repo.git",
            parent: parent,
            directoryName: "my repo",
            branch: "release/1.0",
            shallow: true,
            recurseSubmodules: true
        )
        XCTAssertEqual(request.arguments, [
            "clone", "--branch", "release/1.0", "--depth", "1", "--recurse-submodules",
            "git@github.com:org/my repo.git",
            "/tmp/projects with spaces/my repo",
        ])
        XCTAssertEqual(
            request.shellCommand,
            "'git' 'clone' '--branch' 'release/1.0' '--depth' '1' '--recurse-submodules' "
                + "'git@github.com:org/my repo.git' '/tmp/projects with spaces/my repo'"
        )
    }

    func testShellQuoteEscapesSingleQuotes() {
        XCTAssertEqual(
            AddProjectModel.CloneRequest.shellQuote("it's"),
            "'it'\\''s'"
        )
    }

    func testProgressMergesStagesAndPercentagesMonotonically() {
        let first = AddProjectModel.progress(
            byMerging: AddProjectModel.Progress(),
            with: "Cloning into 'repo'...\nReceiving objects: 25% (1/4)\n"
        )
        XCTAssertEqual(first.stage, .receiving)
        XCTAssertGreaterThan(first.fraction, 0.05)

        let second = AddProjectModel.progress(
            byMerging: first,
            with: "Receiving objects: 100% (4/4), done.\nResolving deltas: 50%\n"
        )
        XCTAssertEqual(second.stage, .resolving)
        XCTAssertGreaterThan(second.fraction, first.fraction)
        XCTAssertLessThan(second.fraction, 1)
        XCTAssertEqual(second.lines.count, 4)
    }

    // MARK: - Real git clone runner

    @MainActor
    func testRunnerClonesLocalRepository() async {
        let temp = tempDir()
        let source = temp.appendingPathComponent("source")
        let parent = temp.appendingPathComponent("parent")
        try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard GitStatusFetcher.runGit(["-C", source.path, "init", "--initial-branch=main"], timeout: 5) != nil else {
            return XCTFail("git init failed")
        }
        guard GitStatusFetcher.runGit([
            "-C", source.path,
            "-c", "user.email=test@example.com",
            "-c", "user.name=Test",
            "commit", "--allow-empty", "-m", "init", "--no-gpg-sign",
        ], timeout: 5) != nil else {
            return XCTFail("git commit failed")
        }
        let request = AddProjectModel.CloneRequest(
            url: source.path,
            parent: parent,
            directoryName: "cloned"
        )
        let outcome = await runAndWait(request, createdDirectory: true)
        guard case .success(let destination) = outcome else {
            return XCTFail("expected clone success, got \(String(describing: outcome))")
        }
        XCTAssertEqual(destination, parent.appendingPathComponent("cloned").standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent(".git").path))
    }

    @MainActor
    func testRunnerFailureCleansUpOnlyNewDirectory() async {
        let parent = tempDir()
        let request = AddProjectModel.CloneRequest(
            url: parent.appendingPathComponent("does-not-exist").path,
            parent: parent,
            directoryName: "failed-clone"
        )
        let outcome = await runAndWait(request, createdDirectory: true)
        guard case .failure = outcome else {
            return XCTFail("expected clone failure, got \(String(describing: outcome))")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.destination.path))
    }

    /// Awaits the runner through a continuation instead of spinning
    /// `RunLoop.main.run(until:)` — re-entering the main run loop while
    /// Swift concurrency dispatches MainActor tasks corrupts task-local state.
    @MainActor
    private func runAndWait(
        _ request: AddProjectModel.CloneRequest,
        createdDirectory: Bool
    ) async -> GitCloneRunner.Outcome {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let resolve: (GitCloneRunner.Outcome) -> Void = { outcome in
                lock.lock()
                guard !finished else { lock.unlock(); return }
                finished = true
                lock.unlock()
                continuation.resume(returning: outcome)
            }
            let runner = GitCloneRunner(
                request: request,
                createdDirectory: createdDirectory,
                onProgress: { _ in },
                onFinish: resolve
            )
            runner.start()
            Task {
                try? await Task.sleep(for: .seconds(15))
                resolve(.failure("timed out waiting for git clone"))
            }
        }
    }
}
