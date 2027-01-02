import Foundation
import Observation

/// Where a saved command is offered. `project` stores the workspace folder it
/// was saved from (standardized absolute path); the store decides visibility
/// from the current workspace + shell cwd, so a command saved in `yarn-web`
/// doesn't show up while the user is in another project.
enum SavedCommandScope: Hashable, Sendable, Codable {
    case global
    case project(String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case path
    }

    private enum Kind: String, Codable {
        case global
        case project
    }

    var projectPath: String? {
        if case .project(let path) = self { return path }
        return nil
    }

    /// Normalized form used for comparison and storage. Trailing slashes and
    /// `..` segments must not produce two identities for the same folder.
    static func normalizedPath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1, standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .global:
            self = .global
        case .project:
            self = .project(Self.normalizedPath(try container.decode(String.self, forKey: .path)))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .global:
            try container.encode(Kind.global, forKey: .kind)
        case .project(let path):
            try container.encode(Kind.project, forKey: .kind)
            try container.encode(Self.normalizedPath(path), forKey: .path)
        }
    }
}

/// One row on the command shelf. `command` is a single line of shell text
/// (never executed by ygbx itself — see `CommandInsert`); `title` is optional
/// and falls back to the command for display.
/// 原型 07「运行位置」：填入命令时落在当前分屏还是新开一个标签页。
/// 只决定「填到哪里」，不改变「只填入、不执行」的契约。
enum SavedCommandPlacement: String, Hashable, Sendable, Codable {
    case currentSplit
    case newTab
}

extension Notification.Name {
    /// The shelf changed (add / update / remove / import / restore). The File
    /// menu's saved-command rows (and their key equivalents) rebuild from it.
    static let ygbxSavedCommandsChanged = Notification.Name("ygbx.savedCommands.changed")
}

/// 原型 07「运行位置」的目录维度：当前项目根目录、指定目录、或当前分屏所在
/// 目录。只决定「填到哪里 / 在哪儿跑」，不改变「只填入、不执行」的契约。
enum SavedCommandDirectory: Hashable, Sendable, Codable {
    case project
    case directory(String)
    case any

    private enum CodingKeys: String, CodingKey {
        case kind
        case path
    }

    private enum Kind: String, Codable {
        case project
        case directory
        case any
    }

    var path: String? {
        if case .directory(let path) = self { return path }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .project:
            self = .project
        case .directory:
            let path = try container.decode(String.self, forKey: .path)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self = path.isEmpty ? .project : .directory(path)
        case .any:
            self = .any
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .project:
            try container.encode(Kind.project, forKey: .kind)
        case .directory(let path):
            try container.encode(Kind.directory, forKey: .kind)
            try container.encode(path, forKey: .path)
        case .any:
            try container.encode(Kind.any, forKey: .kind)
        }
    }
}

/// 原型 07「运行结果就地反馈」：显式「▶ 运行」留下的最近一次结果。
struct SavedCommandRun: Hashable, Sendable, Codable {
    var command: String
    var exitCode: Int
    var duration: TimeInterval
    var finishedAt: Date
}

struct SavedCommand: Identifiable, Hashable, Sendable, Codable {
    var id: UUID
    var title: String
    var command: String
    var scope: SavedCommandScope
    /// Reserved for search terms (an alias like "rebase" on a Chinese title).
    /// Not surfaced in the UI yet, but round-trips so hand edits survive.
    var aliases: [String]
    var isPinned: Bool
    /// Manual order within the same pin state. All-zero means "never dragged"
    /// — ordering then falls back to use count, so the list stays useful
    /// without asking the user to sort it.
    var sortIndex: Int
    var createdAt: Date
    var lastUsedAt: Date?
    var useCount: Int
    /// P2: when true, the variable form pre-fills the values from the last
    /// activation. Off by default — a default value is written into the
    /// command text (`{{branch:main}}`), remembering is an explicit opt-in.
    var remembersVariableValues: Bool
    var lastVariableValues: [String: String]
    /// 原型 07：当前分屏 / 新标签。旧 commands.json 缺省为当前分屏。
    var placement: SavedCommandPlacement = .currentSplit
    /// 原型 07「快捷键」：`ShortcutBinding.stored`（如 `⌥⌘T`）。空表示只能
    /// 从列表 / 命令面板运行。旧 commands.json 缺省为 nil。
    var shortcut: String?
    /// 原型 07「运行位置」目录维度。旧 commands.json 缺省为当前项目。
    var directory: SavedCommandDirectory = .project
    /// 最近一次显式运行的结果（仅「▶ 运行」写入；只填入不产生记录）。
    var lastRun: SavedCommandRun?

    init(
        id: UUID = UUID(),
        title: String = "",
        command: String,
        scope: SavedCommandScope = .global,
        aliases: [String] = [],
        isPinned: Bool = false,
        sortIndex: Int = 0,
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil,
        useCount: Int = 0,
        remembersVariableValues: Bool = false,
        lastVariableValues: [String: String] = [:],
        placement: SavedCommandPlacement = .currentSplit,
        shortcut: String? = nil,
        directory: SavedCommandDirectory = .project,
        lastRun: SavedCommandRun? = nil
    ) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.command = command
        self.scope = scope
        self.aliases = aliases
        self.isPinned = isPinned
        self.sortIndex = sortIndex
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
        self.remembersVariableValues = remembersVariableValues
        self.lastVariableValues = lastVariableValues
        self.placement = placement
        self.shortcut = shortcut
        self.directory = directory
        self.lastRun = lastRun
    }

    /// Parsed shortcut, nil when unset or when a hand-edited string no
    /// longer parses (treated as unset rather than crashing the menu).
    var shortcutBinding: ShortcutBinding? {
        guard let shortcut else { return nil }
        return ShortcutBinding.parse(shortcut)
    }

    /// What the palette / menu prints first: the user's name, else the command.
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? command : trimmed
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, command, scope, aliases
        case isPinned, sortIndex, createdAt, lastUsedAt, useCount
        case remembersVariableValues, lastVariableValues, placement, shortcut
        case directory, lastRun
    }

    /// Hand-edited `commands.json` is a supported escape hatch, so a missing
    /// key must not throw the whole file away. Everything except the command
    /// and id has a sane default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        command = try container.decode(String.self, forKey: .command)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        scope = try container.decodeIfPresent(SavedCommandScope.self, forKey: .scope) ?? .global
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        sortIndex = try container.decodeIfPresent(Int.self, forKey: .sortIndex) ?? 0
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        useCount = try container.decodeIfPresent(Int.self, forKey: .useCount) ?? 0
        remembersVariableValues = try container.decodeIfPresent(Bool.self, forKey: .remembersVariableValues) ?? false
        lastVariableValues = try container.decodeIfPresent([String: String].self, forKey: .lastVariableValues) ?? [:]
        placement = try container.decodeIfPresent(SavedCommandPlacement.self, forKey: .placement) ?? .currentSplit
        shortcut = try container.decodeIfPresent(String.self, forKey: .shortcut)
        directory = try container.decodeIfPresent(SavedCommandDirectory.self, forKey: .directory) ?? .project
        lastRun = try container.decodeIfPresent(SavedCommandRun.self, forKey: .lastRun)
    }
}

/// `{{name}}` / `{{name:default}}` placeholders. Deliberately a pure text
/// substitution: values are pasted verbatim (quotes are the user's business),
/// and an unfilled value never becomes an empty string.
enum SavedCommandVariables {
    /// name = `[A-Za-z0-9_]+`, optional `:default` = any text up to `}}`
    /// (a value may contain spaces and `/`, e.g. `{{branch:feature/x}}`).
    private static let pattern = try! NSRegularExpression(pattern: #"\{\{([A-Za-z0-9_]+)(?::([^{}]*))?\}\}"#)

    struct Field: Hashable, Sendable {
        var name: String
        var defaultValue: String?
        /// The literal placeholder as written, for the fill form's labels.
        var token: String { defaultValue.map { "{{\(name):\($0)}}" } ?? "{{\(name)}}" }
    }

    /// Fields in first-appearance order, deduped by name. If the same name
    /// appears twice with different defaults, the first one wins.
    static func fields(in command: String) -> [Field] {
        let range = NSRange(command.startIndex..<command.endIndex, in: command)
        var seen = Set<String>()
        var ordered: [Field] = []
        for match in pattern.matches(in: command, range: range) {
            guard match.numberOfRanges > 1,
                  let nameRange = Range(match.range(at: 1), in: command) else { continue }
            let name = String(command[nameRange])
            // Key variables are RESERVED: `{{tab}}`, `{{delete:3}}`, … are
            // keystrokes, not fill fields. Excluding them here keeps the fill
            // form from drawing an input box for a key (and keeps
            // `hasVariables` from popping a form for a key-only command).
            // The name rule itself comes from the shared predicate so the fill
            // form and `SavedCommandPlan` can never disagree on what a name is.
            guard SavedCommandKey(rawValue: name) == nil,
                  SavedCommandPlan.isValidVariableName(name) else { continue }
            if seen.insert(name).inserted {
                var defaultValue: String?
                if match.numberOfRanges > 2, let defaultRange = Range(match.range(at: 2), in: command) {
                    let raw = String(command[defaultRange])
                    if !raw.isEmpty { defaultValue = raw }
                }
                ordered.append(Field(name: name, defaultValue: defaultValue))
            }
        }
        return ordered
    }

    static func names(in command: String) -> [String] {
        fields(in: command).map(\.name)
    }

    static func hasVariables(_ command: String) -> Bool {
        !fields(in: command).isEmpty
    }

    /// Substitutes every `{{name}}` and `{{name:default}}` with `values[name]`.
    /// A missing or blank value leaves the placeholder in place, so a
    /// half-filled command can never silently become `git checkout `.
    static func fill(_ command: String, values: [String: String]) -> String {
        let range = NSRange(command.startIndex..<command.endIndex, in: command)
        // Replace from the end so earlier NSRanges stay valid as Swift indices.
        return pattern.matches(in: command, range: range).reversed().reduce(command) { partial, match in
            guard match.numberOfRanges > 1,
                  let nameRange = Range(match.range(at: 1), in: partial),
                  let tokenRange = Range(match.range(at: 0), in: partial) else { return partial }
            let name = String(partial[nameRange])
            // Key tokens stay literal for the delivery layer to interpret.
            guard SavedCommandKey(rawValue: name) == nil else { return partial }
            guard let value = values[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return partial }
            return partial.replacingCharacters(in: tokenRange, with: value)
        }
    }

    /// True when every placeholder has a non-blank value.
    static func isComplete(_ command: String, values: [String: String]) -> Bool {
        fields(in: command).allSatisfy { field in
            (values[field.name]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        }
    }

    /// The initial values for the fill form: a remembered value wins over the
    /// command's own default. Defaults are never written back into the saved
    /// command text — they only pre-fill the form.
    static func initialValues(
        for command: String,
        remembered: [String: String] = [:]
    ) -> [String: String] {
        Dictionary(uniqueKeysWithValues: fields(in: command).compactMap { field in
            let rememberedValue = remembered[field.name]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rememberedValue?.isEmpty == false
                ? rememberedValue!
                : field.defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.map { (field.name, $0) }
        })
    }
}

enum SavedCommandStoreError: Error, Equatable {
    case emptyCommand
    case multilineCommand
    case invalidKeys(SavedCommandPlanError)
    case duplicate(UUID)
    case full

    @MainActor
    var message: String {
        switch self {
        case .emptyCommand:
            return String(localized: "Command cannot be empty.", bundle: .ygbxResources)
        case .multilineCommand:
            return String(localized: "Join multi-line commands with && to keep them on one line.", bundle: .ygbxResources)
        case .invalidKeys(let error):
            return error.message
        case .duplicate(let id):
            let name = SavedCommandStore.shared.commands.first(where: { $0.id == id })?.displayTitle
            return String.localizedStringWithFormat(
                String(localized: "Already saved: %@", bundle: .ygbxResources),
                name ?? ""
            )
        case .full:
            return String.localizedStringWithFormat(
                String(localized: "The shelf is full (%d). Remove a few first.", bundle: .ygbxResources),
                SavedCommandStore.cap
            )
        }
    }
}

/// Which scope the save form starts on.
///
/// New commands default to **global**. Saving happens while some folder is
/// open, so "current folder" would otherwise be the silent default and the
/// command would vanish the moment the user switched windows. Editing keeps
/// the row's existing scope — moving a command between scopes is an explicit
/// choice, not a side effect of renaming it.
enum SavedCommandScopeDefault {
    static func startsGlobal(editing: SavedCommand?) -> Bool {
        guard let editing else { return true }
        return editing.scope == .global
    }
}

/// Turns a project directory into a stable identity for saved-command scope.
/// For a git worktree the identity is the main checkout's root (derived from
/// `--git-common-dir`), so a command saved in one worktree is offered in the
/// others. A non-repo keeps its standardized path.
enum SavedCommandProjectIdentity {
    typealias Resolver = @Sendable (String) -> String

    /// Runs `git rev-parse --git-common-dir` and returns its parent (the main
    /// checkout root), or nil when the path is not in a git repo. The git
    /// output can be relative (`.git`, `../.git`) so it is resolved against
    /// `path` before stripping the `.git` component.
    nonisolated static func gitRoot(for path: String) -> String? {
        guard let common = GitStatusFetcher.runGit(
            ["-C", path, "--no-optional-locks", "rev-parse", "--git-common-dir"]
        ), !common.isEmpty else { return nil }
        let resolved = URL(fileURLWithPath: common, relativeTo: URL(fileURLWithPath: path))
            .standardizedFileURL.path
        return SavedCommandScope.normalizedPath(
            URL(fileURLWithPath: resolved).deletingLastPathComponent().path
        )
    }

    /// Default resolver used in production. Injectable in tests so mapping a
    /// worktree to its main checkout needs no real git repository on disk.
    nonisolated static let resolve: Resolver = { path in
        gitRoot(for: path) ?? SavedCommandScope.normalizedPath(path)
    }
}

/// App-level command shelf, persisted to its own `commands.json` in
/// Application Support. Separate from `state.json` for the same reason
/// `RecentFolders` is: that file is written per window on independent
/// debounce timers, and app-global data mixed into it would eventually be
/// clobbered.
@MainActor
@Observable
final class SavedCommandStore {
    static let shared = SavedCommandStore()

    static let cap = 200

    private(set) var commands: [SavedCommand] = []

    private let fileURL: URL
    private let fileManager: FileManager
    private let identityResolver: SavedCommandProjectIdentity.Resolver
    /// Git lookups repeat for every row on every palette open; paths rarely
    /// change identity during a session, so memoize per process.
    private var identityCache: [String: String] = [:]

    static var defaultFileURL: URL {
        YgbxShellIntegration.ygbxAppSupport("commands.json", isDirectory: false)
    }

    /// `fileURL` is injectable so tests write a scratch file instead of the
    /// user's real shelf. `identityResolver` is injectable for worktree tests.
    init(
        fileURL: URL = SavedCommandStore.defaultFileURL,
        fileManager: FileManager = .default,
        identityResolver: @escaping SavedCommandProjectIdentity.Resolver = SavedCommandProjectIdentity.resolve
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.identityResolver = identityResolver
        load()
    }

    private func identity(for path: String) -> String {
        if let cached = identityCache[path] { return cached }
        let resolved = identityResolver(path)
        identityCache[path] = resolved
        return resolved
    }

    private func resolved(_ scope: SavedCommandScope) -> SavedCommandScope {
        switch scope {
        case .global: return .global
        case .project(let path): return .project(identity(for: path))
        }
    }

    // MARK: - Queries

    /// Global commands plus project commands that belong to the workspace the
    /// user is in. `cwd` widens the match to a subdirectory of the project so
    /// a command saved at the repo root still shows after `cd src/`.
    func visible(projectPath: String?, cwd: String? = nil) -> [SavedCommand] {
        let project = projectPath.map(identity(for:))
        let working = cwd.map(identity(for:))
        return commands.filter { command in
            switch command.scope {
            case .global:
                return true
            case .project(let path):
                let saved = identity(for: path)
                guard let project else { return false }
                if saved == project { return true }
                guard let working else { return false }
                return working == saved || working.hasPrefix(saved + "/")
            }
        }
    }

    /// Pinned first, then manual order (when the user has dragged), then use
    /// count, then recency. Stable for identical inputs.
    func ordered(_ list: [SavedCommand]) -> [SavedCommand] {
        list.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            if lhs.useCount != rhs.useCount { return lhs.useCount > rhs.useCount }
            let lhsDate = lhs.lastUsedAt ?? lhs.createdAt
            let rhsDate = rhs.lastUsedAt ?? rhs.createdAt
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhs.createdAt < rhs.createdAt
        }
    }

    func duplicate(command: String, scope: SavedCommandScope, excluding id: UUID? = nil) -> SavedCommand? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = resolved(scope)
        return commands.first {
            $0.id != id && resolved($0.scope) == wanted && $0.command == trimmed
        }
    }

    // MARK: - Mutations

    @discardableResult
    func add(
        title: String,
        command: String,
        scope: SavedCommandScope,
        aliases: [String] = [],
        placement: SavedCommandPlacement = .currentSplit,
        shortcut: String? = nil,
        directory: SavedCommandDirectory = .project
    ) throws -> SavedCommand {
        let command = try validate(command: command, scope: scope, excluding: nil)
        guard commands.count < Self.cap else { throw SavedCommandStoreError.full }

        // Zero means "no manual order yet" — keep it so use count can rank the
        // shelf until the user actually drags a row.
        let hasManualOrder = commands.contains { $0.sortIndex != 0 }
        let nextIndex = hasManualOrder ? (commands.map(\.sortIndex).max() ?? 0) + 1 : 0
        let saved = SavedCommand(
            title: title,
            command: command,
            scope: scope,
            aliases: aliases,
            sortIndex: nextIndex,
            placement: placement,
            shortcut: shortcut,
            directory: directory
        )
        commands.append(saved)
        save()
        return saved
    }

    func update(_ updated: SavedCommand) throws {
        guard let index = commands.firstIndex(where: { $0.id == updated.id }) else { return }
        let command = try validate(command: updated.command, scope: updated.scope, excluding: updated.id)
        var next = commands[index]
        next.title = updated.title.trimmingCharacters(in: .whitespacesAndNewlines)
        next.command = command
        next.scope = updated.scope
        next.aliases = updated.aliases
        next.isPinned = updated.isPinned
        next.placement = updated.placement
        next.shortcut = updated.shortcut
        next.directory = updated.directory
        commands[index] = next
        save()
    }

    func remove(id: UUID) {
        guard commands.contains(where: { $0.id == id }) else { return }
        commands.removeAll { $0.id == id }
        save()
    }

    /// Undo for the settings page's five-second toast. Re-inserts the exact
    /// row (same id, use count and dates), so an accidental delete costs
    /// nothing but the click.
    func restore(_ command: SavedCommand) {
        guard !commands.contains(where: { $0.id == command.id }) else { return }
        guard commands.count < Self.cap else { return }
        commands.append(command)
        save()
    }

    func noteUse(id: UUID) {
        guard let index = commands.firstIndex(where: { $0.id == id }) else { return }
        commands[index].useCount += 1
        commands[index].lastUsedAt = Date()
        // Usage stats are not in the File menu — no rebuild on every fill.
        save(notifyMenu: false)
    }

    /// Record the outcome of an explicit 「▶ 运行」 for the editor's in-place
    /// feedback. Counts as a use too: the row's 「最近使用」 should move.
    func noteRun(id: UUID, command: String, exitCode: Int, duration: TimeInterval, at: Date = Date()) {
        guard let index = commands.firstIndex(where: { $0.id == id }) else { return }
        commands[index].lastRun = SavedCommandRun(
            command: command,
            exitCode: exitCode,
            duration: duration,
            finishedAt: at
        )
        commands[index].useCount += 1
        commands[index].lastUsedAt = at
        save(notifyMenu: false)
    }

    /// Opt-in "remember what I filled last time". Only the values for the
    /// command's own variable names are kept, so editing the command text
    /// can't leak a stale value into a differently-shaped placeholder set.
    func rememberVariableValues(id: UUID, values: [String: String], enabled: Bool) {
        guard let index = commands.firstIndex(where: { $0.id == id }) else { return }
        let names = Set(SavedCommandVariables.names(in: commands[index].command))
        commands[index].remembersVariableValues = enabled
        commands[index].lastVariableValues = enabled
            ? Dictionary(uniqueKeysWithValues: values.filter { names.contains($0.key) })
            : [:]
        save(notifyMenu: false)
    }

    func togglePin(id: UUID) {
        guard let index = commands.firstIndex(where: { $0.id == id }) else { return }
        commands[index].isPinned.toggle()
        save()
    }

    /// Drag target: place `id` immediately before `targetId`, or at the end
    /// when `targetId` is nil. Renumbers every row so the manual order wins
    /// from then on.
    func move(id: UUID, before targetId: UUID?) {
        var list = ordered(commands)
        guard let from = list.firstIndex(where: { $0.id == id }) else { return }
        let item = list.remove(at: from)
        if let targetId, let to = list.firstIndex(where: { $0.id == targetId }) {
            list.insert(item, at: to)
        } else {
            list.append(item)
        }
        for (index, item) in list.enumerated() {
            guard let position = commands.firstIndex(where: { $0.id == item.id }) else { continue }
            commands[position].sortIndex = index
        }
        save()
    }

    private func validate(command: String, scope: SavedCommandScope, excluding id: UUID?) throws -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SavedCommandStoreError.emptyCommand }
        // `insertCommand` already refuses newlines — a saved command must be
        // known-runnable-by-typing, not a small script.
        guard !trimmed.contains(where: \.isNewline) else { throw SavedCommandStoreError.multilineCommand }
        // Key variables must parse: enter last, repeats 1…20, no repeated
        // submit. Applies to hand-edited imports too, not just the form.
        if case .failure(let keyError) = SavedCommandPlan.parse(trimmed) {
            throw SavedCommandStoreError.invalidKeys(keyError)
        }
        if let existing = duplicate(command: trimmed, scope: scope, excluding: id) {
            throw SavedCommandStoreError.duplicate(existing.id)
        }
        return trimmed
    }

    // MARK: - Persistence

    private struct Payload: Codable {
        var schemaVersion: Int
        var commands: [SavedCommand]
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let payload = try? decoder.decode(Payload.self, from: data) {
            commands = Array(payload.commands.prefix(Self.cap))
            return
        }
        // A corrupt file is the user's hand-written data. Keep a copy instead
        // of silently truncating it to an empty shelf.
        let backup = fileURL
            .deletingPathExtension()
            .appendingPathExtension("json.corrupt-\(Int(Date().timeIntervalSince1970))")
        try? fileManager.moveItem(at: fileURL, to: backup)
        NSLog("ygbx-cli: commands.json unreadable; backed up to \(backup.lastPathComponent)")
        commands = []
    }

    /// A file selected in the Import panel is untrusted: decode into a fresh
    /// store-shaped payload first, and never let a bad file touch the live
    /// shelf. Duplicates (command + resolved scope) are skipped, not merged.
    struct ImportResult: Equatable {
        var added: Int
        var skipped: Int
        var wasFull: Bool
    }

    func exportData() -> Data? {
        let payload = Payload(schemaVersion: 1, commands: commands)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(payload)
    }

    func previewImport(_ data: Data) -> [SavedCommand]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(Payload.self, from: data) else { return nil }
        return payload.commands
    }

    @discardableResult
    func importCommands(_ incoming: [SavedCommand]) -> ImportResult {
        var result = ImportResult(added: 0, skipped: 0, wasFull: false)
        for candidate in incoming {
            // A saved command is validated on the way in, just like a manual add.
            guard let command = try? validate(
                command: candidate.command, scope: candidate.scope, excluding: nil
            ) else {
                result.skipped += 1
                continue
            }
            if duplicate(command: command, scope: candidate.scope) != nil {
                result.skipped += 1
                continue
            }
            guard commands.count < Self.cap else {
                result.skipped += 1
                result.wasFull = true
                continue
            }
            var copy = candidate
            copy.id = UUID()          // never adopt an id from another shelf
            copy.command = command
            copy.scope = resolved(candidate.scope)
            commands.append(copy)
            result.added += 1
        }
        if result.added > 0 { save() }
        return result
    }

    /// `notifyMenu` is false for bookkeeping-only writes (use counts, last
    /// run, remembered values): the File menu shows only titles + shortcuts,
    /// so rebuilding it on every fill would be pure churn.
    private func save(notifyMenu: Bool = true) {
        let payload = Payload(schemaVersion: 1, commands: commands)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return }
        try? fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
        // A command line can carry a credential the user explicitly chose to
        // save; keep the file owner-only, like state.json.
        try? fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
        if notifyMenu {
            NotificationCenter.default.post(name: .ygbxSavedCommandsChanged, object: nil)
        }
    }
}
