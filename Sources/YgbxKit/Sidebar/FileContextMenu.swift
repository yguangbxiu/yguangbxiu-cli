import AppKit
import SwiftUI

/// Native context-menu content shared by the Git changes tree, the commit
/// file list and the Files tree. Native `.contextMenu` gives keyboard
/// traversal, click-outside dismissal and Menu-anchoring for free; only the
/// rows and their availability live here, driven by `FileContextAction`.
struct FileContextMenuContent: View {
    let target: FileContextTarget
    let handler: FileContextHandler

    var body: some View {
        let items = FileContextAction.items(
            for: target,
            canInsertPath: handler.canInsertPath
        )
        ForEach(Array(items.enumerated()), id: \.element) { index, action in
            if index > 0, action.group != items[index - 1].group {
                Divider()
            }
            Button(role: action.isDestructive ? .destructive : nil) {
                handler.perform(action, target: target)
            } label: {
                Label(action.title(for: target), systemImage: action.systemImage)
            }
        }
    }
}

/// Inline rename input shared by the Git changes tree and the Files tree.
/// Enter submits, Esc cancels, and losing focus submits — host closures guard
/// on their own "still renaming this path" state so a commit never runs twice.
struct InlineRenameField: View {
    @Binding var text: String
    var font: Font = Theme.mono(12, weight: .medium)
    let onSubmit: () -> Void
    let onCancel: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(GitChrome.ink)
            .padding(.horizontal, 6)
            .frame(height: 23)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(GitChrome.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(GitChrome.accent, lineWidth: 1)
            )
            .focused($focused)
            .onAppear {
                focused = true
                DispatchQueue.main.async {
                    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                        editor.selectAll(nil)
                    }
                }
            }
            .onSubmit(onSubmit)
            .onExitCommand(perform: onCancel)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { onSubmit() }
            }
    }
}

/// Shared inline danger confirmation card (rollback / Move to Trash) rendered
/// over the panel instead of a modal sheet, matching the prototype's red-state
/// popover. Hosts own the pending `FileInlineConfirmation` and call the async
/// operation on confirm.
struct FileInlineConfirmCard: View {
    let confirmation: FileInlineConfirmation
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(confirmation.title)
                .font(Theme.display(12.5, weight: .semibold))
                .foregroundStyle(GitChrome.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(confirmation.message)
                .font(Theme.display(11.5))
                .foregroundStyle(GitChrome.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(action: onCancel) {
                    Text("Cancel", bundle: .ygbxResources)
                        .font(Theme.display(11.5, weight: .semibold))
                        .foregroundStyle(GitChrome.dim)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                .fill(GitChrome.hover)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Button(action: onConfirm) {
                    Text(verbatim: confirmation.confirmLabel)
                        .font(Theme.display(11.5, weight: .semibold))
                        .foregroundStyle(GitChrome.red)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                .fill(GitChrome.red.opacity(0.16))
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 10)
        .frame(width: 286)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(GitChrome.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(GitChrome.red.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.28), radius: 18, y: 8)
    }
}

/// Shared meta strip shown under a search field when the query is a direct
/// path (`./docs`, `Sources/…`, `/abs/path/under/project`).
struct FilePathSearchMeta: View {
    let info: FilePathQuery
    let matchedCount: Int
    let showsExpandedNote: Bool
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("Path match", bundle: .ygbxResources)
                .font(Theme.display(10.5, weight: .semibold))
                .foregroundStyle(GitChrome.accentStrong)
                .fixedSize()
            Text(verbatim: displayPath)
                .font(Theme.mono(10.5))
                .foregroundStyle(GitChrome.dim)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: "· " + String(
                format: String(localized: "Found %d files", bundle: .ygbxResources),
                matchedCount
            ))
                .font(Theme.mono(10.5))
                .foregroundStyle(GitChrome.faint)
                .fixedSize()
            if showsExpandedNote {
                Text(verbatim: "· " + String(localized: "Matching folders expanded", bundle: .ygbxResources))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(GitChrome.faint)
                    .fixedSize()
            }
            Text(verbatim: "· " + String(localized: "↵ opens the first match", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(GitChrome.faint)
                .fixedSize()
            Spacer(minLength: 4)
            Button(action: onClear) {
                Text("Clear", bundle: .ygbxResources)
                    .font(Theme.display(11, weight: .semibold))
                    .foregroundStyle(GitChrome.accentStrong)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Clear search", bundle: .ygbxResources))
        }
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 3)
    }

    private var displayPath: String {
        let shown = info.relative.isEmpty ? "/" : info.relative
        if info.mapped {
            return String(
                format: String(localized: "Absolute path → %@", bundle: .ygbxResources),
                shown
            )
        }
        return shown
    }
}

/// Shared empty state for an absolute path outside the current project — tells
/// the user where the project root is and offers a one-click fallback to a
/// file-name search (same term the prototype uses).
struct FilePathOutsideState: View {
    let info: FilePathQuery
    let projectRoot: String
    let onSearchBase: (String) -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GitChrome.faint)
                Text("Absolute path is outside the current project", bundle: .ygbxResources)
                    .font(Theme.display(12))
                    .foregroundStyle(GitChrome.dim)
            }
            if let absolute = info.absolute, !absolute.isEmpty {
                Text(verbatim: absolute)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(GitChrome.faint)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
            }
            Text(verbatim: String(
                format: String(localized: "Project root: %@", bundle: .ygbxResources),
                projectRoot
            ))
                .font(Theme.mono(10.5))
                .foregroundStyle(GitChrome.faint)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 10) {
                if let base = info.base, !base.isEmpty {
                    Button {
                        onSearchBase(base)
                    } label: {
                        Text(verbatim: String(
                            format: String(localized: "Search by file name “%@”", bundle: .ygbxResources),
                            base
                        ))
                            .font(Theme.display(11.5, weight: .semibold))
                            .foregroundStyle(GitChrome.accentStrong)
                    }
                    .buttonStyle(.plain)
                }
                Button(action: onClear) {
                    Text("Clear search", bundle: .ygbxResources)
                        .font(Theme.display(11.5, weight: .semibold))
                        .foregroundStyle(GitChrome.accentStrong)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
    }
}
