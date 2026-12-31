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

    /// The same directory can sit in both the tracked and untracked change
    /// trees (`docs/` with one modified and one new file). Both trees emit
    /// `dir:docs`; scoping by section keeps the ids unique for the LazyVStack.
    func testScopedRowsKeepTrackedAndUntrackedIdentitiesUnique() {
        let tracked = [
            GitChangeTree.Change(code: "M", path: "docs/index.md", insertions: 2, deletions: 1),
        ]
        let untracked = [
            GitChangeTree.Change(code: "?", path: "docs/new.md", insertions: 3, deletions: 0),
        ]
        let trackedRows = GitChangeTree.flatten(
            nodes: GitChangeTree.build(tracked),
            expandedDirs: ["docs"]
        )
        let untrackedRows = GitChangeTree.flatten(
            nodes: GitChangeTree.build(untracked),
            expandedDirs: ["docs"]
        )
        // Raw ids collide on the shared directory row.
        XCTAssertEqual(
            Set(trackedRows.map(\.id)).intersection(untrackedRows.map(\.id)),
            ["dir:docs"]
        )

        let scoped = GitChangeTree.scopedRows(trackedRows, sectionId: "tracked")
            + GitChangeTree.scopedRows(untrackedRows, sectionId: "untracked")
        XCTAssertEqual(Set(scoped.map(\.id)).count, scoped.count)
        XCTAssertEqual(scoped.map(\.row), trackedRows + untrackedRows)
        XCTAssertTrue(scoped.allSatisfy { $0.id.hasPrefix("tracked:") || $0.id.hasPrefix("untracked:") })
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

    func testFlatRowsDropDirectoriesAndSortByFileName() {
        let rows = GitChangeTree.flatRows(sampleChanges())
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.allSatisfy { $0.depth == 0 && !$0.isExpanded })
        let names = rows.compactMap { row -> String? in
            guard case .file(let change) = row.kind else { return nil }
            return (change.path as NSString).lastPathComponent
        }
        XCTAssertEqual(names, [
            "FileTreeView.swift",
            "GitWorkspaceView.swift",
            "git-interaction-prototype.html",
            "README.md",
        ].sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        // Totals travel with the file row.
        if case .file(let change) = rows[0].kind {
            XCTAssertEqual(rows[0].totals, GitChangeTree.Totals(insertions: change.insertions, deletions: change.deletions))
        } else {
            XCTFail("flat rows must be file rows")
        }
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

    func testParseCommitFilesSplitsStatusesStatsAndRenames() {
        let patch = [
            "diff --git a/Sources/A.swift b/Sources/A.swift",
            "index 111..222 100644",
            "--- a/Sources/A.swift",
            "+++ b/Sources/A.swift",
            "@@ -1,3 +1,4 @@",
            " first",
            "-old",
            "+new",
            "+extra",
            " last",
            "diff --git a/Sources/New.swift b/Sources/New.swift",
            "new file mode 100644",
            "index 0000000..333",
            "--- /dev/null",
            "+++ b/Sources/New.swift",
            "@@ -0,0 +1,2 @@",
            "+a",
            "+b",
            "diff --git a/old name.txt b/new name.txt",
            "similarity index 100%",
            "rename from old name.txt",
            "rename to new name.txt",
        ].joined(separator: "\n")
        let files = GitPatchParser.parseCommitFiles(patch)
        XCTAssertEqual(files.map(\.code), ["M", "A", "R"])
        XCTAssertEqual(files.map(\.path), ["Sources/A.swift", "Sources/New.swift", "new name.txt"])
        XCTAssertEqual(files.map(\.insertions), [2, 2, 0])
        XCTAssertEqual(files.map(\.deletions), [1, 0, 0])
        XCTAssertNil(files[0].oldPath)
        XCTAssertEqual(files[2].oldPath, "old name.txt")
        XCTAssertFalse(files[0].lines.isEmpty)
        XCTAssertTrue(files[1].lines.contains { $0.kind == .add && $0.text == "a" })
    }

    func testParseCommitFilesHandlesBinaryModeOnlyDeletedAndQuotedPaths() {
        let patch = [
            "diff --git a/img/new.png b/img/new.png",
            "new file mode 100644",
            "index 0000000..abc",
            "Binary files /dev/null and b/img/new.png differ",
            "diff --git a/run.sh b/run.sh",
            "old mode 100644",
            "new mode 100755",
            "diff --git \"a/docs/\\345\\217\\215\\346\\226\\271.md\" \"b/docs/\\345\\217\\215\\346\\226\\271.md\"",
            "new file mode 100644",
            "index 0000000..def",
            "--- /dev/null",
            "+++ \"b/docs/\\345\\217\\215\\346\\226\\271.md\"",
            "@@ -0,0 +1,2 @@",
            "+one",
            "+two",
            "diff --git a/old.txt b/old.txt",
            "deleted file mode 100644",
            "index 123..000",
            "--- a/old.txt",
            "+++ /dev/null",
            "@@ -1,2 +0,0 @@",
            "-gone",
            "-bye",
        ].joined(separator: "\n")
        let files = GitPatchParser.parseCommitFiles(patch)
        XCTAssertEqual(files.map(\.code), ["A", "M", "A", "D"])
        XCTAssertEqual(files.map(\.path), ["img/new.png", "run.sh", "docs/反方.md", "old.txt"])
        XCTAssertEqual(files.map(\.insertions), [0, 0, 2, 0])
        XCTAssertEqual(files.map(\.deletions), [0, 0, 0, 2])
        XCTAssertEqual(files[3].oldPath, "old.txt")
        XCTAssertEqual(files[0].totals, GitChangeTree.Totals(insertions: 0, deletions: 0))
        XCTAssertTrue(files[0].isBinary)
        XCTAssertFalse(files[1].isBinary)
        XCTAssertFalse(files[2].isBinary)
    }

    func testParseFileContentPreservesLinesAndDetectsBinary() {
        XCTAssertEqual(GitPatchParser.parseFileContent("first\nsecond\n"), .text(["first", "second"]))
        XCTAssertEqual(GitPatchParser.parseFileContent("first\r\nsecond\r\n"), .text(["first", "second"]))
        XCTAssertEqual(GitPatchParser.parseFileContent(""), .text([]))
        XCTAssertEqual(GitPatchParser.parseFileContent("a\n\nb\n"), .text(["a", "", "b"]))
        XCTAssertEqual(GitPatchParser.parseFileContent("a\u{0}b"), .binary)
        XCTAssertEqual(GitPatchParser.parseFileContent(Data([0xFF, 0xFE])), .binary)
    }

    @MainActor
    func testCommitFileDrilldownResetsWhenSwitchingCommitOrClosing() {
        let state = GitWorkspaceState()
        let file = GitPatchParser.CommitFile(
            code: "M",
            path: "Sources/A.swift",
            oldPath: nil,
            insertions: 1,
            deletions: 0,
            lines: [GitDiffParser.Line(kind: .add, oldNumber: nil, newNumber: 1, text: "x")]
        )
        state.activeCommitSHA = "aaa"
        state.commitFiles = [file]
        state.selectCommitFile("Sources/A.swift")
        XCTAssertEqual(state.activeCommitFile, file)
        XCTAssertEqual(state.activeCommitFileIndex, 0)
        XCTAssertEqual(state.commitFileDiffLines.count, 1)

        // Re-clicking a commit always returns to its file list.
        state.selectCommit("aaa")
        XCTAssertEqual(state.activeCommitSHA, "aaa")
        XCTAssertNil(state.activeCommitFilePath)
        XCTAssertTrue(state.commitFileDiffLines.isEmpty)

        state.selectCommitFile("Sources/A.swift")
        state.closeCommitFile()
        XCTAssertNil(state.activeCommitFilePath)
        XCTAssertTrue(state.commitFileDiffLines.isEmpty)
    }

    @MainActor
    func testDiffViewModeDefaultsToDiffAndPersistsAcrossSelection() {
        let state = GitWorkspaceState()
        XCTAssertEqual(state.diffViewMode, .diff)
        state.setDiffViewMode(.full)
        XCTAssertEqual(state.diffViewMode, .full)
        let file = GitPatchParser.CommitFile(
            code: "M",
            path: "Sources/A.swift",
            oldPath: nil,
            insertions: 1,
            deletions: 0,
            lines: [GitDiffParser.Line(kind: .add, oldNumber: nil, newNumber: 1, text: "x")]
        )
        state.activeCommitSHA = "aaa"
        state.commitFiles = [file]
        state.selectCommitFile("Sources/A.swift")
        XCTAssertEqual(state.diffViewMode, .full)
        state.closeCommitFile()
        XCTAssertNil(state.fullFileContent)
        XCTAssertFalse(state.isLoadingFullFile)
        state.setDiffViewMode(.diff)
        XCTAssertEqual(state.diffViewMode, .diff)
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
        let deleteBranch = GitCopy.pendingMessage(.deleteBranch(name: "feat/x"))
        XCTAssertTrue(deleteBranch.contains("feat/x"))
        let forceDelete = GitCopy.pendingMessage(.forceDeleteBranch(name: "feat/x", message: "not merged"))
        XCTAssertTrue(forceDelete.contains("feat/x"))
        let deleteRemote = GitCopy.pendingMessage(.deleteRemoteBranch(remote: "origin/feat/x"))
        XCTAssertTrue(deleteRemote.contains("origin/feat/x"))
        let rebase = GitCopy.pendingMessage(.rebaseDirty(source: "main", dirty: 2))
        XCTAssertTrue(rebase.contains("main"))
        XCTAssertTrue(rebase.contains("2"))
        let track = GitCopy.pendingMessage(.stashTrack(remote: "origin/feat/x", local: "feat/x", dirty: 3))
        XCTAssertTrue(track.contains("origin/feat/x"))
        XCTAssertTrue(track.contains("3"))
        let switchConfirm = GitCopy.pendingMessage(.confirmSwitch(target: "feat/git-merge"))
        XCTAssertTrue(switchConfirm.contains("feat/git-merge"))
        let remoteConfirm = GitCopy.pendingMessage(.confirmCheckoutRemote(remote: "origin/feat/x", local: "feat/x"))
        XCTAssertTrue(remoteConfirm.contains("origin/feat/x"))
        XCTAssertTrue(remoteConfirm.contains("feat/x"))
    }

    func testBranchTreeGroupsFeatSiblingsUnderFeatRow() {
        let names = ["main", "feat/1", "feat/2"]
        let folded = GitBranchTree.rows(for: names, scope: "local")
        XCTAssertEqual(folded.map(\.displayName), ["main", "feat"])
        XCTAssertEqual(folded[1].kind, .group(count: 2, hasBranch: false))
        XCTAssertEqual(folded[1].groupKey, "local:feat")

        let expanded = GitBranchTree.rows(for: names, scope: "local", expanded: ["local:feat"])
        XCTAssertEqual(expanded.map(\.displayName), ["main", "feat", "1", "2"])
        XCTAssertEqual(expanded.filter { !$0.isGroup }.map(\.name), ["main", "feat/1", "feat/2"])
        XCTAssertEqual(expanded.filter { !$0.isGroup }.map(\.depth), [0, 1, 1])
    }

    func testBranchTreeLimitedCapsRowsAndReportsRemaining() {
        let rows = GitBranchTree.rows(
            for: ["main", "b", "c", "d", "e", "f", "g"],
            scope: "local"
        )
        let first = GitBranchTree.limited(rows, rowLimit: 6)
        XCTAssertEqual(first.rows.map(\.name), ["main", "b", "c", "d", "e", "f"])
        XCTAssertEqual(first.hiddenRowCount, 1)

        let all = GitBranchTree.limited(rows, rowLimit: 20)
        XCTAssertEqual(all.rows, rows)
        XCTAssertEqual(all.hiddenRowCount, 0)

        let none = GitBranchTree.limited(rows, rowLimit: 0)
        XCTAssertTrue(none.rows.isEmpty)
        XCTAssertEqual(none.hiddenRowCount, rows.count)
    }

    @MainActor
    func testBranchSectionPaginationAddsOneBatchPerTapAndResets() {
        let state = GitWorkspaceState()
        XCTAssertEqual(state.branchVisibleLimit(for: .local), GitWorkspaceState.branchSectionPageSize)
        state.showMoreBranches(.local)
        XCTAssertEqual(
            state.branchVisibleLimit(for: .local),
            GitWorkspaceState.branchSectionPageSize * 2
        )
        XCTAssertEqual(state.branchVisibleLimit(for: .remote), GitWorkspaceState.branchSectionPageSize)
        XCTAssertEqual(GitWorkspaceState.recentBranchDefaultCount, 3)
        XCTAssertEqual(GitWorkspaceState.recentBranchMaxCount, 6)
        state.recentBranchesExpanded = true
        state.resetBranchSectionLimits()
        XCTAssertEqual(state.branchVisibleLimit(for: .local), GitWorkspaceState.branchSectionPageSize)
        XCTAssertFalse(state.recentBranchesExpanded)
    }

    @MainActor
    func testHistoryRowsPairCommitsWithGraphLayout() {
        let state = GitWorkspaceState()
        let commits = [
            GitWorkspaceModel.CommitEntry(
                sha: "m", shortSHA: "m", author: "a", relativeDate: "now",
                parents: ["x", "y"], refs: [], subject: "merge"
            ),
            GitWorkspaceModel.CommitEntry(
                sha: "y", shortSHA: "y", author: "a", relativeDate: "now",
                parents: [], refs: [], subject: "side"
            ),
            GitWorkspaceModel.CommitEntry(
                sha: "x", shortSHA: "x", author: "a", relativeDate: "now",
                parents: [], refs: [], subject: "main"
            ),
        ]
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", commits: commits),
            changes: []
        )
        XCTAssertEqual(state.historyRows.map(\.id), ["m", "y", "x"])
        XCTAssertEqual(state.historyRows.map(\.graph.lane), [0, 1, 0])
        XCTAssertEqual(state.historyLaneCount, 2)
        XCTAssertTrue(state.historyRows[0].graph.isMerge)
    }

    @MainActor
    func testHistorySearchFuzzyAndAuthorScope() {
        let state = GitWorkspaceState()
        let commits = [
            GitWorkspaceModel.CommitEntry(
                sha: "a3f9c21", shortSHA: "a3f9c21", author: "ygliu", relativeDate: "now",
                parents: [], refs: ["HEAD → main"], subject: "Git 面板：提交历史泳道图"
            ),
            GitWorkspaceModel.CommitEntry(
                sha: "19e4c77", shortSHA: "19e4c77", author: "wanghao01", relativeDate: "now",
                parents: [], refs: [], subject: "护眼主题：新增青釉与松墨两套配色"
            ),
        ]
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", commits: commits),
            changes: []
        )
        state.historyQuery = "泳道"
        XCTAssertEqual(state.historySearchHits.map(\.id), ["a3f9c21"])
        XCTAssertNotNil(state.historySearchHits.first?.indices["subject"])

        state.historyQuery = "wang"
        state.historyScope = .author
        XCTAssertEqual(state.historySearchHits.map(\.id), ["19e4c77"])
        XCTAssertEqual(state.historySearchHits.first?.indices["author"], Set(0..<4))

        state.historyScope = .all
        state.historyQuery = "zzz"
        XCTAssertTrue(state.historySearchHits.isEmpty)
    }

    @MainActor
    func testTrackedAndUntrackedFolderExpansionAreIndependent() {
        let state = GitWorkspaceState()
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main"),
            changes: [
                GitChangeTree.Change(code: "M", path: "docs/index.md", insertions: 2, deletions: 1),
                GitChangeTree.Change(code: "?", path: "docs/new.md", insertions: 3, deletions: 0),
            ]
        )
        XCTAssertEqual(state.rows.count, 2)

        state.toggleDir("docs", section: .tracked)
        XCTAssertEqual(
            GitChangeTree.expandedPaths(in: state.expandedDirs, section: .tracked),
            ["docs"]
        )
        XCTAssertTrue(
            GitChangeTree.expandedPaths(in: state.expandedDirs, section: .untracked).isEmpty
        )
        // Only the tracked `docs` shows its child; untracked `docs` stays folded.
        XCTAssertEqual(state.rows.map(\.depth), [0, 1, 0])

        state.toggleDir("docs", section: .untracked)
        XCTAssertEqual(state.rows.map(\.depth), [0, 1, 0, 1])

        state.toggleDir("docs", section: .tracked)
        XCTAssertEqual(state.rows.map(\.depth), [0, 0, 1])
        XCTAssertFalse(state.allExpanded)

        state.toggleExpandAll()
        XCTAssertTrue(state.allExpanded)
        XCTAssertEqual(state.rows.count, 4)
    }

    func testExpansionKeysAreSectionScopedAndRemapKeepsPrefix() {
        let keys: Set<String> = ["tracked:docs", "untracked:docs", "tracked:docs/sub"]
        XCTAssertEqual(
            GitChangeTree.expandedPaths(in: keys, section: .tracked),
            ["docs", "docs/sub"]
        )
        XCTAssertEqual(
            GitChangeTree.expandedPaths(in: keys, section: .untracked),
            ["docs"]
        )
        let remapped = GitChangeTree.remappingExpansionKeys(keys) { path in
            path.hasPrefix("docs")
                ? "documents" + String(path.dropFirst("docs".count))
                : path
        }
        XCTAssertEqual(
            remapped,
            ["tracked:documents", "untracked:documents", "tracked:documents/sub"]
        )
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

    func testGitTabAvailabilityDecisionRequiresMatchingCheckedFolder() {
        XCTAssertFalse(GitWorkspaceState.shouldDisableGitTab(
            checkedPath: nil, available: false, currentPath: "/tmp/a"
        ))
        XCTAssertFalse(GitWorkspaceState.shouldDisableGitTab(
            checkedPath: "/tmp/a", available: true, currentPath: "/tmp/a"
        ))
        // A stale check for another folder must not disable the current tab.
        XCTAssertFalse(GitWorkspaceState.shouldDisableGitTab(
            checkedPath: "/tmp/other", available: false, currentPath: "/tmp/a"
        ))
        XCTAssertTrue(GitWorkspaceState.shouldDisableGitTab(
            checkedPath: "/tmp/a", available: false, currentPath: "/tmp/a"
        ))
    }

    @MainActor
    func testMissingRepositoryFallsBackToFilesAndClearsGitState() {
        let store = WorkspaceStore(
            persistence: InMemoryPersistence(),
            engineFactory: { TestEngine() }
        )
        store.setFileTreePage(.git)
        let git = store.gitWorkspace
        let noRepo = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(error: "Not a git repository (or git is unavailable)."),
            changes: []
        )
        git.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main"),
            changes: sampleChanges()
        )
        git.pending = .mergeAborted(message: "conflict")
        git.notice = GitNotice(tone: .error, text: "failed")
        git.branchPickerOpen = true
        git.activePath = sampleChanges()[0].path
        git.selectedPaths = Set(git.allFiles)
        git.expandedDirs = git.allDirs
        git.activeCommitSHA = "aaa"
        git.commitFiles = [
            GitPatchParser.CommitFile(
                code: "M", path: "Sources/A.swift", oldPath: nil,
                insertions: 1, deletions: 0,
                lines: [GitDiffParser.Line(kind: .add, oldNumber: nil, newNumber: 1, text: "x")]
            )
        ]
        git.activeCommitFilePath = "Sources/A.swift"
        git.commitFileDiffLines = git.commitFiles[0].lines
        git.fullFileContent = .text(["x"])
        git.isLoadingFullFile = true
        git.message = "draft"
        git.selectionInitialized = true

        XCTAssertTrue(GitWorkspaceState.shouldFallBackToFiles(on: noRepo))
        XCTAssertFalse(GitWorkspaceState.shouldFallBackToFiles(on: git.viewState!))

        // Leaving the Git page warrants a notice; refreshing from Files does not.
        XCTAssertTrue(git.fallBackToFilesForMissingRepository())
        XCTAssertEqual(store.fileTreePage, .files)
        XCTAssertFalse(git.fallBackToFilesForMissingRepository())
        XCTAssertNil(git.viewState)
        XCTAssertNil(git.pending)
        XCTAssertNil(git.notice)
        XCTAssertFalse(git.branchPickerOpen)
        XCTAssertNil(git.activePath)
        XCTAssertTrue(git.selectedPaths.isEmpty)
        XCTAssertTrue(git.expandedDirs.isEmpty)
        XCTAssertTrue(git.diffLines.isEmpty)
        XCTAssertTrue(git.diffRaw.isEmpty)
        XCTAssertNil(git.activeCommitSHA)
        XCTAssertTrue(git.commitFiles.isEmpty)
        XCTAssertNil(git.activeCommitFilePath)
        XCTAssertTrue(git.commitFileDiffLines.isEmpty)
        XCTAssertNil(git.fullFileContent)
        XCTAssertFalse(git.isLoadingFullFile)
        XCTAssertTrue(git.message.isEmpty)
        XCTAssertFalse(git.selectionInitialized)
        XCTAssertTrue(git.isGitUnavailableForCurrentFolder)
    }

    func testBranchTreeCollapsesSharedPrefixIntoOneGroup() {
        let names = ["fix/1", "fix/2"]
        let folded = GitBranchTree.rows(for: names, scope: "local")
        XCTAssertEqual(folded.count, 1)
        XCTAssertEqual(folded[0].name, "fix")
        XCTAssertEqual(folded[0].displayName, "fix")
        XCTAssertEqual(folded[0].groupKey, "local:fix")
        XCTAssertEqual(folded[0].kind, .group(count: 2, hasBranch: false))

        let expanded = GitBranchTree.rows(for: names, scope: "local", expandAll: true)
        XCTAssertEqual(expanded.map(\.displayName), ["fix", "1", "2"])
        XCTAssertEqual(expanded.dropFirst().map(\.name), ["fix/1", "fix/2"])
        XCTAssertEqual(expanded.dropFirst().map(\.depth), [1, 1])
        XCTAssertTrue(expanded.dropFirst().allSatisfy { !$0.isGroup })
    }

    func testBranchTreeKeepsUniquePrefixesFlat() {
        let rows = GitBranchTree.rows(for: ["main", "fix/login", "dev"], scope: "local")
        XCTAssertEqual(rows.map(\.name), ["main", "fix/login", "dev"])
        XCTAssertEqual(rows.map(\.displayName), ["main", "fix/login", "dev"])
        XCTAssertTrue(rows.allSatisfy { !$0.isGroup && $0.groupKey == nil })
    }

    func testBranchTreeGroupRowCarriesRealBranchWithoutDuplicatingIt() {
        let rows = GitBranchTree.rows(for: ["fix", "fix/1", "fix/2"], scope: "local", expandAll: true)
        XCTAssertEqual(rows.map(\.displayName), ["fix", "1", "2"])
        XCTAssertEqual(rows[0].kind, .group(count: 2, hasBranch: true))
        XCTAssertEqual(rows[0].name, "fix")
        XCTAssertEqual(rows.dropFirst().map(\.name), ["fix/1", "fix/2"])
    }

    func testBranchTreeCompressesSingleChildChainsToNearestFork() {
        let rows = GitBranchTree.rows(
            for: ["feat/git/history", "feat/git/flatlist"],
            scope: "local",
            expandAll: true
        )
        XCTAssertEqual(rows.map(\.displayName), ["feat/git", "history", "flatlist"])
        XCTAssertEqual(rows[0].groupKey, "local:feat/git")
        XCTAssertEqual(rows.dropFirst().map(\.name), ["feat/git/history", "feat/git/flatlist"])
    }

    func testBranchTreePreservesInputOrderAndNestedGroups() {
        let rows = GitBranchTree.rows(
            for: ["main", "fix/1", "fix/2", "fix/a/x", "fix/a/y", "dev"],
            scope: "local",
            expandAll: true
        )
        XCTAssertEqual(rows.map(\.displayName), ["main", "fix", "1", "2", "fix/a", "x", "y", "dev"])
        XCTAssertEqual(rows[1].kind, .group(count: 4, hasBranch: false))
        XCTAssertEqual(rows[4].kind, .group(count: 2, hasBranch: false))
        XCTAssertEqual(rows[4].groupKey, "local:fix/a")
        XCTAssertEqual(rows[4].depth, 1)
        XCTAssertEqual(rows[5].name, "fix/a/x")
    }

    func testBranchTreeGroupKeysAreScopedAndSearchShowsFullNames() {
        let names = ["fix/1", "fix/2"]
        let local = GitBranchTree.rows(for: names, scope: "local", expanded: ["local:fix"])
        XCTAssertEqual(local.map(\.displayName), ["fix", "1", "2"])
        let remote = GitBranchTree.rows(for: names, scope: "remote", expanded: ["local:fix"])
        XCTAssertEqual(remote.map(\.displayName), ["fix"])
        let searching = GitBranchTree.rows(
            for: names,
            scope: "local",
            expandAll: true,
            showFullNames: true
        )
        XCTAssertEqual(searching.map(\.displayName), ["fix", "fix/1", "fix/2"])
    }

    func testBranchTreeGroupKeysIncludeNestedGroups() {
        let names = ["main", "fix/1", "fix/2", "fix/a/x", "fix/a/y", "feat/git/history", "feat/git/flatlist"]
        XCTAssertEqual(
            GitBranchTree.groupKeys(for: names, scope: "local"),
            ["local:fix", "local:fix/a", "local:feat/git"]
        )
        XCTAssertEqual(GitBranchTree.groupKeys(for: ["main", "dev"], scope: "local"), [])
    }

    @MainActor
    func testBranchGroupsExpandAndCollapseAllWithoutTouchingOtherKeys() {
        let state = GitWorkspaceState()
        state.expandedBranchGroups = ["remote:fix", "local:stale"]
        let keys = Set(GitBranchTree.groupKeys(
            for: ["fix/1", "fix/2", "feat/git/history", "feat/git/flatlist"],
            scope: "local"
        ))
        state.setBranchGroups(keys, expanded: true)
        XCTAssertEqual(state.expandedBranchGroups, ["remote:fix", "local:stale", "local:fix", "local:feat/git"])
        state.setBranchGroups(keys, expanded: false)
        XCTAssertEqual(state.expandedBranchGroups, ["remote:fix", "local:stale"])
    }

    @MainActor
    func testBranchGroupExpandStateTogglesIndependently() {
        let state = GitWorkspaceState()
        XCTAssertTrue(state.expandedBranchGroups.isEmpty)
        state.toggleBranchGroup("local:fix")
        XCTAssertEqual(state.expandedBranchGroups, ["local:fix"])
        state.toggleBranchGroup("remote:fix")
        XCTAssertEqual(state.expandedBranchGroups, ["local:fix", "remote:fix"])
        state.toggleBranchGroup("local:fix")
        XCTAssertEqual(state.expandedBranchGroups, ["remote:fix"])
    }

    func testPushRejectionSurfacesActionableReasonAndKeepsFullOutput() {
        let stderr = """
        To codeup.aliyun.com:64b8aa3c77915b977f7b6c92/qingqi-dsh-enterprise.git
         !\trefs/heads/main:refs/heads/main\t[rejected] (fetch first)
        error: failed to push some refs to 'codeup.aliyun.com:64b8aa3c77915b977f7b6c92/qingqi-dsh-enterprise.git'
        hint: Updates were rejected because the remote contains work that you do not
        hint: have locally. This is usually caused by another repository pushing to
        hint: the same ref. If you want to integrate the remote changes, use
        hint: 'git pull' before pushing again.
        hint: See the 'Note about fast-forwards' in 'git push --help' for details.
        """
        let failure = GitWorkspaceModel.PushFailure.parse(stderr: stderr, exitCode: 1)
        XCTAssertEqual(failure.kind, .nonFastForward)
        XCTAssertTrue(failure.reasons.contains { $0.contains("[rejected]") && $0.contains("fetch first") })
        XCTAssertFalse(failure.reasons.contains { $0.hasPrefix("To codeup") })
        XCTAssertTrue(failure.message.contains("fetch first"))
        let detail = failure.detail(
            repo: "/Users/ygliu/IdeaProjects/qingqi-dsh-enterprise",
            branch: "main",
            hasUpstream: true
        )
        XCTAssertTrue(detail.contains("git -C /Users/ygliu/IdeaProjects/qingqi-dsh-enterprise push"))
        XCTAssertTrue(detail.contains("exit status: 1"))
        XCTAssertTrue(detail.contains("hint: Updates were rejected"))
        XCTAssertTrue(detail.contains("To codeup.aliyun.com"))
    }

    func testPushFailureIgnoresRemoteProgressLines() {
        let stderr = """
        remote: Resolving deltas: 100% (1/1), completed with 1 local object.
        remote: error: protected branch: main
        ! [remote rejected] main -> main (pre-receive hook declined)
        error: failed to push some refs to 'git@example.com:team/repo.git'
        """
        let failure = GitWorkspaceModel.PushFailure.parse(stderr: stderr, exitCode: 1)
        XCTAssertEqual(failure.kind, .rejected)
        XCTAssertFalse(failure.reasons.contains { $0.contains("Resolving deltas") })
        XCTAssertTrue(failure.message.contains("protected branch: main"))
    }

    func testPushHookRejectionIsNotMisclassifiedAsNonFastForward() {
        let stderr = """
        remote: error: protected branch: main
        ! [remote rejected] main -> main (pre-receive hook declined)
        error: failed to push some refs to 'git@example.com:team/repo.git'
        """
        let failure = GitWorkspaceModel.PushFailure.parse(stderr: stderr, exitCode: 1)
        XCTAssertEqual(failure.kind, .rejected)
        XCTAssertTrue(failure.reasons.contains { $0.contains("protected branch: main") })
        XCTAssertTrue(failure.reasons.contains { $0.contains("pre-receive hook declined") })
        XCTAssertTrue(failure.message.contains("protected branch: main"))
        XCTAssertFalse(failure.message.contains("non-fast-forward"))
    }

    func testPushAuthenticationFailureKeepsRawOutputAndReason() {
        let stderr = """
        git@codeup.aliyun.com: Permission denied (publickey).
        fatal: Could not read from remote repository.

        Please make sure you have the correct access rights
        and the repository exists.
        """
        let failure = GitWorkspaceModel.PushFailure.parse(stderr: stderr, exitCode: 128)
        XCTAssertEqual(failure.kind, .authentication)
        XCTAssertTrue(failure.reasons.contains { $0.contains("Permission denied") })
        XCTAssertTrue(failure.message.contains("Permission denied"))
        XCTAssertTrue(failure.raw.contains("Please make sure you have the correct access rights"))
    }

    func testPushFailureWithNoStderrStillReportsExitStatus() {
        let failure = GitWorkspaceModel.PushFailure.parse(stderr: "", exitCode: 1)
        XCTAssertEqual(failure.kind, .other)
        XCTAssertEqual(failure.reasons, ["git exited with status 1"])
        XCTAssertTrue(failure.message.contains("git exited with status 1"))
    }

    // MARK: - Files tree header branch resolution

    @MainActor
    func testCurrentFolderBranchUsesProbeOnlyForMatchingFolder() {
        let state = GitWorkspaceState()
        let path = state.repoDir.path
        XCTAssertNil(state.currentFolderBranch)

        state.applyProbeResult(path: path + "-other", available: true, branch: "stale")
        XCTAssertNil(state.currentFolderBranch)

        state.applyProbeResult(path: path, available: true, branch: "feat/branch-chip")
        XCTAssertEqual(state.currentFolderBranch, "feat/branch-chip")

        state.applyProbeResult(path: path, available: false, branch: nil)
        XCTAssertNil(state.currentFolderBranch)
        XCTAssertFalse(state.hasUsableRepository)
    }

    @MainActor
    func testSnapshotBranchForCurrentFolderIsRepoScoped() {
        let state = GitWorkspaceState()
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", repoPath: "/tmp/not-this-repo"),
            changes: []
        )
        XCTAssertNil(state.snapshotBranchForCurrentFolder)

        let root = GitWatcher.worktreeRoot(near: state.repoDir)?.path ?? state.repoDir.path
        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "feat/branch-chip", repoPath: root),
            changes: []
        )
        XCTAssertEqual(state.snapshotBranchForCurrentFolder, "feat/branch-chip")

        state.viewState = GitWorkspaceModel.GitViewState(
            snapshot: GitWorkspaceModel.Snapshot(branch: "main", repoPath: root, error: "Not a git repository"),
            changes: []
        )
        XCTAssertNil(state.snapshotBranchForCurrentFolder)
    }
}
