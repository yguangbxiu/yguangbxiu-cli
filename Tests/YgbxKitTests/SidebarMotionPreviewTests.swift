import AppKit
import SwiftUI
import XCTest
@testable import YgbxKit

@MainActor
final class SidebarMotionPreviewTests: XCTestCase {
    private struct Sample: View {
        @Bindable var model: YgbxSettingsModel
        let defaults: UserDefaults

        var body: some View {
            ScrollView {
                SidebarMotionSettings(particle: $model.particleStyle, scan: $model.scanStyle, speed: $model.flowSpeed)
                    .defaultAppStorage(defaults)
            }
        }
    }

    func testPreviewRespondsToSelectionWithoutAnActiveTask() throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let model = YgbxSettingsModel()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 280),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Sample(model: model, defaults: defaults))
        window.contentView = host
        window.orderFrontRegardless()

        func layers(_ view: NSView) -> [CALayer] {
            (view.layer?.sublayers ?? []) + view.subviews.flatMap(layers)
        }
        func waitForPreview(particle: Bool, scan: Bool) -> Bool {
            let deadline = Date(timeIntervalSinceNow: 2)
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                let current = layers(host)
                let tree = current.compactMap { $0 as? SidebarCircuitTreeLayer }.first
                let row = current.compactMap { $0 as? SidebarCircuitRowFXLayer }.first
                if let tree, (tree.runningAnimationCount > 0) == particle,
                   ((row?.runningAnimationCount ?? 0) > 0) == scan { return true }
            } while Date() < deadline
            return false
        }
        XCTAssertTrue(waitForPreview(particle: true, scan: true))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.24))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/private/tmp/ygbx-preview-styles.png"))
        model.scanStyle = .off
        XCTAssertTrue(waitForPreview(particle: true, scan: false))
        model.particleStyle = .off
        model.scanStyle = .grid
        XCTAssertTrue(waitForPreview(particle: false, scan: true))
        model.particleStyle = .prompt
        XCTAssertTrue(waitForPreview(particle: true, scan: true))
        model.scanStyle = .ripple
        XCTAssertTrue(waitForPreview(particle: true, scan: true))
        model.flowSpeed = .slow
        XCTAssertTrue(waitForPreview(particle: true, scan: true), "speed tier change re-tempoed the preview without stopping it")
        defaults.set(true, forKey: "sidebar.circuitStaticMotion")
        XCTAssertTrue(waitForPreview(particle: false, scan: false))
    }
}
