import Foundation

/// 把一条启用中的规则翻译成 LaunchAgent plist（`~/Library/LaunchAgents/
/// com.yguangbxiu.cli.schedule.<uuid>.plist`），由系统 launchd 在计划时刻
/// 调起 `ygbx-cli scheduled-run --id <uuid>`；应用只负责把内容安全送入
/// 指定终端或智能体输入框。
///
/// 纯字典/数据构建，测试可以完全不碰真实 launchd。
enum ScheduledTaskLaunchAgent {
    static let labelPrefix = "com.yguangbxiu.cli.schedule."

    static func label(for id: UUID) -> String {
        labelPrefix + id.uuidString.lowercased()
    }

    /// Foundation `Calendar` 的 weekday 是 1=周日…7=周六；launchd 的
    /// `Weekday` 是 0/7=周日、1=周一…6=周六，必须换算。
    static func launchdWeekday(foundationWeekday: Int) -> Int {
        ((foundationWeekday % 7) + 6) % 7
    }

    /// `StartCalendarInterval` 的字典形态；时间/日期/星期无效时返回 nil。
    static func startCalendarInterval(for task: ScheduledTask) -> [String: Int]? {
        guard let time = ScheduledTaskSchedule.parseTime(task.time) else { return nil }
        var calendar: [String: Int] = [
            "Hour": time.hour,
            "Minute": time.minute,
        ]
        switch task.frequency {
        case .daily:
            return calendar
        case .weekly:
            guard let weekday = task.weekday, (1...7).contains(weekday) else { return nil }
            calendar["Weekday"] = launchdWeekday(foundationWeekday: weekday)
            return calendar
        case .once:
            guard let raw = task.date,
                  let day = ScheduledTaskSchedule.parseDate(
                      raw,
                      calendar: ScheduledTaskSchedule.calendar(for: task.timeZoneID)
                  ),
                  let month = day.month, let dayOfMonth = day.day else { return nil }
            calendar["Month"] = month
            calendar["Day"] = dayOfMonth
            return calendar
        }
    }

    /// 生成 plist 字典。`logDirectory` 非 nil 时把 stdout/stderr 落到该目录
    /// 便于排查 launchd 拒绝运行的原因。
    static func plist(
        for task: ScheduledTask,
        cliPath: String,
        logDirectory: String? = nil
    ) -> [String: Any]? {
        guard let interval = startCalendarInterval(for: task) else { return nil }
        var dictionary: [String: Any] = [
            "Label": label(for: task.id),
            "ProgramArguments": [cliPath, "scheduled-run", "--id", task.id.uuidString],
            "StartCalendarInterval": interval,
            "RunAtLoad": false,
            "EnvironmentVariables": [
                "YGBX_SCHEDULE_WAKE": task.wake ? "1" : "0",
                "YGBX_SCHEDULE_RULE": task.id.uuidString,
            ],
        ]
        if let logDirectory {
            let logPath = (logDirectory as NSString).appendingPathComponent(
                "schedule-\(task.id.uuidString.prefix(8).lowercased()).log"
            )
            dictionary["StandardOutPath"] = logPath
            dictionary["StandardErrorPath"] = logPath
        }
        return dictionary
    }

    static func plistData(
        for task: ScheduledTask,
        cliPath: String,
        logDirectory: String? = nil,
        format: PropertyListSerialization.PropertyListFormat = .xml
    ) -> Data? {
        guard let plist = plist(for: task, cliPath: cliPath, logDirectory: logDirectory) else {
            return nil
        }
        return try? PropertyListSerialization.data(
            fromPropertyList: plist,
            format: format,
            options: 0
        )
    }
}

/// LaunchAgent 文件与 `launchctl` 的同步器。测试只验证上面的纯构建；
/// 这里的副作用（写文件、bootstrap）只在真实应用运行时发生。
///
/// 实际同步跑在专属串行队列上：`launchctl` 每次调用都要起子进程并
/// `waitUntilExit`，而 `sync` 在每次规则保存、以及应用启动时都会被调用，
/// 放在主线程会卡住界面与冷启动。串行队列保证连续两次同步按顺序落地。
@MainActor
final class ScheduledTaskLaunchAgentManager {
    static let shared = ScheduledTaskLaunchAgentManager()

    var launchAgentsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    var logDirectory: String? = YgbxShellIntegration.ygbxAppSupport("logs", isDirectory: true).path
    /// 可注入：默认用 Application Support 里镜像好的 `ygbx-cli`。
    var cliPathProvider: () -> String? = { YgbxShellIntegration.ygbxCLIBinaryPath }
    /// 可注入：`launchctl` 调用返回退出码（0 成功）。
    var runLaunchctl: @Sendable ([String]) -> Int32 = { args in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    /// Queue-confined state of the background sync.
    private final class SyncState: @unchecked Sendable {
        var loadedLabels: Set<String> = []
    }

    private let queue = DispatchQueue(label: "com.yguangbxiu.cli.scheduled-launch-agents")
    private let state = SyncState()

    func plistURL(for id: UUID) -> URL {
        launchAgentsDirectory.appendingPathComponent("\(ScheduledTaskLaunchAgent.label(for: id)).plist")
    }

    /// 把当前规则集合同步到 launchd：启用且排程合法的规则写 plist 并加载；
    /// 禁用/删除/失效的规则移除 plist 并卸载。返回值不等待同步完成。
    func sync(tasks: [ScheduledTask]) {
        guard let cliPath = cliPathProvider(),
              FileManager.default.isExecutableFile(atPath: cliPath) else { return }
        let directory = launchAgentsDirectory
        let logDirectory = self.logDirectory
        let runLaunchctl = self.runLaunchctl
        let state = self.state
        queue.async {
            Self.performSync(
                tasks: tasks,
                cliPath: cliPath,
                launchAgentsDirectory: directory,
                logDirectory: logDirectory,
                runLaunchctl: runLaunchctl,
                state: state
            )
        }
    }

    nonisolated private static func performSync(
        tasks: [ScheduledTask],
        cliPath: String,
        launchAgentsDirectory: URL,
        logDirectory: String?,
        runLaunchctl: @Sendable ([String]) -> Int32,
        state: SyncState
    ) {
        let domainTarget = "gui/\(getuid())"
        func bootout(_ label: String) {
            _ = runLaunchctl(["bootout", "\(domainTarget)/\(label)"])
        }

        let fileManager = FileManager.default
        var desired: [String: (id: UUID, task: ScheduledTask)] = [:]
        for task in tasks where task.enabled {
            guard ScheduledTaskLaunchAgent.startCalendarInterval(for: task) != nil else { continue }
            let label = ScheduledTaskLaunchAgent.label(for: task.id)
            desired[label] = (task.id, task)
        }

        // 清掉不再需要的旧 plist。
        let existing = (try? fileManager.contentsOfDirectory(
            at: launchAgentsDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        for url in existing where url.pathExtension == "plist" {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix(ScheduledTaskLaunchAgent.labelPrefix),
                  desired[name] == nil else { continue }
            bootout(name)
            state.loadedLabels.remove(name)
            try? fileManager.removeItem(at: url)
        }

        guard !desired.isEmpty else { return }
        try? fileManager.createDirectory(at: launchAgentsDirectory, withIntermediateDirectories: true)
        if let logDirectory {
            try? fileManager.createDirectory(atPath: logDirectory, withIntermediateDirectories: true)
        }

        for (label, entry) in desired {
            guard let data = ScheduledTaskLaunchAgent.plistData(
                for: entry.task,
                cliPath: cliPath,
                logDirectory: logDirectory
            ) else { continue }
            let url = launchAgentsDirectory
                .appendingPathComponent("\(ScheduledTaskLaunchAgent.label(for: entry.id)).plist")
            let existingData = try? Data(contentsOf: url)
            if existingData != data {
                try? data.write(to: url, options: .atomic)
                // 排程内容变了：先卸载旧作业再重新加载，否则 launchd 仍跑旧时间。
                if state.loadedLabels.contains(label) {
                    bootout(label)
                    state.loadedLabels.remove(label)
                }
            }
            guard !state.loadedLabels.contains(label) else { continue }
            // 应用重启后 launchd 里可能已加载同 label：bootout 失败被忽略，
            // bootstrap 失败（例如已加载）也当作幂等成功，不打断其它规则。
            _ = runLaunchctl(["bootout", "\(domainTarget)/\(label)"])
            if runLaunchctl(["bootstrap", domainTarget, url.path]) == 0 {
                state.loadedLabels.insert(label)
            }
        }
    }
}
