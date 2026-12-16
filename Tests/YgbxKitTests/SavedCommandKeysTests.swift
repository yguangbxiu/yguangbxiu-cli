import XCTest
@testable import YgbxKit

/// Key variables are keystrokes, not fill values: reserved names, ordered,
/// never deduplicated, `enter` only as the final step. These tests lock the
/// parsing/validation contract and the segmented delivery path.
@MainActor
final class SavedCommandKeysTests: XCTestCase {
    // MARK: - Parsing

    func testSingleKeyIsRecognised() throws {
        let plan = try SavedCommandPlan.parse("{{tab}}").get()
        XCTAssertEqual(plan.segments, [.key(.tab, count: 1)])
        XCTAssertTrue(plan.hasKeys)
        XCTAssertFalse(plan.submits)
    }

    func testTextAroundKeysIsPreservedVerbatim() throws {
        let plan = try SavedCommandPlan.parse("git checkout {{branch}}{{tab}}").get()
        XCTAssertEqual(plan.segments, [
            .text("git checkout "),
            .variable(name: "branch", token: "{{branch}}", defaultValue: nil),
            .key(.tab, count: 1),
        ])
    }

    func testRepeatCountExpandsInOrderAndIsNotDeduplicated() throws {
        let plan = try SavedCommandPlan.parse("{{backspace:3}}{{tab}}{{backspace:2}}").get()
        XCTAssertEqual(plan.keyPresses, [
            .backspace, .backspace, .backspace, .tab, .backspace, .backspace,
        ])
        XCTAssertEqual(plan.segments.count, 3)
    }

    func testEveryReservedWordIsRecognised() {
        for key in SavedCommandKey.allCases {
            let plan = try? SavedCommandPlan.parse("{{\(key.rawValue)}}").get()
            XCTAssertEqual(plan?.segments, [.key(key, count: 1)], "key \(key.rawValue)")
        }
    }

    func testOrdinaryVariableWithNumericDefaultStaysText() throws {
        // `{{count:3}}` is an ordinary fill variable with default "3", NOT a
        // key — "count" is not a reserved word.
        let plan = try SavedCommandPlan.parse("echo {{count:3}}").get()
        XCTAssertFalse(plan.hasKeys)
        XCTAssertEqual(plan.segments, [
            .text("echo "),
            .variable(name: "count", token: "{{count:3}}", defaultValue: "3"),
        ])
    }

    func testOrdinaryVariableIsNotAKey() throws {
        XCTAssertFalse(SavedCommandPlan.hasKeys("git checkout {{branch:main}}"))
        XCTAssertTrue(SavedCommandVariables.hasVariables("git checkout {{branch:main}}"))
    }

    // MARK: - Validation

    func testEnterMustBeLast() {
        if case .failure(.enterNotLast) = SavedCommandPlan.parse("{{enter}} ls") {} else {
            XCTFail("expected enterNotLast")
        }
        XCTAssertNoThrow(try SavedCommandPlan.parse("ls{{enter}}").get())
    }

    func testEnterCannotRepeat() {
        if case .failure(.enterCannotRepeat) = SavedCommandPlan.parse("{{enter:3}}") {} else {
            XCTFail("expected enterCannotRepeat")
        }
    }

    func testRepeatBounds() {
        if case .failure(.repeatCountOutOfRange(let key, let count)) = SavedCommandPlan.parse("{{delete:0}}") {
            XCTAssertEqual(key, .delete)
            XCTAssertEqual(count, 0)
        } else { XCTFail("expected repeatCountOutOfRange") }
        if case .failure(.repeatCountOutOfRange) = SavedCommandPlan.parse("{{delete:21}}") {} else {
            XCTFail("expected repeatCountOutOfRange")
        }
        XCTAssertNoThrow(try SavedCommandPlan.parse("{{delete:20}}").get())
    }

    func testMalformedRepeatOnAReservedKeyIsReported() {
        // A reserved name with a non-integer suffix is a typo, not an
        // ordinary variable — the user must be told immediately.
        if case .failure(.invalidKeyRepeat(let key, let suffix)) = SavedCommandPlan.parse("{{delete:many}}") {
            XCTAssertEqual(key, .delete)
            XCTAssertEqual(suffix, "many")
        } else { XCTFail("expected invalidKeyRepeat") }
        if case .failure(.invalidKeyRepeat) = SavedCommandPlan.parse("{{tab:}}") {} else {
            XCTFail("expected invalidKeyRepeat for empty suffix")
        }
    }

    func testMisspelledKeyIsReportedButOrdinaryVariablesAreNot() throws {
        for typo in ["{{Tab}}", "{{ctrl_c}}", "{{ctrl c}}", "{{enter }}"] {
            if case .failure(.misspelledKey(_, _)) = SavedCommandPlan.parse(typo) {} else {
                XCTFail("expected misspelledKey for \(typo)")
            }
        }
        // Real ordinary variables — including ones that merely share a
        // letter with a key — are left alone.
        for ordinary in ["{{branch}}", "{{Branch}}", "{{tabNo}}", "{{my_tab}}", "{{table}}"] {
            XCTAssertFalse(SavedCommandPlan.hasKeys(ordinary), "\(ordinary) should stay a fill variable")
        }
    }

    func testStoreRejectsMalformedAndMisspelledKeys() {
        let store = SavedCommandStore(fileURL: scratchURL())
        XCTAssertThrowsError(try store.add(title: "", command: "{{tab:abc}}", scope: .global)) { error in
            guard case .invalidKeys(.invalidKeyRepeat(.tab, "abc")) = error as? SavedCommandStoreError else {
                return XCTFail("unexpected error \(error)")
            }
        }
        XCTAssertThrowsError(try store.add(title: "", command: "{{Tab}}", scope: .global)) { error in
            guard case .invalidKeys(.misspelledKey("Tab", .tab)) = error as? SavedCommandStoreError else {
                return XCTFail("unexpected error \(error)")
            }
        }
    }

    // MARK: - Preview

    func testPreviewDrawsSymbolsAndKeepsOrdinaryVariables() {
        XCTAssertEqual(
            SavedCommandPlan.preview("echo {{branch}} {{backspace:3}} {{enter}}"),
            "echo {{branch}} ⌫×3 ⏎"
        )
    }

    // MARK: - Fill-form exclusion

    func testKeyTokensAreNotFillFields() {
        XCTAssertTrue(SavedCommandVariables.fields(in: "{{branch}}{{delete:3}}{{tab}}")
            .map(\.name) == ["branch"])
        XCTAssertFalse(SavedCommandVariables.hasVariables("{{tab}}{{enter}}"))
    }

    func testFillLeavesKeyTokensLiteral() {
        XCTAssertEqual(
            SavedCommandVariables.fill("git checkout {{branch}}{{tab}}", values: ["branch": "main"]),
            "git checkout main{{tab}}"
        )
    }

    func testNeedsFillSheetForKeysEvenWithoutVariables() {
        let command = SavedCommand(command: "ls{{enter}}")
        XCTAssertTrue(command.needsFillSheet)
        let plain = SavedCommand(command: "ls")
        XCTAssertFalse(plain.needsFillSheet)
    }

    // MARK: - Store validation

    func testStoreRejectsInvalidEnterPlacement() {
        let store = SavedCommandStore(fileURL: scratchURL())
        XCTAssertThrowsError(try store.add(title: "", command: "{{enter}} ls", scope: .global)) { error in
            XCTAssertEqual(error as? SavedCommandStoreError, .invalidKeys(.enterNotLast))
        }
        XCTAssertNoThrow(try store.add(title: "", command: "ls{{enter}}", scope: .global))
    }

    func testStoreRejectsOutOfRangeRepeat() {
        let store = SavedCommandStore(fileURL: scratchURL())
        XCTAssertThrowsError(try store.add(title: "", command: "{{delete:99}}", scope: .global)) { error in
            guard case .invalidKeys(.repeatCountOutOfRange(.delete, 99)) = error as? SavedCommandStoreError else {
                return XCTFail("unexpected error \(error)")
            }
        }
    }

    // MARK: - Palette badge

    func testKeyBadgeForListRows() {
        XCTAssertNil(SavedCommand(command: "git status").keyBadge)
        XCTAssertEqual(SavedCommand(command: "ls{{tab}}").keyBadge, "⇥")
        XCTAssertEqual(SavedCommand(command: "{{backspace:3}}{{left:2}}").keyBadge, "⌫⌫⌫←←")
        // Submit takes priority over the other glyphs: the dangerous bit is
        // that Return runs the command, so that is what the row must show.
        XCTAssertEqual(SavedCommand(command: "cd {{dir}}{{tab}}{{enter}}").keyBadge, "⏎")
    }

    func testMalformedCommandHasNoBadge() {
        XCTAssertNil(SavedCommand(command: "{{tab:abc}}").keyBadge)
    }

    // MARK: - Segmented delivery

    func testDeliverSendsTextAndKeysInOrder() {
        let engine = TestEngine()
        let session = makeShellSession(engine)
        let ok = CommandInsert.deliver(
            "git checkout {{branch}}{{tab}}",
            values: ["branch": "main"],
            on: session
        )
        XCTAssertTrue(ok)
        XCTAssertEqual(engine.sentInputs, ["git checkout main"])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.tab])
        XCTAssertEqual(engine.sentVirtualKeys.first?.count, 1)
    }

    func testDeliverSplitsTextAcrossRepeatedKeys() {
        let engine = TestEngine()
        let session = makeShellSession(engine)
        XCTAssertTrue(CommandInsert.deliver(
            "{{backspace:3}}{{left:2}}echo",
            on: session
        ))
        XCTAssertEqual(engine.sentInputs, ["echo"])
        XCTAssertEqual(engine.sentVirtualKeys.count, 2)
        XCTAssertEqual(engine.sentVirtualKeys[0].key, .backspace)
        XCTAssertEqual(engine.sentVirtualKeys[0].count, 3)
        XCTAssertEqual(engine.sentVirtualKeys[1].key, .left)
        XCTAssertEqual(engine.sentVirtualKeys[1].count, 2)
    }

    func testDeliverKeepsTrailingSpaceBeforeAKey() {
        let engine = TestEngine()
        let session = makeShellSession(engine)
        XCTAssertTrue(CommandInsert.deliver("ls {{tab}}", on: session))
        // The trailing space is part of the input line — Tab completes "ls ",
        // not "ls". The old whole-command normalizer trimmed it away.
        XCTAssertEqual(engine.sentInputs, ["ls "])
    }

    func testDeliverKeepsAWhitespaceOnlySegment() {
        let engine = TestEngine()
        let session = makeShellSession(engine)
        XCTAssertTrue(CommandInsert.deliver("{{backspace}} {{enter}}", on: session))
        XCTAssertEqual(engine.sentInputs, [" "])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.backspace, .enter])
    }

    func testControlByteInAFillValueRejectsTheWholePlanBeforeSending() {
        let engine = TestEngine()
        let session = makeShellSession(engine)
        // The illegal fragment is the LAST segment; the first text segment
        // must NOT have reached the PTY before the failure was detected.
        XCTAssertFalse(CommandInsert.deliver(
            "echo{{tab}}{{name}}", values: ["name": "bad\nvalue"], on: session
        ))
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertTrue(engine.sentVirtualKeys.isEmpty)
    }

    func testDeliverRejectsInvalidSyntaxWithoutSendingAnything() {
        let engine = TestEngine()
        let session = makeShellSession(engine)
        XCTAssertFalse(CommandInsert.deliver("{{enter}} ls", on: session))
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertTrue(engine.sentVirtualKeys.isEmpty)
    }

    func testDeliverRefusedWhenShellNotAtPrompt() {
        let engine = TestEngine()   // no foreground pid set
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        XCTAssertFalse(CommandInsert.deliver("ls{{tab}}", on: session))
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertTrue(engine.sentVirtualKeys.isEmpty)
    }

    // MARK: - Helpers

    private func scratchURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-key-vars-\(UUID().uuidString).json")
    }

    private func makeShellSession(_ engine: TestEngine) -> Session {
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 42
        return session
    }
}
