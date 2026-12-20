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
        // v5 trunk: 32pt period over 0.72s → one full period per 0.72s.
        let start = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(SidebarUnreadWire.dashPhase(at: start), 0, accuracy: 0.001)
        let lap = SidebarUnreadWire.dashPhase(at: start.addingTimeInterval(0.72))
        XCTAssertEqual(lap, 0, accuracy: 0.001)
        let quarter = SidebarUnreadWire.dashPhase(at: start.addingTimeInterval(0.18))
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
        // v5 cadence (越急越快): failure 0.13s > approval 0.18s > input
        // 0.26s > unread 0.30s > running 0.34s > trunk 0.72s.
        let running = StatusFlowKind.running.dashSpeed
        let approval = StatusFlowKind.attention.dashSpeed
        let input = StatusFlowKind.input.dashSpeed
        let unread = StatusFlowKind.unread.dashSpeed
        let failure = StatusFlowKind.failure.dashSpeed
        XCTAssertGreaterThan(failure, approval)
        XCTAssertGreaterThan(approval, input)
        XCTAssertGreaterThan(input, unread)
        XCTAssertGreaterThan(unread, running)
        XCTAssertGreaterThan(SidebarUnreadWire.trunkSpeed, 0)
        XCTAssertLessThan(SidebarUnreadWire.trunkSpeed, running)
        XCTAssertEqual(unread, 32 / 0.30, accuracy: 0.001)
        XCTAssertEqual(running, 32 / 0.34, accuracy: 0.001)
        XCTAssertEqual(approval, 32 / 0.18, accuracy: 0.001)
        XCTAssertEqual(failure, 32 / 0.13, accuracy: 0.001)
        XCTAssertEqual(SidebarUnreadWire.trunkSpeed, 32 / 0.72, accuracy: 0.001)
        XCTAssertEqual(SidebarUnreadWire.sparkCycle, 2.1, accuracy: 0.001)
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
        XCTAssertEqual(SidebarRowStatus.done.flowKind, .done)
        XCTAssertNil(SidebarRowStatus.idle.flowKind)
    }

    // MARK: - v5 folder scan / border flow / particles

    func testV5ScanTimingAndBandTravel() {
        XCTAssertEqual(SidebarFlowMotion.scanCycle, 3.6, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.scanPhaseOffset, 0.5, accuracy: 0.0001)
        // Prototype `head-scan-x`: 0% → 72% travel, 72% → 100% parked.
        XCTAssertEqual(SidebarFlowMotion.scanTravelFraction, 0.72, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.folderGlyphHalfCycle, 1.7, accuracy: 0.0001)

        let zero = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(SidebarFlowMotion.phase(zero, cycle: 3.6), 0, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.phase(zero.addingTimeInterval(1.8), cycle: 3.6), 0.5, accuracy: 0.0001)
        // Second band is offset by half a lap (-1.8s delay).
        XCTAssertEqual(
            SidebarFlowMotion.shifted(0.25, by: SidebarFlowMotion.scanPhaseOffset),
            0.75, accuracy: 0.0001
        )

        let bandWidth: CGFloat = 48
        // Left→right sweep finishes at 72% of the lap and parks off the right
        // edge for the remaining 28%.
        XCTAssertEqual(SidebarFlowMotion.scanBandX(bandWidth: bandWidth, phase: 0), -bandWidth, accuracy: 0.001)
        XCTAssertEqual(SidebarFlowMotion.scanTravel(0.25), 0.25 / 0.72, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.scanTravel(0.72), 1.0, accuracy: 0.0001)
        XCTAssertEqual(SidebarFlowMotion.scanTravel(0.95), 1.0, accuracy: 0.0001)
        let atPark = SidebarFlowMotion.scanBandX(bandWidth: bandWidth, phase: 0.72)
        let nearEnd = SidebarFlowMotion.scanBandX(bandWidth: bandWidth, phase: 0.9999)
        XCTAssertEqual(atPark, SidebarFlowMotion.scanEndTranslation * bandWidth, accuracy: 0.05)
        XCTAssertEqual(nearEnd, atPark, accuracy: 0.001)
        // Monotonic travel: a later phase is always further right.
        var previous = SidebarFlowMotion.scanBandX(bandWidth: bandWidth, phase: 0)
        for step in 1..<100 {
            let x = SidebarFlowMotion.scanBandX(bandWidth: bandWidth, phase: Double(step) / 100)
            XCTAssertGreaterThanOrEqual(x, previous)
            previous = x
        }
        // Two half-cycle-offset bands guarantee a band is visibly crossing at
        // every phase — no blank gap.
        let containerWidth = bandWidth / SidebarFlowMotion.scanBandWidthFraction
        for step in 0..<100 {
            let p = Double(step) / 100
            let x1 = SidebarFlowMotion.scanBandX(bandWidth: bandWidth, phase: p)
            let x2 = SidebarFlowMotion.scanBandX(
                bandWidth: bandWidth,
                phase: SidebarFlowMotion.shifted(p, by: SidebarFlowMotion.scanPhaseOffset)
            )
            let visible = { (x: CGFloat) in
                x < containerWidth - containerWidth * 0.01 && x + bandWidth > containerWidth * 0.01
            }
            XCTAssertTrue(
                visible(x1) || visible(x2),
                "no band visible at phase \(p): x1=\(x1) x2=\(x2)"
            )
        }
    }

    func testBorderFlowDashIs16PercentOfPerimeter() {
        let perimeter = SidebarFlowMotion.borderPerimeter(width: 280, height: 300)
        XCTAssertGreaterThan(perimeter, 900)
        let dash = SidebarFlowMotion.borderDash(perimeter: perimeter)
        XCTAssertEqual(dash.count, 2)
        XCTAssertEqual(dash[0] / perimeter, 0.16, accuracy: 0.0001)
        XCTAssertEqual(dash[0] + dash[1], perimeter, accuracy: 0.001)
    }

    func testWireFlowLapKeepsPrototypeStrideAndCadence() {
        // A branch-flow lap is 32 units for every state; the stepped kinds
        // (attention/failure) keep their full 0.18s / 0.13s lap instead of
        // running two half-length laps at double the knock frequency.
        XCTAssertEqual(SidebarUnreadWire.flowLapDuration(for: .running), 0.34, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.flowLapDuration(for: .attention), 0.18, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.flowLapDuration(for: .input), 0.26, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.flowLapDuration(for: .unread), 0.30, accuracy: 0.0001)
        XCTAssertEqual(SidebarUnreadWire.flowLapDuration(for: .failure), 0.13, accuracy: 0.0001)
        // Each pattern divides the 32-unit lap, so a loop has no seam.
        for kind in [StatusFlowKind.running, .attention, .input, .unread, .failure, .done] {
            let period = kind.dash.reduce(0, +)
            XCTAssertEqual(32.truncatingRemainder(dividingBy: period), 0, "kind \(kind)")
        }
    }

    func testParticleStylesMatchPerfTable() {
        // Perf mode: v5 counts reduced by one per state (min 1).
        let running = SidebarUnreadWire.particleStyle(for: .running)
        XCTAssertEqual(running.count, 2)
        XCTAssertEqual(running.radius, 1.3)
        XCTAssertEqual(running.shape, .circle)
        XCTAssertEqual(running.cycle, 1.05)
        XCTAssertFalse(running.stepped)

        let unread = SidebarUnreadWire.particleStyle(for: .unread)
        XCTAssertEqual(unread.count, 1)
        XCTAssertEqual(unread.radius, 1.8)
        XCTAssertEqual(unread.shape, .circle)
        XCTAssertEqual(unread.cycle, 0.9)

        let input = SidebarUnreadWire.particleStyle(for: .input)
        XCTAssertEqual(input.count, 1)
        XCTAssertEqual(input.radius, 1.5)
        XCTAssertEqual(input.shape, .circle)
        XCTAssertEqual(input.cycle, 0.78)

        let approval = SidebarUnreadWire.particleStyle(for: .attention)
        XCTAssertEqual(approval.count, 1)
        XCTAssertEqual(approval.shape, .square)
        XCTAssertEqual(approval.cycle, 0.6)
        XCTAssertTrue(approval.stepped)

        let failure = SidebarUnreadWire.particleStyle(for: .failure)
        XCTAssertEqual(failure.count, 2)
        XCTAssertEqual(failure.shape, .diamond)
        XCTAssertEqual(failure.cycle, 0.42)
        XCTAssertTrue(failure.stepped)

        // Every state has its own silhouette/rhythm, not just a colour swap.
        XCTAssertEqual(Set([running.cycle, unread.cycle, input.cycle, approval.cycle, failure.cycle]).count, 5)
    }

    func testParticleDiscreteAndFadeSchedules() {
        let approval = SidebarUnreadWire.particleStyle(for: .attention)
        // Square "knock": jumps to 0, 0.5, 1 at 0 / 0.5 / 1 of the cycle.
        XCTAssertEqual(approval.progress(at: 0.0), 0, accuracy: 0.0001)
        XCTAssertEqual(approval.progress(at: 0.49), 0, accuracy: 0.0001)
        XCTAssertEqual(approval.progress(at: 0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(approval.progress(at: 0.99), 0.5, accuracy: 0.0001)
        // Double-peak fade `0;1;0.15;1;0`.
        XCTAssertEqual(approval.opacity(at: 0.0), 0, accuracy: 0.0001)
        XCTAssertEqual(approval.opacity(at: 0.2), 1, accuracy: 0.0001)
        XCTAssertEqual(approval.opacity(at: 0.5), 0.15, accuracy: 0.0001)
        XCTAssertEqual(approval.opacity(at: 0.7), 1, accuracy: 0.0001)
        XCTAssertEqual(approval.opacity(at: 1.0), 0, accuracy: 0.0001)

        let failure = SidebarUnreadWire.particleStyle(for: .failure)
        // Diamonds jump in five steps across the 0.42s cycle.
        XCTAssertEqual(failure.progress(at: 0.0), 0, accuracy: 0.0001)
        XCTAssertEqual(failure.progress(at: 0.25), 0.2, accuracy: 0.0001)
        XCTAssertEqual(failure.progress(at: 0.5), 0.4, accuracy: 0.0001)
        XCTAssertEqual(failure.progress(at: 0.99), 0.8, accuracy: 0.0001)
        // Triple flash `0;1;0;1;0;1;0`.
        XCTAssertEqual(failure.opacity(at: 0.15), 1, accuracy: 0.0001)
        XCTAssertEqual(failure.opacity(at: 0.3), 0, accuracy: 0.0001)
        XCTAssertEqual(failure.opacity(at: 0.5), 1, accuracy: 0.0001)
        XCTAssertEqual(failure.opacity(at: 0.8), 1, accuracy: 0.0001)

        let input = SidebarUnreadWire.particleStyle(for: .input)
        XCTAssertEqual(input.progress(at: 0.3), 0.3, accuracy: 0.0001)
        XCTAssertEqual(input.opacity(at: 0.25), 0.7, accuracy: 0.0001)
        XCTAssertEqual(input.opacity(at: 0.5), 1, accuracy: 0.0001)
    }

    func testGeometryCarriesParticleAndSparkRails() {
        let a = UUID(), b = UUID()
        let geometry = UnreadWireGeometry(
            wireFrames: [
                WireRowFrame(id: a, frame: frame(26, 100), kind: .running, tileLeft: 42),
                WireRowFrame(id: b, frame: frame(26, 200), kind: .unread, tileLeft: 42),
            ],
            headBottom: 0
        )
        XCTAssertEqual(geometry.branchPolylines.count, 2)
        // Branch starts at the trunk's corner start and ends at the tile edge.
        let start = geometry.branchPoint(branchIndex: 0, at: 0)
        XCTAssertEqual(start.x, SidebarUnreadWire.trunkX, accuracy: 0.001)
        XCTAssertEqual(start.y, 113.5 - 9, accuracy: 0.001)
        let end = geometry.branchPoint(branchIndex: 0, at: 1)
        XCTAssertEqual(end.x, 41, accuracy: 0.001)
        XCTAssertEqual(end.y, 113.5, accuracy: 0.001)
        // Running has no delivery ride; unread rides trunk → branch end.
        XCTAssertNil(geometry.ridePolylines[0])
        let ride = geometry.ridePoint(branchIndex: 1, at: 0)
        XCTAssertEqual(ride.x, SidebarUnreadWire.trunkX, accuracy: 0.001)
        XCTAssertEqual(ride.y, 0, accuracy: 0.001)
        let rideEnd = geometry.ridePoint(branchIndex: 1, at: 1)
        XCTAssertEqual(rideEnd.x, 41, accuracy: 0.001)
        XCTAssertEqual(rideEnd.y, 213.5, accuracy: 0.001)
    }

    // MARK: - Trunk extent follows the last live row

    func testTrunkActiveSegmentStopsAtLastLiveRowAndIdleTailStays() {
        let a = UUID(), b = UUID(), c = UUID()
        let geometry = UnreadWireGeometry(
            wireFrames: [
                WireRowFrame(id: a, frame: frame(26, 100), kind: .running, tileLeft: 42),
                WireRowFrame(id: b, frame: frame(26, 160), kind: nil, tileLeft: 42),
                WireRowFrame(id: c, frame: frame(26, 220), kind: nil, tileLeft: 42),
            ],
            headBottom: 50
        )
        XCTAssertEqual(geometry.targets.count, 3)
        XCTAssertEqual(geometry.activeTrunkEndY ?? -1, 113.5, accuracy: 0.001)
        // Active segment: header → last live row.
        XCTAssertEqual(geometry.activeTrunkPath.boundingRect.minY, 50, accuracy: 0.001)
        XCTAssertEqual(geometry.activeTrunkPath.boundingRect.maxY, 113.5, accuracy: 0.001)
        // Faint tail: last live row → last visible row (still drawn).
        XCTAssertEqual(geometry.idleTrunkPath.boundingRect.minY, 113.5, accuracy: 0.001)
        XCTAssertEqual(geometry.idleTrunkPath.boundingRect.maxY, 233.5, accuracy: 0.001)
        // The legacy whole trunk is unchanged.
        XCTAssertEqual(geometry.trunkPath.boundingRect.minY, 50, accuracy: 0.001)
        XCTAssertEqual(geometry.trunkPath.boundingRect.maxY, 233.5, accuracy: 0.001)
    }

    func testTrunkBridgesIdleRowsUpToTheLastLiveRow() {
        let a = UUID(), b = UUID(), c = UUID()
        let geometry = UnreadWireGeometry(
            wireFrames: [
                WireRowFrame(id: a, frame: frame(26, 100), kind: .running, tileLeft: 42),
                WireRowFrame(id: b, frame: frame(26, 160), kind: nil, tileLeft: 42),
                WireRowFrame(id: c, frame: frame(26, 220), kind: .unread, tileLeft: 42),
            ],
            headBottom: 50
        )
        XCTAssertEqual(geometry.activeTrunkEndY ?? -1, 233.5, accuracy: 0.001)
        XCTAssertEqual(geometry.activeTrunkPath.boundingRect.maxY, 233.5, accuracy: 0.001)
        XCTAssertTrue(geometry.idleTrunkPath.isEmpty)
    }

    func testAllIdleFolderKeepsOnlyFaintRail() {
        let a = UUID(), b = UUID()
        let geometry = UnreadWireGeometry(
            wireFrames: [
                WireRowFrame(id: a, frame: frame(26, 100), kind: nil, tileLeft: 42),
                WireRowFrame(id: b, frame: frame(26, 160), kind: nil, tileLeft: 42),
            ],
            headBottom: 50
        )
        XCTAssertNil(geometry.activeTrunkEndY)
        XCTAssertTrue(geometry.activeTrunkPath.isEmpty)
        XCTAssertEqual(geometry.idleTrunkPath.boundingRect.minY, 50, accuracy: 0.001)
        XCTAssertEqual(geometry.idleTrunkPath.boundingRect.maxY, 173.5, accuracy: 0.001)
    }
}
