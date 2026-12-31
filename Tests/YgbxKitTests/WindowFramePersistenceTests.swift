import AppKit
import XCTest
@testable import YgbxKit

/// Launch placement fills the current main visible frame; live window
/// geometry is owned by AppKit and never written to state.json. The
/// state.json half lives in `PersistenceTests`.
@MainActor
final class WindowFramePersistenceTests: XCTestCase {
    private let main = NSRect(x: 0, y: 0, width: 1512, height: 950)
    private let external = NSRect(x: 1512, y: 0, width: 2560, height: 1415)
    private let minSize = NSSize(width: 600, height: 300)

    // MARK: - Launch placement

    func testLaunchFillsTheMainVisibleFrame() {
        let visible = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        XCTAssertEqual(
            WindowPlacement.launchFrame(minSize: minSize, screens: [visible]),
            visible
        )
    }

    func testLaunchAlwaysUsesTheFirstScreenRegardlessOfExternalDisplays() {
        XCTAssertEqual(
            WindowPlacement.launchFrame(minSize: minSize, screens: [main, external]),
            main
        )
    }

    func testAdditionalWindowsGetACascadeInset() {
        let stepped = WindowPlacement.launchFrame(minSize: minSize, screens: [main], inset: 72)
        XCTAssertEqual(stepped, main.insetBy(dx: 72, dy: 72))
    }

    func testLaunchWithoutScreensIsNil() {
        XCTAssertNil(WindowPlacement.launchFrame(minSize: minSize, screens: []))
    }

    func testLaunchRespectsMinimumSizeAndStaysInsideTheScreen() {
        let small = NSRect(x: 0, y: 0, width: 400, height: 200)
        let expanded = WindowPlacement.launchFrame(
            minSize: NSSize(width: 500, height: 300), screens: [small]
        )
        XCTAssertEqual(expanded, small)
    }

    func testCascadeInsetNeverEscapesTheScreen() {
        let stepped = WindowPlacement.launchFrame(
            minSize: minSize, screens: [main], inset: 400
        )
        XCTAssertEqual(stepped?.size.height, minSize.height)
        XCTAssertEqual(stepped?.width, main.width - 800)
        XCTAssertTrue(main.contains(try! XCTUnwrap(stepped)))
    }

    // MARK: - Live window geometry is not persisted

    func testResizeAndMoveDoNotArmStateSave() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        store.flushPersistence()
        XCTAssertNil(store.pendingSave)

        let clamped = NSRect(x: 56, y: 0, width: 1864, height: 1050)
        window.setFrame(clamped, display: false)
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        XCTAssertNil(store.pendingSave, "no window frame change may arm a state save")
    }

    func testScreenChangesAndLockCycleDoNotArmStateSave() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        store.flushPersistence()

        window.setFrame(NSRect(x: 56, y: 0, width: 1992, height: 1050), display: false)
        NotificationCenter.default.post(
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.screensDidWakeNotification, object: nil
        )
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("com.apple.screenIsLocked"), object: nil, deliverImmediately: true
        )
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, deliverImmediately: true
        )
        XCTAssertNil(store.pendingSave, "lock / wake notifications must not write state.json")
    }

    func testFullscreenExitDoesNotArmStateSave() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        store.flushPersistence()

        controller.windowDidExitFullScreen(
            Notification(name: NSWindow.didExitFullScreenNotification, object: window)
        )
        XCTAssertNil(store.pendingSave)
    }

    // MARK: - Constrain-pass preservation (lock screen / sleep-wake)

    func testPreservesFrameFullyInsideVisibleArea() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertTrue(
            YgbxMainWindow.shouldPreserveFrameDuringConstrain(frame, visibleFrames: [visible])
        )
    }

    func testPreservesFullFillFrameWhenVisibleFrameShrinksDuringLock() {
        // The lock-screen clamp case: the window fills the normal visible
        // frame (1992×1122) while the visible frame is transiently shorter.
        let shrunken = NSRect(x: 56, y: 0, width: 1992, height: 1050)
        let fullFill = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        XCTAssertTrue(
            YgbxMainWindow.shouldPreserveFrameDuringConstrain(fullFill, visibleFrames: [shrunken])
        )
    }

    func testPreservesFrameWhoseTitlebarOverlapsMenuBarBand() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 863)
        let frame = NSRect(x: 320, y: 263, width: 800, height: 637)
        XCTAssertTrue(
            YgbxMainWindow.shouldPreserveFrameDuringConstrain(frame, visibleFrames: [visible])
        )
    }

    func testDoesNotPreserveFrameStrandedOffScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: 3000, y: 2000, width: 800, height: 600)
        XCTAssertFalse(
            YgbxMainWindow.shouldPreserveFrameDuringConstrain(frame, visibleFrames: [visible])
        )
    }

    func testDoesNotPreserveBarelyPeekingFrame() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: -780, y: -580, width: 800, height: 600)
        XCTAssertFalse(
            YgbxMainWindow.shouldPreserveFrameDuringConstrain(frame, visibleFrames: [visible])
        )
    }

    func testDoesNotPreserveWhenNoScreensAvailable() {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        XCTAssertFalse(
            YgbxMainWindow.shouldPreserveFrameDuringConstrain(frame, visibleFrames: [])
        )
    }

    func testConstrainLeavesOnScreenFullFillFrameUntouched() throws {
        guard NSScreen.main != nil else { throw XCTSkip("no main screen in this environment") }
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window as? YgbxMainWindow)
        let proposed = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        let constrained = window.constrainFrameRect(proposed, to: NSScreen.main)
        XCTAssertEqual(constrained.origin.x, proposed.origin.x, accuracy: 0.5)
        XCTAssertEqual(constrained.origin.y, proposed.origin.y, accuracy: 0.5)
        XCTAssertEqual(constrained.size.width, proposed.size.width, accuracy: 1)
        XCTAssertEqual(constrained.size.height, proposed.size.height, accuracy: 1)
    }

    func testConstrainDelegatesForStrandedFrame() throws {
        guard let screen = NSScreen.main else { throw XCTSkip("no main screen in this environment") }
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window as? YgbxMainWindow)
        let stranded = NSRect(x: 100_000, y: 100_000, width: 800, height: 600)
        let constrained = window.constrainFrameRect(stranded, to: screen)
        XCTAssertNotEqual(constrained.origin.x, stranded.origin.x)
        XCTAssertNotEqual(constrained.origin.y, stranded.origin.y)
    }

    func testUserResizeStillRespectsMinimumWidth() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        let tooSmall = NSSize(width: 10, height: 400)
        let allowed = controller.windowWillResize(window, to: tooSmall)
        XCTAssertGreaterThanOrEqual(allowed.width, window.minSize.width)
        XCTAssertEqual(allowed.height, tooSmall.height)
    }
}
