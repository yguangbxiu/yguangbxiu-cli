import Foundation
import os

/// Continuous, low-overhead performance monitor for the running app.
///
/// One sample every 2 s covers the app process (footprint / peak / CPU), the
/// machine (CPU / memory / swap), the GPU (IOAccelerator utilisation and
/// memory), the app's subprocesses (shells and agents, attributed to their tab
/// through the controlling tty) and the spans drained from `PerfSpanRecorder`
/// (which named operation spent time in this window).
///
/// Every sample and every threshold alert is appended as one JSON line to a
/// size-capped log (`5 MB` by default — oldest lines are dropped, the file
/// never grows past the cap). The dashboard reads the in-memory history; the
/// tail of the log seeds the chart and alerts on the next launch.
@MainActor
@Observable
final class PerfMonitor {
    static let shared = PerfMonitor()

    nonisolated static let sampleInterval: TimeInterval = 2.0
    /// 1800 points = one hour at the 2 s cadence; the detail modal's widest
    /// range. In memory only (~180 KB), the LRU trim keeps the newest points.
    nonisolated static let historyLimit = 1800
    nonisolated static let alertLimit = 100
    nonisolated static let maxLogBytes = 5 * 1024 * 1024
    nonisolated static let seedSampleLimit = 180
    nonisolated static let seedAlertLimit = 30
    nonisolated static let logFileName = "perf-log.jsonl"

    /// `~/Library/Application Support/yguangbxiu-cli/perf/perf-log.jsonl`
    nonisolated static var defaultLogURL: URL {
        YgbxShellIntegration
            .ygbxAppSupport("perf", isDirectory: true)
            .appendingPathComponent(logFileName)
    }

    private(set) var latest: PerfSample?
    private(set) var history: [PerfHistoryPoint] = []
    private(set) var alerts: [PerfAlert] = []
    private(set) var isRunning = false
    private(set) var logBytes: Int = 0

    let logURL: URL
    let logCapBytes: Int

    private let logStore: PerfLogStore
    private let queue = DispatchQueue(label: "com.yguangbxiu.cli.perf-monitor", qos: .utility)
    private var worker: PerfSamplingWorker?
    private var timer: DispatchSourceTimer?
    private var watchdog: MainThreadHangWatchdog?
    private var contextProvider: (@MainActor () -> PerfWorkloadContext)?
    private var runGeneration = 0
    private var lastHangAlertAt: Date?

    init(
        logURL: URL = PerfMonitor.defaultLogURL,
        logCapBytes: Int = PerfMonitor.maxLogBytes
    ) {
        self.logURL = logURL
        self.logCapBytes = logCapBytes
        self.logStore = PerfLogStore(url: logURL, maxBytes: logCapBytes)
        self.logBytes = logStore.currentSizeBytes
    }

    /// Starts sampling (idempotent). The provider runs on the main actor once
    /// per tick and returns the counts + live terminal pids used for context
    /// and subprocess attribution.
    func start(contextProvider: @escaping @MainActor () -> PerfWorkloadContext) {
        self.contextProvider = contextProvider
        guard !isRunning else { return }
        isRunning = true
        runGeneration &+= 1
        let generation = runGeneration
        PerfSpanRecorder.shared.setEnabled(true)

        let worker = PerfSamplingWorker(logStore: logStore)
        self.worker = worker

        // Seed history / recent alerts from the tail of the previous log off-main.
        let store = logStore
        queue.async { [weak self] in
            let recent = store.loadRecent(
                sampleLimit: Self.seedSampleLimit,
                alertLimit: Self.seedAlertLimit
            )
            let points = recent.samples.map(PerfHistoryPoint.init(sample:))
            let seededAlerts = recent.alerts
            let size = store.currentSizeBytes
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.runGeneration == generation else { return }
                if self.history.isEmpty { self.history = points }
                if self.alerts.isEmpty, !seededAlerts.isEmpty {
                    self.alerts = Array(seededAlerts.suffix(Self.alertLimit))
                }
                self.logBytes = size
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + 0.8,
            repeating: .milliseconds(Int(Self.sampleInterval * 1000)),
            leeway: .milliseconds(200)
        )
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        timer.resume()
        self.timer = timer

        let watchdog = MainThreadHangWatchdog { [weak self] durationMs in
            Task { @MainActor [weak self] in
                self?.noteHang(durationMs: durationMs)
            }
        }
        watchdog.start()
        self.watchdog = watchdog
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        runGeneration &+= 1
        timer?.cancel()
        timer = nil
        watchdog?.stop()
        watchdog = nil
        worker = nil
        contextProvider = nil
        PerfSpanRecorder.shared.setEnabled(false)
    }

    /// Empties the on-disk log and the dashboard's bottleneck list.
    func clearLog() {
        let store = logStore
        let generation = runGeneration
        queue.async { [weak self] in
            let bytes = store.clear()
            Task { @MainActor [weak self] in
                guard let self, self.runGeneration == generation else { return }
                self.logBytes = bytes
                self.alerts = []
            }
        }
    }

    /// Reads up to `minutes` of samples (2 s cadence) from the tail of the
    /// on-disk log, oldest first, off the main actor. The detail modal calls
    /// this when it opens or switches range, then merges live points via
    /// `PerfHistoryWindow.merged` so the chart keeps advancing.
    func history(minutes: Int) async -> [PerfHistoryPoint] {
        let store = logStore
        let limit = max(1, minutes * PerfHistoryWindow.samplesPerMinute)
        return await withCheckedContinuation { continuation in
            queue.async {
                let recent = store.loadRecent(sampleLimit: limit, alertLimit: 0)
                continuation.resume(returning: recent.samples.map(PerfHistoryPoint.init(sample:)))
            }
        }
    }

    // MARK: - Sampling loop

    private func tick() {
        guard isRunning, let provider = contextProvider, let worker else { return }
        let context = provider()
        let now = Date()
        let generation = runGeneration
        queue.async { [weak self] in
            let result = worker.sample(context: context, now: now)
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.runGeneration == generation else { return }
                self.apply(result)
            }
        }
    }

    private func apply(_ result: PerfSamplingResult) {
        latest = result.sample
        history.append(PerfHistoryPoint(sample: result.sample))
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }
        if !result.alerts.isEmpty {
            alerts.append(contentsOf: result.alerts)
            if alerts.count > Self.alertLimit {
                alerts.removeFirst(alerts.count - Self.alertLimit)
            }
        }
        logBytes = result.logBytes
    }

    /// Called from the watchdog when the main thread was blocked at least
    /// `threshold` ms. Coalesced to one alert per second; the current sample's
    /// nodes are attached so the bottleneck points at what was running.
    private func noteHang(durationMs: Double) {
        guard isRunning, let worker else { return }
        let now = Date()
        if let last = lastHangAlertAt, now.timeIntervalSince(last) < 1.0 { return }
        lastHangAlertAt = now
        let rounded = (durationMs * 10).rounded() / 10
        let alert = PerfAlert(
            time: now,
            rule: .mainThreadHang,
            severity: rounded >= 1000 ? .critical : .warning,
            value: rounded,
            threshold: MainThreadHangWatchdog.defaultThresholdMs,
            attribution: latest?.attribution ?? .empty
        )
        let generation = runGeneration
        queue.async { [weak self] in
            let bytes = worker.logAlert(alert)
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.runGeneration == generation else { return }
                self.alerts.append(alert)
                if self.alerts.count > Self.alertLimit {
                    self.alerts.removeFirst(self.alerts.count - Self.alertLimit)
                }
                self.logBytes = bytes
            }
        }
    }
}

/// Result of one sampling pass, handed from the sampling queue back to the
/// main actor.
struct PerfSamplingResult: Sendable {
    let sample: PerfSample
    let alerts: [PerfAlert]
    let logBytes: Int
}

/// Owns the stateful sampler + alerter. Every method runs on the monitor's
/// single serial queue, which is why the class is unchecked-Sendable rather
/// than internally locked.
final class PerfSamplingWorker: @unchecked Sendable {
    private let logStore: PerfLogStore
    private let sampler = PerfSampler()
    private let alerter: PerfAlerter

    init(logStore: PerfLogStore, thresholds: PerfThresholds = PerfThresholds()) {
        self.logStore = logStore
        self.alerter = PerfAlerter(thresholds: thresholds)
    }

    func sample(context: PerfWorkloadContext, now: Date) -> PerfSamplingResult {
        let sample = sampler.sample(context: context, now: now)
        let alerts = alerter.process(sample, now: now)
        var records: [PerfLogRecord] = [.sample(sample)]
        records.append(contentsOf: alerts.map { .alert($0) })
        let bytes = logStore.append(records)
        return PerfSamplingResult(sample: sample, alerts: alerts, logBytes: bytes)
    }

    func logAlert(_ alert: PerfAlert) -> Int {
        logStore.append([.alert(alert)])
    }
}

/// Watches the main thread from a background queue with one probe in flight at
/// a time. Each probe is posted to the main queue; when it eventually runs its
/// wait time is the stall duration. The timer is cancelled with the monitor.
final class MainThreadHangWatchdog: @unchecked Sendable {
    nonisolated static let defaultIntervalMs: Double = 250
    nonisolated static let defaultThresholdMs: Double = 250

    private let intervalMs: Double
    private let thresholdMs: Double
    private let onHang: @Sendable (Double) -> Void
    private let queue = DispatchQueue(label: "com.yguangbxiu.cli.perf-hang-watchdog", qos: .utility)
    private let probeInFlight = OSAllocatedUnfairLock(initialState: false)
    private var timer: DispatchSourceTimer?

    init(
        intervalMs: Double = MainThreadHangWatchdog.defaultIntervalMs,
        thresholdMs: Double = MainThreadHangWatchdog.defaultThresholdMs,
        onHang: @escaping @Sendable (Double) -> Void
    ) {
        self.intervalMs = intervalMs
        self.thresholdMs = thresholdMs
        self.onHang = onHang
    }

    func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(
            deadline: .now() + .milliseconds(Int(intervalMs)),
            repeating: .milliseconds(Int(intervalMs)),
            leeway: .milliseconds(20)
        )
        source.setEventHandler { [weak self] in
            self?.probe()
        }
        source.resume()
        timer = source
    }

    func stop() {
        timer?.cancel()
        timer = nil
        probeInFlight.withLock { $0 = false }
    }

    private func probe() {
        let shouldProbe = probeInFlight.withLock { inFlight -> Bool in
            guard !inFlight else { return false }
            inFlight = true
            return true
        }
        guard shouldProbe else { return }
        let sentAtNs = DispatchTime.now().uptimeNanoseconds
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let waitedMs = Double(DispatchTime.now().uptimeNanoseconds &- sentAtNs) / 1_000_000
            self.probeInFlight.withLock { $0 = false }
            if waitedMs >= self.thresholdMs {
                self.onHang(waitedMs)
            }
        }
    }
}
