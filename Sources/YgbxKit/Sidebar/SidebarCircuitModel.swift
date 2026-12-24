import Foundation
import SwiftUI
import AppKit
import CoreGraphics

// MARK: - Palette (matches sidebar-circuit-prototype.html tokens)

enum CircuitTone: String, Equatable, Sendable {
    case amber, violet, cyan, red, mint, green, muted
}

enum CircuitPalette {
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

    static let projBg = dynamic(0x1A202C, 0xFFFFFF)
    static let projHead = dynamic(0x202836, 0xF1F4F9)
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
    static let projLine = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1, alpha: 0.09) : NSColor(srgbRed: 18/255, green: 24/255, blue: 38/255, alpha: 0.10)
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

    /// Profile wash tint ratios (CSS `--tint-bg` rules).
    static func tintFraction(for profile: CircuitProfile?, isFocus: Bool) -> CGFloat {
        switch profile {
        case .approval: return isFocus ? 0.14 : 0.11
        case .question: return 0.08
        case .fail: return 0.10
        case .unread: return 0.06
        case .running, .none: return 0
        }
    }

    static func rowSurface(profile: CircuitProfile?, isFocus: Bool, isSelected: Bool, isHovered: Bool) -> NSColor {
        if let profile {
            var base = mix(nsColor(for: profile.tone), into: projBg, fraction: tintFraction(for: profile, isFocus: isFocus))
            if isHovered { base = mix(elev, into: base, fraction: 0.45) }
            return base
        }
        if isSelected { return sel }
        if isHovered { return mix(elev, into: projBg, fraction: 0.6) }
        return projBg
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

    /// Motes that must be in flight at any instant on this task's own wire. Every non-stationary
    /// task runs its own continuous stream (urgent profiles denser); streams never starve each other.
    var flowConcurrent: Int {
        switch self {
        case .approval: return 3
        case .question: return 3
        case .fail: return 3
        case .unread: return 2
        case .running: return 2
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
    static func flightDurationMs(length: Double) -> Double {
        min(1050, 420 + length * 3)
    }
    static let trunkXInRowSpace: CGFloat = 12
    static let maxVisibleTasks = 5
    static let cornerRadiusMax: CGFloat = 9
    static let minTrunkBeatMs: Double = 1450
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
                tooltip: "\(String(localized: "Pending approval", bundle: .ygbxResources)) \(approval) · \(String(localized: "Waiting for input", bundle: .ygbxResources)) \(question)"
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

    // MARK: Folder header meta (new-task badge)

    /// Tasks created within this window count toward the folder head's `+n` badge.
    static let newTaskWindow: TimeInterval = 24 * 3600

    static func newTaskCount(createdAt dates: [Date], now: Date = Date()) -> Int {
        dates.filter { date in
            let age = now.timeIntervalSince(date)
            return age >= 0 && age < newTaskWindow
        }.count
    }

    @MainActor
    static func newTaskCount(sessions: [Session], now: Date = Date()) -> Int {
        newTaskCount(createdAt: sessions.map(\.createdAt), now: now)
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

        let safeFly = min(0.96, max(0.05, flyFraction))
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

    // MARK: Per-task flow schedule (independent streams, multi-mote concurrency)

    struct SlotPlan: Equatable {
        let K: Int
        let TflyMs: Double
        /// This task's own cycle length; departures repeat every `periodMs / K`.
        let periodMs: Double
        /// Departure offsets (ms, within `periodMs`) for the K pooled motes, ascending.
        let startMs: [Double]
        let arrLocals: [Double]
        let minArrGapMs: Double
        let twWashMs: Double
    }

    struct TrunkSchedule: Equatable {
        /// Wall-clock beat for the running-arc spin (shared across rows, not the mote schedule).
        let beatMs: Double
        let plans: [UUID: SlotPlan]

        static let empty = TrunkSchedule(beatMs: SidebarCircuitModel.minTrunkBeatMs, plans: [:])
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
        trunkX: CGFloat = 12,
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

    /// Departures closer than this strobe; farther apart than this the stream looks sparse.
    /// 240ms keeps even the shortest flight (≈510ms) carrying at least two motes at once.
    static let minFlowGapMs: Double = 240
    static let maxFlowGapMs: Double = 900
    static let maxMotesPerTask: Int = 5

    /// Every non-stationary task gets its own independent, self-repeating mote stream: departures
    /// are evenly spaced by `gap` and the pooled mote count `K` guarantees `flowConcurrent` motes
    /// are in flight on that task's wire at all times. Task density no longer dilutes other tasks.
    /// `speed` scales the whole timeline (flight, gap, wash and the running-arc beat) so mote
    /// concurrency stays identical across speed tiers — only the flow tempo changes.
    static func computeSchedule(inputs: [ScheduleInput], speed: CircuitFlowSpeed = .standard) -> TrunkSchedule {
        guard !inputs.isEmpty else { return .empty }
        let scale = speed.durationScale
        var plans: [UUID: SlotPlan] = [:]
        for input in inputs {
            let Tfly = flightDurationMs(length: input.L) * scale
            let gap = min(maxFlowGapMs * scale, max(minFlowGapMs * scale, Tfly / Double(input.profile.flowConcurrent)))
            let K = min(maxMotesPerTask, max(2, Int(ceil(Tfly / gap)) + 1))
            let period = Double(K) * gap
            let startMs = (0..<K).map { Double($0) * gap }
            let arrLocals = startMs.map { ($0 + Tfly).truncatingRemainder(dividingBy: period) }.sorted()
            plans[input.id] = SlotPlan(
                K: K,
                TflyMs: Tfly,
                periodMs: period,
                startMs: startMs,
                arrLocals: arrLocals,
                minArrGapMs: gap,
                twWashMs: min(1100 * scale, gap * 0.85)
            )
        }
        return TrunkSchedule(beatMs: minTrunkBeatMs * scale, plans: plans)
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
    func displayedIDs(
        projectId: UUID,
        baseIDs: [UUID],
        tiers newTiers: [UUID: Int],
        pinnedIDs newPinned: Set<UUID>? = nil
    ) -> [UUID] {
        let pinned = newPinned ?? pinnedIDs[projectId] ?? []
        let sorted = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)
        guard deferAnchors[projectId] != nil else { return sorted }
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
    mutating func noteTiers(
        projectId: UUID,
        baseIDs: [UUID],
        newTiers: [UUID: Int],
        selectedId: UUID?,
        changedIDs: Set<UUID>? = nil,
        pinnedIDs newPinned: Set<UUID>? = nil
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

        if pinned != previousPinned {
            // Explicit pin/unpin: prototype `pinTask` sorts immediately and releases deferOrder.
            orders[projectId] = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)
            deferAnchors.removeValue(forKey: projectId)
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
                orders[projectId] = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)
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
        pinnedIDs newPinned: Set<UUID>? = nil
    ) {
        self.selectedId = selectedId
        let oldMap = preTiers ?? tiers[projectId] ?? [:]
        let previousPinned = pinnedIDs[projectId] ?? []
        let pinned = newPinned ?? previousPinned
        let beforeOrder = orders[projectId] ?? Self.orderedIDs(baseIDs: baseIDs, tiers: oldMap, pinnedIDs: previousPinned)
        tiers[projectId] = newTiers
        pinnedIDs[projectId] = pinned

        if pinned != previousPinned {
            orders[projectId] = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)
            deferAnchors.removeValue(forKey: projectId)
            return
        }

        if tierChanged {
            if selectedId.map({ baseIDs.contains($0) }) == true {
                orders[projectId] = beforeOrder
                deferAnchors[projectId] = selectedId
            } else if deferAnchors[projectId] == nil {
                orders[projectId] = Self.orderedIDs(baseIDs: baseIDs, tiers: newTiers, pinnedIDs: pinned)
            } else {
                orders[projectId] = displayedIDs(projectId: projectId, baseIDs: baseIDs, tiers: newTiers)
            }
        } else {
            orders[projectId] = displayedIDs(projectId: projectId, baseIDs: baseIDs, tiers: newTiers)
        }
        _ = taskId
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
                orders[pid] = Self.orderedIDs(
                    baseIDs: orders[pid] ?? Array(tMap.keys),
                    tiers: tMap,
                    pinnedIDs: pinnedIDs[pid] ?? []
                )
            }
        }
    }
}
