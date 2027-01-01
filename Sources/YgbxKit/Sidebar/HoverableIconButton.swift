import SwiftUI

/// Square chrome button with a semantic hover-state background tint — the
/// single source for the top-strip / sidebar / tab-bar hover affordance
/// (28pt-ish square, radius 5). The generic form takes any label
/// (KeepAwakeButton's breathing dot); the `systemName` convenience covers
/// the common SF-symbol case and keeps its call sites tiny.
struct HoverableIconButton<Label: View>: View {
    let size: CGFloat
    let help: String
    let action: () -> Void
    /// Optional rotation in degrees applied to the label. Animated via
    /// `easeOut(0.15)` so toggle controls (sidebar disclosure chevron) get
    /// a smooth state transition; default 0 leaves static buttons (× / +)
    /// untouched.
    var rotation: Double = 0
    /// Accent for a button that is currently ON — the prototype's `.act.on` /
    /// `.task-act.on`: violet glyph over a violet-tinted plate at rest, with
    /// the normal hover treatment taking over while the pointer is on it.
    /// Nil (the default) keeps the usual muted-at-rest look.
    var activeTint: Color? = nil
    /// Whether an active tint also paints the 10% plate under the glyph. The
    /// pin's `.act.on` has a plate; the sort button's `.icon-btn.has-sort`
    /// only recolours the glyph, so it passes false.
    var activePlate: Bool = true
    /// False dims the glyph and makes it inert (no hover tint, no action) —
    /// for state-dependent controls like 展开全部 when nothing is folded.
    var isEnabled: Bool = true
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    init(
        size: CGFloat,
        help: String,
        action: @escaping () -> Void,
        rotation: Double = 0,
        activeTint: Color? = nil,
        activePlate: Bool = true,
        isEnabled: Bool = true,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.size = size
        self.help = help
        self.action = action
        self.rotation = rotation
        self.activeTint = activeTint
        self.activePlate = activePlate
        self.isEnabled = isEnabled
        self.label = label
    }

    var body: some View {
        Button(action: action) {
            label()
                .rotationEffect(.degrees(rotation))
                .animation(.easeOut(duration: 0.15), value: rotation)
                .foregroundStyle(isHovered ? Theme.chromeForeground : (activeTint ?? Theme.chromeMuted))
                .frame(width: size, height: size)
                .background(
                    isHovered
                        ? Theme.chromeHover
                        : (activeTint != nil && activePlate ? activeTint?.opacity(0.1) ?? .clear : .clear)
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.chromeButtonCornerRadius))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 && isEnabled }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(localizedHelp)
        .help(localizedHelp)
    }

    private var localizedHelp: String {
        String(
            localized: String.LocalizationValue(help),
            bundle: .ygbxResources
        )
    }
}

extension HoverableIconButton where Label == AnyView {
    /// SF-symbol form — parameter order matches the original memberwise
    /// init so every existing call site (trailing-closure action AND the
    /// explicit `action:rotation:` form) compiles unchanged.
    init(
        systemName: String,
        fontSize: CGFloat,
        size: CGFloat,
        help: String,
        action: @escaping () -> Void,
        rotation: Double = 0,
        activeTint: Color? = nil,
        activePlate: Bool = true,
        isEnabled: Bool = true
    ) {
        self.init(
            size: size,
            help: help,
            action: action,
            rotation: rotation,
            activeTint: activeTint,
            activePlate: activePlate,
            isEnabled: isEnabled
        ) {
            AnyView(
                Image(systemName: systemName)
                    .font(.system(size: fontSize, weight: .medium))
            )
        }
    }
}
