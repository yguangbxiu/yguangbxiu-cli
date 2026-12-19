import SwiftUI

// MARK: - Row status vocabulary (v5)

/// The single state a task row speaks for: one decision drives the avatar
/// tile's border / glow, the wire branch's colour and cadence, the particle
/// style and the running clock. v5 moved the state off the second line —
/// the tile itself wears it, and the second line now answers "does this task
/// have a worktree?" plus who runs it.
enum SidebarRowStatus: Equatable {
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
            self = .running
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
        isDone: Bool
    ) {
        if isAttention { self = attentionIsQuestion ? .input : .approval }
        else if hasFailure { self = .failure }
        else if isRunning { self = .running }
        else if hasUnread { self = .unread }
        else if isDone { self = .done }
        else { self = .idle }
    }

    var label: String {
        switch self {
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
    /// Continuous left→right sweep: the band travels for the whole lap with
    /// no parked rest phase. Two bands half a lap apart mean a scan is always
    /// crossing the folder/row — never a blank gap.
    static let scanTravelFraction: Double = 1.0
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
        case .running:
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
        case .running:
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
/// Animations are handed to Core Animation / SwiftUI's render server
/// (repeatForever opacity or shadow interpolation) instead of a per-tile
/// TimelineView; only the rare failed state uses a cheap 2Hz periodic tick.
struct AgentAvatarTile: View {
    let agent: AgentTemplate
    let hasAgent: Bool
    var size: CGFloat = Theme.sidebarPrimaryMarkSize
    var isSelected = false
    var status: SidebarRowStatus = .idle
    var isHovered = false
    /// Whether live state effects (ring / pulse / flicker) may animate. False
    /// for a settled 已完成 row: green border stays, every animation stops.
    var flowActive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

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

    private var pulsesOpacity: Bool {
        flowActive && (status == .approval || status == .input || status == .done)
    }

    var body: some View {
        Group {
            if status == .failure, flowActive, !reduceMotion {
                // `tile-fail 1s steps(2, end)`: a hard two-frame flicker.
                TimelineView(.periodic(from: Date(), by: 0.5)) { context in
                    let step = Int(context.date.timeIntervalSinceReferenceDate / 0.5)
                    surface(dimmed: step % 2 == 0)
                }
            } else {
                surface(dimmed: false)
                    .opacity(pulsesOpacity && !reduceMotion ? (pulse ? 0.72 : 1) : 1)
            }
        }
        .onAppear { restartPulse() }
        .onChange(of: status) { _, _ in restartPulse() }
        .onChange(of: flowActive) { _, _ in restartPulse() }
        .onChange(of: reduceMotion) { _, _ in restartPulse() }
    }

    private func surface(dimmed: Bool) -> some View {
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
        .overlay { stateGlowRing }
        .overlay {
            if flowActive, status.showsStateRing {
                SidebarTileStateRing(status: status, tileSize: size)
            }
        }
        .opacity(dimmed ? 0.55 : 1)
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
    /// Running breathes between the 5px/16% and 10px/30% keyframes; every
    /// other state stays a single static glow.
    private var stateGlowRing: some View {
        let running = status == .running && flowActive && !reduceMotion
        let ring: Double = isHighlighted
            ? Theme.sidebarTileRingHighlight
            : (running && pulse ? Theme.sidebarTileRingHighlight - 0.02 : Theme.sidebarTileRingBase)
        let glow: Double = isHighlighted
            ? Theme.sidebarTileGlowHighlight
            : (running
                ? (pulse ? Theme.sidebarTileRunGlowHigh : Theme.sidebarTileRunGlowLow)
                : Theme.sidebarTileGlowBase)
        let glowRadius: CGFloat = isHighlighted ? 11 : (running ? (pulse ? 11 : 5) : 8)
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .stroke(status.tint.opacity(ring), lineWidth: 1)
            .padding(-0.5)
            .shadow(color: status.tint.opacity(glow), radius: glowRadius)
    }

    private func restartPulse() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pulse = false }
        guard flowActive, !reduceMotion else { return }
        let animation: Animation?
        switch status {
        case .running:  animation = .easeInOut(duration: 1.1).repeatForever(autoreverses: true)
        case .approval: animation = .easeInOut(duration: 0.8).repeatForever(autoreverses: true)
        case .input:    animation = .easeInOut(duration: 1.0).repeatForever(autoreverses: true)
        case .done:     animation = .easeInOut(duration: 1.6).repeatForever(autoreverses: true)
        case .unread, .failure, .idle: animation = nil
        }
        guard let animation else { return }
        DispatchQueue.main.async {
            withAnimation(animation) { pulse = true }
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
    /// Non-nil only for worktree child workspaces (a source folder never has
    /// one). Mirrors the prototype's `taskWorktree()` — the mark answers
    /// has / has-not; the branch + path live in the hover tooltip.
    var sidebarWorktreeDetail: SidebarWorktreeDetail? {
        guard worktreeParentId != nil else { return nil }
        return SidebarWorktreeDetail(
            branch: worktreeBranch ?? "",
            path: diskPath.path
        )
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
/// a gentle cold glow breath (`folder-hint 3.4s ease-in-out`), animated on the
/// render server instead of redrawing every frame in SwiftUI.
struct SidebarFolderGlyph: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            glyph
                .foregroundStyle(active ? Theme.sidebarFolderGlyphActive : Theme.sidebarFolderGlyph)
                .shadow(
                    color: active
                        ? (reduceMotion ? Theme.sidebarGlyphGlowStatic : Theme.sidebarGlyphGlowLow)
                        : .clear,
                    radius: active ? (reduceMotion ? 4 : Theme.sidebarGlyphGlowLowRadius) : 0
                )
                .opacity(active && !reduceMotion ? (pulse ? 1 : 0.88) : 1)
            if active, !reduceMotion {
                glyph
                    .foregroundStyle(Theme.sidebarFolderGlyphActive)
                    .shadow(color: Theme.sidebarGlyphGlowHigh, radius: Theme.sidebarGlyphGlowHighRadius)
                    .opacity(pulse ? 1 : 0)
            }
        }
        .frame(width: 18, height: 18)
        .onAppear { syncPulse() }
        .onChange(of: active) { _, _ in syncPulse() }
        .onChange(of: reduceMotion) { _, _ in syncPulse() }
    }

    private var glyph: some View {
        Image(systemName: "folder")
            .font(Theme.sidebarSystem(size: 15, weight: .medium))
            .frame(width: 18, height: 18)
    }

    private func syncPulse() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pulse = false }
        guard active, !reduceMotion else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: SidebarFlowMotion.folderGlyphHalfCycle).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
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
    // Selection card — quiet cool slate fill + 1px hairline (radius 11).
    static var sidebarSelectedCardFill: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.42, green: 0.52, blue: 0.72, opacity: 0.085)
            : Color(.sRGB, red: 0.588, green: 0.675, blue: 0.824, opacity: 0.10)
    }
    static var sidebarSelectedCardStroke: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.28, green: 0.40, blue: 0.60, opacity: 0.24)
            : Color(.sRGB, red: 0.745, green: 0.824, blue: 0.941, opacity: 0.16)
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
