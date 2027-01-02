import Foundation
import SwiftUI

/// Concrete model + thinking level for a task's agent launch, parsed from the
/// launch command / saved agent options (`--model <name>`, `--effort <level>`,
/// `model_reasoning_effort=...` and common aliases). This is what the sidebar
/// second line shows instead of only the agent brand: e.g.
/// `deepseek-v4.1-flash max`. Pure + deterministic so it is unit-testable.
struct SidebarModelReadout: Equatable {
    let model: String
    let effort: String?

    var text: String {
        guard let effort, !effort.isEmpty else { return model }
        return model + " " + effort
    }

    /// Parse the first model/effort flags out of a shell command line. Returns
    /// nil when no concrete model was named — callers fall back to the agent
    /// name rather than inventing one.
    static func parse(command: String?) -> SidebarModelReadout? {
        guard let command, !command.isEmpty else { return nil }
        let tokens = shellTokens(command)
        var model: String?
        var effort: String?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            let lower = token.lowercased()

            if let equal = token.firstIndex(of: "=") {
                let key = String(token[..<equal]).lowercased()
                let value = cleaned(String(token[token.index(after: equal)...]))
                if key == "--model" || key == "-m" {
                    if model == nil { model = value }
                } else if isEffortKey(key) {
                    if effort == nil { effort = normalizedEffort(value) }
                }
                index += 1
                continue
            }

            if lower == "--model" || lower == "-m" {
                if let next = valueToken(after: index, in: tokens) {
                    if model == nil { model = next }
                    index += 2
                    continue
                }
            } else if isEffortKey(lower) {
                if let next = valueToken(after: index, in: tokens) {
                    if effort == nil { effort = normalizedEffort(next) }
                    index += 2
                    continue
                }
            } else if let embedded = embeddedEffort(in: token) {
                if effort == nil { effort = normalizedEffort(embedded) }
            }
            index += 1
        }
        guard let model, !model.isEmpty else { return nil }
        return SidebarModelReadout(
            model: model,
            effort: (effort?.isEmpty ?? true) ? nil : effort
        )
    }

    private static func isEffortKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        switch trimmed {
        case "effort", "effort-level", "reasoning", "reasoning-effort",
             "reasoning-level", "thinking", "thinking-level", "model-reasoning-effort":
            return true
        default:
            return trimmed.hasSuffix("reasoning_effort")
                || trimmed.hasSuffix("reasoning.effort")
        }
    }

    private static func valueToken(after index: Int, in tokens: [String]) -> String? {
        guard index + 1 < tokens.count else { return nil }
        let next = cleaned(tokens[index + 1])
        guard !next.isEmpty, !next.hasPrefix("-") else { return nil }
        return next
    }

    /// `-c model_reasoning_effort=high` arrives as a standalone token without a
    /// leading flag key; pull the value after the last `=`.
    private static func embeddedEffort(in token: String) -> String? {
        let lower = token.lowercased()
        for marker in ["model_reasoning_effort=", "reasoning_effort=", "reasoning.effort="] {
            if let range = lower.range(of: marker) {
                let start = token.index(token.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.upperBound))
                return cleaned(String(token[start...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"',")))
            }
        }
        return nil
    }

    private static func cleaned(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedEffort(_ raw: String) -> String {
        cleaned(raw).lowercased()
    }

    /// Shell-ish splitter: whitespace separates words, single/double quotes
    /// group them, and backslash escapes the next non-single-quoted char.
    static func shellTokens(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for ch in command {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\", quote != "'" {
                escaped = true
                continue
            }
            if let active = quote {
                if ch == active {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}

/// Second-line model readout: mono model name (truncatable) + a small tinted
/// effort chip (max orange / high violet / medium blue / low muted). Mirrors
/// `.model-meta` in `prototype-gui-v5.html`; effort never shrinks so the
/// thinking level stays readable in a narrow sidebar.
struct SidebarModelReadoutView: View {
    let readout: SidebarModelReadout

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: readout.model)
                .font(Theme.sidebarMono(9.5))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)
            if let effort = readout.effort, !effort.isEmpty {
                let tint = Theme.sidebarEffortTint(effort)
                Text(verbatim: effort)
                    .font(Theme.sidebarMono(8.5))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .frame(height: 13)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .fill(tint.opacity(0.11))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .strokeBorder(tint.opacity(0.22), lineWidth: 1)
                    )
                    .layoutPriority(1)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: readout.text))
    }
}
