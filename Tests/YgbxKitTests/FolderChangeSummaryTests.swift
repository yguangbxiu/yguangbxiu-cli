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
}
