import Foundation

/// Groups slash-delimited branch names into a compact hierarchy so sibling
/// branches such as `fix/1` and `fix/2` collapse under a single `fix` row.
///
/// Pure display logic: no Git commands, no mutation of refs. A group is only
/// created when at least two branches share a prefix; a lone `fix/login`
/// stays a normal flat row. Single-child chains are collapsed into the
/// nearest fork so `feat/git/history` + `feat/git/flatlist` become one
/// `feat/git` group rather than two nested one-item arrows.
enum GitBranchTree {
    struct Row: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// `count` is the number of descendant branches; `hasBranch` is
            /// true when the prefix itself is also a real branch, so the group
            /// row carries the usual branch actions (switch / merge / …).
            case group(count: Int, hasBranch: Bool)
            case branch
        }

        /// Full branch name for actions and keyboard highlight. For a virtual
        /// group row (no real branch at that prefix), this is the group prefix.
        let name: String
        /// Short label shown in the row, relative to the enclosing group.
        let displayName: String
        /// Scope-qualified key for the expanded-group set; nil for leaf rows.
        let groupKey: String?
        let depth: Int
        let kind: Kind

        var isGroup: Bool {
            if case .group = kind { return true }
            return false
        }
    }

    /// Build the visible rows for an ordered list of branch names.
    ///
    /// - `scope` separates local and remote collapse state so `local:fix` and
    ///   `remote:fix` can be folded independently.
    /// Groups start folded; `expanded` holds the group keys the user opened.
    /// - `expandAll` ignores `expanded` while a search filter is active.
    /// - `showFullNames` keeps full branch names visible during search, where
    ///   the query may have matched the prefix that a short label hides.
    static func rows(
        for names: [String],
        scope: String,
        expanded: Set<String> = [],
        expandAll: Bool = false,
        showFullNames: Bool = false
    ) -> [Row] {
        let root = Node(segment: "")
        for name in names {
            let parts = name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !parts.isEmpty else { continue }
            var cursor = root
            for part in parts {
                if let child = cursor.childBySegment[part] {
                    cursor = child
                } else {
                    let child = Node(segment: part)
                    cursor.children.append(child)
                    cursor.childBySegment[part] = child
                    cursor = child
                }
            }
            cursor.branch = name
        }
        return root.children.flatMap {
            emit(
                node: $0,
                prefix: "",
                depth: 0,
                scope: scope,
                expanded: expanded,
                expandAll: expandAll,
                showFullNames: showFullNames
            )
        }
    }

    /// Every group key reachable from `names`, including nested groups.
    /// Derived from the fully expanded rows so the keys always match what
    /// the branch list actually renders.
    static func groupKeys(for names: [String], scope: String) -> [String] {
        rows(for: names, scope: scope, expandAll: true)
            .filter(\.isGroup)
            .compactMap(\.groupKey)
    }

    struct Limited: Equatable, Sendable {
        var rows: [Row]
        /// Rendered rows left for the next page ("Show N more").
        var hiddenRowCount: Int
    }

    /// Page the rendered branch rows (group headers + their children both count)
    /// so expanding a section never dumps every branch at once, even when a
    /// shared-prefix group is expanded. `hiddenRowCount` drives "Show N more".
    static func limited(_ rows: [Row], rowLimit: Int) -> Limited {
        let limit = max(0, rowLimit)
        guard rows.count > limit else {
            return Limited(rows: rows, hiddenRowCount: 0)
        }
        return Limited(
            rows: Array(rows.prefix(limit)),
            hiddenRowCount: rows.count - limit
        )
    }

    private final class Node {
        let segment: String
        var branch: String?
        var children: [Node] = []
        var childBySegment: [String: Node] = [:]

        init(segment: String) { self.segment = segment }

        var descendantBranchCount: Int {
            (branch == nil ? 0 : 1) + children.reduce(0) { $0 + $1.descendantBranchCount }
        }
    }

    private static func emit(
        node: Node,
        prefix: String,
        depth: Int,
        scope: String,
        expanded: Set<String>,
        expandAll: Bool,
        showFullNames: Bool
    ) -> [Row] {
        // Walk single-child chains until the first fork. If none is found,
        // the branches stay flat with their full names.
        var chain: [Node] = []
        var cursor: Node? = node
        while let current = cursor {
            chain.append(current)
            if current.children.count >= 2 {
                let groupPrefix = chain.map(\.segment).joined(separator: "/")
                let fullPrefix = prefix.isEmpty ? groupPrefix : "\(prefix)/\(groupPrefix)"
                let key = "\(scope):\(fullPrefix)"
                let hasBranch = current.branch != nil
                let count = current.children.reduce(0) { $0 + $1.descendantBranchCount }
                var rows: [Row] = [
                    Row(
                        name: current.branch ?? fullPrefix,
                        displayName: fullPrefix,
                        groupKey: key,
                        depth: depth,
                        kind: .group(count: count, hasBranch: hasBranch)
                    )
                ]
                if expandAll || expanded.contains(key) {
                    for child in current.children {
                        rows += emit(
                            node: child,
                            prefix: fullPrefix,
                            depth: depth + 1,
                            scope: scope,
                            expanded: expanded,
                            expandAll: expandAll,
                            showFullNames: showFullNames
                        )
                    }
                }
                return rows
            }
            cursor = current.children.count == 1 ? current.children[0] : nil
        }

        return chain.compactMap { item in
            guard let full = item.branch else { return nil }
            let display = showFullNames || prefix.isEmpty
                ? full
                : String(full.dropFirst(prefix.count + 1))
            return Row(
                name: full,
                displayName: display.isEmpty ? full : display,
                groupKey: nil,
                depth: depth,
                kind: .branch
            )
        }
    }
}
