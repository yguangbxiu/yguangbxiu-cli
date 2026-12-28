import Foundation

/// 触发时间计算：纯函数，输入规则 + 一个时刻，输出下一次/区间内触发的时刻。
///
/// 全部按规则自己的时区计算（`timeZoneID`），跨 DST 走 Calendar 的
/// `nextDate(after:matching:)`（不存在的本地时间自动顺延到下一个有效时刻），
/// 因此「每天 01:00（Asia/Shanghai）」在夏令时地区不会算错。
enum ScheduledTaskSchedule {
    struct TimeOfDay: Equatable, Sendable {
        let hour: Int
        let minute: Int
    }

    static func timeZone(for identifier: String) -> TimeZone {
        TimeZone(identifier: identifier) ?? .current
    }

    static func calendar(for identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone(for: identifier)
        return calendar
    }

    /// 解析 `HH:mm`（24 小时制）。`24:00`、`9:5` 之类都拒绝。
    static func parseTime(_ raw: String) -> TimeOfDay? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].count == 1 || parts[0].count == 2,
              parts[1].count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]),
              (0...23).contains(hour),
              (0...59).contains(minute) else { return nil }
        return TimeOfDay(hour: hour, minute: minute)
    }

    static func timeString(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    /// 解析 `yyyy-MM-dd`。
    static func parseDate(_ raw: String, calendar: Calendar) -> DateComponents? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else { return nil }
        // 校验真实存在的日期（例如拒绝 2026-02-30）：用 Calendar 从 noon
        // 构造，避开 DST 跳变导致的不存在午夜。
        var check = DateComponents()
        check.year = year
        check.month = month
        check.day = day
        check.hour = 12
        guard let date = calendar.date(from: check) else { return nil }
        let got = calendar.dateComponents([.year, .month, .day], from: date)
        guard got.year == year, got.month == month, got.day == day else { return nil }
        return DateComponents(year: year, month: month, day: day)
    }

    static func dateString(from date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// 下一次触发时刻（严格晚于 `now`）。无有效时间/日期时返回 nil。
    static func nextFireDate(for task: ScheduledTask, after now: Date) -> Date? {
        guard let time = parseTime(task.time) else { return nil }
        let calendar = calendar(for: task.timeZoneID)
        switch task.frequency {
        case .daily:
            var components = DateComponents()
            components.hour = time.hour
            components.minute = time.minute
            components.second = 0
            return calendar.nextDate(
                after: now,
                matching: components,
                matchingPolicy: .nextTime,
                repeatedTimePolicy: .first,
                direction: .forward
            )
        case .weekly:
            guard let weekday = task.weekday, (1...7).contains(weekday) else { return nil }
            var components = DateComponents()
            components.weekday = weekday
            components.hour = time.hour
            components.minute = time.minute
            components.second = 0
            return calendar.nextDate(
                after: now,
                matching: components,
                matchingPolicy: .nextTime,
                repeatedTimePolicy: .first,
                direction: .forward
            )
        case .once:
            guard let rawDate = task.date,
                  let day = parseDate(rawDate, calendar: calendar) else { return nil }
            var components = DateComponents()
            components.year = day.year
            components.month = day.month
            components.day = day.day
            components.hour = time.hour
            components.minute = time.minute
            components.second = 0
            guard let fire = calendar.date(from: components), fire > now else { return nil }
            return fire
        }
    }

    /// `(start, end]` 内最近的一次触发（休眠跨多天只补最近一次，和
    /// launchd 对错过事件的合并语义一致）。
    static func dueOccurrence(for task: ScheduledTask, in interval: DateInterval) -> Date? {
        guard interval.end > interval.start else { return nil }
        var latest: Date?
        var cursor = interval.start
        var hops = 0
        while hops < 400 {
            guard let next = nextFireDate(for: task, after: cursor), next <= interval.end else { break }
            latest = next
            cursor = next
            hops += 1
        }
        return latest
    }

    /// CLI/launchd 回调到达时，回推它对应的那次计划触发时刻：取 `[now - lookback, now]`
    /// 内最近的一次。找不到（例如手动调用）返回 nil，由调用方决定是否执行。
    static func occurrence(
        around now: Date,
        for task: ScheduledTask,
        lookback: TimeInterval = 1800
    ) -> Date? {
        dueOccurrence(
            for: task,
            in: DateInterval(start: now.addingTimeInterval(-lookback), end: now)
        )
    }

    /// 同一次计划触发的去重键（按规则时区精确到分钟）。
    static func occurrenceKey(for task: ScheduledTask, at date: Date) -> String {
        let calendar = calendar(for: task.timeZoneID)
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%@@%04d%02d%02d-%02d%02d",
            task.id.uuidString,
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0
        )
    }

    /// 弹出面板/胶囊用：启用规则里最近的一次触发及其规则时区。
    static func nextFire(for tasks: [ScheduledTask], after now: Date) -> (task: ScheduledTask, date: Date)? {
        var best: (task: ScheduledTask, date: Date)?
        for task in tasks where task.enabled {
            guard let date = nextFireDate(for: task, after: now) else { continue }
            if let current = best {
                if date < current.date { best = (task, date) }
            } else {
                best = (task, date)
            }
        }
        return best
    }

    /// 按触发时间排序的启用规则（弹出面板「即将执行」用）。
    static func upcoming(tasks: [ScheduledTask], after now: Date, limit: Int = 3) -> [(task: ScheduledTask, date: Date)] {
        let pairs: [(task: ScheduledTask, date: Date)] = tasks.compactMap { task in
            guard task.enabled, let date = nextFireDate(for: task, after: now) else { return nil }
            return (task, date)
        }
        return Array(pairs.sorted { $0.date < $1.date }.prefix(limit))
    }

    /// 时区选择器候选项：常见三项 + 当前时区 + 规则已填时区，去重保序。
    static func timeZoneCandidates(current: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for id in ["Asia/Shanghai", "UTC", "America/Los_Angeles", TimeZone.current.identifier, current] {
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            out.append(id)
        }
        return out
    }
}

/// `{{date}}` / `{{time}}` / `{{datetime}}` / `{{rule}}` / `{{folder}}` / `{{task}}`
/// 这些内置变量在到点时按规则时区求出，再交给按键解析器；`{{enter}}` 等
/// 保留按键原样留下由投递层解释。其余 `{{name}}` 会被校验器判为未解析。
enum ScheduledTaskVariables {
    static let builtInNames = ["date", "time", "datetime", "rule", "folder", "task"]
    private static let pattern = try! NSRegularExpression(pattern: #"\{\{([A-Za-z0-9_]+)\}\}"#)

    static func values(for task: ScheduledTask, at date: Date) -> [String: String] {
        let calendar = ScheduledTaskSchedule.calendar(for: task.timeZoneID)
        var day = DateComponents()
        day.year = calendar.component(.year, from: date)
        day.month = calendar.component(.month, from: date)
        day.day = calendar.component(.day, from: date)
        let dateText = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        let timeText = String(
            format: "%02d:%02d",
            calendar.component(.hour, from: date),
            calendar.component(.minute, from: date)
        )
        return [
            "date": dateText,
            "time": timeText,
            "datetime": "\(dateText) \(timeText)",
            "rule": task.trimmedName,
            "folder": task.folder,
            "task": task.taskId,
        ]
    }

    static func resolve(_ text: String, task: ScheduledTask, at date: Date) -> String {
        let values = values(for: task, at: date)
        let source = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            guard match.numberOfRanges > 1 else { continue }
            let name = source.substring(with: match.range(at: 1))
            guard let value = values[name] else { continue }
            mutable.replaceCharacters(in: match.range, with: value)
        }
        return mutable as String
    }

    /// 内置变量替换后仍然残留的普通变量名（按键 token 除外）。
    static func unresolvedNames(in text: String, task: ScheduledTask, at date: Date) -> [String] {
        let resolved = resolve(text, task: task, at: date)
        return SavedCommandVariables.names(in: resolved)
    }
}

/// 保存前的校验：目标、时间、内容、按键计划、变量、自动提交授权与
/// `ShellCommandRisk` 高风险拦截都集中在这里，UI 与调度器共用同一判定。
enum ScheduledTaskValidationError: Error, Equatable, Sendable {
    case emptyName
    case invalidTime(String)
    case missingWeekday
    case invalidWeekday(Int)
    case missingDate
    case invalidDate(String)
    case invalidTimeZone(String)
    case emptyContent
    case multilineContent
    case contentTooLong
    case missingFolder
    case missingTask
    case missingAgent
    case unknownAgent(String)
    case submitRequiresConfirmation
    case riskyCommand(String)
    case invalidKeyPlan(String)
    case enterNotAllowedInFillOnly
    case unresolvedVariables([String])

    @MainActor
    var message: String {
        switch self {
        case .emptyName:
            return String(localized: "Rule name cannot be empty.", bundle: .ygbxResources)
        case .invalidTime(let raw):
            return String.localizedStringWithFormat(
                String(localized: "Time must be HH:mm (got %@).", bundle: .ygbxResources),
                raw
            )
        case .missingWeekday:
            return String(localized: "Pick a weekday for weekly schedules.", bundle: .ygbxResources)
        case .invalidWeekday(let day):
            return String.localizedStringWithFormat(
                String(localized: "Invalid weekday: %d", bundle: .ygbxResources),
                day
            )
        case .missingDate:
            return String(localized: "Pick a date for one-time schedules.", bundle: .ygbxResources)
        case .invalidDate(let raw):
            return String.localizedStringWithFormat(
                String(localized: "Date must be YYYY-MM-DD (got %@).", bundle: .ygbxResources),
                raw
            )
        case .invalidTimeZone(let id):
            return String.localizedStringWithFormat(
                String(localized: "Unknown time zone: %@", bundle: .ygbxResources),
                id
            )
        case .emptyContent:
            return String(localized: "Content cannot be empty.", bundle: .ygbxResources)
        case .multilineContent:
            return String(localized: "Keep content on one line — a newline would act as Return.", bundle: .ygbxResources)
        case .contentTooLong:
            return String(localized: "Content is too long (over 4096 bytes).", bundle: .ygbxResources)
        case .missingFolder:
            return String(localized: "Fill in a target folder.", bundle: .ygbxResources)
        case .missingTask:
            return String(localized: "Pick an existing task.", bundle: .ygbxResources)
        case .missingAgent:
            return String(localized: "Pick an agent template.", bundle: .ygbxResources)
        case .unknownAgent(let id):
            return String.localizedStringWithFormat(
                String(localized: "Unknown agent template: %@", bundle: .ygbxResources),
                id
            )
        case .submitRequiresConfirmation:
            return String(localized: "Confirm unattended auto-submit before saving.", bundle: .ygbxResources)
        case .riskyCommand(let reasonKey):
            let reason = String(localized: String.LocalizationValue(reasonKey), bundle: .ygbxResources)
            return String.localizedStringWithFormat(
                String(localized: "High-risk command needs manual confirmation before auto-submit: %@", bundle: .ygbxResources),
                reason
            )
        case .invalidKeyPlan(let message):
            return message
        case .enterNotAllowedInFillOnly:
            return String(localized: "{{enter}} can only be used with auto-submit.", bundle: .ygbxResources)
        case .unresolvedVariables(let names):
            return String.localizedStringWithFormat(
                String(localized: "Unresolved variables: %@", bundle: .ygbxResources),
                names.joined(separator: ", ")
            )
        }
    }
}

enum ScheduledTaskValidator {
    /// 返回全部问题（空数组 = 可保存/可执行）。`agentIDs` 非 nil 时校验
    /// `agentId` 是否属于当前模板花名册；调度器执行前也会再跑一遍。
    @MainActor
    static func validate(
        _ task: ScheduledTask,
        agentIDs: Set<String>? = nil,
        now: Date = Date()
    ) -> [ScheduledTaskValidationError] {
        var errors: [ScheduledTaskValidationError] = []

        if task.trimmedName.isEmpty {
            errors.append(.emptyName)
        }
        if ScheduledTaskSchedule.parseTime(task.time) == nil {
            errors.append(.invalidTime(task.time))
        }
        if TimeZone(identifier: task.timeZoneID) == nil {
            errors.append(.invalidTimeZone(task.timeZoneID))
        }
        switch task.frequency {
        case .daily:
            break
        case .weekly:
            if let weekday = task.weekday {
                if !(1...7).contains(weekday) {
                    errors.append(.invalidWeekday(weekday))
                }
            } else {
                errors.append(.missingWeekday)
            }
        case .once:
            if let raw = task.date?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                if ScheduledTaskSchedule.parseDate(raw, calendar: ScheduledTaskSchedule.calendar(for: task.timeZoneID)) == nil {
                    errors.append(.invalidDate(raw))
                }
            } else {
                errors.append(.missingDate)
            }
        }

        let content = task.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if content.isEmpty {
            errors.append(.emptyContent)
        } else if content.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            errors.append(.multilineContent)
        } else if content.utf8.count > 4096 {
            errors.append(.contentTooLong)
        } else {
            let resolved = ScheduledTaskVariables.resolve(content, task: task, at: now)
            switch SavedCommandPlan.parse(resolved) {
            case .failure(let error):
                errors.append(.invalidKeyPlan(error.message))
            case .success(let plan):
                if !task.submit, plan.submits {
                    errors.append(.enterNotAllowedInFillOnly)
                }
            }
            let unresolved = SavedCommandVariables.names(in: resolved)
            if !unresolved.isEmpty {
                errors.append(.unresolvedVariables(unresolved))
            }
            if task.submit {
                if !task.confirmed {
                    errors.append(.submitRequiresConfirmation)
                }
                if let finding = ShellCommandRisk.assess(resolved) {
                    errors.append(.riskyCommand(finding.reasonKey))
                }
            }
        }

        switch task.target {
        case .folder:
            if ScheduledTaskPaths.standardized(task.folder).isEmpty {
                errors.append(.missingFolder)
            }
            if task.launch == .agent {
                let id = (task.agentId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if id.isEmpty {
                    errors.append(.missingAgent)
                } else if let agentIDs, !agentIDs.contains(id) {
                    errors.append(.unknownAgent(id))
                }
            }
        case .task:
            if UUID(uuidString: task.taskId) == nil {
                errors.append(.missingTask)
            }
        }
        return errors
    }
}

/// 「等效命令预览」：与原型一致的 `ygbx-cli` 调用示意。
enum ScheduledTaskPreview {
    static func lines(for task: ScheduledTask) -> [String] {
        let verb: String
        let target: String
        if task.target == .task {
            verb = "send"
            let tab = task.taskId.isEmpty ? "<uuid>" : task.taskId
            target = "--tab \(tab)"
        } else {
            verb = "open"
            let folder = task.folder.isEmpty ? "<dir>" : task.folder
            let launch: String
            if task.launch == .shell {
                launch = "-e \"<cmd>\""
            } else {
                let agent = (task.agentId?.isEmpty == false) ? task.agentId! : "<template>"
                launch = "--agent \(agent)"
            }
            target = "--cwd \(folder) \(launch)"
        }
        let trimmed = task.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = trimmed.count > 46 ? String(trimmed.prefix(46)) + "…" : trimmed
        let submitSuffix = task.submit
            ? "--submit"
            : String(localized: "# fill only, no Return", bundle: .ygbxResources)
        let wake = task.wake ? "yes" : "no"
        let launchd = "# launchd: StartCalendarInterval \(task.frequency.rawValue) \(task.time) (\(task.timeZoneID)) · wake=\(wake)"
        return [
            "$ ygbx-cli \(verb) \(target)",
            "  --text \"\(snippet)\" \(submitSuffix)",
            "  \(launchd)",
        ]
    }
}
