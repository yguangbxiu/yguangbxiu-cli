import XCTest
@testable import YgbxKit

/// The replay is built from the SAME plan segments delivery uses, so these
/// tests pin the shared behaviour: repeats expand into that many steps, a
/// submit step always terminates the timeline, and the catalog covers every
/// key the parser recognises (no key is missing from the cheat sheet).
final class SavedCommandReplayTests: XCTestCase {

    func testFiveTabsBecomeFiveKeySteps() {
        let steps = SavedCommandReplay.steps(for: "{{tab:5}}")
        XCTAssertEqual(steps.count, 5)
        XCTAssertTrue(steps.allSatisfy { $0.role == .key && $0.glyph == "⇥" })
        XCTAssertEqual(steps.map(\.labelArgs).compactMap { $0.dropLast().last }, ["1", "2", "3", "4", "5"])
        XCTAssertEqual(Set(steps.map(\.labelArgs).compactMap { $0.last }), ["5"])
    }

    func testFillAndTextBecomeSteps() {
        let steps = SavedCommandReplay.steps(for: "git checkout {{branch}}{{tab}}")
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps[0].role, .type)
        XCTAssertEqual(steps[0].lineAfter, "git checkout ")
        XCTAssertEqual(steps[1].role, .fill)
        XCTAssertEqual(steps[1].labelArgs, ["{{branch}}", "main"])
        XCTAssertEqual(steps[1].lineAfter, "git checkout main")
        XCTAssertEqual(steps[2].role, .key)
    }

    func testDefaultValueIsUsedAsExample() {
        let steps = SavedCommandReplay.steps(for: "echo {{branch:hotfix}}")
        XCTAssertEqual(steps[1].labelArgs, ["{{branch:hotfix}}", "hotfix"])
        XCTAssertEqual(steps[1].lineAfter, "echo hotfix")
    }

    func testEnterAddsSubmitThenDoneAndClearsTheLine() {
        let steps = SavedCommandReplay.steps(for: "ls{{enter}}")
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps[1].role, .submit)
        XCTAssertEqual(steps[1].glyph, "⏎")
        XCTAssertEqual(steps[2].role, .done)
        XCTAssertEqual(steps[2].lineAfter, "")
    }

    func testBackspaceChangesTheLineInTheTimeline() {
        let steps = SavedCommandReplay.steps(for: "abcd{{backspace:2}}")
        let keySteps = steps.filter { $0.role == .key }
        XCTAssertEqual(keySteps.count, 2)
        XCTAssertEqual(keySteps[0].lineAfter, "abc")
        XCTAssertEqual(keySteps[1].lineAfter, "ab")
    }

    func testInvalidCommandYieldsOneErrorStep() {
        let steps = SavedCommandReplay.steps(for: "{{tab:abc}}")
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].labelKey, "replayInvalidCommand %@")
        XCTAssertFalse(steps[0].labelArgs[0].isEmpty)
    }

    func testPlainTextHasOneStep() {
        let steps = SavedCommandReplay.steps(for: "git status")
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].role, .type)
        XCTAssertEqual(steps[0].lineAfter, "git status")
    }

    func testIDsAreSequential() {
        let steps = SavedCommandReplay.steps(for: "echo {{branch}}{{tab:3}}{{enter}}")
        XCTAssertEqual(steps.map(\.id), Array(0..<steps.count))
    }

    // MARK: - Catalog reuse

    func testCatalogCoversEveryParserKey() {
        let catalogKeys = SavedCommandVariableCatalog.keys.compactMap { entry -> SavedCommandKey? in
            if case .key(let key) = entry { return key }
            return nil
        }
        XCTAssertEqual(catalogKeys, SavedCommandKey.allCases)
    }

    func testCatalogHasFillExamplesAndSubmitIsEnter() {
        XCTAssertEqual(SavedCommandVariableCatalog.fillExamples.count, 2)
        let submits = SavedCommandVariableCatalog.keys.filter(SavedCommandVariableCatalog.isSubmit)
        XCTAssertEqual(submits.count, 1)
        XCTAssertEqual(submits.first, .key(.enter))
    }

    func testEveryCatalogEntryHasAHintKey() {
        let all = SavedCommandVariableCatalog.fillExamples + SavedCommandVariableCatalog.keys
        for entry in all {
            XCTAssertFalse(SavedCommandVariableCatalog.hintKey(for: entry).isEmpty)
        }
    }

    func testVariableNameRuleIsSharedWithTheFillForm() {
        for name in ["branch", "tabNo", "my_var", "A1"] {
            XCTAssertTrue(SavedCommandPlan.isValidVariableName(name))
            XCTAssertEqual(SavedCommandVariables.fields(in: "{{\(name)}}").map(\.name), [name])
        }
        for bad in ["", "a-b", "a b", "中文"] {
            XCTAssertFalse(SavedCommandPlan.isValidVariableName(bad))
            XCTAssertTrue(SavedCommandVariables.fields(in: "{{\(bad)}}").isEmpty)
        }
    }
}
