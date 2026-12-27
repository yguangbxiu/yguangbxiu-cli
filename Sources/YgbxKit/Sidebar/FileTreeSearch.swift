import Foundation

/// Fuzzy file search backing the files panel — the native port of the
/// prototype's `ftFuzzyScore` / `ftSearchHtml` / `ftContentHit`. Two match
/// kinds share one result list:
///
/// - **Name hits**: subsequence matching on file names. A query matches when
///   its characters appear in order, and the score rewards runs that stay
///   consecutive, hits that land on a path-segment start (`/ . _ -`) or a
///   camel-hump capital, and shorter names overall — so `pksw` finds
///   `Package.swift` and `flow` ranks `circuit_flow.go` high.
/// - **Content hits**: when a file's name does not match, its text is scanned
///   for the query (case-insensitive substring) and the first matching line
///   is returned with a 1-based line number + cropped snippet. Bounded by
///   file-size / file-count / total-byte caps so a query never stalls on a
///   huge repo.
///
/// Pure and nonisolated: the scorer, snippet cropper and doc-tree scan are
/// testable without a filesystem or the main actor; `scan` is the only part
/// that touches disk and is always run off-main by `FileTreeModel`.
enum FileTreeSearch {
    struct Hit: Identifiable, Equatable, Sendable {
        let node: FileNode
        /// Directory relative to the scan root ("" for the root itself) —
        /// rendered as the muted trailing column of a result row.
        let relDir: String
        let score: Int
        /// 1-based line number when this is a content hit; nil for a name hit.
        let contentLine: Int?
        /// Cropped matching line (with `…` ellipses) for a content hit.
        let snippet: String?
        var id: String { node.url.path }
        var isContentMatch: Bool { contentLine != nil }

        init(
            node: FileNode,
            relDir: String,
            score: Int,
            contentLine: Int? = nil,
            snippet: String? = nil
        ) {
            self.node = node
            self.relDir = relDir
            self.score = score
            self.contentLine = contentLine
            self.snippet = snippet
        }
    }

    /// One directory/file in the pruned "docs only" tree (Markdown + HTML).
    struct DocNode: Equatable, Sendable {
        let node: FileNode
        let children: [DocNode]
    }

    struct DocScan: Equatable, Sendable {
        let tree: [DocNode]
        let count: Int
    }

    /// Caps for one scan. A real repo can hold hundreds of thousands of
    /// entries; search must answer quickly and never walk an unbounded tree
    /// (vendor/build dirs included). The caps trade recall at the far end of
    /// a huge repo for a guaranteed-bounded background walk.
    static let maxEntries = 20_000
    static let maxDepth = 12
    static let maxHits = 60

    /// Content-search caps: at most 400 non-name-matched files read, each up
    /// to 512 KB, 8 MB total — keeps a broad query like "a" bounded.
    static let maxContentHits = 40
    static let maxContentFiles = 400
    static let maxContentFileBytes = 512 * 1024
    static let maxContentTotalBytes = 8 * 1024 * 1024

    /// Prototype `ftIsDoc`: Markdown / HTML are the docs a prototype or
    /// product-doc folder is made of. The "Docs only" filter keeps exactly
    /// these (plus the directories that contain them).
    static let docExtensions: Set<String> = ["md", "markdown", "mdx", "html", "htm"]

    static func isDocName(_ name: String) -> Bool {
        docExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Prototype `ftFuzzyScore`: greedy left-to-right subsequence; null when
    /// the query does not fully match.
    static func score(query: String, text: String) -> Int? {
        let q = Array(query.lowercased())
        guard !q.isEmpty else { return nil }
        let raw = Array(text)
        let t = raw.map { Character($0.lowercased()) }
        var qi = 0
        var total = 0
        var streak = 0
        var prev = -2
        for ti in 0..<t.count where qi < q.count {
            guard t[ti] == q[qi] else { continue }
            let segStart = ti == 0 || "/._-".contains(t[ti - 1])
            streak = prev == ti - 1 ? streak + 1 : 1
            var points = 10 + streak * 6 + (segStart ? 14 : 0)
            // Exact case or a capital in the name (camel-hump / acronym) is a
            // deliberate keystroke — worth a bonus the lowercase fold loses.
            if raw[ti] == q[qi] || raw[ti].isUppercase { points += 4 }
            total += points
            prev = ti
            qi += 1
        }
        guard qi == q.count else { return nil }
        return total - text.count * 3 / 10
    }

    /// The character offsets a greedy left-to-right match consumes — the same
    /// walk `score` takes, so the highlighted indices always form a valid
    /// subsequence of the query.
    static func matchedIndices(query: String, text: String) -> Set<Int> {
        let q = Array(query.lowercased())
        let t = Array(text.lowercased())
        guard !q.isEmpty else { return [] }
        var qi = 0
        var out = Set<Int>()
        for i in 0..<t.count where qi < q.count {
            if t[i] == q[qi] {
                out.insert(i)
                qi += 1
            }
        }
        return out
    }

    /// Off-main tree walk: lists directories through `FileTreeLister` (same
    /// hidden-name filter and natural sort the visible tree uses), scores
    /// every entry name, then fills the remaining hit budget with content
    /// matches from files whose names did not match. DFS with the caps above;
    /// unreadable directories are skipped silently.
    ///
    /// `docsOnly` restricts both name and content hits to Markdown / HTML
    /// files (the prototype's "Docs only" chip) — directories are still
    /// walked because a doc can live deep inside one.
    static func scan(
        root: URL,
        query: String,
        docsOnly: Bool = false,
        isHidden: (FileNode) -> Bool = { _ in false },
        isCancelled: () -> Bool = { false }
    ) -> [Hit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var nameHits: [Hit] = []
        var contentCandidates: [(node: FileNode, relDir: String)] = []
        var visited = 0
        // (directory, its path relative to root, depth)
        var stack: [(URL, String, Int)] = [(root, "", 0)]
        while let (dir, rel, depth) = stack.popLast() {
            if isCancelled() { return [] }
            guard depth < maxDepth, visited < maxEntries else { continue }
            guard let children = try? FileTreeLister.children(of: dir) else { continue }
            visited += children.count
            for child in children {
                // Git-ignored entries are hidden by default (the tree's eye
                // toggle flips `isHidden` off, letting search reach them).
                if isHidden(child) { continue }
                // Docs-only hides dotfiles and dot-directories entirely — the
                // prototype's "only the documents you care about" scope.
                if docsOnly && child.name.hasPrefix(".") { continue }
                if child.isDirectory {
                    // Directories keep their historical name-hit behaviour in
                    // the unfiltered tree; in docs-only mode only files count.
                    if !docsOnly, let s = score(query: q, text: child.name) {
                        nameHits.append(Hit(node: child, relDir: rel, score: s))
                    }
                    stack.append((child.url, rel.isEmpty ? child.name : rel + "/" + child.name, depth + 1))
                    continue
                }
                if docsOnly && !isDocName(child.name) { continue }
                if let s = score(query: q, text: child.name) {
                    nameHits.append(Hit(node: child, relDir: rel, score: s))
                } else if contentCandidates.count < maxContentFiles {
                    contentCandidates.append((child, rel))
                }
            }
        }
        nameHits.sort {
            $0.score != $1.score ? $0.score > $1.score : $0.node.name.count < $1.node.name.count
        }
        var hits = Array(nameHits.prefix(maxHits))
        let contentBudget = min(maxHits - hits.count, maxContentHits)
        guard contentBudget > 0 else { return hits }
        var contentCount = 0
        var bytesRead = 0
        for candidate in contentCandidates {
            if isCancelled() { return [] }
            guard contentCount < contentBudget, bytesRead < maxContentTotalBytes else { break }
            guard let match = readContentMatch(
                url: candidate.node.url,
                query: q,
                byteBudget: min(maxContentFileBytes, maxContentTotalBytes - bytesRead)
            ) else { continue }
            bytesRead += match.bytesRead
            hits.append(Hit(
                node: candidate.node,
                relDir: candidate.relDir,
                score: 0,
                contentLine: match.line,
                snippet: match.snippet
            ))
            contentCount += 1
        }
        return hits
    }

    /// Pure-ish content probe for one file (still reads disk; exposed for
    /// tests and callers that want a single-file lookup).
    static func contentMatch(in url: URL, query: String) -> (line: Int, snippet: String)? {
        guard let match = readContentMatch(
            url: url,
            query: query,
            byteBudget: maxContentFileBytes
        ) else { return nil }
        return (match.line, match.snippet)
    }

    private struct ContentMatch {
        let line: Int
        let snippet: String
        let bytesRead: Int
    }

    private static func readContentMatch(url: URL, query: String, byteBudget: Int) -> ContentMatch? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0, size <= byteBudget
        else { return nil }
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        // Binary guard: a NUL byte means this is not a text document.
        if data.contains(0) { return nil }
        guard let text = String(data: data, encoding: .utf8),
              let range = text.range(of: query, options: [.caseInsensitive])
        else { return nil }
        let line = text[..<range.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        let lineStart = text[..<range.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[range.upperBound...].firstIndex(of: "\n") ?? text.endIndex
        let fullLine = String(text[lineStart..<lineEnd])
        let trimmed = fullLine.trimmingCharacters(in: .whitespaces)
        let leading = fullLine.prefix { $0 == " " || $0 == "\t" }.count
        let hitPos = max(0, text.distance(from: lineStart, to: range.lowerBound) - leading)
        let snippet = cropSnippet(trimmed, hitPos: hitPos, queryLength: query.count)
        return ContentMatch(line: line, snippet: snippet, bytesRead: data.count)
    }

    /// Crops one long line around the hit so a result row stays one line.
    static func cropSnippet(_ line: String, hitPos: Int, queryLength: Int, maxLength: Int = 96) -> String {
        let chars = Array(line)
        guard chars.count > maxLength else { return line }
        let start = max(0, hitPos - 28)
        let end = min(chars.count, max(hitPos + queryLength + 40, start + maxLength))
        var out = String(chars[start..<end])
        if start > 0 { out = "… " + out }
        if end < chars.count { out += " …" }
        return out
    }

    /// Off-main walk building the pruned "Docs only" tree: Markdown / HTML
    /// files plus every directory that contains one. Same entry/depth caps as
    /// `scan`, so a huge repo still answers in bounded time.
    static func scanDocs(
        root: URL,
        isHidden: (FileNode) -> Bool = { _ in false },
        isCancelled: () -> Bool = { false }
    ) -> DocScan {
        // Level-parallel walk: each depth lists its directories through
        // `childrenBatch`, then the pruned doc tree is assembled bottom-up
        // from the collected listings (same ordering as the old DFS).
        var rawChildren: [String: [FileNode]] = [:]
        var visited = 0
        var level: [(url: URL, depth: Int)] = [(root, 0)]
        while !level.isEmpty, visited < maxEntries {
            if isCancelled() { return DocScan(tree: [], count: 0) }
            let outcomes = FileTreeLister.childrenBatch(level.map(\.url))
            var next: [(url: URL, depth: Int)] = []
            for (offset, outcome) in outcomes.enumerated() {
                let (dir, depth) = level[offset]
                guard depth < maxDepth, case .success(let raw) = outcome else { continue }
                let children = raw.filter { !isHidden($0) }
                visited += children.count
                rawChildren[dir.path] = children
                guard depth + 1 < maxDepth, visited < maxEntries else { continue }
                for child in children where child.isDirectory && !child.name.hasPrefix(".") {
                    next.append((child.url, depth + 1))
                }
            }
            level = next
        }
        func build(_ path: String) -> [DocNode] {
            var out: [DocNode] = []
            for child in rawChildren[path] ?? [] {
                // Docs-only excludes every dot-prefixed entry (files and
                // directories) — `.env`, `.github`, `.notes` are not docs the
                // user asked to browse.
                if child.name.hasPrefix(".") { continue }
                if child.isDirectory {
                    let kids = build(child.url.path)
                    if !kids.isEmpty { out.append(DocNode(node: child, children: kids)) }
                } else if isDocName(child.name) {
                    out.append(DocNode(node: child, children: []))
                }
            }
            return out
        }
        let tree = build(root.path)
        return DocScan(tree: tree, count: countDocs(tree))
    }

    private static func countDocs(_ nodes: [DocNode]) -> Int {
        nodes.reduce(0) { partial, item in
            partial + (item.node.isDirectory ? countDocs(item.children) : 1)
        }
    }
}
