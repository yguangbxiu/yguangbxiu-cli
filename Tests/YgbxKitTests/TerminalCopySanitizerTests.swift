import XCTest
@testable import YgbxKit

final class TerminalCopySanitizerTests: XCTestCase {
    // MARK: - The reported case

    func testRendersCodeBlockBackToRunnableCommand() {
        let raw = """
        # 1) 直连 vs 经代理，看是不是只剩 DSH 报错
        │ curl -sS -o /dev/null -w "direct code=%{http_code} connect=%{time_connect} total=%{time_total}\\n" \\
        │   --connect-timeout 10 --noproxy '*' https://test-api.ai.qingyao.link/          ▴
        │ curl -sS -o /dev/null -w "proxy  code=%{http_code} connect=%{time_connect} total=%{time_total}\\n" \\
        │   --connect-timeout 10 -x http://127.0.0.1:7897 https://test-api.ai.qingyao.link/      ━━
        │
        │ # 2) 看 SYN 有没有重传/被丢
        │ sudo tcpdump -n -i en1 'host 81.69.162.57 and tcp port 443' | head -30
        │
        │ # 3) 换一条网络（手机热点）请求同一个网关
        """
        let expected = """
        # 1) 直连 vs 经代理，看是不是只剩 DSH 报错
        curl -sS -o /dev/null -w "direct code=%{http_code} connect=%{time_connect} total=%{time_total}\\n" \\
          --connect-timeout 10 --noproxy '*' https://test-api.ai.qingyao.link/
        curl -sS -o /dev/null -w "proxy  code=%{http_code} connect=%{time_connect} total=%{time_total}\\n" \\
          --connect-timeout 10 -x http://127.0.0.1:7897 https://test-api.ai.qingyao.link/

        # 2) 看 SYN 有没有重传/被丢
        sudo tcpdump -n -i en1 'host 81.69.162.57 and tcp port 443' | head -30

        # 3) 换一条网络（手机热点）请求同一个网关
        """
        XCTAssertEqual(TerminalCopySanitizer.sanitize(raw), expected)
    }

    func testReportedProxyBlockWithLeadingGutterOnOneLine() {
        let raw = """
        curl --noproxy '*' https://test-api.ai.qingyao.link/          # A：完全绕过代理，直接连 81.69.162.57
        │ curl -x http://127.0.0.1:7897 https://test-api.ai.qingyao.link/  # B：经 Clash 走
        """
        let expected = """
        curl --noproxy '*' https://test-api.ai.qingyao.link/          # A：完全绕过代理，直接连 81.69.162.57
        curl -x http://127.0.0.1:7897 https://test-api.ai.qingyao.link/  # B：经 Clash 走
        """
        XCTAssertEqual(TerminalCopySanitizer.sanitize(raw), expected)
    }

    func testKeepsTrailingNewline() {
        let raw = "│ echo one  ▾\n│ echo two\n"
        XCTAssertEqual(TerminalCopySanitizer.sanitize(raw), "echo one\necho two\n")
    }

    func testIsIdempotent() {
        let raw = "│ echo one  ▾\n│ echo two\n"
        let once = TerminalCopySanitizer.sanitize(raw)
        XCTAssertEqual(TerminalCopySanitizer.sanitize(once), once)
    }

    // MARK: - Left gutter variants

    func testStripsHeavyAndDoubleVerticals() {
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize("┃ echo one\n┃ echo two"),
            "echo one\necho two"
        )
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize("║ echo one\n║ echo two"),
            "echo one\necho two"
        )
    }

    func testPreservesInnerIndentationAfterOneSeparator() {
        let raw = "│ if true; then\n│     echo deep\n│ fi"
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize(raw),
            "if true; then\n    echo deep\nfi"
        )
    }

    // MARK: - Right-edge decoration

    func testStripsScrollbarGlyphsButNotAsciiDash() {
        let raw = "│ curl -X-  ▴ ━━ ─ ▾\n│ echo two      ▁"
        XCTAssertEqual(TerminalCopySanitizer.sanitize(raw), "curl -X-\necho two")
    }

    // MARK: - False positives must pass through untouched

    func testPlainCommandsUntouched() {
        let plain = "echo hello\ncurl https://example.com | head -30\n"
        XCTAssertEqual(TerminalCopySanitizer.sanitize(plain), plain)
    }

    func testTreeOutputUntouched() {
        let tree = """
        .
        ├── src
        │   ├── main.swift
        │   └── lib
        └── README.md
        """
        XCTAssertEqual(TerminalCopySanitizer.sanitize(tree), tree)
    }

    func testBoxTableUntouched() {
        let table = """
        │ name │ value │
        │ a    │ 1     │
        │ b    │ 2     │
        """
        XCTAssertEqual(TerminalCopySanitizer.sanitize(table), table)
    }

    func testSingleSelectedLineIsCleaned() {
        XCTAssertEqual(TerminalCopySanitizer.sanitize("│ echo alone"), "echo alone")
        XCTAssertEqual(TerminalCopySanitizer.sanitize("│ sudo tcpdump -n -i en1      ▾"), "sudo tcpdump -n -i en1")
    }

    func testSingleTreeOrTableLineUntouched() {
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize("│   ├── main.swift"),
            "│   ├── main.swift"
        )
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize("│ name │ value │"),
            "│ name │ value │"
        )
    }

    func testEmptyAndWhitespace() {
        XCTAssertEqual(TerminalCopySanitizer.sanitize(""), "")
        XCTAssertEqual(TerminalCopySanitizer.sanitize("   \n\t"), "   \n\t")
    }

    // MARK: - Gutter behind the reply's indentation (second report)

    /// Agents indent the whole box inside their reply, so the `│` almost never
    /// starts at column 0. An indent must not hide the block from the sanitizer.
    func testStripsGutterBehindReplyIndentation() {
        for indent in ["  ", "    ", "\t"] {
            let raw = "\(indent)│ echo one\n\(indent)│ echo two"
            XCTAssertEqual(
                TerminalCopySanitizer.sanitize(raw),
                "echo one\necho two",
                "indent \(indent.debugDescription) hid the gutter"
            )
        }
    }

    func testIndentedBlockKeepsCommandIndentationAfterGutter() {
        let raw = "  │ curl -sS \\\n  │   https://test-api.ai.qingyao.link/"
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize(raw),
            "curl -sS \\\n  https://test-api.ai.qingyao.link/"
        )
    }

    func testDropsFrameRowsAroundTheBlock() {
        let raw = """
        ┌─ bash ─────────────────────────────
        │ echo one
        │ echo two
        │
        │ echo three
        └────────────────────────────────────
        """
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize(raw),
            "echo one\necho two\n\necho three"
        )
    }

    func testDropsIndentedFrameRowsAroundTheBlock() {
        let raw = """
          ┌─ bash ─────────────────
          │ echo one
          └────────────────────────
        """
        XCTAssertEqual(TerminalCopySanitizer.sanitize(raw), "echo one")
    }

    /// The frame pass must not reach beyond the rows hugging the block: a tree
    /// leaf in the same selection is content, not decoration.
    func testFramePassLeavesTreeRowsNextToABlockAlone() {
        let raw = """
        │ echo one
        │ echo two
        ├── src
        └── README.md
        """
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize(raw),
            "echo one\necho two\n├── src\n└── README.md"
        )
    }

    func testFrameRowsWithoutABlockAreUntouched() {
        let tree = """
        .
        ├── src
        └── README.md
        """
        XCTAssertEqual(TerminalCopySanitizer.sanitize(tree), tree)
    }

    /// Soft-wrap cannot be undone from characters alone, but the gutters the
    /// TUI re-draws on the continuation row must still go.
    func testWrappedContinuationRowStillLosesItsGutter() {
        let raw = """
        │ curl -x http://127.0.0.1:7897 -sS -w 'tls=%{time_appconnect}s
        │ total=%{time_total}s\\n' \\
        │   https://test-api.ai.qingyao.link/
        """
        XCTAssertEqual(
            TerminalCopySanitizer.sanitize(raw),
            """
            curl -x http://127.0.0.1:7897 -sS -w 'tls=%{time_appconnect}s
            total=%{time_total}s\\n' \\
              https://test-api.ai.qingyao.link/
            """
        )
    }
}
