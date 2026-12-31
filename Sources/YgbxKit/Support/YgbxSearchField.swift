import AppKit
import SwiftUI

/// Shared single-line search input for every sidebar / Files / Git search box.
///
/// Backed by `NSTextField` instead of a SwiftUI `TextField` on purpose: SwiftUI's
/// `.onKeyPress(.return)` sees the raw key event while an input method is still
/// composing (Chinese pinyin candidate selection), so pressing Return to commit
/// a candidate used to submit the query and collapse the branch panel. The
/// AppKit field editor only sends `insertNewline:` after the composition is
/// committed, and the delegate below double-checks `hasMarkedText()` so a
/// marked composition never triggers submit / escape / list navigation.
///
/// Call sites keep their own chrome around the field (magnifier icon, clear
/// button, scope chip) and only hand over text, focus and key actions.
struct YgbxSearchField: NSViewRepresentable {
    var placeholder: String
    @Binding var text: String
    var font: NSFont = .systemFont(ofSize: 12.5)
    var textColor: NSColor = .labelColor
    var placeholderColor: NSColor? = nil
    /// Two-way focus state. When set to true the field claims first responder;
    /// editing begin/end mirrors back so callers can update their focus ring.
    var isFocused: Binding<Bool>? = nil
    /// Fired on Return only after any IME composition is committed.
    var onSubmit: (() -> Void)? = nil
    /// Fired on Escape (cancelOperation) while no composition is active.
    var onEscape: (() -> Void)? = nil
    /// Arrow keys are forwarded only when provided; otherwise the field editor
    /// keeps its normal caret motion.
    var onMoveUp: (() -> Void)? = nil
    var onMoveDown: (() -> Void)? = nil

    static func displayFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let name: String
        switch weight {
        case .semibold, .bold, .heavy, .black: name = "Onest-SemiBold"
        case .medium: name = "Onest-Medium"
        default: name = "Onest-Regular"
        }
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    static func monoFont(_ size: CGFloat) -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self, text: $text)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = YgbxSearchTextField(string: text)
        field.translatesAutoresizingMaskIntoConstraints = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.font = font
        field.textColor = textColor
        field.placeholderString = placeholder
        applyPlaceholder(to: field)
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.onWindowChange = { [weak coordinator = context.coordinator] in
            coordinator?.windowDidAttach()
        }
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.text = $text
        coordinator.field = field
        if field.font != font { field.font = font }
        if field.textColor != textColor { field.textColor = textColor }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
            applyPlaceholder(to: field)
        }
        // Never overwrite the field editor while an IME composition is marked:
        // writing stringValue mid-composition cancels the candidate window.
        let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if !composing && field.stringValue != text {
            field.stringValue = text
        }
        if let isFocused {
            coordinator.syncFocus(isFocused.wrappedValue)
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: NSTextField,
        context: Context
    ) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        return CGSize(
            width: proposal.width ?? intrinsic.width,
            height: proposal.height ?? min(intrinsic.height, 22)
        )
    }

    private func applyPlaceholder(to field: NSTextField) {
        guard let placeholderColor, let cell = field.cell as? NSTextFieldCell else { return }
        cell.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: placeholderColor, .font: font]
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: YgbxSearchField
        var text: Binding<String>
        weak var field: NSTextField?
        private var applyingFocus = false

        init(parent: YgbxSearchField, text: Binding<String>) {
            self.parent = parent
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if text.wrappedValue != field.stringValue {
                text.wrappedValue = field.stringValue
            }
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard !applyingFocus else { return }
            if parent.isFocused?.wrappedValue != true {
                parent.isFocused?.wrappedValue = true
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard !applyingFocus else { return }
            if parent.isFocused?.wrappedValue == true {
                parent.isFocused?.wrappedValue = false
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy selector: Selector
        ) -> Bool {
            // Return / Escape / arrows during candidate selection belong to the
            // input method — never to us.
            if textView.hasMarkedText() { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit?()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape?()
                return true
            case #selector(NSResponder.moveUp(_:)):
                if let move = parent.onMoveUp {
                    move()
                    return true
                }
                return false
            case #selector(NSResponder.moveDown(_:)):
                if let move = parent.onMoveDown {
                    move()
                    return true
                }
                return false
            default:
                return false
            }
        }

        func windowDidAttach() {
            guard parent.isFocused?.wrappedValue == true else { return }
            syncFocus(true)
        }

        func syncFocus(_ want: Bool) {
            guard let field else { return }
            if want {
                guard field.currentEditor() == nil, field.window != nil else { return }
                Task { @MainActor [weak self] in
                    guard let self, let field = self.field,
                          self.parent.isFocused?.wrappedValue == true,
                          let window = field.window,
                          field.currentEditor() == nil
                    else { return }
                    self.applyingFocus = true
                    window.makeFirstResponder(field)
                    self.applyingFocus = false
                }
            } else {
                guard field.currentEditor() != nil else { return }
                Task { @MainActor [weak self] in
                    guard let self, let field = self.field,
                          self.parent.isFocused?.wrappedValue == false,
                          field.currentEditor() != nil,
                          let window = field.window
                    else { return }
                    self.applyingFocus = true
                    window.makeFirstResponder(nil)
                    self.applyingFocus = false
                }
            }
        }
    }
}

/// NSTextField subclass that reports window attachment so a pending
/// `isFocused = true` request landing before the view joins the window is
/// retried once the field actually has a window to claim first responder in.
final class YgbxSearchTextField: NSTextField {
    var onWindowChange: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}
