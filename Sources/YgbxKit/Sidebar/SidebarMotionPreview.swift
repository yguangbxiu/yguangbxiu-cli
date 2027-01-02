import SwiftUI

/// A local sample with the same renderers as TaskTreeView, independent of live sessions.
struct SidebarMotionPreview: View {
    let particle: CircuitParticleStyle
    let scan: CircuitScanStyle
    let speed: CircuitFlowSpeed

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @AppStorage("sidebar.circuitStaticMotion") private var eco = false
    @State private var profile: CircuitProfile = .running
    @State private var visible = false
    @State private var replay = 0
    @State private var playingOnce = false
    @State private var start = CACurrentMediaTime()
    @State private var rowID = UUID()

    private var paused: Bool { eco || reduceMotion }
    private var disabled: Bool { particle == .off && scan == .off }
    private var animated: Bool { visible && !disabled && (!paused || playingOnce) }

    private struct Playback: Equatable {
        let particle: CircuitParticleStyle
        let scan: CircuitScanStyle
        let speed: CircuitFlowSpeed
        let status: CircuitProfile
        let visible: Bool
        let paused: Bool
        let replay: Int
    }

    private func presentation(_ status: CircuitProfile) -> CircuitRowPresentation {
        .resolve(isFailure: status == .fail, isDone: status == .unread, isServing: false,
                 hasUnread: status == .unread, profile: status, isFocus: status.focusRank >= 0)
    }

    var body: some View {
        let playback = Playback(particle: particle, scan: scan, speed: speed, status: profile, visible: visible,
                                paused: paused, replay: replay)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                CircuitFolderGlyph(tone: profile.tone)
                    .frame(width: 24)
                Text(String(localized: "Preview", bundle: .ygbxResources))
                    .font(.system(size: 12, weight: .semibold))
                if scan == .auto {
                    Text(scan.resolved(for: profile).title)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: CircuitPalette.muted))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Picker(String(localized: "Preview status", bundle: .ygbxResources), selection: $profile) {
                    ForEach(CircuitProfile.allCases, id: \.self) { status in
                        Text(presentation(status).stateText).tag(status)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                Button {
                    replay += 1
                } label: {
                    Label(paused ? String(localized: "Play once", bundle: .ygbxResources)
                                 : String(localized: "Replay", bundle: .ygbxResources),
                          systemImage: "arrow.clockwise")
                }
                .disabled(disabled)
            }
            .controlSize(.small)
            .frame(height: 26)
            sample
            if disabled || paused {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: CircuitPalette.muted))
                    .padding(.top, 6)
            }
        }
        .foregroundStyle(Color(nsColor: CircuitPalette.text))
        .padding(10)
        .background(Color(nsColor: CircuitPalette.projBg), in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.chromeHairline))
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return true }
            return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { visible = $0 }
        .onChange(of: playback) { old, new in
            playingOnce = paused && new.replay != old.replay
            // Both layers use one local epoch. A selection always starts at the folder.
            start = CACurrentMediaTime()
        }
        .task(id: start) {
            guard playingOnce else { return }
            do {
                try await Task.sleep(for: .milliseconds(Int(SidebarCircuitModel.spinBeatMs * speed.durationScale)))
                playingOnce = false
            } catch { return }
        }
    }

    private var message: String {
        if disabled { return String(localized: "Both effects are off.", bundle: .ygbxResources) }
        if reduceMotion {
            return String(localized: "Reduce Motion is on. Automatic previews are paused.", bundle: .ygbxResources)
        }
        return String(localized: "Eco mode is on. Automatic previews are paused.", bundle: .ygbxResources)
    }

    private var sample: some View {
        let status = presentation(profile)
        let surface = Color(nsColor: CircuitPalette.rowSurface(
            profile: profile, isFocus: status.isFocus, isSelected: false, isHovered: false
        ))
        let row = SidebarCircuitTreeLayer.RowItem(
            id: rowID, rowRect: CGRect(x: SidebarCircuitModel.tasksInsetLeading, y: 12, width: 0, height: 52),
            profile: profile, isFocus: status.isFocus, isHovered: false
        )
        let bundle = SidebarCircuitModel.computeScheduleBundle(rows: [(rowID, profile, row.rowRect, row.iconXRel)], speed: speed)
        let schedule = bundle.schedule
        return HStack(spacing: 8) {
            CircuitMarkView(
                presentation: status,
                rowSurface: surface,
                fxPlan: schedule.plans[rowID],
                beatMs: schedule.beatMs,
                isHovered: false,
                animated: animated,
                light: scheme == .light,
                previewStart: start
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(String(localized: "Sync workspace", bundle: .ygbxResources))
                    .font(.system(size: 12.5, weight: .medium))
                Text(verbatim: "Codex")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color(nsColor: CircuitPalette.muted))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, SidebarCircuitModel.rowLeadingPad)
        .padding(.trailing, 9)
        .frame(height: row.rowRect.height)
        .background {
            if animated && scan != .off {
                SidebarCircuitRowFXView(
                    profile: profile, isFocus: status.isFocus, isHovered: false,
                    plan: schedule.plans[rowID],
                    animated: true, light: scheme == .light, style: scan, previewStart: start
                )
            }
        }
        .background(surface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Color(nsColor: CircuitPalette.taskLine), lineWidth: 1))
        .modifier(CircuitShadowStack(specs: CircuitPalette.taskShadow))
        .padding(.leading, row.rowRect.minX)
        .padding(.top, row.rowRect.minY)
        .overlay {
            SidebarCircuitTreeFlowView(
                style: particle, rows: [row], schedule: schedule, radius: bundle.radius,
                animated: animated, light: scheme == .light, previewStart: start
            )
            .allowsHitTesting(false)
        }
        .id(start)
    }
}
