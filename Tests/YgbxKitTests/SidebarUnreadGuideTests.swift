import SwiftUI
import XCTest

@testable import YgbxKit

/// `SidebarUnreadGuide` 的纯几何、`StatusFlowBorder` 的节奏，以及「单条未读不写
/// 数字」这条规矩。
///
/// 这里原本还钉着「任务行自己的一条扫光带」（`.flow-sweep`）：宽度、周期、渐变
/// 共六条断言。那条带已经被边框流线取代（相邻多行同时扫光会糊成一片），组件连同
/// `rowBandWidthRatio` / `rowCycle` / `rowTravelFraction` / `rowBandGradient`
/// 一起删掉，相关断言也随之下线 —— 留下来的话，「测试全绿」会替一个已经不存在的
/// 组件作证。头部扫光（`UnreadScanLayer`）仍在，所以它的几何断言保留。
@MainActor
final class SidebarUnreadGuideTests: XCTestCase {
    private let width: CGFloat = 240

    // MARK: - 头部扫光

    /// 一条带必须从完全在左缘外侧开始、到完全离开右缘结束：既不能凭空出现，
    /// 也不能停在半路。
    func testBandStartsFullyOffTheLeadingEdgeAndEndsOffTheTrailingOne() {
        let band = width * SidebarUnreadGuide.bandWidthRatio
        let start = SidebarUnreadGuide.leadingEdge(
            progress: 0, bandWidth: band, rowWidth: width
        )
        let end = SidebarUnreadGuide.leadingEdge(
            progress: SidebarUnreadGuide.travelFraction, bandWidth: band, rowWidth: width
        )
        XCTAssertEqual(start, -band, accuracy: 0.01)
        XCTAssertEqual(end, width, accuracy: 0.01)
    }

    func testBandMovesLeftToRightMonotonically() {
        var previous = -CGFloat.greatestFiniteMagnitude
        for step in 0...50 {
            let progress = Double(step) / 50 * SidebarUnreadGuide.travelFraction
            let x = SidebarUnreadGuide.leadingEdge(
                progress: progress,
                bandWidth: width * SidebarUnreadGuide.bandWidthRatio,
                rowWidth: width
            )
            XCTAssertGreaterThanOrEqual(x, previous)
            previous = x
        }
    }

    /// 相位只由墙上时钟和周期决定：同一时刻、不同周期，相位必须不同，
    /// 否则「两束光错开」就不成立。
    func testPhaseIsDerivedFromTheWallClock() {
        let date = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let head = SidebarUnreadGuide.phase(at: date)
        let other = SidebarUnreadGuide.phase(at: date, cycle: SidebarUnreadGuide.cycle / 2)
        XCTAssertTrue((0..<1).contains(head))
        XCTAssertTrue((0..<1).contains(other))
        XCTAssertNotEqual(head, other, accuracy: 0.0001)
    }

    /// 未读金与待处理橙必须真的是两种色调：状态靠颜色 + 文案双重编码，
    /// 令牌一旦撞车，眼睛就只剩文案可读。
    func testAttentionAndUnreadAreDifferentColours() {
        XCTAssertNotEqual(Theme.activityAttention, Theme.taskUnread)
        XCTAssertNotEqual(Theme.activityAttentionBeam, Theme.taskUnreadBeam)
    }

    // MARK: - 边框流线

    /// 一条未读不写数字：边框流线已经指明是哪一行，数字只是重复；两条以上才值得
    /// 占位（项目角标始终保留数量）。
    func testSingleUnreadRowDropsTheNumeral() {
        XCTAssertFalse(SidebarUnreadGuide.showsRowCount(1))
        XCTAssertTrue(SidebarUnreadGuide.showsRowCount(2))
        XCTAssertTrue(SidebarUnreadGuide.showsRowCount(7))
    }

    func testFlowPhaseWrapsAndHonoursOffset() {
        let date = Date(timeIntervalSinceReferenceDate: 9_000_000)
        let base = StatusFlowKind.phase(at: date, cycle: 2.5)
        let offset = StatusFlowKind.phase(at: date, cycle: 2.5, offset: 0.5)
        XCTAssertTrue((0..<1).contains(base))
        XCTAssertTrue((0..<1).contains(offset))
        XCTAssertEqual((base + 0.5).truncatingRemainder(dividingBy: 1), offset, accuracy: 0.0001)
        XCTAssertEqual(
            StatusFlowKind.phase(at: Date(timeIntervalSinceReferenceDate: 10), cycle: 2.5),
            0,
            accuracy: 0.0001
        )
    }

    func testFlowBreathIsQuietAtTheEndsAndBrightInTheMiddle() {
        XCTAssertEqual(StatusFlowKind.breath(phase: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(StatusFlowKind.breath(phase: 0.5), 1, accuracy: 0.0001)
        XCTAssertEqual(StatusFlowKind.breath(phase: 1), 0, accuracy: 0.0001)
        XCTAssertEqual(StatusFlowKind.breath(phase: 0.25), StatusFlowKind.breath(phase: 0.75), accuracy: 0.0001)
    }

    func testFlowSegmentsWrapAroundTheBorder() {
        let wrapped = StatusFlowKind.trims(phase: 0.95, length: 0.12, count: 4)
        XCTAssertEqual(wrapped.count, 5, "one of the four dashes crosses the end of the path")
        XCTAssertTrue(
            wrapped.contains { $0.from == 0 && abs($0.to - 0.07) < 0.0001 },
            "the overflow dash must resume at the start of the path"
        )
        let plain = StatusFlowKind.trims(phase: 0.1, length: 0.1, count: 4)
        XCTAssertEqual(plain.count, 4)
        XCTAssertTrue(plain.allSatisfy { $0.from >= 0 && $0.to <= 1 && $0.to > $0.from })
    }

    func testNeighbouringStatesNeverShareARhythm() {
        XCTAssertLessThan(StatusFlowKind.attention.cycle, StatusFlowKind.unread.cycle)
        XCTAssertLessThan(StatusFlowKind.failure.cycle, StatusFlowKind.attention.cycle)
        XCTAssertGreaterThan(StatusFlowKind.unread.segmentLength, StatusFlowKind.attention.segmentLength)
        XCTAssertGreaterThan(StatusFlowKind.attention.segmentLength, StatusFlowKind.failure.segmentLength)
        XCTAssertNotEqual(StatusFlowKind.unread.phaseOffset, StatusFlowKind.attention.phaseOffset)
        XCTAssertNotEqual(StatusFlowKind.attention.phaseOffset, StatusFlowKind.failure.phaseOffset)
    }
}
