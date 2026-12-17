import AppKit
import SwiftUI

/// Consent sheet for a destructive「重放」, plus the single replay action
/// shared by every surface that offers it (sidebar task menu, terminal pane
/// menu). The replay now RUNS the command (unlike the old fill-only path), so
/// a command that `ShellCommandRisk` flags must show what it is about to do
/// and ask first. Mirrors `ConfirmDeleteRecord`'s one-pending-sheet-per-window
/// rule and the same brutalist sheet language — the user should recognise the
/// shape immediately.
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
            case .queued:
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

        if let finding = ShellCommandRisk.assess(command) {
            request(command: command, finding: finding, onConfirm: run)
        } else {
            run()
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
        // The click came from a window. `canBecomeMain` filters out the
        // context-menu popover, which can be key at click time but closes
        // right after the action — a sheet on it would vanish with it.
        let candidates = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        guard let window = candidates.first(where: { $0.canBecomeMain && $0.attachedSheet == nil })
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
        else { return }
        guard pendingByWindow.object(forKey: window) == nil,
              window.attachedSheet == nil else { return }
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
            commandPreview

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

    /// Read-only monospaced preview so the user sees exactly what will run.
    /// Head-capped to keep a pathological command from stalling layout.
    private var commandPreview: some View {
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
