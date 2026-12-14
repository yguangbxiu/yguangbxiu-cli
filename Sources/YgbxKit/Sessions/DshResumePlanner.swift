import Darwin
import Foundation

/// How one dsh-tui tab is allowed to claim a conversation at launch.
///
/// `dsh-tui --continue` is a *runtime lookup*, not a stored id: it resumes
/// whichever session is newest in the tab's cwd. Two tabs of one workspace
/// restoring together therefore resolve to the SAME session within
/// milliseconds of each other, and dsh-tui's cross-process mount ledger
/// (correctly — two writers would corrupt an append-only log) refuses the
/// second one:
///
///     dsh-tui: cannot resume session "…": it is mounted by another TUI
///     terminal (pid N)
///
/// That refusal is a permanent dead tab, and it reproduces on *any* restart
/// with two or more dsh-tui tabs — normal quit, ⌘Q, update, crash alike.
///
/// The planner removes the race by making every launch name its target
/// wherever it can:
///
///   * a tab that knows its session id resumes that exact id (`--resume <id>`),
///     which is idempotent — two tabs can never converge on one session;
///   * the ambiguous `--continue` lookup is handed out at most once per
///     directory per app run, so the remaining tabs start their own sessions
///     (a new session is never a failure) instead of fighting over one;
///   * a session a live TUI outside this app still mounts is not attempted at
///     all — the launch degrades to a fresh session instead of a refusal page;
///   * once a tab of this run has restored an explicit conversation in a
///     directory, an id-less tab there starts fresh too: "the newest session"
///     is very likely the one just named, and the CLI refuses the loser.
///
/// One `Claims` per app run: the whole point is that the second tab of a
/// launch sees what the first one took.
enum DshResumePlanner {
    /// What one launch may do.
    enum Decision: Equatable {
        /// Resume this exact session — `dsh-tui --resume <id>`.
        case resume(String)
        /// Keep the tab's own `--continue`: the CLI looks the session up at
        /// runtime. Only ever granted once per directory per run.
        case continueNewest
        /// Start a new session; the launch command's own resume flags must be
        /// stripped, or the CLI would resume the newest session anyway.
        case fresh(FreshReason)
    }

    /// Why a launch had to start fresh. Carried for logs and tests; the launch
    /// path only needs to know it must drop the resume flags.
    enum FreshReason: Equatable {
        /// A live TUI outside this app holds the session.
        case occupiedBy(pid_t)
        /// An earlier tab of this run already took this id.
        case alreadyClaimed
        /// Another tab of this run already owns this directory's `--continue`.
        case continueTaken
        /// Another tab of this run already named a conversation in this
        /// directory, so a runtime lookup here could resolve right onto it.
        case idClaimedInDirectory
    }

    /// What this app run has handed out so far.
    struct Claims: Equatable {
        /// Session ids some launch already named explicitly.
        var sessionIds: Set<String> = []
        /// Directories whose ambiguous `--continue` has been used once.
        var continuedDirectories: Set<String> = []
        /// Directories where a tab already claimed a specific conversation.
        var idClaimDirectories: Set<String> = []
    }

    /// Decide how `cwd`'s tab may claim a conversation, recording the claim.
    ///
    /// - Parameters:
    ///   - persistedId: The id the tab saved last time, if any.
    ///   - cwd: The directory the tab launches in — `--continue`'s scope.
    ///   - resumeEnabled: False when the user turned automatic resume off; the
    ///     saved id is then left on disk (so flipping the setting back works)
    ///     but never used.
    ///   - isOccupied: Pid of a live TUI mounting an id, or nil.
    ///   - claims: This run's ledger of what has been handed out.
    static func plan(
        persistedId: String?,
        cwd: String,
        resumeEnabled: Bool,
        isOccupied: (String) -> pid_t?,
        claims: inout Claims
    ) -> Decision {
        let id = resumeEnabled
            ? persistedId?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        if let id, !id.isEmpty {
            if claims.sessionIds.contains(id) { return .fresh(.alreadyClaimed) }
            if let pid = isOccupied(id) { return .fresh(.occupiedBy(pid)) }
            claims.sessionIds.insert(id)
            claims.idClaimDirectories.insert(cwd)
            return .resume(id)
        }
        // A tab with no id would ask the CLI for "the newest session in this
        // directory" — which is very likely the conversation another tab of
        // this very restore just named. Start a new one instead.
        if claims.idClaimDirectories.contains(cwd) { return .fresh(.idClaimedInDirectory) }
        if claims.continuedDirectories.contains(cwd) { return .fresh(.continueTaken) }
        claims.continuedDirectories.insert(cwd)
        return .continueNewest
    }

    /// One-line explanation for the app log. `nil` for decisions that need no
    /// comment — an ordinary id-resume is the quiet path.
    static func logDescription(_ decision: Decision) -> String? {
        switch decision {
        case .resume(let id):
            return "resuming dsh session \(id)"
        case .continueNewest:
            return nil
        case .fresh(let reason):
            switch reason {
            case .occupiedBy(let pid):
                return "session is mounted by pid \(pid); starting a new dsh session"
            case .alreadyClaimed:
                return "session already restored by another tab; starting a new dsh session"
            case .continueTaken:
                return "another tab already owns this directory's --continue; starting a new dsh session"
            case .idClaimedInDirectory:
                return "another tab already restored a session here; starting a new dsh session"
            }
        }
    }
}
