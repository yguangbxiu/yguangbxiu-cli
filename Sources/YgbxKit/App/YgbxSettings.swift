import AppKit
import Foundation
import GhosttyKit

/// Reads `~/.ygbx-cli/settings.json` and forwards its `terminal.*` section to
/// libghostty. JSONC-tolerant (line + block comments stripped before parse).
///
/// The schema has two layers:
///   - YguangbxiuCli-specific keys (`agent`, `sidebar`, `tab`, …) — parsed by
///     the app, currently mostly template placeholders until each is
///     individually wired
///   - `terminal.*` — flattened to ghostty's key=value format and pushed via
///     `ghostty_config_load_string`, so the user's keys ride on top of ghostty's
///     own `~/.config/ghostty/config` defaults (last write wins).
enum YgbxSettings {
    static let pairedThemeSchemaVersion = 2

    /// Settings home. Abbreviated names must stay at least `ygbx-cli` (the
    /// full product name is `YguangbxiuCli`), which is why this is not
    /// `~/.ygbx`; `YgbxLegacyMigration` carries a pre-rename file over.
    static let directoryName = ".ygbx-cli"

    static let directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(directoryName, isDirectory: true)

    static let url: URL = directory.appendingPathComponent("settings.json")

    /// Initial `settings.json` written on first launch when the user has no
    /// existing ghostty config to import. The appearance block is the one
    /// active default: its schema marker distinguishes a new install from an
    /// upgraded legacy "Default" user who must keep inheriting Ghostty.
    /// Everything else stays commented out until the user opts in.
    static let defaultTemplate: String = """
    // ygbx settings
    // Docs: https://github.com/iAmCorey/ygbx#configuration
    // Uncomment a line to override the default.
    {
      // === ygbx-specific ===
      // "agents": {
      //   "default": "claude"
      // },
      // "ssh": {
      //   "remoteAgentDetection": true
      // },
      // "sidebar": {
      //   "mode": "full",
      //   "particleStyle": "cursor", // cursor, prompt, reticle, bars, node, meteor, arc, photon, off
      //   "scanStyle": "auto", // auto, prism, edge, veil, grid, base, ripple, off
      //   "flowSpeed": "standard", // slow, standard, fast
      //   "fontSize": 16,  // left sidebar text; 10...20, scales all rows
      //   "taskWindow": "7d", // 1d, 3d, 7d, 14d, 30d, all — folder task history
      //   "visibleTasks": 5  // main tasks per folder before "More tasks"; 1...20
      // },
      "appearance": {
        "themeSchemaVersion": 2,
        "mode": "system",
        "lightTheme": "\(YgbxTerminalTheme.defaultLightStoredValue)",
        "darkTheme": "\(YgbxTerminalTheme.defaultDarkStoredValue)"
      },

      // === Terminal rendering (forwarded to libghostty) ===
      // ghostty key reference: https://ghostty.org/docs/config/reference
      "terminal": {
        // "font-family": "JetBrains Mono",
        // "font-size": 16,
        // "background-opacity": 0.85,
        // macOS 26+: "macos-glass-regular" | "macos-glass-clear" for Liquid Glass
        // "background-blur": "macos-glass-regular"
      }
    }
    """

    /// Parses settings.json into a dictionary, or nil if the file is missing
    /// or unparseable. `.json5Allowed` accepts `//` and `/* */` comments
    /// natively (macOS 12+, ygbx's floor is 14). Logs but doesn't surface
    /// UI errors — ygbx still launches with libghostty defaults.
    static func loadParsed() -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) else {
            NSLog("ygbx-cli: settings.json parse failed")
            return nil
        }
        return obj as? [String: Any]
    }

    /// Translates the `terminal.*` subdict to ghostty's flat key=value format
    /// and pushes via `ghostty_config_load_string`. Called after
    /// `ghostty_config_load_default_files` so user's ygbx-side keys win over
    /// anything in `~/.config/ghostty/config`. Theme lines emit first; any
    /// user-set `terminal.cursor-color` / `background` / `palette` override
    /// per ghostty last-write-wins.
    @MainActor
    static func apply(
        parsed: [String: Any]?,
        to config: ghostty_config_t?,
        themes: [YgbxTerminalTheme] = YgbxTerminalTheme.availableThemes()
    ) {
        guard let config,
              let parsed else { return }
        let terminal = parsed["terminal"] as? [String: Any] ?? [:]
        var lines: [String] = []
        if let rawTheme = effectiveThemeValue(
            parsed: parsed,
            systemIsDark: YgbxSettingsModel.shared.systemAppearanceIsDark
        ) {
            if let theme = YgbxTerminalTheme.theme(
                for: rawTheme,
                in: themes
            ) {
                if theme.isBundled {
                    lines.append(contentsOf: theme.lines)
                } else if let sourceURL = theme.userThemeURL {
                    // Apply a selected user theme after Ghostty's own config so
                    // the picker behaves like bundled themes. Keep the actual
                    // file path as the parser source: relative path options and
                    // diagnostics must resolve against the theme file.
                    loadGhosttyLines(
                        theme.loadableLines,
                        sourceName: sourceURL.path,
                        into: config
                    )
                } else {
                    lines.append(contentsOf: formatGhosttyLines(key: "theme", value: theme.storedValue))
                }
            } else if !rawTheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Raw JSON users can still point at a custom Ghostty theme
                // path or name. Namespaced bundled values are handled above.
                lines.append(contentsOf: formatGhosttyLines(key: "theme", value: rawTheme))
            }
        }
        for key in terminal.keys.sorted() where key != "theme" {
            if let value = terminal[key] {
                // The core must NEVER own select-to-copy: it copies raw cell
                // text (box-drawing code-block gutters included). ygbx owns it
                // in `publishSelectionPoint` with sanitized text. Pin the
                // core-side key off regardless of what settings.json says;
                // the user toggle still gates ygbx's own copy.
                if key == "copy-on-select" {
                    lines.append("copy-on-select = false")
                } else {
                    lines.append(contentsOf: formatGhosttyLines(key: key, value: value))
                }
            }
        }
        // Derive the terminal surface opacity from the glass blur when the user
        // set no explicit `background-opacity`, so every path behaves the same
        // (the Settings dropdown, hand-edited settings.json, and inherited
        // ghostty config): a glass style needs a see-through terminal for the
        // glass to read through, while ygbx's "off" (`false`) forces it fully
        // opaque — otherwise an inherited ghostty `background-opacity` would
        // leave the terminal see-through with the glass gone.
        if terminal["background-opacity"] == nil, let blur = blurString(from: terminal["background-blur"]) {
            if isGlassBlur(blur) {
                lines.append("background-opacity = \(Theme.defaultGlassOpacity)")
            } else if isBlurExplicitlyOff(blur) {
                lines.append("background-opacity = 1")
            }
            // A ghostty-native numeric blur — leave opacity alone.
        }
        loadGhosttyLines(lines, sourceName: "ygbx-settings", into: config)
    }

    private static func loadGhosttyLines(
        _ lines: [String],
        sourceName: String,
        into config: ghostty_config_t
    ) {
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { return }
        text.withCString { cstr in
            sourceName.withCString { source in
                ghostty_config_load_string(config, cstr, UInt(strlen(cstr)), source)
            }
        }
    }

    /// Resolves the palette ygbx should inject into libghostty. Kept pure so
    /// schema precedence and system/light/dark behavior can be pinned in unit
    /// tests without consulting the process's real macOS appearance.
    static func effectiveThemeValue(
        parsed: [String: Any]?,
        systemIsDark: Bool
    ) -> String? {
        let terminal = parsed?["terminal"] as? [String: Any] ?? [:]
        let appearance = parsed?["appearance"] as? [String: Any] ?? [:]

        if hasPairedThemeSchema(appearance) {
            let mode = (appearance["mode"] as? String)
                .flatMap(YgbxAppearanceMode.init(rawValue:))
                ?? .system
            let isDark = mode.resolvesDark(systemIsDark: systemIsDark)
            let key = isDark ? "darkTheme" : "lightTheme"
            let fallback = isDark
                ? YgbxTerminalTheme.defaultDarkStoredValue
                : YgbxTerminalTheme.defaultLightStoredValue
            let raw = (appearance[key] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return raw?.isEmpty == false ? raw : fallback
        }

        // Legacy configurations stay byte-for-byte effective until Settings
        // performs the one-way migration into the paired appearance schema.
        let legacy = (terminal["theme"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return legacy?.isEmpty == false ? legacy : nil
    }

    /// A version marker makes the all-default new schema distinguishable from
    /// the legacy state where no `terminal.theme` meant "inherit Ghostty".
    /// The three original paired keys remain implicit markers so settings
    /// written by prerelease builds of this feature keep working.
    static func hasPairedThemeSchema(_ appearance: [String: Any]) -> Bool {
        appearance.keys.contains("themeSchemaVersion")
            || appearance.keys.contains("mode")
            || appearance.keys.contains("lightTheme")
            || appearance.keys.contains("darkTheme")
    }

    /// Builds the full libghostty configuration used at app start and for
    /// runtime reloads. Keep this as the single source for precedence:
    /// ghostty defaults -> ygbx baselines -> ~/.ygbx-cli/settings.json.
    /// Ownership: the caller owns the returned config and must keep it
    /// alive until the NEXT config replaces it, then free it — see
    /// `LibghosttyApp.currentConfig` for why freeing sooner is unsafe.
    @MainActor
    static func makeGhosttyConfig() -> ghostty_config_t? {
        let config = ghostty_config_new()
        guard config != nil else { return nil }
        ghostty_config_load_default_files(config)
        let parsed = loadParsed()
        applyBaseline(to: config, parsed: parsed)
        apply(parsed: parsed, to: config)
        ghostty_config_finalize(config)
        return config
    }

    /// Ygbx's explicit ghostty overrides. Applied AFTER
    /// `ghostty_config_load_default_files` so they win over the user's own
    /// ghostty config, but BEFORE the settings.json `terminal.*` pass so each
    /// key can still be overridden from ~/.ygbx-cli/settings.json.
    /// - cursor-click-to-move: click anywhere on the current zsh / bash prompt
    ///   to jump the shell cursor there (the shell wrapper emits the OSC 133
    ///   `cl=line` markers libghostty needs).
    /// - copy-on-select: pinned `false` so ghostty's CORE never writes the raw
    ///   selection to the system clipboard. Agent TUIs paint code blocks with
    ///   box-drawing gutters (`│ `) as real cells; a core copy-on-select copies
    ///   those verbatim and pasting `│ curl …` fails. Select-to-copy is now
    ///   owned by the app in `publishSelectionPoint`, which writes the
    ///   `TerminalCopySanitizer`-cleaned selection. Turn off the core write is
    ///   mandatory: overwriting afterwards races with the core's own write.
    ///   The user-facing toggle (`terminal.copy-on-select`) is decoupled — it
    ///   still gates whether ygbx copies on selection; only the raw core write
    ///   is disabled here.
    /// - macos-option-as-alt: an UNSET value makes libghostty guess per
    ///   keyboard layout (`detectOptionAsAlt` — US layouts default to Option
    ///   acting as Alt, ghostty.app's behavior). ygbx's promised default is
    ///   macOS-native Option (special characters / IME), so pin `false`;
    ///   users opt into Alt via `terminal.macos-option-as-alt` (issue #46).
    /// - confirm-close-surface: ghostty defaults to true, but in ygbx "a
    ///   process is running" includes every working agent — confirming each
    ///   ⌘W on an active Claude tab would tax ygbx's core workflow. Pin
    ///   false (today's behavior); users opt into the guard via
    ///   `terminal.confirm-close-surface`.
    /// - font-size: ygbx's default is 16 (ghostty itself defaults to 13).
    ///   Declared here so the Settings stepper shows the size the terminal
    ///   really renders; `terminal.font-size` in settings.json still wins.
    static let baselineConfig = "cursor-click-to-move = true\ncopy-on-select = false\n"
        + "macos-option-as-alt = false\nconfirm-close-surface = false\n"
        + "font-size = 16\n"

    /// A `theme = light:…,dark:…` line pointing at two EMPTY sentinel theme
    /// files. The core's color-scheme machinery (CSI ?996n query, mode 2031
    /// reports, conditional resolution) only works when the config USES a
    /// conditional key — `changeConditionalState` short-circuits to "nothing
    /// to do" otherwise, and the termio-side scheme value (what 996 answers
    /// with) is only ever written during that rebuild. Verified: without
    /// this, `ghostty_surface_set_color_scheme` updates surface state that
    /// no report ever reads, and every query answers "light" forever. The
    /// sentinel files are deliberately empty (comments only): they change no
    /// colors — ygbx's own concrete color lines load after baseline and
    /// stay the single source of the palette.
    private static let conditionalThemeLine: String? = {
        let dir = YgbxShellIntegration.ygbxAppSupport("themes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stub = """
        # ygbx sentinel theme — intentionally empty. Its presence switches
        # ghostty's conditional-theme machinery on so color-scheme queries
        # (CSI ?996n) and mode 2031 reports follow ygbx's active theme.

        """
        let sentinel: (String) -> String? = { name in
            let path = dir.appendingPathComponent(name).path
            YgbxShellIntegration.writeFile(at: path, contents: stub)
            return FileManager.default.fileExists(atPath: path) ? path : nil
        }
        guard let light = sentinel("conditional-light"),
              let dark = sentinel("conditional-dark") else { return nil }
        return "theme = light:\(light),dark:\(dark)\n"
    }()

    @MainActor
    private static func applyBaseline(to config: ghostty_config_t?, parsed: [String: Any]?) {
        guard let config else { return }
        var text = baselineConfig
        // The sentinel `theme` line must ONLY load when ygbx itself emits the
        // final colors afterwards (paired/bundled themes, or an explicit
        // settings.json theme). In the legacy "inherit Ghostty" state
        // (effectiveThemeValue == nil, ygbx writes no theme at all) a later
        // theme line REPLACES the user's own `~/.config/ghostty/config` theme
        // at finalize — the sentinel would wipe their colors to defaults
        // (Codex P1). Those users keep their theme and lose only the 996
        // color-scheme report, same as before this feature.
        if effectiveThemeValue(
            parsed: parsed,
            systemIsDark: YgbxSettingsModel.shared.systemAppearanceIsDark
        ) != nil, let themeLine = conditionalThemeLine {
            text += themeLine
        }
        text.withCString { cstr in
            "ygbx-baseline".withCString { source in
                ghostty_config_load_string(config, cstr, UInt(strlen(cstr)), source)
            }
        }
    }

    /// The `background-blur` string vocabulary, in ONE place — two sites had
    /// diverged on whether `"0"` counts as off.
    static func isGlassBlur(_ raw: String) -> Bool { raw.hasPrefix("macos-glass") }
    /// Explicit off (`"false"`/`"0"`) — nil/unset is deliberately NOT "off"
    /// (an unset value must leave inherited ghostty config behavior alone).
    static func isBlurExplicitlyOff(_ raw: String) -> Bool { raw == "false" || raw == "0" }

    /// Normalize a raw `background-blur` JSON value to its ghostty string form.
    /// Users can write it as a string (`"macos-glass-regular"`), a JSON bool
    /// (`false` = off), or an integer radius — `as? String` alone would drop
    /// the latter two to `nil`, which reads as "unset" and silently deletes the
    /// key on the next save. Coercing here keeps every form round-tripping.
    static func blurString(from value: Any?) -> String? {
        if let str = value as? String { return str }
        if let num = value as? NSNumber {
            return CFGetTypeID(num) == CFBooleanGetTypeID()
                ? (num.boolValue ? "true" : "false")
                : num.stringValue
        }
        return nil
    }

    private static func formatGhosttyLines(key: String, value: Any) -> [String] {
        if let str = value as? String {
            return ["\(key) = \(str)"]
        }
        if let num = value as? NSNumber {
            // Discriminate bool from numeric — NSNumber bridges both.
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return ["\(key) = \(num.boolValue ? "true" : "false")"]
            }
            return ["\(key) = \(num.stringValue)"]
        }
        if let arr = value as? [Any] {
            // Ghostty's multi-value keys (e.g. `keybind`) use repeated lines.
            return arr.flatMap { formatGhosttyLines(key: key, value: $0) }
        }
        return []
    }

    static func writeDefaultTemplate() {
        ensureDirectory()
        try? defaultTemplate.write(to: url, atomically: true, encoding: .utf8)
    }

    /// `mkdir -p ~/.ygbx-cli/`. Idempotent.
    static func ensureDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Pretty-printed, sorted-keys, atomic write of a top-level dict to
    /// `settings.json`. Drops the write on serialization failure rather than
    /// surfacing — same behavior as `loadParsed` on the read side.
    static func write(_ object: [String: Any]) {
        ensureDirectory()
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        ) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// First-launch onboarding: when `~/.ygbx-cli/` doesn't exist, ask the user
/// whether to import their existing `~/.config/ghostty/config` (if present)
/// or start from a blank ygbx template. Either way creates `settings.json`
/// so subsequent launches skip this branch.
@MainActor
enum YgbxOnboarding {
    static func runIfNeeded() {
        // Gate on the settings.json file existing rather than the directory —
        // a previous run could have created `~/.ygbx-cli/` but failed to write
        // the file (disk full, perms), and skipping onboarding forever in
        // that state leaves the user with no settings at all.
        let fm = FileManager.default
        guard !fm.fileExists(atPath: YgbxSettings.url.path) else { return }

        let ghosttyConfig = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/ghostty/config")

        if fm.fileExists(atPath: ghosttyConfig.path) {
            promptGhosttyImport(from: ghosttyConfig)
        } else {
            YgbxSettings.writeDefaultTemplate()
        }
    }

    private static func promptGhosttyImport(from path: URL) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Welcome to YguangbxiuCli", bundle: .ygbxResources)
        alert.informativeText = String(localized: "We found your existing ghostty configuration. Would you like to import it into YguangbxiuCli?\n\nYou can change settings any time via Help → Open Settings.", bundle: .ygbxResources)
        alert.addButton(withTitle: String(localized: "Use ghostty settings", bundle: .ygbxResources))
        alert.addButton(withTitle: String(localized: "Start fresh", bundle: .ygbxResources))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            importGhosttyConfig(from: path)
        default:
            YgbxSettings.writeDefaultTemplate()
        }
    }

    /// Reads a ghostty flat-format config, drops comments, and writes the
    /// equivalent JSON under `terminal.*`. The source file is never modified —
    /// ygbx owns its own copy after import so future ghostty edits won't leak
    /// in (and vice versa).
    private static func importGhosttyConfig(from path: URL) {
        guard let raw = try? String(contentsOf: path, encoding: .utf8) else {
            YgbxSettings.writeDefaultTemplate()
            return
        }
        var terminal: [String: Any] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(trimmed[trimmed.index(after: eq)...])
                .trimmingCharacters(in: .whitespaces)
            let value = parseGhosttyValue(rawValue)
            // Ghostty's `keybind` and a few other keys express multi-value
            // bindings as repeated lines — preserve them as a JSON array so
            // `formatGhosttyLines` can re-emit the repeated form.
            if var existing = terminal[key] as? [Any] {
                existing.append(value)
                terminal[key] = existing
            } else if let existing = terminal[key] {
                terminal[key] = [existing, value]
            } else {
                terminal[key] = value
            }
        }
        YgbxSettings.write(["terminal": terminal])
    }

    private static func parseGhosttyValue(_ raw: String) -> Any {
        var s = raw
        if s.hasPrefix("\""), s.hasSuffix("\""), s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        if let i = Int(s) { return i }
        if let d = Double(s) { return d }
        if s == "true" { return true }
        if s == "false" { return false }
        return s
    }
}
