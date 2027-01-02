import Foundation

/// Keyboard actions a saved command can send to the shell's input line.
///
/// These are RESERVED WORDS: `{{tab}}` always means "press Tab", never a
/// user-named fill field. Ordinary fill variables keep their own names, so
/// the two sets never collide (the user's decision, 2026-12-15).
///
/// `bytes` are the standard ANSI sequences — the same ones
/// `LibghosttyEngine.handWrittenEscapeSequence` produces for a physical key.
/// They are the fallback path (and the one a non-ghostty engine uses); the
/// real engine sends a mode-aware key event instead so arrows work when a
/// program has switched DECCKM / kitty keyboard mode on.
enum SavedCommandKey: String, CaseIterable, Sendable, Equatable, Codable {
    case enter
    case tab
    case backspace
    case delete
    case left
    case right
    case up
    case down
    case home
    case end
    case esc
    case ctrlC = "ctrl-c"

    /// What the fill-form preview and the palette row draw instead of `{{…}}`.
    var symbol: String {
        switch self {
        case .enter: return "\u{23CE}"      // ⏎
        case .tab: return "\u{21E5}"        // ⇥
        case .backspace: return "\u{232B}"  // ⌫
        case .delete: return "\u{2326}"     // ⌦
        case .left: return "\u{2190}"
        case .right: return "\u{2192}"
        case .up: return "\u{2191}"
        case .down: return "\u{2193}"
        case .home: return "\u{2302}"       // ⌂
        case .end: return "\u{2327}"        // ⌧
        case .esc: return "\u{238B}"        // ⎋
        case .ctrlC: return "^C"
        }
    }

    /// Raw bytes written to the PTY when no mode-aware key event is available.
    var bytes: String {
        switch self {
        case .enter: return "\r"
        case .tab: return "\t"
        case .backspace: return "\u{7F}"
        case .delete: return "\u{1B}[3~"
        case .left: return "\u{1B}[D"
        case .right: return "\u{1B}[C"
        case .up: return "\u{1B}[A"
        case .down: return "\u{1B}[B"
        case .home: return "\u{1B}[H"
        case .end: return "\u{1B}[F"
        case .esc: return "\u{1B}"
        case .ctrlC: return "\u{03}"
        }
    }

    var token: String { "{{\(rawValue)}}" }
}

/// One unit of work in a saved command: text to type, a value to fill, or a
/// key to press. Kept in order and NEVER deduplicated — `{{tab}}{{tab}}`
/// presses Tab twice, and the same variable name appearing twice is two fills.
///
/// `.variable` exists so the replay view can show a "fill this" step for the
/// ORIGINAL command. At delivery time `SavedCommandVariables.fill` has already
/// replaced every variable, so the plan there only has `.text` / `.key`.
enum SavedCommandSegment: Sendable, Equatable {
    case text(String)
    case variable(name: String, token: String, defaultValue: String?)
    case key(SavedCommandKey, count: Int)
}

extension SavedCommand {
    /// A fill/Confirm sheet is needed for ordinary variables AND for keys: a
    /// key-only command still deserves one look, because picking it presses
    /// keys (possibly Return) on the user's behalf.
    var needsFillSheet: Bool {
        SavedCommandVariables.hasVariables(command) || SavedCommandPlan.hasKeys(command)
    }

    /// Compact badge for list rows (palette, right-click drill-down, settings):
    /// `⏎` when the command submits, otherwise the pressed keys' glyphs.
    /// Nil for a plain command, so callers draw nothing extra.
    var keyBadge: String? {
        guard case .success(let plan) = SavedCommandPlan.parse(command), plan.hasKeys else { return nil }
        if plan.submits { return SavedCommandKey.enter.symbol }
        return plan.keyPresses.map(\.symbol).joined()
    }
}

enum SavedCommandPlanError: Error, Equatable, Sendable {
    /// `{{delete:0}}`, `{{delete:21}}` — repeat count is 1…20.
    case repeatCountOutOfRange(key: SavedCommandKey, count: Int)
    /// `{{tab:abc}}`, `{{tab:}}` — the name is a reserved key but the suffix
    /// is not a plain integer. Silently treating it as text would leave the
    /// user believing a key was configured when nothing will be pressed.
    case invalidKeyRepeat(key: SavedCommandKey, suffix: String)
    /// `{{Tab}}`, `{{ctrl_c}}`, `{{tab }}` — a near-miss of a reserved word.
    /// These are almost always a typo for a key, not an ordinary variable.
    case misspelledKey(written: String, meant: SavedCommandKey)
    /// `{{enter}}` may only be the very last segment; anything typed after a
    /// submit would land in the next command (or in a foreground program).
    case enterNotLast
    /// `{{enter:3}}` would submit three commands from one click.
    case enterCannotRepeat

    @MainActor
    var message: String {
        switch self {
        case .repeatCountOutOfRange(let key, let count):
            return String.localizedStringWithFormat(
                String(localized: "Key repetition must be between 1 and 20 (got %d for {{%@}}).", bundle: .ygbxResources),
                count, key.rawValue
            )
        case .invalidKeyRepeat(let key, let suffix):
            return String.localizedStringWithFormat(
                String(localized: "Invalid repeat for {{%@:%@}} — use a number from 1 to 20, e.g. {{%@:3}}; or just {{%@}} to press once.", bundle: .ygbxResources),
                key.rawValue, suffix, key.rawValue, key.rawValue
            )
        case .misspelledKey(let written, let meant):
            return String.localizedStringWithFormat(
                String(localized: "Unknown variable {{%@}} — did you mean the key {{%@}}?", bundle: .ygbxResources),
                written, meant.rawValue
            )
        case .enterNotLast:
            return String(localized: "{{enter}} must be the last item in the command.", bundle: .ygbxResources)
        case .enterCannotRepeat:
            return String(localized: "{{enter}} cannot be repeated — one command submits once.", bundle: .ygbxResources)
        }
    }
}

/// Parses a command into an ordered delivery plan.
///
/// Ordinary `{{name}}` / `{{name:default}}` placeholders are left INSIDE the
/// text segments: the fill form substitutes them first, then the command is
/// parsed again into its final plan. A key token is recognised only when the
/// whole `{{…}}` body is a reserved word, optionally followed by `:N` (a
/// plain integer). `{{branch:main}}` therefore stays an ordinary variable —
/// no ambiguity between "default value" and "press N times".
enum SavedCommandPlan {
    static let maxRepeat = 20

    private static let tokenPattern = try! NSRegularExpression(pattern: #"\{\{([^{}]*)\}\}"#)
    /// The name rule shared with `SavedCommandVariables` so a name the fill
    /// form recognises is always a name the plan segments too (one truth).
    private static let variableNamePattern = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_]+$"#)

    static func isValidVariableName(_ name: String) -> Bool {
        variableNamePattern.firstMatch(
            in: name, range: NSRange(name.startIndex..<name.endIndex, in: name)
        ) != nil
    }

    struct Plan: Sendable, Equatable {
        var segments: [SavedCommandSegment]

        var hasKeys: Bool {
            segments.contains { if case .key = $0 { return true } else { return false } }
        }

        var hasVariables: Bool {
            segments.contains { if case .variable = $0 { return true } else { return false } }
        }

        var submits: Bool {
            segments.contains { if case .key(.enter, _) = $0 { return true } else { return false } }
        }

        /// Keys actually pressed, in order, with repeats expanded. Used by the
        /// preview and by tests; text segments are irrelevant here.
        var keyPresses: [SavedCommandKey] {
            segments.flatMap { segment -> [SavedCommandKey] in
                guard case .key(let key, let count) = segment else { return [] }
                return Array(repeating: key, count: count)
            }
        }

        /// The command line the shell will report as finished when this plan
        /// only types text and (optionally) ends with `{{enter}}`. Any other
        /// key (tab completion, delete…) edits the line in ways we cannot
        /// predict, so those plans return nil and a run is left unpaired.
        var expectedFinishedCommand: String? {
            var typed = ""
            for (index, segment) in segments.enumerated() {
                switch segment {
                case .text(let text):
                    typed += text
                case .variable:
                    return nil
                case .key(.enter, _) where index == segments.count - 1:
                    break
                case .key:
                    return nil
                }
            }
            let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// - Returns: the plan, or an error for an invalid key token. Unknown
    ///   placeholders are text (they belong to `SavedCommandVariables`).
    static func parse(_ command: String) -> Result<Plan, SavedCommandPlanError> {
        var segments: [SavedCommandSegment] = []
        var cursor = command.startIndex

        let range = NSRange(command.startIndex..<command.endIndex, in: command)
        for match in tokenPattern.matches(in: command, range: range) {
            guard let tokenRange = Range(match.range(at: 0), in: command),
                  let bodyRange = Range(match.range(at: 1), in: command) else { continue }
            let body = String(command[bodyRange])

            let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts.first.map(String.init) ?? ""
            guard let key = SavedCommandKey(rawValue: name) else {
                // Not an exact reserved word. A near-miss (case, separator,
                // stray space) is almost certainly a key typo — flag it rather
                // than let it become a silent ordinary variable that is never
                // filled and never pressed.
                if let meant = Self.nearMissKey(name) {
                    return .failure(.misspelledKey(written: name, meant: meant))
                }
                // A well-formed ordinary variable becomes its own segment so
                // the replay view can show a "fill this" step. The name rule
                // matches `SavedCommandVariables` exactly; anything else is
                // left as text (brace expansion, hand-edited junk, …).
                if Self.isValidVariableName(name) {
                    if cursor < tokenRange.lowerBound {
                        segments.append(.text(String(command[cursor..<tokenRange.lowerBound])))
                    }
                    let defaultValue = parts.count == 2 && !parts[1].isEmpty ? String(parts[1]) : nil
                    segments.append(.variable(name: name, token: String(command[tokenRange]), defaultValue: defaultValue))
                    cursor = tokenRange.upperBound
                }
                continue
            }

            var count = 1
            if parts.count == 2 {
                let suffix = String(parts[1])
                guard !suffix.isEmpty, let parsed = Int(suffix) else {
                    // Reserved name + malformed suffix: report it, don't let
                    // `{{tab:abc}}` masquerade as an ordinary variable.
                    return .failure(.invalidKeyRepeat(key: key, suffix: suffix))
                }
                count = parsed   // the 1…20 guard below rejects 0 and negatives
            }

            if key == .enter && count != 1 {
                return .failure(.enterCannotRepeat)
            }
            guard (1...maxRepeat).contains(count) else {
                return .failure(.repeatCountOutOfRange(key: key, count: count))
            }

            if cursor < tokenRange.lowerBound {
                segments.append(.text(String(command[cursor..<tokenRange.lowerBound])))
            }
            segments.append(.key(key, count: count))
            cursor = tokenRange.upperBound
        }
        if cursor < command.endIndex {
            segments.append(.text(String(command[cursor..<command.endIndex])))
        }

        if let enterIndex = segments.firstIndex(where: {
            if case .key(.enter, _) = $0 { return true } else { return false }
        }), enterIndex != segments.index(before: segments.endIndex) {
            return .failure(.enterNotLast)
        }

        return .success(Plan(segments: segments))
    }

    /// Detects a typo'd key name: after case-folding and dropping spaces /
    /// hyphens / underscores, does it exactly equal a reserved key? Only such
    /// unambiguous near-misses are flagged — a real ordinary variable like
    /// `{{branch}}` never matches, so it stays a fill field.
    private static func nearMissKey(_ written: String) -> SavedCommandKey? {
        func canonical(_ s: String) -> String {
            String(s.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" })
        }
        let wanted = canonical(written)
        // If `written` is already canonical, a real key would have matched
        // rawValue above; treating it as a miss here would flag every ordinary
        // variable. Only non-canonical spellings (case, spaces, separators)
        // reach this point as potential key typos.
        guard !wanted.isEmpty, wanted != written else { return nil }
        return SavedCommandKey.allCases.first { canonical($0.rawValue) == wanted }
    }

    /// Fast check for the three activation sites: only commands with a real
    /// key token need the segmented path; everything else keeps `fill`.
    static func hasKeys(_ command: String) -> Bool {
        switch parse(command) {
        case .success(let plan): return plan.hasKeys
        case .failure: return true   // invalid key syntax still goes through
                                     // the plan so validation can surface it
        }
    }

    /// Renders key tokens as symbols for the preview. Ordinary `{{name}}`
    /// placeholders are left as-is so the fill form still shows what is
    /// waiting for a value.
    static func preview(_ command: String) -> String {
        let range = NSRange(command.startIndex..<command.endIndex, in: command)
        var result = command
        for match in tokenPattern.matches(in: command, range: range).reversed() {
            guard let tokenRange = Range(match.range(at: 0), in: result),
                  let bodyRange = Range(match.range(at: 1), in: command) else { continue }
            let body = String(command[bodyRange])
            let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts.first.map(String.init) ?? ""
            guard let key = SavedCommandKey(rawValue: name) else { continue }
            var count = 1
            if parts.count == 2, let parsed = Int(parts[1]), parsed > 0 { count = parsed }
            let glyph = count > 1 ? "\(key.symbol)×\(count)" : key.symbol
            result = result.replacingCharacters(in: tokenRange, with: glyph)
        }
        return result
    }
}
