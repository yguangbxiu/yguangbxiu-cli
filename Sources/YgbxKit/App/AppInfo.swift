import Foundation

/// Single source of truth for product metadata — surfaced by the About panel,
/// Help menu, and window title. Bump `displayVersion` on every release so the
/// About panel matches the latest CHANGELOG `vX.Y` tag.
///
/// Fork note: this tree is `yguangbxiu-cli`, a downstream fork of kooky. The
/// product name and the upstream author stay as they are — they are the
/// attribution the MIT license asks for — while the three URLs below point at
/// the fork. That matters beyond bookkeeping: the update checker reads
/// `releasesAPIURL`, so leaving it on the upstream repo would offer the user
/// a download that overwrites this build with stock kooky.
enum YgbxApp {
    /// The fork's product name. Shows up in the app menu, window title, About
    /// panel and Dock — everywhere a user names this build.
    static let name = "yguangbxiu-cli"
    static let displayVersion = "0.52.1"
    static let tagline = "A minimal modern terminal for AI coding"
    static let author = "Corey Chiu"
    static let authorURL = URL(string: "https://coreychiu.com?utm_source=ygbx")!
    static let copyrightYear = "2026"

    static let repositoryURL = URL(string: "https://github.com/yguangbxiu/yguangbxiu-cli")!
    static let issuesURL = URL(string: "https://github.com/yguangbxiu/yguangbxiu-cli/issues")!
    /// Mirrors `repositoryURL`; update both if the repo is ever renamed.
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/yguangbxiu/yguangbxiu-cli/releases/latest")!
}
