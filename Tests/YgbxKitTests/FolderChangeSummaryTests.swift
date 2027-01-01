import XCTest
@testable import YgbxKit

/// Pure counting / presentation coverage for the folder change summary card.
/// No subprocesses: the git/FileManager loaders are thin wrappers, the
/// porcelain-to-bucket mapping and state classification are where bugs hide.
final class FolderChangeSummaryTests: XCTestCase {
    func testCountsClassifyPorcelainCodes() {
        let changes = [
            GitWorkspaceModel.ChangedFile(code: "A", path: "a.swift"),
            GitWorkspaceModel.ChangedFile(code: "?", path: "untracked.txt"),
            GitWorkspaceModel.ChangedFile(code: "C", path: "copied.txt"),
            GitWorkspaceModel.ChangedFile(code: "M", path: "m.swift"),
            GitWorkspaceModel.ChangedFile(code: "R", path: "new.swift", oldPath: "old.swift"),
            GitWorkspaceModel.ChangedFile(code: "U", path: "conflict.swift"),
            GitWorkspaceModel.ChangedFile(code: "D", path: "d.swift"),
        ]
        let c = FolderChangeSummary.counts(changes: changes)
        XCTAssertEqual(c.added, 3)
        XCTAssertEqual(c.modified, 3)
        XCTAssertEqual(c.deleted, 1)
    }

    func testCountsFromPorcelainZOutput() {
        let raw = "?? my file.txt\u{0}?? docs/自动更新.md\u{0}M  Sources/a.swift\u{0} D old/removed.swift\u{0}R  new/名.txt\u{0}old/名.txt\u{0}UU conflict.txt\u{0}"
        let c = FolderChangeSummary.counts(changes: GitWorkspaceModel.parsePorcelain(raw))
        XCTAssertEqual(c.added, 2)
        XCTAssertEqual(c.modified, 3)
        XCTAssertEqual(c.deleted, 1)
    }

    func testCountsEmptyChangeSet() {
        let c = FolderChangeSummary.counts(changes: [])
        XCTAssertEqual(c.added, 0)
        XCTAssertEqual(c.modified, 0)
        XCTAssertEqual(c.deleted, 0)
    }

    func testPresentationChangedForGitWithChanges() {
        let git = FolderChangeSummary(isGit: true, added: 3, modified: 5, deleted: 2)
        XCTAssertEqual(git.changedTotal, 10)
        XCTAssertEqual(git.presentation, .changed(added: 3, modified: 5, deleted: 2))
    }

    func testPresentationCleanForGitWithoutChanges() {
        let clean = FolderChangeSummary(isGit: true)
        XCTAssertEqual(clean.changedTotal, 0)
        XCTAssertEqual(clean.presentation, .clean)
    }

    func testPresentationOverviewForNonGit() {
        let overview = FolderChangeSummary(isGit: false, fileCount: 128, directoryCount: 14, recentlyModified: 6)
        XCTAssertEqual(overview.presentation, .overview(files: 128, dirs: 14, recentlyModified: 6))
    }

    func testEmptyDefaultsToCleanOverview() {
        XCTAssertEqual(FolderChangeSummary.empty.presentation, .overview(files: 0, dirs: 0, recentlyModified: 0))
    }

    // MARK: - Enriched summary (line counts + change locations)

    func testSummarizeCollectsLinesAndLocations() {
        let changes = [
            GitWorkspaceModel.ChangedFile(code: "A", path: "Sources/a.swift"),
            GitWorkspaceModel.ChangedFile(code: "M", path: "Sources/b.swift"),
            GitWorkspaceModel.ChangedFile(code: "?", path: "docs/new.md"),
            GitWorkspaceModel.ChangedFile(code: "D", path: "Tests/old.swift"),
            GitWorkspaceModel.ChangedFile(code: "R", path: "src2/x.swift", oldPath: "src/x.swift"),
        ]
        let numstat: [String: (insertions: Int, deletions: Int)] = [
            "Sources/a.swift": (10, 0),
            "Sources/b.swift": (3, 2),
            "Tests/old.swift": (0, 8),
            "src2/x.swift": (5, 1),
        ]
        let summary = FolderChangeSummary.summarize(
            changes: changes,
            numstat: numstat,
            untrackedLines: ["docs/new.md": 40]
        )
        XCTAssertTrue(summary.isGit)
        XCTAssertEqual(summary.added, 2)
        XCTAssertEqual(summary.modified, 2)
        XCTAssertEqual(summary.deleted, 1)
        XCTAssertEqual(summary.changedTotal, 5)
        XCTAssertEqual(summary.insertions, 58)
        XCTAssertEqual(summary.deletions, 11)
        XCTAssertEqual(summary.lineTotal, 69)
        XCTAssertEqual(summary.changedDirectoryCount, 4)
        XCTAssertEqual(summary.locations.map(\.path), ["Sources", "docs", "Tests", "src2"])
        let sources = summary.locations[0]
        XCTAssertEqual(sources.changed, 2)
        XCTAssertEqual(sources.added, 1)
        XCTAssertEqual(sources.modified, 1)
        XCTAssertEqual(sources.deleted, 0)
        XCTAssertEqual(sources.insertions, 13)
        XCTAssertEqual(sources.deletions, 2)
        let docs = summary.locations[1]
        XCTAssertEqual(docs.added, 1)
        XCTAssertEqual(docs.insertions, 40)
        XCTAssertEqual(docs.deletions, 0)
    }

    func testSummarizeRootFilesShareRootLocation() {
        let changes = [
            GitWorkspaceModel.ChangedFile(code: "M", path: "README.md"),
            GitWorkspaceModel.ChangedFile(code: "A", path: "Package.swift"),
        ]
        let summary = FolderChangeSummary.summarize(
            changes: changes,
            numstat: ["README.md": (2, 1), "Package.swift": (7, 0)]
        )
        XCTAssertEqual(summary.changedDirectoryCount, 1)
        XCTAssertEqual(summary.locations.first?.path, "")
        XCTAssertEqual(summary.locations.first?.changed, 2)
        XCTAssertEqual(summary.insertions, 9)
        XCTAssertEqual(summary.deletions, 1)
    }

    func testSummarizeUntrackedIgnoresNumstatAndUsesFileLines() {
        let changes = [
            GitWorkspaceModel.ChangedFile(code: "?", path: "new.txt"),
            GitWorkspaceModel.ChangedFile(code: "?", path: "unknown.bin"),
        ]
        let summary = FolderChangeSummary.summarize(
            changes: changes,
            numstat: ["new.txt": (99, 99)],
            untrackedLines: ["new.txt": 12]
        )
        XCTAssertEqual(summary.added, 2)
        XCTAssertEqual(summary.insertions, 12)
        XCTAssertEqual(summary.deletions, 0)
        XCTAssertEqual(summary.locations.first?.changed, 2)
    }

    func testSummarizeEmptyChangesIsClean() {
        let summary = FolderChangeSummary.summarize(changes: [], numstat: [:])
        XCTAssertTrue(summary.isGit)
        XCTAssertEqual(summary.changedTotal, 0)
        XCTAssertEqual(summary.lineTotal, 0)
        XCTAssertEqual(summary.insertions, 0)
        XCTAssertEqual(summary.deletions, 0)
        XCTAssertTrue(summary.locations.isEmpty)
        XCTAssertEqual(summary.presentation, .clean)
    }

    func testSummarizeSortsLocationsByChangedThenLinesThenPath() {
        let changes = [
            GitWorkspaceModel.ChangedFile(code: "M", path: "b/one.swift"),
            GitWorkspaceModel.ChangedFile(code: "M", path: "a/one.swift"),
            GitWorkspaceModel.ChangedFile(code: "M", path: "c/one.swift"),
        ]
        let summary = FolderChangeSummary.summarize(
            changes: changes,
            numstat: [
                "b/one.swift": (1, 0),
                "a/one.swift": (1, 0),
                "c/one.swift": (0, 4),
            ]
        )
        // Same changed count: larger line churn first, then path ascending.
        XCTAssertEqual(summary.locations.map(\.path), ["c", "a", "b"])
    }

    func testCompactCountAbbreviatesThousands() {
        XCTAssertEqual(FolderChangeSummary.compactCount(0), "0")
        XCTAssertEqual(FolderChangeSummary.compactCount(999), "999")
        XCTAssertEqual(FolderChangeSummary.compactCount(1000), "1k")
        XCTAssertEqual(FolderChangeSummary.compactCount(1234), "1.2k")
        XCTAssertEqual(FolderChangeSummary.compactCount(12000), "12k")
        XCTAssertEqual(FolderChangeSummary.compactCount(12850), "12.8k")
    }

    func testLineCountReadsTextAndSkipsOversizeOrBinary() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderChangeSummaryTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let text = dir.appendingPathComponent("a.txt")
        try "one\ntwo\nthree".write(to: text, atomically: true, encoding: .utf8)
        XCTAssertEqual(FolderChangeSummary.lineCount(at: text), 3)

        let binary = dir.appendingPathComponent("b.bin")
        try Data([0xFF, 0xFE, 0x00, 0x01]).write(to: binary)
        XCTAssertEqual(FolderChangeSummary.lineCount(at: binary), 0)

        let big = dir.appendingPathComponent("big.txt")
        try Data(repeating: 0x61, count: 512 * 1024 + 1).write(to: big)
        XCTAssertEqual(FolderChangeSummary.lineCount(at: big), 0)

        XCTAssertEqual(FolderChangeSummary.lineCount(at: dir.appendingPathComponent("missing.txt")), 0)
    }
}
