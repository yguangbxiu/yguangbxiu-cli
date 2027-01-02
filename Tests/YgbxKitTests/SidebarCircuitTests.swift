import XCTest
import CoreGraphics
import AppKit
import QuartzCore
@testable import YgbxKit

@MainActor
final class SidebarCircuitTests: XCTestCase {

    // MARK: - Status → profile mapping (stationary vs non-stationary)

    func testProfileMappingRules() {
        func profile(
            attention: Bool = false, question: Bool = false, failure: Bool = false,
            unread: Bool = false, running: Bool = false, serving: Bool = false, done: Bool = false
        ) -> CircuitProfile? {
            SidebarCircuitModel.profile(
                isAttention: attention, isQuestion: question, hasFailure: failure,
                hasUnread: unread, isRunning: running, isServing: serving, isDone: done
            )
        }
        XCTAssertEqual(profile(attention: true), .approval)
        XCTAssertEqual(profile(attention: true, question: true), .question)
        XCTAssertEqual(profile(failure: true, unread: true), .fail)
        XCTAssertNil(profile(failure: true, unread: false), "read failure is stationary: no branch, no motes, no wash")
        XCTAssertEqual(profile(running: true), .running)
        XCTAssertEqual(profile(serving: true), .running, "常驻运行 flows like running (hard product rule)")
        XCTAssertEqual(profile(unread: true, done: true), .unread)
        XCTAssertNil(profile(done: true), "read done is stationary")
        XCTAssertNil(profile())
        XCTAssertEqual(profile(attention: true, failure: true, unread: true, running: true), .approval, "attention outranks everything")
        XCTAssertEqual(profile(failure: true, unread: true, running: true), .fail, "unread failure outranks running tint")
    }

    func testPresentationTiersAndTones() {
        XCTAssertEqual(CircuitProfile.approval.tier, 0)
        XCTAssertEqual(CircuitProfile.question.tier, 0)
        XCTAssertEqual(CircuitProfile.fail.tier, 1)
        XCTAssertEqual(CircuitProfile.unread.tier, 2)
        XCTAssertEqual(CircuitProfile.running.tier, 3)
        XCTAssertEqual(SidebarCircuitModel.tier(for: nil), 4)

        let approval = CircuitRowPresentation.resolve(
            isFailure: false, isDone: false, isServing: false, hasUnread: false,
            profile: .approval, isFocus: true
        )
        XCTAssertEqual(approval.accentBarWidth, 3)
        XCTAssertTrue(approval.isFocus)
        XCTAssertEqual(approval.markSymbol, "approval")

        let readFail = CircuitRowPresentation.resolve(
            isFailure: true, isDone: false, isServing: false, hasUnread: false,
            profile: nil, isFocus: false
        )
        XCTAssertEqual(readFail.accentBarWidth, 0)
        XCTAssertFalse(readFail.isFocus)
        XCTAssertEqual(readFail.markSymbol, "fail")
    }

    // MARK: - Focus ladder & folder header badge

    func testFocusLadderAndAutoAdvance() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let order = [a, b, c, d]
        var profiles: [UUID: CircuitProfile?] = [
            a: .unread, b: .running, c: .question, d: .approval,
        ]
        // Focus ignores running and picks approval first.
        XCTAssertEqual(SidebarCircuitModel.focusID(among: order, profiles: profiles, stableOrder: order), d)
        // Resolve approval -> question takes over automatically.
        profiles[d] = .running
        XCTAssertEqual(SidebarCircuitModel.focusID(among: order, profiles: profiles, stableOrder: order), c)
        // Resolve question -> unread wins over running.
        profiles[c] = nil
        XCTAssertEqual(SidebarCircuitModel.focusID(among: order, profiles: profiles, stableOrder: order), a)
        // Only running left -> no focus (running never seeks attention).
        profiles[a] = nil
        XCTAssertNil(SidebarCircuitModel.focusID(among: order, profiles: profiles, stableOrder: order))
    }

    func testHeaderSummaryDominance() {
        let all = SidebarCircuitModel.headerSummary(approval: 0, question: 0, unreadFail: 0, unreadDone: 0, running: 0)
        XCTAssertNil(all, "stationary folder: no badge, plain folder icon, no header wash")

        let s1 = SidebarCircuitModel.headerSummary(approval: 1, question: 2, unreadFail: 3, unreadDone: 4, running: 5)
        XCTAssertEqual(s1?.badgeText, "! 3")
        XCTAssertEqual(s1?.tone, .amber)
        XCTAssertEqual(s1?.isSolidAmber, true)
        XCTAssertEqual(s1?.profile, .approval)

        let s2 = SidebarCircuitModel.headerSummary(approval: 0, question: 2, unreadFail: 3, unreadDone: 4, running: 5)
        XCTAssertEqual(s2?.badgeText, "? 2")
        XCTAssertEqual(s2?.tone, .violet)
        XCTAssertEqual(s2?.isSolidAmber, false)

        let s3 = SidebarCircuitModel.headerSummary(approval: 0, question: 0, unreadFail: 3, unreadDone: 4, running: 5)
        XCTAssertEqual(s3?.badgeText, "× 3")
        XCTAssertEqual(s3?.tone, .red)

        let s4 = SidebarCircuitModel.headerSummary(approval: 0, question: 0, unreadFail: 0, unreadDone: 4, running: 5)
        XCTAssertEqual(s4?.badgeText, "● 4")
        XCTAssertEqual(s4?.tone, .mint)

        let s5 = SidebarCircuitModel.headerSummary(approval: 0, question: 0, unreadFail: 0, unreadDone: 0, running: 5)
        XCTAssertTrue(s5?.badgeText.contains("5") == true)
        XCTAssertEqual(s5?.tone, .cyan)
        XCTAssertEqual(s5?.profile, .running)
    }

    // MARK: - Geometry: rounded corner Q fillet, arc length, constant speed within a flight

    func testCircuitWirePathRoundedCornersAndNoActiveNoWire() {
        XCTAssertNil(SidebarCircuitModel.circuitWirePath(yStart: 0, trunkX: 18, activeBranches: [], radius: 9))

        let path = SidebarCircuitModel.circuitWirePath(
            yStart: 0, trunkX: 18,
            activeBranches: [(iconY: 60, iconX: 43), (iconY: 160, iconX: 43)],
            radius: 9
        )
        XCTAssertNotNil(path)

        var quadCount = 0
        var moveCount = 0
        var minX: CGFloat = .infinity
        var maxX: CGFloat = -.infinity
        path!.applyWithBlock { elementPtr in
            let element = elementPtr.pointee
            if element.type == .addQuadCurveToPoint { quadCount += 1 }
            if element.type == .moveToPoint { moveCount += 1 }
            if element.type == .moveToPoint || element.type == .addLineToPoint {
                minX = min(minX, element.points[0].x)
                maxX = max(maxX, element.points[0].x)
            }
        }
        XCTAssertEqual(quadCount, 2, "each active branch rounds its corner via a quadratic fillet")
        XCTAssertEqual(moveCount, 3, "one trunk + one subpath per active branch")
        XCTAssertEqual(minX, 18, accuracy: 0.001, "trunk sits centered inside the card's wire gutter at x = 18")
        XCTAssertEqual(maxX, 43, accuracy: 0.001, "branches end at the 24pt mark center x = 43")
    }

    func testMoteSpeedConstantAndEndpointExact() {
        let corner = SidebarCircuitModel.cornerTable(radius: 9)
        let Lv = 120.0, Lh = 16.0
        let L = Lv + corner.totalArc + Lh
        let Tfly = SidebarCircuitModel.flightDurationMs(length: L)
        let P = 9000.0
        let fFly = (Tfly / 1000) / (P / 1000)

        let samples = SidebarCircuitModel.flightSamples(
            yStart: 0, iconY: Lv + 9, iconX: 18 + 9 + CGFloat(Lh), trunkX: 18,
            radius: 9, flyFraction: fFly, corner: corner
        )
        XCTAssertEqual(samples.first?.offset ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(samples.last?.offset ?? -1, 1, accuracy: 1e-9)
        for pair in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThan(pair.1.offset, pair.0.offset, "keyTimes must strictly increase")
        }
        let endPos = SidebarCircuitModel.pointOnFlight(atOffset: fFly, samples: samples)
        XCTAssertEqual(endPos.x, 43, accuracy: 0.001)
        XCTAssertEqual(endPos.y, CGFloat(Lv + 9), accuracy: 0.001, "mote ends at exact icon center (midY)")

        // Travel speed along the full flight must match the planned duration.
        var travelled: CGFloat = 0
        var prev = samples[0]
        for s in samples.dropFirst() {
            // measure using dense sampling on local interpolation of arc-length segments
            _ = prev
            prev = s
        }
        var lastPt = SidebarCircuitModel.pointOnFlight(atOffset: 0, samples: samples)
        let steps = 2000
        for k in 1...steps {
            let pt = SidebarCircuitModel.pointOnFlight(atOffset: Double(k) / Double(steps) * fFly, samples: samples)
            travelled += hypot(pt.x - lastPt.x, pt.y - lastPt.y)
            lastPt = pt
        }
        let speed = Double(travelled) / (Tfly / 1000)
        XCTAssertEqual(speed, L / (Tfly / 1000), accuracy: 0.5)
    }

    // MARK: - 2026-12-24 redesign: tokens, row surface & card geometry

    private func resolvedRGBA(_ color: NSColor, light: Bool) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        let appearance = NSAppearance(named: light ? .aqua : .darkAqua)!
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return (resolved.redComponent, resolved.greenComponent, resolved.blueComponent, resolved.alphaComponent)
    }

    func testRedesignGeometryConstants() {
        XCTAssertEqual(SidebarCircuitModel.tasksInsetLeading, 5)
        XCTAssertEqual(SidebarCircuitModel.tasksInsetTrailing, 6)
        XCTAssertEqual(SidebarCircuitModel.tasksInsetTop, 5)
        XCTAssertEqual(SidebarCircuitModel.tasksInsetBottom, 9)
        XCTAssertEqual(SidebarCircuitModel.rowLeadingPad, 26)
        XCTAssertEqual(SidebarCircuitModel.markSize, 24)
        XCTAssertEqual(SidebarCircuitModel.glyphSize, 20)
        XCTAssertEqual(SidebarCircuitModel.trunkXInRowSpace, 18)
        XCTAssertEqual(SidebarCircuitModel.iconXInRowSpace, 43)
        // Card left edge x=5, mark left edge x=31, trunk centered in [5, 31] at 18.
        XCTAssertEqual(SidebarCircuitModel.trunkXInRowSpace - SidebarCircuitModel.tasksInsetLeading, 13)
        XCTAssertEqual((SidebarCircuitModel.tasksInsetLeading + SidebarCircuitModel.rowLeadingPad)
                        - SidebarCircuitModel.trunkXInRowSpace, 13)
        XCTAssertEqual(SidebarCircuitModel.iconXInRowSpace - SidebarCircuitModel.trunkXInRowSpace, 25)
        // Rounded corner R=9 + horizontal branch Lh=16.
        XCTAssertEqual(SidebarCircuitModel.iconXInRowSpace - (SidebarCircuitModel.trunkXInRowSpace + 9), 16)
        XCTAssertEqual(SidebarCircuitModel.computeScheduleBundle(yStart: 0, rows: []).radius, 9)
    }

    func testRedesignPaletteTokensAndShadowLayers() {
        // These are the legacy circuit palette's fixed tokens; pin the model
        // to an ordinary theme so an eye-care theme selected in settings.json
        // cannot change what this test asserts.
        let model = YgbxSettingsModel.shared
        let savedAppearance = model.appearanceMode
        let savedSystemDark = model.systemAppearanceIsDark
        let savedLight = model.lightTerminalThemeSelection
        let savedDark = model.darkTerminalThemeSelection
        defer {
            model.appearanceMode = savedAppearance
            model.systemAppearanceIsDark = savedSystemDark
            model.lightTerminalThemeSelection = savedLight
            model.darkTerminalThemeSelection = savedDark
            _ = Theme.resolved
        }
        model.appearanceMode = .light
        model.lightTerminalThemeSelection = YgbxTerminalTheme.defaultLightStoredValue
        model.darkTerminalThemeSelection = YgbxTerminalTheme.defaultDarkStoredValue

        func hex(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UInt32 {
            UInt32(round(r * 255)) << 16 | UInt32(round(g * 255)) << 8 | UInt32(round(b * 255))
        }
        // 2027-01-02 侧栏样式优化：调色板统一到全局令牌（panel / raised / accent tint）。
        let darkPairs: [(NSColor, UInt32)] = [
            (CircuitPalette.projBg, 0x11151E), (CircuitPalette.projHead, 0x171B26),
            (CircuitPalette.groupBg, 0x171B26), (CircuitPalette.taskBg, 0x171B26),
            (CircuitPalette.taskSel, 0x2B2B44),
        ]
        let lightPairs: [(NSColor, UInt32)] = [
            (CircuitPalette.projBg, 0xFFFFFF), (CircuitPalette.projHead, 0xF1F3F8),
            (CircuitPalette.groupBg, 0xF1F3F8), (CircuitPalette.taskBg, 0xF1F3F8),
            (CircuitPalette.taskSel, 0xE4E3F5),
        ]
        for (color, expected) in darkPairs {
            let c = resolvedRGBA(color, light: false)
            XCTAssertEqual(hex(c.0, c.1, c.2), expected)
        }
        for (color, expected) in lightPairs {
            let c = resolvedRGBA(color, light: true)
            XCTAssertEqual(hex(c.0, c.1, c.2), expected)
        }
        XCTAssertEqual(resolvedRGBA(CircuitPalette.projHl, light: false).3, 0.05, accuracy: 0.001)
        XCTAssertEqual(resolvedRGBA(CircuitPalette.projHl, light: true).3, 0.03, accuracy: 0.001)
        // 线色改为不透明令牌（line-soft）；普通主题下托盘与任务卡不再投影。
        XCTAssertEqual(resolvedRGBA(CircuitPalette.projLine, light: false).3, 1.0, accuracy: 0.001)
        XCTAssertEqual(resolvedRGBA(CircuitPalette.headLine, light: false).3, 1.0, accuracy: 0.001)
        XCTAssertEqual(resolvedRGBA(CircuitPalette.headLine, light: true).3, 1.0, accuracy: 0.001)
        XCTAssertEqual(resolvedRGBA(CircuitPalette.taskLine, light: false).3, 0.05, accuracy: 0.001)
        XCTAssertEqual(resolvedRGBA(CircuitPalette.taskLine, light: true).3, 0.08, accuracy: 0.001)
        XCTAssertEqual(CircuitPalette.projShadow.count, 0)
        XCTAssertEqual(CircuitPalette.taskShadow.count, 0)
        XCTAssertEqual(CircuitPalette.taskShadowSel.count, 0)
    }

    func testRowSurfaceTintRatiosAndHoverSelected() {
        XCTAssertEqual(CircuitPalette.tintFraction(for: .approval, isFocus: false), 0.12)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .approval, isFocus: true), 0.15)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .approval, isFocus: false, isSelected: true), 0.17)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .question, isFocus: false), 0.09)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .question, isFocus: false, isSelected: true), 0.13)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .fail, isFocus: false), 0.11)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .fail, isFocus: false, isSelected: true), 0.15)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .unread, isFocus: false), 0.07)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .unread, isFocus: false, isSelected: true), 0.11)
        XCTAssertEqual(CircuitPalette.tintFraction(for: .running, isFocus: false), 0)
        XCTAssertEqual(CircuitPalette.tintFraction(for: nil, isFocus: false), 0)

        let appearance = NSAppearance(named: .darkAqua)!
        func rgba(_ c: NSColor) -> (CGFloat, CGFloat, CGFloat, CGFloat) { resolvedRGBA(c, light: false) }
        func assertMatches(_ actual: NSColor, _ expected: NSColor, accuracy: CGFloat = 0.002) {
            let a = rgba(actual), e = rgba(expected)
            XCTAssertEqual(a.0, e.0, accuracy: accuracy)
            XCTAssertEqual(a.1, e.1, accuracy: accuracy)
            XCTAssertEqual(a.2, e.2, accuracy: accuracy)
        }
        appearance.performAsCurrentDrawingAppearance {
            assertMatches(CircuitPalette.rowSurface(profile: nil, isFocus: false, isSelected: false, isHovered: false),
                          CircuitPalette.taskBg)
            assertMatches(CircuitPalette.rowSurface(profile: nil, isFocus: false, isSelected: true, isHovered: false),
                          CircuitPalette.taskSel)
            assertMatches(CircuitPalette.rowSurface(profile: .running, isFocus: false, isSelected: true, isHovered: false),
                          CircuitPalette.taskSel)
            assertMatches(CircuitPalette.rowSurface(profile: .approval, isFocus: false, isSelected: false, isHovered: false),
                          CircuitPalette.mix(CircuitPalette.amber, into: CircuitPalette.taskBg, fraction: 0.12))
            assertMatches(CircuitPalette.rowSurface(profile: .approval, isFocus: false, isSelected: true, isHovered: false),
                          CircuitPalette.mix(CircuitPalette.amber, into: CircuitPalette.taskBg, fraction: 0.17))
            assertMatches(CircuitPalette.rowSurface(profile: nil, isFocus: false, isSelected: false, isHovered: true),
                          CircuitPalette.mix(CircuitPalette.text, into: CircuitPalette.taskBg, fraction: 0.045))
        }
    }

    // MARK: - Shared trunk beat grid (continuous multi-mote flow)

    func testScheduleFillsSharedTrunkGridWithContinuousFlow() {
        let u1 = UUID(), u2 = UUID(), u3 = UUID(), u4 = UUID()
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0,
            rows: [
                (u1, .approval, CGRect(x: 28, y: 20, width: 240, height: 50), 20),
                (u2, .unread, CGRect(x: 28, y: 80, width: 240, height: 50), 20),
                (u3, .running, CGRect(x: 28, y: 140, width: 240, height: 50), 20),
                (u4, nil, CGRect(x: 28, y: 200, width: 240, height: 50), 20), // stationary -> excluded
            ]
        )
        let schedule = bundle.schedule
        XCTAssertEqual(schedule.plans.count, 3, "stationary tasks are absent from schedule")
        XCTAssertNil(schedule.plans[u4])
        let scale = CircuitFlowSpeed.standard.durationScale
        XCTAssertEqual(schedule.beatMs, SidebarCircuitModel.spinBeatMs * scale,
                       "the running-arc spin keeps its own 1.45s beat, scaled with the flow speed")

        let P = schedule.periodMs
        let beat = schedule.trunkBeatMs
        XCTAssertGreaterThanOrEqual(beat, SidebarCircuitModel.minTrunkBeatMs * scale - 1e-9,
                                    "the grid never strobes tighter than the 300ms trunk beat")
        let N = Int((P / beat).rounded())
        XCTAssertEqual(P, Double(N) * beat, accuracy: 1e-6, "the cycle divides exactly into grid slots")

        var totalK = 0
        var claimedSlots = Set<Int>()
        for id in [u1, u2, u3] {
            let plan = schedule.plans[id]!
            XCTAssertEqual(plan.periodMs, P, accuracy: 1e-9, "every task interleaves on the one shared cycle")
            XCTAssertEqual(plan.startMs.count, plan.K)
            XCTAssertGreaterThanOrEqual(plan.K, 2, "every active task pools at least 2 motes")
            for start in plan.startMs {
                let slot = Int((start / beat).rounded())
                XCTAssertEqual(start, Double(slot) * beat, accuracy: 1e-6, "departures land on the trunk grid")
                XCTAssertTrue(claimedSlots.insert(slot).inserted, "a slot handed out twice would strobe the trunk")
            }
            // Arrivals are the departures shifted by the flight time, wrapped into the cycle.
            let expected = plan.startMs.map { ($0 + plan.TflyMs).truncatingRemainder(dividingBy: P) }.sorted()
            XCTAssertEqual(plan.arrLocals.count, expected.count)
            for (a, b) in zip(plan.arrLocals, expected) { XCTAssertEqual(a, b, accuracy: 1e-6) }
            // Wash window follows the prototype clamp on the task's own arrival cadence.
            let expectedWash = max(900 * scale, min(1500 * scale, plan.minArrGapMs * 0.95))
            XCTAssertEqual(plan.twWashMs, expectedWash, accuracy: 1e-6)
            // Row reactions (wash/ripple/halo/beat/edge) fire on a paced subset of arrivals:
            // every paced arrival is a real mote arrival, spaced ≥ the reaction cadence so
            // overlapping rings/bands never pile up on a dense single-task stream.
            XCTAssertFalse(plan.reactionArrLocals.isEmpty)
            XCTAssertLessThanOrEqual(plan.reactionCount, plan.K)
            for a in plan.reactionArrLocals {
                XCTAssertTrue(plan.arrLocals.contains { abs($0 - a) < 1e-6 }, "reactions stay locked to real arrivals")
            }
            XCTAssertGreaterThanOrEqual(plan.reactionMinGapMs, SidebarCircuitModel.reactionCadenceMs * scale - 1e-6)
            totalK += plan.K
        }
        // Continuity: every grid slot belongs to exactly one task, so the trunk always carries a
        // photon — the flow is a stream, never a one-shot pulse followed by an idle gap.
        XCTAssertEqual(totalK, N, "quota sums to the slot count: no empty grid slots")
        XCTAssertEqual(claimedSlots, Set(0..<N), "the departure grid is fully covered")
        // Constant rail speed keeps the spatial gap below the mote size at the reference beat.
        XCTAssertLessThanOrEqual(beat * SidebarCircuitModel.railSpeedPtPerSec / scale / 1000, 18,
                                 "photons stay close enough on the trunk to read as continuous flow")

        // Urgency weights the quota: approval claims at least as many motes as unread/running.
        XCTAssertGreaterThanOrEqual(schedule.plans[u1]!.K, schedule.plans[u2]!.K)
        XCTAssertGreaterThanOrEqual(schedule.plans[u1]!.K, schedule.plans[u3]!.K)
    }

    func testFlowSpeedTiersScaleTheWholeTimeline() {
        let id = UUID()
        let rows: [(id: UUID, profile: CircuitProfile?, rect: CGRect, iconXRel: CGFloat)] =
            [(id, .running, CGRect(x: 28, y: 140, width: 236, height: 50), 20)]
        let fs = SidebarCircuitModel.computeScheduleBundle(rows: rows, speed: .fast).schedule
        let schedule = SidebarCircuitModel.computeScheduleBundle(rows: rows, speed: .standard).schedule
        let ws = SidebarCircuitModel.computeScheduleBundle(rows: rows, speed: .slow).schedule
        let fp = fs.plans[id]!
        let sp = schedule.plans[id]!
        let wp = ws.plans[id]!

        let ratio = CircuitFlowSpeed.standard.durationScale / CircuitFlowSpeed.fast.durationScale
        XCTAssertEqual(sp.TflyMs, fp.TflyMs * ratio, accuracy: 1e-6)
        XCTAssertEqual(sp.periodMs, fp.periodMs * ratio, accuracy: 1e-6)
        XCTAssertEqual(schedule.periodMs, fs.periodMs * ratio, accuracy: 1e-6)
        XCTAssertEqual(schedule.trunkBeatMs, fs.trunkBeatMs * ratio, accuracy: 1e-6)
        XCTAssertGreaterThan(wp.periodMs, sp.periodMs, "slow drifts below standard")
        XCTAssertGreaterThan(sp.periodMs, fp.periodMs, "standard is slower than fast")
        XCTAssertEqual(schedule.beatMs, SidebarCircuitModel.spinBeatMs * CircuitFlowSpeed.standard.durationScale, accuracy: 1e-9)
        XCTAssertEqual(sp.K, fp.K, "speed changes tempo, never the grid partition")
        XCTAssertEqual(sp.arrLocals.count, fp.arrLocals.count)
        // Tier-invariant spatial continuity: beat/flight ratio (=> photon spacing) never changes.
        XCTAssertEqual(sp.startMs.count, fp.startMs.count)
        for (a, b) in zip(sp.startMs, fp.startMs) {
            XCTAssertEqual(a / sp.TflyMs, b / fp.TflyMs, accuracy: 1e-6,
                           "photons keep the same spacing at every tempo")
        }
    }

    func testFlowSpeedConfigValueParsing() {
        XCTAssertEqual(CircuitFlowSpeed(configValue: "slow"), .slow)
        XCTAssertEqual(CircuitFlowSpeed(configValue: " FAST "), .fast)
        XCTAssertEqual(CircuitFlowSpeed(configValue: "turbo"), .standard)
        XCTAssertEqual(CircuitFlowSpeed(configValue: nil), .standard)
    }

    // MARK: - 1:1 mote-to-wash phase lock & aligned beginTime

    func testAlignedBeginTimeCongruence() {
        let now: CFTimeInterval = 12_345.678
        let cases: [(Double, Double)] = [
            (0, 3.6), (0.4, 3.6), (3.4, 3.6), (17.77, 2.4), (2.4, 2.4), (0.1, 12.8),
        ]
        for (residue, period) in cases {
            let b = CircuitTiming.alignedBeginTime(residue: residue, period: period, now: now)
            XCTAssertLessThanOrEqual(b, now + 1e-9)
            XCTAssertGreaterThan(b, now - period - 1e-9)
            // `b` differs from `residue` by an integer multiple of `period`.
            let k = (residue - b) / period
            XCTAssertEqual(k, k.rounded(), accuracy: 1e-9)
        }
    }

    func testMoteArrivalMatchesWashPeakOnIconAcrossCycles() {
        // Simulate the exact residue & beginTime math used by TreeLayer (motes) and RowFXLayer (bands).
        let id = UUID()
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0, rows: [(id, .approval, CGRect(x: 28, y: 140, width: 236, height: 50), 20)]
        )
        let plan = bundle.schedule.plans[id]!
        let Psec = plan.periodMs / 1000
        let TflySec = plan.TflyMs / 1000
        let twWashSec = plan.twWashMs / 1000
        let rowW: CGFloat = 236
        let bandW: CGFloat = 210
        let xIconRel: CGFloat = 20
        let fHit = Double(xIconRel + bandW / 2) / Double(rowW + bandW)
        let fWashEnd = twWashSec / Psec
        let localNow: CFTimeInterval = 50_123.4567

        for a in plan.reactionArrLocals {
            let arrSec = a / 1000
            // Every reaction arrival is a real mote arrival: a departure exists with (start + Tfly) ≡ a (mod P).
            let hasMote = plan.startMs.contains { start in
                let arrival = (start / 1000 + TflySec).truncatingRemainder(dividingBy: Psec)
                let diff = abs(arrival - arrSec)
                return min(diff, Psec - diff) < 1e-6
            }
            XCTAssertTrue(hasMote, "wash reactions stay locked to an arriving mote")
            let washBegin = CircuitTiming.alignedBeginTime(
                residue: CircuitTiming.phaseOrigin + arrSec - fHit * twWashSec,
                period: Psec, now: localNow
            )
            let arrivalBegin = CircuitTiming.alignedBeginTime(
                residue: CircuitTiming.phaseOrigin + arrSec,
                period: Psec, now: localNow
            )

            // Check across 5 cycles: at each paced arrival instant, wash peak center == icon center.
            for cycle in 0..<5 {
                let arrivalWallTime = arrivalBegin + Double(cycle) * Psec
                let washLocal = (arrivalWallTime - washBegin).truncatingRemainder(dividingBy: Psec)
                let u = washLocal / Psec
                let tx: Double
                if u <= fWashEnd {
                    tx = -Double(bandW) + (u / fWashEnd) * Double(rowW + bandW)
                } else {
                    tx = Double(rowW)
                }
                // Band layer bounds origin.x = 0 (position.x = bandW/2), so peak center = position.x + tx.
                let peakCenterX = Double(bandW) / 2 + tx
                XCTAssertEqual(peakCenterX, Double(xIconRel), accuracy: 1e-7)
            }
        }
    }

    // MARK: - Pulse multi-keyframe integrity

    func testPulseSamplesMonotonicKeyTimes() {
        let kf = CircuitTiming.pulseSamples(arrLocalsSec: [0.02, 1.1, 2.0], periodSec: 3.6, pulseDurSec: 1.2, peakAlpha: 0.78, peakScale: 1.74)
        XCTAssertEqual(kf.first?.keyTime, 0)
        XCTAssertEqual(kf.last?.keyTime, 1)
        for pair in zip(kf, kf.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.1.keyTime, pair.0.keyTime - 1e-12)
        }
        // Every peak alpha lands at its arrival offset `a / period`.
        for a in [0.02, 1.1, 2.0] {
            let hitOffset = a / 3.6
            XCTAssertTrue(kf.contains { abs($0.keyTime - hitOffset) < 1e-9 && abs($0.opacity - 0.78) < 1e-9 })
        }
        // The expanding ring ends at the profiles' scale ceiling.
        XCTAssertTrue(kf.contains { abs($0.scale - 1.74) < 1e-9 })
    }

    // MARK: - Status-mark motion (arrival beat, halo tiers, flow spin)

    func testProfileMarkMotionTiersStepDownWithUrgency() {
        XCTAssertGreaterThan(CircuitProfile.approval.markHaloPeakAlpha, CircuitProfile.question.markHaloPeakAlpha)
        XCTAssertGreaterThan(CircuitProfile.question.markHaloPeakAlpha, CircuitProfile.fail.markHaloPeakAlpha)
        XCTAssertGreaterThan(CircuitProfile.fail.markHaloPeakAlpha, CircuitProfile.unread.markHaloPeakAlpha)
        XCTAssertGreaterThan(CircuitProfile.unread.markHaloPeakAlpha, CircuitProfile.running.markHaloPeakAlpha)
        XCTAssertGreaterThanOrEqual(CircuitProfile.approval.markHaloPeakScale, CircuitProfile.question.markHaloPeakScale)
        XCTAssertGreaterThanOrEqual(CircuitProfile.question.markHaloPeakScale, CircuitProfile.fail.markHaloPeakScale)
        XCTAssertGreaterThan(CircuitProfile.fail.markHaloPeakScale, CircuitProfile.unread.markHaloPeakScale)
        XCTAssertGreaterThan(CircuitProfile.unread.markHaloPeakScale, CircuitProfile.running.markHaloPeakScale)
        XCTAssertGreaterThanOrEqual(CircuitProfile.approval.markBeatScale, CircuitProfile.question.markBeatScale)
        XCTAssertGreaterThanOrEqual(CircuitProfile.question.markBeatScale, CircuitProfile.running.markBeatScale)
        XCTAssertGreaterThan(CircuitProfile.approval.markHaloMaxDuration, CircuitProfile.running.markHaloMaxDuration)
        for p in [CircuitProfile.approval, .question, .fail, .unread] {
            XCTAssertFalse(p.markSpinsContinuously)
        }
        XCTAssertTrue(CircuitProfile.running.markSpinsContinuously, "running/serving arc rotates with the flow")
    }

    func testMarkBeatSamplesPeakExactlyAtArrivalOffsets() {
        let P = 3.6
        let arrs = [0.4, 1.9]
        let kf = CircuitTiming.markBeatSamples(
            arrLocalsSec: arrs, periodSec: P, attackSec: 0.07, decaySec: 0.5,
            peakScale: 1.08, peakGlow: 0.8
        )
        XCTAssertEqual(kf.first?.keyTime, 0)
        XCTAssertEqual(kf.last?.keyTime, 1)
        XCTAssertEqual(kf.first?.scale ?? -1, 1, accuracy: 1e-9)
        XCTAssertEqual(kf.first?.glow ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(kf.last?.scale ?? -1, 1, accuracy: 1e-9)
        for pair in zip(kf, kf.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.1.keyTime, pair.0.keyTime - 1e-12)
        }
        for a in arrs {
            let hit = kf.first { abs($0.keyTime - a / P) < 1e-9 }
            XCTAssertEqual(hit?.scale ?? -1, 1.08, accuracy: 1e-9)
            XCTAssertEqual(hit?.glow ?? -1, 0.8, accuracy: 1e-9)
        }
    }

    func testMarkBeatKeyframesWrapSeamlesslyAtCycleBoundary() {
        let P = 3.6
        let kf = CircuitTiming.markBeatSamples(
            arrLocalsSec: [0.05, P - 0.2], periodSec: P, attackSec: 0.07, decaySec: 0.5,
            peakScale: 1.08, peakGlow: 0.8
        )
        XCTAssertEqual(kf.first?.keyTime, 0)
        XCTAssertEqual(kf.last?.keyTime, 1)
        // A trail crossing the period boundary must appear as a matching head/tail value,
        // otherwise every cycle would snap the ring/glyph back to neutral.
        XCTAssertEqual(kf.first?.scale ?? -1, kf.last?.scale ?? -2, accuracy: 1e-9)
        XCTAssertEqual(kf.first?.glow ?? -1, kf.last?.glow ?? -2, accuracy: 1e-9)
        XCTAssertGreaterThan(kf.first?.glow ?? 0, 0, "late arrival decay continues across the cycle seam")
        for pair in zip(kf, kf.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.1.keyTime, pair.0.keyTime - 1e-12)
        }
    }

    func testMarkBeatAndHaloShareArrivalPhaseWithMotes() throws {
        let id = UUID()
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0,
            rows: [(id, .running, CGRect(x: 0, y: 20, width: 236, height: 50), 20)]
        )
        let schedule = bundle.schedule
        let plan = try XCTUnwrap(schedule.plans[id])
        let P = plan.periodMs / 1000
        // Same paced arrivals + windows the live layers derive from the plan, so pulses never
        // collide with the next reaction on the dense grid.
        let arrs = plan.reactionArrLocals.map { $0 / 1000 }
        XCTAssertFalse(arrs.isEmpty)
        for a in plan.reactionArrLocals {
            XCTAssertTrue(plan.arrLocals.contains { abs($0 - a) < 1e-6 }, "paced beat stays locked to real arrivals")
        }
        let minGapSec = plan.reactionMinGapMs / 1000
        let beat = CircuitTiming.markBeatSamples(
            arrLocalsSec: arrs, periodSec: P, attackSec: 0.07,
            decaySec: min(0.62, max(0.22, minGapSec * 0.55)),
            peakScale: CircuitProfile.running.markBeatScale,
            peakGlow: CircuitProfile.running.markGlowAlpha
        )
        let halo = CircuitTiming.pulseSamples(
            arrLocalsSec: arrs, periodSec: P,
            pulseDurSec: min(CircuitProfile.running.markHaloMaxDuration, minGapSec * 0.72),
            peakAlpha: CircuitProfile.running.markHaloPeakAlpha,
            peakScale: CircuitProfile.running.markHaloPeakScale
        )
        for a in arrs {
            XCTAssertTrue(beat.contains { abs($0.keyTime - a / P) < 1e-9 && $0.scale > 1 && $0.glow > 0 })
            XCTAssertTrue(halo.contains { abs($0.keyTime - a / P) < 1e-9 && $0.opacity > 0 })
        }
    }

    func testMarkLayerRunningSpinBeatHoverPauseAndEco() throws {
        let id = UUID()
        let rect = CGRect(x: 0, y: 12, width: 236, height: 50)
        let bundle = SidebarCircuitModel.computeScheduleBundle(yStart: 0, rows: [(id, .running, rect, 20)])
        let schedule = bundle.schedule
        let plan = try XCTUnwrap(schedule.plans[id])
        let layer = SidebarCircuitMarkLayer()
        let size = CGSize(width: 20, height: 20)

        layer.configure(size: size, profile: .running, kind: "running", plan: plan,
                        beatMs: schedule.beatMs,
                        isHovered: false, animated: true, light: false)
        XCTAssertTrue(layer.hasFlowSpin, "running arc rotates continuously")
        XCTAssertTrue(layer.hasArrivalBeat)
        XCTAssertTrue(layer.hasArrivalGlow)
        XCTAssertEqual(layer.runningAnimationCount, 3)
        let normal = try XCTUnwrap(CircuitSprites.glyph("running", profile: .running, light: false, hot: false))
        XCTAssertTrue(layer.glyphContents as AnyObject? === normal)

        let spin = try XCTUnwrap(layer.spinAnimationForTesting)
        XCTAssertEqual(spin.duration, schedule.beatMs / 1000, accuracy: 1e-9, "one turn per trunk beat, wall-clock locked")

        // Hover must NOT pause or rebuild: the sidebar flow stays continuous like the preview.
        layer.configure(size: size, profile: .running, kind: "running", plan: plan,
                        beatMs: schedule.beatMs,
                        isHovered: true, animated: true, light: false)
        XCTAssertFalse(layer.isMotionFrozen, "hover keeps the glyph spinning/beating")
        XCTAssertEqual(layer.runningAnimationCount, 3)
        XCTAssertTrue(layer.hasFlowSpin)
        layer.configure(size: size, profile: .running, kind: "running", plan: plan,
                        beatMs: schedule.beatMs,
                        isHovered: false, animated: true, light: false)
        XCTAssertFalse(layer.isMotionFrozen)
        XCTAssertEqual(layer.runningAnimationCount, 3)

        // Other non-stationary marks answer arrivals but never spin.
        let qID = UUID()
        let qBundle = SidebarCircuitModel.computeScheduleBundle(yStart: 0, rows: [(qID, .question, rect, 20)])
        let qPlan = try XCTUnwrap(qBundle.schedule.plans[qID])
        layer.configure(size: size, profile: .question, kind: "question", plan: qPlan,
                        beatMs: qBundle.schedule.beatMs,
                        isHovered: false, animated: true, light: false)
        XCTAssertFalse(layer.hasFlowSpin)
        XCTAssertTrue(layer.hasArrivalBeat)
        XCTAssertTrue(layer.hasArrivalGlow)
        XCTAssertEqual(layer.runningAnimationCount, 2)

        // Eco / Reduce Motion: zero animations, static glyph still present.
        layer.configure(size: size, profile: .question, kind: "question", plan: qPlan,
                        beatMs: qBundle.schedule.beatMs,
                        isHovered: false, animated: false, light: false)
        XCTAssertEqual(layer.runningAnimationCount, 0)
        let staticQ = try XCTUnwrap(CircuitSprites.glyph("question", profile: .question, light: false, hot: false))
        XCTAssertTrue(layer.glyphContents as AnyObject? === staticQ)

        let copied = SidebarCircuitMarkLayer(layer: layer)
        XCTAssertEqual(copied.runningAnimationCount, 0)
    }

    func testMarkGlyphSpritesExistForEveryStateAndAppearance() throws {
        for profile in CircuitProfile.allCases {
            let pres = CircuitRowPresentation.resolve(
                isFailure: profile == .fail, isDone: profile == .unread, isServing: false,
                hasUnread: profile == .unread, profile: profile, isFocus: false
            )
            for light in [false, true] {
                let normal = try XCTUnwrap(CircuitSprites.glyph(pres.markSymbol, profile: profile, light: light, hot: false))
                let hot = try XCTUnwrap(CircuitSprites.glyph(pres.markSymbol, profile: profile, light: light, hot: true))
                XCTAssertEqual(normal.width, 40)
                XCTAssertEqual(normal.height, 40)
                XCTAssertEqual(hot.width, 40)
                XCTAssertEqual(hot.height, 40)
            }
        }
    }

    // MARK: - Core Animation layer pooling, eco mode (0 animations), stationary teardown

    func testTreeLayerAnimationLifecycleAndEcoZeroAnimations() {
        let layer = SidebarCircuitTreeLayer()
        let r1 = UUID(), r2 = UUID(), r3 = UUID(), quiet = UUID()
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0,
            rows: [
                (r1, .approval, CGRect(x: 28, y: 3, width: 236, height: 50), 20),
                (r2, .question, CGRect(x: 28, y: 57, width: 236, height: 50), 20),
                (r3, .running, CGRect(x: 28, y: 111, width: 236, height: 50), 20),
            ]
        )
        let rows: [SidebarCircuitTreeLayer.RowItem] = [
            .init(id: r1, rowRect: CGRect(x: 28, y: 3, width: 236, height: 50), profile: .approval, isFocus: true, isHovered: false),
            .init(id: r2, rowRect: CGRect(x: 28, y: 57, width: 236, height: 50), profile: .question, isFocus: false, isHovered: false),
            .init(id: r3, rowRect: CGRect(x: 28, y: 111, width: 236, height: 50), profile: .running, isFocus: false, isHovered: false),
        ]
        layer.configure(size: CGSize(width: 271, height: 200), rows: rows, schedule: bundle.schedule, yStart: 0, radius: bundle.radius, animated: true, light: false)
        XCTAssertNotNil(layer.baseWirePath, "dashed base wire connects every visible task")
        XCTAssertNotNil(layer.activeWirePath, "solid live wire overlays non-stationary tasks")
        XCTAssertEqual(layer.baseWireLayer.lineDashPattern?.map(\.intValue), [2, 4])
        XCTAssertGreaterThan(layer.runningAnimationCount, 0)
        XCTAssertEqual(layer.visibleMoteLayers.count, bundle.schedule.plans.values.reduce(0) { $0 + $1.K })
        // Every active row answers its arriving motes with a halo (approval, question, running); stationary none.
        XCTAssertEqual(layer.haloLayerCount, 3)

        // Hovering a row must not pause the particle stream (same behaviour as the settings preview).
        let hoveredRows = rows.map { r -> SidebarCircuitTreeLayer.RowItem in
            var copy = r
            copy = SidebarCircuitTreeLayer.RowItem(
                id: r.id, rowRect: r.rowRect, profile: r.profile,
                isFocus: r.isFocus, isHovered: true, iconXRel: r.iconXRel
            )
            return copy
        }
        let beforeHover = layer.runningAnimationCount
        layer.configure(size: CGSize(width: 271, height: 200), rows: hoveredRows, schedule: bundle.schedule, yStart: 0, radius: bundle.radius, animated: true, light: false)
        XCTAssertEqual(layer.runningAnimationCount, beforeHover, "hover does not rebuild or drop animations")
        XCTAssertTrue(layer.visibleMoteLayers.allSatisfy { $0.speed == 1 }, "hover does not freeze motes")

        // Eco / Reduce Motion: 0 running animations, 0 motes, 0 halo, wires still present.
        layer.configure(size: CGSize(width: 271, height: 200), rows: rows, schedule: bundle.schedule, yStart: 0, radius: bundle.radius, animated: false, light: false)
        XCTAssertEqual(layer.runningAnimationCount, 0)
        XCTAssertEqual(layer.visibleMoteLayers.count, 0)
        XCTAssertEqual(layer.haloLayerCount, 0)
        XCTAssertNotNil(layer.activeWirePath, "eco static mode keeps wires")
        XCTAssertNotNil(layer.baseWirePath, "eco static mode keeps base dashed wire")

        // All stationary: dashed base wire still connects the task, but no solid live wire, no motes, 0 animations.
        let quietRows = [
            SidebarCircuitTreeLayer.RowItem(id: quiet, rowRect: CGRect(x: 28, y: 3, width: 236, height: 50), profile: nil, isFocus: false, isHovered: false)
        ]
        layer.configure(size: CGSize(width: 271, height: 200), rows: quietRows, schedule: .empty, yStart: 0, radius: 9, animated: true, light: false)
        XCTAssertNotNil(layer.baseWirePath, "dashed base wire is always drawn for visible tasks")
        XCTAssertNil(layer.activeWirePath, "no solid live wire when every task is stationary")
        XCTAssertEqual(layer.visibleMoteLayers.count, 0)
        XCTAssertEqual(layer.runningAnimationCount, 0)

        // No rows at all -> neither wire is drawn.
        layer.configure(size: CGSize(width: 271, height: 200), rows: [], schedule: .empty, yStart: 0, radius: 9, animated: true, light: false)
        XCTAssertNil(layer.baseWirePath)
        XCTAssertNil(layer.activeWirePath)
    }

    func testTreeLayerMasksMarkSocketsAndWireGeometry() throws {
        let layer = SidebarCircuitTreeLayer()
        let id = UUID()
        let row = SidebarCircuitTreeLayer.RowItem(
            id: id, rowRect: CGRect(x: 5, y: 10, width: 240, height: 52),
            profile: .approval, isFocus: true, isHovered: false, iconXRel: 38
        )
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0, rows: [(id, .approval, row.rowRect, row.iconXRel)]
        )
        layer.configure(size: CGSize(width: 250, height: 90), rows: [row], schedule: bundle.schedule,
                        yStart: 0, radius: bundle.radius, animated: true, light: false)
        let cutout = try XCTUnwrap(layer.mask as? CAShapeLayer)
        XCTAssertEqual(cutout.fillRule, .evenOdd)
        let cutoutBounds = try XCTUnwrap(cutout.path?.boundingBox)
        XCTAssertEqual(cutoutBounds.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(cutoutBounds.origin.y, 0, accuracy: 0.001)
        XCTAssertEqual(cutoutBounds.width, 250, accuracy: 0.001)
        XCTAssertEqual(cutoutBounds.height, 90, accuracy: 0.001)
        // Wire origin is the new trunk x=18, branch terminates at the mark center x=5+38=43.
        var minX: CGFloat = .infinity
        var maxX: CGFloat = -.infinity
        layer.baseWirePath?.applyWithBlock { ptr in
            let el = ptr.pointee
            if el.type == .moveToPoint || el.type == .addLineToPoint {
                minX = min(minX, el.points[0].x)
                maxX = max(maxX, el.points[0].x)
            }
        }
        XCTAssertEqual(minX, 18, accuracy: 0.001)
        XCTAssertEqual(maxX, 43, accuracy: 0.001)
    }

    func testRowFXLayerPoolReuseHoverPauseAndStaticZero() {
        let layer = SidebarCircuitRowFXLayer()
        let id = UUID()
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0,
            rows: [(id, CircuitProfile.unread, CGRect(x: 28, y: 3, width: 236, height: 50), 20)]
        )
        let plan = bundle.schedule.plans[id]!
        let size = CGSize(width: 236, height: 50)

        layer.configure(size: size, profile: .unread, isFocus: false, isHovered: false, plan: plan, xIconRel: 20, animated: true, light: false)
        XCTAssertEqual(layer.visibleBandCount, plan.reactionCount)
        XCTAssertFalse(layer.hasEdgeLayer, "unread is not focus and not approval -> no edge glow")
        let bandsAnimCount = layer.runningAnimationCount
        XCTAssertGreaterThan(bandsAnimCount, 0)

        // Hover neither rebuilds nor freezes: the sweep keeps running while the pointer rests on the row.
        layer.configure(size: size, profile: .unread, isFocus: false, isHovered: true, plan: plan, xIconRel: 20, animated: true, light: false)
        XCTAssertEqual(layer.runningAnimationCount, bandsAnimCount, "hover keeps animations attached")
        XCTAssertTrue(layer.visibleBandLayers.allSatisfy { $0.speed == 1 }, "hover does not freeze the sweep")
        layer.configure(size: size, profile: .unread, isFocus: false, isHovered: false, plan: plan, xIconRel: 20, animated: true, light: false)
        XCTAssertEqual(layer.runningAnimationCount, bandsAnimCount)

        // Stationary: zero layers animated.
        layer.configure(size: size, profile: nil, isFocus: false, isHovered: false, plan: nil, xIconRel: 20, animated: true, light: false)
        XCTAssertEqual(layer.runningAnimationCount, 0)
        XCTAssertEqual(layer.visibleBandCount, 0)
        XCTAssertFalse(layer.hasEdgeLayer)

        // Approval: edge glow enabled; eco turns it off.
        let appr = SidebarCircuitModel.computeScheduleBundle(yStart: 0, rows: [(id, CircuitProfile.approval, CGRect(x: 28, y: 3, width: 236, height: 50), 20)])
        let apprPlan = appr.schedule.plans[id]!
        layer.configure(size: size, profile: .approval, isFocus: false, isHovered: false, plan: apprPlan, xIconRel: 20, animated: true, light: false)
        XCTAssertTrue(layer.hasEdgeLayer)
        layer.configure(size: size, profile: .approval, isFocus: false, isHovered: false, plan: apprPlan, xIconRel: 20, animated: false, light: false)
        XCTAssertEqual(layer.runningAnimationCount, 0)
        XCTAssertFalse(layer.hasEdgeLayer)
    }

    func testRetinaTwinRailsCoverBothEdges() throws {
        let image = try XCTUnwrap(CircuitSprites.scan(.edge, profile: .question, light: false))
        let bitmap = NSBitmapImageRep(cgImage: image)
        let midpoint = image.width / 2
        for y in [1, image.height - 2] {
            let pixel = try XCTUnwrap(bitmap.colorAt(x: midpoint, y: y))
            XCTAssertGreaterThan(pixel.alphaComponent, 0.8)
        }
        let center = try XCTUnwrap(bitmap.colorAt(x: midpoint, y: image.height / 2))
        XCTAssertEqual(center.alphaComponent, 0)
    }

    func testWaterRippleScanSpriteAndSamples() throws {
        let image = try XCTUnwrap(CircuitSprites.scan(.ripple, profile: .approval, light: false))
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 320)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let center = try XCTUnwrap(bitmap.colorAt(x: 160, y: 160))
        XCTAssertEqual(center.alphaComponent, 0)
        // Prototype ripple proportions: outer ring at 50% of the box (78pt → 156px at 2x),
        // middle ring at the 17% inset (51.5pt → 103px), inner ring at the 33% inset.
        let outer = try XCTUnwrap(bitmap.colorAt(x: 160 + 156, y: 160))
        XCTAssertGreaterThan(outer.alphaComponent, 0.55)
        let middle = try XCTUnwrap(bitmap.colorAt(x: 160, y: 160 + 103))
        XCTAssertGreaterThan(middle.alphaComponent, 0.25)

        let samples = CircuitTiming.rippleSamples(
            arrLocalsSec: [0.4], periodSec: 3.6, pulseDurSec: 1.2,
            peakAlpha: 0.66, startScale: 0.28, peakScale: 0.4, endScale: 3.1
        )
        XCTAssertEqual(samples.first?.keyTime, 0)
        XCTAssertEqual(samples.last?.keyTime, 1)
        let nearest = { (target: Double) in
            samples.min { abs($0.keyTime - target) < abs($1.keyTime - target) }!
        }
        let peak = nearest(0.4 / 3.6)
        XCTAssertEqual(peak.opacity, 0.66, accuracy: 1e-6)
        XCTAssertEqual(peak.scale, 0.4, accuracy: 1e-6)
        let faded = nearest((0.4 + 1.2) / 3.6)
        XCTAssertEqual(faded.opacity, 0, accuracy: 1e-6)
        XCTAssertEqual(faded.scale, 3.1, accuracy: 1e-6)
        // Arrival at 2.8s has its tail crossing the 3.6s period boundary: cycle start and end must
        // hold the same mid-expansion values instead of snapping back to the neutral start.
        let wrapped = CircuitTiming.rippleSamples(
            arrLocalsSec: [2.8], periodSec: 3.6, pulseDurSec: 1.2,
            peakAlpha: 0.66, startScale: 0.28, peakScale: 0.4, endScale: 3.1
        )
        let head = try XCTUnwrap(wrapped.first)
        let tail = try XCTUnwrap(wrapped.last)
        XCTAssertEqual(head.scale, 2.2, accuracy: 1e-6)
        XCTAssertEqual(head.opacity, 0.22, accuracy: 1e-6)
        XCTAssertEqual(tail.scale, head.scale, accuracy: 1e-6)
        XCTAssertEqual(tail.opacity, head.opacity, accuracy: 1e-6)
    }

    func testMinimalTechParticleSpritesCoverAllStylesAndFrames() throws {
        for style in CircuitParticleStyle.allCases {
            if style == .off {
                XCTAssertNil(CircuitSprites.particle(style, profile: .approval, light: false))
                continue
            }
            let count = style.frameCount
            XCTAssertTrue(count == 1 || count == 8, "\(style.rawValue) frame count")
            for frame in (count > 1 ? [0, count - 1] : [0]) {
                let image = try XCTUnwrap(CircuitSprites.particle(style, profile: .approval, light: false, frame: frame))
                XCTAssertEqual(image.width, 52)
                XCTAssertEqual(image.height, 28)
                let bitmap = NSBitmapImageRep(cgImage: image)
                var inked = 0
                for x in stride(from: 0, to: 52, by: 2) {
                    for y in stride(from: 0, to: 28, by: 2) {
                        if let c = bitmap.colorAt(x: x, y: y), c.alphaComponent > 0.05 { inked += 1 }
                    }
                }
                XCTAssertGreaterThan(inked, 5, "\(style.rawValue) frame \(frame) should draw crisp pixels")
            }
            XCTAssertNil(CircuitSprites.particle(style, profile: .approval, light: false, frame: count))
        }
    }

    func testMultiFrameParticleSpritesStayVisibleInEveryFrame() throws {
        // Every mote on the shared 300ms grid breathes in lockstep (one wall-clock cycle). If any
        // frame fades to near-invisible, the whole stream blinks out together and reads as
        // "one flow ended → gap → next flow" — the exact regression this guards.
        for style in [CircuitParticleStyle.cursor, .prompt, .bars] {
            for frame in 0..<style.frameCount {
                let image = try XCTUnwrap(CircuitSprites.particle(style, profile: .running, light: true, frame: frame))
                let bitmap = NSBitmapImageRep(cgImage: image)
                var maxAlpha: CGFloat = 0
                for x in 0..<image.width {
                    for y in 0..<image.height {
                        if let c = bitmap.colorAt(x: x, y: y) {
                            maxAlpha = max(maxAlpha, c.alphaComponent)
                        }
                    }
                }
                XCTAssertGreaterThanOrEqual(maxAlpha, 0.55,
                    "\(style.rawValue) frame \(frame) must keep a visible core so the flow never blinks out")
            }
        }
    }

    func testTallFolderKeepsTrunkBeatDenseWithinSlotCeiling() {
        // Default folders show up to 5 rows; the longest flight is ≈6s. The grid must stay on the
        // 300ms beat (13.8pt photon spacing) instead of stretching into sparse pulses.
        let ids = (0..<5).map { _ in UUID() }
        let rows: [(id: UUID, profile: CircuitProfile?, rect: CGRect, iconXRel: CGFloat)] = ids.enumerated().map { idx, id in
            (id: id, profile: CircuitProfile.running, rect: CGRect(x: 5, y: 5 + CGFloat(idx) * 55, width: 400, height: 52), iconXRel: 38)
        }
        let schedule = SidebarCircuitModel.computeScheduleBundle(rows: rows).schedule
        XCTAssertEqual(schedule.trunkBeatMs, SidebarCircuitModel.minTrunkBeatMs, accuracy: 1e-6,
                       "a 5-row folder stays on the 300ms trunk grid")
        let spacing = schedule.trunkBeatMs * SidebarCircuitModel.railSpeedPtPerSec / 1000
        XCTAssertLessThanOrEqual(spacing, 15, "photons stay ≈13.8pt apart on the trunk")
        let N = Int((schedule.periodMs / schedule.trunkBeatMs).rounded())
        XCTAssertLessThanOrEqual(N, SidebarCircuitModel.trunkSlotCeiling)
        XCTAssertEqual(schedule.plans.values.reduce(0) { $0 + $1.K }, N, "no idle slot on the trunk")
    }

    func testRippleScanLayerCentersRingsOnMarkAndSwitchesBackToSweep() throws {
        let id = UUID()
        let rect = CGRect(x: 28, y: 3, width: 236, height: 50)
        let bundle = SidebarCircuitModel.computeScheduleBundle(rows: [(id, .approval, rect, 20)])
        let schedule = bundle.schedule
        let plan = try XCTUnwrap(schedule.plans[id])
        let layer = SidebarCircuitRowFXLayer()
        layer.configure(size: rect.size, profile: .approval, isFocus: true, isHovered: false,
                        plan: plan, xIconRel: 20, animated: true, light: false, style: .ripple)
        XCTAssertEqual(layer.visibleBandCount, plan.reactionCount)
        XCTAssertEqual(layer.runningAnimationCount, plan.reactionCount + 1)
        let band = try XCTUnwrap(layer.visibleBandLayers.first)
        XCTAssertEqual(band.bounds.size, CGSize(width: 160, height: 160))
        XCTAssertEqual(band.position.x, 20, accuracy: 0.001)
        XCTAssertEqual(band.position.y, rect.height / 2, accuracy: 0.001)
        let group = try XCTUnwrap(band.animation(forKey: "ripple") as? CAAnimationGroup)
        XCTAssertEqual(group.animations?.count, 2)
        XCTAssertEqual(group.duration, plan.periodMs / 1000, accuracy: 1e-9)

        layer.configure(size: rect.size, profile: .approval, isFocus: true, isHovered: false,
                        plan: plan, xIconRel: 20, animated: true, light: false, style: .prism)
        XCTAssertEqual(layer.runningAnimationCount, plan.reactionCount + 1)
        let swept = try XCTUnwrap(layer.visibleBandLayers.first)
        XCTAssertNil(swept.animation(forKey: "ripple"))
        XCTAssertNotNil(swept.animation(forKey: "wash"))
        XCTAssertEqual(swept.frame, CGRect(x: -210, y: 0, width: 210, height: rect.height))
    }

    func testCircuitStylesReuseTexturesAndResumeAfterOff() throws {
        let id = UUID()
        let rect = CGRect(x: 28, y: 3, width: 236, height: 50)
        let bundle = SidebarCircuitModel.computeScheduleBundle(rows: [(id, .approval, rect, 20)])
        let schedule = bundle.schedule
        let plan = try XCTUnwrap(schedule.plans[id])
        XCTAssertLessThan(plan.TflyMs, plan.periodMs, "the flight leaves idle time before the mote cycles again")
        let tree = SidebarCircuitTreeLayer()
        let item = SidebarCircuitTreeLayer.RowItem(id: id, rowRect: rect, profile: .approval, isFocus: true, isHovered: false)
        for style in CircuitParticleStyle.allCases + [.cursor] {
            tree.configure(size: rect.size, rows: [item], schedule: schedule, radius: bundle.radius,
                           animated: true, light: false, style: style)
            XCTAssertEqual(tree.visibleMoteLayers.count, style == .off ? 0 : plan.K)
            if style == .off {
                XCTAssertEqual(tree.runningAnimationCount, 0)
            } else {
                let image = try XCTUnwrap(CircuitSprites.particle(style, profile: .approval, light: false))
                let mote = try XCTUnwrap(tree.visibleMoteLayers.first)
                XCTAssertTrue(mote.contents as AnyObject? === image)
                let animation = mote.animation(forKey: "flightTexture") as? CAKeyframeAnimation
                if style.frameCount > 1 {
                    XCTAssertEqual(animation?.values?.count, style.frameCount)
                    XCTAssertEqual(animation?.keyTimes?.count, style.frameCount)
                    XCTAssertEqual(animation?.calculationMode, .discrete)
                    XCTAssertEqual(animation?.duration ?? 0,
                                   style.frameCycleMs * schedule.speedScale / 1000, accuracy: 1e-9,
                                   "sprite frames run on the shared global cycle, not the flight")
                } else {
                    XCTAssertNil(animation)
                }
            }
        }
        let layer = SidebarCircuitRowFXLayer()
        for style in CircuitScanStyle.allCases + [.auto] {
            layer.configure(size: rect.size, profile: .approval, isFocus: true, isHovered: false,
                            plan: plan, xIconRel: 20, animated: true, light: false, style: style)
            XCTAssertEqual(layer.visibleBandCount, style == .off ? 0 : plan.reactionCount)
            XCTAssertEqual(layer.hasEdgeLayer, style != .off)
            XCTAssertEqual(layer.runningAnimationCount, style == .off ? 0 : plan.reactionCount + 1)
        }
        XCTAssertEqual(CircuitScanStyle.auto.resolved(for: .running), .base)
        XCTAssertEqual(CircuitScanStyle.auto.resolved(for: .approval), .prism)
    }

    func testHeaderLayerEcoAndProfileSwitch() throws {
        let layer = SidebarCircuitHeaderLayer()
        layer.configure(size: CGSize(width: 280, height: 40), profile: .approval, collapsed: false, animated: true, light: false)
        XCTAssertEqual(layer.bandLayers.count, 2)
        XCTAssertEqual(layer.runningAnimationCount, 2)
        // Prototype header relay: approval crest 2.7s → B = round(2.7 / 0.6) × 0.6 = 3.0s, Tw = 6.0s;
        // the band crosses continuously (two keyframes, no parked hold at the right edge).
        let sweep = try XCTUnwrap(layer.bandLayers[0].animation(forKey: "headWash") as? CAKeyframeAnimation)
        XCTAssertEqual(sweep.duration, 6.0, accuracy: 1e-6)
        XCTAssertEqual(sweep.keyTimes?.count, 2)
        // Same signature configure -> does not duplicate or re-add animations.
        layer.configure(size: CGSize(width: 280, height: 40), profile: .approval, collapsed: false, animated: true, light: false)
        XCTAssertEqual(layer.runningAnimationCount, 2)
        layer.configure(size: CGSize(width: 280, height: 40), profile: nil, collapsed: false, animated: true, light: false)
        XCTAssertEqual(layer.runningAnimationCount, 0)
        layer.configure(size: CGSize(width: 280, height: 40), profile: .approval, collapsed: false, animated: true, light: false)
        XCTAssertEqual(layer.runningAnimationCount, 2)
    }

    // MARK: - Order book: tier sort, defer on read, settle on switch

    func testOrderBookDeferOnReadAndSettleOnSwitch() {
        let pid = UUID()
        let a = UUID(), b = UUID(), c = UUID()
        var book = CircuitOrderBook()
        let base = [a, b, c] // creation order
        let t0: [UUID: Int] = [a: 4, b: 4, c: 2] // c is unread -> floats top
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: t0), [c, a, b])

        book.setSelected(c)
        // 2s timer marks c read -> c drops to tier 4, while still selected its slot must NOT move.
        let t1: [UUID: Int] = [a: 4, b: 4, c: 4]
        book.noteExplicitStateChange(projectId: pid, baseIDs: base, newTiers: t1, selectedId: c, tierChanged: true, taskId: c, preTiers: t0)
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: t1), [c, a, b], "selected row holds position after read")

        // Switching selection to another task settles this folder's order -> C moves to its tier slot.
        book.setSelected(a)
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: t1), [a, b, c], "切走后归位")

        // Cross-folder: changing tiers on an UNSELECTED folder sorts it immediately.
        let otherPid = UUID()
        let x = UUID(), y = UUID()
        book.noteTiers(projectId: otherPid, baseIDs: [x, y], newTiers: [x: 4, y: 4], selectedId: a)
        book.noteTiers(projectId: otherPid, baseIDs: [x, y], newTiers: [x: 0, y: 4], selectedId: a)
        XCTAssertEqual(book.displayedIDs(projectId: otherPid, baseIDs: [x, y], tiers: [x: 0, y: 4]), [x, y])
    }

    // MARK: - Read coordinator integration (2s foreground dwell, no immediate read)

    func testCoordinatorHoldsUnreadForTwoSecondsAndOnlyWhenFrontmost() throws {
        let store = makeTestStore()
        store.isAppFrontmost = { true }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ygbx-circuit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let workspace = store.addWorkspace(workingDirectory: dir, activate: true)
        guard let session = workspace.activeSession else {
            XCTFail("expected initial task session")
            return
        }
        session.unseenResultCount = 2

        let coordinator = SidebarCircuitReadCoordinator(observeLifecycle: false)
        coordinator.isAppFrontmostOverride = { true }

        coordinator.selectTask(session, in: workspace, store: store)
        XCTAssertEqual(session.unseenResultCount, 2, "row click must NOT clear unread immediately")
        XCTAssertTrue(coordinator.hasPendingTimerForTesting, "a single 2s one-shot timer is armed")

        // App loses focus (blur) before timer fires -> unread is NOT cleared.
        coordinator.isAppFrontmostOverride = { false }
        coordinator.fireReadTimer()
        XCTAssertEqual(session.unseenResultCount, 2, "blur during dwell aborts marking read")

        // Back in front, reset timer and let 2s elapse -> unread clears, position deferred.
        coordinator.isAppFrontmostOverride = { true }
        coordinator.resetReadTimer()
        XCTAssertTrue(coordinator.hasPendingTimerForTesting)
        coordinator.fireReadTimer()
        XCTAssertEqual(session.unseenResultCount, 0, "2s of active watching marks task read")
        XCTAssertFalse(coordinator.hasPendingTimerForTesting)

        // Read task sits at its old spot while still selected; selecting another task settles it.
        XCTAssertEqual(coordinator.book.selectedId, session.id)
        coordinator.settleAndSelect(UUID())
        XCTAssertNotEqual(coordinator.book.selectedId, session.id)
    }

    func testDefaultFocusTaskStillMarksReadImmediately() throws {
        let store = makeTestStore()
        store.isAppFrontmost = { true }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ygbx-circuit-default-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ws1 = store.addWorkspace(workingDirectory: dir.appendingPathComponent("one"), activate: false)
        let ws2 = store.addWorkspace(workingDirectory: dir.appendingPathComponent("two"), activate: true)
        guard let s1 = ws1.activeSession else {
            XCTFail("expected session")
            return
        }
        s1.unseenResultCount = 1
        // Default parameter keeps legacy immediate-read behaviour for non-sidebar callers.
        store.focusTask(s1, in: ws1)
        XCTAssertEqual(s1.unseenResultCount, 0)
        XCTAssertNotNil(ws2)
    }

    // MARK: - CA presentation copy & host size lifecycle regressions

    func testCustomLayersSupportPresentationCopyInit() {
        // Apple calls `init(layer:)` internally to build presentation layers — it must never crash
        // or return a partially uninitialized object.
        let tree = SidebarCircuitTreeLayer()
        let copiedTree = SidebarCircuitTreeLayer(layer: tree)
        XCTAssertNotNil(copiedTree.wireLayer)
        XCTAssertEqual(copiedTree.runningAnimationCount, 0)

        let rowFX = SidebarCircuitRowFXLayer()
        let copiedRow = SidebarCircuitRowFXLayer(layer: rowFX)
        XCTAssertEqual(copiedRow.visibleBandCount, 0)

        let head = SidebarCircuitHeaderLayer()
        let copiedHead = SidebarCircuitHeaderLayer(layer: head)
        XCTAssertEqual(copiedHead.bandLayers.count, 0)
    }

    func testHostViewConfiguresWhenFrameArrivesAfterParameters() {
        let host = CircuitLayerHostView(managedLayer: SidebarCircuitRowFXLayer())
        let id = UUID()
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0,
            rows: [(id, CircuitProfile.approval, CGRect(x: 28, y: 3, width: 236, height: 50), 20)]
        )
        let plan = bundle.schedule.plans[id]!
        // Parameters arrive while bounds are still zero -> defers without crashing.
        host.updateParameters { [weak host] size in
            host?.managedLayer.configure(
                size: size, profile: .approval, isFocus: true, isHovered: false,
                plan: plan, xIconRel: 20, animated: true, light: false
            )
        }
        XCTAssertEqual(host.managedLayer.runningAnimationCount, 0)
        // Later SwiftUI assigns the real frame -> layout/setFrameSize triggers configure with real size.
        host.setFrameSize(NSSize(width: 236, height: 50))
        XCTAssertEqual(host.managedLayer.bounds.size, CGSize(width: 236, height: 50))
        XCTAssertEqual(host.managedLayer.visibleBandCount, plan.reactionCount)
        XCTAssertTrue(host.managedLayer.hasEdgeLayer)
        XCTAssertGreaterThan(host.managedLayer.runningAnimationCount, 0)
    }

    // MARK: - Filter & helpers

    func testUnreadFilterMatchesUnseenResults() throws {
        let store = makeTestStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ygbx-circuit-filter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let workspace = store.addWorkspace(workingDirectory: dir, activate: true)
        let session = try XCTUnwrap(workspace.activeSession)
        session.unseenResultCount = 0
        XCTAssertFalse(SidebarListRules.matches(.unread, session: session))
        session.unseenResultCount = 3
        XCTAssertTrue(SidebarListRules.matches(.unread, session: session))
        XCTAssertTrue(SidebarListRules.matches(.all, session: session))
    }

    func testShortModelNameAndEffortBars() {
        XCTAssertEqual(SidebarCircuitModel.shortModelName("claude-sonnet-4-6"), "Sonnet 4.6")
        XCTAssertEqual(SidebarCircuitModel.shortModelName("claude-opus-4-5"), "Opus 4.5")
        XCTAssertEqual(SidebarCircuitModel.shortModelName("claude-haiku-4-5"), "Haiku 4.5")
        XCTAssertEqual(SidebarCircuitModel.shortModelName("gpt-5-codex"), "GPT-5 Codex")
        XCTAssertEqual(SidebarCircuitModel.shortModelName("deepseek-v4.1-flash"), "DeepSeek V4.1 Flash")

        XCTAssertEqual(SidebarCircuitModel.effortLevel(for: "minimal"), 1)
        XCTAssertEqual(SidebarCircuitModel.effortLevel(for: "low"), 2)
        XCTAssertEqual(SidebarCircuitModel.effortLevel(for: "medium"), 3)
        XCTAssertEqual(SidebarCircuitModel.effortLevel(for: "high"), 4)
        XCTAssertEqual(SidebarCircuitModel.effortLevel(for: "max"), 5)
        XCTAssertEqual(SidebarCircuitModel.effortLevel(for: nil), 0)
        XCTAssertEqual(SidebarCircuitModel.effortLevel(for: ""), 0)
    }

    // MARK: - Base wire radius

    func testScheduleRadiusConvergesOnFirstVisibleBranchNotFirstActive() {
        let quiet = UUID(), active = UUID()
        let bundle = SidebarCircuitModel.computeScheduleBundle(
            yStart: 0,
            rows: [
                (quiet, nil, CGRect(x: 28, y: 3, width: 236, height: 50), 20),
                (active, .running, CGRect(x: 28, y: 57, width: 236, height: 50), 20),
            ]
        )
        // First visible row midY = 28 -> min(9, max(3, 28 - 0 - 7)) = 9
        XCTAssertEqual(bundle.radius, 9, accuracy: 0.001)
        XCTAssertNotNil(bundle.schedule.plans[active])
        XCTAssertNil(bundle.schedule.plans[quiet])
    }

    func testClearDeferredOrderReleasesFrozenRowOrder() {
        let pid = UUID()
        let a = UUID(), b = UUID()
        var book = CircuitOrderBook()
        book.noteTiers(projectId: pid, baseIDs: [a, b], newTiers: [a: 4, b: 4], selectedId: a)
        book.noteExplicitStateChange(projectId: pid, baseIDs: [a, b], newTiers: [a: 4, b: 4], selectedId: a, tierChanged: true, taskId: a)
        // Frozen: b moved to front in tiers, but order stays [a, b] while selected.
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: [a, b], tiers: [a: 4, b: 0]), [a, b])
        book.clearDeferredOrder(projectId: pid)
        // The release lands on the next view sync; the reorder it arms then waits
        // out the settle window before the rows actually move.
        book.noteTiers(projectId: pid, baseIDs: [a, b], newTiers: [a: 4, b: 0], selectedId: nil)
        XCTAssertEqual(
            book.displayedIDs(projectId: pid, baseIDs: [a, b], tiers: [a: 4, b: 0]),
            [a, b],
            "tier churn is armed, not applied"
        )
        XCTAssertTrue(book.applyPendingOrders(now: Date().addingTimeInterval(CircuitOrderBook.orderSettleDelay + 0.1)))
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: [a, b], tiers: [a: 4, b: 0]), [b, a])
    }

    // MARK: - Order smoothing: armed moves, flip-flop cancel, cooldown

    func testTierChurnIsArmedNotApplied() {
        let pid = UUID()
        let a = UUID(), b = UUID()
        let base = [a, b]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var book = CircuitOrderBook()
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 4], selectedId: nil, now: t0)

        // b turns approval (tier 0): the rows hold their slots until the window elapses.
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 0], selectedId: nil, now: t0)
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: [a: 4, b: 0]), [a, b])
        XCTAssertFalse(book.applyPendingOrders(now: t0.addingTimeInterval(1.0)), "settle window not elapsed")
        XCTAssertTrue(book.applyPendingOrders(now: t0.addingTimeInterval(CircuitOrderBook.orderSettleDelay + 0.1)))
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: [a: 4, b: 0]), [b, a])
    }

    func testFlipFlopWithinSettleWindowCancelsSilently() {
        let pid = UUID()
        let a = UUID(), b = UUID()
        let base = [a, b]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var book = CircuitOrderBook()
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 4], selectedId: nil, now: t0)
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 0], selectedId: nil, now: t0)
        // The state flips back before the window elapses — the list must never move.
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 4], selectedId: nil, now: t0.addingTimeInterval(0.5))
        XCTAssertNil(book.pending[pid])
        XCTAssertFalse(book.applyPendingOrders(now: t0.addingTimeInterval(30)))
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: [a: 4, b: 4]), [a, b])
    }

    func testConsecutiveMovesAreRateLimitedByCooldown() {
        let pid = UUID()
        let a = UUID(), b = UUID(), c = UUID()
        let base = [a, b, c]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var book = CircuitOrderBook()
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 4, c: 4], selectedId: nil, now: t0)
        // First move commits at t0 + settle.
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 4, c: 0], selectedId: nil, now: t0)
        XCTAssertTrue(book.applyPendingOrders(now: t0.addingTimeInterval(CircuitOrderBook.orderSettleDelay)))
        // A second churn right after must wait out the cooldown, not just the settle delay.
        let t1 = t0.addingTimeInterval(CircuitOrderBook.orderSettleDelay + 0.2)
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 0, b: 4, c: 4], selectedId: nil, now: t1)
        XCTAssertFalse(book.applyPendingOrders(now: t1.addingTimeInterval(CircuitOrderBook.orderSettleDelay)))
        XCTAssertTrue(book.applyPendingOrders(now: t1.addingTimeInterval(CircuitOrderBook.orderMoveCooldown)))
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: [a: 0, b: 4, c: 4]), [a, b, c])
    }

    func testStructuralChangeLandsImmediatelyDuringPendingMove() {
        let pid = UUID()
        let a = UUID(), b = UUID(), fresh = UUID()
        let base = [a, b]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var book = CircuitOrderBook()
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 4], selectedId: nil, now: t0)
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: [a: 4, b: 0], selectedId: nil, now: t0)
        XCTAssertNotNil(book.pending[pid], "reorder armed")
        // A brand-new task is structural — it appears now, and the list snaps to truth.
        book.noteTiers(
            projectId: pid, baseIDs: [a, b, fresh],
            newTiers: [a: 4, b: 0, fresh: 4], selectedId: nil, now: t0.addingTimeInterval(0.3)
        )
        XCTAssertNil(book.pending[pid])
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: [a, b, fresh], tiers: [a: 4, b: 0, fresh: 4]), [b, a, fresh])
    }

    // MARK: - Flat list stabilizer (folders / 会话)

    func testOrderStabilizerHoldsThenCommits() {
        let a = UUID(), b = UUID(), c = UUID()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var st = SidebarOrderStabilizer()
        st.sync([a, b, c], now: t0)
        XCTAssertEqual(st.committed, [a, b, c])
        // Pure reorder: held until the settle window elapses (armed at t0+0.5).
        st.sync([c, a, b], now: t0.addingTimeInterval(0.5))
        XCTAssertEqual(st.display([c, a, b]), [a, b, c], "folder keeps its slot")
        XCTAssertFalse(st.applyPending(now: t0.addingTimeInterval(1.0)))
        XCTAssertTrue(st.applyPending(now: t0.addingTimeInterval(0.5 + SidebarOrderStabilizer.settleDelay + 0.1)))
        XCTAssertEqual(st.display([c, a, b]), [c, a, b])
    }

    func testOrderStabilizerFlipFlopCancelsAndMembershipPassesThrough() {
        let a = UUID(), b = UUID(), c = UUID()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var st = SidebarOrderStabilizer()
        st.sync([a, b], now: t0)
        st.sync([b, a], now: t0.addingTimeInterval(0.2))
        XCTAssertEqual(st.display([b, a]), [a, b])
        // Back to the on-screen order before the window ends — never moves.
        st.sync([a, b], now: t0.addingTimeInterval(0.4))
        XCTAssertNil(st.pendingTarget)
        XCTAssertFalse(st.applyPending(now: t0.addingTimeInterval(30)))
        // Added / removed folders are structural: pass through immediately.
        st.sync([a, b, c], now: t0.addingTimeInterval(1))
        XCTAssertEqual(st.display([a, b, c]), [a, b, c])
    }

    func testPinnedRowLeadsUrgencyTiers() {
        let pid = UUID()
        let idle = UUID(), unread = UUID(), running = UUID(), approval = UUID()
        let base = [idle, unread, running, approval] // `sortTasks` output: pinned-first native order
        let tiers = [idle: 4, unread: 2, running: 3, approval: 0]
        var book = CircuitOrderBook()

        XCTAssertEqual(
            book.displayedIDs(projectId: pid, baseIDs: base, tiers: tiers, pinnedIDs: [idle]),
            [idle, approval, unread, running],
            "a pinned idle task leads the folder ahead of urgent unpinned tasks"
        )
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: tiers, selectedId: unread, pinnedIDs: [idle])
        XCTAssertEqual(
            book.displayedIDs(projectId: pid, baseIDs: base, tiers: tiers),
            [idle, approval, unread, running],
            "orderedIDs records the pinned set and keeps it on re-render"
        )
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: tiers, selectedId: unread, pinnedIDs: [])
        XCTAssertEqual(
            book.displayedIDs(projectId: pid, baseIDs: base, tiers: tiers),
            [approval, unread, running, idle],
            "unpinning returns the idle row to its tier slot"
        )
    }

    func testPinReleasesDeferredOrderImmediately() {
        let pid = UUID()
        let a = UUID(), b = UUID(), c = UUID()
        var book = CircuitOrderBook()
        let base = [a, b, c]
        let t0: [UUID: Int] = [a: 4, b: 4, c: 2]
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: t0), [c, a, b])

        book.setSelected(c)
        let t1: [UUID: Int] = [a: 4, b: 4, c: 4]
        book.noteExplicitStateChange(
            projectId: pid, baseIDs: base, newTiers: t1, selectedId: c,
            tierChanged: true, taskId: c, preTiers: t0
        )
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: t1), [c, a, b], "frozen while reading")

        // Explicit pin while c is still selected: lands immediately, releases the read-defer anchor.
        let basePinned = [a, c, b]
        book.noteTiers(projectId: pid, baseIDs: basePinned, newTiers: t1, selectedId: c, pinnedIDs: [a])
        XCTAssertNil(book.deferAnchors[pid])
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: basePinned, tiers: t1), [a, c, b])
    }

    func testPinnedLeadsEvenWhileDeferAnchorIsActive() {
        let pid = UUID()
        let a = UUID(), b = UUID()
        var book = CircuitOrderBook()
        book.noteTiers(projectId: pid, baseIDs: [a, b], newTiers: [a: 4, b: 4], selectedId: b)
        book.noteExplicitStateChange(
            projectId: pid, baseIDs: [a, b], newTiers: [a: 4, b: 0], selectedId: b,
            tierChanged: true, taskId: b, preTiers: [a: 4, b: 4]
        )
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: [a, b], tiers: [a: 4, b: 0]), [a, b])
        XCTAssertEqual(
            book.displayedIDs(projectId: pid, baseIDs: [a, b], tiers: [a: 4, b: 0], pinnedIDs: [a]),
            [a, b],
            "pinned row stays in front even if a frozen order is still held"
        )
        XCTAssertEqual(
            book.displayedIDs(projectId: pid, baseIDs: [b, a], tiers: [a: 4, b: 0], pinnedIDs: [a]),
            [a, b],
            "pinning the second row pulls it ahead of the frozen order"
        )
    }

    func testPinnedIdleTaskStaysFirstWhenOthersBecomeRunningOrApproval() {
        let pid = UUID()
        let pinnedIdle = UUID(), a = UUID(), b = UUID()
        let base = [pinnedIdle, a, b] // `sortTasks` output: pinned-first
        let pinned = Set([pinnedIdle])
        var book = CircuitOrderBook()

        let calm = [pinnedIdle: 4, a: 4, b: 4]
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: calm, selectedId: nil, pinnedIDs: pinned)
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: calm), [pinnedIdle, a, b])

        // Unpinned tasks turn approval (tier 0) and running (tier 3); pinned idle still leads.
        let active = [pinnedIdle: 4, a: 0, b: 3]
        book.noteTiers(projectId: pid, baseIDs: base, newTiers: active, selectedId: nil, pinnedIDs: pinned)
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: active), [pinnedIdle, a, b])

        // Read-defer freeze cannot promote an urgent unpinned task above the pinned one either.
        book.setSelected(b)
        let frozen = [pinnedIdle: 4, a: 3, b: 0]
        book.noteExplicitStateChange(
            projectId: pid, baseIDs: base, newTiers: frozen, selectedId: b,
            tierChanged: true, taskId: b, preTiers: active, pinnedIDs: pinned
        )
        XCTAssertEqual(book.displayedIDs(projectId: pid, baseIDs: base, tiers: frozen), [pinnedIdle, a, b])
    }

    // MARK: - Sidebar folder-name / branch width ranges

    func testNameBranchWidthsRespectIndependentMinAndMax() {
        // Both very long: each caps at its own max, then shares the squeeze
        // above its own floor — neither can starve the other.
        let wide = SidebarRowNameMetrics.widths(
            available: 600,
            titleIdeal: 500,
            branchIdeal: 500
        )
        XCTAssertEqual(wide.title, SidebarRowNameMetrics.titleMaxWidth)
        XCTAssertEqual(wide.branch, SidebarRowNameMetrics.branchMaxWidth)

        let squeezed = SidebarRowNameMetrics.widths(
            available: 140,
            titleIdeal: 500,
            branchIdeal: 500
        )
        XCTAssertLessThanOrEqual(squeezed.title, SidebarRowNameMetrics.titleMaxWidth)
        XCTAssertGreaterThanOrEqual(squeezed.title, SidebarRowNameMetrics.titleMinWidth)
        XCTAssertLessThanOrEqual(squeezed.branch ?? 0, SidebarRowNameMetrics.branchMaxWidth)
        XCTAssertGreaterThanOrEqual(squeezed.branch ?? 0, SidebarRowNameMetrics.branchMinWidth)
        let total = squeezed.title + SidebarRowNameMetrics.spacing + (squeezed.branch ?? 0)
        XCTAssertEqual(total, 140, accuracy: 0.5)

        // Short values hug their intrinsic size within the floor.
        let short = SidebarRowNameMetrics.widths(
            available: 300,
            titleIdeal: 20,
            branchIdeal: 10
        )
        XCTAssertEqual(short.title, SidebarRowNameMetrics.titleMinWidth)
        XCTAssertEqual(short.branch, SidebarRowNameMetrics.branchMinWidth)

        // A long branch alone cannot push the folder name under its floor.
        let longBranch = SidebarRowNameMetrics.widths(
            available: 120,
            titleIdeal: 70,
            branchIdeal: 400
        )
        XCTAssertGreaterThanOrEqual(longBranch.title, SidebarRowNameMetrics.titleMinWidth)
        XCTAssertGreaterThanOrEqual(longBranch.branch ?? 0, SidebarRowNameMetrics.branchMinWidth)
        XCTAssertLessThanOrEqual(longBranch.branch ?? 0, SidebarRowNameMetrics.branchMaxWidth)

        // No branch (worktree rows): the title still clamps to its range and
        // yields to the available width down to its floor.
        let noBranch = SidebarRowNameMetrics.widths(available: 300, titleIdeal: 500, branchIdeal: nil)
        XCTAssertNil(noBranch.branch)
        XCTAssertEqual(noBranch.title, SidebarRowNameMetrics.titleMaxWidth)
        let tight = SidebarRowNameMetrics.widths(available: 60, titleIdeal: 500, branchIdeal: nil)
        XCTAssertEqual(tight.title, 60)
    }
}
