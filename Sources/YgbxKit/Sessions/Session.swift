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
    var displayAgent: AgentTemplate { transientAgent ?? agent }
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

    /// Runtime-only: when the last turn reported *done* (the agent's own Stop /
    /// turn-end hook). A quiet tab with this stamp reads 已完成 (green ✓) rather
    /// than the same grey "nothing ever happened" ring; the next turn clears it.
    /// Not persisted — a relaunch starts every tab at "no turn yet".
    var lastTurnCompletedAt: Date?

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
        if displayActivityState == .running {
            if runningSince == nil { runningSince = Date() }
        } else {
            // running → stopped is exactly "the turn ended", whatever ended it
            // (hook done, an OSC phase going quiet, or the 1.5s probe). One
            // chokepoint means the sidebar's 结束时间 column cannot drift from
            // the dot it sits next to.
            if runningSince != nil { lastTurnEndedAt = Date() }
            runningSince = nil
        }
    }

    /// 1.5s: the sidebar dot and pane header read this state, so it has to feel
    /// live; one `sysctl` per tick per tab is cheap enough at that rate even
    /// with a dozen tabs open.
    static let foregroundProbeInterval: Duration = .milliseconds(1500)

    /// Background poll started once per live session (`WorkspaceStore`'s
    /// `wireSessionCallbacks`). `[weak self]` means the task ends with the
    /// session — no teardown call to forget.
    private var foregroundProbeTask: Task<Void, Never>?

    func startForegroundActivityProbe() {
        guard foregroundProbeTask == nil else { return }
        foregroundProbeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.foregroundProbeInterval)
                if Task.isCancelled { break }
                guard let self else { break }
                // Re-read the agent each tick: a hook can promote a Terminal
                // tab mid-flight (user typed `claude`), and from that moment
                // the probe must hand the state back to the hooks.
                //
                // `readWorking` (not `read`): a TUI like dsh-tui keeps the
                // foreground for its whole life and goes quiet between
                // replies — CPU movement is what separates "streaming an
                // answer" from "waiting for the next prompt".
                // A wrapper only answers to the name ygbx installed it under.
                // A shell alias, a symlink, the agent's own second entry point
                // (`dst` beside `dsh-tui`) or an absolute path all bypass it,
                // leaving the tab an anonymous "Terminal N". The PTY's
                // foreground process is the one thing that cannot be aliased
                // away, so read its argv and identity the tab from that.
                if self.agent.isShell,
                   let detected = AgentProcessSniffer.identify(
                       pid: self.engine.foregroundPid,
                       templates: AgentTemplate.all
                   ),
                   self.transientAgent?.id != detected.id {
                    // Promote the tab itself, not just its badge — the same
                    // thing a hook-backed agent's `running` does. Without the
                    // promotion `agentId` stays `terminal` and the next launch
                    // spawns a bare shell instead of resuming the agent.
                    self.agent = detected
                    self.transientAgent = detected
                    self.lastAgentId = detected.id
                    self.onPersistableChange?()
                }
                // `agent.isShell || !usesHookLifecycle`, not `displayAgent.isShell`:
                // a tab sniffed into a hook-less agent keeps its CPU-based
                // liveness probe — that agent has no hooks to report
                // running/quiet for it, and without the probe it would sit at
                // whatever state the launch left behind.
                let reading = (self.agent.isShell || !self.usesHookLifecycle)
                    ? ForegroundActivityProbe.readWorking(foregroundPid: self.engine.foregroundPid)
                    : .quiet
                switch reading {
                case .working where !self.foregroundBusy:
                    self.foregroundBusy = true
                    self.syncRunningStamp()
                case .quiet where self.foregroundBusy:
                    self.foregroundBusy = false
                    self.syncRunningStamp()
                default:
                    break
                }
            }
        }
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
    /// result it labels. Runtime only — commands may carry credentials or
    /// other sensitive arguments and are never persisted.
    var lastCommandText: String?

    var shellControlPID: pid_t?
    private var shellCommandRunning = false
    @ObservationIgnored private var pendingShellCommand: (command: String, deadline: ContinuousClock.Instant)?

    var canRunShellCommand: Bool {
        guard let shellControlPID, effectiveRemoteHost == nil, !shellCommandRunning,
              pendingShellCommand.map({ ContinuousClock.now >= $0.deadline }) ?? true else { return false }
        return engine.foregroundPid == shellControlPID
    }

    @discardableResult
    func runShellCommand(_ command: String, now: ContinuousClock.Instant = .now) -> Bool {
        guard canRunShellCommand, let command = YgbxHookKit.normalizedShellCommand(command) else { return false }
        pendingShellCommand = (command, now + .seconds(1))
        engine.sendInput(ShellCommandIntegration.keySequence)
        return true
    }

    func takeShellCommand(shellPID: pid_t, now: ContinuousClock.Instant = .now) -> String? {
        guard shellPID == shellControlPID, engine.foregroundPid == shellPID,
              effectiveRemoteHost == nil, !shellCommandRunning else { return nil }
        let pending = pendingShellCommand
        pendingShellCommand = nil
        guard let pending, now < pending.deadline else { return nil }
        shellCommandRunning = true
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
        case .finished:
            if marker.pid == shellControlPID {
                pendingShellCommand = nil
                shellCommandRunning = false
            }
        }
        return true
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
    }
    var lastCompletedCommand: CompletedCommand?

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
