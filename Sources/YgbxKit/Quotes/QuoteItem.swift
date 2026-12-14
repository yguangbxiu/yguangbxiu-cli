import Foundation

/// One captured terminal-output selection, plus the note the user wrote
/// *about that specific block*.
///
/// The note lives on the quote rather than in a parallel list on purpose:
/// deleting a quote deletes its note, and no code path can produce an
/// orphaned comment that would silently attach itself to the next quote.
struct QuoteItem: Identifiable, Equatable, Sendable {
    enum Delivery: String, Equatable, Sendable {
        /// Full text goes into the prompt inside `<quote>…</quote>`.
        case inline
        /// Text is written to disk at send time; the prompt carries `@path`.
        case file
    }

    /// How the text was captured. Drives what the chip *says*: a recent-output
    /// grab is not a selection, and labelling both "30 rows" made every quote
    /// look identical.
    enum Origin: String, Equatable, Sendable {
        case selection
        case recentOutput
    }

    let id: UUID
    let text: String
    /// Human label for where the text came from: the last command line,
    /// the session title, or "Terminal output".
    let source: String
    let capturedAt: Date
    var note: String
    var delivery: Delivery
    let origin: Origin
    let rowCount: Int
    let byteCount: Int

    init(
        id: UUID = UUID(),
        text: String,
        source: String,
        capturedAt: Date = Date(),
        note: String = "",
        delivery: Delivery? = nil,
        origin: Origin = .selection
    ) {
        self.id = id
        self.text = text
        self.source = source
        self.capturedAt = capturedAt
        self.note = note
        self.origin = origin
        self.rowCount = text.isEmpty
            ? 0
            : text.split(separator: "\n", omittingEmptySubsequences: false).count
        self.byteCount = text.utf8.count
        // Long captures go straight to file delivery: they are exactly the
        // case where inlining blows up the prompt.
        self.delivery = delivery ?? (text.utf8.count > QuoteLimits.inlineThreshold ? .file : .inline)
    }

    /// What the chip shows instead of a generic source label: the first
    /// meaningful line of the captured text, with prompt glyphs stripped and
    /// runs of whitespace collapsed. Two quotes from the same pane are
    /// distinguishable at a glance because they read differently.
    var previewLine: String { Self.labelLine(from: text) }

    /// What the tray chip prints: `previewLine` with inline image badges put
    /// back into their default form.
    ///
    /// The agent CLI names a staged image after the *stored copy*, so the same
    /// picture is `Clipboard_Screenshot.png` on the turn it was pasted and
    /// `Clipboard_Screenshot-1.png`, `-2`, … afterwards, as staging copies it
    /// again. Echoing that in a chip renames a picture the user already knows,
    /// so the label shows the stable name. The badge's `#N` is deliberately
    /// NOT rewritten — it is the agent's own handle for that payload — and
    /// `text` (what actually gets sent) stays byte-identical to the capture:
    /// this is a label, not a rewrite.
    var chipLabel: String {
        Self.labelLine(from: text, transforming: Self.canonicalImageBadges)
    }

    /// First meaningful line → prompt glyphs stripped → whitespace collapsed →
    /// capped at 40 characters. `transforming` runs BEFORE the cap so a badge
    /// at the end of a long line is still whole when it is canonicalized.
    private static func labelLine(
        from text: String,
        transforming: (String) -> String = { $0 }
    ) -> String {
        let firstLine = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(String.init) ?? ""
        var line = firstLine.replacingOccurrences(
            of: "^[\\s❯>$%#]+",
            with: "",
            options: .regularExpression
        )
        line = line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        line = line.trimmingCharacters(in: .whitespaces)
        return String(transforming(line).prefix(40))
    }

    /// `@image#<n>:<name>` → same, with `<name>` canonicalized. Anything that
    /// isn't a badge token passes through untouched.
    static func canonicalImageBadges(_ line: String) -> String {
        guard line.contains("@image#") else { return line }
        let ns = line as NSString
        let matches = imageBadgePattern.matches(
            in: line,
            range: NSRange(location: 0, length: ns.length)
        )
        guard !matches.isEmpty else { return line }
        var out = ""
        var cursor = 0
        for match in matches {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let number = ns.substring(with: match.range(at: 1))
            var name = ns.substring(with: match.range(at: 2))
            // `encodeInlineBadgeValue` quotes names with spaces / quotes.
            let quoted = name.count >= 2 && name.hasPrefix("\"") && name.hasSuffix("\"")
            if quoted { name = String(name.dropFirst().dropLast()) }
            let canonical = canonicalImageName(name)
            out += "@image#\(number):" + (quoted ? "\"\(canonical)\"" : canonical)
            cursor = match.range.location + match.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    private static let imageBadgePattern = try! NSRegularExpression(
        pattern: #"@image#(\d+):("[^"]*"|\S+)"#
    )

    /// Drops the re-staging suffix: `Clipboard_Screenshot-2.png` →
    /// `Clipboard_Screenshot.png`. Deliberately narrow, because this rewrites
    /// what the user sees: only a trailing `-<1…3 digits>` before the
    /// extension, only when a real stem survives, and only when it is the
    /// name's single numeric segment — so `notes-2026-12-11.png` and
    /// `build-2-notes.png` are left alone.
    static func canonicalImageName(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        let stem = String(name[name.startIndex..<dot])
        let ext = String(name[dot...])
        guard let dash = stem.lastIndex(of: "-") else { return name }
        let digits = stem[stem.index(after: dash)...]
        let numeric = { (part: Substring) in
            !part.isEmpty && (1...3).contains(part.count) && part.allSatisfy(\.isWholeNumber)
        }
        guard numeric(digits), !stem[stem.startIndex..<dash].isEmpty else { return name }
        let numericSegments = stem.split(separator: "-").filter { numeric($0) }
        guard numericSegments.count == 1 else { return name }
        return String(stem[stem.startIndex..<dash]) + ext
    }
}

enum QuoteLimits {
    /// Above this, a capture defaults to file delivery.
    static let inlineThreshold = 900
    /// A failed file write can still fall back to inline while the payload
    /// stays under this. Beyond it, sending aborts — a prompt is cheaper to
    /// retry than to blow the context window.
    static let inlineFallbackMax = 8_000
    /// Files are disposable working state, not user data.
    static let ttl: TimeInterval = 24 * 60 * 60
    static let maxFiles = 40
    static let maxBytes = 5 * 1024 * 1024
}
