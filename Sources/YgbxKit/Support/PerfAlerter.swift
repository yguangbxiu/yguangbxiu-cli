import Foundation

/// Thresholds for the continuous performance monitor. Kept in one struct so
/// tests (and a future settings panel) can tune them without hunting through
/// rule code.
struct PerfThresholds: Equatable, Sendable {
    /// App physical footprint warning / critical levels, MB.
    var appMemoryWarnMB: Double = 1500
    var appMemoryCriticalMB: Double = 3000
    /// Footprint increase between two consecutive samples that counts as a spike.
    var appMemoryJumpMB: Double = 350
    /// App CPU percent (100 = one core) that must persist before alerting.
    var appCPUHighPercent: Double = 85
    /// GPU utilisation percent that must persist before alerting.
    var gpuHighPercent: Double = 90
    /// Machine-wide memory used share, percent.
    var systemMemoryHighPercent: Double = 90
    /// Consecutive samples above a threshold before CPU/GPU alerts fire.
    var sustainedSamples: Int = 3
    /// A single span slower than this (ms) is recorded as a bottleneck.
    var slowSpanMs: Double = 1200

    var memoryCooldown: TimeInterval = 120
    var jumpCooldown: TimeInterval = 60
    var cpuCooldown: TimeInterval = 90
    var gpuCooldown: TimeInterval = 90
    var systemMemoryCooldown: TimeInterval = 120
    var slowSpanCooldown: TimeInterval = 30
}

/// Evaluates each sample against thresholds and emits alerts.
///
/// Stateful by design: CPU/GPU rules need a short run of consecutive samples,
/// and every rule is rate-limited by its cooldown so a sustained issue logs
/// once per window instead of every tick. Not thread-safe — the monitor runs
/// it on its single sampling queue.
final class PerfAlerter: @unchecked Sendable {
    let thresholds: PerfThresholds

    private var lastFired: [String: Date] = [:]
    private var cpuStreak = 0
    private var cpuAlertedThisStreak = false
    private var gpuStreak = 0
    private var gpuAlertedThisStreak = false
    private var previousSample: PerfSample?

    init(thresholds: PerfThresholds = PerfThresholds()) {
        self.thresholds = thresholds
    }

    func process(_ sample: PerfSample, now: Date? = nil) -> [PerfAlert] {
        let at = now ?? sample.time
        var alerts: [PerfAlert] = []
        let attribution = sample.attribution

        // Memory high (critical takes precedence over warning). Separate
        // cooldown keys so a sudden jump from warning to critical is not
        // swallowed by the warning's cooldown window.
        if sample.appMemMB >= thresholds.appMemoryCriticalMB {
            if let alert = fire(
                rule: .memoryHigh, key: "memoryHigh.critical",
                cooldown: thresholds.memoryCooldown,
                severity: .critical, value: sample.appMemMB,
                threshold: thresholds.appMemoryCriticalMB, at: at, attribution: attribution
            ) {
                alerts.append(alert)
            }
        } else if sample.appMemMB >= thresholds.appMemoryWarnMB {
            if let alert = fire(
                rule: .memoryHigh, key: "memoryHigh.warning",
                cooldown: thresholds.memoryCooldown,
                severity: .warning, value: sample.appMemMB,
                threshold: thresholds.appMemoryWarnMB, at: at, attribution: attribution
            ) {
                alerts.append(alert)
            }
        }

        // Memory jump between consecutive samples.
        if let previous = previousSample {
            let jump = sample.appMemMB - previous.appMemMB
            if jump >= thresholds.appMemoryJumpMB {
                if let alert = fire(
                    rule: .memoryJump, key: "memoryJump", cooldown: thresholds.jumpCooldown,
                    severity: .warning, value: jump,
                    threshold: thresholds.appMemoryJumpMB, at: at, attribution: attribution
                ) {
                    alerts.append(alert)
                }
            }
        }

        // App CPU sustained high.
        if sample.appCPU >= thresholds.appCPUHighPercent {
            cpuStreak += 1
            if cpuStreak >= thresholds.sustainedSamples, !cpuAlertedThisStreak {
                cpuAlertedThisStreak = true
                if let alert = fire(
                    rule: .appCPUHigh, key: "appCPUHigh", cooldown: thresholds.cpuCooldown,
                    severity: .warning, value: sample.appCPU,
                    threshold: thresholds.appCPUHighPercent, at: at, attribution: attribution
                ) {
                    alerts.append(alert)
                }
            }
        } else {
            cpuStreak = 0
            cpuAlertedThisStreak = false
        }

        // GPU sustained high.
        if let gpu = sample.gpuUtil, gpu >= thresholds.gpuHighPercent {
            gpuStreak += 1
            if gpuStreak >= thresholds.sustainedSamples, !gpuAlertedThisStreak {
                gpuAlertedThisStreak = true
                if let alert = fire(
                    rule: .gpuHigh, key: "gpuHigh", cooldown: thresholds.gpuCooldown,
                    severity: .warning, value: gpu,
                    threshold: thresholds.gpuHighPercent, at: at, attribution: attribution
                ) {
                    alerts.append(alert)
                }
            }
        } else {
            gpuStreak = 0
            gpuAlertedThisStreak = false
        }

        // Machine memory nearly full.
        if sample.systemMemTotalMB > 0, sample.systemMemPercent >= thresholds.systemMemoryHighPercent {
            if let alert = fire(
                rule: .systemMemoryHigh, key: "systemMemoryHigh",
                cooldown: thresholds.systemMemoryCooldown,
                severity: .warning, value: sample.systemMemPercent,
                threshold: thresholds.systemMemoryHighPercent, at: at, attribution: attribution
            ) {
                alerts.append(alert)
            }
        }

        // Slow operations recorded in this window.
        for span in sample.spans where span.maxMs >= thresholds.slowSpanMs {
            if let alert = fire(
                rule: .slowSpan, key: "slowSpan:\(span.name)",
                cooldown: thresholds.slowSpanCooldown,
                severity: .warning, value: span.maxMs,
                threshold: thresholds.slowSpanMs, at: at,
                attribution: attribution, spanName: span.name
            ) {
                alerts.append(alert)
            }
        }

        previousSample = sample
        return alerts
    }

    private func fire(
        rule: PerfAlertRule,
        key: String,
        cooldown: TimeInterval,
        severity: PerfSeverity,
        value: Double,
        threshold: Double,
        at: Date,
        attribution: PerfAttribution,
        spanName: String? = nil
    ) -> PerfAlert? {
        if let last = lastFired[key], at.timeIntervalSince(last) < cooldown { return nil }
        lastFired[key] = at
        return PerfAlert(
            time: at,
            rule: rule,
            severity: severity,
            value: value,
            threshold: threshold,
            spanName: spanName,
            attribution: attribution
        )
    }
}
