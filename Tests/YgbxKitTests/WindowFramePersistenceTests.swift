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
