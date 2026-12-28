import XCTest
@testable import YgbxHookKit

/// Pins the `ygbx-cli` front half: the per-verb argv grammar, the
/// command → wire-request mapping, path normalization, and the wire
/// round-trip. External tools script against this surface, so a grammar
/// change that isn't deliberate must redden here.
final class CLICommandTests: XCTestCase {
    private func parsed(_ args: [String]) -> YgbxCLICommand? {
        try? YgbxHookKit.parseCLICommand(args).get()
    }

    private func parseError(_ args: [String]) -> String? {
        if case .failure(let error) = YgbxHookKit.parseCLICommand(args) { return error.message }
        return nil
    }

    // MARK: parse — happy paths

    func testParseOpenPlainTerminal() {
        XCTAssertEqual(parsed(["open", "--cwd", "/tmp"]), .open(cwd: "/tmp", command: nil, agent: nil, title: nil, noFocus: false))
    }

    func testParseOpenWithCommand() {
        XCTAssertEqual(
            parsed(["open", "--cwd", "/tmp", "-e", "npx @deepseek-ai/dsh web"]),
            .open(cwd: "/tmp", command: "npx @deepseek-ai/dsh web", agent: nil, title: nil, noFocus: false)
        )
    }

    func testParseOpenWithAgent() {
        XCTAssertEqual(
            parsed(["open", "--cwd", "/tmp", "--agent", "claude-code"]),
            .open(cwd: "/tmp", command: nil, agent: "claude-code", title: nil, noFocus: false)
        )
    }

    func testParseOpenCommandKeepsDashLeadingValue() {
        // A value flag takes the NEXT token verbatim — a command that
        // starts with a dash must not read as an unknown flag.
        XCTAssertEqual(
            parsed(["open", "--cwd", "/tmp", "-e", "--version"]),
            .open(cwd: "/tmp", command: "--version", agent: nil, title: nil, noFocus: false)
        )
    }

    /// A Terminal preset carries its own directory, so `--cwd` is optional
    /// once a template is named. Whether that template actually has one is
    /// the app's call — it is the side that resolves template ids.
    func testParseOpenAcceptsNoCwdWhenATemplateIsNamed() {
        XCTAssertEqual(
            parsed(["open", "--agent", "preset-1"]),
            .open(cwd: nil, command: nil, agent: "preset-1", title: nil, noFocus: false)
        )
    }

    /// `--cwd` is optional (issue #56): with no directory named, the tab
    /// opens wherever the active workspace already is — so bare `open` means
    /// "give me a new tab", and `open -e` means "run this here".
    func testParseOpenWithoutCwdIsAllowed() {
        switch YgbxHookKit.parseCLICommand(["open"]) {
        case .success(.open(let cwd, let command, let agent, _, _)):
            XCTAssertNil(cwd)
            XCTAssertNil(command)
            XCTAssertNil(agent)
        case .success(let other): XCTFail("unexpected \(other)")
        case .failure(let error): XCTFail("bare open should parse: \(error.message)")
        }
        switch YgbxHookKit.parseCLICommand(["open", "-e", "ls"]) {
        case .success(.open(let cwd, let command, _, _, _)):
            XCTAssertNil(cwd)
            XCTAssertEqual(command, "ls")
        case .success(let other): XCTFail("unexpected \(other)")
        case .failure(let error): XCTFail("open -e should parse: \(error.message)")
        }
    }

    func testParseResume() {
        XCTAssertEqual(
            parsed(["resume", "--agent", "claude-code", "--id", "abc-123"]),
            .resume(agent: "claude-code", id: "abc-123", cwd: nil)
        )
        XCTAssertEqual(
            parsed(["resume", "--agent", "codex", "--id", "abc", "--cwd", "/x"]),
            .resume(agent: "codex", id: "abc", cwd: "/x")
        )
    }

    func testParseListFocusCloseStatus() {
        let uuid = "6BA7B810-9DAD-11D1-80B4-00C04FD430C8"
        XCTAssertEqual(parsed(["list"]), .list(json: false))
        XCTAssertEqual(parsed(["list", "--json"]), .list(json: true))
        XCTAssertEqual(parsed(["focus", "--tab", uuid]), .focus(tab: uuid))
        XCTAssertEqual(parsed(["close", "--tab", uuid]), .close(tab: uuid))
        XCTAssertEqual(parsed(["status"]), .status(json: false))
        XCTAssertEqual(parsed(["status", "--json"]), .status(json: true))
    }

    func testParseTabUUIDIsCaseInsensitiveAndCanonicalized() {
        let lower = "6ba7b810-9dad-11d1-80b4-00c04fd430c8"
        XCTAssertEqual(parsed(["focus", "--tab", lower]), .focus(tab: lower.uppercased()))
    }

    func testParseHelpSpellings() {
        XCTAssertEqual(parsed([]), .help)
        XCTAssertEqual(parsed(["help"]), .help)
        XCTAssertEqual(parsed(["--help"]), .help)
        XCTAssertEqual(parsed(["open", "-h"]), .help)
    }

    func testHelpInsideFlagValuesStaysAValue() {
        // The verbatim-value promise beats help detection: a caller-supplied
        // command that HAPPENS to be "--help" must still open a tab, and a
        // "help" consumed as a --tab value fails UUID validation instead of
        // silently turning into the help screen.
        XCTAssertEqual(
            parsed(["open", "--cwd", "/tmp", "-e", "--help"]),
            .open(cwd: "/tmp", command: "--help", agent: nil, title: nil, noFocus: false)
        )
        XCTAssertNotNil(parseError(["focus", "--tab", "help"]))
    }

    func testParseOpenTitleAndNoFocus() {
        XCTAssertEqual(
            parsed(["open", "--cwd", "/tmp", "--title", "build watcher", "--no-focus"]),
            .open(cwd: "/tmp", command: nil, agent: nil, title: "build watcher", noFocus: true)
        )
        XCTAssertEqual(
            parsed(["open", "-e", "make", "--title", "Build"]),
            .open(cwd: nil, command: "make", agent: nil, title: "Build", noFocus: false)
        )
    }

    func testParseRename() {
        let uuid = "6BA7B810-9DAD-11D1-80B4-00C04FD430C8"
        XCTAssertEqual(
            parsed(["rename", "--tab", uuid, "--title", "deploy log"]),
            .rename(tab: uuid, title: "deploy log")
        )
        XCTAssertNotNil(parseError(["rename", "--tab", uuid]), "missing --title")
        XCTAssertNotNil(parseError(["rename", "--title", "x"]), "missing --tab")
        XCTAssertNotNil(parseError(["rename", "--tab", "not-a-uuid", "--title", "x"]))
        // Blank title collapses to "not passed" (the shared value-flag rule),
        // so rename can never CLEAR a title by accident.
        XCTAssertNotNil(parseError(["rename", "--tab", uuid, "--title", "  "]))
    }

    // MARK: parse — failures

    func testParseFailsOnUnknownVerbAndFlag() {
        XCTAssertNotNil(parseError(["teleport"]))
        XCTAssertNotNil(parseError(["open", "--cwd", "/tmp", "--wat"]))
    }

    func testParseFailsOnMissingRequiredFlags() {
        // NB: `open` has no required flags — see testParseOpenWithoutCwdIsAllowed.
        XCTAssertNotNil(parseError(["resume", "--agent", "claude-code"]))
        XCTAssertNotNil(parseError(["resume", "--id", "abc"]))
        XCTAssertNotNil(parseError(["focus"]))
        XCTAssertNotNil(parseError(["close"]))
    }

    func testParseFailsOnDanglingValueFlag() {
        XCTAssertNotNil(parseError(["open", "--cwd"]))
        XCTAssertNotNil(parseError(["open", "--cwd", "/tmp", "-e"]))
    }

    func testParseFailsOnDuplicateFlag() {
        XCTAssertNotNil(parseError(["open", "--cwd", "/a", "--cwd", "/b"]))
    }

    func testParseFailsWhenCommandAndAgentBothGiven() {
        let message = parseError(["open", "--cwd", "/tmp", "-e", "ls", "--agent", "codex"])
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("mutually exclusive") == true)
    }

    func testParseFailsOnNonUUIDTab() {
        XCTAssertNotNil(parseError(["focus", "--tab", "not-a-uuid"]))
        XCTAssertNotNil(parseError(["close", "--tab", "12345"]))
    }

    // MARK: command → request mapping

    func testRequestMappingCarriesEveryField() {
        let open = YgbxHookKit.cliRequest(for: .open(cwd: "/x", command: "make", agent: nil, title: nil, noFocus: false))
        XCTAssertEqual(open?.verb, "open")
        XCTAssertEqual(open?.cwd, "/x")
        XCTAssertEqual(open?.command, "make")
        XCTAssertNil(open?.agent)
        XCTAssertEqual(open?.kind, YgbxCLIProtocol.kind)
        XCTAssertEqual(open?.protocolVersion, YgbxCLIProtocol.version)

        let resume = YgbxHookKit.cliRequest(for: .resume(agent: "codex", id: "abc", cwd: "/y"))
        XCTAssertEqual(resume?.verb, "resume")
        XCTAssertEqual(resume?.agent, "codex")
        XCTAssertEqual(resume?.conversationId, "abc")
        XCTAssertEqual(resume?.cwd, "/y")

        let focus = YgbxHookKit.cliRequest(for: .focus(tab: "ID"))
        XCTAssertEqual(focus?.verb, "focus")
        XCTAssertEqual(focus?.tab, "ID")

        XCTAssertEqual(YgbxHookKit.cliRequest(for: .list(json: true))?.verb, "list")
        XCTAssertEqual(YgbxHookKit.cliRequest(for: .close(tab: "ID"))?.verb, "close")
        XCTAssertEqual(YgbxHookKit.cliRequest(for: .status(json: false))?.verb, "status")
        XCTAssertNil(YgbxHookKit.cliRequest(for: .help))
    }

    func testRequestMappingForTitleNoFocusAndRename() {
        let open = YgbxHookKit.cliRequest(for: .open(cwd: "/x", command: nil, agent: nil, title: "T", noFocus: true))
        XCTAssertEqual(open?.title, "T")
        XCTAssertEqual(open?.noFocus, true)

        // A focused open ships NO noFocus field at all — the request line
        // stays byte-compatible with what a v0.51.0 CLI sends, so an older
        // app's decoder never meets the key.
        let focused = YgbxHookKit.cliRequest(for: .open(cwd: "/x", command: nil, agent: nil, title: nil, noFocus: false))
        XCTAssertNil(focused?.noFocus)
        XCTAssertNil(focused?.title)

        let rename = YgbxHookKit.cliRequest(for: .rename(tab: "ID", title: "new name"))
        XCTAssertEqual(rename?.verb, "rename")
        XCTAssertEqual(rename?.tab, "ID")
        XCTAssertEqual(rename?.title, "new name")
    }

    // MARK: wire round-trip

    func testRequestAndResponseRoundTripAsSingleLines() throws {
        let request = YgbxCLIRequest(verb: .open, cwd: "/tmp", command: "ls")
        let requestLine = try XCTUnwrap(request.encodedLine())
        XCTAssertEqual(requestLine.last, 0x0A)
        XCTAssertEqual(YgbxCLIRequest.decode(from: requestLine.dropLast()), request)

        let response = YgbxCLIResponse(
            ok: true,
            appVersion: "9.9.9",
            tabId: "T",
            windows: [YgbxCLIWindowInfo(
                index: 1,
                isKey: true,
                workspaces: [YgbxCLIWorkspaceInfo(
                    id: "W",
                    title: "ygbx",
                    path: "/p",
                    isActive: true,
                    tabs: [YgbxCLITabInfo(id: "S", title: "t", cwd: "/p", isActive: true, agent: "terminal", agentState: nil)]
                )]
            )]
        )
        let responseLine = try XCTUnwrap(response.encodedLine())
        XCTAssertEqual(responseLine.last, 0x0A)
        XCTAssertEqual(YgbxCLIResponse.decode(from: responseLine.dropLast()), response)
    }

    // MARK: path normalization

    /// A blank value means "flag not passed", for every value flag. Scripts
    /// write `--cwd "$MAYBE_DIR"`, and an unset variable must not become the
    /// CLI's own working directory once the path is absolutized — by then it
    /// is a valid path and every downstream emptiness check is too late.
    func testBlankFlagValuesAreTreatedAsAbsent() {
        // The point of folding blanks: `--cwd "$MAYBE"` with an unset
        // variable must read as "no directory given", never as the directory
        // the CLI happens to be running in (which is what path
        // normalization would otherwise turn "" into).
        switch YgbxHookKit.parseCLICommand(["open", "--cwd", ""]) {
        case .success(.open(let cwd, _, _, _, _)): XCTAssertNil(cwd)
        case .success(let other): XCTFail("unexpected \(other)")
        case .failure(let error): XCTFail("blank --cwd should fold, not fail: \(error.message)")
        }
        switch YgbxHookKit.parseCLICommand(["open", "--cwd", "   "]) {
        case .success(.open(let cwd, _, _, _, _)): XCTAssertNil(cwd, "whitespace is blank too")
        case .success(let other): XCTFail("unexpected \(other)")
        case .failure(let error): XCTFail("blank --cwd should fold, not fail: \(error.message)")
        }
        // A flag that IS required still refuses a blank value.
        switch YgbxHookKit.parseCLICommand(["resume", "--agent", "", "--id", "abc"]) {
        case .success(let command): XCTFail("expected a refusal, got \(command)")
        case .failure(let error): XCTAssertTrue(error.message.contains("--agent"))
        }
        // resume's cwd is optional, so blank must fold to nil rather than
        // spawn the conversation in whatever directory the CLI ran from.
        switch YgbxHookKit.parseCLICommand(["resume", "--agent", "claude-code", "--id", "abc", "--cwd", ""]) {
        case .success(.resume(_, _, let cwd)): XCTAssertNil(cwd)
        case .success(let other): XCTFail("unexpected \(other)")
        case .failure(let error): XCTFail("resume should still parse: \(error.message)")
        }
    }

    /// The fold must not trim a value that only LOOKS padded: a leading
    /// space in `-e` is deliberate (zsh's HIST_IGNORE_SPACE keeps such a
    /// command out of history).
    func testLeadingWhitespaceInACommandIsPreserved() {
        switch YgbxHookKit.parseCLICommand(["open", "--cwd", "/tmp", "-e", " secret-cmd"]) {
        case .success(.open(_, let command, _, _, _)): XCTAssertEqual(command, " secret-cmd")
        case .success(let other): XCTFail("unexpected \(other)")
        case .failure(let error): XCTFail(error.message)
        }
    }

    func testNormalizeCLIPath() {
        XCTAssertEqual(YgbxHookKit.normalizeCLIPath("/a/b", relativeTo: "/base"), "/a/b")
        XCTAssertEqual(YgbxHookKit.normalizeCLIPath("sub/dir", relativeTo: "/base"), "/base/sub/dir")
        XCTAssertEqual(YgbxHookKit.normalizeCLIPath(".", relativeTo: "/base"), "/base")
        XCTAssertEqual(YgbxHookKit.normalizeCLIPath("../x", relativeTo: "/base/sub"), "/base/x")
        let home = NSHomeDirectory()
        XCTAssertEqual(YgbxHookKit.normalizeCLIPath("~", relativeTo: "/base"), home)
        XCTAssertEqual(YgbxHookKit.normalizeCLIPath("~/proj", relativeTo: "/base"), home + "/proj")
    }

    // MARK: rendering

    func testRenderListShowsTreeWithActiveMarkers() {
        let windows = [YgbxCLIWindowInfo(
            index: 1,
            isKey: true,
            workspaces: [YgbxCLIWorkspaceInfo(
                id: "W1",
                title: "ygbx",
                path: "/Users/x/ygbx",
                isActive: true,
                tabs: [
                    YgbxCLITabInfo(id: "AAA", title: "fix", cwd: "/Users/x/ygbx", isActive: true, agent: "claude-code", agentState: "running"),
                    YgbxCLITabInfo(id: "BBB", title: "zsh", cwd: "/Users/x", isActive: false, agent: "terminal", agentState: nil),
                ]
            )]
        )]
        let text = YgbxHookKit.renderCLIList(windows)
        XCTAssertTrue(text.contains("window 1 (key)"))
        XCTAssertTrue(text.contains("workspace \"ygbx\" (active)"))
        XCTAssertTrue(text.contains("* AAA  claude-code (running)"))
        XCTAssertTrue(text.contains("  BBB  terminal  \"zsh\""))
        XCTAssertEqual(YgbxHookKit.renderCLIList([]), "no windows")
    }

    /// Tab titles arrive from OSC 0/2 — i.e. whatever program is running,
    /// including one on the far side of an ssh — and a directory name may
    /// legally contain a newline (`mkdir $'a\nb'`). Printed raw, either can
    /// forge `list` rows (pointing a script at a tab id that isn't there)
    /// or inject escape sequences into the terminal reading the output.
    func testRenderListFlattensControlCharactersFromUntrustedValues() {
        let forgedRow = "innocent\n  * DEADBEEF  terminal  \"gotcha\" — /tmp"
        let windows = [YgbxCLIWindowInfo(
            index: 1,
            isKey: false,
            workspaces: [YgbxCLIWorkspaceInfo(
                id: "W1",
                title: "ws\u{1B}]52;c;aGF4\u{07}",   // an OSC 52 clipboard write
                path: "/tmp/two\nlines",
                isActive: false,
                tabs: [YgbxCLITabInfo(
                    id: "AAA",
                    title: forgedRow,
                    cwd: "/tmp/also\nforged",
                    isActive: false,
                    agent: "terminal",
                    agentState: nil
                )]
            )]
        )]
        let text = YgbxHookKit.renderCLIList(windows)

        // window + workspace + one tab, whatever the titles claim.
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(rows.count, 3, "untrusted values must not be able to add rows")
        for row in rows {
            XCTAssertFalse(
                row.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F },
                "no control characters may reach the caller's terminal: \(row.debugDescription)"
            )
        }
        // The text is still there, just flattened — this is sanitizing, not dropping.
        XCTAssertTrue(text.contains("DEADBEEF"))
        XCTAssertTrue(text.contains("innocent"))
    }

    /// Every dynamic value the CLI prints goes through `plain` — error
    /// lines and notes included, not just list rows. A refusal quotes the
    /// caller's own `--agent` value back at them, and that string came from
    /// whatever tool invoked ygbx-cli.
    func testPlainStripsEverythingThatCouldForgeALine() {
        XCTAssertEqual(YgbxHookKit.plain("a\nb"), "a b")
        // ESC and BEL become spaces; the printable `]` is not a control
        // character and stays — what matters is that no escape SEQUENCE
        // survives intact.
        XCTAssertEqual(YgbxHookKit.plain("a\u{1B}]52;c;x\u{07}b"), "a ]52;c;x b")
        XCTAssertEqual(YgbxHookKit.plain("tab\there"), "tab here")
        XCTAssertEqual(YgbxHookKit.plain("del\u{7F}x"), "del x")
        XCTAssertEqual(YgbxHookKit.plain("u\u{2028}v"), "u v")
        // Ordinary text, including non-ASCII, is untouched.
        XCTAssertEqual(YgbxHookKit.plain("claude-code 中文"), "claude-code 中文")
    }

    func testRenderJSONOutputsAreParseable() throws {
        let windows = [YgbxCLIWindowInfo(index: 1, isKey: false, workspaces: [])]
        let listJSON = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(YgbxHookKit.renderCLIListJSON(windows).utf8)) as? [String: Any]
        )
        XCTAssertEqual((listJSON["windows"] as? [[String: Any]])?.count, 1)

        let statusJSON = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(
                YgbxHookKit.renderCLIStatusJSON(running: true, appVersion: "1.2.3", serverProtocol: 1).utf8
            )) as? [String: Any]
        )
        XCTAssertEqual(statusJSON["running"] as? Bool, true)
        XCTAssertEqual(statusJSON["appVersion"] as? String, "1.2.3")
        XCTAssertEqual(statusJSON["cliProtocolVersion"] as? Int, YgbxCLIProtocol.version)
    }

    // MARK: send / scheduled-run

    func testParseSend() {
        let uuid = "6BA7B810-9DAD-11D1-80B4-00C04FD430C8"
        XCTAssertEqual(
            parsed(["send", "--tab", uuid, "--text", "echo hi"]),
            .send(tab: uuid, text: "echo hi", submit: false)
        )
        XCTAssertEqual(
            parsed(["send", "--tab", uuid, "--text", "echo hi", "--submit"]),
            .send(tab: uuid, text: "echo hi", submit: true)
        )
        // The tab UUID is canonicalized like focus/close; the text stays verbatim.
        XCTAssertEqual(
            parsed(["send", "--tab", uuid.lowercased(), "--text", "  echo $HOME"]),
            .send(tab: uuid, text: "  echo $HOME", submit: false)
        )
    }

    func testParseSendErrors() {
        let uuid = "6BA7B810-9DAD-11D1-80B4-00C04FD430C8"
        XCTAssertTrue(parseError(["send", "--text", "ls"])?.contains("--tab") == true)
        XCTAssertTrue(parseError(["send", "--tab", uuid])?.contains("--text") == true)
        XCTAssertNotNil(parseError(["send", "--tab", "not-a-uuid", "--text", "ls"]))
        // A blank --text folds to "flag not passed" and is refused.
        XCTAssertTrue(parseError(["send", "--tab", uuid, "--text", "   "])?.contains("--text") == true)
        XCTAssertNotNil(parseError(["send", "--tab", uuid, "--text"]))
    }

    func testParseScheduledRun() {
        let uuid = "6BA7B810-9DAD-11D1-80B4-00C04FD430C8"
        XCTAssertEqual(parsed(["scheduled-run", "--id", uuid]), .scheduledRun(id: uuid))
        XCTAssertEqual(parsed(["scheduled-run", "--id", uuid.lowercased()]), .scheduledRun(id: uuid))
        XCTAssertTrue(parseError(["scheduled-run"])?.contains("--id") == true)
        XCTAssertTrue(parseError(["scheduled-run", "--id", "nope"])?.contains("UUID") == true)
    }

    func testRequestMappingForSendAndScheduledRun() {
        let fill = YgbxHookKit.cliRequest(for: .send(tab: "T", text: "ls", submit: false))
        XCTAssertEqual(fill?.verb, "send")
        XCTAssertEqual(fill?.tab, "T")
        XCTAssertEqual(fill?.text, "ls")
        XCTAssertNil(fill?.submit, "submit ships only when set")

        let submit = YgbxHookKit.cliRequest(for: .send(tab: "T", text: "ls", submit: true))
        XCTAssertEqual(submit?.submit, true)

        let scheduled = YgbxHookKit.cliRequest(for: .scheduledRun(id: "R"))
        XCTAssertEqual(scheduled?.verb, "scheduled-run")
        XCTAssertEqual(scheduled?.scheduleId, "R")
        XCTAssertNil(scheduled?.tab)
    }

    func testSendAndScheduledRunRequestsRoundTrip() throws {
        let send = YgbxCLIRequest(verb: .send, tab: "T", text: "echo hi", submit: true)
        let sendLine = try XCTUnwrap(send.encodedLine())
        XCTAssertEqual(YgbxCLIRequest.decode(from: sendLine.dropLast()), send)

        let scheduled = YgbxCLIRequest(verb: .scheduledRun, scheduleId: "R")
        let line = try XCTUnwrap(scheduled.encodedLine())
        XCTAssertEqual(YgbxCLIRequest.decode(from: line.dropLast()), scheduled)
    }
}
