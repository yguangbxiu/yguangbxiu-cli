import SwiftUI

/// The five-second "you can have it back" bar shown after a folder is closed.
///
/// The store owns the offer and the clock (`pendingCloseUndo`); this view only
/// draws it. It exists because closing a folder no longer asks first: the
/// folder, its tabs and their running commands are still alive underneath for
/// as long as this bar is on screen, and one click puts them back exactly where
/// they stood. When the bar drains, the store finally tears those engines down.
struct CloseUndoToast: View {
    let folderTitle: String
    let undoWindow: Duration
    let undo: () -> Void

    /// Drives the hairline countdown. The store's timer is the real clock; this
    /// only has to look like it is running out.
    @State private var drained = false

    private var windowSeconds: Double {
        let parts = undoWindow.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.space2) {
                Image(systemName: "folder.badge.minus")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Theme.chromeMuted)
                    .accessibilityHidden(true)

                Text(String.localizedStringWithFormat(
                    String(localized: "Closed “%@”", bundle: .ygbxResources),
                    folderTitle
                ))
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: Theme.space2)

                Button(action: undo) {
                    Text(String(localized: "Undo", bundle: .ygbxResources))
                        .font(Theme.mono(11.5, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .bracketBorder()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                // Cmd-Z is the terminal's own undo; a bare U would land in a
                // shell as text. The bar is click/tap-only on purpose.
                .help(String.localizedStringWithFormat(
                    String(localized: "Undo closing this folder (%d s)", bundle: .ygbxResources),
                    Int(windowSeconds)
                ))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // One hairline draining left → right. Not a progress "bar" with a
            // track: a single line is enough to say "this is going away", and
            // it reads as the same hairline family as the rest of the chrome.
            GeometryReader { geo in
                Rectangle()
                    .fill(Theme.chromeForeground.opacity(0.3))
                    .frame(width: geo.size.width * (drained ? 0 : 1))
            }
            .frame(height: 1)
            .onAppear {
                withAnimation(.linear(duration: windowSeconds)) { drained = true }
            }
        }
        .frame(maxWidth: 380)
        .background(
            RoundedRectangle(cornerRadius: Theme.chromeSelectionCornerRadius)
                .fill(Theme.chromeBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.chromeSelectionCornerRadius)
                        .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                }
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.chromeSelectionCornerRadius))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(String.localizedStringWithFormat(
            String(localized: "Folder “%@” closed — you can undo", bundle: .ygbxResources),
            folderTitle
        )))
    }
}
