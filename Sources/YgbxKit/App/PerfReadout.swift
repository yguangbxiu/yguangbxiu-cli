import AppKit
import SwiftUI

extension PerfMetricKind {
    /// Theme tint shared by readout chips, panel bars, config rows and detail
    /// legends so one metric keeps one colour everywhere.
    @MainActor
    var tint: Color {
        switch self {
        case .appCPU, .children: return Theme.activityRunning
        case .appMem: return Theme.activitySuccess
        case .gpuUtil, .gpuMem: return Theme.taskSelection
        case .sysMem, .swap: return Theme.activityAttention
        case .sysCPU: return Theme.activityFailure
        }
    }
}

/// Title-bar readout pinned to the top strip: one compact chip per pinned
/// metric, refreshed by `PerfMonitor` every 2 s. Hidden when the HUD switch is
/// off or monitoring is paused; clicking it opens the performance panel.
///
/// Kept as its own tiny view so the 2 s sample only invalidates these chips,
/// never the rest of `ContentView`'s tree.
struct PerfTitlebarReadout: View {
    var model = YgbxSettingsModel.shared
    var monitor = PerfMonitor.shared
    /// Width of the whole top strip, measured by `ContentView`. Chips that do
    /// not fit (narrow windows) are dropped from the tail so the readout never
    /// pushes the toolbar buttons off-screen.
    var containerWidth: CGFloat = .infinity

    /// Left controls + toolbar buttons + edge padding the readout must leave
    /// room for (conservative; the chips also shrink with the drag handle).
    private static let reservedWidth: CGFloat = 340

    var body: some View {
        if model.perfHudEnabled, monitor.isRunning, let sample = monitor.latest {
            let kinds = visibleKinds
            if !kinds.isEmpty {
                Button {
                    NSApp.sendAction(#selector(AppDelegate.handleShowPerfPanel), to: nil, from: nil)
                } label: {
                    HStack(spacing: 6) {
                        ForEach(kinds) { kind in
                            PerfReadoutChip(kind: kind, value: kind.value(in: sample))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Performance details", bundle: .ygbxResources))
                .accessibilityLabel(String(localized: "Performance details", bundle: .ygbxResources))
            }
        }
    }

    private var visibleKinds: [PerfMetricKind] {
        let pinned = model.perfPinnedMetrics
        guard containerWidth.isFinite else { return pinned }
        var budget = containerWidth - Self.reservedWidth
        guard budget > 0 else { return [] }
        var out: [PerfMetricKind] = []
        for kind in pinned {
            let estimated = CGFloat(kind.titleKey.count) * 6.2 + 56
            guard estimated <= budget else { break }
            budget -= estimated
            out.append(kind)
        }
        return out
    }
}

private struct PerfReadoutChip: View {
    let kind: PerfMetricKind
    let value: Double?

    var body: some View {
        let hot = kind.isHot(value)
        HStack(spacing: 4) {
            Circle()
                .fill(hot ? Theme.activityFailure : kind.tint)
                .frame(width: 5, height: 5)
            Text(LocalizedStringKey(kind.titleKey), bundle: .ygbxResources)
                .font(Theme.mono(10, weight: .medium))
                .foregroundStyle(Theme.chromeMuted)
            Text(verbatim: value.map(kind.formatted) ?? "—")
                .font(Theme.mono(10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(hot ? Theme.activityFailure : Theme.chromeForeground)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(
            Capsule().fill(Theme.chromeHover.opacity(0.6))
        )
        .overlay(
            Capsule().strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
        .fixedSize()
    }
}

/// Top-strip gauge button that opens the performance panel. Stays visible
/// even when the readout itself is hidden, so a hidden HUD can be restored
/// from the panel switch (or ⌘⇧M).
struct PerfGaugeButton: View {
    var model = YgbxSettingsModel.shared

    var body: some View {
        HoverableIconButton(
            systemName: "gauge.medium",
            fontSize: 12,
            size: Theme.chromeToolbarButtonSize,
            help: "Performance panel",
            action: {
                NSApp.sendAction(#selector(AppDelegate.handleShowPerfPanel), to: nil, from: nil)
            },
            activeTint: model.perfHudEnabled ? Theme.taskSelection : nil
        )
    }
}
