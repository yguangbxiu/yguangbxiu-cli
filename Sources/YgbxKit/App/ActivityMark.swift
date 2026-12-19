import SwiftUI

/// One read of a session's status, shared by every surface that shows it.
///
/// The mark's precedence (attention > failure > running > idle) is encoded
/// here once, so the glyph, the row tint, the transition flash and the spoken
/// label can never disagree about what a row is doing.
@MainActor
struct SessionActivityReadout {
    let state: SessionActivityState
    let hasFailure: Bool
    let runningSince: Date?
    /// When the last turn reported *done* — the difference between "finished"
    /// and "nothing ever happened here".
    let completedAt: Date?
    /// True only during the short 已完成 celebration window; the green ✓ and
    /// static green border stay afterwards, but flowing effects stop.
    let doneFlowActive: Bool
    /// A program-declared hint for the attention state (OSC 7501 `blocked`
    /// message, e.g. "等待回答：…"). Tooltip-only — never drives state or tint.
    let detail: String?

    init(session: Session) {
        state = session.displayActivityState
        hasFailure = session.lastCommandExit.map { $0 != 0 } ?? false
        runningSince = session.runningSince
        // A successful shell command is a finished run too: without this a
        // terminal returning to its prompt stepped straight back to idle and
        // lost its 已完成 state (and every sidebar effect with it).
        let shellDone = session.lastCompletedCommand.flatMap { command in
            command.exit == 0 ? command.finishedAt : nil
        }
        completedAt = session.lastTurnCompletedAt ?? shellDone
        doneFlowActive = session.doneFlowActive
        detail = state == .attention ? session.programStatusMessage : nil
    }

    /// Running *as the row paints it*: attention and failure outrank running,
    /// so a row can never look "in flight" and "needs you" at the same time.
    var isRunning: Bool { state == .running && !hasFailure }

    /// Quiet *and* something finished: the green ✓. Attention and failure
    /// still outrank it, so a broken or blocked tab never wears the check.
    var isDone: Bool { state == .idle && !hasFailure && completedAt != nil }

    /// The flowing 已完成 effects (tile ring / row border + scan / wire flow /
    /// folder scan) only for the bounded celebration window. Settled done
    /// keeps the green ✓ and static border and mounts no animated layers.
    var showsDoneFlow: Bool { isDone && doneFlowActive }

    var tint: Color {
        if state == .attention { return Theme.activityAttentionInk }
        if hasFailure { return Theme.activityFailureInk }
        if state == .running { return Theme.activityRunningInk }
        if isDone { return Theme.activitySuccessInk }
        return Theme.taskIdleDot
    }

    /// Changes exactly on a transition — remembers which run, so a re-fired
    /// `.running` from the next turn is not mistaken for a fresh start.
    var signature: String {
        let kind: String
        if state == .attention {
            kind = "attention"
        } else if hasFailure {
            kind = "failure"
        } else if state == .running {
            kind = "running"
        } else if isDone {
            kind = "done"
        } else {
            kind = "idle"
        }
        // Both stamps ride along: a fresh run or a fresh completion is its own
        // transition, so the row flashes again on the next turn.
        let run = runningSince?.timeIntervalSinceReferenceDate ?? 0
        let done = completedAt?.timeIntervalSinceReferenceDate ?? 0
        return "\(kind)-\(run)-\(done)"
    }

    /// The tooltip's status line — the same precedence, spoken.
    var label: String {
        if state == .attention {
            if let detail, !detail.isEmpty {
                return String.localizedStringWithFormat(
                    String(localized: "Waiting for you · %@", bundle: .ygbxResources), detail
                )
            }
            return String(localized: "Waiting for you", bundle: .ygbxResources)
        }
        if hasFailure {
            return String(localized: "The last command failed", bundle: .ygbxResources)
        }
        if state == .running {
            guard let clock = SidebarListRules.elapsedClock(since: runningSince) else {
                return String(localized: "Working", bundle: .ygbxResources)
            }
            return String.localizedStringWithFormat(
                String(localized: "Working · %@ elapsed", bundle: .ygbxResources), clock
            )
        }
        return isDone
            ? String(localized: "Finished", bundle: .ygbxResources)
            : String(localized: "Idle", bundle: .ygbxResources)
    }
}

/// `.status-dot` from `prototype-gui-v3.html`, rebuilt as **shape + colour**
/// instead of a coloured dot for every state.
///
/// The redesign answers one question the old 7pt circle could not: "which
/// task is executing right now?". Running is the only state that *moves* — a
/// permanently spinning arc — so it reads from across the room; every other
/// state stays still and is told apart by shape (`!` / `✕` / hollow ring),
/// which also keeps them legible without colour vision.
///
/// One owner for all four surfaces that show activity: sidebar task rows,
/// conversation rows, pane headers and the project head's live badge.
struct ActivityMark: View {
    let state: SessionActivityState
    var hasFailure = false
    /// A quiet tab whose last turn reported done: green ✓ instead of the
    /// hollow "nothing has happened" ring.
    var isDone = false
    var size: CGFloat = 13

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// Precedence is the app-wide one: attention > failure > running > idle.
    @ViewBuilder
    private var content: some View {
        if state == .attention {
            attentionMark
        } else if hasFailure {
            failureMark
        } else if state == .running {
            ActivitySpinner(side: size, showsHalo: true)
        } else if isDone {
            doneMark
        } else {
            Circle()
                .strokeBorder(Theme.taskIdleDot, lineWidth: 1.2)
                .frame(width: size * 0.46, height: size * 0.46)
        }
    }

    /// A hollow ring breathing slowly around a hard `!` — "blocked, waiting on
    /// you". No rotation: rotation belongs to running and nothing else.
    private var attentionMark: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
            let eased = (1 - cos(Self.phase(context.date, period: 2.4) * 2 * .pi)) / 2
            ZStack {
                Circle()
                    .strokeBorder(Theme.activityAttentionInk.opacity(0.45 + 0.35 * eased), lineWidth: 1.4)
                    .scaleEffect(1 + 0.1 * eased)
                Text(verbatim: "!")
                    .font(.system(size: size * 0.72, weight: .heavy))
                    .foregroundStyle(Theme.activityAttentionInk)
            }
        }
    }

    /// The prototype's `.status-dot.done`: a bare green check, no disc — a
    /// filled circle here would compete with the failure disc at a glance.
    private var doneMark: some View {
        Text(verbatim: "✓")
            .font(.system(size: size * 0.82, weight: .bold))
            .foregroundStyle(Theme.activitySuccessInk)
    }

    private var failureMark: some View {
        ZStack {
            Circle().fill(Theme.activityFailureInk.opacity(0.16))
            Text(verbatim: "✕")
                .font(.system(size: size * 0.6, weight: .bold))
                .foregroundStyle(Theme.activityFailureInk)
        }
    }

    /// 0…1 sawtooth for a repeating period, shared by the pulsing glyphs.
    static func phase(_ date: Date, period: Double) -> Double {
        let t = date.timeIntervalSinceReferenceDate
        return t.truncatingRemainder(dividingBy: period) / period
    }
}

/// The running glyph on its own: track ring + a permanently rotating arc, so
/// "something is executing" looks identical in a task row, a project head's
/// live badge and the 运行中 filter chip.
///
/// Driven by `TimelineView(.animation)` rather than a repeat-forever animation:
/// the phase is a pure function of the clock, so a re-render can never freeze
/// or restart the spin mid-way.
struct ActivitySpinner: View {
    var side: CGFloat
    var color: Color = Theme.activityRunningInk
    var showsHalo = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let spin = ActivityMark.phase(context.date, period: 0.85)
            ZStack {
                Circle()
                    .strokeBorder(color.opacity(0.2), lineWidth: stroke)
                if showsHalo {
                    // The prototype's breathing halo: a thin ring that grows
                    // out and fades, well inside the row's 6pt gutter.
                    let pulse = ActivityMark.phase(context.date, period: 2.0)
                    Circle()
                        .strokeBorder(color.opacity(0.32 * (1 - pulse)), lineWidth: 1)
                        .frame(width: side * 0.92, height: side * 0.92)
                        .scaleEffect(1 + 0.5 * pulse)
                }
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .rotationEffect(.degrees(spin * 360))
            }
            .frame(width: side, height: side)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    /// Scale the stroke with the mark so a 9pt badge spinner isn't a blob and
    /// a 13pt row spinner isn't a hairline.
    private var stroke: CGFloat { max(1.2, side * 0.11) }
}

/// Just the 已运行 stopwatch, for surfaces that carry their own motion cue and
/// only need the number (sidebar rows, pane headers). The indeterminate bar it
/// used to carry was a fourth way of saying "still going" — the spinning arc,
/// the row tint and this clock already say it three times.
struct RunningClock: View {
    let since: Date?
    var tint: Color = Theme.activityRunningInk
    var size: CGFloat = 9

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let clock = SidebarListRules.elapsedClock(since: since, now: context.date) {
                Text(verbatim: clock)
                    .font(Theme.mono(size))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The idle half of a row's time column — 刚刚 / 12分前 / 2小时前 / 昨天 / 12/5.
/// Shares the slot (and the 9pt mono) with `RunningClock`, so one column answers
/// "how long since this last stopped" and a live row answers "how long it has
/// been going" without the reader having to switch mental gears.
///
/// It carries its own `TimelineView`: the text is a moving target, and a row
/// that finished a minute ago must stop saying 刚刚 without the whole sidebar
/// re-rendering every second. 20s is the coarsest cadence that still turns
/// 刚刚 into 1分前 while the user is watching.
struct RelativeTimeLabel: View {
    let date: Date
    /// Fixed width puts every row's label on one vertical line, so the column
    /// reads as a table instead of a row of badges. `nil` = natural width, for
    /// surfaces that align to their own trailing edge.
    var width: CGFloat? = 46
    var color: Color = Theme.chromeQuiet
    var size: CGFloat = 9
    /// What the timestamp means, for the accessibility readout. A live row
    /// ends a turn; an archive row was archived. Same clock, two honest words.
    var label: String = String(localized: "Ended", bundle: .ygbxResources)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            Text(verbatim: SidebarListRules.shortTime(date, now: context.date))
                .font(Theme.mono(size))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .frame(width: width, alignment: .trailing)
        }
        .accessibilityLabel("\(label) \(SidebarListRules.fullTime(date))")
    }
}

extension View {
    /// The one-second flash a row gets when its status changes (prototype
    /// `.task-row.st-flash`): an inset ring in the **new** state's colour, at
    /// full strength immediately, then faded out.
    ///
    /// `signature` is any string that changes with the state; the first render
    /// of a row never flashes, only transitions do.
    func activityFlash(signature: String, tint: Color, cornerRadius: CGFloat) -> some View {
        modifier(ActivityFlash(signature: signature, tint: tint, cornerRadius: cornerRadius))
    }
}

private struct ActivityFlash: ViewModifier {
    let signature: String
    let tint: Color
    let cornerRadius: CGFloat

    @State private var shown: Color?
    @State private var last: String?

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(shown ?? .clear, lineWidth: 1.5)
                    .shadow(color: (shown ?? .clear).opacity(0.45), radius: 7)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.22), value: shown)
            .task(id: signature) {
                guard let last, last != signature else {
                    self.last = signature
                    return
                }
                self.last = signature
                shown = tint
                do {
                    try await Task.sleep(for: .milliseconds(950))
                } catch {
                    // Superseded by another transition: leave the newer flash up.
                    return
                }
                shown = nil
            }
    }
}
