import XCTest
@testable import YgbxKit

/// Pure parser/formatter checks for the file preview — no view, no MainActor.
final class FilePreviewFormatterTests: XCTestCase {
    func testKindMapping() {
        XCTAssertEqual(FilePreviewKind.kind(for: URL(fileURLWithPath: "/a/README.md")), .markdown)
        XCTAssertEqual(FilePreviewKind.kind(for: URL(fileURLWithPath: "/a/index.HTML")), .html)
        XCTAssertEqual(FilePreviewKind.kind(for: URL(fileURLWithPath: "/a/app.json")), .json)
        XCTAssertEqual(FilePreviewKind.kind(for: URL(fileURLWithPath: "/a/shot.PNG")), .image)
        XCTAssertEqual(FilePreviewKind.kind(for: URL(fileURLWithPath: "/a/main.swift")), .text)
        XCTAssertTrue(FilePreviewKind.markdown.isRenderable)
        XCTAssertTrue(FilePreviewKind.json.isRenderable)
        XCTAssertFalse(FilePreviewKind.text.isRenderable)
    }

    func testMarkdownParsesBlocksAndExtractsOutline() {
        let source = """
        # Title

        Intro with `code` and **bold**.

        ## Features

        - one
        - [x] done
        - [ ] todo

        ### Run

        ```bash
        swift run
        ```

        > note

        | A | B |
        | --- | --- |
        | 1 | 2 |
        """
        let parsed = FilePreviewFormatter.parseMarkdown(source)
        XCTAssertEqual(parsed.outline.map(\.level), [1, 2, 3])
        XCTAssertEqual(parsed.outline.map(\.title), ["Title", "Features", "Run"])
        let kinds = parsed.blocks.map { block -> String in
            switch block.kind {
            case .heading: return "heading"
            case .paragraph: return "paragraph"
            case .codeBlock: return "code"
            case .bulletList: return "bullets"
            case .orderedList: return "ordered"
            case .blockquote: return "quote"
            case .table: return "table"
            case .rule: return "rule"
            }
        }
        XCTAssertEqual(kinds, ["heading", "paragraph", "heading", "bullets", "heading", "code", "quote", "table"])
        guard case .bulletList(let items) = parsed.blocks[3].kind else {
            return XCTFail("expected a bullet list")
        }
        XCTAssertEqual(items.map(\.done), [nil, true, false])
        XCTAssertEqual(items.map(\.text), ["one", "done", "todo"])
    }

    func testMarkdownOutlineIdsMatchHeadingBlocks() {
        let parsed = FilePreviewFormatter.parseMarkdown("# One\n\n## Two")
        XCTAssertEqual(parsed.outline.count, 2)
        for item in parsed.outline {
            let id = Int(item.id.replacingOccurrences(of: "md-", with: ""))
            XCTAssertNotNil(id)
            XCTAssertTrue(parsed.blocks.contains { $0.id == id })
        }
    }

    func testPrettyJSONIndentsAndRejectsInvalid() {
        let raw = #"{"app":{"name":"ygbx","flags":[true,null,3]}}"#
        let pretty = FilePreviewFormatter.prettyJSON(raw)
        XCTAssertNotNil(pretty)
        XCTAssertTrue(pretty?.contains("\n  \"app\"") == true)
        XCTAssertTrue(pretty?.contains("\"flags\"") == true)
        XCTAssertNil(FilePreviewFormatter.prettyJSON("{not json"))
        XCTAssertNil(FilePreviewFormatter.prettyJSON("hello"))
    }

    func testHTMLOutlineStripsTagsAndKeepsHeadingOrdinal() {
        let html = """
        <html><body>
        <h1>Title &amp; Intro</h1>
        <div><h2 id="x">Sub <span>title</span></h2></div>
        <h3></h3>
        <h3>Last</h3>
        </body></html>
        """
        let items = FilePreviewFormatter.outlineFromHTML(html)
        XCTAssertEqual(items.map(\.title), ["Title & Intro", "Sub title", "Last"])
        XCTAssertEqual(items.map(\.level), [1, 2, 3])
        // The empty h3 still occupies an ordinal in the DOM, so the final
        // heading's index must stay 3 (not collapse to 2).
        XCTAssertEqual(items.last?.id, "html-3")
    }

    func testCropSnippetAddsEllipsesAroundHit() {
        let line = String(repeating: "a", count: 200) + "needle" + String(repeating: "b", count: 200)
        let snippet = FileTreeSearch.cropSnippet(line, hitPos: 200, queryLength: 6, maxLength: 60)
        XCTAssertTrue(snippet.contains("needle"))
        XCTAssertTrue(snippet.hasPrefix("… "))
        XCTAssertTrue(snippet.hasSuffix(" …"))
        XCTAssertEqual(FileTreeSearch.cropSnippet("short line", hitPos: 0, queryLength: 5), "short line")
    }
}

/// Content search + docs-only scan, exercised on a real temp tree.
final class FileTreeSearchContentTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filecontent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ rel: String, _ text: String) throws {
        let url = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testContentMatchFindsLineAndSnippet() throws {
        try write("docs/guide.md", "line one\nline two has Needle here\nline three")
        let url = root.appendingPathComponent("docs/guide.md")
        let match = try XCTUnwrap(FileTreeSearch.contentMatch(in: url, query: "needle"))
        XCTAssertEqual(match.line, 2)
        XCTAssertTrue(match.snippet.contains("Needle"))
    }

    func testScanReturnsNameHitsBeforeContentHits() throws {
        try write("flow_state.go", "package api")
        try write("docs/guide.md", "The circuit flow passes through here.")
        let hits = FileTreeSearch.scan(root: root, query: "flow")
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits.first?.node.name, "flow_state.go")
        XCTAssertFalse(try XCTUnwrap(hits.first).isContentMatch)
        XCTAssertEqual(hits.last?.node.name, "guide.md")
        XCTAssertTrue(try XCTUnwrap(hits.last).isContentMatch)
        XCTAssertEqual(hits.last?.contentLine, 1)
    }

    func testDocsOnlySearchKeepsOnlyMarkdownAndHTML() throws {
        try write("docs/flow.md", "flow notes")
        try write("src/flow.go", "// flow code")
        try write("docs/page.html", "<h1>Flow</h1>")
        let hits = FileTreeSearch.scan(root: root, query: "flow", docsOnly: true)
        XCTAssertEqual(Set(hits.map(\.node.name)), ["flow.md", "page.html"])
        XCTAssertFalse(hits.contains { $0.node.name == "flow.go" })
    }

    func testScanDocsPrunesNonDocDirectoriesAndCounts() throws {
        try write("README.md", "# Hi")
        try write("docs/prototypes/demo.html", "<h1>Demo</h1>")
        try write("src/main.swift", "print(1)")
        let scan = FileTreeSearch.scanDocs(root: root)
        XCTAssertEqual(scan.count, 2)
        XCTAssertEqual(scan.tree.map(\.node.name), ["docs", "README.md"])
        XCTAssertEqual(scan.tree.first?.children.map(\.node.name), ["prototypes"])
        XCTAssertEqual(scan.tree.first?.children.first?.children.map(\.node.name), ["demo.html"])
    }

    func testDocsOnlyExcludesDotfilesAndDotDirectories() throws {
        try write(".hidden.md", "# secret")
        try write(".notes/plan.md", "# plan")
        try write("docs/guide.md", "# guide")
        let scan = FileTreeSearch.scanDocs(root: root)
        XCTAssertEqual(scan.count, 1)
        XCTAssertEqual(scan.tree.map(\.node.name), ["docs"])
        XCTAssertEqual(scan.tree.first?.children.map(\.node.name), ["guide.md"])
        // Docs-only search must not surface hidden docs either.
        XCTAssertTrue(FileTreeSearch.scan(root: root, query: "secret", docsOnly: true).isEmpty)
        XCTAssertTrue(FileTreeSearch.scan(root: root, query: "plan", docsOnly: true).isEmpty)
        // Unfiltered search still walks dotfiles as before.
        XCTAssertFalse(FileTreeSearch.scan(root: root, query: "secret").isEmpty)
    }

    func testBinaryAndOversizedFilesAreSkippedByContentSearch() throws {
        let binary = root.appendingPathComponent("blob.txt")
        try Data([0x41, 0x00, 0x42]).write(to: binary)
        XCTAssertNil(FileTreeSearch.contentMatch(in: binary, query: "A"))
        try write("plain.txt", "nothing relevant")
        XCTAssertNil(FileTreeSearch.contentMatch(in: root.appendingPathComponent("plain.txt"), query: "needle"))
    }
}

/// Model wiring for the docs-only filter: rows switch to the pruned tree,
/// directories start collapsed like the normal tree, and turning the filter
/// off restores the lazy tree.
@MainActor
final class FileTreeModelDocsOnlyTests: XCTestCase {
    private func makeFixture() throws -> (root: URL, model: FileTreeModel) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filetreedocs-\(UUID().uuidString)", isDirectory: true)
        let docs = root.appendingPathComponent("docs/prototypes", isDirectory: true)
        let src = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try "# Hi".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "<h1>Demo</h1>".write(to: docs.appendingPathComponent("demo.html"), atomically: true, encoding: .utf8)
        try "print(1)".write(to: src.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)

        let model = FileTreeModel()
        model.listingRunner = { work, apply in apply(work()) }
        model.searchRunner = { work, apply in apply(work()) }
        model.docScanRunner = { work, apply in apply(work()) }
        addTeardownBlock {
            await model.cancel()
            try? FileManager.default.removeItem(at: root)
        }
        return (root, model)
    }

    func testDocsOnlyStartsCollapsedExpandsOnToggleAndRestoresOnDisable() throws {
        let (root, model) = try makeFixture()
        model.activate(root: root)
        // Docs scan is lazy: no whole-repo walk until the filter is enabled.
        XCTAssertEqual(model.docCount, 0)
        let normalIDs = model.rows.map(\.id)

        model.setDocsOnly(true)
        XCTAssertTrue(model.docsOnly)
        XCTAssertEqual(model.docCount, 2)
        // Default collapsed: top-level rows only, `docs` is closed.
        XCTAssertEqual(model.rows.map { ($0.id as NSString).lastPathComponent }, ["docs", "README.md"])
        XCTAssertEqual(model.rows.map(\.depth), [0, 0])
        XCTAssertFalse(model.rows[0].isExpanded)

        // Expanding `docs` reveals its child folder still collapsed.
        model.toggleExpanded(try XCTUnwrap(node("docs", in: model)))
        XCTAssertEqual(model.rows.map { ($0.id as NSString).lastPathComponent }, ["docs", "prototypes", "README.md"])
        XCTAssertEqual(model.rows.map(\.depth), [0, 1, 0])
        XCTAssertTrue(model.rows[0].isExpanded)
        XCTAssertFalse(try XCTUnwrap(model.rows.first { $0.id.hasSuffix("/prototypes") }).isExpanded)

        // Expanding the child folder reveals the doc file.
        model.toggleExpanded(try XCTUnwrap(node("prototypes", in: model)))
        XCTAssertEqual(model.rows.map { ($0.id as NSString).lastPathComponent }, ["docs", "prototypes", "demo.html", "README.md"])
        XCTAssertEqual(model.rows.map(\.depth), [0, 1, 2, 0])

        // Collapsing the child again hides only its subtree.
        model.toggleExpanded(try XCTUnwrap(node("prototypes", in: model)))
        XCTAssertEqual(model.rows.map { ($0.id as NSString).lastPathComponent }, ["docs", "prototypes", "README.md"])

        model.setDocsOnly(false)
        XCTAssertEqual(model.rows.map(\.id), normalIDs, "turning the filter off restores the lazy tree untouched")
    }

    func testToggleFoldAllDocsOnlyExpandsAndCollapsesPrunedTree() throws {
        let (root, model) = try makeFixture()
        model.activate(root: root)
        model.setDocsOnly(true)
        XCTAssertFalse(model.hasExpandedDirectories)
        XCTAssertTrue(model.canToggleFoldAll)
        XCTAssertEqual(model.rows.map { ($0.id as NSString).lastPathComponent }, ["docs", "README.md"])

        model.toggleFoldAll()
        XCTAssertTrue(model.hasExpandedDirectories)
        XCTAssertTrue(model.rows.contains { $0.id.hasSuffix("demo.html") })
        XCTAssertTrue(model.rows.contains { $0.id.hasSuffix("prototypes") })

        model.toggleFoldAll()
        XCTAssertFalse(model.hasExpandedDirectories)
        XCTAssertEqual(model.rows.map { ($0.id as NSString).lastPathComponent }, ["docs", "README.md"])
    }

    func testDocsOnlySearchIsScopedAndReplaysOnToggle() throws {
        let (root, model) = try makeFixture()
        model.activate(root: root)
        model.runSearch("demo")
        XCTAssertEqual(model.searchHits.map(\.node.name), ["demo.html"])

        model.setDocsOnly(true)
        XCTAssertEqual(model.searchHits.map(\.node.name), ["demo.html"])
        model.runSearch("main")
        XCTAssertTrue(model.searchHits.isEmpty, "swift files must not surface while docs-only is on")
    }

    func testRevealInDocsOnlyUncollapsesAncestors() throws {
        let (root, model) = try makeFixture()
        model.activate(root: root)
        model.setDocsOnly(true)
        let target = root.appendingPathComponent("docs/prototypes/demo.html")
        model.toggleExpanded(try XCTUnwrap(node("docs", in: model)))
        XCTAssertFalse(model.rows.contains { $0.id == target.path })
        model.reveal(target)
        XCTAssertEqual(model.selectedId, target.path)
        XCTAssertTrue(model.rows.contains { $0.id == target.path })
    }

    private func node(_ name: String, in model: FileTreeModel) throws -> FileNode {
        let row = try XCTUnwrap(model.rows.first {
            guard case .entry(let node) = $0.kind else { return false }
            return node.name == name
        })
        guard case .entry(let node) = row.kind else {
            struct NotEntry: Error {}
            throw NotEntry()
        }
        return node
    }
}

/// Loader smoke tests: text/markdown/json route to the right parsed payload.
final class FilePreviewLoaderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-filepreview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testMarkdownLoaderBuildsBlocksAndOutline() throws {
        let url = root.appendingPathComponent("README.md")
        try "# Hello\n\n## Section\n\ntext".write(to: url, atomically: true, encoding: .utf8)
        let result = FilePreviewLoader.load(url: url)
        XCTAssertEqual(result.kind, .markdown)
        XCTAssertNil(result.errorMessage)
        XCTAssertEqual(result.outline.map(\.title), ["Hello", "Section"])
        XCTAssertEqual(result.blocks.count, 3)
    }

    func testJSONLoaderPrettyPrintsAndBinaryIsRejected() throws {
        let json = root.appendingPathComponent("config.json")
        try #"{"a":1}"#.write(to: json, atomically: true, encoding: .utf8)
        let jsonResult = FilePreviewLoader.load(url: json)
        XCTAssertNotNil(jsonResult.jsonPretty)
        XCTAssertTrue(jsonResult.jsonPretty?.contains("\"a\"") == true)
        XCTAssertTrue(jsonResult.jsonPretty?.contains("1") == true)

        let binary = root.appendingPathComponent("data.bin")
        try Data([0x00, 0x01, 0x02]).write(to: binary)
        let binResult = FilePreviewLoader.load(url: binary)
        XCTAssertNotNil(binResult.errorMessage)
    }
}

/// Inline source editing: draft isolation, atomic save, derived preview
/// refresh, revert, and read-only guards for truncated / missing files.
@MainActor
final class FilePreviewEditingTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ygbx-fileedit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testEditSaveUpdatesDiskAndDerivedPreview() throws {
        let url = root.appendingPathComponent("README.md")
        try "# Old\n".write(to: url, atomically: true, encoding: .utf8)
        let model = FilePreviewModel()
        model.load(url: url)
        XCTAssertTrue(model.isEditable)
        XCTAssertFalse(model.isDirty)
        // The loader reads on a detached task; pump the run loop briefly.
        let deadline = Date().addingTimeInterval(2)
        while model.isLoading && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(model.outline.map(\.title), ["Old"])

        model.setDraft("# New\n\n## Section\n")
        XCTAssertTrue(model.isDirty)
        XCTAssertEqual(model.displayedText, "# New\n\n## Section\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# Old\n")

        XCTAssertTrue(model.save())
        XCTAssertFalse(model.isDirty)
        XCTAssertEqual(model.saveCount, 1)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# New\n\n## Section\n")
        XCTAssertEqual(model.outline.map(\.title), ["New", "Section"])
    }

    func testRevertAndReselectPreserveOrDiscardDraft() throws {
        let url = root.appendingPathComponent("notes.txt")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        let model = FilePreviewModel()
        model.load(url: url)
        let deadline = Date().addingTimeInterval(2)
        while model.isLoading && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }

        model.setDraft("draft")
        model.load(url: url)
        XCTAssertEqual(model.displayedText, "draft", "re-selecting the same file keeps the draft")
        model.revert()
        XCTAssertFalse(model.isDirty)
        XCTAssertEqual(model.displayedText, "original")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "original")
    }

    func testLoadDoesNotSilentlySaveDirtyDraft() throws {
        let first = root.appendingPathComponent("a.swift")
        let second = root.appendingPathComponent("b.swift")
        try "let a = 1".write(to: first, atomically: true, encoding: .utf8)
        try "let b = 2".write(to: second, atomically: true, encoding: .utf8)
        let model = FilePreviewModel()
        model.load(url: first)
        let deadline = Date().addingTimeInterval(2)
        while model.isLoading && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        model.setDraft("let a = 3")
        // Host gates switching on Save / Discard / Cancel; load() itself must
        // never write to disk behind the user's back.
        model.load(url: nil)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "let a = 1")
        XCTAssertFalse(model.isDirty)
        XCTAssertNil(model.url)
    }

    func testTruncatedFileIsReadOnly() throws {
        let url = root.appendingPathComponent("big.txt")
        try Data(repeating: 0x41, count: FilePreviewLoader.maxTextBytes + 16).write(to: url)
        XCTAssertTrue(FilePreviewLoader.load(url: url).truncated)
        let model = FilePreviewModel()
        model.load(url: url)
        let deadline = Date().addingTimeInterval(2)
        while model.isLoading && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(model.truncated)
        model.setDraft("short")
        XCTAssertFalse(model.isEditable)
        XCTAssertFalse(model.save())
        XCTAssertNotNil(model.saveError)
        XCTAssertEqual(Data(try String(contentsOf: url, encoding: .utf8).utf8).count,
                       FilePreviewLoader.maxTextBytes + 16)
    }

    /// Latin-1 fallback decodes any non-UTF-8 bytes; a UTF-8 save would
    /// silently re-encode the file, so those stay read-only.
    func testNonUTF8FileLoadsButIsNotEditable() throws {
        let url = root.appendingPathComponent("legacy.txt")
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: url) // "café\n" in Latin-1
        let model = FilePreviewModel()
        model.load(url: url)
        let deadline = Date().addingTimeInterval(2)
        while model.isLoading && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(model.rawText, "café\n")
        XCTAssertFalse(model.isEditable)
        model.setDraft("cafe\n")
        XCTAssertFalse(model.save())
        XCTAssertEqual(try Data(contentsOf: url), Data([0x63, 0x61, 0x66, 0xE9, 0x0A]))
    }
}

/// JSON pretty-view token colouring (keys must be distinguishable from
/// string values — the regex has one capture group for the `:` suffix).
@MainActor
final class FilePreviewJSONStyleTests: XCTestCase {
    func testObjectKeysAndStringValuesGetDifferentColors() throws {
        let attr = FilePreviewStyle.jsonAttributed("{\n  \"a\": \"b\"\n}")
        var keyColor: NSColor?
        var valueColor: NSColor?
        for run in attr.runs {
            guard let color = run.foregroundColor else { continue }
            let text = String(attr[run.range].characters)
            let resolved = NSColor(color).usingColorSpace(.sRGB)
            if text.contains("\"a\"") { keyColor = resolved }
            if text.contains("\"b\"") { valueColor = resolved }
        }
        let key = try XCTUnwrap(keyColor)
        let value = try XCTUnwrap(valueColor)
        XCTAssertNotEqual(key, value)
    }
}
