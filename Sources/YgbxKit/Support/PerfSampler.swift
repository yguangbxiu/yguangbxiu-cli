import Darwin
import Foundation
import IOKit

/// Kernel counters for the host app process.
struct PerfAppMetrics: Equatable, Sendable {
    let footprintMB: Double
    let peakFootprintMB: Double
    let residentMB: Double
    let cpuPercent: Double
}

/// Machine-wide counters. Swap and GPU are optional because older hardware or
/// restricted environments may not expose them.
struct PerfSystemMetrics: Equatable, Sendable {
    let cpuPercent: Double
    let memoryUsedMB: Double
    let memoryTotalMB: Double
    let swapUsedMB: Double?
}

/// One off-main sampling pass. Owned and driven by `PerfSamplingWorker` on a
/// single serial queue — no locking inside; the only shared state it touches
/// is the thread-safe `PerfSpanRecorder`.
final class PerfSampler: @unchecked Sendable {
    private struct CPUState {
        let cpuNs: UInt64
        let atNs: UInt64
    }

    static let maxSpans = 6
    static let maxChildProcesses = 6

    private var previousAppCPU: CPUState?
    private var previousSystemTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    private var previousChildCPU: [pid_t: CPUState] = [:]
    private let spanRecorder: PerfSpanRecorder

    init(spanRecorder: PerfSpanRecorder = .shared) {
        self.spanRecorder = spanRecorder
    }

    func sample(context: PerfWorkloadContext, now: Date = Date()) -> PerfSample {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let app = readAppMetrics(nowNs: nowNs)
        let system = readSystemMetrics()
        let gpu = Self.readGPU()
        let children = readChildProcesses(nowNs: nowNs, sessions: context.sessions)
        let sortedSpans = spanRecorder.drain()
            .sorted { lhs, rhs in
                if lhs.totalMs != rhs.totalMs { return lhs.totalMs > rhs.totalMs }
                return lhs.name < rhs.name
            }
        // Keep the busiest named operations for the dashboard, but never drop
        // a slow single call from the alert path just because its total ranked
        // below six busier names.
        let slowThreshold = PerfThresholds().slowSpanMs
        var spans = Array(sortedSpans.prefix(Self.maxSpans))
        let keptNames = Set(spans.map(\.name))
        for span in sortedSpans where span.maxMs >= slowThreshold && !keptNames.contains(span.name) {
            spans.append(span)
        }
        return PerfSample(
            time: now,
            appMemMB: app.footprintMB,
            appPeakMB: app.peakFootprintMB,
            appCPU: app.cpuPercent,
            gpuUtil: gpu.utilization.map(perfRound1),
            gpuMemMB: gpu.memoryMB.map(perfRound1),
            systemCPU: system.cpuPercent,
            systemMemUsedMB: system.memoryUsedMB,
            systemMemTotalMB: system.memoryTotalMB,
            swapUsedMB: system.swapUsedMB,
            childCount: children.total,
            windows: context.windows,
            folders: context.folders,
            tasks: context.tasks,
            runningTasks: context.runningTasks,
            liveTerminals: context.liveTerminals,
            spans: spans,
            processes: children.top
        )
    }

    // MARK: - App process

    private func readAppMetrics(nowNs: UInt64) -> PerfAppMetrics {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &vmInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprintMB = kr == KERN_SUCCESS ? Double(vmInfo.phys_footprint) / 1_048_576 : 0

        var residentMB = 0.0
        var peakMB = footprintMB
        var cpuPercent = 0.0
        if let usage = SessionProcessScanner.rusage(of: getpid()) {
            residentMB = Double(usage.residentBytes) / 1_048_576
            peakMB = max(footprintMB, Double(usage.peakFootprintBytes) / 1_048_576)
            if let previous = previousAppCPU, nowNs > previous.atNs, usage.cpuNs >= previous.cpuNs {
                cpuPercent = Double(usage.cpuNs - previous.cpuNs)
                    / Double(nowNs - previous.atNs) * 100
            }
            previousAppCPU = CPUState(cpuNs: usage.cpuNs, atNs: nowNs)
        }
        return PerfAppMetrics(
            footprintMB: perfRound1(footprintMB),
            peakFootprintMB: perfRound1(peakMB),
            residentMB: perfRound1(residentMB),
            cpuPercent: perfRound1(cpuPercent)
        )
    }

    // MARK: - System

    private func readSystemMetrics() -> PerfSystemMetrics {
        var load = host_cpu_load_info()
        var loadCount = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let loadKR = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(loadCount)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &loadCount)
            }
        }
        var cpuPercent = 0.0
        if loadKR == KERN_SUCCESS {
            let ticks = (
                user: UInt64(load.cpu_ticks.0),
                system: UInt64(load.cpu_ticks.1),
                idle: UInt64(load.cpu_ticks.2),
                nice: UInt64(load.cpu_ticks.3)
            )
            if let previous = previousSystemTicks {
                let dUser = ticks.user &- previous.user
                let dSystem = ticks.system &- previous.system
                let dIdle = ticks.idle &- previous.idle
                let dNice = ticks.nice &- previous.nice
                let total = dUser &+ dSystem &+ dIdle &+ dNice
                if total > 0 {
                    cpuPercent = Double(dUser &+ dSystem &+ dNice) / Double(total) * 100
                }
            }
            previousSystemTicks = ticks
        }

        let totalMB = Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576
        var vm = vm_statistics64_data_t()
        var vmCount = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let vmKR = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }
        var usedMB = 0.0
        if vmKR == KERN_SUCCESS {
            var pageSize: vm_size_t = 0
            let pageKR = host_page_size(mach_host_self(), &pageSize)
            let pageBytes = pageKR == KERN_SUCCESS ? UInt64(pageSize) : 16_384
            let pages = UInt64(vm.active_count) &+ UInt64(vm.wire_count) &+ UInt64(vm.compressor_page_count)
            usedMB = Double(pages) * Double(pageBytes) / 1_048_576
        }
        usedMB = min(usedMB, totalMB)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsed: Double? = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
            ? perfRound1(Double(swap.xsu_used) / 1_048_576)
            : nil

        return PerfSystemMetrics(
            cpuPercent: perfRound1(cpuPercent),
            memoryUsedMB: perfRound1(usedMB),
            memoryTotalMB: perfRound1(totalMB),
            swapUsedMB: swapUsed
        )
    }

    // MARK: - GPU

    private static func readGPU() -> (utilization: Double?, memoryMB: Double?) {
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOAccelerator"),
            &iterator
        )
        guard kr == KERN_SUCCESS else { return (nil, nil) }
        defer { IOObjectRelease(iterator) }

        var bestUtil: Double?
        var bestMemoryMB: Double?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            let current = service
            if let stats = IORegistryEntryCreateCFProperty(
                current,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] {
                if let number = stats["Device Utilization %"] as? NSNumber {
                    let value = number.doubleValue
                    bestUtil = max(bestUtil ?? value, value)
                }
                let memoryKeys = ["In use system memory", "In use system memory (driver)", "Alloc system memory"]
                for key in memoryKeys {
                    if let number = stats[key] as? NSNumber {
                        let value = number.doubleValue / 1_048_576
                        bestMemoryMB = max(bestMemoryMB ?? value, value)
                        break
                    }
                }
            }
            IOObjectRelease(current)
            service = IOIteratorNext(iterator)
        }
        return (bestUtil, bestMemoryMB)
    }

    // MARK: - Child processes

    private func readChildProcesses(
        nowNs: UInt64,
        sessions: [PerfSessionRef]
    ) -> (top: [PerfChildProcess], total: Int) {
        var sessionByTTY: [dev_t: PerfSessionRef] = [:]
        for ref in sessions {
            if let tty = SessionProcessScanner.controllingTerminal(of: ref.foregroundPid),
               sessionByTTY[tty] == nil {
                sessionByTTY[tty] = ref
            }
        }

        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return ([], 0) }
        let capacity = size / MemoryLayout<kinfo_proc>.stride + 16
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return ([], 0) }
        let count = min(size / MemoryLayout<kinfo_proc>.stride, procs.count)

        struct Entry {
            let ppid: pid_t
            let tty: dev_t
            let index: Int
        }
        var entriesByPid: [pid_t: Entry] = [:]
        entriesByPid.reserveCapacity(count)
        var childrenByParent: [pid_t: [pid_t]] = [:]
        for index in 0..<count {
            let entry = procs[index]
            let pid = entry.kp_proc.p_pid
            guard pid > 0 else { continue }
            entriesByPid[pid] = Entry(
                ppid: entry.kp_eproc.e_ppid,
                tty: entry.kp_eproc.e_tdev,
                index: index
            )
            childrenByParent[entry.kp_eproc.e_ppid, default: []].append(pid)
        }

        let rootPid = getpid()
        var descendants: [pid_t] = []
        var stack = childrenByParent[rootPid] ?? []
        while let pid = stack.popLast() {
            descendants.append(pid)
            if let children = childrenByParent[pid] {
                stack.append(contentsOf: children)
            }
        }

        var nextPrevious: [pid_t: CPUState] = [:]
        nextPrevious.reserveCapacity(descendants.count)
        var results: [PerfChildProcess] = []
        results.reserveCapacity(descendants.count)
        for pid in descendants {
            guard let entry = entriesByPid[pid],
                  let usage = SessionProcessScanner.rusage(of: pid)
            else { continue }
            var cpuPercent = 0.0
            if let previous = previousChildCPU[pid],
               nowNs > previous.atNs,
               usage.cpuNs >= previous.cpuNs {
                cpuPercent = Double(usage.cpuNs - previous.cpuNs)
                    / Double(nowNs - previous.atNs) * 100
            }
            nextPrevious[pid] = CPUState(cpuNs: usage.cpuNs, atNs: nowNs)
            let session = entry.tty == -1 ? nil : sessionByTTY[entry.tty]
            let memoryBytes = usage.footprintBytes > 0 ? usage.footprintBytes : usage.residentBytes
            let processName = Self.processName(procs[entry.index])
            results.append(PerfChildProcess(
                pid: pid,
                name: processName.isEmpty ? "pid \(pid)" : processName,
                cpuPercent: perfRound1(cpuPercent),
                residentMB: perfRound1(Double(memoryBytes) / 1_048_576),
                session: session?.title,
                agentId: session?.agentId
            ))
        }
        previousChildCPU = nextPrevious

        results.sort { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
            if lhs.residentMB != rhs.residentMB { return lhs.residentMB > rhs.residentMB }
            return lhs.pid < rhs.pid
        }
        return (Array(results.prefix(Self.maxChildProcesses)), results.count)
    }

    // MARK: - Kernel helpers

    private static func processName(_ entry: kinfo_proc) -> String {
        withUnsafePointer(to: entry.kp_proc.p_comm) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                String(cString: $0)
            }
        }
    }
}

private func perfRound1(_ value: Double) -> Double {
    guard value.isFinite else { return 0 }
    return (value * 10).rounded() / 10
}
