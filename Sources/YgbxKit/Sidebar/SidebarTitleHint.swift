import AppKit
import SwiftUI

/// The sidebar's answer to a truncated title.
///
/// A task row is one 27–40pt line inside a fixed-width column, so a long name
/// ends in `…` and the row keeps only its beginning. `.help` cannot carry the
/// full name here: the row is covered end to end by `RightClickCatcher`'s
/// AppKit view and its time column re-renders on a timer, and between the two
/// the system tooltip never appears at all. So the full title is drawn by us:
/// one hover card per *window* (not per row), positioned from the row's rect.
///
/// Three deliberate choices:
///
///  • **Only when the title is really clipped.** `SidebarTitleWidthProbe`
///    compares the text's ideal width with the width the row allocated it;
///    an untruncated row stays quiet.
///  • **One shared presenter.** Rows come and go inside a `LazyVStack`; a
///    per-row timer would leak into rows scrolled away and could stack cards.
///  • **Window-level layer.** The card lives above the whole content view, so
///    the sidebar's `ScrollView` can never clip it and it may overlap the
///    terminal instead of being squeezed into a 22pt column.
@MainActor
@Observable
final class SidebarTitleHint {
    static let shared = SidebarTitleHint()

    /// Prototype feel: long enough that sweeping the pointer across the list
    /// does not flash a card on every row, short enough to feel immediate.
    static let revealDelay = Duration.milliseconds(180)

    private(set) var content: SidebarTitleHintContent?
    /// The row's rect in `SidebarTitleHintSpace`, i.e. window content space.
    private(set) var anchor: CGRect = .zero

    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var pendingContent: SidebarTitleHintContent?
    @ObservationIgnored private var pendingAnchor: CGRect = .zero

    private init() {}

    func isShowing(owner: UUID) -> Bool { content?.owner == owner }

    /// A row was hovered: reveal its card after the delay. Hovering the same
    /// row again only moves the anchor — re-arming the timer on every body
    /// re-evaluation is exactly how the system tooltip got starved here.
    func schedule(_ content: SidebarTitleHintContent, anchor: CGRect) {
        guard anchor != .zero else { return }

        if self.content == content {
            if self.anchor != anchor { self.anchor = anchor }
            return
        }
        if pending != nil, pendingContent == content, pendingAnchor == anchor { return }

        pending?.cancel()
        pendingContent = content
        pendingAnchor = anchor
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.revealDelay)
            guard let self, !Task.isCancelled else { return }
            // Read the pending anchor, not the captured one: a scroll during
            // the delay has already moved this row.
            let anchor = self.pendingAnchor
            self.pending = nil
            self.pendingContent = nil
            self.pendingAnchor = .zero
            self.content = content
            self.anchor = anchor
        }
    }

    /// The row moved (scroll, resize, fold) while its card is up.
    func follow(owner: UUID, anchor: CGRect) {
        guard anchor != .zero else { return }
        if content?.owner == owner {
            if self.anchor != anchor { self.anchor = anchor }
        } else if pendingContent?.owner == owner {
            pendingAnchor = anchor
        }
    }

    /// The pointer left one row. Scoped by owner so row A's exit cannot take
    /// down the card row B just armed.
    func hide(owner: UUID) {
        if content?.owner == owner { content = nil }
        if pendingContent?.owner == owner {
            pending?.cancel()
            pending = nil
            pendingContent = nil
            pendingAnchor = .zero
        }
    }

    /// Leaving the app, a resize that moves the sidebar, entering 批量模式.
    func hideAll() {
        pending?.cancel()
        pending = nil
        pendingContent = nil
        pendingAnchor = .zero
        if content != nil { content = nil }
    }
}

/// What the card says, and which row said it.
struct SidebarTitleHintContent: Equatable {
    let owner: UUID
    let title: String
    /// `文件夹 · agent · 状态` — the context that tells two similarly named
    /// tasks apart without opening either.
    let meta: String
}

// MARK: - Geometry

/// Named coordinate space shared by every sidebar row and the window-level
/// card layer. Declared in `ContentView`; read by `TaskRowView` and
/// `SidebarConversationRow`.
enum SidebarTitleHintSpace {
    static let name = "ygbx.sidebar.title-hint"
}

/// Pure placement maths, kept out of the view so the edge cases (a row near
/// the bottom, a window narrower than the card) are testable without a window.
enum SidebarTitleHintLayout {
    /// Space between the row and the card.
    static let gap: CGFloat = 6
    /// Minimum distance to the window's content edge.
    static let margin: CGFloat = 8
    static let maxWidth: CGFloat = 340
    /// Used for the first layout pass, before the card has measured itself.
    static let estimatedHeight: CGFloat = 82

    static func cardWidth(containerWidth: CGFloat) -> CGFloat {
        let available = containerWidth - margin * 2
        guard available > 0 else { return maxWidth }
        return min(maxWidth, available)
    }

    /// Below the row by default; above it when the card would leave the
    /// window; clamped on both axes so it never sits off-screen.
    static func origin(anchor: CGRect, cardHeight: CGFloat, container: CGRect) -> CGPoint {
        let width = cardWidth(containerWidth: container.width)
        let minX = container.minX + margin
        let maxX = max(container.maxX - margin - width, minX)
        let minY = container.minY + margin
        let maxY = max(container.maxY - margin - cardHeight, minY)

        var y = anchor.maxY + gap
        if y > maxY {
            let above = anchor.minY - gap - cardHeight
            if above >= minY { y = above }
        }
        y = min(max(y, minY), maxY)

        let x = min(max(anchor.minX, minX), maxX)
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Measurement

/// Natural vs allocated width of one title string.
struct SidebarTitleWidths: Equatable {
    var natural: CGFloat = 0
    var available: CGFloat = 0

    /// Half a point of slack: sub-pixel rounding must not claim a title is
    /// clipped when every glyph fits.
    var isTruncated: Bool { available > 0 && natural > available + 0.5 }
}

struct SidebarTitleWidthPreference: PreferenceKey {
    static let defaultValue = SidebarTitleWidths()
    static func reduce(value: inout SidebarTitleWidths, nextValue: () -> SidebarTitleWidths) {
        let next = nextValue()
        if next.available > 0 { value = next }
    }
}

struct SidebarTitleAnchorPreference: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Two measurements in one pass: the title rendered at its ideal width (the
/// distance it *wants*) and the width its `Text` was actually given (the
/// distance it has). Drop it in as a `Text`'s background and the clipped case
/// falls out of the comparison — no font metrics, so the sidebar's custom
/// face, weight changes and user font scale all agree with what is on screen.
struct SidebarTitleWidthProbe: View {
    let title: String
    let font: Font

    var body: some View {
        GeometryReader { allocated in
            Text(verbatim: title)
                .font(font)
                .lineLimit(1)
                .fixedSize()
                .hidden()
                .background {
                    GeometryReader { ideal in
                        Color.clear.preference(
                            key: SidebarTitleWidthPreference.self,
                            value: SidebarTitleWidths(
                                natural: ideal.size.width,
                                available: allocated.size.width
                            )
                        )
                    }
                }
                .accessibilityHidden(true)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Layer

private struct SidebarTitleHintCardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// One instance, mounted above the whole window content. Inert: it never
/// swallows a click or a hover, so the row underneath keeps its own events.
struct SidebarTitleHintLayer: View {
    @State private var hint = SidebarTitleHint.shared
    /// The card reports its own height so the "flip above the row" decision
    /// uses real numbers instead of a guess. Starts at the estimate and
    /// settles on the first layout pass, which the fade-in hides.
    @State private var cardHeight = SidebarTitleHintLayout.estimatedHeight

    var body: some View {
        GeometryReader { geo in
            let container = CGRect(origin: .zero, size: geo.size)
            if let content = hint.content, !SidebarKeyHints.shared.isShowing {
                let width = SidebarTitleHintLayout.cardWidth(containerWidth: geo.size.width)
                let origin = SidebarTitleHintLayout.origin(
                    anchor: hint.anchor,
                    cardHeight: cardHeight,
                    container: container
                )

                SidebarTitleHintCard(content: content)
                    .frame(width: width)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: SidebarTitleHintCardHeightKey.self,
                                value: proxy.size.height
                            )
                        }
                    }
                    .offset(x: origin.x, y: origin.y)
                    .onPreferenceChange(SidebarTitleHintCardHeightKey.self) { height in
                        guard height > 0, abs(height - cardHeight) > 0.5 else { return }
                        cardHeight = height
                    }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hint.content)
        .allowsHitTesting(false)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            hint.hideAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hint.hideAll()
        }
    }
}

/// The card: the whole title, wrapped, over one quiet context line.
struct SidebarTitleHintCard: View {
    let content: SidebarTitleHintContent

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: content.title)
                .font(Theme.sidebarDisplay(13))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(4)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if !content.meta.isEmpty {
                Text(verbatim: content.meta)
                    .font(Theme.sidebarMono(10.5))
                    .foregroundStyle(Theme.chromeQuiet)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // Material first, then the theme's own surface: the chrome colour
            // can be translucent when the window is glass, and a floating card
            // that lets the terminal read through it cannot be read at all.
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.lg)
                    .fill(.regularMaterial)
                RoundedRectangle(cornerRadius: Theme.Radius.lg)
                    .fill(Theme.chromeBackground.opacity(0.92))
                RoundedRectangle(cornerRadius: Theme.Radius.lg)
                    .strokeBorder(Theme.chromeHairline.opacity(0.9), lineWidth: 1)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        }
        .accessibilityElement(children: .combine)
    }
}
