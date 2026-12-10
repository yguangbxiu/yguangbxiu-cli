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
    var previewLine: String {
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
        return String(line.prefix(40))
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
