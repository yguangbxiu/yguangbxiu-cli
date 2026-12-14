import AppKit
import XCTest
@testable import YgbxKit

@MainActor
final class SidebarTitleHintTests: XCTestCase {
    // MARK: - 是否真的被截断

    func testTitleThatFitsIsNotTruncated() {
        XCTAssertFalse(SidebarTitleWidths(natural: 120, available: 120).isTruncated)
    }

    func testOneWiderThanItsColumnIsTruncated() {
        XCTAssertTrue(SidebarTitleWidths(natural: 240, available: 180).isTruncated)
    }

    /// Sub-pixel rounding must not claim a title is clipped.
    func testHalfPointSlackIsNotTruncation() {
        XCTAssertFalse(SidebarTitleWidths(natural: 180.4, available: 180).isTruncated)
    }

    /// Before the probe has laid out (available == 0) nothing is known yet.
    func testUnmeasuredTitleIsNotTruncated() {
        XCTAssertFalse(SidebarTitleWidths(natural: 240, available: 0).isTruncated)
    }

    // MARK: - 卡片宽度

    func testWideWindowCapsTheCard() {
        XCTAssertEqual(SidebarTitleHintLayout.cardWidth(containerWidth: 1_000), 340)
    }

    func testNarrowWindowShrinksTheCardToItsMargins() {
        XCTAssertEqual(SidebarTitleHintLayout.cardWidth(containerWidth: 200), 184)
    }

    func testTinyWindowFallsBackToTheCap() {
        XCTAssertEqual(SidebarTitleHintLayout.cardWidth(containerWidth: 10), 340)
    }

    // MARK: - 定位

    private let container = CGRect(x: 0, y: 0, width: 800, height: 600)

    func testCardOpensBelowTheRow() {
        let origin = SidebarTitleHintLayout.origin(
            anchor: CGRect(x: 20, y: 100, width: 240, height: 40),
            cardHeight: 80,
            container: container
        )
        XCTAssertEqual(origin, CGPoint(x: 20, y: 146))
    }

    func testCardFlipsAboveWhenTheRowIsNearTheBottom() {
        let origin = SidebarTitleHintLayout.origin(
            anchor: CGRect(x: 20, y: 520, width: 240, height: 40),
            cardHeight: 80,
            container: container
        )
        XCTAssertEqual(origin, CGPoint(x: 20, y: 434))
    }

    func testCardStaysInsideTheLeadingEdge() {
        let origin = SidebarTitleHintLayout.origin(
            anchor: CGRect(x: 2, y: 100, width: 240, height: 40),
            cardHeight: 80,
            container: container
        )
        XCTAssertEqual(origin.x, 8)
    }

    func testCardStaysInsideTheTrailingEdge() {
        let origin = SidebarTitleHintLayout.origin(
            anchor: CGRect(x: 200, y: 100, width: 240, height: 40),
            cardHeight: 80,
            container: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        XCTAssertEqual(origin.x, 52)
    }

    /// Neither below nor above fits: the card is clamped instead of leaving
    /// the window.
    func testCardClampsWhenNeitherSideFits() {
        let origin = SidebarTitleHintLayout.origin(
            anchor: CGRect(x: 20, y: 40, width: 240, height: 40),
            cardHeight: 80,
            container: CGRect(x: 0, y: 0, width: 400, height: 100)
        )
        XCTAssertEqual(origin.y, 12)
    }

    // MARK: - Presenter

    func testRevealWaitsForTheDelay() async throws {
        let hint = SidebarTitleHint.shared
        hint.hideAll()
        let owner = UUID()

        hint.schedule(
            SidebarTitleHintContent(owner: owner, title: "一个被截断的任务标题", meta: "文件夹 · Claude"),
            anchor: CGRect(x: 0, y: 0, width: 200, height: 27)
        )
        XCTAssertNil(hint.content, "卡片不能在指针刚进入时立刻出现")

        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(hint.content?.owner, owner)
        hint.hideAll()
    }

    /// Row A's pointer-exit must not cancel the card row B just armed.
    func testHideIsScopedToItsOwner() async throws {
        let hint = SidebarTitleHint.shared
        hint.hideAll()
        let owner = UUID()

        hint.schedule(
            SidebarTitleHintContent(owner: owner, title: "t", meta: ""),
            anchor: CGRect(x: 0, y: 0, width: 200, height: 27)
        )
        hint.hide(owner: UUID())
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(hint.content?.owner, owner, "别的行离开不该撤掉这一行")

        hint.hide(owner: owner)
        XCTAssertNil(hint.content)
    }

    func testZeroAnchorNeverSchedules() async throws {
        let hint = SidebarTitleHint.shared
        hint.hideAll()

        hint.schedule(
            SidebarTitleHintContent(owner: UUID(), title: "t", meta: ""),
            anchor: .zero
        )
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(hint.content)
    }

    func testFollowingMovesTheAnchorBeforeTheCardAppears() async throws {
        let hint = SidebarTitleHint.shared
        hint.hideAll()
        let owner = UUID()
        let first = CGRect(x: 0, y: 0, width: 200, height: 27)

        hint.schedule(
            SidebarTitleHintContent(owner: owner, title: "t", meta: ""),
            anchor: first
        )
        let moved = first.offsetBy(dx: 0, dy: 42)
        hint.follow(owner: owner, anchor: moved)

        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(hint.anchor, moved, "显示前的一次滚动应把卡片放到新位置")
        hint.hideAll()
    }
}
