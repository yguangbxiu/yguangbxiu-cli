import XCTest
@testable import YgbxKit

/// Pins the one rule the ledger repair is allowed to act on: a record whose
/// owner provably cannot still be driving a session. Everything less conclusive
/// must keep the claim — dropping a live owner's record lets two processes write
/// one append-only session log, which nothing downstream can repair.
final class DshMountLedgerTests: XCTestCase {
    private var directory: URL!
    private var ledger: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-dsh-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        ledger = directory.appendingPathComponent("session-mounts.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Fixtures

    private func write(owners: [[String: Any]], extra: [String: Any] = [:]) throws {
        var document: [String: Any] = ["version": 1, "owners": owners]
        for (key, value) in extra { document[key] = value }
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted])
        try data.write(to: ledger)
    }

    private func owner(pid: Int, startedAt: Date, sessions: [String] = ["s-1"]) -> [String: Any] {
        [
            "pid": pid,
            "startedAt": Int(startedAt.timeIntervalSince1970 * 1000),
            "sessionIds": sessions,
        ]
    }

    private func ownersOnDisk() throws -> [[String: Any]] {
        let data = try Data(contentsOf: ledger)
        let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(document["owners"] as? [[String: Any]])
    }

    // MARK: - The stale case

    /// The reason this file exists: the record predates the process that now
    /// owns its pid by an hour, so the pid was recycled and the claim is dead.
    func testDropsRecordWhosePidWasRecycled() throws {
        let now = Date()
        try write(owners: [owner(pid: 4242, startedAt: now.addingTimeInterval(-3600))])

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { $0 == 4242 },
            startTime: { _ in now.addingTimeInterval(-10) }
        )

        XCTAssertEqual(outcome, .repaired([4242]))
        XCTAssertEqual(try ownersOnDisk().count, 0, "the stale claim must be gone from disk")
    }

    /// The same pid, the same record — but the process started first. That is an
    /// ordinary live owner, and its claim is what keeps a second TUI out.
    func testKeepsLiveOwnerWhoseRecordPostdatesItsStart() throws {
        let now = Date()
        try write(owners: [owner(pid: 4242, startedAt: now.addingTimeInterval(-60))])

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in true },
            startTime: { _ in now.addingTimeInterval(-120) }
        )

        XCTAssertEqual(outcome, .unchanged)
        XCTAssertEqual(try ownersOnDisk().count, 1)
    }

    /// A process that started a moment before publishing its first record is
    /// normal (stamp and start are two separate reads); the slack window must
    /// not turn that into a stale claim.
    func testKeepsOwnerWithinTheSlackWindow() throws {
        let now = Date()
        try write(owners: [owner(pid: 7, startedAt: now.addingTimeInterval(-0.5))])

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in true },
            startTime: { _ in now }
        )

        XCTAssertEqual(outcome, .unchanged)
    }

    /// An unavailable start time is not evidence that the owner is gone.
    func testKeepsRecordWhenStartTimeIsUnknown() throws {
        try write(owners: [owner(pid: 9, startedAt: Date(timeIntervalSince1970: 1_000))])

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in true },
            startTime: { _ in nil }
        )

        XCTAssertEqual(outcome, .unchanged)
    }

    /// A record with no stamp at all cannot be proven stale either.
    func testKeepsRecordWithoutStamp() throws {
        try write(owners: [["pid": 11, "sessionIds": ["s-1"]]])

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in true },
            startTime: { _ in Date(timeIntervalSince1970: 10_000) }
        )

        XCTAssertEqual(outcome, .unchanged)
    }

    /// dsh-tui prunes dead owners on its next write; doing it here only makes the
    /// session mountable sooner.
    func testDropsDeadOwner() throws {
        try write(owners: [owner(pid: 33, startedAt: Date())])

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in false },
            startTime: { _ in Date() }
        )

        XCTAssertEqual(outcome, .repaired([33]))
    }

    /// Pid 0 and negatives cannot own anything.
    func testDropsRecordsWithoutAUsablePid() throws {
        try write(owners: [["pid": 0, "startedAt": 1_000], ["startedAt": 1_000]])

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in true },
            startTime: { _ in Date() }
        )

        XCTAssertEqual(outcome, .repaired([0, 0]))
        XCTAssertEqual(try ownersOnDisk().count, 0)
    }

    // MARK: - Partial repair keeps the rest

    func testRepairsOnlyTheStaleRecordAndPreservesEverythingElse() throws {
        let now = Date()
        try write(
            owners: [
                owner(pid: 1, startedAt: now.addingTimeInterval(-3600), sessions: ["dead"]),
                owner(pid: 2, startedAt: now.addingTimeInterval(-3600 * 24), sessions: ["live-a", "live-b"]),
            ],
            extra: ["schemaNote": "kept verbatim"]
        )

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { $0 == 2 || $0 == 1 },
            startTime: { pid in
                pid == 1 ? now.addingTimeInterval(-5) : now.addingTimeInterval(-3600 * 48)
            }
        )

        XCTAssertEqual(outcome, .repaired([1]))
        let remaining = try ownersOnDisk()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?["pid"] as? Int, 2)
        XCTAssertEqual(remaining.first?["sessionIds"] as? [String], ["live-a", "live-b"])
        let data = try Data(contentsOf: ledger)
        let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(document["schemaNote"] as? String, "kept verbatim")
        XCTAssertEqual(document["version"] as? Int, 1)
    }

    // MARK: - Hands off

    func testMissingLedgerIsANoOp() {
        let outcome = DshMountLedger.repairProvablyStaleOwners(at: ledger)
        XCTAssertEqual(outcome, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.path), "must not create a ledger")
    }

    func testDamagedLedgerIsLeftAlone() throws {
        let broken = Data("{ not json".utf8)
        try broken.write(to: ledger)

        let outcome = DshMountLedger.repairProvablyStaleOwners(at: ledger)

        XCTAssertEqual(outcome, .unreadable)
        XCTAssertEqual(try Data(contentsOf: ledger), broken)
    }

    /// A live peer holds the lock for one read-and-replace; rewriting the file
    /// from under it would drop whatever it is publishing right now.
    func testSkipsWhileAPeerHoldsTheLock() throws {
        let now = Date()
        try write(owners: [owner(pid: 4242, startedAt: now.addingTimeInterval(-3600))])
        let lock = directory.appendingPathComponent("session-mounts.lock")
        try Data("1234".utf8).write(to: lock)
        let before = try Data(contentsOf: ledger)

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in true },
            startTime: { _ in now }
        )

        XCTAssertEqual(outcome, .skipped)
        XCTAssertEqual(try Data(contentsOf: ledger), before)
    }

    /// A crash leftover lock is older than the grace window and must not block
    /// the repair forever.
    func testIgnoresAnOldLock() throws {
        let now = Date()
        try write(owners: [owner(pid: 4242, startedAt: now.addingTimeInterval(-3600))])
        let lock = directory.appendingPathComponent("session-mounts.lock")
        try Data("1234".utf8).write(to: lock)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-120)],
            ofItemAtPath: lock.path
        )

        let outcome = DshMountLedger.repairProvablyStaleOwners(
            at: ledger,
            isAlive: { _ in true },
            startTime: { _ in now }
        )

        XCTAssertEqual(outcome, .repaired([4242]))
    }

    // MARK: - Readers

    /// Occupancy: a session a live process still mounts is the one thing a
    /// launch must not attempt.
    func testLiveOwnerOfSessionFollowsLiveness() throws {
        try write(owners: [
            owner(pid: 111, startedAt: Date(), sessions: ["a"]),
            owner(pid: 222, startedAt: Date(), sessions: ["b"]),
        ])

        XCTAssertEqual(
            DshMountLedger.liveOwner(ofSession: "b", at: ledger, isAlive: { $0 == 222 }),
            222
        )
        XCTAssertNil(
            DshMountLedger.liveOwner(ofSession: "a", at: ledger, isAlive: { $0 == 222 }),
            "a dead owner's session is free"
        )
        XCTAssertNil(DshMountLedger.liveOwner(ofSession: "nobody", at: ledger, isAlive: { _ in true }))
        XCTAssertNil(DshMountLedger.liveOwner(ofSession: "", at: ledger, isAlive: { _ in true }))
    }

    /// The tab ↔ session bridge: only owners whose pid sits on this tab's
    /// terminal count, and an id published twice is returned once.
    func testSessionIdsBelongingToATerminal() throws {
        try write(owners: [
            owner(pid: 10, startedAt: Date(), sessions: ["mine", "shared"]),
            owner(pid: 11, startedAt: Date(), sessions: ["shared"]),
            owner(pid: 12, startedAt: Date(), sessions: ["somebody-elses"]),
        ])

        let ids = DshMountLedger.sessionIds(
            forTerminalOf: 500,
            at: ledger,
            isAlive: { $0 == 10 || $0 == 11 || $0 == 12 },
            pidsOnTerminal: { _ in [10, 11] }
        )

        XCTAssertEqual(ids, ["mine", "shared"])
    }

    /// A dead owner on the same terminal claims nothing — its session is
    /// exactly what the repair path is there to free.
    func testSessionIdsIgnoreDeadOwnersOnTheTerminal() throws {
        try write(owners: [owner(pid: 10, startedAt: Date(), sessions: ["stale"])])

        let ids = DshMountLedger.sessionIds(
            forTerminalOf: 500,
            at: ledger,
            isAlive: { _ in false },
            pidsOnTerminal: { _ in [10] }
        )

        XCTAssertEqual(ids, [])
    }

    /// No terminal (pid 0, or a pid with no controlling tty) means no claim.
    func testSessionIdsNeedAUsableTerminal() throws {
        try write(owners: [owner(pid: 10, startedAt: Date(), sessions: ["mine"])])

        XCTAssertEqual(
            DshMountLedger.sessionIds(forTerminalOf: 0, at: ledger, pidsOnTerminal: { _ in [10] }),
            []
        )
        XCTAssertEqual(
            DshMountLedger.sessionIds(forTerminalOf: 500, at: ledger, pidsOnTerminal: { _ in [] }),
            []
        )
    }

    /// An unreadable ledger yields no owners — "cannot verify", which callers
    /// treat as "nobody we can point at", never as a crash.
    func testReadersSurviveAMissingLedger() {
        XCTAssertNil(DshMountLedger.liveOwners(at: ledger))
        XCTAssertNil(DshMountLedger.liveOwner(ofSession: "a", at: ledger))
        XCTAssertEqual(DshMountLedger.sessionIds(forTerminalOf: 500, at: ledger), [])
    }

    /// The poller skips re-parsing an unchanged file; any write moves the stamp.
    func testContentStampTracksRewrites() throws {
        XCTAssertNil(DshMountLedger.contentStamp(at: ledger))
        try write(owners: [owner(pid: 1, startedAt: Date())])
        let first = try XCTUnwrap(DshMountLedger.contentStamp(at: ledger))
        XCTAssertEqual(DshMountLedger.contentStamp(at: ledger), first)

        try write(owners: [owner(pid: 1, startedAt: Date()), owner(pid: 2, startedAt: Date())])
        XCTAssertNotEqual(DshMountLedger.contentStamp(at: ledger), first)
    }

    // MARK: - Defaults

    /// The default location is dsh-tui's own data directory — a move there must
    /// break this test rather than silently stop repairing.
    func testDefaultURLPointsAtDshTuiDataDirectory() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertEqual(
            DshMountLedger.defaultURL(home: home).path,
            "/Users/someone/.dsh-tui/session-mounts.json"
        )
    }

    /// End-to-end against the real witnesses: this process is alive and its
    /// start time is readable, so its own record must survive.
    func testOwnProcessRecordSurvivesTheRealWitnesses() throws {
        let mine = DshMountLedger.processStartTime(getpid())
        let start = try XCTUnwrap(mine, "the kernel must report our own start time")
        try write(owners: [owner(pid: Int(getpid()), startedAt: start.addingTimeInterval(1))])

        let outcome = DshMountLedger.repairProvablyStaleOwners(at: ledger)

        XCTAssertEqual(outcome, .unchanged)
        XCTAssertEqual(try ownersOnDisk().count, 1)
    }
}
