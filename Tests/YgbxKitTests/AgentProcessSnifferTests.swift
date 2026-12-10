import XCTest
@testable import YgbxKit

/// The sniffer exists because a wrapper can only be reached by name. These
/// cases pin the matching rules: what must be recognised (alias, script,
/// path segment) and what must not be (a document named like the agent).
final class AgentProcessSnifferTests: XCTestCase {
    func testMatchesAliasEntryPoint() {
        XCTAssertTrue(
            AgentProcessSniffer.matches(["/Users/x/.local/bin/dst"], slug: "dst"),
            "the agent's own second entry point has no wrapper"
        )
        XCTAssertTrue(
            AgentProcessSniffer.matches(["/Users/x/.local/bin/dsh-tui", "--continue"], slug: "dsh-tui")
        )
    }

    func testMatchesInterpreterScript() {
        XCTAssertTrue(
            AgentProcessSniffer.matches(
                ["node", "/pkg/@deepseek-harness-tui/dsh-tui/bin/dsh-tui.js"],
                slug: "dsh-tui"
            )
        )
    }

    func testMatchesBundleDirectorySegment() {
        XCTAssertTrue(
            AgentProcessSniffer.matches(
                ["node", "/pkg/node_modules/@anthropic-ai/claude-code/cli.js"],
                slug: "claude-code"
            ),
            "the script name is cli.js; the bundle directory carries the slug"
        )
    }

    /// `vim dsh-tui.log` must not turn a tab into a dsh-tui session. Only
    /// interpreter scripts are stemmed (`dsh-tui.js` → `dsh-tui`).
    func testDoesNotMatchDocumentNamedLikeTheAgent() {
        XCTAssertFalse(AgentProcessSniffer.matches(["vim", "/tmp/dsh-tui.log"], slug: "dsh-tui"))
        XCTAssertFalse(AgentProcessSniffer.matches(["less", "dsh-tui.md"], slug: "dsh-tui"))
    }

    /// A directory that merely carries the slug is not the agent when the
    /// entry opens a document from it: `~/claude-code` is a common project
    /// folder. The bundle-directory rule above needs the script tail.
    func testDoesNotMatchDocumentInsideAgentNamedDirectory() {
        XCTAssertFalse(
            AgentProcessSniffer.matches(["vim", "/Users/x/claude-code/README.md"], slug: "claude-code")
        )
        XCTAssertFalse(
            AgentProcessSniffer.matches(["open", "/Users/x/dsh-tui/notes.txt"], slug: "dsh-tui")
        )
    }

    /// A generic interpreter is not an identity: a custom `node …` agent must
    /// not claim every node process in the terminal. Its own id (and, for a
    /// directly-invoked binary, that binary's name) still counts.
    @MainActor
    func testSlugsSkipGenericLaunchersButKeepTheTemplateId() {
        let interpreted = AgentTemplate(
            id: "custom-1",
            title: "My Agent",
            symbol: "sparkles",
            iconAsset: nil,
            tintHex: nil,
            initialCommand: "node /opt/my-agent/cli.js"
        )
        XCTAssertEqual(AgentProcessSniffer.slugs(for: interpreted), ["custom-1"])

        let direct = AgentTemplate(
            id: "custom-2",
            title: "My Binary",
            symbol: "sparkles",
            iconAsset: nil,
            tintHex: nil,
            initialCommand: "/opt/bin/my-agent --verbose"
        )
        XCTAssertEqual(AgentProcessSniffer.slugs(for: direct), ["custom-2", "/opt/bin/my-agent"])
    }

    func testDoesNotMatchUnrelatedProcess() {
        XCTAssertFalse(AgentProcessSniffer.matches(["/bin/zsh"], slug: "dsh-tui"))
        XCTAssertFalse(AgentProcessSniffer.matches(["node", "/pkg/cli.js"], slug: "dsh-tui"))
        XCTAssertFalse(AgentProcessSniffer.matches([], slug: "dsh-tui"))
        XCTAssertFalse(AgentProcessSniffer.matches(["/bin/zsh"], slug: ""))
    }

    /// End-to-end on our own process: `KERN_PROCARGS2` parsing must return the
    /// argv exactly as this process sees it — not the exec-path header, not the
    /// environment.
    func testArgumentsOfOwnProcessMatchCommandLineArguments() {
        let args = AgentProcessSniffer.arguments(of: getpid())
        XCTAssertEqual(args, CommandLine.arguments)
    }
}
