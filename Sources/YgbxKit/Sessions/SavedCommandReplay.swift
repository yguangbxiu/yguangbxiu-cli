import Foundation

/// A step-by-step replay of what a saved command will do, derived ENTIRELY from
/// `SavedCommandPlan.parse`. There is no second parser here: the same segments
/// the delivery path consumes are expanded into a timeline the user can play
/// back while editing. If the plan changes, the replay follows automatically.
enum SavedCommandReplay {
    struct Step: Sendable, Equatable, Identifiable {
        let id: Int
        /// Localization key for the step's action text (English copy).
        let labelKey: String
        /// Arguments for the label's `%@` / `%d` placeholders, already strings.
        let labelArgs: [String]
        /// Glyph drawn in the step's number slot: `⇥`, `⌫`, `⏎`, `"`, `●`.
        let glyph: String
        /// The input line AFTER this step runs (variables shown as their
        /// resolved example value, keys applied where deterministic).
        let lineAfter: String
        /// Optional explanation shown under the line for this step.
        let noteKey: String?
        /// Semantic role, so the view can colour submit/danger steps.
        let role: Role

        enum Role: Sendable, Equatable {
            case type, fill, key, submit, done
        }
    }

    /// Example values used when the command is replayed from raw text (the
    /// real fill form's values are not available yet during editing). A fill
    /// with an explicit default uses it; otherwise a short, stable sample.
    nonisolated static func exampleValue(for name: String, defaultValue: String?) -> String {
        if let defaultValue, !defaultValue.isEmpty { return defaultValue }
        switch name.lowercased() {
        case "branch": return "main"
        case "service": return "api"
        case "namespace", "env": return "default"
        case "port", "local": return "8080"
        default: return name
        }
    }

    /// Expands a raw command into ordered steps. `{{tab:5}}` becomes five
    /// separate key steps; `{{enter}}` becomes a submit step plus a done step.
    /// Invalid key syntax yields a single error step (with the message from
    /// the plan error) instead of a misleading partial timeline.
    nonisolated static func steps(for command: String) -> [Step] {
        let plan: SavedCommandPlan.Plan
        switch SavedCommandPlan.parse(command) {
        case .success(let parsed): plan = parsed
        case .failure(let error):
            return [Step(
                id: 0,
                labelKey: "replayInvalidCommand %@",
                labelArgs: [error.plainMessage],
                glyph: "!",
                lineAfter: "",
                noteKey: "replayFixHint",
                role: .done
            )]
        }

        var steps: [Step] = []
        var line = ""
        func add(_ labelKey: String, _ args: [String], _ glyph: String,
                 _ noteKey: String? = nil, _ role: Step.Role) {
            steps.append(Step(
                id: steps.count, labelKey: labelKey, labelArgs: args,
                glyph: glyph, lineAfter: line, noteKey: noteKey, role: role
            ))
        }

        for segment in plan.segments {
            switch segment {
            case .text(let text):
                guard !text.isEmpty else { continue }
                line += text
                add("replayTyped %@", [text], "\"", "replayTypedNote", .type)

            case .variable(let name, let token, let defaultValue):
                let value = exampleValue(for: name, defaultValue: defaultValue)
                line += value
                add("replayFilled %@ = %@", [token, value], "●", "replayFilledNote", .fill)

            case .key(let key, let count):
                if key == .enter {
                    add("replaySubmit %@", [key.symbol], key.symbol,
                        "replaySubmitNote", .submit)
                    line = ""
                    add("replayDone", [], "✓", nil, .done)
                    continue
                }
                for index in 1...count {
                    let before = line
                    switch key {
                    case .backspace: line = String(line.dropLast())
                    case .delete: line = String(line.dropFirst())
                    default: break   // cursor/history keys don't change text here
                    }
                    let note: String? = key == .tab ? "replayCompletionNote"
                        : (before != line ? "replayChangedLineNote" : nil)
                    add("replayKeyPress %@ %@ %@", [key.rawValue, "\(index)", "\(count)"],
                        key.symbol, note, .key)
                }
            }
        }

        if steps.isEmpty {
            add("replayNothing", [], "—", "replayNothingNote", .done)
        }
        return steps
    }
}

extension SavedCommandPlanError {
    /// A language-neutral description for embedding in a replay error step.
    /// The localized form is `message` (MainActor); the replay view calls that
    /// at render time, this one exists for pure/testable step construction.
    nonisolated var plainMessage: String {
        switch self {
        case .repeatCountOutOfRange(let key, let count):
            return "repeat \(count) out of range for {{\(key.rawValue)}}"
        case .invalidKeyRepeat(let key, let suffix):
            return "invalid repeat {{\(key.rawValue):\(suffix)}}"
        case .misspelledKey(let written, let meant):
            return "{{\(written)}} maybe {{\(meant.rawValue)}}"
        case .enterNotLast:
            return "{{enter}} must be last"
        case .enterCannotRepeat:
            return "{{enter}} cannot repeat"
        }
    }
}
