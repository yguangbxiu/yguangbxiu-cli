import Foundation
import os

/// An in-flight operation timing. Nothing is allocated when the recorder is
/// disabled (`begin` returns nil) so instrumentation points on hot paths stay
/// one optional check.
struct PerfSpanToken: Sendable {
    let name: String
    let startedAtNs: UInt64
}

/// In-memory, per-window aggregation of named spans ("功能 / 节点" attribution).
///
/// Every `begin`/`end` pair is collapsed into count / total / max per name.
/// `PerfSampler` drains the window on each tick, so the dashboard and the log
/// answer "which operation consumed time during this sample". Nothing here
/// touches the signpost subsystem — that stays opt-in via `PerfTrace`.
final class PerfSpanRecorder: @unchecked Sendable {
    static let shared = PerfSpanRecorder()

    private struct Stat {
        var count = 0
        var totalNs: UInt64 = 0
        var maxNs: UInt64 = 0
    }

    private struct State {
        var enabled = false
        var stats: [String: Stat] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func setEnabled(_ enabled: Bool) {
        state.withLock { state in
            state.enabled = enabled
            if !enabled { state.stats.removeAll() }
        }
    }

    var isEnabled: Bool {
        state.withLock { $0.enabled }
    }

    func begin(_ name: String) -> PerfSpanToken? {
        let enabled = state.withLock { $0.enabled }
        guard enabled else { return nil }
        return PerfSpanToken(name: name, startedAtNs: DispatchTime.now().uptimeNanoseconds)
    }

    func end(_ token: PerfSpanToken) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let elapsed = nowNs >= token.startedAtNs ? nowNs - token.startedAtNs : 0
        state.withLock { state in
            guard state.enabled else { return }
            var stat = state.stats[token.name] ?? Stat()
            stat.count += 1
            stat.totalNs &+= elapsed
            stat.maxNs = max(stat.maxNs, elapsed)
            state.stats[token.name] = stat
        }
    }

    /// Returns the totals for the window and clears it. Windows with no
    /// recorded spans return an empty array.
    func drain() -> [PerfSpanSummary] {
        let drained = state.withLock { state -> [String: Stat] in
            let copy = state.stats
            state.stats.removeAll(keepingCapacity: true)
            return copy
        }
        return drained.map { name, stat in
            PerfSpanSummary(
                name: name,
                count: stat.count,
                totalMs: (Double(stat.totalNs) / 1_000_000 * 10).rounded() / 10,
                maxMs: (Double(stat.maxNs) / 1_000_000 * 10).rounded() / 10
            )
        }
    }

    /// Test helper: disable and drop any accumulated stats.
    func resetForTesting() {
        state.withLock { state in
            state.enabled = false
            state.stats.removeAll()
        }
    }
}

/// Convenience wrapper used at instrumentation points:
///
///     let perf = PerfTracer.begin("save")
///     defer { PerfTracer.end(perf) }
enum PerfTracer {
    @inline(__always)
    static func begin(_ name: String) -> PerfSpanToken? {
        PerfSpanRecorder.shared.begin(name)
    }

    @inline(__always)
    static func end(_ token: PerfSpanToken?) {
        guard let token else { return }
        PerfSpanRecorder.shared.end(token)
    }
}
