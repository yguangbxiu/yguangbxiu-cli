import Foundation

/// What actually went out on the last quote send. Lives on the session so the
/// status bar can offer a way back to the exact prompt and its files.
struct QuoteSendRecord: Identifiable, Equatable, Sendable {
    let id: UUID
    let at: Date
    let prompt: String
    let quotes: [QuoteItem]
    var files: [QuoteFileRef]
    let failures: [QuoteFileFailure]
    /// True once the files behind `prompt` have been deleted (manually or by
    /// GC). The prompt keeps its `@path` text — it is a historical record —
    /// but the UI must not claim the files still exist.
    var purged: Bool

    init(
        id: UUID = UUID(),
        at: Date,
        prompt: String,
        quotes: [QuoteItem],
        files: [QuoteFileRef],
        failures: [QuoteFileFailure],
        purged: Bool = false
    ) {
        self.id = id
        self.at = at
        self.prompt = prompt
        self.quotes = quotes
        self.files = files
        self.failures = failures
        self.purged = purged
    }
}

struct QuoteSendError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// Session-facing glue: capture → tray → payload. The pure pieces (builder,
/// store, sender) hold the rules; this type only touches the Session and the
/// engine so the views stay dumb.
@MainActor
final class QuoteService {
    static let shared = QuoteService()

    private let store: QuoteFileStore
    private let sender: QuoteSender

    init(store: QuoteFileStore = QuoteFileStore()) {
        self.store = store
        self.sender = QuoteSender(store: store)
    }

    /// Launch-time sweep for files left behind by a crash. Cheap: one
    /// directory listing.
    func collectGarbage() {
        _ = store.gc()
    }

    @discardableResult
    func addQuote(
        session: Session,
        text raw: String,
        source: String? = nil,
        origin: QuoteItem.Origin = .selection
    ) -> Bool {
        let text = Self.cleaned(raw)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if session.quotes.contains(where: { $0.text == text }) {
            session.composerNotice = QuoteL10n.text("That selection is already in the quote tray.")
            session.composerActive = true
            return false
        }
        let item = QuoteItem(
            text: text,
            source: source ?? Self.source(for: session),
            origin: origin
        )
        session.quotes.append(item)
        // Open THIS quote's note editor: the composer below is the overall
        // question, so a reply typed there would merge with every other
        // quote's reply. The focused note is where a per-quote answer belongs.
        session.openQuoteID = item.id
        session.composerActive = true
        session.composerNotice = nil
        return true
    }

    @discardableResult
    func addRecentOutput(session: Session, fromFallback: Bool = false) -> Bool {
        guard let raw = session.engine.readRecentOutput(maxRows: 30), !raw.isEmpty else {
            session.composerActive = true
            session.composerNotice = QuoteL10n.text("No recent output to quote.")
            return false
        }
        let source = session.lastCompletedCommand?.text ?? QuoteL10n.text("Recent 30 rows")
        let added = addQuote(
            session: session,
            text: raw,
            source: source,
            origin: .recentOutput
        )
        if added, fromFallback {
            // Never let a fallback masquerade as the user's selection: say
            // what was taken and how to get the exact range next time.
            session.composerNotice = QuoteL10n.text(
                "No selection found — quoted the ~30 rows above the cursor. Drag-select again to quote exactly what you highlight."
            )
        }
        return added
    }

    /// Remote panes stay inline: a local `@/Users/…` path is meaningless to
    /// an agent running on the other side of an SSH connection.
    func requiresInline(_ session: Session) -> Bool {
        session.sshWorkspaceHost != nil || session.remoteHost != nil
    }

    func preview(session: Session, draft: String) -> String {
        sender.preview(
            quotes: session.quotes,
            taskID: session.id,
            userText: draft,
            forceInline: requiresInline(session)
        )
    }

    /// Returns the exact payload to paste, or a user-facing failure. On
    /// success the tray is cleared and `lastQuoteSend` is recorded; on
    /// failure the tray is untouched so the user can retry or switch a block
    /// to inline.
    func compose(session: Session, draft: String) -> Result<String, QuoteSendError> {
        guard !session.quotes.isEmpty else { return .success(draft) }

        let outcome = sender.prepare(
            quotes: session.quotes,
            taskID: session.id,
            userText: draft,
            forceInline: requiresInline(session)
        )

        switch outcome {
        case let .aborted(failure, _):
            return .failure(QuoteSendError(message: QuoteL10n.format(
                "Could not write %@ (%@). The block is %d bytes — over the 8 KB inline fallback — so sending was cancelled.",
                failure.url.lastPathComponent,
                failure.reason,
                failure.bytes
            )))
        case let .ready(plan):
            let record = QuoteSendRecord(
                at: Date(),
                prompt: plan.prompt,
                quotes: plan.quotes,
                files: plan.files,
                failures: plan.failures
            )
            session.lastQuoteSend = record
            session.quoteSendHistory.insert(record, at: 0)
            if session.quoteSendHistory.count > Session.quoteSendHistoryLimit {
                session.quoteSendHistory.removeLast(session.quoteSendHistory.count - Session.quoteSendHistoryLimit)
            }
            session.quotes = []
            session.openQuoteID = nil
            session.selectionAnchor = nil
            return .success(plan.prompt)
        }
    }

    @discardableResult
    func purge(session: Session) -> Int {
        let removed = store.purge(taskID: session.id)
        if var record = session.lastQuoteSend {
            record.files = []
            record.purged = true
            session.lastQuoteSend = record
        }
        session.quoteSendHistory = session.quoteSendHistory.map { item in
            var copy = item
            copy.files = []
            copy.purged = true
            return copy
        }
        return removed
    }

    func stats() -> QuoteStoreStats { store.stats() }

    func contents(of ref: QuoteFileRef) -> String? { store.read(ref.url) }

    func removeFile(_ ref: QuoteFileRef) { store.remove(ref.url) }

    // MARK: - Helpers

    /// Strip trailing spaces per line and surrounding blank lines. Terminal
    /// grids pad to the right edge; keeping that padding would bloat every
    /// quoted line and make the prompt look ragged.
    static func cleaned(_ text: String) -> String {
        var lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                String(line).replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
            }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    static func source(for session: Session) -> String {
        if let text = session.lastCompletedCommand?.text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return String(trimmed.prefix(40)) }
        }
        return session.title
    }
}
