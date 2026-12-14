import AppKit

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
    /// Returns true when the command reached the shell's input line.
    @discardableResult
    static func fill(_ command: String, on session: Session) -> Bool {
        guard session.insertCommand(command) else {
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
}
