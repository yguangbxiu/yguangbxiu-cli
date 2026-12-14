import AppKit
import SwiftUI

/// `confirm-delete-record`: a deleted record cannot be restored from 已归档,
/// and deleting a LIVE task also ends its process (and may take its folder
/// with it), so the sidebar asks before it acts. Mirrors `ConfirmCloseTab`'s
/// one-pending-sheet-per-window rule; the copy is separate because "close"
/// can be reopened with ⌘⇧T while a deletion is final inside the app.
@MainActor
enum ConfirmDeleteRecord {
    private static let pendingByWindow = NSMapTable<NSWindow, AnyObject>.weakToWeakObjects()

    /// `title` names the task; `reasons` are the consequences, one sentence
    /// each, composed by the caller from the live state it can see (running
    /// process, last task in the folder, closed-folder record).
    ///
    /// `isBulk` switches the copy from "delete this record" to "delete these N
    /// records": the batch paths pass a count ("5 条记录") instead of a title,
    /// and the button stops implying a single row.
    static func request(
        title: String,
        reasons: [String],
        isBulk: Bool = false,
        onConfirm: @escaping @MainActor () -> Void
    ) {
        // The click came from a window, so one of these exists; refusing to
        // fall back to "delete without asking" keeps the confirmation real.
        // `canBecomeMain` filters out the context-menu popover, which can be
        // the key window at click time but closes right after the action —
        // a sheet parented to it would vanish with it.
        let candidates = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        guard let window = candidates.first(where: { $0.canBecomeMain && $0.attachedSheet == nil })
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
        else { return }
        // One sheet per window. A second ask while one is up is dropped: the
        // visible sheet captured the subject it will act on.
        guard pendingByWindow.object(forKey: window) == nil,
              window.attachedSheet == nil else { return }
        let controller = ConsentSheetController.present(
            on: window,
            onTeardown: { pendingByWindow.removeObject(forKey: $0) },
            onDecision: { confirmed in
                guard confirmed else { return }
                onConfirm()
            }
        ) { decide in
            DeleteRecordSheet(title: title, reasons: reasons, isBulk: isBulk, decide: decide)
        }
        pendingByWindow.setObject(controller, forKey: window)
    }
}

private struct DeleteRecordSheet: View {
    let title: String
    let reasons: [String]
    let isBulk: Bool
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: isBulk ? "DELETE RECORDS" : "DELETE RECORD")
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.6)
                .foregroundStyle(Theme.chromeMuted.opacity(0.85))
                .padding(.bottom, 18)

            Text(isBulk
                 ? String.localizedStringWithFormat(
                    String(localized: "Delete %@?", bundle: .ygbxResources), title)
                 : String.localizedStringWithFormat(
                    String(localized: "Delete record “%@”?", bundle: .ygbxResources), title))
                .font(Theme.display(20, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(2)

            // One line per consequence: a running process and a closing
            // folder are separate facts, and a single joined sentence makes
            // the second one easy to skim past.
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(reasons.enumerated()), id: \.offset) { _, reason in
                    Text(verbatim: reason)
                        .font(Theme.mono(11.5))
                        .foregroundStyle(Theme.chromeMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 6)

            HStack(spacing: 10) {
                Spacer()
                BracketButton("cancel") { decide(false) }
                    .keyboardShortcut(.cancelAction)
                Button {
                    decide(true)
                } label: {
                    Text(isBulk
                         ? String(localized: "Confirm delete", bundle: .ygbxResources)
                         : String(localized: "Delete record", bundle: .ygbxResources))
                        .font(Theme.mono(11.5, weight: .medium))
                        .foregroundStyle(Theme.activityFailure)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .bracketBorder()
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
            .padding(.top, 22)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 28)
        .frame(width: 460, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }
}
