import SwiftUI

/// 2027-01-02 样式审查的共享设计令牌。
///
/// 所有模块（侧栏、终端、文件 / Git、设置、浮层……）都从这里取字阶、圆角、
/// 语义色与结构高度，避免每个模块各自造数。
extension Theme {
    // MARK: 圆角（4 档 + 胶囊）

    enum Radius {
        /// 小徽标、键帽、内联高亮、复选框。
        static let sm: CGFloat = 4
        /// 按钮、输入框、分段按钮、摘要行、菜单行。
        static let md: CGFloat = 6
        /// 卡片、托盘、虚拟工作区容器、面板分组。
        static let lg: CGFloat = 10
        /// 浮层、右键菜单、弹窗。
        static let xl: CGFloat = 14
    }

    // MARK: 字阶（5 档，普通模块不随侧栏字号缩放）

    enum TypeScale {
        static let title: CGFloat = 15
        static let body: CGFloat = 13
        static let label: CGFloat = 12
        static let meta: CGFloat = 11
        static let caption: CGFloat = 10
    }

    static func fontTitle(_ weight: Font.Weight = .regular) -> Font { display(TypeScale.title, weight: weight) }
    static func fontBody(_ weight: Font.Weight = .regular) -> Font { display(TypeScale.body, weight: weight) }
    static func fontLabel(_ weight: Font.Weight = .regular) -> Font { display(TypeScale.label, weight: weight) }
    static func fontMeta(_ weight: Font.Weight = .regular) -> Font { display(TypeScale.meta, weight: weight) }
    static func fontCaption(_ weight: Font.Weight = .regular) -> Font { display(TypeScale.caption, weight: weight) }

    /// 等宽读数 / 时间 / 计数（10 / 11 两档）。
    static func monoMeta(_ weight: Font.Weight = .regular) -> Font { mono(TypeScale.meta, weight: weight) }
    static func monoCaption(_ weight: Font.Weight = .regular) -> Font { mono(TypeScale.caption, weight: weight) }

    // MARK: 语义色别名（6 + 1）

    /// 选中 / 主按钮 / 焦点。
    static var semanticAccent: Color { taskSelection }
    /// 运行中。
    static var semanticBlue: Color { activityRunning }
    /// 成功 / 完成。
    static var semanticGreen: Color { activitySuccess }
    /// 注意 / 警告。
    static var semanticOrange: Color { activityAttention }
    /// 失败 / 危险。
    static var semanticRed: Color { activityFailure }
    /// 未读 / 待读。
    static var semanticAmber: Color { taskUnread }

    // MARK: 外壳结构高度

    enum Height {
        /// 顶部标题栏。
        static let titlebar: CGFloat = 38
        /// 右栏 / 面板头。
        static let panelHeader: CGFloat = 34
        /// 标签栏（终端分屏的多标签）。
        static let tabbar: CGFloat = 36
        /// 单任务面板头。
        static let taskHeader: CGFloat = 28
        /// 恢复命令条。
        static let restoredBar: CGFloat = 30
        /// 底部状态栏。
        static let statusbar: CGFloat = 24
    }
}
