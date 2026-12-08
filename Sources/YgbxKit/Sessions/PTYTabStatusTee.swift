import Foundation

/// Bridges libghostty's PTY tee callback (IO read thread) to a main-thread
/// `onTabStatus` closure. Owns the incremental OSC decoder, which is touched
/// ONLY by the IO thread — hence `@unchecked Sendable` is honest here rather
/// than a hand-wave: every mutable field is confined to the tee callbacks.
///
/// Installed per surface via `ghostty_surface_config.pty_tee_cb` at creation
/// time (not the post-create setter) so startup bytes can't be missed in the
/// race between `ghostty_surface_new` and registration. Lifetime is bounded by
/// the surface: libghostty invokes the callback only while the surface's read
/// thread is alive, and we clear the callback in `releaseSurface` before the
/// surface is freed.
final class PTYTabStatusTee: @unchecked Sendable {
    private var decoder = TabStatusMarker.Decoder()
    /// OSC 7501 Program Status — the public protocol dsh-tui emits by default
    /// (and Gradle / Tuist / opentui too). Decoded in parallel with 21337 from
    /// the same byte slices; one tee, two independent state machines.
    private var programStatusDecoder = ProgramStatusMarker.Decoder()

    /// Set once on the main thread before the surface starts its IO thread,
    /// then only read from the IO thread — effectively immutable, so no race.
    /// The closure owns the main-thread hop (captures a weak view).
    var deliver: ((TabStatusMarker.Update) -> Void)?

    /// OSC 7501 counterpart of `deliver`. Both are set together in
    /// `createSurfaceIfReady`; each hops to main on its own.
    var deliverProgramStatus: ((ProgramStatusMarker.Update) -> Void)?

    /// Observation-layer signal: the PTY just produced output. Fired on an
    /// *edge* (quiet → output) and throttled, so a chatty TUI can't flood main
    /// with one dispatch per read. Main uses it to light the row immediately;
    /// quiet fall-back stays with the existing CPU probe.
    var onOutputEdge: (() -> Void)?

    /// IO-thread-only bookkeeping for the activity edge. A PTY read slice is
    /// one "burst"; consecutive slices within this window count as the same
    /// burst, so we dispatch at most once per burst instead of once per slice.
    private var lastOutputTicks: UInt64 = 0
    private static let burstWindowNanos: UInt64 = 400_000_000  // 0.4s

    /// Called from the IO thread for every byte slice the PTY read produces.
    /// Decoding is cheap (a few branches per byte) and allocation-free until
    /// a complete match, so it sits comfortably on the read path.
    func ingest(_ bytes: UnsafeRawBufferPointer) {
        if bytes.count > 0 {
            let now = DispatchTime.now().uptimeNanoseconds
            if now &- lastOutputTicks >= Self.burstWindowNanos {
                lastOutputTicks = now
                onOutputEdge?()
            }
        }
        let updates = decoder.feed(bytes)
        if !updates.isEmpty {
            for update in updates { deliver?(update) }
        }
        let programUpdates = programStatusDecoder.feed(bytes)
        if !programUpdates.isEmpty {
            for update in programUpdates { deliverProgramStatus?(update) }
        }
    }
}
