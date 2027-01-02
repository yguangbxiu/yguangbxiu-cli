import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared drag-reorder vocabulary
//
// One implementation behind every reorderable list in the app: the sidebar's
// folders / virtual groups / tasks, the settings lists, saved commands and
// the tab bar. Before this file each list rolled its own `.onDrag` +
// `.dropDestination`, which is why they drifted apart — the sidebar had no
// drag preview, no source dimming, no end-of-list drop target and no
// auto-scroll, while the settings lists had all of those.
//
// The contract:
//   • A drag carries a namespaced payload (`ygbx-reorder|<namespace>|<id>`),
//     so one list can never mistake another list's drag for its own.
//   • The in-flight drag is published by `ReorderDragSession`; targets read it
//     synchronously during hover to decide acceptance and the insertion edge.
//   • `ReorderDragSession` owns a watchdog timer that clears the drag when the
//     mouse is released without a drop (Esc / dropped outside any target), so
//     a cancelled drag can never leave a row dimmed or a target armed.
//   • Auto-scroll lives in the same timer: while the pointer sits near the
//     edge of the enclosing NSScrollView, the view scrolls so long lists can
//     reach the end of the list.

/// Placement of a dragged item relative to the row it was dropped on.
enum ReorderPlacement: Equatable, Sendable {
    case before
    case after
}

/// Axis of a reorder list: vertical lists insert above/below a row,
/// horizontal lists insert left/right of it.
enum ReorderAxis: Equatable, Sendable {
    case vertical
    case horizontal
}

/// Edge of a drop target a drag would land on.
enum ReorderDropEdge: Equatable, Sendable {
    case before
    case after

    var placement: ReorderPlacement {
        self == .before ? .before : .after
    }
}

/// What is being reordered right now.
struct ReorderDragSnapshot: Equatable, Sendable {
    let namespace: String
    let id: String
}

/// Wire format carried by the `NSItemProvider` of a reorder drag. Plain text
/// on purpose (same pasteboard type the old hand-rolled drags used) so a
/// reorder drag stays a text drag to the rest of the system, with a prefix
/// that marks it as ours.
enum ReorderDragPayload {
    static let prefix = "ygbx-reorder|"

    static func encode(namespace: String, id: String) -> String {
        "\(prefix)\(namespace)|\(id)"
    }

    static func decode(_ raw: String) -> ReorderDragSnapshot? {
        guard raw.hasPrefix(prefix) else { return nil }
        let rest = raw.dropFirst(prefix.count)
        guard let separator = rest.firstIndex(of: "|") else { return nil }
        let namespace = String(rest[..<separator])
        let id = String(rest[rest.index(after: separator)...])
        guard !namespace.isEmpty, !id.isEmpty else { return nil }
        return ReorderDragSnapshot(namespace: namespace, id: id)
    }
}

// MARK: - Session

/// Process-wide state of the one reorder drag that can be in flight at a
/// time (there is one mouse). `@Observable` so every source row dims and
/// every drop target lights up from the same source of truth.
@MainActor
@Observable
final class ReorderDragSession {
    static let shared = ReorderDragSession()

    private(set) var snapshot: ReorderDragSnapshot?

    /// Extra cleanup handed in by `begin` (e.g. the tab bar's own
    /// `tabDragEnded()` bookkeeping). Runs on every end — drop or cancel.
    @ObservationIgnored private var endHandlers: [() -> Void] = []
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var releasedAt: Date?
    @ObservationIgnored private weak var scrollAnchor: ReorderAutoScrollAnchorView?

    var isDragging: Bool { snapshot != nil }

    func isDragging(namespace: String, id: String) -> Bool {
        guard let snapshot else { return false }
        return snapshot.namespace == namespace && snapshot.id == id
    }

    func isDragging(namespace: String) -> Bool {
        snapshot?.namespace == namespace
    }

    func begin(namespace: String, id: String, onEnd: (() -> Void)? = nil) {
        // A new drag always starts clean: anything left from a previous drag
        // that never delivered a drop is retired first.
        if snapshot != nil || !endHandlers.isEmpty { finish() }
        snapshot = ReorderDragSnapshot(namespace: namespace, id: id)
        if let onEnd { endHandlers.append(onEnd) }
        releasedAt = nil
        startWatchdog()
    }

    /// Ends the drag and runs the end handlers. Idempotent.
    func end() {
        guard snapshot != nil || !endHandlers.isEmpty else { return }
        finish()
    }

    private func finish() {
        watchdog?.invalidate()
        watchdog = nil
        releasedAt = nil
        snapshot = nil
        let handlers = endHandlers
        endHandlers = []
        for handler in handlers { handler() }
    }

    // MARK: Watchdog + auto-scroll

    private func startWatchdog() {
        watchdog?.invalidate()
        // `.common` so the timer keeps ticking inside the drag tracking run
        // loop — a default-mode timer would never fire while the mouse is down.
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func tick() {
        guard snapshot != nil else {
            watchdog?.invalidate()
            watchdog = nil
            return
        }
        // The button is still down while the drag session is alive. Once it
        // comes up without a drop having ended the session, the drag was
        // cancelled (Esc / released outside any target): clear it after a
        // short grace so a drop that is still being delivered wins the race.
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        if pressed {
            releasedAt = nil
            autoScrollStep()
        } else if let releasedAt {
            if Date().timeIntervalSince(releasedAt) > 0.15 {
                finish()
            }
        } else {
            releasedAt = Date()
        }
    }

    func registerAutoScrollAnchor(_ view: ReorderAutoScrollAnchorView) {
        scrollAnchor = view
    }

    func unregisterAutoScrollAnchor(_ view: ReorderAutoScrollAnchorView) {
        if scrollAnchor === view { scrollAnchor = nil }
    }

    private func autoScrollStep() {
        guard let anchor = scrollAnchor,
              let scrollView = anchor.enclosingScrollView,
              let window = scrollView.window
        else { return }
        let clip = scrollView.contentView
        let visible = clip.bounds
        guard visible.height > 0 || visible.width > 0 else { return }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let inClip = clip.convert(inWindow, from: nil)
        let flipped = scrollView.documentView?.isFlipped ?? true
        let edge: CGFloat = 44
        let maxSpeed: CGFloat = 14

        func speed(_ distance: CGFloat) -> CGFloat {
            // 0 at the edge of the hot zone → maxSpeed at the very edge.
            let t = min(max(1 - distance / edge, 0), 1)
            return maxSpeed * t
        }

        var dx: CGFloat = 0
        var dy: CGFloat = 0

        let docSize = scrollView.documentView?.bounds.size ?? .zero
        if docSize.height > visible.height {
            let fromTop = flipped ? inClip.y - visible.minY : visible.maxY - inClip.y
            let fromBottom = visible.height - fromTop
            if fromTop >= 0, fromTop < edge {
                dy = flipped ? -speed(fromTop) : speed(fromTop)
            } else if fromBottom >= 0, fromBottom < edge {
                dy = flipped ? speed(fromBottom) : -speed(fromBottom)
            }
        }
        if docSize.width > visible.width {
            let fromLeft = inClip.x - visible.minX
            let fromRight = visible.width - fromLeft
            if fromLeft >= 0, fromLeft < edge {
                dx = -speed(fromLeft)
            } else if fromRight >= 0, fromRight < edge {
                dx = speed(fromRight)
            }
        }
        guard dx != 0 || dy != 0 else { return }
        let maxX = max(0, docSize.width - visible.width)
        let maxY = max(0, docSize.height - visible.height)
        var origin = visible.origin
        origin.x = min(max(0, origin.x + dx), maxX)
        origin.y = min(max(0, origin.y + dy), maxY)
        guard origin != visible.origin else { return }
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
    }
}

// MARK: - Drop state

/// Hover state of one drop target. Targets read it for their indicator; the
/// modifier updates it from the pointer's position inside the row.
@MainActor
@Observable
final class ReorderDropState {
    /// Edge the current drag would land on; nil while not targeted/acceptable.
    var edge: ReorderDropEdge?

    /// True while a non-reorder text drag (a tab) hovers a target that said
    /// it accepts foreign strings. Drives the "drop here does something"
    /// outline the sidebar folder rows already had.
    var isForeignTargeted = false

    /// Measured length of the target along its axis (set by the modifier).
    @ObservationIgnored var length: CGFloat = 0

    var isActive: Bool { edge != nil }

    func reset() {
        if edge != nil { edge = nil }
        if isForeignTargeted { isForeignTargeted = false }
    }
}

// MARK: - Drag source

extension View {
    /// Marks this view as a reorder drag source. The dragged item is published
    /// to `ReorderDragSession` so every target and source can react; `onEnd`
    /// runs when the drag finishes for any reason (drop or cancel).
    func reorderDragSource(
        namespace: String,
        id: String,
        onBegin: (() -> Void)? = nil,
        onEnd: (() -> Void)? = nil
    ) -> some View {
        onDrag {
            ReorderDragSession.shared.begin(namespace: namespace, id: id, onEnd: onEnd)
            onBegin?()
            return NSItemProvider(
                object: ReorderDragPayload.encode(namespace: namespace, id: id) as NSString
            )
        }
    }

    /// Variant for drags that must also carry another representation (e.g.
    /// tabs register a `ygbx-tab://` URL for the sidebar's folder drop zone
    /// alongside the plain-text payload). The session still owns the reorder
    /// state; the provider only needs to vend `plainText` for `.onDrop` to
    /// fire.
    func reorderDragSource(
        namespace: String,
        id: String,
        onBegin: (() -> Void)? = nil,
        onEnd: (() -> Void)? = nil,
        provider: @escaping () -> NSItemProvider
    ) -> some View {
        onDrag {
            ReorderDragSession.shared.begin(namespace: namespace, id: id, onEnd: onEnd)
            onBegin?()
            return provider()
        }
    }

    /// Same as `reorderDragSource(namespace:id:onBegin:onEnd:)` with a custom
    /// drag preview — a compact chip instead of the system's row snapshot.
    func reorderDragSource<Preview: View>(
        namespace: String,
        id: String,
        onBegin: (() -> Void)? = nil,
        onEnd: (() -> Void)? = nil,
        @ViewBuilder preview: @escaping () -> Preview
    ) -> some View {
        onDrag {
            ReorderDragSession.shared.begin(namespace: namespace, id: id, onEnd: onEnd)
            onBegin?()
            return NSItemProvider(
                object: ReorderDragPayload.encode(namespace: namespace, id: id) as NSString
            )
        } preview: {
            preview()
        }
    }

    /// Dims the source row while its item is being dragged.
    func reorderSourceDimming(namespace: String, id: String) -> some View {
        modifier(ReorderSourceDimmingModifier(namespace: namespace, id: id))
    }

    /// Catches drops on this view as a reorder target.
    ///
    /// - Parameters:
    ///   - accepts: whether the drag in flight may land here (same list,
    ///     cross-list assign, …). Decides both the cursor and the indicator.
    ///   - onDrop: performs the move for the dragged item at `edge`.
    ///   - acceptsForeignString / onForeignStringDrop: optional fallback for
    ///     plain-text drags that are not reorder payloads (e.g. tabs dropped
    ///     onto a sidebar folder).
    func reorderDropTarget(
        namespace: String,
        id: String,
        axis: ReorderAxis = .vertical,
        indicator: Bool = true,
        state externalState: ReorderDropState? = nil,
        accepts: @escaping @MainActor (ReorderDragSnapshot) -> Bool,
        onDrop: @escaping @MainActor (ReorderDragSnapshot, ReorderDropEdge) -> Bool,
        acceptsForeignString: (@MainActor () -> Bool)? = nil,
        onForeignStringDrop: (@MainActor ([String]) -> Bool)? = nil
    ) -> some View {
        modifier(ReorderDropTargetModifier(
            namespace: namespace,
            id: id,
            axis: axis,
            indicator: indicator,
            externalState: externalState,
            accepts: accepts,
            onDrop: onDrop,
            acceptsForeignString: acceptsForeignString,
            onForeignStringDrop: onForeignStringDrop
        ))
    }
}

private struct ReorderSourceDimmingModifier: ViewModifier {
    let namespace: String
    let id: String

    func body(content: Content) -> some View {
        let dimmed = ReorderDragSession.shared.isDragging(namespace: namespace, id: id)
        content
            .opacity(dimmed ? 0.38 : 1)
            .animation(.easeOut(duration: 0.12), value: dimmed)
    }
}

// MARK: - Drop target modifier

private struct ReorderDropTargetModifier: ViewModifier {
    let namespace: String
    let id: String
    let axis: ReorderAxis
    let indicator: Bool
    let externalState: ReorderDropState?
    let accepts: @MainActor (ReorderDragSnapshot) -> Bool
    let onDrop: @MainActor (ReorderDragSnapshot, ReorderDropEdge) -> Bool
    let acceptsForeignString: (@MainActor () -> Bool)?
    let onForeignStringDrop: (@MainActor ([String]) -> Bool)?

    @State private var ownedState = ReorderDropState()

    private var state: ReorderDropState { externalState ?? ownedState }

    func body(content: Content) -> some View {
        let state = state
        let delegate = ReorderDropDelegate(
            namespace: namespace,
            id: id,
            axis: axis,
            state: state,
            accepts: accepts,
            onDrop: onDrop,
            acceptsForeignString: acceptsForeignString,
            onForeignStringDrop: onForeignStringDrop
        )
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                axis == .vertical ? proxy.size.height : proxy.size.width
            } action: { length in
                state.length = length
            }
            .overlay(alignment: Self.alignment(for: state.edge, axis: axis)) {
                if indicator, let edge = state.edge {
                    ReorderInsertionLine(edge: edge, axis: axis)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.plainText], delegate: delegate)
    }

    static func alignment(for edge: ReorderDropEdge?, axis: ReorderAxis) -> Alignment {
        switch (axis, edge) {
        case (.vertical, .before?): return .top
        case (.vertical, .after?): return .bottom
        case (.horizontal, .before?): return .leading
        case (.horizontal, .after?): return .trailing
        case (_, nil): return .center
        }
    }
}

/// Carries a main-actor closure across `NSItemProvider`'s non-isolated
/// completion callback; the boxed value is only ever invoked on the main actor.
private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

@MainActor
private final class ReorderDropDelegate: DropDelegate {
    let namespace: String
    let id: String
    let axis: ReorderAxis
    let state: ReorderDropState
    let accepts: (ReorderDragSnapshot) -> Bool
    let onDrop: (ReorderDragSnapshot, ReorderDropEdge) -> Bool
    let acceptsForeignString: (() -> Bool)?
    let onForeignStringDrop: (([String]) -> Bool)?

    init(
        namespace: String,
        id: String,
        axis: ReorderAxis,
        state: ReorderDropState,
        accepts: @escaping (ReorderDragSnapshot) -> Bool,
        onDrop: @escaping (ReorderDragSnapshot, ReorderDropEdge) -> Bool,
        acceptsForeignString: (() -> Bool)?,
        onForeignStringDrop: (([String]) -> Bool)?
    ) {
        self.namespace = namespace
        self.id = id
        self.axis = axis
        self.state = state
        self.accepts = accepts
        self.onDrop = onDrop
        self.acceptsForeignString = acceptsForeignString
        self.onForeignStringDrop = onForeignStringDrop
    }

    private var activeSnapshot: ReorderDragSnapshot? {
        guard let snapshot = ReorderDragSession.shared.snapshot, accepts(snapshot) else { return nil }
        return snapshot
    }

    private func edge(for info: DropInfo) -> ReorderDropEdge {
        let length = state.length
        let coordinate = axis == .vertical ? info.location.y : info.location.x
        guard length > 0 else { return .after }
        return coordinate < length / 2 ? .before : .after
    }

    private func updateHover(_ info: DropInfo) {
        if activeSnapshot != nil {
            let next = edge(for: info)
            if state.edge != next { state.edge = next }
            if state.isForeignTargeted { state.isForeignTargeted = false }
        } else if acceptsForeignString?() == true {
            if state.edge != nil { state.edge = nil }
            if !state.isForeignTargeted { state.isForeignTargeted = true }
        } else if state.edge != nil || state.isForeignTargeted {
            state.reset()
        }
    }

    func validateDrop(info: DropInfo) -> Bool {
        if activeSnapshot != nil { return true }
        if acceptsForeignString?() == true {
            return info.hasItemsConforming(to: [.plainText])
        }
        return false
    }

    func dropEntered(info: DropInfo) {
        updateHover(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateHover(info)
        if activeSnapshot != nil || acceptsForeignString?() == true {
            return DropProposal(operation: .move)
        }
        return nil
    }

    func dropExited(info: DropInfo) {
        state.reset()
    }

    func performDrop(info: DropInfo) -> Bool {
        let landing = edge(for: info)
        state.reset()
        if let snapshot = activeSnapshot {
            let handled = onDrop(snapshot, landing)
            ReorderDragSession.shared.end()
            return handled
        }
        if let onForeignStringDrop {
            guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
            // The completion runs on an arbitrary queue; the handler is
            // main-actor state, so box it and hop back before calling.
            let box = UncheckedSendableBox(value: onForeignStringDrop)
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let string = object as? String else { return }
                Task { @MainActor in
                    _ = box.value([string])
                }
            }
            return true
        }
        return false
    }
}

// MARK: - Shared visuals

/// The insertion line every reorder target draws on its landing edge. 3pt in
/// the selection accent with a rounded cap — deliberately louder than the old
/// 2pt 55%-ink hairline so "where will this land" reads at a glance.
struct ReorderInsertionLine: View {
    let edge: ReorderDropEdge
    let axis: ReorderAxis

    var body: some View {
        let color = Theme.semanticAccent
        if axis == .vertical {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(color)
                .frame(height: 3)
                .padding(.horizontal, 4)
                .offset(y: edge == .before ? -1.5 : 1.5)
                .shadow(color: color.opacity(0.45), radius: 2)
        } else {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(color)
                .frame(width: 3, height: 22)
                .offset(x: edge == .before ? -1.5 : 1.5)
                .shadow(color: color.opacity(0.45), radius: 2)
        }
    }
}

/// `≡` drag handle for lists that drag from a dedicated grip (Settings,
/// saved commands). Same look the settings lists already used, now wired
/// through the shared session.
struct ReorderDragHandle: View {
    let namespace: String
    let id: String
    var onBeginDrag: (() -> Void)? = nil

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.chromeMuted.opacity(0.7))
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .hoverCursor(.openHand)
            .help(String(localized: "Drag to reorder", bundle: .ygbxResources))
            .reorderDragSource(namespace: namespace, id: id, onBegin: onBeginDrag)
    }
}

/// Non-interactive `≡` hint shown on hover inside rows that are draggable as
/// a whole (sidebar folders, tasks, virtual groups). It reserves its width so
/// revealing it never shifts the row.
struct ReorderGrip: View {
    let visible: Bool

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.chromeMuted.opacity(0.7))
            .frame(width: 16, height: 20)
            .opacity(visible ? 1 : 0)
            .hoverCursor(.openHand)
            .help(String(localized: "Drag to reorder", bundle: .ygbxResources))
            .accessibilityHidden(true)
    }
}

/// Compact chip shown under the cursor while a row is dragged. Replaces the
/// system's full-row snapshot, which for a 46pt folder head with badges read
/// as a smeared copy of the list rather than "this is the thing you picked up".
struct ReorderDragPreview: View {
    let title: String
    var systemName: String = "line.3.horizontal"

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted)
            Text(title)
                .font(Theme.sidebarDisplay(12, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 220, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.chromeBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }
}

/// Trailing "drop past the last row to send the item to the end" catcher.
/// Without it the bottom-most slot is only reachable by hitting the last row
/// itself — which on the sidebar means hitting a folder head while the area
/// below it is filled with that folder's tasks.
struct ReorderEndDropZone: View {
    let namespace: String
    var axis: ReorderAxis = .vertical
    var thickness: CGFloat = 14
    let accepts: @MainActor (ReorderDragSnapshot) -> Bool
    let onDrop: @MainActor (ReorderDragSnapshot) -> Bool

    @State private var state = ReorderDropState()

    var body: some View {
        Color.clear
            .frame(
                width: axis == .horizontal ? thickness : nil,
                height: axis == .vertical ? thickness : nil
            )
            .frame(maxWidth: axis == .vertical ? .infinity : nil, maxHeight: axis == .horizontal ? .infinity : nil)
            .contentShape(Rectangle())
            .overlay(alignment: axis == .vertical ? .top : .leading) {
                if state.isActive {
                    ReorderInsertionLine(edge: axis == .vertical ? .after : .after, axis: axis)
                        .allowsHitTesting(false)
                }
            }
            .reorderDropTarget(
                namespace: namespace,
                id: "",
                axis: axis,
                indicator: false,
                state: state,
                accepts: { snapshot in accepts(snapshot) },
                onDrop: { snapshot, _ in onDrop(snapshot) }
            )
    }
}

// MARK: - Auto-scroll anchor

/// Invisible anchor placed inside a ScrollView's content. `ReorderDragSession`
/// walks up to its enclosing `NSScrollView` while a drag is in flight and
/// scrolls when the pointer nears the viewport edge.
final class ReorderAutoScrollAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ReorderDragSession.shared.registerAutoScrollAnchor(self)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        ReorderDragSession.shared.registerAutoScrollAnchor(self)
    }

    override func removeFromSuperview() {
        ReorderDragSession.shared.unregisterAutoScrollAnchor(self)
        super.removeFromSuperview()
    }
}

struct ReorderAutoScrollAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> ReorderAutoScrollAnchorView {
        ReorderAutoScrollAnchorView()
    }

    func updateNSView(_ nsView: ReorderAutoScrollAnchorView, context: Context) {}
}

extension View {
    /// Registers the enclosing ScrollView with the reorder session for
    /// auto-scrolling. Attach to content *inside* the ScrollView.
    func reorderAutoScroll() -> some View {
        background(ReorderAutoScrollAnchor())
    }
}
