import Foundation

/// One shared scheduler for every live session's foreground-activity probe.
///
/// The old design spawned one `Task.sleep(1.5s)` loop per session: with a
/// dozen tabs that was ~10 main-actor wakeups/second forever, even when all
/// tabs sat at an idle prompt. A single repeating timer now walks weak session
/// entries, probes only those whose due time arrived, and lets each session
/// stretch its own interval after it has been quiet for a while. PTY output
/// pulls a backed-off probe forward again, so typing still feels instant.
@MainActor
final class ForegroundActivityMonitor {
    static let shared = ForegroundActivityMonitor()

    static let tickInterval: TimeInterval = 0.5
    static let fastInterval: TimeInterval = 1.5
    static let idleInterval: TimeInterval = 6.0

    private struct Entry {
        weak var session: Session?
    }

    private var entries: [Entry] = []
    private var timer: Timer?
    private let target = ForegroundActivityTimerTarget()

    func register(_ session: Session) {
        guard !entries.contains(where: { $0.session === session }) else { return }
        entries.append(Entry(session: session))
        session.nextForegroundProbeAt = Date().addingTimeInterval(Self.fastInterval)
        if timer == nil {
            let t = Timer(
                timeInterval: Self.tickInterval,
                target: target,
                selector: #selector(ForegroundActivityTimerTarget.fire(_:)),
                userInfo: nil,
                repeats: true
            )
            t.tolerance = 0.05
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// Pulls a backed-off session's next probe forward (called on PTY output).
    func wake(_ session: Session, now: Date = Date()) {
        let target = now.addingTimeInterval(0.15)
        if let due = session.nextForegroundProbeAt, due > target {
            session.nextForegroundProbeAt = target
        }
    }

    func tick(now: Date = Date()) {
        var alive: [Entry] = []
        alive.reserveCapacity(entries.count)
        for entry in entries {
            guard let session = entry.session else { continue }
            alive.append(entry)
            if let due = session.nextForegroundProbeAt, due <= now {
                let interval = session.probeForegroundActivity(now: now)
                session.nextForegroundProbeAt = now.addingTimeInterval(interval)
            }
        }
        entries = alive
        if entries.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }
}

private final class ForegroundActivityTimerTarget: NSObject {
    @objc func fire(_ timer: Timer) {
        MainActor.assumeIsolated {
            ForegroundActivityMonitor.shared.tick()
        }
    }
}
