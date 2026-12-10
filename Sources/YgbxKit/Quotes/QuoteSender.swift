import Foundation

struct QuoteSendPlan {
    /// Exactly what goes through bracketed paste.
    let prompt: String
    /// Quotes after fallback adjustments (a failed file write may have
    /// flipped one to inline) — the UI replaces the tray with this.
    let quotes: [QuoteItem]
    let files: [QuoteFileRef]
    let failures: [QuoteFileFailure]
    let gcRemoved: Int
}

enum QuoteSendOutcome {
    case ready(QuoteSendPlan)
    /// One or more file writes failed AND the payload is too large to inline.
    /// Nothing is written on this path — partial files are removed before
    /// returning, so an aborted send never leaves `@path` fragments behind.
    case aborted(QuoteFileFailure, gcRemoved: Int)
}

/// Turns a tray of quotes into the exact payload for the PTY, applying the
/// failure policy:
///
///   * write fails, ≤ 8 KB  → fall back to inline, keep sending
///   * write fails, > 8 KB  → abort, keep the tray so the user can retry
struct QuoteSender {
    let store: QuoteFileStore
    var fallbackMax: Int = QuoteLimits.inlineFallbackMax

    func prepare(
        quotes: [QuoteItem],
        taskID: UUID,
        userText: String,
        forceInline: Bool
    ) -> QuoteSendOutcome {
        let gc = store.gc()
        var adjusted = quotes.map { quote -> QuoteItem in
            var copy = quote
            if forceInline { copy.delivery = .inline }
            return copy
        }

        var written: [QuoteFileRef] = []
        var failures: [QuoteFileFailure] = []
        var paths: [UUID: String] = [:]

        for index in adjusted.indices where adjusted[index].delivery == .file {
            let quote = adjusted[index]
            do {
                let ref = try store.write(quote, taskID: taskID)
                written.append(ref)
                paths[quote.id] = ref.url.path
            } catch {
                let failure = QuoteFileFailure(
                    quoteID: quote.id,
                    url: store.url(for: quote, taskID: taskID),
                    reason: Self.reason(from: error),
                    bytes: quote.byteCount
                )
                failures.append(failure)
                if quote.byteCount > fallbackMax {
                    for ref in written { store.remove(ref.url) }
                    return .aborted(failure, gcRemoved: gc.removed)
                }
                adjusted[index].delivery = .inline
            }
        }

        let prompt = QuotePromptBuilder.build(quotes: adjusted, userText: userText, filePaths: paths)
        return .ready(QuoteSendPlan(
            prompt: prompt,
            quotes: adjusted,
            files: written,
            failures: failures,
            gcRemoved: gc.removed
        ))
    }

    /// Preview never writes, but must show the SAME `@path` a send would use.
    /// Paths are a pure function of quote id + task id, so they can be
    /// printed without side effects.
    func preview(quotes: [QuoteItem], taskID: UUID, userText: String, forceInline: Bool) -> String {
        var paths: [UUID: String] = [:]
        for quote in quotes where quote.delivery == .file && !forceInline {
            paths[quote.id] = store.url(for: quote, taskID: taskID).path
        }
        return QuotePromptBuilder.build(quotes: quotes, userText: userText, filePaths: paths)
    }

    private static func reason(from error: Error) -> String {
        if let fileError = error as? QuoteFileError,
           case let .writeFailed(_, reason) = fileError {
            return reason
        }
        return error.localizedDescription
    }
}
