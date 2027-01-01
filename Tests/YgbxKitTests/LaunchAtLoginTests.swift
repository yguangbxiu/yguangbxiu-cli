import XCTest
import ServiceManagement
@testable import YgbxKit

@MainActor
private final class FakeLaunchAtLoginService: LaunchAtLoginServicing {
    var canManage = true
    var status: LaunchAtLoginStatus = .notRegistered
    var statusAfterRegister: LaunchAtLoginStatus = .enabled
    var statusAfterUnregister: LaunchAtLoginStatus = .notRegistered
    var registerError: Error?
    var unregisterError: Error?
    var registerCallCount = 0
    var unregisterCallCount = 0
    var openSettingsCallCount = 0

    func register() throws {
        registerCallCount += 1
        if let registerError { throw registerError }
        status = statusAfterRegister
    }

    func unregister() throws {
        unregisterCallCount += 1
        if let unregisterError { throw unregisterError }
        status = statusAfterUnregister
    }

    func openLoginItemsSettings() {
        openSettingsCallCount += 1
    }
}

@MainActor
final class LaunchAtLoginTests: XCTestCase {
    func testSMAppServiceStatusMapping() {
        XCTAssertEqual(LaunchAtLoginStatus(.enabled), .enabled)
        XCTAssertEqual(LaunchAtLoginStatus(.notRegistered), .notRegistered)
        XCTAssertEqual(LaunchAtLoginStatus(.requiresApproval), .requiresApproval)
        XCTAssertEqual(LaunchAtLoginStatus(.notFound), .notFound)
    }

    func testControllerMirrorsSystemStatusOnInit() {
        for (systemStatus, expectedEnabled, expectedApproval) in [
            (LaunchAtLoginStatus.enabled, true, false),
            (.notRegistered, false, false),
            (.requiresApproval, false, true),
            (.notFound, false, false),
        ] {
            let service = FakeLaunchAtLoginService()
            service.status = systemStatus
            let controller = LaunchAtLoginController(service: service)
            XCTAssertEqual(controller.status, systemStatus)
            XCTAssertEqual(controller.isEnabled, expectedEnabled)
            XCTAssertEqual(controller.requiresApproval, expectedApproval)
            XCTAssertNil(controller.lastErrorDescription)
        }
    }

    func testEnablingRegistersAndRefreshesToEnabled() {
        let service = FakeLaunchAtLoginService()
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(true)

        XCTAssertEqual(service.registerCallCount, 1)
        XCTAssertEqual(service.unregisterCallCount, 0)
        XCTAssertEqual(controller.status, .enabled)
        XCTAssertTrue(controller.isEnabled)
    }

    func testEnablingThatLandsInRequiresApprovalIsReported() {
        let service = FakeLaunchAtLoginService()
        service.statusAfterRegister = .requiresApproval
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(true)

        XCTAssertEqual(service.registerCallCount, 1)
        XCTAssertEqual(controller.status, .requiresApproval)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertTrue(controller.requiresApproval)
        XCTAssertNil(controller.lastErrorDescription)
    }

    func testEnablingWhileRequiresApprovalOpensLoginItemsInsteadOfRegistering() {
        let service = FakeLaunchAtLoginService()
        service.status = .requiresApproval
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(true)

        XCTAssertEqual(service.registerCallCount, 0)
        XCTAssertEqual(service.openSettingsCallCount, 1)
        XCTAssertEqual(controller.status, .requiresApproval)
    }

    func testRegisterFailureKeepsStateAndRecordsErrorContext() {
        let service = FakeLaunchAtLoginService()
        service.registerError = NSError(
            domain: "SMAppServiceErrorDomain",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"]
        )
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(true)

        XCTAssertEqual(controller.status, .notRegistered)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertEqual(controller.lastErrorDescription, "Operation not permitted")
        XCTAssertEqual(controller.lastErrorDomain, "SMAppServiceErrorDomain")
        XCTAssertEqual(controller.lastErrorCode, 1)

        // The next attempt clears the stale error before retrying.
        service.registerError = nil
        controller.setEnabled(true)
        XCTAssertNil(controller.lastErrorDescription)
        XCTAssertNil(controller.lastErrorDomain)
        XCTAssertNil(controller.lastErrorCode)
        XCTAssertEqual(controller.status, .enabled)
    }

    func testDisablingUnregistersFromEnabledAndRequiresApproval() {
        for initial in [LaunchAtLoginStatus.enabled, .requiresApproval] {
            let service = FakeLaunchAtLoginService()
            service.status = initial
            let controller = LaunchAtLoginController(service: service)

            controller.setEnabled(false)

            XCTAssertEqual(service.unregisterCallCount, 1)
            XCTAssertEqual(service.registerCallCount, 0)
            XCTAssertEqual(controller.status, .notRegistered)
            XCTAssertFalse(controller.isEnabled)
        }
    }

    func testDisablingWhenNotRegisteredDoesNothing() {
        let service = FakeLaunchAtLoginService()
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(false)

        XCTAssertEqual(service.unregisterCallCount, 0)
        XCTAssertEqual(service.registerCallCount, 0)
        XCTAssertEqual(controller.status, .notRegistered)
    }

    func testUnregisterFailureKeepsStateAndRecordsError() {
        let service = FakeLaunchAtLoginService()
        service.status = .enabled
        service.unregisterError = NSError(
            domain: "SMAppServiceErrorDomain",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Unable to unregister"]
        )
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(false)

        XCTAssertEqual(controller.status, .enabled)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertEqual(controller.lastErrorDescription, "Unable to unregister")
        XCTAssertEqual(controller.lastErrorDomain, "SMAppServiceErrorDomain")
        XCTAssertEqual(controller.lastErrorCode, 2)
    }

    func testRefreshPicksUpExternalSystemSettingsChange() {
        let service = FakeLaunchAtLoginService()
        service.status = .enabled
        let controller = LaunchAtLoginController(service: service)
        XCTAssertTrue(controller.isEnabled)

        // User flipped the item off in System Settings → Login Items.
        service.status = .requiresApproval
        controller.refresh()
        XCTAssertEqual(controller.status, .requiresApproval)
        XCTAssertTrue(controller.requiresApproval)
    }

    func testUnbundledProcessCannotManageLoginItem() {
        let service = FakeLaunchAtLoginService()
        service.canManage = false
        service.status = .enabled
        let controller = LaunchAtLoginController(service: service)

        XCTAssertFalse(controller.canManage)
        XCTAssertEqual(controller.status, .notFound)
        XCTAssertFalse(controller.isEnabled)

        controller.setEnabled(true)
        XCTAssertEqual(service.registerCallCount, 0)
        XCTAssertEqual(service.openSettingsCallCount, 0)

        // A later refresh that finds a bundle identity picks the real status up.
        service.canManage = true
        controller.refresh()
        XCTAssertTrue(controller.canManage)
        XCTAssertEqual(controller.status, .enabled)
    }
}
