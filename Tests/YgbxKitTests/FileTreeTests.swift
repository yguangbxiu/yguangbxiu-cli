import XCTest
@testable import YgbxKit

/// Pure listing / flatten / icon logic — nonisolated, no store or MainActor.
final class FileTreeListerTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filetree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func touch(_ relative: String) {
        FileManager.default.createFile(
            atPath: tempRoot.appendingPathComponent(relative).path,
            contents: Data()
        )
    }

    private func mkdir(_ relative: String) throws {
        try FileManager.default.createDirectory(
            at: tempRoot.appendingPathComponent(relative, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    /// Fixture node for the pure flatten/symbol tests — no filesystem behind it.
    private func node(_ path: String, isDirectory: Bool = false) -> FileNode {
        FileNode(
            url: URL(fileURLWithPath: path),
            name: (path as NSString).lastPathComponent,
            isDirectory: isDirectory,
            isSymlink: false
        )
    }

    // MARK: children(of:)

    func testChildrenSortsDirectoriesFirstThenNaturally() throws {
        touch("file10.txt")
        touch("file2.txt")
        touch("alpha")
        try mkdir("zebra-dir")
        try mkdir("beta-dir")
        let names = try FileTreeLister.children(of: tempRoot).map(\.name)
        // Directories lead; `file2` before `file10` is the natural-sort
        // (localizedStandardCompare) guarantee.
        XCTAssertEqual(names, ["beta-dir", "zebra-dir", "alpha", "file2.txt", "file10.txt"])
    }

    func testChildrenShowsDotfilesButHidesGitAndDSStore() throws {
        touch(".env")
        touch(".DS_Store")
        touch("readme.md")
        try mkdir(".git")
        let names = try FileTreeLister.children(of: tempRoot).map(\.name)
        XCTAssertEqual(Set(names), [".env", "readme.md"])
    }

    func testChildrenThrowsOnMissingDirectory() {
        let missing = tempRoot.appendingPathComponent("nope", isDirectory: true)
        XCTAssertThrowsError(try FileTreeLister.children(of: missing))
    }

    func testSymlinkToDirectoryIsNotExpandable() throws {
        // Expanding through links is what would make cycles representable —
        // a symlink must come back as a non-directory leaf.
        try mkdir("real")
        let link = tempRoot.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: tempRoot.appendingPathComponent("real", isDirectory: true)
        )
        let nodes = try FileTreeLister.children(of: tempRoot)
        let linkNode = try XCTUnwrap(nodes.first { $0.name == "link" })
        XCTAssertTrue(linkNode.isSymlink)
        XCTAssertFalse(linkNode.isDirectory)
    }

    // MARK: flatten

    func testFlattenWalksExpandedDirsDepthFirst() {
        let rows = FileTreeLister.flatten(
            root: URL(fileURLWithPath: "/root"),
            childrenByDir: [
                "/root": [node("/root/src", isDirectory: true), node("/root/a.txt")],
                "/root/src": [node("/root/src/main.swift")],
            ],
            expandedDirs: ["/root/src"],
            failedDirs: []
        )
        XCTAssertEqual(rows.map(\.id), ["/root/src", "/root/src/main.swift", "/root/a.txt"])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 0])
        XCTAssertEqual(rows.map(\.isExpanded), [true, false, false])
    }

    func testFlattenSkipsCollapsedSubtrees() {
        let rows = FileTreeLister.flatten(
            root: URL(fileURLWithPath: "/root"),
            childrenByDir: [
                "/root": [node("/root/src", isDirectory: true), node("/root/a.txt")],
                "/root/src": [node("/root/src/main.swift")],
            ],
            expandedDirs: [],
            failedDirs: []
        )
        XCTAssertEqual(rows.map(\.id), ["/root/src", "/root/a.txt"])
        XCTAssertEqual(rows.map(\.isExpanded), [false, false])
    }

    func testFlattenEmitsPlaceholderForFailedDir() {
        let rows = FileTreeLister.flatten(
            root: URL(fileURLWithPath: "/root"),
            childrenByDir: ["/root": [node("/root/locked", isDirectory: true)]],
            expandedDirs: ["/root/locked"],
            failedDirs: ["/root/locked"]
        )
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1].depth, 1)
        guard case .placeholder = rows[1].kind else {
            return XCTFail("expected a placeholder row under the failed dir")
        }
    }

    // MARK: symbolName

    func testSymbolNames() {
        XCTAssertEqual(FileTreeLister.symbolName(for: node("/d", isDirectory: true)), "folder.fill")
        XCTAssertEqual(FileTreeLister.symbolName(for: node("/x/shot.PNG")), "photo")
        XCTAssertEqual(FileTreeLister.symbolName(for: node("/x/main.swift")), "doc.text")
    }
}

/// Model behaviour against a real temp directory tree. Fixtures are built
/// per-test (not in `setUp`) — the nonisolated setUp/tearDown overrides
/// can't touch this @MainActor class's state or call `FileTreeModel()`,
/// same reason `WorkspaceStoreTests` builds stores inside test methods.
@MainActor
final class FileTreeModelTests: XCTestCase {
    /// Fresh on-disk tree (`root/src/main.swift`, `root/readme.md`) + model.
    /// Teardown cancels the model's watchers and removes the tree.
    private func makeFixture() throws -> (root: URL, src: URL, model: FileTreeModel) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filetreemodel-\(UUID().uuidString)", isDirectory: true)
        let src = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: src.appendingPathComponent("main.swift").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent("readme.md").path, contents: Data())
        let model = FileTreeModel()
        // Production hops every listing off-main; model tests inject a
        // synchronous runner so row assertions stay deterministic.
        model.listingRunner = { work, apply in apply(work()) }
        addTeardownBlock {
            await model.cancel()
            try? FileManager.default.removeItem(at: root)
        }
        return (root, src, model)
    }

    private func entryNode(id: String, in model: FileTreeModel) throws -> FileNode {
        let row = try XCTUnwrap(model.rows.first { $0.id == id })
        guard case .entry(let node) = row.kind else {
            struct NotAnEntry: Error {}
            XCTFail("row \(id) is not an entry")
            throw NotAnEntry()
        }
        return node
    }

    func testActivateListsOnlyTopLevel() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        // Lazy: `src`'s contents stay unlisted until it's expanded.
        XCTAssertEqual(model.rows.map(\.id), [src.path, root.appendingPathComponent("readme.md").path])
        XCTAssertEqual(model.rows.map(\.depth), [0, 0])
    }

    func testFlatListShowsAllFilesDepthZeroAndRestoresTree() throws {
        let (root, src, model) = try makeFixture()
        model.flatScanRunner = { work, apply in apply(work()) }
        model.activate(root: root)
        model.setFlatList(true)
        XCTAssertTrue(model.isFlatList)
        XCTAssertFalse(model.canToggleFoldAll)
        // Every file, including the nested one, appears flat at depth 0.
        XCTAssertEqual(model.rows.map(\.id), [
            src.appendingPathComponent("main.swift").path,
            root.appendingPathComponent("readme.md").path,
        ])
        XCTAssertTrue(model.rows.allSatisfy { $0.depth == 0 && !$0.isExpanded })
        // Selection still resolves against the flat list.
        model.reveal(src.appendingPathComponent("main.swift"))
        XCTAssertEqual(model.selectedId, src.appendingPathComponent("main.swift").path)
        // Leaving flat mode restores the lazy tree.
        model.setFlatList(false)
        XCTAssertFalse(model.isFlatList)
        XCTAssertEqual(model.rows.map(\.depth), [0, 0])
        XCTAssertEqual(model.rows.first?.id, src.path)
    }

    func testDocsScanIsLazyAndOnlyRunsWhenFilterIsEnabled() throws {
        let (root, _, model) = try makeFixture()
        var pending: (() -> Void)?
        model.listingRunner = { work, apply in
            pending = { apply(work()) }
        }
        var docScans = 0
        model.docScanRunner = { work, apply in
            docScans += 1
            apply(work())
        }

        model.activate(root: root)
        XCTAssertTrue(model.isLoading)
        pending?()
        XCTAssertFalse(model.isLoading)
        // Opening the tree never walks the whole repo for docs.
        XCTAssertEqual(docScans, 0)
        XCTAssertEqual(model.docCount, 0)

        // The whole-tree doc walk only starts when the Docs filter is on.
        model.setDocsOnly(true)
        XCTAssertEqual(docScans, 1)
        XCTAssertEqual(model.docCount, 1)
    }

    func testCancelledScansBailImmediately() throws {
        let (root, _, _) = try makeFixture()
        XCTAssertTrue(FileTreeLister.scanFlat(root: root, isCancelled: { true }).isEmpty)
        XCTAssertTrue(FileTreeLister.expandAll(root: root, isCancelled: { true }).listed.isEmpty)
        XCTAssertTrue(FileTreeSearch.scanDocs(root: root, isCancelled: { true }).tree.isEmpty)
        XCTAssertTrue(FileTreeSearch.scan(root: root, query: "readme", isCancelled: { true }).isEmpty)
    }

    func testActivateSchedulesRootListingThroughRunner() throws {
        let (root, src, model) = try makeFixture()
        var pending: (() -> Void)?
        model.listingRunner = { work, apply in
            pending = { apply(work()) }
        }

        model.activate(root: root)

        XCTAssertTrue(model.isLoading)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNotNil(pending)

        pending?()
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.rows.map(\.id), [src.path, root.appendingPathComponent("readme.md").path])
    }

    func testNewerRootRefreshSkipsQueuedOlderListing() throws {
        let (root, src, model) = try makeFixture()
        var pending: [() -> Void] = []
        var listedCounts: [Int] = []
        model.listingRunner = { work, apply in
            pending.append {
                let result = work()
                listedCounts.append(result.listed.count)
                apply(result)
            }
        }

        model.activate(root: root)
        model.refresh(dirPath: root.path)
        XCTAssertEqual(pending.count, 2)

        pending[0]()
        XCTAssertEqual(listedCounts, [0], "the superseded queued walk must bail before touching disk")
        XCTAssertTrue(model.isLoading)
        XCTAssertTrue(model.rows.isEmpty)

        pending[1]()
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.rows.map(\.id), [src.path, root.appendingPathComponent("readme.md").path])
    }

    func testDeactivateSkipsQueuedListingBeforeDiskWalk() throws {
        let (root, _, model) = try makeFixture()
        var pending: (() -> FileTreeLister.SubtreeListing)?
        model.listingRunner = { work, _ in pending = work }

        let token = model.activate(root: root)
        model.deactivate(token: token)

        let listing = try XCTUnwrap(pending)()
        XCTAssertTrue(listing.listed.isEmpty)
        XCTAssertTrue(listing.failed.isEmpty)
        XCTAssertFalse(model.isLoading)
    }

    func testSymlinkedRootListsThroughTheLink() throws {
        // Shells report the *logical* cwd, so a symlinked project dir
        // (~/proj → ~/dev/proj) arrives as the link path. The URL-based
        // lister refuses to traverse a symlink final component (ENOTDIR),
        // so the root must be canonicalized or the tree strands on
        // "Folder unavailable". The temp-dir fixtures never cover this —
        // /var and /tmp are Foundation-special-cased — hence a real link.
        let (root, _, model) = try makeFixture()
        let target = root.appendingPathComponent("real-target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: target.appendingPathComponent("inside.txt").path,
            contents: Data()
        )
        let link = root.appendingPathComponent("link-root")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        model.activate(root: link)
        XCTAssertFalse(model.rootError, "a symlinked root must list through the link")
        XCTAssertEqual(
            model.rows.map { ($0.id as NSString).lastPathComponent },
            ["inside.txt"]
        )
        // Root and child keys must share one canonical prefix, or expansion
        // and watcher bookkeeping silently key-miss.
        let rootPath = try XCTUnwrap(model.rootURL?.path)
        XCTAssertTrue(model.rows.allSatisfy { $0.id.hasPrefix(rootPath + "/") })
    }

    func testExpandAndCollapse() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        let srcNode = try entryNode(id: src.path, in: model)

        model.toggleExpanded(srcNode)
        XCTAssertEqual(model.rows.map(\.depth), [0, 1, 0])
        XCTAssertEqual(model.rows[1].id, src.appendingPathComponent("main.swift").path)
        XCTAssertTrue(model.rows[0].isExpanded)

        model.toggleExpanded(srcNode)
        XCTAssertEqual(model.rows.map(\.depth), [0, 0])
        XCTAssertFalse(model.rows[0].isExpanded)
    }

    /// The expand cascade runs off-main in production; a listing that lands
    /// AFTER a superseding mutation must be dropped, not merged — else a
    /// slow first expansion overwrites whatever a fresher refresh saw.
    func testStaleExpandListingCannotOverwriteAFresherRefresh() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        // Capture the cascade instead of applying inline: `work()` runs NOW
        // (listing src before the extra file exists), the apply is parked.
        var pendingApply: (() -> Void)?
        var listingCount = 0
        model.listingRunner = { work, apply in
            let result = work()
            listingCount += 1
            if listingCount == 1 {
                pendingApply = { apply(result) }
            } else {
                apply(result)
            }
        }
        let srcNode = try entryNode(id: src.path, in: model)
        model.toggleExpanded(srcNode)

        let extraId = src.appendingPathComponent("extra.swift").path
        FileManager.default.createFile(atPath: extraId, contents: Data())
        model.refresh(dirPath: src.path)
        XCTAssertTrue(model.rows.contains { $0.id == extraId })

        pendingApply?()   // the pre-refresh listing lands late
        XCTAssertTrue(model.rows.contains { $0.id == extraId },
                      "a superseded cascade must not overwrite the fresher refresh")
    }

    /// Cancellation is PER-DIRECTORY: expanding B while A's listing is
    /// still in flight must not drop A's result — a global token left A
    /// stuck "expanded but empty" until an unrelated event relisted it.
    func testConcurrentExpandsBothLand() throws {
        let (root, src, model) = try makeFixture()
        let docs = root.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: docs.appendingPathComponent("guide.md").path, contents: Data())
        model.activate(root: root)

        var pending: [() -> Void] = []
        model.listingRunner = { work, apply in
            let result = work()
            pending.append { apply(result) }
        }
        let srcNode = try entryNode(id: src.path, in: model)
        let docsNode = try entryNode(id: docs.path, in: model)
        model.toggleExpanded(srcNode)
        model.toggleExpanded(docsNode)   // second expand while the first is in flight
        pending.forEach { $0() }

        XCTAssertTrue(model.rows.contains { $0.id == src.appendingPathComponent("main.swift").path },
                      "expanding docs must not drop src's in-flight listing")
        XCTAssertTrue(model.rows.contains { $0.id == docs.appendingPathComponent("guide.md").path })
    }

    func testRefreshPicksUpExternalCreateAndDelete() throws {
        let (root, _, model) = try makeFixture()
        model.activate(root: root)

        FileManager.default.createFile(atPath: root.appendingPathComponent("new.txt").path, contents: Data())
        model.refresh(dirPath: root.path)
        XCTAssertTrue(model.rows.contains { $0.id == root.appendingPathComponent("new.txt").path })

        try FileManager.default.removeItem(at: root.appendingPathComponent("readme.md"))
        model.refresh(dirPath: root.path)
        XCTAssertFalse(model.rows.contains { $0.id == root.appendingPathComponent("readme.md").path })
    }

    func testDeletedExpandedSubtreeIsPrunedAndSelectionCleared() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        let srcNode = try entryNode(id: src.path, in: model)
        model.toggleExpanded(srcNode)
        model.selectedId = src.appendingPathComponent("main.swift").path

        try FileManager.default.removeItem(at: src)
        model.refresh(dirPath: root.path)

        XCTAssertEqual(model.rows.map(\.id), [root.appendingPathComponent("readme.md").path])
        XCTAssertNil(model.selectedId, "selection pointing into the deleted subtree must clear")
        XCTAssertEqual(model.watchedDirectoryCount, 1, "the deleted dir's watcher must drop; only the root remains")
    }

    func testSetRootResetsExpansionAndSelection() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        let srcNode = try entryNode(id: src.path, in: model)
        model.toggleExpanded(srcNode)
        model.selectedId = src.path

        let otherRoot = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: otherRoot.appendingPathComponent("only.txt").path, contents: Data())

        model.setRoot(otherRoot)
        XCTAssertEqual(model.rows.map(\.id), [otherRoot.appendingPathComponent("only.txt").path])
        XCTAssertNil(model.selectedId)

        // Same-path setRoot is a no-op.
        model.setRoot(otherRoot)
        XCTAssertEqual(model.rows.map(\.id), [otherRoot.appendingPathComponent("only.txt").path])
    }

    func testRootDeletionSetsRootErrorAndRecoversOnActivate() throws {
        let (root, _, model) = try makeFixture()
        model.activate(root: root)
        XCTAssertFalse(model.rootError)

        try FileManager.default.removeItem(at: root)
        model.refresh(dirPath: root.path)
        XCTAssertTrue(model.rootError)
        XCTAssertTrue(model.rows.isEmpty)

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root.appendingPathComponent("back.txt").path, contents: Data())
        model.activate(root: root)
        XCTAssertFalse(model.rootError)
        XCTAssertEqual(model.rows.map(\.id), [root.appendingPathComponent("back.txt").path])
    }

    func testDeactivateDropsWatchersButKeepsExpansion() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        let srcNode = try entryNode(id: src.path, in: model)
        model.toggleExpanded(srcNode)
        XCTAssertEqual(model.watchedDirectoryCount, 2, "root + expanded src")

        model.deactivate()
        XCTAssertEqual(model.watchedDirectoryCount, 0)

        // Re-entry restores the same expanded view and re-arms watchers.
        model.activate(root: root)
        XCTAssertTrue(model.rows.contains { $0.id == src.appendingPathComponent("main.swift").path })
        XCTAssertEqual(model.watchedDirectoryCount, 2)
    }

    func testApplyGitDiffFiltersToRootAndAggregatesAncestors() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)

        let mainSwift = src.appendingPathComponent("main.swift").path
        model.applyGitDiff([
            mainSwift: GitFileDiff(insertions: 10, deletions: 2),
            root.appendingPathComponent("readme.md").path: GitFileDiff(insertions: 1, deletions: 0),
            "/somewhere/else/outside.txt": GitFileDiff(insertions: 99, deletions: 99),
        ])

        // Files keep exact counts; outside-root paths are dropped.
        XCTAssertEqual(model.gitDiff[mainSwift], GitFileDiff(insertions: 10, deletions: 2))
        XCTAssertNil(model.gitDiff["/somewhere/else/outside.txt"])
        // `src` (ancestor dir of main.swift) carries the subtree total for
        // its collapsed-row badge; the root itself is not a row → no entry.
        XCTAssertEqual(model.gitDiffDirTotals[src.path], GitFileDiff(insertions: 10, deletions: 2))
        XCTAssertNil(model.gitDiffDirTotals[root.path])
    }

    func testSetRootClearsGitDiff() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        model.applyGitDiff([
            src.appendingPathComponent("main.swift").path: GitFileDiff(insertions: 3, deletions: 1)
        ])
        XCTAssertFalse(model.gitDiff.isEmpty)

        let otherRoot = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        model.setRoot(otherRoot)
        XCTAssertTrue(model.gitDiff.isEmpty, "a re-rooted tree must not render the old root's badges")
        XCTAssertTrue(model.gitDiffDirTotals.isEmpty)
    }

    func testCancelClearsEverything() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        let srcNode = try entryNode(id: src.path, in: model)
        model.toggleExpanded(srcNode)

        model.cancel()
        XCTAssertEqual(model.watchedDirectoryCount, 0)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNil(model.rootURL)
    }

    /// One live kqueue round-trip: an external write must surface in `rows`
    /// through DirectoryWatcher's debounce without a manual `refresh` call.
    func testWatcherPicksUpExternalWrite() throws {
        let (root, _, model) = try makeFixture()
        model.activate(root: root)
        let liveFile = root.appendingPathComponent("live.txt")
        FileManager.default.createFile(atPath: liveFile.path, contents: Data())

        // Watcher fires on .main after ~200ms; spin the run loop generously
        // (slow CI) and bail as soon as the row lands.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !model.rows.contains(where: { $0.id == liveFile.path }) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(model.rows.contains { $0.id == liveFile.path })
    }

    /// Collapsing the folder holding the selected file hides its row but must
    /// not drop the selection — the preview stays on the file, re-expanding
    /// shows it selected, and `locateCurrentFile` still targets it.
    func testCollapsingSelectedFilesAncestorKeepsSelection() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        let srcNode = try entryNode(id: src.path, in: model)
        model.toggleExpanded(srcNode)
        let file = src.appendingPathComponent("main.swift").path
        model.selectedId = file

        model.toggleExpanded(srcNode)
        XCTAssertFalse(model.rows.contains { $0.id == file })
        XCTAssertEqual(model.selectedId, file, "collapsing must not clear the selected file")

        model.toggleExpanded(try entryNode(id: src.path, in: model))
        XCTAssertTrue(model.rows.contains { $0.id == file })
        XCTAssertEqual(model.selectedId, file)

        // A real deletion after re-expanding still clears the selection.
        try FileManager.default.removeItem(atPath: file)
        model.refresh(dirPath: src.path)
        XCTAssertNil(model.selectedId)
    }

    /// One toolbar toggle: collapsed default → expand every folder (bounded
    /// off-main walk) → collapse every folder, keeping the selected file.
    func testToggleFoldAllExpandsAndCollapsesFolders() throws {
        let (root, src, model) = try makeFixture()
        model.expandAllRunner = { work, apply in apply(work()) }
        model.activate(root: root)
        XCTAssertTrue(model.canToggleFoldAll)
        XCTAssertFalse(model.hasExpandedDirectories)
        let main = src.appendingPathComponent("main.swift").path
        model.selectedId = main

        model.toggleFoldAll()
        XCTAssertTrue(model.hasExpandedDirectories)
        XCTAssertTrue(model.rows.contains { $0.id == src.path && $0.isExpanded })
        XCTAssertTrue(model.rows.contains { $0.id == main })
        XCTAssertEqual(model.selectedId, main)
        XCTAssertEqual(model.watchedDirectoryCount, 2)

        model.toggleFoldAll()
        XCTAssertFalse(model.hasExpandedDirectories)
        XCTAssertFalse(model.rows.contains { $0.id == main })
        XCTAssertEqual(model.selectedId, main, "collapse all keeps the selected file pinned")
        XCTAssertEqual(model.watchedDirectoryCount, 1)
    }

    /// `FileTreeLister.expandAll` is breadth-first and honors its directory
    /// cap so a giant repo can't be walked in one toolbar click.
    func testExpandAllWalkRespectsCaps() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-expandall-\(UUID().uuidString)", isDirectory: true)
        let a = root.appendingPathComponent("a/b", isDirectory: true)
        let c = root.appendingPathComponent("c", isDirectory: true)
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: a.appendingPathComponent("deep.swift").path, contents: Data())
        FileManager.default.createFile(atPath: c.appendingPathComponent("x.swift").path, contents: Data())
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let capped = FileTreeLister.expandAll(root: root, maxDirectories: 2, maxEntries: 100)
        XCTAssertLessThanOrEqual(capped.listed.count + capped.failed.count, 2)
        XCTAssertFalse(capped.expanded.contains(root.path))
        XCTAssertTrue(capped.expanded.contains(root.appendingPathComponent("a").path),
                      "BFS reaches the first subdirectory before the cap stops the walk")
        XCTAssertFalse(capped.expanded.contains(c.path))

        let full = FileTreeLister.expandAll(root: root, maxDirectories: 100, maxEntries: 100)
        XCTAssertTrue(full.expanded.contains(root.appendingPathComponent("a/b").path))
        XCTAssertTrue(full.expanded.contains(c.path))
        XCTAssertEqual(full.listed[a.path]?.map(\.name), ["deep.swift"])
    }

    /// `reveal` on a not-yet-listed ancestor holds the selection until the
    /// async listing lands (production uses the off-main runner).
    func testRevealHoldsSelectionWhileAncestorListingIsInFlight() throws {
        let (root, src, model) = try makeFixture()
        model.activate(root: root)
        var pending: (() -> Void)?
        model.listingRunner = { work, apply in
            pending = { apply(work()) }
        }
        let target = src.appendingPathComponent("main.swift").path
        model.reveal(URL(fileURLWithPath: target))
        XCTAssertFalse(model.rows.contains { $0.id == target })
        XCTAssertEqual(model.selectedId, target, "reveal selection survives the in-flight listing")
        XCTAssertNotNil(pending)
        pending?()
        XCTAssertTrue(model.rows.contains { $0.id == target })
        XCTAssertEqual(model.selectedId, target)

        // A missing target whose ancestors are already cached resolves
        // immediately against the authoritative tree.
        let ghost = src.appendingPathComponent("ghost.swift").path
        model.reveal(URL(fileURLWithPath: ghost))
        XCTAssertNil(model.selectedId, "cached listing without the target clears it")
    }
}

/// Pure fuzzy scorer / highlighter / capped scan — the files-panel search
/// backing (prototype `ftFuzzyScore`).
final class FileTreeSearchTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filesearch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testScoreMatchesSubsequenceAndRewardsRunsAndSegmentStarts() {
        // The prototype's showcase queries must keep working.
        XCTAssertNotNil(FileTreeSearch.score(query: "pksw", text: "Package.swift"))
        XCTAssertNotNil(FileTreeSearch.score(query: "flow", text: "circuit_flow.go"))
        XCTAssertNil(FileTreeSearch.score(query: "zzqx", text: "Package.swift"))
        XCTAssertNil(FileTreeSearch.score(query: "swpa", text: "Package.swift"), "out-of-order chars must not match")
        // Consecutive + segment-start hits outrank scattered lowercase ones.
        let tight = try! XCTUnwrap(FileTreeSearch.score(query: "flow", text: "flow_state.go"))
        let loose = try! XCTUnwrap(FileTreeSearch.score(query: "flow", text: "self_check_low.go"))
        XCTAssertGreaterThan(tight, loose)
    }

    func testMatchedIndicesFormAGreedySubsequence() {
        let hits = FileTreeSearch.matchedIndices(query: "pksw", text: "Package.swift")
        XCTAssertEqual(hits, Set([0, 3, 8, 9]))
        XCTAssertTrue(FileTreeSearch.matchedIndices(query: "", text: "anything").isEmpty)
    }

    func testScanRanksAcrossDirsAndCarriesRelDir() throws {
        let mkdir = { (root: URL, rel: String) throws -> URL in
            let url = root.appendingPathComponent(rel, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let api = try mkdir(tempRoot, "internal/api")
        FileManager.default.createFile(atPath: api.appendingPathComponent("circuit_flow.go").path, contents: Data())
        FileManager.default.createFile(atPath: api.appendingPathComponent("handlers.go").path, contents: Data())
        _ = try mkdir(tempRoot, "node_modules")
        FileManager.default.createFile(
            atPath: tempRoot.appendingPathComponent("node_modules/flow.js").path, contents: Data())
        FileManager.default.createFile(atPath: tempRoot.appendingPathComponent("Makefile").path, contents: Data())

        let hits = FileTreeSearch.scan(root: tempRoot, query: "flow")
        // Ranking: a prefix hit (`flow.js`) outranks a mid-name run
        // (`circuit_flow.go`) — same rule as every editor's fuzzy matcher.
        XCTAssertEqual(hits.first?.node.name, "flow.js")
        let circuit = try XCTUnwrap(hits.first { $0.node.name == "circuit_flow.go" })
        XCTAssertEqual(circuit.relDir, "internal/api")
        XCTAssertFalse(hits.contains { $0.node.name == "handlers.go" })
        XCTAssertFalse(hits.contains { $0.node.name == "Makefile" })

        XCTAssertTrue(FileTreeSearch.scan(root: tempRoot, query: "   ").isEmpty)
        XCTAssertTrue(FileTreeSearch.scan(root: tempRoot, query: "zzzqx").isEmpty)
    }

    func testScanSkipsHiddenGitNoise() throws {
        let git = tempRoot.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: git.appendingPathComponent("hooks", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createFile(atPath: git.appendingPathComponent("hooks/flow.sh").path, contents: Data())
        XCTAssertTrue(FileTreeSearch.scan(root: tempRoot, query: "flow").isEmpty)
    }
}

/// Git-ignored filtering: parser + snapshot semantics (no git subprocess).
final class FileTreeGitIgnoreTests: XCTestCase {
    func testParseSplitsIgnoredDirectoriesAndFiles() {
        let parsed = FileTreeGitIgnore.parse(".build/\0secret.env\0docs/local/\0")
        XCTAssertEqual(parsed.dirs, [".build", "docs/local"])
        XCTAssertEqual(parsed.files, ["secret.env"])
    }

    func testSnapshotMatchesIgnoredEntriesAndDescendants() {
        let snapshot = GitIgnoreSnapshot(
            isRepo: true,
            ignoredDirs: [".build"],
            ignoredFiles: ["secret.env"]
        )
        XCTAssertEqual(snapshot.count, 2)
        XCTAssertTrue(snapshot.isIgnored(relativePath: ".build"))
        XCTAssertTrue(snapshot.isIgnored(relativePath: ".build/debug/out"))
        XCTAssertTrue(snapshot.isIgnored(relativePath: "secret.env"))
        XCTAssertFalse(snapshot.isIgnored(relativePath: "src/.build/out"))
        XCTAssertFalse(snapshot.isIgnored(relativePath: "src/main.swift"))
        let root = "/tmp/project"
        XCTAssertTrue(snapshot.isIgnored(absolutePath: "/tmp/project/.build/debug/out", rootPath: root))
        XCTAssertFalse(snapshot.isIgnored(absolutePath: "/tmp/other/.build/debug/out", rootPath: root))
    }

    func testNonRepoSnapshotIsEmptyAndNotGit() {
        let snapshot = GitIgnoreSnapshot()
        XCTAssertFalse(snapshot.isRepo)
        XCTAssertEqual(snapshot.count, 0)
        XCTAssertFalse(snapshot.isIgnored(relativePath: ".build/x"))
    }
}

/// Model wiring for the git-ignore filter: default hides ignored entries,
/// the eye toggle reveals them, and flat list + search share the same filter.
@MainActor
final class FileTreeGitIgnoreModelTests: XCTestCase {
    private func makeFixture() throws -> (root: URL, model: FileTreeModel) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filetreeignore-\(UUID().uuidString)", isDirectory: true)
        let buildDebug = root.appendingPathComponent(".build/debug", isDirectory: true)
        let src = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: buildDebug, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: buildDebug.appendingPathComponent("out").path, contents: Data())
        FileManager.default.createFile(atPath: src.appendingPathComponent("main.swift").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent("secret.env").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent("readme.md").path, contents: Data())
        let model = FileTreeModel()
        model.listingRunner = { work, apply in apply(work()) }
        model.searchRunner = { work, apply in apply(work()) }
        model.flatScanRunner = { work, apply in apply(work()) }
        model.docScanRunner = { work, apply in apply(work()) }
        model.gitIgnoreRunner = { work, apply in apply(work()) }
        model.gitIgnoreFetcher = { _ in
            GitIgnoreSnapshot(isRepo: true, ignoredDirs: [".build"], ignoredFiles: ["secret.env"])
        }
        addTeardownBlock {
            await model.cancel()
            try? FileManager.default.removeItem(at: root)
        }
        return (root, model)
    }

    func testDefaultHidesIgnoredEntriesAndToggleRevealsThem() throws {
        let (root, model) = try makeFixture()
        model.activate(root: root)

        XCTAssertTrue(model.isGitRepository)
        XCTAssertEqual(model.ignoredCount, 2)
        XCTAssertFalse(model.showIgnored)
        XCTAssertEqual(model.rows.map(\.id), [
            root.appendingPathComponent("src").path,
            root.appendingPathComponent("readme.md").path,
        ])
        let build = try XCTUnwrap(model.rows.first { $0.id == root.appendingPathComponent("src").path })
        guard case .entry(let srcNode) = build.kind else { return XCTFail("expected src entry") }
        XCTAssertFalse(model.isIgnoredNode(srcNode))

        // Toggle on: ignored dir + ignored file appear and are flagged as ignored.
        model.setShowIgnored(true)
        XCTAssertTrue(model.showIgnored)
        XCTAssertEqual(model.rows.map(\.id), [
            root.appendingPathComponent(".build").path,
            root.appendingPathComponent("src").path,
            root.appendingPathComponent("readme.md").path,
            root.appendingPathComponent("secret.env").path,
        ])
        let buildRow = try XCTUnwrap(model.rows.first { $0.id == root.appendingPathComponent(".build").path })
        guard case .entry(let buildNode) = buildRow.kind else { return XCTFail("expected .build entry") }
        XCTAssertTrue(model.isIgnoredNode(buildNode))

        // Toggle off: hidden again.
        model.setShowIgnored(false)
        XCTAssertEqual(model.rows.count, 2)
    }

    func testFlatListAndSearchShareTheIgnoredFilter() throws {
        let (root, model) = try makeFixture()
        model.activate(root: root)
        model.setFlatList(true)
        XCTAssertEqual(model.rows.map(\.id), [
            root.appendingPathComponent("src/main.swift").path,
            root.appendingPathComponent("readme.md").path,
        ])

        model.runSearch("secret")
        XCTAssertTrue(model.searchHits.isEmpty)
        model.runSearch("main")
        XCTAssertEqual(model.searchHits.map(\.node.name), ["main.swift"])

        // Showing ignored items rescans both flat list and active search.
        model.runSearch("secret")
        model.setShowIgnored(true)
        XCTAssertEqual(model.searchHits.map(\.node.name), ["secret.env"])
        XCTAssertEqual(model.rows.map(\.id), [
            root.appendingPathComponent("src/main.swift").path,
            root.appendingPathComponent(".build/debug/out").path,
            root.appendingPathComponent("readme.md").path,
            root.appendingPathComponent("secret.env").path,
        ])
    }

    func testNonGitRootFiltersNothing() throws {
        let (root, model) = try makeFixture()
        model.gitIgnoreFetcher = { _ in GitIgnoreSnapshot() }
        model.activate(root: root)
        XCTAssertFalse(model.isGitRepository)
        XCTAssertEqual(model.ignoredCount, 0)
        XCTAssertEqual(model.rows.count, 4)
    }
}

/// Model wiring for the files-panel search: synchronous-runner scans land in
/// `searchHits`, and `reveal` expands the ancestor chain + selects the hit.
@MainActor
final class FileTreeSearchModelTests: XCTestCase {
    private func makeModel() throws -> (root: URL, model: FileTreeModel) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filesearchmodel-\(UUID().uuidString)", isDirectory: true)
        let api = root.appendingPathComponent("internal/api", isDirectory: true)
        try FileManager.default.createDirectory(at: api, withIntermediateDirectories: true)
        try FileManager.default.createFile(atPath: api.appendingPathComponent("circuit_flow.go").path, contents: Data())
        try FileManager.default.createFile(atPath: root.appendingPathComponent("Makefile").path, contents: Data())
        let model = FileTreeModel()
        model.listingRunner = { work, apply in apply(work()) }
        model.searchRunner = { work, apply in apply(work()) }
        addTeardownBlock {
            await model.cancel()
            try? FileManager.default.removeItem(at: root)
        }
        return (root, model)
    }

    func testRunSearchPopulatesHitsAndEmptyQueryClears() throws {
        let (root, model) = try makeModel()
        model.activate(root: root)
        model.runSearch("flow")
        XCTAssertEqual(model.searchHits.map(\.node.name), ["circuit_flow.go"])
        XCTAssertEqual(model.searchHits.first?.relDir, "internal/api")
        XCTAssertFalse(model.isSearching)
        model.runSearch("  ")
        XCTAssertTrue(model.searchHits.isEmpty)
    }

    func testRevealExpandsAncestorsAndSelectsTarget() throws {
        let (root, model) = try makeModel()
        model.activate(root: root)
        let target = root.appendingPathComponent("internal/api/circuit_flow.go")
        // Lazy tree: only the top level is visible before the reveal.
        XCTAssertFalse(model.rows.contains { $0.id == target.path })
        model.reveal(target)
        XCTAssertEqual(model.selectedId, target.path)
        let internalPath = root.appendingPathComponent("internal").path
        let apiPath = root.appendingPathComponent("internal/api").path
        XCTAssertTrue(model.rows.contains { $0.id == internalPath && $0.isExpanded })
        XCTAssertTrue(model.rows.contains { $0.id == apiPath && $0.isExpanded })
        XCTAssertTrue(model.rows.contains { $0.id == target.path })
    }

    func testRevealIgnoresPathsOutsideTheRoot() throws {
        let (root, model) = try makeModel()
        model.activate(root: root)
        model.reveal(URL(fileURLWithPath: "/etc/hosts"))
        XCTAssertNil(model.selectedId)
    }

    /// Files and Docs views share the same default: every directory starts
    /// collapsed, and only an explicit toggle / search reveal expands it.
    func testDocsOnlyTreeStartsCollapsedAndExpandsOnToggle() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-docstree-\(UUID().uuidString)", isDirectory: true)
        let docs = root.appendingPathComponent("docs", isDirectory: true)
        let sub = docs.appendingPathComponent("guides", isDirectory: true)
        let src = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: docs.appendingPathComponent("index.md").path, contents: Data())
        FileManager.default.createFile(atPath: sub.appendingPathComponent("deep.html").path, contents: Data())
        FileManager.default.createFile(atPath: src.appendingPathComponent("main.swift").path, contents: Data())

        let model = FileTreeModel()
        model.listingRunner = { work, apply in apply(work()) }
        model.searchRunner = { work, apply in apply(work()) }
        model.docScanRunner = { work, apply in apply(work()) }
        addTeardownBlock {
            await model.cancel()
            try? FileManager.default.removeItem(at: root)
        }

        model.activate(root: root)
        model.setDocsOnly(true)
        XCTAssertEqual(model.docCount, 2)
        // Top level: only the docs directory (collapsed) and its README-less
        // siblings that are dirs vanish; no nested file row is visible.
        XCTAssertEqual(model.rows.map(\.id), [docs.path])
        XCTAssertFalse(model.rows[0].isExpanded)
        XCTAssertFalse(model.rows.contains { $0.id == docs.appendingPathComponent("index.md").path })
        XCTAssertFalse(model.rows.contains { $0.id == sub.path })

        let docsRow = try XCTUnwrap(model.rows.first { $0.id == docs.path })
        guard case .entry(let docsNode) = docsRow.kind else {
            XCTFail("docs should be a directory row")
            return
        }
        model.toggleExpanded(docsNode)
        XCTAssertTrue(model.rows.contains { $0.id == docs.path && $0.isExpanded })
        XCTAssertTrue(model.rows.contains { $0.id == docs.appendingPathComponent("index.md").path })
        let subRow = try XCTUnwrap(model.rows.first { $0.id == sub.path })
        XCTAssertFalse(subRow.isExpanded, "nested folder stays collapsed until opened")
        XCTAssertFalse(model.rows.contains { $0.id == sub.appendingPathComponent("deep.html").path })

        model.toggleExpanded(docsNode)
        XCTAssertEqual(model.rows.map(\.id), [docs.path])
        XCTAssertFalse(model.rows[0].isExpanded)
    }

    func testDocsOnlyRevealExpandsAncestorsAndKeepsDefaultCollapsedOnReenable() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-docsreveal-\(UUID().uuidString)", isDirectory: true)
        let sub = root.appendingPathComponent("docs/guides", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let target = sub.appendingPathComponent("deep.html")
        FileManager.default.createFile(atPath: target.path, contents: Data())

        let model = FileTreeModel()
        model.listingRunner = { work, apply in apply(work()) }
        model.searchRunner = { work, apply in apply(work()) }
        model.docScanRunner = { work, apply in apply(work()) }
        addTeardownBlock {
            await model.cancel()
            try? FileManager.default.removeItem(at: root)
        }

        model.activate(root: root)
        model.setDocsOnly(true)
        XCTAssertFalse(model.rows.contains { $0.id == target.path })

        model.reveal(target)
        XCTAssertEqual(model.selectedId, target.path)
        XCTAssertTrue(model.rows.contains { $0.id == target.path })
        XCTAssertTrue(model.rows.contains { $0.id == sub.path && $0.isExpanded })

        // Turning the filter off and back on returns to the collapsed default.
        model.setDocsOnly(false)
        model.setDocsOnly(true)
        XCTAssertFalse(model.rows.contains { $0.id == target.path })
        XCTAssertFalse(model.rows.contains { $0.id == sub.path })
    }
}

/// Shared left-column width policy for the Files tree and Git history /
/// changes column (drag + persisted restore).
final class FileTreeColumnWidthTests: XCTestCase {
    @MainActor
    func testTreeColumnMaxGrowsWithWindowWhileLeavingRoomForTheOtherCard() {
        // Near the narrow breakpoint the floor wins: no room to grow.
        XCTAssertEqual(FileTreeView.maxTreePaneWidth(for: 680), 320)
        // A normal window allows well past the old 420pt ceiling:
        // 1000 - 2*14 padding - 12 gap - 320 companion card = 640.
        let medium = FileTreeView.maxTreePaneWidth(for: 1000)
        XCTAssertEqual(medium, 640)
        XCTAssertGreaterThan(medium, 420)
        // Very wide windows stop at the absolute ceiling.
        XCTAssertEqual(FileTreeView.maxTreePaneWidth(for: 2000), 720)

        // Clamping respects both bounds and rounds to whole points.
        XCTAssertEqual(FileTreeView.clampTreePaneWidth(900, maxWidth: medium), 640)
        XCTAssertEqual(FileTreeView.clampTreePaneWidth(100, maxWidth: medium), 320)
        XCTAssertEqual(FileTreeView.clampTreePaneWidth(412.6, maxWidth: medium), 413)
        // A persisted width from a wider window is clamped to the live cap.
        XCTAssertEqual(
            FileTreeView.clampTreePaneWidth(800, maxWidth: FileTreeView.maxTreePaneWidth(for: 900)),
            540
        )
    }
}
