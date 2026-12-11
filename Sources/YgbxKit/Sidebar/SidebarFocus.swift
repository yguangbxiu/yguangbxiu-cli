import AppKit

/// Who owns the keyboard right now: the sidebar, or the terminal.
///
/// Sidebar rows are not first responders — clicking one selects a task, it does
/// not move AppKit's focus, which stays in the terminal surface. So "the
/// sidebar has focus" can only be a soft flag: set when a row (or the search
/// field) is clicked, cleared the moment the terminal is clicked. Bare typing
/// and `⌘F` both read it, which is what keeps a parked mouse over the sidebar
/// from swallowing what someone types into their shell.
@MainActor
@Observable
final class SidebarFocus {
    static let shared = SidebarFocus()

    /// The last interaction landed in the sidebar.
    private(set) var isFocused = false

    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// Losing the app or the window must not leave the sidebar holding a
    /// keyboard it can no longer see.
    func install() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isFocused = false }
            })
        }
    }

    func sidebarTookFocus() {
        if !isFocused { isFocused = true }
    }

    /// The sidebar gave the keyboard back (Esc out of the field, a click in the
    /// terminal, the app losing focus).
    func releaseFocus() {
        if isFocused { isFocused = false }
    }

    func terminalTookFocus() { releaseFocus() }
}
