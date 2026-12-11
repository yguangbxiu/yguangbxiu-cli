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

    /// The ring is the only thing that draws state now, so every state needs a
    /// stroke of its own — colour alone must not be the distinction.
    func testStrokeVocabularySeparatesEveryState() {
        XCTAssertEqual(
            AgentStatusPresentation.stroke(for: .running, attention: .unspecified), .arc
        )
        XCTAssertEqual(
            AgentStatusPresentation.stroke(for: .failure, attention: .unspecified), .solid
        )
        XCTAssertEqual(
            AgentStatusPresentation.stroke(for: .done, attention: .unspecified), .solid
        )
        XCTAssertEqual(
            AgentStatusPresentation.stroke(for: .idle, attention: .unspecified), .faintDashed
        )
        // Waiting on you is a dashed ring; *what* it waits for picks dash vs dot.
        XCTAssertEqual(
            AgentStatusPresentation.stroke(for: .attention, attention: .approval), .dashed
        )
        XCTAssertEqual(
            AgentStatusPresentation.stroke(for: .attention, attention: .question), .dotted
        )
        XCTAssertEqual(
            AgentStatusPresentation.stroke(for: .attention, attention: .unspecified), .dashed
        )
    }

    func testFailureAndDoneStayDistinguishableByShape() {
        // Both solid; the view thickens failure one notch so "broke" survives
        // a colour-blind read. Guard the vocabulary that decision depends on.
        XCTAssertNotEqual(
            AgentStatusPresentation.stroke(for: .failure, attention: .unspecified),
            AgentStatusPresentation.stroke(for: .running, attention: .unspecified)
        )
        XCTAssertNotEqual(
            AgentStatusPresentation.stroke(for: .done, attention: .unspecified),
            AgentStatusPresentation.stroke(for: .running, attention: .unspecified)
        )
        XCTAssertNotEqual(
            AgentStatusPresentation.stroke(for: .done, attention: .unspecified),
            AgentStatusPresentation.stroke(for: .idle, attention: .unspecified)
        )
    }

    func testAttentionKindComesFromProgramDeclaration() {
        XCTAssertEqual(
            AgentStatusPresentation.attentionKind(from: .blocked(kind: .permission)), .approval
        )
        XCTAssertEqual(
            AgentStatusPresentation.attentionKind(from: .blocked(kind: .auth)), .approval
        )
        XCTAssertEqual(
            AgentStatusPresentation.attentionKind(from: .blocked(kind: .question)), .question
        )
        // "blocked" with no reason still reads as waiting — fall back to approval.
        XCTAssertEqual(
            AgentStatusPresentation.attentionKind(from: .blocked(kind: nil)), .unspecified
        )
        XCTAssertEqual(AgentStatusPresentation.attentionKind(from: nil), .unspecified)
        XCTAssertEqual(AgentStatusPresentation.attentionKind(from: .working), .unspecified)
        XCTAssertEqual(AgentStatusPresentation.attentionKind(from: .done), .unspecified)
        XCTAssertEqual(AgentStatusPresentation.attentionKind(from: .error), .unspecified)
    }

    func testCustomAgentGetsDiscBuiltinAndShellDoNot() {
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
            stroke: .solid
        ))
    }

    func testAttentionPresentationCarriesTheAskIntoTheStroke() {
        let approval = AgentStatusPresentation(
            hasAgent: true,
            template: .claudeCode,
            state: .attention,
            hasFailure: false,
            isDone: false,
            attention: .approval
        )
        let question = AgentStatusPresentation(
            hasAgent: true,
            template: .claudeCode,
            state: .attention,
            hasFailure: false,
            isDone: false,
            attention: .question
        )
        XCTAssertEqual(approval.ring, .attention)
        XCTAssertEqual(approval.stroke, .dashed)
        XCTAssertEqual(question.stroke, .dotted)
    }
}
