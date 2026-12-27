import XCTest
@testable import YgbxKit

/// Pure layout coverage for `GitCommitGraph` — lanes stay vertical, merge
/// commits open extra lanes, converging branches join back at their fork
/// point, and freed lanes are reused/compacted.
final class GitCommitGraphTests: XCTestCase {
    private func commit(_ sha: String, parents: [String] = []) -> GitWorkspaceModel.CommitEntry {
        GitWorkspaceModel.CommitEntry(
            sha: sha,
            shortSHA: String(sha.prefix(7)),
            author: "ygliu",
            relativeDate: "now",
            parents: parents,
            refs: [],
            subject: sha
        )
    }

    func testLinearHistoryUsesOneLaneAndConnectsEachRow() {
        let commits = [
            commit("c3", parents: ["c2"]),
            commit("c2", parents: ["c1"]),
            commit("c1"),
        ]
        let rows = GitCommitGraph.layout(commits)
        XCTAssertEqual(rows.map(\.lane), [0, 0, 0])
        XCTAssertEqual(rows.map(\.laneCount), [1, 1, 1])
        XCTAssertTrue(rows.allSatisfy { !$0.isMerge })

        // Tip has no incoming edge, only node → bottom.
        XCTAssertEqual(rows[0].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0.5, toLane: 0, toAnchor: 1),
        ])
        // Middle rows draw top → node and node → bottom on the same lane.
        XCTAssertEqual(rows[1].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0, toLane: 0, toAnchor: 0.5),
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0.5, toLane: 0, toAnchor: 1),
        ])
        // Root ends at the node.
        XCTAssertEqual(rows[2].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0, toLane: 0, toAnchor: 0.5),
        ])
    }

    func testMergeCommitOpensSecondLaneAndBranchesConvergeAtBase() {
        // m merges b into a; both a and b fork from base; root is older.
        let commits = [
            commit("tip", parents: ["m"]),
            commit("m", parents: ["a", "b"]),
            commit("b", parents: ["base"]),
            commit("a", parents: ["base"]),
            commit("base", parents: ["root"]),
            commit("root"),
        ]
        let rows = GitCommitGraph.layout(commits)
        XCTAssertEqual(rows.map(\.sha), ["tip", "m", "b", "a", "base", "root"])
        XCTAssertEqual(rows.map(\.lane), [0, 0, 1, 0, 0, 0])
        XCTAssertEqual(rows.map(\.laneCount), [1, 2, 2, 2, 2, 1])
        XCTAssertTrue(rows[1].isMerge)
        XCTAssertFalse(rows[2].isMerge)

        // Merge commit branches to lane 0 (first parent) and lane 1 (second).
        XCTAssertEqual(rows[1].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0, toLane: 0, toAnchor: 0.5),
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0.5, toLane: 0, toAnchor: 1),
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0.5, toLane: 1, toAnchor: 1),
        ])
        // Side-branch commit on lane 1 while lane 0 passes through untouched.
        XCTAssertEqual(rows[2].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0, toLane: 0, toAnchor: 1),
            GitCommitGraph.Edge(fromLane: 1, fromAnchor: 0, toLane: 1, toAnchor: 0.5),
            GitCommitGraph.Edge(fromLane: 1, fromAnchor: 0.5, toLane: 1, toAnchor: 1),
        ])
        // Fork point: both lanes converge into the same commit node.
        XCTAssertEqual(rows[4].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0, toLane: 0, toAnchor: 0.5),
            GitCommitGraph.Edge(fromLane: 1, fromAnchor: 0, toLane: 0, toAnchor: 0.5),
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0.5, toLane: 0, toAnchor: 1),
        ])
        // After the merge converges, the graph narrows back to one lane.
        XCTAssertEqual(rows[5].laneCount, 1)
        XCTAssertEqual(rows[5].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0, toLane: 0, toAnchor: 0.5),
        ])
    }

    func testEdgeColorLaneFollowsBranchIdentity() {
        let incoming = GitCommitGraph.Edge(fromLane: 1, fromAnchor: 0, toLane: 0, toAnchor: 0.5)
        let outgoing = GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0.5, toLane: 1, toAnchor: 1)
        let passThrough = GitCommitGraph.Edge(fromLane: 2, fromAnchor: 0, toLane: 2, toAnchor: 1)
        XCTAssertEqual(incoming.colorLane, 1)
        XCTAssertEqual(outgoing.colorLane, 1)
        XCTAssertEqual(passThrough.colorLane, 2)
    }

    func testParentOutsideLoadedPageStillDrawsOutgoingLane() {
        let rows = GitCommitGraph.layout([commit("tip", parents: ["older"])])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].lane, 0)
        XCTAssertEqual(rows[0].laneCount, 1)
        XCTAssertEqual(rows[0].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0.5, toLane: 0, toAnchor: 1),
        ])
    }

    func testIndependentBranchTipsGetTheirOwnLanes() {
        let commits = [
            commit("a1", parents: ["base"]),
            commit("b1", parents: ["base"]),
            commit("base"),
        ]
        let rows = GitCommitGraph.layout(commits)
        XCTAssertEqual(rows.map(\.lane), [0, 1, 0])
        XCTAssertEqual(rows.map(\.laneCount), [1, 2, 2])
        // Second tip starts on lane 1 with no incoming edge.
        XCTAssertEqual(rows[1].edges, [
            GitCommitGraph.Edge(fromLane: 0, fromAnchor: 0, toLane: 0, toAnchor: 1),
            GitCommitGraph.Edge(fromLane: 1, fromAnchor: 0.5, toLane: 1, toAnchor: 1),
        ])
    }
}
