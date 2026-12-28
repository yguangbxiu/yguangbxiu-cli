import AppKit
import YgbxHookKit

/// The one path every ygbx-issued command takes into a shell: the command is
/// TYPED into the input line and never run. Return stays the user's own action.
///
/// Three call sites, one rule:
///   * the restored pane's 「上次命令」 bar (`RestoredCommandBar`),
///   * the sidebar's 「重新执行上一条命令」, and
///   * the status-bar pills that used to run immediately — the Node / git-branch
///     switchers and the proxy `unset` (`SwitchableStatusSegment`, `ProxySegment`).
///
/// Why one rule for all three: ygbx is generating a command the user did not
/// type, and the input line is the only place where it is visible, editable and
/// cancellable (⌃C) before it can do anything. The pills keep their meaning —
/// they still describe the switch — they just stop pressing Return on the user's
/// behalf; their label refreshes once the command actually runs.
///
/// No confirmation dialog anywhere: stopping short of Return IS the safeguard.
/// What this owes the user in return is focus — the command is sitting on the
/// input line, so Return must work without a click first.
@MainActor
enum CommandInsert {
    /// Returns true when the command reached the terminal's input line.
    ///
    /// `allowingAgentForeground` is for saved commands: their arbitrary text
    /// belongs in an agent TUI's composer just as much as at the shell
    /// prompt. Shell-generated commands (pills, restored bar, rerun) keep
    /// the default `false` — they must only land at a shell prompt.
    @discardableResult
    static func fill(
        _ command: String,
        on session: Session,
        allowingAgentForeground: Bool = false
    ) -> Bool {
        guard session.insertCommand(command, allowingAgentForeground: allowingAgentForeground) else {
            // Shell not at its prompt yet (a restored tab whose integration
            // hasn't handshaked), an agent owns the foreground, or the control
            // protocol refused the text. Nothing was typed; say so audibly.
            NSSound.beep()
            return false
        }
        // A restored 「上次命令」 bar has done its job once the text is on the
        // input line. (No-op for the pill call sites.)
        session.dismissRestoredCommand()
        // Hand the keyboard back to the surface, deferred so a click-driven
        // layout change settles first. Without this, invoking it from a menu or
        // popover leaves focus on that window and Return goes nowhere. A session
        // in a hidden workspace has no visible window: skip rather than steal
        // focus from wherever the user actually is typing.
        let view = session.engine.view
        if let window = view.window, window.isVisible {
            DispatchQueue.main.async { window.makeFirstResponder(view) }
        }
        return true
    }

    /// Delivers a saved command that may contain key variables: text is typed
    /// into the input line, keys are pressed through the engine's virtual-key
    /// path. The whole plan shares ONE `canTypeIntoTerminal` gate taken before
    /// the first byte — after `{{enter}}` submits, the foreground belongs to
    /// whatever runs next, so no further segment may be sent. (`SavedCommandPlan`
    /// enforces that `enter` is the last segment.)
    ///
    /// `values` are the ordinary `{{name}}` fill values; key tokens are left
    /// literal by `SavedCommandVariables.fill` and consumed here.
    @discardableResult
    static func deliver(
        _ command: String,
        values: [String: String] = [:],
        on session: Session
    ) -> Bool {
        let filled = SavedCommandVariables.fill(command, values: values)
        let plan: SavedCommandPlan.Plan
        switch SavedCommandPlan.parse(filled) {
        case .success(let parsed): plan = parsed
        case .failure:
            // Save-time validation rejects bad key syntax; a hand-edited
            // commands.json can still smuggle it in. Beep and type nothing
            // rather than paste a half-parsed line.
            NSSound.beep()
            return false
        }

        // One gate, before anything is sent. Saved commands may land in an
        // agent TUI's composer as well as at a shell prompt (text only — the
        // user still presses Return).
        guard session.canTypeIntoTerminal else {
            NSSound.beep()
            return false
        }
        // Validate EVERY fragment before sending the first byte. A fill value
        // containing a control character must not leave half a command on the
        // input line. Unlike `normalizedShellCommand`, do NOT trim: leading and
        // trailing spaces are meaningful (`ls {{tab}}` types "ls " so Tab
        // completes after the space) and a space-only segment is legitimate.
        var hasUnfilledVariable = false
        for segment in plan.segments {
            switch segment {
            case .text(let text) where !isSafeFragment(text):
                NSSound.beep()
                return false
            case .variable:
                // Deliver is called with the filled string, so a surviving
                // variable means `fill` left a blank value behind. Typing a
                // literal `{{name}}` would be a different command than saved.
                hasUnfilledVariable = true
            default:
                break
            }
        }
        if hasUnfilledVariable {
            NSSound.beep()
            return false
        }
        for segment in plan.segments {
            switch segment {
            case .text(let text):
                session.engine.sendInput(text)
            case .key(let key, let count):
                session.engine.sendVirtualKey(key, count: count)
            case .variable:
                break   // unreachable: rejected above
            }
        }

        session.dismissRestoredCommand()
        let view = session.engine.view
        if let window = view.window, window.isVisible {
            DispatchQueue.main.async { window.makeFirstResponder(view) }
        }
        return true
    }

    /// Types `text` verbatim into the input line and presses Return — the ONE
    /// path that presses Return on the user's behalf for an explicit
    /// auto-submit (scheduled tasks and `ygbx-cli send --submit`). Callers
    /// must have already cleared any `ShellCommandRisk` finding.
    ///
    /// Unlike `deliver`, key tokens (`{{enter}}`, `{{tab}}`) are NOT parsed:
    /// the text is a literal command, so braces in shell syntax stay literal.
    @discardableResult
    static func submit(_ text: String, on session: Session) -> Bool {
        guard let command = YgbxHookKit.normalizedShellCommand(text) else {
            NSSound.beep()
            return false
        }
        guard session.canTypeIntoTerminal else {
            NSSound.beep()
            return false
        }
        session.engine.sendInput(command)
        session.engine.sendVirtualKey(.enter, count: 1)
        session.dismissRestoredCommand()
        let view = session.engine.view
        if let window = view.window, window.isVisible {
            DispatchQueue.main.async { window.makeFirstResponder(view) }
        }
        return true
    }

    /// A text fragment may be empty/space-only here (unlike a whole command),
    /// but must never carry a control byte — a filled `{{name}}` value could
    /// otherwise inject a newline and run something the user never saw.
    private static func isSafeFragment(_ text: String) -> Bool {
        !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && text.utf8.count <= 4096
    }
}
