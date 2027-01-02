import AppKit
import SwiftUI

/// One sector of the new-task wheel.
struct LaunchWheelSlot: Equatable, Identifiable {
    enum Kind: Equatable { case terminal, agent, recent, more }
    let kind: Kind
    let templateID: String
    let title: String
    let symbol: String
    let iconAsset: String?
    let command: String?
    /// Agents hidden behind the "More" sector (only on `.more`).
    let overflow: [AgentTemplate]

    var id: String { kind == .more ? "more" : templateID }
    var isMore: Bool { kind == .more }
    var isRecent: Bool { kind == .recent }
}

/// Pure rules for the new-task wheel (view-free, testable).
///
/// Level 1 is always eight sectors: Terminal fixed at 12 o'clock, three
/// "frequent" agents clockwise, "More" at index 4, the most recently launched
/// agent, and the next two agents. Everything else lives on level 2, opened
/// by picking "More". Order follows Settings → Agents (`visibleOrdered`).
enum LaunchWheelRules {
    static let level1Count = 8
    static let moreIndex = 4
    static let innerRadius: CGFloat = 100
    static let outerRadius: CGFloat = 246
    static let badgeRadius: CGFloat = 154
    static let labelRadius: CGFloat = 200
    static let keyRadius: CGFloat = 224
    static let hitInner: CGFloat = 90
    static let hitOuter: CGFloat = 268

    private static func agent(_ template: AgentTemplate, kind: LaunchWheelSlot.Kind = .agent) -> LaunchWheelSlot {
        LaunchWheelSlot(
            kind: kind,
            templateID: template.id,
            title: template.title,
            symbol: template.symbol,
            iconAsset: template.iconAsset,
            command: template.initialCommand?.split(separator: " ").first.map(String.init),
            overflow: []
        )
    }

    /// Launchable agents in menu order: Terminal first, then every non-shell
    /// template. Shell presets other than Terminal are skipped.
    static func launchable(from templates: [AgentTemplate]) -> [AgentTemplate] {
        let usable = templates.filter { $0.id == AgentTemplate.terminal.id || !$0.isShell }
        let terminal = usable.filter { $0.id == AgentTemplate.terminal.id }
        let agents = usable.filter { $0.id != AgentTemplate.terminal.id }
        return terminal + agents
    }

    static func level1(
        templates: [AgentTemplate],
        recentID: String?,
        moreTitle: String
    ) -> [LaunchWheelSlot] {
        let all = launchable(from: templates)
        guard let terminal = all.first(where: { $0.id == AgentTemplate.terminal.id }) ?? all.first else {
            return []
        }
        let agents = all.filter { $0.id != terminal.id }
        // The recent sector takes its template out of the ordering first, so
        // no agent can appear in two sectors on the same ring.
        let recentTemplate = recentID.flatMap { id in agents.first { $0.id == id } } ?? agents.first
        let remaining = agents.filter { $0.id != recentTemplate?.id }
        // Frequent agents: three directly on the ring, then two after More.
        let first3 = Array(remaining.prefix(3))
        let after = Array(remaining.dropFirst(3).prefix(2))
        let overflow = Array(remaining.dropFirst(5))

        var slots: [LaunchWheelSlot] = [agent(terminal, kind: .terminal)]
        slots += first3.map { agent($0) }                              // indices 1…3
        slots.append(LaunchWheelSlot(
            kind: .more, templateID: "more", title: moreTitle,
            symbol: "ellipsis", iconAsset: nil, command: nil, overflow: overflow
        ))                                                             // index 4
        if let recentTemplate {
            slots.append(agent(recentTemplate, kind: .recent))        // index 5
        }
        slots += after.map { agent($0) }                               // indices 6…7
        return slots
    }

    /// Level 2: everything hidden behind "More", in menu order.
    static func level2(overflow: [AgentTemplate]) -> [LaunchWheelSlot] {
        overflow.map { agent($0) }
    }

    /// Sector angles in degrees for a ring of `count` sectors, first at 12
    /// o'clock, clockwise.
    static func angles(count: Int) -> [Double] {
        guard count > 0 else { return [] }
        if count == level1Count { return (0..<count).map { -90 + Double($0) * 45 } }
        let step = 360.0 / Double(count)
        return (0..<count).map { -90 + Double($0) * step }
    }

    /// Which sector the pointer is over: nearest sector angle inside the ring
    /// band, nil in the hub or outside the wheel.
    static func hitIndex(at point: CGPoint, center: CGPoint, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let dx = point.x - center.x
        let dy = point.y - center.y
        let distance = hypot(dx, dy)
        guard distance >= hitInner, distance <= hitOuter else { return nil }
        let degrees = atan2(dy, dx) * 180 / .pi
        let all = angles(count: count)
        var best = 0
        var bestDelta = Double.greatestFiniteMagnitude
        for (index, angle) in all.enumerated() {
            var delta = (degrees - angle).truncatingRemainder(dividingBy: 360)
            if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
            let magnitude = abs(delta)
            if magnitude < bestDelta {
                bestDelta = magnitude
                best = index
            }
        }
        return bestDelta <= 180.0 / Double(count) ? best : nil
    }
}

/// Drives the new-task wheel. Picks a template and closes; never toggles
/// existing state. The last launch (per session, in memory) feeds the
/// "recent" sector.
@MainActor
@Observable
final class LaunchWheelPresenter {
    static let shared = LaunchWheelPresenter()

    struct Presentation: Equatable {
        let workspaceID: UUID?
        let folderName: String?
        let level: Int
        let slots: [LaunchWheelSlot]
    }

    private(set) var presentation: Presentation?
    private(set) var activeIndex: Int?
    /// Template picked last in this session — drives the "recent" sector.
    private(set) var lastLaunchedID: String?

    private weak var store: WorkspaceStore?
    private var keyMonitor: Any?

    private init() {}

    var isOpen: Bool { presentation != nil }

    private static var templates: [AgentTemplate] {
        AgentTemplate.visibleOrdered(model: YgbxSettingsModel.shared)
    }

    /// Opens the wheel for the current folder (the selected one, else the
    /// active / only folder). Selecting Terminal on a folder with no folder
    /// in scope falls back to the default new-task template.
    func open(store: WorkspaceStore) {
        self.store = store
        let folderId = store.selectedFolderId ?? store.activeWorkspaceId
        let workspace = folderId.flatMap { id in store.workspaces.first { $0.id == id } }
        SidebarTitleHint.shared.hideAll()
        FolderPlusWheelPresenter.shared.dismiss()
        FolderPlusLaunchListPresenter.shared.dismiss()
        let moreTitle = String(localized: "More agents", bundle: .ygbxResources)
        presentation = Presentation(
            workspaceID: workspace?.id,
            folderName: workspace?.title,
            level: 1,
            slots: LaunchWheelRules.level1(
                templates: Self.templates,
                recentID: lastLaunchedID,
                moreTitle: moreTitle
            )
        )
        activeIndex = nil
        installKeyMonitor()
    }

    func dismiss() {
        guard presentation != nil || keyMonitor != nil else { return }
        presentation = nil
        activeIndex = nil
        removeKeyMonitor()
    }

    func setActive(_ index: Int?) {
        guard let presentation else { return }
        if let index, presentation.slots.indices.contains(index) {
            activeIndex = index
        } else if index == nil {
            activeIndex = nil
        }
    }

    /// Picks the sector. "More" switches to level 2; a template adds a task
    /// in the folder (or the default template when no folder is selected),
    /// remembers it as recent and closes.
    func pick(index: Int) {
        guard let current = presentation, current.slots.indices.contains(index) else { return }
        let slot = current.slots[index]
        activeIndex = index
        if slot.isMore {
            presentation = Presentation(
                workspaceID: current.workspaceID,
                folderName: current.folderName,
                level: 2,
                slots: LaunchWheelRules.level2(overflow: slot.overflow)
            )
            activeIndex = nil
            return
        }
        launch(templateID: slot.templateID)
    }

    /// Return from level 2 to level 1 (clicking the hub / ←).
    func back() {
        guard let current = presentation, current.level == 2, let store else { return }
        let folderId = current.workspaceID
        let workspace = folderId.flatMap { id in store.workspaces.first { $0.id == id } }
        let moreTitle = String(localized: "More agents", bundle: .ygbxResources)
        presentation = Presentation(
            workspaceID: workspace?.id,
            folderName: workspace?.title,
            level: 1,
            slots: LaunchWheelRules.level1(
                templates: Self.templates,
                recentID: lastLaunchedID,
                moreTitle: moreTitle
            )
        )
        activeIndex = nil
    }

    /// Pointer click at `location` (layer coordinates): a sector picks / opens
    /// "More"; the hub returns from level 2; anywhere else dismisses. Kept
    /// out of the view so the hit-test routing is unit-testable.
    func click(at location: CGPoint, center: CGPoint) {
        guard let current = presentation else { return }
        if let index = LaunchWheelRules.hitIndex(
            at: location, center: center, count: current.slots.count
        ) {
            pick(index: index)
            return
        }
        let distance = hypot(location.x - center.x, location.y - center.y)
        if current.level == 2, distance < LaunchWheelRules.innerRadius {
            back()
        } else {
            dismiss()
        }
    }

    private func launch(templateID: String) {
        guard let store, let presentation else { return }
        let template = AgentTemplate.all.first { $0.id == templateID } ?? .terminal
        lastLaunchedID = template.id
        let workspace = presentation.workspaceID.flatMap { id in store.workspaces.first { $0.id == id } }
        dismiss()
        if let workspace {
            store.addMainTask(in: workspace, template: template)
        }
    }

    // MARK: Keyboard

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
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

    /// Internal for tests: mirrors the key monitor.
    func handleKey(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let presentation, isOpen else { return false }
        switch keyCode {
        case 53: // Esc
            dismiss()
            return true
        case 123: // ←
            if presentation.level == 2 {
                back()
                return true
            }
            return false
        case 36, 76: // ↵
            if let activeIndex { pick(index: activeIndex) } else { dismiss() }
            return true
        case 125: // ↓
            if presentation.level == 1 {
                pick(index: LaunchWheelRules.moreIndex)
                return true
            }
            return false
        default:
            guard !modifiers.contains(.command),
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

// MARK: - Layer

struct LaunchWheelLayer: View {
    @State private var presenter = LaunchWheelPresenter.shared

    var body: some View {
        let presentation = presenter.presentation
        let activeIndex = presenter.activeIndex
        return GeometryReader { geo in
            if let presentation {
                let container = geo.size
                let center = CGPoint(x: container.width / 2, y: container.height / 2)
                ZStack(alignment: .topLeading) {
                    // Scrim owns every pointer hit (same pattern as the `+`
                    // wheel): a tap on a sector must pick it, not dismiss.
                    Rectangle()
                        .fill(FolderPlusWheelPalette.scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            presenter.click(at: location, center: center)
                        }

                    LaunchWheelBody(
                        slots: presentation.slots,
                        level: presentation.level,
                        center: center,
                        activeIndex: activeIndex
                    )
                    .allowsHitTesting(false)
                }
                .frame(width: container.width, height: container.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        presenter.setActive(
                            LaunchWheelRules.hitIndex(
                                at: point, center: center, count: presentation.slots.count
                            )
                        )
                    case .ended:
                        presenter.setActive(nil)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.16), value: presentation != nil)
        .animation(.easeOut(duration: 0.16), value: presentation?.level)
    }
}

private struct LaunchWheelBody: View {
    let slots: [LaunchWheelSlot]
    let level: Int
    let center: CGPoint
    let activeIndex: Int?

    var body: some View {
        let angles = LaunchWheelRules.angles(count: slots.count)
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(FolderPlusWheelPalette.base)
                .frame(width: LaunchWheelRules.outerRadius * 2, height: LaunchWheelRules.outerRadius * 2)
                .position(center)
            Circle()
                .strokeBorder(FolderPlusWheelPalette.edge, lineWidth: 1)
                .frame(width: LaunchWheelRules.outerRadius * 2, height: LaunchWheelRules.outerRadius * 2)
                .position(center)
            ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                let angle = angles.indices.contains(index) ? angles[index] : 0
                let badgePoint = LaunchWheelBody.point(radius: LaunchWheelRules.badgeRadius, angle: angle, center: center)
                let labelPoint = LaunchWheelBody.point(radius: LaunchWheelRules.labelRadius, angle: angle, center: center)
                let keyPoint = LaunchWheelBody.point(radius: LaunchWheelRules.keyRadius, angle: angle, center: center)
                let active = activeIndex == index
                AgentIconView(asset: slot.iconAsset, fallbackSymbol: slot.symbol, size: 24)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(FolderPlusWheelPalette.badge))
                    .overlay(Circle().strokeBorder(
                        active ? FolderPlusWheelPalette.violet : FolderPlusWheelPalette.hubEdge,
                        lineWidth: active ? 2 : 1
                    ))
                    .position(badgePoint)
                Text(slot.title)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? FolderPlusWheelPalette.ink : FolderPlusWheelPalette.inkDim)
                    .position(labelPoint)
                Text("\(index + 1)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(FolderPlusWheelPalette.inkFaint)
                    .position(keyPoint)
            }
            Circle()
                .fill(FolderPlusWheelPalette.hub)
                .overlay(Circle().strokeBorder(FolderPlusWheelPalette.hubEdge, lineWidth: 1))
                .frame(width: 96, height: 96)
                .position(center)
            VStack(spacing: 3) {
                Text(level == 2
                     ? String(localized: "All agents", bundle: .ygbxResources)
                     : String(localized: "Launch what?", bundle: .ygbxResources))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FolderPlusWheelPalette.ink)
                Text(level == 2
                     ? String(localized: "Click hub to go back", bundle: .ygbxResources)
                     : String(localized: "Pick a sector · 1–8", bundle: .ygbxResources))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(FolderPlusWheelPalette.inkFaint)
            }
            .position(center)
        }
    }

    static func point(radius: CGFloat, angle degrees: Double, center: CGPoint) -> CGPoint {
        let rad = degrees * .pi / 180
        return CGPoint(
            x: center.x + cos(rad) * radius,
            y: center.y + sin(rad) * radius
        )
    }
}
