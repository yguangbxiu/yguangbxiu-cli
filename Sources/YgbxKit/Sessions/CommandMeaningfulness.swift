import Foundation

/// Decides whether a shell command line represents actual work, for the
/// archive's "only keep tasks with content" rule.
///
/// `cd ~/code` or `ls` leaves nothing worth resuming — archiving such a task
/// would fill 已归档 with empty shells. A compound line counts if ANY segment
/// does real work (`cd x && npm test` yes, `cd x && ls` no).
enum CommandMeaningfulness {
    /// Commands that only move around, look around, or print: no artifact and
    /// nothing a restored shell could bring back.
    private static let trivialCommands: Set<String> = [
        "cd", "chdir", "pushd", "popd", "dirs",
        "pwd", "ls", "ll", "la", "l", "tree",
        "clear", "cls", "reset",
        "exit", "logout",
        "history", "whoami", "id", "groups", "date", "uname", "hostname",
        "tty", "which", "where", "type", "command", "builtin",
        "alias", "unalias", "export", "unset", "source", ".",
        "echo", "printf", "true", "false", "sleep",
        "man", "help", "env", "printenv", "set", "ulimit", "umask",
    ]

    /// Downstream stages of a pipeline that only reshape output. They do not
    /// turn `ls | grep x` or `history | tail` into work.
    private static let pipelineFilters: Set<String> = [
        "tail", "head", "grep", "egrep", "fgrep", "rg", "sort", "uniq",
        "wc", "cut", "less", "more", "column",
    ]

    static func isMeaningful(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        for segment in splitSegments(trimmed) {
            // A pipeline is judged by what FEEDS it: `git diff | head` is
            // work, `ls | grep x` and `history | tail` are not.
            for stage in segment.components(separatedBy: "|") {
                guard let command = commandWord(in: tokenize(stage)) else { continue }
                if !trivialCommands.contains(command), !pipelineFilters.contains(command) {
                    return true
                }
            }
        }
        return false
    }

    /// Split on the shell's list separators (`&&`, `||`, `;`, `&`, newline)
    /// so `cd x && npm test` is judged by every command in the list.
    private static func splitSegments(_ line: String) -> [String] {
        var segments = [line]
        for separator in ["&&", "||", ";", "&", "\n"] {
            segments = segments.flatMap { $0.components(separatedBy: separator) }
        }
        return segments
    }

    private static func tokenize(_ segment: String) -> [String] {
        segment
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
    }

    /// First real word: skips leading `FOO=bar` assignments and the wrapper
    /// words that only modify another command (`sudo`, `command`, `time`).
    private static func commandWord(in tokens: [String]) -> String? {
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.contains("="), !token.hasPrefix("=") {
                let name = token.split(separator: "=", maxSplits: 1).first ?? ""
                if !name.isEmpty,
                   name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                    index += 1
                    continue
                }
            }
            if ["sudo", "command", "builtin", "time", "noglob", "exec"].contains(token) {
                index += 1
                continue
            }
            break
        }
        guard index < tokens.count else { return nil }
        let rawWord = tokens[index]
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        let word = (rawWord as NSString).lastPathComponent
        return word.isEmpty ? nil : word
    }
}
