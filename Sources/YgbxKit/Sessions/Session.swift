import Foundation
import YgbxHookKit

/// Coarse "what's the agent doing" status, surfaced as a sidebar dot. Stage 1
/// is UI-only; Stage 2 will drive these from real agent hooks (Claude Code's
/// `--settings` hooks, Codex equivalents) over a unix socket.
enum SessionActivityState: Equatable {
    case idle
    case running
    case attention
}

/// State of one Claude tool-call event captured by the activity strip.
/// `running` is the in-flight default after PreToolUse; `success` / `failed`
/// transition on PostToolUse with the hook's heuristic success flag;
/// `stalled` is the orphan terminal — set 60s after PreToolUse if no
/// matching PostToolUse arrived (Claude crashed / network dropped / etc.).
enum ToolCallEventState: Equatable {
    case running, success, failed, stalled
}

/// One PreToolUse / PostToolUse pair represented as a single record in
/// `Session.toolCallEvents`. Runtime only — never persisted (`Persistence`
/// drops the field by Codable design: the field doesn't appear in
/// `PersistedTab` so the encoder simply skips it).
///
/// Matched on the post side by `toolUseId` when Claude provided one (the
/// only correct identity for concurrent same-tool calls — two parallel
/// `Grep "TODO"` calls share `toolName` + `identifier`); falls back to
/// (`toolName`, `identifier`) for older Claude versions that omit the id.
/// `toolUseId` nil → fallback path; non-nil → primary key.
struct ToolCallEvent: Identifiable, Equatable {
    let id: UUID
    let toolUseId: String?
    let toolName: String
    let identifier: String
    let startedAt: Date
    var completedAt: Date?
    var state: ToolCallEventState
}

@MainActor
@Observable
final class Session: Identifiable {
    let id: UUID
    let engine: any TerminalEngine
    /// Initial template the tab was opened with. Promoted at runtime when an
    /// agent's hooks fire from a plain `terminal` session — e.g. user types
    /// `claude` inside a Terminal tab → upgraded to `.claudeCode` so the
    /// sidebar / tab icon and agent state-tracking start working.
    var agent: AgentTemplate
    /// Runtime-only agent reported through the terminal byte stream rather
    /// than the local hook socket. This is primarily for ssh remotes: the
    /// remote side can emit an OSC title marker that ygbx sees locally,
    /// while the persisted launch template remains `terminal`.
    var transientAgent: AgentTemplate?
    /// The agent identity restored from persistence so the row keeps its icon
    /// and name after a relaunch. Display-only: nothing is running behind it,
    /// so it must not make the tab count as a live agent (see `isAgentLive`).
    var restoredDisplayAgent: AgentTemplate?
    var displayAgent: AgentTemplate { transientAgent ?? restoredDisplayAgent ?? agent }

    /// True when this tab actually hosts an agent right now. The menu-bar
    /// counter and the agents panel read this instead of
    /// `displayAgent.isShell`: `displayAgent` also carries remembered /
    /// restored identities of agents that already exited.
    var isAgentLive: Bool { !agent.isShell || transientAgent != nil }

    /// The last agent this tab ever identified as — including one that has
    /// since exited. `transientAgent` is cleared the moment the agent ends, so
    /// a Claude conversation typed into a plain terminal turned back into an
    /// anonymous "Terminal N" after a relaunch. This one is display-only (the
    /// tab still spawns as `agent`) and survives the exit, so the row keeps
    /// its icon and name.
    var lastAgentId: String?
    /// Runtime-only SSH destination (`user@host` or bare `host`) reported by
    /// the ssh wrapper via an OSC title marker, shown in the pane status bar.
    /// Not persisted (like `transientAgent`); cleared on command-finished.
    var remoteHost: String?
    /// SSH destination this tab was *spawned against* — set only when ygbx
    /// itself opened the connection (SSH workspace tabs), never by a manually
    /// typed `ssh`. Stable for the tab's lifetime, which makes it the paste
    /// routing signal: "upload pasted files to this host" must not flicker
    /// with `remoteHost`'s marker/command-finished lifecycle. Not persisted —
    /// restore re-derives it from `Workspace.sshRemoteHost` at spawn.
    var sshWorkspaceHost: String?
    /// Latest Codex account rate-limit usage (5-hour + weekly windows), parsed
    /// from the active session's rollout file by `CodexUsageMonitor` and shown
    /// as a status-bar gauge. Only populated for Codex sessions; `nil` until
    /// the first `token_count` lands. Runtime-only — not persisted (each launch
    /// re-derives it from disk once Codex starts writing again).
    var codexUsage: CodexUsage?
    /// Per-tab cwd. Initialized from the workspace's cwd at spawn, then kept in
    /// sync via OSC 7 (`engine.onPwdChange`). Drives the tab title so users see
    /// where they are, not which agent template the tab was launched from.
    var currentDirectory: URL
    /// Runtime state; not persisted. Resets to `.idle` after relaunch.
    var activityState: SessionActivityState = .idle

    /// Runtime-only: when the run the UI is currently showing began. Drives the
    /// per-second 已运行 clock beside a running row / pane header; nil whenever
    /// the tab is not running, so a stopped task never shows a stale clock.
    /// Kept in step by `syncRunningStamp()` — never written directly.
    var runningSince: Date?

    // MARK: - 排序专用的粘滞运行态

    /// 侧栏排序读的运行态,与展示态 `displayActivityState` 刻意解耦。
    ///
    /// 常驻服务(本地 dev server / watch)在两条日志之间 CPU 归零,探针会把
    /// 展示态翻成 idle;若排序的 tier 直接读它,文件夹就会在列表里来回换位置。
    /// 这里 working 立即置位、quiet 连续满 `sortTierDwell` 才释放,把毛刺吃掉。
    /// 圆点/时间列/完成态仍读展示态,该闪就闪——展示要保持真实,排序要稳。
    var sortTierIsRunning = false

    /// 粘滞运行期的起点,也是排序用的稳定 anchor。整段运行内不变,不随探针
    /// 每次 working 翻转而重置(那是 `runningSince` 的行为,会带着列表抖动)。
    var sortTierSince: Date?

    /// 连续 quiet 的起点,仅供 dwell 计时。不进 SwiftUI 观察,免得每次心跳都重绘。
    @ObservationIgnored private var sortTierQuietSince: Date?

    /// 连续 quiet 多久才把排序 tier 放回 quiet 组。对齐 `outputWorkingHold`:
    /// 常驻服务的日志间隔普遍短于此,长时间真静默才认作运行结束。
    static let sortTierDwell: TimeInterval = 10.0

    /// 把真实运行态同步到排序专用的粘滞态。working 立即置位并记住稳定起点;
    /// quiet 起 dwell,中途任何 working 都清零计时,满窗才释放。
    ///
    /// `now` 可注入,方便用固定时间轴完整测试快进慢出,不必真的等 dwell。
    func syncSortTier(now: Date = Date()) {
        if displayActivityState == .running {
            // 只在真的翻转时写:`sortTierIsRunning` / `sortTierSince` 被
            // `SidebarListRules.recencyKey` 在 view body 里读,@Observable 即使
            // 同值赋值也会通知;探针每个 tick 都调这里,不挡住就会反复重排侧栏。
            // `sortTierQuietSince` 已 @ObservationIgnored,清不清都不重绘,顺手
            // 一起 guard 掉,免得无谓写入。
            if !sortTierIsRunning { sortTierIsRunning = true }
            if sortTierSince == nil { sortTierSince = now }
            if sortTierQuietSince != nil { sortTierQuietSince = nil }
            return
        }
        guard sortTierIsRunning else { return }
        if let quietSince = sortTierQuietSince {
            if now.timeIntervalSince(quietSince) >= Self.sortTierDwell {
                sortTierIsRunning = false
                sortTierSince = nil
                sortTierQuietSince = nil
            }
        } else {
            sortTierQuietSince = now
        }
    }

    /// Runtime-only: when the last turn reported *done* (the agent's own Stop /
    /// turn-end hook). A quiet tab with this stamp reads 已完成 (green ✓) rather
    /// than the same grey "nothing ever happened" ring; the next turn clears it.
    /// Not persisted — a relaunch starts every tab at "no turn yet".
    var lastTurnCompletedAt: Date?

    /// Runtime-only: the short celebration window for the 已完成 flow. True
    /// only for `Self.doneCelebrationDuration` after a fresh completion (or a
    /// successful shell command); once it lapses the row keeps its static green
    /// ✓ / border but stops every animation, so completed history cannot pile
    /// up running Core Animation layers in the sidebar. `lastTurnCompletedAt`
    /// (a stamp, not a timer) still answers "is this finished?" afterwards.
    var doneFlowActive = false
    @ObservationIgnored private var doneFlowResetTask: Task<Void, Never>?

    /// When the last turn actually *ended* — the agent reported done, stopped to
    /// ask for input, or the run simply went quiet. This is the one honest
    /// answer to "when did this conversation last finish", and unlike
    /// `lastTurnCompletedAt` a new turn does NOT clear it: while a run is live
    /// the row shows its stopwatch, and this stamp is only replaced when that
    /// run ends in turn.
    ///
    /// Every path that can stop a run funnels through `syncRunningStamp()`, so
    /// that transition is where the stamp is taken (plus the `.done` sites
    /// where the state was already idle). Persisted: after a relaunch the list
    /// must still sort by "what ended last", not collapse to launch order.
    var lastTurnEndedAt: Date?

    /// Runtime-only: the user has driven this tab since the current run began
    /// (a keystroke or a submitted prompt). Only a run somebody started counts
    /// as a turn when it stops — see `syncRunningStamp`.
    ///
    /// Without this gate every relaunch rewrote the 结束时间 column: a restored
    /// TUI boots (dsh-tui paints its first frame and re-declares the resumed
    /// `working` phase) and the CPU probe / the declaration ends that "run" a
    /// second later, which stamped `lastTurnEndedAt = now` and turned every
    /// restored dsh row into 刚刚 — exactly the persist-"what ended last"
    /// contract above being defeated by launch noise. The program booting is
    /// not a conversation finishing.
    @ObservationIgnored private var runWasUserDriven = false

    /// How many agent turns finished while this task was NOT on screen. Drives
    /// the sidebar's unread guide — the warm folder fill, the left→right sweep
    /// and the amber count badge — so "which folder has a result I haven't
    /// read" is answerable at a glance instead of by opening every task.
    ///
    /// A COUNT rather than a flag: two turns landing while you are away are two
    /// things to read, and the badge should say two.
    ///
    /// Deliberately separate from `lastTurnCompletedAt`: that stamp survives a
    /// read (it is what keeps the green ✓ up), so it can never answer "unread".
    /// This one is cleared by the single action that means "I have seen it" —
    /// focusing the task, or activating its folder while it is the active one.
    /// Persisted so a result that landed just before a relaunch is still
    /// findable; a relaunch is not a read.
    var unseenResultCount = 0

    /// Runtime-only concrete model + thinking level parsed from the launch
    /// command/options (e.g. `deepseek-v4.1-flash max`). Not persisted —
    /// restored tabs re-derive it in `spawnSession` from the same template +
    /// saved options; nil means the sidebar keeps showing the agent name.
    var modelReadout: SidebarModelReadout?

    /// Work `WorkspaceStore.wireSessionCallbacks` deliberately deferred until
    /// this session is actually revealed (its surface is created, its tab is
    /// activated, or its folder is switched to). Restored tabs arrive with one
    /// of these set so a cold start does not run git / environment / probe /
    /// agent-monitor setup for tasks the user never opens; fresh tabs start
    /// already activated (`nil`). See `WorkspaceStore.activateSessionIfNeeded`.
    struct PendingActivation {
        /// Codex rollout id captured at wire time (nil when the tab has none).
        var codexRolloutId: String?
    }

    @ObservationIgnored var pendingActivation: PendingActivation?

    /// (Re-)derive `modelReadout` for the agent currently backing this tab.
    /// One rule shared by `spawnSession` and every later shell→agent upgrade
    /// (hook event, OSC marker, foreground sniffer): explicit launch flags win;
    /// a DSH TUI carries none and keeps its choice in `~/.dsh-tui`, so read
    /// that — through `conversationId` when one is known, since the global
    /// config only names the last pick across all TUIs. Cheap and
    /// event-driven: called when the tab's agent identity or conversation
    /// changes, never on a probe tick.
    func refreshModelReadout(launchCommand: String? = nil) {
        modelReadout = SidebarModelReadout.parse(command: launchCommand)
            ?? (displayAgent.launchesDshTui
                ? DshModelConfigReadout.read(conversationId: conversationId)
                : nil)
    }

    /// Runtime-only: this shell tab currently has activity worth showing as
    /// 运行中. Two writers, deliberately sharing one flag:
    ///
    ///  * the OSC 133 command boundary (shell `preexec` → `OSC 133;D`) sets it
    ///    immediately on start and clears it immediately on finish. That is what
    ///    makes a command light up on the keystroke instead of waiting for the
    ///    next 1.5s probe tick, and go dark the moment the prompt returns.
    ///  * `ForegroundActivityProbe.readWorking` keeps deciding working/quiet
    ///    *inside* a long-lived command. Ownership alone is not enough: a
    ///    full-screen TUI (dsh-tui) holds the PTY forever while sitting in its
    ///    own input box, so a command-boundary-only reading would pin it at
    ///    运行中 for the lifetime of the session. CPU movement is what lets
    ///    the probe take it back to idle mid-command, and light it again when
    ///    the TUI streams a reply.
    ///
    /// Hook-backed agents never read this: `displayActivityState` consults the
    /// probe path only for shell tabs with no remote host.
    var foregroundBusy = false

    /// Runtime-only: a foreground shell command has stayed quiet (no CPU, no
    /// PTY output) past `ForegroundActivityProbe.servingThreshold`, so the row
    /// presents it as 常驻运行 (a local dev server, watcher, `sleep`) instead
    /// of active work. Still `.running` for every state decision — only the
    /// row/border presentation calms down. Cleared on command boundaries and
    /// as soon as CPU or output activity resumes.
    var foregroundServing = false
    /// When the current quiet in-flight stretch began (private; drives the
    /// 常驻 threshold in `probeForegroundActivity`).
    @ObservationIgnored private var quietCommandSince: Date?

    /// Clear the 常驻 observation (new command, prompt return, fresh output).
    func resetForegroundServing() {
        if foregroundServing { foregroundServing = false }
        quietCommandSince = nil
    }

    /// Runtime-only: an interactive-shell command is in flight — set when the
    /// preexec marker arrives (`ygbx-command:*`) and cleared on OSC 133;D.
    /// While open, a quiet foreground process is still a *running command*
    /// (a server, a build, `sleep`, a waiting CLI): the CPU probe's quiet
    /// sample must not drop it back to idle mid-command. TUI agents that
    /// declare their own phase (OSC 7501 / 21337) still outrank this flag in
    /// `displayActivityState`, so a dsh-tui sitting at its prompt reads idle.
    var shellCommandActive = false

    /// Runtime-only: last PTY output burst (updated by `notePTYOutput`). Lets
    /// `ForegroundActivityProbe` keep a redrawing TUI (top/htop) working while
    /// letting a truly silent prompt (vim / REPL at input) settle to idle.
    @ObservationIgnored var lastPTYOutputAt: Date?

    /// Runtime-only: the latest OSC 21337 declaration from the program in the
    /// PTY (dsh-tui). A declaration outranks CPU observation — the CLI knows its
    /// own phase — but never outranks a hook event (`activityState`). nil when
    /// no declaration is live (never emitted, or cleared on exit), in which
    /// case `displayActivityState` falls back to `foregroundBusy`.
    /// `waiting` maps to `.attention` so the "awaiting your input" state the
    /// byte stream can't infer becomes visible without any agent hook.
    var tabStatusPhase: TabStatusMarker.Phase?

    /// Runtime-only: the latest OSC 7501 Program Status declaration from the
    /// program in the PTY (dsh-tui emits it by default; no opt-in env var).
    /// This outranks the private 21337 declaration — it is a public protocol
    /// with a richer state machine and `blocked` is exactly the "waiting on
    /// the user" state the byte stream can't infer (ABCD question, approval,
    /// auth). Still never outranks a hook event (`activityState`).
    /// nil (`state=clear`) means no declaration is live.
    var programStatusPhase: ProgramStatusMarker.Phase?
    /// The one-line prompt that accompanied a `blocked` declaration, safely
    /// sanitized by `ProgramStatusMarker`. Display-only hint; never a state
    /// input. nil when the program didn't send `msg` or it was empty.
    var programStatusMessage: String?

    /// Observation layer: the PTY just produced output. Lights `foregroundBusy`
    /// on the output edge so a streaming CLI reads 运行中 immediately, without
    /// waiting for the 1.5s CPU tick. Quiet fall-back stays with the probe.
    /// No-op for hook-backed agents, remote tabs and tabs with a live OSC 21337
    /// declaration — none of them read `foregroundBusy` anyway, so lighting it
    /// would only desync the probe.
    func notePTYOutput() {
        guard displayAgent.isShell,
              effectiveRemoteHost == nil,
              programStatusPhase == nil,
              tabStatusPhase == nil
        else { return }
        // Integrated shells announce themselves in precmd (`shellControlPID`).
        // From then on, PTY output with no open command boundary is just the
        // line editor echoing/redrawing keystrokes while the user types — lighting
        // `foregroundBusy` per keystroke flashed 运行中 and restarted the sidebar
        // flow between characters. Only output inside a submitted command counts.
        if shellControlPID != nil, !shellCommandActive { return }
        let now = Date()
        lastPTYOutputAt = now
        quietProbeTicks = 0
        // Fresh output means the command is active again, not 常驻.
        quietCommandSince = nil
        if foregroundServing { foregroundServing = false }
        // If the shared monitor backed this session off, pull its next probe
        // forward so a newly submitted command is noticed promptly.
        ForegroundActivityMonitor.shared.wake(self, now: now)
        if !foregroundBusy {
            foregroundBusy = true
            syncRunningStamp()
        }
    }

    /// What every display surface (sidebar dot, pane header, filter chips)
    /// reads instead of `activityState`.
    ///
    /// Hook events win outright: an agent that reports `running` / `attention`
    /// / `idle` owns its own truth, and the process probe must never overrule
    /// it — a hook-backed agent idling at its prompt still holds the
    /// foreground, and trusting the probe there would read as "running"
    /// forever. The probe only fills in for the tabs nobody reports on: a
    /// plain shell running an unintegrated CLI (dsh-tui).
    ///
    /// That probe is CPU-gated (`readWorking`), not just "who owns the PTY":
    /// a TUI holds the foreground for its whole life, so ownership alone read
    /// as 运行中 even while it sat at its own input box.
    ///
    /// Remote tabs are excluded too: the foreground process there is the `ssh`
    /// itself, which would hold the tab at "running" for the whole connection.
    /// A remote agent still reports through its OSC marker.
    /// Whether this tab's agent reports its own lifecycle over hooks. True for
    /// every builtin (and every custom agent based on one); false for a bare
    /// custom agent such as `dsh-tui`, which posts no events at all — its
    /// launch wrapper sends one `running` and nothing ever answers it.
    var usesHookLifecycle: Bool {
        AgentTemplate.builtin.contains { $0.id == displayAgent.rosterId }
    }

    var displayActivityState: SessionActivityState {
        // No hooks means no `Stop`: trusting the wrapper's `running` leaves a
        // TUI spinning forever. Those tabs are judged by their own OSC
        // declarations and the CPU probe instead.
        let hookBacked = usesHookLifecycle
        if hookBacked, activityState != .idle { return activityState }
        guard displayAgent.isShell || !hookBacked, effectiveRemoteHost == nil else { return .idle }
        // A live OSC 7501 declaration outranks the private 21337 one and CPU
        // observation: it is a public, richer protocol that dsh-tui emits by
        // default. `blocked` carries the "needs your input" state (question /
        // permission / auth) the byte stream fundamentally cannot infer.
        // `.done` / `.error` fall back to idle here; the turn-end stamp in
        // `lastTurnCompletedAt` renders the green ✓ / red mark separately.
        if let phase = programStatusPhase {
            switch phase {
            case .working:               return .running
            case .blocked:               return .attention
            case .idle, .done, .error:   return .idle
            }
        }
        // A live OSC 21337 declaration outranks CPU observation: the program
        // told us its phase directly. `idle` is an explicit "I'm done" and must
        // suppress a stale foregroundBusy; `nil` means no declaration is live
        // and observation takes back over.
        if let phase = tabStatusPhase {
            switch phase {
            case .working: return .running
            case .waiting: return .attention
            case .idle: return .idle
            }
        }
        return foregroundBusy ? .running : .idle
    }

    /// Re-align the 已运行 clock with what the UI actually reads. Idempotent:
    /// a second `.running` (hooks re-fire it every turn) keeps the original
    /// start, so the clock measures the run, not the last event.
    ///
    /// Every path that can move activity calls this — hook events, the
    /// process probe, the optimistic ssh launch, command-finished.
    func syncRunningStamp() {
        // 排序粘滞态跟真实运行态一起走:所有 hook / OSC / 命令边界边沿都经这里,
        // 探针 working/quiet 翻转也调它,所以 quiet 的 dwell 起点随之刷新。
        syncSortTier()
        if displayActivityState == .running {
            if runningSince == nil {
                runningSince = Date()
                clearDoneCelebration()
            }
            return
        }
        guard runningSince != nil else { return }
        // running → stopped is "the turn ended" only when the user drove that
        // run. Observation alone crosses this edge too — the CPU probe catching
        // a program's startup, a TUI re-declaring the `working` phase it resumed
        // from — and booking those as turn ends is how a relaunch turned every
        // dsh row into 刚刚. An explicit turn end (hook `done`, OSC 7501
        // done/error) has its own stamp sites and never relies on this edge.
        if runWasUserDriven { lastTurnEndedAt = Date() }
        runWasUserDriven = false
        runningSince = nil
    }

    /// 5s: enough for a completing run to show its calm green lap (the done
    /// loop is 3.8–4.0s), then every moving layer for that row/folder unmounts.
    /// Bounded on purpose: a completion is an event, not a permanent state.
    static let doneCelebrationDuration: TimeInterval = 5.0

    /// Start (or restart) the short 已完成 celebration window. The visible
    /// state stays 已完成 afterwards — only the flowing effects time out.
    func celebrateDone(duration: TimeInterval = Session.doneCelebrationDuration) {
        doneFlowResetTask?.cancel()
        if !doneFlowActive { doneFlowActive = true }
        let delay = max(0, duration)
        doneFlowResetTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, let self else { return }
            self.doneFlowActive = false
            self.doneFlowResetTask = nil
        }
    }

    /// A new run / command start cancels the previous celebration at once.
    func clearDoneCelebration() {
        doneFlowResetTask?.cancel()
        doneFlowResetTask = nil
        if doneFlowActive { doneFlowActive = false }
    }

    /// A keystroke (or a submitted prompt) on this tab: the run it starts is a
    /// real turn, so its end may be stamped as 结束时间. Runtime-only — a
    /// relaunch starts every tab un-driven, which is what keeps the boot
    /// transient out of the time column.
    func noteUserInput() {
        runWasUserDriven = true
    }

    /// A restored rollout can contain a completion from a previous process.
    /// Reconcile silently: only the live notify hook books an unread result.
    func applyCodexTurn(_ turn: CodexTurn) {
        guard displayAgent.rosterId == AgentTemplate.codex.id,
              effectiveRemoteHost == nil, activityState != .attention else { return }
        if let completed = lastTurnCompletedAt, completed >= turn.timestamp { return }
        switch turn.phase {
        case .started:
            lastTurnCompletedAt = nil
            clearDoneCelebration()
            activityState = .running
        case .completed, .aborted:
            activityState = .idle
            lastTurnCompletedAt = turn.phase == .completed ? turn.timestamp : nil
        }
        syncRunningStamp()
        if turn.phase != .started { lastTurnEndedAt = turn.timestamp }
    }

    /// Fast cadence while the tab is active/recently outputting; after a few
    /// quiet ticks the shared monitor stretches it to `idleInterval` (a burst
    /// of PTY output immediately pulls it back via `notePTYOutput`).
    static let foregroundProbeInterval: Duration = .milliseconds(1500)
    static let foregroundProbeFastInterval: TimeInterval = 1.5
    static let foregroundProbeIdleInterval: TimeInterval = 6.0

    /// Scheduling state owned by `ForegroundActivityMonitor`: when this
    /// session's next probe is due. `nil` until `startForegroundActivityProbe`
    /// registers the session.
    @ObservationIgnored var nextForegroundProbeAt: Date?
    /// Consecutive quiet probe results; drives the adaptive cadence.
    @ObservationIgnored private var quietProbeTicks = 0
    /// Timestamp of the newest probe sample committed; out-of-order (older)
    /// completions from the background sample queue are dropped.
    @ObservationIgnored private var foregroundProbeAppliedAt: Date?

    /// Foreground pid most recently passed to `AgentProcessSniffer.identify`.
    /// A pid's argv cannot change while it lives, so re-sniffing the same
    /// process every tick (and rebuilding `AgentTemplate.all` each time) was
    /// wasted main-thread work; cleared whenever the foreground returns to
    /// the shell so a same-pid `exec` into an agent is still detected.
    @ObservationIgnored private var lastSniffedForegroundPid: pid_t?

    /// True while `agent` was promoted from a plain shell at runtime (hook
    /// upgrade or foreground sniff) rather than spawned from an agent
    /// template. Such a promotion is undone when the shell command finishes:
    /// a missing `ended` event (killed agent, alias-shadowed wrapper,
    /// hook-less TUI) must not leave the tab a live agent forever — that is
    /// what made the menu-bar count only ever grow.
    @ObservationIgnored private(set) var promotedFromShell = false

    /// Foreground pid the sniffer promoted this tab to (nil for hook
    /// promotions). Lets the probe notice the sniffed agent leaving the
    /// foreground without depending on OSC 133.
    @ObservationIgnored private var sniffPromotedPid: pid_t?

    /// Shell template the tab had before a runtime promotion (default
    /// Terminal, or a TerminalPreset). Restored on revert so a preset tab
    /// keeps its id / extra cwd instead of collapsing to a plain Terminal.
    @ObservationIgnored private var promotedFromTemplate: AgentTemplate?

    /// Record that a runtime event promoted a plain-shell tab to `agent`.
    /// `restoring` is the shell template to put back when the promotion reverts.
    func notePromotedFromShell(restoring template: AgentTemplate) {
        promotedFromTemplate = template
        promotedFromShell = true
        sniffPromotedPid = nil
    }

    /// Forget runtime-promotion bookkeeping (an agent ended or was reverted).
    func clearPromotionTracking() {
        promotedFromShell = false
        sniffPromotedPid = nil
        promotedFromTemplate = nil
    }

    /// The shell template an `ended` event should restore after a runtime
    /// promotion, or nil when the tab was not promoted from a shell.
    var promotionRestoreTemplate: AgentTemplate? {
        promotedFromShell ? (promotedFromTemplate ?? .terminal) : nil
    }

    /// Promote a plain-shell tab to the agent process the foreground sniffer
    /// identified. Same effect as a hook upgrade; kept as a method so the
    /// probe path and tests drive one implementation.
    func adoptSniffedAgent(_ detected: AgentTemplate, pid: pid_t) {
        guard agent.isShell else { return }
        promotedFromTemplate = agent
        agent = detected
        transientAgent = detected
        restoredDisplayAgent = nil
        lastAgentId = detected.id
        promotedFromShell = true
        sniffPromotedPid = pid
        refreshModelReadout()
        onPersistableChange?()
    }

    /// Undo a runtime promotion once the promoted agent is gone (command
    /// finished / foreground returned to the shell). `lastAgentId` keeps the
    /// display memory; `agent` goes back to the shell template it had (preset
    /// or `.terminal`) so the tab stops counting as a live agent.
    @discardableResult
    func revertPromotedAgentToShell() -> Bool {
        guard promotedFromShell else { return false }
        let restore = promotedFromTemplate ?? .terminal
        clearPromotionTracking()
        guard !agent.isShell else { return true }
        agent = restore
        transientAgent = nil
        restoredDisplayAgent = nil
        // A hook-less TUI can die mid-turn without sending its CLEAR: drop the
        // live declarations with the agent or the shell tab keeps reading
        // 运行中 / 等待中 forever after the safety-net revert.
        programStatusPhase = nil
        programStatusMessage = nil
        tabStatusPhase = nil
        activityState = .idle
        syncRunningStamp()
        refreshModelReadout()
        onPersistableChange?()
        return true
    }

    /// Cached `ForegroundActivityProbe.read` result + the probe tick it was
    /// sampled on. `KERN_PROC_PID` name lookups are skipped while the
    /// foreground pid stays the same (re-checked every 4 ticks to notice a
    /// same-pid `exec`), so an idle shell tab costs zero syscalls on most
    /// 1.5s ticks instead of one name lookup per tick per tab.
    @ObservationIgnored private var foregroundReadingCache: (
        pid: pid_t,
        reading: ForegroundActivityProbe.Reading,
        tick: Int
    )?
    @ObservationIgnored private var foregroundProbeTick = 0

    /// Ledger generation last read while learning this tab's DSH session id.
    /// dsh-tui rewrites `session-mounts.json` on every mount change, so an
    /// unchanged stamp means there is nothing to re-parse.
    @ObservationIgnored private var dshLedgerStamp: String?

    /// Learn which dsh-tui session this tab is driving.
    ///
    /// dsh-tui publishes `pid → session ids` to a cross-process ledger but
    /// never tells the terminal which conversation it opened, so a relaunch
    /// could only ever say `--continue` — "resume the newest session here",
    /// which every tab of one workspace resolves identically, leaving all but
    /// the first refused as "mounted by another TUI terminal". The ledger's
    /// pid, however, is on THIS tab's pty, and every process on a pty belongs
    /// to exactly one tab (`SessionProcessScanner`) — that intersection names
    /// the conversation with no vendor hook and no output parsing.
    ///
    /// The id lands in `conversationId`, which is what the next launch resumes
    /// by exact id, and is persisted from there. Cheap to poll: one `stat`
    /// per tick, a parse only when the ledger actually moved.
    func refreshDshSessionId() {
        guard displayAgent.launchesDshTui else { return }
        let stamp = DshMountLedger.contentStamp()
        guard stamp != dshLedgerStamp else { return }
        guard let foregroundPid = engine.foregroundPid, foregroundPid > 0 else { return }
        dshLedgerStamp = stamp
        let ids = DshMountLedger.sessionIds(forTerminalOf: foregroundPid)
        guard let id = Self.preferredDshSessionId(ids, keeping: conversationId) else { return }
        guard conversationId != id else { return }
        conversationId = id
        // The per-task model is resolved through the conversation id, so the
        // readout only becomes task-accurate once the id lands.
        refreshModelReadout()
        // A session exists, so the task has content worth archiving — the same
        // call `spawnSession` makes for a resumed conversation.
        hasMeaningfulActivity = true
        onPersistableChange?()
    }

    /// A tab drives one session. When the ledger names several (a backgrounded
    /// agent-view session stays mounted beside the live one) the known id wins:
    /// flipping the resume target on every snapshot is worse than a stale one,
    /// and `/resume` inside the TUI re-publishes the new id anyway.
    static func preferredDshSessionId(_ ids: [String], keeping current: String?) -> String? {
        if let current, ids.contains(current) { return current }
        return ids.sorted().first
    }

    func startForegroundActivityProbe() {
        ForegroundActivityMonitor.shared.register(self)
    }

    /// Runs one foreground probe tick and returns the delay until the next one.
    /// Called by the shared `ForegroundActivityMonitor` instead of one sleep
    /// loop per session, so idle sessions back off to 6s and cost no sleepers.
    /// Value snapshot handed to the background sample queue: everything
    /// `probeForegroundActivity` learns from syscalls (process name, CPU
    /// samples, tty mode) is computed off the main thread from this request.
    struct ForegroundProbeRequest: Sendable {
        let tick: Int
        let now: Date
        let probeApplies: Bool
        let foregroundPid: pid_t?
        let commandInFlight: Bool
        let lastOutputAt: Date?
        let cachedReading: ForegroundActivityProbe.Reading?
        let computesWork: Bool
    }

    struct ForegroundProbeSample: Sendable {
        let reading: ForegroundActivityProbe.Reading?
        let work: ForegroundActivityProbe.Work
    }

    /// Main-actor half of a probe tick: reads the session's current state and
    /// decides what the background sample needs. Cheap — no process scan.
    func beginForegroundProbe(now: Date = Date()) -> ForegroundProbeRequest {
        // Re-read the agent each tick: a hook can promote a Terminal tab
        // mid-flight (user typed `claude`), and from that moment the probe must
        // hand the state back to the hooks.
        //
        // `readWorking` (not `read`): a TUI like dsh-tui keeps the foreground
        // for its whole life and goes quiet between replies — CPU movement is
        // what separates "streaming an answer" from "waiting for the next
        // prompt". The PTY's foreground process is the one thing that cannot
        // be aliased away, so its argv is sniffed when a non-shell pid takes
        // the foreground (cached until the pid changes).
        foregroundProbeTick &+= 1
        let tick = foregroundProbeTick
        let rawForegroundPid = engine.foregroundPid
        // A sniff-promoted agent whose foreground is back on the shell has
        // exited: drop the promotion so the tab stops counting as live even
        // when the shell emits no command-finished event (bash). Checked
        // against the raw pid BEFORE `probeApplies`: a sniffed hook-backed
        // agent (claude) turns `probeApplies` off, and gating on that left the
        // revert dead for exactly the bash case this safety net exists for.
        if !agent.isShell, promotedFromShell, sniffPromotedPid != nil,
           let shellPid = shellControlPID, rawForegroundPid == shellPid {
            revertPromotedAgentToShell()
        }
        let probeApplies = agent.isShell || !usesHookLifecycle
        let foregroundPid = probeApplies ? rawForegroundPid : nil
        // `KERN_PROC_PID` name lookups are skipped while the foreground pid
        // stays the same (re-checked every 4 ticks to notice a same-pid
        // `exec`), so an idle shell tab costs zero syscalls on most 1.5s ticks.
        var cachedReading: ForegroundActivityProbe.Reading?
        if probeApplies, let pid = foregroundPid, pid > 0,
           let cached = foregroundReadingCache,
           cached.pid == pid,
           tick - cached.tick < 4 {
            cachedReading = cached.reading
        }
        // `agent.isShell || !usesHookLifecycle`, not `displayAgent.isShell`:
        // a tab sniffed into a hook-less agent keeps its CPU-based liveness
        // probe — that agent has no hooks to report running/quiet for it.
        let commandInFlight = agent.isShell
            && shellCommandActive
            && effectiveRemoteHost == nil
        return ForegroundProbeRequest(
            tick: tick,
            now: now,
            probeApplies: probeApplies,
            foregroundPid: foregroundPid,
            commandInFlight: commandInFlight,
            lastOutputAt: lastPTYOutputAt,
            cachedReading: cachedReading,
            computesWork: agent.isShell || !usesHookLifecycle
        )
    }

    /// Background-safe half: only syscalls, no session state. Runs on the
    /// foreground-activity monitor's utility queue.
    nonisolated static func sampleForegroundProbe(
        _ request: ForegroundProbeRequest
    ) -> ForegroundProbeSample {
        let reading: ForegroundActivityProbe.Reading?
        if request.probeApplies {
            if let pid = request.foregroundPid, pid > 0 {
                reading = request.cachedReading ?? ForegroundActivityProbe.read(foregroundPid: pid)
            } else {
                reading = .unknown
            }
        } else {
            reading = nil
        }
        let work: ForegroundActivityProbe.Work = request.computesWork
            ? ForegroundActivityProbe.readWorking(
                foregroundPid: request.foregroundPid,
                commandInFlight: request.commandInFlight,
                lastOutputAt: request.lastOutputAt,
                now: request.now,
                reading: reading
            )
            : .quiet
        return ForegroundProbeSample(reading: reading, work: work)
    }

    /// Main-actor half: commits the sampled reading and derives the next probe
    /// interval. A sample whose timestamp is older than the last applied one
    /// (an out-of-order completion) is dropped.
    @discardableResult
    func finishForegroundProbe(
        _ request: ForegroundProbeRequest,
        sample: ForegroundProbeSample,
        now: Date? = nil
    ) -> TimeInterval {
        let now = now ?? request.now
        if let last = foregroundProbeAppliedAt, request.now < last {
            return Self.foregroundProbeFastInterval
        }
        foregroundProbeAppliedAt = request.now
        let perfSpan = PerfTracer.begin("probe")
        defer { PerfTracer.end(perfSpan) }
        let foregroundReading = sample.reading
        let foregroundPid = request.foregroundPid
        if request.probeApplies {
            if let pid = foregroundPid, pid > 0 {
                if request.cachedReading == nil, let reading = foregroundReading {
                    foregroundReadingCache = (pid: pid, reading: reading, tick: request.tick)
                }
            } else {
                foregroundReadingCache = nil
            }
        }
        if agent.isShell {
            if foregroundReading == .busy, let pid = foregroundPid, pid > 0 {
                if lastSniffedForegroundPid != pid {
                    lastSniffedForegroundPid = pid
                    if let detected = AgentProcessSniffer.identify(
                        pid: pid,
                        templates: AgentTemplate.all
                    ),
                       transientAgent?.id != detected.id {
                        // Promote the tab itself, not just its badge — the same
                        // thing a hook-backed agent's `running` does. Without the
                        // promotion `agentId` stays `terminal` and the next launch
                        // spawns a bare shell instead of resuming the agent.
                        adoptSniffedAgent(detected, pid: pid)
                    }
                }
            } else {
                // Back at a prompt (or no readable foreground yet): forget the
                // cached pid so a same-pid `exec` into an agent is sniffed on
                // the next tick.
                lastSniffedForegroundPid = nil
            }
        }
        // `agent.isShell || !usesHookLifecycle`, not `displayAgent.isShell`:
        // a tab sniffed into a hook-less agent keeps its CPU-based liveness
        // probe — that agent has no hooks to report running/quiet for it.
        refreshDshSessionId()
        let commandInFlight = agent.isShell
            && shellCommandActive
            && effectiveRemoteHost == nil
        // Re-evaluate the gate: a sniff promotion above may have just moved a
        // shell tab onto a hook-backed agent, which hands liveness to hooks.
        let reading = (agent.isShell || !usesHookLifecycle)
            ? sample.work
            : .quiet
        switch reading {
        case .working:
            quietCommandSince = nil
            if foregroundServing { foregroundServing = false }
            if !foregroundBusy {
                foregroundBusy = true
                syncRunningStamp()
            }
        case .quietCommand:
            if !foregroundBusy {
                foregroundBusy = true
                syncRunningStamp()
            }
            let since = quietCommandSince ?? now
            if quietCommandSince == nil { quietCommandSince = since }
            let serving = ForegroundActivityProbe.isServing(quietSince: since, now: now)
            if foregroundServing != serving { foregroundServing = serving }
        case .quiet:
            quietCommandSince = nil
            if foregroundServing { foregroundServing = false }
            if foregroundBusy {
                foregroundBusy = false
                syncRunningStamp()
            }
        default:
            break
        }
        // 排序粘滞态的心跳:working/quiet 翻转已在上面经 syncRunningStamp 同步,
        // 这里再补一次,让持续 quiet 的 dwell 能靠探针 tick 推进到释放。
        syncSortTier(now: now)
        // 常驻 settles into a slower probe cadence; PTY output wakes it right
        // back up (`notePTYOutput`), and a busy tick flips it back to active.
        if foregroundServing {
            quietProbeTicks = 0
            return Self.foregroundProbeIdleInterval
        }
        let recentlyOutput = lastPTYOutputAt.map { now.timeIntervalSince($0) < 3 } ?? false
        let active = reading == .working
            || foregroundBusy
            || commandInFlight
            || foregroundReading == .busy
            || recentlyOutput
        if active {
            quietProbeTicks = 0
            return Self.foregroundProbeFastInterval
        }
        quietProbeTicks += 1
        return quietProbeTicks >= 4
            ? Self.foregroundProbeIdleInterval
            : Self.foregroundProbeFastInterval
    }

    /// Runs one foreground probe tick and returns the delay until the next one.
    /// Called by the shared `ForegroundActivityMonitor` instead of one sleep
    /// loop per session, so idle sessions back off to 6s and cost no sleepers.
    func probeForegroundActivity(now: Date = Date()) -> TimeInterval {
        let request = beginForegroundProbe(now: now)
        return finishForegroundProbe(request, sample: Self.sampleForegroundProbe(request), now: now)
    }

    /// Empty / whitespace input via `renameTab` clears this back to `nil` so
    /// the tab title resumes showing its stable birth name.
    var customTitle: String?
    /// The stable name this task was BORN with ("Terminal 3", "Claude Code").
    /// Assigned once at creation and never re-numbered: deleting Terminal 1
    /// must not turn Terminal 2 into Terminal 1. Overridden by a user rename
    /// or a title an agent reports for its conversation; persisted so a
    /// relaunch keeps the same name.
    var assignedTitle: String?
    /// The first user prompt, captured from the agent's `UserPromptSubmit`
    /// hook. It names the task without touching `customTitle`, so a user
    /// rename wins and clearing that rename falls back here. Set once — later
    /// prompts in the same conversation must not keep renaming the row.
    /// Commands never write this: a shell-only task keeps its `assignedTitle`.
    var autoTitle: String?
    /// When the task was created. Persisted: 创建顺序 must survive a relaunch
    /// instead of collapsing to the restore order.
    var createdAt: Date
    /// Last time the task was touched — focused, renamed, pinned, or an agent
    /// event landed on it. It is the *fallback* for a row's time: a task that
    /// never ended a turn (a shell tab that only ever sat at its prompt) has no
    /// 结束时间, and this is the honest answer left. Persisted so a week-old
    /// list does not read as "today" after every launch.
    var lastActivityAt: Date

    /// The main task this session was split out of. `nil` = the session owns
    /// its page (a main task); non-nil = a side task, drawn indented under
    /// its parent in the sidebar. One level only — `splitPane` re-parents a
    /// split of a side task to that side task's own parent, so the tree never
    /// grows a third level. Persisted through `PersistedTab.parentId`.
    var parentId: UUID?
    /// What a side task is for. `nil` on main tasks. Persisted as a raw
    /// string, so an older build reading a newer state.json keeps the task
    /// and just loses the badge.
    var kind: TaskKind?
    /// Set the moment the task is archived: the session is on its way out of
    /// the pane tree and its record now lives in `Workspace.archivedTasks`.
    /// Runtime-only guard against a second archive pass — the durable record
    /// carries its own timestamp.
    var archivedAt: Date?

    /// User pinned this task to the top of its sibling list — the prototype's
    /// `.task-row.pinned`. A pinned row draws the violet pin mark and sorts
    /// above its unpinned siblings; the order inside each bucket stays the
    /// manual one. Cleared on archive. Persisted as an optional flag.
    var isPinned: Bool = false

    /// Has this task ever produced content worth resuming? Not "any
    /// interaction": merely opening a tab, typing a few characters, or running
    /// `cd`/`ls` does NOT set it. Agent events, a non-navigation command, a
    /// rename, or resuming a conversation do. Only meaningful tasks get an
    /// 已归档 record, so the archive never fills with empty shells.
    var hasMeaningfulActivity = false

    /// `true` for a task split out of another one.
    var isSideTask: Bool { parentId != nil }
    /// Title the running program set via `OSC 0` / `OSC 2` (libghostty's
    /// `GHOSTTY_ACTION_SET_TITLE`) — e.g. the `user@host:dir` an `ssh` remote
    /// shell emits. Runtime-only, never persisted. The shell wrapper re-emits
    /// the cwd as the title each prompt (`_ygbx_title_pwd`), which the path
    /// filter in `onTitleChange` maps back to `nil` — so a leftover `ssh` /
    /// TUI title can't outlive the program once control returns to the prompt.
    /// Mutate via `applyTerminalTitle` — every raw write invalidates the tab
    /// bar + sidebar row + agent panel, so the write path must stay throttled.
    var terminalTitle: String?

    /// Fired when a field the state file carries changed from inside the
    /// probe (the sniffed agent identity). `WorkspaceStore` wires this to
    /// `scheduleSave`; without it the change lives and dies in memory, and a
    /// relaunch has nothing to restore.
    @ObservationIgnored var onPersistableChange: (() -> Void)?

    /// Throttle window for `applyTerminalTitle` (#51). A program can re-emit
    /// OSC 0/2 at output speed (a TUI ticking a token counter into the title
    /// every chunk); unthrottled, each write re-lays-out every observing
    /// surface and sustained streaming pegs a core on SwiftUI layout.
    static let terminalTitleThrottle: Duration = .milliseconds(250)
    @ObservationIgnored private var terminalTitleFlushTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTerminalTitle: String?
    @ObservationIgnored private var lastTerminalTitleApply: ContinuousClock.Instant?

    /// Leading + trailing throttle around `terminalTitle`. The first write
    /// after a quiet gap lands synchronously (one-shot titles — an ssh
    /// banner, a TUI's startup title — keep the old immediate behavior, and
    /// the existing synchronous tests stay honest); writes inside the window
    /// park and the LAST parked value lands at the window's tail, so a burst
    /// can never drop its final title.
    func applyTerminalTitle(_ next: String?) {
        if terminalTitleFlushTask != nil {
            pendingTerminalTitle = next
            return
        }
        let now = ContinuousClock.now
        if let last = lastTerminalTitleApply, now - last < Self.terminalTitleThrottle {
            pendingTerminalTitle = next
            terminalTitleFlushTask = Task { @MainActor [weak self] in
                // Tolerance: the throttle is jitter-insensitive, so let the
                // kernel coalesce the wakeup instead of firing a tight timer.
                try? await Task.sleep(
                    until: last + Self.terminalTitleThrottle,
                    tolerance: .milliseconds(50),
                    clock: .continuous
                )
                guard let self else { return }
                self.terminalTitleFlushTask = nil
                let value = self.pendingTerminalTitle
                self.pendingTerminalTitle = nil
                self.commitTerminalTitle(value)
            }
            return
        }
        commitTerminalTitle(next)
    }

    /// Same-value applies must not advance `lastTerminalTitleApply`: no write
    /// happened, so no throttle window opens and the next real change stays
    /// synchronous (the wrapper's per-prompt cwd re-emit maps to an unchanged
    /// nil every prompt). Both the leading write and the trailing flush share
    /// this gate — the invariant must not fork between them.
    private func commitTerminalTitle(_ value: String?) {
        guard terminalTitle != value else { return }
        terminalTitle = value
        lastTerminalTitleApply = ContinuousClock.now
    }
    /// Last resumable conversation id this tab's agent reported. Persisted
    /// via `PersistedTab.conversationId` so the next ygbx launch can resume
    /// where the user left off. Per-Session because each tab owns its own
    /// conversation and `YGBX_CLI_SURFACE_ID` routes hook payloads precisely.
    var conversationId: String?
    /// The conversation id this spawn ACTUALLY resumed with, nil for a fresh
    /// launch. Distinct from `conversationId` (which persists even while the
    /// resume *setting* is off) — `spawnSession` records the value that
    /// reached the command line, mirroring `makeSessionConfig`'s ssh/prompt
    /// drops, so `wireSessionCallbacks` consumers (Codex usage monitor)
    /// don't have to re-derive any gate. Runtime-only.
    var resumedConversationId: String?
    /// Exit status of the most recent command — populated from libghostty's
    /// `OSC 133;D` event. `nil` until the shell reports its first finish (or
    /// when it omits the exit field). Not persisted: each launch starts fresh.
    var lastCommandExit: Int?
    /// Wall-clock duration of the most recent command in seconds. Same source
    /// as `lastCommandExit`; `nil` until first OSC 133;D arrives.
    var lastCommandDuration: TimeInterval?
    /// Shell-reported command line paired with `lastCommandExit`. The zsh/fish
    /// preexec hooks emit it as a `CommandMarker` on the same byte stream as
    /// the OSC 133 result, so the text is captured at the shell boundary
    /// (history expansion and edits included) and can never arrive after the
    /// result it labels.
    ///
    /// This live value is the text the shell accepted, and the copy that
    /// reaches disk (`PersistedTab.lastCommandText`) is byte-identical — it is
    /// what makes 「填入」 work after a relaunch, so nothing rewrites it.
    var lastCommandText: String?
    /// The most recently EXECUTED command line, booked the moment the shell's
    /// preexec reports it (`ygbx-command:`). Unlike `lastCommandText` (cleared
    /// on the next keystroke to pair with the next result) and
    /// `lastCompletedCommand` (only written when `OSC 133;D` reports an exit),
    /// this survives input races and commands that never send a usable `D` —
    /// so 「重放上一条命令」 always offers the newest command that actually
    /// ran, whether it finished normally, was interrupted with Ctrl-C, or is
    /// still in flight. Runtime-only, like the snapshot it backs.
    var lastExecutedCommand: String?

    var shellControlPID: pid_t?
    private var shellCommandRunning = false
    /// True while the replay widget is fetching / evaluating a command — lets
    /// the command-marker handler tell the widget's own `ygbx-command:` apart
    /// from a user-typed preexec.
    var isReplayWidgetRunning: Bool { shellCommandRunning }
    /// True while a shell-control replay (`eval` inside the zle widget) is
    /// running. That path bypasses zsh's preexec, so no `ygbx-command:` title
    /// or OSC 133 boundary reaches us; this flag pairs with
    /// `shellCommandActive` so the replay opens the command boundary on
    /// `takeShellCommand` and closes it again on the widget's `finished`
    /// marker instead of letting a quiet long-running process settle to idle.
    @ObservationIgnored private var replayedCommandActive = false
    /// True while the command boundary belongs to a replay widget whose shell
    /// emits `ygbx-command:` but no `133;D` (bash / fish `eval`): the widget's
    /// own `finished` marker must close it. A typed line's preexec clears it
    /// so a stale `finished` can never close the next real command's boundary.
    @ObservationIgnored private var replayWidgetOwnsBoundary = false
    @ObservationIgnored private var pendingShellCommand: (command: String, deadline: ContinuousClock.Instant)?
    /// True while the shell's line editor is actually reading keys. zsh
    /// announces that from a `zle-line-init` widget (the `zle` marker). The
    /// `available` marker fires in `precmd`, BEFORE the prompt is drawn and
    /// before ZLE switches the tty to raw mode: the trigger written in that
    /// gap is echoed by the line discipline as a literal `^X^_` and then
    /// dropped when ZLE changes modes, so the replay showed `^X^_` and ran
    /// nothing. Runtime-only.
    @ObservationIgnored private var shellZleReady = false
    /// Whether this shell has ever sent the `zle` marker. zsh with the
    /// zle-line-init hook does; bash, fish and an older wrapper rc never will,
    /// and for them `available` stays the only gate (the old behaviour).
    @ObservationIgnored private var shellAnnouncesZle = false
    /// How many times the shell's widget successfully fetched a pending
    /// command over the hook socket. This is the replay receipt: a trigger
    /// that never bumps it never reached the shell (dead socket, missing
    /// binding, …), so the UI can say so instead of leaving the click silent.
    @ObservationIgnored private(set) var shellCommandFetchCount = 0
    /// A 「重放」 the user asked for while the shell was busy (an agent or a
    /// command owned the foreground). Held in a single slot: replay means "run
    /// that one again", so the newest intent wins and we never fire a stack of
    /// stale commands minutes later. Released the moment the shell reports it
    /// is back at the prompt. Runtime-only, like the pending slot.
    @ObservationIgnored private var queuedReplayCommand: String?
    /// A saved command placed in a fresh tab (`.newTab` placement) waiting
    /// for that tab's shell to finish its handshake. Unlike a replay this
    /// never submits on its own: `CommandInsert.deliver` types the text (and
    /// presses only the key tokens the command itself carries, which already
    /// passed the fill sheet). One slot, newest wins; the deadline drops a
    /// command whose shell never reports ready so it cannot resurface at an
    /// unrelated prompt minutes later. Runtime-only.
    @ObservationIgnored private var pendingSavedCommand: PendingSavedCommand?
    /// One queued saved command: text + fill values + whether it runs
    /// (`▶ 运行`) or is only typed (fill-only), plus the command id a run
    /// writes its result back to.
    private struct PendingSavedCommand {
        var command: String
        var values: [String: String]
        var submit: Bool
        var runId: UUID?
        var deadline: ContinuousClock.Instant
    }
    /// 原型 07「▶ 运行」: the saved command currently awaiting its shell
    /// finish, so exit code + duration can be written back to the shelf.
    /// Runtime-only. Paired with the expected command line + a deadline so a
    /// later unrelated command's finish can never write into this command.
    @ObservationIgnored var pendingSavedRunId: UUID?
    @ObservationIgnored private var pendingSavedRunExpectedText: String?
    @ObservationIgnored private var pendingSavedRunDeadline: ContinuousClock.Instant?
    /// How long a queued saved command waits for the prompt before giving up.
    @ObservationIgnored var pendingSavedCommandLifetime: Duration = .seconds(10)
    /// Grace window after a non-ZLE `available` before treating the shell as
    /// bash/fish. A fresh zsh tab's first `available` (precmd) fires before
    /// the prompt is drawn and before its `zle` marker; typing in that gap is
    /// echoed and swallowed. `.zle` releases at once; this timer only covers
    /// shells that will never send one.
    @ObservationIgnored var pendingSavedCommandGrace: Duration = .milliseconds(120)
    @ObservationIgnored private var pendingSavedReleaseTask: Task<Void, Never>?
    /// Watchdog for a stop-and-replay: SIGTERM fallback when the Ctrl-C the
    /// interrupt path wrote to the PTY was trapped or ignored.
    @ObservationIgnored private var interruptEscalationTask: Task<Void, Never>?
    /// How long SIGINT gets before the interrupt escalates. Injectable so
    /// tests can pin either side of the timeout without waiting seconds.
    @ObservationIgnored var replayInterruptEscalationDelay: Duration = .seconds(3)
    /// How the escalation kills. Default SIGTERMs the whole foreground
    /// process group (a pipeline dies together, like Ctrl-C would), falling
    /// back to the single pid when the group can't be read or is our own.
    /// Injectable so tests never kill real processes.
    @ObservationIgnored var replayForegroundTerminator: @MainActor (pid_t) -> Void = { pid in
        let pgid = getpgid(pid)
        if pgid > 0, pgid != getpgrp() {
            killpg(pgid, SIGTERM)
        } else {
            kill(pid, SIGTERM)
        }
    }

    var canRunShellCommand: Bool {
        guard let shellControlPID, effectiveRemoteHost == nil, !shellCommandRunning,
              pendingShellCommand.map({ ContinuousClock.now >= $0.deadline }) ?? true else { return false }
        // A shell that announces ZLE is only ready once ZLE is reading keys;
        // between `available` (precmd) and `zle` (line-init) the tty is still
        // cooked and the trigger would be echoed and swallowed.
        if shellAnnouncesZle, !shellZleReady { return false }
        return engine.foregroundPid == shellControlPID
    }

    /// How a shell replay wakes the line editor. Production writes to the
    /// shell's `zle -F` FIFO (no PTY bytes, so no cooked-mode echo); false
    /// means no listener and the caller falls back to the legacy key sequence.
    /// Injectable so tests can pin either path without touching real FIFOs.
    @ObservationIgnored
    var shellWakeSender: @MainActor (pid_t) -> Bool = { pid in
        ShellCommandIntegration.wake(shellPID: pid)
    }

    /// How `canTypeIntoTerminal` recognises an agent TUI holding the
    /// foreground. Injectable so tests can name a foreground agent without
    /// spawning a real process.
    @ObservationIgnored
    var foregroundAgentDetector: @MainActor (pid_t) -> Bool = { pid in
        AgentProcessSniffer.identify(pid: pid, templates: AgentTemplate.all) != nil
    }

    /// Whether plain text can be typed at whatever currently owns the
    /// terminal: the shell sitting at its prompt, OR a known agent TUI
    /// holding the foreground (its composer is an input line of its own).
    /// Saved commands use this instead of `canRunShellCommand`: "type the
    /// text, the user presses Return" holds just as well inside an agent
    /// conversation. A plain foreground command / unknown program stays
    /// refused so the text is never fed into something that would act on it.
    var canTypeIntoTerminal: Bool {
        if canRunShellCommand { return true }
        guard effectiveRemoteHost == nil, !shellCommandRunning,
              let foregroundPid = engine.foregroundPid, foregroundPid > 0 else { return false }
        return foregroundAgentDetector(foregroundPid)
    }

    @discardableResult
    func runShellCommand(_ command: String, now: ContinuousClock.Instant = .now) -> Bool {
        guard let shellControlPID, canRunShellCommand,
              let command = YgbxHookKit.normalizedShellCommand(command) else { return false }
        pendingShellCommand = (command, now + .seconds(1))
        // Wake the line editor over its fd listener first: nothing is written
        // to the PTY, so the cooked/precmd window can no longer echo a literal
        // ^X^_ onto the input line. Only shells without the listener (bash,
        // fish, an older wrapper rc) fall back to the control-key trigger,
        // where the existing available/zle marker gate still applies.
        if !shellWakeSender(shellControlPID) {
            engine.sendInput(ShellCommandIntegration.keySequence)
        }
        return true
    }

    /// Types `command` into the shell's input line WITHOUT running it — the user
    /// presses Return themselves.
    ///
    /// This is the shape every 「重新执行」 affordance uses. A rerun is a click
    /// on text the user may not remember typing (it can predate a relaunch), and
    /// the shell's line editor is the one place where the exact text is visible,
    /// editable and still cancellable before anything happens. Same prompt gate
    /// as `runShellCommand`: with a program in the foreground the text would
    /// land inside it instead of at the prompt.
    ///
    /// `normalizedShellCommand` also guarantees no newline survives, so the
    /// insertion can never execute on arrival — a multi-line paste would.
    @discardableResult
    func insertCommand(_ command: String, allowingAgentForeground: Bool = false) -> Bool {
        guard let command = YgbxHookKit.normalizedShellCommand(command) else { return false }
        guard allowingAgentForeground ? canTypeIntoTerminal : canRunShellCommand else { return false }
        engine.sendInput(command)
        return true
    }

    /// Result of a 「重放」 request, so the UI can tell the user what actually
    /// happened — an empty menu click is worse than an honest "queued" hint.
    enum ReplayDisposition: Equatable {
        /// The shell was at the prompt and the command was sent immediately.
        case executedNow
        /// The shell was busy; the command waits for the next prompt.
        case queued
        /// The shell was busy and a stop signal (Ctrl-C, escalating to
        /// SIGTERM) was sent to whatever owns the foreground; the command
        /// waits for the prompt that interrupt produces.
        case interrupting
        /// No shell integration installed (no hook can fetch the command).
        case unavailable
    }

    /// Run `command` now if the shell is at the prompt, otherwise hold it until
    /// the shell reports `available` again. This is the one path that presses
    /// Return on the user's behalf — callers must have already cleared any
    /// destructive-command confirmation (see `ShellCommandRisk`).
    ///
    /// With `interruptingForeground`, a busy shell's foreground gets a stop
    /// signal first (see `interruptForeground`), so the replay lands on the
    /// prompt that interrupt produces instead of waiting on the running
    /// program's own schedule.
    ///
    /// Remote shells are refused: the control protocol deliberately rejects
    /// injected commands there, so queueing would only strand one that can
    /// never be fetched.
    @discardableResult
    func requestReplay(_ command: String, interruptingForeground: Bool = false) -> ReplayDisposition {
        guard shellControlPID != nil, effectiveRemoteHost == nil,
              let normalized = YgbxHookKit.normalizedShellCommand(command) else { return .unavailable }
        if canRunShellCommand {
            return runShellCommand(normalized) ? .executedNow : .unavailable
        }
        // Agent owns the foreground / a command is still running. Hold the
        // raw-normalized command and let the prompt marker release it.
        queuedReplayCommand = normalized
        if interruptingForeground, interruptForeground() { return .interrupting }
        return .queued
    }

    /// Ctrl-C into the PTY: the tty's line discipline delivers SIGINT to the
    /// whole foreground process group. Only aimed when a program (not the
    /// shell itself) owns the foreground — at a prompt the bytes would merely
    /// paint `^C` on the user's line. Returns false when there is nothing
    /// interruptible to aim at, leaving the plain queue semantics intact.
    @discardableResult
    private func interruptForeground() -> Bool {
        guard let target = engine.foregroundPid, target > 0,
              target != shellControlPID else { return false }
        engine.sendInput(ShellCommandIntegration.interruptSequence)
        armInterruptEscalation(target: target)
        return true
    }

    /// Some programs trap or ignore SIGINT (TUIs especially). If the same
    /// process still owns the foreground when the window closes, escalate to
    /// SIGTERM. Never re-aim at a newer pid: the user may have started
    /// something else, and a drained queue cancels this task outright.
    private func armInterruptEscalation(target: pid_t) {
        interruptEscalationTask?.cancel()
        let delay = replayInterruptEscalationDelay
        interruptEscalationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled,
                  self.queuedReplayCommand != nil,
                  self.engine.foregroundPid == target else { return }
            self.replayForegroundTerminator(target)
        }
    }

    /// True when a replay is waiting for the shell to come back to the prompt.
    /// Read-only view for the UI and for tests — never mutates.
    var hasQueuedReplay: Bool { queuedReplayCommand != nil }

    /// Release a queued replay when the shell reaches a prompt. Called from the
    /// `.available` marker handler. Safe to call repeatedly: a successful send
    /// clears the slot, so a second marker is a no-op.
    @discardableResult
    private func drainQueuedReplay() -> Bool {
        guard let queued = queuedReplayCommand, canRunShellCommand else { return false }
        guard runShellCommand(queued) else { return false }
        queuedReplayCommand = nil
        // The prompt arrived — a stop-and-replay that already released must
        // not SIGTERM whatever the user starts next under a recycled pid.
        interruptEscalationTask?.cancel()
        return true
    }

    /// True while a saved command is waiting for a fresh tab's prompt.
    var hasPendingSavedCommand: Bool { pendingSavedCommand != nil }

    /// Arms the result write-back for a saved command launched by ▶ 运行.
    /// `expectedText` is the line handed to the shell; the finish is recorded
    /// only if the shell reports that same line.
    func armPendingSavedRun(id: UUID, expectedText: String, now: ContinuousClock.Instant = .now) {
        pendingSavedRunId = id
        pendingSavedRunExpectedText = expectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        // A generous ceiling: a long build still reports; an abandoned arm
        // cannot outlive the session's usefulness.
        pendingSavedRunDeadline = now + .seconds(3600)
    }

    func clearPendingSavedRun() {
        pendingSavedRunId = nil
        pendingSavedRunExpectedText = nil
        pendingSavedRunDeadline = nil
    }

    /// Consumes the pending run at command finish. Returns the id only when
    /// the finished command matches the armed line and the arm has not
    /// expired; any finish (matched or not) clears the arm, so an un-reported
    /// run cannot swallow the next command's result.
    @discardableResult
    func consumePendingSavedRun(matching text: String?, now: ContinuousClock.Instant = .now) -> UUID? {
        guard let id = pendingSavedRunId else { return nil }
        let expected = pendingSavedRunExpectedText
        let deadline = pendingSavedRunDeadline
        clearPendingSavedRun()
        if let deadline, now >= deadline { return nil }
        if let expected,
           expected != (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) {
            return nil
        }
        return id
    }

    /// Hold a saved command until `session` can take input (a tab opened for
    /// `.newTab` placement has not handshaked yet). Delivered immediately when
    /// the terminal is already ready. Returns false only when the slot could
    /// not be armed at all.
    @discardableResult
    func queueSavedCommand(
        _ command: String,
        values: [String: String] = [:],
        submit: Bool = false,
        runId: UUID? = nil,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        pendingSavedCommand = PendingSavedCommand(
            command: command,
            values: values,
            submit: submit,
            runId: runId,
            deadline: now + pendingSavedCommandLifetime
        )
        _ = drainPendingSavedCommand(now: now)
        return true
    }

    /// Release a queued saved command once the terminal can take input. Safe
    /// to call on every marker: a successful delivery clears the slot. An
    /// expired entry is dropped, and a command the delivery gate still
    /// refuses (bad plan, unsafe fragment) is discarded rather than retried
    /// forever.
    @discardableResult
    private func drainPendingSavedCommand(now: ContinuousClock.Instant = .now) -> Bool {
        guard let pending = pendingSavedCommand else { return false }
        guard now < pending.deadline else {
            pendingSavedCommand = nil
            return false
        }
        guard canTypeIntoTerminal else { return false }
        pendingSavedCommand = nil
        if pending.submit {
            return CommandInsert.run(
                pending.command,
                values: pending.values,
                on: self,
                runId: pending.runId
            )
        }
        return CommandInsert.deliver(pending.command, values: pending.values, on: self)
    }

    /// Starts the grace timer for a pending saved command on a shell that has
    /// not yet announced ZLE. `.zle` cancels it and drains immediately.
    private func armPendingSavedCommandGraceDrain() {
        guard pendingSavedCommand != nil, !shellAnnouncesZle else { return }
        pendingSavedReleaseTask?.cancel()
        let grace = pendingSavedCommandGrace
        pendingSavedReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, !Task.isCancelled,
                  self.pendingSavedCommand != nil, !self.shellAnnouncesZle else { return }
            self.pendingSavedReleaseTask = nil
            _ = self.drainPendingSavedCommand()
        }
    }

    /// A real `133;D` result closed the command boundary; forget any
    /// replay-widget ownership so the widget's trailing `finished` stays a
    /// no-op.
    func clearReplayBoundaryOwnership() {
        replayedCommandActive = false
        replayWidgetOwnsBoundary = false
    }

    /// What the sidebar's 「重新执行上一条命令」 would fill in, or nil when that
    /// row must not be drawn at all. One value carries both the gate and the
    /// text, so the UI cannot offer the action and then have nothing to hand
    /// back. (The action only TYPES the line — see `CommandInsert.fill`.)
    ///
    /// Every rejection is a state the item could not honestly act on: no
    /// snapshot (a fresh tab, a remote shell, or a result that arrived without
    /// an exit code), a shell that isn't at its prompt (an agent owns the
    /// foreground, a command is still running, integration never installed),
    /// or text the control protocol would refuse — `runShellCommand` would just
    /// return false.
    ///
    /// Runtime-only, like the snapshot it reads, with ONE deliberate exception:
    /// a command a previous process run left behind (`RestoredCommand`) is
    /// offered instead, so the row survives a relaunch.
    var rerunnableShellCommand: String? {
        guard canRunShellCommand else { return nil }
        if let text = lastCompletedCommand?.text,
           let command = YgbxHookKit.normalizedShellCommand(text) {
            return command
        }
        return restoredRerunCommand
    }

    /// The text the sidebar「重放」row runs and 「保存为常用命令」shelves.
    /// WITHOUT the shell-at-prompt gate: replay can queue while an agent owns
    /// the foreground, and saving never needs a prompt at all.
    ///
    /// Primary source is `lastExecutedCommand`, booked at the shell's preexec
    /// — i.e. the moment the command was accepted and started — so a command
    /// that finishes normally, gets Ctrl-C'd, or is still running all become
    /// the newest replay command immediately. `lastCompletedCommand` stays as
    /// the fallback (fixtures and completion-only paths), followed by the
    /// relaunch `restoredCommand`.
    ///
    /// The relaunch fallback deliberately does NOT go through
    /// `restoredRerunCommand`. A relaunch drops the live snapshot, so the
    /// verbatim line from state.json is the only honest "last command" left;
    /// gating it on `isDismissed` would silently remove both menu rows the
    /// moment the user types the first key into the new shell — before the next
    /// command has completed and repopulated `lastCompletedCommand`. Dismissing
    /// is about retiring the terminal's 「上次」 bar (it would otherwise read as
    /// current state), not about forgetting which command actually ran last.
    var saveableCommand: String? {
        for text in [lastExecutedCommand, lastCompletedCommand?.text] {
            if let text, let command = YgbxHookKit.normalizedShellCommand(text) {
                return command
            }
        }
        guard let restored = restoredCommand else { return nil }
        return YgbxHookKit.normalizedShellCommand(restored.command)
    }

    func takeShellCommand(shellPID: pid_t, now: ContinuousClock.Instant = .now) -> String? {
        guard shellPID == shellControlPID, engine.foregroundPid == shellPID,
              effectiveRemoteHost == nil, !shellCommandRunning else { return nil }
        let pending = pendingShellCommand
        pendingShellCommand = nil
        guard let pending, now < pending.deadline else { return nil }
        shellCommandRunning = true
        shellCommandFetchCount += 1
        // The widget's `eval` bypasses zsh's preexec hook, so the widget now
        // emits `133;C` + `ygbx-command:` itself before eval. Open a provisional
        // command boundary here for the gap between the click and that marker;
        // `noteShellCommandStarted` hands ownership over to the real preexec
        // boundary when the marker arrives, and `.finished` closes the
        // provisional one if the widget never got that far.
        if displayAgent.isShell, effectiveRemoteHost == nil, !shellCommandActive {
            noteShellCommandStarted()
            replayedCommandActive = true
            replayWidgetOwnsBoundary = true
            shellCommandActive = true
            resetForegroundServing()
            if !foregroundBusy {
                foregroundBusy = true
                syncRunningStamp()
            }
        }
        return pending.command
    }

    func consumeShellControlTitle(_ title: String) -> Bool {
        guard title.hasPrefix(ShellCommandIntegration.titlePrefix) else { return false }
        guard let marker = ShellCommandIntegration.parseTitle(title) else { return true }
        switch marker.event {
        case .available:
            if shellControlPID != marker.pid || shellCommandRunning { pendingShellCommand = nil }
            shellControlPID = marker.pid
            shellCommandRunning = false
            // `precmd` runs before the prompt is drawn and before ZLE reads
            // keys: the shell is at the prompt but not ready for the trigger.
            shellZleReady = false
            // Shells that never announce ZLE (bash, fish, an older wrapper
            // rc) have only this marker, so keep the old release point.
            if !shellAnnouncesZle {
                _ = drainQueuedReplay()
                // A saved command queued for a fresh tab: a fresh zsh sends
                // `available` BEFORE its first `zle`, so draining here could
                // type into a cooked tty. Wait a short grace instead; `.zle`
                // cancels it, bash/fish release when it fires.
                armPendingSavedCommandGraceDrain()
            }
        case .zle:
            guard marker.pid == shellControlPID else { break }
            shellAnnouncesZle = true
            shellZleReady = true
            // ZLE is reading keys now: release a replay queued while an
            // agent/command held the foreground. `drainQueuedReplay`
            // re-checks `canRunShellCommand`, including the foreground pid.
            _ = drainQueuedReplay()
            pendingSavedReleaseTask?.cancel()
            pendingSavedReleaseTask = nil
            _ = drainPendingSavedCommand()
        case .finished:
            if marker.pid == shellControlPID {
                pendingShellCommand = nil
                shellCommandRunning = false
                // The widget returned to ZLE, which resumes reading keys.
                shellZleReady = true
                // `ygbx-command:` hands the boundary to the preexec path
                // (`replayedCommandActive` clears there), and zsh closes it
                // with its own `133;D`. Bash/fish emit the marker but no
                // `133;D` — without closing `shellCommandActive` here their
                // replay would leave the row running forever. A typed line's
                // preexec clears `replayWidgetOwnsBoundary`, so a stale
                // `finished` from an interrupted widget stays a no-op.
                if replayedCommandActive || (replayWidgetOwnsBoundary && shellCommandActive) {
                    replayedCommandActive = false
                    replayWidgetOwnsBoundary = false
                    shellCommandActive = false
                    resetForegroundServing()
                    if foregroundBusy {
                        foregroundBusy = false
                        syncRunningStamp()
                    }
                }
                // The widget's command has returned: same safety net as
                // `onCommandFinished` for shells that emit no `133;D`.
                revertPromotedAgentToShell()
                pendingSavedReleaseTask?.cancel()
                pendingSavedReleaseTask = nil
                _ = drainPendingSavedCommand()
            }
        }
        return true
    }

    /// The shell's `preexec` reported a submitted command line (the
    /// `ygbx-command:` title). ZLE has stopped reading keys, so the trigger
    /// must wait for the next `zle` marker instead of landing in the window
    /// between Enter and the child taking the foreground.
    ///
    /// `fromReplayWidget` is true when the marker came from the replay
    /// widget's own `eval` (it ran while the widget was fetching, i.e.
    /// `shellCommandRunning`): that boundary still needs `finished` to close
    /// it on shells without `133;D`.
    func noteShellCommandStarted(fromReplayWidget: Bool = false) {
        shellZleReady = false
        // A submitted line means the previous replay boundary is no longer
        // ours to close; the preexec path owns `shellCommandActive` now.
        replayedCommandActive = false
        replayWidgetOwnsBoundary = fromReplayWidget
        lastPTYOutputAt = nil
        clearDoneCelebration()
    }

    /// The host this session's shell is on, when remote: the spawn-pinned
    /// SSH-workspace host, else the ssh wrapper's login-marker host. The one
    /// derivation for every surface that names a session's location (agent
    /// panel, Session Info) — two spellings had already diverged once.
    var effectiveRemoteHost: String? { sshWorkspaceHost ?? remoteHost }

    /// The most recently COMPLETED command, for the Session Info inspector.
    /// `lastCommandExit`/`lastCommandText` above are the red-dot pairing
    /// buffer — cleared the moment the user types, so a stale failure dot
    /// can't linger. An inspector that read them directly vanished its
    /// "Last command" row on the first keystroke; this snapshot survives
    /// input and is only ever REPLACED by the next completed command.
    /// Runtime only for the same credential reason as the text above.
    struct CompletedCommand {
        let text: String?
        let exit: Int
        let duration: TimeInterval
        /// When the shell reported the finish (OSC 133;D). Distinct from
        /// `lastActivityAt`, which a keystroke also moves — the restored
        /// 「上次」 bar dates the COMMAND, so it must not drift with input.
        /// Defaults to construction time so fixtures that only care about the
        /// exit/text pairing don't have to invent a stamp. `var` rather than
        /// `let` on purpose: a `let` with a default value drops out of the
        /// synthesized memberwise init, and the completion handler must pass
        /// the real finish time.
        var finishedAt: Date = Date()
    }
    var lastCompletedCommand: CompletedCommand?

    /// The last command a PREVIOUS process run left in this task, restored from
    /// `state.json`. A relaunch spawns a brand-new shell, so nothing of the old
    /// screen survives (`Persistence` says so at the top); one line of「上次跑
    /// 的是什么」is what the pane can honestly show until the new shell prints.
    ///
    /// `command` is the line verbatim, so the bar can show it AND hand it back
    /// to the shell — the two jobs one text. No masked variant: a rewritten
    /// command (`export TOKEN=***`) would run wrong rather than fail.
    struct RestoredCommand: Equatable {
        /// The command as the shell accepted it — one text serving both the
        /// bar and 填入. Persisted verbatim: a rewritten line would run
        /// something the user never typed.
        var command: String
        var exit: Int?
        /// When the command finished. Optional because a state file written
        /// before this field existed carries no usable stamp — the bar then
        /// shows the line without a 「x 分钟前」 claim rather than inventing one.
        var at: Date?
        /// Set once the user types into the tab: the pane belongs to the new
        /// shell now, and a stale 「上次」 bar would be reading as current state.
        var isDismissed = false
    }
    var restoredCommand: RestoredCommand?

    /// What the pane's 「重跑」 button would run, or nil when the bar must not
    /// offer one. Visibility-only gate: the shell may not have handshaked yet
    /// at restore, so `canRunShellCommand` is checked at click time
    /// (`CommandInsert.fill` beeps instead of pretending).
    var restoredRerunCommand: String? {
        guard let restored = restoredCommand, !restored.isDismissed else { return nil }
        return YgbxHookKit.normalizedShellCommand(restored.command)
    }

    func dismissRestoredCommand() {
        guard restoredCommand?.isDismissed == false else { return }
        restoredCommand?.isDismissed = true
    }

    /// Per-session search state mirrored from libghostty's `start_search` /
    /// `search:<text>` / `navigate_search` / `end_search` action_cbs. Each
    /// surface owns its own search internally, so ygbx tracks the state per
    /// session — multiple panes can be in search mode at the same time, each
    /// with its own needle and result count. `searchSelected = -1` is
    /// libghostty's "no current match" sentinel.
    var searchActive = false
    var searchNeedle = ""
    var searchTotal = 0
    var searchSelected = -1

    /// Multiline prompt composer state (⌘L). Per-session like search — the
    /// draft survives a tab switch (switching destroys the view; `composerDraft`
    /// re-seeds the `TextEditor` on re-appear). Runtime-only, not persisted.
    var composerActive = false
    var composerDraft = ""

    /// Quotes waiting to be sent with the next composer message (⌘⇧C).
    /// Per-session so a quote captured in one pane can't leak into another
    /// pane's prompt. Runtime-only: a relaunch starts with an empty tray.
    var quotes: [QuoteItem] = []
    /// Which chip's editor popover is open, if any.
    var openQuoteID: UUID?
    /// The last quote message injected into this session. Kept so the status
    /// bar can offer "view prompt / files / clean up" after the composer
    /// closes. Runtime-only; `prompt` may reference files that GC removes,
    /// which is why `purged` exists.
    var lastQuoteSend: QuoteSendRecord?
    /// 原型 09：已发送引用的最近记录（新→旧，最多 20 条），供「已发送引用」
    /// 列表追溯与一键复制。运行期数据，不落盘。
    var quoteSendHistory: [QuoteSendRecord] = []
    static let quoteSendHistoryLimit = 20
    /// Inline error under the composer (e.g. an aborted send). Cleared on the
    /// next keystroke.
    var composerNotice: String?
    /// Unit point (0…1) of the mouse-up that finished a terminal selection —
    /// anchors the floating Quote/Copy bar. Nil means no bar.
    var selectionAnchor: CGPoint?

    /// URL under a ⌘-hover (`link-previews`) — drives the preview badge in
    /// the pane's bottom-left corner. Runtime-only, not persisted.
    var hoveredLinkURL: String?

    /// Set true to open the rename popover on this tab from outside the view
    /// (the ⌘R menu command). The active tab's `TabBarItem` observes this,
    /// opens its rename popover, and resets the flag. Runtime-only.
    var renameRequested = false

    /// CLI `open --no-focus` (issue #59): this tab's shell must spawn while
    /// hidden — "background" means the command runs. Two topologies consume
    /// it: PaneView's offscreen engine mount (a non-active tab in an
    /// existing pane), and the engine's `spawnsWhileHidden` exemption alone
    /// (the seed tab of a fresh hidden workspace — it IS its pane's active
    /// tab, so no offscreen mount exists). LIFELONG — never cleared:
    /// clearing on activation raced the next-frame mount (an
    /// activate-then-switch-away inside one render commit stranded a
    /// never-spawned tab), so the one consumer gate is PaneView's
    /// active-tab exclusion, and the flag's meaning is "this tab was born
    /// in the background", not "hasn't been seen yet". The residual cost is
    /// one hidden, render-parked mount while such a tab is inactive.
    /// Runtime-only, deliberately NOT persisted: after a restart the tab is
    /// an ordinary restored background tab, back on the lazy
    /// spawn-on-reveal path (the `-e` command isn't persisted either — an
    /// eager respawn couldn't run it anyway).
    var spawnsInBackground = false

    /// Latest git status for the session's cwd. `branch == nil` when the cwd
    /// isn't inside a git repo (or git isn't installed). Refreshed by
    /// `WorkspaceStore` on cwd-change + command-finished hooks. Runtime-only;
    /// not persisted.
    var gitStatus: GitStatus = .empty

    /// Project-environment indicators (Python venv name, Node version)
    /// reported by the live shell prompt hook, with project-file fallback.
    var environment: ProjectEnvironment = .empty

    /// Latest live shell env reported by the prompt hook. Kernel proc env
    /// snapshots are not reliable after `nvm use` / `activate` mutate the
    /// running shell, so this takes priority when present.
    var shellEnvironment: [String: String] = [:]

    /// Rolling buffer of recent Claude tool-call events (PreToolUse +
    /// PostToolUse pairs collapsed into one record each), rendered as
    /// pills in the activity strip. Capped at 200 (oldest evicted on
    /// overflow). Runtime only — `Persistence` does not encode this field,
    /// so app restart / `--resume` starts the strip empty.
    var toolCallEvents: [ToolCallEvent] = []
    static let toolCallEventsCap = 200
    /// 60s without a matching PostToolUse → `.running` flips to `.stalled`.
    /// Matches the "Claude crashed mid-tool" case the activity strip's
    /// design doc calls out.
    static let toolCallOrphanThreshold: TimeInterval = 60

    /// Background timer that periodically sweeps `.running` events for
    /// orphan status. Started lazily on first `recordToolCallStart`; ends
    /// itself when the sweep finds no `.running` events left. `[weak self]`
    /// means Session deinit naturally tears it down without explicit
    /// cleanup. Single timer per session (5s tick) regardless of how many
    /// concurrent tool calls are running.
    private var orphanCheckTimer: Task<Void, Never>?

    /// Appends a PreToolUse record (state = .running) and enforces the
    /// rolling cap. Caller (`WorkspaceStore.applyToolCallEvent`) is
    /// `@MainActor`-isolated so direct array mutation is safe.
    func recordToolCallStart(
        toolName: String,
        identifier: String,
        toolUseId: String? = nil,
        startedAt: Date = Date()
    ) {
        appendToolCallEvent(ToolCallEvent(
            id: UUID(),
            toolUseId: toolUseId,
            toolName: toolName,
            identifier: identifier,
            startedAt: startedAt,
            completedAt: nil,
            state: .running
        ))
        scheduleOrphanCheckIfNeeded()
    }

    /// Resolves a PostToolUse: looks up the matching pre record (prefer
    /// `toolUseId` when both sides have one; fall back to oldest
    /// `.running`-or-`.stalled` matching `toolName` + `identifier`) and
    /// flips it to `.success` / `.failed`. The `.stalled` fallback is
    /// deliberate: a Claude tool that ran >60s is marked stalled by the
    /// orphan sweep, but if the Post eventually arrives we'd rather revive
    /// the original record (with accurate completedAt) than synthesise a
    /// 0s ghost record alongside the now-misleading stalled one.
    func recordToolCallEnd(
        toolName: String,
        identifier: String,
        success: Bool,
        toolUseId: String? = nil,
        completedAt: Date = Date()
    ) {
        // Match priority:
        //   1. tool_use_id exact match (any non-terminal state) — Claude's
        //      stable per-call id; only correct option for concurrent
        //      same-tool calls with truncated identifiers
        //   2. oldest (toolName + identifier) running OR stalled — legacy
        //      payloads without tool_use_id, or stalled record revival
        let matchIndex: Int? = {
            if let toolUseId, !toolUseId.isEmpty {
                if let i = toolCallEvents.firstIndex(where: { $0.toolUseId == toolUseId }) {
                    return i
                }
            }
            return toolCallEvents.firstIndex {
                $0.toolName == toolName
                    && $0.identifier == identifier
                    && ($0.state == .running || $0.state == .stalled)
            }
        }()

        if let i = matchIndex {
            toolCallEvents[i].completedAt = completedAt
            toolCallEvents[i].state = success ? .success : .failed
        } else {
            // Orphan post — synthesise a record so the call still appears
            // in the strip. startedAt = completedAt (no duration possible
            // without the pre). Rare; usually means a hook race or ygbx
            // restart between Pre and Post.
            appendToolCallEvent(ToolCallEvent(
                id: UUID(),
                toolUseId: toolUseId,
                toolName: toolName,
                identifier: identifier,
                startedAt: completedAt,
                completedAt: completedAt,
                state: success ? .success : .failed
            ))
        }
    }

    /// Append + enforce the 200-event rolling cap. Single source of truth
    /// for the cap policy — `recordToolCallStart` and the orphan-post
    /// branch of `recordToolCallEnd` both route through here so a future
    /// change to the eviction rule (ring buffer, eviction-by-state, etc.)
    /// only touches one site.
    private func appendToolCallEvent(_ event: ToolCallEvent) {
        toolCallEvents.append(event)
        if toolCallEvents.count > Self.toolCallEventsCap {
            toolCallEvents.removeFirst(toolCallEvents.count - Self.toolCallEventsCap)
        }
    }

    /// Marks `.running` events older than 60s (`toolCallOrphanThreshold`)
    /// as `.stalled` and stamps `completedAt` with the sweep time so the
    /// duration label freezes at the stall threshold (not the pill's
    /// fallback `Date()` clock that grows forever). Returns true if any
    /// `.running` events survived the sweep — the orphan timer uses this
    /// to decide whether to keep ticking.
    @discardableResult
    func checkStalledToolCallEvents(now: Date = Date()) -> Bool {
        var anyStillRunning = false
        for i in toolCallEvents.indices where toolCallEvents[i].state == .running {
            if now.timeIntervalSince(toolCallEvents[i].startedAt) > Self.toolCallOrphanThreshold {
                toolCallEvents[i].state = .stalled
                toolCallEvents[i].completedAt = now
            } else {
                anyStillRunning = true
            }
        }
        return anyStillRunning
    }

    private func scheduleOrphanCheckIfNeeded() {
        guard orphanCheckTimer == nil else { return }
        orphanCheckTimer = Task { @MainActor [weak self] in
            // 5s tick — coarse enough that 200 events × N sessions stays
            // cheap (single array scan per session) but fine enough that
            // a 60s orphan transitions within ~1 tick of the threshold.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
                guard let self else { break }
                let stillRunning = self.checkStalledToolCallEvents()
                if !stillRunning {
                    self.orphanCheckTimer = nil
                    break
                }
            }
        }
    }

    /// Tab-pill name. Precedence: `customTitle` (manual rename) wins, then
    /// `terminalTitle` (OSC title from the running program, e.g. an `ssh`
    /// remote), then `lastPathComponent` of the cwd (`~` for $HOME). An empty
    /// cwd path falls back to the agent name so a degenerate URL doesn't
    /// render as blank.
    var title: String {
        if let custom = customTitle, !custom.isEmpty { return custom }
        if let reported = terminalTitle, !reported.isEmpty { return reported }
        if currentDirectory.standardizedFileURL.path == homeDirectoryPath { return "~" }
        let last = currentDirectory.lastPathComponent
        return last.isEmpty ? displayAgent.title : last
    }

    init(
        id: UUID = UUID(),
        engine: any TerminalEngine,
        currentDirectory: URL,
        agent: AgentTemplate,
        customTitle: String? = nil,
        conversationId: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date? = nil
    ) {
        self.id = id
        self.engine = engine
        self.currentDirectory = currentDirectory
        self.agent = agent
        self.customTitle = customTitle
        self.conversationId = conversationId
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt ?? createdAt
    }
}
