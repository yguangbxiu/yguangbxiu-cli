import Foundation
import Darwin

enum ShellCommandIntegration {
    static let keySequence = "\u{18}\u{1F}"
    /// Ctrl-C written to the PTY: the tty line discipline turns it into SIGINT
    /// for the whole foreground process group — the stop half of 「重放」 when
    /// a program (or an agent TUI) owns the terminal.
    static let interruptSequence = "\u{0003}"
    static let titlePrefix = "ygbx-shell-control:"

    /// SGR opening/closing pair for the echoed replay row: bold white text on a
    /// vivid magenta tile. The old bare `%s` printed the replayed command in the
    /// terminal's default foreground, indistinguishable from command output on
    /// both light and dark themes. Explicit 24-bit colours keep the row legible
    /// regardless of the active theme palette (libghostty renders truecolor);
    /// the reset is emitted before the newline so the styling never leaks into
    /// the command's own output. Paired with `replayStyleReset`.
    static let replayStyle = "\\e[1;38;2;255;255;255;48;2;217;27;118m"
    static let replayStyleReset = "\\e[0m"

    /// Per-shell FIFO used to wake zsh's ZLE asynchronously. The bridge rc
    /// creates the matching path as `${TMPDIR}/ygbx-control-<uid>-$$`; the shell
    /// pid is the same one the `available` / `zle` markers carry, so both sides
    /// derive it without any extra handshake.
    ///
    /// The uid keeps shells of different users apart even when `TMPDIR` is a
    /// shared location; the pid is unique while the shell lives and a leftover
    /// FIFO from a recycled pid is unlinked by the bridge rc on startup.
    static func controlFIFOPath(shellPID: pid_t) -> String {
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        return (tmp as NSString).appendingPathComponent("ygbx-control-\(getuid())-\(shellPID)")
    }

    /// Wake a zsh that installed the `zle -F` listener. Returns false when the
    /// FIFO is missing or nobody has it open (old shell, bash, fish, remote), so
    /// the caller can fall back to the traditional control-key trigger.
    ///
    /// `O_NONBLOCK` is essential: opening a FIFO for writing blocks until a
    /// reader appears, which would hang the main thread on every replay into a
    /// shell that never installed the listener. With no reader it fails with
    /// ENXIO immediately instead.
    @discardableResult
    static func wake(shellPID: pid_t) -> Bool {
        let path = controlFIFOPath(shellPID: shellPID)
        // `O_NOFOLLOW` refuses a symlink planted at the predictable path in a
        // shared TMPDIR; a legitimate FIFO created by the bridge is a real file.
        let fd = path.withCString { open($0, O_WRONLY | O_NONBLOCK | O_NOFOLLOW) }
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let written = "x\n".withCString { write(fd, $0, 2) }
        return written == 2
    }

    /// These markers gate the LEGACY control-key trigger, which is now only a
    /// fallback for shells without the `zle -F` FIFO listener (bash, fish,
    /// an older wrapper rc). `available` fires in `precmd` — BEFORE the prompt
    /// is drawn and before ZLE switches the tty to raw mode. Key bytes written
    /// in that gap are echoed by the line discipline as a literal `^X^_` and
    /// discarded when ZLE changes modes. `zle` fires from `zle-line-init`,
    /// when the tty is already `-icanon -echo` and ZLE is reading keys: that
    /// is the only moment the fallback key is safe. `finished` is printed by
    /// the widget itself before it returns to ZLE.
    enum Event: String { case available, zle, finished }

    static func parseTitle(_ title: String) -> (event: Event, pid: pid_t)? {
        guard title.hasPrefix(titlePrefix) else { return nil }
        let parts = title.dropFirst(titlePrefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let event = Event(rawValue: String(parts[0])),
              let pid = pid_t(parts[1]), pid > 0 else { return nil }
        return (event, pid)
    }

    // The key invokes an editor widget; its helper fetches the command over
    // the hook socket, never from stdin. Keystrokes remain queued for the
    // editor while the widget runs, so they cannot become part of an eval.
    static let zsh = #"""
    _ygbx_unset_proxy() { unset "$@"; }
    _ygbx_shell_control_available() { printf '\e]2;ygbx-shell-control:available:%s\a' "$$"; }
    _ygbx_shell_control_status() { return "$1"; }
    _ygbx_shell_control() {
        local _ygbx_control_text _ygbx_control_hook _ygbx_control_status _ygbx_replay_cmd
        local _ygbx_control_buffer=$BUFFER _ygbx_control_cursor=$CURSOR
        local _ygbx_control_inline=0
        if _ygbx_control_text=$("$YGBX_CLI_HOOK_BIN" shell-command "$$" </dev/null) && [[ -n "$_ygbx_control_text" ]]; then
            # `eval` bypasses ZLE, so the command would never be echoed and the
            # output would appear with no visible cause. Print the exact line
            # first — a bare command row, not a fake prompt, so it reads as a
            # replay rather than a typed submission. When the input buffer is
            # empty (the usual replay case) print at the cursor so the command
            # lands on the prompt row itself (`❯ cmd`), leaving no empty prompt
            # row and no blank line before it. With a non-empty draft, `zle -I`
            # moves below the draft row first so the draft stays intact. Paint
            # with the shared highlight SGR, reset before the line end (`\e[K`
            # clears stale right-prompt/autosuggestion tails) so output inherits
            # normal styling.
            if [[ -z $_ygbx_control_buffer ]]; then
                _ygbx_control_inline=1
                printf '\#(replayStyle)%s\#(replayStyleReset)\e[K\n' "$_ygbx_control_text"
            else
                zle -I
                printf '\#(replayStyle)%s\#(replayStyleReset)\e[K\n' "$_ygbx_control_text"
            fi
            # `eval` also bypasses zsh's preexec hook. Emit the same OSC 133;C
            # and `ygbx-command:` title a typed command would so the app books
            # this replay as the newest executed command immediately, AND
            # libghostty's command_timer has a start for the `133;D` that
            # precmd emits when the replayed command ends (without C, D fires
            # no command_finished action, so exit/duration stay stale).
            printf '\e]133;C\a'
            _ygbx_replay_cmd=${_ygbx_control_text//[[:cntrl:]]/ }
            printf '\e]2;\#(CommandMarker.titlePrefix)%s\a' "${_ygbx_replay_cmd:0:\#(CommandMarker.maxLength)}"
            eval "$_ygbx_control_text"
            _ygbx_control_status=$?
            # Returning to ZLE does not run precmd_functions, so close the
            # 133;C boundary ourselves with the replayed command's status
            # (the hook loop intentionally skips __ygbx_133_precmd).
            printf '\e]133;D;%s\a' "$_ygbx_control_status"
            # Rebuild cached prompts (vcs_info / Starship / p10k) so the
            # automatic full-prompt refresh expands fresh data. Skip our
            # own prompt/command markers: the draft was not submitted and
            # this is not a new command boundary.
            for _ygbx_control_hook in precmd "${precmd_functions[@]}"; do
                [[ $_ygbx_control_hook == _ygbx_* || $_ygbx_control_hook == __ygbx_* ]] && continue
                (( ${+functions[$_ygbx_control_hook]} )) || continue
                _ygbx_shell_control_status "$_ygbx_control_status"
                "$_ygbx_control_hook" || break
            done
            _ygbx_env_status
            _ygbx_osc7_pwd
            BUFFER=$_ygbx_control_buffer
            CURSOR=$_ygbx_control_cursor
            if (( _ygbx_control_inline )); then
                # The inline row printed without invalidating first, so
                # invalidate now that the output is done and step back over
                # the fresh-line newline `zle -I` just emitted; ZLE then
                # repaints the prompt right below the command output.
                # Do NOT use `zle reset-prompt` instead: it repositions from
                # the display tracked before the printf, moves up by the
                # prompt's line count and clears everything printed above
                # it — wiping the replay row and the output of fast commands.
                zle -I
                printf '\e[A'
            fi
        fi
        printf '\e]2;ygbx-shell-control:finished:%s\a' "$$"
    }
    zle -N _ygbx_shell_control
    for _ygbx_keymap in main emacs viins vicmd; do
        bindkey -M "$_ygbx_keymap" '^X^_' _ygbx_shell_control
    done
    unset _ygbx_keymap

    # Preferred wake-up: an fd callback instead of a control key. `zle -F`
    # dispatches ONLY while the line editor is actually reading keys (raw mode,
    # echo off), so a wake can never be echoed as a literal `^X^_` in the cooked
    # precmd window — the root cause of the stray-^X^_ replay bug. The app writes
    # to this FIFO instead of the PTY. ^X^_ stays bound above for shells that
    # predate this integration and for bash/fish, which have no `zle -F`.
    _ygbx_control_fifo="${TMPDIR:-/tmp}/ygbx-control-$(id -u)-$$"
    rm -f "$_ygbx_control_fifo"
    if mkfifo -m 600 "$_ygbx_control_fifo" 2>/dev/null; then
        exec {_ygbx_control_fd}<>"$_ygbx_control_fifo"
        _ygbx_control_wake() {
            local _ygbx_wake_fd=$1 _ygbx_drain
            # Coalesce wakes written while a command held the foreground into
            # one fetch: replay means "run that one again", never a stack.
            while IFS= read -r -t 0 _ygbx_drain <&$_ygbx_wake_fd; do :; done
            # Invoke through `zle` so the function runs in widget context:
            # a bare call left BUFFER/CURSOR empty, which made both the
            # inline-vs-draft check and draft restoration no-ops on the FIFO
            # wake path (the key fallback already runs as a widget).
            zle _ygbx_shell_control
            zle -F "$_ygbx_wake_fd" _ygbx_control_wake
        }
        zle -F "$_ygbx_control_fd" _ygbx_control_wake
        _ygbx_control_cleanup() { rm -f "$_ygbx_control_fifo"; }
        autoload -Uz add-zsh-hook
        add-zsh-hook zshexit _ygbx_control_cleanup
    fi

    _ygbx_shell_control_ready() { printf '\e]2;ygbx-shell-control:zle:%s\a' "$$"; }
    # `zle-line-init` runs once ZLE has taken the tty (raw mode, no echo) and
    # is about to read keys. Keep the user's own line-init widgets intact:
    # add-zle-hook-widget chains instead of replacing `zle-line-init`.
    if (( ! $+functions[add-zle-hook-widget] )); then
        autoload -Uz add-zle-hook-widget 2>/dev/null
    fi
    (( $+functions[add-zle-hook-widget] )) && add-zle-hook-widget line-init _ygbx_shell_control_ready
    autoload -Uz add-zsh-hook
    add-zsh-hook precmd _ygbx_shell_control_available
    """#

    static let bash = #"""
    _ygbx_unset_proxy() { unset "$@"; }
    _ygbx_shell_control_available() { printf '\e]2;ygbx-shell-control:available:%s\a' "$$"; }
    _ygbx_shell_control() {
        local _ygbx_control_text
        if _ygbx_control_text=$("$YGBX_CLI_HOOK_BIN" shell-command "$$" </dev/null) && [[ -n "$_ygbx_control_text" ]]; then
            # bash's bind -x already advances to a fresh line before running
            # the bound function, so NO leading newline here (it left a stray
            # blank row between prompt and replay). Style the row and reset
            # before the newline so the command's output stays normal.
            printf '\#(replayStyle)%s\#(replayStyleReset)\n' "$_ygbx_control_text"
            # No PS0 / OSC 133 in the bash bridge, but the command marker is
            # what books a replayed command as the newest executed one.
            local _ygbx_replay_cmd=${_ygbx_control_text//[[:cntrl:]]/ }
            printf '\e]2;\#(CommandMarker.titlePrefix)%s\a' "${_ygbx_replay_cmd:0:\#(CommandMarker.maxLength)}"
            eval "$_ygbx_control_text"
            _ygbx_env_status
            _ygbx_osc7_pwd
        fi
        # Bash 3.2 caches Readline's expanded prompt during bind -x. Keep
        # the draft intact; its next normal prompt refreshes PS1 as usual.
        printf '\e]2;ygbx-shell-control:finished:%s\a' "$$"
    }
    for _ygbx_keymap in emacs-standard vi-insert vi-command; do
        bind -m "$_ygbx_keymap" -x '"\C-x\C-_":_ygbx_shell_control'
    done
    unset _ygbx_keymap
    """#

    static let fish = #"""
    function _ygbx_unset_proxy
        for _ygbx_proxy in $argv
            set -eg $_ygbx_proxy
            # An exported empty global masks an exported universal value in
            # child processes; an unexported global still leaks the universal.
            # Keep the persistent value intact for other terminals.
            if set -qU $_ygbx_proxy
                set -gx $_ygbx_proxy ''
            end
        end
    end
    function __ygbx_shell_control
        set -l _ygbx_control_text ("$YGBX_CLI_HOOK_BIN" shell-command $fish_pid </dev/null)
        if test -n "$_ygbx_control_text"
            # fish does not advance to a new line for a bound function, so the
            # leading newline is required here (without it the replay would
            # overwrite/append to the prompt line). Paint the row with the
            # shared highlight SGR and reset before the newline.
            printf '\n\#(replayStyle)%s\#(replayStyleReset)\n' "$_ygbx_control_text"
            set -l _ygbx_replay_cmd (string join ' ' -- $_ygbx_control_text | string replace -ra '[[:cntrl:]]' ' ' | string trim | string sub -l \#(CommandMarker.maxLength))
            printf '\e]2;\#(CommandMarker.titlePrefix)%s\a' $_ygbx_replay_cmd
            eval $_ygbx_control_text
            __ygbx_env_status
            __ygbx_prompt
            commandline -f repaint
        end
        printf '\e]2;ygbx-shell-control:finished:%s\a' $fish_pid
    end
    function __ygbx_shell_control_available --on-event fish_prompt
        bind -M default \cx\c_ __ygbx_shell_control
        bind -M insert \cx\c_ __ygbx_shell_control
        printf '\e]2;ygbx-shell-control:available:%s\a' $fish_pid
    end
    """#
}
