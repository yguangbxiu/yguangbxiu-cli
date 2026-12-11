import AppKit
import Sparkle

/// Auto-update owner: created and held by `AppDelegate`, consumed by the
/// Help menu. Sparkle's standard UI owns the whole flow — check, present,
/// download, verify, replace, relaunch — so this type only does two things:
/// start the updater at the right time and forward "Check for Updates…".
///
/// Feed URL, public key and check cadence live in Info.plist (`SU*` keys);
/// keeping them there avoids two sources of truth for the same behaviour.
@MainActor
final class UpdateController {
    private let controller: SPUStandardUpdaterController

    init() {
        // Sparkle requires the updater to start after the app has launched;
        // AppDelegate is the composition root and creates this at startup.
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil)
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    func checkForUpdates() {
        // Sparkle's window is not key by default when the app has no focused
        // window; activate so "Check for Updates…" doesn't look like a no-op.
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }
}
