import SwiftUI

// MARK: - v4 row vocabulary

/// The single state a task row speaks for, v4 edition: one decision drives the
/// avatar tile, the status glyph + word, the wire branch's colour and the
/// running clock — the row itself no longer wears a coloured wash or a border.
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

    /// Pure form for tests: the same precedence the mark used, with unread
    /// falling between running and done.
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

    /// Branch flow kind for the wire. Only live states flow; done/idle are
    /// structural static branches. `showsSelection` is applied by the caller
    /// through `StatusFlowKind.forRow` (unread drops off the selected row).
    var flowKind: StatusFlowKind? {
        switch self {
        case .running:  return .running
        case .approval: return .attention
        case .input:    return .input
        case .unread:   return .unread
        case .failure:  return .failure
        case .done, .idle: return nil
        }
    }

    @MainActor
    var tint: Color {
        switch self {
        case .running:  return Theme.sidebarMetaRunning
        case .approval: return Theme.sidebarMetaApproval
        case .input:    return Theme.sidebarMetaInput
        case .unread:   return Theme.sidebarMetaUnread
        case .failure:  return Theme.sidebarMetaFailure
        case .done:     return Theme.sidebarMetaDone
        case .idle:     return Theme.sidebarMetaIdle
        }
    }
}

/// Small status marker at the start of the row's second line:
/// running is a 2×4 dot matrix that gently shimmers, every other state a
/// single coloured dot. Mirrors the prototype's `.state-glyph`.
struct SidebarStatusGlyph: View {
    let status: SidebarRowStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if status == .running {
            matrix
        } else {
            Circle()
                .fill(status.tint)
                .frame(width: 5, height: 5)
                .shadow(color: status.tint.opacity(status == .idle ? 0 : 0.32), radius: 2)
        }
    }

    private var matrix: some View {
        Group {
            if reduceMotion {
                cells { index in index % 2 == 0 ? 0.7 : 0.4 }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    cells { index in
                        // Each dot breathes at a third of the cycle with a
                        // staggered offset; the grid reads as working, never blinking.
                        let phase = (time / 1.35) - Double(index) * 0.11
                        let wave = (sin(phase * 2 * Double.pi) + 1) / 2
                        return 0.28 + 0.72 * wave
                    }
                }
            }
        }
        .frame(width: 8, height: 11)
    }

    private func cells(_ opacity: @escaping (Int) -> Double) -> some View {
        VStack(spacing: 1) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(0..<2, id: \.self) { column in
                        Circle()
                            .fill(status.tint)
                            .frame(width: 2, height: 2)
                            .opacity(opacity(row * 2 + column))
                    }
                }
            }
        }
    }
}

/// Neutral glass avatar tile (26pt, radius 9, cool 1px outline). Answers only
/// "who is running": brand colour lives on the glyph, never on the tile's fill
/// or border. Plain shell tasks get a dashed tile with a `>_` prompt.
struct AgentAvatarTile: View {
    let agent: AgentTemplate
    let hasAgent: Bool
    var size: CGFloat = Theme.sidebarPrimaryMarkSize
    var isSelected = false

    init(session: Session, size: CGFloat = Theme.sidebarPrimaryMarkSize, isSelected: Bool = false) {
        self.agent = session.displayAgent
        self.hasAgent = !session.displayAgent.isShell
        self.size = size
        self.isSelected = isSelected
    }

    init(agent: AgentTemplate, size: CGFloat = Theme.sidebarPrimaryMarkSize, isSelected: Bool = false) {
        self.agent = agent
        self.hasAgent = !agent.isShell
        self.size = size
        self.isSelected = isSelected
    }

    private var radius: CGFloat { size <= 22 ? 7 : 8 }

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
        .overlay {
            if hasAgent {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        isSelected ? Theme.sidebarTileStrokeSelected : Theme.sidebarTileStroke,
                        lineWidth: 1
                    )
            } else {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        Theme.chromeForeground.opacity(0.16),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                    )
            }
        }
        .accessibilityHidden(true)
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

// MARK: - Folder chrome helpers

/// The header's quiet backdrop (v4 refined): a flat neutral strip that
/// lightens on hover and for pinned folders; when the folder holds any stateful
/// task (`active`) it gains a subtle top gradient, a faint cool band sweeping
/// right→left across the face, and a 2px glint riding the bottom hairline
/// toward the trunk exit. Reduce Motion keeps a static mid-line glint.
struct FolderHeaderBackdrop: View {
    let active: Bool
    var isPinned: Bool = false
    var isHovered: Bool = false
    var showsHairline: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let sheenCycle: TimeInterval = 4.8
    static let glintCycle: TimeInterval = 3.8

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            ZStack(alignment: .topLeading) {
                baseFill
                if active, !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                        let phase = Self.phase(context.date, cycle: Self.sheenCycle)
                        LinearGradient(
                            stops: [
                                .init(color: Theme.sidebarIce.opacity(0.00), location: 0.28),
                                .init(color: Theme.sidebarIce.opacity(0.045), location: 0.43),
                                .init(color: Theme.sidebarIce.opacity(0.10), location: 0.50),
                                .init(color: Theme.sidebarIce.opacity(0.045), location: 0.57),
                                .init(color: Theme.sidebarIce.opacity(0.00), location: 0.72),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: w * 0.44, height: h)
                        .offset(x: w * (0.98 - phase * 1.4))
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(showsHairline
                              ? (active ? Theme.sidebarIce.opacity(0.16) : Theme.chromeForeground.opacity(0.055))
                              : Color.clear)
                        .frame(height: 1)
                    if active, showsHairline {
                        if reduceMotion {
                            glintBar()
                                .frame(width: w * 0.38, height: 2)
                                .offset(x: w * 0.31)
                                .opacity(0.55)
                        } else {
                            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                                let phase = Self.phase(context.date, cycle: Self.glintCycle)
                                let envelope = Self.glintEnvelope(phase)
                                glintBar()
                                    .frame(width: w * 0.38, height: 2)
                                    .offset(x: w * (1.023 - phase * 1.426))
                                    .opacity(envelope)
                                    .shadow(color: Theme.sidebarIce.opacity(0.42), radius: 2)
                            }
                            .allowsHitTesting(false)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var baseFill: some View {
        if active {
            LinearGradient(
                colors: [
                    Theme.chromeForeground.opacity(0.028),
                    Theme.chromeForeground.opacity(0.016),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            Theme.chromeForeground.opacity(isHovered ? 0.034 : (isPinned ? 0.026 : 0.022))
        }
    }

    private func glintBar() -> some View {
        LinearGradient(
            stops: [
                .init(color: Theme.sidebarIce.opacity(0.00), location: 0.00),
                .init(color: Theme.sidebarIce.opacity(0.08), location: 0.20),
                .init(color: Theme.sidebarIce.opacity(0.38), location: 0.40),
                .init(color: Theme.sidebarGlintCore.opacity(0.72), location: 0.50),
                .init(color: Theme.sidebarIce.opacity(0.38), location: 0.60),
                .init(color: Theme.sidebarIce.opacity(0.08), location: 0.80),
                .init(color: Theme.sidebarIce.opacity(0.00), location: 1.00),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static func phase(_ date: Date, cycle: TimeInterval) -> Double {
        let raw = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        return (raw < 0 ? raw + cycle : raw) / cycle
    }

    static func glintEnvelope(_ phase: Double) -> Double {
        if phase < 0.12 { return phase / 0.12 }
        if phase > 0.88 { return max(0, (1 - phase) / 0.12) }
        return 1
    }
}

/// The outline folder glyph in the header. When the folder is active it gets a
/// gentle cold glow breath; otherwise it is simply neutral.
struct SidebarFolderGlyph: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if active, !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                    let breath = Self.breath(context.date, cycle: 3.4)
                    glyph
                        .opacity(0.88 + 0.12 * breath)
                        .shadow(color: Theme.sidebarIce.opacity(0.18 + 0.30 * breath), radius: 1.5 + 3.5 * breath)
                }
            } else if active {
                glyph.shadow(color: Theme.sidebarIce.opacity(0.42), radius: 4)
            } else {
                glyph
            }
        }
    }

    private var glyph: some View {
        Image(systemName: "folder")
            .font(Theme.sidebarSystem(size: 15, weight: .medium))
            .foregroundStyle(active ? Theme.sidebarIce : Theme.sidebarFolderGlyph)
            .frame(width: 18, height: 18)
    }

    static func breath(_ date: Date, cycle: TimeInterval) -> Double {
        let raw = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        let phase = (raw < 0 ? raw + cycle : raw) / cycle
        return (1 - cos(phase * 2 * Double.pi)) / 2
    }
}

/// Whole-folder activity chrome: soft cool container border with a breathing
/// halo + one slow cool band sweeping top-to-bottom behind rows, cards and
/// wires. Only applied when the folder holds a stateful task.
struct SidebarFolderChrome: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let borderCycle: TimeInterval = 4.8
    static let bodyCycle: TimeInterval = 6.2

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.sidebarFolderContainerFill)
                        if active, !reduceMotion {
                            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                                let phase = FolderHeaderBackdrop.phase(context.date, cycle: Self.bodyCycle)
                                let h = proxy.size.height
                                LinearGradient(
                                    stops: [
                                        .init(color: Theme.sidebarIce.opacity(0.00), location: 0.30),
                                        .init(color: Theme.sidebarIce.opacity(0.025), location: 0.44),
                                        .init(color: Theme.sidebarIce.opacity(0.055), location: 0.50),
                                        .init(color: Theme.sidebarIce.opacity(0.025), location: 0.56),
                                        .init(color: Theme.sidebarIce.opacity(0.00), location: 0.70),
                                        .init(color: Theme.sidebarIce.opacity(0.00), location: 1.00),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(width: proxy.size.width, height: h * 0.36)
                                .offset(y: h * (-0.352 + phase * 1.344))
                                .opacity(Self.bodyEnvelope(phase))
                            }
                            .allowsHitTesting(false)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                if active, !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                        let breath = SidebarFolderGlyph.breath(context.date, cycle: Self.borderCycle)
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.sidebarIce.opacity(0.10 + 0.09 * breath), lineWidth: 1)
                            .shadow(color: Theme.sidebarIce.opacity(0.035 + 0.035 * breath), radius: 10 + 6 * breath)
                    }
                    .allowsHitTesting(false)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            active ? Theme.sidebarIce.opacity(0.12) : Theme.sidebarFolderContainerStroke,
                            lineWidth: 1
                        )
                        .shadow(color: active ? Theme.sidebarIce.opacity(0.05) : .clear, radius: active ? 14 : 0)
                        .allowsHitTesting(false)
                }
            }
    }

    static func bodyEnvelope(_ phase: Double) -> Double {
        if phase < 0.10 { return phase / 0.10 }
        if phase > 0.90 { return max(0, (1 - phase) / 0.10) }
        return 1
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

/// The project head's trailing action button (v4 refined): a ghost glyph
/// that is invisible at rest and appears when the header is hovered/focused
/// (or when it is an ON toggle — the pin of a pinned folder). No glass box or
/// outline; hovering paints a soft neutral pill behind the icon.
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
    /// True when the folder holds any task that is alive or owes the user
    /// something (running / blocked on an answer / unread / failed). Drives the
    /// folder-level chrome (container breath, header sheen/glint, glyph glow)
    /// and the trunk's icy flow; an idle folder stays completely still.
    var sidebarFolderActive: Bool {
        if runningTaskCount > 0 || attentionTaskCount > 0 || unseenResultCount > 0 {
            return true
        }
        return taskRows.contains { SessionActivityReadout(session: $0.session).hasFailure }
    }
}

// MARK: - Theme tokens (v4)

extension Theme {
    // Selection card — quiet cool slate fill + 1px hairline (radius 11).
    static var sidebarSelectedCardFill: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.42, green: 0.52, blue: 0.72, opacity: 0.085)
            : Color(.sRGB, red: 0.588, green: 0.675, blue: 0.824, opacity: 0.10)
    }
    static var sidebarSelectedCardStroke: Color {
        resolved.isLight
            ? Color(.sRGB, red: 0.32, green: 0.42, blue: 0.60, opacity: 0.16)
            : Color(.sRGB, red: 0.745, green: 0.824, blue: 0.941, opacity: 0.16)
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
    /// Icy blue used by every folder-level hint (glint, sheen, glow, border).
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

    // Second-line state word / glyph hues (muted, matching the flow palette).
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
