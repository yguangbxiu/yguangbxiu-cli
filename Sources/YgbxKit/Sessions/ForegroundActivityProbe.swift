import Darwin
import Foundation

/// Kernel names of the interactive shells ygbx can spawn or a user can
/// `exec` into. `p_comm` is the accounting name — bare, already lowercased,
/// capped at `MAXCOMLEN` — so these must stay short spellings. A login shell
/// can still carry the argv[0] dash (`-zsh`), which `isShell` strips.
enum ForegroundShellNames {
    static let all: Set<String> = [
        "sh", "bash", "zsh", "fish", "nu", "ksh", "ksh93", "tcsh", "csh",
        "dash", "ash", "pwsh", "powershell", "elvish", "xonsh", "login",
    ]

    static func isShell(_ raw: String) -> Bool {
        var name = raw.lowercased()
        while name.hasPrefix("-") { name.removeFirst() }
        guard !name.isEmpty else { return false }
        return all.contains(name)
    }
}

/// CLI-agnostic liveness probe for the tabs no agent hook reports on — a
/// third-party TUI (dsh-tui), a nested shell, anything a user just types into
/// a Terminal tab.
///
/// Two questions, deliberately separate:
///  * `read` — does a program other than the shell own the PTY foreground?
///  * `readWorking` — is that program actually *doing* anything?
///
/// The second one exists because "foreground" is not "working": a full-screen
/// TUI keeps the PTY for its whole life, sitting in its own input box between
/// replies. Taking the foreground as "running" pinned every unintegrated CLI
/// at 运行中 forever, spinner and all. CPU time is the cheap, agent-agnostic
/// tell — a streaming reply burns CPU, an idle prompt does not.
///
/// Hook-backed agents are never consulted here: `Session.displayActivityState`
/// only reads this for shell tabs, so an agent that reports its own state can
/// never be overruled by a heuristic.
enum ForegroundActivityProbe {
    enum Reading: Equatable {
        /// A non-shell program holds the foreground.
        case busy
        /// The shell is back at its prompt.
        case shell
        /// No pid yet, or the pid is gone / unreadable. Leave the state alone.
        case unknown
    }

    enum Work: Equatable {
        /// The foreground program moved CPU since the previous sample.
        case working
        /// An open shell command boundary is quiet — no CPU, no fresh output —
        /// but the command is still in flight (a server, watcher, build wait,
        /// `sleep`). It still displays as running; `Session` accumulates how
        /// long this holds before presenting it as 常驻运行.
        case quietCommand
        /// A foreground program is there but idle (a TUI in its input box).
        case quiet
        /// No opinion (no pid, unreadable, or the pid changed mid-sample).
        case unknown
    }

    /// How long an in-flight foreground command must stay quiet before the
    /// row settles into the calmer 常驻运行 (resident service) presentation.
    static let servingThreshold: TimeInterval = 10.0

    /// Pure threshold decision for the 常驻 sub-state, so the boundary is
    /// testable without waiting ten seconds.
    static func isServing(quietSince: Date?, now: Date) -> Bool {
        guard let quietSince else { return false }
        return now.timeIntervalSince(quietSince) >= servingThreshold
    }

    static func read(foregroundPid: pid_t?) -> Reading {
        guard let pid = foregroundPid, pid > 0,
              let name = SessionProcessScanner.name(of: pid)
        else { return .unknown }
        return ForegroundShellNames.isShell(name) ? .shell : .busy
    }

    // MARK: - Working

    /// Share of one core needed to *enter* the working state. Measured on this
    /// machine: dsh-tui parked in its input box sits at **0.0%** (its helper
    /// child keeps 0.8%), while rendering a streamed reply spikes the TUI
    /// process. 5% leaves a wide margin over a static idle screen without
    /// needing a burst big enough to miss real work.
    static let startShare = 0.05
    /// Share that *keeps* it working. Lower than `startShare` so the pause
    /// between two token batches — where the TUI renders nothing — cannot
    /// flicker the row back to idle mid-reply.
    static let holdShare = 0.02

    private struct Sample {
        let cpuNanos: UInt64
        let at: Date
        let working: Bool
    }

    /// Per-pid CPU samples. Mutated from the monitor's background sample
    /// queue (and inline from the synchronous test seam), so guarded by
    /// `samplesLock` instead of main-actor isolation.
    nonisolated(unsafe) private static var samples: [pid_t: Sample] = [:]
    private static let samplesLock = NSLock()

    /// Pure decision, so the heuristic is testable without sleeping.
    static func isWorking(cpuDeltaNanos: UInt64, wall: TimeInterval, wasWorking: Bool) -> Bool {
        guard wall > 0.1 else { return wasWorking }
        let share = (Double(cpuDeltaNanos) / 1_000_000_000) / wall
        return share >= (wasWorking ? holdShare : startShare)
    }

    /// How long fresh PTY output keeps an interactive foreground program in
    /// the working state. Covers redrawing dashboards (`top`/`htop`) whose CPU
    /// share can dip under the hold threshold between two refreshes.
    static let interactiveOutputHold: TimeInterval = 1.8

    /// How long fresh PTY output keeps a *foreground program* (non-shell owner)
    /// working even when no CPU moved and no command boundary is open. This is
    /// the log-burst signal of a running service (`pnpm dev`, a watcher, a
    /// build daemon): between two log lines the process sits at ~0% CPU, and
    /// without this hold every sample flipped the row running→idle→running —
    /// tearing down and remounting the scan bands, wire particles and folder
    /// chrome on each flip, which is what read as "扫描时有时无、不连贯".
    /// Must stay comfortably above a quiet service's log interval; when output
    /// truly stops the row settles to idle after this window.
    static let outputWorkingHold: TimeInterval = 6.0

    /// Decide whether a quiet command is really an interactive program parked
    /// at its input prompt. Only true when:
    ///   • the shell command boundary is open (`commandInFlight`),
    ///   • the process burned no CPU this tick (`!cpuWorking`),
    ///   • its controlling tty is in non-canonical mode — every line editor /
    ///     full-screen TUI (zsh ZLE, readline/REPLs, vim, less, htop, fzf)
    ///     turns `ICANON` off while reading keys; `sleep`, servers, builds and
    ///     network waits leave it on,
    ///   • no PTY output arrived within `interactiveOutputHold`.
    /// Pure so the boundary can be unit-tested without a tty.
    static func isWaitingAtPrompt(
        commandInFlight: Bool,
        cpuWorking: Bool,
        terminalNonCanonical: Bool,
        lastOutputAt: Date?,
        now: Date
    ) -> Bool {
        guard commandInFlight, !cpuWorking, terminalNonCanonical else { return false }
        guard let lastOutputAt else { return true }
        return now.timeIntervalSince(lastOutputAt) >= interactiveOutputHold
    }

    /// `commandInFlight` — the interactive shell reported a command start
    /// (preexec) and has not reported OSC 133;D yet. While that boundary is
    /// open a non-shell foreground process is executing that command even at
    /// 0% CPU (`sleep`, a server, a network wait), so the CPU gate must not
    /// clear it — EXCEPT when the foreground process is an interactive
    /// program parked at its prompt (non-canonical tty, no CPU, no output).
    /// Declared TUIs still bypass this via their own OSC phase.
    ///
    /// `lastOutputAt` is the newest PTY output burst for this session; recent
    /// output keeps a redrawing TUI working between CPU samples.
    static func readWorking(
        foregroundPid: pid_t?,
        commandInFlight: Bool = false,
        lastOutputAt: Date? = nil,
        now: Date = Date(),
        reading: Reading? = nil
    ) -> Work {
        samplesLock.lock()
        defer { samplesLock.unlock() }
        // No foreground pid means no program is holding the PTY — the tab is
        // back to "nothing is working", exactly as before the CPU gate.
        guard let pid = foregroundPid, pid > 0 else {
            prune(now)
            return .quiet
        }
        let resolved = reading ?? read(foregroundPid: pid)
        switch resolved {
        case .shell:
            // A foreground *shell* is either an interactive prompt or a shell
            // script/loop executing a submitted command (`bash build-app.sh`,
            // `for …; do …; done`). Treating every shell as "back at prompt"
            // made those tasks flip running→idle→running on every probe tick
            // while their output was streaming (each `notePTYOutput` lit the
            // row, the wake-up probe 150ms later cleared it) — the sidebar
            // particles restarted every burst instead of flowing continuously.
            //
            //  • An open command boundary proves a submitted command is running
            //    inside this shell process → fall through (quietCommand while
            //    silent, so a long silent compile stays running/常驻).
            //  • Without a boundary: an interactive line editor (ZLE/readline
            //    leaves the tty non-canonical) is parked at its prompt → quiet
            //    even if keystroke echo produces output; a canonical shell that
            //    is still producing fresh output is a script → working.
            let outputWorking = lastOutputAt.map { now.timeIntervalSince($0) < Self.outputWorkingHold } ?? false
            if !commandInFlight,
               terminalIsNonCanonical(forPid: pid) || !outputWorking {
                samples[pid] = nil
                prune(now)
                return .quiet
            }
        case .unknown:
            // The pid is gone: the program exited, so nothing is working. (An
            // unreadable *CPU* count below is different — that leaves the
            // previous answer alone.)
            samples[pid] = nil
            prune(now)
            return .quiet
        case .busy:
            break
        }
        guard let cpu = cpuNanos(of: pid) else {
            // Cannot measure (pid raced away, or the caller lacks the right):
            // keep the previous answer rather than inventing "idle".
            return .unknown
        }
        // First sample for this pid: the program just took the foreground, so
        // the launch itself is activity.
        guard let previous = samples[pid], cpu >= previous.cpuNanos else {
            samples[pid] = Sample(cpuNanos: cpu, at: now, working: true)
            prune(now)
            return .working
        }
        let cpuWorking = isWorking(
            cpuDeltaNanos: cpu - previous.cpuNanos,
            wall: now.timeIntervalSince(previous.at),
            wasWorking: previous.working
        )
        // Avoid the tty syscall on ordinary busy ticks; only a quiet command
        // can be an interactive prompt waiting for keys.
        let terminalNonCanonical = commandInFlight && !cpuWorking
            ? terminalIsNonCanonical(forPid: pid)
            : false
        let waitingAtPrompt = isWaitingAtPrompt(
            commandInFlight: commandInFlight,
            cpuWorking: cpuWorking,
            terminalNonCanonical: terminalNonCanonical,
            lastOutputAt: lastOutputAt,
            now: now
        )
        let outputRecent = lastOutputAt.map { now.timeIntervalSince($0) < interactiveOutputHold } ?? false
        // The documented contract: fresh PTY output *is* the program working.
        // `outputRecent` alone only fed the quietCommand split below, so a
        // low-CPU service between log lines fell straight to `.quiet` and the
        // row's flow state flickered at the log cadence.
        let outputWorking = lastOutputAt.map { now.timeIntervalSince($0) < Self.outputWorkingHold } ?? false
        let working = (commandInFlight || cpuWorking || outputWorking) && !waitingAtPrompt
        samples[pid] = Sample(cpuNanos: cpu, at: now, working: working)
        prune(now)
        if commandInFlight, !cpuWorking, !waitingAtPrompt, !outputRecent {
            return .quietCommand
        }
        return working ? .working : .quiet
    }

    /// True when `pid`'s controlling tty is in non-canonical mode (`ICANON`
    /// off). A failure to resolve/open the tty answers false — the safe
    /// direction is to keep the command boundary's "working" verdict.
    static func terminalIsNonCanonical(forPid pid: pid_t) -> Bool {
        guard let device = SessionProcessScanner.controllingTerminal(of: pid) else { return false }
        var nameBuffer = [CChar](repeating: 0, count: 128)
        let deviceName: String? = nameBuffer.withUnsafeMutableBufferPointer { buffer in
            guard let pointer = buffer.baseAddress,
                  let name = devname_r(device, mode_t(S_IFCHR), pointer, Int32(buffer.count))
            else { return nil }
            return String(cString: name)
        }
        guard let deviceName, !deviceName.isEmpty else { return false }
        return terminalIsNonCanonical(ttyPath: "/dev/" + deviceName)
    }

    /// Test seam for the termios probe: true when `ttyPath` has `ICANON` off.
    static func terminalIsNonCanonical(ttyPath: String) -> Bool {
        let fd = ttyPath.withCString { open($0, O_RDONLY | O_NOCTTY | O_NONBLOCK) }
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var attributes = termios()
        guard tcgetattr(fd, &attributes) == 0 else { return false }
        return (attributes.c_lflag & tcflag_t(ICANON)) == 0
    }

    /// Cumulative CPU time of the process, user + system, in nanoseconds.
    private static func cpuNanos(of pid: pid_t) -> UInt64? {
        var info = proc_taskinfo()
        let expected = MemoryLayout<proc_taskinfo>.stride
        let read = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(expected))
        guard read == Int32(expected) else { return nil }
        return info.pti_total_user &+ info.pti_total_system
    }

    /// Samples are per foreground pid and only interesting while that pid is
    /// in front; drop stale ones so a long session can't grow the table.
    private static func prune(_ now: Date) {
        guard samples.count > 8 else { return }
        samples = samples.filter { now.timeIntervalSince($0.value.at) < 60 }
    }
}
