import AppKit
import SwiftUI

/// Consent sheet for a destructive「重放」, plus the single replay action
/// shared by every surface that offers it (sidebar task menu, terminal pane
/// menu). The replay now RUNS the command (unlike the old fill-only path), so
/// a command that `ShellCommandRisk` flags must show what it is about to do
/// and ask first. While the terminal is busy it also asks before STOPPING the
/// foreground — a confirmed stop-and-replay interrupts whatever runs and fires
/// on the fresh prompt; declining falls back to the plain queue. Mirrors
/// `ConfirmDeleteRecord`'s one-pending-sheet-per-window rule and the same
/// brutalist sheet language — the user should recognise the shape immediately.
@MainActor
enum ConfirmReplayCommand {
    private static let pendingByWindow = NSMapTable<NSWindow, AnyObject>.weakToWeakObjects()

    /// The one UI action behind every「重放上一条命令」row. Assesses the
    /// command snapshot, asks before running anything destructive, then runs
    /// it and reports the honest outcome. Both the sidebar task menu and the
    /// terminal pane menu call this, so the two can never drift apart.
    static func replay(command: String, on session: Session) {
        let run: @MainActor () -> Void = { [weak session] in
            guard let session else { return }
            switch session.requestReplay(command) {
            case .executedNow:
                // The trigger is in the PTY; the shell fetches the text over
                // the hook socket a beat later. Confirm that receipt — a
                // widget whose fetch fails (socket gone, binding stripped)
                // leaves the click completely silent otherwise.
                confirmReplayFetched(on: session, submittedAt: session.shellCommandFetchCount)
            case .queued, .interrupting:
                ReplayNotice.show(String(
                    localized: "Replay queued — it will run when the shell returns to the prompt.",
                    bundle: .ygbxResources
                ))
            case .unavailable:
                NSSound.beep()
                ReplayNotice.show(
                    session.effectiveRemoteHost != nil
                        ? String(localized: "Replay cannot run in a remote shell.", bundle: .ygbxResources)
                        : String(localized: "Replay needs shell integration in this terminal.", bundle: .ygbxResources)
                )
            }
        }

        // Busy local shell: 「重放」 now asks to stop the foreground and run on
        // the fresh prompt instead of silently queueing. Declining falls back
        // to the plain queue, so no click ever dead-ends.
        if isInterruptCandidate(session) {
            if let finding = ShellCommandRisk.assess(command) {
                // One sheet per window: destructive-text consent first, then
                // the stop confirmation — the user reads both before anything
                // is killed or run.
                request(command: command, finding: finding) {
                    requestInterrupt(command: command, on: session, onDecline: run)
                }
            } else {
                requestInterrupt(command: command, on: session, onDecline: run)
            }
            return
        }

        if let finding = ShellCommandRisk.assess(command) {
            request(command: command, finding: finding, onConfirm: run)
        } else {
            run()
        }
    }

    /// True when a replay would queue behind a busy shell AND the queue can
    /// actually be released (local shell with integration) — the only shape
    /// where 「先停止再重放」 is a meaningful question.
    private static func isInterruptCandidate(_ session: Session) -> Bool {
        session.shellControlPID != nil && session.effectiveRemoteHost == nil
            && !session.canRunShellCommand
    }

    /// Asks before killing the foreground. Confirm → Ctrl-C (+SIGTERM
    /// escalation, see `Session.interruptForeground`) then queue the replay on
    /// the prompt that interrupt produces; decline → plain queue.
    private static func requestInterrupt(
        command: String,
        on session: Session,
        onDecline: @escaping @MainActor () -> Void
    ) {
        let running = runningDescription(for: session)
        guard let window = consentWindow() else {
            // No window to ask on: never kill unconfirmed — fall back to the
            // plain queue the pre-existing 「重放」 already offered.
            onDecline()
            return
        }
        let controller = ConsentSheetController.present(
            on: window,
            onTeardown: { pendingByWindow.removeObject(forKey: $0) },
            onDecision: { [weak session] confirmed in
                guard let session else { return }
                guard confirmed else { onDecline(); return }
                let submittedAt = session.shellCommandFetchCount
                switch session.requestReplay(command, interruptingForeground: true) {
                case .interrupting:
                    ReplayNotice.show(String(
                        localized: "Stop signal sent — the replay runs when the shell returns to the prompt.",
                        bundle: .ygbxResources
                    ))
                    watchInterruptRelease(on: session, submittedAt: submittedAt)
                case .executedNow:
                    // The shell freed up between the click and the answer.
                    confirmReplayFetched(on: session, submittedAt: submittedAt)
                case .queued:
                    // Nothing interruptible to aim at (e.g. the shell itself
                    // owns the foreground in the precmd window) — plain queue.
                    ReplayNotice.show(String(
                        localized: "Replay queued — it will run when the shell returns to the prompt.",
                        bundle: .ygbxResources
                    ))
                case .unavailable:
                    NSSound.beep()
                    ReplayNotice.show(String(
                        localized: "Replay needs shell integration in this terminal.",
                        bundle: .ygbxResources
                    ))
                }
            }
        ) { decide in
            ReplayInterruptSheet(command: command, running: running, decide: decide)
        }
        pendingByWindow.setObject(controller, forKey: window)
    }

    /// What the sheet names as the thing about to be stopped: the agent TUI's
    /// title when one owns the terminal, a generic phrase otherwise.
    private static func runningDescription(for session: Session) -> String {
        session.displayAgent.isShell
            ? String(localized: "a command running in this terminal", bundle: .ygbxResources)
            : session.displayAgent.title
    }

    /// SIGINT+SIGTERM both failed if the replay is still queued and nothing
    /// was fetched after the escalation window — say so instead of letting
    /// the stop look like it worked. The command stays queued for the next
    /// prompt (same fallback as a declined sheet).
    private static func watchInterruptRelease(on session: Session, submittedAt count: Int) {
        Task { @MainActor [weak session] in
            try? await Task.sleep(for: .seconds(9))
            guard let session, session.shellCommandFetchCount == count,
                  session.hasQueuedReplay else { return }
            NSSound.beep()
            ReplayNotice.show(String(
                localized: "The foreground did not stop. The replay stays queued for the next prompt.",
                bundle: .ygbxResources
            ))
        }
    }

    /// Watches one immediate dispatch for the shell's receipt. A successful
    /// fetch bumps `shellCommandFetchCount` inside the pending command's 1s
    /// deadline; still flat after 1.5s means the widget never got the text,
    /// so report the honest outcome instead of a silent no-op.
    private static func confirmReplayFetched(on session: Session, submittedAt count: Int) {
        Task { @MainActor [weak session] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let session, session.shellCommandFetchCount == count else { return }
            NSSound.beep()
            ReplayNotice.show(String(
                localized: "Replay did not reach the shell. Try again, or restart YguangbxiuCli.",
                bundle: .ygbxResources
            ))
        }
    }

    /// `command` is the exact normalized text that will run; `finding` carries
    /// the reason key already chosen by `ShellCommandRisk`. The sheet is a
    /// snapshot: a racing shell cannot swap the command after the user read it.
    static func request(
        command: String,
        finding: ShellCommandRisk.Finding,
        onConfirm: @escaping @MainActor () -> Void
    ) {
        guard let window = consentWindow() else { return }
        let controller = ConsentSheetController.present(
            on: window,
            onTeardown: { pendingByWindow.removeObject(forKey: $0) },
            onDecision: { confirmed in
                guard confirmed else { return }
                onConfirm()
            }
        ) { decide in
            ReplayConfirmSheet(command: command, finding: finding, decide: decide)
        }
        pendingByWindow.setObject(controller, forKey: window)
    }

    /// The window both replay consents attach to, or nil when one is already
    /// pending (the one-pending-sheet-per-window rule). A chained risk-then-
    /// stop flow re-enters this the moment the first sheet tears down, because
    /// onTeardown clears the slot before onDecision runs.
    private static func consentWindow() -> NSWindow? {
        // The click came from a window. `canBecomeMain` filters out the
        // context-menu popover, which can be key at click time but closes
        // right after the action — a sheet on it would vanish with it.
        let candidates = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        guard let window = candidates.first(where: { $0.canBecomeMain && $0.attachedSheet == nil })
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
        else { return nil }
        guard pendingByWindow.object(forKey: window) == nil,
              window.attachedSheet == nil else { return nil }
        return window
    }
}

/// Read-only monospaced preview shared by both replay sheets, so the user
/// always sees the exact text that will run.
private struct ReplayCommandPreview: View {
    let command: String

    var body: some View {
        ScrollView {
            Text(verbatim: String(command.prefix(4096)))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground.opacity(0.92))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(10)
        }
        .frame(height: 100)
        .background(Theme.chromeHover)
        .bracketBorder()
    }
}

/// Consent for the destructive half of a busy-shell 「重放」: it names what is
/// running, states that the stop signal will interrupt it, and shows the
/// exact command that then runs. Declining is not a dead end — it queues.
private struct ReplayInterruptSheet: View {
    let command: String
    let running: String
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Terminal busy")
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.6)
                .foregroundStyle(Theme.activityFailure)
                .padding(.bottom, 18)

            Text("Stop and replay?")
                .font(Theme.display(20, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)

            Text("This terminal is busy with \(running). Replaying first sends it a stop signal, then runs the command at the fresh prompt. Interrupted work is lost.")
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(width: 32, height: 1)
                .padding(.vertical, 22)

            ReplayCommandPreview(command: command)

            HStack(spacing: 10) {
                Spacer()
                BracketButton("Queue instead") { decide(false) }
                    .keyboardShortcut(.cancelAction)
                BracketButton("Stop and replay") { decide(true) }
            }
            .padding(.top, 22)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 28)
        .frame(width: 480, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }
}

private struct ReplayConfirmSheet: View {
    let command: String
    let finding: ShellCommandRisk.Finding
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Dangerous command")
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.6)
                .foregroundStyle(Theme.activityFailure)
                .padding(.bottom, 18)

            Text("Replay this command?")
                .font(Theme.display(20, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)

            Text("This command matches a destructive pattern. Replaying runs it immediately, without stopping at the input line.")
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(width: 32, height: 1)
                .padding(.vertical, 22)

            reasonBadge
            ReplayCommandPreview(command: command)

            HStack(spacing: 10) {
                Spacer()
                BracketButton("cancel") { decide(false) }
                    .keyboardShortcut(.cancelAction)
                BracketButton("Replay anyway") { decide(true) }
            }
            .padding(.top, 22)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 28)
        .frame(width: 480, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }

    private var reasonBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.activityFailure)
            Text(LocalizedStringKey(finding.reasonKey), bundle: .ygbxResources)
                .font(Theme.mono(11.5, weight: .medium))
                .foregroundStyle(Theme.activityFailure)
        }
        .padding(.bottom, 10)
    }
}
