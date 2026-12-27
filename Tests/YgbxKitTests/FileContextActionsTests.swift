import XCTest
@testable import YgbxKit

/// Shared path-direct search (`FilePathQuery`), unified file context menu
/// action table, rename validation and rollback planning.
final class FileContextActionsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filecontext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    // MARK: - FilePathQuery.parse

    func testParseClassifiesFuzzyRelativeAbsoluteAndOutside() {
        let root = "/Users/me/proj"
        let home = "/Users/me"

        XCTAssertEqual(FilePathQuery.parse("", repoRoot: root, homeDirectory: home).mode, .none)
        XCTAssertEqual(FilePathQuery.parse("   ", repoRoot: root, homeDirectory: home).mode, .none)

        let fuzzy = FilePathQuery.parse("flow", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(fuzzy.mode, .fuzzy)
        XCTAssertEqual(fuzzy.relative, "flow")

        let dotted = FilePathQuery.parse("./Sources/A.swift", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(dotted.mode, .path)
        XCTAssertEqual(dotted.relative, "Sources/A.swift")
        XCTAssertFalse(dotted.mapped)

        let bareDir = FilePathQuery.parse("./docs", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(bareDir.mode, .path)
        XCTAssertEqual(bareDir.relative, "docs")

        let relative = FilePathQuery.parse("Sources/GitWorkspaceView.swift", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(relative.mode, .path)
        XCTAssertEqual(relative.relative, "Sources/GitWorkspaceView.swift")

        let trailing = FilePathQuery.parse("docs/", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(trailing.mode, .path)
        XCTAssertEqual(trailing.relative, "docs")

        let backslash = FilePathQuery.parse("Sources\\A.swift", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(backslash.mode, .path)
        XCTAssertEqual(backslash.relative, "Sources/A.swift")

        let rootQuery = FilePathQuery.parse(root, repoRoot: root, homeDirectory: home)
        XCTAssertEqual(rootQuery.mode, .path)
        XCTAssertEqual(rootQuery.relative, "")
        XCTAssertTrue(rootQuery.mapped)

        let absolute = FilePathQuery.parse(
            "/Users/me/proj/Sources/A.swift",
            repoRoot: root,
            homeDirectory: home
        )
        XCTAssertEqual(absolute.mode, .path)
        XCTAssertEqual(absolute.relative, "Sources/A.swift")
        XCTAssertTrue(absolute.mapped)
        XCTAssertEqual(absolute.absolute, "/Users/me/proj/Sources/A.swift")

        let homePath = FilePathQuery.parse("~/proj/Sources/A.swift", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(homePath.mode, .path)
        XCTAssertEqual(homePath.relative, "Sources/A.swift")
        XCTAssertTrue(homePath.mapped)

        let outside = FilePathQuery.parse("/tmp/elsewhere/hosts", repoRoot: root, homeDirectory: home)
        XCTAssertEqual(outside.mode, .outside)
        XCTAssertEqual(outside.base, "hosts")
        XCTAssertEqual(outside.absolute, "/tmp/elsewhere/hosts")
    }

    // MARK: - FilePathQuery.matchPath

    func testMatchPathExactPrefixSuffixAndCaseInsensitive() throws {
        let exact = try XCTUnwrap(FilePathQuery.matchPath(
            relativeQuery: "Sources/A.swift",
            path: "Sources/A.swift"
        ))
        XCTAssertEqual(exact.score, 1000)
        XCTAssertEqual(exact.indices.count, "Sources/A.swift".count)

        let dir = try XCTUnwrap(FilePathQuery.matchPath(relativeQuery: "docs", path: "docs/prototypes/p.html"))
        XCTAssertEqual(dir.score, 840)
        XCTAssertEqual(dir.indices, Set(0..<4))

        let suffix = try XCTUnwrap(FilePathQuery.matchPath(
            relativeQuery: "FileTreeView.swift",
            path: "Sources/YgbxKit/Sidebar/FileTreeView.swift"
        ))
        XCTAssertEqual(suffix.score, 900)

        let insensitive = try XCTUnwrap(FilePathQuery.matchPath(
            relativeQuery: "Docs/Prototypes",
            path: "docs/prototypes/p.html"
        ))
        XCTAssertEqual(insensitive.score, 840)
    }

    /// A single-segment path query only matches segments that start with it —
    /// `./docs` must not fuzzily hit `SidebarWorkspaceRow.swift`.
    func testMatchPathSingleSegmentDoesNotCrossSegmentFuzzy() {
        XCTAssertNil(FilePathQuery.matchPath(
            relativeQuery: "docs",
            path: "Sources/YgbxKit/Sidebar/SidebarWorkspaceRow.swift"
        ))
        XCTAssertNotNil(FilePathQuery.matchPath(
            relativeQuery: "SidebarWorkspaceRow",
            path: "Sources/YgbxKit/Sidebar/SidebarWorkspaceRow.swift"
        ))
    }

    func testMatchPathMultiSegmentAllowsFuzzyWithinSegments() throws {
        let match = try XCTUnwrap(FilePathQuery.matchPath(
            relativeQuery: "Sources/Sidebar/GWView",
            path: "Sources/YgbxKit/Sidebar/GitWorkspaceView.swift"
        ))
        XCTAssertGreaterThan(match.score, 0)
        XCTAssertFalse(match.indices.isEmpty)
        XCTAssertNil(FilePathQuery.matchPath(
            relativeQuery: "Sources/Nonexistent",
            path: "Sources/YgbxKit/Sidebar/GitWorkspaceView.swift"
        ))
    }

    // MARK: - FileTreeSearch path mode

    func testScanPathModeMatchesAbsoluteRelativeAndDirectoryPrefix() throws {
        let docs = tempRoot.appendingPathComponent("docs/prototypes", isDirectory: true)
        let sidebar = tempRoot.appendingPathComponent("Sources/YgbxKit/Sidebar", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sidebar, withIntermediateDirectories: true)
        let proto = docs.appendingPathComponent("p.html")
        let row = sidebar.appendingPathComponent("SidebarWorkspaceRow.swift")
        let view = sidebar.appendingPathComponent("GitWorkspaceView.swift")
        for url in [proto, row, view] {
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        let rootPath = tempRoot.standardizedFileURL.path

        let absoluteHits = FileTreeSearch.scan(root: tempRoot, query: rootPath + "/Sources/YgbxKit/Sidebar/GitWorkspaceView.swift")
        XCTAssertEqual(absoluteHits.map(\.node.name), ["GitWorkspaceView.swift"])
        XCTAssertEqual(absoluteHits.first?.relDir, "Sources/YgbxKit/Sidebar")
        XCTAssertFalse(absoluteHits.first?.pathIndices?.isEmpty ?? true)

        let dottedDir = FileTreeSearch.scan(root: tempRoot, query: "./docs")
        XCTAssertEqual(dottedDir.map(\.node.name), ["p.html"])
        XCTAssertTrue(dottedDir.allSatisfy { $0.relDir == "docs/prototypes" })

        let dirPrefix = FileTreeSearch.scan(root: tempRoot, query: "Sources/YgbxKit/Sidebar")
        XCTAssertEqual(dirPrefix.count, 2)
        XCTAssertTrue(dirPrefix.allSatisfy { $0.relDir == "Sources/YgbxKit/Sidebar" })

        let outside = FileTreeSearch.scan(root: tempRoot, query: "/tmp/not-the-project/file.txt")
        XCTAssertTrue(outside.isEmpty)

        // Fuzzy (non-path) queries keep their old name/content behaviour and
        // carry no path indices.
        let fuzzy = FileTreeSearch.scan(root: tempRoot, query: "SidebarWorkspaceRow")
        XCTAssertEqual(fuzzy.map(\.node.name), ["SidebarWorkspaceRow.swift"])
        XCTAssertNil(fuzzy.first?.pathIndices)
    }

    // MARK: - Unified action table

    private func target(
        kind: FileContextTarget.Kind,
        name: String = "A.swift",
        exists: Bool = true,
        code: Character? = nil,
        hasWorkingChange: Bool = false
    ) -> FileContextTarget {
        FileContextTarget(
            kind: kind,
            name: name,
            url: URL(fileURLWithPath: "/repo/\(name)"),
            rootURL: URL(fileURLWithPath: "/repo"),
            relativePath: "Sources/\(name)",
            isDirectory: kind == .treeDir || kind == .workingChangeDir,
            changeCode: code,
            existsOnDisk: exists,
            hasWorkingChange: hasWorkingChange
        )
    }

    func testActionAvailabilityAcrossTargets() {
        let change = target(kind: .workingChange, exists: true, code: "M")
        XCTAssertEqual(
            FileContextAction.items(for: change, canInsertPath: true),
            [.viewDiff, .open, .openInIDE, .reveal, .copyPath, .copyRelativePath,
             .insertPath, .rename, .rollback]
        )
        XCTAssertEqual(
            FileContextAction.items(for: change, canInsertPath: false),
            [.viewDiff, .open, .openInIDE, .reveal, .copyPath, .copyRelativePath,
             .rename, .rollback]
        )

        let deleted = target(kind: .workingChange, exists: false, code: "D")
        XCTAssertEqual(
            FileContextAction.items(for: deleted, canInsertPath: false),
            [.viewDiff, .copyPath, .copyRelativePath, .rollback]
        )

        let changeDir = target(kind: .workingChangeDir, name: "Sidebar", exists: true)
        XCTAssertEqual(
            FileContextAction.items(for: changeDir, canInsertPath: false),
            [.openInIDE, .reveal, .copyPath, .copyRelativePath, .rollback]
        )
        XCTAssertEqual(
            FileContextAction.rollback.title(for: changeDir),
            String(localized: "Rollback Folder Changes", bundle: .ygbxResources)
        )

        let commit = target(kind: .commitFile, exists: true, code: "M")
        XCTAssertEqual(
            FileContextAction.items(for: commit, canInsertPath: true),
            [.viewDiff, .open, .reveal, .copyPath, .copyRelativePath]
        )
        let missingCommit = target(kind: .commitFile, exists: false, code: "D")
        XCTAssertEqual(
            FileContextAction.items(for: missingCommit, canInsertPath: true),
            [.viewDiff, .copyPath, .copyRelativePath]
        )

        let changedTreeFile = target(kind: .treeFile, exists: true, hasWorkingChange: true)
        XCTAssertEqual(
            FileContextAction.items(for: changedTreeFile, canInsertPath: true),
            [.viewDiff, .open, .openInIDE, .reveal, .copyPath, .copyRelativePath,
             .insertPath, .rename, .trash]
        )
        let plainTreeFile = target(kind: .treeFile, exists: true, hasWorkingChange: false)
        XCTAssertFalse(FileContextAction.items(for: plainTreeFile, canInsertPath: false).contains(.viewDiff))

        let treeDir = target(kind: .treeDir, name: "Sources", exists: true)
        XCTAssertEqual(
            FileContextAction.items(for: treeDir, canInsertPath: false),
            [.openInIDE, .reveal, .copyPath, .copyRelativePath, .rename, .trash]
        )
        XCTAssertEqual(
            FileContextAction.trash.title(for: treeDir),
            String(localized: "Move to Trash", bundle: .ygbxResources)
        )
    }

    // MARK: - Rename validation + filesystem move

    func testValidateRenameRules() {
        let file = tempRoot.appendingPathComponent("old.txt")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        FileManager.default.createFile(atPath: tempRoot.appendingPathComponent("taken.txt").path, contents: Data())

        XCTAssertEqual(FileOperations.validateRename("   ", for: file), .emptyName)
        XCTAssertEqual(FileOperations.validateRename("a/b.txt", for: file), .containsSeparator)
        XCTAssertEqual(FileOperations.validateRename("a\\b.txt", for: file), .containsSeparator)
        XCTAssertEqual(FileOperations.validateRename("old.txt", for: file), .unchanged)
        XCTAssertEqual(FileOperations.validateRename("taken.txt", for: file), .alreadyExists("taken.txt"))
        XCTAssertNil(FileOperations.validateRename("new.txt", for: file))
    }

    func testRenameMovesFileAndRejectsCollision() throws {
        let file = tempRoot.appendingPathComponent("old.txt")
        FileManager.default.createFile(atPath: file.path, contents: Data("hi".utf8))
        FileManager.default.createFile(atPath: tempRoot.appendingPathComponent("taken.txt").path, contents: Data())

        XCTAssertThrowsError(try FileOperations.rename(file, to: "taken.txt")) { error in
            XCTAssertEqual(error as? FileRenameError, .alreadyExists("taken.txt"))
        }
        let moved = try FileOperations.rename(file, to: "new.txt")
        XCTAssertEqual(moved.lastPathComponent, "new.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "hi")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("taken.txt").path))
    }

    // MARK: - Rollback plan

    func testRollbackPlanSplitsTrackedNewAndUntracked() {
        let plan = GitWorkspaceModel.rollbackPlan(items: [
            .init(path: "Sources/A.swift", code: "M"),
            .init(path: "Sources/B.swift", code: "A"),
            .init(path: "notes/new.md", code: "?"),
            .init(path: "Sources/Old.swift", code: "D"),
            .init(path: "Sources/C.swift", code: "R"),
        ])
        XCTAssertEqual(plan.restoreTracked, ["Sources/A.swift", "Sources/Old.swift", "Sources/C.swift"])
        XCTAssertEqual(plan.unstageNew, ["Sources/B.swift"])
        XCTAssertEqual(plan.trashUntracked, ["notes/new.md"])

        let renamed = GitWorkspaceModel.rollbackPlan(items: [
            .init(path: "Sources/New.swift", code: "R", oldPath: "Sources/Old.swift"),
        ])
        XCTAssertEqual(renamed.restoreTracked, ["Sources/Old.swift"])
        XCTAssertEqual(renamed.unstageNew, ["Sources/New.swift"])
    }

    func testRollbackRejectsEscapingPathsWithoutRunningGit() {
        let outcome = GitWorkspaceModel.rollbackChanges(
            repo: "/nonexistent-repo",
            items: [
                .init(path: "../escape.txt", code: "M"),
                .init(path: "Notes/..hidden.md", code: "?"),
            ]
        )
        XCTAssertFalse(outcome.ok)
        XCTAssertTrue(outcome.message.contains("../escape.txt: invalid path"))
        // A filename containing `..` is not a traversal and still goes to Trash
        // (the repo path does not exist, so it is absent and counts as done).
        XCTAssertTrue(outcome.message.contains("Notes/..hidden.md") == false)
    }

    func testInlineConfirmationCopyCarriesNameAndCount() {
        let folder = target(kind: .workingChangeDir, name: "Sidebar")
        let rollbackFolder = FileInlineConfirmation.rollbackFolder(target: folder, count: 3)
        XCTAssertTrue(rollbackFolder.title.contains("Sidebar"))
        XCTAssertTrue(rollbackFolder.title.contains("3"))
        XCTAssertFalse(rollbackFolder.message.isEmpty)

        let file = target(kind: .workingChange, name: "A.swift")
        let rollbackFile = FileInlineConfirmation.rollbackFile(target: file)
        XCTAssertTrue(rollbackFile.title.contains("A.swift"))
        XCTAssertEqual(rollbackFile.confirmLabel, String(localized: "Rollback", bundle: .ygbxResources))

        let trash = FileInlineConfirmation.trash(target: target(kind: .treeDir, name: "docs"))
        XCTAssertTrue(trash.title.contains("docs"))
        XCTAssertEqual(trash.confirmLabel, String(localized: "Move to Trash", bundle: .ygbxResources))
    }

    // MARK: - GitWorkspaceState path search + rename sync

    @MainActor
    func testChangesSearchUsesSharedPathQueryAndTopMatch() {
        let state = GitWorkspaceState()
        let changes = [
            GitChangeTree.Change(code: "M", path: "Sources/GitWorkspaceView.swift", insertions: 4, deletions: 1),
            GitChangeTree.Change(code: "?", path: "docs/readme.md", insertions: 2, deletions: 0),
            GitChangeTree.Change(code: "M", path: "Package.swift", insertions: 1, deletions: 1),
        ]
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", repoPath: "/repo"),
            changes: changes
        )

        state.fileQuery = "/repo/docs/readme.md"
        XCTAssertEqual(state.fileSearchPathInfo.mode, .path)
        XCTAssertTrue(state.fileSearchPathInfo.mapped)
        XCTAssertEqual(state.filteredChanges.map(\.path), ["docs/readme.md"])
        let indices = state.fileSearchIndices(for: "docs/readme.md")
        XCTAssertEqual(indices?["base"]?.count, "readme.md".count)
        XCTAssertEqual(indices?["dir"]?.count, "docs".count)
        XCTAssertEqual(state.fileSearchTopChange?.path, "docs/readme.md")

        state.fileQuery = "./docs"
        XCTAssertEqual(state.filteredChanges.map(\.path), ["docs/readme.md"])

        state.fileQuery = "/tmp/other/readme.md"
        XCTAssertTrue(state.fileSearchOutside)
        XCTAssertTrue(state.filteredChanges.isEmpty)
        XCTAssertNil(state.fileSearchTopChange)

        // Fuzzy name search still works.
        state.fileQuery = "Package"
        XCTAssertEqual(state.fileSearchPathInfo.mode, .fuzzy)
        XCTAssertEqual(state.filteredChanges.map(\.path), ["Package.swift"])

        state.fileQuery = "./Sources/GitWorkspaceView.swift"
        state.activePath = "Sources/GitWorkspaceView.swift"
        state.selectedPaths = ["Sources/GitWorkspaceView.swift"]
        state.expandedDirs = ["Sources"]
        state.applyLocalRename(from: "Sources/GitWorkspaceView.swift", to: "Sources/RenamedView.swift")
        XCTAssertEqual(state.changes.map(\.path), ["Sources/RenamedView.swift", "docs/readme.md", "Package.swift"])
        XCTAssertEqual(state.activePath, "Sources/RenamedView.swift")
        XCTAssertEqual(state.selectedPaths, ["Sources/RenamedView.swift"])
        XCTAssertEqual(state.expandedDirs, ["Sources"])
    }

    // MARK: - FileTreeModel path search state

    @MainActor
    func testFileTreeModelExposesPathQueryAndHandlesOutsideWithoutScanning() throws {
        let sources = tempRoot.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let file = sources.appendingPathComponent("A.swift")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        let model = FileTreeModel()
        model.listingRunner = { work, apply in apply(work()) }
        model.searchRunner = { work, apply in apply(work()) }
        addTeardownBlock {
            await model.cancel()
        }
        model.activate(root: tempRoot)
        let rootPath = tempRoot.standardizedFileURL.path

        model.runSearch(rootPath + "/Sources/A.swift")
        XCTAssertEqual(model.searchPathInfo.mode, .path)
        XCTAssertTrue(model.searchPathInfo.mapped)
        XCTAssertEqual(model.searchHits.map(\.node.name), ["A.swift"])
        XCTAssertFalse(model.isSearching)

        model.runSearch("./Sources")
        XCTAssertEqual(model.searchPathInfo.mode, .path)
        XCTAssertEqual(model.searchHits.map(\.node.name), ["A.swift"])

        model.runSearch("/tmp/outside/file.txt")
        XCTAssertEqual(model.searchPathInfo.mode, .outside)
        XCTAssertTrue(model.searchHits.isEmpty)
        XCTAssertFalse(model.isSearching)

        model.runSearch("")
        XCTAssertEqual(model.searchPathInfo.mode, .none)
        XCTAssertTrue(model.searchHits.isEmpty)
    }

    @MainActor
    func testFileTreeModelRemapsSelectionAndExpansionAfterRename() throws {
        let sources = tempRoot.appendingPathComponent("Sources", isDirectory: true)
        let sub = sources.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let oldFile = sub.appendingPathComponent("Old.swift")
        FileManager.default.createFile(atPath: oldFile.path, contents: Data())
        let model = FileTreeModel()
        model.listingRunner = { work, apply in apply(work()) }
        model.searchRunner = { work, apply in apply(work()) }
        addTeardownBlock {
            await model.cancel()
        }
        model.activate(root: tempRoot)
        model.reveal(oldFile)
        XCTAssertEqual(model.selectedId, oldFile.standardizedFileURL.path)
        XCTAssertTrue(model.rows.contains { $0.id == oldFile.standardizedFileURL.path })

        let newFile = try FileOperations.rename(oldFile, to: "New.swift")
        model.noteRenamed(from: oldFile, to: newFile)
        XCTAssertEqual(model.selectedId, newFile.standardizedFileURL.path)
        XCTAssertFalse(model.rows.contains { $0.id == oldFile.standardizedFileURL.path })
        XCTAssertTrue(model.rows.contains { $0.id == newFile.standardizedFileURL.path })

        model.noteDeleted(newFile)
        XCTAssertNil(model.selectedId)
    }
}
