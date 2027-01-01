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
    static func wrapped(_ phase: Double) -> Double {
        phase - floor(phase)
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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarFlowHostingView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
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
        if worktreeParentId != nil || worktreeBranch?.isEmpty == false {
            let path = diskPath
            // Prefer the live branch a tab in this worktree reported (the
            // creation-time `worktreeBranch` goes stale after `git switch`);
            // fall back to the stored capture when no tab has reported yet.
            let live = liveGitStatus(covering: path)?.branch
            let branch = (live?.isEmpty == false ? live : nil) ?? worktreeBranch ?? ""
            return SidebarWorktreeDetail(branch: branch, path: path.path)
        }
        guard let detected = detectedWorktree else { return nil }
        let live = liveGitStatus(covering: detected.root)?.branch
        let branch = (live?.isEmpty == false ? live : nil) ?? detected.branch ?? ""
        return SidebarWorktreeDetail(branch: branch, path: detected.root.path)
    }
}

extension SidebarWorktreeDetail {
    /// Shared hover/accessibility text for the worktree mark and task-row
    /// slot. `removable` appends the click-to-remove hint when the mark is
    /// an action button.
    func tooltip(removable: Bool = false) -> String {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String = trimmed.isEmpty
            ? String.localizedStringWithFormat(
                String(localized: "Worktree · %@", bundle: .ygbxResources),
                path
            )
            : String.localizedStringWithFormat(
                String(localized: "Worktree · branch %@ · %@", bundle: .ygbxResources),
                trimmed,
                path
            )
        guard removable else { return base }
        return base + " · " + String(localized: "Click to remove worktree", bundle: .ygbxResources)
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
        return detail.tooltip(removable: onTap != nil)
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
    // Selection card — derived from the active theme's task surface and
    // selection accent with contrast floors, so the selected row stays
    // unmistakable on every bundled theme (including dark palettes whose
    // legacy `taskSel` differed from `taskBg` by only 1–3% luminance).
    static var sidebarSelectedCardFill: Color { resolved.taskSelectionStyle.fill }
    static var sidebarSelectedCardStroke: Color { resolved.taskSelectionStyle.stroke }
    /// Leading accent bar on the selection card — the "you are here" cue.
    static var sidebarSelectionAccent: Color { resolved.taskSelectionStyle.bar }

    // v5 single cold flow palette — shared by the wire, particles, avatar
    // tile border/glow and the flowing clock. Dark values are the prototype's
    // exact tokens; light themes deepen the same hues so they still read.
    // Latest prototype palette: running blue / approval orange / input violet
    // / unread gold / failure rose. Light themes deepen the same hues so they
    // still read on white chrome.
    static var sidebarFlowRunning: Color {
        resolved.eyeCarePalette?.flowRunning
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.239, green: 0.435, blue: 0.769, opacity: 1)   // #3d6fc4
                : Color(.sRGB, red: 0.561, green: 0.714, blue: 0.894, opacity: 1))  // #8fb6e4
    }
    static var sidebarFlowApproval: Color {
        resolved.eyeCarePalette?.flowApproval
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.761, green: 0.451, blue: 0.122, opacity: 1)   // #c2731f
                : Color(.sRGB, red: 0.831, green: 0.592, blue: 0.373, opacity: 1))  // #d4975f
    }
    static var sidebarFlowInput: Color {
        resolved.eyeCarePalette?.flowInput
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.482, green: 0.373, blue: 0.831, opacity: 1)   // #7b5fd4
                : Color(.sRGB, red: 0.671, green: 0.620, blue: 0.910, opacity: 1))  // #ab9ee8
    }
    static var sidebarFlowUnread: Color {
        resolved.eyeCarePalette?.flowUnread
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.541, green: 0.408, blue: 0.125, opacity: 1)   // #8a6820
                : Color(.sRGB, red: 0.851, green: 0.706, blue: 0.478, opacity: 1))  // #d9b47a
    }
    static var sidebarFlowFailure: Color {
        resolved.eyeCarePalette?.flowFailure
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.753, green: 0.337, blue: 0.400, opacity: 1)   // #c05666
                : Color(.sRGB, red: 0.788, green: 0.545, blue: 0.584, opacity: 1))  // #c98b95
    }
    /// Effort chip hues for the model readout (max orange / high violet /
    /// medium blue / low muted), matching the prototype's `.model-effort`.
    static func sidebarEffortTint(_ effort: String) -> Color {
        switch effort.lowercased() {
        case "max":
            return sidebarFlowApproval
        case "high", "xhigh":
            if let ec = resolved.eyeCarePalette { return ec.gitViolet }
            return resolved.isLight
                ? Color(.sRGB, red: 0.482, green: 0.373, blue: 0.831, opacity: 1)   // #7b5fd4
                : Color(.sRGB, red: 0.784, green: 0.722, blue: 1.0, opacity: 1)     // #c8b8ff
        case "medium":
            if let ec = resolved.eyeCarePalette { return ec.gitAccent }
            return resolved.isLight
                ? Color(.sRGB, red: 0.369, green: 0.510, blue: 0.780, opacity: 1)   // #5e82c7
                : Color(.sRGB, red: 0.561, green: 0.659, blue: 0.847, opacity: 1)   // #8fa8d8
        default:
            return sidebarFlowQueued
        }
    }
    static var sidebarFlowDone: Color {
        resolved.eyeCarePalette?.flowDone
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.05, green: 0.50, blue: 0.32, opacity: 1)      // #0d8052
                : Color(.sRGB, red: 0.357, green: 0.839, blue: 0.635, opacity: 1))  // #5bd6a2
    }
    static var sidebarFlowQueued: Color {
        resolved.eyeCarePalette?.flowQueued
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.36, green: 0.45, blue: 0.58, opacity: 1)      // #5c7394
                : Color(.sRGB, red: 0.667, green: 0.745, blue: 0.863, opacity: 1))  // #aabedc
    }
    static var sidebarFlowSparkCore: Color {
        resolved.eyeCarePalette?.flowSparkCore
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.04, green: 0.34, blue: 0.80, opacity: 1)      // #0a57cc
                : Color(.sRGB, red: 0.918, green: 0.953, blue: 1.0, opacity: 1))    // #eaf3ff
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
    // Worktree placeholder legibility.
    static var sidebarWorktreeNoStrokeOpacity: Double { resolved.isLight ? 0.36 : 0.22 }
    static var sidebarWorktreeNoIconOpacity: Double { resolved.isLight ? 0.78 : 0.62 }

    // Worktree mark (#8ed7ea family).
    static var sidebarWorktreeTint: Color {
        resolved.eyeCarePalette?.worktreeTint
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.03, green: 0.46, blue: 0.60, opacity: 1)      // #087599
                : Color(.sRGB, red: 0.557, green: 0.843, blue: 0.918, opacity: 1))  // #8ed7ea
    }

    // Avatar tile — neutral glass; brand hue stays on the glyph only.
    static var sidebarTileFillTop: Color {
        resolved.eyeCarePalette.map { $0.tileInk.opacity(0.055) }
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.045)
                : Color.white.opacity(0.055))
    }
    static var sidebarTileFillBottom: Color {
        resolved.eyeCarePalette.map { $0.tileInk.opacity(0.02) }
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.018)
                : Color.white.opacity(0.018))
    }
    static var sidebarTileFillTopSelected: Color {
        resolved.eyeCarePalette.map { $0.tileInk.opacity(0.075) }
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.060)
                : Color.white.opacity(0.075))
    }
    static var sidebarTileFillBottomSelected: Color {
        resolved.eyeCarePalette.map { $0.tileInk.opacity(0.03) }
            ?? (resolved.isLight
                ? Color(.sRGB, red: 0.15, green: 0.20, blue: 0.30, opacity: 0.028)
                : Color.white.opacity(0.030))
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

}
