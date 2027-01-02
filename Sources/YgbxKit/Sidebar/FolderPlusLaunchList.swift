import AppKit
import SwiftUI

/// One row of the folder launch list — the list-form sibling of the `+`
/// wheel, opened by the "New Task from List…" shortcut (⇧⌘L) for the
/// current folder.
struct FolderPlusLaunchItem: Equatable, Identifiable {
    let id: String
    let title: String
    let symbol: String
    let iconAsset: String?
    /// First token of the launch command (shown in the accessibility label).
    let command: String?
    /// 1-based ⌘N badge number; nil past the ninth row.
    let shortcutNumber: Int?

    var badgeText: String? {
        shortcutNumber.map { "⌘\($0)" }
    }
}

/// Pure rules for the folder launch list (view-free so they are testable).
enum FolderPlusLaunchListRules {
    static let width: CGFloat = 328
    static let rowHeight: CGFloat = 46
    static let rowSpacing: CGFloat = 2
    /// The scroll area is exactly eight rows tall so a half row never shows.
    static let visibleRows = 8
    static let maxDigitShortcut = 9
    static let cornerRadius: CGFloat = 14

    /// Terminal first, then every other launchable agent in the same order as
    /// the `+` wheel / `+` menu. Shell presets other than Terminal are skipped.
    static func items(from templates: [AgentTemplate]) -> [FolderPlusLaunchItem] {
        let launchable = templates.filter {
            $0.id == AgentTemplate.terminal.id || !$0.isShell
        }
        let terminal = launchable.filter { $0.id == AgentTemplate.terminal.id }
        let agents = launchable.filter { $0.id != AgentTemplate.terminal.id }
        return (terminal + agents).enumerated().map { index, template in
            let command = template.initialCommand?
                .split(separator: " ")
                .first
                .map(String.init)
            return FolderPlusLaunchItem(
                id: template.id,
                title: template.title,
                symbol: template.symbol,
                iconAsset: template.iconAsset,
                command: command,
                shortcutNumber: index < maxDigitShortcut ? index + 1 : nil
            )
        }
    }

    /// ↑↓ movement with wrap-around (last ↓ returns to the first row, first
    /// ↑ goes to the last). `nil` starts at the top (↓) or bottom (↑).
    static func moved(index: Int?, delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return delta >= 0 ? 0 : count - 1 }
        let wrapped = ((index + delta) % count + count) % count
        return wrapped
    }

    /// Direct pick by the 1–9 digit keys, clamped to the visible rows.
    static func digitIndex(_ number: Int, count: Int) -> Int? {
        guard number >= 1, number <= maxDigitShortcut, number <= count else { return nil }
        return number - 1
    }

    static func rowsHeight(rowCount: Int) -> CGFloat {
        let shown = min(rowCount, visibleRows)
        guard shown > 0 else { return 0 }
        return CGFloat(shown) * rowHeight + CGFloat(shown - 1) * rowSpacing
    }
}

/// Drives the folder launch list. One list per window, centred over the
/// dimmed workbench; shares the launch options of the `+` wheel.
@MainActor
@Observable
final class FolderPlusLaunchListPresenter {
    static let shared = FolderPlusLaunchListPresenter()

    struct Presentation: Equatable {
        let workspaceID: UUID
        let folderName: String
        let items: [FolderPlusLaunchItem]
    }

    private(set) var presentation: Presentation?
    /// Row highlighted under ↑↓ / hover / digits, nil when nothing is picked.
    private(set) var activeIndex: Int?

    @ObservationIgnored private weak var store: WorkspaceStore?
    @ObservationIgnored private var keyMonitor: Any?

    private init() {}

    var isOpen: Bool { presentation != nil }

    /// Opens the list for the currently selected folder. A deterministic
    /// Terminal task is added when no folder is selected (`false`), so the
    /// shortcut never silently does nothing.
    @discardableResult
    func openCurrent(store: WorkspaceStore) -> Bool {
        guard let folderId = store.selectedFolderId,
              let workspace = store.workspaces.first(where: { $0.id == folderId })
        else { return false }
        open(workspace: workspace, store: store)
        return true
    }

    func open(workspace: Workspace, store: WorkspaceStore) {
        let templates = AgentTemplate.visibleOrdered(model: YgbxSettingsModel.shared)
        self.store = store
        SidebarTitleHint.shared.hideAll()
        FolderPlusWheelPresenter.shared.dismiss()
        LaunchWheelPresenter.shared.dismiss()
        presentation = Presentation(
            workspaceID: workspace.id,
            folderName: workspace.title,
            items: FolderPlusLaunchListRules.items(from: templates)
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
        if let index, presentation.items.indices.contains(index) {
            activeIndex = index
        } else if index == nil {
            activeIndex = nil
        }
    }

    func move(_ delta: Int) {
        guard let presentation else { return }
        activeIndex = FolderPlusLaunchListRules.moved(
            index: activeIndex,
            delta: delta,
            count: presentation.items.count
        )
    }

    func pick(index: Int) {
        guard let presentation, presentation.items.indices.contains(index) else { return }
        activeIndex = index
        add(presentation.items[index])
    }

    func pickDigit(_ number: Int) {
        guard let presentation,
              let index = FolderPlusLaunchListRules.digitIndex(number, count: presentation.items.count)
        else { return }
        pick(index: index)
    }

    // MARK: Private

    private func add(_ item: FolderPlusLaunchItem) {
        guard let store, let presentation else { return }
        guard let workspace = store.workspaces.first(where: { $0.id == presentation.workspaceID }) else {
            dismiss()
            return
        }
        let template = AgentTemplate.all.first { $0.id == item.id } ?? .terminal
        dismiss()
        store.addMainTask(in: workspace, template: template)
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
        guard isOpen else { return false }
        switch keyCode {
        case 53: // Esc
            dismiss()
            return true
        case 125: // ↓
            move(1)
            return true
        case 126: // ↑
            move(-1)
            return true
        case 36, 76: // ↵ / keypad Enter
            if let activeIndex {
                pick(index: activeIndex)
            } else {
                dismiss()
            }
            return true
        default:
            guard !modifiers.contains(.command),
                  !modifiers.contains(.control),
                  !modifiers.contains(.option),
                  let number = Int(characters)
            else { return false }
            pickDigit(number)
            return true
        }
    }
}

// MARK: - Layer

/// Window-level overlay that draws the folder launch list. Renders nothing —
/// and swallows nothing — while closed.
struct FolderPlusLaunchListLayer: View {
    @State private var presenter = FolderPlusLaunchListPresenter.shared

    var body: some View {
        let presentation = presenter.presentation
        let activeIndex = presenter.activeIndex
        return GeometryReader { geo in
            if let presentation {
                ZStack {
                    Rectangle()
                        .fill(FolderPlusWheelPalette.scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { presenter.dismiss() }

                    FolderPlusLaunchListPanel(
                        items: presentation.items,
                        folderName: presentation.folderName,
                        activeIndex: activeIndex,
                        onHover: { presenter.setActive($0) },
                        onPick: { presenter.pick(index: $0) }
                    )
                    .frame(width: FolderPlusLaunchListRules.width)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .animation(.easeOut(duration: 0.16), value: presentation != nil)
    }
}

private struct FolderPlusLaunchListPanel: View {
    let items: [FolderPlusLaunchItem]
    let folderName: String
    let activeIndex: Int?
    let onHover: (Int?) -> Void
    let onPick: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: FolderPlusLaunchListRules.rowSpacing) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            FolderPlusLaunchListRow(
                                item: item,
                                selected: activeIndex == index,
                                onHover: { hovering in onHover(hovering ? index : nil) },
                                onPick: { onPick(index) }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.trailing, 2)
                }
                .frame(height: FolderPlusLaunchListRules.rowsHeight(rowCount: items.count))
                .onChange(of: activeIndex) { _, index in
                    guard let index, items.indices.contains(index) else { return }
                    proxy.scrollTo(items[index].id, anchor: .center)
                }
            }
            footer
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(
            RoundedRectangle(cornerRadius: FolderPlusLaunchListRules.cornerRadius, style: .continuous)
                .fill(FolderPlusWheelPalette.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: FolderPlusLaunchListRules.cornerRadius, style: .continuous)
                .strokeBorder(FolderPlusWheelPalette.panelEdge, lineWidth: 1)
        )
        .shadow(color: FolderPlusWheelPalette.shadow, radius: 30, x: 0, y: 18)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(localized: "New Task", bundle: .ygbxResources))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(FolderPlusWheelPalette.ink)
            Text(folderName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(FolderPlusWheelPalette.inkDim)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Text("\(items.count)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(FolderPlusWheelPalette.inkFaint)
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, 9)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(String(localized: "↑↓ Select · ↵ New", bundle: .ygbxResources))
            Spacer(minLength: 0)
            Text(String(localized: "1–9 Pick · Esc Close", bundle: .ygbxResources))
        }
        .font(.system(size: 10.5))
        .foregroundStyle(FolderPlusWheelPalette.inkFaint)
        .padding(.horizontal, 10)
        .padding(.top, 9)
        .padding(.bottom, 3)
        .overlay(alignment: .top) {
            Rectangle().fill(FolderPlusWheelPalette.divider).frame(height: 1)
        }
        .padding(.top, 6)
    }
}

private struct FolderPlusLaunchListRow: View {
    let item: FolderPlusLaunchItem
    let selected: Bool
    let onHover: (Bool) -> Void
    let onPick: () -> Void

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 10) {
                AgentIconView(asset: item.iconAsset, fallbackSymbol: item.symbol, size: 22)
                    .frame(width: 30, height: 30)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? FolderPlusWheelPalette.ink : FolderPlusWheelPalette.inkDim)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let badge = item.badgeText {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(selected ? FolderPlusWheelPalette.violet : FolderPlusWheelPalette.inkDim)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .frame(minWidth: 32)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                .fill(selected ? FolderPlusWheelPalette.rowHover : FolderPlusWheelPalette.rowHover.opacity(0.6))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.leading, -2)
            .frame(maxWidth: .infinity, minHeight: FolderPlusLaunchListRules.rowHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(selected ? FolderPlusWheelPalette.rowHover : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(selected ? FolderPlusWheelPalette.violet.opacity(0.35) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
        .accessibilityLabel(Text(item.title))
    }
}
