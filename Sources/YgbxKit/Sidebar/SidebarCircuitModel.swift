import Foundation
import SwiftUI
import AppKit
import CoreGraphics

// MARK: - Palette (matches sidebar-circuit-prototype.html tokens)

enum CircuitTone: String, Equatable, Sendable {
    case amber, violet, cyan, red, mint, green, muted
}

@MainActor
enum CircuitPalette {
    struct ShadowSpec {
        let color: NSColor
        let radius: CGFloat
        let x: CGFloat
        let y: CGFloat
    }

    private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }

    private static func dynamic(_ dark: UInt32, _ light: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return hex(isDark ? dark : light, alpha: alpha)
        }
    }

    private static func dynamicOverlay(_ dark: NSColor, _ light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    /// Ordinary themes' hardcoded appearance-dynamic circuit palette. Kept as
    /// cached `static let`s so switching to an eye-care theme adds no dynamic
    /// NSColor allocation on every body evaluation.
    @MainActor
    private enum Legacy {
        static let projBg = dynamic(0x1A202C, 0xEEF1F7)
        static let projHead = dynamic(0x253045, 0xD9E3F1)
        static let elev = dynamic(0x1C2230, 0xECEEF3)
        static let sel = dynamic(0x1D2534, 0xE7ECF5)
        static let text = dynamic(0xE7EAF0, 0x1A1F2B)
        static let taskText = dynamic(0xD8DDE8, 0x2B3342)
        static let muted = dynamic(0x8D96A8, 0x697286)
        static let amber = dynamic(0xEAB35C, 0xC97900)
        static let violet = dynamic(0xB197FC, 0x7A4DFF)
        static let cyan = dynamic(0x56C2E6, 0x0284C7)
        static let red = dynamic(0xF07575, 0xDC2626)
        static let mint = dynamic(0x4FD1A5, 0x0E9F6E)
        static let green = dynamic(0x52C496, 0x159957)
        static let wire = dynamic(0x333D4F, 0xD3D9E4)
        static let wireLive = dynamic(0x5A6D87, 0x9AA9BD)
        static let wt = dynamic(0x6F94B8, 0x5D84AD)
        static let claude = dynamic(0xD98A6C, 0xC96042)
        static let deepseek = dynamic(0x6C94F2, 0x3B67E8)
        static let codex = dynamic(0x3AB596, 0x0D8F6C)
        static let onAmber = dynamic(0x261800, 0xFFFFFF)

        static let projLine = dynamicOverlay(
            NSColor(white: 1, alpha: 0.09),
            NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.10)
        )
        static let headLine = dynamicOverlay(
            NSColor(white: 1, alpha: 0.09),
            NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.12)
        )
        static let projHl = dynamicOverlay(
            NSColor(white: 1, alpha: 0.07),
            NSColor(white: 1, alpha: 0.85)
        )
        static let groupBg = dynamic(0x181E29, 0xEBEFF6)
        static let groupInsetShadow = dynamicOverlay(
            NSColor(white: 0, alpha: 0.22),
            NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.045)
        )
        static let groupLine = dynamicOverlay(
            NSColor(white: 1, alpha: 0.03),
            NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.03)
        )
        static let taskBg = dynamic(0x1F2634, 0xFFFFFF)
        static let taskSel = dynamic(0x273148, 0xE9EFFB)
        static let taskLine = dynamicOverlay(
            NSColor(white: 1, alpha: 0.072),
            NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.09)
        )

        static let projShadow: [ShadowSpec] = [
            ShadowSpec(color: dynamicOverlay(NSColor(white: 0, alpha: 0.26),
                                             NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.06)),
                       radius: 2, x: 0, y: 1),
            ShadowSpec(color: dynamicOverlay(NSColor(white: 0, alpha: 0.60),
                                             NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.18)),
                       radius: 10, x: 0, y: 7),
        ]
        static let taskShadow: [ShadowSpec] = [
            ShadowSpec(color: dynamicOverlay(NSColor(white: 0, alpha: 0.32),
                                             NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.08)),
                       radius: 2, x: 0, y: 1),
            ShadowSpec(color: dynamicOverlay(NSColor(white: 0, alpha: 0.14),
                                             NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.04)),
                       radius: 6, x: 0, y: 2),
        ]
        static let taskShadowSel: [ShadowSpec] = [
            ShadowSpec(color: dynamicOverlay(NSColor(white: 0, alpha: 0.38),
                                             NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.14)),
                       radius: 5, x: 0, y: 2),
            ShadowSpec(color: dynamicOverlay(NSColor(white: 0, alpha: 0.22),
                                             NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.08)),
                       radius: 11, x: 0, y: 5),
        ]
    }

    /// Active theme's eye-care snapshot. `Theme.resolved` reads the observable
    /// settings model, so every SwiftUI body touching a circuit colour
    /// re-evaluates automatically when the theme changes.
    private static var ec: EyeCarePalette? { Theme.resolved.eyeCarePalette }

    static var projBg: NSColor { ec?.projBg ?? Legacy.projBg }
    static var projHead: NSColor { ec?.projHead ?? Legacy.projHead }
    static var elev: NSColor { ec?.elev ?? Legacy.elev }
    static var sel: NSColor { ec?.sel ?? Legacy.sel }
    static var text: NSColor { ec?.text ?? Legacy.text }
    static var taskText: NSColor { ec?.taskText ?? Legacy.taskText }
    static var muted: NSColor { ec?.muted ?? Legacy.muted }
    static var amber: NSColor { ec?.amber ?? Legacy.amber }
    static var violet: NSColor { ec?.violet ?? Legacy.violet }
    static var cyan: NSColor { ec?.cyan ?? Legacy.cyan }
    static var red: NSColor { ec?.red ?? Legacy.red }
    static var mint: NSColor { ec?.mint ?? Legacy.mint }
    static var green: NSColor { ec?.green ?? Legacy.green }
    static var wire: NSColor { ec?.wire ?? Legacy.wire }
    static var wireLive: NSColor { ec?.wireLive ?? Legacy.wireLive }
    static var wt: NSColor { ec?.wt ?? Legacy.wt }
    // Agent brand hues are identity marks, not chrome — they stay fixed.
    static var claude: NSColor { Legacy.claude }
    static var deepseek: NSColor { Legacy.deepseek }
    static var codex: NSColor { Legacy.codex }
    static var onAmber: NSColor { ec?.onAmber ?? Legacy.onAmber }

    static var projLine: NSColor { ec?.projLine ?? Legacy.projLine }
    static var headLine: NSColor { ec?.headLine ?? Legacy.headLine }
    static var projHl: NSColor { ec?.projHl ?? Legacy.projHl }
    static var groupBg: NSColor { ec?.groupBg ?? Legacy.groupBg }
    static var groupInsetShadow: NSColor { ec?.groupInsetShadow ?? Legacy.groupInsetShadow }
    static var groupLine: NSColor { ec?.groupLine ?? Legacy.groupLine }
    static var taskBg: NSColor { ec?.taskBg ?? Legacy.taskBg }
    static var taskSel: NSColor { ec?.taskSel ?? Legacy.taskSel }
    static var taskLine: NSColor { ec?.taskLine ?? Legacy.taskLine }

    static var projShadow: [ShadowSpec] {
        if let ec { return [
            ShadowSpec(color: ec.shadowColor.withAlphaComponent(0.45), radius: 2, x: 0, y: 1),
            ShadowSpec(color: ec.shadowColor, radius: 10, x: 0, y: 7),
        ] }
        return Legacy.projShadow
    }
    static var taskShadow: [ShadowSpec] {
        if let ec { return [
            ShadowSpec(color: ec.shadowColor.withAlphaComponent(0.55), radius: 2, x: 0, y: 1),
            ShadowSpec(color: ec.shadowColor.withAlphaComponent(0.35), radius: 6, x: 0, y: 2),
        ] }
        return Legacy.taskShadow
    }
    static var taskShadowSel: [ShadowSpec] {
        if let ec { return [
            ShadowSpec(color: ec.shadowColor.withAlphaComponent(0.70), radius: 5, x: 0, y: 2),
            ShadowSpec(color: ec.shadowColor.withAlphaComponent(0.45), radius: 11, x: 0, y: 5),
        ] }
        return Legacy.taskShadowSel
    }

    static func nsColor(for tone: CircuitTone) -> NSColor {
        switch tone {
        case .amber: return amber
        case .violet: return violet
        case .cyan: return cyan
        case .red: return red
        case .mint: return mint
        case .green: return green
        case .muted: return muted
        }
    }

    static func color(for tone: CircuitTone) -> Color { Color(nsColor: nsColor(for: tone)) }

    /// sRGB alpha-over-`base` blend producing an opaque color (the CSS `color-mix(in srgb, ...)` equivalent).
    static func mix(_ fg: NSColor, into base: NSColor, fraction: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            func srgb(_ c: NSColor) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
                let r = c.usingColorSpace(.sRGB) ?? c
                return (r.redComponent, r.greenComponent, r.blueComponent, r.alphaComponent)
            }
            let f = min(1, max(0, fraction))
            let (fr, fgC, fb, fa) = srgb(fg)
            let (br, bg, bb, _) = srgb(base)
            let a = fa * f + (1 - fa * f)
            let r = a > 0 ? (fr * fa * f + br * (1 - fa * f)) / a : br
            let g = a > 0 ? (fgC * fa * f + bg * (1 - fa * f)) / a : bg
            let b = a > 0 ? (fb * fa * f + bb * (1 - fa * f)) / a : bb
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
    }

    /// Profile wash tint ratios over `--task-bg` (CSS `--tint-bg` rules).
    static func tintFraction(for profile: CircuitProfile?, isFocus: Bool, isSelected: Bool = false) -> CGFloat {
        switch profile {
        case .approval: return isSelected ? 0.17 : (isFocus ? 0.15 : 0.12)
        case .question: return isSelected ? 0.13 : 0.09
        case .fail: return isSelected ? 0.15 : 0.11
        case .unread: return isSelected ? 0.11 : 0.07
        case .running, .none: return 0
        }
    }

    static func rowSurface(profile: CircuitProfile?, isFocus: Bool, isSelected: Bool, isHovered: Bool) -> NSColor {
        let base: NSColor
        if isSelected && (profile == nil || profile == .running) {
            base = taskSel
        } else if let profile {
            base = mix(nsColor(for: profile.tone), into: taskBg,
                       fraction: tintFraction(for: profile, isFocus: isFocus, isSelected: isSelected))
        } else {
            base = taskBg
        }
        if isHovered && !(isSelected && (profile == nil || profile == .running)) {
            return mix(text, into: base, fraction: 0.045)
        }
        return base
    }
}

/// Applies a stack of appearance-aware drop shadows (CSS multi-layer `box-shadow` equivalent).
struct CircuitShadowStack: ViewModifier {
    let specs: [CircuitPalette.ShadowSpec]

    @ViewBuilder
    func body(content: Content) -> some View {
        // Two fixed slots (no recursive modifier): SwiftUI's `_viewListCount` would
        // otherwise expand the modifier's body type infinitely at layout time.
        switch specs.count {
        case 1...:
            let first = specs[0]
            if specs.count > 1 {
                let second = specs[1]
                content
                    .shadow(color: Color(nsColor: first.color), radius: first.radius, x: first.x, y: first.y)
                    .shadow(color: Color(nsColor: second.color), radius: second.radius, x: second.x, y: second.y)
            } else {
                content
                    .shadow(color: Color(nsColor: first.color), radius: first.radius, x: first.x, y: first.y)
            }
        default:
            content
        }
    }
}

extension CircuitProfile {
    var tone: CircuitTone {
        switch self {
        case .approval: return .amber
        case .question: return .violet
        case .fail: return .red
        case .unread: return .mint
        case .running: return .cyan
        }
    }
}

// MARK: - Profile & presentation

enum CircuitProfile: String, CaseIterable, Equatable, Hashable, Sendable {
    case approval, question, fail, unread, running

    var tier: Int {
        switch self {
        case .approval, .question: return 0
        case .fail: return 1
        case .unread: return 2
        case .running: return 3
        }
    }

    /// Quota weight on the shared trunk departure grid (prototype `DENSITY_W`). Every active task
    /// still gets a guaranteed 2 slots; urgency decides how the *remaining* grid slots are split,
    /// so approval streams densify while running/unread stay gentle.
    var densityWeight: Double {
        switch self {
        case .approval: return 1.6
        case .fail: return 1.35
        case .question: return 1.15
        case .unread: return 0.85
        case .running: return 0.8
        }
    }

    /// Focus ladder: approval > question > unread failure > unread result; running never seeks focus.
    var focusRank: Int {
        switch self {
        case .approval: return 0
        case .question: return 1
        case .fail: return 2
        case .unread: return 3
        case .running: return -1
        }
    }

    // MARK: Status-mark motion (every non-stationary mark answers its arriving motes)

    /// Arrival ring on the mark: expansion ratio and peak opacity step down with urgency, so
    /// approval stays the loudest ping while running only breathes.
    var markHaloPeakScale: Double {
        switch self {
        case .approval: return 1.85
        case .question: return 1.74
        case .fail: return 1.70
        case .unread: return 1.58
        case .running: return 1.50
        }
    }

    var markHaloPeakAlpha: Double {
        switch self {
        case .approval: return 0.78
        case .question: return 0.60
        case .fail: return 0.58
        case .unread: return 0.46
        case .running: return 0.42
        }
    }

    var markHaloMaxDuration: Double {
        switch self {
        case .approval: return 1.30
        case .question: return 1.22
        case .fail: return 1.16
        case .unread: return 1.02
        case .running: return 0.90
        }
    }

    /// Glyph "charge" beat when a mote lands on the icon: scale punch and highlight overlay peak.
    var markBeatScale: Double {
        switch self {
        case .approval: return 1.12
        case .question, .fail: return 1.10
        case .unread: return 1.08
        case .running: return 1.07
        }
    }

    var markGlowAlpha: Double {
        switch self {
        case .approval: return 0.95
        case .question, .fail: return 0.90
        case .unread: return 0.86
        case .running: return 0.80
        }
    }

    /// Running arcs rotate continuously with the flow (one turn per trunk beat, wall-clock locked).
    var markSpinsContinuously: Bool { self == .running }
}

enum CircuitPillStyle: Equatable {
    case solidAmber, outlinedViolet, softRed, softMint, plainRunning, plainQuiet
}

struct CircuitRowPresentation: Equatable {
    let profile: CircuitProfile?
    let isFocus: Bool
    let stateText: String
    let tone: CircuitTone
    let pillStyle: CircuitPillStyle
    let accentBarWidth: CGFloat
    let showsUnreadDot: Bool
    let markSymbol: String
    let usesRunningArc: Bool

    static func resolve(
        isFailure: Bool,
        isDone: Bool,
        isServing: Bool,
        hasUnread: Bool,
        profile: CircuitProfile?,
        isFocus: Bool
    ) -> CircuitRowPresentation {
        let resolvedProfile: CircuitProfile? = profile
        let label: String
        let tone: CircuitTone
        let markSymbol: String
        switch resolvedProfile {
        case .approval:
            label = SidebarRowStatus.approval.label; tone = .amber; markSymbol = "approval"
        case .question:
            label = SidebarRowStatus.input.label; tone = .violet; markSymbol = "question"
        case .fail:
            label = String(localized: "Run failed", bundle: .ygbxResources); tone = .red; markSymbol = "fail"
        case .unread:
            label = String(localized: "Unread", bundle: .ygbxResources); tone = .mint; markSymbol = "done"
        case .running:
            label = isServing ? SidebarRowStatus.serving.label : SidebarRowStatus.running.label
            tone = .cyan; markSymbol = "running"
        case .none:
            if isFailure {
                label = SidebarRowStatus.failure.label; tone = .red; markSymbol = "fail"
            } else if isDone {
                label = SidebarRowStatus.done.label; tone = .green; markSymbol = "done"
            } else {
                label = SidebarRowStatus.idle.label; tone = .muted; markSymbol = "idle"
            }
        }

        let pillStyle: CircuitPillStyle
        let barWidth: CGFloat
        switch resolvedProfile {
        case .approval: pillStyle = .solidAmber; barWidth = 3
        case .question: pillStyle = .outlinedViolet; barWidth = 2
        case .fail: pillStyle = .softRed; barWidth = 3
        case .unread: pillStyle = .softMint; barWidth = 2
        case .running: pillStyle = .plainRunning; barWidth = 0
        case .none: pillStyle = .plainQuiet; barWidth = 0
        }

        return CircuitRowPresentation(
            profile: resolvedProfile,
            isFocus: isFocus && (resolvedProfile?.focusRank ?? -1) >= 0,
            stateText: label,
            tone: tone,
            pillStyle: pillStyle,
            accentBarWidth: barWidth,
            showsUnreadDot: hasUnread && resolvedProfile != nil,
            markSymbol: markSymbol,
            usesRunningArc: resolvedProfile == .running
        )
    }
}

// MARK: - Circuit model (pure rules, schedule and geometry)

enum SidebarCircuitModel {
    /// All motes ride the wire at one constant speed (prototype `RAIL_SPEED` 46 px/s), so flight time
    /// is exactly the arc length / speed — no cap, no easing. The shared departure grid then keeps a
    /// fixed spatial gap between photons (speed × beat) no matter how long the trunk gets.
    static func flightDurationMs(length: Double) -> Double {
        length / railSpeedPtPerSec * 1000
    }
    /// Geometry in `.tasks` padding-box coordinates (prototype `sidebar-circuit-prototype.html` §2.6):
    /// task card left edge x = 5, trunk centered in the [5, 31] wire gutter at x = 18,
    /// 24pt mark starts at x = 31 and centers at x = 43, title starts at x = 63.
    static let tasksInsetLeading: CGFloat = 5
    static let tasksInsetTrailing: CGFloat = 6
    static let tasksInsetTop: CGFloat = 5
    static let tasksInsetBottom: CGFloat = 9
    static let rowLeadingPad: CGFloat = 26
    static let markSize: CGFloat = 24
    static let glyphSize: CGFloat = 20
    static let trunkXInRowSpace: CGFloat = tasksInsetLeading + 13
    static let iconXInRowSpace: CGFloat = tasksInsetLeading + rowLeadingPad + markSize / 2
    static let maxVisibleTasks = 5
    static let cornerRadiusMax: CGFloat = 9
    /// Shared trunk departure grid (prototype `MIN_TRUNK_BEAT_MS`): 300ms × 46px/s ≈ 13.8px spatial
    /// gap between photons — smaller than the 26px mote sprite, so adjacent photons overlap into one
    /// continuous band and the trunk never shows a break.
    static let minTrunkBeatMs: Double = 300

    /// Snap a laid-out rect to the whole-point grid so SwiftUI's per-pass sub-pixel re-reports
    /// don't change the mote FlightKey and restart the whole stream (the "intermittent flow" root
    /// cause). 1pt routing precision is invisible against 26pt motes.
    static func quantize(_ v: CGFloat) -> CGFloat { v.rounded() }
    static func quantized(_ rect: CGRect) -> CGRect {
        CGRect(x: quantize(rect.minX), y: quantize(rect.minY),
               width: quantize(rect.width), height: quantize(rect.height))
    }
    /// Running-arc spin period (prototype `MARK_SPIN_MS`): one turn per 1.45s, wall-clock locked.
    static let spinBeatMs: Double = 1450
    static let railSpeedPtPerSec: Double = 46
    static let minReadDwellSeconds: TimeInterval = 2.0

    // MARK: Status → profile (stationary vs non-stationary)

    static func profile(
        isAttention: Bool,
        isQuestion: Bool,
        hasFailure: Bool,
        hasUnread: Bool,
        isRunning: Bool,
        isServing: Bool,
        isDone: Bool
    ) -> CircuitProfile? {
        // Serving (常驻运行) always flows like running (hard product rule), unless the user is needed.
        if isAttention { return isQuestion ? .question : .approval }
        if hasFailure { return hasUnread ? .fail : nil }
        if isRunning || isServing { return .running }
        if hasUnread { return .unread }
        return nil
    }

    static func tier(for profile: CircuitProfile?) -> Int {
        guard let profile else { return 4 }
        return profile.tier
    }

    @MainActor
    static func profile(for session: Session) -> CircuitProfile? {
        let activity = SessionActivityReadout(session: session)
        let isAttention = activity.state == .attention
        let isQuestion = isAttention
            && AgentStatusPresentation.attentionKind(from: session.programStatusPhase) == .question
        return profile(
            isAttention: isAttention,
            isQuestion: isQuestion,
            hasFailure: activity.hasFailure,
            hasUnread: session.unseenResultCount > 0,
            isRunning: activity.isRunning,
            isServing: activity.isServing,
            isDone: activity.isDone
        )
    }

    @MainActor
    static func presentation(for session: Session, isFocus: Bool) -> CircuitRowPresentation {
        let activity = SessionActivityReadout(session: session)
        return CircuitRowPresentation.resolve(
            isFailure: activity.hasFailure,
            isDone: activity.isDone,
            isServing: activity.isServing,
            hasUnread: session.unseenResultCount > 0,
            profile: profile(for: session),
            isFocus: isFocus
        )
    }

    /// Stable urgency-tier sort: higher tiers (0..3) float above stationary (4); within a tier the
    /// caller's existing order (respecting native sort mode & pin) is preserved via index tiebreak.
    static func stableTierSortedIndices(tiers: [Int]) -> [Int] {
        tiers.indices.sorted { a, b in
            if tiers[a] != tiers[b] { return tiers[a] < tiers[b] }
            return a < b
        }
    }

    static func focusID(among visibleIDs: [UUID], profiles: [UUID: CircuitProfile?], stableOrder: [UUID]) -> UUID? {
        var bestID: UUID? = nil
        var bestRank = Int.max
        var bestIndex = Int.max
        let indexMap = Dictionary(uniqueKeysWithValues: stableOrder.enumerated().map { ($0.element, $0.offset) })
        for id in visibleIDs {
            guard let profile = profiles[id] ?? nil else { continue }
            let rank = profile.focusRank
            guard rank >= 0 else { continue }
            let idx = indexMap[id] ?? Int.max
            if rank < bestRank || (rank == bestRank && idx < bestIndex) {
                bestID = id
                bestRank = rank
                bestIndex = idx
            }
        }
        return bestID
    }

    // MARK: Header summary (folder badge + icon tint + header wash profile)

    struct HeaderSummary: Equatable {
        let profile: CircuitProfile?
        let badgeText: String
        let tone: CircuitTone
        let isSolidAmber: Bool
        let tooltip: String
    }

    @MainActor
    static func headerSummary(sessions: [Session]) -> HeaderSummary? {
        var approval = 0, question = 0, unreadFail = 0, unreadDone = 0, running = 0
        for session in sessions {
            switch profile(for: session) {
            case .approval: approval += 1
            case .question: question += 1
            case .fail: unreadFail += 1
            case .unread: unreadDone += 1
            case .running: running += 1
            case .none: break
            }
        }
        return headerSummary(approval: approval, question: question, unreadFail: unreadFail, unreadDone: unreadDone, running: running)
    }

    static func headerSummary(approval: Int, question: Int, unreadFail: Int, unreadDone: Int, running: Int) -> HeaderSummary? {
        if approval > 0 {
            return HeaderSummary(
                profile: .approval,
                badgeText: "! \(approval + question)",
                tone: .amber,
                isSolidAmber: true,
                tooltip: String.localizedStringWithFormat(String(localized: "Needs attention %d", bundle: .ygbxResources), approval + question)
                    + " · \(String(localized: "Pending approval", bundle: .ygbxResources)) \(approval)"
                    + " · \(String(localized: "Waiting for input", bundle: .ygbxResources)) \(question)"
            )
        }
        if question > 0 {
            return HeaderSummary(
                profile: .question,
                badgeText: "? \(question)",
                tone: .violet,
                isSolidAmber: false,
                tooltip: "\(String(localized: "Waiting for input", bundle: .ygbxResources)) \(question)"
            )
        }
        if unreadFail > 0 {
            return HeaderSummary(
                profile: .fail,
                badgeText: "× \(unreadFail)",
                tone: .red,
                isSolidAmber: false,
                tooltip: "\(String(localized: "Run failed", bundle: .ygbxResources)) \(unreadFail)"
            )
        }
        if unreadDone > 0 {
            return HeaderSummary(
                profile: .unread,
                badgeText: "● \(unreadDone)",
                tone: .mint,
                isSolidAmber: false,
                tooltip: "\(String(localized: "Unread", bundle: .ygbxResources)) \(unreadDone)"
            )
        }
        if running > 0 {
            return HeaderSummary(
                profile: .running,
                badgeText: String.localizedStringWithFormat(String(localized: "Run %d", bundle: .ygbxResources), running),
                tone: .cyan,
                isSolidAmber: false,
                tooltip: "\(String(localized: "Running", bundle: .ygbxResources)) \(running)"
            )
        }
        return nil
    }

    // MARK: Row time text (running duration / waiting / finished ago)

    enum RowTimeKind {
        case running, waiting, finished
    }

    static func durationText(_ interval: TimeInterval) -> String {
        let totalMinutes = max(1, Int(interval / 60))
        if totalMinutes < 60 {
            return String.localizedStringWithFormat(String(localized: "%d min", bundle: .ygbxResources), totalMinutes)
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours < 24 {
            return minutes > 0
                ? String.localizedStringWithFormat(String(localized: "%d hr %d min", bundle: .ygbxResources), hours, minutes)
                : String.localizedStringWithFormat(String(localized: "%d hr", bundle: .ygbxResources), hours)
        }
        let days = hours / 24
        let remainingHours = hours % 24
        return remainingHours > 0
            ? String.localizedStringWithFormat(String(localized: "%d d %d hr", bundle: .ygbxResources), days, remainingHours)
            : String.localizedStringWithFormat(String(localized: "%d d", bundle: .ygbxResources), days)
    }

    static func agoText(since date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let diff = max(0, now.timeIntervalSince(date))
        if diff < 60 { return String(localized: "now", bundle: .ygbxResources) }
        let minutes = Int(diff / 60)
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if days <= 0 {
            if minutes < 60 {
                return String.localizedStringWithFormat(String(localized: "%d min ago", bundle: .ygbxResources), minutes)
            }
            return String.localizedStringWithFormat(String(localized: "%d hr ago", bundle: .ygbxResources), minutes / 60)
        }
        if days == 1 { return String(localized: "Yesterday", bundle: .ygbxResources) }
        if days < 30 {
            return String.localizedStringWithFormat(String(localized: "%d d ago", bundle: .ygbxResources), days)
        }
        return String.localizedStringWithFormat(String(localized: "%d mo ago", bundle: .ygbxResources), days / 30)
    }

    static func rowTimeText(kind: RowTimeKind, since date: Date, now: Date = Date(), calendar: Calendar = .current) -> String? {
        switch kind {
        case .running:
            return String.localizedStringWithFormat(
                String(localized: "Ongoing %@", bundle: .ygbxResources),
                durationText(now.timeIntervalSince(date))
            )
        case .waiting:
            return String.localizedStringWithFormat(
                String(localized: "Waiting %@", bundle: .ygbxResources),
                durationText(now.timeIntervalSince(date))
            )
        case .finished:
            return agoText(since: date, now: now, calendar: calendar)
        }
    }

    @MainActor
    static func rowTimeText(for session: Session, now: Date = Date(), calendar: Calendar = .current) -> String? {
        let activity = SessionActivityReadout(session: session)
        if activity.isRunning || activity.isServing {
            guard let since = session.runningSince else { return nil }
            return rowTimeText(kind: .running, since: since, now: now, calendar: calendar)
        }
        if activity.state == .attention {
            return rowTimeText(kind: .waiting, since: session.runningSince ?? session.lastActivityAt, now: now, calendar: calendar)
        }
        if activity.hasFailure || activity.isDone {
            return rowTimeText(
                kind: .finished,
                since: session.lastTurnEndedAt ?? activity.completedAt ?? session.lastActivityAt,
                now: now,
                calendar: calendar
            )
        }
        return nil
    }

    // MARK: Model readout helpers (short name + 5-bar effort histogram)

    static func shortModelName(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()

        func dottedNumbers(_ text: String) -> String {
            // Turn digit-dash-digit into digit.dot.digit (4-6 -> 4.6).
            var out = ""
            let chars = Array(text)
            for i in chars.indices {
                if chars[i] == "-", i > 0, i + 1 < chars.count,
                   chars[i - 1].isNumber, chars[i + 1].isNumber {
                    out.append(".")
                } else {
                    out.append(chars[i])
                }
            }
            return out
        }

        func wordsCap(_ text: String) -> String {
            text.split(separator: " ").map { word -> String in
                let str = String(word)
                if str.uppercased() == str { return str }
                return str.prefix(1).uppercased() + str.dropFirst()
            }.joined(separator: " ")
        }

        for (vendor, brand) in [("anthropic/", ""), ("openai/", "GPT-"), ("deepseek/", "DeepSeek ")] where lower.hasPrefix(vendor) {
            let rest = dottedNumbers(String(s.dropFirst(vendor.count))).replacingOccurrences(of: "-", with: " ")
            return (brand + wordsCap(rest)).trimmingCharacters(in: .whitespaces)
        }
        if lower.hasPrefix("claude-") {
            let rest = dottedNumbers(String(s.dropFirst("claude-".count)))
            for fam in ["sonnet", "opus", "haiku"] where rest.lowercased().hasPrefix(fam) {
                let tail = rest.dropFirst(fam.count).trimmingCharacters(in: CharacterSet(charactersIn: "- "))
                return fam.prefix(1).uppercased() + fam.dropFirst() + (tail.isEmpty ? "" : " " + tail)
            }
            return rest.replacingOccurrences(of: "-", with: " ")
        }
        if lower.hasPrefix("gpt-") {
            let rest = dottedNumbers(String(s.dropFirst("gpt-".count))).replacingOccurrences(of: "-", with: " ")
            return "GPT-" + wordsCap(rest)
        }
        if lower.hasPrefix("deepseek-") {
            let rest = dottedNumbers(String(s.dropFirst("deepseek-".count))).replacingOccurrences(of: "-", with: " ")
            return "DeepSeek " + wordsCap(rest)
        }
        return dottedNumbers(s)
    }

    /// Five-bar effort level (1...5, 0 when no effort reported -> all bars dim).
    static func effortLevel(for effort: String?) -> Int {
        guard let effort = effort?.lowercased(), !effort.isEmpty else { return 0 }
        if effort.contains("max") || effort.contains("xhigh") || effort == "ultra" { return 5 }
        if effort.contains("high") { return 4 }
        if effort.contains("medium") || effort == "med" { return 3 }
        if effort.contains("minimal") { return 1 }
        if effort.contains("low") { return 2 }
        if let n = Int(effort), (1...5).contains(n) { return n }
        return 2
    }

    // MARK: Rounded corner geometry (identical to prototype Q fillet + arc-length sampling)

    struct CornerTable: Equatable {
        let radius: Double
        let sampleCount: Int
        let cumulative: [Double]
        let totalArc: Double

        /// Local coordinates: start (0, 0), control (0, R), end (R, R).
        func bezier(t: Double) -> CGPoint {
            let mt = 1 - t
            let r = radius
            return CGPoint(x: t * t * r, y: (2 * mt * t + t * t) * r)
        }

        func localPoint(atCurveArcLength s: Double) -> CGPoint {
            guard s > 0 else { return CGPoint(x: 0, y: 0) }
            guard s < totalArc else { return CGPoint(x: radius, y: radius) }
            var j = 0
            while j < sampleCount - 1 && cumulative[j + 1] < s { j += 1 }
            let denom = max(1e-6, cumulative[j + 1] - cumulative[j])
            let f = (s - cumulative[j]) / denom
            return bezier(t: (Double(j) + f) / Double(sampleCount))
        }
    }

    static func cornerTable(radius: Double, samples: Int = 16) -> CornerTable {
        var cum: [Double] = [0]
        let table = CornerTable(radius: radius, sampleCount: samples, cumulative: [], totalArc: 0)
        var prev = table.bezier(t: 0)
        for j in 1...samples {
            let p = table.bezier(t: Double(j) / Double(samples))
            cum.append(cum[j - 1] + hypot(Double(p.x - prev.x), Double(p.y - prev.y)))
            prev = p
        }
        return CornerTable(radius: radius, sampleCount: samples, cumulative: cum, totalArc: cum[samples])
    }

    static func cornerRadius(yStart: CGFloat, firstActiveIconY: CGFloat) -> CGFloat {
        min(Double(cornerRadiusMax), max(3, Double(firstActiveIconY - yStart) - 7))
    }

    struct KeyframeSample: Equatable {
        let x: CGFloat
        let y: CGFloat
        let opacity: CGFloat
        let offset: Double
    }

    /// Arc-length parameterized curve keyframes: straight trunk → Q corner arc → horizontal branch.
    static func flightSamples(
        yStart: CGFloat,
        iconY: CGFloat,
        iconX: CGFloat,
        trunkX: CGFloat,
        radius: CGFloat,
        flyFraction: Double,
        corner: CornerTable
    ) -> [KeyframeSample] {
        let Lv = Double(iconY - radius - yStart)
        let Lh = Double(iconX - (trunkX + radius))
        let Lc = corner.totalArc
        let L = Lv + Lc + Lh
        guard L > 0 else { return [] }

        func pos(at s: Double) -> CGPoint {
            if s <= Lv { return CGPoint(x: trunkX, y: yStart + CGFloat(s)) }
            if s <= Lv + Lc {
                let p = corner.localPoint(atCurveArcLength: s - Lv)
                return CGPoint(x: trunkX + p.x, y: (iconY - radius) + p.y)
            }
            return CGPoint(x: trunkX + radius + CGFloat(s - Lv - Lc), y: iconY)
        }

        let dIn = min(8, Lv * 0.45)
        let dOut = L - min(8, Lh * 0.45)
        var lengths: [(s: Double, o: CGFloat)] = [(0, 0), (dIn, 1)]
        // Keep the trail at full length on the straight part of long routes.
        if Lv > 46 {
            lengths.append((23, 1))
            lengths.append((Lv - 14, 1))
        }
        lengths.append((Lv, 1))
        for j in 1..<corner.sampleCount {
            lengths.append((Lv + corner.cumulative[j], 1))
        }
        lengths.append((Lv + Lc, 1))
        lengths.append((dOut, 1))
        lengths.append((L, 0))

        let safeFly = min(0.995, max(0.05, flyFraction))
        var out: [KeyframeSample] = []
        for (idx, sp) in lengths.enumerated() {
            let p = pos(at: sp.s)
            let prevOffset = out.last?.offset ?? 0
            let rawU = (min(max(sp.s, 0), L) / L) * safeFly
            let u: Double
            if idx == 0 {
                u = 0
            } else if idx == lengths.count - 1 {
                u = max(prevOffset, safeFly)
            } else {
                u = min(0.99, max(prevOffset, rawU))
            }
            out.append(KeyframeSample(x: p.x, y: p.y, opacity: sp.o, offset: u))
        }
        out.append(KeyframeSample(x: trunkX, y: yStart, opacity: 0, offset: 1))
        return out
    }

    /// Piecewise-linear sample along `flightSamples` for keyframe fraction `u` (`0...1`).
    static func pointOnFlight(atOffset u: Double, samples: [KeyframeSample]) -> CGPoint {
        guard let first = samples.first, let last = samples.last else { return .zero }
        if u <= first.offset { return CGPoint(x: first.x, y: first.y) }
        if samples.count >= 2 {
            for i in 0..<(samples.count - 1) {
                let a = samples[i], b = samples[i + 1]
                if u <= b.offset, b.offset > a.offset {
                    let t = (u - a.offset) / (b.offset - a.offset)
                    return CGPoint(x: a.x + CGFloat(t) * (b.x - a.x), y: a.y + CGFloat(t) * (b.y - a.y))
                }
            }
        }
        return CGPoint(x: last.x, y: last.y)
    }

    /// Total flight arc length (px).
    static func flightLength(Lv: Double, Lc: Double, Lh: Double) -> Double { Lv + Lc + Lh }

    // MARK: Shared trunk beat grid (continuous multi-mote flow, 1:1 with prototype §2)

    struct SlotPlan: Equatable {
        let K: Int
        let TflyMs: Double
        /// Group cycle length; identical for every task so all streams interleave on one grid.
        let periodMs: Double
        /// Departure offsets (ms, within `periodMs`) for the K pooled motes — each one is an exact
        /// multiple of `trunkBeatMs`, ascending.
        let startMs: [Double]
        /// Arrival offsets (ms, within `periodMs`) for every mote — sorted.
        let arrLocals: [Double]
        let minArrGapMs: Double
        let twWashMs: Double
        /// Paced subset of `arrLocals` (≥ `reactionCadenceMs × speed`) driving the row-level
        /// reactions (wash/ripple/halo/beat/edge). On a dense single-task stream every 300ms slot
        /// still carries a mote, but reactions fire at a readable cadence instead of piling up
        /// overlapping rings/bands; on sparse multi-task streams every arrival reacts (stride 1).
        let reactionArrLocals: [Double]
        let reactionMinGapMs: Double

        var reactionCount: Int { reactionArrLocals.count }
    }

    struct TrunkSchedule: Equatable {
        /// Wall-clock beat for the running-arc spin (shared across rows, not the mote grid).
        let beatMs: Double
        /// Shared trunk departure grid step (`P / N`); every mote's `startMs` is a multiple of it.
        let trunkBeatMs: Double
        /// Shared cycle length `P = N × trunkBeatMs` (0 when nothing flows).
        let periodMs: Double
        /// `CircuitFlowSpeed.durationScale` — lets renderers scale auxiliary cycles (sprite frames)
        /// with the same tempo as the grid.
        let speedScale: Double
        let plans: [UUID: SlotPlan]

        static let empty = TrunkSchedule(
            beatMs: SidebarCircuitModel.spinBeatMs,
            trunkBeatMs: SidebarCircuitModel.minTrunkBeatMs,
            periodMs: 0,
            speedScale: 1,
            plans: [:]
        )
    }

    struct ScheduleInput {
        let id: UUID
        let profile: CircuitProfile
        let L: Double
    }

    struct ScheduleBundle: Equatable {
        let schedule: TrunkSchedule
        let radius: CGFloat
        let corner: CornerTable
    }

    static func computeScheduleBundle(
        yStart: CGFloat = 0,
        rows: [(id: UUID, profile: CircuitProfile?, rect: CGRect, iconXRel: CGFloat)],
        trunkX: CGFloat = SidebarCircuitModel.trunkXInRowSpace,
        speed: CircuitFlowSpeed = .standard
    ) -> ScheduleBundle {
        let ordered = rows.sorted { $0.rect.midY < $1.rect.midY }
        let active = ordered.filter { $0.profile != nil }
        // The dashed base wire branches to every visible task, so the fillet radius converges on the
        // first visible branch (not the first active one).
        let r: CGFloat = ordered.isEmpty ? cornerRadiusMax : cornerRadius(yStart: yStart, firstActiveIconY: ordered[0].rect.midY)
        let corner = cornerTable(radius: Double(r))
        var inputs: [ScheduleInput] = []
        for a in active {
            guard let prof = a.profile else { continue }
            let Lv = Double(a.rect.midY - r - yStart)
            let Lh = Double(a.rect.minX + a.iconXRel - (trunkX + r))
            let L = max(30, flightLength(Lv: Lv, Lc: corner.totalArc, Lh: Lh))
            inputs.append(.init(id: a.id, profile: prof, L: L))
        }
        return ScheduleBundle(schedule: computeSchedule(inputs: inputs, speed: speed), radius: r, corner: corner)
    }

    /// Grid slot ceiling when a long trunk forces the beat to stretch (prototype: `+200 / 32`).
    /// 32 keeps the default 5-row folder (longest flight ≈ 6s) on the 300ms grid, so the trunk
    /// stream never thins out into spaced pulses; only very tall expanded lists stretch the beat.
    static let trunkSlotCeiling: Int = 32
    static let trunkSlotFloor: Int = 12
    static let trunkTailMarginMs: Double = 200
    /// Wash sweep duration bounds (prototype `TwWash = clamp(minArrGap × 0.95, 900, 1500)`).
    static let minWashMs: Double = 900
    static let maxWashMs: Double = 1500
    /// Minimum spacing between row-level reactions (wash band, ripple, halo, mark beat, edge glow).
    /// Keeps the sweep/ripple windows from overlapping when a single task owns every 300ms slot.
    static let reactionCadenceMs: Double = 900

    /// Greedy cyclic thinning: keep the first arrival, then the next one at least `targetGapMs`
    /// later, dropping trailing picks that would leave a short wrap-around gap. Deterministic and
    /// always returns at least one arrival when `arrLocals` is non-empty.
    static func pacedArrivals(_ arrLocals: [Double], periodMs: Double, targetGapMs: Double) -> [Double] {
        let sorted = arrLocals.sorted()
        guard sorted.count > 1, targetGapMs > 0 else { return sorted }
        var picked: [Double] = [sorted[0]]
        for a in sorted.dropFirst() where a - picked[picked.count - 1] >= targetGapMs - 1e-9 {
            picked.append(a)
        }
        while picked.count > 1, (picked[0] + periodMs) - picked[picked.count - 1] < targetGapMs - 1e-9 {
            picked.removeLast()
        }
        return picked
    }

    static func cyclicMinGapMs(_ arrLocals: [Double], periodMs: Double) -> Double {
        guard arrLocals.count > 1 else { return periodMs }
        var minGap = periodMs
        for idx in arrLocals.indices {
            let next = arrLocals[(idx + 1) % arrLocals.count] + (idx == arrLocals.count - 1 ? periodMs : 0)
            minGap = min(minGap, next - arrLocals[idx])
        }
        return minGap
    }

    /// Continuous trunk flow (prototype §2 主干调度): every active task departs on one shared beat
    /// grid of `N` slots per cycle `P`; the slots are fully partitioned across tasks (2 guaranteed
    /// each + urgency-weighted remainder via largest-remainder), then interleaved with smooth
    /// weighted round-robin. Because all motes ride at the same constant speed and every slot is
    /// taken, the trunk carries an unbroken photon stream (spacing = speed × beat, never a gap),
    /// while each mote still flies its own route trunk → branch → icon and dies on arrival.
    /// `speed` scales the whole timeline (flight, grid beat, wash, spin) — spacing and per-task
    /// concurrency stay identical across tiers; only the tempo changes.
    static func computeSchedule(inputs: [ScheduleInput], speed: CircuitFlowSpeed = .standard) -> TrunkSchedule {
        guard !inputs.isEmpty else { return .empty }
        let scale = speed.durationScale
        let M = inputs.count
        let tFlights = inputs.map { flightDurationMs(length: $0.L) * scale }
        let maxTfly = tFlights.max() ?? 0

        // Stretch the beat for long trunks so one mote finishes before its slot recycles, keeping
        // the pooled layer count bounded (N ≈ 12…16).
        var beatMs = max(minTrunkBeatMs * scale, (maxTfly + trunkTailMarginMs * scale) / Double(trunkSlotCeiling))
        beatMs = (beatMs * 100).rounded() / 100
        let N = max(trunkSlotFloor, 3 * M, Int(((maxTfly + trunkTailMarginMs * scale) / beatMs).rounded(.up)))
        var P = (Double(N) * beatMs * 100).rounded() / 100
        beatMs = P / Double(N) // exact division of the cycle

        // Quotas: 2 per task minimum, remaining slots by largest-remainder on urgency weights.
        let weights = inputs.map { $0.profile.densityWeight }
        let sumW = weights.reduce(0, +)
        let rem = N - 2 * M
        var quotas = [Int](repeating: 2, count: M)
        var remainders: [(i: Int, frac: Double)] = []
        for i in 0..<M {
            let exact = Double(rem) * weights[i] / sumW
            let whole = Int(exact.rounded(.down))
            quotas[i] += whole
            remainders.append((i, exact - Double(whole)))
        }
        remainders.sort { $0.frac > $1.frac }
        var assigned = quotas.reduce(0, +)
        var k = 0
        while assigned < N, k < remainders.count {
            quotas[remainders[k].i] += 1
            assigned += 1
            k += 1
        }

        // Smooth weighted round-robin: spread each task's K_i slots evenly over 0..<N so different
        // tasks' photons interleave uniformly down the trunk. Every slot belongs to exactly one task.
        var scores = [Int](repeating: 0, count: M)
        var slotsByTask = Array(repeating: [Int](), count: M)
        for s in 0..<N {
            var pick = 0
            for j in 0..<M {
                scores[j] += quotas[j]
                if scores[j] > scores[pick] { pick = j }
            }
            scores[pick] -= N
            slotsByTask[pick].append(s)
        }

        var plans: [UUID: SlotPlan] = [:]
        for (i, input) in inputs.enumerated() {
            let Tfly = tFlights[i]
            let startMs = slotsByTask[i].sorted().map { Double($0) * beatMs }
            let arrLocals = startMs.map { ($0 + Tfly).truncatingRemainder(dividingBy: P) }.sorted()
            let minGap = cyclicMinGapMs(arrLocals, periodMs: P)
            let twWash = max(minWashMs * scale, min(maxWashMs * scale, minGap * 0.95))
            let reactionArr = pacedArrivals(arrLocals, periodMs: P, targetGapMs: reactionCadenceMs * scale)
            let reactionMinGap = cyclicMinGapMs(reactionArr, periodMs: P)
            plans[input.id] = SlotPlan(
                K: quotas[i],
                TflyMs: Tfly,
                periodMs: P,
                startMs: startMs,
                arrLocals: arrLocals,
                minArrGapMs: minGap,
                twWashMs: twWash,
                reactionArrLocals: reactionArr,
                reactionMinGapMs: reactionMinGap
            )
        }
        return TrunkSchedule(beatMs: spinBeatMs * scale, trunkBeatMs: beatMs, periodMs: P, speedScale: scale, plans: plans)
    }

    // MARK: Wire path (single trunk + rounded Q branches)

    /// Builds the single trunk + branch `CGPath` in top-left coordinates (caller layer sets `isGeometryFlipped = true`).
    /// Returns nil when `activeBranches` is empty. The tree layer calls this twice: once with every visible
    /// row for the static dashed base wire, and once with the non-stationary rows for the solid live wire.
    static func circuitWirePath(yStart: CGFloat, trunkX: CGFloat, activeBranches: [(iconY: CGFloat, iconX: CGFloat)], radius: CGFloat) -> CGPath? {
        guard !activeBranches.isEmpty else { return nil }
        let sorted = activeBranches.sorted { $0.iconY < $1.iconY }
        let path = CGMutablePath()
        let lastY = sorted.last!.iconY - radius
        path.move(to: CGPoint(x: trunkX, y: yStart))
        path.addLine(to: CGPoint(x: trunkX, y: max(yStart, lastY)))
        for b in sorted {
            let yc = b.iconY - radius
            path.move(to: CGPoint(x: trunkX, y: yc))
            path.addQuadCurve(to: CGPoint(x: trunkX + radius, y: b.iconY), control: CGPoint(x: trunkX, y: b.iconY))
            path.addLine(to: CGPoint(x: b.iconX, y: b.iconY))
        }
        return path
    }
}

// MARK: - Urgency order & defer-on-read state machine (pure, 1:1 with prototype)

/// Mirrors prototype `handleStateChange` / `sortProjectIds` / `settleDeferredOrders` / `setSelected`.
/// Pure value type: unit tests drive every transition without timers or views.
struct CircuitOrderBook: Equatable, Sendable {
    var selectedId: UUID?
    private(set) var orders: [UUID: [UUID]] = [:] // projectId -> displayed task IDs
    private(set) var tiers: [UUID: [UUID: Int]] = [:] // projectId -> taskId -> tier
    private(set) var deferAnchors: [UUID: UUID] = [:] // projectId -> anchor taskId
    private(set) var pinnedIDs: [UUID: Set<UUID>] = [:] // projectId -> pinned task IDs

    /// A tier change no longer reshuffles the list on the spot: the on-screen order
    /// freezes and the target order waits here until it has held for the whole
    /// settle window. If the states flip back before then, the pending move is
    /// dropped silently and the rows never jump at all.
    struct PendingOrdering: Equatable, Sendable {
        var target: [UUID]
        var due: Date
    }
    private(set) var pending: [UUID: PendingOrdering] = [:] // projectId -> armed move
    private(set) var lastMoveAt: [UUID: Date] = [:] // projectId -> last committed reorder

    /// How long a new order must stay unchanged before rows actually move.
    static let orderSettleDelay: TimeInterval = 1.5
    /// Minimum gap between two committed moves of one project. Delays alone still
    /// let alternating events (A tops, then B tops, 2s apart) churn the list —
    /// the cooldown caps the rate so the top slot settles.
    static let orderMoveCooldown: TimeInterval = 3.0

    /// Earliest armed deadline, so the coordinator knows when to wake up.
    var nextPendingDeadline: Date? { pending.values.map(\.due).min() }

    /// Prototype `sortProjectIds`: pinned rows lead their project ahead of the urgency ladder
    /// (`pinned` → `tier` → `order`). `baseIDs` is already pinned-first from `SidebarListRules.sortTasks`,
    /// so each bucket keeps the caller's native order while unpinned actionable rows float by tier.
    static func orderedIDs(baseIDs: [UUID], tiers: [UUID: Int], pinnedIDs: Set<UUID> = []) -> [UUID] {
        let pinned = baseIDs.filter { pinnedIDs.contains($0) }
        let unpinned = baseIDs.filter { !pinnedIDs.contains($0) }
        let unpinnedTiers = unpinned.map { tiers[$0] ?? 4 }
        let sortedUnpinned = SidebarCircuitModel.stableTierSortedIndices(tiers: unpinnedTiers).map { unpinned[$0] }
        return pinned + sortedUnpinned
    }

    /// Non-mutating display order for a project.
    ///
    /// The view computes live tiers on every body pass, but `noteTiers` only runs
    /// afterwards (`.task(id:)`), so the read side must hold the frozen order
    /// itself whenever a tier change is in flight: a pending move is armed, or the
    /// live tiers already differ from the last synced ones. Without the second
    /// condition the rows would teleport for one frame before the book catches up.
    func displayedIDs(
        projectId: UUID,
        baseIDs: [UUID],
        tiers newTiers: [UUID: Int],
        pinnedIDs newPinned: Set<UUID>? = nil
    ) -> [UUID] {
        let pinned = newPinned ?? pinnedIDs[projectId] ?? []
        let sorted = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)
        let tierChurn = tiers[projectId].map { $0 != newTiers } ?? false
        guard deferAnchors[projectId] != nil || pending[projectId] != nil || tierChurn else {
            return sorted
        }
        let frozen = orders[projectId] ?? sorted
        // Preserve frozen relative order for surviving tasks; insert brand-new tasks in sorted slots.
        // An explicit pin always leads, even while a read-defer anchor is active.
        let baseSet = Set(baseIDs)
        var result = frozen.filter { baseSet.contains($0) }
        if !pinned.isEmpty {
            let pinnedInBase = baseIDs.filter { pinned.contains($0) }
            result = pinnedInBase + result.filter { !pinned.contains($0) }
        }
        let present = Set(result)
        for id in sorted where !present.contains(id) {
            // Insert after the preceding sorted neighbour that is already present.
            if let idx = sorted.firstIndex(of: id) {
                var insertAt = result.endIndex
                for prev in sorted[..<idx].reversed() {
                    if let pos = result.firstIndex(of: prev) {
                        insertAt = result.index(after: pos)
                        break
                    }
                }
                result.insert(id, at: insertAt)
            }
        }
        return result
    }

    /// Prototype `handleStateChange` tier-diff semantics for one project.
    ///
    /// Tier-driven reshuffles are *armed*, not applied: the rows keep their
    /// on-screen slots until the target order has held for `orderSettleDelay`,
    /// and consecutive moves of one project are spaced by `orderMoveCooldown`.
    /// Flapping states (approval → running → quiet within seconds) cancel out
    /// instead of dragging the same row up and down the list.
    mutating func noteTiers(
        projectId: UUID,
        baseIDs: [UUID],
        newTiers: [UUID: Int],
        selectedId: UUID?,
        changedIDs: Set<UUID>? = nil,
        pinnedIDs newPinned: Set<UUID>? = nil,
        now: Date = Date()
    ) {
        self.selectedId = selectedId
        let previous = tiers[projectId] ?? [:]
        let previousPinned = pinnedIDs[projectId] ?? []
        let pinned = newPinned ?? previousPinned
        let beforeOrder = orders[projectId] ?? Self.orderedIDs(
            baseIDs: baseIDs, tiers: previous.isEmpty ? newTiers : previous, pinnedIDs: previousPinned
        )
        let changed: Set<UUID>
        if let changedIDs {
            changed = changedIDs
        } else {
            changed = Set(baseIDs.filter { id in
                guard let prev = previous[id] else { return false } // brand-new task doesn't reshuffle others
                return prev != (newTiers[id] ?? 4)
            })
        }
        tiers[projectId] = newTiers
        pinnedIDs[projectId] = pinned
        let sorted = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)

        if pinned != previousPinned {
            // Explicit pin/unpin: prototype `pinTask` sorts immediately and releases deferOrder.
            orders[projectId] = sorted
            deferAnchors.removeValue(forKey: projectId)
            pending.removeValue(forKey: projectId)
            return
        }

        // Rows appearing or leaving are structural (a new task, a filter change):
        // they must show up right away — only pure re-shuffles get the settle window.
        if !beforeOrder.isEmpty, Set(baseIDs) != Set(beforeOrder) {
            pending.removeValue(forKey: projectId)
            orders[projectId] = deferAnchors[projectId] == nil
                ? sorted
                : displayedIDs(projectId: projectId, baseIDs: baseIDs, tiers: newTiers)
            return
        }

        if !changed.isEmpty {
            let selectionInProject = selectedId.map { baseIDs.contains($0) } ?? false
            if selectionInProject {
                // Freeze the exact order currently on screen (DOM order before tier change).
                orders[projectId] = beforeOrder
                deferAnchors[projectId] = selectedId
                return
            } else if deferAnchors[projectId] == nil {
                scheduleMove(projectId: projectId, target: sorted, holding: beforeOrder, now: now)
                return
            }
        }
        orders[projectId] = displayedIDs(projectId: projectId, baseIDs: baseIDs, tiers: newTiers)
    }

    /// Explicitly records a state change on `taskId` (prototype passes `tierChanged: true` on 2s read).
    mutating func noteExplicitStateChange(
        projectId: UUID,
        baseIDs: [UUID],
        newTiers: [UUID: Int],
        selectedId: UUID?,
        tierChanged: Bool,
        taskId: UUID,
        preTiers: [UUID: Int]? = nil,
        pinnedIDs newPinned: Set<UUID>? = nil,
        now: Date = Date()
    ) {
        self.selectedId = selectedId
        let oldMap = preTiers ?? tiers[projectId] ?? [:]
        let previousPinned = pinnedIDs[projectId] ?? []
        let pinned = newPinned ?? previousPinned
        let beforeOrder = orders[projectId] ?? Self.orderedIDs(baseIDs: baseIDs, tiers: oldMap, pinnedIDs: previousPinned)
        tiers[projectId] = newTiers
        pinnedIDs[projectId] = pinned
        let sorted = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)

        if pinned != previousPinned {
            orders[projectId] = sorted
            deferAnchors.removeValue(forKey: projectId)
            pending.removeValue(forKey: projectId)
            return
        }

        if tierChanged {
            if selectedId.map({ baseIDs.contains($0) }) == true {
                orders[projectId] = beforeOrder
                deferAnchors[projectId] = selectedId
            } else if deferAnchors[projectId] == nil {
                scheduleMove(projectId: projectId, target: sorted, holding: beforeOrder, now: now)
            } else {
                orders[projectId] = displayedIDs(projectId: projectId, baseIDs: baseIDs, tiers: newTiers)
            }
        } else {
            orders[projectId] = displayedIDs(projectId: projectId, baseIDs: baseIDs, tiers: newTiers)
        }
        _ = taskId
    }

    /// Freeze the current order and arm (or re-arm) the move to `target`. A target
    /// that flips back to the on-screen order cancels silently — the rows never move.
    private mutating func scheduleMove(
        projectId: UUID,
        target: [UUID],
        holding current: [UUID],
        now: Date
    ) {
        if target == current {
            pending.removeValue(forKey: projectId)
            orders[projectId] = current
            return
        }
        var due = now.addingTimeInterval(Self.orderSettleDelay)
        if let last = lastMoveAt[projectId] {
            due = max(due, last.addingTimeInterval(Self.orderMoveCooldown))
        }
        pending[projectId] = PendingOrdering(target: target, due: due)
        orders[projectId] = current
    }

    /// Commit every armed move whose settle window elapsed. Returns true when rows moved.
    @discardableResult
    mutating func applyPendingOrders(now: Date) -> Bool {
        var applied = false
        for (pid, entry) in Array(pending) where entry.due <= now {
            orders[pid] = entry.target
            lastMoveAt[pid] = now
            pending.removeValue(forKey: pid)
            applied = true
        }
        return applied
    }

    /// Prototype `settleDeferredOrders(exceptTaskId:)`.
    mutating func settleDeferredOrders(exceptTaskId: UUID?) {
        for pid in deferAnchors.keys where deferAnchors[pid] != exceptTaskId {
            deferAnchors.removeValue(forKey: pid)
        }
    }

    /// Drop one project's frozen order (e.g. an explicit pin reorder while the row is still selected).
    mutating func clearDeferredOrder(projectId: UUID) {
        deferAnchors.removeValue(forKey: projectId)
    }

    /// Prototype `setSelected(id)` (without DOM side-effects).
    mutating func setSelected(_ newId: UUID?, projectTiers: [UUID: [UUID: Int]]? = nil) {
        settleDeferredOrders(exceptTaskId: newId)
        selectedId = newId
        if let projectTiers {
            for (pid, tMap) in projectTiers where deferAnchors[pid] == nil {
                tiers[pid] = tMap
                pending.removeValue(forKey: pid)
                orders[pid] = Self.orderedIDs(
                    baseIDs: orders[pid] ?? Array(tMap.keys),
                    tiers: tMap,
                    pinnedIDs: pinnedIDs[pid] ?? []
                )
            }
        }
    }
}

// MARK: - Flat-list order stabilizer (folders / 会话 dimension)

/// Holds a flat id list (folders in the sidebar, entries in the 会话 dimension)
/// steady against short-lived churn. Same contract as `CircuitOrderBook`'s armed
/// moves, for the one list shape it does not cover: no tiers, just "the sort key
/// says a different order than what is on screen".
///
/// Pure reorder → freeze and arm; the move commits only after the target order
/// held for `settleDelay`, and two commits are spaced by `moveCooldown` so a
/// busy event stream cannot make the top slot ping-pong. Membership changes
/// (folder added/removed, filter narrowing) pass through immediately — hiding
/// those reads as a bug, not as smoothness.
struct SidebarOrderStabilizer: Equatable, Sendable {
    private(set) var committed: [UUID] = []
    private(set) var pendingTarget: [UUID]?
    private(set) var pendingDue: Date?
    private(set) var lastMoveAt: Date?

    static let settleDelay: TimeInterval = 1.5
    static let moveCooldown: TimeInterval = 3.0

    /// What the list should draw right now.
    func display(_ computed: [UUID]) -> [UUID] {
        guard pendingTarget != nil || computed != committed else { return computed }
        guard !committed.isEmpty, Set(computed) == Set(committed) else { return computed }
        return committed
    }

    /// Records the latest computed order (call from a `.task(id:)`, never from body).
    mutating func sync(_ computed: [UUID], now: Date) {
        if computed == committed {
            pendingTarget = nil
            pendingDue = nil
            return
        }
        if committed.isEmpty || Set(computed) != Set(committed) {
            // First paint or a membership change (folder added / removed / filtered):
            // pass through. Not a churn "move", so the cooldown does not start here.
            committed = computed
            pendingTarget = nil
            pendingDue = nil
            return
        }
        var due = now.addingTimeInterval(Self.settleDelay)
        if let last = lastMoveAt {
            due = max(due, last.addingTimeInterval(Self.moveCooldown))
        }
        pendingTarget = computed
        pendingDue = due
    }

    /// Commit the armed move once its window elapsed. Returns true when the order moved.
    @discardableResult
    mutating func applyPending(now: Date) -> Bool {
        guard let target = pendingTarget, let due = pendingDue, due <= now else { return false }
        committed = target
        pendingTarget = nil
        pendingDue = nil
        lastMoveAt = now
        return true
    }
}
