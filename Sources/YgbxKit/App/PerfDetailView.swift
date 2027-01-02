import AppKit
import SwiftUI

enum PerfDetailLayout {
    static let width: CGFloat = 760
    static let height: CGFloat = 620
    static let chartHeight: CGFloat = 160
}

private struct PerfDetailRange: Identifiable, Equatable {
    let minutes: Int
    let titleKey: String
    var id: Int { minutes }

    static let all: [PerfDetailRange] = [
        PerfDetailRange(minutes: 1, titleKey: "Last 1 min"),
        PerfDetailRange(minutes: 5, titleKey: "Last 5 min"),
        PerfDetailRange(minutes: 15, titleKey: "Last 15 min"),
        PerfDetailRange(minutes: 60, titleKey: "Last 1 hour"),
    ]
}

/// Performance details modal: 1 / 5 / 15 / 60 minute range, summary stats and
/// two live charts (CPU / GPU / system CPU, and app memory vs system memory).
/// Points come from the on-disk log tail plus the live in-memory history, so
/// the widest range reaches back an hour even right after launch.
struct PerfDetailView: View {
    var monitor = PerfMonitor.shared
    var model = YgbxSettingsModel.shared
    let onClose: () -> Void

    @State private var rangeMinutes = 5
    @State private var diskPoints: [PerfHistoryPoint] = []
    @State private var visiblePct: Set<String> = ["appCPU", "gpuUtil", "sysCPU"]
    @State private var visibleMem: Set<String> = ["appMem", "sysMem"]

    private var points: [PerfHistoryPoint] {
        PerfHistoryWindow.merged(disk: diskPoints, live: monitor.history, minutes: rangeMinutes)
    }

    var body: some View {
        let pts = points
        return VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                statsRow(pts)
                if pts.isEmpty {
                    Text(LocalizedStringKey("No samples yet."), bundle: .ygbxResources)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                }
                percentChartCard(pts)
                memoryChartCard(pts)
                Spacer(minLength: 0)
                footer(pts)
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 10)
        }
        .frame(width: PerfDetailLayout.width, height: PerfDetailLayout.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassWindowBackground(fallback: Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .ignoresSafeArea(.all)
        .task(id: rangeMinutes) {
            let loaded = await monitor.history(minutes: rangeMinutes)
            if !Task.isCancelled {
                diskPoints = loaded
            }
        }
        .overlay {
            // Esc closes the modal (the panel has no titlebar close button).
            Button(action: onClose) { EmptyView() }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey("Performance details"), bundle: .ygbxResources)
                    .font(Theme.mono(13.5, weight: .semibold))
                    .foregroundStyle(Theme.chromeForeground)
                Text(LocalizedStringKey("Continuous sampling trend · 2s interval"), bundle: .ygbxResources)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
            }
            Spacer(minLength: 12)
            HStack(spacing: 4) {
                ForEach(PerfDetailRange.all) { range in
                    rangeButton(range)
                }
            }
            HoverableIconButton(
                systemName: "xmark",
                fontSize: 11,
                size: 24,
                help: "Close",
                action: onClose
            )
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private func rangeButton(_ range: PerfDetailRange) -> some View {
        let isOn = rangeMinutes == range.minutes
        return Button {
            rangeMinutes = range.minutes
        } label: {
            Text(LocalizedStringKey(range.titleKey), bundle: .ygbxResources)
                .font(Theme.mono(10, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Theme.chromeForeground : Theme.chromeMuted)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .fill(isOn ? Theme.chromeSelection : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Stats

    private func statsRow(_ pts: [PerfHistoryPoint]) -> some View {
        let cpuValues = pts.map(\.appCPU)
        let gpuValues = pts.compactMap(\.gpuPercent)
        let memValues = pts.map(\.appMemMB)
        let sysValues = pts.map(\.systemMemPercent)
        return HStack(spacing: 8) {
            PerfStatCard(
                titleKey: "CPU peak",
                kind: .appCPU,
                value: cpuValues.max().map(perfFormatPercent) ?? "—",
                detail: averageDetail(cpuValues, format: perfFormatPercent)
            )
            PerfStatCard(
                titleKey: "GPU peak",
                kind: .gpuUtil,
                value: gpuValues.max().map(perfFormatPercent) ?? "—",
                detail: averageDetail(gpuValues, format: perfFormatPercent)
            )
            PerfStatCard(
                titleKey: "Memory peak",
                kind: .appMem,
                value: memValues.max().map(perfFormatMB) ?? "—",
                detail: nowDetail(memValues.last, format: perfFormatMB)
            )
            PerfStatCard(
                titleKey: "System Memory",
                kind: .sysMem,
                value: sysValues.max().map(perfFormatPercent) ?? "—",
                detail: nowDetail(sysValues.last, format: perfFormatPercent)
            )
        }
    }

    private func averageDetail(_ values: [Double], format: (Double) -> String) -> String {
        guard !values.isEmpty else { return "—" }
        let average = values.reduce(0, +) / Double(values.count)
        return String(
            format: String(localized: "%@ avg", bundle: .ygbxResources),
            format(average)
        )
    }

    private func nowDetail(_ value: Double?, format: (Double) -> String) -> String {
        guard let value else { return "—" }
        return String(
            format: String(localized: "%@ now", bundle: .ygbxResources),
            format(value)
        )
    }

    // MARK: - Charts

    private func percentChartCard(_ pts: [PerfHistoryPoint]) -> some View {
        let legends = [
            PerfLegendItem(id: "appCPU", labelKey: "CPU", color: PerfMetricKind.appCPU.tint, isOn: visiblePct.contains("appCPU")),
            PerfLegendItem(id: "gpuUtil", labelKey: "GPU", color: PerfMetricKind.gpuUtil.tint, isOn: visiblePct.contains("gpuUtil")),
            PerfLegendItem(id: "sysCPU", labelKey: "System CPU", color: PerfMetricKind.sysCPU.tint, isOn: visiblePct.contains("sysCPU")),
        ]
        var series: [PerfChartSeries] = []
        if visiblePct.contains("appCPU") {
            series.append(PerfChartSeries(id: "appCPU", color: PerfMetricKind.appCPU.tint, values: pts.map { Optional($0.appCPU) }))
        }
        if visiblePct.contains("gpuUtil") {
            series.append(PerfChartSeries(id: "gpuUtil", color: PerfMetricKind.gpuUtil.tint, values: pts.map(\.gpuPercent)))
        }
        if visiblePct.contains("sysCPU") {
            series.append(PerfChartSeries(id: "sysCPU", color: PerfMetricKind.sysCPU.tint, values: pts.map { Optional($0.systemCPU) }))
        }
        return PerfChartCard(
            titleKey: "CPU / GPU usage",
            legend: legends,
            onToggle: { id in toggle(&visiblePct, id) }
        ) {
            PerfChartView(
                points: pts,
                series: series,
                yMax: 100,
                yTicks: [0, 25, 50, 75, 100],
                threshold: 80,
                formatY: { String(Int($0)) },
                tooltip: { point in
                    let cpu = String(localized: "CPU", bundle: .ygbxResources)
                    let gpu = String(localized: "GPU", bundle: .ygbxResources)
                    let sys = String(localized: "System CPU", bundle: .ygbxResources)
                    let gpuText = point.gpuPercent.map(perfFormatPercent) ?? "—"
                    return [
                        perfFormatClock(point.time),
                        "\(cpu) \(perfFormatPercent(point.appCPU)) · \(gpu) \(gpuText)",
                        "\(sys) \(perfFormatPercent(point.systemCPU))",
                    ].joined(separator: "\n")
                }
            )
        }
    }

    private func memoryChartCard(_ pts: [PerfHistoryPoint]) -> some View {
        let maxValue = memoryAxisMax(pts)
        let legends = [
            PerfLegendItem(id: "appMem", labelKey: "App footprint", color: PerfMetricKind.appMem.tint, isOn: visibleMem.contains("appMem")),
            PerfLegendItem(id: "sysMem", labelKey: "System memory (right axis %)", color: PerfMetricKind.sysMem.tint, isOn: visibleMem.contains("sysMem")),
        ]
        var series: [PerfChartSeries] = []
        if visibleMem.contains("appMem") {
            series.append(PerfChartSeries(id: "appMem", color: PerfMetricKind.appMem.tint, values: pts.map { Optional($0.appMemMB) }))
        }
        if visibleMem.contains("sysMem") {
            series.append(PerfChartSeries(
                id: "sysMem",
                color: PerfMetricKind.sysMem.tint,
                values: pts.map { Optional($0.systemMemPercent / 100 * maxValue) },
                dashed: true
            ))
        }
        let ticks = [0.0, 0.25, 0.5, 0.75, 1.0].map { ($0 * maxValue).rounded() }
        return PerfChartCard(
            titleKey: "Memory (app footprint)",
            legend: legends,
            onToggle: { id in toggle(&visibleMem, id) }
        ) {
            PerfChartView(
                points: pts,
                series: series,
                yMax: maxValue,
                yTicks: ticks,
                threshold: nil,
                formatY: { String(format: "%.0f", $0) },
                tooltip: { point in
                    let memory = String(localized: "Memory", bundle: .ygbxResources)
                    let system = String(localized: "System Memory", bundle: .ygbxResources)
                    return [
                        perfFormatClock(point.time),
                        "\(memory) \(perfFormatMB(point.appMemMB)) · \(system) \(perfFormatPercent(point.systemMemPercent))",
                    ].joined(separator: "\n")
                }
            )
        }
    }

    private func memoryAxisMax(_ pts: [PerfHistoryPoint]) -> Double {
        let peak = pts.map(\.appMemMB).max() ?? 0
        if peak <= 1024 { return 1024 }
        return (peak / 256).rounded(.up) * 256
    }

    private func toggle(_ set: inout Set<String>, _ id: String) {
        if set.contains(id) {
            set.remove(id)
        } else {
            set.insert(id)
        }
    }

    // MARK: - Footer

    private func footer(_ pts: [PerfHistoryPoint]) -> some View {
        let interval: Int
        if let first = pts.first, let last = pts.last, pts.count > 1 {
            let seconds = last.time.timeIntervalSince(first.time) / Double(pts.count - 1)
            interval = max(1, Int(seconds.rounded()))
        } else {
            interval = Int(PerfMonitor.sampleInterval)
        }
        let samplesText = String(
            format: String(localized: "%d samples · ~%ds apart", bundle: .ygbxResources),
            pts.count,
            interval
        )
        let shortcut = model.shortcuts.binding(for: .togglePerfReadout).display
        let hint = String(
            format: String(localized: "Esc to close · %@ toggles the readout", bundle: .ygbxResources),
            shortcut
        )
        return HStack(spacing: 8) {
            Text(verbatim: samplesText)
            Spacer(minLength: 8)
            Text(verbatim: hint)
        }
        .font(Theme.mono(10))
        .foregroundStyle(Theme.chromeMuted)
        .frame(height: 18)
    }
}

// MARK: - Building blocks

private struct PerfLegendItem: Identifiable {
    let id: String
    let labelKey: String
    let color: Color
    let isOn: Bool
}

private struct PerfChartSeries: Identifiable {
    let id: String
    let color: Color
    let values: [Double?]
    var dashed: Bool = false
}

private struct PerfStatCard: View {
    let titleKey: String
    let kind: PerfMetricKind
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(kind.tint)
                    .frame(width: 5, height: 5)
                Text(LocalizedStringKey(titleKey), bundle: .ygbxResources)
                    .font(Theme.mono(10, weight: .medium))
                    .tracking(1.0)
                    .foregroundStyle(Theme.chromeMuted)
            }
            Text(verbatim: value)
                .font(Theme.mono(16, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.chromeForeground)
            Text(verbatim: detail)
                .font(Theme.mono(10))
                .monospacedDigit()
                .foregroundStyle(Theme.chromeMuted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Theme.chromeHover.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.chromeHairline, lineWidth: 1))
    }
}

private struct PerfChartCard<Chart: View>: View {
    let titleKey: String
    let legend: [PerfLegendItem]
    let onToggle: (String) -> Void
    @ViewBuilder let chart: () -> Chart

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(titleKey), bundle: .ygbxResources)
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(Theme.chromeForeground)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    ForEach(legend) { item in
                        legendButton(item)
                    }
                }
            }
            chart()
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 6)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.lg).fill(Theme.chromeHover.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).stroke(Theme.chromeHairline, lineWidth: 1))
    }

    private func legendButton(_ item: PerfLegendItem) -> some View {
        Button {
            onToggle(item.id)
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(item.color.opacity(item.isOn ? 1 : 0.3))
                    .frame(width: 5, height: 5)
                Text(LocalizedStringKey(item.labelKey), bundle: .ygbxResources)
                    .font(Theme.mono(10))
                    .foregroundStyle(item.isOn ? Theme.chromeForeground : Theme.chromeMuted.opacity(0.65))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(item.isOn ? Theme.chromeHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Canvas-drawn line chart with y grid, time ticks, optional dashed threshold
/// line, hover crosshair and a tooltip. Drawing all points in one Canvas keeps
/// the 2 s refresh cheap even at the 1 hour / 1800 point range.
private struct PerfChartView: View {
    let points: [PerfHistoryPoint]
    let series: [PerfChartSeries]
    let yMax: Double
    let yTicks: [Double]
    let threshold: Double?
    let formatY: (Double) -> String
    let tooltip: (PerfHistoryPoint) -> String

    @State private var hoverLocation: CGPoint?

    private let padLeading: CGFloat = 40
    private let padTrailing: CGFloat = 10
    private let padTop: CGFloat = 10
    private let padBottom: CGFloat = 20

    var body: some View {
        let gridColor = Theme.chromeHairline
        let axisColor = Theme.chromeMuted
        let thresholdColor = Theme.activityAttention
        let crosshairColor = Theme.chromeMuted
        let surfaceColor = Theme.chromeBackground
        return GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    draw(
                        context: &context,
                        size: canvasSize,
                        gridColor: gridColor,
                        axisColor: axisColor,
                        thresholdColor: thresholdColor,
                        crosshairColor: crosshairColor
                    )
                }
                if let index = hoverIndex(in: size) {
                    tooltipView(index: index, size: size, surface: surfaceColor)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    hoverLocation = location
                case .ended:
                    hoverLocation = nil
                }
            }
        }
        .frame(height: PerfDetailLayout.chartHeight)
    }

    private func plotRect(in size: CGSize) -> CGRect {
        CGRect(
            x: padLeading,
            y: padTop,
            width: max(0, size.width - padLeading - padTrailing),
            height: max(0, size.height - padTop - padBottom)
        )
    }

    private func clampedUnit(_ value: Double) -> CGFloat {
        guard yMax > 0 else { return 0 }
        return CGFloat(min(1, max(0, value / yMax)))
    }

    private func hoverIndex(in size: CGSize) -> Int? {
        guard let hoverLocation, points.count > 1 else { return nil }
        let plot = plotRect(in: size)
        guard plot.width > 0 else { return nil }
        let fraction = (hoverLocation.x - plot.minX) / plot.width
        guard fraction >= -0.01, fraction <= 1.01 else { return nil }
        let clamped = min(1, max(0, fraction))
        return Int((clamped * CGFloat(points.count - 1)).rounded())
    }

    private func draw(
        context: inout GraphicsContext,
        size: CGSize,
        gridColor: Color,
        axisColor: Color,
        thresholdColor: Color,
        crosshairColor: Color
    ) {
        let plot = plotRect(in: size)
        guard plot.width > 0, plot.height > 0 else { return }

        // Horizontal grid + y labels.
        for tick in yTicks {
            let y = plot.maxY - plot.height * clampedUnit(tick)
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            context.stroke(line, with: .color(gridColor), lineWidth: 0.5)
            let label = Text(formatY(tick))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(axisColor)
            context.draw(label, at: CGPoint(x: plot.minX - 5, y: y), anchor: .trailing)
        }

        // Time labels along the bottom.
        if !points.isEmpty {
            let fractions: [CGFloat] = [0, 0.25, 0.5, 0.75, 1]
            for fraction in fractions {
                let index = min(
                    points.count - 1,
                    Int((fraction * CGFloat(points.count - 1)).rounded())
                )
                let x = plot.minX + plot.width * fraction
                let anchor: UnitPoint = fraction == 0
                    ? .topLeading
                    : (fraction == 1 ? .topTrailing : .top)
                let label = Text(perfFormatClock(points[index].time))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(axisColor)
                context.draw(label, at: CGPoint(x: x, y: plot.maxY + 5), anchor: anchor)
            }
        }

        // Optional dashed threshold line.
        if let threshold, yMax > 0 {
            let y = plot.maxY - plot.height * clampedUnit(threshold)
            if y >= plot.minY, y <= plot.maxY {
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y))
                line.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(
                    line,
                    with: .color(thresholdColor.opacity(0.7)),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
            }
        }

        guard points.count > 1, yMax > 0 else { return }

        // Series lines (gaps where a reading is missing, e.g. GPU on an
        // unsupported machine).
        for s in series {
            var path = Path()
            var started = false
            for (index, raw) in s.values.enumerated() where index < points.count {
                guard let value = raw else {
                    started = false
                    continue
                }
                let x = plot.minX + plot.width * CGFloat(index) / CGFloat(points.count - 1)
                let y = plot.maxY - plot.height * clampedUnit(value)
                if started {
                    path.addLine(to: CGPoint(x: x, y: y))
                } else {
                    path.move(to: CGPoint(x: x, y: y))
                    started = true
                }
            }
            context.stroke(
                path,
                with: .color(s.color),
                style: StrokeStyle(
                    lineWidth: s.dashed ? 1.4 : 1.6,
                    lineCap: .round,
                    lineJoin: .round,
                    dash: s.dashed ? [5, 3] : []
                )
            )
        }

        // Hover crosshair + dots.
        if let index = hoverIndex(in: size), index < points.count {
            let x = plot.minX + plot.width * CGFloat(index) / CGFloat(max(1, points.count - 1))
            var cross = Path()
            cross.move(to: CGPoint(x: x, y: plot.minY))
            cross.addLine(to: CGPoint(x: x, y: plot.maxY))
            context.stroke(cross, with: .color(crosshairColor.opacity(0.6)), lineWidth: 0.75)
            for s in series where index < s.values.count {
                guard let value = s.values[index] else { continue }
                let y = plot.maxY - plot.height * clampedUnit(value)
                let dot = Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5))
                context.fill(dot, with: .color(s.color))
            }
        }
    }

    private func tooltipView(index: Int, size: CGSize, surface: Color) -> some View {
        let plot = plotRect(in: size)
        let x = plot.minX + plot.width * CGFloat(index) / CGFloat(max(1, points.count - 1))
        let width: CGFloat = 196
        let left = min(max(6, x + 10), max(6, size.width - width - 6))
        return Text(verbatim: tooltip(points[index]))
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeForeground)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(width: width, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(surface.opacity(0.97)))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.chromeHairline, lineWidth: 1))
            .offset(x: left, y: 4)
            .allowsHitTesting(false)
    }
}

// MARK: - Floating detail host

/// Centered floating NSPanel for the performance detail modal. Owns no state
/// of its own: a fresh hosting controller each show resets the range and
/// legend toggles, matching the prototype's modal lifecycle.
@MainActor
final class PerfDetailWindowController: NSWindowController, DismissablePanel {
    static let shared = PerfDetailWindowController()

    convenience init() {
        let panel = NSPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: PerfDetailLayout.width,
                height: PerfDetailLayout.height
            ),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.appearance = Theme.windowAppearance
        panel.applyGlassBacking()
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        self.init(window: panel)
    }

    func show(anchor: NSWindow?) {
        guard let panel = window else { return }
        let view = PerfDetailView(onClose: { [weak self] in self?.dismiss() })
        let host = NSHostingController(rootView: view)
        host.safeAreaRegions = []
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: PerfDetailLayout.width, height: PerfDetailLayout.height))
        center(panel, over: anchor)
        panel.makeKeyAndOrderFront(nil)
    }

    private func center(_ panel: NSWindow, over anchor: NSWindow?) {
        let size = panel.frame.size
        let ref = anchor?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let visibleFrame = anchor?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? ref
        let preferred = NSPoint(
            x: ref.midX - size.width / 2,
            y: ref.midY - size.height / 2
        )
        panel.setFrameOrigin(PanelPlacement.clampedOrigin(
            preferred: preferred,
            panelSize: size,
            visibleFrame: visibleFrame
        ))
    }

    func dismiss() {
        window?.orderOut(nil)
    }
}
