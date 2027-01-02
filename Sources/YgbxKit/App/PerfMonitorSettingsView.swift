import AppKit
import SwiftUI

/// Settings → Performance: the continuous monitor's switch, live metrics and
/// bottleneck attribution. The monitor itself runs app-wide; this view is a
/// passive observer of `PerfMonitor.shared`.
struct PerfMonitorSettingsView: View {
    @Bindable var model: YgbxSettingsModel
    @State private var monitor: PerfMonitor = PerfMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            monitoringSection
            if model.perfMonitoringEnabled {
                PerfLiveSection(
                    sample: monitor.latest,
                    points: Array(monitor.history.suffix(90)),
                    isRunning: monitor.isRunning
                )
                PerfHotspotsSection(sample: monitor.latest)
                PerfBottlenecksSection(alerts: monitor.alerts)
            }
            PerfLogSection(monitor: monitor)
        }
    }

    private var monitoringSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Monitoring") {
                SettingsRow(
                    label: "continuous-monitoring",
                    onReset: model.perfMonitoringEnabled ? nil : { model.perfMonitoringEnabled = true }
                ) {
                    Toggle("", isOn: $model.perfMonitoringEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if model.perfMonitoringEnabled {
                    SettingsHairline()
                    SettingsRow(
                        label: "title-bar-readout",
                        onReset: model.perfHudEnabled ? nil : { model.setPerfHudEnabled(true) }
                    ) {
                        Toggle("", isOn: Binding(
                            get: { model.perfHudEnabled },
                            set: { model.setPerfHudEnabled($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    SettingsHairline()
                    SettingsRow(label: "sample-interval") {
                        Text(verbatim: "2.0 s")
                            .font(Theme.mono(12))
                            .foregroundStyle(Theme.chromeForeground)
                    }
                }
            }
            if model.perfMonitoringEnabled {
                SettingsCaption("Samples app memory and CPU, GPU, system load and subprocesses every 2 seconds. Bottlenecks are logged with the operation or process that caused them.")
            } else {
                SettingsCaption("Monitoring is paused. Turn it on to resume sampling and bottleneck records.")
            }
        }
    }
}

// MARK: - Live metrics

private struct PerfLiveSection: View {
    let sample: PerfSample?
    let points: [PerfHistoryPoint]
    let isRunning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Live") {
                PerfMetricsGrid(sample: sample, points: points)
                if sample == nil {
                    SettingsCaption(isRunning ? "Waiting for the first sample…" : "Monitoring is paused.")
                }
            }
        }
    }
}

private struct PerfMetricsGrid: View {
    let sample: PerfSample?
    let points: [PerfHistoryPoint]

    private let columns = [
        GridItem(.flexible(), spacing: 1),
        GridItem(.flexible(), spacing: 1),
        GridItem(.flexible(), spacing: 1),
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 1) {
            appMemoryCard
            appCPUCard
            gpuCard
            systemCPUCard
            systemMemoryCard
            workloadCard
        }
        .padding(.horizontal, 28)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private var appMemoryCard: some View {
        PerfMetricCard(
            label: "app-memory",
            value: sample.map { perfFormatMB($0.appMemMB) } ?? "—",
            detail: sample.map {
                String(
                    format: String(localized: "peak %@", bundle: .ygbxResources),
                    perfFormatMB($0.appPeakMB)
                )
            } ?? "—",
            series: points.map(\.appMemMB)
        )
    }

    private var appCPUCard: some View {
        PerfMetricCard(
            label: "app-cpu",
            value: sample.map { perfFormatPercent($0.appCPU) } ?? "—",
            detail: String(localized: "of one core", bundle: .ygbxResources),
            series: points.map(\.appCPU)
        )
    }

    private var gpuCard: some View {
        PerfMetricCard(
            label: "gpu",
            value: sample?.gpuUtil.map(perfFormatPercent) ?? "—",
            detail: sample?.gpuMemMB.map(perfFormatMB) ?? "—",
            series: points.compactMap(\.gpuPercent)
        )
    }

    private var systemCPUCard: some View {
        PerfMetricCard(
            label: "system-cpu",
            value: sample.map { perfFormatPercent($0.systemCPU) } ?? "—",
            detail: String(
                format: String(localized: "%d cores", bundle: .ygbxResources),
                ProcessInfo.processInfo.activeProcessorCount
            ),
            series: points.map(\.systemCPU)
        )
    }

    private var systemMemoryCard: some View {
        PerfMetricCard(
            label: "system-memory",
            value: sample.map { perfFormatPercent($0.systemMemPercent) } ?? "—",
            detail: sample.map {
                "\(perfFormatMB($0.systemMemUsedMB)) / \(perfFormatMB($0.systemMemTotalMB))"
            } ?? "—",
            series: points.map(\.systemMemPercent)
        )
    }

    private var workloadCard: some View {
        PerfMetricCard(
            label: "workload",
            value: sample.map {
                String(
                    format: String(localized: "%d tasks", bundle: .ygbxResources),
                    $0.tasks
                )
            } ?? "—",
            detail: sample.map {
                String(
                    format: String(localized: "%d running · %d terminals · %d folders", bundle: .ygbxResources),
                    $0.runningTasks,
                    $0.liveTerminals,
                    $0.folders
                )
            } ?? "—",
            series: []
        )
    }
}

private struct PerfMetricCard: View {
    let label: String
    let value: String
    let detail: String
    let series: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedStringKey(label), bundle: .ygbxResources)
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.3)
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
            Text(verbatim: value)
                .font(Theme.mono(19, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(verbatim: detail)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            PerfSparkline(values: series, color: Theme.activityRunning)
                .frame(height: 24)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bracketBorder()
    }
}

private struct PerfSparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        PerfSparklineShape(values: values)
            .stroke(color, style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))
            .frame(height: 24)
    }
}

private struct PerfSparklineShape: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count >= 2, rect.width > 0, rect.height > 0 else { return path }
        let minValue = values.min() ?? 0
        let maxValue = values.max() ?? 0
        let span = max(maxValue - minValue, 0.0001)
        for (index, value) in values.enumerated() {
            let x = rect.width * CGFloat(index) / CGFloat(values.count - 1)
            let y = rect.height * (1 - CGFloat((value - minValue) / span))
            if index == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}

// MARK: - Recent hotspots (spans + subprocesses)

private struct PerfHotspotsSection: View {
    let sample: PerfSample?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Recent hotspots") {
                if let sample, !sample.spans.isEmpty {
                    PerfSpanHeader()
                    ForEach(sample.spans) { span in
                        PerfSpanRow(span: span)
                    }
                } else {
                    SettingsCaption("No tracked operations finished during this sample window.")
                }
                if let sample, !sample.processes.isEmpty {
                    SettingsHairline()
                    PerfProcessHeader()
                    ForEach(sample.processes) { process in
                        PerfProcessRow(process: process)
                    }
                }
            }
        }
    }
}

private struct PerfSpanHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            Text(LocalizedStringKey("operation"), bundle: .ygbxResources)
            Spacer(minLength: 12)
            Text(LocalizedStringKey("count"), bundle: .ygbxResources)
                .frame(width: 46, alignment: .trailing)
            Text(LocalizedStringKey("total"), bundle: .ygbxResources)
                .frame(width: 70, alignment: .trailing)
            Text(LocalizedStringKey("max"), bundle: .ygbxResources)
                .frame(width: 70, alignment: .trailing)
        }
        .font(Theme.mono(10, weight: .medium))
        .foregroundStyle(Theme.chromeMuted)
        .padding(.horizontal, 28)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }
}

private struct PerfSpanRow: View {
    let span: PerfSpanSummary

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: span.name)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(verbatim: "×\(span.count)")
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .frame(width: 46, alignment: .trailing)
            Text(verbatim: perfFormatMs(span.totalMs))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground)
                .frame(width: 70, alignment: .trailing)
            Text(verbatim: perfFormatMs(span.maxMs))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 6)
    }
}

private struct PerfProcessHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            Text(LocalizedStringKey("subprocess"), bundle: .ygbxResources)
            Spacer(minLength: 8)
            Text(verbatim: "CPU")
                .frame(width: 52, alignment: .trailing)
            Text(LocalizedStringKey("memory"), bundle: .ygbxResources)
                .frame(width: 72, alignment: .trailing)
        }
        .font(Theme.mono(10, weight: .medium))
        .foregroundStyle(Theme.chromeMuted)
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

private struct PerfProcessRow: View {
    let process: PerfChildProcess

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: process.name)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                if let session = process.session, !session.isEmpty {
                    Text(verbatim: session)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(verbatim: perfFormatPercent(process.cpuPercent))
                .font(Theme.mono(11))
                .foregroundStyle(process.cpuPercent >= 50 ? Theme.activityFailure : Theme.chromeForeground)
                .frame(width: 52, alignment: .trailing)
            Text(verbatim: perfFormatMB(process.residentMB))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 6)
    }
}

// MARK: - Bottlenecks

private struct PerfBottlenecksSection: View {
    let alerts: [PerfAlert]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Bottlenecks") {
                if alerts.isEmpty {
                    SettingsCaption("No bottlenecks recorded yet.")
                } else {
                    let recent = Array(alerts.suffix(20).reversed())
                    ForEach(Array(recent.enumerated()), id: \.element.id) { index, alert in
                        if index > 0 { SettingsHairline() }
                        PerfAlertRow(alert: alert)
                    }
                }
            }
        }
    }
}

private struct PerfAlertRow: View {
    let alert: PerfAlert

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(alert.severity == .critical ? Theme.activityFailure : Theme.activityAttention)
                .frame(width: 6, height: 6)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "\(perfFormatClock(alert.time))  \(Self.title(for: alert))")
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = Self.attributionLine(alert.attribution) {
                    Text(verbatim: detail)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 8)
    }

    private static func title(for alert: PerfAlert) -> String {
        switch alert.rule {
        case .memoryHigh:
            return String(
                format: String(localized: "App memory reached %@ (limit %@)", bundle: .ygbxResources),
                perfFormatMB(alert.value),
                perfFormatMB(alert.threshold)
            )
        case .memoryJump:
            return String(
                format: String(localized: "App memory jumped by %@ in one sample", bundle: .ygbxResources),
                perfFormatMB(alert.value)
            )
        case .appCPUHigh:
            return String(
                format: String(localized: "App CPU stayed above %@", bundle: .ygbxResources),
                perfFormatPercent(alert.threshold)
            )
        case .gpuHigh:
            return String(
                format: String(localized: "GPU utilisation stayed above %@", bundle: .ygbxResources),
                perfFormatPercent(alert.threshold)
            )
        case .systemMemoryHigh:
            return String(
                format: String(localized: "System memory usage reached %@", bundle: .ygbxResources),
                perfFormatPercent(alert.value)
            )
        case .mainThreadHang:
            return String(
                format: String(localized: "Main thread stalled for %@ (threshold %@)", bundle: .ygbxResources),
                perfFormatMs(alert.value),
                perfFormatMs(alert.threshold)
            )
        case .slowSpan:
            return String(
                format: String(localized: "%@ took %@ (threshold %@)", bundle: .ygbxResources),
                alert.spanName ?? String(localized: "operation", bundle: .ygbxResources),
                perfFormatMs(alert.value),
                perfFormatMs(alert.threshold)
            )
        }
    }

    private static func attributionLine(_ attribution: PerfAttribution) -> String? {
        var parts: [String] = []
        if let topSpan = attribution.spans.first {
            parts.append("\(topSpan.name) \(perfFormatMs(topSpan.totalMs))")
        }
        if let topProcess = attribution.processes.first(where: { $0.cpuPercent > 0 })
            ?? attribution.processes.first {
            var piece = "\(topProcess.name) \(perfFormatPercent(topProcess.cpuPercent))"
            if let session = topProcess.session, !session.isEmpty {
                piece += " · \(session)"
            }
            parts.append(piece)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  |  ")
    }
}

// MARK: - Log

private struct PerfLogSection: View {
    let monitor: PerfMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Log") {
                SettingsRow(label: "perf-log.jsonl") {
                    HStack(spacing: 10) {
                        Text(verbatim: "\(perfFormatFileSize(monitor.logBytes)) / \(perfFormatFileSize(monitor.logCapBytes))")
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.chromeMuted)
                        BracketButton("reveal", action: {
                            NSWorkspace.shared.activateFileViewerSelecting([monitor.logURL])
                        })
                        BracketButton("clear", action: {
                            monitor.clearLog()
                        })
                    }
                }
            }
            SettingsCaption("Samples are logged every 2 seconds. When the file fills up the oldest lines are dropped automatically, so it never grows past 5 MB.")
        }
    }
}
