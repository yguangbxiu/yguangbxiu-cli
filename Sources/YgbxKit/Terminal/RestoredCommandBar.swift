import AppKit
import SwiftUI

/// The one line a restored shell pane can honestly show about its previous run.
///
/// The PTY is gone (`Persistence`'s header explains why), so the screen cannot
/// come back; the last command can. This bar sits between the pane header and
/// the fresh surface, and disappears the moment the user types — from then on
/// the pane belongs to the new shell, and a stale 「上次」 strip would read as
/// current state.
///
/// What the bar owes the user, since acting on this line means acting on text
/// they may not remember typing:
///   * the command itself, in full via tooltip (the strip truncates), and
///   * the same text handed back verbatim — it is stored unedited, so 填入
///     types exactly what ran.
///
/// Its one action stops at the input line (`CommandInsert.fill`): the command
/// lands where it is visible and editable, and Return stays the user's.
struct RestoredCommandBar: View {
    @Bindable var session: Session
    /// The owning workspace, for the save sheet's default scope. Optional so
    /// the bar still renders in previews/tests without one.
    var projectPath: String? = nil
    var projectTitle: String? = nil

    var body: some View {
        if let restored = session.restoredCommand, !restored.isDismissed {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.chromeMuted)

                Text(String(localized: "Last", bundle: .ygbxResources))
                    .font(Theme.monoCaption())
                    .foregroundStyle(Theme.chromeMuted)

                Text(restored.command)
                    .font(Theme.monoCaption(.medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(restored.command)

                if let exit = restored.exit, exit != 0 {
                    Text(String.localizedStringWithFormat(
                        String(localized: "Failed %d", bundle: .ygbxResources), exit
                    ))
                        .font(Theme.monoCaption(.medium))
                        .foregroundStyle(Theme.activityFailureInk)
                        .padding(.horizontal, 4)
                        .frame(height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                .strokeBorder(Theme.activityFailure.opacity(0.35), lineWidth: 1)
                        )
                }

                if let at = restored.at {
                    Text(InboxTime.relative(from: at))
                        .font(Theme.monoCaption())
                        .foregroundStyle(Theme.chromeMuted.opacity(0.8))
                }

                Spacer(minLength: 0)

                if let command = session.restoredRerunCommand {
                    // 「填入」而不是「重跑」：命令进输入行，回车由用户按。
                    barButton("text.insert", help: String(localized: "Fill into the terminal — Return runs it", bundle: .ygbxResources)) {
                        CommandInsert.fill(command, on: session)
                    }
                }

                barButton("doc.on.doc", help: String(localized: "Copy this command", bundle: .ygbxResources)) {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(restored.command, forType: .string)
                }

                // Star = shelve this line.
                if let command = session.restoredRerunCommand {
                    barButton("bookmark", help: String(localized: "Save as Saved Command", bundle: .ygbxResources)) {
                        SavedCommandSheetPresenter.presentSave(
                            command: command,
                            projectPath: projectPath,
                            projectTitle: projectTitle
                        )
                    }
                }

                barButton("xmark", help: String(localized: "Dismiss", bundle: .ygbxResources)) {
                    session.dismissRestoredCommand()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.Height.restoredBar)
            .background(Theme.chromeBackground)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.chromeSeparator).frame(height: 1)
            }
        }
    }

    private func barButton(
        _ systemName: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.chromeMuted)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
