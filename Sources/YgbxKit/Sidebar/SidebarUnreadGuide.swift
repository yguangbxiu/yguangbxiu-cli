import SwiftUI

/// 待查看 — the sidebar's unread guide, ported from `prototype-gui-v3.html`.
///
/// The problem it solves is narrow and specific: an agent finishes a turn in a
/// task you are no longer looking at, and the folder that owns it has to
/// *announce itself* without you opening every task. In the v4 sidebar the
/// folder's announcement moved to the cool activity chrome in
/// `SidebarV4RowViews`; what remains here is the shared flow language
/// (`StatusFlowKind`, read by `SidebarUnreadWire`), the folder-head count
/// capsules (`AttentionBadge` / `UnreadBadge`) and the row's unread numeral.
/// The old warm head wash, horizontal scan layer, block veil and per-row washes
/// were retired by the redesign — their geometry helpers went with them in the
/// same batch, so "tests all green" cannot vouch for a component that no longer
/// renders.
enum SidebarUnreadGuide {
    /// A row stops writing the numeral when there is only one result waiting.
    /// The flowing border already answers "which row"; the folder badge keeps
    /// the count, so the information is not lost — just no longer duplicated.
    static func showsRowCount(_ count: Int) -> Bool { count > 1 }
}

/// The one flow language shared by the folder → task wire and the row border.
/// Five states, each with its own speed, rhythm and display rule — ported from
/// `prototype-gui-v3-quote-breathe.html`'s `flowKind()`. Colour says *which*;
/// speed, cadence and the delivery bead say *what kind* of signal it is:
///   • running  — a steady conveyor, long dashes, smooth (0.34s).
///   • attention — a knock, short dashes in a stepped cadence (0.18s, 4 steps).
///   • input    — a softer ask, even dashes, smooth (0.26s).
///   • unread   — a delivery, slightly faster dashes plus one bead that rides
///                the wire once per 2.1s; looking at the row settles it (0.30s).
///   • failure  — an alarm, dotted dashes in a stepped cadence (0.13s, 5 steps).
enum StatusFlowKind: Equatable {
    /// 常驻运行 — a quiet long-lived shell command (dev server, watcher).
    /// Flows exactly like 运行中 (scan bands, arcs, particles all keep moving —
    /// the prototype's `flowKind` has no serving state: running is a conveyor
    /// that never stops); only the avatar glyph and the label calm down.
    case serving
    case running
    case attention
    case input
    case unread
    case failure
    /// 已完成 — a run that just finished while you were watching it (no
    /// unseen debt). Flows for `Session.doneCelebrationDuration` (5s) so the
    /// effects don't vanish the instant a command returns to the prompt, then
    /// settles to a static green ✓ / border with zero running animations.
    case done

    /// The single decision both surfaces read. Live states (running / waiting
    /// on you / failed / done) are not settled by looking, so they flow on the
    /// current row too; only unread drops off it — that debt is paid by a click.
    /// Precedence matches `AgentStatusPresentation.ring`: attention > failure
    /// > running, with unread as the fallback debt before done.
    static func forRow(
        isRunning: Bool,
        isServing: Bool = false,
        isAttention: Bool,
        isInput: Bool = false,
        hasFailure: Bool = false,
        hasUnread: Bool = false,
        isSelected: Bool = false,
        isDone: Bool = false
    ) -> StatusFlowKind? {
        if isAttention { return isInput ? .input : .attention }
        if hasFailure { return .failure }
        if isRunning { return isServing ? .serving : .running }
        if hasUnread && !isSelected { return .unread }
        if isDone { return .done }
        return nil
    }

    /// The wire's travelling light — v5's single cold palette, shared with
    /// the agent tile's state border so both surfaces agree on the hue.
    @MainActor
    var beam: Color {
        switch self {
        case .serving:   return Theme.sidebarFlowRunning
        case .running:   return Theme.sidebarFlowRunning
        case .attention: return Theme.sidebarFlowApproval
        case .input:     return Theme.sidebarFlowInput
        case .unread:    return Theme.sidebarFlowUnread
        case .failure:   return Theme.sidebarFlowFailure
        case .done:      return Theme.sidebarFlowDone
        }
    }

    /// `stroke-dasharray` — every pattern sums to 32 or 16, so one -32 keyframe
    /// covers a whole number of periods and the loop has no visible seam.
    var dash: [CGFloat] {
        switch self {
        case .serving:   return [22, 10]
        case .running:   return [22, 10]
        case .attention: return [6, 10]
        case .input:     return [16, 16]
        case .unread:    return [17, 15]
        case .failure:   return [4, 12]
        case .done:      return [20, 12]
        }
    }

    /// Pixels per second — the prototype moves 32 units per `--flow-speed`.
    /// v5 cadence (越急越快): running 0.34s > unread 0.30s > input 0.26s >
    /// approval 0.18s > failure 0.13s.
    var dashSpeed: CGFloat {
        switch self {
        case .serving:   return 32 / 0.34
        case .running:   return 32 / 0.34
        case .attention: return 32 / 0.18
        case .input:     return 32 / 0.26
        case .unread:    return 32 / 0.30
        case .failure:   return 32 / 0.13
        case .done:      return 32 / 0.40
        }
    }

    /// CSS `steps(n, end)` cadence; nil means a smooth linear glide. The knock
    /// and the alarm step, so they read as urgency rather than "faster normal".
    var stepCount: Int? {
        switch self {
        case .attention: return 4
        case .failure:   return 5
        default:         return nil
        }
    }

    /// The one-shot delivery bead's core (`#eaf3ff`). Only unread ever draws
    /// a bead, so the other states reuse their beam.
    @MainActor
    var sparkColor: Color {
        switch self {
        case .unread: return Theme.sidebarFlowSparkCore
        default: return beam
        }
    }

    /// Only unread carries the one-shot delivery bead. A live terminal's flow
    /// is already continuous; a bead would falsely announce a result.
    var showsSpark: Bool { self == .unread }
}

// MARK: - Folder-head badges

struct AttentionBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: "\(count)")
            .font(Theme.sidebarMono(9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.sidebarMetaApproval)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .fixedSize()
            .background(Capsule().fill(Theme.activityAttention.opacity(0.10)))
            .overlay(
                Capsule().strokeBorder(Theme.activityAttention.opacity(0.32), lineWidth: 1)
            )
            .help(count == 1
                  ? String(localized: "1 task is waiting for you", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d tasks are waiting for you", bundle: .ygbxResources), count))
            .accessibilityLabel(count == 1
                  ? String(localized: "1 task is waiting for you", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d tasks are waiting for you", bundle: .ygbxResources), count))
    }
}

/// `.proj-unread` — a solid amber capsule. The strongest single element in the
/// guide on purpose: it is the only part that changes *shape*, which the eye
/// picks up far earlier than any brightness difference.
struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: "\(count)")
            .font(Theme.sidebarMono(9, weight: .bold))
            .monospacedDigit()
            // v4: the folder head keeps a calm glass capsule (gold ink on a
            // faint amber fill) rather than a solid flashing badge.
            .foregroundStyle(Theme.sidebarMetaUnread)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .fixedSize()
            .background(Capsule().fill(Theme.taskUnread.opacity(0.09)))
            .overlay(
                Capsule().strokeBorder(Theme.taskUnread.opacity(0.28), lineWidth: 1)
            )
            .help(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
            .accessibilityLabel(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
    }
}

/// `.unread-pip` (has-n) — the row's count, in the head badge's own language:
/// same solid amber, same 9pt mono bold, same dark ink. Deliberately the same
/// shape as `UnreadBadge`, because the link it has to teach is "the folder's 1
/// is *this* row's 1". A plain dot teaches nothing and is not countable.
struct UnreadCountChip: View {
    let count: Int

    var body: some View {
        Text(verbatim: "\(count)")
            .font(Theme.sidebarMono(9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.taskUnreadBadgeInk)
            .padding(.horizontal, 4)
            .frame(minWidth: 15, minHeight: 14)
            .fixedSize()
            .background(Capsule().fill(Theme.taskUnread))
            .overlay(
                Capsule().strokeBorder(Theme.taskUnreadBadgeInk.opacity(0.12), lineWidth: 0.5)
            )
            .help(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
            .accessibilityLabel(count == 1
                  ? String(localized: "1 result to review", bundle: .ygbxResources)
                  : String.localizedStringWithFormat(
                        String(localized: "%d results to review", bundle: .ygbxResources), count))
    }
}
