import Foundation

/// One source of truth for the变量 cheat sheet in the UI. The palette badge,
/// the fill sheet, the replay steps and the settings cheat sheet all read
/// their glyphs/descriptions from here, so wording never drifts between them.
///
/// It is derived from `SavedCommandKey` (the parser's own vocabulary) rather
/// than hand-listed, so adding a key automatically adds it to every surface.
enum SavedCommandVariableCatalog {
    enum Entry: Hashable, Sendable {
        case fill(name: String, hint: String)
        case key(SavedCommandKey)
    }

    /// Fill-variable examples shown in the cheat sheet. These are templates
    /// (`{{name}}`), not live values — the name is whatever the user writes.
    static let fillExamples: [Entry] = [
        .fill(name: "{{name}}", hint: "fillVariableHint"),
        .fill(name: "{{name:default}}", hint: "fillDefaultVariableHint"),
    ]

    /// All reserved keys in parser order. Guaranteed to cover every case.
    static let keys: [Entry] = SavedCommandKey.allCases.map { .key($0) }

    /// Description localization key for an entry. Keys are English copy; the
    /// Chinese lives in zh-Hans.lproj/Localizable.strings.
    static func hintKey(for entry: Entry) -> String {
        switch entry {
        case .fill(_, let hint): return hint
        case .key(let key): return key.hintKey
        }
    }

    /// Token displayed in the cheat sheet (`{{tab}}`, `{{name}}`, …).
    static func token(for entry: Entry) -> String {
        switch entry {
        case .fill(let name, _): return name
        case .key(let key): return key.token
        }
    }

    /// Glyph shown beside a key entry; fill entries have none.
    static func symbol(for entry: Entry) -> String? {
        switch entry {
        case .fill: return nil
        case .key(let key): return key.symbol
        }
    }

    /// Whether this entry is the submitting one (drives the red treatment).
    static func isSubmit(_ entry: Entry) -> Bool {
        if case .key(.enter) = entry { return true }
        return false
    }
}

extension SavedCommandKey {
    /// Localization key for this key's one-line description. Colocated with
    /// the enum so a new key cannot be added without a description key.
    var hintKey: String {
        switch self {
        case .enter: return "keyHintEnter"
        case .tab: return "keyHintTab"
        case .backspace: return "keyHintBackspace"
        case .delete: return "keyHintDelete"
        case .left: return "keyHintLeft"
        case .right: return "keyHintRight"
        case .up: return "keyHintUp"
        case .down: return "keyHintDown"
        case .home: return "keyHintHome"
        case .end: return "keyHintEnd"
        case .esc: return "keyHintEsc"
        case .ctrlC: return "keyHintCtrlC"
        }
    }
}
