import XCTest
@testable import YgbxKit

/// The two-pane editor's promise: a save (and its green reminder) happens only
/// when the content really differs from what is stored.
final class SavedCommandAutosaveTests: XCTestCase {
    private func draft(
        _ command: String,
        title: String = "",
        aliases: String = "",
        scope: SavedCommandScope = .global
    ) -> SavedCommandDraft {
        var value = SavedCommandDraft()
        value.command = command
        value.title = title
        value.aliases = aliases
        value.scope = scope
        return value
    }

    func testUntouchedDraftIsIgnored() {
        let base = draft("git status", title: "Status")
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: base, baseline: base, isNew: false),
            .ignore
        )
    }

    func testRevertingToOriginalIsIgnored() {
        let base = draft("git status")
        var edited = base
        edited.command = "git status --short"
        // The user typed something and then undid it: same content, no save.
        edited.command = base.command
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: edited, baseline: base, isNew: false),
            .ignore
        )
    }

    func testChangedCommandUpdates() {
        let base = draft("git status")
        var edited = base
        edited.command = "git status --short"
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: edited, baseline: base, isNew: false),
            .update
        )
    }

    func testTitleOnlyChangeUpdates() {
        let base = draft("git status", title: "Status")
        var edited = base
        edited.title = "Short status"
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: edited, baseline: base, isNew: false),
            .update
        )
    }

    func testAliasAndScopeChangesUpdate() {
        let base = draft("git status", aliases: "st")
        var aliasEdit = base
        aliasEdit.aliases = "st, stat"
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: aliasEdit, baseline: base, isNew: false),
            .update
        )

        var scopeEdit = base
        scopeEdit.scope = .project("/tmp/repo")
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: scopeEdit, baseline: base, isNew: false),
            .update
        )
    }

    func testEmptyCommandIsBlockedRatherThanSaved() {
        let base = draft("git status")
        var cleared = base
        cleared.command = "   "
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: cleared, baseline: base, isNew: false),
            .blockedEmpty
        )
    }

    func testBrandNewCommandCreates() {
        let empty = SavedCommandDraft()
        var typed = empty
        typed.command = "git log --oneline -20"
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: typed, baseline: empty, isNew: true),
            .create
        )
    }

    func testBrandNewDraftWithNothingTypedIsBlocked() {
        let empty = SavedCommandDraft()
        XCTAssertEqual(
            SavedCommandAutosave.decide(draft: empty, baseline: empty, isNew: true),
            .blockedEmpty
        )
    }

    func testAliasParsingMatchesTheSheet() {
        var value = SavedCommandDraft()
        value.aliases = " rebase , , pull，拉取 ,rebase "
        XCTAssertEqual(value.parsedAliases, ["rebase", "pull", "拉取"])
    }

    func testDraftFromCommandRoundTrips() {
        let source = SavedCommand(
            title: "Pull",
            command: "git pull --rebase",
            scope: .global,
            aliases: ["pull", "rebase"]
        )
        let value = SavedCommandDraft(source)
        XCTAssertEqual(value.title, "Pull")
        XCTAssertEqual(value.command, "git pull --rebase")
        XCTAssertEqual(value.aliases, "pull, rebase")
        XCTAssertEqual(value.parsedAliases, source.aliases)
        XCTAssertEqual(SavedCommandAutosave.decide(draft: value, baseline: value, isNew: false), .ignore)
    }
}
