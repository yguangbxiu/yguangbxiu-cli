import Foundation

/// Pure logic behind the "Add Project" sheet: folder-name validation,
/// repository URL parsing, `git clone` argument construction and the
/// streaming clone runner. Kept separate from SwiftUI so every rule can be
/// unit-tested without a window or a terminal.
enum AddProjectModel {

    // MARK: - Name validation

    enum NameIssue: Equatable, Sendable {
        case empty
        case dot
        case separatorOrControl
        case padded
        case alreadyExists
    }

    struct NameCheck: Equatable, Sendable {
        var name: String
        var destination: URL
        var issue: NameIssue?

        var isValid: Bool { issue == nil }
        var exists: Bool { issue == .alreadyExists }
    }

    /// Checks a folder name against the same rules the UI shows inline.
    /// Disk existence is checked through an injectable `FileManager` so tests
    /// can drive both the collision and the happy path on a real temp dir.
    static func checkName(
        _ raw: String,
        in parent: URL,
        fileManager: FileManager = .default
    ) -> NameCheck {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = parent
            .appendingPathComponent(trimmed.isEmpty ? "" : trimmed, isDirectory: true)
            .standardizedFileURL
        let issue: NameIssue?
        if trimmed.isEmpty {
            issue = .empty
        } else if trimmed == "." || trimmed == ".." {
            issue = .dot
        } else if trimmed.unicodeScalars.contains(where: {
            $0.value < 0x20 || $0.value == 0x7f || $0 == "/" || $0 == "\\"
        }) {
            issue = .separatorOrControl
        } else if trimmed != raw {
            issue = .padded
        } else if fileManager.fileExists(atPath: destination.path) {
            issue = .alreadyExists
        } else {
            issue = nil
        }
        return NameCheck(name: trimmed, destination: destination, issue: issue)
    }

    struct CreateFolderError: Error, CustomStringConvertible, Equatable, Sendable {
        var message: String
        var description: String { message }
    }

    /// Creates the folder at `destination` without overwriting anything.
    /// Returns the created URL on success, or a failure reason for the sheet.
    static func createFolder(
        _ check: NameCheck,
        fileManager: FileManager = .default
    ) -> Result<URL, CreateFolderError> {
        guard check.isValid else {
            return .failure(CreateFolderError(message: "invalid folder name: \(check.name)"))
        }
        do {
            try fileManager.createDirectory(
                at: check.destination,
                withIntermediateDirectories: false,
                attributes: nil
            )
            return .success(check.destination)
        } catch {
            return .failure(CreateFolderError(message: error.localizedDescription))
        }
    }

    // MARK: - Repository URL parsing

    /// Accepts HTTPS / HTTP / SSH / file URLs and scp-style `git@host:path`.
    /// Deliberately permissive about host names so self-hosted git servers work.
    static func isValidRepositoryURL(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              !text.unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7f }) else {
            return false
        }
        if text.hasPrefix("file://") {
            guard let url = URL(string: text), !url.path.isEmpty else { return false }
            return true
        }
        if text.hasPrefix("https://") || text.hasPrefix("http://") || text.hasPrefix("ssh://") {
            guard let url = URL(string: text), let host = url.host, !host.isEmpty else {
                return false
            }
            return true
        }
        let scpLike = #"^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+:.+$"#
        return text.range(of: scpLike, options: .regularExpression) != nil
    }

    /// Derives a safe default local directory name from a repository URL.
    /// `git@github.com:org/repo.git` and `https://host/org/repo.git/` both
    /// become `repo`; characters unsafe for a directory name become `-`.
    static func suggestedDirectoryName(from raw: String) -> String? {
        guard isValidRepositoryURL(raw) else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix("/") { cleaned.removeLast() }
        if cleaned.lowercased().hasSuffix(".git") {
            cleaned = String(cleaned.dropLast(4))
        }
        let last = cleaned.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        var slug = ""
        for scalar in last.unicodeScalars {
            let allowed = CharacterSet.letters.union(.decimalDigits)
                .union(CharacterSet(charactersIn: "._-"))
            slug.unicodeScalars.append(allowed.contains(scalar) ? scalar : "-")
        }
        let trimmed = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Clone request

    struct CloneRequest: Equatable, Sendable {
        var url: String
        var parent: URL
        var directoryName: String
        var branch: String = ""
        var shallow: Bool = false
        var recurseSubmodules: Bool = false

        var destination: URL {
            parent.appendingPathComponent(directoryName, isDirectory: true).standardizedFileURL
        }

        /// Passed straight to `Process.arguments` after the executable — no
        /// shell interpolation, so URLs with spaces or metacharacters are safe.
        var arguments: [String] {
            var args = ["clone"]
            let branchName = branch.trimmingCharacters(in: .whitespacesAndNewlines)
            if !branchName.isEmpty { args += ["--branch", branchName] }
            if shallow { args += ["--depth", "1"] }
            if recurseSubmodules { args.append("--recurse-submodules") }
            args += [url.trimmingCharacters(in: .whitespacesAndNewlines), destination.path]
            return args
        }

        /// Quoted command for the "fill into terminal (do not run)" fallback.
        var shellCommand: String {
            (["git"] + arguments).map(Self.shellQuote).joined(separator: " ")
        }

        static func shellQuote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }

    // MARK: - Progress parsing

    enum CloneStage: String, Equatable, Sendable {
        case connecting
        case receiving
        case resolving
        case checkingOut
        case finishing

        var order: Int {
            switch self {
            case .connecting: return 0
            case .receiving: return 1
            case .resolving: return 2
            case .checkingOut: return 3
            case .finishing: return 4
            }
        }

        static func detect(from line: String) -> CloneStage? {
            if line.contains("Cloning into") { return .connecting }
            if line.contains("Receiving objects") { return .receiving }
            if line.contains("Resolving deltas") { return .resolving }
            if line.contains("Checking out files") { return .checkingOut }
            return nil
        }
    }

    struct Progress: Equatable, Sendable {
        var stage: CloneStage = .connecting
        /// 0...1
        var fraction: Double = 0
        var lines: [String] = []
    }

    /// Maps git's textual progress to a monotonic 0...1 fraction. Git writes
    /// percentages inside `\r`-delimited updates, so we keep the highest seen
    /// value instead of letting a later stage's `100%` jump backwards.
    static func progress(byMerging current: Progress, with output: String) -> Progress {
        var next = current
        let chunks = output.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        for chunk in chunks {
            let line = chunk.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if next.lines.count < 40 { next.lines.append(line) }
            if let stage = CloneStage.detect(from: line), stage.order > next.stage.order {
                next.stage = stage
            }
            let percent = percentage(in: line)
            if let percent {
                let base: Double
                let span: Double
                switch next.stage {
                case .connecting: base = 0.02; span = 0.03
                case .receiving: base = 0.05; span = 0.65
                case .resolving: base = 0.70; span = 0.18
                case .checkingOut: base = 0.88; span = 0.10
                case .finishing: base = 0.98; span = 0.02
                }
                let candidate = base + span * percent
                if candidate > next.fraction { next.fraction = min(candidate, 0.99) }
            }
        }
        return next
    }

    private static func percentage(in line: String) -> Double? {
        guard let range = line.range(of: #"(\d{1,3})%"#, options: .regularExpression) else {
            return nil
        }
        let token = line[range].dropLast()
        guard let value = Double(token) else { return nil }
        return min(max(value / 100, 0), 1)
    }
}

/// Runs `git clone` as a child process with streaming output and cancellation.
/// Never collects credentials: `GIT_TERMINAL_PROMPT=0` makes git fail fast
/// instead of hanging on an interactive password prompt, and the inherited
/// environment keeps the user's SSH agent / credential helper working.
@MainActor
final class GitCloneRunner {
    enum Outcome: Equatable, Sendable {
        case success(URL)
        case failure(String)
        case cancelled
    }

    private let request: AddProjectModel.CloneRequest
    private let createdDirectory: Bool
    private let onProgress: (AddProjectModel.Progress) -> Void
    private let onFinish: (Outcome) -> Void
    private var process: Process?
    private var progress = AddProjectModel.Progress()
    private var cancelled = false
    /// Keeps the runner alive until git actually terminates, even if the
    /// sheet is dismissed mid-clone — cancellation must finish its cleanup.
    private var retainedSelf: GitCloneRunner?

    init(
        request: AddProjectModel.CloneRequest,
        createdDirectory: Bool,
        onProgress: @escaping (AddProjectModel.Progress) -> Void,
        onFinish: @escaping (Outcome) -> Void
    ) {
        self.request = request
        self.createdDirectory = createdDirectory
        self.onProgress = onProgress
        self.onFinish = onFinish
        retainedSelf = self
    }

    func start() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = ["git"] + request.arguments
        task.currentDirectoryURL = request.parent
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        if (env["PATH"] ?? "").isEmpty {
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        }
        task.environment = env

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        let handle = pipe.fileHandleForReading
        // These handlers run on libdispatch / pthread callbacks outside Swift
        // concurrency. Hop to the main queue directly instead of creating an
        // unstructured `Task {}` from a non-Swift thread (which inherits an
        // invalid task-local stack and crashes in swift_task_localValuePopImpl).
        handle.readabilityHandler = { reader in
            let data = reader.availableData
            guard !data.isEmpty else {
                // EOF: the pipe will never deliver more bytes. Detach here so
                // the callback does not spin on empty reads until the
                // termination handler cleans up.
                reader.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.ingest(text) }
            }
        }
        task.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.complete(status: status) }
            }
        }
        process = task
        do {
            try task.run()
        } catch {
            handle.readabilityHandler = nil
            process = nil
            cleanup()
            retainedSelf = nil
            onFinish(.failure("failed to launch git: \(error.localizedDescription)"))
        }
    }

    func cancel() {
        guard let task = process, task.isRunning else { return }
        cancelled = true
        task.terminate()
        let pid = task.processIdentifier
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            // Only escalate if terminationHandler has not fired — sending
            // SIGKILL to a reused pid would be dangerous.
            guard let self, self.process === task else { return }
            kill(pid, SIGKILL)
        }
    }

    private func ingest(_ text: String) {
        progress = AddProjectModel.progress(byMerging: progress, with: text)
        onProgress(progress)
    }

    private func complete(status: Int32) {
        retainedSelf = nil
        // NSTask forbids changing standardOutput/standardError after launch;
        // only detach the readability handler and drop our own reference.
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        if cancelled {
            cleanup()
            onFinish(.cancelled)
        } else if status == 0 {
            onFinish(.success(request.destination))
        } else {
            let stderr = progress.lines.last { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") }
                ?? progress.lines.last
                ?? "git exited with status \(status)"
            cleanup()
            onFinish(.failure(stderr))
        }
    }

    /// Only ever removes a directory that did NOT exist before the clone
    /// started, so cancelling or failing never touches user data.
    private func cleanup() {
        guard createdDirectory else { return }
        try? FileManager.default.removeItem(at: request.destination)
    }
}
