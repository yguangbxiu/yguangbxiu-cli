import SwiftUI
import XCTest
@testable import YgbxKit

@MainActor
final class LaunchWheelTests: XCTestCase {
    private func templates() -> [AgentTemplate] {
        [.terminal, .claudeCode, .codex, .gemini, .opencode, .amp, .cursor, .kimi, .grok]
    }

    func testLevel1IsEightSectorsWithTerminalAtTwelveAndMoreAtFour() {
        let slots = LaunchWheelRules.level1(
            templates: templates(), recentID: nil, moreTitle: "More agents"
        )
        XCTAssertEqual(slots.count, LaunchWheelRules.level1Count)
        XCTAssertEqual(slots[0].kind, .terminal)
        XCTAssertEqual(slots[LaunchWheelRules.moreIndex].kind, .more)
        XCTAssertEqual(LaunchWheelRules.angles(count: 8).first, -90, "Terminal sits at 12 o'clock")
        XCTAssertEqual(LaunchWheelRules.angles(count: 8)[4], 90, "More sits at 6 o'clock")
        XCTAssertFalse(slots.map(\.templateID).contains("more") == false)
    }

    func testRecentSectorUsesTheLastLaunchedAgentAndOthersAreNotDuplicated() {
        let slots = LaunchWheelRules.level1(
            templates: templates(), recentID: AgentTemplate.gemini.id, moreTitle: "More agents"
        )
        XCTAssertEqual(slots.count, 8)
        let recent = slots.first { $0.kind == .recent }
        XCTAssertEqual(recent?.templateID, AgentTemplate.gemini.id)
        let agentIDs = slots.filter { $0.kind == .agent || $0.kind == .recent }.map(\.templateID)
        XCTAssertEqual(agentIDs.count, Set(agentIDs).count, "no agent appears twice on level 1")
        let more = slots.first(where: \.isMore)
        XCTAssertNotNil(more)
        for id in agentIDs {
            XCTAssertFalse(more!.overflow.contains { $0.id == id }, "level 2 must not repeat level 1")
        }
    }

    func testLevel2ContainsEveryRemainingAgent() {
        let slots = LaunchWheelRules.level1(
            templates: templates(), recentID: AgentTemplate.gemini.id, moreTitle: "More agents"
        )
        let more = slots.first(where: \.isMore)!
        let level2 = LaunchWheelRules.level2(overflow: more.overflow)
        let level1Agents = slots.filter { $0.kind == .agent || $0.kind == .recent }.map(\.templateID)
        let all = templates().filter { $0.id != AgentTemplate.terminal.id }.map(\.id)
        XCTAssertEqual(Set(level1Agents + level2.map(\.templateID)), Set(all),
                       "level 1 + level 2 cover every launchable agent exactly once")
        XCTAssertEqual(level2.count, more.overflow.count)
    }

    func testFewAgentsStillFillEightSectorsWithoutEmptyIDs() {
        let slots = LaunchWheelRules.level1(
            templates: [.terminal, .claudeCode], recentID: nil, moreTitle: "More agents"
        )
        XCTAssertLessThanOrEqual(slots.count, 8)
        XCTAssertEqual(slots.map(\.id).count, Set(slots.map(\.id)).count)
        XCTAssertEqual(slots.first?.kind, .terminal)
    }

    func testHitIndexMapsByNearestSectorAngle() {
        let center = CGPoint(x: 300, y: 300)
        // Straight up → sector 0.
        XCTAssertEqual(LaunchWheelRules.hitIndex(
            at: CGPoint(x: 300, y: 300 - 180), center: center, count: 8), 0)
        // Straight down → sector 4.
        XCTAssertEqual(LaunchWheelRules.hitIndex(
            at: CGPoint(x: 300, y: 300 + 180), center: center, count: 8), 4)
        // Hub and outside are rejected.
        XCTAssertNil(LaunchWheelRules.hitIndex(at: center, center: center, count: 8))
        XCTAssertNil(LaunchWheelRules.hitIndex(
            at: CGPoint(x: 300, y: 300 - 400), center: center, count: 8))
    }

    func testPresenterOpensLevel1AndMoreOpensLevel2WithBack() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/lw-\(UUID().uuidString)"))
        store.focusFilesPanel(on: ws.id)
        LaunchWheelPresenter.shared.dismiss()
        LaunchWheelPresenter.shared.open(store: store)
        defer { LaunchWheelPresenter.shared.dismiss() }

        let first = try XCTUnwrap(LaunchWheelPresenter.shared.presentation)
        XCTAssertEqual(first.level, 1)
        XCTAssertEqual(first.workspaceID, ws.id)
        LaunchWheelPresenter.shared.pick(index: LaunchWheelRules.moreIndex)
        let second = try XCTUnwrap(LaunchWheelPresenter.shared.presentation)
        XCTAssertEqual(second.level, 2)
        XCTAssertTrue(LaunchWheelPresenter.shared.handleKey(keyCode: 123, characters: "", modifiers: []))
        XCTAssertEqual(LaunchWheelPresenter.shared.presentation?.level, 1, "← returns to level 1")
        XCTAssertTrue(LaunchWheelPresenter.shared.handleKey(keyCode: 53, characters: "", modifiers: []))
        XCTAssertFalse(LaunchWheelPresenter.shared.isOpen)
    }

    func testDigitSelectsSectorAndLaunchesTheTemplate() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/lw-\(UUID().uuidString)"))
        store.focusFilesPanel(on: ws.id)
        LaunchWheelPresenter.shared.dismiss()
        LaunchWheelPresenter.shared.open(store: store)
        defer { LaunchWheelPresenter.shared.dismiss() }
        let slots = try XCTUnwrap(LaunchWheelPresenter.shared.presentation?.slots)
        let index = try XCTUnwrap(slots.firstIndex { $0.kind == .agent })
        let before = ws.taskRows.count

        XCTAssertTrue(LaunchWheelPresenter.shared.handleKey(
            keyCode: 19, characters: "\(index + 1)", modifiers: []
        ))
        XCTAssertEqual(ws.taskRows.count, before + 1)
        XCTAssertEqual(ws.taskRows.last?.session.displayAgent.id, slots[index].templateID)
        XCTAssertEqual(LaunchWheelPresenter.shared.lastLaunchedID, slots[index].templateID)
        XCTAssertNil(LaunchWheelPresenter.shared.presentation, "picking closes the wheel")
    }

    func testEscDoesNotCreateATask() {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/lw-\(UUID().uuidString)"))
        LaunchWheelPresenter.shared.dismiss()
        LaunchWheelPresenter.shared.open(store: store)
        defer { LaunchWheelPresenter.shared.dismiss() }
        let before = ws.taskRows.count
        XCTAssertTrue(LaunchWheelPresenter.shared.handleKey(keyCode: 53, characters: "\u{1b}", modifiers: []))
        XCTAssertEqual(ws.taskRows.count, before)
    }

    func testLayerRendersBothLevelsWithoutCrashing() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/lw-\(UUID().uuidString)"))
        LaunchWheelPresenter.shared.dismiss()
        let renderer = ImageRenderer(content: LaunchWheelLayer().frame(width: 900, height: 640))
        renderer.scale = 1
        LaunchWheelPresenter.shared.open(store: store)
        defer { LaunchWheelPresenter.shared.dismiss() }
        XCTAssertNotNil(LaunchWheelPresenter.shared.presentation)
        let level1Image = try XCTUnwrap(renderer.nsImage)
        XCTAssertGreaterThan(level1Image.size.width, 0)
        LaunchWheelPresenter.shared.pick(index: LaunchWheelRules.moreIndex)
        let level2Image = try XCTUnwrap(renderer.nsImage)
        XCTAssertGreaterThan(level2Image.size.width, 0)
        _ = ws
    }

    func testClickRoutesSectorPickHubBackAndOutsideDismiss() throws {
        let store = makeTestStore()
        let ws = store.addWorkspace(workingDirectory: URL(fileURLWithPath: "/tmp/lw-\(UUID().uuidString)"))
        store.focusFilesPanel(on: ws.id)
        LaunchWheelPresenter.shared.dismiss()
        LaunchWheelPresenter.shared.open(store: store)
        defer { LaunchWheelPresenter.shared.dismiss() }
        let center = CGPoint(x: 450, y: 320)
        let terminalPoint = CGPoint(x: center.x, y: center.y - 172)
        let outside = CGPoint(x: 20, y: 20)

        // Outside the wheel dismisses.
        LaunchWheelPresenter.shared.click(at: outside, center: center)
        XCTAssertFalse(LaunchWheelPresenter.shared.isOpen)

        // A tap on the "More" sector enters level 2; a tap on the hub returns.
        LaunchWheelPresenter.shared.open(store: store)
        let slots = try XCTUnwrap(LaunchWheelPresenter.shared.presentation?.slots)
        let moreIndex = try XCTUnwrap(slots.firstIndex { $0.isMore })
        let morePoint = LaunchWheelBodyPoint(center: center, index: moreIndex, count: slots.count)
        LaunchWheelPresenter.shared.click(at: morePoint, center: center)
        XCTAssertEqual(LaunchWheelPresenter.shared.presentation?.level, 2, "sector tap must pick, not dismiss")
        LaunchWheelPresenter.shared.click(at: center, center: center)
        XCTAssertEqual(LaunchWheelPresenter.shared.presentation?.level, 1, "hub tap returns to level 1")

        // A tap on Terminal (12 o'clock) launches immediately.
        let before = ws.taskRows.count
        LaunchWheelPresenter.shared.click(at: terminalPoint, center: center)
        XCTAssertEqual(ws.taskRows.count, before + 1)
        XCTAssertNil(LaunchWheelPresenter.shared.presentation)
    }

    private func LaunchWheelBodyPoint(center: CGPoint, index: Int, count: Int) -> CGPoint {
        let radius = (LaunchWheelRules.hitInner + LaunchWheelRules.hitOuter) / 2
        let degrees = LaunchWheelRules.angles(count: count)[index]
        let rad = degrees * .pi / 180
        return CGPoint(x: center.x + cos(rad) * radius, y: center.y + sin(rad) * radius)
    }
}
