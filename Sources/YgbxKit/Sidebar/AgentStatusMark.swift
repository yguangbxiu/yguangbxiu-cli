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
