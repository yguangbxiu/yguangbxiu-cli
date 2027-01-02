import XCTest
@testable import YgbxKit

@MainActor
final class SavedCommandStoreTests: XCTestCase {
    private var fileURL: URL!

    override func setUp() {
        super.setUp()
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-commands-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL)
        super.tearDown()
    }

    private func makeStore() -> SavedCommandStore {
        SavedCommandStore(fileURL: fileURL)
    }

    func testAddPersistsAndReloads() throws {
        let store = makeStore()
        let saved = try store.add(title: "Pull", command: "git pull --rebase", scope: .project("/tmp/proj"))
        XCTAssertEqual(saved.title, "Pull")
        XCTAssertEqual(saved.command, "git pull --rebase")

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.commands.count, 1)
        XCTAssertEqual(reloaded.commands.first?.command, "git pull --rebase")
        XCTAssertEqual(reloaded.commands.first?.scope, .project("/tmp/proj"))
    }

    func testAliasesRoundTripAndUpdate() throws {
        let store = makeStore()
        let saved = try store.add(
            title: "Pull", command: "git pull --rebase", scope: .global,
            aliases: ["rebase", "拉取"]
        )
        XCTAssertEqual(saved.aliases, ["rebase", "拉取"])
        XCTAssertEqual(makeStore().commands.first?.aliases, ["rebase", "拉取"])

        var edited = saved
        edited.aliases = ["up"]
        try store.update(edited)
        XCTAssertEqual(makeStore().commands.first?.aliases, ["up"])
    }

    func testDuplicateRejectedWithinSameScopeOnly() throws {
        let store = makeStore()
        let first = try store.add(title: "", command: "pnpm dev", scope: .global)
        XCTAssertThrowsError(try store.add(title: "", command: "pnpm dev", scope: .global)) { error in
            XCTAssertEqual(error as? SavedCommandStoreError, .duplicate(first.id))
        }
        XCTAssertNoThrow(try store.add(title: "", command: "pnpm dev", scope: .project("/tmp/proj")))
    }

    func testEmptyAndMultilineRejected() {
        let store = makeStore()
        XCTAssertThrowsError(try store.add(title: "", command: "   ", scope: .global)) {
            XCTAssertEqual($0 as? SavedCommandStoreError, .emptyCommand)
        }
        XCTAssertThrowsError(try store.add(title: "", command: "echo a\necho b", scope: .global)) {
            XCTAssertEqual($0 as? SavedCommandStoreError, .multilineCommand)
        }
    }

    func testOrderPinnedThenUses() throws {
        let store = makeStore()
        let a = try store.add(title: "a", command: "echo a", scope: .global)
        let b = try store.add(title: "b", command: "echo b", scope: .global)
        let c = try store.add(title: "c", command: "echo c", scope: .global)
        store.noteUse(id: a.id)
        store.noteUse(id: a.id)
        store.noteUse(id: b.id)
        XCTAssertEqual(store.ordered(store.commands).map(\.id), [a.id, b.id, c.id])

        store.togglePin(id: c.id)
        XCTAssertEqual(store.ordered(store.commands).map(\.id), [c.id, a.id, b.id])
    }

    func testManualMoveBeatsUseCount() throws {
        let store = makeStore()
        let a = try store.add(title: "a", command: "echo a", scope: .global)
        let b = try store.add(title: "b", command: "echo b", scope: .global)
        let c = try store.add(title: "c", command: "echo c", scope: .global)
        store.noteUse(id: a.id)
        store.noteUse(id: a.id)
        store.move(id: c.id, before: a.id)
        XCTAssertEqual(store.ordered(store.commands).map(\.id), [c.id, a.id, b.id],
                       "dragging assigns explicit sortIndex values, which win over use count")
    }

    func testVisibilityByProjectAndCwd() throws {
        let store = makeStore()
        _ = try store.add(title: "global", command: "docker ps", scope: .global)
        _ = try store.add(title: "root", command: "pnpm dev", scope: .project("/tmp/yarn-web"))
        _ = try store.add(title: "other", command: "cargo run", scope: .project("/tmp/other-project"))

        let atRoot = store.visible(projectPath: "/tmp/yarn-web")
        XCTAssertEqual(atRoot.map(\.title).sorted(), ["global", "root"])

        let inSubdir = store.visible(projectPath: "/tmp/yarn-web", cwd: "/tmp/yarn-web/src")
        XCTAssertEqual(inSubdir.map(\.title).sorted(), ["global", "root"],
                       "a command saved at the root follows the shell into subdirectories")

        let elsewhere = store.visible(projectPath: "/tmp/third")
        XCTAssertEqual(elsewhere.map(\.title), ["global"])
    }

    func testWorktreesShareProjectScope() throws {
        // A saved command from the main checkout must be visible from a
        // worktree, and vice versa — both resolve to the repo's common root.
        let resolver: SavedCommandProjectIdentity.Resolver = { path in
            if path.hasPrefix("/repo") { return "/repo" }
            return SavedCommandScope.normalizedPath(path)
        }
        let store = SavedCommandStore(fileURL: fileURL, identityResolver: resolver)
        _ = try store.add(title: "dev", command: "pnpm dev", scope: .project("/repo"))

        XCTAssertEqual(
            store.visible(projectPath: "/repo-worktree-1").map(\.title),
            ["dev"],
            "a command saved in the main checkout follows into a worktree"
        )
        XCTAssertEqual(
            store.visible(projectPath: "/repo-worktree-2").map(\.title),
            ["dev"]
        )
    }

    func testWorktreeDuplicateIsRejectedAcrossCheckouts() throws {
        let resolver: SavedCommandProjectIdentity.Resolver = { path in
            path.hasPrefix("/repo") ? "/repo" : SavedCommandScope.normalizedPath(path)
        }
        let store = SavedCommandStore(fileURL: fileURL, identityResolver: resolver)
        let first = try store.add(title: "dev", command: "pnpm dev", scope: .project("/repo"))
        XCTAssertThrowsError(try store.add(title: "dev", command: "pnpm dev", scope: .project("/repo-wt"))) {
            XCTAssertEqual($0 as? SavedCommandStoreError, .duplicate(first.id))
        }
        // A genuinely different project still accepts the same command text.
        XCTAssertNoThrow(try store.add(title: "dev", command: "pnpm dev", scope: .project("/other")))
    }

    func testLegacyScopePathStillResolvesToMainCheckout() throws {
        let resolver: SavedCommandProjectIdentity.Resolver = { path in
            path.hasPrefix("/repo") ? "/repo" : SavedCommandScope.normalizedPath(path)
        }
        // Old rows on disk carry the worktree path verbatim; no rewrite needed.
        let legacy = """
        {"schemaVersion":1,"commands":[{"id":"8F0E4A00-0000-4000-8000-000000000001","title":"old","command":"make test","scope":{"kind":"project","path":"/repo-wt"},"aliases":[],"isPinned":false,"sortIndex":0,"createdAt":"2026-12-11T15:20:00Z","useCount":0}]}
        """
        try Data(legacy.utf8).write(to: fileURL)
        let store = SavedCommandStore(fileURL: fileURL, identityResolver: resolver)
        XCTAssertEqual(store.visible(projectPath: "/repo").map(\.title), ["old"])
    }

    func testNoteUsePersists() throws {
        let store = makeStore()
        let saved = try store.add(title: "", command: "ls", scope: .global)
        store.noteUse(id: saved.id)
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.commands.first?.useCount, 1)
        XCTAssertNotNil(reloaded.commands.first?.lastUsedAt)
    }

    func testCapRejectsTheNextAdd() throws {
        let store = makeStore()
        for index in 0..<SavedCommandStore.cap {
            try store.add(title: "", command: "echo \(index)", scope: .global)
        }
        XCTAssertThrowsError(try store.add(title: "", command: "echo overflow", scope: .global)) {
            XCTAssertEqual($0 as? SavedCommandStoreError, .full)
        }
    }

    func testCorruptFileIsBackedUpNotDiscarded() throws {
        let directory = fileURL.deletingLastPathComponent()
        try Data("not json".utf8).write(to: fileURL)
        let store = makeStore()
        XCTAssertTrue(store.commands.isEmpty)

        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(fileURL.lastPathComponent + ".corrupt-") }
        XCTAssertEqual(backups.count, 1, "a corrupt shelf is preserved for the user, not silently dropped")
    }

    func testExportImportRoundTripDeduplicates() throws {
        let store = makeStore()
        let first = try store.add(title: "Pull", command: "git pull", scope: .global)
        let data = try XCTUnwrap(store.exportData())

        let targetURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent("ygbx-import-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: targetURL) }
        let target = SavedCommandStore(fileURL: targetURL)
        XCTAssertEqual(target.previewImport(data)?.count, 1)
        let result = target.importCommands(try XCTUnwrap(target.previewImport(data)))
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(target.commands.count, 1)
        XCTAssertNotEqual(target.commands.first?.id, first.id, "imported rows get fresh ids")

        // A second import of the same file skips the duplicate.
        let second = target.importCommands(try XCTUnwrap(target.previewImport(data)))
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.skipped, 1)
        XCTAssertEqual(target.commands.count, 1)
    }

    func testImportRejectsCorruptAndCap() throws {
        let store = makeStore()
        XCTAssertNil(store.previewImport(Data("not json".utf8)))

        var rows: [SavedCommand] = []
        for index in 0..<SavedCommandStore.cap {
            rows.append(SavedCommand(title: "", command: "echo \(index)", scope: .global))
        }
        rows.append(SavedCommand(title: "", command: "echo overflow", scope: .global))
        let result = store.importCommands(rows)
        XCTAssertEqual(result.added, SavedCommandStore.cap)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertTrue(result.wasFull)
    }

    func testScopeEncodingIsReadable() throws {
        let encoder = JSONEncoder()
        let data = try encoder.encode(SavedCommandScope.project("/tmp/proj/"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(object["kind"], "project")
        XCTAssertEqual(object["path"], "/tmp/proj")

        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SavedCommandScope.self, from: data), .project("/tmp/proj"))
    }

    /// New commands start global even though a folder is always open when the
    /// form is raised; editing must not move a row between scopes.
    func testScopeDefaultIsGlobalForNewCommands() throws {
        XCTAssertTrue(SavedCommandScopeDefault.startsGlobal(editing: nil))
        XCTAssertTrue(SavedCommandScopeDefault.startsGlobal(
            editing: SavedCommand(command: "git status", scope: .global)
        ))
        XCTAssertFalse(SavedCommandScopeDefault.startsGlobal(
            editing: SavedCommand(command: "git status", scope: .project("/tmp/proj"))
        ))
    }

    // MARK: - Placement (07 运行位置)

    func testPlacementDefaultsToCurrentSplit() throws {
        let store = makeStore()
        let saved = try store.add(title: "Pull", command: "git pull", scope: .global)
        XCTAssertEqual(saved.placement, .currentSplit)
    }

    func testPlacementRoundTripsThroughTheStore() throws {
        let store = makeStore()
        let saved = try store.add(
            title: "Build", command: "make build", scope: .global, placement: .newTab
        )
        XCTAssertEqual(saved.placement, .newTab)
        XCTAssertEqual(makeStore().commands.first?.placement, .newTab)
    }

    func testLegacyCommandsJSONWithoutPlacementDecodesAsCurrentSplit() throws {
        // A commands.json written before the field existed must keep loading.
        let store = makeStore()
        _ = try store.add(title: "Legacy", command: "echo hi", scope: .global)
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        )
        var commands = try XCTUnwrap(payload["commands"] as? [[String: Any]])
        XCTAssertNotNil(commands[0]["placement"], "new files carry the field")
        commands[0].removeValue(forKey: "placement")
        payload["commands"] = commands
        try JSONSerialization.data(withJSONObject: payload).write(to: fileURL)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.commands.count, 1)
        XCTAssertEqual(reloaded.commands.first?.placement, .currentSplit)
        XCTAssertNil(reloaded.commands.first?.shortcut)
    }

    // MARK: - Directory + last run (07 运行位置 / 运行结果)

    func testDirectoryDefaultsToProjectAndRoundTrips() throws {
        let store = makeStore()
        let plain = try store.add(title: "A", command: "echo a", scope: .global)
        XCTAssertEqual(plain.directory, .project)
        let fixed = try store.add(
            title: "B", command: "echo b", scope: .global, directory: .directory("~/work")
        )
        let any = try store.add(title: "C", command: "echo c", scope: .global, directory: .any)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.commands.first(where: { $0.id == plain.id })?.directory, .project)
        XCTAssertEqual(reloaded.commands.first(where: { $0.id == fixed.id })?.directory, .directory("~/work"))
        XCTAssertEqual(reloaded.commands.first(where: { $0.id == any.id })?.directory, .any)
    }

    func testLegacyCommandsJSONWithoutDirectoryDecodesAsProject() throws {
        let store = makeStore()
        _ = try store.add(title: "Legacy", command: "echo hi", scope: .global)
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        )
        var commands = try XCTUnwrap(payload["commands"] as? [[String: Any]])
        commands[0].removeValue(forKey: "directory")
        commands[0].removeValue(forKey: "lastRun")
        payload["commands"] = commands
        try JSONSerialization.data(withJSONObject: payload).write(to: fileURL)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.commands.first?.directory, .project)
        XCTAssertNil(reloaded.commands.first?.lastRun)
    }

    func testDirectoryUpdatePersists() throws {
        let store = makeStore()
        var saved = try store.add(title: "Build", command: "make", scope: .global)
        saved.directory = .directory("/tmp/work")
        try store.update(saved)
        XCTAssertEqual(makeStore().commands.first?.directory, .directory("/tmp/work"))
    }

    func testNoteRunRecordsExitDurationAndCountsAsUse() throws {
        let store = makeStore()
        let saved = try store.add(title: "Test", command: "swift test", scope: .global)
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        store.noteRun(id: saved.id, command: "swift test", exitCode: 1, duration: 3.4, at: at)

        let reloaded = try XCTUnwrap(makeStore().commands.first(where: { $0.id == saved.id }))
        XCTAssertEqual(reloaded.lastRun?.command, "swift test")
        XCTAssertEqual(reloaded.lastRun?.exitCode, 1)
        XCTAssertEqual(reloaded.lastRun?.duration ?? 0, 3.4, accuracy: 0.001)
        XCTAssertEqual(reloaded.lastRun?.finishedAt, at)
        XCTAssertEqual(reloaded.useCount, 1)
    }

    func testNoteRunIgnoresUnknownCommand() {
        let store = makeStore()
        store.noteRun(id: UUID(), command: "echo x", exitCode: 0, duration: 0.1)
        XCTAssertTrue(store.commands.isEmpty)
    }

    // MARK: - Shortcut (07 快捷键)

    func testShortcutRoundTripsAndDefaultsToNil() throws {
        let store = makeStore()
        let plain = try store.add(title: "A", command: "echo a", scope: .global)
        XCTAssertNil(plain.shortcut)
        XCTAssertNil(plain.shortcutBinding)
        let bound = try store.add(title: "B", command: "echo b", scope: .global, shortcut: "⌥⌘T")
        XCTAssertEqual(bound.shortcutBinding?.display, "⌥⌘T")

        let reloaded = makeStore()
        XCTAssertNil(reloaded.commands.first(where: { $0.id == plain.id })?.shortcut)
        XCTAssertEqual(reloaded.commands.first(where: { $0.id == bound.id })?.shortcut, "⌥⌘T")
        XCTAssertEqual(reloaded.commands.first(where: { $0.id == bound.id })?.shortcutBinding?.display, "⌥⌘T")
    }

    func testUpdatePersistsShortcutChanges() throws {
        let store = makeStore()
        var saved = try store.add(title: "Build", command: "make", scope: .global)
        saved.shortcut = "⌃⌥B"
        try store.update(saved)
        XCTAssertEqual(makeStore().commands.first?.shortcut, "⌃⌥B")

        saved.shortcut = nil
        try store.update(saved)
        XCTAssertNil(makeStore().commands.first?.shortcut)
    }

    func testUnparseableShortcutReadsAsUnset() {
        // A hand-edited string that no longer parses must not crash the menu.
        let command = SavedCommand(title: "X", command: "echo x", scope: .global, shortcut: "not-a-key")
        XCTAssertNil(command.shortcutBinding)
    }

    func testShortcutChangesDirtyTheDraft() {
        let source = SavedCommand(title: "Build", command: "make", scope: .global)
        var draft = SavedCommandDraft(source)
        XCTAssertNil(draft.shortcut)
        draft.shortcut = "⌥⌘T"
        XCTAssertNotEqual(draft, SavedCommandDraft(source))
        draft.shortcut = nil
        XCTAssertEqual(draft, SavedCommandDraft(source))
    }

    func testPlacementAloneDoesNotMakeADraftDirtyCheckSkipIt() {
        // Autosave compares the draft (placement included) to the baseline.
        let source = SavedCommand(title: "Build", command: "make", scope: .global, placement: .currentSplit)
        var draft = SavedCommandDraft(source)
        XCTAssertEqual(draft.placement, .currentSplit)
        draft.placement = .newTab
        XCTAssertNotEqual(draft, SavedCommandDraft(source))
        draft.placement = .currentSplit
        XCTAssertEqual(draft, SavedCommandDraft(source))
    }

    func testRestoreAfterRemove() throws {
        let store = makeStore()
        let saved = try store.add(title: "keep", command: "echo keep", scope: .global)
        store.remove(id: saved.id)
        XCTAssertTrue(store.commands.isEmpty)
        store.restore(saved)
        XCTAssertEqual(store.commands.map(\.id), [saved.id])
    }
}

final class SavedCommandVariablesTests: XCTestCase {
    func testNamesAreDedupedInFirstAppearanceOrder() {
        let names = SavedCommandVariables.names(
            in: "git checkout {{branch}} && git pull origin {{branch}} {{remote}}"
        )
        XCTAssertEqual(names, ["branch", "remote"])
    }

    func testInvalidPlaceholdersIgnored() {
        XCTAssertEqual(SavedCommandVariables.names(in: "echo {{bad-name}} {{}} {{ok_1}}"), ["ok_1"])
        XCTAssertFalse(SavedCommandVariables.hasVariables("echo $HOME"))
    }

    func testFillReplacesEveryOccurrence() {
        let filled = SavedCommandVariables.fill(
            "git checkout {{branch}} && git pull origin {{branch}}",
            values: ["branch": "feature/x"]
        )
        XCTAssertEqual(filled, "git checkout feature/x && git pull origin feature/x")
    }

    func testMissingOrBlankValueLeavesPlaceholder() {
        XCTAssertEqual(
            SavedCommandVariables.fill("git checkout {{branch}}", values: [:]),
            "git checkout {{branch}}"
        )
        XCTAssertEqual(
            SavedCommandVariables.fill("git checkout {{branch}}", values: ["branch": "   "]),
            "git checkout {{branch}}",
            "blank is not a value — it would produce `git checkout `"
        )
    }

    func testCompletenessRequiresEveryValue() {
        XCTAssertFalse(SavedCommandVariables.isComplete("{{a}} {{b}}", values: ["a": "1"]))
        XCTAssertTrue(SavedCommandVariables.isComplete("{{a}} {{a}}", values: ["a": "1"]))
        XCTAssertTrue(SavedCommandVariables.isComplete("no vars", values: [:]))
    }

    func testDefaultValueParsing() {
        let fields = SavedCommandVariables.fields(
            in: "git checkout {{branch:main}} && git push origin {{branch:main}} -n {{ns:staging}} {{plain}}"
        )
        XCTAssertEqual(fields.map(\.name), ["branch", "ns", "plain"])
        XCTAssertEqual(fields.first?.defaultValue, "main")
        XCTAssertEqual(fields.first?.token, "{{branch:main}}")
        XCTAssertNil(fields.last?.defaultValue)
    }

    func testDefaultValueWithSlashAndSpaces() {
        let fields = SavedCommandVariables.fields(in: "gh pr checkout {{branch:feature/x}}")
        XCTAssertEqual(fields.first?.defaultValue, "feature/x")
    }

    func testFillReplacesDefaultSyntax() {
        XCTAssertEqual(
            SavedCommandVariables.fill(
                "git checkout {{branch:main}} && echo {{branch}}",
                values: ["branch": "dev"]
            ),
            "git checkout dev && echo dev"
        )
    }

    func testInitialValuesPreferRememberedOverDefault() {
        let command = "{{branch:main}} {{ns:staging}}"
        XCTAssertEqual(
            SavedCommandVariables.initialValues(for: command),
            ["branch": "main", "ns": "staging"]
        )
        XCTAssertEqual(
            SavedCommandVariables.initialValues(for: command, remembered: ["branch": "feature/y"]),
            ["branch": "feature/y", "ns": "staging"]
        )
    }
}

@MainActor
final class SavedCommandVariableMemoryTests: XCTestCase {
    private var fileURL: URL!

    override func setUp() {
        super.setUp()
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-commands-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL)
        super.tearDown()
    }

    func testRememberedValuesPersistAndCanBeCleared() throws {
        let store = SavedCommandStore(fileURL: fileURL)
        let saved = try store.add(
            title: "", command: "git checkout {{branch:main}}", scope: .global
        )
        store.rememberVariableValues(
            id: saved.id, values: ["branch": "feature/x", "stale": "nope"], enabled: true
        )
        var reloaded = SavedCommandStore(fileURL: fileURL)
        XCTAssertTrue(reloaded.commands.first?.remembersVariableValues == true)
        XCTAssertEqual(reloaded.commands.first?.lastVariableValues, ["branch": "feature/x"])

        store.rememberVariableValues(id: saved.id, values: [:], enabled: false)
        reloaded = SavedCommandStore(fileURL: fileURL)
        XCTAssertFalse(reloaded.commands.first?.remembersVariableValues == true)
        XCTAssertTrue(reloaded.commands.first?.lastVariableValues.isEmpty == true)
    }

    func testLegacyJSONWithoutMemoryKeysLoads() throws {
        let legacy = """
        {"schemaVersion":1,"commands":[{"id":"8F0E4A00-0000-4000-8000-000000000000","title":"","command":"echo hi","scope":{"kind":"global"},"aliases":[],"isPinned":false,"sortIndex":0,"createdAt":"2026-12-11T15:20:00Z","useCount":0}]}
        """
        try Data(legacy.utf8).write(to: fileURL)
        let store = SavedCommandStore(fileURL: fileURL)
        XCTAssertEqual(store.commands.count, 1)
        XCTAssertFalse(store.commands.first?.remembersVariableValues == true)
        XCTAssertTrue(store.commands.first?.lastVariableValues.isEmpty == true)
    }
}

@MainActor
final class PaletteSavedCommandTests: XCTestCase {
    private func command(_ title: String, _ text: String, uses: Int = 0, pinned: Bool = false) -> SavedCommand {
        SavedCommand(
            title: title,
            command: text,
            scope: .project("/tmp/yarn-web"),
            isPinned: pinned,
            useCount: uses
        )
    }

    func testBuildPutsCommandsFirstWithTheirOwnGroup() {
        let pull = command("Pull", "git pull --rebase", uses: 2)
        let dev = command("Dev", "pnpm dev", uses: 9)
        let items = PaletteIndex.build(
            controllers: [],
            model: YgbxSettingsModel.shared,
            savedCommands: [pull, dev],
            projectPath: "/tmp/yarn-web"
        )
        let commands = items.filter { $0.group == .savedCommands }
        XCTAssertEqual(commands.map(\.title), ["Dev", "Pull"], "ordered by use count")
        XCTAssertEqual(items.first?.group, .savedCommands)
        XCTAssertEqual(commands.first?.keywords, ["pnpm dev"])
        XCTAssertEqual(commands.first?.kind, .savedCommand(id: dev.id))
    }

    func testEmptyQueryCapsTheCommandSectionAtFour() {
        let saved = (0..<7).map { command("c\($0)", "echo \($0)", uses: $0) }
        let items = PaletteIndex.build(
            controllers: [],
            model: YgbxSettingsModel.shared,
            savedCommands: saved,
            projectPath: "/tmp/yarn-web"
        )
        let results = PaletteIndex.match(query: "", in: items)
        XCTAssertEqual(results.filter { $0.group == .savedCommands }.count, 4)
        XCTAssertTrue(results.contains { $0.group == .navigation })
    }

    func testSearchFindsCommandByItsLiteralText() {
        let saved = [command("Deploy", "kubectl apply -f k8s/")]
        let items = PaletteIndex.build(
            controllers: [],
            model: YgbxSettingsModel.shared,
            savedCommands: saved,
            projectPath: "/tmp/yarn-web"
        )
        let results = PaletteIndex.match(query: "kubectl", in: items)
        XCTAssertEqual(results.first?.group, .savedCommands)
        XCTAssertEqual(results.first?.title, "Deploy")
    }

    func testSearchFindsCommandByItsName() {
        let saved = [command("拉取并变基", "git pull --rebase")]
        let items = PaletteIndex.build(
            controllers: [],
            model: YgbxSettingsModel.shared,
            savedCommands: saved,
            projectPath: "/tmp/yarn-web"
        )
        let results = PaletteIndex.match(query: "拉取", in: items, limit: 20)
        XCTAssertTrue(results.contains { $0.title == "拉取并变基" },
                      "搜索名称应命中带该名称的命令")
    }

    func testCommandsOnlyBuildGroupsByScope() {
        let global = SavedCommand(title: "Global", command: "docker ps", scope: .global)
        let project = command("Project", "pnpm dev")
        let items = PaletteIndex.buildCommands([project, global], projectPath: "/tmp/yarn-web")
        XCTAssertEqual(items.map(\.group), [
            .scope(YgbxTestCopy.localized("global")),
            .scope("yarn-web")
        ])
        XCTAssertEqual(items.map(\.title), ["Global", "Project"])
    }
}
