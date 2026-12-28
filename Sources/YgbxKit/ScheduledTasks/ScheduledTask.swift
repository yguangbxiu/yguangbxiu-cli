import Foundation

/// 定时任务（错峰执行）的数据模型。
///
/// 一条规则回答四件事：何时触发（`frequency` / `time` / `timeZoneID`）、
/// 执行到哪里（`target`：指定文件夹新建任务，或注入已有任务）、发什么
/// （`content`，支持 `{{变量}}` 与 `{{enter}}` 等按键），以及怎么执行
/// （`submit` 默认只填不跑，自动提交需显式 `confirmed` 授权）。
///
/// 所有字段都有解码默认值：手改 `scheduled-tasks.json` 是受支持的逃生
/// 通道，缺一个键不该把整份文件丢掉（与 `SavedCommand` 同一原则）。
enum ScheduledTaskFrequency: String, Codable, CaseIterable, Sendable {
    case daily
    case weekly
    case once
}

enum ScheduledTaskTargetKind: String, Codable, CaseIterable, Sendable {
    /// 在指定目录新建任务（新标签页），默认 Shell。
    case folder
    /// 注入到已有任务会话（智能体输入框或 shell 输入行）。
    case task
}

enum ScheduledTaskLaunch: String, Codable, CaseIterable, Sendable {
    case shell
    case agent
}

/// 「就绪策略」：目标忙时怎么办。
enum ScheduledTaskGate: String, Codable, CaseIterable, Sendable {
    /// 仅当任务空闲；最多等 10 分钟。
    case idle
    /// 立即尝试；忙则跳过本次并通知。
    case any
}

enum ScheduledTaskRunOutcome: String, Codable, Sendable {
    /// 已填入输入行（未按回车）。
    case delivered
    /// 已提交（模拟回车）。
    case submitted
    /// 试运行：只填不跑。
    case trial
    /// 未执行 / 已跳过（目标忙、等待超时等）。
    case skipped
    /// 执行失败（目标丢失、注入被拒绝等）。
    case failed
}

enum ScheduledTaskAlertKind: String, Codable, Sendable {
    case failed
    case missed
}

/// 一次执行是怎么被触发的：到点（应用内轮询 / launchd）、手动「立即执行一次」、
/// 面板「重试」，还是编辑器里的试运行。
enum ScheduledTaskRunTrigger: String, Codable, CaseIterable, Sendable {
    case schedule
    case manual
    case retry
    case trial
}

/// 一条执行历史。`message` 是执行时按当时的界面语言写下的可读结论。
struct ScheduledTaskRun: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var at: Date
    var outcome: ScheduledTaskRunOutcome
    var message: String
    var trigger: ScheduledTaskRunTrigger

    init(
        id: UUID = UUID(),
        at: Date = Date(),
        outcome: ScheduledTaskRunOutcome,
        message: String,
        trigger: ScheduledTaskRunTrigger = .schedule
    ) {
        self.id = id
        self.at = at
        self.outcome = outcome
        self.message = message
        self.trigger = trigger
    }

    private enum CodingKeys: String, CodingKey {
        case id, at, outcome, message, trigger
    }

    /// 旧文件没有 `trigger`：按定时触发补上，不丢历史。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        at = try container.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        outcome = try container.decodeIfPresent(ScheduledTaskRunOutcome.self, forKey: .outcome) ?? .delivered
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        trigger = try container.decodeIfPresent(ScheduledTaskRunTrigger.self, forKey: .trigger) ?? .schedule
    }
}

/// 待处理异常：执行失败或未执行。由最近一次异常执行写入，下一次成功执行
/// 或用户「忽略本次」时清除。
struct ScheduledTaskAlert: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var ruleId: UUID
    var kind: ScheduledTaskAlertKind
    var time: Date
    var reason: String

    init(
        id: UUID = UUID(),
        ruleId: UUID,
        kind: ScheduledTaskAlertKind,
        time: Date = Date(),
        reason: String
    ) {
        self.id = id
        self.ruleId = ruleId
        self.kind = kind
        self.time = time
        self.reason = reason
    }
}

struct ScheduledTask: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var enabled: Bool
    var frequency: ScheduledTaskFrequency
    /// `HH:mm`，24 小时制，按 `timeZoneID` 解释。
    var time: String
    /// 每周触发：Foundation `Calendar` 的 weekday（1 = 周日 … 7 = 周六）。
    var weekday: Int?
    /// 仅一次触发：`yyyy-MM-dd`（按 `timeZoneID` 的本地日期）。
    var date: String?
    var timeZoneID: String
    var target: ScheduledTaskTargetKind
    /// 文件夹目标：`~/...` 或绝对路径（可为空字符串表示未填）。
    var folder: String
    var launch: ScheduledTaskLaunch
    /// `launch == .agent` 时的模板 id。
    var agentId: String?
    /// 已有任务目标：会话 UUID 字符串。
    var taskId: String
    var content: String
    /// 是否模拟回车自动提交（无人值守）。默认只填不跑。
    var submit: Bool
    /// 自动提交的显式授权确认。
    var confirmed: Bool
    var gate: ScheduledTaskGate
    /// 唤醒 Mac（launchd 排程标记）。
    var wake: Bool
    /// 执行结果通知。
    var notify: Bool
    var history: [ScheduledTaskRun]
    var createdAt: Date
    var updatedAt: Date

    static let defaultContentHint = ""

    init(
        id: UUID = UUID(),
        name: String = "",
        enabled: Bool = false,
        frequency: ScheduledTaskFrequency = .daily,
        time: String = "01:00",
        weekday: Int? = nil,
        date: String? = nil,
        timeZoneID: String = TimeZone.current.identifier,
        target: ScheduledTaskTargetKind = .folder,
        folder: String = "",
        launch: ScheduledTaskLaunch = .shell,
        agentId: String? = nil,
        taskId: String = "",
        content: String = "",
        submit: Bool = false,
        confirmed: Bool = false,
        gate: ScheduledTaskGate = .idle,
        wake: Bool = true,
        notify: Bool = true,
        history: [ScheduledTaskRun] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.frequency = frequency
        self.time = time
        self.weekday = weekday
        self.date = date
        self.timeZoneID = timeZoneID
        self.target = target
        self.folder = folder
        self.launch = launch
        self.agentId = agentId
        self.taskId = taskId
        self.content = content
        self.submit = submit
        self.confirmed = confirmed
        self.gate = gate
        self.wake = wake
        self.notify = notify
        self.history = history
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 列表/弹出面板显示的名字：空名回退到「未命名规则」由调用方本地化，
    /// 这里只给出裁剪后的用户输入。
    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var historyLimit: Int { 20 }

    /// 最近一次正式执行（排除试运行）。
    var lastRun: ScheduledTaskRun? {
        history.first { $0.outcome != .trial }
    }

    /// 最近一次试运行。
    var lastTrialRun: ScheduledTaskRun? {
        history.first { $0.outcome == .trial }
    }

    /// 一次性规则是否已经完成：计划时刻已过（不再有下一次触发）且最近一次
    /// 正式执行成功（填入或提交）。侧栏文件夹徽标据此不再显示已用完的一次性
    /// 规则；失败/跳过（带告警）或手动提前执行（计划时刻未到）都不算完成。
    func isFinishedOnce(now: Date = Date()) -> Bool {
        guard frequency == .once, let last = lastRun else { return false }
        guard last.outcome == .delivered || last.outcome == .submitted else { return false }
        return ScheduledTaskSchedule.nextFireDate(for: self, after: now) == nil
    }

    /// 从一条历史记录发起「编辑」时生成的新规则副本：全新 id、空历史、
    /// 默认暂停、自动提交需重新确认；原规则及其历史完全不变。
    func copiedAsNewRule(now: Date = Date()) -> ScheduledTask {
        var copy = self
        copy.id = UUID()
        copy.history = []
        copy.enabled = false
        copy.createdAt = now
        copy.updatedAt = now
        if copy.submit { copy.confirmed = false }
        if copy.frequency == .once, ScheduledTaskSchedule.nextFireDate(for: copy, after: now) == nil {
            copy.date = nil
        }
        let base = trimmedName
        if !base.isEmpty {
            copy.name = String.localizedStringWithFormat(
                String(localized: "%@ (copy)", bundle: .ygbxResources),
                base
            )
        }
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, frequency, time, weekday, date, timeZoneID
        case target, folder, launch, agentId, taskId, content
        case submit, confirmed, gate, wake, notify, history
        case createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        frequency = try container.decodeIfPresent(ScheduledTaskFrequency.self, forKey: .frequency) ?? .daily
        time = try container.decodeIfPresent(String.self, forKey: .time) ?? "01:00"
        weekday = try container.decodeIfPresent(Int.self, forKey: .weekday)
        date = try container.decodeIfPresent(String.self, forKey: .date)
        timeZoneID = try container.decodeIfPresent(String.self, forKey: .timeZoneID)
            ?? TimeZone.current.identifier
        target = try container.decodeIfPresent(ScheduledTaskTargetKind.self, forKey: .target) ?? .folder
        folder = try container.decodeIfPresent(String.self, forKey: .folder) ?? ""
        launch = try container.decodeIfPresent(ScheduledTaskLaunch.self, forKey: .launch) ?? .shell
        agentId = try container.decodeIfPresent(String.self, forKey: .agentId)
        taskId = try container.decodeIfPresent(String.self, forKey: .taskId) ?? ""
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        submit = try container.decodeIfPresent(Bool.self, forKey: .submit) ?? false
        confirmed = try container.decodeIfPresent(Bool.self, forKey: .confirmed) ?? false
        gate = try container.decodeIfPresent(ScheduledTaskGate.self, forKey: .gate) ?? .idle
        wake = try container.decodeIfPresent(Bool.self, forKey: .wake) ?? true
        notify = try container.decodeIfPresent(Bool.self, forKey: .notify) ?? true
        history = try container.decodeIfPresent([ScheduledTaskRun].self, forKey: .history) ?? []
        let now = Date()
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

/// 侧栏文件夹右键菜单里的一行规则摘要（只带展示所需字段，避免视图碰存储）。
struct ScheduledTaskMenuSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let time: String
    let name: String
}

/// 统一的路径处理：`~` 展开、标准化、去掉尾部斜杠，便于比较不同写法的
/// 同一个文件夹（`~/Work/x` 与 `/Users/me/Work/x/`）。
enum ScheduledTaskPaths {
    static func standardized(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let path = url.path
        if path.count > 1, path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }

    static func same(_ lhs: String, _ rhs: String) -> Bool {
        let a = standardized(lhs)
        let b = standardized(rhs)
        return !a.isEmpty && a == b
    }

    /// 显示用：把家目录缩成 `~`。
    static func abbreviated(_ raw: String) -> String {
        (raw as NSString).abbreviatingWithTildeInPath
    }
}

/// 文件夹 ↔ 规则归属：菜单与筛选共用同一判定。
enum ScheduledTaskFolderIndex {
    /// 属于该文件夹的规则：文件夹目标路径一致；或已有任务目标指向该文件夹
    /// 里的某个会话（`sessionIds` 由调用方从 workspace 的任务树收集）。
    static func rules(
        _ tasks: [ScheduledTask],
        folderPath: String,
        sessionIds: Set<UUID>
    ) -> [ScheduledTask] {
        let targetPath = ScheduledTaskPaths.standardized(folderPath)
        guard !targetPath.isEmpty else { return [] }
        return tasks.filter { task in
            switch task.target {
            case .folder:
                return ScheduledTaskPaths.standardized(task.folder) == targetPath
            case .task:
                guard let id = UUID(uuidString: task.taskId) else { return false }
                return sessionIds.contains(id)
            }
        }
    }
}
