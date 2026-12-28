import Foundation
import Observation

/// 定时任务存储：规则、待处理异常（失败 / 未执行）与已触发去重账本，
/// 独立持久化到 Application Support 的 `scheduled-tasks.json`。
///
/// 与 `SavedCommandStore` 同一套纪律：0600 原子写、损坏文件备份后重来、
/// 容量上限、单独文件（不与 `state.json` 混写）。`onChange` 是给调度器
/// 同步 launchd plist 的通知缝，测试里用隔离实例不会触发真实副作用。
@MainActor
@Observable
final class ScheduledTaskStore {
    static let shared = ScheduledTaskStore()

    static let cap = 200
    static let historyLimit = 20
    static let alertLimit = 100
    static let firedLimit = 500

    private(set) var tasks: [ScheduledTask] = []
    private(set) var alerts: [ScheduledTaskAlert] = []
    /// 已触发过的 occurrenceKey → 发生时间，用于在应用内定时器与 launchd
    /// 回调同时到达时只执行一次。
    private(set) var firedOccurrences: [String: Date] = [:]

    /// 规则或告警发生变化后的回调（调度器挂在这里同步 launchd）。
    @ObservationIgnored var onChange: (() -> Void)?

    private let fileURL: URL
    private let fileManager: FileManager

    static var defaultFileURL: URL {
        YgbxShellIntegration.ygbxAppSupport("scheduled-tasks.json", isDirectory: false)
    }

    init(fileURL: URL = ScheduledTaskStore.defaultFileURL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        load()
    }

    // MARK: - Queries

    func task(id: UUID) -> ScheduledTask? {
        tasks.first { $0.id == id }
    }

    /// 某条规则当前待处理的异常（同一条规则只保留最新一条）。
    func alert(for ruleId: UUID) -> ScheduledTaskAlert? {
        alerts.first { $0.ruleId == ruleId }
    }

    var failedAlertCount: Int {
        alerts.filter { $0.kind == .failed }.count
    }

    var missedAlertCount: Int {
        alerts.filter { $0.kind == .missed }.count
    }

    var pendingAlertCount: Int { alerts.count }

    func hasFired(occurrenceKey: String) -> Bool {
        firedOccurrences[occurrenceKey] != nil
    }

    func tasks(forFolder path: String, sessionIds: Set<UUID>) -> [ScheduledTask] {
        ScheduledTaskFolderIndex.rules(tasks, folderPath: path, sessionIds: sessionIds)
    }

    // MARK: - Rule mutations

    /// 返回 nil 表示已到上限（调用方负责提示）。
    @discardableResult
    func add(_ task: ScheduledTask) -> ScheduledTask? {
        guard tasks.count < Self.cap else { return nil }
        var next = task
        if next.createdAt > next.updatedAt { next.updatedAt = next.createdAt }
        tasks.insert(next, at: 0)
        persist()
        onChange?()
        return next
    }

    func update(_ task: ScheduledTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        var next = task
        // 历史记录只由 `recordRun` 追加，保存规则永远不会改写已有历史。
        next.history = Array(tasks[index].history.prefix(Self.historyLimit))
        next.updatedAt = Date()
        tasks[index] = next
        persist()
        onChange?()
    }

    func remove(id: UUID) {
        guard tasks.contains(where: { $0.id == id }) else { return }
        tasks.removeAll { $0.id == id }
        alerts.removeAll { $0.ruleId == id }
        persist()
        onChange?()
    }

    // MARK: - Execution records

    /// 记一条执行历史；`clearsAlerts` 为 true 时该规则之前的告警被移除，
    /// 若 `alertKind` 非 nil 则替换为这一条（试运行只写历史、不动告警）。
    func recordRun(
        taskId: UUID,
        outcome: ScheduledTaskRunOutcome,
        message: String,
        at date: Date = Date(),
        trigger: ScheduledTaskRunTrigger = .schedule,
        alertKind: ScheduledTaskAlertKind? = nil,
        alertReason: String? = nil,
        clearsAlerts: Bool = true
    ) {
        guard let index = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        let run = ScheduledTaskRun(at: date, outcome: outcome, message: message, trigger: trigger)
        tasks[index].history.insert(run, at: 0)
        if tasks[index].history.count > Self.historyLimit {
            tasks[index].history = Array(tasks[index].history.prefix(Self.historyLimit))
        }
        if clearsAlerts {
            alerts.removeAll { $0.ruleId == taskId }
        }
        if let alertKind {
            let alert = ScheduledTaskAlert(
                ruleId: taskId,
                kind: alertKind,
                time: date,
                reason: alertReason ?? message
            )
            alerts.insert(alert, at: 0)
            if alerts.count > Self.alertLimit {
                alerts = Array(alerts.prefix(Self.alertLimit))
            }
        }
        persist()
        onChange?()
    }

    // MARK: - Alerts

    func removeAlert(id: UUID) {
        guard alerts.contains(where: { $0.id == id }) else { return }
        alerts.removeAll { $0.id == id }
        persist()
        onChange?()
    }

    func removeAllAlerts() {
        guard !alerts.isEmpty else { return }
        alerts = []
        persist()
        onChange?()
    }

    // MARK: - Occurrence ledger

    /// 标记一次计划触发已受理；返回 false 表示之前已经触发过（重复到达）。
    @discardableResult
    func claimOccurrence(_ key: String, at date: Date = Date()) -> Bool {
        if firedOccurrences[key] != nil { return false }
        firedOccurrences[key] = date
        if firedOccurrences.count > Self.firedLimit {
            let cutoff = date.addingTimeInterval(-36 * 3600)
            for (itemKey, stamp) in firedOccurrences where stamp < cutoff {
                firedOccurrences.removeValue(forKey: itemKey)
            }
            // 极端情况（一分钟内大量触发）再按时间裁到上限。
            if firedOccurrences.count > Self.firedLimit {
                let ordered = firedOccurrences.sorted { $0.value < $1.value }
                for item in ordered.prefix(firedOccurrences.count - Self.firedLimit) {
                    firedOccurrences.removeValue(forKey: item.key)
                }
            }
        }
        persist()
        return true
    }

    // MARK: - Persistence

    private struct Payload: Codable {
        var schemaVersion: Int
        var tasks: [ScheduledTask]
        var alerts: [ScheduledTaskAlert]
        var firedOccurrences: [String: Date]?
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let payload = try? decoder.decode(Payload.self, from: data) {
            tasks = Array(payload.tasks.prefix(Self.cap))
            alerts = Array(payload.alerts.prefix(Self.alertLimit))
            firedOccurrences = payload.firedOccurrences ?? [:]
            return
        }
        // 损坏文件是用户手写的数据：留一份备份再清空，不静默覆盖。
        let backup = fileURL
            .deletingPathExtension()
            .appendingPathExtension("json.corrupt-\(Int(Date().timeIntervalSince1970))")
        try? fileManager.moveItem(at: fileURL, to: backup)
        NSLog("ygbx-cli: scheduled-tasks.json unreadable; backed up to \(backup.lastPathComponent)")
        tasks = []
        alerts = []
        firedOccurrences = [:]
    }

    private func persist() {
        let payload = Payload(
            schemaVersion: 1,
            tasks: tasks,
            alerts: alerts,
            firedOccurrences: firedOccurrences
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return }
        try? fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
        // 规则内容可能含命令或提示词，文件保持仅属主可读写。
        try? fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}
