import AppKit
import Foundation
import Observation
import SwiftUI

/// 打开「定时任务」设置页的跨入口请求。借 `NSApp.sendAction` 传给
/// `AppDelegate`（与通知铃铛 `InboxBell` 同一模式），这样侧栏行、弹出面板
/// 不需要持有 AppDelegate 引用。
@MainActor
final class ScheduledTaskOpenRequest: NSObject {
    let ruleId: UUID?
    let folder: String?
    /// true：以该文件夹为目标新建一条规则（文件夹右键「设置定时任务…」）。
    let startsNewRule: Bool
    /// 非 nil：直接把这份草稿作为「新建规则」打开（历史记录里「编辑为新规则」
    /// 的副本，id/history 已由 `copiedAsNewRule` 重置）。
    let template: ScheduledTask?

    init(
        ruleId: UUID? = nil,
        folder: String? = nil,
        startsNewRule: Bool = false,
        template: ScheduledTask? = nil
    ) {
        self.ruleId = ruleId
        self.folder = folder
        self.startsNewRule = startsNewRule
        self.template = template
    }
}

/// 打开独立「执行记录」窗口的跨入口请求（标题栏面板 / 设置页「全部记录」）。
@MainActor
final class ScheduledTaskRunsOpenRequest: NSObject {
    let runId: UUID?
    let filter: ScheduledTaskRunFilter

    init(runId: UUID? = nil, filter: ScheduledTaskRunFilter = .all) {
        self.runId = runId
        self.filter = filter
    }
}

@MainActor
enum ScheduledTaskRoute {
    static func openSettings(
        folder: String? = nil,
        ruleId: UUID? = nil,
        startsNewRule: Bool = false,
        template: ScheduledTask? = nil
    ) {
        let request = ScheduledTaskOpenRequest(
            ruleId: ruleId,
            folder: folder,
            startsNewRule: startsNewRule,
            template: template
        )
        NSApp.sendAction(#selector(AppDelegate.handleOpenScheduledTaskSettings(_:)), to: nil, from: request)
    }

    /// 打开独立的执行记录窗口：左侧历史列表 + 右侧详情，可上一条/下一条切换。
    static func openRuns(runId: UUID? = nil, filter: ScheduledTaskRunFilter = .all) {
        let request = ScheduledTaskRunsOpenRequest(runId: runId, filter: filter)
        NSApp.sendAction(#selector(AppDelegate.handleOpenScheduledTaskRuns(_:)), to: nil, from: request)
    }

    static func togglePanel() {
        NSApp.sendAction(#selector(AppDelegate.handleShowScheduledTasks), to: nil, from: nil)
    }
}

/// 设置页需要的一次性导航请求：由侧栏菜单/弹出面板写入，设置页消费。
@MainActor
@Observable
final class ScheduledTaskNavigation {
    static let shared = ScheduledTaskNavigation()

    var requestToken = 0
    var requestedRuleId: UUID?
    var requestedFolder: String?
    var startsNewRule = false
    var requestedTemplate: ScheduledTask?

    func request(
        ruleId: UUID? = nil,
        folder: String? = nil,
        startsNewRule: Bool = false,
        template: ScheduledTask? = nil
    ) {
        requestedRuleId = ruleId
        requestedFolder = folder
        self.startsNewRule = startsNewRule
        requestedTemplate = template
        requestToken += 1
    }

    func consume() -> (
        ruleId: UUID?,
        folder: String?,
        startsNewRule: Bool,
        template: ScheduledTask?
    )? {
        guard requestToken > 0 else { return nil }
        defer {
            requestToken = 0
            requestedRuleId = nil
            requestedFolder = nil
            startsNewRule = false
            requestedTemplate = nil
        }
        return (requestedRuleId, requestedFolder, startsNewRule, requestedTemplate)
    }
}

/// 一条可选的「已有任务」目标。
struct ScheduledTaskTargetOption: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let workspaceTitle: String
    let cwd: String
    let state: ScheduledTaskAgentState
}

/// 与 `AgentMonitor.State` 解耦的展示态，方便 UI 预览/测试构造。
enum ScheduledTaskAgentState: String, Equatable, Sendable {
    case running
    case attention
    case failed
    case idle
}

/// 展示层派生工具：频率文案、目标摘要、时间格式、候选项。
@MainActor
enum ScheduledTaskDisplay {
    // MARK: Text

    static func frequencyTitle(_ frequency: ScheduledTaskFrequency) -> String {
        switch frequency {
        case .daily: return String(localized: "Daily", bundle: .ygbxResources)
        case .weekly: return String(localized: "Weekly", bundle: .ygbxResources)
        case .once: return String(localized: "Once", bundle: .ygbxResources)
        }
    }

    static func frequencyShort(_ frequency: ScheduledTaskFrequency) -> String {
        switch frequency {
        case .daily: return String(localized: "daily", bundle: .ygbxResources)
        case .weekly: return String(localized: "weekly", bundle: .ygbxResources)
        case .once: return String(localized: "once", bundle: .ygbxResources)
        }
    }

    /// 周日 … 周六，索引 = Foundation weekday - 1（1 = 周日）。
    static let weekdayTitles: [String] = [
        String(localized: "Sun", bundle: .ygbxResources),
        String(localized: "Mon", bundle: .ygbxResources),
        String(localized: "Tue", bundle: .ygbxResources),
        String(localized: "Wed", bundle: .ygbxResources),
        String(localized: "Thu", bundle: .ygbxResources),
        String(localized: "Fri", bundle: .ygbxResources),
        String(localized: "Sat", bundle: .ygbxResources),
    ]

    /// 周日 … 周六单字缩写（索引 = Foundation weekday - 1），供 7 格周选择器。
    static let weekdayShortTitles: [String] = [
        String(localized: "Su", bundle: .ygbxResources),
        String(localized: "Mo", bundle: .ygbxResources),
        String(localized: "Tu", bundle: .ygbxResources),
        String(localized: "We", bundle: .ygbxResources),
        String(localized: "Th", bundle: .ygbxResources),
        String(localized: "Fr", bundle: .ygbxResources),
        String(localized: "Sa", bundle: .ygbxResources),
    ]

    static func weekdayTitle(_ weekday: Int?) -> String {
        guard let weekday, (1...7).contains(weekday) else { return "—" }
        return weekdayTitles[weekday - 1]
    }

    static func stateTitle(_ state: ScheduledTaskAgentState) -> String {
        switch state {
        case .running: return String(localized: "running", bundle: .ygbxResources)
        case .attention: return String(localized: "waiting", bundle: .ygbxResources)
        case .failed: return String(localized: "failed", bundle: .ygbxResources)
        case .idle: return String(localized: "idle", bundle: .ygbxResources)
        }
    }

    static func untitledRuleName() -> String {
        String(localized: "Untitled rule", bundle: .ygbxResources)
    }

    static func ruleName(_ task: ScheduledTask) -> String {
        let trimmed = task.trimmedName
        return trimmed.isEmpty ? untitledRuleName() : trimmed
    }

    static func folderName(_ path: String) -> String {
        let standardized = ScheduledTaskPaths.standardized(path)
        guard !standardized.isEmpty else { return "" }
        return URL(fileURLWithPath: standardized).lastPathComponent
    }

    static func targetLabel(_ task: ScheduledTask, options: [ScheduledTaskTargetOption]) -> String {
        switch task.target {
        case .folder:
            let name = folderName(task.folder)
            return name.isEmpty
                ? String(localized: "No folder selected", bundle: .ygbxResources)
                : name
        case .task:
            if let id = UUID(uuidString: task.taskId),
               let option = options.first(where: { $0.id == id }) {
                return option.title
            }
            return String(localized: "No task selected", bundle: .ygbxResources)
        }
    }

    static func scheduleSummary(_ task: ScheduledTask) -> String {
        var parts = [frequencyTitle(task.frequency), task.time]
        if task.frequency == .weekly {
            parts.append(weekdayTitle(task.weekday))
        } else if task.frequency == .once, let date = task.date, !date.isEmpty {
            parts.append(date)
        }
        return parts.joined(separator: " ")
    }

    static func outcomeChipTitle(_ outcome: ScheduledTaskRunOutcome) -> String {
        switch outcome {
        case .delivered: return String(localized: "Filled", bundle: .ygbxResources)
        case .submitted: return String(localized: "Submitted", bundle: .ygbxResources)
        case .trial: return String(localized: "Trial", bundle: .ygbxResources)
        case .skipped: return String(localized: "Skipped", bundle: .ygbxResources)
        case .failed: return String(localized: "Failed", bundle: .ygbxResources)
        }
    }

    static func alertKindTitle(_ kind: ScheduledTaskAlertKind) -> String {
        switch kind {
        case .failed: return String(localized: "Failed", bundle: .ygbxResources)
        case .missed: return String(localized: "Not run", bundle: .ygbxResources)
        }
    }

    // MARK: Run presentation

    static func outcomeIcon(_ outcome: ScheduledTaskRunOutcome) -> String {
        switch outcome {
        case .submitted: return "✓"
        case .delivered: return "↵"
        case .skipped: return "⊘"
        case .failed: return "✕"
        case .trial: return "▷"
        }
    }

    /// 长标签（执行状态卡 / 记录行里的徽标）。
    static func outcomeLongTitle(_ outcome: ScheduledTaskRunOutcome) -> String {
        switch outcome {
        case .delivered: return String(localized: "Executed · Filled", bundle: .ygbxResources)
        case .submitted: return String(localized: "Executed · Submitted", bundle: .ygbxResources)
        case .skipped: return String(localized: "Not run · Skipped", bundle: .ygbxResources)
        case .failed: return String(localized: "Run failed", bundle: .ygbxResources)
        case .trial: return String(localized: "Trial run", bundle: .ygbxResources)
        }
    }

    /// 短标签（列表行 / 胶囊提示）。
    static func outcomeShortTitle(_ outcome: ScheduledTaskRunOutcome) -> String {
        outcomeChipTitle(outcome)
    }

    static func triggerTitle(_ trigger: ScheduledTaskRunTrigger) -> String {
        switch trigger {
        case .schedule: return String(localized: "Scheduled", bundle: .ygbxResources)
        case .manual: return String(localized: "Manual", bundle: .ygbxResources)
        case .retry: return String(localized: "Retry", bundle: .ygbxResources)
        case .trial: return String(localized: "Trial", bundle: .ygbxResources)
        }
    }

    /// 目标的一句话描述（自动提交确认行用）：「已有任务「…」」/「文件夹「…」」。
    static func targetDescription(_ task: ScheduledTask, options: [ScheduledTaskTargetOption]) -> String {
        switch task.target {
        case .task:
            if let id = UUID(uuidString: task.taskId),
               let option = options.first(where: { $0.id == id }) {
                return String.localizedStringWithFormat(
                    String(localized: "existing task “%@”", bundle: .ygbxResources),
                    option.title
                )
            }
            return String(localized: "existing task (none selected)", bundle: .ygbxResources)
        case .folder:
            let name = folderName(task.folder)
            let shown = name.isEmpty
                ? String(localized: "no folder selected", bundle: .ygbxResources)
                : name
            let base = String.localizedStringWithFormat(
                String(localized: "folder “%@”", bundle: .ygbxResources),
                shown
            )
            guard task.launch == .agent else { return base }
            return String.localizedStringWithFormat(
                String(localized: "%@ (agent template)", bundle: .ygbxResources),
                base
            )
        }
    }

    /// 历史记录详情里的目标摘要（不依赖运行中会话列表，直接展示路径或任务 id）。
    static func targetDetail(_ task: ScheduledTask) -> String {
        switch task.target {
        case .folder:
            let path = ScheduledTaskPaths.abbreviated(ScheduledTaskPaths.standardized(task.folder))
            let shown = path.isEmpty ? String(localized: "no folder selected", bundle: .ygbxResources) : path
            let base = String.localizedStringWithFormat(
                String(localized: "folder “%@”", bundle: .ygbxResources),
                shown
            )
            guard task.launch == .agent else { return base }
            return String.localizedStringWithFormat(
                String(localized: "%@ (agent template)", bundle: .ygbxResources),
                base
            )
        case .task:
            if task.taskId.isEmpty {
                return String(localized: "existing task (none selected)", bundle: .ygbxResources)
            }
            return String(localized: "existing task", bundle: .ygbxResources)
        }
    }

    // MARK: Run aggregation

    /// 所有规则的执行记录，按时间倒序。
    static func allRuns(tasks: [ScheduledTask]) -> [ScheduledTaskRunEntry] {
        var out: [ScheduledTaskRunEntry] = []
        for task in tasks {
            let name = ruleName(task)
            for run in task.history {
                out.append(ScheduledTaskRunEntry(
                    id: run.id,
                    taskId: task.id,
                    taskName: name,
                    timeZoneID: task.timeZoneID,
                    run: run
                ))
            }
        }
        return out.sorted { $0.run.at > $1.run.at }
    }

    /// 按本地日期分组（抽屉里「今天 / 昨天 / MM-dd 周X」）。
    static func groupedByDay(
        _ entries: [ScheduledTaskRunEntry],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [ScheduledTaskRunDayGroup] {
        var order: [String] = []
        var buckets: [String: [ScheduledTaskRunEntry]] = [:]
        for entry in entries {
            let key = localDayKey(entry.run.at, calendar: calendar)
            if buckets[key] == nil {
                buckets[key] = []
                order.append(key)
            }
            buckets[key]?.append(entry)
        }
        return order.map { key in
            let list = buckets[key] ?? []
            let label = localDayLabel(list.first?.run.at ?? now, now: now, calendar: calendar)
            return ScheduledTaskRunDayGroup(id: key, label: label, entries: list)
        }
    }

    static func localDayKey(_ date: Date, calendar: Calendar = .current) -> String {
        formatter("yyyy-MM-dd", timeZone: calendar.timeZone).string(from: date)
    }

    static func localDayLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let diff = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        if diff == 0 { return String(localized: "Today", bundle: .ygbxResources) }
        if diff == -1 { return String(localized: "Yesterday", bundle: .ygbxResources) }
        let comps = calendar.dateComponents([.month, .day, .weekday], from: date)
        let md = String(format: "%02d-%02d", comps.month ?? 0, comps.day ?? 0)
        return "\(md) \(weekdayTitle(comps.weekday ?? 1))"
    }

    /// 本地时区 `HH:mm`（执行记录窗口列表用）。
    static func localTimeLabel(_ date: Date) -> String {
        formatter("HH:mm", timeZone: .current).string(from: date)
    }

    /// 本地时区 `MM-dd HH:mm`。
    static func localStampLabel(_ date: Date) -> String {
        formatter("MM-dd HH:mm", timeZone: .current).string(from: date)
    }

    // MARK: "When to run" helpers

    static func frequencyNote(_ frequency: ScheduledTaskFrequency) -> String {
        switch frequency {
        case .daily: return String(localized: "Fires once a day at this time", bundle: .ygbxResources)
        case .weekly: return String(localized: "Fires once on the chosen weekday", bundle: .ygbxResources)
        case .once: return String(localized: "Fires once on the chosen date — handy for a one-off send", bundle: .ygbxResources)
        }
    }

    /// 仅一次日期字段的显示文案：「明天 · 12-29 周二」或「选择日期」。
    static func dateFieldLabel(_ raw: String?, timeZoneID: String, now: Date = Date()) -> String {
        let calendar = ScheduledTaskSchedule.calendar(for: timeZoneID)
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let day = ScheduledTaskSchedule.parseDate(raw, calendar: calendar) else {
            return String(localized: "Pick date", bundle: .ygbxResources)
        }
        let nowComps = calendar.dateComponents([.year, .month, .day], from: now)
        var comps = DateComponents()
        comps.year = day.year
        comps.month = day.month
        comps.day = day.day
        comps.hour = 12
        let date = calendar.date(from: comps) ?? now
        let weekday = calendar.component(.weekday, from: date)
        let target = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let diff = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        let tag: String?
        switch diff {
        case 0: tag = String(localized: "Today", bundle: .ygbxResources)
        case 1: tag = String(localized: "Tomorrow", bundle: .ygbxResources)
        case -1: tag = String(localized: "Yesterday", bundle: .ygbxResources)
        default: tag = nil
        }
        let md = String(format: "%02d-%02d", day.month ?? 0, day.day ?? 0)
        let body: String
        if day.year != nowComps.year {
            body = "\(day.year ?? 0)-\(md) \(weekdayTitle(weekday))"
        } else {
            body = "\(md) \(weekdayTitle(weekday))"
        }
        guard let tag else { return body }
        return String.localizedStringWithFormat(
            String(localized: "%@ · %@", bundle: .ygbxResources),
            tag,
            body
        )
    }

    /// 「下次触发」摘要：按规则时区计算，过去的一次性时间单独标出。
    static func nextFireSummary(for task: ScheduledTask, now: Date = Date()) -> ScheduledTaskNextFire {
        let calendar = ScheduledTaskSchedule.calendar(for: task.timeZoneID)
        let paused = !task.enabled
        guard let time = ScheduledTaskSchedule.parseTime(task.time) else {
            return ScheduledTaskNextFire(
                state: .invalid,
                fireDate: nil,
                dayText: "",
                timeText: "",
                relativeText: nil,
                isPaused: paused
            )
        }
        let timeText = ScheduledTaskSchedule.timeString(hour: time.hour, minute: time.minute)
        let fire: Date?
        switch task.frequency {
        case .daily, .weekly:
            fire = ScheduledTaskSchedule.nextFireDate(for: task, after: now)
        case .once:
            guard let raw = task.date?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return ScheduledTaskNextFire(
                    state: .missingDate,
                    fireDate: nil,
                    dayText: "",
                    timeText: timeText,
                    relativeText: nil,
                    isPaused: paused
                )
            }
            guard let day = ScheduledTaskSchedule.parseDate(raw, calendar: calendar) else {
                return ScheduledTaskNextFire(
                    state: .invalid,
                    fireDate: nil,
                    dayText: "",
                    timeText: timeText,
                    relativeText: nil,
                    isPaused: paused
                )
            }
            var comps = DateComponents()
            comps.year = day.year
            comps.month = day.month
            comps.day = day.day
            comps.hour = time.hour
            comps.minute = time.minute
            comps.second = 0
            fire = calendar.date(from: comps)
        }
        guard let fire else {
            return ScheduledTaskNextFire(
                state: .invalid,
                fireDate: nil,
                dayText: "",
                timeText: timeText,
                relativeText: nil,
                isPaused: paused
            )
        }
        let fireComps = calendar.dateComponents([.year, .month, .day], from: fire)
        let nowYear = calendar.component(.year, from: now)
        let md = String(format: "%02d-%02d", fireComps.month ?? 0, fireComps.day ?? 0)
        let weekday = calendar.component(.weekday, from: fire)
        if fire <= now {
            let full = fireComps.year != nowYear
                ? "\(fireComps.year ?? 0)-\(md) \(timeText)"
                : "\(md) \(timeText)"
            return ScheduledTaskNextFire(
                state: .past,
                fireDate: fire,
                dayText: full,
                timeText: "",
                relativeText: nil,
                isPaused: paused
            )
        }
        let dateStr = fireComps.year != nowYear
            ? "\(fireComps.year ?? 0)-\(md) \(weekdayTitle(weekday))"
            : "\(md) \(weekdayTitle(weekday))"
        let fireDay = calendar.startOfDay(for: fire)
        let today = calendar.startOfDay(for: now)
        let dayDiff = calendar.dateComponents([.day], from: today, to: fireDay).day ?? 0
        let dayTag: String?
        switch dayDiff {
        case 0: dayTag = String(localized: "Today", bundle: .ygbxResources)
        case 1: dayTag = String(localized: "Tomorrow", bundle: .ygbxResources)
        case 2: dayTag = String(localized: "Day after tomorrow", bundle: .ygbxResources)
        default: dayTag = nil
        }
        let dayText: String
        if let dayTag {
            dayText = String.localizedStringWithFormat(
                String(localized: "%@ (%@)", bundle: .ygbxResources),
                dayTag,
                dateStr
            )
        } else {
            dayText = dateStr
        }
        let minutes = max(0, Int((fire.timeIntervalSince(now) / 60).rounded()))
        let relative: String
        if minutes <= 0 {
            relative = String(localized: "Fires soon", bundle: .ygbxResources)
        } else if minutes < 60 {
            relative = String.localizedStringWithFormat(
                String(localized: "%d min later", bundle: .ygbxResources),
                minutes
            )
        } else if minutes < 1440 {
            let hours = minutes / 60
            let mins = minutes % 60
            if mins > 0 {
                relative = String.localizedStringWithFormat(
                    String(localized: "About %d h %d min later", bundle: .ygbxResources),
                    hours,
                    mins
                )
            } else {
                relative = String.localizedStringWithFormat(
                    String(localized: "About %d h later", bundle: .ygbxResources),
                    hours
                )
            }
        } else {
            let days = minutes / 1440
            let hours = Int((Double(minutes % 1440) / 60).rounded()) % 24
            if hours > 0 {
                relative = String.localizedStringWithFormat(
                    String(localized: "About %d d %d h later", bundle: .ygbxResources),
                    days,
                    hours
                )
            } else {
                relative = String.localizedStringWithFormat(
                    String(localized: "About %d d later", bundle: .ygbxResources),
                    days
                )
            }
        }
        return ScheduledTaskNextFire(
            state: .scheduled,
            fireDate: fire,
            dayText: dayText,
            timeText: timeText,
            relativeText: relative,
            isPaused: paused
        )
    }

    /// 快捷 chip 的标题。
    static func quickChipTitle(_ delta: Int) -> String {
        switch delta {
        case 0: return String(localized: "Current time", bundle: .ygbxResources)
        case 60: return String(localized: "+1 hour", bundle: .ygbxResources)
        default:
            return String.localizedStringWithFormat(
                String(localized: "+%d min", bundle: .ygbxResources),
                delta
            )
        }
    }

    /// 套用快捷后的提示里用的标签。
    static func quickResultLabel(_ delta: Int) -> String {
        switch delta {
        case 0: return String(localized: "Current time", bundle: .ygbxResources)
        case 60: return String(localized: "1 hour later", bundle: .ygbxResources)
        default:
            return String.localizedStringWithFormat(
                String(localized: "%d minutes later", bundle: .ygbxResources),
                delta
            )
        }
    }

    /// 按规则时区求「现在 + delta 分钟」的日期与时间（快捷设置用）。
    static func quickTarget(for task: ScheduledTask, minutesFromNow delta: Int, now: Date = Date()) -> ScheduledTaskQuickTarget? {
        let calendar = ScheduledTaskSchedule.calendar(for: task.timeZoneID)
        guard let target = calendar.date(byAdding: .minute, value: max(0, delta), to: now) else {
            return nil
        }
        let dateString = ScheduledTaskSchedule.dateString(from: target, calendar: calendar)
        let comps = calendar.dateComponents([.hour, .minute], from: target)
        let timeString = ScheduledTaskSchedule.timeString(hour: comps.hour ?? 0, minute: comps.minute ?? 0)
        let dayDiff = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: target)
        ).day ?? 0
        let dayTag: String
        if dayDiff == 0 {
            dayTag = String(localized: "Today", bundle: .ygbxResources)
        } else if dayDiff == 1 {
            dayTag = String(localized: "Tomorrow", bundle: .ygbxResources)
        } else {
            let targetComps = calendar.dateComponents([.month, .day], from: target)
            dayTag = String(format: "%02d-%02d", targetComps.month ?? 0, targetComps.day ?? 0)
        }
        return ScheduledTaskQuickTarget(dateString: dateString, timeString: timeString, dayTag: dayTag)
    }

    // MARK: Next-fire model types (see bottom)


    // MARK: Time formatting

    /// 行渲染会反复取时间文案（每次 body 求值、每条记录一列），
    /// `DateFormatter` 构造很贵，按 (格式, 时区) 缓存复用；整个类型在
    /// `@MainActor` 上，单线程访问缓存。
    private static var formatterCache: [String: DateFormatter] = [:]

    private static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let key = "\(format)|\(timeZone.identifier)"
        if let cached = formatterCache[key] { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.timeZone = timeZone
        formatterCache[key] = formatter
        return formatter
    }

    /// 规则触发时刻（规则时区）的 `HH:mm`。
    static func timeLabel(_ date: Date, timeZoneID: String) -> String {
        let zone = ScheduledTaskSchedule.timeZone(for: timeZoneID)
        return formatter("HH:mm", timeZone: zone).string(from: date)
    }

    /// `MM-dd HH:mm`（规则时区）；`today` 为 true 时用「今天 HH:mm」。
    static func dayTimeLabel(_ date: Date, timeZoneID: String, now: Date = Date()) -> String {
        let zone = ScheduledTaskSchedule.timeZone(for: timeZoneID)
        let calendar = ScheduledTaskSchedule.calendar(for: timeZoneID)
        let time = formatter("HH:mm", timeZone: zone).string(from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            return String.localizedStringWithFormat(
                String(localized: "Today %@", bundle: .ygbxResources),
                time
            )
        }
        return formatter("MM-dd HH:mm", timeZone: zone).string(from: date)
    }

    /// 历史/告警行的时间列：固定在规则时区显示 `MM-dd HH:mm`。
    static func stampLabel(_ date: Date, timeZoneID: String) -> String {
        let zone = ScheduledTaskSchedule.timeZone(for: timeZoneID)
        return formatter("MM-dd HH:mm", timeZone: zone).string(from: date)
    }

    /// 记录详情里的完整时间：`yyyy-MM-dd HH:mm:ss`（规则时区）。
    static func fullStampLabel(_ date: Date, timeZoneID: String) -> String {
        let zone = ScheduledTaskSchedule.timeZone(for: timeZoneID)
        return formatter("yyyy-MM-dd HH:mm:ss", timeZone: zone).string(from: date)
    }

    /// 胶囊/即将执行里的最近触发时间：当天只显示 `HH:mm`，跨天带日期。
    static func nextFireLabel(_ date: Date, timeZoneID: String, now: Date = Date()) -> String {
        let calendar = ScheduledTaskSchedule.calendar(for: timeZoneID)
        if calendar.isDate(date, inSameDayAs: now) {
            return timeLabel(date, timeZoneID: timeZoneID)
        }
        return stampLabel(date, timeZoneID: timeZoneID)
    }

    // MARK: Options

    /// 正在运行的应用里可选作注入目标的会话。顺序：窗口顺序 → workspace →
    /// pane → tab，按 id 去重。
    static func taskOptions(from stores: [WorkspaceStore]) -> [ScheduledTaskTargetOption] {
        var seen = Set<UUID>()
        var out: [ScheduledTaskTargetOption] = []
        for store in stores where !store.isTerminated {
            for workspace in store.workspaces {
                for pane in workspace.root.allPanes {
                    for session in pane.tabs where seen.insert(session.id).inserted {
                        let state: ScheduledTaskAgentState = switch AgentMonitor.state(of: session) {
                        case .running: .running
                        case .attention: .attention
                        case .failed: .failed
                        case .idle: .idle
                        }
                        out.append(ScheduledTaskTargetOption(
                            id: session.id,
                            title: session.title,
                            workspaceTitle: workspace.title,
                            cwd: workspace.diskPath.path,
                            state: state
                        ))
                    }
                }
            }
        }
        return out
    }

    /// 文件夹目标的 Agent 模板候选（非 shell）。
    static func agentOptions() -> [AgentTemplate] {
        let roster = ScheduledTaskScheduler.productionTemplates().filter { !$0.isShell }
        return roster.isEmpty ? ScheduledTaskScheduler.productionTemplates() : roster
    }

    /// 文件夹列表面板用：当前所有打开的项目目录，加上规则里出现过的目录。
    static func folderCandidates(ruleTasks: [ScheduledTask], stores: [WorkspaceStore]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        func append(_ raw: String) {
            let path = ScheduledTaskPaths.standardized(raw)
            guard !path.isEmpty, seen.insert(path).inserted else { return }
            out.append(path)
        }
        for store in stores where !store.isTerminated {
            for workspace in store.workspaces where workspace.sshRemoteHost == nil {
                append(workspace.diskPath.path)
            }
        }
        for task in ruleTasks where task.target == .folder {
            append(task.folder)
        }
        return out
    }
}

// MARK: - Run presentation models

/// 执行记录窗口的选中/切换规则（纯逻辑，便于测试）。
enum ScheduledTaskRunBrowser {
    /// 保持当前选中；不在列表里（或从未选中）时回退到第一条。
    static func selection(keeping current: UUID?, in entries: [ScheduledTaskRunEntry]) -> UUID? {
        if let current, entries.contains(where: { $0.id == current }) {
            return current
        }
        return entries.first?.id
    }

    /// 列表中的上一条（delta = -1）/ 下一条（delta = +1）；已到头或当前项
    /// 不在列表里时返回 nil。
    static func step(from current: UUID?, in entries: [ScheduledTaskRunEntry], delta: Int) -> UUID? {
        guard delta != 0,
              let current,
              let index = entries.firstIndex(where: { $0.id == current })
        else { return nil }
        let target = index + (delta > 0 ? 1 : -1)
        guard entries.indices.contains(target) else { return nil }
        return entries[target].id
    }

    /// 1 基位置（如 `3 / 12`）；当前项不在列表里时返回 nil。
    static func position(of id: UUID?, in entries: [ScheduledTaskRunEntry]) -> (index: Int, total: Int)? {
        guard let id, let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return (index + 1, entries.count)
    }
}


/// 记录概览：已执行（提交/仅填入）/ 未执行 / 失败 / 试运行。
struct ScheduledTaskRunStats: Equatable, Sendable {
    let executed: Int
    let skipped: Int
    let failed: Int
    let trial: Int

    var total: Int { executed + skipped + failed + trial }

    init(history: [ScheduledTaskRun]) {
        var executed = 0
        var skipped = 0
        var failed = 0
        var trial = 0
        for run in history {
            switch run.outcome {
            case .delivered, .submitted: executed += 1
            case .skipped: skipped += 1
            case .failed: failed += 1
            case .trial: trial += 1
            }
        }
        self.executed = executed
        self.skipped = skipped
        self.failed = failed
        self.trial = trial
    }
}

/// 一条跨规则的执行记录（抽屉与面板「最近执行」共用）。
struct ScheduledTaskRunEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let taskId: UUID
    let taskName: String
    let timeZoneID: String
    let run: ScheduledTaskRun
}

enum ScheduledTaskRunFilter: String, CaseIterable, Equatable, Sendable {
    case all
    case executed
    case skipped
    case failed
    case trial

    func matches(_ outcome: ScheduledTaskRunOutcome) -> Bool {
        switch self {
        case .all: return true
        case .executed: return outcome == .delivered || outcome == .submitted
        case .skipped: return outcome == .skipped
        case .failed: return outcome == .failed
        case .trial: return outcome == .trial
        }
    }

    func count(in entries: [ScheduledTaskRunEntry]) -> Int {
        entries.filter { matches($0.run.outcome) }.count
    }

    static func filter(_ entries: [ScheduledTaskRunEntry], by filter: ScheduledTaskRunFilter) -> [ScheduledTaskRunEntry] {
        guard filter != .all else { return entries }
        return entries.filter { filter.matches($0.run.outcome) }
    }
}

struct ScheduledTaskRunDayGroup: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let entries: [ScheduledTaskRunEntry]
}

/// 「下次触发」摘要。
struct ScheduledTaskNextFire: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case scheduled
        case past
        case missingDate
        case invalid
    }

    let state: State
    let fireDate: Date?
    /// 例：「明天（12-29 周二）」或「12-29 周二」；`past` 时为过去的「MM-dd HH:mm」。
    let dayText: String
    let timeText: String
    let relativeText: String?
    let isPaused: Bool
}

struct ScheduledTaskQuickTarget: Equatable, Sendable {
    let dateString: String
    let timeString: String
    let dayTag: String
}

// MARK: - Calendar grid

struct ScheduledTaskCalendarCell: Equatable, Sendable {
    let dateString: String
    let day: Int
    let inMonth: Bool
    let isToday: Bool
    let isPast: Bool
    let isSelected: Bool
}

struct ScheduledTaskCalendarMonth: Equatable, Sendable {
    let year: Int
    let month: Int
    let title: String
    let cells: [ScheduledTaskCalendarCell]
}

enum ScheduledTaskCalendar {
    /// 月历的起始月：选中日期所在月，否则规则时区的「今天」所在月。
    static func monthContaining(dateString: String?, timeZoneID: String, now: Date = Date(), calendar: Calendar? = nil) -> (year: Int, month: Int) {
        let cal = calendar ?? ScheduledTaskSchedule.calendar(for: timeZoneID)
        if let raw = dateString?.trimmingCharacters(in: .whitespacesAndNewlines),
           let day = ScheduledTaskSchedule.parseDate(raw, calendar: cal),
           let year = day.year, let month = day.month {
            return (year, month)
        }
        return (cal.component(.year, from: now), cal.component(.month, from: now))
    }

    /// 周一起始的月历网格（含前后补位日期），过去日期标记为不可选。
    static func month(
        year: Int,
        month: Int,
        timeZoneID: String,
        now: Date = Date(),
        selected: String?,
        calendar: Calendar? = nil
    ) -> ScheduledTaskCalendarMonth {
        let cal = calendar ?? ScheduledTaskSchedule.calendar(for: timeZoneID)
        let title = monthTitle(year: year, month: month, calendar: cal)
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        comps.hour = 12
        guard let firstDate = cal.date(from: comps) else {
            return ScheduledTaskCalendarMonth(year: year, month: month, title: title, cells: [])
        }
        let firstWeekday = cal.component(.weekday, from: firstDate)
        // Foundation weekday 1=周日 … 7=周六；周一起始的列偏移。
        let offset = (firstWeekday + 5) % 7
        let range = cal.range(of: .day, in: .month, for: firstDate) ?? 1..<29
        let rows = Int(ceil(Double(offset + range.count) / 7.0))
        let todayString = ScheduledTaskSchedule.dateString(from: now, calendar: cal)
        var cells: [ScheduledTaskCalendarCell] = []
        cells.reserveCapacity(rows * 7)
        for index in 0..<(rows * 7) {
            let delta = index - offset
            guard let date = cal.date(byAdding: .day, value: delta, to: firstDate) else { continue }
            let parts = cal.dateComponents([.year, .month, .day], from: date)
            let dateString = String(
                format: "%04d-%02d-%02d",
                parts.year ?? 0,
                parts.month ?? 0,
                parts.day ?? 0
            )
            cells.append(ScheduledTaskCalendarCell(
                dateString: dateString,
                day: parts.day ?? 0,
                inMonth: parts.month == month && parts.year == year,
                isToday: dateString == todayString,
                isPast: dateString < todayString,
                isSelected: dateString == selected
            ))
        }
        return ScheduledTaskCalendarMonth(year: year, month: month, title: title, cells: cells)
    }

    private static func monthTitle(year: Int, month: Int, calendar: Calendar) -> String {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        comps.hour = 12
        guard let date = calendar.date(from: comps) else {
            return String(format: "%04d-%02d", year, month)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("yMMMM")
        return formatter.string(from: date)
    }

    /// 周一起始的星期表头（与网格列对齐）。
    @MainActor
    static var weekdayHeaders: [String] {
        [ScheduledTaskDisplay.weekdayShortTitles[1],
         ScheduledTaskDisplay.weekdayShortTitles[2],
         ScheduledTaskDisplay.weekdayShortTitles[3],
         ScheduledTaskDisplay.weekdayShortTitles[4],
         ScheduledTaskDisplay.weekdayShortTitles[5],
         ScheduledTaskDisplay.weekdayShortTitles[6],
         ScheduledTaskDisplay.weekdayShortTitles[0]]
    }
}

// MARK: - Pill flash

/// 手动执行 / 重试成功后胶囊短暂变绿显示「已提交 / 已填入」。
@MainActor
@Observable
final class ScheduledTaskPillFlash {
    static let shared = ScheduledTaskPillFlash()

    private(set) var outcome: ScheduledTaskRunOutcome?
    private var token = 0

    func flash(_ outcome: ScheduledTaskRunOutcome, seconds: TimeInterval = 2.6) {
        guard outcome == .delivered || outcome == .submitted else { return }
        token += 1
        let current = token
        self.outcome = outcome
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.token == current else { return }
            self.outcome = nil
        }
    }

    func clear() {
        token += 1
        outcome = nil
    }
}
