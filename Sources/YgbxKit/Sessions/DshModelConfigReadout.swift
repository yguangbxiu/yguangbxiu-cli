import Foundation

/// Reads the model + thinking level dsh-tui keeps in **its own** config under
/// `~/.dsh-tui`. dsh-tui never puts `--model` / `--effort` on its launch
/// command — the user picks them inside the TUI and it writes `model.json`
/// and `effort.json`. Parsing the launch command alone therefore leaves a
/// dsh task with no readout, and the sidebar falls back to the agent name
/// ("DSH TUI") even though the concrete model is known on disk.
///
/// Kept as a small, injectable reader (home URL is a parameter) so the
/// mapping is unit-testable without touching the real home directory.
enum DshModelConfigReadout {
    /// dsh-tui's config directory, relative to the user's home.
    static let configFolderName = ".dsh-tui"

    static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> SidebarModelReadout? {
        let base = home
            .appendingPathComponent(configFolderName, isDirectory: true)
        let model = stringValue(base.appendingPathComponent("model.json"), key: "model")
        guard let model, !model.isEmpty else { return nil }
        let effort = stringValue(base.appendingPathComponent("effort.json"), key: "effort")
        return SidebarModelReadout(
            model: model,
            effort: (effort?.isEmpty ?? true) ? nil : effort
        )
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
