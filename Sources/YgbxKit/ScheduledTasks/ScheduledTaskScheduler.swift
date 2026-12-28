import Foundation

/// 定时任务调度与执行。
///
/// 两条触发来源汇入同一个入口 `fire`：
///   * 系统 launchd 到点调 `ygbx-cli scheduled-run --id <uuid>`，插件把请求
///     送进应用（`handleCLIFire`）；
///   * 应用自身的轮询定时器 `tick`（launchd 未同步成功时兜底，也能让试运行/
///     手动重试走同一套执行路径）。
///
/// 同一次计划触发用 `ScheduledTaskStore.claimOccurrence` 去重，保证两条来源
/// 同时到达时只执行一次。真正的注入走 `CommandInsert.deliver`：「只填不跑」
/// 只输入文本，「自动提交」在末尾追加 `{{enter}}` 由引擎发真实回车键事件。
@MainActor
final class ScheduledTaskScheduler {
    /// App-wide scheduler, started at launch with the production environment.
    static let shared = ScheduledTaskScheduler()

    enum Trigger: Sendable {
        case timer
        case launchd
        case manual
        case retry

        /// 不受「规则必须启用」「同一发生时刻只执行一次」限制的手动类触发。
        var bypassesScheduleGuards: Bool {
            self == .manual || self == .retry
        }

        var recordTrigger: ScheduledTaskRunTrigger {
            switch self {
            case .timer, .launchd: return .schedule
            case .manual: return .manual
            case .retry: return .retry
            }
        }
    }

    enum FireAcceptance: Equatable {
        case accepted
        case alreadyRan
        case unknownTask
        case disabled
        case invalid([ScheduledTaskValidationError])
    }

    struct Environment {
        var findSession: @MainActor (UUID) -> Session?
        var openFolderTab: @MainActor (ScheduledTask) -> Session?
        var sessionState: @MainActor (Session) -> AgentMonitor.State
        var canType: @MainActor (Session) -> Bool
        var deliver: @MainActor (String, Session) -> Bool
        var resolveTemplate: @MainActor (ScheduledTask) -> AgentTemplate?
        var now: @MainActor () -> Date
        var sleep: @MainActor (TimeInterval) async -> Void
        var notify: @MainActor (ScheduledTask, String, String) -> Void
        var syncLaunchAgents: @MainActor ([ScheduledTask]) -> Void
        /// 「仅当任务空闲」的最长等待（10 分钟）。
        var gateTimeout: TimeInterval
        var pollInterval: TimeInterval
        /// 文件夹目标新建任务后等待终端就绪的宽限（`any` 策略用）。
        var spawnGrace: TimeInterval
    }

    let store: ScheduledTaskStore
    var environment: Environment
    var tickInterval: TimeInterval = 20

    private var timer: Timer?
    private var lastTick: Date?
    private var runningTaskIds: Set<UUID> = []
    /// Fingerprint of the launchd-relevant rule fields from the last sync.
    /// Store callbacks also fire for run history and alerts; those never
    /// change a plist, so skip the sync unless a schedule field changed.
    private var lastLaunchdFingerprint: String?

    init(
        store: ScheduledTaskStore = .shared,
        environment: Environment = ScheduledTaskScheduler.productionEnvironment()
    ) {
        self.store = store
        self.environment = environment
    }

    // MARK: - Lifecycle

    func start(notificationPost: @escaping @MainActor (ScheduledTask, String, String) -> Void) {
        environment.notify = notificationPost
        store.onChange = { [weak self] in self?.syncLaunchAgents() }
        // A fresh start always re-syncs: launchd may have dropped a job while
        // the app was not running even though the rules did not change.
        lastLaunchdFingerprint = nil
        syncLaunchAgents()
        lastTick = environment.now()
        timer?.invalidate()
        let timer = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.tick(now: self.environment.now())
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        store.onChange = nil
        lastTick = nil
    }

    func syncLaunchAgents() {
        let tasks = store.tasks
        let fingerprint = Self.launchdFingerprint(tasks)
        guard fingerprint != lastLaunchdFingerprint else { return }
        lastLaunchdFingerprint = fingerprint
        environment.syncLaunchAgents(tasks)
    }

    /// Only the fields baked into the launchd plist take part: id, enabled
    /// state, schedule, time zone and wake. History, alerts or names never
    /// change the plist, so writing them must not shell out to launchctl.
    static func launchdFingerprint(_ tasks: [ScheduledTask]) -> String {
        tasks.filter(\.enabled).map { task in
            [
                task.id.uuidString,
                task.frequency.rawValue,
                task.time,
                task.date ?? "",
                task.weekday.map(String.init) ?? "",
                task.timeZoneID,
                task.wake ? "1" : "0",
            ].joined(separator: "|")
        }
        .sorted()
        .joined(separator: "\n")
    }

    // MARK: - Triggers

    /// 应用内轮询：找出 `(lastTick, date]` 内到点的启用规则并触发。
    func tick(now date: Date) {
        guard let last = lastTick else {
            lastTick = date
            return
        }
        lastTick = date
        guard date > last else { return }
        let interval = DateInterval(start: last, end: date)
        for task in store.tasks where task.enabled {
            guard let occurrence = ScheduledTaskSchedule.dueOccurrence(for: task, in: interval) else {
                continue
            }
            _ = fire(taskId: task.id, occurrence: occurrence, trigger: .timer)
        }
    }

    /// 受理一次计划触发。校验、去重同步完成并立刻返回，实际等待/投递在
    /// 后台 Task 里进行（CLI 请求需要马上得到响应，不能卡 10 分钟等待）。
    @discardableResult
    func fire(taskId: UUID, occurrence: Date? = nil, trigger: Trigger = .timer) -> FireAcceptance {
        guard let task = store.task(id: taskId) else { return .unknownTask }
        if !trigger.bypassesScheduleGuards, !task.enabled { return .disabled }
        let now = environment.now()
        let reference = occurrence ?? now
        let errors = ScheduledTaskValidator.validate(task, now: reference)
        if let first = errors.first {
            if !trigger.bypassesScheduleGuards {
                let message = String.localizedStringWithFormat(
                    String(localized: "Rule is invalid: %@", bundle: .ygbxResources),
                    first.message
                )
                _ = recordFailure(
                    task: task,
                    outcome: .failed,
                    message: message,
                    alertKind: .failed,
                    at: now,
                    trial: false,
                    trigger: trigger.recordTrigger
                )
            }
            return .invalid(errors)
        }
        if !trigger.bypassesScheduleGuards {
            let key = ScheduledTaskSchedule.occurrenceKey(for: task, at: reference)
            guard store.claimOccurrence(key, at: now) else { return .alreadyRan }
        }
        guard runningTaskIds.insert(task.id).inserted else { return .alreadyRan }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.perform(
                task: task,
                trial: false,
                occurrence: reference,
                trigger: trigger.recordTrigger
            )
            self.runningTaskIds.remove(task.id)
        }
        return .accepted
    }

    /// 弹出面板的「重试」：不受 occurrence 去重限制，立即再跑一次。
    @discardableResult
    func retry(_ alert: ScheduledTaskAlert) -> FireAcceptance {
        guard store.task(id: alert.ruleId) != nil else {
            store.removeAlert(id: alert.id)
            return .unknownTask
        }
        return fire(taskId: alert.ruleId, occurrence: nil, trigger: .retry)
    }

    /// 编辑器「立即执行一次」：手动触发一次，不受启用状态与去重限制，
    /// 执行记录带 `manual` 触发标签。`task` 可以是未保存的草稿。
    func runNow(_ task: ScheduledTask, completion: @escaping @MainActor (ScheduledTaskRun?) -> Void) {
        let now = environment.now()
        let errors = ScheduledTaskValidator.validate(task, now: now)
        guard errors.isEmpty else {
            completion(nil)
            return
        }
        guard runningTaskIds.insert(task.id).inserted else {
            completion(nil)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let run = await self.perform(task: task, trial: false, occurrence: now, trigger: .manual)
            self.runningTaskIds.remove(task.id)
            completion(run)
        }
    }

    /// 试运行：永远只填不跑（强制去掉 `{{enter}}`），校验失败回调 nil。
    func runTrial(_ task: ScheduledTask, completion: @escaping @MainActor (ScheduledTaskRun?) -> Void) {
        let trialTask = Self.trialCopy(task)
        let errors = ScheduledTaskValidator.validate(trialTask, now: environment.now())
        guard errors.isEmpty else {
            completion(nil)
            return
        }
        guard runningTaskIds.insert(task.id).inserted else {
            completion(nil)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let run = await self.perform(
                task: task,
                trial: true,
                occurrence: self.environment.now(),
                trigger: .trial
            )
            self.runningTaskIds.remove(task.id)
            completion(run)
        }
    }

    /// launchd → `ygbx-cli scheduled-run` 的入口响应。
    func handleCLIFire(idString: String, now: Date? = nil) -> (ok: Bool, note: String) {
        guard let id = UUID(uuidString: idString) else {
            return (false, "scheduled-run needs --id <rule-uuid>")
        }
        guard let task = store.task(id: id) else {
            return (false, "no scheduled task with id \(id.uuidString)")
        }
        guard task.enabled else {
            return (true, "rule is paused — nothing ran")
        }
        let date = now ?? environment.now()
        // Accept only a callback that maps to an actual scheduled occurrence
        // of this rule (30 min late for coalesced wakes, 60 s early for clock
        // jitter). Anything else — a stray manual call, or a launchd plist
        // fired at a different wall-clock time because the rule uses another
        // time zone — must not run the rule out of schedule; the in-app timer
        // owns the real occurrence.
        let window = DateInterval(
            start: date.addingTimeInterval(-1800),
            end: date.addingTimeInterval(60)
        )
        guard let occurrence = ScheduledTaskSchedule.dueOccurrence(for: task, in: window) else {
            return (true, "not a scheduled time for this rule — ignored")
        }
        switch fire(taskId: id, occurrence: occurrence, trigger: .launchd) {
        case .accepted:
            return (true, "scheduled run accepted")
        case .alreadyRan:
            return (true, "this occurrence already ran")
        case .disabled:
            return (true, "rule is paused — nothing ran")
        case .unknownTask:
            return (false, "no scheduled task with id \(id.uuidString)")
        case .invalid(let errors):
            let reason = errors.first?.message ?? "invalid rule"
            return (false, "rule is invalid: \(reason)")
        }
    }

    // MARK: - Execution

    /// 试运行副本：强制只填不跑，因此不需要「自动提交授权」；正文里显式的
    /// `{{enter}}` 也在这里去掉，否则填只校验会把它判成非法（交付层
    /// `deliveryContent` 同样会去掉）。
    static func trialCopy(_ task: ScheduledTask) -> ScheduledTask {
        var copy = task
        copy.submit = false
        copy.confirmed = false
        copy.content = task.content.replacingOccurrences(of: "{{enter}}", with: "")
        return copy
    }

    /// 最终投递文本：试运行去掉 `{{enter}}`；自动提交若正文未含回车则补在末尾。
    static func deliveryContent(resolved: String, submit: Bool, trial: Bool) -> String {
        if trial {
            return resolved.replacingOccurrences(of: "{{enter}}", with: "")
        }
        guard submit else { return resolved }
        switch SavedCommandPlan.parse(resolved) {
        case .success(let plan):
            return plan.submits ? resolved : resolved + "{{enter}}"
        case .failure:
            return resolved
        }
    }

    @discardableResult
    func perform(
        task: ScheduledTask,
        trial: Bool,
        occurrence: Date,
        trigger: ScheduledTaskRunTrigger = .schedule
    ) async -> ScheduledTaskRun {
        let now = environment.now()
        let reference = trial ? now : occurrence
        let recordTrigger: ScheduledTaskRunTrigger = trial ? .trial : trigger
        let validationTask = trial ? Self.trialCopy(task) : task
        let errors = ScheduledTaskValidator.validate(validationTask, now: reference)
        if let first = errors.first {
            return recordFailure(
                task: task,
                outcome: .failed,
                message: first.message,
                alertKind: .failed,
                at: now,
                trial: trial,
                trigger: recordTrigger
            )
        }

        // An agent-template launch needs a template the roster still knows;
        // validate() can only check shape, so resolve against the live roster
        // before opening a tab (a template removed after saving fails here).
        if task.target == .folder, task.launch == .agent, environment.resolveTemplate(task) == nil {
            let agentId = (task.agentId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return recordFailure(
                task: task,
                outcome: .failed,
                message: ScheduledTaskValidationError.unknownAgent(agentId).message,
                alertKind: .failed,
                at: now,
                trial: trial,
                trigger: recordTrigger
            )
        }

        let resolved = ScheduledTaskVariables.resolve(
            task.content.trimmingCharacters(in: .whitespacesAndNewlines),
            task: task,
            at: reference
        )

        let session: Session
        switch task.target {
        case .task:
            guard let id = UUID(uuidString: task.taskId), let found = environment.findSession(id) else {
                return recordFailure(
                    task: task,
                    outcome: .failed,
                    message: String(
                        localized: "Target task is closed; injection refused — switch the target to a folder if needed",
                        bundle: .ygbxResources
                    ),
                    alertKind: .failed,
                    at: now,
                    trial: trial,
                    trigger: recordTrigger
                )
            }
            session = found
        case .folder:
            guard let opened = environment.openFolderTab(task) else {
                return recordFailure(
                    task: task,
                    outcome: .failed,
                    message: String(
                        localized: "Could not open a task in the target folder — directory missing or no window available",
                        bundle: .ygbxResources
                    ),
                    alertKind: .failed,
                    at: now,
                    trial: trial,
                    trigger: recordTrigger
                )
            }
            session = opened
        }

        let budget: TimeInterval
        switch task.gate {
        case .idle:
            budget = environment.gateTimeout
        case .any:
            budget = task.target == .folder ? environment.spawnGrace : 0
        }
        let step = max(environment.pollInterval, 0.01)
        let attempts = max(1, Int(ceil(budget / step)))
        guard await waitUntilReady(session, attempts: attempts) else {
            let message: String
            if task.gate == .idle {
                message = String(
                    localized: "Target stayed busy until the wait timed out — skipped this run (no quota consumed)",
                    bundle: .ygbxResources
                )
            } else {
                message = String(
                    localized: "Target is busy — skipped this run (no quota consumed)",
                    bundle: .ygbxResources
                )
            }
            return recordFailure(
                task: task,
                outcome: .skipped,
                message: message,
                alertKind: .missed,
                at: now,
                trial: trial,
                trigger: recordTrigger
            )
        }

        let deliveryText = Self.deliveryContent(resolved: resolved, submit: task.submit, trial: trial)
        guard !deliveryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return recordFailure(
                task: task,
                outcome: .failed,
                message: String(localized: "Injection was refused — the terminal could not accept input", bundle: .ygbxResources),
                alertKind: .failed,
                at: now,
                trial: trial,
                trigger: recordTrigger
            )
        }
        guard environment.deliver(deliveryText, session) else {
            return recordFailure(
                task: task,
                outcome: .failed,
                message: String(localized: "Injection was refused — the terminal could not accept input", bundle: .ygbxResources),
                alertKind: .failed,
                at: now,
                trial: trial,
                trigger: recordTrigger
            )
        }

        let outcome: ScheduledTaskRunOutcome
        let message: String
        if trial {
            outcome = .trial
            message = String(localized: "Filled the input line (not submitted)", bundle: .ygbxResources)
        } else if task.submit {
            outcome = .submitted
            message = String(localized: "Submitted", bundle: .ygbxResources)
        } else {
            outcome = .delivered
            message = String(localized: "Filled the input line", bundle: .ygbxResources)
        }
        let run = ScheduledTaskRun(at: now, outcome: outcome, message: message, trigger: recordTrigger)
        store.recordRun(
            taskId: task.id,
            outcome: outcome,
            message: message,
            at: now,
            trigger: recordTrigger,
            clearsAlerts: !trial
        )
        if !trial, recordTrigger == .manual || recordTrigger == .retry {
            ScheduledTaskPillFlash.shared.flash(outcome)
        }
        if !trial, task.notify {
            environment.notify(task, notificationTitle(for: task), message)
        }
        return run
    }

    private func isReady(_ session: Session) -> Bool {
        guard environment.canType(session) else { return false }
        let state = environment.sessionState(session)
        // `.failed` 只表示上一条命令非零退出，终端本身是空闲的；真正忙是
        // 正在运行（running）或等待用户决定（attention）。
        return state == .idle || state == .failed
    }

    private func waitUntilReady(_ session: Session, attempts: Int) async -> Bool {
        var attempt = 0
        while true {
            if isReady(session) { return true }
            attempt += 1
            if attempt >= attempts { return false }
            await environment.sleep(environment.pollInterval)
        }
    }

    @discardableResult
    private func recordFailure(
        task: ScheduledTask,
        outcome: ScheduledTaskRunOutcome,
        message: String,
        alertKind: ScheduledTaskAlertKind,
        at now: Date,
        trial: Bool,
        trigger: ScheduledTaskRunTrigger = .schedule
    ) -> ScheduledTaskRun {
        let recordTrigger: ScheduledTaskRunTrigger = trial ? .trial : trigger
        let run = ScheduledTaskRun(at: now, outcome: outcome, message: message, trigger: recordTrigger)
        store.recordRun(
            taskId: task.id,
            outcome: outcome,
            message: message,
            at: now,
            trigger: recordTrigger,
            alertKind: trial ? nil : alertKind,
            alertReason: message,
            clearsAlerts: !trial
        )
        if !trial, task.notify {
            environment.notify(task, notificationTitle(for: task), message)
        }
        return run
    }

    private func notificationTitle(for task: ScheduledTask) -> String {
        let name = task.trimmedName.isEmpty
            ? String(localized: "Untitled rule", bundle: .ygbxResources)
            : task.trimmedName
        return "\(String(localized: "Scheduled task", bundle: .ygbxResources)) · \(name)"
    }

    // MARK: - Production seams

    static func productionTemplates() -> [AgentTemplate] {
        let model = YgbxSettingsModel.shared
        var roster = model.terminalPresets.map(AgentTemplate.fromTerminalPreset)
        roster.append(.terminal)
        roster.append(contentsOf: AgentTemplate.ordered(model: model).filter { !$0.isShell })
        return roster
    }

    static func resolveTemplate(id: String?, from roster: [AgentTemplate]) -> AgentTemplate? {
        guard let raw = id?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let exact = roster.first(where: { $0.id == raw }) { return exact }
        let folded = roster.filter { $0.id.lowercased() == raw.lowercased() }
        return folded.count == 1 ? folded[0] : nil
    }

    static func productionFindSession(_ id: UUID) -> Session? {
        for store in AgentMonitor.shared.storesProvider() where !store.isTerminated {
            for workspace in store.workspaces {
                for pane in workspace.root.allPanes {
                    if let session = pane.tabs.first(where: { $0.id == id }) {
                        return session
                    }
                }
            }
        }
        return nil
    }

    static func productionOpenFolderTab(_ task: ScheduledTask) -> Session? {
        let path = ScheduledTaskPaths.standardized(task.folder)
        guard !path.isEmpty else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let stores = AgentMonitor.shared.storesProvider().filter { !$0.isTerminated }
        guard let fallbackStore = stores.first else { return nil }
        let template: AgentTemplate
        if task.launch == .agent {
            guard let found = productionResolveTemplate(task) else { return nil }
            template = found
        } else {
            template = .terminal
        }
        let url = URL(fileURLWithPath: path)
        for store in stores {
            if let workspace = store.workspaces.first(where: {
                $0.sshRemoteHost == nil && ScheduledTaskPaths.standardized($0.diskPath.path) == path
            }) {
                return store.addTab(
                    in: workspace,
                    template: template,
                    initialCwd: url,
                    activate: false,
                    spawnInBackground: true
                )
            }
        }
        // 没有打开着的同目录工作区：就地新建一个（不抢焦点，后台运行）。
        let workspace = fallbackStore.addWorkspace(
            workingDirectory: url,
            template: template,
            activate: false,
            spawnInBackground: true
        )
        if let session = workspace.activeSession { return session }
        return fallbackStore.addTab(
            in: workspace,
            template: template,
            initialCwd: url,
            activate: false,
            spawnInBackground: true
        )
    }

    static func productionResolveTemplate(_ task: ScheduledTask) -> AgentTemplate? {
        guard task.launch == .agent else { return .terminal }
        return resolveTemplate(id: task.agentId, from: productionTemplates())
    }

    static func productionEnvironment() -> Environment {
        Environment(
            findSession: { productionFindSession($0) },
            openFolderTab: { productionOpenFolderTab($0) },
            sessionState: { AgentMonitor.state(of: $0) },
            canType: { $0.canTypeIntoTerminal },
            deliver: { text, session in CommandInsert.deliver(text, on: session) },
            resolveTemplate: { productionResolveTemplate($0) },
            now: { Date() },
            sleep: { seconds in
                try? await Task.sleep(for: .seconds(seconds))
            },
            notify: { _, _, _ in },
            syncLaunchAgents: { tasks in
                ScheduledTaskLaunchAgentManager.shared.sync(tasks: tasks)
            },
            gateTimeout: 600,
            pollInterval: 2,
            spawnGrace: 15
        )
    }
}
