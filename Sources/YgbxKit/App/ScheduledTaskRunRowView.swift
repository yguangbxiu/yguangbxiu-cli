import SwiftUI

/// 一条执行记录的统一行视图（标题栏面板「最近执行」与编辑器「执行记录」卡共用；
/// 独立的执行记录窗口用左侧列表 + 右侧详情，不复用可展开行）。
///
/// 交互：单击行本身只展开/收起内联详情，**不跳转**；详情里提供
/// 「再执行一次」「编辑为新规则」（历史不可改，编辑一律生成新规则副本），
/// 以及显式的小字「打开规则 →」跳转原规则。自动提交的规则再执行前仍需
/// 内联确认。
struct ScheduledTaskRunRowView: View {
    enum Style {
        /// 抽屉 / 面板：独立卡片样式。
        case card
        /// 编辑器历史列表：紧凑行，无外框。
        case inline
    }

    let entry: ScheduledTaskRunEntry
    let rule: ScheduledTask?
    let style: Style
    let timeText: String
    let showsRuleName: Bool
    let isExpanded: Bool
    let isRunning: Bool
    /// 自动提交再执行确认行里的目标描述；nil 时用通用文案。
    let confirmTargetText: String?
    let onToggle: () -> Void
    let onRunAgain: () -> Void
    let onEditAsNewRule: (() -> Void)?
    var onOpenRule: (() -> Void)? = nil

    @State private var confirmRun = false

    private var run: ScheduledTaskRun { entry.run }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                header
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(isExpanded
                  ? String(localized: "Hide details", bundle: .ygbxResources)
                  : String(localized: "Show details", bundle: .ygbxResources))
            if isExpanded {
                detail
            }
        }
        .background(style == .card ? Theme.chromeFaint.opacity(0.08) : Color.clear)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg)
                .strokeBorder(style == .card ? Theme.chromeHairline.opacity(0.7) : Color.clear, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .onChange(of: isExpanded) { _, expanded in
            if !expanded { confirmRun = false }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: timeText)
                    .font(Theme.mono(style == .card ? 10 : 9, weight: style == .card ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(style == .card ? Theme.chromeForeground : Theme.chromeFaint)
                badge
                if showsRuleName {
                    Text(verbatim: entry.taskName)
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if run.trigger != .schedule {
                    triggerTag
                }
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.chromeFaint)
            }
            if !isExpanded {
                Text(verbatim: run.message)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(style == .card ? 2 : 1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, style == .card ? 8 : 6)
        .padding(.vertical, style == .card ? 7 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var badge: some View {
        let color = outcomeColor(run.outcome)
        let label = style == .card
            ? ScheduledTaskDisplay.outcomeLongTitle(run.outcome)
            : ScheduledTaskDisplay.outcomeShortTitle(run.outcome)
        return Text(verbatim: "\(ScheduledTaskDisplay.outcomeIcon(run.outcome)) \(label)")
            .font(Theme.mono(10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.12))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(color.opacity(0.32), lineWidth: 0.8))
            .lineLimit(1)
            .fixedSize()
    }

    private var triggerTag: some View {
        Text(verbatim: ScheduledTaskDisplay.triggerTitle(run.trigger))
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeFaint)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(Theme.chromeHairline, lineWidth: 0.8))
            .fixedSize()
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 5) {
            Rectangle()
                .fill(Theme.chromeHairline.opacity(0.6))
                .frame(height: 1)
            Text(verbatim: run.message)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeForeground)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            detailRow(label: String(localized: "Rule", bundle: .ygbxResources), value: entry.taskName)
            if let rule {
                detailRow(
                    label: String(localized: "Schedule", bundle: .ygbxResources),
                    value: "\(ScheduledTaskDisplay.scheduleSummary(rule)) · \(rule.timeZoneID)"
                )
                detailRow(
                    label: String(localized: "Target", bundle: .ygbxResources),
                    value: ScheduledTaskDisplay.targetDetail(rule)
                )
                if !rule.content.isEmpty {
                    detailRow(
                        label: String(localized: "Content", bundle: .ygbxResources),
                        value: rule.content,
                        lineLimit: 3
                    )
                }
            } else {
                Text(String(localized: "The rule for this run was deleted — history is kept for reference.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            detailRow(
                label: String(localized: "Trigger", bundle: .ygbxResources),
                value: ScheduledTaskDisplay.triggerTitle(run.trigger)
            )
            detailRow(
                label: String(localized: "Time", bundle: .ygbxResources),
                value: "\(ScheduledTaskDisplay.fullStampLabel(run.at, timeZoneID: entry.timeZoneID)) · \(entry.timeZoneID)"
            )
            if let rule {
                actionArea(rule)
            }
        }
        .padding(.horizontal, style == .card ? 8 : 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chromeFaint.opacity(0.06))
    }

    private func detailRow(label: String, value: String, lineLimit: Int = 2) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: label)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .frame(width: 48, alignment: .leading)
            Text(verbatim: value)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    // MARK: Actions

    @ViewBuilder
    private func actionArea(_ rule: ScheduledTask) -> some View {
        if confirmRun {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: String.localizedStringWithFormat(
                    String(localized: "Will send and press Return to %@", bundle: .ygbxResources),
                    confirmTargetText ?? String(localized: "the rule's target", bundle: .ygbxResources)
                ))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.activityAttentionInk)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    actionButton(
                        String(localized: "Confirm run", bundle: .ygbxResources),
                        tint: Theme.activityAttentionInk,
                        emphasized: true
                    ) {
                        confirmRun = false
                        onRunAgain()
                    }
                    actionButton(String(localized: "Cancel", bundle: .ygbxResources), tint: Theme.chromeMuted, emphasized: false) {
                        confirmRun = false
                    }
                }
            }
            .padding(.top, 2)
        } else {
            HStack(spacing: 6) {
                actionButton(
                    isRunning
                        ? String(localized: "Running…", bundle: .ygbxResources)
                        : String(localized: "Run again", bundle: .ygbxResources),
                    tint: Theme.activitySuccessInk,
                    emphasized: true
                ) {
                    guard !isRunning else { return }
                    if rule.submit {
                        confirmRun = true
                    } else {
                        onRunAgain()
                    }
                }
                .disabled(isRunning)
                .opacity(isRunning ? 0.5 : 1)
                if let onEditAsNewRule {
                    actionButton(
                        String(localized: "Edit as new rule", bundle: .ygbxResources),
                        tint: Theme.chromeForeground,
                        emphasized: false
                    ) {
                        confirmRun = false
                        onEditAsNewRule()
                    }
                }
                Spacer(minLength: 4)
                if let onOpenRule {
                    Button(action: onOpenRule) {
                        Text(String(localized: "Open rule →", bundle: .ygbxResources))
                            .font(Theme.mono(10, weight: .medium))
                            .foregroundStyle(Theme.chromeMuted)
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                    .help(String(localized: "Open the original rule in the editor", bundle: .ygbxResources))
                }
            }
            .padding(.top, 2)
        }
    }

    private func actionButton(
        _ title: String,
        tint: Color,
        emphasized: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.mono(10, weight: emphasized ? .semibold : .medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(emphasized ? tint.opacity(0.12) : Color.clear)
                .overlay(
                    Rectangle()
                        .strokeBorder(emphasized ? tint.opacity(0.42) : Theme.chromeHairline, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    private func outcomeColor(_ outcome: ScheduledTaskRunOutcome) -> Color {
        switch outcome {
        case .delivered, .submitted: return Theme.activitySuccessInk
        case .skipped: return Theme.activityAttentionInk
        case .failed: return Theme.activityFailureInk
        case .trial: return Theme.chromeMuted
        }
    }
}
