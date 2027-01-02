import AppKit
import SwiftUI

/// Hosts the two saved-command forms (save/edit and variable fill).
///
/// Presented as a floating `NSPanel` keyed by `makeKeyAndOrderFront`, exactly
/// like `CommandPaletteWindowController` — the input path the app has proven
/// works. These forms are text-first (name, aliases, variables), and an
/// AppKit `beginSheet` window on this setup opens without a usable field
/// editor: the window draws, clicks land, but the caret never appears and
/// keystrokes go nowhere. The palette's search field takes input with the
/// same `@FocusState` + `.onAppear` pattern, so the difference is the host
/// window, not the SwiftUI view. Keying a panel sidesteps that entirely and
/// keeps the presentation app-owned (palette, terminal menu and settings page
/// all raise the same form without per-window presentation bindings).
@MainActor
final class SavedCommandSheetPresenter: NSWindowController, DismissablePanel {
    private static var active: [SavedCommandSheetPresenter] = []

    private var keepAlive: SavedCommandSheetPresenter?
    private weak var parentWindow: NSWindow?

    private init() {
        super.init(window: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func presentSave(
        command: String,
        suggestedTitle: String = "",
        aliases: [String] = [],
        editing: SavedCommand? = nil,
        projectPath: String?,
        projectTitle: String?,
        onSaved: ((SavedCommand) -> Void)? = nil
    ) {
        let store = SavedCommandStore.shared
        let view = SaveSavedCommandView(
            store: store,
            editing: editing,
            initialCommand: command,
            initialTitle: editing?.title ?? suggestedTitle,
            initialAliases: editing?.aliases ?? aliases,
            projectPath: projectPath,
            projectTitle: projectTitle,
            onCancel: { activePresenter()?.dismiss() },
            onSaved: { saved in
                onSaved?(saved)
                activePresenter()?.dismiss()
            }
        )
        present(view)
    }

    static func presentVariables(
        command: SavedCommand,
        projectTitle: String? = nil,
        onFilled: @escaping (String, [String: String]) -> Void
    ) {
        let view = FillCommandVariablesView(
            command: command,
            contextLabel: projectTitle,
            onCancel: { activePresenter()?.dismiss() },
            onConfirm: { filled, values, remember in
                if !values.isEmpty && (command.remembersVariableValues || remember) {
                    SavedCommandStore.shared.rememberVariableValues(
                        id: command.id, values: values, enabled: remember
                    )
                }
                activePresenter()?.dismiss()
                onFilled(filled, values)
            }
        )
        present(view)
    }

    private static func activePresenter() -> SavedCommandSheetPresenter? {
        active.last
    }

    private static func present<Content: View>(_ content: Content) {
        guard let parent = presentationParent() else {
            NSSound.beep()
            return
        }
        let controller = SavedCommandSheetPresenter()
        let host = NSHostingController(rootView: content)
        host.safeAreaRegions = []
        // Let SwiftUI's intrinsic size drive the window: the form's height
        // grows with the variable list and the validation message.
        host.sizingOptions = .preferredContentSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 460, height: 320)),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.appearance = Theme.windowAppearance
        panel.contentViewController = host
        let fitting = host.view.fittingSize
        if fitting.width > 0, fitting.height > 0 {
            panel.setContentSize(fitting)
        }
        controller.window = panel
        controller.parentWindow = parent
        controller.keepAlive = controller
        active.append(controller)
        NSApp.activate(ignoringOtherApps: true)
        controller.centre(on: parent)
        panel.makeKeyAndOrderFront(nil)
        // The form must open ready to type. Do it through AppKit rather than
        // SwiftUI's `@FocusState`: a field editor that is requested before the
        // window is key is silently dropped, and the form then looks alive but
        // eats every keystroke. `makeFirstResponder` on the real field cannot
        // be dropped that way. App activation can land a runloop turn after
        // `makeKeyAndOrderFront`, so try once now and once after it settles —
        // the second call is a no-op when the first one already won.
        DispatchQueue.main.async {
            Self.focusFirstField(in: panel)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Self.focusFirstField(in: panel)
        }
    }

    /// Focus the first editable field, unless something in the window already
    /// holds the field editor.
    private static func focusFirstField(in window: NSWindow) {
        guard window.isKeyWindow else { return }
        let responder = window.firstResponder
        guard responder === window || responder == nil else { return }
        guard let root = window.contentView,
              let field = firstTextField(in: root) else { return }
        window.makeFirstResponder(field)
    }

    private static func firstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, !field.isHidden {
            return field
        }
        for sub in view.subviews {
            if let found = firstTextField(in: sub) { return found }
        }
        return nil
    }

    /// Centred over the window the user was working in, nudged up a little so
    /// the form reads as belonging to that window rather than to the screen.
    private func centre(on parent: NSWindow) {
        guard let panel = window else { return }
        let host = parent.frame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: host.midX - size.width / 2,
            y: host.midY - size.height / 2 + 24
        ))
    }

    /// Same parent rule as `ConfirmDeleteRecord`: the palette's non-activating
    /// panel cannot become main, so the sheet lands on the real window behind
    /// it rather than on a panel that is about to close.
    private static func presentationParent() -> NSWindow? {
        let candidates = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        return candidates.first(where: { $0.canBecomeMain && $0.attachedSheet == nil })
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0.attachedSheet == nil })
    }

    func dismiss() {
        // End the field editor before the window goes away: the panel is
        // released with the presenter, and tearing down an active field editor
        // along with it is how "end editing on a dead view" bugs start.
        window?.makeFirstResponder(nil)
        window?.orderOut(nil)
        // Hand the keyboard back to the window the form was raised from: the
        // filled command is typed there next, and a lingering floating panel
        // would swallow the first keystroke.
        parentWindow?.makeKeyAndOrderFront(nil)
        Self.active.removeAll { $0 === self }
        keepAlive = nil
    }
}

// MARK: - Save / edit form

private struct SaveSavedCommandView: View {
    @Bindable var store: SavedCommandStore
    let editing: SavedCommand?
    let projectPath: String?
    let projectTitle: String?
    let onCancel: () -> Void
    let onSaved: (SavedCommand) -> Void

    @State private var command: String
    @State private var title: String
    @State private var aliasesText: String
    @State private var isGlobal: Bool
    @State private var errorMessage: String?

    init(
        store: SavedCommandStore,
        editing: SavedCommand?,
        initialCommand: String,
        initialTitle: String,
        initialAliases: [String],
        projectPath: String?,
        projectTitle: String?,
        onCancel: @escaping () -> Void,
        onSaved: @escaping (SavedCommand) -> Void
    ) {
        self.store = store
        self.editing = editing
        self.projectPath = projectPath
        self.projectTitle = projectTitle
        self.onCancel = onCancel
        self.onSaved = onSaved
        _command = State(initialValue: initialCommand)
        _title = State(initialValue: initialTitle)
        _aliasesText = State(initialValue: initialAliases.joined(separator: ", "))
        _isGlobal = State(initialValue: SavedCommandScopeDefault.startsGlobal(editing: editing))
    }

    private var variables: [String] { SavedCommandVariables.names(in: command) }

    private var keyGlyphs: String {
        guard case .success(let plan) = SavedCommandPlan.parse(command) else { return "" }
        return plan.keyPresses.map(\.symbol).joined()
    }

    private var hasKeys: Bool { SavedCommandPlan.hasKeys(command) }

    private var planError: SavedCommandPlanError? {
        switch SavedCommandPlan.parse(command) {
        case .success: return nil
        case .failure(let error): return error
        }
    }

    private var looksSensitive: Bool {
        CommandRedactor.redact(command).didRedact
    }

    private var scope: SavedCommandScope {
        if isGlobal { return .global }
        if let projectPath { return .project(projectPath) }
        // 手上没有文件夹(例如从设置页编辑)：保留这一行原来的作用域，不能因为
        // 当前没有项目就把它悄悄降级成全局——那会让命令在别的项目里冒出来。
        return editing?.scope ?? .global
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: editing == nil ? "SAVE COMMAND" : "EDIT COMMAND")
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.6)
                .foregroundStyle(Theme.chromeMuted.opacity(0.85))
                .padding(.bottom, 16)

            Text(String(localized: "Saved commands are text. Picking one types it into the input line — you still press Return.", bundle: .ygbxResources))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)

            field(label: String(localized: "command", bundle: .ygbxResources)) {
                NativeTextField(placeholder: "git pull --rebase", text: $command, onSubmit: save)
                    .frame(height: 17)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Theme.chromeFaint.opacity(0.35))
                    .bracketBorder()
            }

            if !variables.isEmpty {
                Text(String(localized: "Detected variables: ", bundle: .ygbxResources)
                     + variables.map { "{{\($0)}}" }.joined(separator: " ")
                     + String(localized: " — you will be asked for them when you pick this command.", bundle: .ygbxResources))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            } else {
                Text(String(localized: "Use {{name}} for a value you fill in each time.", bundle: .ygbxResources))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.top, 6)
            }

            if hasKeys {
                let submits = (try? SavedCommandPlan.parse(command).get().submits) ?? false
                Text(String(localized: "Keys to press: ", bundle: .ygbxResources)
                     + keyGlyphs
                     + (submits
                        ? String(localized: " — {{enter}} will run the command for you.", bundle: .ygbxResources)
                        : String(localized: " — pressed on the input line, nothing runs.", bundle: .ygbxResources)))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(submits ? Theme.activityFailure : Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                if let planError {
                    Text(planError.message)
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.activityFailure)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
            }

            if looksSensitive {
                Text(String(localized: "This command looks like it contains a credential. It will be stored in plain text at commands.json.", bundle: .ygbxResources))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.activityFailure)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            field(label: String(localized: "name (optional)", bundle: .ygbxResources)) {
                NativeTextField(
                    placeholder: String(localized: "Pull and rebase", bundle: .ygbxResources),
                    text: $title,
                    onSubmit: save
                )
                .frame(height: 17)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.chromeFaint.opacity(0.35))
                .bracketBorder()
            }
            .padding(.top, 12)

            field(label: String(localized: "aliases (optional, comma-separated)", bundle: .ygbxResources)) {
                NativeTextField(
                    placeholder: String(localized: "rebase, pull", bundle: .ygbxResources),
                    text: $aliasesText,
                    onSubmit: save
                )
                .frame(height: 17)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.chromeFaint.opacity(0.35))
                .bracketBorder()
            }
            .padding(.top, 10)

            if let projectPath {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "scope", bundle: .ygbxResources))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                    HStack(spacing: 16) {
                        // Global first: it is the default, and a list whose
                        // first option is already ticked needs no reading.
                        scopeOption(
                            title: String(localized: "Global", bundle: .ygbxResources),
                            selected: isGlobal
                        ) { isGlobal = true }
                        scopeOption(
                            title: String.localizedStringWithFormat(
                                String(localized: "This folder (%@)", bundle: .ygbxResources),
                                projectTitle ?? URL(fileURLWithPath: projectPath).lastPathComponent
                            ),
                            selected: !isGlobal
                        ) { isGlobal = false }
                    }
                }
                .padding(.top, 12)
            }

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.activityFailure)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }

            HStack(spacing: 10) {
                Spacer()
                BracketButton("cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(action: save) {
                    Text(String(localized: "Save", bundle: .ygbxResources))
                        .font(Theme.mono(11.5, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .bracketBorder()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || planError != nil
                )
            }
            .padding(.top, 20)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(width: 460, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }

    @ViewBuilder
    private func field<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: label)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
            content()
        }
    }

    private func scopeOption(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(selected ? "[x]" : "[ ]")
                    .font(Theme.mono(11))
                Text(verbatim: title)
                    .font(Theme.mono(11))
            }
            .foregroundStyle(selected ? Theme.chromeForeground : Theme.chromeMuted)
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    /// Split on either ASCII or Chinese commas, trim, drop blanks and dups —
    /// an alias is a search keyword, so whitespace and punctuation are noise.
    private var parsedAliases: [String] {
        var seen = Set<String>()
        return aliasesText
            .components(separatedBy: CharacterSet(charactersIn: ",，"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0).inserted }
    }

    private func save() {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else { return }
        let aliases = parsedAliases
        do {
            if var existing = editing {
                existing.title = title
                existing.command = trimmedCommand
                existing.scope = scope
                existing.aliases = aliases
                try store.update(existing)
                onSaved(existing)
            } else {
                let saved = try store.add(title: title, command: trimmedCommand, scope: scope, aliases: aliases)
                onSaved(saved)
            }
        } catch let error as SavedCommandStoreError {
            errorMessage = error.message
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Variable fill

private struct FillCommandVariablesView: View {
    let command: SavedCommand
    let contextLabel: String?
    let onCancel: () -> Void
    let onConfirm: (String, [String: String], Bool) -> Void

    @State private var values: [String: String]
    @State private var remember: Bool

    private var commandText: String { command.command }
    private var fields: [SavedCommandVariables.Field] {
        SavedCommandVariables.fields(in: commandText)
    }

    init(
        command: SavedCommand,
        contextLabel: String?,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (String, [String: String], Bool) -> Void
    ) {
        self.command = command
        self.contextLabel = contextLabel
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _remember = State(initialValue: command.remembersVariableValues)
        _values = State(initialValue: SavedCommandVariables.initialValues(
            for: command.command,
            remembered: command.remembersVariableValues ? command.lastVariableValues : [:]
        ))
    }

    private var assembled: String {
        SavedCommandVariables.fill(commandText, values: values)
    }

    /// Key tokens stay literal through `fill`; render them as symbols in the
    /// preview so the user can see exactly which keys (and whether Return)
    /// this command will press. Ordinary `{{name}}` placeholders still show
    /// as text until filled.
    private var keyPreview: String {
        SavedCommandPlan.preview(assembled)
    }

    /// Bad key syntax can only arrive through a hand-edited commands.json —
    /// the save form rejects it. Surface it instead of silently typing a
    /// half-parsed line.
    private var planError: SavedCommandPlanError? {
        switch SavedCommandPlan.parse(assembled) {
        case .success: return nil
        case .failure(let error): return error
        }
    }

    private var hasKeys: Bool { SavedCommandPlan.hasKeys(commandText) }

    /// Compact glyph run for the warning line, e.g. `⌫×3 ⇥ ⏎`.
    private var keyGlyphs: String {
        guard case .success(let plan) = SavedCommandPlan.parse(assembled) else { return "" }
        return plan.keyPresses.map(\.symbol).joined()
    }

    private var confirmLabel: String {
        if submits {
            return String(localized: "Type and submit", bundle: .ygbxResources)
        }
        if hasKeys {
            return String(localized: "Type and press keys", bundle: .ygbxResources)
        }
        return String(localized: "Type into input line", bundle: .ygbxResources)
    }

    private var submits: Bool {
        if case .success(let plan) = SavedCommandPlan.parse(assembled) { return plan.submits }
        return false
    }

    private var complete: Bool {
        SavedCommandVariables.isComplete(commandText, values: values) && planError == nil
    }

    /// Suggestions are a small fixed vocabulary, not a guess: these are the
    /// values people actually retype in the commands ygbx users save.
    private func suggestions(for name: String) -> [String] {
        switch name.lowercased() {
        case "branch": return ["main", "master", "feature/x"]
        case "service": return ["api", "web"]
        case "namespace": return ["default", "staging"]
        case "local": return ["8080"]
        case "remote": return ["80"]
        case "env": return ["dev", "staging", "prod"]
        case "port": return ["3000", "8080"]
        default: return []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "FILL VARIABLES")
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.6)
                .foregroundStyle(Theme.chromeMuted.opacity(0.85))
                .padding(.bottom, 16)

            Text(contextLabel.map {
                String.localizedStringWithFormat(
                    String(localized: "Fill these in for %@. The finished line is typed into the shell — it is not run.", bundle: .ygbxResources),
                    $0
                )
            } ?? String(localized: "The finished line is typed into the shell — it is not run.", bundle: .ygbxResources))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)

            if hasKeys {
                Text(String(localized: "This command also presses keys for you:", bundle: .ygbxResources)
                     + " " + keyGlyphs
                     + (submits ? String(localized: " — including Return, which runs the command.", bundle: .ygbxResources) : ""))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(submits ? Theme.activityFailure : Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(fields, id: \.name) { field in
                    let name = field.name
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(verbatim: field.token)
                                .font(Theme.mono(11))
                                .foregroundStyle(Theme.chromeMuted)
                                .frame(width: 116, alignment: .leading)
                            NativeTextField(
                                placeholder: "",
                                text: binding(for: name),
                                onSubmit: { if complete { confirm() } }
                            )
                            .frame(height: 17)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(Theme.chromeFaint.opacity(0.35))
                            .bracketBorder()
                        }
                        if !suggestions(for: name).isEmpty {
                            HStack(spacing: 6) {
                                ForEach(suggestions(for: name), id: \.self) { value in
                                    Button {
                                        values[name] = value
                                    } label: {
                                        Text(verbatim: value)
                                            .font(Theme.mono(10))
                                            .foregroundStyle(Theme.chromeMuted)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: Theme.Radius.lg)
                                                    .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .hoverCursor(.pointingHand)
                                }
                            }
                            .padding(.leading, 124)
                        }
                    }
                }
            }

            if !fields.isEmpty {
                Button {
                    remember.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: remember ? "checkmark.square.fill" : "square")
                            .font(.system(size: 11))
                        Text(String(localized: "Remember these values for next time (saved in commands.json)", bundle: .ygbxResources))
                            .font(Theme.mono(10.5))
                    }
                    .foregroundStyle(Theme.chromeMuted)
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                .padding(.top, 12)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "result", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                Text(verbatim: keyPreview)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(Theme.chromeFaint.opacity(0.35))
                    .bracketBorder()
            }
            .padding(.top, 14)

            HStack(spacing: 10) {
                Spacer()
                BracketButton("cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button {
                    confirm()
                } label: {
                    Text(confirmLabel)
                        .font(Theme.mono(11.5, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .bracketBorder()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                .keyboardShortcut(.defaultAction)
                .disabled(!complete)
            }
            .padding(.top, 20)

            if let planError {
                Text(planError.message)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.activityFailure)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(width: 470, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }

    private func confirm() {
        guard complete else { return }
        onConfirm(assembled, values, remember)
    }

    private func binding(for name: String) -> Binding<String> {
        Binding(
            get: { values[name] ?? "" },
            set: { values[name] = $0 }
        )
    }
}

// MARK: - Native text field

/// Single-line text input backed by `NSTextField` rather than SwiftUI's
/// `TextField`.
///
/// `TextField` is a wrapper around this same control, but it routes focus
/// through SwiftUI's focus engine, which only works if the hosting window is
/// already key when the focus request is made. In these forms that step is
/// unreliable: the field draws, accepts clicks, and then swallows every
/// keystroke — a form the user can look at but not fill in. Owning the
/// `NSTextField` directly means AppKit installs the field editor (caret,
/// selection, IME, undo, ⌘A/⌘V) with no intermediate state to lose.
///
/// Styling stays on the SwiftUI side: `isBordered`/`drawsBackground` are off
/// so the surrounding `bracketBorder` + background read exactly as before.
private struct NativeTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.font = NSFont(name: "JetBrainsMono-Regular", size: 12.5)
            ?? .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        field.textColor = NSColor(Theme.chromeForeground)
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        // Only touch the field when SwiftUI's value really differs — writing
        // `stringValue` back mid-edit would move the caret to the end.
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onSubmit: () -> Void

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy selector: Selector
        ) -> Bool {
            // Return commits the form, exactly like the old `.onSubmit`.
            // Escape falls through to the Cancel button's key equivalent.
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            onSubmit()
            return true
        }
    }
}
