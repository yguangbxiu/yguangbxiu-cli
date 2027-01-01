import Foundation
import Observation
import ServiceManagement

/// Launch-at-login state as exposed by System Settings → General → Login Items.
/// Kept separate from `SMAppService.Status` so the settings UI and tests can
/// reason about it without touching Background Task Management.
enum LaunchAtLoginStatus: Equatable, Sendable {
    /// Registered and active: macOS launches the app when the user logs in.
    case enabled
    /// Never registered, or removed by the user.
    case notRegistered
    /// Registered, but the user switched it off in Login Items (or macOS still
    /// needs the user to approve it there).
    case requiresApproval
    /// No login item exists for this bundle — unbundled `swift run` / xctest
    /// binaries, or a bundle the system no longer tracks.
    case notFound

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        case .notRegistered: self = .notRegistered
        case .requiresApproval: self = .requiresApproval
        case .notFound: self = .notFound
        @unknown default: self = .notRegistered
        }
    }
}

/// Thin seam over `SMAppService.mainApp`. `LaunchAtLoginController` owns all
/// decision logic, so tests can drive it with a fake instead of BTM.
@MainActor
protocol LaunchAtLoginServicing: AnyObject {
    /// False when the process has no `.app` bundle identity to register.
    var canManage: Bool { get }
    var status: LaunchAtLoginStatus { get }
    func register() throws
    func unregister() throws
    func openLoginItemsSettings()
}

/// Real service backed by `SMAppService.mainApp` (macOS 13+; app floor is 14).
/// There is no copy of this toggle in settings.json: the OS is the single
/// source of truth, so edits in System Settings always win after `refresh()`.
@MainActor
final class SMAppLaunchAtLoginService: LaunchAtLoginServicing {
    var canManage: Bool {
        Bundle.main.bundleIdentifier != nil
            && Bundle.main.bundleURL.pathExtension == "app"
    }

    var status: LaunchAtLoginStatus {
        LaunchAtLoginStatus(SMAppService.mainApp.status)
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@Observable
@MainActor
final class LaunchAtLoginController {
    static let shared = LaunchAtLoginController()

    @ObservationIgnored private let service: LaunchAtLoginServicing

    private(set) var status: LaunchAtLoginStatus
    private(set) var canManage: Bool
    /// Underlying failure from the last register / unregister attempt. The UI
    /// formats it and includes the error description so the user knows why the
    /// switch snapped back; the next attempt clears it.
    private(set) var lastErrorDescription: String?
    private(set) var lastErrorDomain: String?
    private(set) var lastErrorCode: Int?

    init(service: LaunchAtLoginServicing = SMAppLaunchAtLoginService()) {
        self.service = service
        let manageable = service.canManage
        self.canManage = manageable
        self.status = manageable ? service.status : .notFound
    }

    var isEnabled: Bool { status == .enabled }
    var requiresApproval: Bool { status == .requiresApproval }

    /// Re-reads the system state. Called when the Settings row appears and
    /// whenever the app becomes active — the user may have flipped the item in
    /// System Settings while the app was in the background.
    func refresh() {
        let manageable = service.canManage
        canManage = manageable
        guard manageable else {
            status = .notFound
            return
        }
        status = service.status
    }

    /// Single entry for the toggle. Always refreshes from the system after
    /// the call so the switch never claims a state `register()` did not
    /// actually produce.
    func setEnabled(_ enabled: Bool) {
        lastErrorDescription = nil
        lastErrorDomain = nil
        lastErrorCode = nil
        guard canManage else { return }
        do {
            switch (enabled, status) {
            case (true, .enabled):
                break
            case (true, .requiresApproval):
                // Already registered; macOS will not re-enable it behind the
                // user's back. Send them to the only place that can approve it.
                service.openLoginItemsSettings()
            case (true, _):
                try service.register()
            case (false, .enabled), (false, .requiresApproval):
                try service.unregister()
            case (false, _):
                break
            }
        } catch {
            let nsError = error as NSError
            lastErrorDomain = nsError.domain
            lastErrorCode = nsError.code
            lastErrorDescription = error.localizedDescription
            NSLog(
                "ygbx-cli: launch-at-login update failed (enabled=%@, domain=%@, code=%ld): %@",
                enabled ? "true" : "false",
                nsError.domain,
                nsError.code,
                error.localizedDescription
            )
        }
        refresh()
    }

    func openLoginItemsSettings() {
        service.openLoginItemsSettings()
    }
}
