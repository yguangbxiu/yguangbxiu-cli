import XCTest
@testable import YgbxKit

private func makePerfSample(
    time: Date = Date(),
    appMemMB: Double = 200,
    appCPU: Double = 5,
    gpu: Double? = 10,
    systemMemPercent: Double = 40,
    childCount: Int? = 3,
    spans: [PerfSpanSummary] = [],
    processes: [PerfChildProcess] = []
) -> PerfSample {
    let total = 16_384.0
    return PerfSample(
        time: time,
        appMemMB: appMemMB,
        appPeakMB: max(appMemMB, 400),
        appCPU: appCPU,
        gpuUtil: gpu,
        gpuMemMB: 128,
        systemCPU: 12,
        systemMemUsedMB: total * systemMemPercent / 100,
        systemMemTotalMB: total,
        swapUsedMB: 0,
        childCount: childCount,
        windows: 1,
        folders: 2,
        tasks: 3,
        runningTasks: 1,
        liveTerminals: 2,
        spans: spans,
        processes: processes
    )
}

private func perfTestTempURL(_ label: String) -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ygbx-perf-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("perf-log.jsonl")
}

private func decodePerfLines(_ url: URL) -> [PerfLogRecord] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    return data
        .split(separator: 0x0A, omittingEmptySubsequences: true)
        .compactMap { PerfLogCodec.decodeLine(Data($0)) }
}

final class PerfSpanRecorderTests: XCTestCase {
    func testDisabledRecorderIsInert() {
        let recorder = PerfSpanRecorder()
        XCTAssertNil(recorder.begin("op"))
        XCTAssertTrue(recorder.drain().isEmpty)
    }

    func testAggregatesCountTotalAndMaxPerName() {
        let recorder = PerfSpanRecorder()
        recorder.setEnabled(true)
        let now = DispatchTime.now().uptimeNanoseconds
        recorder.end(PerfSpanToken(name: "op", startedAtNs: now &- 5_000_000))
        recorder.end(PerfSpanToken(name: "op", startedAtNs: now &- 2_000_000))
        recorder.end(PerfSpanToken(name: "other", startedAtNs: now &- 1_000_000))

        let summaries = recorder.drain()
        XCTAssertEqual(Set(summaries.map(\.name)), ["op", "other"])
        let op = summaries.first { $0.name == "op" }
        XCTAssertEqual(op?.count, 2)
        XCTAssertGreaterThanOrEqual(op?.maxMs ?? 0, 4.0)
        XCTAssertGreaterThanOrEqual(op?.totalMs ?? 0, op?.maxMs ?? 0)
        let other = summaries.first { $0.name == "other" }
        XCTAssertEqual(other?.count, 1)

        // Draining closes the window.
        XCTAssertTrue(recorder.drain().isEmpty)
    }

    func testDisableClearsAndStopsRecording() {
        let recorder = PerfSpanRecorder()
        recorder.setEnabled(true)
        let token = PerfSpanToken(name: "op", startedAtNs: DispatchTime.now().uptimeNanoseconds &- 1_000_000)
        recorder.setEnabled(false)
        recorder.end(token)
        XCTAssertNil(recorder.begin("op"))
        XCTAssertTrue(recorder.drain().isEmpty)
    }
}

final class PerfLogStoreTests: XCTestCase {
    func testAppendRoundTripsSampleAndAlert() throws {
        let url = perfTestTempURL("roundtrip")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PerfLogStore(url: url, maxBytes: 1_000_000)
        let sample = makePerfSample(time: Date(timeIntervalSince1970: 1_700_000_000))
        let alert = PerfAlert(
            time: sample.time,
            rule: .slowSpan,
            severity: .warning,
            value: 1500,
            threshold: 1200,
            spanName: "git",
            attribution: sample.attribution
        )
        let bytes = store.append([.sample(sample), .alert(alert)])
        XCTAssertEqual(bytes, try Data(contentsOf: url).count)
        XCTAssertEqual(bytes, store.currentSizeBytes)

        let records = decodePerfLines(url)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0], .sample(sample))
        XCTAssertEqual(records[1], .alert(alert))
    }

    func testLogNeverExceedsCapAndDropsOldestLines() throws {
        let url = perfTestTempURL("cap")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let cap = 2048
        let store = PerfLogStore(url: url, maxBytes: cap)
        for index in 0..<40 {
            let sample = makePerfSample(
                time: Date(timeIntervalSince1970: Double(1_700_000_000 + index)),
                appMemMB: Double(100 + index)
            )
            let reported = store.append([.sample(sample)])
            let onDisk = try Data(contentsOf: url).count
            XCTAssertLessThanOrEqual(reported, cap, "reported size over cap at \(index)")
            XCTAssertLessThanOrEqual(onDisk, cap, "file size over cap at \(index)")
            XCTAssertEqual(reported, onDisk)
        }

        let records = decodePerfLines(url)
        XCTAssertFalse(records.isEmpty)
        guard case .sample(let newest)? = records.last else {
            return XCTFail("newest record must be a sample")
        }
        XCTAssertEqual(newest.appMemMB, 139)
        guard case .sample(let oldest)? = records.first else {
            return XCTFail("oldest record must be a sample")
        }
        XCTAssertGreaterThan(oldest.appMemMB, 100, "old lines should have been trimmed")
    }

    func testOversizedRecordIsSkippedInsteadOfGrowingPastCap() throws {
        let url = perfTestTempURL("oversized")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PerfLogStore(url: url, maxBytes: 120)
        let bytes = store.append([.sample(makePerfSample())])
        XCTAssertEqual(bytes, 0)
        XCTAssertEqual(try Data(contentsOf: url).count, 0)
    }

    func testExistingOversizedLogIsTrimmedOnInit() throws {
        let url = perfTestTempURL("existing-oversized")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let writer = PerfLogStore(url: url, maxBytes: 1_000_000)
        for index in 0..<12 {
            writer.append([.sample(makePerfSample(appMemMB: Double(100 + index)))])
        }
        XCTAssertGreaterThan(try Data(contentsOf: url).count, 2048)

        let reader = PerfLogStore(url: url, maxBytes: 2048)
        XCTAssertLessThanOrEqual(reader.currentSizeBytes, 2048)
        XCTAssertLessThanOrEqual(try Data(contentsOf: url).count, 2048)
        let records = decodePerfLines(url)
        XCTAssertFalse(records.isEmpty)
        guard case .sample(let newest)? = records.last else {
            return XCTFail("newest record should survive the trim")
        }
        XCTAssertEqual(newest.appMemMB, 111)
    }

    func testLoadRecentSkipsCorruptLinesAndKeepsChronologicalOrder() throws {
        let url = perfTestTempURL("recent")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PerfLogStore(url: url, maxBytes: 1_000_000)
        let first = makePerfSample(time: Date(timeIntervalSince1970: 1_700_000_000), appMemMB: 101)
        let second = makePerfSample(time: Date(timeIntervalSince1970: 1_700_000_002), appMemMB: 102)
        let alert = PerfAlert(
            time: Date(timeIntervalSince1970: 1_700_000_003),
            rule: .mainThreadHang,
            severity: .warning,
            value: 420,
            threshold: 250
        )
        store.append([.sample(first)])
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not-json\n".utf8))
        try handle.close()
        store.append([.sample(second), .alert(alert)])

        let recent = store.loadRecent(sampleLimit: 10, alertLimit: 10)
        XCTAssertEqual(recent.samples.map(\.appMemMB), [101, 102])
        XCTAssertEqual(recent.alerts.count, 1)
        XCTAssertEqual(recent.alerts.first?.rule, .mainThreadHang)

        let limited = store.loadRecent(sampleLimit: 1, alertLimit: 0)
        XCTAssertEqual(limited.samples.map(\.appMemMB), [102])
        XCTAssertTrue(limited.alerts.isEmpty)
    }

    func testClearEmptiesLogAndAppendWorksAfterwards() throws {
        let url = perfTestTempURL("clear")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PerfLogStore(url: url, maxBytes: 1_000_000)
        store.append([.sample(makePerfSample())])
        XCTAssertGreaterThan(store.currentSizeBytes, 0)

        XCTAssertEqual(store.clear(), 0)
        XCTAssertEqual(store.currentSizeBytes, 0)
        XCTAssertEqual(try Data(contentsOf: url).count, 0)

        store.append([.sample(makePerfSample())])
        XCTAssertEqual(decodePerfLines(url).count, 1)
        XCTAssertEqual(store.currentSizeBytes, try Data(contentsOf: url).count)
    }

    func testSampleMissingChildCountStillDecodes() throws {
        let sample = makePerfSample(time: Date(timeIntervalSince1970: 1_700_000_000))
        let encoded = try XCTUnwrap(PerfLogCodec.encodeLine(.sample(sample)))
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var sampleObject = try XCTUnwrap(root["sample"] as? [String: Any])
        XCTAssertNotNil(sampleObject.removeValue(forKey: "childCount"))
        root["sample"] = sampleObject
        let legacy = try JSONSerialization.data(withJSONObject: root)
        guard case .sample(let decoded)? = PerfLogCodec.decodeLine(legacy) else {
            return XCTFail("legacy sample line must still decode")
        }
        XCTAssertNil(decoded.childCount)
        XCTAssertEqual(decoded.appMemMB, sample.appMemMB)
    }
}

final class PerfAlerterTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    func testMemoryHighWarnsOncePerCooldownAndEscalatesToCritical() {
        let alerter = PerfAlerter()
        let warn = alerter.process(makePerfSample(time: base, appMemMB: 1600), now: base)
        XCTAssertEqual(warn.map(\.rule), [.memoryHigh])
        XCTAssertEqual(warn.first?.severity, .warning)

        let suppressed = alerter.process(
            makePerfSample(time: base.addingTimeInterval(2), appMemMB: 1620),
            now: base.addingTimeInterval(2)
        )
        XCTAssertTrue(suppressed.isEmpty)

        let later = base.addingTimeInterval(130)
        let escalated = alerter.process(makePerfSample(time: later, appMemMB: 3200), now: later)
        XCTAssertTrue(escalated.contains { $0.rule == .memoryHigh && $0.severity == .critical })
        XCTAssertTrue(escalated.contains { $0.rule == .memoryJump })
    }

    func testCriticalMemoryAlertFiresEvenDuringWarningCooldown() {
        let alerter = PerfAlerter()
        let warn = alerter.process(makePerfSample(time: base, appMemMB: 1600), now: base)
        XCTAssertEqual(warn.first?.severity, .warning)
        let critical = alerter.process(
            makePerfSample(time: base.addingTimeInterval(4), appMemMB: 3200),
            now: base.addingTimeInterval(4)
        )
        XCTAssertTrue(critical.contains { $0.rule == .memoryHigh && $0.severity == .critical })
    }

    func testSlowSpanSurvivesTopSixTruncation() {
        let recorder = PerfSpanRecorder()
        recorder.setEnabled(true)
        let now = DispatchTime.now().uptimeNanoseconds
        // Six busier operations (2 × 800 ms each = 1600 ms total) outrank one
        // single 1500 ms call by total time, but the slow call must still be
        // reported so the slowSpan rule can fire.
        for index in 0..<6 {
            for _ in 0..<2 {
                recorder.end(PerfSpanToken(
                    name: "busy\(index)",
                    startedAtNs: now &- 800_000_000
                ))
            }
        }
        recorder.end(PerfSpanToken(name: "slow", startedAtNs: now &- 1_500_000_000))
        let sample = PerfSampler(spanRecorder: recorder).sample(
            context: PerfWorkloadContext(),
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertTrue(sample.spans.contains { $0.name == "slow" })
        XCTAssertEqual(sample.spans.filter { $0.name.hasPrefix("busy") }.count, 6)
        XCTAssertFalse(sample.spans.prefix(6).contains { $0.name == "slow" })
    }

    func testMemoryJumpFiresOnLargeDeltaAndRespectsCooldown() {
        let alerter = PerfAlerter()
        _ = alerter.process(makePerfSample(time: base, appMemMB: 200), now: base)
        let jumped = alerter.process(makePerfSample(time: base.addingTimeInterval(2), appMemMB: 600), now: base.addingTimeInterval(2))
        XCTAssertEqual(jumped.map(\.rule), [.memoryJump])
        XCTAssertEqual(jumped.first?.value, 400)

        let again = alerter.process(makePerfSample(time: base.addingTimeInterval(4), appMemMB: 1000), now: base.addingTimeInterval(4))
        XCTAssertFalse(again.contains { $0.rule == .memoryJump })
    }

    func testCPUAlertNeedsSustainedSamples() {
        let alerter = PerfAlerter()
        var alerts: [PerfAlert] = []
        for step in 0..<3 {
            let at = base.addingTimeInterval(Double(step) * 2)
            alerts += alerter.process(makePerfSample(time: at, appCPU: 95), now: at)
            if step < 2 {
                XCTAssertTrue(alerts.isEmpty, "should not alert before \(3) consecutive samples")
            }
        }
        XCTAssertEqual(alerts.map(\.rule), [.appCPUHigh])

        // Still hot: the streak already alerted, no duplicate.
        let fourth = base.addingTimeInterval(6)
        XCTAssertTrue(alerter.process(makePerfSample(time: fourth, appCPU: 95), now: fourth).isEmpty)

        // Cooling down resets the streak; a fresh run fires again.
        let cool = base.addingTimeInterval(8)
        XCTAssertTrue(alerter.process(makePerfSample(time: cool, appCPU: 10), now: cool).isEmpty)
        var refired: [PerfAlert] = []
        for step in 0..<3 {
            let at = base.addingTimeInterval(100 + Double(step) * 2)
            refired += alerter.process(makePerfSample(time: at, appCPU: 95), now: at)
        }
        XCTAssertEqual(refired.map(\.rule), [.appCPUHigh])
    }

    func testGPUAlertNeedsSustainedSamplesAndNilResets() {
        let alerter = PerfAlerter()
        var alerts: [PerfAlert] = []
        for step in 0..<2 {
            let at = base.addingTimeInterval(Double(step) * 2)
            alerts += alerter.process(makePerfSample(time: at, gpu: 95), now: at)
        }
        XCTAssertTrue(alerts.isEmpty)
        let broken = base.addingTimeInterval(4)
        XCTAssertTrue(alerter.process(makePerfSample(time: broken, gpu: nil), now: broken).isEmpty)
        var refired: [PerfAlert] = []
        for step in 0..<3 {
            let at = base.addingTimeInterval(6 + Double(step) * 2)
            refired += alerter.process(makePerfSample(time: at, gpu: 95), now: at)
        }
        XCTAssertEqual(refired.map(\.rule), [.gpuHigh])
    }

    func testSlowSpanAlertCarriesSpanNameAndPerSpanCooldown() {
        let alerter = PerfAlerter()
        let slow = PerfSpanSummary(name: "git", count: 1, totalMs: 1500, maxMs: 1500)
        let first = alerter.process(makePerfSample(time: base, spans: [slow]), now: base)
        XCTAssertEqual(first.map(\.rule), [.slowSpan])
        XCTAssertEqual(first.first?.spanName, "git")
        XCTAssertEqual(first.first?.value, 1500)

        let soon = base.addingTimeInterval(5)
        XCTAssertTrue(alerter.process(makePerfSample(time: soon, spans: [slow]), now: soon).isEmpty)

        let other = PerfSpanSummary(name: "state.save", count: 1, totalMs: 2500, maxMs: 2500)
        let otherAlert = alerter.process(
            makePerfSample(time: soon, spans: [other]),
            now: soon
        )
        XCTAssertEqual(otherAlert.map(\.spanName), ["state.save"])

        let afterCooldown = base.addingTimeInterval(31)
        let refired = alerter.process(
            makePerfSample(time: afterCooldown, spans: [slow]),
            now: afterCooldown
        )
        XCTAssertEqual(refired.map(\.spanName), ["git"])
    }

    func testSystemMemoryAlertAndHealthySamplesStaySilent() {
        let alerter = PerfAlerter()
        XCTAssertTrue(alerter.process(makePerfSample(time: base, systemMemPercent: 40), now: base).isEmpty)
        let busy = alerter.process(makePerfSample(time: base.addingTimeInterval(2), systemMemPercent: 95), now: base.addingTimeInterval(2))
        XCTAssertEqual(busy.map(\.rule), [.systemMemoryHigh])
        XCTAssertEqual(busy.first?.value ?? 0, 95, accuracy: 0.01)
    }
}

final class PerfSamplerTests: XCTestCase {
    func testSampleReadsPlausibleMetricsAndDrainsSpans() {
        let recorder = PerfSpanRecorder()
        recorder.setEnabled(true)
        recorder.end(PerfSpanToken(
            name: "restore",
            startedAtNs: DispatchTime.now().uptimeNanoseconds &- 3_000_000
        ))
        let sampler = PerfSampler(spanRecorder: recorder)
        var context = PerfWorkloadContext()
        context.windows = 2
        context.folders = 5
        context.tasks = 9
        context.runningTasks = 3
        context.liveTerminals = 4

        let sample = sampler.sample(context: context, now: Date(timeIntervalSince1970: 1_700_000_000))

        XCTAssertGreaterThan(sample.appMemMB, 0)
        XCTAssertGreaterThanOrEqual(sample.appPeakMB, sample.appMemMB - 1)
        XCTAssertGreaterThanOrEqual(sample.appCPU, 0)
        XCTAssertGreaterThan(sample.systemMemTotalMB, 0)
        XCTAssertGreaterThan(sample.systemMemUsedMB, 0)
        XCTAssertLessThanOrEqual(sample.systemMemUsedMB, sample.systemMemTotalMB)
        XCTAssertGreaterThanOrEqual(sample.systemCPU, 0)
        XCTAssertLessThanOrEqual(sample.systemCPU, 100)
        if let gpu = sample.gpuUtil {
            XCTAssertGreaterThanOrEqual(gpu, 0)
            XCTAssertLessThanOrEqual(gpu, 100)
        }
        XCTAssertEqual(sample.windows, 2)
        XCTAssertEqual(sample.folders, 5)
        XCTAssertEqual(sample.tasks, 9)
        XCTAssertEqual(sample.runningTasks, 3)
        XCTAssertEqual(sample.liveTerminals, 4)
        XCTAssertEqual(sample.spans.first?.name, "restore")
        XCTAssertEqual(sample.spans.first?.count, 1)
        XCTAssertNotNil(sample.childCount)
        XCTAssertGreaterThanOrEqual(sample.childCount ?? 0, sample.processes.count)
        XCTAssertTrue(recorder.drain().isEmpty, "sampling must close the span window")
    }

    func testSecondSampleProducesSystemCPUReading() {
        let sampler = PerfSampler(spanRecorder: PerfSpanRecorder())
        let context = PerfWorkloadContext()
        _ = sampler.sample(context: context, now: baseDate(0))
        let second = sampler.sample(context: context, now: baseDate(2))
        XCTAssertGreaterThanOrEqual(second.systemCPU, 0)
        XCTAssertLessThanOrEqual(second.systemCPU, 100)
        XCTAssertGreaterThanOrEqual(second.appCPU, 0)
    }

    private func baseDate(_ offset: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + offset)
    }
}

@MainActor
final class PerfMonitorIntegrationTests: XCTestCase {
    /// Drives the real 2 s timer once: sample lands on the main actor, one log
    /// line is on disk, and stop/clear settle cleanly.
    func testMonitorSamplesPublishesAndStops() throws {
        let url = perfTestTempURL("monitor")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let monitor = PerfMonitor(logURL: url, logCapBytes: 1_000_000)
        monitor.start { PerfWorkloadContext() }

        let firstSampleDeadline = expectation(description: "timer fires and publishes a sample")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
            firstSampleDeadline.fulfill()
        }
        wait(for: [firstSampleDeadline], timeout: 6)

        XCTAssertTrue(monitor.isRunning)
        XCTAssertNotNil(monitor.latest)
        XCTAssertFalse(monitor.history.isEmpty)
        XCTAssertGreaterThan(monitor.logBytes, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(decodePerfLines(url).isEmpty)

        monitor.stop()
        XCTAssertFalse(monitor.isRunning)

        monitor.clearLog()
        let clearDeadline = Date().addingTimeInterval(1.5)
        while monitor.logBytes != 0, Date() < clearDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(monitor.logBytes, 0)
        XCTAssertEqual(try Data(contentsOf: url).count, 0)
    }
}

final class PerfSamplingWorkerTests: XCTestCase {
    func testWorkerProducesSampleAndWritesLogLine() throws {
        let url = perfTestTempURL("worker")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PerfLogStore(url: url, maxBytes: 1_000_000)
        let worker = PerfSamplingWorker(logStore: store)
        var context = PerfWorkloadContext()
        context.windows = 1
        context.folders = 2
        context.tasks = 3
        context.runningTasks = 1

        let result = worker.sample(
            context: context,
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertEqual(result.sample.windows, 1)
        XCTAssertEqual(result.sample.tasks, 3)
        XCTAssertGreaterThan(result.sample.appMemMB, 0)
        XCTAssertEqual(result.logBytes, store.currentSizeBytes)
        XCTAssertGreaterThan(result.logBytes, 0)

        let records = decodePerfLines(url)
        XCTAssertEqual(records.count, 1)
        guard case .sample(let logged) = records[0] else {
            return XCTFail("expected a sample line")
        }
        XCTAssertEqual(logged.appMemMB, result.sample.appMemMB)
        XCTAssertEqual(logged.tasks, 3)
    }
}

// MARK: - Readout / panel data helpers

final class PerfHistoryWindowTests: XCTestCase {
    private func point(_ offset: TimeInterval, mem: Double = 200) -> PerfHistoryPoint {
        PerfHistoryPoint(sample: makePerfSample(
            time: Date(timeIntervalSince1970: 1_700_000_000 + offset),
            appMemMB: mem
        ))
    }

    func testMergeSkipsOverlapAndAppendsNewerLivePoints() {
        let disk = (0..<10).map { point(Double($0) * 2) }
        let live = (9..<15).map { point(Double($0) * 2) }
        let merged = PerfHistoryWindow.merged(disk: disk, live: live, minutes: 5)

        XCTAssertEqual(merged.count, 15)
        XCTAssertEqual(merged.map(\.time), (0..<15).map { disk[0].time.addingTimeInterval(Double($0) * 2) })
        XCTAssertEqual(Set(merged.map(\.time)).count, merged.count, "overlapping live points must be skipped")
    }

    func testMergeUsesLivePointsWhenDiskIsEmpty() {
        let live = (0..<4).map { point(Double($0) * 2) }
        let merged = PerfHistoryWindow.merged(disk: [], live: live, minutes: 1)
        XCTAssertEqual(merged.map(\.time), live.map(\.time))
    }

    func testMergeTrimsOldestPointsToTheRequestedMinutes() {
        let disk = (0..<40).map { point(Double($0) * 2, mem: Double(100 + $0)) }
        let live = (40..<45).map { point(Double($0) * 2, mem: Double(100 + $0)) }
        let merged = PerfHistoryWindow.merged(disk: disk, live: live, minutes: 1)

        XCTAssertEqual(merged.count, 30, "1 minute at 2 s is 30 points")
        XCTAssertEqual(merged.first?.appMemMB, 115)
        XCTAssertEqual(merged.last?.appMemMB, 144)
    }
}

@MainActor
final class PerfReadoutModelTests: XCTestCase {
    func testMetricKindsExposeValuesFractionsAndFormatting() {
        let sample = makePerfSample(appMemMB: 1200, appCPU: 90, gpu: 10, systemMemPercent: 95, childCount: 4)
        XCTAssertEqual(PerfMetricKind.appCPU.value(in: sample), 90)
        XCTAssertEqual(PerfMetricKind.appCPU.fraction(in: 90) ?? 0, 0.9, accuracy: 0.001)
        XCTAssertTrue(PerfMetricKind.appCPU.isHot(90))
        XCTAssertFalse(PerfMetricKind.appCPU.isHot(80))
        XCTAssertEqual(PerfMetricKind.appCPU.formatted(90), "90%")
        XCTAssertEqual(PerfMetricKind.appMem.formatted(1536), "1.50 GB")
        XCTAssertEqual(PerfMetricKind.gpuMem.value(in: sample), 128)
        XCTAssertEqual(PerfMetricKind.swap.formatted(512), "512 MB")
        XCTAssertEqual(PerfMetricKind.children.value(in: sample), 4)
        XCTAssertEqual(PerfMetricKind.children.formatted(4), "4")
        XCTAssertFalse(PerfMetricKind.gpuUtil.isHot(sample.gpuUtil))

        let point = PerfHistoryPoint(sample: sample)
        XCTAssertEqual(PerfMetricKind.appMem.value(in: point), 1200)
        XCTAssertEqual(PerfMetricKind.gpuUtil.value(in: point), 10)
        XCTAssertEqual(PerfMetricKind.sysMem.value(in: point) ?? 0, 95, accuracy: 0.01)
        XCTAssertEqual(PerfMetricKind.gpuMem.value(in: point), 128)
        XCTAssertEqual(PerfMetricKind.children.value(in: point), 4)

        XCTAssertEqual(PerfMetricKind.defaultPinned, [.appCPU, .appMem, .gpuUtil])
        XCTAssertEqual(PerfMetricKind.allCases.count, 8)
    }

    func testPinnedNormalizationAndSettingsStorage() {
        XCTAssertEqual(YgbxSettingsModel.normalizedPerfPinned([]), PerfMetricKind.defaultPinned)
        let many: [PerfMetricKind] = [.swap, .gpuMem, .sysCPU, .children, .sysMem, .gpuUtil, .appMem]
        let capped = YgbxSettingsModel.normalizedPerfPinned(many)
        XCTAssertEqual(capped, [.swap, .gpuMem, .sysCPU, .children, .sysMem])
        XCTAssertEqual(
            YgbxSettingsModel.normalizedPerfPinned([.swap, .swap, .appMem]),
            [.swap, .appMem]
        )

        XCTAssertNil(YgbxSettingsModel.storedPerfPinned(PerfMetricKind.defaultPinned))
        XCTAssertEqual(YgbxSettingsModel.storedPerfPinned([.swap, .appMem]), ["swap", "appMem"])
        XCTAssertEqual(
            YgbxSettingsModel.resolvedPerfPinned(["swap", "nope", "appMem"]),
            [.swap, .appMem]
        )
        XCTAssertEqual(YgbxSettingsModel.resolvedPerfPinned("garbage"), PerfMetricKind.defaultPinned)
        XCTAssertEqual(YgbxSettingsModel.resolvedPerfPinned(["appCPU", "appCPU"]), [.appCPU])
    }
}

@MainActor
final class PerfMonitorHistoryTests: XCTestCase {
    func testHistoryLoadsRequestedRangeFromTheLogTail() async {
        let url = perfTestTempURL("history")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PerfLogStore(url: url, maxBytes: 5_000_000)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<240 {
            store.append([.sample(makePerfSample(
                time: base.addingTimeInterval(Double(index) * 2),
                appMemMB: Double(100 + index)
            ))])
        }
        let monitor = PerfMonitor(logURL: url, logCapBytes: 5_000_000)

        let oneMinute = await monitor.history(minutes: 1)
        XCTAssertEqual(oneMinute.count, 30)
        XCTAssertEqual(oneMinute.first?.appMemMB, 310)
        XCTAssertEqual(oneMinute.last?.appMemMB, 339)

        let fiveMinutes = await monitor.history(minutes: 5)
        XCTAssertEqual(fiveMinutes.count, 150)
        XCTAssertEqual(fiveMinutes.first?.appMemMB, 190)
        XCTAssertEqual(fiveMinutes.last?.appMemMB, 339)
        XCTAssertEqual(fiveMinutes.last?.childCount, 3)
        XCTAssertEqual(fiveMinutes.last?.gpuMemMB, 128)
    }
}

@MainActor
final class PerfWorkloadContextTests: XCTestCase {
    func testStoreContextCountsLiveTasksAndAttributesTerminals() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-perf-context-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let store = makeTestStore()
        let base = store.perfWorkloadContext()
        let workspace = store.addWorkspace(workingDirectory: dir)
        let active = try XCTUnwrap(workspace.activeSession)
        let second = store.addTab(in: workspace, activate: false)
        _ = store.addTab(in: workspace, activate: false)

        active.activityState = .running
        second.customTitle = "Build task"
        let activeEngine = try XCTUnwrap(active.engine as? TestEngine)
        let secondEngine = try XCTUnwrap(second.engine as? TestEngine)
        activeEngine.foregroundPid = 111
        secondEngine.foregroundPid = 222

        let context = store.perfWorkloadContext()
        XCTAssertEqual(context.folders - base.folders, 1)
        XCTAssertEqual(context.tasks - base.tasks, 3)
        XCTAssertEqual(context.runningTasks - base.runningTasks, 1)
        XCTAssertEqual(context.liveTerminals - base.liveTerminals, 2)
        let captured = context.sessions.filter { $0.foregroundPid == 111 || $0.foregroundPid == 222 }
        XCTAssertEqual(captured.map(\.foregroundPid), [111, 222])
        XCTAssertEqual(captured.first?.title, TaskTitles.displayName(for: active))
        XCTAssertEqual(captured.first?.agentId, active.agent.id)
        XCTAssertEqual(captured.last?.title, "Build task")
    }
}
