import Foundation

// MARK: - Change tree (pure, unit-testable)

/// The changed-file tree shown in the Git view. Built from
/// `git status --porcelain` + `git diff --numstat`, keyed by repo-relative
/// paths so it stays independent of the absolute paths the file tree uses.
///
/// The tree is deliberately collapsed by default: with an empty `expandedDirs`
/// only top-level directories and their `+/-` totals appear, and one
/// `allDirPaths(in:)` call expands every changed chain at once.
enum GitChangeTree {
    struct Change: Equatable, Sendable {
        /// M / A / D / ? (untracked) / R (rename) / U (unmerged).
        var code: Character
        var path: String
        var insertions: Int
        var deletions: Int
        /// Original path for a rename/copy (nil otherwise).
        var oldPath: String? = nil
        var isBinary: Bool { insertions == 0 && deletions == 0 && code != "?" }
    }

    struct Totals: Equatable, Sendable {
        var insertions: Int = 0
        var deletions: Int = 0

        static func + (lhs: Totals, rhs: Totals) -> Totals {
            Totals(insertions: lhs.insertions + rhs.insertions, deletions: lhs.deletions + rhs.deletions)
        }
    }

    struct Node: Equatable, Sendable {
        var name: String
        /// Repo-relative directory path; empty for the synthetic root.
        var path: String
        var isDirectory: Bool
        var change: Change?
        var children: [Node] = []
        var totals: Totals = Totals()
    }

    /// The two change-tree sections. Both are built from the same repo-relative
    /// paths, so a directory such as `docs/` can appear in both.
    enum Section: String, CaseIterable, Sendable {
        case tracked
        case untracked
    }

    /// Expansion keys are scoped per section (`tracked:docs`, `untracked:docs`):
    /// tracked and untracked trees share directory paths, and a bare `docs`
    /// key would make clicking one section's folder expand the other's too.
    static func expansionKey(_ path: String, section: Section) -> String {
        "\(section.rawValue):\(path)"
    }

    /// Directory paths expanded inside one section, stripped of the section
    /// prefix so they can be handed to `flatten`.
    static func expandedPaths(in keys: Set<String>, section: Section) -> Set<String> {
        let prefix = "\(section.rawValue):"
        return Set(keys.lazy.compactMap { key in
            guard key.hasPrefix(prefix) else { return nil }
            return String(key.dropFirst(prefix.count))
        })
    }

    /// Rewrites the path portion of every expansion key (section prefix kept).
    static func remappingExpansionKeys(
        _ keys: Set<String>,
        _ remap: (String) -> String
    ) -> Set<String> {
        Set(keys.map { key in
            for section in Section.allCases {
                let prefix = "\(section.rawValue):"
                if key.hasPrefix(prefix) {
                    return prefix + remap(String(key.dropFirst(prefix.count)))
                }
            }
            return remap(key)
        })
    }

    struct Row: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case dir(Node)
            case file(Change)
        }

        let id: String
        let depth: Int
        let isExpanded: Bool
        let kind: Kind
        let totals: Totals
    }

    /// A row tagged with the section (tracked / untracked) that produced it.
    /// Both sections build their trees from the same repo-relative paths, so
    /// a directory such as `docs/` can appear in both and produce the same
    /// raw `Row.id`. One LazyVStack holding duplicate identities makes
    /// SwiftUI collapse/reuse rows and leaves phantom gaps in the list, so the
    /// id is prefixed with the section id.
    struct ScopedRow: Identifiable, Equatable, Sendable {
        let id: String
        let row: Row
    }

    static func scopedRows(_ rows: [Row], sectionId: String) -> [ScopedRow] {
        rows.map { ScopedRow(id: "\(sectionId):\($0.id)", row: $0) }
    }

    /// Builds a directory-first, naturally sorted tree from flat changes.
    /// Changes outside the repo root (`../`) are skipped; duplicate paths
    /// keep the last entry.
    static func build(_ changes: [Change]) -> [Node] {
        var root = Node(name: "", path: "", isDirectory: true)
        for change in changes {
            let parts = change.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty, !parts.contains("..") else { continue }
            insert(&root, parts: parts, at: 0, change: change)
        }
        return sortAndTotal(root.children)
    }

    private static func insert(_ node: inout Node, parts: [String], at index: Int, change: Change) {
        let part = parts[index]
        let isLast = index == parts.count - 1
        let path = node.path.isEmpty ? part : "\(node.path)/\(part)"
        if let found = node.children.firstIndex(where: { $0.name == part && $0.isDirectory == !isLast }) {
            if isLast {
                node.children[found].change = change
            } else {
                insert(&node.children[found], parts: parts, at: index + 1, change: change)
            }
            return
        }
        var child = Node(name: part, path: path, isDirectory: !isLast)
        if isLast {
            child.change = change
        } else {
            insert(&child, parts: parts, at: index + 1, change: change)
        }
        node.children.append(child)
    }

    /// Flattens the tree for display. `expandedDirs` stores repo-relative
    /// directory paths; default empty means collapsed to top-level summaries.
    static func flatten(nodes: [Node], expandedDirs: Set<String>) -> [Row] {
        var out: [Row] = []
        func walk(_ list: [Node], depth: Int) {
            for node in list {
                let isExpanded = node.isDirectory && expandedDirs.contains(node.path)
                out.append(Row(
                    id: node.isDirectory ? "dir:\(node.path)" : "file:\(node.path)",
                    depth: depth,
                    isExpanded: isExpanded,
                    kind: node.isDirectory ? .dir(node) : .file(node.change!),
                    totals: node.totals
                ))
                if isExpanded { walk(node.children, depth: depth + 1) }
            }
        }
        walk(nodes, depth: 0)
        return out
    }

    /// Flat (non-tree) view of the same changes: no directory rows, sorted by
    /// file name then full path. Rows keep depth 0 so the view can reuse the
    /// same row layout and show the relative directory beside the name.
    static func flatRows(_ changes: [Change]) -> [Row] {
        changes
            .filter { !$0.path.split(separator: "/").contains("..") }
            .sorted { lhs, rhs in
                let ln = (lhs.path as NSString).lastPathComponent
                let rn = (rhs.path as NSString).lastPathComponent
                if ln != rn { return ln.localizedStandardCompare(rn) == .orderedAscending }
                return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
            }
            .map { change in
                Row(
                    id: "file:\(change.path)",
                    depth: 0,
                    isExpanded: false,
                    kind: .file(change),
                    totals: Totals(insertions: change.insertions, deletions: change.deletions)
                )
            }
    }

    /// Every directory path in the tree — the target set of "expand all".
    static func allDirPaths(in nodes: [Node]) -> Set<String> {
        var out: Set<String> = []
        func walk(_ list: [Node]) {
            for node in list where node.isDirectory {
                out.insert(node.path)
                walk(node.children)
            }
        }
        walk(nodes)
        return out
    }

    /// All changed file paths, used by select-all and commit.
    static func allFilePaths(in nodes: [Node]) -> [String] {
        var out: [String] = []
        func walk(_ list: [Node]) {
            for node in list {
                if node.isDirectory { walk(node.children) }
                else if let change = node.change { out.append(change.path) }
            }
        }
        walk(nodes)
        return out
    }

    private static func sortAndTotal(_ nodes: [Node]) -> [Node] {
        var result = nodes.map { node -> Node in
            var copy = node
            if copy.isDirectory {
                copy.children = sortAndTotal(copy.children)
                copy.totals = copy.children.reduce(Totals()) { $0 + $1.totals }
            } else if let change = copy.change {
                copy.totals = Totals(insertions: change.insertions, deletions: change.deletions)
            }
            return copy
        }
        result.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return result
    }
}

// MARK: - Diff lines (pure, unit-testable)

enum GitDiffParser {
    struct Line: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case meta, context, add, del
        }

        let kind: Kind
        let oldNumber: Int?
        let newNumber: Int?
        let text: String
    }

    /// Parses `git diff --no-color --unified=3 -- <path>` into numbered lines.
    /// Header lines become `.meta` so the view can show file context without
    /// pretending they are part of the hunk.
    static func parse(_ output: String) -> [Line] {
        var lines: [Line] = []
        var oldLine = 0
        var newLine = 0
        // Inside a hunk every line is content: a removed `-- x` renders as
        // `--- x` and an added `++ x` as `+++ x`, which must stay add/del
        // lines instead of being mistaken for file headers.
        var inHunk = false
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(raw).hasSuffix("\r")
                ? String(String(raw).dropLast())
                : String(raw)
            if text.hasPrefix("@@") {
                if let range = hunkRange(text) {
                    oldLine = range.old
                    newLine = range.new
                }
                inHunk = true
                lines.append(Line(kind: .meta, oldNumber: nil, newNumber: nil, text: text))
                continue
            }
            if text.hasPrefix("diff --git ") {
                inHunk = false
                lines.append(Line(kind: .meta, oldNumber: nil, newNumber: nil, text: text))
                continue
            }
            if !inHunk && (text.hasPrefix("index ")
                || text.hasPrefix("--- ") || text.hasPrefix("+++ ")
                || text.hasPrefix("new file mode ") || text.hasPrefix("deleted file mode ")
                || text.hasPrefix("Binary files ") || text.hasPrefix("\\ No newline"))
            {
                lines.append(Line(kind: .meta, oldNumber: nil, newNumber: nil, text: text))
                continue
            }
            if text.hasPrefix("\\ No newline") {
                lines.append(Line(kind: .meta, oldNumber: nil, newNumber: nil, text: text))
                continue
            }
            guard let marker = text.first else { continue }
            switch marker {
            case "+":
                lines.append(Line(kind: .add, oldNumber: nil, newNumber: newLine, text: String(text.dropFirst())))
                newLine += 1
            case "-":
                lines.append(Line(kind: .del, oldNumber: oldLine, newNumber: nil, text: String(text.dropFirst())))
                oldLine += 1
            case " ":
                lines.append(Line(kind: .context, oldNumber: oldLine, newNumber: newLine, text: String(text.dropFirst())))
                oldLine += 1
                newLine += 1
            default:
                lines.append(Line(kind: .meta, oldNumber: nil, newNumber: nil, text: text))
            }
        }
        return lines
    }

    /// Untracked files have no diff against HEAD; show their first lines as
    /// additions so the right pane is never blank for `?` entries.
    static func untrackedPreview(_ content: String, maxLines: Int = 160) -> [Line] {
        let normalized = content.hasSuffix("\n") ? String(content.dropLast()) : content
        let rawLines = normalized.isEmpty
            ? []
            : normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var out: [Line] = []
        for (index, raw) in rawLines.prefix(maxLines).enumerated() {
            out.append(Line(
                kind: .add,
                oldNumber: nil,
                newNumber: index + 1,
                text: String(raw).hasSuffix("\r") ? String(String(raw).dropLast()) : String(raw)
            ))
        }
        if rawLines.count > maxLines {
            out.append(Line(
                kind: .meta, oldNumber: nil, newNumber: nil,
                text: String(
                    format: String(localized: "… %d more lines", bundle: .ygbxResources),
                    rawLines.count - maxLines
                )
            ))
        }
        return out
    }

    /// Reads `@@ -old,count +new,count @@` — counts are optional in git output.
    private static func hunkRange(_ header: String) -> (old: Int, new: Int)? {
        let parts = header.split(separator: " ")
        guard parts.count >= 3 else { return nil }
        func start(of token: Substring) -> Int? {
            let digits = token.dropFirst().split(separator: ",").first ?? ""
            return Int(digits)
        }
        guard let old = start(of: parts[1]), let new = start(of: parts[2]) else { return nil }
        return (old, new)
    }
}
