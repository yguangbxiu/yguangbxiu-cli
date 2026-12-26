import XCTest
@testable import YgbxKit

/// Covers the Git tab's pure tree/diff/state logic — default-collapsed change
/// tree, one-click expand, directory totals, diff parsing, and in-place
/// confirmation copy. No subprocesses and no SwiftUI rendering.
final class GitWorkspaceTests: XCTestCase {
    private func sampleChanges() -> [GitChangeTree.Change] {
        [
            GitChangeTree.Change(code: "M", path: "Sources/YgbxKit/Sidebar/FileTreeView.swift", insertions: 42, deletions: 18),
            GitChangeTree.Change(code: "A", path: "Sources/YgbxKit/Sidebar/GitWorkspaceView.swift", insertions: 64, deletions: 0),
            GitChangeTree.Change(code: "M", path: "docs/prototypes/git-interaction-prototype.html", insertions: 12, deletions: 5),
            GitChangeTree.Change(code: "?", path: "README.md", insertions: 3, deletions: 0),
        ]
    }

    func testChangeTreeIsCollapsedByDefaultWithDirectoryTotals() {
        let nodes = GitChangeTree.build(sampleChanges())
        let rows = GitChangeTree.flatten(nodes: nodes, expandedDirs: [])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map(\.depth), [0, 0, 0])
        // Top-level directories show their subtree totals; only root-level
        // files appear directly, nested files stay folded.
        XCTAssertEqual(rows[0].totals, GitChangeTree.Totals(insertions: 12, deletions: 5))
        XCTAssertEqual(rows[1].totals, GitChangeTree.Totals(insertions: 106, deletions: 18))
        XCTAssertEqual(rows[2].totals, GitChangeTree.Totals(insertions: 3, deletions: 0))
        if case .file(let rootFile) = rows[2].kind {
            XCTAssertEqual(rootFile.path, "README.md")
        } else {
            XCTFail("root-level file should remain visible when collapsed")
        }
    }

    func testExpandAllShowsEveryChangedFileAndDirectory() {
        let nodes = GitChangeTree.build(sampleChanges())
        let allDirs = GitChangeTree.allDirPaths(in: nodes)
        XCTAssertEqual(allDirs, Set([
            "Sources", "Sources/YgbxKit", "Sources/YgbxKit/Sidebar", "docs", "docs/prototypes",
        ]))
        let rows = GitChangeTree.flatten(nodes: nodes, expandedDirs: allDirs)
        XCTAssertEqual(rows.count, 9)
        XCTAssertEqual(GitChangeTree.allFilePaths(in: nodes).count, 4)
        let files = rows.compactMap { row -> GitChangeTree.Change? in
            if case .file(let change) = row.kind { return change }
            return nil
        }
        XCTAssertEqual(files.map(\.path), [
            "docs/prototypes/git-interaction-prototype.html",
            "Sources/YgbxKit/Sidebar/FileTreeView.swift",
            "Sources/YgbxKit/Sidebar/GitWorkspaceView.swift",
            "README.md",
        ])
    }

    func testSingleDirectoryExpandLeavesOtherDirectoriesFolded() {
        let nodes = GitChangeTree.build(sampleChanges())
        let rows = GitChangeTree.flatten(nodes: nodes, expandedDirs: ["Sources"])
        XCTAssertEqual(rows.map(\.depth), [0, 0, 1, 0])
        // Only the "Sources" directory is expanded; its nested chain stays folded.
        XCTAssertFalse(rows[0].isExpanded)
        XCTAssertTrue(rows[1].isExpanded)
        XCTAssertEqual(rows[2].totals, GitChangeTree.Totals(insertions: 106, deletions: 18))
        XCTAssertFalse(rows[3].isExpanded)
    }

    func testChangeTreeSkipsParentEscapesAndSortsDirectoriesFirst() {
        let nodes = GitChangeTree.build([
            GitChangeTree.Change(code: "M", path: "../outside.swift", insertions: 1, deletions: 0),
            GitChangeTree.Change(code: "M", path: "z.swift", insertions: 1, deletions: 0),
            GitChangeTree.Change(code: "M", path: "alpha/inside.swift", insertions: 1, deletions: 0),
        ])
        XCTAssertEqual(nodes.map(\.name), ["alpha", "z.swift"])
    }

    func testDiffParserTracksLineNumbersAndKinds() {
        let output = """
        diff --git a/A.swift b/A.swift
        index 111..222 100644
        --- a/A.swift
        +++ b/A.swift
        @@ -1,3 +1,4 @@
         first
        -old
        +new
        +extra
         last
        """
        let lines = GitDiffParser.parse(output)
        let hunks = lines.filter { $0.kind == .context || $0.kind == .add || $0.kind == .del }
        XCTAssertEqual(hunks.map(\.kind), [.context, .del, .add, .add, .context])
        XCTAssertEqual(hunks.map(\.oldNumber), [1, 2, nil, nil, 3])
        XCTAssertEqual(hunks.map(\.newNumber), [1, nil, 2, 3, 4])
        XCTAssertEqual(hunks.map(\.text), ["first", "old", "new", "extra", "last"])
    }

    func testUntrackedPreviewMarksEveryLineAdded() {
        let lines = GitDiffParser.untrackedPreview("a\nb\n", maxLines: 10)
        XCTAssertEqual(lines.map(\.kind), [.add, .add])
        XCTAssertEqual(lines.map(\.newNumber), [1, 2])
        XCTAssertEqual(lines.map(\.text), ["a", "b"])
    }

    /// Inside a hunk, `--- x` / `+++ x` are content lines (a removed `-- x`
    /// or added `++ x`), not file headers — they must keep their kind/number.
    func testDiffParserKeepsHunkLinesThatLookLikeHeaders() {
        let output = """
        diff --git a/a.sql b/a.sql
        index 111..222 100644
        --- a/a.sql
        +++ b/a.sql
        @@ -1,3 +1,4 @@
         select 1;
        --- old comment
        +++ new comment
        ---
        +++
        """
        let lines = GitDiffParser.parse(output)
        let deletes = lines.filter { $0.kind == .del }
        let adds = lines.filter { $0.kind == .add }
        XCTAssertEqual(deletes.map(\.text), ["-- old comment", "--"])
        XCTAssertEqual(deletes.map(\.oldNumber), [2, 3])
        XCTAssertEqual(adds.map(\.text), ["++ new comment", "++"])
        XCTAssertEqual(adds.map(\.newNumber), [2, 3])
    }

    func testParseNumstatHandlesBinaryAndTabbedPaths() {
        let stats = GitWorkspaceModel.parseNumstat("12\t4\tSources/A.swift\n-\t-\timg/icon.png\n")
        XCTAssertEqual(stats["Sources/A.swift"]?.insertions, 12)
        XCTAssertEqual(stats["Sources/A.swift"]?.deletions, 4)
        XCTAssertEqual(stats["img/icon.png"]?.insertions, 0)
        XCTAssertEqual(stats["img/icon.png"]?.deletions, 0)
    }

    func testPendingMessagesCarryLocatingParameters() {
        let push = GitCopy.pendingMessage(.pullThenPush(branch: "main", behind: 3, ahead: 2))
        XCTAssertTrue(push.contains("main"))
        XCTAssertTrue(push.contains("3"))
        let stash = GitCopy.pendingMessage(.stashSwitch(target: "feat/git-flow", dirty: 7))
        XCTAssertTrue(stash.contains("feat/git-flow"))
        XCTAssertTrue(stash.contains("7"))
        let merge = GitCopy.pendingMessage(.mergeDirty(source: "dev", dirty: 4))
        XCTAssertTrue(merge.contains("4"))
    }

    @MainActor
    func testWorkspaceStateToggleExpandAndPruneSelection() {
        let state = GitWorkspaceState()
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", ahead: 1, behind: 2),
            changes: sampleChanges()
        )
        XCTAssertTrue(state.expandedDirs.isEmpty)
        XCTAssertEqual(state.rows.count, 3)
        XCTAssertFalse(state.allExpanded)

        state.toggleExpandAll()
        XCTAssertTrue(state.allExpanded)
        XCTAssertEqual(state.rows.count, 9)

        state.toggleExpandAll()
        XCTAssertTrue(state.expandedDirs.isEmpty)

        state.selectedPaths = Set(state.allFiles)
        state.activePath = state.allFiles[0]
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main"),
            changes: [sampleChanges()[0]]
        )
        state.pruneSelection()
        XCTAssertEqual(state.selectedPaths, [sampleChanges()[0].path])
        XCTAssertEqual(state.activePath, sampleChanges()[0].path)
    }

    @MainActor
    func testSyncCountsAreTrackedPerBranch() {
        let state = GitWorkspaceState()
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", ahead: 0, behind: 3),
            changes: []
        )
        state.rememberSync()
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "feat/git-flow", ahead: 2, behind: 0),
            changes: []
        )
        state.rememberSync()
        XCTAssertEqual(state.syncCounts(for: "main").behind, 3)
        XCTAssertEqual(state.syncCounts(for: "feat/git-flow").ahead, 2)
    }

    @MainActor
    func testStoreOwnsSharedGitWorkspaceForTopBarActions() {
        let store = WorkspaceStore(
            persistence: InMemoryPersistence(),
            engineFactory: { TestEngine() }
        )
        XCTAssertTrue(store.gitWorkspace.store === store)
        store.gitWorkspace.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", ahead: 1, behind: 2),
            changes: []
        )
        store.gitWorkspace.rememberSync()
        XCTAssertEqual(store.gitWorkspace.syncCounts(for: "main").ahead, 1)
        XCTAssertEqual(store.gitWorkspace.syncCounts(for: "main").behind, 2)
    }
}
