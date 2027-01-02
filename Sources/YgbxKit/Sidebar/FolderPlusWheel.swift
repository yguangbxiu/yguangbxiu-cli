import AppKit
import SwiftUI

/// Drives the folder `+` wheel: one wheel per window, anchored on the `+`
/// button of the folder the user clicked.
///
/// Behaviour mirrors the prototype:
///  • `+` always opens a wheel listing every launchable agent in the `+`
///    menu order — not just the agents already open in that folder.
///  • Terminal is fixed at 12 o'clock; at most five slots; with more than
///    four agents it becomes
///    `Terminal · More (top-right) · first three agents` and every remaining
///    agent moves into the list flyout.
///  • Hover picks the slot nearest the pointer's angle (no sector shapes).
///    Click / digit keys pick; Esc or a click away dismisses; inside the "More"
///    list Esc / ← returns to the wheel.
@MainActor
@Observable
final class FolderPlusWheelPresenter {
    static let shared = FolderPlusWheelPresenter()

    struct Presentation: Equatable {
        let workspaceID: UUID
        let folderName: String
        /// Centre of the `+` button in `SidebarTitleHintSpace`.
        let anchor: CGPoint
        let slots: [FolderPlusWheelSlot]
    }

    private(set) var presentation: Presentation?
    /// Index into `presentation.slots` under the pointer, nil when idle.
    private(set) var activeIndex: Int?
    /// True while the "More" list flyout is open.
    private(set) var isMoreOpen = false

    @ObservationIgnored private weak var store: WorkspaceStore?
    @ObservationIgnored private var keyMonitor: Any?

    private init() {}

    var isOpen: Bool { presentation != nil }

    /// The folder row's `+`. `anchor` is the button's mid-point in
    /// `SidebarTitleHintSpace`; nil / `.zero` (the row's context menu) falls
    /// back to adding a Terminal task directly.
    func plusClicked(workspace: Workspace, anchor: CGPoint, store: WorkspaceStore) {
        if let current = presentation, current.workspaceID == workspace.id {
            dismiss()
            return
        }
        // Offer every launchable agent in the same order as the `+` menu,
        // so a folder with only Terminal tasks still has all agents to pick.
        let templates = AgentTemplate.visibleOrdered(model: YgbxSettingsModel.shared)
            .filter { $0.id == AgentTemplate.terminal.id || !$0.isShell }
        let items = FolderPlusWheelRules.agentItems(from: templates)
        self.store = store
        let terminal = FolderPlusWheelRules.terminalAgent(
            shellName: Self.shellName,
            terminalCount: items.terminalCount
        )
        let moreTitle = String(localized: "More agents", bundle: .ygbxResources)
        let slots = FolderPlusWheelRules.slots(terminal: terminal, agents: items.agents, moreTitle: moreTitle)
        SidebarTitleHint.shared.hideAll()
        presentation = Presentation(
            workspaceID: workspace.id,
            folderName: workspace.title,
            anchor: anchor,
            slots: slots
        )
        activeIndex = nil
        isMoreOpen = false
        installKeyMonitor()
    }

    func dismiss() {
        guard presentation != nil || keyMonitor != nil else { return }
        presentation = nil
        activeIndex = nil
        isMoreOpen = false
        removeKeyMonitor()
    }

    /// Pointer moved in the layer. Outside the "More" flyout only: the list is
    /// its own hit area and must not lose its row hover to wedge math.
    func hover(at point: CGPoint, container: CGSize) {
        guard let presentation, !isMoreOpen else { return }
        let center = FolderPlusWheelRules.discCenter(anchor: presentation.anchor, container: container)
        let index = FolderPlusWheelRules.hitIndex(
            at: point,
            center: center,
            count: presentation.slots.count
        )
        if index != activeIndex { activeIndex = index }
    }

    func hoverEnded() {
        guard !isMoreOpen else { return }
        if activeIndex != nil { activeIndex = nil }
    }

    /// Click anywhere in the layer while the wheel is up.
    func click(at point: CGPoint, container: CGSize) {
        guard let presentation else { return }
        if isMoreOpen {
            // Rows swallow their own clicks; anything else closes the wheel.
            dismiss()
            return
        }
        let center = FolderPlusWheelRules.discCenter(anchor: presentation.anchor, container: container)
        if let index = FolderPlusWheelRules.hitIndex(
            at: point,
            center: center,
            count: presentation.slots.count
        ) {
            pick(index: index)
        } else {
            dismiss()   // the hub or anywhere outside the ring cancels
        }
    }

    func pick(index: Int) {
        guard let presentation, presentation.slots.indices.contains(index) else { return }
        let slot = presentation.slots[index]
        activeIndex = index
        if slot.isMore {
            isMoreOpen = true
            return
        }
        add(slot.agent)
    }

    /// A row of the "More" flyout.
    func pick(agent: FolderPlusWheelAgent) {
        add(agent)
    }

    /// Esc / ← inside the flyout: back to the wheel with nothing highlighted.
    func closeMore() {
        guard isMoreOpen else { return }
        isMoreOpen = false
        activeIndex = nil
    }

    // MARK: Private

    private func add(_ agent: FolderPlusWheelAgent) {
        guard let store, let presentation else { return }
        guard let workspace = store.workspaces.first(where: { $0.id == presentation.workspaceID }) else {
            dismiss()
            return
        }
        let template = AgentTemplate.all.first { $0.id == agent.id } ?? .terminal
        dismiss()
        store.addMainTask(in: workspace, template: template)
    }

    private static var shellName: String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let name = (shell as NSString).lastPathComponent
        return name.isEmpty ? "zsh" : name
    }

    // MARK: Keyboard (Esc / ← / 1…5)

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // NSEvent is not Sendable: pull the three fields off the event on
            // the AppKit side, then hop to the main actor with plain values.
            let keyCode = event.keyCode
            let characters = event.charactersIgnoringModifiers ?? ""
            let modifiers = event.modifierFlags
            let handled = MainActor.assumeIsolated {
                self?.handleKey(keyCode: keyCode, characters: characters, modifiers: modifiers) ?? false
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func handleKey(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard isOpen else { return false }
        switch keyCode {
        case 53: // Esc
            if isMoreOpen { closeMore() } else { dismiss() }
            return true
        case 123: // ←
            if isMoreOpen {
                closeMore()
                return true
            }
            return false
        default:
            guard let presentation,
                  !isMoreOpen,
                  !modifiers.contains(.command),
                  !modifiers.contains(.control),
                  !modifiers.contains(.option),
                  let number = Int(characters),
                  number >= 1,
                  number <= presentation.slots.count
            else { return false }
            pick(index: number - 1)
            return true
        }
    }
}

// MARK: - Palette

/// Light/dark pair per token, resolved from the effective appearance so the
/// wheel reads as one opaque dial over the dimmed workbench in both themes.
enum FolderPlusWheelPalette {
    static let base = dynamic(0x121724, 0xFFFFFF)
    static let edge = dynamic(0x3A4460, 0xBCC8DE)
    static let hub = dynamic(0x1C2334, 0xEEF2FA)
    static let hubEdge = dynamic(0x2C3750, 0xCBD5E6)
    static let link = dynamic(0x323C56, 0xCCD6E8)
    static let badge = dynamic(0x171E2C, 0xFFFFFF)
    static let ink = dynamic(0xE7EAF0, 0x1A1F2B)
    static let inkDim = dynamic(0x9AA3B8, 0x56627A)
    static let inkFaint = dynamic(0x6F788C, 0x7A869E)
    static let violet = dynamic(0xA78BFA, 0x6D4FD6)
    static let moreTint = dynamic(0x8B92A6, 0x7A869E)
    static let panel = dynamic(0x171C28, 0xFFFFFF)
    static let panelEdge = dynamic(0x303A50, 0xB5C2D8)
    static let divider = dynamic(0x2A3348, 0xDCE3F0)
    static let scrim = dynamic(0x03050A, 0x0F1930, darkAlpha: 0.5, lightAlpha: 0.15)
    static let shadow = dynamic(0x000000, 0x0F1930, darkAlpha: 0.5, lightAlpha: 0.2)
    static let rowHover = dynamic(0xFFFFFF, 0x0F1930, darkAlpha: 0.07, lightAlpha: 0.06)
    static let countInk = Color(nsColor: NSColor(srgbRed: 0.043, green: 0.055, blue: 0.082, alpha: 1))

    private static func dynamic(
        _ dark: UInt32,
        _ light: UInt32,
        darkAlpha: CGFloat = 1,
        lightAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let value = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: alpha
            )
        })
    }
}

// MARK: - Anchor button

/// The folder head's `+`. Emits the tap location directly in
/// `SidebarTitleHintSpace` — the same space the wheel layer draws in — so the
/// wheel anchors on the button without any preference / state round trip.
struct FolderPlusAnchorButton: View {
    let size: CGFloat
    let help: String
    let onTap: (CGPoint) -> Void

    @State private var isHovered = false

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(isHovered ? Theme.chromeForeground : Theme.chromeMuted)
            .frame(width: size, height: size)
            .background(isHovered ? Theme.chromeHover : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.chromeButtonCornerRadius))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture(coordinateSpace: .named(SidebarTitleHintSpace.name)) { location in
                onTap(location)
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .help(String(localized: "New task in project", bundle: .ygbxResources))
            .accessibilityLabel(Text(String(localized: "New task in project", bundle: .ygbxResources)))
    }
}

// MARK: - Layer

/// Window-level overlay (mounted beside `SidebarTitleHintLayer` in
/// `ContentView`). Renders nothing — and swallows nothing — while closed.
struct FolderPlusWheelLayer: View {
    @State private var presenter = FolderPlusWheelPresenter.shared

    var body: some View {
        // Read the observable state here — not only inside the GeometryReader
        // closure — so this view is registered as a dependency and re-renders
        // the moment the wheel opens.
        let presentation = presenter.presentation
        let activeIndex = presenter.activeIndex
        let isMoreOpen = presenter.isMoreOpen
        return GeometryReader { geo in
            if let presentation {
                let container = geo.size
                let center = FolderPlusWheelRules.discCenter(
                    anchor: presentation.anchor,
                    container: container
                )
                ZStack(alignment: .topLeading) {
                    // Scrim: also owns every pointer hit for the wheel itself
                    // (angle math lives in the model, not in per-sector views).
                    Rectangle()
                        .fill(FolderPlusWheelPalette.scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            presenter.click(at: location, container: container)
                        }

                    FolderPlusWheelBody(
                        slots: presentation.slots,
                        folderName: presentation.folderName,
                        center: center,
                        activeIndex: activeIndex
                    )
                    .allowsHitTesting(false)

                    if isMoreOpen, let moreSlot = presentation.slots.first(where: \.isMore) {
                        MoreAgentsPanel(
                            agents: moreSlot.overflow,
                            origin: FolderPlusWheelRules.morePanelOrigin(
                                center: center,
                                rowCount: moreSlot.overflow.count,
                                container: container
                            ),
                            onPick: { presenter.pick(agent: $0) }
                        )
                    }
                }
                .frame(width: container.width, height: container.height, alignment: .topLeading)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        presenter.hover(at: location, container: container)
                    case .ended:
                        presenter.hoverEnded()
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.16), value: presentation != nil)
        .animation(.easeOut(duration: 0.16), value: isMoreOpen)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            presenter.dismiss()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            presenter.dismiss()
        }
    }
}

// MARK: - Wheel body

private struct FolderPlusWheelBody: View {
    let slots: [FolderPlusWheelSlot]
    let folderName: String
    let center: CGPoint
    let activeIndex: Int?

    private var diameter: CGFloat { FolderPlusWheelRules.baseRadius * 2 }

    private var activeSlot: FolderPlusWheelSlot? {
        guard let activeIndex, slots.indices.contains(activeIndex) else { return nil }
        return slots[activeIndex]
    }

    private var hubTitle: String {
        if let slot = activeSlot { return slot.agent.title }
        let trimmed = folderName.count > 8 ? String(folderName.prefix(7)) + "…" : folderName
        return trimmed
    }

    private var hubSubtitle: String {
        if let slot = activeSlot {
            if slot.isMore {
                return String(
                    format: String(localized: "%d agents", bundle: .ygbxResources),
                    slot.agent.count
                )
            }
            return slot.agent.command ?? slot.agent.title
        }
        return String(localized: "Pick a new task", bundle: .ygbxResources)
    }

    private var hubTint: Color? {
        guard let slot = activeSlot, !slot.isMore else { return nil }
        return tint(for: slot)
    }

    private func tint(for slot: FolderPlusWheelSlot) -> Color {
        switch slot.kind {
        case .terminal: return FolderPlusWheelPalette.violet
        case .more: return FolderPlusWheelPalette.moreTint
        case .agent:
            return slot.agent.tintHex.flatMap(Color.init(hex:)) ?? FolderPlusWheelPalette.violet
        }
    }

    var body: some View {
        let angles = FolderPlusWheelRules.angles(count: slots.count)
        ZStack {
            Circle()
                .fill(FolderPlusWheelPalette.base)
                .frame(width: diameter, height: diameter)
                .overlay {
                    Circle().strokeBorder(FolderPlusWheelPalette.edge, lineWidth: 1.5)
                }
                .shadow(color: FolderPlusWheelPalette.shadow, radius: 16, x: 0, y: 12)

            WheelLinksShape(angles: angles)
                .stroke(FolderPlusWheelPalette.link, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .frame(width: diameter, height: diameter)

            ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                let isActive = activeIndex == index
                WheelSlotView(slot: slot, tint: tint(for: slot), isActive: isActive)
                    .offset(FolderPlusWheelRules.ringOffset(index: index, count: slots.count, active: isActive))
            }

            WheelHubView(
                title: hubTitle,
                subtitle: hubSubtitle,
                subtitleTint: hubTint
            )
        }
        .frame(width: diameter, height: diameter)
        .position(x: center.x, y: center.y)
        .animation(.easeOut(duration: 0.16), value: activeIndex)
    }
}

/// Connecting arcs between neighbouring icons along the icon ring — subtle,
/// trimmed so both ends stop just outside the badges.
private struct WheelLinksShape: Shape {
    let angles: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard angles.count >= 2 else { return path }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = FolderPlusWheelRules.ringRadius
        let gap = FolderPlusWheelRules.linkGapDegrees
        for (index, angle) in angles.enumerated() {
            let start = angle + gap
            let next = index == angles.count - 1 ? angles[0] + 360 : angles[index + 1]
            let end = next - gap
            guard end > start else { continue }
            let startRad = start * .pi / 180
            path.move(to: CGPoint(
                x: center.x + cos(startRad) * radius,
                y: center.y + sin(startRad) * radius
            ))
            path.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(start),
                endAngle: .degrees(end),
                clockwise: false
            )
        }
        return path
    }
}

private struct WheelSlotView: View {
    let slot: FolderPlusWheelSlot
    let tint: Color
    let isActive: Bool

    private var showsCount: Bool { FolderPlusWheelRules.showsCount(for: slot) }

    var body: some View {
        ZStack {
            Circle()
                .fill(FolderPlusWheelPalette.badge)
                .frame(width: 58, height: 58)
                .overlay {
                    Circle().strokeBorder(
                        tint.opacity(isActive ? 1 : 0.55),
                        lineWidth: isActive ? 2.6 : 1.4
                    )
                }
                .shadow(
                    color: isActive ? FolderPlusWheelPalette.shadow : .clear,
                    radius: isActive ? 10 : 0,
                    x: 0,
                    y: isActive ? 4 : 0
                )

            icon
        }
        .frame(width: 58, height: 58)
        .overlay(alignment: .topTrailing) {
            if showsCount {
                Text(verbatim: "\(slot.agent.count)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(FolderPlusWheelPalette.countInk)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(tint))
                    .offset(x: 6, y: -6)
            }
        }
        .animation(.easeOut(duration: 0.14), value: isActive)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: slot.agent.title))
    }

    @ViewBuilder private var icon: some View {
        switch slot.kind {
        case .more:
            Image(systemName: "ellipsis")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(isActive ? tint : FolderPlusWheelPalette.ink)
        case .terminal:
            Image(systemName: slot.agent.symbol)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(isActive ? tint : FolderPlusWheelPalette.ink)
        case .agent:
            AgentIconView(asset: slot.agent.iconAsset, fallbackSymbol: slot.agent.symbol, size: 30)
                .foregroundStyle(isActive ? tint : FolderPlusWheelPalette.ink)
        }
    }
}

private struct WheelHubView: View {
    let title: String
    let subtitle: String
    let subtitleTint: Color?

    var body: some View {
        ZStack {
            Circle()
                .fill(FolderPlusWheelPalette.hub)
                .frame(width: 84, height: 84)
                .overlay {
                    Circle().strokeBorder(FolderPlusWheelPalette.hubEdge, lineWidth: 1)
                }
            Circle()
                .stroke(
                    FolderPlusWheelPalette.violet.opacity(0.32),
                    style: StrokeStyle(lineWidth: 1, dash: [2, 5])
                )
                .frame(width: 70, height: 70)
            VStack(spacing: 2) {
                Text(verbatim: title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FolderPlusWheelPalette.ink)
                Text(verbatim: subtitle)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(subtitleTint ?? FolderPlusWheelPalette.inkDim)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: 70)
        }
        .frame(width: 84, height: 84)
    }
}

// MARK: - "More" list flyout

private struct MoreAgentsPanel: View {
    let agents: [FolderPlusWheelAgent]
    let origin: CGPoint
    let onPick: (FolderPlusWheelAgent) -> Void

    @State private var hoveredID: String?

    var body: some View {
        let height = FolderPlusWheelRules.morePanelHeight(rowCount: agents.count)
        let rowsHeight = max(0, height - FolderPlusWheelRules.moreChromeHeight)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("More agents", bundle: .ygbxResources)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(FolderPlusWheelPalette.inkFaint)
                Spacer(minLength: 0)
                Text(verbatim: "\(agents.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(FolderPlusWheelPalette.inkFaint)
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 6)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(agents) { agent in
                        row(agent)
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: rowsHeight)

            Rectangle()
                .fill(FolderPlusWheelPalette.divider)
                .frame(height: 1)

            Text("Click to create · Esc to go back", bundle: .ygbxResources)
                .font(.system(size: 10))
                .foregroundStyle(FolderPlusWheelPalette.inkFaint)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(width: FolderPlusWheelRules.morePanelWidth)
        .background {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            shape
                .fill(FolderPlusWheelPalette.panel)
                .overlay {
                    shape.strokeBorder(FolderPlusWheelPalette.panelEdge, lineWidth: 1)
                }
                .shadow(color: FolderPlusWheelPalette.shadow, radius: 18, x: 0, y: 12)
        }
        .contentShape(Rectangle())
        // Swallow clicks on the panel's own chrome so they don't reach the scrim.
        .onTapGesture { }
        .offset(x: origin.x, y: origin.y)
    }

    private func row(_ agent: FolderPlusWheelAgent) -> some View {
        let tint = agent.tintHex.flatMap(Color.init(hex:)) ?? FolderPlusWheelPalette.violet
        let isHovered = hoveredID == agent.id
        return HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(FolderPlusWheelPalette.badge)
                    .overlay {
                        Circle().strokeBorder(tint.opacity(0.55), lineWidth: 1.2)
                    }
                AgentIconView(asset: agent.iconAsset, fallbackSymbol: agent.symbol, size: 18)
                    .foregroundStyle(FolderPlusWheelPalette.ink)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: agent.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FolderPlusWheelPalette.ink)
                Text(verbatim: agent.launchCommand ?? agent.title)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(FolderPlusWheelPalette.inkFaint)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(FolderPlusWheelPalette.inkDim)
                .opacity(isHovered ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: FolderPlusWheelRules.moreRowHeight - 2, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(isHovered ? FolderPlusWheelPalette.rowHover : .clear)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveredID = agent.id
            } else if hoveredID == agent.id {
                hoveredID = nil
            }
        }
        .onTapGesture { onPick(agent) }
    }
}
