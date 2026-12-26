import SwiftUI
import AppKit
import ImageIO

/// Preview category for the files panel. The prototype routes by extension
/// into four presentations (plus JSON, which is a renderable format with a
/// source/pretty toggle):
///
/// - `image`    → NSImage straight from disk
/// - `markdown` → lightweight block renderer + heading outline
/// - `html`     → WKWebView file preview (local resources allowed, external
///                navigation cancelled) + heading outline
/// - `json`     → 2-space pretty print with token colouring
/// - `text`     → monospaced raw text (no syntax highlighting)
enum FilePreviewKind: String, Sendable {
    case image, markdown, html, json, text

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "ico", "bmp", "tiff",
    ]

    static func kind(for url: URL) -> FilePreviewKind {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        switch ext {
        case "md", "markdown", "mdx": return .markdown
        case "html", "htm": return .html
        case "json", "jsonc": return .json
        default: return .text
        }
    }

    /// Formats that offer the prototype's `Source | Pretty` switch.
    var isRenderable: Bool {
        self == .markdown || self == .html || self == .json
    }

    var tagLabel: String {
        switch self {
        case .image: return "IMAGE"
        case .markdown: return "MARKDOWN"
        case .html: return "HTML"
        case .json: return "JSON"
        case .text: return "TEXT"
        }
    }
}

enum FilePreviewMode: Equatable, Sendable {
    case pretty, source
}

struct FilePreviewOutlineItem: Identifiable, Equatable, Sendable {
    /// Markdown: `md-<blockId>`; HTML: `html-<headingIndex>`.
    let id: String
    let level: Int
    let title: String
}

struct MarkdownListItem: Identifiable, Equatable, Sendable {
    let id: Int
    let text: String
    /// nil = plain bullet/ordered item; true/false = task-list checkbox.
    let done: Bool?
}

struct MarkdownBlock: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(text: String)
        case codeBlock(language: String?, code: String)
        case bulletList([MarkdownListItem])
        case orderedList([MarkdownListItem])
        case blockquote(text: String)
        case table(headers: [String], rows: [[String]])
        case rule
    }

    let id: Int
    let kind: Kind
}

/// Pure parsing/formatting helpers behind the preview — nonisolated so the
/// Markdown parser, JSON pretty printer and HTML outline extractor unit-test
/// without a view or the main actor.
enum FilePreviewFormatter {
    // MARK: Markdown

    static func parseMarkdown(_ source: String) -> (blocks: [MarkdownBlock], outline: [FilePreviewOutlineItem]) {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var outline: [FilePreviewOutlineItem] = []
        var nextId = 0
        func add(_ kind: MarkdownBlock.Kind) -> Int {
            let id = nextId
            nextId += 1
            blocks.append(MarkdownBlock(id: id, kind: kind))
            return id
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                _ = add(.codeBlock(language: lang.isEmpty ? nil : lang, code: code.joined(separator: "\n")))
                continue
            }

            if let heading = headingLine(trimmed) {
                let id = add(.heading(level: heading.level, text: heading.text))
                if heading.level <= 3 {
                    outline.append(FilePreviewOutlineItem(
                        id: "md-\(id)",
                        level: heading.level,
                        title: inlinePlainText(heading.text)
                    ))
                }
                i += 1
                continue
            }

            if isRule(trimmed) {
                _ = add(.rule)
                i += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                var buf: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var s = String(t.dropFirst())
                    if s.hasPrefix(" ") { s.removeFirst() }
                    buf.append(s)
                    i += 1
                }
                _ = add(.blockquote(text: buf.joined(separator: "\n")))
                continue
            }

            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let headers = tableCells(line)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty, t.contains("|") else { break }
                    rows.append(tableCells(lines[i]))
                    i += 1
                }
                _ = add(.table(headers: headers, rows: rows))
                continue
            }

            if let firstItem = bulletItemText(trimmed) {
                var items: [MarkdownListItem] = []
                var itemId = 0
                var text = firstItem
                while true {
                    var body = text
                    var done: Bool? = nil
                    if body.hasPrefix("[ ] ") {
                        done = false
                        body = String(body.dropFirst(4))
                    } else if body.lowercased().hasPrefix("[x] ") {
                        done = true
                        body = String(body.dropFirst(4))
                    }
                    items.append(MarkdownListItem(id: itemId, text: body, done: done))
                    itemId += 1
                    i += 1
                    guard i < lines.count,
                          let next = bulletItemText(lines[i].trimmingCharacters(in: .whitespaces))
                    else { break }
                    text = next
                }
                _ = add(.bulletList(items))
                continue
            }

            if orderedItemText(trimmed) != nil {
                var items: [MarkdownListItem] = []
                var itemId = 0
                while i < lines.count,
                      let text = orderedItemText(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(MarkdownListItem(id: itemId, text: text, done: nil))
                    itemId += 1
                    i += 1
                }
                _ = add(.orderedList(items))
                continue
            }

            var buf: [String] = [trimmed]
            i += 1
            while i < lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("```") || headingLine(t) != nil || isRule(t)
                    || t.hasPrefix(">") || bulletItemText(t) != nil || orderedItemText(t) != nil
                    || (t.contains("|") && i + 1 < lines.count && isTableSeparator(lines[i + 1])) {
                    break
                }
                buf.append(t)
                i += 1
            }
            _ = add(.paragraph(text: buf.joined(separator: "\n")))
        }
        return (blocks, outline)
    }

    private static func headingLine(_ trimmed: String) -> (level: Int, text: String)? {
        var count = 0
        for ch in trimmed {
            if ch == "#" { count += 1 } else { break }
        }
        guard (1...6).contains(count) else { return nil }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: count)
        guard idx < trimmed.endIndex, trimmed[idx] == " " || trimmed[idx] == "\t" else { return nil }
        var text = String(trimmed[idx...]).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (count, text)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let chars = trimmed.filter { $0 != " " }
        guard chars.count >= 3, let first = chars.first, first == "-" || first == "*" else { return false }
        return chars.allSatisfy { $0 == first }
    }

    private static func bulletItemText(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "+ "] where trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(2))
        }
        return nil
    }

    private static func orderedItemText(_ trimmed: String) -> String? {
        var i = trimmed.startIndex
        var digits = 0
        while i < trimmed.endIndex, trimmed[i].isNumber {
            digits += 1
            i = trimmed.index(after: i)
        }
        guard digits > 0, i < trimmed.endIndex, trimmed[i] == "." else { return nil }
        let afterDot = trimmed.index(after: i)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " else { return nil }
        let start = trimmed.index(after: afterDot)
        return start <= trimmed.endIndex ? String(trimmed[start...]) : ""
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), !t.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return t.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func tableCells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Heading plain text for the outline: strips links/images/code/emphasis.
    static func inlinePlainText(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"!\[([^\]]*)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "`", with: "")
        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "__", with: "")
        s = s.replacingOccurrences(of: "~~", with: "")
        s = s.replacingOccurrences(of: "*", with: "")
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: JSON

    /// 2-space pretty print; nil when the source is not valid JSON (the view
    /// then falls back to the raw source text).
    static func prettyJSON(_ source: String) -> String? {
        guard let data = source.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: pretty, encoding: .utf8)
        else { return nil }
        return text
    }

    // MARK: HTML outline

    /// Extracts `h1`–`h3` titles from raw HTML. The returned ids encode the
    /// heading's ordinal among all h1–h3 nodes (`html-<index>`), matching the
    /// `querySelectorAll('h1,h2,h3')[index]` lookup the WKWebView scroll
    /// bridge uses.
    static func outlineFromHTML(_ source: String) -> [FilePreviewOutlineItem] {
        let pattern = #"(?is)<h([1-3])(?:\s[^>]*)?>(.*?)</h\1>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = source as NSString
        var items: [FilePreviewOutlineItem] = []
        for (index, match) in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)).enumerated() {
            guard match.numberOfRanges >= 3 else { continue }
            let level = Int(ns.substring(with: match.range(at: 1))) ?? 1
            let title = stripHTML(ns.substring(with: match.range(at: 2)))
            guard !title.isEmpty else { continue }
            items.append(FilePreviewOutlineItem(id: "html-\(index)", level: level, title: title))
        }
        return items
    }

    static func stripHTML(_ html: String) -> String {
        var s = html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
            ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "),
        ]
        for (key, value) in entities {
            s = s.replacingOccurrences(of: key, with: value)
        }
        return s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

// MARK: - Off-main loader

struct FilePreviewLoadResult: Sendable {
    let kind: FilePreviewKind
    let rawText: String
    let truncated: Bool
    /// False when the bytes were only decodable through the Latin-1 fallback —
    /// saving a UTF-8 draft over such a file would silently re-encode it, so
    /// editing stays disabled.
    let isUTF8: Bool
    let blocks: [MarkdownBlock]
    let outline: [FilePreviewOutlineItem]
    let jsonPretty: String?
    let imageData: Data?
    let imageInfo: String?
    let errorMessage: String?
}

enum FilePreviewLoader {
    /// 512 KB text cap: enough for READMEs and ordinary source files while
    /// keeping SwiftUI `Text` layout and the copy buffer bounded. Larger
    /// files show a truncation banner.
    static let maxTextBytes = 512 * 1024
    static let maxImageBytes = 40 * 1024 * 1024

    static func load(url: URL) -> FilePreviewLoadResult {
        let kind = FilePreviewKind.kind(for: url)
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true
        else { return failure(kind, String(localized: "Can't read file", bundle: .ygbxResources)) }
        let size = values.fileSize ?? 0

        if kind == .image {
            guard size <= maxImageBytes, let data = try? Data(contentsOf: url) else {
                return failure(kind, String(localized: "Image is too large to preview", bundle: .ygbxResources))
            }
            var info = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = props[kCGImagePropertyPixelWidth] as? Int,
               let height = props[kCGImagePropertyPixelHeight] as? Int {
                info = "\(width) × \(height) · \(info)"
            }
            return FilePreviewLoadResult(
                kind: kind, rawText: "", truncated: false, isUTF8: true, blocks: [], outline: [],
                jsonPretty: nil, imageData: data, imageInfo: info, errorMessage: nil
            )
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return failure(kind, String(localized: "Can't read file", bundle: .ygbxResources))
        }
        defer { try? handle.close() }
        let data: Data
        do {
            data = try handle.read(upToCount: maxTextBytes) ?? Data()
        } catch {
            return failure(kind, String(localized: "Can't read file", bundle: .ygbxResources))
        }
        let truncated = size > maxTextBytes
        if data.contains(0) {
            return failure(kind, String(localized: "Binary file — preview not supported", bundle: .ygbxResources))
        }
        let utf8 = String(data: data, encoding: .utf8)
        let text = utf8 ?? String(data: data, encoding: .isoLatin1)
        guard let text else { return failure(kind, String(localized: "Unsupported text encoding", bundle: .ygbxResources)) }

        let derived = derive(from: text, kind: kind)
        return FilePreviewLoadResult(
            kind: kind, rawText: text, truncated: truncated, isUTF8: utf8 != nil,
            blocks: derived.blocks, outline: derived.outline,
            jsonPretty: derived.jsonPretty, imageData: nil, imageInfo: nil,
            errorMessage: nil
        )
    }

    /// Recomputes the rendered-preview state from edited source text. Shared
    /// by the initial load and by saving in the inline editor so a Markdown
    /// heading edit immediately refreshes the outline and rendered blocks.
    static func derive(from text: String, kind: FilePreviewKind) -> (
        blocks: [MarkdownBlock], outline: [FilePreviewOutlineItem], jsonPretty: String?
    ) {
        switch kind {
        case .markdown:
            let (blocks, outline) = FilePreviewFormatter.parseMarkdown(text)
            return (blocks, outline, nil)
        case .html:
            return ([], FilePreviewFormatter.outlineFromHTML(text), nil)
        case .json:
            return ([], [], FilePreviewFormatter.prettyJSON(text))
        default:
            return ([], [], nil)
        }
    }

    /// Atomic UTF-8 write for the inline source editor. `.atomic` writes to a
    /// sibling temp file and renames, so a failed write never truncates the
    /// user's file.
    static func write(_ text: String, to url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else {
            throw FilePreviewWriteError.notRegularFile
        }
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private static func failure(_ kind: FilePreviewKind, _ message: String) -> FilePreviewLoadResult {
        FilePreviewLoadResult(
            kind: kind, rawText: "", truncated: false, isUTF8: false, blocks: [], outline: [],
            jsonPretty: nil, imageData: nil, imageInfo: nil, errorMessage: message
        )
    }
}

enum FilePreviewWriteError: LocalizedError {
    case notRegularFile

    var errorDescription: String? {
        switch self {
        case .notRegularFile: return "Target is not a regular file"
        }
    }
}

// MARK: - Observable preview model

@MainActor
@Observable
final class FilePreviewModel {
    private(set) var url: URL?
    private(set) var kind: FilePreviewKind = .text
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var rawText = ""
    private(set) var truncated = false
    private(set) var isUTF8 = true
    private(set) var blocks: [MarkdownBlock] = []
    private(set) var outline: [FilePreviewOutlineItem] = []
    private(set) var jsonPretty: String?
    private(set) var image: NSImage?
    private(set) var imageInfo: String?
    /// `pretty` = rendered/preview; `source` = raw monospaced text for editing.
    /// Reset to `.pretty` on every new file selection.
    var mode: FilePreviewMode = .pretty
    private(set) var draftText = ""
    private(set) var isDirty = false
    private(set) var saveError: String?
    /// Incremented on each successful save; the host refreshes git diff badges.
    private(set) var saveCount = 0

    private var loadTask: Task<Void, Never>?
    private var loadToken = 0

    var isRenderable: Bool { kind.isRenderable }

    /// Copy button is offered for source-mode renderables and plain text.
    var canCopySource: Bool {
        kind == .text || (kind.isRenderable && mode == .source)
    }

    /// Text shown in the inline source editor: live draft while dirty,
    /// otherwise the text last read from / written to disk.
    var displayedText: String { isDirty ? draftText : rawText }

    /// Inline editing is available for any readable, non-truncated UTF-8 text
    /// file that is writable on disk; images, binary files and load errors
    /// stay read-only. Truncated files must never be saved back or they would
    /// overwrite the full file with its first 512 KB, and Latin-1 fallback
    /// decodes a draft back to UTF-8 on save (silently re-encoding the file).
    var isEditable: Bool {
        guard let url, errorMessage == nil, !truncated, isUTF8, kind != .image else { return false }
        return FileManager.default.isWritableFile(atPath: url.path)
    }

    func load(url: URL?) {
        // Re-selecting the file already in the editor must not discard drafts.
        if let url, url.standardizedFileURL.path == self.url?.standardizedFileURL.path,
           !isLoading, errorMessage == nil {
            return
        }
        // Switching files is gated by the host (save / discard / cancel
        // prompt), so `load` never silently saves a dirty draft.
        loadTask?.cancel()
        loadToken += 1
        let token = loadToken
        self.url = url
        mode = .pretty
        draftText = ""
        isDirty = false
        saveError = nil
        guard let url else {
            kind = .text
            isLoading = false
            errorMessage = nil
            rawText = ""
            truncated = false
            isUTF8 = true
            blocks = []
            outline = []
            jsonPretty = nil
            image = nil
            imageInfo = nil
            return
        }
        kind = FilePreviewKind.kind(for: url)
        isLoading = true
        errorMessage = nil
        rawText = ""
        truncated = false
        isUTF8 = true
        blocks = []
        outline = []
        jsonPretty = nil
        image = nil
        imageInfo = nil
        loadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                FilePreviewLoader.load(url: url)
            }.value
            guard !Task.isCancelled, let self, self.loadToken == token else { return }
            self.apply(result)
        }
    }

    func setMode(_ newMode: FilePreviewMode) {
        guard mode != newMode else { return }
        mode = newMode
    }

    func setDraft(_ value: String) {
        guard value != displayedText else { return }
        draftText = value
        isDirty = value != rawText
        saveError = nil
    }

    /// Persists the current draft to disk and refreshes derived preview state.
    @discardableResult
    func save() -> Bool {
        guard isDirty else { return true }
        guard isEditable, let url else {
            saveError = String(localized: "File is read-only", bundle: .ygbxResources)
            return false
        }
        do {
            try FilePreviewLoader.write(draftText, to: url)
        } catch {
            saveError = String(localized: "Can't save file", bundle: .ygbxResources)
            return false
        }
        rawText = draftText
        isDirty = false
        saveError = nil
        saveCount += 1
        let derived = FilePreviewLoader.derive(from: rawText, kind: kind)
        blocks = derived.blocks
        outline = derived.outline
        jsonPretty = derived.jsonPretty
        return true
    }

    func revert() {
        guard isDirty else { return }
        draftText = rawText
        isDirty = false
        saveError = nil
    }

    /// Auto-save before switching files or closing the overlay so edits are
    /// never silently lost.
    func flushIfDirty() {
        guard isDirty else { return }
        _ = save()
    }

    private func apply(_ result: FilePreviewLoadResult) {
        isLoading = false
        kind = result.kind
        errorMessage = result.errorMessage
        rawText = result.rawText
        truncated = result.truncated
        isUTF8 = result.isUTF8
        blocks = result.blocks
        outline = result.outline
        jsonPretty = result.jsonPretty
        imageInfo = result.imageInfo
        if let data = result.imageData {
            image = NSImage(data: data)
            if image == nil, errorMessage == nil {
                errorMessage = String(localized: "Can't decode image", bundle: .ygbxResources)
            }
        }
    }
}
