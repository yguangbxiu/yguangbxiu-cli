import Foundation

/// One line of the perf log: either a periodic sample or a recorded bottleneck.
enum PerfLogRecord: Equatable, Sendable {
    case sample(PerfSample)
    case alert(PerfAlert)
}

extension PerfLogRecord: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, sample, alert
    }

    private enum Kind: String, Codable {
        case sample, alert
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .sample(let sample):
            try container.encode(Kind.sample, forKey: .kind)
            try container.encode(sample, forKey: .sample)
        case .alert(let alert):
            try container.encode(Kind.alert, forKey: .kind)
            try container.encode(alert, forKey: .alert)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .sample:
            self = .sample(try container.decode(PerfSample.self, forKey: .sample))
        case .alert:
            self = .alert(try container.decode(PerfAlert.self, forKey: .alert))
        }
    }
}

enum PerfLogCodec {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    static func encodeLine(_ record: PerfLogRecord) -> Data? {
        try? makeEncoder().encode(record)
    }

    static func decodeLine(_ data: Data) -> PerfLogRecord? {
        try? makeDecoder().decode(PerfLogRecord.self, from: data)
    }
}

struct PerfRecentLog: Sendable {
    var samples: [PerfSample] = []
    var alerts: [PerfAlert] = []
}

/// Append-only JSONL log for the continuous performance monitor.
///
/// The file is capped at `maxBytes` (5 MB by default). When appending would
/// cross the cap the oldest whole lines are dropped until the retained tail
/// fits, so the log always holds the newest history and never exceeds the cap
/// on disk. Trimming is rare (once per ~25% of the cap) and atomic; readers
/// only ever see valid JSON lines.
final class PerfLogStore: @unchecked Sendable {
    let url: URL
    let maxBytes: Int

    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var sizeBytes: Int = 0

    init(url: URL, maxBytes: Int) {
        self.url = url
        self.maxBytes = max(1, maxBytes)
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        let attributes = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
        let existing = (attributes[.size] as? NSNumber)?.intValue ?? 0
        sizeBytes = existing
        if existing > self.maxBytes {
            trimLocked(toAtMost: self.maxBytes * 3 / 4)
        }
    }

    var currentSizeBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return sizeBytes
    }

    /// Appends records as JSON lines and returns the size of the file after
    /// the write. If the batch plus the existing file cannot fit even after
    /// trimming (a single oversized record), it is skipped rather than growing
    /// past the cap.
    @discardableResult
    func append(_ records: [PerfLogRecord]) -> Int {
        var payload = Data()
        for record in records {
            guard let line = PerfLogCodec.encodeLine(record) else { continue }
            payload.append(line)
            payload.append(0x0A)
        }
        guard !payload.isEmpty else { return currentSizeBytes }
        lock.lock()
        defer { lock.unlock() }
        guard payload.count <= maxBytes else { return sizeBytes }
        if sizeBytes + payload.count > maxBytes {
            // Leave ~25% headroom so the next trim isn't on the very next tick.
            let target = max(0, min(maxBytes - payload.count, maxBytes * 3 / 4))
            trimLocked(toAtMost: target)
        }
        guard sizeBytes + payload.count <= maxBytes,
              let handle = ensureHandleLocked()
        else { return sizeBytes }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: payload)
            sizeBytes += payload.count
        } catch {
            // A failed write must not desynchronise the byte counter.
        }
        return sizeBytes
    }

    @discardableResult
    func clear() -> Int {
        lock.lock()
        defer { lock.unlock() }
        try? fileHandle?.close()
        fileHandle = nil
        do {
            try Data().write(to: url, options: .atomic)
            sizeBytes = 0
        } catch {
            // Keep the previous counter if the rewrite failed.
        }
        return sizeBytes
    }

    /// Newest `sampleLimit` samples and `alertLimit` alerts from the tail of
    /// the file, oldest first. Corrupt or truncated lines are skipped, so a
    /// crash mid-write never poisons the next launch.
    func loadRecent(sampleLimit: Int, alertLimit: Int) -> PerfRecentLog {
        lock.lock()
        let data = (try? Data(contentsOf: url)) ?? Data()
        lock.unlock()
        return Self.decodeRecent(data: data, sampleLimit: sampleLimit, alertLimit: alertLimit)
    }

    static func decodeRecent(data: Data, sampleLimit: Int, alertLimit: Int) -> PerfRecentLog {
        var result = PerfRecentLog()
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        for line in lines.reversed() {
            if result.samples.count >= sampleLimit, result.alerts.count >= alertLimit { break }
            guard let record = PerfLogCodec.decodeLine(Data(line)) else { continue }
            switch record {
            case .sample(let sample):
                if result.samples.count < sampleLimit { result.samples.append(sample) }
            case .alert(let alert):
                if result.alerts.count < alertLimit { result.alerts.append(alert) }
            }
        }
        result.samples.reverse()
        result.alerts.reverse()
        return result
    }

    // MARK: - Locked helpers

    private func ensureHandleLocked() -> FileHandle? {
        if let fileHandle { return fileHandle }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        fileHandle = handle
        return handle
    }

    /// Drops whole lines from the head until at most `limit` bytes remain.
    private func trimLocked(toAtMost limit: Int) {
        guard let data = try? Data(contentsOf: url), data.count > max(0, limit) else { return }
        let target = max(0, limit)
        var cut = data.count - target
        // Start at the first complete line boundary -- or keep nothing when the
        // retained tail has no newline at all (a single oversized line).
        if cut < data.count, let newline = data[cut...].firstIndex(of: 0x0A) {
            cut = data.index(after: newline)
        } else {
            cut = data.count
        }
        let kept = data.subdata(in: cut..<data.count)
        try? fileHandle?.close()
        fileHandle = nil
        do {
            try kept.write(to: url, options: .atomic)
            sizeBytes = kept.count
        } catch {
            // Old file + counters stay as they were; the next append retries.
        }
    }
}
