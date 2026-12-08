import SwiftUI
import XCTest

@testable import YgbxKit

/// `.flow-sweep > i` — the band a single task row carries.
///
/// Two regressions are pinned here, both reported from the running app:
///
///  1. **A row band has to exist at all.** The first port had none (only the
///     static wash), which is why the rows read as still.
///  2. **It has to be moving most of the time.** The second port copied the
///     prototype's single pass in the back half of the 3.6s folder cycle, so a
///     row sat perfectly still for 2.6s — "flowing too slowly to notice". Rows
///     now run two bands on their own 1.8s clock with overlapping travel, so at
///     every phase at least one band is crossing the row.
@MainActor
final class UnreadRowSweepTests: XCTestCase {
    private let width: CGFloat = 240

    private func bands(at phase: Double) -> [(x: CGFloat, width: CGFloat)] {
        let band = width * SidebarUnreadGuide.rowBandWidthRatio
        let second = (phase + 0.5).truncatingRemainder(dividingBy: 1)
        return [phase, second].map { p in
            (SidebarUnreadGuide.leadingEdge(
                progress: p,
                bandWidth: band,
                rowWidth: width,
                travelFraction: SidebarUnreadGuide.rowTravelFraction
            ), band)
        }
    }

    func testRowClockIsFasterThanTheFolders() {
        XCTAssertEqual(SidebarUnreadGuide.rowCycle, 1.5, accuracy: 0.0001)
        XCTAssertLessThan(SidebarUnreadGuide.rowCycle, SidebarUnreadGuide.cycle)
    }

    func testBandIsNarrowerThanTheHeads() {
        XCTAssertEqual(SidebarUnreadGuide.rowBandWidthRatio, 0.36, accuracy: 0.0001)
        XCTAssertLessThan(
            SidebarUnreadGuide.rowBandWidthRatio,
            SidebarUnreadGuide.bandWidthRatio,
            "a 27pt row must keep some dark row visible between bands"
        )
    }

    func testBandsStartFullyOffTheLeadingEdgeAndEndOffTheTrailingOne() {
        let band = width * SidebarUnreadGuide.rowBandWidthRatio
        let start = SidebarUnreadGuide.leadingEdge(
            progress: 0, bandWidth: band, rowWidth: width,
            travelFraction: SidebarUnreadGuide.rowTravelFraction
        )
        let end = SidebarUnreadGuide.leadingEdge(
            progress: SidebarUnreadGuide.rowTravelFraction, bandWidth: band, rowWidth: width,
            travelFraction: SidebarUnreadGuide.rowTravelFraction
        )
        XCTAssertEqual(start, -band, accuracy: 0.01)
        XCTAssertEqual(end, width, accuracy: 0.01)
    }

    func testBandMovesLeftToRightMonotonically() {
        var previous = -CGFloat.greatestFiniteMagnitude
        for step in 0...50 {
            let progress = Double(step) / 50 * SidebarUnreadGuide.rowTravelFraction
            let x = SidebarUnreadGuide.leadingEdge(
                progress: progress,
                bandWidth: width * SidebarUnreadGuide.rowBandWidthRatio,
                rowWidth: width,
                travelFraction: SidebarUnreadGuide.rowTravelFraction
            )
            XCTAssertGreaterThanOrEqual(x, previous)
            previous = x
        }
    }

    func testSomeBandIsAlwaysOnTheRow() {
        // The whole point of the faster clock: sample a full row cycle and
        // require every phase to have a band overlapping the row's width.
        for step in 0..<60 {
            let phase = Double(step) / 60
            let visible = bands(at: phase).contains { band in
                band.x < width && band.x + band.width > 0
            }
            XCTAssertTrue(visible, "dead row at phase \(phase) — no band on screen")
        }
    }

    func testTravelTakesAboutASecond() {
        // 0.56 of a 1.5s cycle — a crossing at the prototype's band speed rather
        // than a slow drift, which was the other half of "too slow".
        let seconds = SidebarUnreadGuide.rowTravelFraction * SidebarUnreadGuide.rowCycle
        XCTAssertEqual(seconds, 0.84, accuracy: 0.01)
    }

    func testRowBandGradientHasALighterCoreAndTwoTrails() {
        let stops = SidebarUnreadGuide.rowBandStops(tint: Theme.taskUnread, beam: Theme.taskUnreadBeam)
        XCTAssertEqual(stops.count, 7)
        XCTAssertEqual(stops.first?.location, 0)
        XCTAssertEqual(stops.last?.location, 1)
        XCTAssertEqual(stops[3].location, 0.50, accuracy: 0.001)
        XCTAssertEqual(stops[1].location, 0.22, accuracy: 0.001)
        XCTAssertEqual(stops[5].location, 0.78, accuracy: 0.001)
    }

    func testAttentionAndUnreadAreDifferentColours() {
        XCTAssertNotEqual(Theme.activityAttention, Theme.taskUnread)
        XCTAssertNotEqual(Theme.activityAttentionBeam, Theme.taskUnreadBeam)
    }

    func testPhaseIsDerivedFromTheWallClock() {
        // Two folders must sweep in lockstep, and a row's faster clock must not
        // borrow the folder's: same instant, different cycles, different phases.
        let date = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let head = SidebarUnreadGuide.phase(at: date)
        let row = SidebarUnreadGuide.phase(at: date, cycle: SidebarUnreadGuide.rowCycle)
        XCTAssertTrue((0..<1).contains(head))
        XCTAssertTrue((0..<1).contains(row))
        XCTAssertNotEqual(head, row, accuracy: 0.0001)
    }
}
