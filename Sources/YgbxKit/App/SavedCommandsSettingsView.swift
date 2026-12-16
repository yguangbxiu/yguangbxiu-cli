import AppKit
import SwiftUI

/// Settings → 常用命令。
///
/// Shape: a narrow list on the left, one command's full detail on the right.
/// The right side is not a preview with an "edit" button — every field IS the
/// input control, and the form writes itself back after a short pause. That is
/// why there is no save button here: the only visible signal is the status line,
/// and it lights up **only when the content actually changed** (typing and then
/// undoing back to the original value stays silent).
///
/// The list reads the store, never the draft: a row only changes once an edit
/// has been committed. That is also what keeps a command usable while the user
/// is clearing its text on the right.
struct SavedCommandsSettingsView: View {
    @Bindable var store: SavedCommandStore
    let storeProvider: () -> WorkspaceStore?

    @State private var target: SavedCommandTarget?
    @State private var filter = ""
    @State private var removed: SavedCommand?
    @State private var undoTask: Task<Void, Never>?
    @State private var draggingId: UUID?
    @State private var notice: String?

    private let listWidth: CGFloat = 216

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            split
                .frame(height: 430)
                .padding(.horizontal, 28)
            footer
        }
        .onAppear(perform: selectInitialRow)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(String(localized: "Saved Commands", bundle: .ygbxResources))
                .font(Theme.display(18, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
            Text(String(localized: "Pick a row on the left. The right side is editable as it is — changes save themselves.", bundle: .ygbxResources))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 14)
    }

    // MARK: - Split

    private var split: some View {
        HStack(spacing: 0) {
            listPane
            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(width: 1)
            detailPane
        }
        .background(Theme.chromeFaint.opacity(0.14))
        .bracketBorder()
    }

    private var listPane: some View {
        VStack(spacing: 0) {
            filterField
            hairline
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if sections.isEmpty {
                        emptyList
                    } else {
                        sectionRows
                    }
                }
                .padding(.vertical, 6)
            }
            hairline
            listActions
        }
        .frame(width: listWidth)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Theme.chromeHairline.opacity(0.6))
            .frame(height: 1)
    }

    private var filterField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.chromeFaint)
            TextField(String(localized: "filter", bundle: .ygbxResources), text: $filter)
                .textFieldStyle(.plain)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.chromeBackground.opacity(0.9))
        .bracketBorder()
        .padding(8)
    }

    private var sectionRows: some View {
        ForEach(sections, id: \.title) { section in
            Text(verbatim: section.title)
                .font(Theme.mono(9, weight: .medium))
                .tracking(0.8)
                .foregroundStyle(Theme.chromeFaint)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 3)
            ForEach(section.commands) { command in
                SavedCommandListRow(
                    command: command,
                    isSelected: target == .existing(command.id),
                    onSelect: { select(.existing(command.id)) },
                    onDragStart: { draggingId = command.id }
                )
                .dropDestination(for: String.self) { items, _ in
                    guard let raw = items.first,
                          let id = UUID(uuidString: raw),
                          id != command.id else {
                        draggingId = nil
                        return false
                    }
                    store.move(id: id, before: command.id)
                    draggingId = nil
                    return true
                }
                .opacity(draggingId == command.id ? 0.4 : 1)
            }
        }
    }

    private var emptyList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "No saved commands yet.", bundle: .ygbxResources))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground)
            Text(String(localized: "Write one on the right — it is saved as soon as you type.", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
    }

    private var listActions: some View {
        Button(action: beginNew) {
            Text(String(localized: "+ new command", bundle: .ygbxResources))
                .font(Theme.mono(11, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .bracketBorder()
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .padding(8)
    }

    @ViewBuilder
    private var detailPane: some View {
        if target == nil {
            placeholderDetail
        } else {
            SavedCommandDetail(
                target: target,
                store: store,
                projectPath: activeProjectPath,
                projectTitle: activeProjectTitle,
                onSaved: { saved in target = .existing(saved.id) },
                onRemove: { delete($0) },
                onNotice: { notice = $0 }
            )
        }
    }

    private var placeholderDetail: some View {
        VStack(spacing: 7) {
            Text(String(localized: "No command selected", bundle: .ygbxResources))
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
            Text(String(localized: "Pick a row, or write a new one.", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            if let removed {
                Text(String.localizedStringWithFormat(
                    String(localized: "Removed %@", bundle: .ygbxResources),
                    removed.displayTitle
                ))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
                Button(String(localized: "Undo", bundle: .ygbxResources)) {
                    store.restore(removed)
                    clearRemoval()
                }
                .buttonStyle(.plain)
                .font(Theme.mono(10.5, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .hoverCursor(.pointingHand)
            } else {
                Button(String(localized: "Import…", bundle: .ygbxResources)) { importShelf() }
                    .buttonStyle(.plain)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .hoverCursor(.pointingHand)
                Button(String(localized: "Export…", bundle: .ygbxResources)) { exportShelf() }
                    .buttonStyle(.plain)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .hoverCursor(.pointingHand)
                Button(String(localized: "Show in Finder", bundle: .ygbxResources)) {
                    NSWorkspace.shared.activateFileViewerSelecting([SavedCommandStore.defaultFileURL])
                }
                .buttonStyle(.plain)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .hoverCursor(.pointingHand)
            }
            Spacer(minLength: 12)
            if let notice {
                Text(verbatim: notice)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
            } else {
                Text(String(localized: "Stored in commands.json — plain text, 0600.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 9)
        .padding(.bottom, 10)
    }

    // MARK: - Data

    private var activeProjectPath: String? {
        storeProvider()?.active?.rootDirectory.path
    }

    private var activeProjectTitle: String? {
        storeProvider()?.active?.title
    }

    private struct Section {
        var title: String
        var commands: [SavedCommand]
    }

    /// Grouped the way the store orders them: global first, then one group per
    /// project. Filtering happens first so an emptied group disappears instead
    /// of leaving a stranded header.
    private var sections: [Section] {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var visible = store.ordered(store.commands)
        if !needle.isEmpty {
            visible = visible.filter { command in
                ([command.displayTitle, command.command] + command.aliases)
                    .joined(separator: " ")
                    .lowercased()
                    .contains(needle)
            }
        }

        var ordered: [Section] = []
        let global = visible.filter { $0.scope == .global }
        if !global.isEmpty {
            ordered.append(Section(
                title: String(localized: "global", bundle: .ygbxResources),
                commands: global
            ))
        }

        let grouped = Dictionary(
            grouping: visible.filter { $0.scope != .global },
            by: { $0.scope.projectPath ?? "" }
        )
        for (path, commands) in grouped.sorted(by: {
            URL(fileURLWithPath: $0.key).lastPathComponent
                .localizedStandardCompare(URL(fileURLWithPath: $1.key).lastPathComponent)
                == .orderedAscending
        }) {
            guard !path.isEmpty else { continue }
            ordered.append(Section(
                title: URL(fileURLWithPath: path).lastPathComponent,
                commands: commands
            ))
        }
        return ordered
    }

    // MARK: - Actions

    private func selectInitialRow() {
        guard target == nil else { return }
        if let first = store.ordered(store.commands).first {
            target = .existing(first.id)
        }
    }

    private func select(_ next: SavedCommandTarget) {
        target = next
        notice = nil
    }

    private func beginNew() {
        filter = ""
        target = .new
        notice = nil
    }

    private func delete(_ command: SavedCommand) {
        store.remove(id: command.id)
        removed = command
        if target == .existing(command.id) {
            target = store.ordered(store.commands).first.map { .existing($0.id) }
        }
        undoTask?.cancel()
        undoTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            clearRemoval()
        }
    }

    private func clearRemoval() {
        undoTask?.cancel()
        undoTask = nil
        removed = nil
    }

    // MARK: - Import / export

    private func exportShelf() {
        guard let data = store.exportData() else {
            notice = String(localized: "Could not prepare the export.", bundle: .ygbxResources)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "commands.json"
        panel.title = String(localized: "Export Saved Commands", bundle: .ygbxResources)
        panel.message = String(localized: "Save a copy of your command shelf.", bundle: .ygbxResources)
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            notice = String.localizedStringWithFormat(
                String(localized: "Exported %d commands.", bundle: .ygbxResources),
                store.commands.count
            )
        } catch {
            notice = String.localizedStringWithFormat(
                String(localized: "Export failed: %@", bundle: .ygbxResources),
                error.localizedDescription
            )
        }
    }

    private func importShelf() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Saved Commands", bundle: .ygbxResources)
        panel.message = String(localized: "Merge commands from a commands.json export.", bundle: .ygbxResources)
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else {
            notice = String(localized: "Could not read that file.", bundle: .ygbxResources)
            return
        }
        guard let incoming = store.previewImport(data) else {
            notice = String(localized: "That file is not a valid commands.json.", bundle: .ygbxResources)
            return
        }
        let result = store.importCommands(incoming)
        var message = String.localizedStringWithFormat(
            String(localized: "Imported %d commands, skipped %d duplicates.", bundle: .ygbxResources),
            result.added, result.skipped
        )
        if result.wasFull {
            message += " " + String(localized: "The shelf is full; remove a few first.", bundle: .ygbxResources)
        }
        notice = message
    }
}

// MARK: - Target

/// What the detail pane is looking at. `.new` is a form with no row in
/// commands.json yet — the first successful save turns it into
/// `.existing(id)` **without rebuilding the form**, because rebuilding would
/// drop focus in the middle of typing.
enum SavedCommandTarget: Hashable {
    case existing(UUID)
    case new
}

// MARK: - Draft

/// The editable state of one command. Compared against `baseline` to decide
/// whether a save is real: typing and then undoing must stay silent.
struct SavedCommandDraft: Equatable {
    var title: String = ""
    var command: String = ""
    var aliases: String = ""
    var scope: SavedCommandScope = .global

    init() {}

    init(_ source: SavedCommand) {
        title = source.title
        command = source.command
        aliases = source.aliases.joined(separator: ", ")
        scope = source.scope
    }

    /// Same rules as the save sheet: split on ASCII or Chinese commas, trim,
    /// drop blanks and duplicates. An alias is a search keyword.
    var parsedAliases: [String] {
        var seen = Set<String>()
        return aliases
            .components(separatedBy: CharacterSet(charactersIn: ",，"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

private enum SaveStatus: Equatable {
    case idle
    case editing
    case saved(Date)
    case error(String)
}

/// The decision the detail pane makes after the pause: write, refuse, or do
/// nothing at all.
///
/// Split out of the view because it is the whole promise of this screen —
/// **a reminder only when something actually changed** — and that promise is
/// worth a test rather than a screenshot. Typing and then restoring the
/// original text must come out as `.ignore`, otherwise the green "saved" would
/// fire for an edit that never happened.
enum SavedCommandAutosave {
    enum Decision: Equatable {
        /// Content matches what is already stored — say nothing.
        case ignore
        /// Command is blank (or only whitespace): keep the stored row intact.
        case blockedEmpty
        case create
        case update
    }

    static func decide(
        draft: SavedCommandDraft,
        baseline: SavedCommandDraft,
        isNew: Bool
    ) -> Decision {
        if draft.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .blockedEmpty
        }
        if draft == baseline {
            return .ignore
        }
        return isNew ? .create : .update
    }
}

// MARK: - List row

private struct SavedCommandListRow: View {
    let command: SavedCommand
    let isSelected: Bool
    let onSelect: () -> Void
    let onDragStart: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 6) {
                Text(verbatim: command.isPinned ? "★" : "·")
                    .font(Theme.mono(9.5))
                    .foregroundStyle(command.isPinned ? Theme.taskSelection : Theme.chromeFaint)
                    .frame(width: 10, alignment: .center)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: command.displayTitle)
                        .font(Theme.mono(11.5))
                        .foregroundStyle(Theme.chromeForeground)
                        .lineLimit(1)
                    if command.displayTitle != command.command {
                        Text(verbatim: command.command)
                            .font(Theme.mono(9.5))
                            .foregroundStyle(Theme.chromeMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .overlay(alignment: .leading) {
                if isSelected {
                    Rectangle()
                        .fill(Theme.taskSelection)
                        .frame(width: 2)
                        .padding(.vertical, 5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .onHover { isHovered = $0 }
        .onDrag {
            onDragStart()
            return NSItemProvider(object: command.id.uuidString as NSString)
        }
    }

    private var rowBackground: Color {
        if isSelected { return Theme.taskSelection.opacity(0.14) }
        if isHovered { return Theme.chromeActive.opacity(0.5) }
        return .clear
    }
}

// MARK: - Detail

/// Reading order is also the write order: command first (the only wide field),
/// then scope and aliases side by side, then the line that will be typed.
private struct SavedCommandDetail: View {
    let target: SavedCommandTarget?
    let store: SavedCommandStore
    let projectPath: String?
    let projectTitle: String?
    let onSaved: (SavedCommand) -> Void
    let onRemove: (SavedCommand) -> Void
    let onNotice: (String) -> Void

    @State private var currentTarget: SavedCommandTarget?
    @State private var draft = SavedCommandDraft()
    @State private var baseline = SavedCommandDraft()
    @State private var status: SaveStatus = .idle
    @State private var saveTask: Task<Void, Never>?
    @State private var statusTask: Task<Void, Never>?
    @FocusState private var focus: Field?
    @State private var showVariableTools = false

    private enum Field: Hashable {
        case command
        case title
    }

    /// Pause before writing. Long enough that a burst of typing becomes one
    /// save, short enough that "stop and look away" still means saved.
    private static let saveDelay: UInt64 = 700_000_000
    private static let flashDuration: UInt64 = 1_600_000_000

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            hairline
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    commandField
                    HStack(alignment: .top, spacing: 14) {
                        scopeField
                        aliasesField
                    }
                    previewField
                    SavedCommandVariableTools(
                        command: $draft.command,
                        isExpanded: $showVariableTools
                    )
                }
                .padding(.horizontal, 18)
                .padding(.top, 15)
                .padding(.bottom, 18)
            }
            hairline
            statusBar
        }
        .onAppear { load(target) }
        .onChange(of: target) { _, next in
            guard next != currentTarget else { return }
            load(next)
        }
        .onChange(of: draft) { _, next in
            guard next != baseline else {
                // Back to the saved text: not an edit, so not a save either.
                saveTask?.cancel()
                if status == .editing { status = .idle }
                return
            }
            scheduleSave()
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Theme.chromeHairline.opacity(0.7))
            .frame(height: 1)
    }

    // MARK: Title bar

    private var titleBar: some View {
        HStack(spacing: 7) {
            Button(action: togglePin) {
                Text(verbatim: isPinned ? "★" : "☆")
                    .font(Theme.mono(12))
                    .foregroundStyle(isPinned ? Theme.taskSelection : Theme.chromeFaint)
            }
            .buttonStyle(.plain)
            .help(isPinned
                  ? String(localized: "Unpin", bundle: .ygbxResources)
                  : String(localized: "Pin to the top", bundle: .ygbxResources))
            .hoverCursor(.pointingHand)

            TextField(String(localized: "name (optional)", bundle: .ygbxResources), text: $draft.title)
                .textFieldStyle(.plain)
                .font(Theme.mono(14, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .focused($focus, equals: .title)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Theme.chromeFaint.opacity(0.18))
                .bracketBorder()

            Button(String(localized: "Copy", bundle: .ygbxResources)) {
                onNotice(copyToPasteboard(draft.command))
            }
            .buttonStyle(.plain)
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeMuted)
            .hoverCursor(.pointingHand)

            if case .existing = currentTarget {
                Button(String(localized: "Delete", bundle: .ygbxResources)) {
                    if let command = storedCommand { onRemove(command) }
                }
                .buttonStyle(.plain)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.activityFailureInk)
                .hoverCursor(.pointingHand)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    // MARK: Fields

    private var commandField: some View {
        VStack(alignment: .leading, spacing: 5) {
            fieldLabel(String(localized: "command", bundle: .ygbxResources))
            TextField("git pull --rebase", text: $draft.command, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1...6)
                .focused($focus, equals: .command)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(Theme.chromeFaint.opacity(0.16))
                .overlay {
                    Rectangle().stroke(borderColor, lineWidth: 1)
                }
                .onChange(of: draft.command) { _, value in
                    // One line by contract. A wrapped visual line is fine; a
                    // literal newline is not (the store rejects it outright).
                    if value.contains("\n") {
                        draft.command = value.replacingOccurrences(of: "\n", with: " ")
                    }
                }
            Text(verbatim: commandHint)
                .font(Theme.mono(9.5))
                .foregroundStyle(hintColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scopeField: some View {
        VStack(alignment: .leading, spacing: 5) {
            fieldLabel(String(localized: "scope", bundle: .ygbxResources))
            HStack(spacing: 6) {
                scopeChip(String(localized: "Global", bundle: .ygbxResources), selected: draft.scope == .global) {
                    draft.scope = .global
                }
                scopeChip(folderTitle, selected: draft.scope != .global) {
                    draft.scope = projectScope
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var aliasesField: some View {
        VStack(alignment: .leading, spacing: 5) {
            fieldLabel(String(localized: "aliases (optional)", bundle: .ygbxResources))
            TextField(String(localized: "rebase, pull", bundle: .ygbxResources), text: $draft.aliases)
                .textFieldStyle(.plain)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.chromeFaint.opacity(0.16))
                .bracketBorder()

            if !draft.parsedAliases.isEmpty {
                HStack(spacing: 4) {
                    ForEach(draft.parsedAliases, id: \.self) { alias in
                        Text(verbatim: alias)
                            .font(Theme.mono(9))
                            .foregroundStyle(Theme.chromeMuted)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .bracketBorder()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var previewField: some View {
        VStack(alignment: .leading, spacing: 5) {
            fieldLabel(String(localized: "types into the input line", bundle: .ygbxResources))
            Text(previewLine())
                .font(Theme.mono(11.5))
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .background(Theme.chromeFaint.opacity(0.16))
                .bracketBorder()
            Text(verbatim: looksSensitive
                 ? String(localized: "This looks like a credential — it is stored as plain text in commands.json.", bundle: .ygbxResources)
                 : String(localized: "Typed into the input line. It is never run for you.", bundle: .ygbxResources))
                .font(Theme.mono(9.5))
                .foregroundStyle(looksSensitive ? Theme.activityAttentionInk : Theme.chromeFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Status bar

    private var statusBar: some View {
        HStack(spacing: 8) {
            Text(verbatim: usageLine)
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.chromeFaint)
                .lineLimit(1)
            Spacer(minLength: 10)
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 5, height: 5)
                Text(verbatim: statusText)
                    .font(Theme.mono(10))
                    .foregroundStyle(statusColor)
            }
            .animation(.easeOut(duration: 0.16), value: status)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    // MARK: - Derived

    private var storedCommand: SavedCommand? {
        guard case .existing(let id) = currentTarget else { return nil }
        return store.commands.first { $0.id == id }
    }

    private var isPinned: Bool {
        storedCommand?.isPinned ?? false
    }

    private var projectScope: SavedCommandScope {
        guard let projectPath, !projectPath.isEmpty else { return .global }
        return .project(projectPath)
    }

    private var folderTitle: String {
        guard let name = projectTitle
                ?? projectPath.map({ URL(fileURLWithPath: $0).lastPathComponent }) else {
            return String(localized: "This folder", bundle: .ygbxResources)
        }
        return String.localizedStringWithFormat(
            String(localized: "This folder · %@", bundle: .ygbxResources),
            name
        )
    }

    private var usageLine: String {
        guard let command = storedCommand else {
            return String(localized: "new — nothing saved yet", bundle: .ygbxResources)
        }
        let used = String.localizedStringWithFormat(
            String(localized: "used %d times", bundle: .ygbxResources),
            command.useCount
        )
        guard let last = command.lastUsedAt else { return used }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return used + " · " + formatter.localizedString(for: last, relativeTo: Date())
    }

    private var commandHint: String {
        let fields = SavedCommandVariables.fields(in: draft.command)
        // Key-only commands have nothing to fill. Show the keys instead of
        // telling the user to write a `{{name}}` that is not there.
        if fields.isEmpty, case .success(let plan) = SavedCommandPlan.parse(draft.command),
           plan.hasKeys {
            return String.localizedStringWithFormat(
                String(localized: "Keys to press: %@", bundle: .ygbxResources),
                plan.keyPresses.map(\.symbol).joined()
            )
        }
        guard !fields.isEmpty else {
            return String(localized: "Use {{name}} for a value you fill in each time.", bundle: .ygbxResources)
        }
        let missing = fields.filter { $0.defaultValue == nil }
        if missing.isEmpty {
            return String.localizedStringWithFormat(
                String(localized: "Defaults filled in: %@ — you can still change them before inserting.", bundle: .ygbxResources),
                fields.map(\.token).joined(separator: " ")
            )
        }
        return String.localizedStringWithFormat(
            String(localized: "Asked when you insert: %@", bundle: .ygbxResources),
            missing.map(\.token).joined(separator: " ")
        )
    }

    private var looksSensitive: Bool {
        CommandRedactor.redact(draft.command).didRedact
    }

    private var borderColor: Color {
        if case .error = status { return Theme.activityAttention }
        return Theme.chromeHairline
    }

    private var hintColor: Color {
        if case .error = status { return Theme.activityAttentionInk }
        return Theme.chromeFaint
    }

    private var statusText: String {
        switch status {
        case .idle:
            if case .new = currentTarget {
                return String(localized: "not saved yet", bundle: .ygbxResources)
            }
            return String(localized: "saved", bundle: .ygbxResources)
        case .editing:
            return String(localized: "editing…", bundle: .ygbxResources)
        case .saved(let date):
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return String.localizedStringWithFormat(
                String(localized: "saved · %@", bundle: .ygbxResources),
                formatter.string(from: date)
            )
        case .error(let reason):
            return String.localizedStringWithFormat(
                String(localized: "not saved · %@", bundle: .ygbxResources),
                reason
            )
        }
    }

    private var statusColor: Color {
        switch status {
        case .idle:
            return Theme.chromeFaint
        case .editing:
            return Theme.chromeMuted
        case .saved:
            return Theme.activitySuccessInk
        case .error:
            return Theme.activityAttentionInk
        }
    }

    // MARK: - Pieces

    private func fieldLabel(_ text: String) -> some View {
        Text(verbatim: text)
            .font(Theme.mono(9.5))
            .foregroundStyle(Theme.chromeFaint)
    }

    private func scopeChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.mono(10.5))
                .foregroundStyle(selected ? Theme.chromeForeground : Theme.chromeMuted)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(selected ? Theme.taskSelection.opacity(0.16) : Color.clear)
                .bracketBorder()
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    /// The command with `{{name}}` placeholders resolved: filled ones read as
    /// green, still-asked ones as amber — the shape of the final line is
    /// visible before anything is inserted.
    private func previewLine() -> AttributedString {
        let text = draft.command
        if text.isEmpty {
            var empty = AttributedString("—")
            empty.foregroundColor = Theme.chromeFaint
            return empty
        }

        let regex = try? NSRegularExpression(pattern: #"\{\{([A-Za-z0-9_]+)(?::([^{}]*))?\}\}"#)
        let ns = text as NSString
        var result = AttributedString()
        var cursor = 0

        for match in regex?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            if match.range.location > cursor {
                let plain = ns.substring(with: NSRange(
                    location: cursor,
                    length: match.range.location - cursor
                ))
                var piece = AttributedString(plain)
                piece.foregroundColor = Theme.chromeForeground
                result.append(piece)
            }

            let name = ns.substring(with: match.range(at: 1))
            let hasDefault = match.range(at: 2).location != NSNotFound
            let value = hasDefault ? ns.substring(with: match.range(at: 2)) : "{{\(name)}}"

            var token = AttributedString(value)
            if hasDefault {
                token.foregroundColor = Theme.activitySuccessInk
                token.backgroundColor = Theme.activitySuccess.opacity(0.22)
            } else {
                token.foregroundColor = Theme.activityAttentionInk
                token.backgroundColor = Theme.activityAttention.opacity(0.16)
            }
            result.append(token)

            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            var tail = AttributedString(ns.substring(from: cursor))
            tail.foregroundColor = Theme.chromeForeground
            result.append(tail)
        }
        return result
    }

    private func copyToPasteboard(_ text: String) -> String {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        return String(localized: "Copied to the clipboard.", bundle: .ygbxResources)
    }

    // MARK: - Load / save

    private func load(_ next: SavedCommandTarget?) {
        saveTask?.cancel()
        saveTask = nil
        statusTask?.cancel()
        statusTask = nil
        currentTarget = next
        status = .idle

        switch next {
        case .new:
            var fresh = SavedCommandDraft()
            fresh.scope = .global
            draft = fresh
            baseline = fresh
            focusCommandSoon()
        case .existing(let id):
            if let source = store.commands.first(where: { $0.id == id }) {
                draft = SavedCommandDraft(source)
                baseline = draft
            }
        case .none:
            draft = SavedCommandDraft()
            baseline = draft
        }
    }

    private func focusCommandSoon() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000)
            focus = .command
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        statusTask?.cancel()
        status = .editing
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.saveDelay)
            guard !Task.isCancelled else { return }
            commit()
        }
    }

    private func commit() {
        let decision = SavedCommandAutosave.decide(
            draft: draft,
            baseline: baseline,
            isNew: isNewCommand
        )

        switch decision {
        case .ignore:
            if status == .editing { status = .idle }
            return
        case .blockedEmpty:
            status = .error(String(localized: "command is empty", bundle: .ygbxResources))
            return
        case .create:
            break
        case .update:
            break
        }

        let command = draft.command.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch currentTarget {
            case .new:
                let saved = try store.add(
                    title: draft.title,
                    command: command,
                    scope: draft.scope,
                    aliases: draft.parsedAliases
                )
                currentTarget = .existing(saved.id)
                baseline = draft
                onSaved(saved)
                flashSaved()
            case .existing(let id):
                guard var updated = store.commands.first(where: { $0.id == id }) else { return }
                updated.title = draft.title
                updated.command = command
                updated.scope = draft.scope
                updated.aliases = draft.parsedAliases
                try store.update(updated)
                baseline = draft
                flashSaved()
            case .none:
                break
            }
        } catch let error as SavedCommandStoreError {
            status = .error(shortReason(for: error))
        } catch {
            status = .error(error.localizedDescription)
        }
    }

    private var isNewCommand: Bool {
        if case .new = currentTarget { return true }
        return false
    }

    private func shortReason(for error: SavedCommandStoreError) -> String {
        switch error {
        case .emptyCommand:
            return String(localized: "command is empty", bundle: .ygbxResources)
        case .multilineCommand:
            return String(localized: "commands are one line", bundle: .ygbxResources)
        case .invalidKeys(let error):
            return error.message
        case .duplicate:
            return String(localized: "already saved in this scope", bundle: .ygbxResources)
        case .full:
            return String(localized: "the shelf is full", bundle: .ygbxResources)
        }
    }

    /// Green for a moment, then back to the quiet "saved". The colour is the
    /// reminder; the quiet state is the resting state, so it can never nag.
    private func flashSaved() {
        status = .saved(Date())
        statusTask?.cancel()
        statusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.flashDuration)
            guard !Task.isCancelled else { return }
            if case .saved = status { status = .idle }
        }
    }

    private func togglePin() {
        guard let command = storedCommand else { return }
        store.togglePin(id: command.id)
        flashSaved()
    }
}
