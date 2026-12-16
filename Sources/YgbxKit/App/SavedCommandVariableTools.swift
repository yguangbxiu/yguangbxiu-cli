import SwiftUI

/// The collapsible "variables + replay" toolbox under the command field.
///
/// Every piece of data comes from a shared source:
///   * the cheat-sheet rows come from `SavedCommandVariableCatalog` (derived
///     from `SavedCommandKey`, so a new key appears here automatically);
///   * the replay steps come from `SavedCommandReplay`, which expands the very
///     same `SavedCommandPlan` segments the delivery path consumes.
/// There is no second parser and no second key list in this view.
struct SavedCommandVariableTools: View {
    @Binding var command: String
    @Binding var isExpanded: Bool

    @State private var replayStep = 0
    @State private var isPlaying = false
    @State private var playTask: Task<Void, Never>?
    @State private var copiedToken: String?

    private var steps: [SavedCommandReplay.Step] {
        SavedCommandReplay.steps(for: command)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggleButton
            if isExpanded {
                Divider().background(Theme.chromeHairline).padding(.top, 8)
                cheatSheet
                Divider().background(Theme.chromeHairline).padding(.vertical, 10)
                replaySection
            }
        }
        .onChange(of: command) { _, _ in stopPlayback(); replayStep = 0 }
        .onDisappear { stopPlayback() }
    }

    private var toggleButton: some View {
        Button {
            isExpanded.toggle()
            if !isExpanded { stopPlayback() }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: isExpanded ? "⌄" : "›")
                    .font(Theme.mono(11))
                Text(String(localized: "Available variables & replay", bundle: .ygbxResources))
                    .font(Theme.mono(10.5, weight: .medium))
            }
            .foregroundStyle(Theme.chromeMuted)
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    // MARK: - Cheat sheet

    private var cheatSheet: some View {
        VStack(alignment: .leading, spacing: 9) {
            cheatGroup(
                title: String(localized: "Fill — asked when you insert", bundle: .ygbxResources),
                entries: SavedCommandVariableCatalog.fillExamples
            )
            cheatGroup(
                title: String(localized: "Keys — reserved, no input box", bundle: .ygbxResources),
                entries: SavedCommandVariableCatalog.keys
            )
            Text(String(localized: "Repeat with {{delete:3}} (1–20 times). {{enter}} must be last.", bundle: .ygbxResources))
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.chromeFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
    }

    private func cheatGroup(title: String, entries: [SavedCommandVariableCatalog.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title)
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.chromeFaint)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                      alignment: .leading, spacing: 5) {
                ForEach(entries, id: \.self) { entry in
                    cheatRow(entry)
                }
            }
        }
    }

    private func cheatRow(_ entry: SavedCommandVariableCatalog.Entry) -> some View {
        let token = SavedCommandVariableCatalog.token(for: entry)
        let symbol = SavedCommandVariableCatalog.symbol(for: entry)
        let danger = SavedCommandVariableCatalog.isSubmit(entry)
        let tint = danger ? Theme.activityFailureInk
            : (symbol == nil ? Theme.activityAttentionInk : Theme.taskSelection)
        return HStack(spacing: 5) {
            Text(verbatim: token + (symbol.map { " \($0)" } ?? ""))
                .font(Theme.mono(10))
                .foregroundStyle(tint)
                .lineLimit(1)
                .help(String(localized: String.LocalizationValue(SavedCommandVariableCatalog.hintKey(for: entry)), bundle: .ygbxResources))
            Spacer(minLength: 2)
            Button {
                insert(token)
            } label: {
                Text(String(localized: "Insert", bundle: .ygbxResources))
                    .font(Theme.mono(9.5))
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(String(localized: "Append to the command", bundle: .ygbxResources))
            Button {
                copy(token)
            } label: {
                Text(copiedToken == token
                     ? String(localized: "Copied", bundle: .ygbxResources)
                     : String(localized: "Copy", bundle: .ygbxResources))
                    .font(Theme.mono(9.5))
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
        }
    }

    private func insert(_ token: String) {
        // SwiftUI TextField does not expose the caret index; append and let
        // the user reorder. Honest about it in the button's help text.
        if command.isEmpty { command = token }
        else { command += token }
    }

    private func copy(_ token: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(token, forType: .string)
        copiedToken = token
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if copiedToken == token { copiedToken = nil }
        }
    }

    // MARK: - Replay

    private var replaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(localized: "Replay · step by step", bundle: .ygbxResources))
                    .font(Theme.mono(10.5, weight: .medium))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer()
                Button { isPlaying ? stopPlayback() : startPlayback() } label: {
                    Text(isPlaying
                         ? String(localized: "Pause", bundle: .ygbxResources)
                         : String(localized: "Play", bundle: .ygbxResources))
                        .font(Theme.mono(9.5))
                }
                .buttonStyle(.plain).hoverCursor(.pointingHand)
                Button { stopPlayback(); stepForward() } label: {
                    Text(String(localized: "Next", bundle: .ygbxResources)).font(Theme.mono(9.5))
                }
                .buttonStyle(.plain).hoverCursor(.pointingHand)
                Button { stopPlayback(); replayStep = 0 } label: {
                    Text(String(localized: "Reset", bundle: .ygbxResources)).font(Theme.mono(9.5))
                }
                .buttonStyle(.plain).hoverCursor(.pointingHand)
            }

            let all = steps
            if !all.isEmpty {
                let current = all[min(replayStep, all.count - 1)]
                VStack(alignment: .leading, spacing: 4) {
                    Text(String.localizedStringWithFormat(
                        String(localized: "Step %d of %d", bundle: .ygbxResources),
                        replayStep + 1, all.count
                    )).font(Theme.mono(9)).foregroundStyle(Theme.chromeFaint)
                    Text(current.lineAfter.isEmpty
                         ? String(localized: "(input line cleared)", bundle: .ygbxResources)
                         : current.lineAfter)
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.chromeForeground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(Theme.chromeFaint.opacity(0.16))
                        .bracketBorder()
                    if let noteKey = current.noteKey {
                        Text(String(localized: String.LocalizationValue(noteKey), bundle: .ygbxResources))
                            .font(Theme.mono(9))
                            .foregroundStyle(current.role == .submit ? Theme.activityFailureInk : Theme.chromeFaint)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(all) { step in
                        stepRow(step)
                    }
                }
            }
        }
    }

    private func stepRow(_ step: SavedCommandReplay.Step) -> some View {
        let isCurrent = step.id == replayStep
        let isPast = step.id < replayStep
        // Localize the dynamic key to a format string, then fill its slots.
        // Dynamic keys need String.LocalizationValue; args are already strings.
        let format = String(localized: String.LocalizationValue(step.labelKey), bundle: .ygbxResources)
        let label = step.labelArgs.isEmpty
            ? format
            : String(format: format, arguments: step.labelArgs)
        return HStack(spacing: 8) {
            Text(verbatim: step.glyph)
                .font(Theme.mono(10))
                .foregroundStyle(step.role == .submit || step.role == .done
                                 ? Theme.activityFailureInk : Theme.taskSelection)
                .frame(width: 16, alignment: .center)
            Text(verbatim: label)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(isCurrent ? Theme.taskSelection.opacity(0.14) : Color.clear)
        .cornerRadius(4)
        .opacity(isPast ? 0.55 : (isCurrent ? 1 : 0.4))
        .contentShape(Rectangle())
        .onTapGesture { stopPlayback(); replayStep = step.id }
    }

    private func stepForward() {
        let count = steps.count
        if replayStep < count - 1 { replayStep += 1 }
    }

    private func startPlayback() {
        guard !steps.isEmpty else { return }
        if replayStep >= steps.count - 1 { replayStep = 0 }
        isPlaying = true
        playTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 750_000_000)
                if Task.isCancelled { break }
                if replayStep >= steps.count - 1 { stopPlayback(); break }
                replayStep += 1
            }
        }
    }

    private func stopPlayback() {
        playTask?.cancel()
        playTask = nil
        isPlaying = false
    }
}
