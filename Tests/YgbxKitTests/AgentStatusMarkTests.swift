import XCTest
@testable import YgbxKit

@MainActor
final class AgentStatusMarkTests: XCTestCase {
    func testRingPrecedenceFollowsSessionActivityReadout() {
        XCTAssertEqual(
            AgentStatusPresentation.ring(state: .attention, hasFailure: true, isDone: true),
            .attention
        )
        XCTAssertEqual(
            AgentStatusPresentation.ring(state: .running, hasFailure: true, isDone: false),
            .failure
        )
        XCTAssertEqual(
            AgentStatusPresentation.ring(state: .running, hasFailure: false, isDone: false),
            .running
        )
        XCTAssertEqual(
            AgentStatusPresentation.ring(state: .idle, hasFailure: false, isDone: true),
            .done
        )
        XCTAssertEqual(
            AgentStatusPresentation.ring(state: .idle, hasFailure: false, isDone: false),
            .idle
        )
    }

    func testPipMappingIncludesRunningSpinnerAndIdleNone() {
        XCTAssertEqual(AgentStatusPresentation.pip(for: .attention), "!")
        XCTAssertEqual(AgentStatusPresentation.pip(for: .failure), "✕")
        XCTAssertEqual(AgentStatusPresentation.pip(for: .done), "✓")
        XCTAssertEqual(AgentStatusPresentation.pip(for: .running), "")
        XCTAssertNil(AgentStatusPresentation.pip(for: .idle))
    }

    func testCustomAgentGetsTileBuiltinAndShellDoNot() {
        let custom = AgentTemplate.fromCustom(
            CustomAgentData(id: "custom-1", title: "My agent", command: "my-agent", baseAgentId: "claude")
        )
        XCTAssertTrue(AgentStatusPresentation.isCustom(custom))
        XCTAssertFalse(AgentStatusPresentation.isCustom(.claudeCode))
        XCTAssertFalse(AgentStatusPresentation.isCustom(.terminal))
    }

    func testPresentationCarriesIdentityAndStateTogether() {
        let custom = AgentTemplate.fromCustom(
            CustomAgentData(id: "custom-2", title: "My agent", command: "my-agent")
        )
        let presentation = AgentStatusPresentation(
            hasAgent: true,
            template: custom,
            state: .idle,
            hasFailure: false,
            isDone: true
        )
        XCTAssertEqual(presentation, AgentStatusPresentation(
            hasAgent: true,
            isCustom: true,
            ring: .done,
            pip: "✓"
        ))
    }
}
