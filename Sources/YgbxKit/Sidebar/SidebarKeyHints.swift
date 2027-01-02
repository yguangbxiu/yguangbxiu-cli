import AppKit
import SwiftUI

/// ⌘-hold key hints for the sidebar — the prototype's `#appRoot.show-keys`.
///
/// Holding ⌘ for a beat reveals a chip on every row saying which keystroke
/// lands there: folders wear `⌥⌘1…⌥⌘9`, the active folder's tasks wear
/// `⌘1…⌘9`. Releasing ⌘ takes the chips away again, so ordinary ⌘-shortcuts
/// never flash a row of numbers on their way to the menu.
///
/// Two pieces of state live here, because both answer "which key reaches which
/// row":
///
///  • `isShowing` — the chips are on screen. ⌘ down starts the prototype's
///    170ms timer (`showKeyHintsSoon`), ⌘ up hides them at once.
///  • `taskOrder` — the *visible* rows of each folder, in the order the sidebar
///    draws them, published by `TaskTreeView` because the fold state (更多 N,
///    folded side tasks) is view state, not model state. The menu command
///    resolves `⌘N` through this very list, so the chip and the keystroke can
///    never disagree about what "task 3" is.
///
/// Task numbering restarts inside every folder: `⌘1` is the first row of the
/// folder you are in, not of the list. Only the active folder wears chips —
/// painting `⌘2` on a folder where `⌘2` would not go there would be a lie.
@MainActor
@Observable
final class SidebarKeyHints {
    static let shared = SidebarKeyHints()

    /// One digit per row (1…9), as in the prototype: a tenth row would need a
    /// key nobody has muscle memory for.
    static let maxOrdinal = 9

    /// Prototype `showKeyHintsSoon`: a tap of ⌘ while reaching for `⌘C` must
    /// not paint the list, so the reveal waits for a held key.
    private static let revealDelay = Duration.milliseconds(170)

    /// Chips on screen.
    private(set) var isShowing = false

    /// Visible task rows per folder, in display order. Fold-aware: a row
    /// behind 更多 N or a folded parent is absent here, which is exactly why
    /// `⌘N` cannot land on something the sidebar is hiding.
    private(set) var taskOrder: [UUID: [UUID]] = [:]

    private var revealTask: Task<Void, Never>?
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    // MARK: - Lifecycle

    /// One app-wide local monitor for the modifier key. `.flagsChanged` reaches
    /// a local monitor before the first responder sees it, so the hint works
    /// while the terminal (libghostty) owns the keyboard.
    func install() {
        guard eventMonitor == nil else { return }

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.commandChanged(isDown: event.modifierFlags.contains(.command))
            return event
        }

        let center = NotificationCenter.default
        // Leaving the app must not strand the chips on screen: no ⌘-up will
        // ever arrive once the window stops being key.
        observers.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        })
        observers.append(center.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        })
    }

    private func commandChanged(isDown: Bool) {
        guard isDown else {
            hide()
            return
        }
        guard !isShowing, revealTask == nil else { return }
        revealTask = Task { [weak self] in
            try? await Task.sleep(for: Self.revealDelay)
            guard let self, !Task.isCancelled else { return }
            self.revealTask = nil
            self.isShowing = true
        }
    }

    /// Take the chips away now — ⌘ up, app deactivation, or a hint that was
    /// just used (the jump itself is the answer, the chip has done its job).
    func hide() {
        revealTask?.cancel()
        revealTask = nil
        if isShowing { isShowing = false }
    }

    // MARK: - Order registry

    /// `TaskTreeView` publishes what it actually draws: rows folded away are
    /// not in the list, so `⌘N` can only reach something on screen.
    func setTaskOrder(_ ids: [UUID], for workspaceId: UUID) {
        if taskOrder[workspaceId] != ids { taskOrder[workspaceId] = ids }
    }

    /// The folder stopped drawing its tree (folded away, or the sidebar moved
    /// to another dimension). Its stale order has to go with it: `⌘N` must not
    /// reach a row the sidebar is hiding, and a folded folder is exactly that.
    func clearTaskOrder(for workspaceId: UUID) {
        _ = taskOrder.removeValue(forKey: workspaceId)
    }

    /// The session a `⌘N` targets inside `workspaceId`, nil when the folder
    /// has no such visible row.
    func sessionId(ordinal: Int, in workspaceId: UUID) -> UUID? {
        guard (1...Self.maxOrdinal).contains(ordinal),
              let ids = taskOrder[workspaceId],
              ordinal <= ids.count
        else { return nil }
        return ids[ordinal - 1]
    }

    // MARK: - Labels

    /// `⌘3` — a task of the active folder.
    static func taskLabel(_ ordinal: Int) -> String? {
        guard (1...maxOrdinal).contains(ordinal) else { return nil }
        return "⌘\(ordinal)"
    }

    /// `⌥⌘3` — a folder. Letters were the prototype's first idea and `⌘⇧` its
    /// second; both lost: ⌘A/⌘C are 全选 and 复制, and ⌘⇧3/4/5 are macOS's own
    /// screenshot shortcuts, which never reach an app. ⌥⌘`digit` is the only
    /// combination left that is free, reachable and ours to assign.
    static func folderLabel(_ ordinal: Int) -> String? {
        guard (1...maxOrdinal).contains(ordinal) else { return nil }
        return "⌥⌘\(ordinal)"
    }

    /// Chips for a list of rows, in display order. Rows past the ninth get
    /// none: there is no tenth digit in the prototype's scheme, and a chip the
    /// keyboard cannot press would be decoration pretending to be a shortcut.
    static func labels(for ids: [UUID], folder: Bool) -> [UUID: String] {
        var labels: [UUID: String] = [:]
        for (offset, id) in ids.enumerated() {
            let label = folder ? folderLabel(offset + 1) : taskLabel(offset + 1)
            guard let label else { break }
            labels[id] = label
        }
        return labels
    }
}

/// The chip itself: mono 9 in a violet outline, the prototype's `.key-hint`.
struct SidebarKeyHintChip: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(Theme.sidebarMono(10))
            .monospacedDigit()
            .foregroundStyle(Theme.taskSelection)
            .padding(.horizontal, 5)
            .frame(height: 17)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Theme.taskSelection.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Theme.taskSelection.opacity(0.32), lineWidth: 1)
                    )
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
