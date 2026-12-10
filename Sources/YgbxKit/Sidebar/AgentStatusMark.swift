import SwiftUI

/// Which state the composite mark shows. The order is the app-wide precedence
/// (attention > failure > running > done > idle), shared with
/// `SessionActivityReadout` so the mark, row tint and flash cannot disagree.
enum AgentStatusRing: String, Equatable {
    case idle
    case running
    case attention
    case failure
    case done
}

/// Pure decision layer behind `AgentStatusMark`. Kept free of SwiftUI so the
/// precedence and the custom-agent tile rule can be unit-tested directly.
struct AgentStatusPresentation: Equatable {
    let hasAgent: Bool
    let isCustom: Bool
    let ring: AgentStatusRing
    /// `nil` = no pip, `""` = running spinner, otherwise the glyph drawn in it.
    let pip: String?

    init(
        hasAgent: Bool,
        template: AgentTemplate? = nil,
        state: SessionActivityState,
        hasFailure: Bool,
        isDone: Bool
    ) {
        let ring = Self.ring(state: state, hasFailure: hasFailure, isDone: isDone)
        self.hasAgent = hasAgent
        self.isCustom = template.map { Self.isCustom($0) } ?? false
        self.ring = ring
        self.pip = Self.pip(for: ring)
    }

    /// Direct value init, used by tests and by any caller that already resolved
    /// the state elsewhere. The primary init derives these from a session.
    init(hasAgent: Bool, isCustom: Bool, ring: AgentStatusRing, pip: String?) {
        self.hasAgent = hasAgent
        self.isCustom = isCustom
        self.ring = ring
        self.pip = pip
    }

    static func ring(
        state: SessionActivityState,
        hasFailure: Bool,
        isDone: Bool
    ) -> AgentStatusRing {
        if state == .attention { return .attention }
        if hasFailure { return .failure }
        if state == .running { return .running }
        if isDone { return .done }
        return .idle
    }

    static func pip(for ring: AgentStatusRing) -> String? {
        switch ring {
        case .attention: return "!"
        case .failure: return "✕"
        case .done: return "✓"
        case .running: return ""
        case .idle: return nil
        }
    }

    /// A custom agent has no builtin brand mark, so its glyph gets a neutral
    /// tile to sit on instead of floating in the square. Terminal presets are
    /// shell templates and never reach this path, but exclude them here too
    /// so the predicate says exactly "user-defined agent".
    static func isCustom(_ template: AgentTemplate) -> Bool {
        !template.isShell && !AgentTemplate.builtin.contains { $0.id == template.id }
    }
}

/// The sidebar's single leading mark: the agent's glyph fills a rounded square,
/// and the state lives only in a separated pip at its bottom-right. Every ring
/// is deliberately weak — the glyph and the pip symbol are the two focal points.
struct AgentStatusMark: View {
    let session: Session
    var size: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activity: SessionActivityReadout { SessionActivityReadout(session: session) }
    private var agent: AgentTemplate { session.displayAgent }

    private var presentation: AgentStatusPresentation {
        AgentStatusPresentation(
            hasAgent: !agent.isShell,
            template: agent.isShell ? nil : agent,
            state: activity.state,
            hasFailure: activity.hasFailure,
            isDone: activity.isDone
        )
    }

    var body: some View {
        ZStack {
            if presentation.hasAgent {
                tile
                softRing
                glyph
                pip
            } else {
                ActivityMark(
                    state: activity.state,
                    hasFailure: activity.hasFailure,
                    isDone: activity.isDone,
                    size: 16
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(helpText)
        .help(helpText)
    }

    /// A 1pt hairline is enough to hold the square's shape; no status colour
    /// here. Status colour belongs to the pip and, when it moves, the soft ring.
    private var tile: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(Theme.chromeForeground.opacity(0.035))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Theme.chromeHairline, lineWidth: 1)
            }
    }

    /// Only running and attention (the moving states) draw a ring, and even
    /// that ring is half-transparent and only breathes in opacity — never
    /// scales, never glows. The static states stay quiet.
    @ViewBuilder
    private var softRing: some View {
        if presentation.ring == .running || presentation.ring == .attention {
            TimelineView(
                .animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)
            ) { context in
                let period = presentation.ring == .running ? 1.8 : 2.4
                let eased = (1 - cos(ActivityMark.phase(context.date, period: period) * 2 * .pi)) / 2
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(ringColor.opacity(0.45 + 0.33 * eased), lineWidth: 1.4)
            }
        }
    }

    @ViewBuilder
    private var glyph: some View {
        ZStack {
            if presentation.isCustom {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Theme.chromeForeground.opacity(0.05))
                    .frame(width: 22, height: 22)
            }
            AgentIconView(asset: agent.iconAsset, fallbackSymbol: agent.symbol, size: 21)
        }
    }

    /// The pip sits outside the square with a ring of sidebar background
    /// between them. Its own stroke is half-transparent; only the glyph inside
    /// (or the running spinner) carries the full status colour.
    @ViewBuilder
    private var pip: some View {
        if let text = presentation.pip {
            ZStack {
                Circle()
                    .fill(Theme.chromeBackground)
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(Theme.chromeHover)
                    .overlay {
                        Circle().strokeBorder(ringColor.opacity(0.6), lineWidth: 1)
                    }
                    .frame(width: 14, height: 14)
                if text.isEmpty {
                    ActivitySpinner(side: 9, color: ringColor.opacity(0.75), showsHalo: false)
                } else {
                    Text(verbatim: text)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(ringColor)
                }
            }
            .frame(width: 18, height: 18)
            .offset(x: 8, y: 8)
        }
    }

    private var ringColor: Color {
        switch presentation.ring {
        case .idle: return Theme.taskIdleDot
        case .running: return Theme.activityRunningInk
        case .attention: return Theme.activityAttentionInk
        case .failure: return Theme.activityFailureInk
        case .done: return Theme.activitySuccessInk
        }
    }

    private var helpText: String {
        let who = presentation.hasAgent ? agent.title : "终端"
        return "\(who) · \(activity.label)"
    }
}
