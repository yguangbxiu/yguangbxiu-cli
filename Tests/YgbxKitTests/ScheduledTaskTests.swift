import XCTest
@testable import YgbxKit

// MARK: - Shared fixtures

enum ScheduledTaskTestSupport {
    /// Builds an absolute instant in `timeZone` (default the rules' Shanghai zone).
    static func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int,
        _ minute: Int,
        second: Int = 0,
        timeZone: String = "Asia/Shanghai"
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? TimeZone(identifier: "UTC")!
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar.date(from: components)!
    }

    /// A TestEngine-backed session with the shell sitting at its prompt.
    @MainActor
    static func readyShellSession() -> (session: Session, engine: TestEngine) {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 42
        return (session, engine)
    }

    static func tempFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-scheduled-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("scheduled-tasks.json")
    }

    /// A rule that passes validation as-is (daily 01:00, fill-only, folder target).
    static func task(
        id: UUID = UUID(),
        name: String = "Morning briefing",
        enabled: Bool = true,
        frequency: ScheduledTaskFrequency = .daily,
        time: String = "01:00",
        weekday: Int? = nil,
        date: String? = nil,
        timeZoneID: String = "Asia/Shanghai",
        target: ScheduledTaskTargetKind = .folder,
        folder: String = "/tmp/ygbx-proj",
        launch: ScheduledTaskLaunch = .shell,
        agentId: String? = nil,
        taskId: String = "",
        content: String = "echo hello",
        submit: Bool = false,
        confirmed: Bool = false,
        gate: ScheduledTaskGate = .any,
        wake: Bool = true,
        notify: Bool = true
    ) -> ScheduledTask {
        ScheduledTask(
            id: id,
            name: name,
            enabled: enabled,
            frequency: frequency,
            time: time,
            weekday: weekday,
            date: date,
            timeZoneID: timeZoneID,
            target: target,
            folder: folder,
            launch: launch,
            agentId: agentId,
            taskId: taskId,
            content: content,
            submit: submit,
            confirmed: confirmed,
            gate: gate,
            wake: wake,
            notify: notify
        )
    }
}

@MainActor
private func waitUntil(
    timeout: TimeInterval = 2,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            XCTFail("timed out waiting for condition", file: file, line: line)
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

// MARK: - Model

final class ScheduledTaskModelTests: XCTestCase {
    func testDefaultsKeepAutoSubmitOff() {
        let task = ScheduledTask()
        XCTAssertFalse(task.enabled)
        XCTAssertFalse(task.submit)
        XCTAssertFalse(task.confirmed)
        XCTAssertEqual(task.frequency, .daily)
        XCTAssertEqual(task.time, "01:00")
        XCTAssertEqual(task.target, .folder)
        XCTAssertEqual(task.launch, .shell)
        XCTAssertEqual(task.gate, .idle)
        XCTAssertTrue(task.wake)
        XCTAssertTrue(task.notify)
        XCTAssertTrue(task.history.isEmpty)
        XCTAssertEqual(task.trimmedName, "")
        XCTAssertEqual(ScheduledTask(name: "  Morning  ").trimmedName, "Morning")
    }

    func testDecodingFillsDefaultsForMissingKeys() throws {
        // Hand-edited files are a supported escape hatch: one missing key must
        // not throw the whole rule away.
        let json = #"{"name":"From hand edit"}"#
        let task = try JSONDecoder().decode(ScheduledTask.self, from: Data(json.utf8))
        XCTAssertFalse(task.id.uuidString.isEmpty)
        XCTAssertEqual(task.name, "From hand edit")
        XCTAssertFalse(task.enabled)
        XCTAssertEqual(task.frequency, .daily)
        XCTAssertEqual(task.time, "01:00")
        XCTAssertNil(task.weekday)
        XCTAssertNil(task.date)
        XCTAssertEqual(task.target, .folder)
        XCTAssertEqual(task.launch, .shell)
        XCTAssertEqual(task.gate, .idle)
        XCTAssertFalse(task.submit)
        XCTAssertFalse(task.confirmed)
        XCTAssertTrue(task.wake)
        XCTAssertTrue(task.notify)
        XCTAssertTrue(task.history.isEmpty)
        XCTAssertEqual(task.createdAt, task.updatedAt)
    }

    func testRoundTripsThroughISO8601JSON() throws {
        let stamp = Date(timeIntervalSince1970: 1_770_000_000)
        var task = ScheduledTaskTestSupport.task(
            frequency: .weekly,
            time: "09:30",
            weekday: 2,
            target: .task,
            taskId: UUID().uuidString,
            content: "deploy {{date}}",
            submit: true,
            confirmed: true,
            gate: .idle,
            wake: false,
            notify: false
        )
        task.history = [ScheduledTaskRun(at: stamp, outcome: .submitted, message: "ok")]
        task.createdAt = stamp
        task.updatedAt = stamp

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(task)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ScheduledTask.self, from: data)
        XCTAssertEqual(decoded, task)
    }

    func testPathsStandardizeTildeAndTrailingSlash() {
        XCTAssertEqual(ScheduledTaskPaths.standardized("   "), "")
        XCTAssertEqual(ScheduledTaskPaths.standardized("/tmp/ygbx-proj/"), "/tmp/ygbx-proj")
        XCTAssertEqual(ScheduledTaskPaths.standardized("  /tmp/ygbx-proj  "), "/tmp/ygbx-proj")
        XCTAssertEqual(ScheduledTaskPaths.standardized("~/Work"), NSHomeDirectory() + "/Work")
        XCTAssertTrue(ScheduledTaskPaths.same("~/Work/", NSHomeDirectory() + "/Work"))
        XCTAssertFalse(ScheduledTaskPaths.same("/tmp/a", "/tmp/b"))
        XCTAssertFalse(ScheduledTaskPaths.same("", ""), "two blanks are not the same folder")
        XCTAssertEqual(ScheduledTaskPaths.abbreviated(NSHomeDirectory() + "/Work"), "~/Work")
    }

    func testFolderIndexMatchesFolderTargetsAndSessionsInTheFolder() {
        let sessionId = UUID()
        let folderTask = ScheduledTaskTestSupport.task(folder: "/tmp/ygbx-proj/")
        let injected = ScheduledTaskTestSupport.task(
            name: "Inject",
            target: .task,
            taskId: sessionId.uuidString
        )
        let otherFolder = ScheduledTaskTestSupport.task(name: "Other", folder: "/tmp/ygbx-other")
        let foreignSession = ScheduledTaskTestSupport.task(
            name: "Elsewhere",
            target: .task,
            taskId: UUID().uuidString
        )
        let matched = ScheduledTaskFolderIndex.rules(
            [folderTask, injected, otherFolder, foreignSession],
            folderPath: "/tmp/ygbx-proj",
            sessionIds: [sessionId]
        )
        XCTAssertEqual(Set(matched.map(\.id)), [folderTask.id, injected.id])
        XCTAssertTrue(
            ScheduledTaskFolderIndex.rules([folderTask], folderPath: "  ", sessionIds: []).isEmpty
        )
    }
}

// MARK: - Time math

final class ScheduledTaskScheduleTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    func testParseTime() {
        XCTAssertEqual(ScheduledTaskSchedule.parseTime("01:00"), .init(hour: 1, minute: 0))
        XCTAssertEqual(ScheduledTaskSchedule.parseTime("1:05"), .init(hour: 1, minute: 5))
        XCTAssertEqual(ScheduledTaskSchedule.parseTime("23:59"), .init(hour: 23, minute: 59))
        XCTAssertNil(ScheduledTaskSchedule.parseTime("24:00"))
        XCTAssertNil(ScheduledTaskSchedule.parseTime("9:5"))
        XCTAssertNil(ScheduledTaskSchedule.parseTime("01:60"))
        XCTAssertNil(ScheduledTaskSchedule.parseTime("01:00:00"))
        XCTAssertNil(ScheduledTaskSchedule.parseTime("noon"))
        XCTAssertNil(ScheduledTaskSchedule.parseTime(""))
        XCTAssertEqual(ScheduledTaskSchedule.timeString(hour: 7, minute: 5), "07:05")
    }

    func testNextFireDailyIsStrictlyAfterNow() {
        let task = support.task(time: "01:00", timeZoneID: "Asia/Shanghai")
        XCTAssertEqual(
            ScheduledTaskSchedule.nextFireDate(for: task, after: support.date(2026, 12, 27, 0, 30)),
            support.date(2026, 12, 27, 1, 0)
        )
        // Exactly on the fire minute: the next one is tomorrow.
        XCTAssertEqual(
            ScheduledTaskSchedule.nextFireDate(for: task, after: support.date(2026, 12, 27, 1, 0)),
            support.date(2026, 12, 28, 1, 0)
        )
        // 2026-12-26 17:30 UTC is 2026-12-27 01:30 in Shanghai: already past today's 01:00.
        XCTAssertEqual(
            ScheduledTaskSchedule.nextFireDate(
                for: task,
                after: support.date(2026, 12, 26, 17, 30, timeZone: "UTC")
            ),
            support.date(2026, 12, 28, 1, 0)
        )
        // 17:00 UTC = 01:00 Shanghai exactly: tomorrow.
        XCTAssertEqual(
            ScheduledTaskSchedule.nextFireDate(
                for: task,
                after: support.date(2026, 12, 26, 16, 30, timeZone: "UTC")
            ),
            support.date(2026, 12, 27, 1, 0)
        )
    }

    func testNextFireWeeklyHonoursWeekday() {
        // 2026-01-05 is a Monday.
        let task = support.task(
            frequency: .weekly,
            time: "09:30",
            weekday: 2,
            timeZoneID: "UTC"
        )
        XCTAssertEqual(
            ScheduledTaskSchedule.nextFireDate(
                for: task,
                after: support.date(2026, 1, 5, 8, 0, timeZone: "UTC")
            ),
            support.date(2026, 1, 5, 9, 30, timeZone: "UTC")
        )
        let mondayFire = support.date(2026, 1, 5, 9, 30, timeZone: "UTC")
        XCTAssertEqual(
            ScheduledTaskSchedule.nextFireDate(for: task, after: mondayFire),
            support.date(2026, 1, 12, 9, 30, timeZone: "UTC")
        )
        let noWeekday = support.task(frequency: .weekly, time: "09:30", timeZoneID: "UTC")
        XCTAssertNil(ScheduledTaskSchedule.nextFireDate(for: noWeekday, after: mondayFire))
        let badWeekday = support.task(frequency: .weekly, time: "09:30", weekday: 0, timeZoneID: "UTC")
        XCTAssertNil(ScheduledTaskSchedule.nextFireDate(for: badWeekday, after: mondayFire))
    }

    func testNextFireOnceOnlyFiresInTheFuture() {
        let task = support.task(
            frequency: .once,
            time: "03:00",
            date: "2026-06-15",
            timeZoneID: "Asia/Shanghai"
        )
        XCTAssertEqual(
            ScheduledTaskSchedule.nextFireDate(for: task, after: support.date(2026, 6, 14, 12, 0)),
            support.date(2026, 6, 15, 3, 0)
        )
        XCTAssertNil(ScheduledTaskSchedule.nextFireDate(for: task, after: support.date(2026, 6, 15, 3, 0)))
        XCTAssertNil(ScheduledTaskSchedule.nextFireDate(for: task, after: support.date(2026, 6, 16, 0, 0)))

        let impossible = support.task(frequency: .once, time: "03:00", date: "2026-02-30")
        XCTAssertNil(ScheduledTaskSchedule.nextFireDate(for: impossible, after: support.date(2026, 2, 1, 0, 0)))
        let missingDate = support.task(frequency: .once, time: "03:00")
        XCTAssertNil(ScheduledTaskSchedule.nextFireDate(for: missingDate, after: support.date(2026, 2, 1, 0, 0)))
        let badTime = support.task(time: "25:00")
        XCTAssertNil(ScheduledTaskSchedule.nextFireDate(for: badTime, after: support.date(2026, 2, 1, 0, 0)))
    }

    func testParseDateRejectsImpossibleDays() {
        let calendar = ScheduledTaskSchedule.calendar(for: "UTC")
        XCTAssertNotNil(ScheduledTaskSchedule.parseDate("2026-12-27", calendar: calendar))
        XCTAssertNotNil(ScheduledTaskSchedule.parseDate("2024-02-29", calendar: calendar))
        XCTAssertNil(ScheduledTaskSchedule.parseDate("2026-02-29", calendar: calendar))
        XCTAssertNil(ScheduledTaskSchedule.parseDate("2026-13-01", calendar: calendar))
        XCTAssertNil(ScheduledTaskSchedule.parseDate("2026-04-31", calendar: calendar))
        XCTAssertNil(ScheduledTaskSchedule.parseDate("yesterday", calendar: calendar))
        XCTAssertEqual(
            ScheduledTaskSchedule.dateString(from: support.date(2026, 12, 27, 0, 30), calendar: calendar),
            "2026-12-26"
        )
    }

    func testDueOccurrencePicksTheLatestFireInsideTheInterval() {
        let task = support.task(time: "01:00", timeZoneID: "Asia/Shanghai")
        let wide = DateInterval(
            start: support.date(2026, 12, 24, 0, 0),
            end: support.date(2026, 12, 27, 12, 0)
        )
        XCTAssertEqual(
            ScheduledTaskSchedule.dueOccurrence(for: task, in: wide),
            support.date(2026, 12, 27, 1, 0)
        )
        // After today's fire: nothing more until tomorrow.
        let quiet = DateInterval(
            start: support.date(2026, 12, 27, 1, 0),
            end: support.date(2026, 12, 27, 12, 0)
        )
        XCTAssertNil(ScheduledTaskSchedule.dueOccurrence(for: task, in: quiet))
        let empty = DateInterval(start: support.date(2026, 12, 27, 2, 0), duration: 0)
        XCTAssertNil(ScheduledTaskSchedule.dueOccurrence(for: task, in: empty))
    }

    func testOccurrenceLookbackAndKey() {
        let task = support.task(time: "01:00", timeZoneID: "Asia/Shanghai")
        XCTAssertEqual(
            ScheduledTaskSchedule.occurrence(around: support.date(2026, 12, 27, 1, 0, second: 30), for: task),
            support.date(2026, 12, 27, 1, 0)
        )
        XCTAssertEqual(
            ScheduledTaskSchedule.occurrence(around: support.date(2026, 12, 27, 1, 29), for: task),
            support.date(2026, 12, 27, 1, 0),
            "a late callback inside the 30 minute lookback still maps to the scheduled minute"
        )
        XCTAssertNil(ScheduledTaskSchedule.occurrence(around: support.date(2026, 12, 27, 3, 0), for: task))

        let instant = support.date(2026, 12, 26, 17, 30, timeZone: "UTC") // 12-27 01:30 Shanghai
        XCTAssertEqual(
            ScheduledTaskSchedule.occurrenceKey(for: task, at: instant),
            "\(task.id.uuidString)@20261227-0130"
        )
    }

    func testUpcomingAndNextFireSortEnabledRulesOnly() {
        let now = support.date(2026, 12, 27, 7, 0)
        let later = support.task(name: "A", time: "09:00")
        let sooner = support.task(name: "D", time: "08:30")
        let paused = support.task(name: "B", enabled: false, time: "08:00")
        let past = support.task(frequency: .once, time: "08:15", date: "2026-12-26")
        let pool = [later, paused, past, sooner]

        let upcoming = ScheduledTaskSchedule.upcoming(tasks: pool, after: now)
        XCTAssertEqual(upcoming.map(\.task.id), [sooner.id, later.id])
        XCTAssertEqual(
            upcoming.map(\.date),
            [support.date(2026, 12, 27, 8, 30), support.date(2026, 12, 27, 9, 0)]
        )
        XCTAssertEqual(
            ScheduledTaskSchedule.upcoming(tasks: [later, sooner], after: now, limit: 1).map(\.task.id),
            [sooner.id]
        )
        XCTAssertEqual(ScheduledTaskSchedule.nextFire(for: pool, after: now)?.task.id, sooner.id)
        XCTAssertNil(ScheduledTaskSchedule.nextFire(for: [paused, past], after: now))
    }

    func testTimeZoneCandidatesAreOrderedAndDeduplicated() {
        let candidates = ScheduledTaskSchedule.timeZoneCandidates(current: "Europe/London")
        XCTAssertEqual(candidates.first, "Asia/Shanghai")
        XCTAssertTrue(candidates.contains("UTC"))
        XCTAssertTrue(candidates.contains("America/Los_Angeles"))
        XCTAssertTrue(candidates.contains("Europe/London"))
        XCTAssertEqual(Set(candidates).count, candidates.count)

        let shanghai = ScheduledTaskSchedule.timeZoneCandidates(current: "Asia/Shanghai")
        XCTAssertEqual(shanghai.filter { $0 == "Asia/Shanghai" }.count, 1)
        XCTAssertEqual(Set(shanghai).count, shanghai.count)
        // Unknown identifiers fall back to the system zone rather than crashing.
        XCTAssertEqual(ScheduledTaskSchedule.timeZone(for: "Mars/Olympus"), .current)
    }
}

// MARK: - Variables

final class ScheduledTaskVariablesTests: XCTestCase {
    func testBuiltInVariablesResolveInTheRulesTimeZone() {
        let task = ScheduledTask(
            name: " Morning ",
            timeZoneID: "Asia/Shanghai",
            folder: "/tmp/ygbx-proj",
            taskId: "tid-1"
        )
        // 2026-12-26 17:05 UTC = 2026-12-27 01:05 Shanghai.
        let instant = ScheduledTaskTestSupport.date(2026, 12, 26, 17, 5, timeZone: "UTC")
        let values = ScheduledTaskVariables.values(for: task, at: instant)
        XCTAssertEqual(values["date"], "2026-12-27")
        XCTAssertEqual(values["time"], "01:05")
        XCTAssertEqual(values["datetime"], "2026-12-27 01:05")
        XCTAssertEqual(values["rule"], "Morning")
        XCTAssertEqual(values["folder"], "/tmp/ygbx-proj")
        XCTAssertEqual(values["task"], "tid-1")
        XCTAssertEqual(ScheduledTaskVariables.builtInNames.count, 6)

        XCTAssertEqual(
            ScheduledTaskVariables.resolve("{{date}} {{time}} {{rule}} / {{folder}}", task: task, at: instant),
            "2026-12-27 01:05 Morning / /tmp/ygbx-proj"
        )
        XCTAssertEqual(
            ScheduledTaskVariables.resolve("echo {{who}}", task: task, at: instant),
            "echo {{who}}",
            "unknown placeholders stay literal for the validator to flag"
        )
        XCTAssertEqual(
            ScheduledTaskVariables.resolve("echo {{enter}}{{tab}}", task: task, at: instant),
            "echo {{enter}}{{tab}}",
            "key tokens are left for the delivery layer"
        )
    }

    func testUtcRuleDatesDifferFromShanghaiOnTheSameInstant() {
        let task = ScheduledTask(name: "UTC rule", timeZoneID: "UTC")
        // 2026-12-26 23:30 UTC is already 2026-12-27 07:30 in Shanghai.
        let instant = ScheduledTaskTestSupport.date(2026, 12, 26, 23, 30, timeZone: "UTC")
        let values = ScheduledTaskVariables.values(for: task, at: instant)
        XCTAssertEqual(values["date"], "2026-12-26")
        XCTAssertEqual(values["time"], "23:30")
    }

    func testUnresolvedNamesIgnoreBuiltInsAndKeyTokens() {
        let task = ScheduledTask(name: "Morning", folder: "/tmp/p")
        let instant = ScheduledTaskTestSupport.date(2026, 12, 27, 1, 0)
        XCTAssertEqual(
            ScheduledTaskVariables.unresolvedNames(
                in: "echo {{date}} {{enter}} {{who}} {{what:1}}",
                task: task,
                at: instant
            ),
            ["who", "what"]
        )
        XCTAssertTrue(
            ScheduledTaskVariables.unresolvedNames(
                in: "echo {{datetime}} {{rule}} {{folder}} {{task}}",
                task: task,
                at: instant
            ).isEmpty
        )
    }
}

// MARK: - Validator

@MainActor
final class ScheduledTaskValidatorTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    func testValidTaskPasses() {
        let task = support.task()
        XCTAssertEqual(ScheduledTaskValidator.validate(task), [])
        XCTAssertEqual(ScheduledTaskValidator.validate(task, agentIDs: ["claude-code"]), [])
        XCTAssertEqual(ScheduledTaskValidator.validate(task, now: support.date(2026, 12, 27, 1, 0)), [])
    }

    func testNameTimeAndZoneValidation() {
        XCTAssertEqual(ScheduledTaskValidator.validate(support.task(name: "   ")), [.emptyName])
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(time: "25:00")),
            [.invalidTime("25:00")]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(time: "9:5")),
            [.invalidTime("9:5")]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(timeZoneID: "Mars/Olympus")),
            [.invalidTimeZone("Mars/Olympus")]
        )
    }

    func testWeeklyAndOnceNeedTheirDateParts() {
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .weekly, weekday: nil)),
            [.missingWeekday]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .weekly, weekday: 0)),
            [.invalidWeekday(0)]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .weekly, weekday: 8)),
            [.invalidWeekday(8)]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .weekly, weekday: 2)),
            []
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .once, date: nil)),
            [.missingDate]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .once, date: "  ")),
            [.missingDate]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .once, date: "2026-02-30")),
            [.invalidDate("2026-02-30")]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(frequency: .once, date: "2026-12-27")),
            []
        )
    }

    func testContentValidation() {
        XCTAssertEqual(ScheduledTaskValidator.validate(support.task(content: "   ")), [.emptyContent])
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(content: "echo a\necho b")),
            [.multilineContent]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(content: String(repeating: "a", count: 4097))),
            [.contentTooLong]
        )
        let invalidKey = ScheduledTaskValidator.validate(support.task(content: "echo {{tab:abc}}"))
        XCTAssertEqual(invalidKey.count, 1)
        guard case .invalidKeyPlan? = invalidKey.first else {
            return XCTFail("expected invalidKeyPlan, got \(invalidKey)")
        }
    }

    func testEnterTokenRequiresAutoSubmit() {
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(content: "echo hi{{enter}}", submit: false)),
            [.enterNotAllowedInFillOnly]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(
                support.task(content: "echo hi{{enter}}", submit: true, confirmed: true)
            ),
            []
        )
    }

    func testUnresolvedVariablesAreReportedAfterBuiltInsResolve() {
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(content: "echo {{who}}")),
            [.unresolvedVariables(["who"])]
        )
        let instant = support.date(2026, 12, 27, 1, 0)
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(content: "echo {{date}} {{folder}}"), now: instant),
            []
        )
    }

    func testAutoSubmitNeedsConfirmationAndPassesTheRiskGate() {
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(content: "echo hi", submit: true, confirmed: false)),
            [.submitRequiresConfirmation]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(
                support.task(content: "rm -rf /", submit: true, confirmed: true)
            ),
            [.riskyCommand("Recursive forced deletion")]
        )
        // The variable is resolved BEFORE the risk scan: `sudo {{rule}}` is still sudo.
        XCTAssertEqual(
            ScheduledTaskValidator.validate(
                support.task(content: "sudo {{rule}}", submit: true, confirmed: true)
            ),
            [.riskyCommand("Runs with administrator privileges")]
        )
        // Fill-only never runs anything, so the risk gate does not apply.
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(content: "sudo ls", submit: false)),
            []
        )
    }

    func testTargetValidation() {
        XCTAssertEqual(ScheduledTaskValidator.validate(support.task(folder: "  ")), [.missingFolder])

        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(launch: .agent, agentId: nil)),
            [.missingAgent]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(launch: .agent, agentId: "  ")),
            [.missingAgent]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(
                support.task(launch: .agent, agentId: "claude-code"),
                agentIDs: ["codex"]
            ),
            [.unknownAgent("claude-code")]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(
                support.task(launch: .agent, agentId: "claude-code"),
                agentIDs: ["claude-code"]
            ),
            []
        )
        // Without a roster the id is only checked for presence.
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(launch: .agent, agentId: "anything")),
            []
        )

        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(target: .task, taskId: "not-a-uuid")),
            [.missingTask]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(target: .task, taskId: "")),
            [.missingTask]
        )
        XCTAssertEqual(
            ScheduledTaskValidator.validate(support.task(target: .task, taskId: UUID().uuidString)),
            []
        )
    }

    func testMessagesAreUserFacingAndLocalized() {
        XCTAssertEqual(
            ScheduledTaskValidationError.emptyName.message,
            YgbxTestCopy.localized("Rule name cannot be empty.")
        )
        XCTAssertEqual(
            ScheduledTaskValidationError.invalidWeekday(9).message,
            YgbxTestCopy.localized("Invalid weekday: %d", 9)
        )
        XCTAssertEqual(
            ScheduledTaskValidationError.unresolvedVariables(["a", "b"]).message,
            YgbxTestCopy.localized("Unresolved variables: %@", "a, b")
        )
        XCTAssertTrue(
            ScheduledTaskValidationError.riskyCommand("Recursive forced deletion").message
                .contains(YgbxTestCopy.localized("Recursive forced deletion"))
        )
    }

    func testPreviewShowsEquivalentCLIInvocation() {
        let folderTask = support.task(folder: "/tmp/ygbx-proj", content: "echo hi")
        let folderLines = ScheduledTaskPreview.lines(for: folderTask)
        XCTAssertEqual(folderLines.count, 3)
        XCTAssertEqual(folderLines[0], "$ ygbx-cli open --cwd /tmp/ygbx-proj -e \"<cmd>\"")
        XCTAssertEqual(
            folderLines[1],
            "  --text \"echo hi\" " + YgbxTestCopy.localized("# fill only, no Return")
        )
        XCTAssertTrue(folderLines[2].contains("StartCalendarInterval daily 01:00 (Asia/Shanghai)"))
        XCTAssertTrue(folderLines[2].contains("wake=yes"))

        let sessionId = UUID().uuidString
        let submitTask = support.task(
            target: .task,
            taskId: sessionId,
            content: "echo hi",
            submit: true,
            wake: false
        )
        let submitLines = ScheduledTaskPreview.lines(for: submitTask)
        XCTAssertEqual(submitLines[0], "$ ygbx-cli send --tab \(sessionId)")
        XCTAssertEqual(submitLines[1], "  --text \"echo hi\" --submit")
        XCTAssertTrue(submitLines[2].contains("wake=no"))

        let blankTask = support.task(target: .task, taskId: "", content: "ls", wake: false)
        XCTAssertEqual(ScheduledTaskPreview.lines(for: blankTask)[0], "$ ygbx-cli send --tab <uuid>")

        let agentTask = support.task(launch: .agent, agentId: "claude-code", content: "ls")
        XCTAssertTrue(ScheduledTaskPreview.lines(for: agentTask)[0].contains("--agent claude-code"))
        let unnamedAgent = support.task(launch: .agent, agentId: nil, content: "ls")
        XCTAssertTrue(ScheduledTaskPreview.lines(for: unnamedAgent)[0].contains("--agent <template>"))

        let longContent = String(repeating: "x", count: 60)
        let longLines = ScheduledTaskPreview.lines(for: support.task(content: longContent))
        XCTAssertTrue(longLines[1].contains(String(repeating: "x", count: 46) + "…"))
        XCTAssertFalse(longLines[1].contains(String(repeating: "x", count: 47)))
    }
}

// MARK: - Store

@MainActor
final class ScheduledTaskStoreTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    func testAddUpdateRemoveAndChangeCallbacks() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        var changes = 0
        store.onChange = { changes += 1 }

        let saved = try XCTUnwrap(store.add(support.task()))
        XCTAssertEqual(store.tasks.map(\.id), [saved.id])
        XCTAssertEqual(store.task(id: saved.id)?.name, saved.name)
        XCTAssertEqual(changes, 1)

        var edited = saved
        edited.name = "Renamed"
        store.update(edited)
        XCTAssertEqual(store.task(id: saved.id)?.name, "Renamed")
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(store.task(id: saved.id)?.updatedAt),
            saved.updatedAt
        )
        XCTAssertEqual(changes, 2)

        store.recordRun(
            taskId: saved.id,
            outcome: .failed,
            message: "boom",
            alertKind: .failed,
            alertReason: "boom"
        )
        XCTAssertEqual(changes, 3)

        let alert = try XCTUnwrap(store.alert(for: saved.id))
        store.removeAlert(id: alert.id)
        XCTAssertEqual(changes, 4)

        store.removeAllAlerts()
        XCTAssertEqual(changes, 4, "clearing an empty alert list is a no-op")

        store.recordRun(
            taskId: saved.id,
            outcome: .failed,
            message: "boom again",
            alertKind: .failed,
            alertReason: "boom again"
        )
        XCTAssertEqual(changes, 5)
        store.removeAllAlerts()
        XCTAssertEqual(changes, 6)
        XCTAssertTrue(store.alerts.isEmpty)

        store.remove(id: saved.id)
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertEqual(changes, 7)

        // Unknown ids never notify.
        store.update(ScheduledTask(id: UUID()))
        store.remove(id: UUID())
        store.recordRun(taskId: UUID(), outcome: .failed, message: "orphan")
        XCTAssertEqual(changes, 7)
        // The occurrence ledger persists without firing the launchd sync hook.
        XCTAssertTrue(store.claimOccurrence("k", at: Date()))
        XCTAssertEqual(changes, 7)
    }

    func testAddRespectsTheCap() {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        for index in 0..<ScheduledTaskStore.cap {
            XCTAssertNotNil(store.add(support.task(name: "Rule \(index)")))
        }
        XCTAssertEqual(store.tasks.count, ScheduledTaskStore.cap)
        XCTAssertNil(store.add(support.task(name: "One too many")))
        XCTAssertEqual(store.tasks.count, ScheduledTaskStore.cap)
    }

    func testUpdateTruncatesHistoryToTheLimit() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        var task = support.task()
        task.history = (0..<25).map { ScheduledTaskRun(outcome: .delivered, message: "m\($0)") }
        let saved = try XCTUnwrap(store.add(task))
        XCTAssertEqual(store.task(id: saved.id)?.history.count, 25, "add keeps what it was given")

        store.update(saved)
        XCTAssertEqual(store.task(id: saved.id)?.history.count, ScheduledTaskStore.historyLimit)
    }

    func testRecordRunHistoryAlertsAndClearing() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let saved = try XCTUnwrap(store.add(support.task()))
        let t1 = support.date(2026, 12, 27, 1, 0)
        let t2 = support.date(2026, 12, 27, 1, 1)
        let t3 = support.date(2026, 12, 27, 1, 2)
        let t4 = support.date(2026, 12, 27, 1, 3)

        store.recordRun(
            taskId: saved.id,
            outcome: .failed,
            message: "boom",
            at: t1,
            alertKind: .failed,
            alertReason: "why"
        )
        let alert = try XCTUnwrap(store.alert(for: saved.id))
        XCTAssertEqual(alert.kind, .failed)
        XCTAssertEqual(alert.reason, "why")
        XCTAssertEqual(alert.time, t1)
        XCTAssertEqual(store.failedAlertCount, 1)
        XCTAssertEqual(store.missedAlertCount, 0)
        XCTAssertEqual(store.pendingAlertCount, 1)
        XCTAssertEqual(store.tasks.first?.history.first?.message, "boom")
        XCTAssertEqual(store.tasks.first?.history.first?.at, t1)

        // A trial run only records history.
        store.recordRun(taskId: saved.id, outcome: .trial, message: "trial", at: t2, clearsAlerts: false)
        XCTAssertEqual(store.pendingAlertCount, 1)
        XCTAssertEqual(store.tasks.first?.history.map(\.outcome), [.trial, .failed])

        // A later success clears the alert; history stays newest-first.
        store.recordRun(taskId: saved.id, outcome: .delivered, message: "ok", at: t3)
        XCTAssertEqual(store.pendingAlertCount, 0)
        XCTAssertEqual(store.tasks.first?.history.map(\.outcome), [.delivered, .trial, .failed])

        // A failure of a different kind replaces the rule's alert.
        store.recordRun(
            taskId: saved.id,
            outcome: .skipped,
            message: "busy",
            at: t4,
            alertKind: .missed,
            alertReason: "busy"
        )
        XCTAssertEqual(store.pendingAlertCount, 1, "one rule keeps only its newest alert")
        XCTAssertEqual(store.alert(for: saved.id)?.kind, .missed)
        XCTAssertEqual(store.missedAlertCount, 1)
        XCTAssertEqual(store.failedAlertCount, 0)
    }

    func testRecordRunTrimsHistory() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let saved = try XCTUnwrap(store.add(support.task()))
        for index in 0..<25 {
            store.recordRun(taskId: saved.id, outcome: .delivered, message: "m\(index)")
        }
        let history = try XCTUnwrap(store.task(id: saved.id)?.history)
        XCTAssertEqual(history.count, ScheduledTaskStore.historyLimit)
        XCTAssertEqual(history.first?.message, "m24")
        XCTAssertEqual(history.last?.message, "m5")
    }

    func testRemovingARuleClearsItsAlertsOnly() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let first = try XCTUnwrap(store.add(support.task(name: "A")))
        let second = try XCTUnwrap(store.add(support.task(name: "B")))
        store.recordRun(taskId: first.id, outcome: .failed, message: "a", alertKind: .failed)
        store.recordRun(taskId: second.id, outcome: .failed, message: "b", alertKind: .failed)
        XCTAssertEqual(store.pendingAlertCount, 2)

        let firstAlert = try XCTUnwrap(store.alert(for: first.id))
        store.removeAlert(id: firstAlert.id)
        XCTAssertEqual(store.pendingAlertCount, 1)
        XCTAssertNil(store.alert(for: first.id))
        store.removeAlert(id: UUID())
        XCTAssertEqual(store.pendingAlertCount, 1)

        store.remove(id: second.id)
        XCTAssertNil(store.task(id: second.id))
        XCTAssertEqual(store.pendingAlertCount, 0)
    }

    func testClaimOccurrenceDeduplicates() {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let now = Date()
        XCTAssertTrue(store.claimOccurrence("k1", at: now))
        XCTAssertFalse(store.claimOccurrence("k1", at: now))
        XCTAssertTrue(store.hasFired(occurrenceKey: "k1"))
        XCTAssertFalse(store.hasFired(occurrenceKey: "k2"))
        XCTAssertTrue(store.claimOccurrence("k2", at: now))
        XCTAssertTrue(store.hasFired(occurrenceKey: "k2"))
    }

    func testPersistenceRoundTripAndPermissions() throws {
        let url = support.tempFileURL()
        let first = ScheduledTaskStore(fileURL: url)
        let saved = try XCTUnwrap(first.add(support.task(content: "deploy {{date}}")))
        XCTAssertTrue(first.claimOccurrence("key-1", at: Date(timeIntervalSince1970: 1_770_000_000)))
        first.recordRun(
            taskId: saved.id,
            outcome: .skipped,
            message: "busy",
            alertKind: .missed,
            alertReason: "busy"
        )

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue, 0o600)

        let second = ScheduledTaskStore(fileURL: url)
        XCTAssertEqual(second.tasks.map(\.id), [saved.id])
        XCTAssertEqual(second.tasks.first?.name, saved.name)
        XCTAssertEqual(second.tasks.first?.content, "deploy {{date}}")
        XCTAssertEqual(second.tasks.first?.history.first?.outcome, .skipped)
        XCTAssertEqual(second.alerts.count, 1)
        XCTAssertEqual(second.alerts.first?.kind, .missed)
        XCTAssertEqual(second.alerts.first?.ruleId, saved.id)
        XCTAssertTrue(second.hasFired(occurrenceKey: "key-1"))
        XCTAssertFalse(second.hasFired(occurrenceKey: "key-2"))
    }

    func testCorruptFileIsBackedUpAndReset() throws {
        let url = support.tempFileURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not json at all".utf8).write(to: url)

        let store = ScheduledTaskStore(fileURL: url)
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertTrue(store.alerts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let siblings = try FileManager.default.contentsOfDirectory(
            atPath: url.deletingLastPathComponent().path
        )
        XCTAssertTrue(
            siblings.contains { $0.hasPrefix("scheduled-tasks.json.corrupt-") },
            "the user's hand-edited file must survive as a backup: \(siblings)"
        )
    }

    func testTasksForFolderUsesTheSharedIndex() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let folderTask = try XCTUnwrap(store.add(support.task(folder: "/tmp/ygbx-proj")))
        let sessionId = UUID()
        let injected = try XCTUnwrap(store.add(support.task(
            name: "Inject",
            target: .task,
            taskId: sessionId.uuidString
        )))
        _ = try XCTUnwrap(store.add(support.task(name: "Other", folder: "/tmp/ygbx-other")))

        let matched = store.tasks(forFolder: "/tmp/ygbx-proj/", sessionIds: [sessionId])
        XCTAssertEqual(Set(matched.map(\.id)), [folderTask.id, injected.id])
    }
}

// MARK: - LaunchAgent

final class ScheduledTaskLaunchAgentTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    func testFoundationalWeekdayConvertsToLaunchdWeekday() {
        // Foundation: 1 = Sunday … 7 = Saturday. launchd: 0 (or 7) = Sunday, 1 = Monday … 6 = Saturday.
        XCTAssertEqual(ScheduledTaskLaunchAgent.launchdWeekday(foundationWeekday: 1), 0)
        XCTAssertEqual(ScheduledTaskLaunchAgent.launchdWeekday(foundationWeekday: 2), 1)
        XCTAssertEqual(ScheduledTaskLaunchAgent.launchdWeekday(foundationWeekday: 7), 6)
    }

    func testStartCalendarIntervalForEachFrequency() {
        let daily = support.task(time: "01:00")
        XCTAssertEqual(
            ScheduledTaskLaunchAgent.startCalendarInterval(for: daily),
            ["Hour": 1, "Minute": 0]
        )
        let weekly = support.task(frequency: .weekly, time: "09:30", weekday: 2)
        XCTAssertEqual(
            ScheduledTaskLaunchAgent.startCalendarInterval(for: weekly),
            ["Hour": 9, "Minute": 30, "Weekday": 1]
        )
        let sunday = support.task(frequency: .weekly, time: "09:30", weekday: 1)
        XCTAssertEqual(ScheduledTaskLaunchAgent.startCalendarInterval(for: sunday)?["Weekday"], 0)
        XCTAssertNil(ScheduledTaskLaunchAgent.startCalendarInterval(
            for: support.task(frequency: .weekly, time: "09:30", weekday: nil)
        ))
        let once = support.task(frequency: .once, time: "08:45", date: "2026-06-15")
        XCTAssertEqual(
            ScheduledTaskLaunchAgent.startCalendarInterval(for: once),
            ["Month": 6, "Day": 15, "Hour": 8, "Minute": 45]
        )
        XCTAssertNil(ScheduledTaskLaunchAgent.startCalendarInterval(
            for: support.task(frequency: .once, time: "08:45", date: "2026-06-31")
        ))
        XCTAssertNil(ScheduledTaskLaunchAgent.startCalendarInterval(for: support.task(time: "25:00")))
    }

    func testPlistContents() throws {
        let task = support.task(time: "01:00", wake: true)
        let plist = try XCTUnwrap(
            ScheduledTaskLaunchAgent.plist(for: task, cliPath: "/bin/ygbx-cli", logDirectory: "/tmp/ygbx-logs")
        )
        let label = "com.yguangbxiu.cli.schedule." + task.id.uuidString.lowercased()
        XCTAssertEqual(plist["Label"] as? String, label)
        XCTAssertEqual(
            plist["ProgramArguments"] as? [String],
            ["/bin/ygbx-cli", "scheduled-run", "--id", task.id.uuidString]
        )
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, false)
        XCTAssertEqual(plist["StartCalendarInterval"] as? [String: Int], ["Hour": 1, "Minute": 0])
        let env = try XCTUnwrap(plist["EnvironmentVariables"] as? [String: String])
        XCTAssertEqual(env["YGBX_SCHEDULE_WAKE"], "1")
        XCTAssertEqual(env["YGBX_SCHEDULE_RULE"], task.id.uuidString)
        let logPath = "/tmp/ygbx-logs/schedule-\(task.id.uuidString.prefix(8).lowercased()).log"
        XCTAssertEqual(plist["StandardOutPath"] as? String, logPath)
        XCTAssertEqual(plist["StandardErrorPath"] as? String, logPath)

        let quiet = support.task(time: "01:00", wake: false)
        let quietPlist = try XCTUnwrap(ScheduledTaskLaunchAgent.plist(for: quiet, cliPath: "/bin/ygbx-cli"))
        XCTAssertEqual((quietPlist["EnvironmentVariables"] as? [String: String])?["YGBX_SCHEDULE_WAKE"], "0")
        XCTAssertNil(quietPlist["StandardOutPath"])
        XCTAssertNil(quietPlist["StandardErrorPath"])
    }

    func testPlistDataIsParseableAndRefusesInvalidTasks() throws {
        let task = support.task()
        let xml = try XCTUnwrap(
            ScheduledTaskLaunchAgent.plistData(for: task, cliPath: "/bin/ygbx-cli")
        )
        let parsed = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(parsed["Label"] as? String, ScheduledTaskLaunchAgent.label(for: task.id))

        let binary = try XCTUnwrap(
            ScheduledTaskLaunchAgent.plistData(for: task, cliPath: "/bin/ygbx-cli", format: .binary)
        )
        XCTAssertNotNil(
            try PropertyListSerialization.propertyList(from: binary, options: [], format: nil) as? [String: Any]
        )
        XCTAssertNil(
            ScheduledTaskLaunchAgent.plistData(
                for: support.task(frequency: .weekly, weekday: nil),
                cliPath: "/bin/ygbx-cli"
            )
        )
    }
}

// MARK: - Scheduler

@MainActor
private final class SchedulerProbe {
    var now = ScheduledTaskTestSupport.date(2026, 12, 27, 1, 0)
    var delivered: [(text: String, session: Session)] = []
    var opened: [ScheduledTask] = []
    var notified: [(task: ScheduledTask, title: String, body: String)] = []
    var synced: [[ScheduledTask]] = []
    var slept = 0
    var sleepHook: (() -> Void)?
    var deliverResult = true
    var folderSession: Session?
    var foundSession: Session?
    var state: AgentMonitor.State = .idle
    var canType = true
}

@MainActor
private func makeScheduler(
    store: ScheduledTaskStore,
    probe: SchedulerProbe,
    gateTimeout: TimeInterval = 0,
    pollInterval: TimeInterval = 0.01,
    spawnGrace: TimeInterval = 0,
    resolveTemplate: (@MainActor (ScheduledTask) -> AgentTemplate?)? = nil
) -> ScheduledTaskScheduler {
    let environment = ScheduledTaskScheduler.Environment(
        findSession: { _ in probe.foundSession },
        openFolderTab: { task in
            probe.opened.append(task)
            return probe.folderSession
        },
        sessionState: { _ in probe.state },
        canType: { _ in probe.canType },
        deliver: { text, session in
            probe.delivered.append((text, session))
            return probe.deliverResult
        },
        resolveTemplate: resolveTemplate ?? { _ in .terminal },
        now: { probe.now },
        sleep: { _ in
            probe.slept += 1
            probe.sleepHook?()
            await Task.yield()
        },
        notify: { task, title, body in
            probe.notified.append((task, title, body))
        },
        syncLaunchAgents: { tasks in probe.synced.append(tasks) },
        gateTimeout: gateTimeout,
        pollInterval: pollInterval,
        spawnGrace: spawnGrace
    )
    return ScheduledTaskScheduler(store: store, environment: environment)
}

@MainActor
final class ScheduledTaskSchedulerTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    // MARK: perform

    func testPerformFolderTargetDeliversFillOnly() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .delivered)
        XCTAssertEqual(run.message, YgbxTestCopy.localized("Filled the input line"))
        XCTAssertEqual(probe.opened.map(\.id), [task.id])
        XCTAssertEqual(probe.delivered.map(\.text), ["echo hello"])
        XCTAssertEqual(probe.delivered.first?.session.id, session.id)
        XCTAssertEqual(store.task(id: task.id)?.history.first?.outcome, .delivered)
        XCTAssertEqual(store.task(id: task.id)?.history.first?.message, run.message)
        XCTAssertTrue(store.alerts.isEmpty)
        XCTAssertEqual(probe.notified.count, 1)
        XCTAssertEqual(
            probe.notified.first?.title,
            YgbxTestCopy.localized("Scheduled task") + " · Morning briefing"
        )
        XCTAssertEqual(probe.notified.first?.body, run.message)
    }

    func testPerformSubmitAppendsEnterExactlyOnce() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)

        let task = support.task(content: "echo hello", submit: true, confirmed: true)
        store.add(task)
        let submitted = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(submitted.outcome, .submitted)
        XCTAssertEqual(submitted.message, YgbxTestCopy.localized("Submitted"))
        XCTAssertEqual(probe.delivered.map(\.text), ["echo hello{{enter}}"])
        XCTAssertTrue(store.alerts.isEmpty)

        // An explicit {{enter}} in the content is not doubled.
        let explicit = support.task(content: "echo other{{enter}}", submit: true, confirmed: true)
        store.add(explicit)
        _ = await scheduler.perform(task: explicit, trial: false, occurrence: probe.now)
        XCTAssertEqual(probe.delivered.last?.text, "echo other{{enter}}")
    }

    func testPerformTaskTargetMissingFailsWithAlert() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(target: .task, taskId: UUID().uuidString)
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .failed)
        XCTAssertEqual(
            run.message,
            YgbxTestCopy.localized("Target task is closed; injection refused — switch the target to a folder if needed")
        )
        let alert = store.alert(for: task.id)
        XCTAssertEqual(alert?.kind, .failed)
        XCTAssertEqual(alert?.reason, run.message)
        XCTAssertEqual(store.task(id: task.id)?.history.first?.outcome, .failed)
        XCTAssertTrue(probe.delivered.isEmpty)
        XCTAssertEqual(probe.notified.count, 1)
    }

    func testPerformTaskTargetResolvesVariablesInRuleZone() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.foundSession = session
        probe.now = support.date(2026, 12, 27, 1, 5)
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(
            target: .task,
            taskId: session.id.uuidString,
            content: "echo {{date}} {{time}} {{rule}}"
        )
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .delivered)
        XCTAssertEqual(probe.delivered.map(\.text), ["echo 2026-12-27 01:05 Morning briefing"])
        XCTAssertTrue(probe.opened.isEmpty, "an existing-task target must not open a new tab")
    }

    func testPerformFolderOpenFailureRecordsAlert() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()   // folderSession stays nil
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .failed)
        XCTAssertEqual(
            run.message,
            YgbxTestCopy.localized("Could not open a task in the target folder — directory missing or no window available")
        )
        XCTAssertEqual(store.alert(for: task.id)?.kind, .failed)
        XCTAssertTrue(probe.delivered.isEmpty)
    }

    func testPerformIdleGateTimesOutAsSkipped() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        probe.state = .running
        let scheduler = makeScheduler(
            store: store,
            probe: probe,
            gateTimeout: 0.05,
            pollInterval: 0.01
        )
        let task = support.task(gate: .idle)
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .skipped)
        XCTAssertEqual(
            run.message,
            YgbxTestCopy.localized("Target stayed busy until the wait timed out — skipped this run (no quota consumed)")
        )
        XCTAssertEqual(store.alert(for: task.id)?.kind, .missed)
        XCTAssertEqual(probe.slept, 4)
        XCTAssertTrue(probe.delivered.isEmpty)
        XCTAssertEqual(probe.notified.count, 1)
        XCTAssertEqual(store.task(id: task.id)?.history.first?.outcome, .skipped)
    }

    func testPerformIdleGateWaitsUntilTheTargetIsFree() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        probe.state = .attention
        probe.sleepHook = { probe.state = .idle }
        let scheduler = makeScheduler(
            store: store,
            probe: probe,
            gateTimeout: 0.05,
            pollInterval: 0.01
        )
        let task = support.task(gate: .idle)
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .delivered)
        XCTAssertEqual(probe.slept, 1)
        XCTAssertTrue(store.alerts.isEmpty)
        XCTAssertEqual(probe.delivered.map(\.text), ["echo hello"])
    }

    func testPerformAnyGateSkipsWithoutWaiting() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        probe.state = .running
        let scheduler = makeScheduler(store: store, probe: probe, gateTimeout: 5, spawnGrace: 0)
        let task = support.task(gate: .any)
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .skipped)
        XCTAssertEqual(
            run.message,
            YgbxTestCopy.localized("Target is busy — skipped this run (no quota consumed)")
        )
        XCTAssertEqual(store.alert(for: task.id)?.kind, .missed)
        XCTAssertEqual(probe.slept, 0)
        XCTAssertTrue(probe.delivered.isEmpty)
        XCTAssertEqual(probe.notified.count, 1)
    }

    func testPerformFailedStateIsStillReadyAndCanTypeIsHonoured() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        probe.state = .failed
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(gate: .any)
        store.add(task)

        let delivered = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(delivered.outcome, .delivered, "a non-zero exit code belongs to the last command, not the prompt")

        probe.canType = false
        let refused = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(refused.outcome, .skipped)
        XCTAssertEqual(probe.delivered.count, 1, "the second run never reached delivery")
    }

    func testPerformDeliveryRefusalRecordsFailedAlert() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        probe.deliverResult = false
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .failed)
        XCTAssertEqual(
            run.message,
            YgbxTestCopy.localized("Injection was refused — the terminal could not accept input")
        )
        XCTAssertEqual(store.alert(for: task.id)?.kind, .failed)
        XCTAssertEqual(probe.delivered.count, 1)
        XCTAssertEqual(probe.notified.count, 1)
    }

    func testPerformInvalidRuleRecordsFailedAlertForRealRuns() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(name: "   ")
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .failed)
        XCTAssertEqual(run.message, YgbxTestCopy.localized("Rule name cannot be empty."))
        XCTAssertEqual(store.alert(for: task.id)?.kind, .failed)
        XCTAssertEqual(store.alert(for: task.id)?.reason, run.message)
        XCTAssertTrue(probe.delivered.isEmpty)
        XCTAssertTrue(probe.opened.isEmpty)
    }

    func testPerformTrialFailureLeavesAlertsAndNotificationsAlone() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(name: "   ")
        store.add(task)
        store.recordRun(
            taskId: task.id,
            outcome: .failed,
            message: "old failure",
            alertKind: .failed,
            alertReason: "old failure"
        )

        let trial = await scheduler.perform(task: task, trial: true, occurrence: probe.now)
        XCTAssertEqual(trial.outcome, .failed)
        XCTAssertEqual(store.alert(for: task.id)?.reason, "old failure")
        XCTAssertEqual(store.task(id: task.id)?.history.first?.outcome, .failed)
        XCTAssertTrue(probe.notified.isEmpty)
        XCTAssertTrue(probe.delivered.isEmpty)
    }

    // MARK: trial

    func testRunTrialForcesFillOnlyAndLeavesAlertsAlone() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        // submit is on but unconfirmed: only trialCopy (submit off) validates.
        let task = support.task(content: "echo hi{{enter}}", submit: true, confirmed: false)
        store.add(task)
        store.recordRun(
            taskId: task.id,
            outcome: .failed,
            message: "past failure",
            alertKind: .failed,
            alertReason: "past failure"
        )

        let run = await withCheckedContinuation { (continuation: CheckedContinuation<ScheduledTaskRun?, Never>) in
            scheduler.runTrial(task) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(run?.outcome, .trial)
        XCTAssertEqual(run?.message, YgbxTestCopy.localized("Filled the input line (not submitted)"))
        XCTAssertEqual(probe.delivered.map(\.text), ["echo hi"], "trial strips {{enter}} and never submits")
        XCTAssertEqual(store.alert(for: task.id)?.reason, "past failure")
        XCTAssertEqual(store.task(id: task.id)?.history.first?.outcome, .trial)
        XCTAssertTrue(probe.notified.isEmpty, "trial runs stay silent")
    }

    func testRunTrialRejectsInvalidRuleWithoutRunning() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(name: "   ")
        store.add(task)

        let run = await withCheckedContinuation { (continuation: CheckedContinuation<ScheduledTaskRun?, Never>) in
            scheduler.runTrial(task) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(run)
        XCTAssertTrue(probe.delivered.isEmpty)
        XCTAssertTrue(store.task(id: task.id)?.history.isEmpty == true)
    }

    func testTrialCopyAndDeliveryContentHelpers() {
        let task = support.task(content: "echo hi{{enter}}", submit: true, confirmed: true)
        let copy = ScheduledTaskScheduler.trialCopy(task)
        XCTAssertFalse(copy.submit)
        XCTAssertFalse(copy.confirmed)
        XCTAssertEqual(copy.content, "echo hi")
        XCTAssertEqual(copy.id, task.id)
        XCTAssertTrue(task.submit, "the original rule is untouched")

        XCTAssertEqual(ScheduledTaskScheduler.deliveryContent(resolved: "echo hi", submit: false, trial: false), "echo hi")
        XCTAssertEqual(ScheduledTaskScheduler.deliveryContent(resolved: "echo hi", submit: true, trial: false), "echo hi{{enter}}")
        XCTAssertEqual(
            ScheduledTaskScheduler.deliveryContent(resolved: "echo hi{{enter}}", submit: true, trial: false),
            "echo hi{{enter}}"
        )
        XCTAssertEqual(
            ScheduledTaskScheduler.deliveryContent(resolved: "echo hi{{tab}}{{enter}}", submit: true, trial: false),
            "echo hi{{tab}}{{enter}}"
        )
        XCTAssertEqual(
            ScheduledTaskScheduler.deliveryContent(resolved: "echo hi{{enter}}", submit: true, trial: true),
            "echo hi"
        )
        XCTAssertEqual(
            ScheduledTaskScheduler.deliveryContent(resolved: "echo hi{{enter}}", submit: false, trial: true),
            "echo hi"
        )
        // An unparseable key plan is returned untouched rather than gaining a Return.
        XCTAssertEqual(
            ScheduledTaskScheduler.deliveryContent(resolved: "echo {{enter:2}}", submit: true, trial: false),
            "echo {{enter:2}}"
        )
    }

    // MARK: fire / tick / CLI

    func testFireAcceptsOncePerOccurrenceAndDeliversInBackground() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()
        store.add(task)
        let occurrence = support.date(2026, 12, 27, 1, 0)

        XCTAssertEqual(scheduler.fire(taskId: task.id, occurrence: occurrence, trigger: .timer), .accepted)
        XCTAssertEqual(scheduler.fire(taskId: task.id, occurrence: occurrence, trigger: .timer), .alreadyRan)
        await waitUntil { probe.delivered.count == 1 }
        XCTAssertEqual(probe.delivered.first?.text, "echo hello")
        XCTAssertEqual(store.task(id: task.id)?.history.first?.outcome, .delivered)
        XCTAssertTrue(store.alerts.isEmpty)
        XCTAssertEqual(probe.notified.count, 1)
    }

    func testFireUnknownDisabledAndInvalidRules() {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(store: store, probe: probe)

        XCTAssertEqual(scheduler.fire(taskId: UUID()), .unknownTask)

        let paused = support.task(name: "Paused", enabled: false)
        store.add(paused)
        XCTAssertEqual(scheduler.fire(taskId: paused.id), .disabled)
        XCTAssertNil(store.task(id: paused.id)?.history.first)
        XCTAssertTrue(store.alerts.isEmpty)

        let broken = support.task(name: "   ")
        store.add(broken)
        XCTAssertEqual(scheduler.fire(taskId: broken.id, trigger: .timer), .invalid([.emptyName]))
        XCTAssertEqual(store.alert(for: broken.id)?.kind, .failed)
        XCTAssertEqual(store.task(id: broken.id)?.history.count, 1)
        XCTAssertTrue(probe.delivered.isEmpty)

        // A manual attempt on a broken rule reports the errors but adds no alert.
        let manualBroken = support.task(name: "  ", enabled: false)
        store.add(manualBroken)
        XCTAssertEqual(scheduler.fire(taskId: manualBroken.id, trigger: .manual), .invalid([.emptyName]))
        XCTAssertNil(store.alert(for: manualBroken.id))
        XCTAssertTrue(store.task(id: manualBroken.id)?.history.isEmpty == true)
    }

    func testTickFiresDueOccurrencesWithinTheIntervalOnly() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()   // daily 01:00 Asia/Shanghai
        store.add(task)
        let paused = support.task(name: "Paused", enabled: false)
        store.add(paused)

        probe.now = support.date(2026, 12, 27, 0, 30)
        scheduler.tick(now: probe.now)   // seeds lastTick, fires nothing
        XCTAssertTrue(probe.delivered.isEmpty)

        probe.now = support.date(2026, 12, 27, 1, 0, second: 20)
        scheduler.tick(now: probe.now)
        await waitUntil { probe.delivered.count == 1 }
        XCTAssertEqual(store.task(id: task.id)?.history.count, 1)
        XCTAssertNil(store.task(id: paused.id)?.history.first)

        // A later tick inside the same minute window has nothing new due.
        scheduler.tick(now: support.date(2026, 12, 27, 1, 0, second: 40))
        XCTAssertEqual(probe.delivered.count, 1)
    }

    func testHandleCLIFireReportsEachCase() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()
        store.add(task)
        let occurrence = support.date(2026, 12, 27, 1, 0)

        let badID = scheduler.handleCLIFire(idString: "not-a-uuid", now: occurrence)
        XCTAssertFalse(badID.ok)
        XCTAssertEqual(badID.note, "scheduled-run needs --id <rule-uuid>")

        let unknownID = UUID()
        let unknown = scheduler.handleCLIFire(idString: unknownID.uuidString, now: occurrence)
        XCTAssertFalse(unknown.ok)
        XCTAssertEqual(unknown.note, "no scheduled task with id \(unknownID.uuidString)")

        let paused = support.task(name: "Paused", enabled: false)
        store.add(paused)
        let pausedResult = scheduler.handleCLIFire(idString: paused.id.uuidString, now: occurrence)
        XCTAssertTrue(pausedResult.ok)
        XCTAssertEqual(pausedResult.note, "rule is paused — nothing ran")
        XCTAssertNil(store.task(id: paused.id)?.history.first)

        let broken = support.task(name: "   ")
        store.add(broken)
        let brokenResult = scheduler.handleCLIFire(idString: broken.id.uuidString, now: occurrence)
        XCTAssertFalse(brokenResult.ok)
        XCTAssertTrue(brokenResult.note.hasPrefix("rule is invalid: "))
        XCTAssertEqual(store.alert(for: broken.id)?.kind, .failed)

        let first = scheduler.handleCLIFire(idString: task.id.uuidString, now: occurrence)
        XCTAssertTrue(first.ok)
        XCTAssertEqual(first.note, "scheduled run accepted")
        await waitUntil { probe.delivered.count == 1 }

        let second = scheduler.handleCLIFire(idString: task.id.uuidString, now: occurrence)
        XCTAssertTrue(second.ok)
        XCTAssertEqual(second.note, "this occurrence already ran")
    }

    /// A callback that does not map to one of the rule's scheduled times must
    /// not run it: launchd may fire at the wrong wall clock for a rule using
    /// another time zone, and setting a time zone on the rule must win.
    func testHandleCLIFireIgnoresCallbacksOutsideTheScheduleWindow() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(time: "01:00")
        store.add(task)

        let offSchedule = scheduler.handleCLIFire(
            idString: task.id.uuidString,
            now: support.date(2026, 12, 27, 3, 0)
        )
        XCTAssertTrue(offSchedule.ok)
        XCTAssertEqual(offSchedule.note, "not a scheduled time for this rule — ignored")
        XCTAssertTrue(probe.delivered.isEmpty)
        XCTAssertNil(store.task(id: task.id)?.history.first)

        // One minute early (clock jitter) still maps to the 01:00 occurrence.
        let early = scheduler.handleCLIFire(
            idString: task.id.uuidString,
            now: support.date(2026, 12, 27, 0, 59, second: 30)
        )
        XCTAssertTrue(early.ok)
        XCTAssertEqual(early.note, "scheduled run accepted")
        await waitUntil { probe.delivered.count == 1 }
        XCTAssertEqual(store.task(id: task.id)?.history.first?.outcome, .delivered)
    }

    /// A template that vanished from the roster after the rule was saved is
    /// reported before any tab is opened.
    func testPerformUnknownAgentTemplateFailsBeforeOpeningTab() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(
            store: store,
            probe: probe,
            resolveTemplate: { _ in nil }
        )
        let task = support.task(launch: .agent, agentId: "removed-template", gate: .any)
        store.add(task)

        let run = await scheduler.perform(task: task, trial: false, occurrence: probe.now)
        XCTAssertEqual(run.outcome, .failed)
        XCTAssertEqual(run.message, ScheduledTaskValidationError.unknownAgent("removed-template").message)
        XCTAssertTrue(probe.opened.isEmpty, "an unknown template must not open a tab")
        XCTAssertEqual(store.alert(for: task.id)?.kind, .failed)
    }

    func testRetryRunsImmediatelyAndClearsTheAlert() async throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        // Paused rules are still retried by hand.
        let task = support.task(enabled: false)
        store.add(task)
        store.recordRun(taskId: task.id, outcome: .failed, message: "boom", alertKind: .failed, alertReason: "boom")
        let alert = try XCTUnwrap(store.alert(for: task.id))

        XCTAssertEqual(scheduler.retry(alert), .accepted)
        await waitUntil { probe.delivered.count == 1 }
        XCTAssertNil(store.alert(for: task.id), "a successful retry clears the alert")

        let orphan = ScheduledTaskAlert(ruleId: UUID(), kind: .failed, reason: "gone")
        XCTAssertEqual(scheduler.retry(orphan), .unknownTask)
    }

    // MARK: lifecycle and pure seams

    func testStartSyncsLaunchAgentsAndHooksStore() {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(store: store, probe: probe)
        scheduler.start { _, _, _ in }
        defer { scheduler.stop() }

        XCTAssertEqual(probe.synced.count, 1)
        XCTAssertTrue(probe.synced[0].isEmpty)
        XCTAssertNotNil(store.onChange)

        let task = support.task()
        store.add(task)
        XCTAssertEqual(probe.synced.count, 2)
        XCTAssertEqual(probe.synced.last?.map(\.id), [task.id])

        scheduler.stop()
        XCTAssertNil(store.onChange)
    }

    /// History, alerts and renames never change a launchd plist, so their
    /// store callbacks must not re-run the sync; a schedule edit must.
    func testLaunchdSyncSkipsNonScheduleChanges() {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let probe = SchedulerProbe()
        let scheduler = makeScheduler(store: store, probe: probe)
        scheduler.start { _, _, _ in }
        defer { scheduler.stop() }

        let task = support.task()
        store.add(task)
        let afterAdd = probe.synced.count
        XCTAssertEqual(afterAdd, 2)

        store.recordRun(
            taskId: task.id,
            outcome: .failed,
            message: "boom",
            alertKind: .failed,
            alertReason: "boom"
        )
        XCTAssertEqual(probe.synced.count, afterAdd, "recording a run must not re-sync launchd")

        var renamed = task
        renamed.name = "Renamed"
        store.update(renamed)
        XCTAssertEqual(probe.synced.count, afterAdd, "a rename keeps the same plist")

        var retimed = task
        retimed.time = "02:30"
        store.update(retimed)
        XCTAssertEqual(probe.synced.count, afterAdd + 1, "a schedule change must re-sync launchd")
        XCTAssertEqual(probe.synced.last?.first?.time, "02:30")
    }

    func testResolveTemplateMatchesExactlyThenCaseInsensitively() {
        let roster: [AgentTemplate] = [.terminal, .claudeCode]
        XCTAssertEqual(ScheduledTaskScheduler.resolveTemplate(id: "claude-code", from: roster)?.id, "claude-code")
        XCTAssertEqual(ScheduledTaskScheduler.resolveTemplate(id: "Claude-Code", from: roster)?.id, "claude-code")
        XCTAssertNil(ScheduledTaskScheduler.resolveTemplate(id: "nope", from: roster))
        XCTAssertNil(ScheduledTaskScheduler.resolveTemplate(id: nil, from: roster))
        XCTAssertNil(ScheduledTaskScheduler.resolveTemplate(id: "   ", from: roster))
    }

    func testProductionOpenFolderTabRejectsMissingOrBlankFolders() {
        let missing = support.task(folder: "/tmp/ygbx-schedule-missing-\(UUID().uuidString)")
        XCTAssertNil(ScheduledTaskScheduler.productionOpenFolderTab(missing))
        XCTAssertNil(ScheduledTaskScheduler.productionOpenFolderTab(support.task(folder: "  ")))
    }
}

// MARK: - CommandInsert.submit

@MainActor
final class CommandInsertSubmitTests: XCTestCase {
    func testSubmitTypesTextAndPressesReturnOnce() {
        let (session, engine) = ScheduledTaskTestSupport.readyShellSession()
        XCTAssertTrue(CommandInsert.submit("echo hello", on: session))
        XCTAssertEqual(engine.sentInputs, ["echo hello"])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.enter])
        XCTAssertEqual(engine.sentVirtualKeys.first?.count, 1)
    }

    func testSubmitDoesNotInterpretKeyTokens() {
        let (session, engine) = ScheduledTaskTestSupport.readyShellSession()
        XCTAssertTrue(CommandInsert.submit("echo {{enter}}", on: session))
        XCTAssertEqual(engine.sentInputs, ["echo {{enter}}"], "the text is a literal line, not a delivery plan")
        XCTAssertEqual(engine.sentVirtualKeys.count, 1)
    }

    func testSubmitRejectsMultilineAndBlankText() {
        let (session, engine) = ScheduledTaskTestSupport.readyShellSession()
        XCTAssertFalse(CommandInsert.submit("echo a\necho b", on: session))
        XCTAssertFalse(CommandInsert.submit("", on: session))
        XCTAssertFalse(CommandInsert.submit("\n\n", on: session))
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertTrue(engine.sentVirtualKeys.isEmpty)
    }

    func testSubmitRefusedWhenShellIsNotAtPrompt() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        XCTAssertFalse(CommandInsert.submit("echo hi", on: session))

        session.shellControlPID = 42
        engine.foregroundPid = 99
        session.foregroundAgentDetector = { _ in false }
        XCTAssertFalse(CommandInsert.submit("echo hi", on: session))
        XCTAssertTrue(engine.sentInputs.isEmpty)
        XCTAssertTrue(engine.sentVirtualKeys.isEmpty)
    }

    func testSubmitAcceptedWhenAnAgentOwnsTheComposer() {
        let engine = TestEngine()
        let session = Session(
            engine: engine,
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            agent: .terminal
        )
        session.shellControlPID = 42
        engine.foregroundPid = 99
        session.foregroundAgentDetector = { _ in true }
        XCTAssertTrue(CommandInsert.submit("ship it", on: session))
        XCTAssertEqual(engine.sentInputs, ["ship it"])
        XCTAssertEqual(engine.sentVirtualKeys.map(\.key), [.enter])
    }
}

// MARK: - Execution visibility (trigger, stats, records, pickers)

@MainActor
final class ScheduledTaskRunVisibilityTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    // MARK: Model

    func testRunTriggerDecodesMissingAsScheduleAndRoundTrips() throws {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","at":"2026-12-27T01:00:00Z","outcome":"submitted","message":"Submitted"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let run = try decoder.decode(ScheduledTaskRun.self, from: Data(json.utf8))
        XCTAssertEqual(run.id, id)
        XCTAssertEqual(run.outcome, .submitted)
        XCTAssertEqual(run.trigger, .schedule)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let manual = ScheduledTaskRun(
            at: support.date(2026, 12, 27, 1, 0),
            outcome: .delivered,
            message: "Filled",
            trigger: .manual
        )
        let roundTripped = try decoder.decode(ScheduledTaskRun.self, from: encoder.encode(manual))
        XCTAssertEqual(roundTripped, manual)
        XCTAssertEqual(roundTripped.trigger, .manual)
    }

    func testLastRunSkipsTrialsAndLastTrialFindsThem() {
        let trial = ScheduledTaskRun(at: Date(), outcome: .trial, message: "trial", trigger: .trial)
        let filled = ScheduledTaskRun(at: Date(), outcome: .delivered, message: "filled", trigger: .manual)
        var task = support.task()
        task.history = [trial, filled]
        XCTAssertEqual(task.lastRun?.id, filled.id)
        XCTAssertEqual(task.lastTrialRun?.id, trial.id)
        task.history = [trial]
        XCTAssertNil(task.lastRun)
        XCTAssertEqual(task.lastTrialRun?.id, trial.id)
        task.history = []
        XCTAssertNil(task.lastRun)
        XCTAssertNil(task.lastTrialRun)
    }

    // MARK: Display helpers

    func testRunStatsCountOutcomes() {
        let history: [ScheduledTaskRun] = [
            .init(outcome: .submitted, message: "a"),
            .init(outcome: .delivered, message: "b"),
            .init(outcome: .skipped, message: "c"),
            .init(outcome: .failed, message: "d"),
            .init(outcome: .trial, message: "e"),
            .init(outcome: .trial, message: "f"),
        ]
        let stats = ScheduledTaskRunStats(history: history)
        XCTAssertEqual(stats.executed, 2)
        XCTAssertEqual(stats.skipped, 1)
        XCTAssertEqual(stats.failed, 1)
        XCTAssertEqual(stats.trial, 2)
        XCTAssertEqual(stats.total, 6)
    }

    func testAllRunsFlattenSortAndFilter() {
        let older = ScheduledTaskRun(at: support.date(2026, 12, 26, 9, 0), outcome: .failed, message: "boom")
        let middle = ScheduledTaskRun(at: support.date(2026, 12, 27, 1, 0), outcome: .trial, message: "trial", trigger: .trial)
        let newer = ScheduledTaskRun(at: support.date(2026, 12, 28, 1, 0), outcome: .submitted, message: "ok", trigger: .manual)
        let skipped = ScheduledTaskRun(at: support.date(2026, 12, 28, 2, 0), outcome: .skipped, message: "busy")
        var taskA = support.task(name: "Rule A")
        taskA.history = [older, newer]
        var taskB = support.task(name: "Rule B")
        taskB.history = [middle, skipped]

        let entries = ScheduledTaskDisplay.allRuns(tasks: [taskA, taskB])
        XCTAssertEqual(entries.map(\.run.id), [skipped.id, newer.id, middle.id, older.id])
        XCTAssertEqual(entries.first?.taskName, "Rule B")
        XCTAssertEqual(entries.first?.taskId, taskB.id)

        XCTAssertEqual(ScheduledTaskRunFilter.all.count(in: entries), 4)
        XCTAssertEqual(ScheduledTaskRunFilter.executed.count(in: entries), 1)
        XCTAssertEqual(ScheduledTaskRunFilter.trial.count(in: entries), 1)
        XCTAssertEqual(ScheduledTaskRunFilter.skipped.count(in: entries), 1)
        XCTAssertEqual(ScheduledTaskRunFilter.failed.count(in: entries), 1)
        XCTAssertEqual(
            ScheduledTaskRunFilter.filter(entries, by: .executed).map(\.run.id),
            [newer.id]
        )
        XCTAssertEqual(
            ScheduledTaskRunFilter.filter(entries, by: .skipped).map(\.run.id),
            [skipped.id]
        )
    }

    func testGroupedByDayBucketsLocalDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = support.date(2026, 12, 28, 12, 0)
        func entry(_ run: ScheduledTaskRun) -> ScheduledTaskRunEntry {
            ScheduledTaskRunEntry(
                id: run.id,
                taskId: UUID(),
                taskName: "Rule",
                timeZoneID: "Asia/Shanghai",
                run: run
            )
        }
        let todayLate = entry(.init(at: support.date(2026, 12, 28, 10, 0), outcome: .submitted, message: "a"))
        let todayEarly = entry(.init(at: support.date(2026, 12, 28, 9, 0), outcome: .delivered, message: "b"))
        let yesterday = entry(.init(at: support.date(2026, 12, 27, 23, 0), outcome: .skipped, message: "c"))
        let older = entry(.init(at: support.date(2026, 12, 26, 8, 0), outcome: .failed, message: "d"))
        let groups = ScheduledTaskDisplay.groupedByDay(
            [todayLate, todayEarly, yesterday, older],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups[0].id, "2026-12-28")
        XCTAssertEqual(groups[0].label, YgbxTestCopy.localized("Today"))
        XCTAssertEqual(groups[0].entries.map(\.id), [todayLate.id, todayEarly.id])
        XCTAssertEqual(groups[1].label, YgbxTestCopy.localized("Yesterday"))
        XCTAssertEqual(groups[2].id, "2026-12-26")
        XCTAssertEqual(
            groups[2].label,
            "12-26 " + YgbxTestCopy.localized("Sat")
        )
    }

    func testOutcomeAndTriggerTitles() {
        XCTAssertEqual(ScheduledTaskDisplay.outcomeIcon(.submitted), "✓")
        XCTAssertEqual(ScheduledTaskDisplay.outcomeIcon(.delivered), "↵")
        XCTAssertEqual(ScheduledTaskDisplay.outcomeIcon(.skipped), "⊘")
        XCTAssertEqual(ScheduledTaskDisplay.outcomeIcon(.failed), "✕")
        XCTAssertEqual(ScheduledTaskDisplay.outcomeIcon(.trial), "▷")
        XCTAssertEqual(ScheduledTaskDisplay.outcomeLongTitle(.submitted), YgbxTestCopy.localized("Executed · Submitted"))
        XCTAssertEqual(ScheduledTaskDisplay.outcomeLongTitle(.delivered), YgbxTestCopy.localized("Executed · Filled"))
        XCTAssertEqual(ScheduledTaskDisplay.outcomeLongTitle(.skipped), YgbxTestCopy.localized("Not run · Skipped"))
        XCTAssertEqual(ScheduledTaskDisplay.outcomeLongTitle(.failed), YgbxTestCopy.localized("Run failed"))
        XCTAssertEqual(ScheduledTaskDisplay.outcomeLongTitle(.trial), YgbxTestCopy.localized("Trial run"))
        XCTAssertEqual(ScheduledTaskDisplay.outcomeShortTitle(.delivered), YgbxTestCopy.localized("Filled"))
        XCTAssertEqual(ScheduledTaskDisplay.triggerTitle(.schedule), YgbxTestCopy.localized("Scheduled"))
        XCTAssertEqual(ScheduledTaskDisplay.triggerTitle(.manual), YgbxTestCopy.localized("Manual"))
        XCTAssertEqual(ScheduledTaskDisplay.triggerTitle(.retry), YgbxTestCopy.localized("Retry"))
        XCTAssertEqual(ScheduledTaskDisplay.triggerTitle(.trial), YgbxTestCopy.localized("Trial"))
    }

    func testTargetDescriptionForFolderAndTask() {
        let option = ScheduledTaskTargetOption(
            id: UUID(),
            title: "Claude session",
            workspaceTitle: "repo",
            cwd: "/tmp/repo",
            state: .idle
        )
        let taskTarget = support.task(target: .task, taskId: option.id.uuidString)
        XCTAssertEqual(
            ScheduledTaskDisplay.targetDescription(taskTarget, options: [option]),
            YgbxTestCopy.localized("existing task “%@”", "Claude session")
        )
        let missingTask = support.task(target: .task, taskId: UUID().uuidString)
        XCTAssertEqual(
            ScheduledTaskDisplay.targetDescription(missingTask, options: [option]),
            YgbxTestCopy.localized("existing task (none selected)")
        )
        let folderTarget = support.task(folder: "/tmp/ygbx-proj")
        XCTAssertEqual(
            ScheduledTaskDisplay.targetDescription(folderTarget, options: []),
            YgbxTestCopy.localized("folder “%@”", "ygbx-proj")
        )
        var agentTarget = support.task(folder: "/tmp/ygbx-proj", launch: .agent, agentId: "claude-code")
        agentTarget.launch = .agent
        XCTAssertEqual(
            ScheduledTaskDisplay.targetDescription(agentTarget, options: []),
            YgbxTestCopy.localized("%@ (agent template)", YgbxTestCopy.localized("folder “%@”", "ygbx-proj"))
        )
    }

    // MARK: Next fire summary

    func testNextFireSummaryDailyTomorrowWithRelativeAndPaused() {
        let now = support.date(2026, 12, 28, 21, 30)
        let task = support.task(enabled: true, frequency: .daily, time: "01:00", timeZoneID: "Asia/Shanghai")
        let summary = ScheduledTaskDisplay.nextFireSummary(for: task, now: now)
        XCTAssertEqual(summary.state, ScheduledTaskNextFire.State.scheduled)
        let expectedDay = YgbxTestCopy.localized(
            "%@ (%@)",
            YgbxTestCopy.localized("Tomorrow"),
            "12-29 " + YgbxTestCopy.localized("Tue")
        )
        XCTAssertEqual(summary.dayText, expectedDay)
        XCTAssertEqual(summary.timeText, "01:00")
        XCTAssertEqual(summary.relativeText, YgbxTestCopy.localized("About %d h %d min later", 3, 30))
        XCTAssertFalse(summary.isPaused)
        XCTAssertEqual(summary.fireDate, support.date(2026, 12, 29, 1, 0))

        var paused = task
        paused.enabled = false
        XCTAssertTrue(ScheduledTaskDisplay.nextFireSummary(for: paused, now: now).isPaused)
    }

    func testNextFireSummaryOnceTodayPastAndNextYear() {
        let now = support.date(2026, 12, 28, 21, 30)
        let today = support.task(frequency: .once, time: "22:00", date: "2026-12-28", timeZoneID: "Asia/Shanghai")
        let todaySummary = ScheduledTaskDisplay.nextFireSummary(for: today, now: now)
        XCTAssertEqual(todaySummary.state, ScheduledTaskNextFire.State.scheduled)
        XCTAssertEqual(
            todaySummary.dayText,
            YgbxTestCopy.localized(
                "%@ (%@)",
                YgbxTestCopy.localized("Today"),
                "12-28 " + YgbxTestCopy.localized("Mon")
            )
        )
        XCTAssertEqual(todaySummary.relativeText, YgbxTestCopy.localized("%d min later", 30))

        let past = support.task(frequency: .once, time: "01:00", date: "2026-12-27", timeZoneID: "Asia/Shanghai")
        let pastSummary = ScheduledTaskDisplay.nextFireSummary(for: past, now: now)
        XCTAssertEqual(pastSummary.state, ScheduledTaskNextFire.State.past)
        XCTAssertEqual(pastSummary.dayText, "12-27 01:00")
        XCTAssertNil(pastSummary.relativeText)

        let nextYear = support.task(frequency: .once, time: "08:00", date: "2027-01-02", timeZoneID: "Asia/Shanghai")
        let nextYearSummary = ScheduledTaskDisplay.nextFireSummary(for: nextYear, now: now)
        XCTAssertEqual(nextYearSummary.state, ScheduledTaskNextFire.State.scheduled)
        XCTAssertTrue(nextYearSummary.dayText.contains("2027-01-02"))
    }

    func testNextFireSummaryMissingAndInvalidInputs() {
        let now = support.date(2026, 12, 28, 21, 30)
        let missing = support.task(frequency: .once, time: "01:00", date: nil)
        XCTAssertEqual(ScheduledTaskDisplay.nextFireSummary(for: missing, now: now).state, ScheduledTaskNextFire.State.missingDate)

        let badDate = support.task(frequency: .once, time: "01:00", date: "2026-02-30")
        XCTAssertEqual(ScheduledTaskDisplay.nextFireSummary(for: badDate, now: now).state, ScheduledTaskNextFire.State.invalid)

        let badTime = support.task(frequency: .daily, time: "25:99")
        XCTAssertEqual(ScheduledTaskDisplay.nextFireSummary(for: badTime, now: now).state, ScheduledTaskNextFire.State.invalid)

        let badWeekday = support.task(frequency: .weekly, time: "01:00", weekday: nil)
        XCTAssertEqual(ScheduledTaskDisplay.nextFireSummary(for: badWeekday, now: now).state, ScheduledTaskNextFire.State.invalid)
    }

    // MARK: Date field + quick targets

    func testDateFieldLabelTodayTomorrowYesterdayAndYear() {
        let now = support.date(2026, 12, 28, 9, 0)
        XCTAssertEqual(
            ScheduledTaskDisplay.dateFieldLabel(nil, timeZoneID: "Asia/Shanghai", now: now),
            YgbxTestCopy.localized("Pick date")
        )
        XCTAssertEqual(
            ScheduledTaskDisplay.dateFieldLabel("2026-12-28", timeZoneID: "Asia/Shanghai", now: now),
            YgbxTestCopy.localized(
                "%@ · %@",
                YgbxTestCopy.localized("Today"),
                "12-28 " + YgbxTestCopy.localized("Mon")
            )
        )
        XCTAssertEqual(
            ScheduledTaskDisplay.dateFieldLabel("2026-12-29", timeZoneID: "Asia/Shanghai", now: now),
            YgbxTestCopy.localized(
                "%@ · %@",
                YgbxTestCopy.localized("Tomorrow"),
                "12-29 " + YgbxTestCopy.localized("Tue")
            )
        )
        XCTAssertEqual(
            ScheduledTaskDisplay.dateFieldLabel("2026-12-27", timeZoneID: "Asia/Shanghai", now: now),
            YgbxTestCopy.localized(
                "%@ · %@",
                YgbxTestCopy.localized("Yesterday"),
                "12-27 " + YgbxTestCopy.localized("Sun")
            )
        )
        XCTAssertEqual(
            ScheduledTaskDisplay.dateFieldLabel("2025-12-29", timeZoneID: "Asia/Shanghai", now: now),
            "2025-12-29 " + YgbxTestCopy.localized("Mon")
        )
    }

    func testQuickTargetsRespectRuleTimeZoneAndMidnight() {
        let now = support.date(2026, 12, 28, 21, 33)
        let shanghai = support.task(timeZoneID: "Asia/Shanghai")
        let thirty = ScheduledTaskDisplay.quickTarget(for: shanghai, minutesFromNow: 30, now: now)
        XCTAssertEqual(thirty?.dateString, "2026-12-28")
        XCTAssertEqual(thirty?.timeString, "22:03")
        XCTAssertEqual(thirty?.dayTag, YgbxTestCopy.localized("Today"))

        let late = support.date(2026, 12, 28, 23, 30)
        let hour = ScheduledTaskDisplay.quickTarget(for: shanghai, minutesFromNow: 60, now: late)
        XCTAssertEqual(hour?.dateString, "2026-12-29")
        XCTAssertEqual(hour?.timeString, "00:30")
        XCTAssertEqual(hour?.dayTag, YgbxTestCopy.localized("Tomorrow"))

        let utc = support.task(timeZoneID: "UTC")
        let nowTarget = ScheduledTaskDisplay.quickTarget(for: utc, minutesFromNow: 0, now: now)
        XCTAssertEqual(nowTarget?.dateString, "2026-12-28")
        XCTAssertEqual(nowTarget?.timeString, "13:33")

        XCTAssertEqual(ScheduledTaskDisplay.quickChipTitle(0), YgbxTestCopy.localized("Current time"))
        XCTAssertEqual(ScheduledTaskDisplay.quickChipTitle(5), YgbxTestCopy.localized("+%d min", 5))
        XCTAssertEqual(ScheduledTaskDisplay.quickChipTitle(60), YgbxTestCopy.localized("+1 hour"))
        XCTAssertEqual(ScheduledTaskDisplay.quickResultLabel(0), YgbxTestCopy.localized("Current time"))
        XCTAssertEqual(ScheduledTaskDisplay.quickResultLabel(10), YgbxTestCopy.localized("%d minutes later", 10))
        XCTAssertEqual(ScheduledTaskDisplay.quickResultLabel(60), YgbxTestCopy.localized("1 hour later"))
    }

    // MARK: Calendar grid

    func testCalendarMonthGridIsMondayFirstWithPastAndSelection() {
        let now = support.date(2026, 12, 28, 10, 0)
        let month = ScheduledTaskCalendar.month(
            year: 2026,
            month: 12,
            timeZoneID: "Asia/Shanghai",
            now: now,
            selected: "2026-12-29"
        )
        XCTAssertEqual(month.year, 2026)
        XCTAssertEqual(month.month, 12)
        XCTAssertFalse(month.title.isEmpty)
        XCTAssertEqual(month.cells.count, 35)
        XCTAssertEqual(month.cells.first?.dateString, "2026-11-30")
        XCTAssertEqual(month.cells.first?.inMonth, false)
        XCTAssertEqual(month.cells.first?.isPast, true)
        XCTAssertEqual(month.cells.last?.dateString, "2027-01-03")
        XCTAssertEqual(month.cells.last?.inMonth, false)
        XCTAssertEqual(month.cells.last?.isPast, false)

        let byDate = Dictionary(uniqueKeysWithValues: month.cells.map { ($0.dateString, $0) })
        XCTAssertEqual(byDate["2026-12-01"]?.inMonth, true)
        XCTAssertEqual(byDate["2026-12-27"]?.isPast, true)
        XCTAssertEqual(byDate["2026-12-28"]?.isToday, true)
        XCTAssertEqual(byDate["2026-12-28"]?.isPast, false)
        XCTAssertEqual(byDate["2026-12-29"]?.isSelected, true)
        XCTAssertEqual(byDate["2026-12-29"]?.isPast, false)
        XCTAssertEqual(byDate["2026-12-30"]?.isSelected, false)
        XCTAssertEqual(byDate["2026-12-31"]?.inMonth, true)

        XCTAssertEqual(
            ScheduledTaskCalendar.weekdayHeaders,
            [
                YgbxTestCopy.localized("Mo"),
                YgbxTestCopy.localized("Tu"),
                YgbxTestCopy.localized("We"),
                YgbxTestCopy.localized("Th"),
                YgbxTestCopy.localized("Fr"),
                YgbxTestCopy.localized("Sa"),
                YgbxTestCopy.localized("Su"),
            ]
        )
    }

    func testCalendarMonthContainingFallsBackToToday() {
        let now = support.date(2026, 12, 28, 10, 0)
        let selected = ScheduledTaskCalendar.monthContaining(
            dateString: "2027-02-10",
            timeZoneID: "Asia/Shanghai",
            now: now
        )
        XCTAssertEqual(selected.year, 2027)
        XCTAssertEqual(selected.month, 2)
        let fallback = ScheduledTaskCalendar.monthContaining(
            dateString: "not-a-date",
            timeZoneID: "Asia/Shanghai",
            now: now
        )
        XCTAssertEqual(fallback.year, 2026)
        XCTAssertEqual(fallback.month, 12)
        let empty = ScheduledTaskCalendar.monthContaining(
            dateString: nil,
            timeZoneID: "Asia/Shanghai",
            now: now
        )
        XCTAssertEqual(empty.year, 2026)
        XCTAssertEqual(empty.month, 12)
    }

    // MARK: Store

    func testRecordRunStoresTrigger() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let task = support.task()
        store.add(task)
        store.recordRun(
            taskId: task.id,
            outcome: .delivered,
            message: "filled",
            at: support.date(2026, 12, 28, 1, 0),
            trigger: .manual
        )
        let history = try XCTUnwrap(store.task(id: task.id)?.history)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history[0].trigger, .manual)
        XCTAssertEqual(history[0].outcome, .delivered)
    }
}

@MainActor
final class ScheduledTaskRunTriggerTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    private func waitForCompletion(
        timeout: TimeInterval = 2,
        _ start: (@escaping @MainActor (ScheduledTaskRun?) -> Void) -> Void
    ) async -> ScheduledTaskRun? {
        var result: ScheduledTaskRun?
        var done = false
        start { run in
            result = run
            done = true
        }
        await waitUntil(timeout: timeout) { done }
        return result
    }

    func testRunNowRecordsManualTriggerAndFlashesPill() async {
        ScheduledTaskPillFlash.shared.clear()
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(enabled: false)
        store.add(task)
        store.recordRun(taskId: task.id, outcome: .failed, message: "boom", alertKind: .failed, alertReason: "boom")

        let run = await waitForCompletion { completion in
            scheduler.runNow(task) { completion($0) }
        }
        XCTAssertEqual(run?.outcome, .delivered)
        XCTAssertEqual(run?.trigger, .manual)
        let stored = store.task(id: task.id)?.history.first
        XCTAssertEqual(stored?.outcome, .delivered)
        XCTAssertEqual(stored?.trigger, .manual)
        XCTAssertEqual(probe.delivered.map(\.text), ["echo hello"])
        XCTAssertNil(store.alert(for: task.id), "a manual run clears the alert")
        XCTAssertEqual(ScheduledTaskPillFlash.shared.outcome, .delivered)
        ScheduledTaskPillFlash.shared.clear()
    }

    func testRunNowAutoSubmitNeedsConfirmationAndPassesRiskGate() async {
        ScheduledTaskPillFlash.shared.clear()
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)

        let unconfirmed = support.task(content: "echo hi", submit: true, confirmed: false)
        store.add(unconfirmed)
        let unconfirmedRun = await waitForCompletion { completion in
            scheduler.runNow(unconfirmed) { completion($0) }
        }
        XCTAssertNil(unconfirmedRun)
        XCTAssertTrue(probe.delivered.isEmpty)

        let risky = support.task(content: "sudo rm -rf /", submit: true, confirmed: true)
        store.add(risky)
        let riskyRun = await waitForCompletion { completion in
            scheduler.runNow(risky) { completion($0) }
        }
        XCTAssertNil(riskyRun)
        XCTAssertTrue(probe.delivered.isEmpty)

        let allowed = support.task(content: "echo hi", submit: true, confirmed: true)
        store.add(allowed)
        let allowedRun = await waitForCompletion { completion in
            scheduler.runNow(allowed) { completion($0) }
        }
        XCTAssertEqual(allowedRun?.outcome, .submitted)
        XCTAssertEqual(allowedRun?.trigger, .manual)
        XCTAssertEqual(probe.delivered.last?.text, "echo hi{{enter}}")
        XCTAssertEqual(store.task(id: allowed.id)?.history.first?.trigger, .manual)
        XCTAssertEqual(ScheduledTaskPillFlash.shared.outcome, .submitted)
        ScheduledTaskPillFlash.shared.clear()
    }

    func testRunNowSkipsBusyTargetAndRecordsManualSkip() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        probe.state = .running
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(gate: .any)
        store.add(task)

        let run = await waitForCompletion { completion in
            scheduler.runNow(task) { completion($0) }
        }
        XCTAssertEqual(run?.outcome, .skipped)
        XCTAssertEqual(run?.trigger, .manual)
        XCTAssertEqual(store.alert(for: task.id)?.kind, .missed)
        XCTAssertTrue(probe.delivered.isEmpty)
    }

    func testRunNowOnUnsavedDraftStillReturnsRun() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let draft = support.task(name: "Draft")
        XCTAssertNil(store.task(id: draft.id))

        let run = await waitForCompletion { completion in
            scheduler.runNow(draft) { completion($0) }
        }
        XCTAssertEqual(run?.outcome, .delivered)
        XCTAssertEqual(run?.trigger, .manual)
        XCTAssertEqual(probe.delivered.map(\.text), ["echo hello"])
        XCTAssertNil(store.task(id: draft.id), "runNow must not persist an unsaved draft")
    }

    func testRunTrialRecordsTrialTrigger() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()
        store.add(task)

        let run = await waitForCompletion { completion in
            scheduler.runTrial(task) { completion($0) }
        }
        XCTAssertEqual(run?.outcome, .trial)
        XCTAssertEqual(run?.trigger, .trial)
        let stored = store.task(id: task.id)?.history.first
        XCTAssertEqual(stored?.outcome, .trial)
        XCTAssertEqual(stored?.trigger, .trial)
        XCTAssertTrue(store.alerts.isEmpty)
        XCTAssertNil(ScheduledTaskPillFlash.shared.outcome, "a trial run must not flash the pill")
    }

    func testRetryRecordsRetryTrigger() async {
        ScheduledTaskPillFlash.shared.clear()
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task(enabled: false)
        store.add(task)
        store.recordRun(taskId: task.id, outcome: .failed, message: "boom", alertKind: .failed, alertReason: "boom")
        let alert = try! XCTUnwrap(store.alert(for: task.id))

        XCTAssertEqual(scheduler.retry(alert), .accepted)
        await waitUntil { probe.delivered.count == 1 }
        let stored = store.task(id: task.id)?.history.first
        XCTAssertEqual(stored?.outcome, .delivered)
        XCTAssertEqual(stored?.trigger, .retry)
        XCTAssertNil(store.alert(for: task.id))
        XCTAssertEqual(ScheduledTaskPillFlash.shared.outcome, .delivered)
        ScheduledTaskPillFlash.shared.clear()
    }

    func testScheduledFireRecordsScheduleTrigger() async {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let (session, _) = support.readyShellSession()
        let probe = SchedulerProbe()
        probe.folderSession = session
        let scheduler = makeScheduler(store: store, probe: probe)
        let task = support.task()
        store.add(task)

        XCTAssertEqual(scheduler.fire(taskId: task.id, occurrence: probe.now, trigger: .timer), .accepted)
        await waitUntil { probe.delivered.count == 1 }
        let stored = store.task(id: task.id)?.history.first
        XCTAssertEqual(stored?.outcome, .delivered)
        XCTAssertEqual(stored?.trigger, .schedule)
        XCTAssertNil(ScheduledTaskPillFlash.shared.outcome)
    }
}

@MainActor
final class ScheduledTaskRunActionsTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    // MARK: Copy as new rule

    func testCopiedAsNewRuleResetsIdentityHistoryAndConfirmation() {
        let originalId = UUID()
        var original = support.task(
            id: originalId,
            name: "Nightly",
            enabled: true,
            frequency: .once,
            time: "01:00",
            date: "2026-12-01",
            timeZoneID: "Asia/Shanghai",
            submit: true,
            confirmed: true
        )
        original.history = [
            ScheduledTaskRun(
                at: support.date(2026, 12, 1, 1, 0),
                outcome: .submitted,
                message: "sent",
                trigger: .schedule
            ),
        ]
        let now = support.date(2026, 12, 28, 22, 0)
        let copy = original.copiedAsNewRule(now: now)

        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(copy.name, YgbxTestCopy.localized("%@ (copy)", "Nightly"))
        XCTAssertFalse(copy.enabled)
        XCTAssertTrue(copy.history.isEmpty)
        XCTAssertFalse(copy.confirmed)
        XCTAssertFalse(copy.submit == true && copy.confirmed)
        XCTAssertNil(copy.date)
        XCTAssertEqual(copy.createdAt, now)
        XCTAssertEqual(copy.updatedAt, now)
        XCTAssertEqual(copy.time, original.time)
        XCTAssertEqual(copy.content, original.content)
        // Original rule and its history stay untouched.
        XCTAssertEqual(original.id, originalId)
        XCTAssertEqual(original.history.count, 1)
        XCTAssertTrue(original.enabled)
        XCTAssertTrue(original.confirmed)
        XCTAssertEqual(original.date, "2026-12-01")
    }

    func testCopiedAsNewRuleKeepsFutureOnceDateAndTrimsBlankNameSuffix() {
        let now = support.date(2026, 12, 28, 22, 0)
        let future = support.task(
            name: "Future",
            enabled: true,
            frequency: .once,
            time: "08:00",
            date: "2027-01-02",
            timeZoneID: "Asia/Shanghai"
        )
        let copy = future.copiedAsNewRule(now: now)
        XCTAssertEqual(copy.date, "2027-01-02")
        XCTAssertFalse(copy.submit)
        XCTAssertEqual(copy.name, YgbxTestCopy.localized("%@ (copy)", "Future"))

        let blank = support.task(name: "   ", frequency: .daily)
        XCTAssertEqual(blank.copiedAsNewRule(now: now).name, "   ")
    }

    // MARK: Finished one-time rule

    func testFinishedOnceOnlyAfterSuccessfulRunAtPastSchedule() {
        let now = support.date(2026, 12, 28, 22, 0)
        var pastOnce = support.task(frequency: .once, time: "21:00", date: "2026-12-28")
        pastOnce.history = [
            ScheduledTaskRun(at: support.date(2026, 12, 28, 21, 0, second: 3), outcome: .submitted, message: "ok"),
        ]
        XCTAssertTrue(pastOnce.isFinishedOnce(now: now))

        var delivered = pastOnce
        delivered.history = [
            ScheduledTaskRun(at: support.date(2026, 12, 28, 21, 0, second: 3), outcome: .delivered, message: "filled"),
        ]
        XCTAssertTrue(delivered.isFinishedOnce(now: now))

        var failed = pastOnce
        failed.history = [
            ScheduledTaskRun(at: support.date(2026, 12, 28, 21, 0, second: 3), outcome: .failed, message: "boom"),
        ]
        XCTAssertFalse(failed.isFinishedOnce(now: now))

        var skipped = pastOnce
        skipped.history = [
            ScheduledTaskRun(at: support.date(2026, 12, 28, 21, 0, second: 3), outcome: .skipped, message: "busy"),
        ]
        XCTAssertFalse(skipped.isFinishedOnce(now: now))

        var trialOnly = pastOnce
        trialOnly.history = [
            ScheduledTaskRun(at: support.date(2026, 12, 28, 20, 0), outcome: .trial, message: "trial"),
        ]
        XCTAssertFalse(trialOnly.isFinishedOnce(now: now))

        // Still upcoming once rule with a manual early success keeps its badge.
        var futureOnce = support.task(frequency: .once, time: "08:00", date: "2026-12-29")
        futureOnce.history = [
            ScheduledTaskRun(at: now, outcome: .submitted, message: "manual"),
        ]
        XCTAssertFalse(futureOnce.isFinishedOnce(now: now))

        // Repeating rules never hide from the folder badge.
        var daily = support.task(frequency: .daily, time: "21:00")
        daily.history = pastOnce.history
        XCTAssertFalse(daily.isFinishedOnce(now: now))
    }

    // MARK: Detail helpers

    func testFullStampLabelUsesRuleTimeZone() {
        let date = support.date(2026, 12, 28, 21, 30, second: 5)
        XCTAssertEqual(
            ScheduledTaskDisplay.fullStampLabel(date, timeZoneID: "Asia/Shanghai"),
            "2026-12-28 21:30:05"
        )
        XCTAssertEqual(
            ScheduledTaskDisplay.fullStampLabel(date, timeZoneID: "UTC"),
            "2026-12-28 13:30:05"
        )
    }

    func testTargetDetailForFolderAndTask() {
        let folder = support.task(folder: "/tmp/ygbx-proj")
        XCTAssertEqual(
            ScheduledTaskDisplay.targetDetail(folder),
            YgbxTestCopy.localized("folder “%@”", "/tmp/ygbx-proj")
        )
        let agent = support.task(folder: "/tmp/ygbx-proj", launch: .agent, agentId: "tpl")
        XCTAssertEqual(
            ScheduledTaskDisplay.targetDetail(agent),
            YgbxTestCopy.localized(
                "%@ (agent template)",
                YgbxTestCopy.localized("folder “%@”", "/tmp/ygbx-proj")
            )
        )
        let taskTarget = support.task(target: .task, taskId: UUID().uuidString)
        XCTAssertEqual(ScheduledTaskDisplay.targetDetail(taskTarget), YgbxTestCopy.localized("existing task"))
        let emptyTarget = support.task(target: .task, taskId: "")
        XCTAssertEqual(
            ScheduledTaskDisplay.targetDetail(emptyTarget),
            YgbxTestCopy.localized("existing task (none selected)")
        )
    }

    // MARK: Immutable history

    func testStoreUpdateKeepsExistingHistory() throws {
        let store = ScheduledTaskStore(fileURL: support.tempFileURL())
        let saved = try XCTUnwrap(store.add(support.task()))
        store.recordRun(taskId: saved.id, outcome: .delivered, message: "filled", trigger: .manual)
        let before = try XCTUnwrap(store.task(id: saved.id)).history
        XCTAssertEqual(before.count, 1)

        var edited = try XCTUnwrap(store.task(id: saved.id))
        edited.name = "Renamed"
        edited.history = []
        store.update(edited)

        let after = try XCTUnwrap(store.task(id: saved.id))
        XCTAssertEqual(after.name, "Renamed")
        XCTAssertEqual(after.history, before)
    }

    // MARK: Navigation

    func testNavigationCarriesTemplateForNewRuleCopy() {
        let navigation = ScheduledTaskNavigation.shared
        _ = navigation.consume()
        let template = support.task().copiedAsNewRule()
        navigation.request(startsNewRule: true, template: template)
        let request = navigation.consume()
        XCTAssertEqual(request?.startsNewRule, true)
        XCTAssertEqual(request?.template?.id, template.id)
        XCTAssertTrue(request?.template?.history.isEmpty ?? false)
        XCTAssertNil(request?.ruleId)
        XCTAssertNil(navigation.consume())
    }
}

@MainActor
final class ScheduledTaskRunBrowserTests: XCTestCase {
    private let support = ScheduledTaskTestSupport.self

    private func entries(_ count: Int, outcome: ScheduledTaskRunOutcome = .delivered) -> [ScheduledTaskRunEntry] {
        (0..<count).map { index in
            let run = ScheduledTaskRun(
                at: support.date(2026, 12, 28, 10, index),
                outcome: outcome,
                message: "run-\(index)"
            )
            return ScheduledTaskRunEntry(
                id: run.id,
                taskId: UUID(),
                taskName: "Rule",
                timeZoneID: "Asia/Shanghai",
                run: run
            )
        }
    }

    func testSelectionKeepsCurrentWhenPresentAndFallsBackToFirst() {
        let list = entries(3)
        XCTAssertEqual(ScheduledTaskRunBrowser.selection(keeping: list[1].id, in: list), list[1].id)
        XCTAssertEqual(ScheduledTaskRunBrowser.selection(keeping: UUID(), in: list), list[0].id)
        XCTAssertEqual(ScheduledTaskRunBrowser.selection(keeping: nil, in: list), list[0].id)
        XCTAssertNil(ScheduledTaskRunBrowser.selection(keeping: list[0].id, in: []))
    }

    func testStepWalksListAndStopsAtEnds() {
        let list = entries(3)
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: list[0].id, in: list, delta: -1))
        XCTAssertEqual(ScheduledTaskRunBrowser.step(from: list[0].id, in: list, delta: 1), list[1].id)
        XCTAssertEqual(ScheduledTaskRunBrowser.step(from: list[1].id, in: list, delta: -1), list[0].id)
        XCTAssertEqual(ScheduledTaskRunBrowser.step(from: list[1].id, in: list, delta: 1), list[2].id)
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: list[2].id, in: list, delta: 1))
        XCTAssertEqual(ScheduledTaskRunBrowser.step(from: list[2].id, in: list, delta: -1), list[1].id)
        // Unknown current / empty list / zero delta never move.
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: UUID(), in: list, delta: 1))
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: nil, in: list, delta: 1))
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: list[0].id, in: [], delta: 1))
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: list[0].id, in: list, delta: 0))
    }

    func testStepOperatesOnFilteredList() {
        let failedRun = ScheduledTaskRun(
            at: support.date(2026, 12, 28, 10, 30),
            outcome: .failed,
            message: "boom"
        )
        let failedEntry = ScheduledTaskRunEntry(
            id: failedRun.id,
            taskId: UUID(),
            taskName: "Rule",
            timeZoneID: "Asia/Shanghai",
            run: failedRun
        )
        let list = entries(2) + [failedEntry]
        let filtered = ScheduledTaskRunFilter.filter(list, by: .failed)
        XCTAssertEqual(filtered.map(\.id), [failedEntry.id])
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: failedEntry.id, in: filtered, delta: 1))
        XCTAssertNil(ScheduledTaskRunBrowser.step(from: failedEntry.id, in: filtered, delta: -1))
        XCTAssertEqual(ScheduledTaskRunBrowser.selection(keeping: list[0].id, in: filtered), failedEntry.id)
    }

    func testPositionIsOneBasedAndNilWhenMissing() {
        let list = entries(3)
        let first = ScheduledTaskRunBrowser.position(of: list[0].id, in: list)
        XCTAssertEqual(first?.index, 1)
        XCTAssertEqual(first?.total, 3)
        let last = ScheduledTaskRunBrowser.position(of: list[2].id, in: list)
        XCTAssertEqual(last?.index, 3)
        XCTAssertEqual(last?.total, 3)
        XCTAssertNil(ScheduledTaskRunBrowser.position(of: UUID(), in: list))
        XCTAssertNil(ScheduledTaskRunBrowser.position(of: nil, in: list))
        XCTAssertNil(ScheduledTaskRunBrowser.position(of: list[0].id, in: []))
    }

    func testRunsOpenRequestCarriesSelectionAndFilter() {
        let runId = UUID()
        let request = ScheduledTaskRunsOpenRequest(runId: runId, filter: .failed)
        XCTAssertEqual(request.runId, runId)
        XCTAssertEqual(request.filter, .failed)

        let defaultRequest = ScheduledTaskRunsOpenRequest()
        XCTAssertNil(defaultRequest.runId)
        XCTAssertEqual(defaultRequest.filter, .all)
    }
}
