import SwiftUI

/// The five-second "you can have it back" bar shown after a folder is closed
/// or after a virtual-workspace membership change.
///
/// The store owns the offer and the clock (`pendingCloseUndo` /
/// `pendingVirtualWorkspaceUndo`); this view only draws it. Closing a folder
/// no longer asks first: the folder, its tabs and their running commands stay
/// alive underneath for as long as this bar is on screen, and one click puts
/// them back where they stood. Membership-only changes reuse the same chrome
/// and countdown with their own message.
struct CloseUndoToast: View {
    let message: String
    let systemName: String
    let undoWindow: Duration
    let undoHelp: String
    let accessibilityText: String
    let undo: () -> Void

    /// Drives the hairline countdown. The store's timer is the real clock; this
    /// only has to look like it is running out.
    @State private var drained = false

    private static func seconds(of window: Duration) -> Double {
        let parts = window.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    /// Existing folder-closed toast, unchanged in wording and geometry.
    init(folderTitle: String, undoWindow: Duration, undo: @escaping () -> Void) {
        self.message = String.localizedStringWithFormat(
            String(localized: "Closed “%@”", bundle: .ygbxResources),
            folderTitle
        )
        self.systemName = "folder.badge.minus"
        self.undoWindow = undoWindow
        self.undoHelp = String.localizedStringWithFormat(
            String(localized: "Undo closing this folder (%d s)", bundle: .ygbxResources),
            Int(Self.seconds(of: undoWindow))
        )
        self.accessibilityText = String.localizedStringWithFormat(
            String(localized: "Folder “%@” closed — you can undo", bundle: .ygbxResources),
            folderTitle
        )
        self.undo = undo
    }

    /// Generic message form used by virtual-workspace membership changes.
    init(
        message: String,
        systemName: String,
        undoWindow: Duration,
        undoHelp: String,
        accessibilityText: String,
        undo: @escaping () -> Void
    ) {
        self.message = message
        self.systemName = systemName
        self.undoWindow = undoWindow
        self.undoHelp = undoHelp
        self.accessibilityText = accessibilityText
        self.undo = undo
    }

    private var windowSeconds: Double {
        Self.seconds(of: undoWindow)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.space2) {
                Image(systemName: systemName)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Theme.chromeMuted)
                    .accessibilityHidden(true)

                Text(verbatim: message)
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
                .help(undoHelp)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 36)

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
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(Theme.chromeBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                        .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                }
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: accessibilityText))
    }
}
