import Foundation

/// Single source of truth for product metadata — surfaced by the About panel,
/// Help menu, and window title. Bump `displayVersion` on every release so the
/// About panel matches the latest CHANGELOG `vX.Y` tag.
enum YgbxApp {
    static let name = "ygbx"
    static let displayVersion = "0.52.1"
    static let tagline = "A minimal modern terminal for AI coding"
    static let author = "Corey Chiu"
    static let authorURL = URL(string: "https://coreychiu.com?utm_source=ygbx")!
    static let copyrightYear = "2026"

    static let repositoryURL = URL(string: "https://github.com/iAmCorey/ygbx")!
    static let issuesURL = URL(string: "https://github.com/iAmCorey/ygbx/issues")!
    /// Mirrors `repositoryURL`; update both if the repo is ever renamed.
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/iAmCorey/ygbx/releases/latest")!
}
