import AppKit
import QuartzCore
import SwiftUI

// MARK: - Row status vocabulary (v5)

/// The single state a task row speaks for: one decision drives the avatar
/// tile's border / glow, the wire branch's colour and cadence, the particle
/// style and the running clock. v5 moved the state off the second line —
/// the tile itself wears it, and the second line now answers "does this task
/// have a worktree?" plus who runs it.
enum SidebarRowStatus: Equatable {
    /// 常驻运行 — a quiet long-lived shell command (dev server / watcher).
    /// Still live, but calmer: no scan bands, no particles, no breathing glow.
    case serving
    case running
    case approval
    case input
    case unread
    case failure
    case done
    case idle

    @MainActor
    init(session: Session) {
        let activity = SessionActivityReadout(session: session)
        if activity.state == .attention {
            let kind = AgentStatusPresentation.attentionKind(from: session.programStatusPhase)
            self = kind == .question ? .input : .approval
        } else if activity.hasFailure {
            self = .failure
        } else if activity.state == .running {
            self = activity.isServing ? .serving : .running
        } else if session.unseenResultCount > 0 {
            self = .unread
        } else if activity.isDone {
            self = .done
        } else {
            self = .idle
        }
    }

    init(
        isAttention: Bool,
        attentionIsQuestion: Bool,
        hasFailure: Bool,
        isRunning: Bool,
        hasUnread: Bool,
        isDone: Bool,
        isServing: Bool = false
    ) {
        if isAttention { self = attentionIsQuestion ? .input : .approval }
        else if hasFailure { self = .failure }
        else if isRunning { self = isServing ? .serving : .running }
        else if hasUnread { self = .unread }
        else if isDone { self = .done }
        else { self = .idle }
    }

    var label: String {
        switch self {
        case .serving:  return String(localized: "Service running", bundle: .ygbxResources)
        case .running:  return String(localized: "Running", bundle: .ygbxResources)
        case .approval: return String(localized: "Pending approval", bundle: .ygbxResources)
        case .input:    return String(localized: "Waiting for input", bundle: .ygbxResources)
        case .unread:   return String(localized: "Unread result", bundle: .ygbxResources)
        case .failure:  return String(localized: "Failed", bundle: .ygbxResources)
        case .done:     return String(localized: "Finished", bundle: .ygbxResources)
        case .idle:     return String(localized: "Idle", bundle: .ygbxResources)
        }
    }

    /// Unread is the only debt paid by looking: once the row is selected,
    /// its ring / border / wire fall back to what the task actually is.
    func resolvedForSelection(isSelected: Bool, isDone: Bool) -> SidebarRowStatus {
        guard self == .unread, isSelected else { return self }
        return isDone ? .done : .idle
    }

    /// Every non-idle state owns a ring shape; the caller still gates whether
    /// the ring is flowing (`flowActive`) — settled done keeps only its static
    /// border.
    var showsStateRing: Bool { flowKind != nil }

    /// Branch flow kind for the wire. Done flows as its own calm green kind;
    /// idle is the only structural static branch. `showsSelection` is applied
    /// by the caller through `StatusFlowKind.forRow` (unread drops off the
    /// selected row).
    var flowKind: StatusFlowKind? {
        switch self {
        case .serving:  return .serving
        case .running:  return .running
        case .approval: return .attention
        case .input:    return .input
        case .unread:   return .unread
        case .failure:  return .failure
        case .done:     return .done
        case .idle:     return nil
        }
    }

    /// Shared with the wire (`StatusFlowKind.beam`) so a tile and its branch
    /// always speak the exact same hue for a state.
    @MainActor
    var tint: Color {
        switch self {
        case .serving:  return Theme.sidebarFlowRunning
        case .running:  return Theme.sidebarFlowRunning
        case .approval: return Theme.sidebarFlowApproval
        case .input:    return Theme.sidebarFlowInput
        case .unread:   return Theme.sidebarFlowUnread
        case .failure:  return Theme.sidebarFlowFailure
        case .done:     return Theme.sidebarFlowDone
        case .idle:     return Theme.sidebarFlowQueued
        }
    }
}

// MARK: - v5 motion budget

/// Timing / geometry constants for the v5 sidebar flow. Kept pure so the
/// speed contract can be unit-tested without rendering a frame.
enum SidebarFlowMotion {
    static let folderCornerRadius: CGFloat = 14
    static let borderCornerRadius: CGFloat = 13

    /// Folder head scan + whole-folder light curtain + border arc all share
    /// one 3.6s lap: two bands half a lap apart mean a band is always entering.
    static let scanCycle: TimeInterval = 3.6
    static let scanBandWidthFraction: CGFloat = 0.48
    /// Prototype `head-scan-x`: the band travels from -100% to 208% of its own
    /// width during the first 72% of the lap, then parks off the right edge
    /// for the remaining 28%. Two bands half a lap apart still guarantee a band
    /// is crossing at every moment — no blank gap.
    static let scanTravelFraction: Double = 0.72
    static let scanEndTranslation: CGFloat = 2.08
    static let scanPhaseOffset: Double = 0.5
    /// `folder-hint 3.4s ease-in-out infinite` → 1.7s per half-breath.
    static let folderGlyphHalfCycle: TimeInterval = 1.7
    /// `stroke-dasharray: 16 84` on a pathLength=100 rounded rect.
    static let borderDashFraction: CGFloat = 0.16
    static let projScanTopSolidHeight: CGFloat = 44
    static let projScanFadeHalfHeight: CGFloat = 76

    static func phase(_ date: Date, cycle: TimeInterval) -> Double {
        let raw = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        return (raw < 0 ? raw + cycle : raw) / cycle
    }

    static func wrapped(_ phase: Double) -> Double {
        phase - floor(phase)
    }

    static func shifted(_ phase: Double, by offset: Double) -> Double {
        wrapped(phase + offset)
    }

    static func scanTravel(_ phase: Double) -> Double {
        min(1, max(0, wrapped(phase) / scanTravelFraction))

    }

    /// Leading edge x of a scan band (band starts at x = 0 and is translated
    /// from `-100%` to `208%` of its own width, exactly like the prototype).
    static func scanBandX(bandWidth: CGFloat, phase: Double) -> CGFloat {
        -bandWidth + CGFloat(scanTravel(phase)) * (scanEndTranslation + 1) * bandWidth
    }

    static func borderPerimeter(width: CGFloat, height: CGFloat) -> CGFloat {
        let r = borderCornerRadius
        let rectW = max(0, width - 2)
        let rectH = max(0, height - 2)
        let straight = max(0, rectW - 2 * r) + max(0, rectH - 2 * r)
        return 2 * straight + 2 * .pi * r
    }

    static func borderDash(perimeter: CGFloat) -> [CGFloat] {
        [perimeter * borderDashFraction, perimeter * (1 - borderDashFraction)]
    }

    // MARK: Per-state row / tile motion (prototype v5 latest)

    /// `stroke-dasharray` fractions of a pathLength=100 loop + one lap's
    /// duration + optional `steps(n, end)` cadence. Kept pure so the state
    /// contract is unit-testable without rendering.
    struct DashStyle: Equatable {
        let dash: [CGFloat]
        let cycle: TimeInterval
        let steps: Int?
    }

    /// Avatar tile's outer ring (28pt viewBox: tile 26pt + 1pt bleed).
    static func tileRingStyle(for kind: StatusFlowKind) -> DashStyle {
        switch kind {
        case .serving, .running:
            return DashStyle(dash: [46, 54], cycle: 2.4, steps: nil)
        case .unread:
            return DashStyle(dash: [30, 20, 8, 42], cycle: 1.8, steps: nil)
        case .attention:
            return DashStyle(dash: [10, 40], cycle: 1.0, steps: 4)
        case .input:
            return DashStyle(dash: [24, 26], cycle: 2.9, steps: nil)
        case .failure:
            return DashStyle(dash: [5, 15], cycle: 0.62, steps: 4)
        case .done:
            return DashStyle(dash: [36, 64], cycle: 3.2, steps: nil)
        }
    }

    /// Task row's whole-perimeter flow border.
    static func rowBorderStyle(for kind: StatusFlowKind) -> DashStyle {
        switch kind {
        case .serving, .running:
            return DashStyle(dash: [28, 72], cycle: 2.6, steps: nil)
        case .unread:
            return DashStyle(dash: [16, 34, 8, 42], cycle: 2.1, steps: nil)
        case .attention:
            return DashStyle(dash: [10, 40], cycle: 1.15, steps: 4)
        case .input:
            return DashStyle(dash: [20, 30], cycle: 3.2, steps: nil)
        case .failure:
            return DashStyle(dash: [4, 16], cycle: 0.7, steps: 4)
        case .done:
            return DashStyle(dash: [24, 76], cycle: 3.8, steps: nil)
        }
    }

    /// Task row scan lap: urgency order (failure 1.3s → approval 1.9s →
    /// unread 2.6s → input 3.0s → running 3.4s). The folder-level scan stays
    /// on the fixed 3.6s cold lap; only the row bands speak the state speed.
    static func rowScanCycle(for kind: StatusFlowKind) -> TimeInterval {
        switch kind {
        case .serving:   return 3.4
        case .running:   return 3.4
        case .attention: return 1.9
        case .input:     return 3.0
        case .unread:    return 2.6
        case .failure:   return 1.3
        case .done:      return 3.6
        }
    }

    /// Dash fractions (summing to 100) → points on a concrete perimeter.
    static func normalizedDash(_ fractions: [CGFloat], perimeter: CGFloat) -> [CGFloat] {
        fractions.map { perimeter * $0 / 100 }
    }

    /// One loop's progress in `0..<1`; `steps` emulates CSS `steps(n, end)`.
    static func flowProgress(_ phase: Double, steps: Int?) -> Double {
        let p = wrapped(phase)
        guard let steps, steps > 0 else { return p }
        return floor(p * Double(steps)) / Double(steps)
    }

    /// Rounded-rect perimeter, used to turn pathLength=100 dash fractions
    /// into SwiftUI point dashes.
    static func roundedRectPerimeter(width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> CGFloat {
        let r = min(max(0, cornerRadius), min(width, height) / 2)
        let straight = max(0, width - 2 * r) + max(0, height - 2 * r)
        return 2 * straight + 2 * .pi * r
    }
}

// MARK: - Avatar tile

/// Neutral glass avatar tile, 26pt (22pt in archive). The tile still answers
/// "who is running", and its border + soft glow now answer "in what state":
/// blue running / amber approval / slate-blue input / gold unread / rose
/// failure / green done / grey-blue queued. Colours come from the same
/// `Theme.sidebarFlow*` tokens as the wire, so tile and branch never disagree.
///
/// All continuous motion lives in Core Animation layers (the glow breather is
/// an `AvatarGlowRepresentable`, the state ring is `SidebarTileStateRing`).
/// SwiftUI `repeatForever` animations were removed: SwiftUI evaluates them on
/// the main thread, and with a sidebar full of running rows each frame
/// re-entered the hosting view graph (full layout + commit) continuously,
/// pinning a CPU core even when the app was idle.
struct AgentAvatarTile: View {
    let agent: AgentTemplate
    let hasAgent: Bool
    var size: CGFloat = Theme.sidebarPrimaryMarkSize
    var isSelected = false
    var status: SidebarRowStatus = .idle
    var isHovered = false
    /// Whether live state effects (ring / pulse) may animate. False for a
    /// settled 已完成 row: green border stays, every animation stops.
    var flowActive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        session: Session,
        size: CGFloat = Theme.sidebarPrimaryMarkSize,
        isSelected: Bool = false,
        status: SidebarRowStatus = .idle,
        isHovered: Bool = false,
        flowActive: Bool = true
    ) {
        self.agent = session.displayAgent
        self.hasAgent = !session.displayAgent.isShell
        self.size = size
        self.isSelected = isSelected
        self.status = status
        self.isHovered = isHovered
        self.flowActive = flowActive
    }

    init(
        agent: AgentTemplate,
        size: CGFloat = Theme.sidebarPrimaryMarkSize,
        isSelected: Bool = false,
        status: SidebarRowStatus = .idle,
        isHovered: Bool = false,
        flowActive: Bool = true
    ) {
        self.agent = agent
        self.hasAgent = !agent.isShell
        self.size = size
        self.isSelected = isSelected
        self.status = status
        self.isHovered = isHovered
        self.flowActive = flowActive
    }

    private var radius: CGFloat { size <= 22 ? 7 : 8 }

    private var isHighlighted: Bool { isSelected || isHovered }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            isSelected ? Theme.sidebarTileFillTopSelected : Theme.sidebarTileFillTop,
                            isSelected ? Theme.sidebarTileFillBottomSelected : Theme.sidebarTileFillBottom,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            if hasAgent {
                AgentIconView(
                    asset: agent.iconAsset,
                    fallbackSymbol: agent.symbol,
                    size: size * (size <= 22 ? 0.59 : 0.615)
                )
                .foregroundStyle(Self.brandColor(for: agent))
            } else {
                Text(verbatim: ">_")
                    .font(Theme.mono(max(8, size * 0.36), weight: .medium))
                    .foregroundStyle(Theme.chromeMuted.opacity(0.86))
            }
        }
        .frame(width: size, height: size)
        .overlay { stateBorder }
        .overlay {
            AvatarGlowRepresentable(config: glowConfig)
                .frame(width: size, height: size)
                .allowsHitTesting(false)
        }
        .overlay {
            if flowActive, status.showsStateRing {
                SidebarTileStateRing(status: status, tileSize: size)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var stateBorder: some View {
        let base = Theme.sidebarTileBorderBase
        let hot = Theme.sidebarTileBorderHighlight
        if hasAgent {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    status.tint.opacity(isHighlighted ? hot : base),
                    lineWidth: 1
                )
        } else {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    status.tint.opacity(isHighlighted ? hot * 0.92 : base * 0.88),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                )
        }
    }

    /// `box-shadow: 0 0 0 1px color-mix(16%) , 0 0 Npx color-mix(22%)`.
    /// Running breathes between the 5px/low and 11px/high keyframes; approval /
    /// input / done breathe their glow; everything else stays static.
    private var glowConfig: AvatarGlowConfig {
        let hot = isHighlighted
        let flowOn = flowActive && !reduceMotion
        let staticRing = hot ? Theme.sidebarTileRingHighlight : Theme.sidebarTileRingBase
        let staticGlow = hot ? Theme.sidebarTileGlowHighlight : Theme.sidebarTileGlowBase
        let staticRadius: CGFloat = hot ? 11 : 8
        switch status {
        case .running where flowOn:
            return AvatarGlowConfig(
                size: size,
                cornerRadius: radius,
                tint: AvatarGlowColor(status.tint),
                ringOpacity: hot ? Theme.sidebarTileRingHighlight : Theme.sidebarTileRingHighlight - 0.02,
                glowFrom: hot ? Theme.sidebarTileGlowHighlight : Theme.sidebarTileRunGlowLow,
                glowTo: hot ? Theme.sidebarTileGlowHighlight : Theme.sidebarTileRunGlowHigh,
                radiusFrom: hot ? 11 : 5,
                radiusTo: hot ? 11 : 11,
                duration: 1.1,
                animated: true
            )
        case .approval where flowOn, .input where flowOn, .done where flowOn:
            let duration: Double = status == .approval ? 0.8 : (status == .input ? 1.0 : 1.6)
            return AvatarGlowConfig(
                size: size,
                cornerRadius: radius,
                tint: AvatarGlowColor(status.tint),
                ringOpacity: staticRing,
                glowFrom: staticGlow,
                glowTo: min(staticGlow * 1.3 + 0.04, 0.6),
                radiusFrom: staticRadius,
                radiusTo: staticRadius + 2,
                duration: duration,
                animated: true
            )
        default:
            return AvatarGlowConfig(
                size: size,
                cornerRadius: radius,
                tint: AvatarGlowColor(status.tint),
                ringOpacity: staticRing,
                glowFrom: staticGlow,
                glowTo: staticGlow,
                radiusFrom: staticRadius,
                radiusTo: staticRadius,
                duration: 0,
                animated: false
            )
        }
    }

    /// Brand hue for SF Symbol fallbacks (bundled colour assets keep their own
    /// pixels): Claude warm orange, GPT green, Gemini blue, everything else the
    /// neutral cool ink.
    @MainActor
    static func brandColor(for agent: AgentTemplate) -> Color {
        let id = (agent.id + " " + agent.title).lowercased()
        if id.contains("claude") || id.contains("anthropic") {
            return Theme.avatarBrandClaude
        }
        if id.contains("codex") || id.contains("gpt") || id.contains("openai") {
            return Theme.avatarBrandGPT
        }
        if id.contains("gemini") {
            return Theme.avatarBrandGemini
        }
        return Theme.chromeQuiet
    }
}

// MARK: - Avatar glow (Core Animation)

private struct AvatarGlowColor: Equatable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(_ color: Color) {
        let ns = (NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color))
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        ns.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        r = red; g = green; b = blue; a = alpha
    }

    func cg(alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a * alpha)
    }
}

private struct AvatarGlowConfig: Equatable {
    let size: CGFloat
    let cornerRadius: CGFloat
    let tint: AvatarGlowColor
    let ringOpacity: Double
    let glowFrom: Double
    let glowTo: Double
    let radiusFrom: CGFloat
    let radiusTo: CGFloat
    let duration: Double
    let animated: Bool
}

/// The 1px ring + soft shadow glow under an avatar tile, animated entirely by
/// Core Animation. Replaces SwiftUI `repeatForever` shadow/opacity animations
/// whose per-frame graph updates forced full window layout on the main thread.
private struct AvatarGlowRepresentable: NSViewRepresentable {
    let config: AvatarGlowConfig

    final class Coordinator { var signature: AvatarGlowConfig? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> SidebarFlowHostingView {
        SidebarFlowHostingView(frame: .zero)
    }

    func updateNSView(_ view: SidebarFlowHostingView, context: Context) {
        guard context.coordinator.signature != config else { return }
        context.coordinator.signature = config
        build(in: view)
    }

    private func build(in view: SidebarFlowHostingView) {
        guard let root = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let side = config.size
        guard side > 0 else { return }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        func makeGlowLayer(radius: CGFloat, glowOpacity: Double, showsBorder: Bool) -> CALayer {
            let layer = CALayer()
            layer.frame = bounds
            layer.cornerRadius = config.cornerRadius
            layer.borderWidth = showsBorder ? 1 : 0
            layer.borderColor = showsBorder ? config.tint.cg(alpha: config.ringOpacity) : nil
            layer.shadowColor = config.tint.cg()
            layer.shadowOffset = .zero
            layer.shadowOpacity = Float(glowOpacity)
            layer.shadowRadius = radius
            let inset: CGFloat = 0.5
            layer.shadowPath = CGPath(
                roundedRect: bounds.insetBy(dx: inset, dy: inset),
                cornerWidth: max(0, config.cornerRadius - inset),
                cornerHeight: max(0, config.cornerRadius - inset),
                transform: nil
            )
            return layer
        }
        guard config.animated, config.duration > 0 else {
            root.addSublayer(makeGlowLayer(radius: config.radiusFrom,
                                           glowOpacity: config.glowFrom,
                                           showsBorder: true))
            return
        }
        // Cross-fade two STATIC shadow layers (low + high keyframes) instead of
        // animating `shadowRadius`/`shadowOpacity`: changing the blur radius
        // forces the render server to re-rasterize the Gaussian shadow every
        // frame, whereas fading layer opacity reuses two cached shadow textures.
        let low = makeGlowLayer(radius: config.radiusFrom,
                                glowOpacity: config.glowFrom,
                                showsBorder: true)
        root.addSublayer(low)
        let high = makeGlowLayer(radius: config.radiusTo,
                                 glowOpacity: config.glowTo,
                                 showsBorder: false)
        high.opacity = 0
        root.addSublayer(high)
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.0
        breathe.toValue = 1.0
        breathe.duration = config.duration
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        high.add(breathe, forKey: "glowBreath")
    }
}

/// Flowing state ring around the avatar tile's rounded-square edge. Mirrors
/// `.tile-ring` / `.tile-ring-flow` from `prototype-gui-v5.html`: a faint
/// full track plus a per-state dashed arc travelling clockwise (running long
/// arc, unread two arcs, approval knock, input slow arcs, failure rapid
/// fragments). Drawn by Core Animation so the dash phase animates on the
/// render server at display cadence; Reduce Motion keeps a static arc.
private struct SidebarTileStateRing: View {
    let status: SidebarRowStatus
    let tileSize: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var kind: StatusFlowKind? { status.flowKind }

    var body: some View {
        if let kind {
            SidebarTileRingRepresentable(
                kind: kind,
                tileSize: tileSize,
                animated: !reduceMotion,
                light: Theme.resolved.isLight
            )
            .frame(width: tileSize + 2, height: tileSize + 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Worktree mark

/// What the second line / worktree row knows about a workspace's worktree.
struct SidebarWorktreeDetail: Equatable {
    let branch: String
    let path: String
}

extension Workspace {
    /// Non-nil when this workspace's folder *is* a git worktree — either one
    /// the app created (a worktree child workspace) or one discovered on disk
    /// (`detectedWorktree`: opened as a plain folder after `git worktree add`
    /// ran outside ygbx). Mirrors the prototype's `taskWorktree()` — the mark
    /// answers has / has-not; the branch + path live in the hover tooltip.
    /// A source (main working tree) folder never has one.
    var sidebarWorktreeDetail: SidebarWorktreeDetail? {
        if worktreeParentId != nil {
            return SidebarWorktreeDetail(
                branch: worktreeBranch ?? "",
                path: diskPath.path
            )
        }
        guard let detected = detectedWorktree else { return nil }
        return SidebarWorktreeDetail(branch: detected.branch ?? "", path: detected.root.path)
    }
}

/// `.wt-mark` — the small cyan worktree icon at the start of a task's second
/// line and on a worktree workspace row. Has = cyan tinted tile; none = faint
/// dashed placeholder so every row keeps the same alignment. Hovering shows
/// branch + path; when `onTap` is supplied, clicking asks to remove the
/// worktree through the existing confirm sheet.
struct SidebarWorktreeMark: View {
    let detail: SidebarWorktreeDetail?
    var size: CGFloat = 15
    var onTap: (() -> Void)? = nil
    var onHoverChange: ((Bool) -> Void)? = nil

    @State private var isHovered = false

    private var isActionable: Bool { detail != nil && onTap != nil }
    private var isHot: Bool { isActionable && isHovered }

    var body: some View {
        Group {
            if let detail, let onTap {
                Button(action: onTap) { mark }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                    .help(tooltip(for: detail))
                    .accessibilityLabel(tooltip(for: detail))
            } else {
                mark
                    .help(tooltip(for: detail))
                    .accessibilityLabel(tooltip(for: detail))
            }
        }
        .onHover { hovering in
            isHovered = hovering
            onHoverChange?(hovering)
        }
    }

    private var mark: some View {
        Image(systemName: "arrow.triangle.branch")
            .font(Theme.sidebarSystem(size: size <= 15 ? 9.5 : 10.5, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        stroke,
                        style: StrokeStyle(lineWidth: 1, dash: detail == nil ? [3, 2.5] : [])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var foreground: Color {
        guard detail != nil else { return Theme.chromeFaint.opacity(Theme.sidebarWorktreeNoIconOpacity) }
        return Theme.sidebarWorktreeTint.opacity(isHot ? 1 : 0.92)
    }

    private var fill: Color {
        guard detail != nil else { return Theme.chromeForeground.opacity(0.03) }
        return Theme.sidebarWorktreeTint.opacity(isHot ? 0.18 : 0.10)
    }

    private var stroke: Color {
        guard detail != nil else { return Theme.chromeForeground.opacity(Theme.sidebarWorktreeNoStrokeOpacity) }
        return Theme.sidebarWorktreeTint.opacity(isHot ? 0.50 : 0.30)
    }

    private func tooltip(for detail: SidebarWorktreeDetail?) -> String {
        guard let detail else {
            return String(localized: "No worktree", bundle: .ygbxResources)
        }
        let branch = detail.branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String = branch.isEmpty
            ? String.localizedStringWithFormat(
                String(localized: "Worktree · %@", bundle: .ygbxResources),
                detail.path
            )
            : String.localizedStringWithFormat(
                String(localized: "Worktree · branch %@ · %@", bundle: .ygbxResources),
                branch,
                detail.path
            )
        guard onTap != nil else { return base }
        return base + " · " + String(localized: "Click to remove worktree", bundle: .ygbxResources)
    }
}

// MARK: - Folder chrome helpers

/// The header's quiet backdrop (v5): a flat neutral strip over the container,
/// cool hairline when the folder holds state. All header motion now lives in
/// `SidebarFolderChrome`'s single scan layer; no per-header TimelineView.
struct FolderHeaderBackdrop: View {
    let active: Bool
    var isPinned: Bool = false
    var isHovered: Bool = false
    var showsHairline: Bool = true

    var body: some View {
        ZStack(alignment: .bottom) {
            fill
            if showsHairline {
                Rectangle()
                    .fill(active ? Theme.sidebarFolderActiveHairline : Theme.chromeForeground.opacity(0.075))
                    .frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var fill: some View {
        if active {
            LinearGradient(
                colors: [
                    Theme.sidebarFolderActiveHeaderTop,
                    Theme.sidebarFolderActiveHeaderBottom,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            Theme.sidebarHeaderFill(hovered: isHovered, pinned: isPinned)
        }
    }
}

/// The outline folder glyph in the header. When the folder is active it gets
/// a gentle cold glow breath (`folder-hint 3.4s ease-in-out`), animated by a
/// Core Animation opacity/shadow animation on an AppKit image-view pair —
/// never by SwiftUI state animation (whose per-frame graph evaluation is what
/// pinned the main thread).
struct SidebarFolderGlyph: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SidebarFolderGlyphRepresentable(
            active: active,
            animated: active && !reduceMotion,
            color: active ? Theme.sidebarFolderGlyphActive : Theme.sidebarFolderGlyph,
            glowLow: active ? Theme.sidebarGlyphGlowLow : .clear,
            lowRadius: active ? Theme.sidebarGlyphGlowLowRadius : 0,
            glowHigh: active ? Theme.sidebarGlyphGlowHigh : .clear,
            highRadius: active ? Theme.sidebarGlyphGlowHighRadius : 0,
            staticGlow: active ? Theme.sidebarGlyphGlowStatic : .clear,
            inactive: !active
        )
        .frame(width: 18, height: 18)
    }
}

private struct SidebarGlyphConfig: Equatable {
    let active: Bool
    let animated: Bool
    let color: AvatarGlowColor
    let glowLow: AvatarGlowColor
    let lowRadius: CGFloat
    let glowHigh: AvatarGlowColor
    let highRadius: CGFloat
    let staticGlow: AvatarGlowColor
    let inactive: Bool
}

private struct SidebarFolderGlyphRepresentable: NSViewRepresentable {
    let active: Bool
    let animated: Bool
    let color: Color
    let glowLow: Color
    let lowRadius: CGFloat
    let glowHigh: Color
    let highRadius: CGFloat
    let staticGlow: Color
    let inactive: Bool

    final class Coordinator {
        var signature: SidebarGlyphConfig?
        var baseImage: NSImageView?
        var highImage: NSImageView?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let host = MotionVisibilityHostView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        let base = NSImageView(frame: host.bounds)
        base.imageScaling = .scaleProportionallyDown
        base.autoresizingMask = [.width, .height]
        host.addSubview(base)
        let high = NSImageView(frame: host.bounds)
        high.imageScaling = .scaleProportionallyDown
        high.autoresizingMask = [.width, .height]
        host.addSubview(high)
        context.coordinator.baseImage = base
        context.coordinator.highImage = high
        return host
    }

    func updateNSView(_ view: NSView, context: Context) {
        let sig = SidebarGlyphConfig(
            active: active,
            animated: animated,
            color: AvatarGlowColor(color),
            glowLow: AvatarGlowColor(glowLow),
            lowRadius: lowRadius,
            glowHigh: AvatarGlowColor(glowHigh),
            highRadius: highRadius,
            staticGlow: AvatarGlowColor(staticGlow),
            inactive: inactive
        )
        guard context.coordinator.signature != sig else { return }
        context.coordinator.signature = sig
        apply(sig, coordinator: context.coordinator)
    }

    private func apply(_ sig: SidebarGlyphConfig, coordinator: Coordinator) {
        guard let base = coordinator.baseImage, let high = coordinator.highImage else { return }
        let symbol = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        symbol?.isTemplate = true
        for view in [base, high] {
            view.image = symbol
            view.contentTintColor = NSColor(cgColor: sig.color.cg()) ?? .labelColor
            view.wantsLayer = true
            view.layer?.removeAllAnimations()
            view.layer?.masksToBounds = false
            view.layer?.shadowOffset = .zero
            view.layer?.opacity = 1
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // When not active: a single unlit glyph, no shadow.
        guard sig.active else {
            base.layer?.shadowOpacity = 0
            high.isHidden = true
            return
        }
        // Reduce Motion: the static glow variant, no motion.
        guard sig.animated else {
            base.layer?.shadowColor = sig.staticGlow.cg()
            base.layer?.shadowOpacity = 1
            base.layer?.shadowRadius = 4
            high.isHidden = true
            return
        }
        // Breathing: low-glow base (opacity 0.88→1) under a high-glow copy
        // (opacity 0→1), both eased on the render server.
        high.isHidden = false
        base.layer?.shadowColor = sig.glowLow.cg()
        base.layer?.shadowOpacity = 1
        base.layer?.shadowRadius = sig.lowRadius
        base.layer?.opacity = 0.88
        high.layer?.shadowColor = sig.glowHigh.cg()
        high.layer?.shadowOpacity = 1
        high.layer?.shadowRadius = sig.highRadius
        high.layer?.opacity = 0
        let duration = SidebarFlowMotion.folderGlyphHalfCycle
        let timing = CAMediaTimingFunction(name: .easeInEaseOut)
        let baseFade = CABasicAnimation(keyPath: "opacity")
        baseFade.fromValue = 0.88
        baseFade.toValue = 1.0
        baseFade.duration = duration
        baseFade.autoreverses = true
        baseFade.repeatCount = .infinity
        baseFade.timingFunction = timing
        base.layer?.add(baseFade, forKey: "glyphBreath")
        let highAppear = CABasicAnimation(keyPath: "opacity")
        highAppear.fromValue = 0.0
        highAppear.toValue = 1.0
        highAppear.duration = duration
        highAppear.autoreverses = true
        highAppear.repeatCount = .infinity
        highAppear.timingFunction = timing
        high.layer?.add(highAppear, forKey: "glyphGlowBreath")
    }
}

/// Whole-folder activity chrome (v5): neutral container fill + one cool
/// hairline; active folders add the single shared scan layer. No breathing
/// border, no body sheen, no shadow halo — those were the v4 glow stack.
private struct SidebarFolderChrome: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let radius = SidebarFlowMotion.folderCornerRadius
        content
            .background {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Theme.sidebarFolderContainerFill)
                        if active, !reduceMotion {
                            SidebarFolderFlowRepresentable(
                                size: proxy.size,
                                light: Theme.resolved.isLight
                            )
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        active ? Theme.sidebarFolderActiveStroke : Theme.sidebarFolderContainerStroke,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func sidebarFolderChrome(active: Bool) -> some View {
        modifier(SidebarFolderChrome(active: active))
    }
}

/// Reports the selected row's frame (in `SidebarUnreadWire.rowSpaceName`) so
/// the tree can draw one quiet card behind the rows and the wire.
struct SidebarSelectedRowFramePreference: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// The project head's trailing action button: a ghost glyph that is invisible
/// at rest and appears when the header is hovered/focused (or when it is an
/// ON toggle — the pin of a pinned folder). Hovering paints a soft neutral
/// pill behind the icon.
struct SidebarGlassButton: View {
    let systemName: String
    let help: String
    var isOn: Bool = false
    var reveals: Bool = true
    let action: () -> Void

    @State private var isHovered = false

    private var isVisible: Bool { isOn || reveals }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(Theme.sidebarSystem(size: 11, weight: .medium))
                .foregroundStyle(
                    isHovered
                        ? Theme.chromeForeground
                        : (isOn ? Theme.sidebarIce : Theme.sidebarFolderGlyph)
                )
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Theme.chromeForeground.opacity(0.07) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .onHover { isHovered = $0 }
        .hoverCursor(.pointingHand)
        .help(help)
        .accessibilityLabel(help)
    }
}

extension Workspace {
    /// True when the folder holds a live/actionable state or a task that is
    /// still inside its short 已完成 celebration window. A settled done task
    /// is static and does NOT keep the folder active — otherwise every folder
    /// ever used would hold running animations forever.
    var sidebarFolderActive: Bool {
        if runningTaskCount > 0 || attentionTaskCount > 0 || unseenResultCount > 0 {
            return true
        }
        return taskRows.contains { row in
            let readout = SessionActivityReadout(session: row.session)
            return readout.hasFailure || readout.showsDoneFlow
        }
    }
}

// MARK: - Theme tokens (v5 flow palette)

extension Theme {
    // Selection card — cool slate fill + hairline (radius 11). The alphas are
    // tuned so the current row reads at a glance on both chrome tones; the old
    // 0.085 / 0.24 values vanished against the light sidebar.
    static var sidebarSelectedCardFill: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.42, green: 0.52, blue: 0.72, opacity: 0.15)
            : Color(.sRGB, red: 0.588, green: 0.675, blue: 0.824, opacity: 0.16)
    }
    static var sidebarSelectedCardStroke: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.28, green: 0.40, blue: 0.60, opacity: 0.5)
            : Color(.sRGB, red: 0.745, green: 0.824, blue: 0.941, opacity: 0.42)
    }
    /// Leading accent bar on the selection card — the "you are here" cue.
    /// Neutral cool slate on purpose: a status hue would disagree with the
    /// row's own running / unread / failure colours.
    static var sidebarSelectionAccent: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.30, green: 0.42, blue: 0.62, opacity: 0.95)
            : Color(.sRGB, red: 0.75, green: 0.83, blue: 0.94, opacity: 0.9)
    }

    // v5 single cold flow palette — shared by the wire, particles, avatar
    // tile border/glow and the flowing clock. Dark values are the prototype's
    // exact tokens; light themes deepen the same hues so they still read.
    // Latest prototype palette: running blue / approval orange / input violet
    // / unread gold / failure rose. Light themes deepen the same hues so they
    // still read on white chrome.
    static var sidebarFlowRunning: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.239, green: 0.435, blue: 0.769, opacity: 1)   // #3d6fc4
            : Color(.sRGB, red: 0.561, green: 0.714, blue: 0.894, opacity: 1)   // #8fb6e4
    }
    static var sidebarFlowApproval: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.761, green: 0.451, blue: 0.122, opacity: 1)   // #c2731f
            : Color(.sRGB, red: 0.831, green: 0.592, blue: 0.373, opacity: 1)   // #d4975f
    }
    static var sidebarFlowInput: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.482, green: 0.373, blue: 0.831, opacity: 1)   // #7b5fd4
            : Color(.sRGB, red: 0.671, green: 0.620, blue: 0.910, opacity: 1)   // #ab9ee8
    }
    static var sidebarFlowUnread: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.541, green: 0.408, blue: 0.125, opacity: 1)   // #8a6820
            : Color(.sRGB, red: 0.851, green: 0.706, blue: 0.478, opacity: 1)   // #d9b47a
    }
    static var sidebarFlowFailure: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.753, green: 0.337, blue: 0.400, opacity: 1)   // #c05666
            : Color(.sRGB, red: 0.788, green: 0.545, blue: 0.584, opacity: 1)   // #c98b95
    }
    /// Neutral wire track: cool blue-grey on dark, deeper slate on light.
    static var sidebarWireNeutral: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.337, green: 0.431, blue: 0.588, opacity: 1)   // #566e96
            : Color(.sRGB, red: 0.667, green: 0.737, blue: 0.863, opacity: 1)   // #aabedc
    }
    /// Effort chip hues for the model readout (max orange / high violet /
    /// medium blue / low muted), matching the prototype's `.model-effort`.
    static func sidebarEffortTint(_ effort: String) -> Color {
        switch effort.lowercased() {
        case "max":
            return sidebarFlowApproval
        case "high", "xhigh":
            return resolved.isLight
                ? Color(.sRGB, red: 0.482, green: 0.373, blue: 0.831, opacity: 1)   // #7b5fd4
                : Color(.sRGB, red: 0.784, green: 0.722, blue: 1.0, opacity: 1)     // #c8b8ff
        case "medium":
            return resolved.isLight
                ? Color(.sRGB, red: 0.369, green: 0.510, blue: 0.780, opacity: 1)   // #5e82c7
                : Color(.sRGB, red: 0.561, green: 0.659, blue: 0.847, opacity: 1)   // #8fa8d8
        default:
            return sidebarFlowQueued
        }
    }
    static var sidebarFlowDone: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.05, green: 0.50, blue: 0.32, opacity: 1)      // #0d8052
            : Color(.sRGB, red: 0.357, green: 0.839, blue: 0.635, opacity: 1)   // #5bd6a2
    }
    static var sidebarFlowQueued: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.36, green: 0.45, blue: 0.58, opacity: 1)      // #5c7394
            : Color(.sRGB, red: 0.667, green: 0.745, blue: 0.863, opacity: 1)   // #aabedc
    }
    static var sidebarFlowSparkCore: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.04, green: 0.34, blue: 0.80, opacity: 1)      // #0a57cc
            : Color(.sRGB, red: 0.918, green: 0.953, blue: 1.0, opacity: 1)     // #eaf3ff
    }

    // Folder scan / border-flow palette (`--lt-8fb6e4`: #3d6fc4 light /
    // #8fb6e4 dark) with the prototype's exact alphas in both themes.
    static var sidebarScanStrength: Double { 1.0 }
    /// Opacity scale for the border arc + halo (light chrome keeps the arc
    /// fully saturated so the moving edge is actually visible).
    static var sidebarScanArcStrength: Double {
        resolved.isLight ? 1.0 : 1.0
    }
    static var sidebarScanBase: Color { sidebarFlowRunning }
    static var sidebarScanMid: Color { sidebarFlowRunning }
    static var sidebarScanEdge: Color { sidebarFlowRunning }
    static var sidebarScanCore: Color { sidebarFlowRunning }
    /// Active-folder header tint, hairline and container stroke.
    static var sidebarFolderActiveHeaderTop: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.14, green: 0.44, blue: 0.84, opacity: 0.10)
            : Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.022)
    }
    static var sidebarFolderActiveHeaderBottom: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.14, green: 0.44, blue: 0.84, opacity: 0.035)
            : Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.012)
    }
    static var sidebarFolderActiveHairline: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.14, green: 0.44, blue: 0.84, opacity: 0.34)
            : Color(.sRGB, red: 0.663, green: 0.847, blue: 1.0, opacity: 0.12)
    }
    static var sidebarFolderActiveStroke: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.14, green: 0.44, blue: 0.84, opacity: 0.38)
            : Color(.sRGB, red: 0.663, green: 0.847, blue: 1.0, opacity: 0.10)
    }
    // Folder-glyph active glow (stronger on light chrome so the breath reads).
    static var sidebarGlyphGlowLow: Color {
        sidebarIce.opacity(resolved.isLight ? 0.34 : 0.10)
    }
    static var sidebarGlyphGlowHigh: Color {
        sidebarIce.opacity(resolved.isLight ? 0.72 : 0.28)
    }
    static var sidebarGlyphGlowStatic: Color {
        sidebarIce.opacity(resolved.isLight ? 0.55 : 0.50)
    }
    static var sidebarGlyphGlowLowRadius: CGFloat { resolved.isLight ? 2 : 1 }
    static var sidebarGlyphGlowHighRadius: CGFloat { resolved.isLight ? 4 : 3 }
    /// Idle header strip: neutral on dark (prototype's .022/.034/.026),
    /// slightly stronger ink on light so hover / pinned still reads.
    static func sidebarHeaderFill(hovered: Bool, pinned: Bool) -> Color {
        if resolved.isLight {
            return chromeForeground.opacity(hovered ? 0.055 : (pinned ? 0.042 : 0.032))
        }
        return chromeForeground.opacity(hovered ? 0.034 : (pinned ? 0.026 : 0.022))
    }
    // Avatar tile state border / glow strengths.
    static var sidebarTileBorderBase: Double { resolved.isLight ? 0.88 : 0.62 }
    static var sidebarTileBorderHighlight: Double { resolved.isLight ? 1.0 : 0.80 }
    static var sidebarTileRingBase: Double { resolved.isLight ? 0.30 : 0.16 }
    static var sidebarTileRingHighlight: Double { resolved.isLight ? 0.44 : 0.28 }
    static var sidebarTileGlowBase: Double { resolved.isLight ? 0.36 : 0.22 }
    static var sidebarTileGlowHighlight: Double { resolved.isLight ? 0.50 : 0.34 }
    static var sidebarTileRunGlowLow: Double { resolved.isLight ? 0.30 : 0.16 }
    static var sidebarTileRunGlowHigh: Double { resolved.isLight ? 0.50 : 0.30 }
    // Wire flow / halo / particle strengths.
    static var sidebarWireFlowOpacity: Double { 0.92 }
    static var sidebarWireHaloOpacity: Double { resolved.isLight ? 0.18 : 0.0 }
    static var sidebarTrunkFlowOpacity: Double { 0.72 }
    static var sidebarTrunkHaloOpacity: Double { resolved.isLight ? 0.12 : 0.0 }
    static var sidebarParticleRadiusScale: CGFloat { resolved.isLight ? 1.28 : 1.0 }
    static var sidebarParticleHaloGain: Double { resolved.isLight ? 1.8 : 1.0 }
    // Worktree placeholder legibility.
    static var sidebarWorktreeNoStrokeOpacity: Double { resolved.isLight ? 0.36 : 0.22 }
    static var sidebarWorktreeNoIconOpacity: Double { resolved.isLight ? 0.78 : 0.62 }

    // Worktree mark (#8ed7ea family).
    static var sidebarWorktreeTint: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.03, green: 0.46, blue: 0.60, opacity: 1)      // #087599
            : Color(.sRGB, red: 0.557, green: 0.843, blue: 0.918, opacity: 1)   // #8ed7ea
    }

    // Avatar tile — neutral glass; brand hue stays on the glyph only.
    static var sidebarTileFillTop: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.045)
            : Color.white.opacity(0.055)
    }
    static var sidebarTileFillBottom: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.018)
            : Color.white.opacity(0.018)
    }
    static var sidebarTileFillTopSelected: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.060)
            : Color.white.opacity(0.075)
    }
    static var sidebarTileFillBottomSelected: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.028)
            : Color.white.opacity(0.030)
    }
    static var sidebarTileStroke: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.30, green: 0.37, blue: 0.50, opacity: 0.14)
            : Color(.sRGB, red: 0.667, green: 0.745, blue: 0.863, opacity: 0.20)
    }
    static var sidebarTileStrokeSelected: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.28, green: 0.36, blue: 0.52, opacity: 0.22)
            : Color(.sRGB, red: 0.737, green: 0.808, blue: 0.933, opacity: 0.36)
    }

    // Folder container & header strip.
    static var sidebarFolderContainerFill: Color {
        Color.primary.opacity(0.014)
    }
    static var sidebarFolderContainerStroke: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.35, green: 0.42, blue: 0.55, opacity: 0.10)
            : Color(.sRGB, red: 0.737, green: 0.808, blue: 0.933, opacity: 0.075)
    }
    /// Icy blue used by every folder-level hint (scan, glow, border).
    static var sidebarIce: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.24, green: 0.45, blue: 0.72, opacity: 1)
            : Color(.sRGB, red: 0.553, green: 0.714, blue: 0.894, opacity: 1)
    }
    static var sidebarGlintCore: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.15, green: 0.33, blue: 0.58, opacity: 1)
            : Color(.sRGB, red: 0.812, green: 0.910, blue: 1.0, opacity: 1)
    }
    static var sidebarFolderGlyph: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.42, green: 0.48, blue: 0.58, opacity: 1)
            : Color(.sRGB, red: 0.541, green: 0.604, blue: 0.714, opacity: 1)
    }
    static var sidebarFolderGlyphActive: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.08, green: 0.38, blue: 0.80, opacity: 1)      // #1461cc
            : Color(.sRGB, red: 0.722, green: 0.831, blue: 0.949, opacity: 1)   // #b8d4f2
    }

    // Brand hues for the avatar glyph (neutral tile, coloured glyph).
    static var avatarBrandClaude: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.76, green: 0.52, blue: 0.30, opacity: 1)
            : Color(.sRGB, red: 0.847, green: 0.659, blue: 0.494, opacity: 1)
    }
    static var avatarBrandGPT: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.20, green: 0.55, blue: 0.40, opacity: 1)
            : Color(.sRGB, red: 0.498, green: 0.788, blue: 0.639, opacity: 1)
    }
    static var avatarBrandGemini: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.30, green: 0.48, blue: 0.78, opacity: 1)
            : Color(.sRGB, red: 0.510, green: 0.682, blue: 0.918, opacity: 1)
    }

    // Header / badge hues (muted, kept from the v4 badge palette so the
    // folder-head capsules do not shift with the v5 flow colours).
    static var sidebarMetaRunning: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.25, green: 0.45, blue: 0.72, opacity: 1)
            : Color(.sRGB, red: 0.553, green: 0.706, blue: 0.918, opacity: 1)
    }
    static var sidebarMetaApproval: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.66, green: 0.43, blue: 0.18, opacity: 1)
            : Color(.sRGB, red: 0.851, green: 0.635, blue: 0.443, opacity: 1)
    }
    static var sidebarMetaInput: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.42, green: 0.34, blue: 0.72, opacity: 1)
            : Color(.sRGB, red: 0.671, green: 0.620, blue: 0.906, opacity: 1)
    }
    static var sidebarMetaUnread: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.60, green: 0.45, blue: 0.20, opacity: 1)
            : Color(.sRGB, red: 0.843, green: 0.706, blue: 0.494, opacity: 1)
    }
    static var sidebarMetaFailure: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.72, green: 0.28, blue: 0.33, opacity: 1)
            : Color(.sRGB, red: 0.878, green: 0.557, blue: 0.604, opacity: 1)
    }
    static var sidebarMetaDone: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.17, green: 0.50, blue: 0.36, opacity: 1)
            : Color(.sRGB, red: 0.455, green: 0.761, blue: 0.643, opacity: 1)
    }
    static var sidebarMetaIdle: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.46, green: 0.50, blue: 0.58, opacity: 1)
            : Color(.sRGB, red: 0.478, green: 0.522, blue: 0.600, opacity: 1)
    }
}
