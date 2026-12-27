import AppKit

/// A persisted shortcut change, broadcast so an open menu can be rebuilt
/// without a relaunch. Settings is the only writer.
extension Notification.Name {
    static let ygbxShortcutsChanged = Notification.Name("ygbx.shortcuts.changed")
}

/// The modifier half of a shortcut, as a value type the settings file can
/// round-trip. Kept separate from `NSEvent.ModifierFlags` because that type
/// carries device/caps/lambda bits nobody wants in `settings.json`.
struct ShortcutModifiers: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let control = ShortcutModifiers(rawValue: 1 << 0)
    static let option = ShortcutModifiers(rawValue: 1 << 1)
    static let shift = ShortcutModifiers(rawValue: 1 << 2)
    static let command = ShortcutModifiers(rawValue: 1 << 3)

    /// `⌃⌥⇧⌘` in the order macOS prints them.
    var symbols: String {
        var out = ""
        if contains(.control) { out += "⌃" }
        if contains(.option) { out += "⌥" }
        if contains(.shift) { out += "⇧" }
        if contains(.command) { out += "⌘" }
        return out
    }

    init(rawValue: Int) { self.rawValue = rawValue }

    init(eventFlags: NSEvent.ModifierFlags) {
        var value: ShortcutModifiers = []
        if eventFlags.contains(.command) { value.insert(.command) }
        if eventFlags.contains(.option) { value.insert(.option) }
        if eventFlags.contains(.control) { value.insert(.control) }
        if eventFlags.contains(.shift) { value.insert(.shift) }
        self = value
    }

    var eventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.option) { flags.insert(.option) }
        if contains(.control) { flags.insert(.control) }
        if contains(.shift) { flags.insert(.shift) }
        return flags
    }
}

/// Depth-first lookup for a menu row already holding a combination. The
/// Settings page uses it so a rebind cannot quietly take ⌘O from Open Folder
/// (a row this table does not own): the conflict list would otherwise only
/// know about the commands that happen to be rebindable.
extension NSMenu {
    /// `skipping` is the combination the edited row currently holds — pressing
    /// the same keys again is a no-op, not a collision with itself.
    func item(owning binding: ShortcutBinding, skipping skipped: ShortcutBinding?) -> NSMenuItem? {
        if skipped == binding { return nil }
        for item in items {
            if let submenu = item.submenu,
               let hit = submenu.item(owning: binding, skipping: skipped) {
                return hit
            }
            guard !item.isSeparatorItem, !item.keyEquivalent.isEmpty else { continue }
            let candidate = ShortcutBinding(
                key: item.keyEquivalent,
                modifiers: ShortcutModifiers(eventFlags: item.keyEquivalentModifierMask)
            )
            if candidate == binding { return item }
        }
        return nil
    }
}

/// One key plus its modifiers — what a menu row's `keyEquivalent` needs and
/// what the Settings page shows.
///
/// Stored as its own display string (`⌃⌘E`): the settings file is meant to be
/// hand-editable, and a symbol string reads better there than a key-code
/// integer. `parse` also accepts the `ctrl+cmd+e` spelling for people who do
/// not want to type symbols.
struct ShortcutBinding: Equatable, Hashable, Sendable {
    /// Lowercased single character, or AppKit's function-key codepoint.
    let key: String
    let modifiers: ShortcutModifiers

    init?(key: String, modifiers: ShortcutModifiers) {
        let normalized = key.lowercased()
        guard normalized.count == 1, let scalar = normalized.unicodeScalars.first else { return nil }
        // A bare letter would shadow typing in the terminal, so an unmodified
        // binding is only legal for the function keys (arrows, F1–F20, …) —
        // the ones that produce no text anyway.
        if scalar.value < 0xF700,
           modifiers.isDisjoint(with: [.command, .option, .control]) {
            return nil
        }
        self.key = normalized
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        guard let characters = event.charactersIgnoringModifiers, !characters.isEmpty else { return nil }
        let key = String(characters.prefix(1))
        self.init(key: key, modifiers: ShortcutModifiers(eventFlags: event.modifierFlags))
    }

    /// `⌃⌘E` — what the row shows and what `settings.json` stores.
    var display: String { modifiers.symbols + Self.keyGlyph(for: key) }

    var stored: String { display }

    var eventFlags: NSEvent.ModifierFlags { modifiers.eventFlags }

    /// AppKit wants the bare key string; everything else lives in the
    /// modifier mask.
    var menuKeyEquivalent: String { key }

    static func parse(_ raw: String) -> ShortcutBinding? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("+") {
            var modifiers: ShortcutModifiers = []
            var key: String?
            for token in trimmed.split(separator: "+") {
                switch token.trimmingCharacters(in: .whitespaces).lowercased() {
                case "cmd", "command", "⌘": modifiers.insert(.command)
                case "opt", "option", "alt", "⌥": modifiers.insert(.option)
                case "ctrl", "control", "⌃": modifiers.insert(.control)
                case "shift", "⇧": modifiers.insert(.shift)
                case let other where other.count == 1:
                    key = other
                default:
                    return nil
                }
            }
            guard let key else { return nil }
            return ShortcutBinding(key: key, modifiers: modifiers)
        }

        var modifiers: ShortcutModifiers = []
        var remainder = ""
        for character in trimmed {
            switch character {
            case "⌘": modifiers.insert(.command)
            case "⌥": modifiers.insert(.option)
            case "⌃": modifiers.insert(.control)
            case "⇧": modifiers.insert(.shift)
            default: remainder.append(character)
            }
        }
        return ShortcutBinding(
            key: remainder.trimmingCharacters(in: .whitespaces),
            modifiers: modifiers
        )
    }

    /// Menus draw their own glyphs; this display form is for Settings and for
    /// the row's tooltip.
    private static func keyGlyph(for key: String) -> String {
        switch key {
        case "\u{F700}": return "↑"
        case "\u{F701}": return "↓"
        case "\u{F702}": return "←"
        case "\u{F703}": return "→"
        case "\u{F729}": return "↖"
        case "\u{F72B}": return "↘"
        case "\u{F72C}": return "⇞"
        case "\u{F72D}": return "⇟"
        case "\t": return "⇥"
        case "\r": return "↩"
        case "\u{7F}": return "⌫"
        case "\u{1B}": return "⎋"
        case " ": return "␣"
        default:
            guard let scalar = key.unicodeScalars.first else { return key }
            if (0xF704...0xF72B).contains(scalar.value) {
                return "F\(scalar.value - 0xF703)"
            }
            return key.uppercased()
        }
    }
}

/// Every app-level command whose key the user may rebind. Menu rows point at
/// these ids (`MenuRow.actionId`); the row keeps its default key for
/// documentation and `buildMenu` substitutes the user's binding on the way
/// out, so a rebind needs no code change anywhere else.
enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case toggleProjectFiles
    case toggleSidebar
    case locateCurrentTask
    case taskSwitcher
    case switchLastTask
    case nextAttentionTask
    case quickOpen
    case savedCommands
    case searchInContext
    case searchAllFolders
    case notifications
    /// Shows / hides the title-bar performance readout without touching the
    /// background sampling (`performance.monitoring`). Mirrors the prototype's
    /// ⌘⇧M HUD switch.
    case togglePerfReadout
    /// ⌘W puts the focused TASK away (archives it after confirming), never
    /// the window. The stored id stays `closeTab` so a settings.json written
    /// before the remaps still applies to this command. The window keeps its
    /// own (unbound) Close Window row.
    case closeTask = "closeTab"
    case splitRight
    case splitDown
    case zoomPane
    case composePrompt
    case quoteSelection

    var id: String { rawValue }

    /// Same English strings the menu rows already use, so the Settings list
    /// and the menu never name one command two ways.
    var titleKey: String {
        switch self {
        case .toggleProjectFiles: return "Toggle Project Files"
        case .toggleSidebar: return "Toggle Sidebar"
        case .locateCurrentTask: return "Locate Current Task"
        case .taskSwitcher: return "Task Switcher…"
        case .switchLastTask: return "Switch to Previous Task"
        case .nextAttentionTask: return "Next Task Needing Attention"
        case .quickOpen: return "Quick Open…"
        case .savedCommands: return "Saved Commands…"
        case .searchInContext: return "Find…"
        case .searchAllFolders: return "Search All Folders"
        case .notifications: return "Notifications"
        case .togglePerfReadout: return "Toggle Performance Readout"
        case .closeTask: return "Close Task"
        case .splitRight: return "Split Right"
        case .splitDown: return "Split Down"
        case .zoomPane: return "Zoom Pane"
        case .composePrompt: return "Compose Prompt…"
        case .quoteSelection: return "Quote Selection"
        }
    }

    var title: String {
        String(localized: String.LocalizationValue(titleKey), bundle: .ygbxResources)
    }

    /// Current keys as a menu hint (`⌃⌘E`), read from Settings on each use so
    /// a context menu cannot keep advertising a key the user has rebound.
    /// Static hints survive only for commands outside this table.
    @MainActor
    var currentHint: String {
        YgbxSettingsModel.shared.shortcuts.binding(for: self).display
    }

    /// The key the menu ships with. `⌃⌘E` is the one this table was built
    /// around: the sidebar's file tree used to have no shortcut at all.
    var defaultBinding: ShortcutBinding {
        switch self {
        case .toggleProjectFiles:
            return ShortcutBinding(key: "e", modifiers: [.control, .command])!
        case .toggleSidebar:
            return ShortcutBinding(key: "s", modifiers: [.control, .command])!
        case .locateCurrentTask:
            return ShortcutBinding(key: "l", modifiers: [.command])!
        case .taskSwitcher:
            return ShortcutBinding(key: "p", modifiers: [.command, .option])!
        case .switchLastTask:
            return ShortcutBinding(key: "`", modifiers: [.command, .option])!
        case .nextAttentionTask:
            return ShortcutBinding(key: "n", modifiers: [.command, .option])!
        case .quickOpen:
            return ShortcutBinding(key: "p", modifiers: [.command])!
        case .savedCommands:
            return ShortcutBinding(key: "p", modifiers: [.command, .shift])!
        case .searchInContext:
            return ShortcutBinding(key: "f", modifiers: [.command])!
        case .searchAllFolders:
            return ShortcutBinding(key: "f", modifiers: [.command, .shift])!
        case .notifications:
            return ShortcutBinding(key: "i", modifiers: [.command, .shift])!
        case .togglePerfReadout:
            return ShortcutBinding(key: "m", modifiers: [.command, .shift])!
        case .closeTask:
            return ShortcutBinding(key: "w", modifiers: [.command])!
        case .splitRight:
            return ShortcutBinding(key: "d", modifiers: [.command])!
        case .splitDown:
            return ShortcutBinding(key: "d", modifiers: [.command, .shift])!
        case .zoomPane:
            return ShortcutBinding(key: "e", modifiers: [.command, .shift])!
        case .composePrompt:
            return ShortcutBinding(key: "l", modifiers: [.command, .shift])!
        case .quoteSelection:
            return ShortcutBinding(key: "c", modifiers: [.command, .shift])!
        }
    }
}

/// The user's deviations from `ShortcutAction.defaultBinding`, keyed by
/// action. Equatable so Settings can autosave on change; `stored` keeps only
/// the deviations, so an untouched `settings.json` never grows a shortcut
/// block.
struct ShortcutTable: Equatable, Sendable {
    private(set) var overrides: [ShortcutAction: ShortcutBinding]

    init(overrides: [ShortcutAction: ShortcutBinding] = [:]) {
        self.overrides = overrides.filter { $0.value != $0.key.defaultBinding }
    }

    /// Tolerant read: unknown action ids (an older / newer build, or a typo)
    /// and unparseable strings are dropped instead of failing the whole table,
    /// and a value that equals the default is not an override.
    init(stored: [String: String]) {
        var parsed: [ShortcutAction: ShortcutBinding] = [:]
        for (id, raw) in stored {
            guard let action = ShortcutAction(rawValue: id),
                  let binding = ShortcutBinding.parse(raw),
                  binding != action.defaultBinding else { continue }
            parsed[action] = binding
        }
        self.init(overrides: parsed)
    }

    var stored: [String: String] {
        overrides.reduce(into: [:]) { out, pair in
            out[pair.key.rawValue] = pair.value.stored
        }
    }

    var isEmpty: Bool { overrides.isEmpty }

    func binding(for action: ShortcutAction) -> ShortcutBinding {
        overrides[action] ?? action.defaultBinding
    }

    func isOverridden(_ action: ShortcutAction) -> Bool {
        overrides[action] != nil
    }

    /// The first other action already sitting on `binding` — the Settings page
    /// refuses that keystroke instead of silently leaving two menu rows with
    /// the same key (AppKit would only ever fire the first one).
    func conflict(
        for binding: ShortcutBinding,
        excluding action: ShortcutAction
    ) -> ShortcutAction? {
        ShortcutAction.allCases.first { other in
            other != action && self.binding(for: other) == binding
        }
    }

    /// `nil` resets the action to its shipped key.
    mutating func set(_ binding: ShortcutBinding?, for action: ShortcutAction) {
        if let binding, binding != action.defaultBinding {
            overrides[action] = binding
        } else {
            overrides.removeValue(forKey: action)
        }
    }

    mutating func reset(_ action: ShortcutAction) {
        overrides.removeValue(forKey: action)
    }

    mutating func resetAll() {
        overrides.removeAll()
    }
}
