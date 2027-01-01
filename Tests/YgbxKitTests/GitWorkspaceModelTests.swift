import XCTest
@testable import YgbxKit

/// Pure-parser coverage for `GitWorkspaceModel` — the git-output decoding
/// behind the Git view. No subprocesses: the runners are thin
/// `WorktreeManager.runGit` wrappers, the parsing is where bugs hide.
final class GitWorkspaceModelTests: XCTestCase {
    // MARK: - parsePorcelain

    func testParsePorcelainStatusClasses() {
        let output = """
        M  staged-modified.swift
         M worktree-modified.swift
        A  added.swift
        D  deleted.swift
        ?? untracked.txt
        """
        let files = GitWorkspaceModel.parsePorcelain(output)
        XCTAssertEqual(files.map(\.code), ["M", "M", "A", "D", "?"])
        XCTAssertEqual(files.map(\.path), [
            "staged-modified.swift",
            "worktree-modified.swift",
            "added.swift",
            "deleted.swift",
            "untracked.txt",
        ])
    }

    func testParsePorcelainRenameConflictAndSpaces() {
        // Renames carry `old -> new` (keep the new name); unmerged pairs
        // collapse to U; paths with spaces survive verbatim.
        let output = """
        R  old/name.txt -> new/name.txt
        UU conflicted.txt
        M  my file with spaces.txt
        """
        let files = GitWorkspaceModel.parsePorcelain(output)
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(
            files[0],
            GitWorkspaceModel.ChangedFile(code: "R", path: "new/name.txt", oldPath: "old/name.txt")
        )
        XCTAssertEqual(files[1], GitWorkspaceModel.ChangedFile(code: "U", path: "conflicted.txt"))
        XCTAssertEqual(files[2], GitWorkspaceModel.ChangedFile(code: "M", path: "my file with spaces.txt"))
    }

    func testParsePorcelainEmptyIsCleanTree() {
        XCTAssertTrue(GitWorkspaceModel.parsePorcelain("").isEmpty)
        XCTAssertTrue(GitWorkspaceModel.parsePorcelain("\n").isEmpty)
    }

    /// Production feeds `git status --porcelain -z`: raw NUL-separated paths
    /// keep spaces and non-ASCII names (no C-style quoting) and rename entries
    /// carry the original path as their own trailing field.
    func testParsePorcelainZHandlesSpacesUnicodeAndRenames() {
        let output = "?? my file with spaces.txt\u{0}?? docs/自动更新.md\u{0}R  new/名.txt\u{0}old/名.txt\u{0}UU conflict.txt\u{0}"
        let files = GitWorkspaceModel.parsePorcelain(output)
        XCTAssertEqual(files.map(\.code), ["?", "?", "R", "U"])
        XCTAssertEqual(files.map(\.path), [
            "my file with spaces.txt",
            "docs/自动更新.md",
            "new/名.txt",
            "conflict.txt",
        ])
        XCTAssertEqual(files[2].oldPath, "old/名.txt")
    }

    func testSplitChangesSeparatesTrackedFromUntracked() {
        let changes = [
            GitChangeTree.Change(code: "M", path: "Sources/A.swift", insertions: 4, deletions: 1),
            GitChangeTree.Change(code: "?", path: "notes/new.md", insertions: 2, deletions: 0),
            GitChangeTree.Change(code: "A", path: "Sources/B.swift", insertions: 9, deletions: 0),
        ]
        let split = GitWorkspaceModel.splitChanges(changes)
        XCTAssertEqual(split.tracked.map(\.path), ["Sources/A.swift", "Sources/B.swift"])
        XCTAssertEqual(split.untracked.map(\.path), ["notes/new.md"])
        XCTAssertTrue(GitWorkspaceModel.splitChanges([]).tracked.isEmpty)
        XCTAssertTrue(GitWorkspaceModel.splitChanges([]).untracked.isEmpty)
    }

    func testParseNumstatZHandlesSpacesAndRenames() {
        let output = "12\t4\tSources/A.swift\u{0}3\t0\tmy file.txt\u{0}0\t0\t\u{0}old name.txt\u{0}new name.txt\u{0}"
        let stats = GitWorkspaceModel.parseNumstat(output)
        XCTAssertEqual(stats["Sources/A.swift"]?.insertions, 12)
        XCTAssertEqual(stats["my file.txt"]?.insertions, 3)
        XCTAssertEqual(stats["new name.txt"]?.insertions, 0)
        XCTAssertEqual(stats["new name.txt"]?.deletions, 0)
    }

    // MARK: - parseAheadBehind

    func testParseAheadBehindTabSeparated() {
        // `rev-list --left-right --count HEAD...@{upstream}` → "ahead\tbehind".
        let ab = GitWorkspaceModel.parseAheadBehind("3\t1")
        XCTAssertEqual(ab?.ahead, 3)
        XCTAssertEqual(ab?.behind, 1)
    }

    func testParseAheadBehindSyncedAndTrailingNewline() {
        let ab = GitWorkspaceModel.parseAheadBehind("0\t0\n")
        XCTAssertEqual(ab?.ahead, 0)
        XCTAssertEqual(ab?.behind, 0)
    }

    func testParseAheadBehindGarbageMeansNoUpstream() {
        // Empty / unparseable output (the command failed: no upstream, or an
        // unborn HEAD) degrades to nil — the caller shows 0/0 and hides the
        // push badge.
        XCTAssertNil(GitWorkspaceModel.parseAheadBehind(""))
        XCTAssertNil(GitWorkspaceModel.parseAheadBehind("fatal: no upstream"))
        XCTAssertNil(GitWorkspaceModel.parseAheadBehind("1\t2\t3"))
    }

    // MARK: - parseBranchFormat

    func testParseBranchFormatRows() {
        // `%(refname:short)%09%(HEAD)%09%(upstream:short)%09%…` — the current
        // row carries `*`, upstream is empty for local-only branches.
        let output = """
        main\t*\torigin/main\t2 hours ago\tab12cd3
        feature/x\t\t\t5 days ago\tef45678
        """
        let branches = GitWorkspaceModel.parseBranchFormat(output)
        XCTAssertEqual(branches.count, 2)
        XCTAssertEqual(branches[0].name, "main")
        XCTAssertTrue(branches[0].isCurrent)
        XCTAssertEqual(branches[0].upstream, "origin/main")
        XCTAssertEqual(branches[0].lastActivity, "2 hours ago")
        XCTAssertEqual(branches[0].shortSHA, "ab12cd3")
        XCTAssertEqual(branches[1].name, "feature/x")
        XCTAssertFalse(branches[1].isCurrent)
        XCTAssertNil(branches[1].upstream)
        XCTAssertEqual(branches[1].shortSHA, "ef45678")
    }

    func testParseBranchFormatEmptyRepo() {
        // A fresh `git init` has no refs — zero rows, not a crash.
        XCTAssertTrue(GitWorkspaceModel.parseBranchFormat("").isEmpty)
        XCTAssertTrue(GitWorkspaceModel.parseBranchFormat("\n\n").isEmpty)
    }

    func testParseBranchFormatShortRowStillNames() {
        // A truncated tail (unexpected field count) must not drop the branch.
        let branches = GitWorkspaceModel.parseBranchFormat("solo")
        XCTAssertEqual(branches.count, 1)
        XCTAssertEqual(branches[0].name, "solo")
        XCTAssertFalse(branches[0].isCurrent)
        XCTAssertNil(branches[0].upstream)
    }

    // MARK: - remote branches / worktrees / log

    func testParseRemoteBranchFormatSkipsSymbolicHead() {
        let output = """
        origin/main\t\t2 hours ago\tabc1234
        origin/HEAD\trefs/remotes/origin/main\t2 hours ago\tabc1234
        origin/feat/x\t\tyesterday\tdef5678
        """
        let entries = GitWorkspaceModel.parseRemoteBranchFormat(output)
        XCTAssertEqual(entries.map(\.name), ["origin/main", "origin/feat/x"])
        XCTAssertEqual(entries.map(\.shortSHA), ["abc1234", "def5678"])
        XCTAssertEqual(entries[0].lastActivity, "2 hours ago")
    }

    func testParseWorktreeListMarksMainAndCurrent() {
        let output = """
        worktree /tmp/repo
        HEAD abc123
        branch refs/heads/main

        worktree /tmp/repo-feat
        HEAD def456
        branch refs/heads/feat/x

        worktree /tmp/repo-detached
        HEAD 789abc
        detached
        """
        let entries = GitWorkspaceModel.parseWorktreeList(output, currentPath: "/tmp/repo")
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].branch, "main")
        XCTAssertTrue(entries[0].isMain)
        XCTAssertTrue(entries[0].isCurrent)
        XCTAssertEqual(entries[1].branch, "feat/x")
        XCTAssertFalse(entries[1].isMain)
        XCTAssertFalse(entries[1].isCurrent)
        XCTAssertTrue(entries[2].isDetached)
    }

    func testParseWorktreeListSkipsPrunableAndBareRecords() {
        let output = """
        worktree /tmp/repo
        HEAD abc123
        branch refs/heads/main

        worktree /tmp/repo-gone
        HEAD def456
        branch refs/heads/gone
        prunable gitdir file points to non-existent location

        worktree /tmp/bare.git
        bare
        """
        let entries = GitWorkspaceModel.parseWorktreeList(output, currentPath: "/tmp/repo")
        XCTAssertEqual(entries.map(\.path), ["/tmp/repo"])
        XCTAssertTrue(entries[0].isMain)
    }

    func testParseLogDecodesRefsParentsAndMerge() {
        let output = """
        aaa\t aaa \tygliu\t2 hours ago\taaa bbb\tHEAD -> main, origin/main\tFix the thing
        bbb\tbbb\tygliu\tyesterday\tbbb\t\tPlain commit
        """
        let entries = GitWorkspaceModel.parseLog(output)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].sha, "aaa")
        XCTAssertEqual(entries[0].refs, ["HEAD → main", "origin/main"])
        XCTAssertEqual(entries[0].subject, "Fix the thing")
        XCTAssertTrue(entries[0].isMerge)
        XCTAssertEqual(entries[1].refs, [])
        XCTAssertFalse(entries[1].isMerge)
        XCTAssertEqual(entries[1].subject, "Plain commit")
    }

    // MARK: - remote branch helpers

    func testRemoteBranchNameHelpersSplitAtFirstSlash() {
        XCTAssertEqual(GitWorkspaceModel.remoteName(forRemoteBranch: "origin/main"), "origin")
        XCTAssertEqual(GitWorkspaceModel.remoteBranchName(forRemoteBranch: "origin/main"), "main")
        XCTAssertEqual(GitWorkspaceModel.remoteName(forRemoteBranch: "origin/feat/x"), "origin")
        XCTAssertEqual(GitWorkspaceModel.remoteBranchName(forRemoteBranch: "origin/feat/x"), "feat/x")
        XCTAssertEqual(GitWorkspaceModel.localBranchName(forRemoteBranch: "origin/feat/x"), "feat/x")
        XCTAssertNil(GitWorkspaceModel.remoteName(forRemoteBranch: "main"))
        XCTAssertNil(GitWorkspaceModel.remoteBranchName(forRemoteBranch: "origin/"))
        XCTAssertEqual(GitWorkspaceModel.localBranchName(forRemoteBranch: "main"), "main")
    }

    func testOutcomeDefaultsToNoForceHint() {
        let outcome = GitWorkspaceModel.Outcome(ok: false, message: "x")
        XCTAssertFalse(outcome.committed)
        XCTAssertFalse(outcome.requiresForce)
    }

    // MARK: - summarize

    func testSummarizeKeepsFirstMeaningfulLineClipped() {
        let stderr = """

        error: failed to push some refs to 'origin'
        hint: Updates were rejected because the remote contains work
        """
        XCTAssertEqual(
            GitWorkspaceModel.summarize(stderr),
            "error: failed to push some refs to 'origin'"
        )

        let long = String(repeating: "x", count: 200)
        let clipped = GitWorkspaceModel.summarize(long)
        XCTAssertEqual(clipped.count, 141) // 140 chars + ellipsis
        XCTAssertTrue(clipped.hasSuffix("…"))
    }

    // MARK: - probeRepository (real git fixtures)

    private func tempProbeDir() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-probe-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func gitProbe(_ args: [String], in dir: URL) {
        _ = GitStatusFetcher.runGit(["-C", dir.path] + args, timeout: 5)
    }

    func testProbeRepositoryReportsUnavailableOutsideRepo() {
        let dir = tempProbeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = GitWorkspaceModel.probeRepository(near: dir)
        XCTAssertFalse(result.available)
        XCTAssertNil(result.branch)
    }

    func testProbeRepositoryReadsCheckedOutBranchAndFollowsSwitch() {
        let repo = tempProbeDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        gitProbe(["init", "--initial-branch=main"], in: repo)
        gitProbe([
            "-c", "user.email=t@e.com", "-c", "user.name=T",
            "commit", "--allow-empty", "-m", "init", "--no-gpg-sign",
        ], in: repo)
        XCTAssertEqual(GitWorkspaceModel.probeRepository(near: repo).branch, "main")

        let nested = repo.appendingPathComponent("docs/sub")
        try? FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        XCTAssertEqual(GitWorkspaceModel.probeRepository(near: nested).branch, "main")

        gitProbe(["checkout", "-q", "-b", "feat/branch-chip"], in: repo)
        XCTAssertEqual(GitWorkspaceModel.probeRepository(near: nested).branch, "feat/branch-chip")
    }

    func testProbeRepositoryResolvesDetachedAndUnbornHeads() {
        let repo = tempProbeDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        gitProbe(["init", "--initial-branch=main"], in: repo)
        // Unborn HEAD: branch name comes from the symbolic ref.
        let unborn = GitWorkspaceModel.probeRepository(near: repo)
        XCTAssertTrue(unborn.available)
        XCTAssertEqual(unborn.branch, "main")

        gitProbe([
            "-c", "user.email=t@e.com", "-c", "user.name=T",
            "commit", "--allow-empty", "-m", "init", "--no-gpg-sign",
        ], in: repo)
        gitProbe(["checkout", "-q", "--detach", "HEAD"], in: repo)
        let detached = GitWorkspaceModel.probeRepository(near: repo)
        XCTAssertTrue(detached.available)
        XCTAssertNotNil(detached.branch)
        XCTAssertNotNil(detached.branch?.range(of: "^[0-9a-f]{7,}$", options: .regularExpression))
    }

    // MARK: - recent branches

    func testParseRecentBranchesPinsCurrentThenCheckoutsAndCapsSix() {
        let reflog = """
        checkout: moving from feat/3 to fix/b
        checkout: moving from main to feat/3
        commit: ordinary commit entry
        checkout: moving from fix/a to main
        checkout: moving from feat/2 to fix/a
        checkout: moving from main to feat/2
        checkout: moving from feat/1 to main
        checkout: moving from main to feat/1
        checkout: moving from main to no-such-branch
        """
        let locals = ["main", "feat/1", "feat/2", "feat/3", "fix/a", "fix/b", "dev"]
        let recent = GitWorkspaceModel.parseRecentBranches(
            reflog: reflog,
            currentBranch: "main",
            localBranches: locals
        )
        XCTAssertEqual(recent, ["main", "fix/b", "feat/3", "fix/a", "feat/2", "feat/1"])
        XCTAssertEqual(recent.count, GitWorkspaceModel.recentBranchLimit)
        XCTAssertEqual(GitWorkspaceModel.recentBranchLimit, 6)

        let firstThree = GitWorkspaceModel.parseRecentBranches(
            reflog: reflog,
            currentBranch: "main",
            localBranches: locals,
            limit: 3
        )
        XCTAssertEqual(firstThree, ["main", "fix/b", "feat/3"])
    }

    func testFetchSnapshotListsRecentBranchesFromCheckoutReflog() throws {
        let repo = tempProbeDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try initRepoForMerge(repo)
        try commitFile("base.txt", "base", message: "init", in: repo)
        gitProbe(["checkout", "-q", "-b", "feat/1"], in: repo)
        gitProbe(["checkout", "-q", "main"], in: repo)
        gitProbe(["checkout", "-q", "-b", "feat/2"], in: repo)
        gitProbe(["checkout", "-q", "main"], in: repo)

        let snapshot = GitWorkspaceModel.fetchSnapshot(near: repo, fallbackBranch: "main")
        XCTAssertEqual(snapshot.branch, "main")
        XCTAssertEqual(Array(snapshot.recentBranches.prefix(3)), ["main", "feat/2", "feat/1"])
        XCTAssertLessThanOrEqual(snapshot.recentBranches.count, GitWorkspaceModel.recentBranchLimit)
    }

    // MARK: - mergeBranches (real git fixtures)

    private func initRepoForMerge(_ repo: URL) throws {
        gitProbe(["init", "--initial-branch=main"], in: repo)
        gitProbe(["config", "user.email", "t@e.com"], in: repo)
        gitProbe(["config", "user.name", "T"], in: repo)
    }

    private func commitFile(_ name: String, _ content: String, message: String, in repo: URL) throws {
        try content.write(
            to: repo.appendingPathComponent(name),
            atomically: true,
            encoding: .utf8
        )
        gitProbe(["add", "."], in: repo)
        gitProbe(["commit", "-m", message], in: repo)
    }

    func testMergeBranchesChecksOutTargetAndMergesSource() throws {
        let repo = tempProbeDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try initRepoForMerge(repo)
        try commitFile("base.txt", "base", message: "init", in: repo)

        gitProbe(["checkout", "-q", "-b", "b"], in: repo)
        try commitFile("b.txt", "b", message: "b work", in: repo)

        gitProbe(["checkout", "-q", "main"], in: repo)
        gitProbe(["checkout", "-q", "-b", "a"], in: repo)
        try commitFile("a.txt", "a", message: "a work", in: repo)
        XCTAssertEqual(GitWorkspaceModel.probeRepository(near: repo).branch, "a")

        let outcome = GitWorkspaceModel.mergeBranches(repo: repo.path, source: "a", into: "b")
        XCTAssertTrue(outcome.ok, outcome.message)
        XCTAssertTrue(outcome.message.contains("into b"))
        XCTAssertTrue(outcome.message.contains("switched to b"))
        XCTAssertEqual(GitWorkspaceModel.probeRepository(near: repo).branch, "b")
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.appendingPathComponent("a.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.appendingPathComponent("b.txt").path))
    }

    func testMergeBranchesConflictAbortsAndRestoresOriginalBranch() throws {
        let repo = tempProbeDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try initRepoForMerge(repo)
        try commitFile("conflict.txt", "base", message: "init", in: repo)

        gitProbe(["checkout", "-q", "-b", "b"], in: repo)
        try commitFile("conflict.txt", "B", message: "b side", in: repo)

        gitProbe(["checkout", "-q", "main"], in: repo)
        gitProbe(["checkout", "-q", "-b", "a"], in: repo)
        try commitFile("conflict.txt", "A", message: "a side", in: repo)
        XCTAssertEqual(GitWorkspaceModel.probeRepository(near: repo).branch, "a")

        let outcome = GitWorkspaceModel.mergeBranches(repo: repo.path, source: "a", into: "b")
        XCTAssertFalse(outcome.ok)
        XCTAssertTrue(outcome.message.contains("Merge aborted"))
        // The target was checked out for the merge, then conflict aborted and
        // the original branch restored so the working tree stays untouched.
        XCTAssertEqual(GitWorkspaceModel.probeRepository(near: repo).branch, "a")
        let content = try String(
            contentsOf: repo.appendingPathComponent("conflict.txt"),
            encoding: .utf8
        )
        XCTAssertEqual(content, "A")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: repo.appendingPathComponent(".git/MERGE_HEAD").path
        ))
    }

    func testMergeBranchesRejectsSameSourceAndTarget() {
        let repo = tempProbeDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        let outcome = GitWorkspaceModel.mergeBranches(repo: repo.path, source: "main", into: "main")
        XCTAssertFalse(outcome.ok)
        XCTAssertTrue(outcome.message.contains("must differ"))
    }
}
