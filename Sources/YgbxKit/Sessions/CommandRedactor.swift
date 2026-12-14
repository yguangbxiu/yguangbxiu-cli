import Foundation

/// Result of scanning one command line for credential shapes.
struct RedactedCommand: Equatable {
    /// The line with every matched value replaced by `***` — for showing WHY
    /// something looked sensitive, never for saving.
    var text: String
    /// True when any rule fired: the line looks like it carries a credential.
    var didRedact: Bool

    static func == (lhs: RedactedCommand, rhs: RedactedCommand) -> Bool {
        lhs.text == rhs.text && lhs.didRedact == rhs.didRedact
    }
}

/// Scrubs credentials out of a shell command line.
///
/// One caller today: the 「保存为常用命令」 form, which uses `didRedact` to warn
/// that the text about to be shelved looks like it carries a credential
/// (`commands.json` is plain text). It is a WARNING, not a rewrite — the saved
/// command keeps what the user typed, because a masked command would run wrong.
///
/// It is deliberately not on the 「上次命令」 path: that line exists so a
/// relaunch can hand it back to the shell verbatim (see
/// `PersistedTab.lastCommandText`).
///
/// Design rules:
///   * **Value-only.** Patterns capture the secret VALUE and replace just that
///     range, so quotes and flag structure survive: `--password="x"` becomes
///     `--password="***"`, not `--password=***`. A redact that broke quoting
///     would produce a command that is not merely unrunnable but *misspelled*,
///     which is worse than a redacted one.
///   * **Heuristic, not a guarantee.** Custom variable names, base64 blobs in
///     a `--arg`, and secrets pasted as bare arguments all slip through. A
///     miss costs the user a warning they would have wanted; it never changes
///     the saved text.
///   * **Over-matching is the safe direction.** A false positive costs one
///     unnecessary warning line.
enum CommandRedactor {
    /// Commands whose `-p<value>` flag is a password rather than `mkdir -p`'s
    /// parent flag. Gated by command word because bare `-p` is far more often
    /// a path flag, and redacting `mkdir -p***` would be nonsense.
    private static let dashPPasswordTools: Set<String> = [
        "mysql", "mariadb", "mysqldump", "mysqlpump", "mysqladmin",
    ]

    static func redact(_ raw: String) -> RedactedCommand {
        guard !raw.isEmpty else { return RedactedCommand(text: raw, didRedact: false) }
        var text = raw
        var didRedact = false
        for rule in rules(for: raw) {
            let result = apply(rule, to: text)
            if result.changed {
                text = result.text
                didRedact = true
            }
        }
        return RedactedCommand(text: text, didRedact: didRedact)
    }

    // MARK: - Rules

    private struct Rule {
        let pattern: String
        /// 1-based capture group holding the value to mask; 0 masks the whole
        /// match (used for self-describing token shapes like `sk-…`).
        let valueGroup: Int
    }

    private static func rules(for raw: String) -> [Rule] {
        var rules: [Rule] = [
            // KEY=value / ANY_TOKEN=value — assignment form, quoted or bare.
            Rule(
                pattern: #"\b[A-Za-z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|PASSPHRASE|APIKEY|PRIVATE_KEY|ACCESS_KEY|SECRET_KEY|CREDENTIAL|AUTH|KEY)[A-Za-z0-9_]*\s*=\s*("(?:[^"\\]|\\.)*"|'[^']*'|[^\s;|&]+)"#,
                valueGroup: 1
            ),
            // --password value / --token value — space-separated long flags.
            // The `=` form is already covered by the rule above.
            Rule(
                pattern: #"(?:--?[A-Za-z-]*(?:password|passwd|token|secret|api-?key|access-key|private-key|auth-token)[A-Za-z-]*)[=\s]+("(?:[^"\\]|\\.)*"|'[^']*'|[^\s;|&]+)"#,
                valueGroup: 1
            ),
            // Authorization: Bearer <token>
            Rule(
                pattern: #"\bBearer\s+([A-Za-z0-9._~+/=-]{6,})"#,
                valueGroup: 1
            ),
            // scheme://user:password@host
            Rule(
                pattern: #"(\b[A-Za-z][A-Za-z0-9+.\-]*://[^/\s:@]+:)([^/\s@]+)(@)"#,
                valueGroup: 2
            ),
            // -H "Authorization: …" / "Cookie: …" / "X-Api-Key: …"
            Rule(
                pattern: #"(?:-H|--header)[=\s]+(["'])((?:authorization|cookie|x-api-key|x-auth-token|x-access-token)[^"']*?:\s*)([^"']*)(\1)"#,
                valueGroup: 3
            ),
            // Self-describing key shapes, anywhere in the line.
            Rule(
                pattern: #"\b(?:sk-[A-Za-z0-9_\-]{16,}|ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abp]-[A-Za-z0-9\-]{10,}|AKIA[0-9A-Z]{16})"#,
                valueGroup: 0
            ),
        ]
        if let word = commandWord(in: raw), dashPPasswordTools.contains(word) {
            rules.append(
                Rule(pattern: #"(^|\s)-p([^\s]+)"#, valueGroup: 2)
            )
        }
        return rules
    }

    // MARK: - Application

    private static func apply(_ rule: Rule, to text: String) -> (text: String, changed: Bool) {
        guard let regex = try? NSRegularExpression(
            pattern: rule.pattern,
            options: [.caseInsensitive]
        ) else { return (text, false) }

        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (text, false) }

        var result = text
        var changed = false
        // Backwards so earlier ranges stay valid while we splice.
        for match in matches.reversed() {
            let group = rule.valueGroup
            guard group <= match.numberOfRanges else { continue }
            let range = match.range(at: group)
            guard range.location != NSNotFound else { continue }
            let value = (result as NSString).substring(with: range)
            let masked = mask(value)
            guard masked != value else { continue }
            result = (result as NSString).replacingCharacters(in: range, with: masked)
            changed = true
        }
        return (result, changed)
    }

    /// Keeps the original quoting so the flag still parses.
    private static func mask(_ value: String) -> String {
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { return "\"***\"" }
        if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") { return "'***'" }
        // A value that is already a mask (a second pass over saved text) stays
        // as-is; reruns of `redact` on restored text must be idempotent.
        if value == "***" { return value }
        return "***"
    }

    private static func commandWord(in raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Skip leading assignments (`FOO=bar mysql …`) and wrappers.
        for token in trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            let word = String(token)
            if word.contains("="), !word.hasPrefix("-") { continue }
            if word == "sudo" || word == "env" || word == "command" { continue }
            return (word as NSString).lastPathComponent.lowercased()
        }
        return nil
    }
}
