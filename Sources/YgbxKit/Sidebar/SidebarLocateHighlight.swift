import SwiftUI

/// Two-beat highlight pulse for the task row targeted by "回到当前任务"
/// (⌘L / the sidebar's locate button).
///
/// Uses the theme's calibrated selection accent rather than the success green
/// so it never reads as a status change, and re-triggers on every `pulse`
/// increment — including repeat presses on the same already-selected task.
struct LocateHighlightModifier: ViewModifier {
    let active: Bool
    let pulse: Int
    let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var intensity: Double = 0
    @State private var lastPulse = -1
    @State private var pulseTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay {
                if active, intensity > 0.001 {
                    let highlight = Theme.taskSelectionStyle.locateHighlight
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Theme.taskSelectionStyle.locateFill.opacity(0.55 * intensity))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(highlight.opacity(intensity), lineWidth: 2.5)
                        )
                        .shadow(
                            color: highlight.opacity(0.55 * intensity),
                            radius: 8 * intensity,
                            x: 0,
                            y: 0
                        )
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: pulse) { _, next in
                guard active, next != lastPulse else { return }
                lastPulse = next
                startPulse()
            }
            .onAppear {
                guard active, pulse != lastPulse else { return }
                lastPulse = pulse
                startPulse()
            }
            .onDisappear { pulseTask?.cancel() }
    }

    private func startPulse() {
        pulseTask?.cancel()
        pulseTask = Task { @MainActor in
            intensity = 0.35
            withAnimation(.easeOut(duration: 0.14)) { intensity = 1 }
            if reduceMotion {
                try? await Task.sleep(for: .seconds(1.3))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.4)) { intensity = 0 }
                return
            }
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.22)) { intensity = 0.45 }
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) { intensity = 1 }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.65)) { intensity = 0 }
        }
    }
}

extension View {
    func locateHighlight(active: Bool, pulse: Int, cornerRadius: CGFloat) -> some View {
        modifier(LocateHighlightModifier(active: active, pulse: pulse, cornerRadius: cornerRadius))
    }
}
