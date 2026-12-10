import Foundation

struct QuoteFileRef: Equatable, Sendable {
    let quoteID: UUID
    let url: URL
    let rows: Int
    let bytes: Int
}

struct QuoteFileFailure: Equatable, Sendable {
    let quoteID: UUID
    let url: URL
    let reason: String
    let bytes: Int
}

struct QuoteStoreStats: Equatable, Sendable {
    let count: Int
    let bytes: Int
}

struct QuoteGCResult: Equatable, Sendable {
    let removed: Int
    let freedBytes: Int
    static let none = QuoteGCResult(removed: 0, freedBytes: 0)
}

/// Seam for tests: a writer that throws simulates a disk that is full /
/// read-only, without chmod-ing the test runner's temp directory.
protocol QuoteFileWriting {
    func write(_ data: Data, to url: URL) throws
}

struct AtomicQuoteFileWriter: QuoteFileWriting {
    func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }
}

/// Owns the disposable `@path` files behind file-delivered quotes.
///
/// Layout: `~/Library/Caches/yguangbxiu-cli/quotes/<task8>-<slug>-<quote6>.txt`.
/// The task id lives in the *filename* rather than an index file so
/// `purge(taskID:)` is a directory listing instead of a metadata read, and a
/// crashed process leaves nothing to reconcile.
final class QuoteFileStore {
    let root: URL
    private let writer: QuoteFileWriting
    private let fileManager: FileManager
    private let now: () -> Date
    private let ttl: TimeInterval
    private let maxFiles: Int
    private let maxBytes: Int

    init(
        root: URL = QuoteFileStore.defaultRoot,
        writer: QuoteFileWriting = AtomicQuoteFileWriter(),
        fileManager: FileManager = .default,
        ttl: TimeInterval = QuoteLimits.ttl,
        maxFiles: Int = QuoteLimits.maxFiles,
        maxBytes: Int = QuoteLimits.maxBytes,
        now: @escaping () -> Date = Date.init
    ) {
        self.root = root
        self.writer = writer
        self.fileManager = fileManager
        self.ttl = ttl
        self.maxFiles = maxFiles
        self.maxBytes = maxBytes
        self.now = now
    }

    static var defaultRoot: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        // No spaces: the path is embedded in `@…` references that agents parse.
        return caches
            .appendingPathComponent("yguangbxiu-cli", isDirectory: true)
            .appendingPathComponent("quotes", isDirectory: true)
    }

    /// Deterministic: preview and send compute the same URL without touching
    /// the disk, so "what you see" is what gets written.
    func url(for quote: QuoteItem, taskID: UUID) -> URL {
        let task = Self.compact(taskID).prefix(8)
        let id = Self.compact(quote.id).prefix(6)
        let name = "\(task)-\(Self.slug(quote.source))-\(id).txt"
        return root.appendingPathComponent(name, isDirectory: false)
    }

    func write(_ quote: QuoteItem, taskID: UUID) throws -> QuoteFileRef {
        try ensureRoot()
        let url = url(for: quote, taskID: taskID)
        let data = Data(quote.text.utf8)
        do {
            try writer.write(data, to: url)
        } catch let fileError as QuoteFileError {
            // Already carries the precise reason (tests inject these too).
            throw fileError
        } catch {
            throw QuoteFileError.writeFailed(url, error.localizedDescription)
        }
        return QuoteFileRef(quoteID: quote.id, url: url, rows: quote.rowCount, bytes: data.count)
    }

    func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    func remove(_ url: URL) {
        try? fileManager.removeItem(at: url)
    }

    func stats() -> QuoteStoreStats {
        let entries = contents()
        return QuoteStoreStats(count: entries.count, bytes: entries.reduce(0) { $0 + $1.bytes })
    }

    /// Deletes this task's files. Called from the sent-record "Clean up" row;
    /// deliberately NOT from tab close — a resumed conversation may still
    /// re-read the path it was given.
    @discardableResult
    func purge(taskID: UUID) -> Int {
        let prefix = String(Self.compact(taskID).prefix(8)) + "-"
        var removed = 0
        for entry in contents() where entry.url.lastPathComponent.hasPrefix(prefix) {
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// TTL first, then oldest-first until both count and byte caps hold.
    @discardableResult
    func gc() -> QuoteGCResult {
        let cutoff = now().addingTimeInterval(-ttl)
        var removed = 0
        var freed = 0
        var survivors: [Entry] = []
        for entry in contents() {
            if entry.date < cutoff {
                if (try? fileManager.removeItem(at: entry.url)) != nil {
                    removed += 1
                    freed += entry.bytes
                }
            } else {
                survivors.append(entry)
            }
        }
        survivors.sort { $0.date < $1.date }
        var bytes = survivors.reduce(0) { $0 + $1.bytes }
        // `bytes` drops with every victim whether or not the delete succeeded:
        // the entry has left consideration, and a file the system refuses to
        // remove must not hold the loop open (it would drain `survivors` and
        // then crash on `removeFirst`).
        while !survivors.isEmpty, survivors.count > maxFiles || bytes > maxBytes {
            let victim = survivors.removeFirst()
            bytes -= victim.bytes
            if (try? fileManager.removeItem(at: victim.url)) != nil {
                removed += 1
                freed += victim.bytes
            }
        }
        return QuoteGCResult(removed: removed, freedBytes: freed)
    }

    // MARK: - Internals

    private struct Entry {
        let url: URL
        let date: Date
        let bytes: Int
    }

    private func ensureRoot() throws {
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: root.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                throw QuoteFileError.rootNotDirectory(root)
            }
            return
        }
        do {
            try fileManager.createDirectory(
                at: root,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw QuoteFileError.writeFailed(root, error.localizedDescription)
        }
    }

    private func contents() -> [Entry] {
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey, .fileSizeKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return [] }
        return urls.compactMap { url in
            guard url.pathExtension == "txt" else { return nil }
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            let date = values.contentModificationDate ?? values.creationDate ?? .distantPast
            return Entry(url: url, date: date, bytes: values.fileSize ?? 0)
        }
    }

    static func compact(_ id: UUID) -> String {
        id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// ASCII-only, collapsed, capped. A Chinese source label slugs to
    /// "terminal" — the readable label still lives in the quote tag itself.
    static func slug(_ raw: String) -> String {
        let mapped = raw.lowercased().unicodeScalars.map { scalar -> Character in
            let v = scalar.value
            if (97...122).contains(v) || (48...57).contains(v) { return Character(scalar) }
            return "-"
        }
        let collapsed = String(mapped)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        let capped = String(collapsed.prefix(24))
        return capped.isEmpty ? "terminal" : capped
    }
}

enum QuoteFileError: LocalizedError, Equatable {
    case writeFailed(URL, String)
    case rootNotDirectory(URL)

    var errorDescription: String? {
        switch self {
        case let .writeFailed(url, reason):
            return "Could not write \(url.lastPathComponent): \(reason)"
        case let .rootNotDirectory(url):
            return "Quote store path is not a directory: \(url.path)"
        }
    }
}
