import XCTest

@testable import YgbxKit

/// The folder head has to announce **blocked** tasks, not only unread results.
///
/// The regression this pins was seen in the app: a folder whose single task was
/// waiting for the user to pick an option looked completely idle — no wash, no
/// sweep, no wire — because the guide only ever read `unseenResultCount`, and
/// "blocked on you" does not produce an unread result. The task row itself was
/// the only thing moving, inside a folder that claimed nothing was happening.
@MainActor
final class AttentionGuideTests: XCTestCase {
    private func tempDir(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ygbx-attn-\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testBlockedTaskCountsForTheFolder() throws {
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: tempDir("one"), activate: true)
        let session = try XCTUnwrap(workspace.activeSession)

        XCTAssertEqual(workspace.attentionTaskCount, 0, "nothing blocked yet")

        session.activityState = .attention
        XCTAssertEqual(workspace.attentionTaskCount, 1, "the head must see a task waiting on the user")
    }

    func testAttentionIsNotAnUnreadResult() throws {
        // Two different debts. If attention leaked into the unread count the head
        // would show the gold "results are waiting" badge for a task that has not
        // finished anything — and clearing the prompt would leave a ghost count.
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: tempDir("two"), activate: true)
        let session = try XCTUnwrap(workspace.activeSession)

        session.activityState = .attention
        XCTAssertEqual(workspace.unseenResultCount, 0)
        XCTAssertEqual(workspace.attentionTaskCount, 1)
    }

    func testBothDebtsAreReportedSeparately() throws {
        let store = makeTestStore()
        store.isAppFrontmost = { true }
        let background = store.addWorkspace(workingDirectory: tempDir("bg"), activate: false)
        let foreground = store.addWorkspace(workingDirectory: tempDir("fg"), activate: true)

        // Off-screen result → gold debt.
        let offscreen = try XCTUnwrap(background.activeSession)
        store.applyHookEvent(agent: .claudeCode, event: .done, sessionId: offscreen.id)
        XCTAssertEqual(background.unseenResultCount, 1)

        // On-screen task blocked on an answer → orange debt.
        let current = try XCTUnwrap(foreground.activeSession)
        current.activityState = .attention
        XCTAssertEqual(foreground.attentionTaskCount, 1)
        XCTAssertEqual(foreground.unseenResultCount, 0)
    }

    func testCountWalksTheWholeTree() throws {
        // The head is the only surface a folded folder has, so the count can
        // never be "visible rows only".
        let store = makeTestStore()
        let workspace = store.addWorkspace(workingDirectory: tempDir("tree"), activate: true)
        let extra = store.addTab(in: workspace, template: .terminal, activate: false)
        extra.activityState = .attention
        workspace.activeSession?.activityState = .attention

        XCTAssertEqual(workspace.attentionTaskCount, 2)
    }
}
