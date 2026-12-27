import Foundation

/// Lane-based commit graph layout for the History card.
///
/// Commits arrive newest-first in topological order (`git log --topo-order`),
/// so every parent is laid out below its children. The layout keeps one
/// vertical lane per open branch tip, curves converging lanes into the commit
/// that joins them, and opens a new lane for each extra parent of a merge
/// commit (that is how forks appear when branches are rendered side by side).
/// Pure and deterministic so unit tests can pin the geometry.
enum GitCommitGraph {
    /// Hard cap on rendered lanes: the History card sits in a narrow column,
    /// so unusually wide graphs clamp the outermost lanes onto the last slot
    /// instead of squeezing the commit text away.
    static let maxVisibleLanes = 5

    /// A line segment inside one commit row. Anchors are row-relative:
    /// `0` is the top border (connects to the row above), `0.5` is the commit
    /// node, `1` is the bottom border (connects to the row below).
    struct Edge: Equatable, Sendable {
        var fromLane: Int
        var fromAnchor: Double
        var toLane: Int
        var toAnchor: Double

        /// Lane whose colour paints this edge — the branch identity stays
        /// stable across rows (incoming edges keep the source lane's colour,
        /// outgoing edges take the parent lane's colour).
        var colorLane: Int {
            fromAnchor < 0.5 ? fromLane : toLane
        }
    }

    struct Row: Equatable, Sendable {
        var sha: String
        /// Lane carrying the commit dot.
        var lane: Int
        /// Lanes touched by this row (at least 1).
        var laneCount: Int
        var edges: [Edge]
        var isMerge: Bool
    }

    static func layout(_ commits: [GitWorkspaceModel.CommitEntry]) -> [Row] {
        // Each slot holds the sha of the commit expected next on that lane.
        var lanes: [String?] = []
        var rows: [Row] = []
        rows.reserveCapacity(commits.count)

        for commit in commits {
            let before = lanes
            let matching = before.indices.filter { before[$0] == commit.sha }
            let lane: Int
            if let existing = matching.first {
                lane = existing
            } else if let free = before.firstIndex(where: { $0 == nil }) {
                lane = free
            } else {
                lane = before.count
            }

            var edges: [Edge] = []
            // Lanes arriving from the row above: matching lanes converge into
            // this commit, every other open lane simply passes through.
            for (index, expected) in before.enumerated() {
                guard expected != nil else { continue }
                if expected == commit.sha {
                    edges.append(Edge(fromLane: index, fromAnchor: 0, toLane: lane, toAnchor: 0.5))
                } else {
                    edges.append(Edge(fromLane: index, fromAnchor: 0, toLane: index, toAnchor: 1))
                }
            }

            // Advance the lane slots to this commit's parents.
            while lanes.count <= lane { lanes.append(nil) }
            for index in matching { lanes[index] = nil }
            var parentLanes: [Int] = []
            if let first = commit.parents.first {
                lanes[lane] = first
                parentLanes.append(lane)
            } else {
                lanes[lane] = nil
            }
            for parent in commit.parents.dropFirst() {
                let slot: Int
                if let free = lanes.firstIndex(where: { $0 == nil }) {
                    slot = free
                } else {
                    slot = lanes.count
                    lanes.append(nil)
                }
                lanes[slot] = parent
                parentLanes.append(slot)
            }

            // Edges leaving the node toward the row below: the first parent
            // continues straight down, merge parents branch out to new lanes.
            for parentLane in parentLanes {
                edges.append(Edge(fromLane: lane, fromAnchor: 0.5, toLane: parentLane, toAnchor: 1))
            }

            let laneCount = max(
                lane + 1,
                edges.reduce(0) { max($0, max($1.fromLane, $1.toLane) + 1) },
                before.count
            )
            rows.append(Row(
                sha: commit.sha,
                lane: lane,
                laneCount: laneCount,
                edges: edges,
                isMerge: commit.parents.count > 1
            ))

            // Drop trailing empty lanes so the graph narrows again once a
            // branch has been merged back.
            while let last = lanes.last, last == nil { lanes.removeLast() }
        }
        return rows
    }
}
