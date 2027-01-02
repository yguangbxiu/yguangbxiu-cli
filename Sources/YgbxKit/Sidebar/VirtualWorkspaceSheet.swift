import AppKit
import SwiftUI

/// One presentation request for the sidebar's P1 smart-cleanup suggestion
/// sheet. All add / file flows now go through `ProjectIntentSheet` instead.
/// A fresh id on every request means repeated opens always rebuild state.
struct VirtualWorkspaceSheetRequest: Identifiable, Equatable {
    let id: UUID

    init() { self.id = UUID() }

    static func suggestions() -> Self { Self() }
}

/// Host for the P1 suggestion picker on the sidebar `.sheet(item:)` channel.
struct VirtualWorkspaceSheet: View {
    let store: WorkspaceStore
    let request: VirtualWorkspaceSheetRequest
    let dismiss: () -> Void

    var body: some View {
        VirtualWorkspaceSuggestionsSheet(store: store, dismiss: dismiss)
    }
}

// MARK: - P1 smart cleanup suggestions

private struct VirtualWorkspaceSuggestionsSheet: View {
    let store: WorkspaceStore
    let dismiss: () -> Void

    /// Candidates start checked (all); this tracks only the ones the user
    /// explicitly unticked so no init-time state snapshot is needed.
    @State private var deselected: Set<UUID> = []

    private var candidates: [VirtualWorkspaceSuggestion] {
        VirtualWorkspaceRules.suggestions(
            workspaces: store.workspaces,
            groups: store.virtualWorkspaces
        )
    }

    private var chosenIDs: [UUID] {
        candidates.map(\.id).filter { !deselected.contains($0) }
    }

    private var canSubmit: Bool { !chosenIDs.isEmpty }

    var body: some View {
        let candidates = self.candidates
        let chosen = chosenIDs
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "Virtual Workspaces", bundle: .ygbxResources))
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted)
                .tracking(1.2)
                .padding(.bottom, 12)

            Text(String(localized: "Smart Cleanup Suggestions", bundle: .ygbxResources))
                .font(Theme.display(20, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)

            Text(String(localized: "Suggestions are never applied automatically.", bundle: .ygbxResources))
                .font(Theme.display(12.5))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(width: 32, height: 1)
                .padding(.vertical, 18)

            if candidates.isEmpty {
                Text(String(localized: "No projects have been unused for 30+ days.", bundle: .ygbxResources))
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.stack")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.sidebarFlowInput)
                        Text(verbatim: VirtualWorkspaceRules.suggestionsGroupName)
                            .font(Theme.mono(10.5, weight: .semibold))
                            .foregroundStyle(Theme.chromeMuted)
                    }
                    ScrollView(showsIndicators: true) {
                        LazyVStack(spacing: 1) {
                            ForEach(candidates) { suggestion in
                                suggestionRow(suggestion)
                            }
                        }
                    }
                    .frame(height: min(240, max(44, CGFloat(candidates.count) * 31 + 8)))
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            .fill(Theme.chromeBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                    )
                    .padding(1)
                }
            }

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                BracketButton("Not now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                BracketButton(
                    String.localizedStringWithFormat(
                        String(localized: "Move Selected (%d)", bundle: .ygbxResources), chosen.count
                    ),
                    localizesTitle: false
                ) {
                    submit(chosen)
                }
                .disabled(!canSubmit)
                .opacity(canSubmit ? 1 : 0.4)
            }
            .padding(.top, 20)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 28)
        .frame(width: 520, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }

    private func suggestionRow(_ suggestion: VirtualWorkspaceSuggestion) -> some View {
        let isOn = !deselected.contains(suggestion.id)
        let unusedText = String.localizedStringWithFormat(
            String(localized: "%d day(s) unused", bundle: .ygbxResources), suggestion.idleDays
        )
        return Button {
            if isOn {
                deselected.insert(suggestion.id)
            } else {
                deselected.remove(suggestion.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isOn ? Theme.sidebarFlowInput : Theme.chromeMuted.opacity(0.7))
                Text(verbatim: suggestion.workspace.title)
                    .font(Theme.display(12.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(verbatim: unusedText)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(isOn ? Theme.sidebarFlowInput.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(suggestion.workspace.title), \(unusedText)"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func submit(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let groupName = VirtualWorkspaceRules.suggestionsGroupName
        if let existing = store.virtualWorkspaces.first(where: { $0.name == groupName }) {
            store.assignWorkspaces(ids, to: existing.id)
            dismiss()
            return
        }
        if store.createVirtualWorkspace(name: groupName, color: .violet, workspaceIds: ids) != nil {
            dismiss()
        }
    }
}
