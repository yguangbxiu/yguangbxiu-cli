import Foundation

/// Whether a shell command is destructive enough that replaying it should ask
/// the user first. This is deliberately a *conservative pattern scan*, not a
/// shell parser: replay is a convenience, and the cost of a false positive is
/// one extra click while the cost of a false negative is lost work. When in
/// doubt, a command is flagged.
///
/// The scan works on the normalized single-line command that
/// `YgbxHookKit.normalizedShellCommand` already produced (no newlines, no
/// control characters, ≤4096 bytes), so there is no need to re-validate the
/// payload here. Leading/trailing whitespace is trimmed defensively anyway.
///
/// Nothing here mutates state or touches the shell — it is a pure function so
/// the dangerous/safe corpus can be locked down in unit tests.
enum ShellCommandRisk {
    /// A human-readable reason, shown in the confirmation sheet so the user
    /// knows *why* this replay is being held back. Keys are the English copy;
    /// Chinese lives in `zh-Hans.lproj/Localizable.strings`.
    struct Finding: Equatable {
        let reasonKey: String
    }

    /// Returns a finding when the command matches a destructive pattern, nil
    /// when it looks safe (the common case — replay without a prompt).
    static func assess(_ command: String) -> Finding? {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }

        // Split on shell command separators so a compound line like
        // `echo ok && rm -rf /` is judged by its most dangerous segment.
        // We intentionally keep pipes in-segment (they matter for `curl | sh`).
        let segments = splitSegments(line)
        for segment in segments {
            if let finding = assessSegment(segment) { return finding }
        }
        return nil
    }

    // MARK: - Segmentation

    /// Break on `;`, `&&`, `||` (and a bare `&`) so `rm -rf /` hidden after a
    /// harmless prefix is still caught. Pipes stay inside a segment.
    private static let separators: [String] = ["&&", "||", ";", "&"]

    private static func splitSegments(_ line: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var index = line.startIndex
        while index < line.endIndex {
            var matched: String?
            for sep in separators where line.hasPrefix(sep, at: index) {
                matched = sep
                break
            }
            if let sep = matched {
                segments.append(current)
                current = ""
                index = line.index(index, offsetBy: sep.count)
            } else {
                current.append(line[index])
                index = line.index(after: index)
            }
        }
        segments.append(current)
        return segments.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: - Per-segment rules

    private static func assessSegment(_ raw: String) -> Finding? {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        // Lowercased for keyword matching; the original is only used to hand
        // back nothing (reasons are static copy, not derived from user text).
        let lower = line.lowercased()
        let words = tokenize(lower)

        // 1. Fork bomb: `:(){ :|:& };:` and its whitespace variants. Splitting
        //    on separators above already removed the trailing `;:` but the
        //    `:(){ :|:&` body survives.
        if lower.contains(":(){") && lower.contains(":|:") {
            return Finding(reasonKey: "Fork bomb")
        }

        // 2. Recursive force-delete of a broad target. `rm -rf /`, `rm -rf ~`,
        //    `rm -rf $HOME`, `rm -rf /*`, `rm -rf .` are the classic mistakes.
        //    A plain `rm -rf build/` is left alone — everyday cleanup must not
        //    train the user to click through the prompt.
        if isRecursiveForceDelete(words) { return Finding(reasonKey: "Recursive forced deletion") }

        // 3. Git history/worktree destruction.
        if let git = words.first, git == "git" || git.hasSuffix("/git") {
            if words.contains("reset") && words.contains("--hard") {
                return Finding(reasonKey: "Discards uncommitted changes")
            }
            if words.contains("clean") && words.contains(where: { $0.hasPrefix("-f") }) {
                return Finding(reasonKey: "Deletes untracked files")
            }
        }

        // 4. Privilege escalation — sudo is a deliberate gate.
        if words.contains("sudo") { return Finding(reasonKey: "Runs with administrator privileges") }

        // 5. Raw device / filesystem writes that can destroy a disk.
        if isDiskDestructive(words, lower: lower) { return Finding(reasonKey: "Writes directly to a disk") }

        // 6. Remote code piped straight into a shell interpreter.
        if isRemoteCodeExecution(lower) { return Finding(reasonKey: "Downloads and runs remote code") }

        // 7. Shutdown / reboot of the machine.
        if let head = words.first, ["shutdown", "reboot", "halt", "poweroff"].contains(head) {
            return Finding(reasonKey: "Shuts down the computer")
        }

        // 8. Kill everything the user owns.
        if let head = words.first, (head == "kill" || head.hasSuffix("/kill")),
           words.contains("-9") && (words.contains("-1") || words.contains("--1")) {
            return Finding(reasonKey: "Kills all your processes")
        }

        return nil
    }

    // MARK: - Rules detail

    /// `rm`/`rmdir` with both recursive and force flags, aimed at a broad
    /// target. Shell word splitting keeps `$HOME` / `~` / glob as separate
    /// tokens, which is exactly what we inspect.
    private static func isRecursiveForceDelete(_ words: [String]) -> Bool {
        guard let head = words.first, head == "rm" || head.hasSuffix("/rm") else { return false }
        let flags = words.dropFirst().filter { $0.hasPrefix("-") }
        let hasRecursive = flags.contains { $0.contains("r") || $0.contains("R") }
        let hasForce = flags.contains { $0.contains("f") }
        guard hasRecursive, hasForce else { return false }

        // Any operand that is a broad/root-ish target makes it dangerous.
        let operands = words.dropFirst().filter { !$0.hasPrefix("-") }
        let dangerousTargets = ["/", "/*", "~", "~/", "~/*", "$home", "${home}", ".", "..", "./*", "*", "/*/*"]
        return operands.contains { operand in
            dangerousTargets.contains(operand)
                || operand == "$home" // already covered, kept explicit for clarity
                || operand.hasPrefix("~/")
                || operand.hasPrefix("$home/")
                || operand.hasPrefix("${home}/")
        }
    }

    private static func isDiskDestructive(_ words: [String], lower: String) -> Bool {
        guard let head = words.first else { return false }
        // mkfs.ext4 /dev/disk*, newfs, diskutil eraseDisk, dd of=/dev/...
        if head == "mkfs" || head.hasPrefix("mkfs.") || head == "newfs" { return true }
        // `words` are lowercased, so match the lowercase spellings.
        if head == "diskutil" && words.contains(where: { $0 == "erasedisk" || $0 == "erasevolume" }) {
            return true
        }
        if head == "dd", words.contains(where: { $0.hasPrefix("of=") }) { return true }
        // Any redirect straight at a raw device is fatal.
        if lower.contains("> /dev/") || lower.contains(">/dev/") { return true }
        // `chmod -R 777 /` and friends.
        if (head == "chmod" || head.hasSuffix("/chmod")), words.contains("777") {
            return true
        }
        return false
    }

    private static func isRemoteCodeExecution(_ lower: String) -> Bool {
        // Split on the bar as a CHARACTER, not on whitespace tokens: the most
        // common dangerous forms —— `curl url|sh`, `curl url |sh`, `curl url| sh`
        // —— glue the pipe to a neighbour, so a whitespace-token-only scan saw
        // no standalone "|" and let the whole command replay unconfirmed.
        // Pipes stay safe to split on here: `||` and `&&` were already consumed
        // by `splitSegments`, and a downloader before the bar plus an
        // interpreter after it is the shape we care about regardless of spaces.
        let stages = lower.split(separator: "|").map(String.init)
        guard stages.count >= 2 else { return false }
        let downloaders = ["curl", "wget", "fetch"]
        let interpreters = ["sh", "bash", "zsh", "fish", "dash"]
        var sawDownloader = false
        for stage in stages {
            let words = tokenize(stage)
            if !sawDownloader, words.contains(where: { downloaders.contains($0) }) {
                sawDownloader = true
            }
            if sawDownloader, words.contains(where: { interpreters.contains($0) }) {
                return true
            }
        }
        return false
    }

    /// Whitespace-only tokenization. Quotes stay attached to their word, which
    /// is fine for keyword presence checks (we never need exact argv here).
    private static func tokenize(_ line: String) -> [String] {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }
}

private extension String {
    /// Case-sensitive prefix check at a character index — `hasPrefix(_:)` only
    /// checks from the start of the string, but segmentation needs to look at
    /// the current index.
    func hasPrefix(_ prefix: String, at index: Index) -> Bool {
        guard self[index...].hasPrefix(prefix) else { return false }
        return true
    }
}
