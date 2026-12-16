import Foundation
import YgbxHookKit

/// Carries user state across the two names this fork changed before it had
/// any migration at all:
///
///   - Application Support: `kooky` → `yguangbxiu-cli` (upstream's name and
///     the fork's product name — `YgbxHookKit.supportDirectoryName`)
///   - settings home: `~/.ygbx` → `~/.ygbx-cli` (abbreviated names must stay
///     at least `ygbx-cli`; the product name is now `YguangbxiuCli`, the
///     directory name stays `yguangbxiu-cli` for state compatibility)
///
/// Without this a rebuilt bundle opens a brand-new, empty support directory
/// while every workspace, tab title and setting sits under the old name — the
/// app reads as if it "lost all the conversations" on upgrade.
///
/// Runs before anything reads either path. Copies, never moves: the old files
/// stay where they are for inspection, and nothing is written over a file that
/// already exists at the destination — so a second launch is a no-op and a
/// half-finished migration can never clobber a good file.
public enum YgbxLegacyMigration {
    /// Name every pre-rename build used. A literal on purpose: it names a path
    /// that no longer exists in the code, and must not follow future renames
    /// of `supportDirectoryName`.
    static let legacySupportDirectoryName = "kooky"

    /// The settings directories before this rename, OLDEST FIRST. Two renames
    /// happened: upstream wrote `~/.kooky`, the first fork build wrote
    /// `~/.ygbx`. Merged in this order so the newer file wins per key.
    static let legacySettingsDirectoryNames = [".kooky", ".ygbx"]

    /// Files this app owns in its support directory. Ordered so `state.json`
    /// lands before its backup. Deliberately excludes `bin` / `hooks` / `share`
    /// / `socket`: those are rebuilt every launch from the running bundle, and
    /// copying a stale binary or socket across would be worse than useless.
    static let supportFileNames = [
        "state.json",
        "state.json.bak",
        "recent-folders.json",
        "hidden-sessions.json",
    ]

    /// User-owned subtrees worth carrying. `themes` is the user's own theme
    /// files and `agent-icons` their uploaded logos — neither is rebuildable.
    static let supportDirectoryNames = ["themes", "agent-icons"]

    /// Launch-time entry point. Idempotent and cheap: missing sources and
    /// existing destinations both fall through without doing any I/O.
    public static func runIfNeeded(fileManager: FileManager = .default) {
        guard let support = fileManager.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return }
        let carried = migrate(
            supportDirectory: support,
            home: fileManager.homeDirectoryForCurrentUser,
            fileManager: fileManager
        )
        if !carried.isEmpty {
            NSLog("yguangbxiu-cli: migrated %d legacy item(s): %@",
                  carried.count, carried.joined(separator: ", "))
        }
    }

    /// The migration itself, with both roots injected — production passes the
    /// real Application Support directory and the real home, tests pass temp
    /// ones. Returns what it carried, for the log line and for assertions.
    static func migrate(supportDirectory: URL, home: URL, fileManager fm: FileManager) -> [String] {
        let newSupport = supportDirectory.appendingPathComponent(
            YgbxHookKit.supportDirectoryName, isDirectory: true
        )
        let legacySupport = supportDirectory.appendingPathComponent(
            legacySupportDirectoryName, isDirectory: true
        )
        var carried = carryOverSupport(
            from: legacySupport, into: newSupport, fileManager: fm
        )
        carried += migrateSettings(home: home, fileManager: fm)
        return carried
    }

    // MARK: - Settings

    /// Builds `~/.ygbx-cli/settings.json` from every legacy settings file that
    /// exists, newest value winning per key.
    ///
    /// A plain "copy the newest file" would be wrong here: on this machine the
    /// newer `~/.ygbx/settings.json` is a 25-byte stub while `~/.kooky` holds
    /// the real theme / hidden-agent / open-in choices. Merging keeps both —
    /// the stub contributes nothing, the rich file contributes everything.
    private static func migrateSettings(home: URL, fileManager fm: FileManager) -> [String] {
        let destination = home
            .appendingPathComponent(YgbxSettings.directoryName, isDirectory: true)
            .appendingPathComponent("settings.json")
        guard !fm.fileExists(atPath: destination.path) else { return [] }

        var merged: [String: Any] = [:]
        var sources: [String] = []
        for name in legacySettingsDirectoryNames {
            let url = home
                .appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent("settings.json")
            guard fm.fileExists(atPath: url.path) else { continue }
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]),
                  let dictionary = object as? [String: Any]
            else {
                NSLog("yguangbxiu-cli: legacy migration could not parse %@", url.path)
                continue
            }
            merged = deepMerge(merged, dictionary)
            sources.append(url.path)
        }
        guard !merged.isEmpty,
              let data = try? JSONSerialization.data(
                  withJSONObject: merged, options: [.prettyPrinted, .sortedKeys]
              )
        else { return [] }
        do {
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destination, options: .atomic)
            return sources
        } catch {
            NSLog("yguangbxiu-cli: legacy migration could not write %@: %@",
                  destination.path, String(describing: error))
            return []
        }
    }

    /// Nested dictionaries merge key by key; everything else (arrays, scalars)
    /// is replaced wholesale — the user's newer file is the user's newer intent,
    /// and half-merging an array would invent a value nobody chose.
    static func deepMerge(_ base: [String: Any], _ overlay: [String: Any]) -> [String: Any] {
        var result = base
        for (key, value) in overlay {
            if let existing = result[key] as? [String: Any],
               let nested = value as? [String: Any] {
                result[key] = deepMerge(existing, nested)
            } else {
                result[key] = value
            }
        }
        return result
    }

    // MARK: - Support directory

    private static func carryOverSupport(
        from source: URL,
        into destination: URL,
        fileManager fm: FileManager
    ) -> [String] {
        guard fm.fileExists(atPath: source.path) else { return [] }
        var carried: [String] = []
        for name in supportFileNames {
            if copyIfMissing(
                from: source.appendingPathComponent(name),
                to: destination.appendingPathComponent(name),
                fileManager: fm
            ) {
                carried.append(name)
            }
        }
        for name in supportDirectoryNames {
            carried += mergeDirectory(
                from: source.appendingPathComponent(name, isDirectory: true),
                to: destination.appendingPathComponent(name, isDirectory: true),
                fileManager: fm
            )
        }
        return carried
    }

    /// Copies a file only when the destination is absent. Returns whether
    /// anything was written.
    private static func copyIfMissing(from source: URL, to destination: URL, fileManager fm: FileManager) -> Bool {
        guard fm.fileExists(atPath: source.path),
              !fm.fileExists(atPath: destination.path)
        else { return false }
        do {
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fm.copyItem(at: source, to: destination)
            return true
        } catch {
            NSLog("yguangbxiu-cli: legacy migration skipped %@ → %@: %@",
                  source.path, destination.path, String(describing: error))
            return false
        }
    }

    /// File-by-file merge. The destination directory usually already exists
    /// (it is created before the user has anything to migrate), so a whole-tree
    /// copy would be skipped entirely; walking entries keeps one existing theme
    /// from blocking the other four.
    private static func mergeDirectory(from source: URL, to destination: URL, fileManager fm: FileManager) -> [String] {
        guard fm.fileExists(atPath: source.path) else { return [] }
        guard let enumerator = fm.enumerator(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return [] }
        var carried: [String] = []
        let prefix = source.standardizedFileURL.path + "/"
        for case let entry as URL in enumerator {
            // Directories are created on demand by `copyIfMissing`; copying one
            // here would also copy its children and then re-skip them below.
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            let path = entry.standardizedFileURL.path
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : entry.lastPathComponent
            if copyIfMissing(
                from: entry,
                to: destination.appendingPathComponent(relative),
                fileManager: fm
            ) {
                carried.append("\(destination.lastPathComponent)/\(relative)")
            }
        }
        return carried
    }
}
