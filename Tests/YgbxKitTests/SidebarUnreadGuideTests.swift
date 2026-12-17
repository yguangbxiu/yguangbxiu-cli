import SwiftUI
import XCTest

@testable import YgbxKit

/// `SidebarUnreadGuide` 里仍被 v4 侧栏使用的部分：单条未读不写数字，以及
/// 未读金与待处理橙必须是两种色调（状态靠颜色 + 文案双重编码）。
/// 头部扫光 / 行级扫光 / 边框流线的几何与节奏断言已随组件下线 —— 留下来的话，
/// 「测试全绿」会替一个已经不存在的组件作证。五态流线的速度 / dash / 步进
/// 几何仍由 `UnreadWireTests` 钉住。
@MainActor
final class SidebarUnreadGuideTests: XCTestCase {
    /// 未读金与待处理橙必须真的是两种色调：状态靠颜色 + 文案双重编码，
    /// 令牌一旦撞车，眼睛就只剩文案可读。
    func testAttentionAndUnreadAreDifferentColours() {
        XCTAssertNotEqual(Theme.activityAttention, Theme.taskUnread)
        XCTAssertNotEqual(Theme.activityAttentionBeam, Theme.taskUnreadBeam)
    }

    func testSingleUnreadRowDropsTheNumeral() {
        XCTAssertFalse(SidebarUnreadGuide.showsRowCount(1))
        XCTAssertTrue(SidebarUnreadGuide.showsRowCount(2))
        XCTAssertTrue(SidebarUnreadGuide.showsRowCount(7))
    }
}
