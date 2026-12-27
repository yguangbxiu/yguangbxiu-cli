import Foundation
import os

/// Opt-in signpost tracing for cold-start and first-reveal work.
///
/// Emits `OSSignposter` intervals into the unified log under subsystem
/// `com.yguangbxiu.cli`, category `startup`. They render as named bars in
/// Xcode Instruments' Points of Interest track, aligned with CPU samples and
/// hang diagnostics, and show up as text via:
///
///     log stream --predicate 'subsystem == "com.yguangbxiu.cli"'
///
/// **Off by default.** Nothing is emitted unless the process was launched
/// with `YGBX_PERF=1` in its environment, or the `YGBXPerfTrace` user default
/// is true (`defaults write com.yguangbxiu.cli YGBXPerfTrace -bool YES`
/// before launch — handy when starting the app from Finder). With tracing off
/// `signposter` is nil, so every call site is one optional check and no
/// signposter is ever constructed.
///
/// The `os` overlay only accepts a string *literal* as the interval name, so
/// call sites talk to the `signposter` directly instead of a forwarding
/// wrapper:
///
///     let trace = PerfTrace.signposter?.beginInterval("decode")
///     …
///     if let trace { PerfTrace.signposter?.endInterval("decode", trace, "windows=\(n)") }
///
/// Messages are counts or static text only — never folder paths, session ids
/// or command text, which would otherwise land in the system log.
enum PerfTrace {
    static let subsystem = "com.yguangbxiu.cli"
    static let category = "startup"
    static let environmentKey = "YGBX_PERF"
    static let defaultsKey = "YGBXPerfTrace"

    /// Resolved once, lazily. Either switch turns tracing on.
    static let enabled: Bool = {
        let raw = (ProcessInfo.processInfo.environment[environmentKey] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if raw == "1" || raw == "true" || raw == "yes" { return true }
        return UserDefaults.standard.bool(forKey: defaultsKey)
    }()

    /// nil when tracing is off; the single gate every hook checks.
    static let signposter: OSSignposter? = enabled
        ? OSSignposter(subsystem: subsystem, category: category)
        : nil
}
