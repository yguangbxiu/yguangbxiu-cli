import SwiftUI
import XCTest
@testable import YgbxKit

@MainActor
final class FolderPlusWheelTests: XCTestCase {
    private func agent(_ id: String, count: Int = 1) -> FolderPlusWheelAgent {
        FolderPlusWheelAgent(
            id: id,
            title: id.uppercased(),
            symbol: "circle",
            iconAsset: nil,
            tintHex: nil,
            command: id,
            launchCommand: id,
            count: count
        )
    }

    private var terminal: FolderPlusWheelAgent {
        FolderPlusWheelRules.terminalAgent(shellName: "zsh", terminalCount: 1)
    }

    // MARK: Slot rules

    func testUpToFourAgentsAllSitOnTheRingWithNoMore() {
        for count in 0...4 {
            let agents = (1...max(count, 1)).prefix(count).map { agent("a\($0)") }
            let slots = FolderPlusWheelRules.slots(
                terminal: terminal,
                agents: Array(agents),
                moreTitle: "More agents"
            )
            XCTAssertEqual(slots.count, 1 + count, "\(count) agents")
            XCTAssertEqual(slots.first?.kind, .terminal)
            XCTAssertFalse(slots.contains(where: \.isMore), "\(count) agents must not overflow")
            XCTAssertEqual(slots.dropFirst().map(\.agent.id), agents.map(\.id))
        }
    }

    func testFiveAgentsOverflowIntoMorePinnedSecond() {
        let agents = (1...5).map { agent("a\($0)") }
        let slots = FolderPlusWheelRules.slots(terminal: terminal, agents: agents, moreTitle: "More agents")
        XCTAssertEqual(slots.count, FolderPlusWheelRules.maxSlots)
        XCTAssertEqual(slots.map(\.kind), [.terminal, .more, .agent, .agent, .agent])
        // More is always slot 1 — for five slots that is -18°, the top-right (~2 o'clock).
        XCTAssertEqual(slots[1].agent.count, 2, "two agents overflow")
        XCTAssertEqual(slots[1].overflow.map(\.id), ["a4", "a5"])
        XCTAssertEqual(slots.dropFirst(2).map(\.agent.id), ["a1", "a2", "a3"])
        XCTAssertEqual(FolderPlusWheelRules.angles(count: 5)[1], -18, accuracy: 0.0001)
    }

    func testTwelveAgentsShowThreeAndParkNineInMore() {
        let agents = (1...12).map { agent("a\($0)") }
        let slots = FolderPlusWheelRules.slots(terminal: terminal, agents: agents, moreTitle: "More agents")
        XCTAssertEqual(slots.count, 5)
        XCTAssertEqual(slots[1].kind, .more)
        XCTAssertEqual(slots[1].agent.count, 9)
        XCTAssertEqual(slots[1].overflow.map(\.id), (4...12).map { "a\($0)" })
        XCTAssertEqual(slots.dropFirst(2).map(\.agent.id), ["a1", "a2", "a3"])
    }

    func testAgentItemsDedupeInOpenOrderAndCountTerminalSeparately() {
        let items = FolderPlusWheelRules.agentItems(
            from: [.terminal, .claudeCode, .codex, .claudeCode, .terminal, .gemini]
        )
        XCTAssertEqual(items.terminalCount, 2)
        XCTAssertEqual(items.agents.map(\.id), ["claude-code", "codex", "gemini"])
        XCTAssertEqual(items.agents.map(\.count), [2, 1, 1])
        XCTAssertEqual(items.agents[0].title, "Claude Code")
        XCTAssertEqual(items.agents[0].command, "claude")
        XCTAssertEqual(items.agents[0].launchCommand, "claude")
    }

    // MARK: Geometry

    func testAnglesStartAtTwelveAndGoClockwise() {
        XCTAssertEqual(FolderPlusWheelRules.angles(count: 0), [])
        XCTAssertEqual(FolderPlusWheelRules.angles(count: 1), [-90])
        XCTAssertEqual(FolderPlusWheelRules.angles(count: 4), [-90, 0, 90, 180])
        XCTAssertEqual(FolderPlusWheelRules.angles(count: 5), [-90, -18, 54, 126, 198])
        XCTAssertEqual(FolderPlusWheelRules.stepDegrees(count: 5), 72)
    }

    func testHitIndexFollowsSlotAngles() {
        let center = CGPoint(x: 300, y: 300)
        let radius = FolderPlusWheelRules.ringRadius
        for (index, angle) in FolderPlusWheelRules.angles(count: 5).enumerated() {
            let rad = angle * .pi / 180
            let point = CGPoint(
                x: center.x + cos(rad) * radius,
                y: center.y + sin(rad) * radius
            )
            XCTAssertEqual(
                FolderPlusWheelRules.hitIndex(at: point, center: center, count: 5),
                index,
                "angle \(angle)°"
            )
        }
        // Off the exact angle but inside the same slot's wedge still resolves to it.
        let skewRad = (54.0 + 20) * .pi / 180
        let skewed = CGPoint(
            x: center.x + cos(skewRad) * 120,
            y: center.y + sin(skewRad) * 120
        )
        XCTAssertEqual(FolderPlusWheelRules.hitIndex(at: skewed, center: center, count: 5), 2)
    }

    func testHitIndexRejectsHubAndOutside() {
        let center = CGPoint(x: 300, y: 300)
        XCTAssertNil(FolderPlusWheelRules.hitIndex(at: center, center: center, count: 5))
        XCTAssertNil(FolderPlusWheelRules.hitIndex(at: CGPoint(x: 320, y: 300), center: center, count: 5))
        XCTAssertNil(FolderPlusWheelRules.hitIndex(at: CGPoint(x: 300, y: 300 - 165), center: center, count: 5))
        XCTAssertNil(FolderPlusWheelRules.hitIndex(at: center, center: center, count: 0))
    }

    func testRingOffsetPopsActiveSlotOutward() {
        let resting = FolderPlusWheelRules.ringOffset(index: 0, count: 5, active: false)
        let active = FolderPlusWheelRules.ringOffset(index: 0, count: 5, active: true)
        // Slot 0 is straight up: the pop is along -y.
        XCTAssertEqual(resting.width, 0, accuracy: 0.0001)
        XCTAssertEqual(resting.height, -FolderPlusWheelRules.ringRadius, accuracy: 0.0001)
        XCTAssertEqual(active.height, -(FolderPlusWheelRules.ringRadius + FolderPlusWheelRules.popDistance), accuracy: 0.0001)
    }

    func testDiscCenterStaysInsideContainer() {
        let container = CGSize(width: 800, height: 600)
        let margin = FolderPlusWheelRules.baseRadius + FolderPlusWheelRules.containerMargin
        XCTAssertEqual(
            FolderPlusWheelRules.discCenter(anchor: CGPoint(x: 10, y: 10), container: container),
            CGPoint(x: margin, y: margin)
        )
        XCTAssertEqual(
            FolderPlusWheelRules.discCenter(anchor: CGPoint(x: 795, y: 595), container: container),
            CGPoint(x: 800 - margin, y: 600 - margin)
        )
        XCTAssertEqual(
            FolderPlusWheelRules.discCenter(anchor: CGPoint(x: 300, y: 280), container: container),
            CGPoint(x: 300, y: 280)
        )
    }

    func testMorePanelOpensRightOfDiscAndClampsToContainer() {
        let container = CGSize(width: 1000, height: 700)
        let origin = FolderPlusWheelRules.morePanelOrigin(
            center: CGPoint(x: 300, y: 350),
            rowCount: 4,
            container: container
        )
        let height = FolderPlusWheelRules.morePanelHeight(rowCount: 4)
        XCTAssertEqual(origin.x, 300 + FolderPlusWheelRules.baseRadius + FolderPlusWheelRules.morePanelGap)
        XCTAssertEqual(origin.y, 350 - height / 2)

        let clamped = FolderPlusWheelRules.morePanelOrigin(
            center: CGPoint(x: 800, y: 350),
            rowCount: 9,
            container: container
        )
        XCTAssertEqual(clamped.x, 1000 - FolderPlusWheelRules.morePanelWidth - FolderPlusWheelRules.containerMargin)
        XCTAssertLessThanOrEqual(clamped.y + FolderPlusWheelRules.morePanelHeight(rowCount: 9), 700 - FolderPlusWheelRules.containerMargin)
    }

    func testLinkArcStopsOutsideTheBadges() {
        let badgeHalfAngle = asin(FolderPlusWheelRules.badgeRadius / FolderPlusWheelRules.ringRadius) * 180 / .pi
        XCTAssertGreaterThan(FolderPlusWheelRules.linkGapDegrees, badgeHalfAngle)
        // Five slots (72° apart) still leave a visible arc between neighbours.
        XCTAssertLessThan(FolderPlusWheelRules.linkGapDegrees * 2, 72)
    }

    // MARK: Presenter

    func testPresenterOpensWheelForFolderWithOpenAgentAndPicksNewTask() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpw-\(UUID().uuidString)"))
        XCTAssertNotNil(store.addMainTask(in: ws, template: .claudeCode))
        FolderPlusWheelPresenter.shared.dismiss()
        FolderPlusWheelPresenter.shared.plusClicked(workspace: ws, anchor: CGPoint(x: 200, y: 200), store: store)
        defer { FolderPlusWheelPresenter.shared.dismiss() }

        let presentation = try XCTUnwrap(FolderPlusWheelPresenter.shared.presentation)
        XCTAssertEqual(presentation.slots[0].kind, .terminal)
        XCTAssertTrue(presentation.slots.contains { $0.agent.id == AgentTemplate.claudeCode.id }
            || presentation.slots[1].overflow.contains { $0.id == AgentTemplate.claudeCode.id })

        let before = ws.taskRows.count
        if let index = presentation.slots.firstIndex(where: { $0.agent.id == AgentTemplate.claudeCode.id }) {
            FolderPlusWheelPresenter.shared.pick(index: index)
        } else {
            FolderPlusWheelPresenter.shared.pick(index: 1)
            let claude = try XCTUnwrap(presentation.slots[1].overflow.first { $0.id == AgentTemplate.claudeCode.id })
            FolderPlusWheelPresenter.shared.pick(agent: claude)
        }
        XCTAssertEqual(ws.taskRows.count, before + 1)
        XCTAssertEqual(ws.taskRows.last?.session.displayAgent.id, AgentTemplate.claudeCode.id)
        XCTAssertNil(FolderPlusWheelPresenter.shared.presentation, "picking closes the wheel")
    }

    func testPresenterWithoutOpenAgentStillOffersAllAgents() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpw-\(UUID().uuidString)"))
        // A brand-new workspace has one plain Terminal row and no agent.
        FolderPlusWheelPresenter.shared.dismiss()
        let before = ws.taskRows.count
        FolderPlusWheelPresenter.shared.plusClicked(workspace: ws, anchor: CGPoint(x: 200, y: 200), store: store)
        defer { FolderPlusWheelPresenter.shared.dismiss() }

        let presentation = try XCTUnwrap(FolderPlusWheelPresenter.shared.presentation)
        XCTAssertEqual(presentation.slots.map(\.kind), [.terminal, .more, .agent, .agent, .agent])
        XCTAssertGreaterThan(presentation.slots[1].overflow.count, 0, "remaining agents go into More")
        XCTAssertEqual(ws.taskRows.count, before)

        FolderPlusWheelPresenter.shared.pick(index: 0)
        XCTAssertEqual(ws.taskRows.count, before + 1)
        XCTAssertTrue(ws.taskRows.allSatisfy { $0.session.agent.id == AgentTemplate.terminal.id })
        XCTAssertNil(FolderPlusWheelPresenter.shared.presentation, "picking closes the wheel")
    }

    func testMoreSlotOpensListAndEscReturnsToWheel() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpw-\(UUID().uuidString)"))
        for template in [AgentTemplate.claudeCode, .codex, .gemini, .opencode, .amp] {
            XCTAssertNotNil(store.addMainTask(in: ws, template: template))
        }
        FolderPlusWheelPresenter.shared.dismiss()
        FolderPlusWheelPresenter.shared.plusClicked(workspace: ws, anchor: CGPoint(x: 200, y: 200), store: store)
        defer { FolderPlusWheelPresenter.shared.dismiss() }

        let presentation = try XCTUnwrap(FolderPlusWheelPresenter.shared.presentation)
        XCTAssertEqual(presentation.slots.map(\.kind), [.terminal, .more, .agent, .agent, .agent])
        FolderPlusWheelPresenter.shared.pick(index: 1)
        XCTAssertTrue(FolderPlusWheelPresenter.shared.isMoreOpen)
        FolderPlusWheelPresenter.shared.closeMore()
        XCTAssertFalse(FolderPlusWheelPresenter.shared.isMoreOpen)
        XCTAssertNotNil(FolderPlusWheelPresenter.shared.presentation, "Esc in the list returns to the wheel")
    }

    func testLayerRendersWheelAndMorePanelWithoutCrashing() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/fpw-\(UUID().uuidString)"))
        for template in [AgentTemplate.claudeCode, .codex, .gemini, .opencode, .amp] {
            XCTAssertNotNil(store.addMainTask(in: ws, template: template))
        }
        FolderPlusWheelPresenter.shared.dismiss()
        let renderer = ImageRenderer(content: FolderPlusWheelLayer().frame(width: 900, height: 640))
        renderer.scale = 1

        FolderPlusWheelPresenter.shared.plusClicked(workspace: ws, anchor: CGPoint(x: 240, y: 260), store: store)
        defer { FolderPlusWheelPresenter.shared.dismiss() }
        XCTAssertNotNil(FolderPlusWheelPresenter.shared.presentation)
        let wheelImage = try XCTUnwrap(renderer.nsImage, "open wheel layer must render")
        XCTAssertGreaterThan(wheelImage.size.width, 0)

        FolderPlusWheelPresenter.shared.pick(index: 1)
        XCTAssertTrue(FolderPlusWheelPresenter.shared.isMoreOpen)
        let listImage = try XCTUnwrap(renderer.nsImage, "wheel + more list must render")
        XCTAssertGreaterThan(listImage.size.width, 0)
    }

    func testOnlyMoreSlotShowsACountBubble() {
        let terminalSlot = FolderPlusWheelSlot(
            kind: .terminal,
            agent: FolderPlusWheelRules.terminalAgent(shellName: "zsh", terminalCount: 3),
            overflow: []
        )
        XCTAssertFalse(FolderPlusWheelRules.showsCount(for: terminalSlot))

        let once = FolderPlusWheelSlot(kind: .agent, agent: agent("claude", count: 1), overflow: [])
        let twice = FolderPlusWheelSlot(kind: .agent, agent: agent("claude", count: 2), overflow: [])
        XCTAssertFalse(FolderPlusWheelRules.showsCount(for: once))
        XCTAssertFalse(FolderPlusWheelRules.showsCount(for: twice), "agents never show counts")

        let more = FolderPlusWheelSlot(
            kind: .more,
            agent: FolderPlusWheelRules.moreAgent(title: "More agents", count: 9),
            overflow: [agent("a1")]
        )
        XCTAssertTrue(FolderPlusWheelRules.showsCount(for: more))
    }
}
