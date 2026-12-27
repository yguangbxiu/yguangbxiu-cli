import Foundation

/// Totals for one named operation collected between two samples.
///
/// Spans are recorded in-process by `PerfSpanRecorder` and drained by
/// `PerfSampler` on every tick, so each sample's `spans` list describes
/// exactly what the app worked on during that sampling window.
struct PerfSpanSummary: Codable, Equatable, Sendable, Identifiable {
    let name: String
    let count: Int
    let totalMs: Double
    let maxMs: Double

    var id: String { name }
}

/// One subprocess under the app — a shell, the agent TUI running on top of it,
/// or a helper. CPU and memory are read from the kernel (`proc_pid_rusage`),
/// and `session` / `agentId` tie the process back to the terminal task via its
/// controlling tty when possible.
struct PerfChildProcess: Codable, Equatable, Sendable, Identifiable {
    let pid: Int32
    let name: String
    let cpuPercent: Double
    let residentMB: Double
    let session: String?
    let agentId: String?

    var id: Int32 { pid }
}

/// The live terminal processes the UI knows about, captured on the main actor
/// before a sample runs off-main. `foregroundPid` is resolved to a controlling
/// tty on the sampling queue so subprocesses can be attributed to their tab.
struct PerfSessionRef: Sendable, Equatable {
    let title: String
    let agentId: String
    let foregroundPid: Int32
}

/// Workload context captured on the main actor at tick time (counts only —
/// titles/pids stay in `sessions` and never get written to the log).
struct PerfWorkloadContext: Sendable, Equatable {
    var windows = 0
    var folders = 0
    var tasks = 0
    var runningTasks = 0
    var liveTerminals = 0
    var sessions: [PerfSessionRef] = []
}

/// One complete performance sample: the app process, the machine, and what the
/// app was doing during the window. Every field is cheap to serialise so a
/// long-running log stays small.
struct PerfSample: Codable, Equatable, Sendable {
    let time: Date
    /// App process memory (physical footprint, the number Activity Monitor's
    /// "Memory" column corresponds to for this process).
    let appMemMB: Double
    /// Highest physical footprint seen this process lifetime.
    let appPeakMB: Double
    /// App CPU usage, percent of one core (can exceed 100 on multi-core).
    let appCPU: Double
    /// GPU device utilisation (0…100), nil when the pane reports none.
    let gpuUtil: Double?
    /// GPU memory in use, MB.
    let gpuMemMB: Double?
    /// Machine-wide CPU busy share (0…100 across all cores).
    let systemCPU: Double
    let systemMemUsedMB: Double
    let systemMemTotalMB: Double
    let swapUsedMB: Double?
    /// Number of descendant processes (shells, agents, helpers) observed in
    /// this sample. `processes` only carries the top few; this is the total.
    /// Optional so samples logged before the field existed still decode.
    let childCount: Int?
    let windows: Int
    let folders: Int
    let tasks: Int
    let runningTasks: Int
    let liveTerminals: Int
    let spans: [PerfSpanSummary]
    let processes: [PerfChildProcess]

    var systemMemPercent: Double {
        guard systemMemTotalMB > 0 else { return 0 }
        return min(100, max(0, systemMemUsedMB / systemMemTotalMB * 100))
    }

    var attribution: PerfAttribution {
        PerfAttribution(
            spans: spans,
            processes: processes,
            windows: windows,
            folders: folders,
            tasks: tasks,
            runningTasks: runningTasks,
            liveTerminals: liveTerminals
        )
    }
}

/// Bubble-up attribution carried by an alert: the sample's top nodes at the
/// moment the threshold tripped.
struct PerfAttribution: Codable, Equatable, Sendable {
    let spans: [PerfSpanSummary]
    let processes: [PerfChildProcess]
    let windows: Int
    let folders: Int
    let tasks: Int
    let runningTasks: Int
    let liveTerminals: Int

    static let empty = PerfAttribution(
        spans: [],
        processes: [],
        windows: 0,
        folders: 0,
        tasks: 0,
        runningTasks: 0,
        liveTerminals: 0
    )
}

/// A compact series point kept in memory / persisted by derivation for the
/// dashboard sparklines and the detail charts. `PerfHistoryPoint` is not
/// written to the log itself — it is derived from `PerfSample` records when
/// the log is loaded.
struct PerfHistoryPoint: Equatable, Sendable, Identifiable {
    let time: Date
    let appMemMB: Double
    let appPeakMB: Double
    let appCPU: Double
    let gpuPercent: Double?
    let gpuMemMB: Double?
    let systemCPU: Double
    let systemMemPercent: Double
    let swapUsedMB: Double?
    let childCount: Int?

    var id: Date { time }

    init(sample: PerfSample) {
        time = sample.time
        appMemMB = sample.appMemMB
        appPeakMB = sample.appPeakMB
        appCPU = sample.appCPU
        gpuPercent = sample.gpuUtil
        gpuMemMB = sample.gpuMemMB
        systemCPU = sample.systemCPU
        systemMemPercent = sample.systemMemPercent
        swapUsedMB = sample.swapUsedMB
        childCount = sample.childCount
    }
}

/// Merges a window loaded from the log's tail with the newest live points so
/// the detail modal keeps advancing between samples without re-reading the
/// file. Points already present on disk (≤ the disk tail's timestamp) are
/// skipped; the result is trimmed to the newest `minutes` of samples.
enum PerfHistoryWindow {
    static let samplesPerMinute = 30

    static func merged(
        disk: [PerfHistoryPoint],
        live: [PerfHistoryPoint],
        minutes: Int
    ) -> [PerfHistoryPoint] {
        let limit = max(1, minutes * samplesPerMinute)
        var result = disk
        let diskTail = disk.last?.time
        for point in live {
            if let diskTail, point.time <= diskTail { continue }
            result.append(point)
        }
        if result.count > limit {
            result.removeFirst(result.count - limit)
        }
        return result
    }
}

/// The eight metrics the title-bar readout, popover panel and detail modal
/// present. Raw values are the stable identifiers persisted under
/// `performance.pinned` in settings.json.
enum PerfMetricKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case appCPU
    case appMem
    case gpuUtil
    case sysMem
    case sysCPU
    case gpuMem
    case swap
    case children

    static let defaultPinned: [PerfMetricKind] = [.appCPU, .appMem, .gpuUtil]
    static let maxPinned = 5

    var id: String { rawValue }

    /// Localization key for the metric's name (also the English label).
    var titleKey: String {
        switch self {
        case .appCPU: return "CPU"
        case .appMem: return "Memory"
        case .gpuUtil: return "GPU"
        case .sysMem: return "System Memory"
        case .sysCPU: return "System CPU"
        case .gpuMem: return "GPU Memory"
        case .swap: return "Swap"
        case .children: return "Subprocesses"
        }
    }

    var subtitleKey: String {
        switch self {
        case .appCPU: return "App"
        case .appMem: return "footprint"
        case .gpuUtil: return "usage"
        case .sysMem: return "machine"
        case .sysCPU: return "all cores"
        case .gpuMem: return "GPU"
        case .swap: return "used"
        case .children: return "active"
        }
    }

    /// Upper end of the row bar / heat scale. Percent metrics use 100; memory
    /// uses the 1500 MB warning level so the bar fills as the app approaches
    /// it. Purely visual — alerts keep their own thresholds in `PerfThresholds`.
    var scaleMax: Double {
        switch self {
        case .appCPU, .gpuUtil, .sysMem, .sysCPU: return 100
        case .appMem: return 1500
        case .gpuMem, .swap: return 2048
        case .children: return 40
        }
    }

    func value(in sample: PerfSample) -> Double? {
        switch self {
        case .appCPU: return sample.appCPU
        case .appMem: return sample.appMemMB
        case .gpuUtil: return sample.gpuUtil
        case .sysMem: return sample.systemMemPercent
        case .sysCPU: return sample.systemCPU
        case .gpuMem: return sample.gpuMemMB
        case .swap: return sample.swapUsedMB
        case .children: return sample.childCount.map(Double.init)
        }
    }

    func value(in point: PerfHistoryPoint) -> Double? {
        switch self {
        case .appCPU: return point.appCPU
        case .appMem: return point.appMemMB
        case .gpuUtil: return point.gpuPercent
        case .sysMem: return point.systemMemPercent
        case .sysCPU: return point.systemCPU
        case .gpuMem: return point.gpuMemMB
        case .swap: return point.swapUsedMB
        case .children: return point.childCount.map(Double.init)
        }
    }

    func formatted(_ value: Double) -> String {
        switch self {
        case .appCPU, .gpuUtil, .sysMem, .sysCPU:
            return perfFormatPercent(value)
        case .children:
            return String(format: "%.0f", value)
        case .appMem, .gpuMem, .swap:
            return perfFormatMB(value)
        }
    }

    /// Readout chips show the number without the unit of a percent metric.
    var unit: String {
        switch self {
        case .appCPU, .gpuUtil, .sysMem, .sysCPU: return "%"
        default: return ""
        }
    }

    /// Bar fill in 0…1; nil when the metric has no reading in this sample.
    func fraction(in value: Double?) -> Double? {
        guard let value, scaleMax > 0 else { return nil }
        return min(1, max(0, value / scaleMax))
    }

    /// High-load tint for the chips and bars (mirrors the prototype's >80%).
    func isHot(_ value: Double?) -> Bool {
        guard let fraction = fraction(in: value) else { return false }
        return fraction > 0.8
    }
}

enum PerfAlertRule: String, Codable, CaseIterable, Sendable {
    case memoryHigh
    case memoryJump
    case appCPUHigh
    case gpuHigh
    case systemMemoryHigh
    case mainThreadHang
    case slowSpan
}

enum PerfSeverity: String, Codable, Sendable {
    case warning
    case critical
}

/// A recorded bottleneck. Stored as a JSON line in the perf log next to the
/// sample that tripped it, together with its attribution.
struct PerfAlert: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let time: Date
    let rule: PerfAlertRule
    let severity: PerfSeverity
    /// Measured value in the rule's canonical unit (MB, percent, or ms).
    let value: Double
    /// Threshold that fired, same unit as `value`.
    let threshold: Double
    /// Operation name for `slowSpan` alerts.
    let spanName: String?
    let attribution: PerfAttribution

    init(
        id: UUID = UUID(),
        time: Date = Date(),
        rule: PerfAlertRule,
        severity: PerfSeverity,
        value: Double,
        threshold: Double,
        spanName: String? = nil,
        attribution: PerfAttribution = .empty
    ) {
        self.id = id
        self.time = time
        self.rule = rule
        self.severity = severity
        self.value = value
        self.threshold = threshold
        self.spanName = spanName
        self.attribution = attribution
    }
}
