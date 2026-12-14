import SwiftUI

/// Which state the mark shows. The order is the app-wide precedence
/// (attention > failure > running > done > idle), shared with
/// `SessionActivityReadout` so the mark, row tint and flash cannot disagree.
enum AgentStatusRing: String, Equatable {
    case idle
    case running
    case attention
    case failure
    case done
}

/// Why this agent is waiting on you — only meaningful for `.attention`.
/// `nil` from the declaration means the program said "blocked" without saying
/// why, so it falls back to the approval shape.
enum AgentAttentionKind: Equatable {
    /// `permission` / `auth`: it wants you to allow something.
    case approval
    /// `question`: it wants an answer (ABCD prompt, free text).
    case question
    /// No declaration, or a hook-level attention with no reason attached.
    case unspecified
}

/// How the status ring is drawn. In this model the ring alone carries the
/// state, so the drawing style has to say something *besides* colour — a
/// colour-blind reader still sees running (an arc), waiting (dashes), and
/// finished (a solid line).
enum AgentStatusStroke: Equatable {
    case solid
    case dashed
    case dotted
    /// A quarter arc that rotates: "in flight".
    case arc
    /// Barely-there dashes: nothing has happened here yet.
    case faintDashed
}

/// Pure decision layer behind `AgentStatusMark`. Kept free of SwiftUI so the
/// precedence, the stroke vocabulary and the custom-agent rule can be
/// unit-tested directly.
struct AgentStatusPresentation: Equatable {
    let hasAgent: Bool
    let isCustom: Bool
    let ring: AgentStatusRing
    let stroke: AgentStatusStroke

    init(
        hasAgent: Bool,
        template: AgentTemplate? = nil,
        state: SessionActivityState,
        hasFailure: Bool,
        isDone: Bool,
        attention: AgentAttentionKind = .unspecified
    ) {
        let ring = Self.ring(state: state, hasFailure: hasFailure, isDone: isDone)
        self.hasAgent = hasAgent
        self.isCustom = template.map { Self.isCustom($0) } ?? false
        self.ring = ring
        self.stroke = Self.stroke(for: ring, attention: attention)
    }

    /// Direct value init, used by tests and by any caller that already resolved
    /// the state elsewhere. The primary init derives these from a session.
    init(hasAgent: Bool, isCustom: Bool, ring: AgentStatusRing, stroke: AgentStatusStroke) {
        self.hasAgent = hasAgent
        self.isCustom = isCustom
        self.ring = ring
        self.stroke = stroke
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

    static func stroke(
        for ring: AgentStatusRing,
        attention: AgentAttentionKind
    ) -> AgentStatusStroke {
        switch ring {
        case .running:   return .arc
        // Two different asks get two different line styles: "allow this" can
        // be answered with one click, "answer this" needs typing.
        case .attention: return attention == .question ? .dotted : .dashed
        case .failure, .done: return .solid
        case .idle:      return .faintDashed
        }
    }

    /// `blocked(kind:)` is the only place the app is told *why* it is being
    /// waited on; without a live declaration the state is still attention
    /// (a hook event or OSC 21337), so the shape falls back to approval.
    static func attentionKind(from phase: ProgramStatusMarker.Phase?) -> AgentAttentionKind {
        guard case .blocked(let kind) = phase else { return .unspecified }
        switch kind {
        case .permission, .auth: return .approval
        case .question:          return .question
        case .none:              return .unspecified
        }
    }

    /// A custom agent has no builtin brand mark, so its glyph gets a neutral
    /// disc to sit on instead of floating in the circle. Terminal presets are
    /// shell templates and never reach this path, but exclude them here too
    /// so the predicate says exactly "user-defined agent".
    static func isCustom(_ template: AgentTemplate) -> Bool {
        !template.isShell && !AgentTemplate.builtin.contains { $0.id == template.id }
    }
}

/// The sidebar's single leading mark: the agent's glyph sits inside one
/// circle, and that circle's *ring* is the state — a rotating arc while it
/// works, dashes while it waits on you, a solid line once it is done or
/// failed, a barely-there dashed ring before anything happened.
///
/// The state used to live in a pip pinned to the glyph's bottom-right corner.
/// At 24pt that put two focal points inside one small square and the pip
/// covered the glyph; the ring has room to speak on its own.
struct AgentStatusMark: View {
    let session: Session
    var size: CGFloat = Theme.sidebarPrimaryMarkSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activity: SessionActivityReadout { SessionActivityReadout(session: session) }
    private var agent: AgentTemplate { session.displayAgent }

    private var presentation: AgentStatusPresentation {
        AgentStatusPresentation(
            hasAgent: !agent.isShell,
            template: agent.isShell ? nil : agent,
            state: activity.state,
            hasFailure: activity.hasFailure,
            isDone: activity.isDone,
            attention: attentionKind
        )
    }

    private var attentionKind: AgentAttentionKind {
        AgentStatusPresentation.attentionKind(from: session.programStatusPhase)
    }

    var body: some View {
        ZStack {
            disc
            stateRing
            glyph
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(helpText)
        .help(helpText)
    }

    private var lineWidth: CGFloat { size <= 22 ? 1.4 : 1.6 }

    /// A hairline circle holds the shape when the ring itself is dashes or an
    /// arc, so the mark never looks like a glyph floating in space.
    private var disc: some View {
        ZStack {
            Circle().fill(Theme.chromeForeground.opacity(0.035))
            Circle().strokeBorder(ringColor.opacity(baseRingOpacity), lineWidth: 1)
        }
    }

    private var baseRingOpacity: Double {
        switch presentation.ring {
        case .idle:      return 0.10
        case .failure:   return 0.28
        case .running, .done, .attention: return 0.24
        }
    }

    @ViewBuilder
    private var glyph: some View {
        ZStack {
            if presentation.isCustom {
                Circle()
                    .fill(Theme.chromeForeground.opacity(0.05))
                    .frame(width: size * 0.7, height: size * 0.7)
            }
            AgentIconView(
                asset: agent.iconAsset,
                fallbackSymbol: agent.symbol,
                size: size * 0.58
            )
        }
    }

    @ViewBuilder
    private var stateRing: some View {
        switch presentation.stroke {
        case .solid:
            Circle().strokeBorder(ringColor, lineWidth: solidWidth)
        case .faintDashed:
            Circle().strokeBorder(
                ringColor.opacity(0.34),
                style: StrokeStyle(lineWidth: lineWidth * 0.75, dash: [2, 3])
            )
        case .dashed:
            breathingRing(dash: [3, 2.4], cap: .butt, width: lineWidth)
        case .dotted:
            breathingRing(dash: [0.6, 2.8], cap: .round, width: lineWidth * 1.15)
        case .arc:
            spinningArc
        }
    }

    /// Failure reads one notch heavier than done: both are solid, and colour
    /// alone must not be what separates "finished" from "broke".
    private var solidWidth: CGFloat {
        presentation.ring == .failure ? lineWidth * 1.25 : lineWidth
    }

    /// Waiting states breathe in opacity only — never scale, never glow.
    /// Paused by `reduceMotion`, which leaves the dashes visible.
    private func breathingRing(dash: [CGFloat], cap: CGLineCap, width: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
            let period: Double = presentation.ring == .attention ? 2.4 : 2.0
            let eased = (1 - cos(ActivityMark.phase(context.date, period: period) * 2 * .pi)) / 2
            Circle().strokeBorder(
                ringColor.opacity(0.5 + 0.4 * eased),
                style: StrokeStyle(lineWidth: width, lineCap: cap, dash: dash)
            )
        }
    }

    private var spinningArc: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
            let phase = ActivityMark.phase(context.date, period: 1.15)
            Circle()
                .inset(by: lineWidth / 2)
                .trim(from: 0, to: 0.26)
                .stroke(ringColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(phase * 360))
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
        let who = presentation.hasAgent
            ? agent.title
            : String(localized: "Terminal", bundle: .ygbxResources)
        return "\(who) · \(activity.label)"
    }
}
