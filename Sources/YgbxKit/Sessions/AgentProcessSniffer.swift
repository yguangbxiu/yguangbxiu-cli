import Darwin
import Foundation

/// Identifies an agent from the process actually holding the terminal, instead
/// of from the name the user typed.
///
/// The wrapper scheme (`bin/<name>` in front of PATH) only covers names ygbx
/// knows about. A shell alias, a symlink, a second entry point shipped by the
/// agent itself (`dst` next to `dsh-tui`), or a plain absolute path all bypass
/// it, and the tab then stays an anonymous "Terminal N" forever. The process
/// is the one thing that cannot be aliased away: whatever the user typed, the
/// PTY's foreground job is the real binary.
enum AgentProcessSniffer {
    /// Extensions that mean "this argv entry is the script an interpreter is
    /// running". Anything else (`.log`, `.txt`, `.md`) must not be stemmed:
    /// `vim dsh-tui.log` is not a dsh-tui session.
    private static let scriptExtensions: Set<String> = [
        "js", "mjs", "cjs", "ts", "py", "rb", "sh", "bash", "zsh",
    ]

    /// Binaries that only launch something else. A custom agent is often
    /// written as `node …` / `npx …` / `python …`, and matching those names
    /// would identify EVERY process of that interpreter as that one agent —
    /// then promote and persist the guess. Skipping them means an
    /// interpreter-launched custom agent is not sniffed at all, which is the
    /// safe direction: no identity beats a wrong one.
    private static let genericLaunchers: Set<String> = [
        "node", "npx", "bun", "deno", "python", "python3", "ruby", "env",
        "sh", "bash", "zsh", "fish",
    ]

    /// The template whose slug names the foreground process, if any.
    @MainActor
    static func identify(pid: pid_t?, templates: [AgentTemplate]) -> AgentTemplate? {
        guard let pid, pid > 0 else { return nil }
        let args = arguments(of: pid)
        guard !args.isEmpty else { return nil }
        // Longest slug first: `claude-code` must win over a hypothetical
        // `claude`, and `dsh-tui` over `dsh`.
        for template in templates.sorted(by: { $0.id.count > $1.id.count }) {
            for slug in slugs(for: template) where matches(args, slug: slug) {
                return template
            }
        }
        return nil
    }

    /// The names a template can be recognised by: always its own id, plus the
    /// binary a custom agent's command starts with (its id is user-chosen —
    /// `custom-1` — while the binary is what actually shows up in argv).
    /// A generic launcher contributes nothing: see `genericLaunchers`.
    @MainActor
    static func slugs(for template: AgentTemplate) -> [String] {
        var out = [template.id]
        if let command = template.initialCommand,
           let binary = command.split(whereSeparator: \.isWhitespace).first.map(String.init),
           !genericLaunchers.contains((binary as NSString).lastPathComponent),
           binary != template.id {
            out.append(binary)
        }
        return out
    }

    /// Pure matcher, unit-tested. `argv[0]` is the executable; `argv[1]` is the
    /// script for interpreter launches (`node …/dsh-tui.js`). Path segments
    /// cover the `…/claude-code/cli.js` shape.
    static func matches(_ arguments: [String], slug: String) -> Bool {
        guard !slug.isEmpty, !arguments.isEmpty else { return false }

        for index in 0..<min(2, arguments.count) {
            let entry = arguments[index]
            let base = (entry as NSString).lastPathComponent
            let ext = (base as NSString).pathExtension.lowercased()
            let stem = (base as NSString).deletingPathExtension
            // argv[0] has no extension in practice; argv[1] only counts when it
            // is a script the interpreter was handed.
            if stem == slug, index == 0 || scriptExtensions.contains(ext) {
                return true
            }
        }

        for entry in arguments.prefix(3) {
            let segments = entry.split(separator: "/").map(String.init)
            guard let last = segments.last else { continue }
            let endsInScript = scriptExtensions.contains(
                (last as NSString).pathExtension.lowercased()
            )
            for (position, name) in segments.enumerated() {
                let ext = (name as NSString).pathExtension.lowercased()
                let stem = (name as NSString).deletingPathExtension
                guard stem == slug, ext.isEmpty || scriptExtensions.contains(ext) else { continue }
                // A directory only names the agent when the entry runs a
                // script out of it (`…/claude-code/cli.js`). Without that tail
                // `vim ~/claude-code/README.md` would turn the tab into a
                // Claude Code task — and the promotion is persisted, so the
                // next launch would try to resume a conversation that is not
                // an agent's at all.
                if position < segments.count - 1, !endsInScript { continue }
                return true
            }
        }
        return false
    }

    /// The process's argv via `KERN_PROCARGS2`. Layout: `argc` (Int32), the
    /// exec path (NUL-terminated), NUL padding, then `argc` NUL-terminated
    /// arguments, then the environment.
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return [] }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 0 else { return [] }
        let bytes = Array(buffer.prefix(size))

        let argc = bytes.withUnsafeBytes { raw -> Int32 in
            raw.loadUnaligned(fromByteOffset: 0, as: Int32.self)
        }
        guard argc > 0, argc < 4096 else { return [] }

        var index = MemoryLayout<Int32>.size
        // Exec path, then the run of NULs that pads it out to a word boundary.
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        while index < bytes.count, bytes[index] == 0 { index += 1 }

        var result: [String] = []
        for _ in 0..<Int(argc) {
            guard index < bytes.count else { break }
            var end = index
            while end < bytes.count, bytes[end] != 0 { end += 1 }
            if let value = String(bytes: bytes[index..<end], encoding: .utf8) {
                result.append(value)
            }
            index = end + 1
        }
        return result
    }
}
