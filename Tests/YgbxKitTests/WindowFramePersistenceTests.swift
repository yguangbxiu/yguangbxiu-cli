import AppKit
import XCTest
@testable import YgbxKit

/// Where a window opens against the current screens, and the window
/// controller's side of frame persistence. The state.json half lives in
/// `PersistenceTests`.
@MainActor
final class WindowFramePersistenceTests: XCTestCase {
    private let main = NSRect(x: 0, y: 0, width: 1512, height: 950)
    private let external = NSRect(x: 1512, y: 0, width: 2560, height: 1415)
    private let minSize = NSSize(width: 600, height: 300)

    // MARK: - Launch placement

    func testLaunchFillsVisibleFrameAfterManualResize() {
        let visible = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        let saved = NSRect(x: 100, y: 100, width: 1100, height: 720)
        XCTAssertEqual(
            WindowPlacement.launchFrame(saved: saved, minSize: minSize, screens: [visible]),
            visible
        )
    }

    func testLaunchFillsDisplayWithMostOverlap() {
        let saved = NSRect(x: 1400, y: 200, width: 1400, height: 900)
        XCTAssertEqual(
            WindowPlacement.launchFrame(saved: saved, minSize: minSize, screens: [main, external]),
            external
        )
    }

    func testLaunchOnAGoneDisplayFillsNearestScreen() {
        let saved = NSRect(x: 5000, y: 3000, width: 900, height: 600)
        XCTAssertEqual(
            WindowPlacement.launchFrame(saved: saved, minSize: minSize, screens: [main, external]),
            external
        )
    }

    func testLaunchWithoutSavedFrameFillsTheMainScreen() {
        // Fresh install / pre-frame state.json: no size to remember, so open
        // as a full workspace rather than a centered 1100×720 panel.
        XCTAssertEqual(
            WindowPlacement.launchFrame(saved: nil, minSize: minSize, screens: [main]),
            main
        )
    }

    func testLaunchWithGarbageFrameFillsMainAndNoScreenGivesNothing() {
        XCTAssertEqual(
            WindowPlacement.launchFrame(
                saved: NSRect(x: CGFloat.nan, y: 0, width: 800, height: 700),
                minSize: minSize,
                screens: [main]
            ),
            main
        )
        XCTAssertEqual(
            WindowPlacement.launchFrame(
                saved: NSRect(x: 0, y: 0, width: 0, height: 700),
                minSize: minSize,
                screens: [main]
            ),
            main
        )
        XCTAssertNil(WindowPlacement.launchFrame(saved: nil, minSize: minSize, screens: []))
    }

    func testOnlyTheFillFallbackStepsIn() {
        // A new window (`⌘⇧N`) fills the screen 24pt in, so it can't hide
        // behind the one already open.
        let stepped = WindowPlacement.launchFrame(
            saved: nil, minSize: minSize, screens: [main], inset: 24
        )
        XCTAssertEqual(stepped, main.insetBy(dx: 24, dy: 24))
        XCTAssertTrue(main.contains(try! XCTUnwrap(stepped)))

        // The step never escapes the screen, and clamps up to the layout
        // minimum only when it shrinks the window below it.
        let huge = try! XCTUnwrap(
            WindowPlacement.launchFrame(saved: nil, minSize: minSize, screens: [main], inset: 400)
        )
        XCTAssertEqual(huge.size.height, minSize.height)
        XCTAssertEqual(huge.width, main.width - 800)
        XCTAssertTrue(main.contains(huge))

        // Restored windows always fill their display.
        let saved = NSRect(x: 100, y: 100, width: 1200, height: 800)
        XCTAssertEqual(
            WindowPlacement.launchFrame(saved: saved, minSize: minSize, screens: [main], inset: 72),
            main
        )
    }

    // MARK: - Settling a screen-change burst

    func testClampedFullWindowReturnsToTheSettledVisibleFrame() {
        // A wake burst momentarily exposes a 1080-high display; AppKit clamps
        // the 1122-high window keeping its bottom edge anchored, so the top
        // edge drops 72pt ("window shifted down"). Once the burst settles the
        // original visible frame must be restored.
        let visible = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        let clamped = NSRect(x: 56, y: 0, width: 1992, height: 1050)
        XCTAssertTrue(WindowPlacement.fillsScreen(visible, among: [visible]))
        XCTAssertFalse(WindowPlacement.fillsScreen(clamped, among: [visible]))
        XCTAssertEqual(
            WindowPlacement.settledFrame(
                previous: visible,
                current: clamped,
                wasFilled: true,
                minSize: minSize,
                screens: [visible]
            ),
            visible
        )
    }

    func testSettledFilledWindowFollowsTheScreenItLandedOn() {
        let visible = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        let landed = NSRect(x: 1600, y: 100, width: 900, height: 700)
        XCTAssertEqual(
            WindowPlacement.settledFrame(
                previous: visible,
                current: landed,
                wasFilled: true,
                minSize: minSize,
                screens: [visible, external]
            ),
            external
        )
    }

    func testSettledUserSizedWindowComesBackUnchanged() {
        let visible = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        let custom = NSRect(x: 200, y: 120, width: 1000, height: 700)
        let clamped = NSRect(x: 200, y: 120, width: 1000, height: 600)
        XCTAssertEqual(
            WindowPlacement.settledFrame(
                previous: custom,
                current: clamped,
                wasFilled: false,
                minSize: minSize,
                screens: [visible]
            ),
            custom
        )
    }

    func testSettledUserFrameIsFittedWhenTheDisplayGotSmaller() {
        let small = NSRect(x: 0, y: 0, width: 800, height: 500)
        let custom = NSRect(x: 200, y: 120, width: 1000, height: 700)
        XCTAssertEqual(
            WindowPlacement.settledFrame(
                previous: custom,
                current: custom,
                wasFilled: false,
                minSize: minSize,
                screens: [small]
            ),
            NSRect(x: 0, y: 0, width: 800, height: 500)
        )
        // The layout minimum wins when the settled screen cannot fit it.
        XCTAssertEqual(
            WindowPlacement.settledFrame(
                previous: NSRect(x: 0, y: 0, width: 100, height: 100),
                current: NSRect(x: 0, y: 0, width: 100, height: 100),
                wasFilled: false,
                minSize: minSize,
                screens: [small]
            ),
            NSRect(x: 0, y: 0, width: 600, height: 300)
        )
    }

    func testSettledFrameWithoutScreensIsNil() {
        XCTAssertNil(
            WindowPlacement.settledFrame(
                previous: main,
                current: main,
                wasFilled: true,
                minSize: minSize,
                screens: []
            )
        )
    }

    // MARK: - The controller's persistable frame

    func testPersistableFrameFollowsTheWindowExceptWhileFullscreen() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        let normal = NSRect(x: 50, y: 60, width: 1300, height: 800)
        window.setFrame(normal, display: false)
        XCTAssertEqual(controller.persistableFrame?.rect, normal)

        // Synthetic fullscreen transition: AppKit resizes the window to the
        // screen between willEnter and didExit; the saved frame must not move,
        // and nothing is worth saving while it's pinned.
        store.flushPersistence()
        controller.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        window.setFrame(NSRect(x: 0, y: 0, width: 2560, height: 1440), display: false)
        XCTAssertEqual(controller.persistableFrame?.rect, normal)
        XCTAssertNil(store.pendingSave, "a resize while fullscreen must not arm a save")

        controller.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        XCTAssertNotNil(store.pendingSave, "leaving fullscreen saves once")
        let moved = normal.offsetBy(dx: 20, dy: 0)
        window.setFrame(moved, display: false)
        XCTAssertEqual(controller.persistableFrame?.rect, moved)
    }

    /// An enter that AppKit aborts sends `didFailToEnterFullScreen`, never
    /// `didExit` — the frame must unpin there or it stays frozen.
    func testFailedFullscreenEntryUnpinsTheFrame() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        let before = NSRect(x: 50, y: 60, width: 1300, height: 800)
        window.setFrame(before, display: false)
        store.flushPersistence()
        controller.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        controller.windowDidFailToEnterFullScreen(window)
        XCTAssertNotNil(store.pendingSave, "the failed attempt saves the frame the window still has")

        let after = before.offsetBy(dx: 0, dy: -30)
        window.setFrame(after, display: false)
        XCTAssertEqual(controller.persistableFrame?.rect, after, "moves after a failed enter must be tracked again")
    }

    func testTransientClampDuringScreenChangeStaysOutOfPersistableFrame() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        let normal = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        window.setFrame(normal, display: false)
        controller.recordIntendedFrame()
        store.flushPersistence()

        NotificationCenter.default.post(
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        // AppKit squeezes the window against a transiently shorter display
        // (bottom anchored, top edge drops) while the burst is in flight.
        window.setFrame(NSRect(x: 56, y: 0, width: 1992, height: 1050), display: false)
        XCTAssertEqual(
            controller.persistableFrame?.rect, normal,
            "a transient clamp must never be persisted as the window frame"
        )
        XCTAssertNil(store.pendingSave, "a transient clamp must not arm the save")
    }

    func testClampBeforeScreenParametersNotificationIsStillIgnored() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer {
            controller.close()
            store.terminate()
        }
        let window = try XCTUnwrap(controller.window)
        let normal = NSRect(x: 56, y: 0, width: 1992, height: 1122)
        window.setFrame(normal, display: false)
        controller.recordIntendedFrame()
        store.flushPersistence()

        // Display wake arrives before AppKit clamps the window and before
        // `didChangeScreenParameters` is posted: the wake signal alone must
        // mark the burst pending so the clamp cannot become intent/persisted.
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.screensDidWakeNotification, object: nil
        )
        window.setFrame(NSRect(x: 56, y: 0, width: 1992, height: 1050), display: false)
        XCTAssertEqual(controller.persistableFrame?.rect, normal)
        XCTAssertNil(store.pendingSave)
    }

    /// A frame change arms the store's debounced save; a torn-down store
    /// never re-arms (a late AppKit notification after a red-button close
    /// must not resurrect the slot `removeWindow` dropped).
    func testFrameChangesArmTheDebouncedSaveUnlessTornDown() throws {
        let store = makeTestStore()
        let controller = YgbxWindowController(windowId: UUID(), store: store)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        store.flushPersistence()
        XCTAssertNil(store.pendingSave)
        window.setFrame(NSRect(x: 10, y: 10, width: 1200, height: 800), display: false)
        XCTAssertNotNil(store.pendingSave, "a resize must arm the debounced state save")

        store.terminate()
        XCTAssertNil(store.pendingSave)
        store.scheduleSave()
        XCTAssertNil(store.pendingSave, "a torn-down store must never re-arm")
    }
}
