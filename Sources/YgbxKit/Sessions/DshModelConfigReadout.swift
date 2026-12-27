import Foundation

/// Reads the model + thinking level dsh-tui keeps in **its own** config under
/// `~/.dsh-tui`. dsh-tui never puts `--model` / `--effort` on its launch
/// command — the user picks them inside the TUI and it writes `model.json`
/// and `effort.json`. Parsing the launch command alone therefore leaves a
/// dsh task with no readout, and the sidebar falls back to the agent name
/// ("DSH TUI") even though the concrete model is known on disk.
///
/// `model.json` / `effort.json` are GLOBAL (the last pick in any TUI). When
/// several dsh tasks run different models, only `session-index.json` knows
/// which model belongs to which conversation, so a known conversation id is
/// resolved through the index first and the global file is the fallback (a
/// brand-new session has no id yet, and the index can lag the launch).
/// The thinking level has no per-session plaintext source (it lives only in
/// the zstd transcript), so it stays on the global `effort.json`.
///
/// `session-index.json` grows with every conversation (hundreds of KB on a
/// busy machine) and a cold start re-derives the readout for every restored
/// dsh tab. Parsing the whole index per tab made launch O(tabs × index size)
/// and pegged the main thread. The parsed model map is therefore cached per
/// file, keyed by a `stat` fingerprint (inode / size / mtime incl. nsec): an
/// untouched index is parsed once per process, a live dsh-tui write invalidates
/// it on the next read.
///
/// Kept as a small, injectable reader (home URL is a parameter) so the
/// mapping is unit-testable without touching the real home directory.
enum DshModelConfigReadout {
    /// dsh-tui's config directory, relative to the user's home.
    static let configFolderName = ".dsh-tui"

    static func read(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        conversationId: String? = nil
    ) -> SidebarModelReadout? {
        let base = home
            .appendingPathComponent(configFolderName, isDirectory: true)
        let model = indexedModel(base: base, conversationId: conversationId)
            ?? stringValue(base.appendingPathComponent("model.json"), key: "model")
        guard let model, !model.isEmpty else { return nil }
        let effort = stringValue(base.appendingPathComponent("effort.json"), key: "effort")
        return SidebarModelReadout(
            model: model,
            effort: (effort?.isEmpty ?? true) ? nil : effort
        )
    }

    /// `entries[<conversationId>].derived.model` from `session-index.json`.
    /// nil when the index is missing/unreadable, the conversation is not in
    /// it yet, or its entry carries no model.
    private static func indexedModel(base: URL, conversationId: String?) -> String? {
        guard let conversationId, !conversationId.isEmpty else { return nil }
        let url = base.appendingPathComponent("session-index.json")
        return indexCache.models(at: url, parser: parseIndexModels)[conversationId]
    }

    /// Reduced `conversationId → derived.model` map from the full index JSON.
    /// Only this one string per entry is retained; everything else the index
    /// carries (titles, token counts, timestamps…) is dropped immediately so
    /// the cache costs a fraction of the parsed document.
    private static func parseIndexModels(_ url: URL) -> [String: String] {
        let perfSpan = PerfTracer.begin("dsh.index")
        defer { PerfTracer.end(perfSpan) }
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let entries = root["entries"] as? [String: Any]
        else { return [:] }
        var models: [String: String] = [:]
        models.reserveCapacity(entries.count)
        for (conversationId, raw) in entries {
            guard let entry = raw as? [String: Any],
                  let derived = entry["derived"] as? [String: Any],
                  let model = derived["model"] as? String
            else { continue }
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { models[conversationId] = trimmed }
        }
        return models
    }

    private static func stringValue(_ url: URL, key: String) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let raw = dict[key] as? String
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let indexCache = SessionIndexCache()

    /// Process-wide cache of parsed `session-index.json` model maps.
    /// Thread-safe: `read` may be called from any actor / thread.
    private final class SessionIndexCache: @unchecked Sendable {
        private struct Fingerprint: Equatable {
            var inode: UInt64
            var size: UInt64
            var mtimeSec: Int64
            var mtimeNsec: Int64
        }

        private struct Entry {
            var fingerprint: Fingerprint
            var models: [String: String]
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func models(at url: URL, parser: (URL) -> [String: String]) -> [String: String] {
            let key = url.path
            guard let fingerprint = Self.fingerprint(of: url) else {
                lock.lock()
                entries.removeValue(forKey: key)
                lock.unlock()
                return [:]
            }
            lock.lock()
            if let cached = entries[key], cached.fingerprint == fingerprint {
                let models = cached.models
                lock.unlock()
                return models
            }
            lock.unlock()
            // Parse outside the lock; a concurrent caller may duplicate this
            // one read, which is harmless.
            let parsed = parser(url)
            // Re-stat after reading: if the file changed mid-parse the result
            // may mix two writes, so keep it for this caller and leave the
            // cache cold for the next read.
            if Self.fingerprint(of: url) == fingerprint {
                lock.lock()
                entries[key] = Entry(fingerprint: fingerprint, models: parsed)
                lock.unlock()
            }
            return parsed
        }

        private static func fingerprint(of url: URL) -> Fingerprint? {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            return Fingerprint(
                inode: UInt64(info.st_ino),
                size: UInt64(info.st_size),
                mtimeSec: Int64(info.st_mtimespec.tv_sec),
                mtimeNsec: Int64(info.st_mtimespec.tv_nsec)
            )
        }
    }
}
