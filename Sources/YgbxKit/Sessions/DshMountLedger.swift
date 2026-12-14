import Darwin
import Foundation

/// Repairs dsh-tui's cross-process session mount ledger before ygbx asks the
/// CLI to resume a conversation.
///
/// dsh-tui refuses to mount a session that the ledger still credits to a live
/// process (`cannot resume session …: it is mounted by another TUI terminal
/// (pid N)`), because two writers on one append-only log would corrupt it. That
/// liveness test is a bare `kill(pid, 0)`, and process ids are recycled: once the
/// id of a crashed TUI belongs to an unrelated process, its dead record reads as
/// occupied and the session stays unresumable until that process happens to
/// exit. This is the shape behind "⌘Q 之后任务的会话还是打不开".
///
/// Every record carries the moment its owner first mounted the ledger
/// (`startedAt`). A process cannot publish a record before it existed, so
/// `startedAt + slack < process start` proves the pid now names somebody else:
/// the owner is gone and the record is dropped. Anything less conclusive keeps
/// the record — an unreadable start time, a missing stamp, or a live owner whose
/// record was written after its process started. Dropping a live owner's claim
/// is the one mistake this file must never make: it lets two processes write one
/// log, which nothing downstream can repair.
///
/// The document is only rewritten when a record is provably stale, and the
/// replace is a same-directory rename guarded by a re-stat of the file, so a
/// peer publishing between our read and our write is never overwritten.
///
/// The same document is also the one honest answer to "which conversation is
/// this tab driving": it publishes `pid → session ids`, and every process on a
/// terminal belongs to exactly one tab, so a tab can intersect its own pty's
/// pids with the owners here (`sessionIds(forTerminalOf:)`) instead of asking
/// dsh-tui for something it never reports. Everything under `Readers` is
/// read-only.
enum DshMountLedger {
    enum Outcome: Equatable {
        /// No ledger on disk — dsh-tui was never run here.
        case missing
        /// `owners` was not the document this build understands; left untouched.
        case unreadable
        /// A peer held the ledger lock, or rewrote the file while we were
        /// reading it; left untouched rather than risk a stale merge.
        case skipped
        /// Every record is still provable.
        case unchanged
        /// These records were provably stale and are gone.
        case repaired([pid_t])
    }

    /// How far a record's stamp may precede its process's start and still be
    /// believed. Covers the sliver between a process starting and publishing
    /// its first record, and nothing else.
    static let slack: TimeInterval = 2

    /// A lock this young means a peer is mid-replace right now; older ones are
    /// crash leftovers (dsh-tui's own reclaim rule).
    static let lockGrace: TimeInterval = 5

    static func defaultURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".dsh-tui", isDirectory: true)
            .appendingPathComponent("session-mounts.json", isDirectory: false)
    }

    /// Drops every record whose owner provably cannot still be driving a
    /// session. Silent on the ordinary path — the file is read, found sound,
    /// and never written.
    ///
    /// - Parameters:
    ///   - url: Ledger location; injected by tests.
    ///   - isAlive: Liveness witness for a recorded pid.
    ///   - startTime: Start time of the process that currently owns a pid.
    @discardableResult
    static func repairProvablyStaleOwners(
        at url: URL = defaultURL(),
        isAlive: ((pid_t) -> Bool)? = nil,
        startTime: ((pid_t) -> Date?)? = nil
    ) -> Outcome {
        let alive = isAlive ?? processIsAlive
        let started = startTime ?? processStartTime

        guard let data = try? Data(contentsOf: url) else { return .missing }
        let readStamp = stamp(of: url)
        guard
            var document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let owners = document["owners"] as? [[String: Any]]
        else { return .unreadable }

        let lock = url.deletingLastPathComponent()
            .appendingPathComponent("session-mounts.lock", isDirectory: false)
        if let lockDate = modificationDate(lock), Date().timeIntervalSince(lockDate) < lockGrace {
            return .skipped
        }

        var kept: [[String: Any]] = []
        var dropped: [pid_t] = []
        for owner in owners {
            let pid = (owner["pid"] as? NSNumber)?.int32Value ?? 0
            if pid <= 0 || !alive(pid) {
                // No owner to speak of: dsh-tui prunes these on its next write
                // anyway, so removing them now is the same answer, sooner.
                dropped.append(max(pid, 0))
                continue
            }
            guard
                let stamp = (owner["startedAt"] as? NSNumber).map({
                    Date(timeIntervalSince1970: $0.doubleValue / 1000)
                }),
                let processStart = started(pid),
                stamp.addingTimeInterval(slack) < processStart
            else {
                kept.append(owner)
                continue
            }
            dropped.append(pid)
        }

        guard !dropped.isEmpty else { return .unchanged }
        document["owners"] = kept
        guard let repaired = try? JSONSerialization.data(
            withJSONObject: document,
            options: [.prettyPrinted]
        ) else { return .unreadable }

        // Compare-and-swap: the file this write would replace must be the one
        // we just read, or a peer's newer snapshot would be lost.
        guard let readStamp, stamp(of: url) == readStamp, write(repaired, to: url) else {
            return .skipped
        }
        NSLog(
            "yguangbxiu-cli: dsh mount ledger dropped stale owner(s) %@",
            dropped.map(String.init).joined(separator: ",")
        )
        return .repaired(dropped)
    }

    // MARK: - Readers

    /// One owner as the ledger published it: the process that mounts the
    /// sessions, and which ones it mounts.
    struct Owner: Equatable {
        let pid: pid_t
        let sessionIds: [String]
    }

    /// The records whose owner is still running. `nil` when the ledger cannot
    /// be read at all — "cannot verify" must never read as "nobody is here",
    /// exactly like dsh-tui's own rule.
    static func liveOwners(
        at url: URL = defaultURL(),
        isAlive: ((pid_t) -> Bool)? = nil
    ) -> [Owner]? {
        let alive = isAlive ?? processIsAlive
        guard let owners = readOwners(at: url) else { return nil }
        return owners.filter { $0.pid > 0 && alive($0.pid) }
    }

    /// The pid of the live TUI that holds `sessionId`, nil when nobody does.
    /// A session a live process still mounts cannot be resumed anywhere else —
    /// dsh-tui will refuse the launch, so asking first is how a caller turns
    /// that refusal into a decision instead of a dead tab.
    static func liveOwner(
        ofSession sessionId: String,
        at url: URL = defaultURL(),
        isAlive: ((pid_t) -> Bool)? = nil
    ) -> pid_t? {
        guard !sessionId.isEmpty else { return nil }
        return liveOwners(at: url, isAlive: isAlive)?
            .first { $0.sessionIds.contains(sessionId) }?
            .pid
    }

    /// Every session the ledger credits to a process on `foregroundPid`'s
    /// terminal.
    ///
    /// This is how a tab learns which conversation it is driving without a
    /// vendor hook: dsh-tui publishes `pid → session ids` but never tells the
    /// terminal what it opened, while every process on one pty belongs to
    /// exactly one tab (`SessionProcessScanner`). The intersection is the
    /// tab's own session.
    static func sessionIds(
        forTerminalOf foregroundPid: pid_t,
        at url: URL = defaultURL(),
        isAlive: ((pid_t) -> Bool)? = nil,
        pidsOnTerminal: ((pid_t) -> Set<pid_t>)? = nil
    ) -> [String] {
        guard foregroundPid > 0 else { return [] }
        let pids = (pidsOnTerminal ?? SessionProcessScanner.pids(onTerminalOf:))(foregroundPid)
        guard !pids.isEmpty, let owners = liveOwners(at: url, isAlive: isAlive) else { return [] }
        var seen = Set<String>()
        var sessionIds: [String] = []
        for owner in owners where pids.contains(owner.pid) {
            for id in owner.sessionIds where !id.isEmpty && seen.insert(id).inserted {
                sessionIds.append(id)
            }
        }
        return sessionIds
    }

    /// Identity of the ledger's current contents, for pollers that must not
    /// re-parse an unchanged file. Same witness the compare-and-swap uses.
    static func contentStamp(at url: URL = defaultURL()) -> String? {
        stamp(of: url)
    }

    /// Read-only parse of `owners`. No liveness test and no pruning: the
    /// repair path above is the only writer.
    private static func readOwners(at url: URL) -> [Owner]? {
        guard
            let data = try? Data(contentsOf: url),
            let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let owners = document["owners"] as? [[String: Any]]
        else { return nil }
        return owners.map { owner in
            Owner(
                pid: (owner["pid"] as? NSNumber)?.int32Value ?? 0,
                sessionIds: (owner["sessionIds"] as? [String]) ?? []
            )
        }
    }

    // MARK: - Witnesses

    /// `kill(pid, 0)` sends nothing and reports ESRCH for a gone process.
    /// EPERM means it exists but belongs to someone else — still alive.
    static func processIsAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// When the process that owns `pid` right now started, nil when the kernel
    /// will not say (gone, or not ours). Nil must keep a record: an unavailable
    /// witness is not evidence that an owner is gone.
    static func processStartTime(_ pid: pid_t) -> Date? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_start_tvsec > 0
        else { return nil }
        return Date(
            timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)
                + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        )
    }

    // MARK: - File plumbing

    /// Identity of the file's current contents, for the swap guard: a peer's
    /// write moves at least one of size/mtime.
    private static func stamp(of url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date
        else { return nil }
        return "\(size.intValue)@\(date.timeIntervalSince1970)"
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Write beside the target, then rename: a reader either sees the old
    /// document or the new one, never a half-written ledger. The temp file is
    /// 0600 like the original — it names which sessions the user has open.
    private static func write(_ data: Data, to url: URL) -> Bool {
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(
            ".session-mounts.\(getpid())-\(UInt32.random(in: 0...UInt32.max)).tmp"
        )
        guard FileManager.default.createFile(
            atPath: temporary.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else { return false }
        guard rename(temporary.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
        return true
    }
}
