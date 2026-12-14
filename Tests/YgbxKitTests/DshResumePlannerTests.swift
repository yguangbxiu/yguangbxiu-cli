import XCTest
@testable import YgbxKit

/// Pins the rule that makes multi-tab dsh-tui restores safe: a launch either
/// names its own session, or — once per directory — takes the ambiguous
/// `--continue` lookup. Everything else starts a new session, because a new
/// session can never collide with a live mount and a shared lookup always does.
final class DshResumePlannerTests: XCTestCase {
    private let cwd = "/Users/someone/project"

    private func plan(
        id: String?,
        cwd: String? = nil,
        enabled: Bool = true,
        occupiedBy occupied: [String: pid_t] = [:],
        claims: inout DshResumePlanner.Claims
    ) -> DshResumePlanner.Decision {
        DshResumePlanner.plan(
            persistedId: id,
            cwd: cwd ?? self.cwd,
            resumeEnabled: enabled,
            isOccupied: { occupied[$0] },
            claims: &claims
        )
    }

    // MARK: - Known id

    /// The whole point: a tab that knows its conversation resumes exactly that
    /// one, so two tabs can never converge on a single session.
    func testKnownIdResumesThatExactSession() {
        var claims = DshResumePlanner.Claims()
        XCTAssertEqual(
            plan(id: "c561212d-8779", claims: &claims),
            .resume("c561212d-8779")
        )
        XCTAssertEqual(claims.sessionIds, ["c561212d-8779"])
    }

    /// Two tabs that had somehow saved the same id must not both launch it —
    /// the second mount would be refused and the tab would die on the error
    /// page.
    func testSecondTabOfTheSameIdStartsFresh() {
        var claims = DshResumePlanner.Claims()
        _ = plan(id: "abc", claims: &claims)
        XCTAssertEqual(
            plan(id: "abc", claims: &claims),
            .fresh(.alreadyClaimed)
        )
    }

    /// A session a live TUI still mounts cannot be resumed: dsh-tui refuses it
    /// outright, so the launch degrades to a new session before trying.
    func testSessionHeldByALiveTuiIsNotAttempted() {
        var claims = DshResumePlanner.Claims()
        XCTAssertEqual(
            plan(id: "abc", occupiedBy: ["abc": 55733], claims: &claims),
            .fresh(.occupiedBy(55733))
        )
        XCTAssertTrue(claims.sessionIds.isEmpty, "a refused id must stay unclaimed")
    }

    /// A whitespace-only id is not an id (a hand-edited state file, an env
    /// marker that expanded to nothing).
    func testBlankIdIsNoId() {
        var claims = DshResumePlanner.Claims()
        XCTAssertEqual(plan(id: "   ", claims: &claims), .continueNewest)
    }

    /// The user turned "resume on reopen" off: the saved id stays on disk but
    /// must not steer the launch.
    func testResumeDisabledIgnoresTheSavedId() {
        var claims = DshResumePlanner.Claims()
        XCTAssertEqual(plan(id: "abc", enabled: false, claims: &claims), .continueNewest)
        XCTAssertTrue(claims.sessionIds.isEmpty)
    }

    /// An id is trimmed before it reaches a command line.
    func testIdIsTrimmed() {
        var claims = DshResumePlanner.Claims()
        XCTAssertEqual(plan(id: " abc\n", claims: &claims), .resume("abc"))
    }

    // MARK: - No id: one lookup per directory

    /// Nothing learned yet (an upgraded state file, a fresh tab): the first tab
    /// may still ask the CLI for the newest session.
    func testFirstIdlessTabMayContinue() {
        var claims = DshResumePlanner.Claims()
        XCTAssertEqual(plan(id: nil, claims: &claims), .continueNewest)
        XCTAssertEqual(claims.continuedDirectories, [cwd])
    }

    /// The second id-less tab in one directory is the exact reproduction: both
    /// `--continue`s resolve to the same newest session and only one may mount.
    func testSecondIdlessTabInOneDirectoryStartsFresh() {
        var claims = DshResumePlanner.Claims()
        _ = plan(id: nil, claims: &claims)
        XCTAssertEqual(plan(id: nil, claims: &claims), .fresh(.continueTaken))
    }

    /// `--continue` is scoped to the directory, so another project still gets
    /// its own lookup.
    func testContinueIsPerDirectory() {
        var claims = DshResumePlanner.Claims()
        _ = plan(id: nil, claims: &claims)
        XCTAssertEqual(
            plan(id: nil, cwd: "/Users/someone/other", claims: &claims),
            .continueNewest
        )
    }

    /// A restore of five tabs in one directory: the first continues, the rest
    /// start their own sessions — every tab comes up, none on the error page.
    func testFiveIdlessTabsAllComeUp() {
        var claims = DshResumePlanner.Claims()
        let decisions = (0..<5).map { _ in plan(id: nil, claims: &claims) }
        XCTAssertEqual(decisions.filter { $0 == .continueNewest }.count, 1)
        XCTAssertEqual(decisions.filter { $0 == .fresh(.continueTaken) }.count, 4)
    }

    /// Mixed restore (the upgrade case): once a tab of this run restored an
    /// explicit conversation here, an id-less tab must not ask for "the newest
    /// session" — that is very likely the one just named, and the CLI would
    /// refuse the loser.
    func testIdlessTabStandsDownWhenADirectoryAlreadyRestoredAnId() {
        var claims = DshResumePlanner.Claims()
        XCTAssertEqual(plan(id: "abc", claims: &claims), .resume("abc"))
        XCTAssertEqual(plan(id: nil, claims: &claims), .fresh(.idClaimedInDirectory))
    }

    /// ...and the rule stays inside that directory.
    func testIdlessTabInAnotherDirectoryStillContinues() {
        var claims = DshResumePlanner.Claims()
        _ = plan(id: "abc", claims: &claims)
        XCTAssertEqual(
            plan(id: nil, cwd: "/Users/someone/other", claims: &claims),
            .continueNewest
        )
    }

    // MARK: - Logs

    /// The quiet paths stay quiet; a degraded launch explains itself.
    func testOnlyDegradedLaunchesAreLogged() {
        XCTAssertNil(DshResumePlanner.logDescription(.continueNewest))
        XCTAssertNotNil(DshResumePlanner.logDescription(.resume("abc")))
        XCTAssertNotNil(DshResumePlanner.logDescription(.fresh(.occupiedBy(42))))
    }
}
