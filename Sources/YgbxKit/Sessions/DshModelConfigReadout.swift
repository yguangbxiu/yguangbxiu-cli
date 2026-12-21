import Foundation

/// Reads the model + thinking level dsh-tui keeps in **its own** config under
/// `~/.dsh-tui`. dsh-tui never puts `--model` / `--effort` on its launch
/// command — the user picks them inside the TUI and it writes `model.json`
/// and `effort.json`. Parsing the launch command alone therefore leaves a
/// dsh task with no readout, and the sidebar falls back to the agent name
/// ("DSH TUI") even though the concrete model is known on disk.
///
/// `model.json` / `effort.json` are GLOBAL (the last pick in any TUI). When
/// several dsh tasks run different models, only `session-index.json` knows
/// which model belongs to which conversation, so a known conversation id is
/// resolved through the index first and the global file is the fallback (a
/// brand-new session has no id yet, and the index can lag the launch).
/// The thinking level has no per-session plaintext source (it lives only in
/// the zstd transcript), so it stays on the global `effort.json`.
///
/// Kept as a small, injectable reader (home URL is a parameter) so the
/// mapping is unit-testable without touching the real home directory.
enum DshModelConfigReadout {
    /// dsh-tui's config directory, relative to the user's home.
    static let configFolderName = ".dsh-tui"

    static func read(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        conversationId: String? = nil
    ) -> SidebarModelReadout? {
        let base = home
            .appendingPathComponent(configFolderName, isDirectory: true)
        let model = indexedModel(base: base, conversationId: conversationId)
            ?? stringValue(base.appendingPathComponent("model.json"), key: "model")
        guard let model, !model.isEmpty else { return nil }
        let effort = stringValue(base.appendingPathComponent("effort.json"), key: "effort")
        return SidebarModelReadout(
            model: model,
            effort: (effort?.isEmpty ?? true) ? nil : effort
        )
    }

    /// `entries[<conversationId>].derived.model` from `session-index.json`.
    /// nil when the index is missing/unreadable, the conversation is not in
    /// it yet, or its entry carries no model.
    private static func indexedModel(base: URL, conversationId: String?) -> String? {
        guard let conversationId, !conversationId.isEmpty,
              let data = try? Data(contentsOf: base.appendingPathComponent("session-index.json")),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let entries = root["entries"] as? [String: Any],
              let entry = entries[conversationId] as? [String: Any],
              let derived = entry["derived"] as? [String: Any],
              let raw = derived["model"] as? String
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringValue(_ url: URL, key: String) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let raw = dict[key] as? String
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
