import SwiftUI
import XCTest
@testable import YgbxKit

/// The wire's numbers are copied from the prototype's `commitWires` — these
/// tests exist so a later "cleanup" cannot quietly change the geometry the
/// design was approved with.
final class UnreadWireTests: XCTestCase {
    private func frame(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 120, _ h: CGFloat = 27) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    func testTargetsSortByYAndKeepEveryRow() {
        let geometry = UnreadWireGeometry(
            rowFrames: [
                (id: UUID(), frame: frame(26, 200)),
                (id: UUID(), frame: frame(26, 100)),
                (id: UUID(), frame: frame(26, 150)),
            ],
            headBottom: 0
        )
        XCTAssertEqual(geometry.targets.map(\.y), [113.5, 163.5, 213.5])
        XCTAssertEqual(geometry.targets.count, 3)
    }

    func testRowsInsideTheExitAreNotDestinations() {
        // `filter(it => it.y > 8)` — a row overlapping the head is part of the
        // exit, not a branch.
        let geometry = UnreadWireGeometry(
            rowFrames: [
                (id: UUID(), frame: frame(26, -3, 120, 22)),   // midY = 8, drop = 8
                (id: UUID(), frame: frame(26, 0, 120, 16)),    // midY = 8, drop = 8
            ],
            headBottom: 0
        )
        XCTAssertTrue(geometry.isEmpty)
        XCTAssertNil(geometry.targets.first)
    }

    func testEndXLandsInTheWellGutter() {
        // The branch stops at the task well's left edge, never at the row's
        // own leading edge — that is what keeps the dot clear of the icon.
        let geometry = UnreadWireGeometry(
            rowFrames: [(id: UUID(), frame: frame(2, 100))],
            headBottom: 0
        )
        XCTAssertEqual(geometry.targets.first?.endX, SidebarUnreadWire.landingX)
    }

    func testCornerRadiusFollowsThePrototypeFormula() {
        // r = clamp(round(min(drop - 1, landingX - trunkX) * 0.42), 3, 14)
        let shortHop = UnreadWireGeometry(
            rowFrames: [(id: UUID(), frame: frame(26, 100))],
            headBottom: 0
        )
        // min(112.5, 11) * 0.42 = 4.62 → round 5
        XCTAssertEqual(shortHop.targets.first?.cornerRadius, 5)

        let deepRow = UnreadWireGeometry(
            rowFrames: [(id: UUID(), frame: frame(260, 400))],
            headBottom: 0
        )
        // The fixed 11pt gutter run caps the corner at 5 even for a far row.
        XCTAssertEqual(deepRow.targets.first?.cornerRadius, 5)

        let tinyRow = UnreadWireGeometry(
            rowFrames: [(id: UUID(), frame: frame(26, -5))],
            headBottom: 0
        )
        // min(7.5, 11) * 0.42 = 3.15 → round 3
        XCTAssertEqual(tinyRow.targets.first?.cornerRadius, SidebarUnreadWire.cornerRange.lowerBound)
    }

    func testPathLiftsOncePerBranchAndEndsOnTheLastRow() throws {
        let geometry = UnreadWireGeometry(
            rowFrames: [
                (id: UUID(), frame: frame(26, 100)),
                (id: UUID(), frame: frame(26, 200)),
            ],
            headBottom: 0
        )
        var moveCount = 0
        var lastPoint = CGPoint.zero
        geometry.path.cgPath.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                moveCount += 1
                lastPoint = e.points[0]
            case .addLineToPoint, .addQuadCurveToPoint:
                lastPoint = e.points[e.type == .addQuadCurveToPoint ? 1 : 0]
            default:
                break
            }
        }
        // One subpath per branch: the trunk's start, then a pen-up per row.
        XCTAssertEqual(moveCount, 2)
        // The trunk never dangles past the final branch.
        XCTAssertEqual(lastPoint.x, SidebarUnreadWire.landingX, accuracy: 0.001)
        XCTAssertEqual(lastPoint.y, 213.5, accuracy: 0.001)
    }

    func testSparkStartsAtTheFolderExitAndEndsOnTheLastLanding() {
        let geometry = UnreadWireGeometry(
            rowFrames: [
                (id: UUID(), frame: frame(26, 100)),
                (id: UUID(), frame: frame(60, 300)),
            ],
            headBottom: 0
        )
        let start = geometry.point(at: 0)
        XCTAssertEqual(start.x, SidebarUnreadWire.trunkX, accuracy: 0.001)
        XCTAssertEqual(start.y, 0, accuracy: 0.001)

        let end = geometry.point(at: 1)
        XCTAssertEqual(end.x, SidebarUnreadWire.landingX, accuracy: 0.001)
        XCTAssertEqual(end.y, 313.5, accuracy: 0.001)

        // Halfway along must be inside the drawn extent, never the empty region
        // between the trunk and a row that starts further right.
        let middle = geometry.point(at: 0.5)
        XCTAssertGreaterThan(middle.y, 0)
        XCTAssertLessThanOrEqual(middle.x, SidebarUnreadWire.landingX + 0.001)
    }

    func testSparkFractionIsClamped() {
        let geometry = UnreadWireGeometry(
            rowFrames: [(id: UUID(), frame: frame(26, 100))],
            headBottom: 0
        )
        XCTAssertEqual(geometry.point(at: -3), geometry.point(at: 0))
        XCTAssertEqual(geometry.point(at: 9), geometry.point(at: 1))
    }

    func testLengthMatchesTheDrawnPolyline() {
        let geometry = UnreadWireGeometry(
            rowFrames: [(id: UUID(), frame: frame(26, 100))],
            headBottom: 0
        )
        // Straight drop of 113.5 - r, an arc of ~r, then 11pt across.
        XCTAssertGreaterThan(geometry.length, 100)
        XCTAssertEqual(geometry.distances.last ?? 0, geometry.length, accuracy: 0.001)
        // Distances are non-decreasing, which is what `point(at:)` walks.
        XCTAssertEqual(geometry.distances, geometry.distances.sorted())
    }

    func testEmptyInputDrawsNothing() {
        let geometry = UnreadWireGeometry(rowFrames: [], headBottom: 0)
        XCTAssertTrue(geometry.isEmpty)
        XCTAssertEqual(geometry.length, 0)
        XCTAssertTrue(geometry.samples.isEmpty)
    }

    func testDashPhaseRunsAtThePrototypeSpeedAndStaysNegative() {
        // 64px/s against a 32pt period: one period every 0.5s.
        let start = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(SidebarUnreadWire.dashPhase(at: start), 0, accuracy: 0.001)
        let half = SidebarUnreadWire.dashPhase(at: start.addingTimeInterval(0.5))
        XCTAssertEqual(half, 0, accuracy: 0.001)
        let quarter = SidebarUnreadWire.dashPhase(at: start.addingTimeInterval(0.125))
        XCTAssertEqual(quarter, -8, accuracy: 0.001)
        // Negative phase = dashes travel folder → task. Never positive.
        for step in 0..<40 {
            let phase = SidebarUnreadWire.dashPhase(at: start.addingTimeInterval(Double(step) * 0.07))
            XCTAssertLessThanOrEqual(phase, 0)
            XCTAssertGreaterThan(phase, -SidebarUnreadWire.dashPeriod)
        }
    }

    func testSparkProfileMatchesTheSmilKeyframes() {
        XCTAssertEqual(SidebarUnreadWire.sparkProgress(cycleFraction: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkProgress(cycleFraction: 0.21), 0.5, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkProgress(cycleFraction: 0.42), 1, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkProgress(cycleFraction: 0.9), 1, accuracy: 0.0001)

        XCTAssertEqual(SidebarUnreadWire.sparkOpacity(cycleFraction: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkOpacity(cycleFraction: 0.03), 1, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkOpacity(cycleFraction: 0.2), 1, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkOpacity(cycleFraction: 0.41), 0.5, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkOpacity(cycleFraction: 0.44), 0, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.sparkOpacity(cycleFraction: 0.7), 0, accuracy: 0.0001)
    }

    func testPreferenceReduceKeepsTheNewestFramePerRow() {
        let id = UUID()
        var merged: [UUID: CGRect] = [id: frame(26, 100)]
        UnreadRowFramePreference.reduce(
            value: &merged,
            nextValue: { [id: frame(26, 200)] }
        )
        XCTAssertEqual(merged[id]?.origin.y, 200)
    }
}
