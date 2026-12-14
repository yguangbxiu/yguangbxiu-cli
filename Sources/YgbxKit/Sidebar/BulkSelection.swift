import SwiftUI

/// Shared parts for 批量选择 — the header bar and the marquee's frame channel.
/// Kept in one file so the project tree and the conversation list draw the same
/// controls: a batch is a property of the selection, not of which dimension
/// happens to be on screen.
///
/// Design follows `prototype-gui-v3.html` with two deliberate departures:
/// the entry point is the header's checklist button rather than a per-row tick
/// (a resting task row should not grow a checkbox), and the gathered tint is
/// blue (`Theme.bulkSelect`) while the current row's bar stays violet
/// (`Theme.taskSelection`) — the row you sit on can also be gathered, and one
/// hue doing both jobs would read as a single state.

// MARK: - Header bar

/// The action strip that takes the filter chips' place while gathering. Same
/// 23pt capsule as the chips so the list below never shifts when the mode
/// opens or closes.
struct SidebarBulkBar: View {
    let count: Int
    let onArchive: () -> Void
    let onDelete: () -> Void
    let onSelectAll: () -> Void
    let onInvert: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: "\(count)")
                .font(Theme.sidebarMono(10, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Theme.bulkSelectInk)
            Text(String(localized: "Selected", bundle: .ygbxResources))
                .font(Theme.sidebarDisplay(10))
                .foregroundStyle(Theme.chromeMuted)

            action(
                String(localized: "Archive", bundle: .ygbxResources),
                tint: Theme.chromeForeground,
                enabled: count > 0,
                run: onArchive
            )
            action(
                String(localized: "Delete", bundle: .ygbxResources),
                tint: Theme.activityFailureInk,
                enabled: count > 0,
                run: onDelete
            )

            Spacer(minLength: 2)

            quiet(
                String(localized: "Select All", bundle: .ygbxResources),
                help: String(localized: "Select every task under the current filter", bundle: .ygbxResources),
                run: onSelectAll
            )
            quiet(
                String(localized: "Invert", bundle: .ygbxResources),
                help: String(localized: "Invert the selection under the current filter", bundle: .ygbxResources),
                run: onInvert
            )
            quiet(
                String(localized: "Cancel", bundle: .ygbxResources),
                help: String(localized: "Exit bulk selection", bundle: .ygbxResources),
                run: onCancel
            )
        }
        .padding(.horizontal, 8)
        .frame(height: 23)
        .background(Capsule().fill(Theme.bulkSelect.opacity(0.09)))
        .overlay(Capsule().strokeBorder(Theme.bulkSelect.opacity(0.35), lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action(
        _ title: String,
        tint: Color,
        enabled: Bool,
        run: @escaping () -> Void
    ) -> some View {
        Button(action: run) {
            Text(title)
                .font(Theme.sidebarDisplay(10))
                .foregroundStyle(enabled ? tint : Theme.chromeFaint)
                .padding(.horizontal, 6)
                .frame(height: 17)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .hoverCursor(enabled ? .pointingHand : .arrow)
    }

    /// `help` is passed in, not derived from `title`: the old `switch` compared
    /// the (translated) display text, so the moment the copy changed, two of
    /// the three tooltips silently became the same wrong sentence.
    private func quiet(_ title: String, help: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .font(Theme.sidebarDisplay(10))
                .foregroundStyle(Theme.chromeFaint)
                .frame(height: 17)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(help)
    }
}

// MARK: - Marquee

/// The coordinate space the marquee and the row frames share. Declared on the
/// sidebar's scroll view, read by every row's reporter and by the gesture.
enum BulkListSpace {
    static let name = "ygbx-bulk-list"
}

/// Row frames for the drag-select rectangle. Reported only while the mode is
/// on, in the list's own coordinate space, so the hit test uses laid-out
/// geometry instead of guessing row heights.
struct BulkRowFramePreference: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// The rubber band itself. Inert: the gesture lives on the list, this only
/// draws what the gesture is currently covering.
struct BulkMarquee: View {
    let rect: CGRect

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Theme.bulkSelect.opacity(0.12))
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(Theme.bulkSelect.opacity(0.75), lineWidth: 1)
            )
            .allowsHitTesting(false)
    }
}

// MARK: - Row tint

/// The gathered-row fill, as a shape both lists can drop into their own
/// background stack (above running / selected / unread, below the text).
/// Without a per-row tick this fill is the whole "gathered" statement, so it
/// sits a step stronger than the quiet hover washes.
struct BulkRowFill: View {
    var cornerRadius: CGFloat = 6

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Theme.bulkSelect.opacity(0.16))
            .allowsHitTesting(false)
    }
}

/// The leading 2pt bar. Same slot as selection / unread: a row only wears one,
/// and "you gathered this" is what the mode is about.
struct BulkRowBar: View {
    var body: some View {
        Rectangle()
            .fill(Theme.bulkSelectInk.opacity(0.9))
            .frame(width: 2)
            .clipShape(RoundedRectangle(cornerRadius: 1))
            .allowsHitTesting(false)
    }
}

/// The header's 批量选择 glyph, drawn rather than borrowed from SF Symbols.
/// `checklist` renders one ticked BOX plus two bars; the prototype is two
/// ticks plus two bars. At 15pt that difference is the entire silhouette, and
/// the header's four buttons have to read as one set — so this follows
/// `prototype-gui-v3.html`'s path data, not the symbol.
struct BulkToggleGlyph: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            var path = Path()
            // Tick, top row.
            path.move(to: CGPoint(x: 2.4 * s, y: 4.6 * s))
            path.addLine(to: CGPoint(x: 3.9 * s, y: 6.1 * s))
            path.addLine(to: CGPoint(x: 6.4 * s, y: 3.2 * s))
            // Tick, bottom row.
            path.move(to: CGPoint(x: 2.4 * s, y: 10.6 * s))
            path.addLine(to: CGPoint(x: 3.9 * s, y: 12.1 * s))
            path.addLine(to: CGPoint(x: 6.4 * s, y: 9.2 * s))
            // Two bars on the right.
            path.move(to: CGPoint(x: 9.8 * s, y: 5.2 * s))
            path.addLine(to: CGPoint(x: 13.6 * s, y: 5.2 * s))
            path.move(to: CGPoint(x: 9.8 * s, y: 11.2 * s))
            path.addLine(to: CGPoint(x: 13.6 * s, y: 11.2 * s))
            context.stroke(
                path,
                with: .foreground,
                style: StrokeStyle(lineWidth: 1.35 * s, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 15, height: 15)
    }
}

/// The 14pt box a row wears on its leading edge while gathering. It borrows
/// the chevron's / status dot's slot (those hide in the mode) so opening the
/// mode never shifts a title sideways.
///
/// Outline, not a filled chip: everything else on these rows is a 1.5pt line
/// glyph (chevron, status ring, pin), and a solid blue block read as a foreign
/// object stuck onto the card.
///
/// `action` nil = indicator only. Project heads work that way: the whole head
/// is the target (`.bulkSelectable`), so the box just reports 全选 / 半选.
struct BulkCheckBox: View {
    let isChecked: Bool
    var isPartial: Bool = false
    var help: String = ""
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) { mark }
                .buttonStyle(.plain)
                .help(help)
        } else {
            mark
        }
    }

    private var mark: some View {
        Image(systemName: symbol)
            .font(Theme.sidebarSystem(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 14, height: 14)
            .contentShape(Rectangle())
    }

    private var symbol: String {
        if isPartial { return "minus.square" }
        return isChecked ? "checkmark.square" : "square"
    }

    private var tint: Color {
        isChecked || isPartial ? Theme.bulkSelectInk : Theme.chromeMuted
    }
}

/// "这个文件夹选了 N 个" — a head badge, because a project head's own fill and
/// unread glow are loud enough to swallow a quiet tint change. Solid fill in
/// the mode's blue, numeral in the chrome's own ink so both themes stay legible.
struct BulkCountBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: "✓ \(count)")
            .font(Theme.sidebarMono(9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.chromeBackground)
            .padding(.horizontal, 5)
            .frame(height: 14)
            .background(Capsule().fill(Theme.bulkSelectInk))
            .accessibilityLabel(String.localizedStringWithFormat(
                String(localized: "Selected %@ tasks", bundle: .ygbxResources), "\(count)"
            ))
    }
}

extension View {
    /// Makes a whole project / worktree row one gather target while the mode is
    /// on. Covers the row's own action buttons too: a pin or ＋ clicked during a
    /// batch is never what the user meant.
    func bulkSelectable(_ action: (() -> Void)?) -> some View {
        overlay {
            if let action {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: action)
            }
        }
    }
}
