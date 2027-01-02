import SwiftUI
import AppKit
import WebKit

/// Scroll requests the outline sends to the rendered content. `token` makes
/// repeated clicks on the same heading re-trigger the scroll.
struct OutlineScrollTarget: Equatable {
    let id: String
    let token: Int
}

struct HTMLScrollRequest: Equatable {
    let index: Int
    let token: Int
}

// MARK: - Inline / JSON attributed styling

/// Attributed-string styling shared by Markdown blocks and the JSON pretty
/// view. MainActor-bound because `Theme` / `CircuitPalette` resolve dynamic
/// NSColors from the current appearance.
@MainActor
enum FilePreviewStyle {
    /// Inline Markdown (`**bold**`, `` `code` ``, links) via the system parser;
    /// code runs get the mono font + a subtle plate, links get the wt accent.
    static func inline(_ text: String) -> AttributedString {
        var attr: AttributedString
        if let parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            attr = parsed
        } else {
            attr = AttributedString(text)
        }
        let runs = attr.runs.map { (range: $0.range, intent: $0.inlinePresentationIntent, link: $0.link) }
        for run in runs {
            if let intent = run.intent, intent.contains(.code) {
                attr[run.range].font = Theme.mono(11.5)
                attr[run.range].backgroundColor = Color(nsColor: CircuitPalette.elev)
            }
            if run.link != nil {
                attr[run.range].foregroundColor = Color(nsColor: CircuitPalette.wt)
            }
        }
        return attr
    }

    /// Lightweight JSON token colouring: keys wt, strings mint, numbers amber,
    /// booleans violet, null muted — everything else keeps the default text
    /// colour.
    static func jsonAttributed(_ pretty: String) -> AttributedString {
        let pattern = #""(?:\\.|[^"\\])*"(\s*:)?|\b(?:true|false)\b|\bnull\b|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return AttributedString(pretty)
        }
        let ns = pretty as NSString
        let matches = regex.matches(in: pretty, range: NSRange(location: 0, length: ns.length))
        var out = AttributedString()
        var cursor = pretty.startIndex
        for match in matches {
            guard let range = Range(match.range, in: pretty) else { continue }
            if cursor < range.lowerBound {
                out += AttributedString(pretty[cursor..<range.lowerBound])
            }
            let token = String(pretty[range])
            // Group 1 is the optional `\s*:` suffix — present only on object
            // keys (the pattern has one capture group, so the range index is 1).
            let isKey = match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound
            var piece = AttributedString(token)
            if token.hasPrefix("\"") {
                piece.foregroundColor = Color(nsColor: isKey ? CircuitPalette.wt : CircuitPalette.mint)
            } else if token == "true" || token == "false" {
                piece.foregroundColor = Color(nsColor: CircuitPalette.violet)
            } else if token == "null" {
                piece.foregroundColor = Color(nsColor: CircuitPalette.muted)
            } else {
                piece.foregroundColor = Color(nsColor: CircuitPalette.amber)
            }
            out += piece
            cursor = range.upperBound
        }
        if cursor < pretty.endIndex {
            out += AttributedString(pretty[cursor...])
        }
        return out
    }
}

// MARK: - Plain text / source (editable)

/// A top-left anchored, scrollable NSTextView for source and plain-text files.
///
/// SwiftUI's bidirectional `ScrollView` centers content that is smaller than
/// its viewport, and `.textSelection(.enabled)` on `Text` paints an opaque
/// plate behind it — together they rendered `.txt` / source files as a small
/// floating card in the middle of the pane. A real NSScrollView + NSTextView
/// fills the pane, anchors text at the top-left (with horizontal scrolling for
/// long lines), and allows in-place editing of source files (⌘S saves).
struct SourceEditorView: NSViewRepresentable {
    let text: String
    let editable: Bool
    let onEdit: (String) -> Void
    let onSave: () -> Void

    private static let editorFont: NSFont =
        NSFont(name: "JetBrainsMono-Regular", size: 11.5)
        ?? .monospacedSystemFont(ofSize: 11.5, weight: .regular)

    func makeCoordinator() -> Coordinator {
        Coordinator(onEdit: onEdit, onSave: onSave)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(Theme.chromeBackground)

        let editor = SourceTextView()
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isSelectable = true
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.textContainerInset = NSSize(width: 14, height: 12)
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = true
        // No soft wrapping: long lines scroll horizontally, matching the
        // previous source view while keeping the caret and editing reliable.
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        editor.font = Self.editorFont
        editor.textColor = NSColor(Theme.chromeForeground)
        editor.backgroundColor = NSColor(Theme.chromeBackground)
        editor.insertionPointColor = CircuitPalette.wt
        editor.delegate = context.coordinator
        editor.onSaveShortcut = { context.coordinator.onSave?() }
        editor.string = text
        editor.isEditable = editable
        scroll.documentView = editor
        return scroll
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? SourceTextView else { return }
        context.coordinator.onEdit = onEdit
        context.coordinator.onSave = onSave
        let bg = NSColor(Theme.chromeBackground)
        let fg = NSColor(Theme.chromeForeground)
        // Only touch `string` when it really differs — assigning it mid-edit
        // would reset the caret and selection on every keystroke.
        if editor.string != text {
            editor.string = text
            editor.textStorage?.setAttributes(
                [.font: Self.editorFont, .foregroundColor: fg],
                range: NSRange(location: 0, length: (editor.string as NSString).length)
            )
        }
        if editor.isEditable != editable {
            editor.isEditable = editable
        }
        if scroll.backgroundColor != bg { scroll.backgroundColor = bg }
        if editor.backgroundColor != bg { editor.backgroundColor = bg }
        if editor.textColor != fg { editor.textColor = fg }
        editor.insertionPointColor = CircuitPalette.wt
        editor.selectedTextAttributes = [
            .backgroundColor: CircuitPalette.wt.withAlphaComponent(0.24)
        ]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onEdit: (String) -> Void
        var onSave: (() -> Void)?

        init(onEdit: @escaping (String) -> Void, onSave: @escaping () -> Void) {
            self.onEdit = onEdit
            self.onSave = onSave
            super.init()
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            onEdit(editor.string)
        }
    }
}

/// NSTextView subclass that handles ⌘S directly — NSResponder has no
/// `saveDocument:` implementation in this view hierarchy.
private final class SourceTextView: NSTextView {
    var onSaveShortcut: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command),
           !event.modifierFlags.contains(.shift),
           event.charactersIgnoringModifiers?.lowercased() == "s" {
            onSaveShortcut?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - JSON

struct JSONPrettyPreviewView: View {
    let pretty: String

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(FilePreviewStyle.jsonAttributed(pretty))
                .font(Theme.mono(11.5))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 36)
        }
    }
}

// MARK: - Image

struct ImagePreviewView: View {
    let image: NSImage?
    let caption: String

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 12) {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(
                                maxWidth: max(80, geo.size.width - 48),
                                maxHeight: max(80, geo.size.height - 84)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                                    .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                            )
                    }
                    Text(caption)
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.chromeMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .center)
                .padding(24)
            }
        }
    }
}

// MARK: - Markdown

private struct HeadingOffsetsKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct MarkdownPreviewView: View {
    let blocks: [MarkdownBlock]
    let scrollTarget: OutlineScrollTarget?
    let onActiveHeading: (String?) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(blocks) { block in
                        MarkdownBlockView(block: block)
                            .id("md-\(block.id)")
                            .background(alignment: .topLeading) {
                                if case .heading = block.kind {
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: HeadingOffsetsKey.self,
                                            value: ["md-\(block.id)": geo.frame(in: .named("mdPreview")).minY]
                                        )
                                    }
                                }
                            }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 40)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .coordinateSpace(name: "mdPreview")
            .onPreferenceChange(HeadingOffsetsKey.self) { offsets in
                guard !offsets.isEmpty else { return }
                let sorted = offsets.sorted { $0.value < $1.value }
                let active = sorted.last(where: { $0.value <= 36 })?.key ?? sorted.first?.key
                onActiveHeading(active)
            }
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(target.id, anchor: .top)
                }
            }
        }
    }
}

/// One Markdown block, shared by the file preview and the DSH transcript
/// sheet (read-only conversation rendering reuses the same block renderer).
struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block.kind {
        case .heading(let level, let text):
            heading(level: level, text: text)
        case .paragraph(let text):
            Text(FilePreviewStyle.inline(text))
                .font(Theme.display(13))
                .foregroundStyle(Theme.chromeForeground)
                .lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .codeBlock(_, let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .textSelection(.enabled)
                    .padding(10)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: CircuitPalette.elev))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(Theme.chromeHairline, lineWidth: 1)
            )
        case .bulletList(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    listRow(item: item, marker: item.done == nil ? "•" : nil)
                }
            }
        case .orderedList(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { pair in
                    listRow(item: pair.element, marker: "\(pair.offset + 1).")
                }
            }
        case .blockquote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .fill(Color(nsColor: CircuitPalette.wt))
                    .frame(width: 2)
                Text(FilePreviewStyle.inline(text))
                    .font(Theme.display(12.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .table(let headers, let rows):
            table(headers: headers, rows: rows)
        case .rule:
            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(height: 1)
                .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func heading(level: Int, text: String) -> some View {
        let size: CGFloat = level == 1 ? 19 : (level == 2 ? 15 : 13.5)
        let weight: Font.Weight = level <= 2 ? .bold : .semibold
        if level == 2 {
            VStack(alignment: .leading, spacing: 6) {
                Text(FilePreviewStyle.inline(text))
                    .font(Theme.display(size, weight: weight))
                    .foregroundStyle(Theme.chromeForeground)
                    .textSelection(.enabled)
                Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            }
            .padding(.top, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(FilePreviewStyle.inline(text))
                .font(Theme.display(level >= 4 ? 13 : size, weight: weight))
                .foregroundStyle(Theme.chromeForeground)
                .textSelection(.enabled)
                .padding(.top, level == 1 ? 2 : 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func listRow(item: MarkdownListItem, marker: String?) -> some View {
        HStack(alignment: .top, spacing: 7) {
            if let done = item.done {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 11.5))
                    .foregroundStyle(done ? Color(nsColor: CircuitPalette.mint) : Theme.chromeMuted)
                    .frame(width: 14, alignment: .leading)
                    .padding(.top, 2)
            } else if let marker {
                Text(marker)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(minWidth: marker == "•" ? 8 : 18, alignment: .leading)
                    .padding(.top, 1)
            }
            Text(FilePreviewStyle.inline(item.text))
                .font(Theme.display(13))
                .foregroundStyle(Theme.chromeForeground)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func table(headers: [String], rows: [[String]]) -> some View {
        let cols = max(headers.count, rows.map(\.count).max() ?? 0)
        return ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<cols, id: \.self) { c in
                        cell(c < headers.count ? headers[c] : "", header: true)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                    GridRow {
                        ForEach(0..<cols, id: \.self) { c in
                            cell(c < pair.element.count ? pair.element[c] : "", header: false)
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(Theme.chromeHairline, lineWidth: 1)
            )
        }
    }

    private func cell(_ text: String, header: Bool) -> some View {
        Text(FilePreviewStyle.inline(text))
            .font(Theme.display(11.5, weight: header ? .semibold : .regular))
            .foregroundStyle(header ? Theme.chromeMuted : Theme.chromeForeground)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(minWidth: 72, maxWidth: .infinity, alignment: .leading)
            .background(header ? Theme.chromeHover : Color.clear)
            .overlay(Rectangle().stroke(Theme.chromeHairline, lineWidth: 0.5))
    }
}

// MARK: - HTML (WKWebView)

struct HTMLPreviewView: NSViewRepresentable {
    let fileURL: URL
    let scrollRequest: HTMLScrollRequest?

    func makeCoordinator() -> Coordinator {
        Coordinator(fileURL: fileURL)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.underPageBackgroundColor = NSColor(Theme.chromeBackground)
        context.coordinator.load(fileURL, in: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.load(fileURL, in: webView)
        if let request = scrollRequest {
            context.coordinator.scroll(to: request, in: webView)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WKWebView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.bounds.width,
            height: proposal.height ?? nsView.bounds.height
        )
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let baseURL: URL
        private var loadedPath: String?
        private var lastScrollToken = -1
        private var pendingScrollIndex: Int?

        init(fileURL: URL) {
            self.baseURL = fileURL.deletingLastPathComponent()
            super.init()
        }

        func load(_ fileURL: URL, in webView: WKWebView) {
            let path = fileURL.standardizedFileURL.path
            guard loadedPath != path else { return }
            loadedPath = path
            if FileManager.default.fileExists(atPath: path) {
                webView.loadFileURL(fileURL, allowingReadAccessTo: baseURL)
            } else if let html = try? String(contentsOf: fileURL, encoding: .utf8) {
                webView.loadHTMLString(html, baseURL: baseURL)
            }
        }

        func scroll(to request: HTMLScrollRequest, in webView: WKWebView) {
            guard request.token != lastScrollToken else { return }
            lastScrollToken = request.token
            pendingScrollIndex = request.index
            if !webView.isLoading {
                applyPendingScroll(in: webView)
            }
        }

        private func applyPendingScroll(in webView: WKWebView) {
            guard let index = pendingScrollIndex else { return }
            pendingScrollIndex = nil
            let js = "const hs = document.querySelectorAll('h1,h2,h3'); if (hs[\(index)]) hs[\(index)].scrollIntoView({ behavior: 'smooth', block: 'start' });"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyPendingScroll(in: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if url.isFileURL {
                let basePath = baseURL.standardizedFileURL.path
                let path = url.standardizedFileURL.path
                decisionHandler(path == basePath || path.hasPrefix(basePath + "/") ? .allow : .cancel)
                return
            }
            if let scheme = url.scheme?.lowercased(), ["about", "data", "blob"].contains(scheme) {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

// MARK: - Outline

struct FileOutlineView: View {
    let items: [FilePreviewOutlineItem]
    let activeId: String?
    /// Dismisses the outline pane (temporary — switching files brings it back).
    var onClose: (() -> Void)?
    let onSelect: (FilePreviewOutlineItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(String(localized: "Outline", bundle: .ygbxResources))
                    .font(Theme.display(11.5, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer(minLength: 4)
                Text("\(items.count)")
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeMuted.opacity(0.75))
                if let onClose {
                    HoverableIconButton(
                        systemName: "xmark", fontSize: 9, size: 18,
                        help: String(localized: "Hide outline", bundle: .ygbxResources)
                    ) {
                        onClose()
                    }
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, onClose == nil ? 12 : 6)
            .frame(height: 34)
            Rectangle().fill(Theme.chromeSeparator).frame(height: 1)
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(items) { item in
                        let active = item.id == activeId
                        Button { onSelect(item) } label: {
                            Text(item.title)
                                .font(Theme.display(item.level >= 3 ? 11 : 11.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? Color(nsColor: CircuitPalette.wt) : Theme.chromeMuted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, indent(item.level))
                                .padding(.trailing, 8)
                                .padding(.vertical, 5)
                                .background(active ? Color(nsColor: CircuitPalette.wt).opacity(0.11) : Color.clear)
                                .overlay(alignment: .leading) {
                                    if active {
                                        RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                            .fill(Color(nsColor: CircuitPalette.wt))
                                            .frame(width: 2)
                                            .padding(.vertical, 6)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(item.title)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        }
    }

    private func indent(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 10
        case 2: return 19
        default: return 28
        }
    }
}
