import Foundation

/// The single `git` subprocess runner shared by every caller in the app.
///
/// Semantics follow the stricter of the two previous implementations
/// (`WorktreeManager.runGit`): stdout **and** stderr are drained concurrently
/// with the exit wait, a timeout escalates terminate → SIGKILL until the
/// process is confirmed dead, and callers get a `Result` carrying stderr +
/// exit status. `GitStatusFetcher.runGit` keeps its `String?` convenience
/// API as a thin wrapper over this.
enum GitRunner {
    /// PATH for the spawned git: covers Apple's /usr/bin/git stub plus
    /// Homebrew's git on both Intel and Apple Silicon.
    static let path = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

    static func run(_ args: [String], timeout: TimeInterval = 1.0) -> Result<String, WorktreeManager.GitError> {
        let perfSpan = PerfTracer.begin("git")
        defer { PerfTracer.end(perfSpan) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = ["git"] + args
        task.environment = ["PATH": path]
        let stdout = Pipe()
        let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError = stderr
        let exited = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exited.signal() }
        do {
            try task.run()
        } catch {
            return .failure(WorktreeManager.GitError(
                stderr: "failed to launch git: \(error.localizedDescription)",
                exitCode: -1
            ))
        }
        // Drain both pipes CONCURRENTLY with the exit wait — reading only
        // after termination deadlocks once either stream passes the ~64KB
        // pipe buffer (git blocks writing, never exits, the timeout fires
        // and misreports). `worktree add` progress on a big repo,
        // `worktree list --porcelain` on worktree-heavy repos and
        // `--numstat` on a large changeset all produce enough output to hit
        // this; stderr must be drained too because failed commands surface
        // it to the user.
        let outDrain = PipeDrain.draining(stdout)
        let errDrain = PipeDrain.draining(stderr)
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            // Escalate until the process is CONFIRMED dead before returning.
            // Write commands must not still be running when we report failure.
            task.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(task.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 5)
            }
            return .failure(WorktreeManager.GitError(stderr: "git timed out after \(Int(timeout))s", exitCode: -1))
        }
        // Exit closes git's pipe ends so EOF is imminent; one shared absolute
        // deadline (the drains run concurrently) guards against a leaked write
        // end — a git hook can background a child that inherits our pipes and
        // outlives git itself. On timeout the drain thread may still be WRITING
        // `data`, so reading it would be a data race; treat that stream as
        // unavailable instead; the exit status is still accurate.
        let drainDeadline = DispatchTime.now() + 5
        let outDrained = outDrain.done.wait(timeout: drainDeadline) == .success
        let errDrained = errDrain.done.wait(timeout: drainDeadline) == .success
        let stdoutString = outDrained ? (String(data: outDrain.data, encoding: .utf8) ?? "") : ""
        let stderrString = errDrained ? (String(data: errDrain.data, encoding: .utf8) ?? "") : ""
        if task.terminationStatus == 0 {
            return .success(stdoutString)
        }
        return .failure(WorktreeManager.GitError(stderr: stderrString, exitCode: task.terminationStatus))
    }
}
