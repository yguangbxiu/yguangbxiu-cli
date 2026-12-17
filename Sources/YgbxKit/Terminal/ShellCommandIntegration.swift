import Foundation

enum ShellCommandIntegration {
    static let keySequence = "\u{18}\u{1F}"
    static let titlePrefix = "ygbx-shell-control:"

    /// `available` fires in `precmd` — BEFORE the prompt is drawn and before
    /// ZLE switches the tty to raw mode. Trigger bytes written in that gap are
    /// echoed by the line discipline as a literal `^X^_` and then discarded
    /// when ZLE changes modes, so the widget never runs. `zle` fires from
    /// `zle-line-init`, when the tty is already `-icanon -echo` and ZLE is
    /// about to read keys: that is the only moment the trigger is safe.
    /// `finished` is printed by the widget itself before it returns to ZLE.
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
        local _ygbx_control_text _ygbx_control_hook _ygbx_control_status
        local _ygbx_control_buffer=$BUFFER _ygbx_control_cursor=$CURSOR
        if _ygbx_control_text=$("$YGBX_CLI_HOOK_BIN" shell-command "$$" </dev/null) && [[ -n "$_ygbx_control_text" ]]; then
            zle -I
            eval "$_ygbx_control_text"
            _ygbx_control_status=$?
            # Rebuild cached prompts (vcs_info / Starship / p10k) before
            # repainting. Skip our own prompt/command markers: the draft
            # was not submitted and this is not a new command boundary.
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
            zle reset-prompt
        fi
        printf '\e]2;ygbx-shell-control:finished:%s\a' "$$"
    }
    zle -N _ygbx_shell_control
    for _ygbx_keymap in main emacs viins vicmd; do
        bindkey -M "$_ygbx_keymap" '^X^_' _ygbx_shell_control
    done
    unset _ygbx_keymap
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
            printf '\n'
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
            printf '\n'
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
