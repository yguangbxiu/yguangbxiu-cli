import AppKit
import SwiftUI

/// Panel sizing shared by the SwiftUI frames and the NSPanel host so the two
/// can never disagree (a mismatch leaves a strip of bare chrome at the edge).
enum PerfPanelLayout {
    static let width: CGFloat = 360
    static let headerHeight: CGFloat = 44
    static let noteHeight: CGFloat = 30
    static let sectionLabelHeight: CGFloat = 24
    static let metricRowHeight: CGFloat = 44
    static let footerHeight: CGFloat = 38
    static let configCaptionHeight: CGFloat = 48
    static let configRowHeight: CGFloat = 30
    static let configFooterHeight: CGFloat = 38

    static func mainHeight(otherMetricCount: Int) -> CGFloat {
        headerHeight
            + noteHeight
            + sectionLabelHeight
            + CGFloat(max(0, otherMetricCount)) * metricRowHeight
            + footerHeight
    }

    static func configHeight(metricCount: Int = PerfMetricKind.allCases.count) -> CGFloat {
        headerHeight
            + configCaptionHeight
            + CGFloat(metricCount) * configRowHeight
            + configFooterHeight
    }
}

/// Popover-style panel anchored under the top-strip gauge button: pinned
/// summary, the remaining metrics as bar rows, a "customize readout" sub-page
/// and the entry into the detail trend modal.
struct PerfPanelView: View {
    var monitor = PerfMonitor.shared
    var model = YgbxSettingsModel.shared
    let onClose: () -> Void
    let onOpenDetail: () -> Void
    let onPreferredHeightChange: (CGFloat) -> Void

    @State private var showsConfig = false

    var body: some View {
        Group {
            if showsConfig {
                configView
            } else {
                mainView
            }
        }
        .frame(width: PerfPanelLayout.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassWindowBackground(fallback: Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .ignoresSafeArea(.all)
        .onAppear { onPreferredHeightChange(preferredHeight) }
        .onChange(of: showsConfig) { _, _ in onPreferredHeightChange(preferredHeight) }
        .onChange(of: model.perfPinnedMetrics) { _, _ in onPreferredHeightChange(preferredHeight) }
    }

    private var preferredHeight: CGFloat {
        if showsConfig { return PerfPanelLayout.configHeight() }
        return PerfPanelLayout.mainHeight(
            otherMetricCount: max(0, PerfMetricKind.allCases.count - model.perfPinnedMetrics.count)
        )
    }

    // MARK: - Main page

    private var mainView: some View {
        VStack(spacing: 0) {
            mainHeader
            pinnedNote
            sectionLabel
            otherMetrics
            Spacer(minLength: 0)
            mainFooter
        }
    }

    private var mainHeader: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(monitor.isRunning ? Theme.activitySuccess : Theme.chromeFaint)
                .frame(width: 6, height: 6)
            Text(LocalizedStringKey("Performance"), bundle: .ygbxResources)
                .font(Theme.mono(12, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)
            Text(LocalizedStringKey(monitor.isRunning ? "Live" : "Paused"), bundle: .ygbxResources)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
            Spacer(minLength: 6)
            HoverableIconButton(
                systemName: "slider.horizontal.3",
                fontSize: 11,
                size: 24,
                help: "Customize title bar metrics",
                action: { showsConfig = true }
            )
            HoverableIconButton(
                systemName: "chart.xyaxis.line",
                fontSize: 11,
                size: 24,
                help: "Performance details",
                action: onOpenDetail
            )
            Toggle("", isOn: Binding(
                get: { model.perfHudEnabled },
                set: { model.setPerfHudEnabled($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help(String(localized: "Show title bar readout", bundle: .ygbxResources))
            HoverableIconButton(
                systemName: "xmark",
                fontSize: 11,
                size: 24,
                help: "Close",
                action: onClose
            )
        }
        .padding(.horizontal, 12)
        .frame(height: PerfPanelLayout.headerHeight)
    }

    private var pinnedNote: some View {
        let titles = model.perfPinnedMetrics
            .map { String(localized: String.LocalizationValue($0.titleKey), bundle: .ygbxResources) }
            .joined(separator: " · ")
        return HStack(spacing: 0) {
            Text(verbatim: String(
                format: String(localized: "Title bar: %@", bundle: .ygbxResources),
                titles
            ))
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeMuted)
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: PerfPanelLayout.noteHeight)
        .opacity(model.perfHudEnabled ? 1 : 0.55)
    }

    private var sectionLabel: some View {
        HStack(spacing: 0) {
            Text(LocalizedStringKey("Other metrics"), bundle: .ygbxResources)
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.1)
                .foregroundStyle(Theme.chromeMuted)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: PerfPanelLayout.sectionLabelHeight)
    }

    private var otherMetrics: some View {
        let sample = monitor.latest
        return VStack(spacing: 0) {
            ForEach(PerfMetricKind.allCases.filter { !model.perfPinnedMetrics.contains($0) }) { kind in
                PerfPanelMetricRow(kind: kind, value: sample.flatMap { kind.value(in: $0) })
            }
        }
    }

    private var mainFooter: some View {
        HStack(spacing: 6) {
            Text(LocalizedStringKey("2s sampling · local only"), bundle: .ygbxResources)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
            Spacer(minLength: 6)
            Button {
                showsConfig = true
            } label: {
                HStack(spacing: 2) {
                    Text(LocalizedStringKey("Customize readout"), bundle: .ygbxResources)
                        .font(Theme.mono(10, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Theme.taskSelection)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: PerfPanelLayout.footerHeight)
    }

    // MARK: - Config page

    private var configView: some View {
        VStack(spacing: 0) {
            configHeader
            configCaption
            configOptions
            Spacer(minLength: 0)
            configFooter
        }
    }

    private var configHeader: some View {
        HStack(spacing: 6) {
            HoverableIconButton(
                systemName: "chevron.left",
                fontSize: 11,
                size: 24,
                help: "Back",
                action: { showsConfig = false }
            )
            Text(LocalizedStringKey("Title bar metrics"), bundle: .ygbxResources)
                .font(Theme.mono(12, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)
            Spacer(minLength: 6)
            Text(verbatim: String(
                format: String(localized: "up to %d", bundle: .ygbxResources),
                PerfMetricKind.maxPinned
            ))
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeMuted)
        }
        .padding(.horizontal, 12)
        .frame(height: PerfPanelLayout.headerHeight)
    }

    private var configCaption: some View {
        Text(LocalizedStringKey("Checked metrics stay in the title bar; unchecked move to Other metrics below."), bundle: .ygbxResources)
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .frame(height: PerfPanelLayout.configCaptionHeight)
    }

    private var configOptions: some View {
        let selected = model.perfPinnedMetrics
        return VStack(spacing: 0) {
            ForEach(PerfMetricKind.allCases) { kind in
                let isSelected = selected.contains(kind)
                PerfConfigRow(
                    kind: kind,
                    isSelected: isSelected,
                    isEnabled: isSelected || selected.count < PerfMetricKind.maxPinned,
                    toggle: { togglePinned(kind) }
                )
            }
        }
    }

    private var configFooter: some View {
        HStack(spacing: 8) {
            Text(verbatim: String(
                format: String(localized: "Selected %d / %d", bundle: .ygbxResources),
                model.perfPinnedMetrics.count,
                PerfMetricKind.maxPinned
            ))
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeMuted)
            Spacer(minLength: 6)
            Button {
                model.setPerfPinnedMetrics(PerfMetricKind.defaultPinned)
            } label: {
                Text(LocalizedStringKey("Reset to defaults"), bundle: .ygbxResources)
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Theme.chromeHover))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: PerfPanelLayout.configFooterHeight)
    }

    private func togglePinned(_ kind: PerfMetricKind) {
        var pinned = model.perfPinnedMetrics
        if let index = pinned.firstIndex(of: kind) {
            guard pinned.count > 1 else { return }
            pinned.remove(at: index)
        } else {
            guard pinned.count < PerfMetricKind.maxPinned else { return }
            pinned.append(kind)
        }
        model.setPerfPinnedMetrics(pinned)
    }
}

// MARK: - Rows

private struct PerfPanelMetricRow: View {
    let kind: PerfMetricKind
    let value: Double?

    var body: some View {
        let fraction = kind.fraction(in: value)
        let hot = kind.isHot(value)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle()
                    .fill(kind.tint)
                    .frame(width: 5, height: 5)
                Text(LocalizedStringKey(kind.titleKey), bundle: .ygbxResources)
                    .font(Theme.mono(11, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                Text(LocalizedStringKey(kind.subtitleKey), bundle: .ygbxResources)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer(minLength: 8)
                Text(verbatim: value.map(kind.formatted) ?? "—")
                    .font(Theme.mono(11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(hot ? Theme.activityFailure : Theme.chromeForeground)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.chromeHairline)
                    Capsule()
                        .fill(hot ? Theme.activityFailure : kind.tint)
                        .frame(width: geometry.size.width * CGFloat(fraction ?? 0))
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, 12)
        .frame(height: PerfPanelLayout.metricRowHeight)
    }
}

private struct PerfConfigRow: View {
    let kind: PerfMetricKind
    let isSelected: Bool
    let isEnabled: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? kind.tint : Theme.chromeMuted)
                Circle()
                    .fill(kind.tint)
                    .frame(width: 5, height: 5)
                Text(LocalizedStringKey(kind.titleKey), bundle: .ygbxResources)
                    .font(Theme.mono(11, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                Spacer(minLength: 6)
                Text(LocalizedStringKey(kind.subtitleKey), bundle: .ygbxResources)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
            }
            .padding(.horizontal, 12)
            .frame(height: PerfPanelLayout.configRowHeight)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

// MARK: - Floating panel host

/// Singleton NSPanel host for the performance panel — mirrors
/// `InboxWindowController` (non-activating floating panel anchored top-right,
/// dismiss on resign-key so a click outside closes it).
@MainActor
final class PerfPanelWindowController: NSWindowController, DismissablePanel {
    static let shared = PerfPanelWindowController()

    convenience init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: PerfPanelLayout.width, height: 320),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.appearance = Theme.windowAppearance
        panel.applyGlassBacking()
        self.init(window: panel)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelResignedKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: panel
        )
    }

    @objc private func panelResignedKey(_ note: Notification) {
        dismiss()
    }

    func toggle(anchor: NSWindow?) {
        if window?.isVisible == true {
            dismiss()
        } else {
            show(anchor: anchor)
        }
    }

    func show(anchor: NSWindow?) {
        guard let panel = window else { return }
        let pinnedCount = YgbxSettingsModel.shared.perfPinnedMetrics.count
        let height = PerfPanelLayout.mainHeight(
            otherMetricCount: max(0, PerfMetricKind.allCases.count - pinnedCount)
        )
        let view = PerfPanelView(
            onClose: { [weak self] in self?.dismiss() },
            onOpenDetail: { [weak self] in
                self?.dismiss()
                PerfDetailWindowController.shared.show(anchor: anchor)
            },
            onPreferredHeightChange: { [weak self] newHeight in
                self?.resize(to: newHeight)
            }
        )
        let host = NSHostingController(rootView: view)
        host.safeAreaRegions = []
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: PerfPanelLayout.width, height: height))
        position(anchor: anchor, height: height)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Grows / shrinks the panel from its top edge so the anchor-relative
    /// top-right corner never jumps while switching between main and config.
    private func resize(to height: CGFloat) {
        guard let panel = window, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        let top = frame.maxY
        frame.size = NSSize(width: PerfPanelLayout.width, height: height)
        frame.origin.y = top - height
        panel.setFrame(frame, display: true)
    }

    private func position(anchor: NSWindow?, height: CGFloat) {
        guard let panel = window else { return }
        let size = NSSize(width: PerfPanelLayout.width, height: height)
        let ref = anchor?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let preferred = NSPoint(
            x: ref.maxX - size.width - 20,
            y: ref.maxY - 44 - size.height
        )
        let visibleFrame = anchor?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? ref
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
