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
            plainRowFrames: [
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
            plainRowFrames: [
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
            plainRowFrames: [(id: UUID(), frame: frame(2, 100))],
            headBottom: 0
        )
        XCTAssertEqual(geometry.targets.first?.endX, SidebarUnreadWire.landingX)
    }

    func testCornerRadiusFollowsThePrototypeFormula() {
        // r = clamp(round(min(drop - 1, landingX - trunkX) * 0.42), 3, 14)
        let shortHop = UnreadWireGeometry(
            plainRowFrames: [(id: UUID(), frame: frame(26, 100))],
            headBottom: 0
        )
        // min(112.5, 11) * 0.42 = 4.62 → round 5
        XCTAssertEqual(shortHop.targets.first?.cornerRadius, 5)

        let deepRow = UnreadWireGeometry(
            plainRowFrames: [(id: UUID(), frame: frame(260, 400))],
            headBottom: 0
        )
        // The fixed 11pt gutter run caps the corner at 5 even for a far row.
        XCTAssertEqual(deepRow.targets.first?.cornerRadius, 5)

        let tinyRow = UnreadWireGeometry(
            plainRowFrames: [(id: UUID(), frame: frame(26, -5))],
            headBottom: 0
        )
        // min(7.5, 11) * 0.42 = 3.15 → round 3
        XCTAssertEqual(tinyRow.targets.first?.cornerRadius, SidebarUnreadWire.cornerRange.lowerBound)
    }

    func testPathLiftsOncePerBranchAndEndsOnTheLastRow() throws {
        let geometry = UnreadWireGeometry(
            plainRowFrames: [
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
            plainRowFrames: [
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
            plainRowFrames: [(id: UUID(), frame: frame(26, 100))],
            headBottom: 0
        )
        XCTAssertEqual(geometry.point(at: -3), geometry.point(at: 0))
        XCTAssertEqual(geometry.point(at: 9), geometry.point(at: 1))
    }

    func testLengthMatchesTheDrawnPolyline() {
        let geometry = UnreadWireGeometry(
            plainRowFrames: [(id: UUID(), frame: frame(26, 100))],
            headBottom: 0
        )
        // Straight drop of 113.5 - r, an arc of ~r, then 11pt across.
        XCTAssertGreaterThan(geometry.length, 100)
        XCTAssertEqual(geometry.distances.last ?? 0, geometry.length, accuracy: 0.001)
        // Distances are non-decreasing, which is what `point(at:)` walks.
        XCTAssertEqual(geometry.distances, geometry.distances.sorted())
    }

    func testEmptyInputDrawsNothing() {
        let geometry = UnreadWireGeometry(plainRowFrames: [], headBottom: 0)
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
        var merged: [UUID: WireRowFrame] = [
            id: WireRowFrame(id: id, frame: frame(26, 100), kind: .unread)
        ]
        UnreadRowFramePreference.reduce(
            value: &merged,
            nextValue: { [id: WireRowFrame(id: id, frame: frame(26, 200), kind: .running)] }
        )
        XCTAssertEqual(merged[id]?.frame.origin.y, 200)
        XCTAssertEqual(merged[id]?.kind, .running)
    }

    // MARK: - Wire targets (running joins unread / blocked)

    func testRunningRowAlwaysReportsEvenWhenSelected() {
        // A live terminal keeps its flowing wire even on the current row:
        // watching a run does not settle it the way reading a result does.
        XCTAssertTrue(SidebarUnreadWire.reportsWire(
            isRunning: true, hasUnread: false, isAttention: false, isSelected: false
        ))
        XCTAssertTrue(SidebarUnreadWire.reportsWire(
            isRunning: true, hasUnread: false, isAttention: false, isSelected: true
        ))
    }

    func testOnlyUnreadDropsOffTheSelectedRow() {
        // 未读 is the only state settled by looking. 待确认/待输入/失败 are not
        // answered by a click, so they keep flowing on the current row too.
        XCTAssertTrue(SidebarUnreadWire.reportsWire(
            isRunning: false, hasUnread: true, isAttention: false, isSelected: false
        ))
        XCTAssertFalse(SidebarUnreadWire.reportsWire(
            isRunning: false, hasUnread: true, isAttention: false, isSelected: true
        ))
        XCTAssertTrue(SidebarUnreadWire.reportsWire(
            isRunning: false, hasUnread: false, isAttention: true, isSelected: true
        ))
        XCTAssertEqual(
            StatusFlowKind.forRow(
                isRunning: false, isAttention: true, isInput: true, isSelected: true
            ), .input
        )
        XCTAssertEqual(
            StatusFlowKind.forRow(
                isRunning: false, isAttention: false, hasFailure: true, isSelected: true
            ), .failure
        )
    }

    func testIdleRowReportsNoWire() {
        XCTAssertFalse(SidebarUnreadWire.reportsWire(
            isRunning: false, hasUnread: false, isAttention: false, isSelected: false
        ))
    }

    func testRunningRowWithADebtWinsOverSelection() {
        // A row can be running and still owe an unread result; the live signal
        // keeps the wire regardless of where the selection sits.
        XCTAssertTrue(SidebarUnreadWire.reportsWire(
            isRunning: true, hasUnread: true, isAttention: false, isSelected: true
        ))
    }

    // MARK: - Folder signal precedence

    func testSignalPrecedenceMatchesTheFolderHeadBadge() {
        // blocked > unread > running, the same order the head's capsule uses.
        XCTAssertEqual(
            SidebarUnreadWire.Signal.dominant(attention: 1, unread: 3, running: 5), .attention
        )
        XCTAssertEqual(
            SidebarUnreadWire.Signal.dominant(attention: 0, unread: 1, running: 5), .unread
        )
        XCTAssertEqual(
            SidebarUnreadWire.Signal.dominant(attention: 0, unread: 0, running: 2), .running
        )
        XCTAssertNil(SidebarUnreadWire.Signal.dominant(attention: 0, unread: 0, running: 0))
    }

    // MARK: - Five-state flow language (prototype parity)

    func testFiveStatesHaveDistinctSpeeds() {
        // Each state owns a speed; approval/failure are the urgent pair,
        // unread/running the calm pair, input in between.
        let running = StatusFlowKind.running.dashSpeed
        let approval = StatusFlowKind.attention.dashSpeed
        let input = StatusFlowKind.input.dashSpeed
        let unread = StatusFlowKind.unread.dashSpeed
        let failure = StatusFlowKind.failure.dashSpeed
        XCTAssertGreaterThan(approval, input)
        XCTAssertGreaterThan(input, running)
        XCTAssertEqual(running, unread)
        XCTAssertGreaterThan(failure, unread)
        XCTAssertGreaterThan(SidebarUnreadWire.trunkSpeed, 0)
        XCTAssertLessThan(SidebarUnreadWire.trunkSpeed, running)
    }

    func testUrgentStatesStepWhileCalmStatesGlide() {
        XCTAssertEqual(StatusFlowKind.attention.stepCount, 4)
        XCTAssertEqual(StatusFlowKind.failure.stepCount, 5)
        XCTAssertNil(StatusFlowKind.running.stepCount)
        XCTAssertNil(StatusFlowKind.input.stepCount)
        XCTAssertNil(StatusFlowKind.unread.stepCount)
    }

    func testSteppedPhaseAdvancesInQuantisedJumps() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let kind = StatusFlowKind.attention
        let period = kind.dash.reduce(0, +)   // 16
        let quantum = period / CGFloat(kind.stepCount!)  // 4
        let phases = stride(from: 0.0, to: 0.5, by: 0.02).map {
            SidebarUnreadWire.dashPhase(at: start.addingTimeInterval($0), for: kind)
        }
        // Every observed phase is a whole multiple of the quantum, and never
        // positive — the light still travels folder → task, just in knocks.
        for phase in phases {
            XCTAssertLessThanOrEqual(phase, 0)
            XCTAssertEqual(phase, (phase / quantum).rounded() * quantum, accuracy: 0.0001)
        }
        // Over enough time the knock visits more than one quantum.
        XCTAssertGreaterThan(Set(phases).count, 1)
    }

    func testEveryDashPatternSumsToWholePeriodsOfThirtyTwo() {
        for kind in [StatusFlowKind.running, .attention, .input, .unread, .failure] {
            let period = kind.dash.reduce(0, +)
            // One -32 keyframe must cover a whole number of pattern periods,
            // otherwise the seam between loops shows a jump.
            XCTAssertEqual(32.truncatingRemainder(dividingBy: period), 0, "kind \(kind)")
        }
    }

    func testOnlyUnreadCarriesTheDeliveryBead() {
        XCTAssertTrue(StatusFlowKind.unread.showsSpark)
        for kind in [StatusFlowKind.running, .attention, .input, .failure] {
            XCTAssertFalse(kind.showsSpark, "kind \(kind)")
        }
    }

    func testGeometryKeepsEachBranchsKindAndANeutralTrunk() {
        let a = UUID(), b = UUID()
        let geometry = UnreadWireGeometry(
            rowFrames: [
                (id: a, frame: frame(26, 100), kind: .running),
                (id: b, frame: frame(26, 200), kind: .unread),
            ],
            headBottom: 0
        )
        XCTAssertEqual(geometry.targets.map(\.kind), [StatusFlowKind?.some(.running), .some(.unread)])
        XCTAssertEqual(geometry.branchPaths.count, 2)
        XCTAssertFalse(geometry.trunkPath.isEmpty)
        // The trunk stops at the last branch — no dangling tail below it.
        XCTAssertEqual(geometry.trunkPath.cgPath.boundingBox.maxY, 213.5, accuracy: 0.001)
    }

    // MARK: - v4: default wires, avatar-tile landing, row status

    func testIdleRowsStillGetAStaticBranchWithNoKind() {
        let id = UUID()
        let geometry = UnreadWireGeometry(
            wireFrames: [WireRowFrame(id: id, frame: frame(26, 100), kind: nil, tileLeft: 42)],
            headBottom: 0
        )
        XCTAssertEqual(geometry.targets.count, 1)
        XCTAssertNil(geometry.targets.first?.kind)
        XCTAssertEqual(geometry.branchPaths.count, 1)
        XCTAssertFalse(geometry.branchPaths[0].isEmpty)
    }

    func testBranchEndsOnTheAvatarTilesLeadingEdge() {
        let id = UUID()
        let geometry = UnreadWireGeometry(
            wireFrames: [WireRowFrame(id: id, frame: frame(26, 100), kind: .running, tileLeft: 42)],
            headBottom: 0
        )
        // Ends 1pt before the tile's leading edge, not at the row's edge.
        XCTAssertEqual(geometry.targets.first?.endX, 41)
        // Corner radius uses the horizontal run (41 - 11 = 30) * 0.30 = 9,
        // clamped to the tight 5...9 arc.
        XCTAssertEqual(geometry.targets.first?.cornerRadius, 9)
    }

    func testWireFramesWithoutTileFallBackToTheLandingX() {
        let id = UUID()
        let geometry = UnreadWireGeometry(
            wireFrames: [WireRowFrame(id: id, frame: frame(26, 100), kind: .running)],
            headBottom: 0
        )
        XCTAssertEqual(geometry.targets.first?.endX, SidebarUnreadWire.landingX)
    }

    func testRowStatusPrecedenceAndFlowKinds() {
        XCTAssertEqual(
            SidebarRowStatus(
                isAttention: true, attentionIsQuestion: true, hasFailure: true,
                isRunning: true, hasUnread: true, isDone: true
            ),
            .input
        )
        XCTAssertEqual(
            SidebarRowStatus(
                isAttention: true, attentionIsQuestion: false, hasFailure: false,
                isRunning: false, hasUnread: false, isDone: false
            ),
            .approval
        )
        XCTAssertEqual(
            SidebarRowStatus(
                isAttention: false, attentionIsQuestion: false, hasFailure: true,
                isRunning: true, hasUnread: false, isDone: false
            ),
            .failure
        )
        XCTAssertEqual(
            SidebarRowStatus(
                isAttention: false, attentionIsQuestion: false, hasFailure: false,
                isRunning: true, hasUnread: true, isDone: false
            ),
            .running
        )
        XCTAssertEqual(
            SidebarRowStatus(
                isAttention: false, attentionIsQuestion: false, hasFailure: false,
                isRunning: false, hasUnread: true, isDone: true
            ),
            .unread
        )
        XCTAssertEqual(
            SidebarRowStatus(
                isAttention: false, attentionIsQuestion: false, hasFailure: false,
                isRunning: false, hasUnread: false, isDone: true
            ),
            .done
        )
        XCTAssertEqual(
            SidebarRowStatus(
                isAttention: false, attentionIsQuestion: false, hasFailure: false,
                isRunning: false, hasUnread: false, isDone: false
            ),
            .idle
        )
        // Only stateful rows flow; done / idle keep a static structural branch.
        XCTAssertEqual(SidebarRowStatus.running.flowKind, .running)
        XCTAssertEqual(SidebarRowStatus.approval.flowKind, .attention)
        XCTAssertEqual(SidebarRowStatus.input.flowKind, .input)
        XCTAssertEqual(SidebarRowStatus.unread.flowKind, .unread)
        XCTAssertEqual(SidebarRowStatus.failure.flowKind, .failure)
        XCTAssertNil(SidebarRowStatus.done.flowKind)
        XCTAssertNil(SidebarRowStatus.idle.flowKind)
    }

    func testFolderChromePhasesWrapAndEnvelopeFadesAtTheEnds() {
        let cycle = FolderHeaderBackdrop.glintCycle
        XCTAssertEqual(FolderHeaderBackdrop.phase(Date(timeIntervalSinceReferenceDate: 0), cycle: cycle), 0, accuracy: 0.0001)
        XCTAssertEqual(
            FolderHeaderBackdrop.phase(Date(timeIntervalSinceReferenceDate: cycle / 2), cycle: cycle),
            0.5, accuracy: 0.0001
        )
        XCTAssertEqual(FolderHeaderBackdrop.glintEnvelope(0), 0, accuracy: 0.0001)
        XCTAssertEqual(FolderHeaderBackdrop.glintEnvelope(0.5), 1, accuracy: 0.0001)
        XCTAssertEqual(FolderHeaderBackdrop.glintEnvelope(1), 0, accuracy: 0.0001)
        XCTAssertEqual(SidebarFolderChrome.bodyEnvelope(0), 0, accuracy: 0.0001)
        XCTAssertEqual(SidebarFolderChrome.bodyEnvelope(0.5), 1, accuracy: 0.0001)
        XCTAssertEqual(SidebarFolderChrome.bodyEnvelope(1), 0, accuracy: 0.0001)
        // Whole-folder breaths are slower than the urgent state knock.
        XCTAssertGreaterThan(FolderHeaderBackdrop.sheenCycle, FolderHeaderBackdrop.glintCycle)
        XCTAssertGreaterThan(SidebarFolderChrome.bodyCycle, SidebarFolderChrome.borderCycle)
        XCTAssertEqual(SidebarFolderChrome.borderCycle, FolderHeaderBackdrop.sheenCycle)
    }
}
