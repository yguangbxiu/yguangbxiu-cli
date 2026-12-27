import Foundation


/// Path-direct query parsing + matching shared by the Git changes search
/// and the Files panel search: absolute paths (also `~/…`), explicit
/// relative paths (`./…`, any `a/b` path) and plain fuzzy names.
///
/// Pure `Sendable` value: the views parse once per keystroke and the model
/// reuses the same matcher in the background scan.
struct FilePathQuery: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case none
        case path
        case outside
        case fuzzy
    }

    /// Trimmed query as typed (shown in search meta / empty states).
    var raw: String = ""
    var mode: Mode = .none
    /// Repo-relative path for `.path` (no `./`, no trailing slash) or the
    /// processed fuzzy token for `.fuzzy`.
    var relative: String = ""
    /// Absolute form for `.path` (mapped) or `.outside`.
    var absolute: String?
    /// True when an absolute path was mapped into the project root.
    var mapped: Bool = false
    /// Last path component of an outside absolute path — the fallback
    /// "search by file name" term.
    var base: String?

    static let none = FilePathQuery()

    init(
        raw: String = "",
        mode: Mode = .none,
        relative: String = "",
        absolute: String? = nil,
        mapped: Bool = false,
        base: String? = nil
    ) {
        self.raw = raw
        self.mode = mode
        self.relative = relative
        self.absolute = absolute
        self.mapped = mapped
        self.base = base
    }

    static func parse(
        _ rawQuery: String,
        repoRoot: String,
        homeDirectory: String = NSHomeDirectory()
    ) -> FilePathQuery {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }
        var q = trimmed.replacingOccurrences(of: "\\", with: "/")
        while q.contains("//") { q = q.replacingOccurrences(of: "//", with: "/") }
        if q == "~" || q.hasPrefix("~/") {
            q = homeDirectory + String(q.dropFirst())
        }
        if q.hasPrefix("/") {
            let root = repoRoot.hasSuffix("/") ? String(repoRoot.dropLast()) : repoRoot
            if q == root || q == root + "/" {
                return FilePathQuery(raw: trimmed, mode: .path, relative: "", absolute: q, mapped: true)
            }
            if q.hasPrefix(root + "/") {
                var rel = String(q.dropFirst(root.count + 1))
                if rel.hasPrefix("./") { rel = String(rel.dropFirst(2)) }
                while rel.hasSuffix("/") { rel.removeLast() }
                return FilePathQuery(raw: trimmed, mode: .path, relative: rel, absolute: q, mapped: true)
            }
            let base = q.split(separator: "/").last.map(String.init) ?? ""
            return FilePathQuery(raw: trimmed, mode: .outside, relative: "", absolute: q, base: base)
        }
        var body = q
        let dotSlash = body.hasPrefix("./")
        if dotSlash { body = String(body.dropFirst(2)) }
        // Slash presence is checked before trimming a trailing slash so
        // `docs/` is still a path query.
        let hadSlash = dotSlash || body.contains("/")
        while body.hasSuffix("/") { body.removeLast() }
        // `./name` (even a bare directory like `./docs`) is an explicit path.
        if hadSlash {
            return FilePathQuery(raw: trimmed, mode: .path, relative: body)
        }
        return FilePathQuery(raw: trimmed, mode: .fuzzy, relative: body)
    }

    struct PathMatch: Equatable, Sendable {
        var score: Int
        /// Matched character offsets in the full repo-relative path.
        var indices: Set<Int>
    }

    /// Port of the prototype `matchPathQuery`: exact / directory-prefix /
    /// suffix / substring hits first, then segment matching. A single-segment
    /// query only matches a segment that *starts with* it (so `./docs` never
    /// fuzzily matches `SidebarWorkspaceRow.swift`); multi-segment queries
    /// allow a greedy subsequence inside each segment.
    static func matchPath(relativeQuery: String, path: String) -> PathMatch? {
        let q = relativeQuery.lowercased()
        let p = path.lowercased()
        if q.isEmpty { return PathMatch(score: 0, indices: []) }
        let pChars = Array(p)
        let qChars = Array(q)
        let pLen = pChars.count
        let qLen = qChars.count
        func range(_ start: Int, _ len: Int) -> Set<Int> {
            guard len > 0 else { return [] }
            return Set(start..<(start + len))
        }
        if p == q { return PathMatch(score: 1000, indices: range(0, pLen)) }
        if p.hasSuffix("/" + q) { return PathMatch(score: 900, indices: range(pLen - qLen, qLen)) }
        if p.hasPrefix(q + "/") { return PathMatch(score: 840, indices: range(0, qLen)) }
        if p.hasPrefix(q) { return PathMatch(score: 800, indices: range(0, qLen)) }
        if let r = p.range(of: q) {
            let start = p.distance(from: p.startIndex, to: r.lowerBound)
            return PathMatch(score: 720, indices: range(start, qLen))
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var bounds: [(seg: String, start: Int)] = []
        var offset = 0
        for seg in segments {
            bounds.append((seg, offset))
            offset += seg.count + 1
        }
        let qSegs = q.split(separator: "/").map(String.init)
        if qSegs.count == 1 {
            let needle = qSegs[0]
            guard let hit = bounds.first(where: { $0.seg.lowercased().hasPrefix(needle) }) else { return nil }
            let score = 760 + (hit.seg.count == needle.count ? 15 : 0) - path.count
            return PathMatch(score: score, indices: range(hit.start, needle.count))
        }
        var indices = Set<Int>()
        var qi = 0
        var pi = 0
        var score = 0
        while qi < qSegs.count {
            var matched = false
            while pi < bounds.count {
                let bound = bounds[pi]
                if let sub = fuzzySubsequence(qSegs[qi], in: bound.seg) {
                    for i in sub { indices.insert(bound.start + i) }
                    score += 40 + (sub.first == 0 ? 20 : 0) + (sub.count == bound.seg.count ? 15 : 0)
                    pi += 1
                    qi += 1
                    matched = true
                    break
                }
                pi += 1
            }
            if !matched { return nil }
        }
        return PathMatch(score: score - path.count, indices: indices)
    }

    /// Greedy left-to-right subsequence offsets in `text` (prefers a
    /// contiguous substring when present), case-insensitive.
    private static func fuzzySubsequence(_ needle: String, in text: String) -> [Int]? {
        let q = Array(needle.lowercased())
        let hay = Array(text.lowercased())
        guard !q.isEmpty else { return [] }
        if q.count <= hay.count {
            for start in 0...(hay.count - q.count) where Array(hay[start..<(start + q.count)]) == q {
                return Array(start..<(start + q.count))
            }
        }
        var indices: [Int] = []
        var qi = 0
        for (i, ch) in hay.enumerated() where qi < q.count {
            if ch == q[qi] {
                indices.append(i)
                qi += 1
            }
        }
        return qi == q.count ? indices : nil
    }
}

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
        /// Character offsets into the full repo-relative path for a
        /// path-direct hit (`nil` for fuzzy name / content hits).
        let pathIndices: Set<Int>?
        var id: String { node.url.path }
        var isContentMatch: Bool { contentLine != nil }

        init(
            node: FileNode,
            relDir: String,
            score: Int,
            contentLine: Int? = nil,
            snippet: String? = nil,
            pathIndices: Set<Int>? = nil
        ) {
            self.node = node
            self.relDir = relDir
            self.score = score
            self.contentLine = contentLine
            self.snippet = snippet
            self.pathIndices = pathIndices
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
        let pathInfo = FilePathQuery.parse(q, repoRoot: root.standardizedFileURL.path)
        if pathInfo.mode == .outside { return [] }
        if pathInfo.mode == .path {
            return scanPath(
                root: root,
                relativeQuery: pathInfo.relative,
                docsOnly: docsOnly,
                isHidden: isHidden,
                isCancelled: isCancelled
            )
        }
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

    /// Bounded tree walk for a path-direct query: matches each file's full
    /// repo-relative path through `FilePathQuery.matchPath` (name, directory
    /// prefix, `./…`, absolute-mapped paths). Content is never scanned.
    static func scanPath(
        root: URL,
        relativeQuery: String,
        docsOnly: Bool = false,
        isHidden: (FileNode) -> Bool = { _ in false },
        isCancelled: () -> Bool = { false }
    ) -> [Hit] {
        var collected: [Hit] = []
        var visited = 0
        var stack: [(URL, String, Int)] = [(root, "", 0)]
        while let (dir, rel, depth) = stack.popLast() {
            if isCancelled() { return [] }
            guard depth < maxDepth, visited < maxEntries else { continue }
            guard let children = try? FileTreeLister.children(of: dir) else { continue }
            visited += children.count
            for child in children {
                if isHidden(child) { continue }
                if docsOnly && child.name.hasPrefix(".") { continue }
                let childRel = rel.isEmpty ? child.name : rel + "/" + child.name
                if child.isDirectory {
                    stack.append((child.url, childRel, depth + 1))
                    continue
                }
                if docsOnly && !isDocName(child.name) { continue }
                guard let match = FilePathQuery.matchPath(relativeQuery: relativeQuery, path: childRel) else { continue }
                collected.append(Hit(
                    node: child,
                    relDir: rel,
                    score: match.score,
                    pathIndices: match.indices
                ))
            }
        }
        collected.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.node.name.localizedStandardCompare(rhs.node.name) == .orderedAscending
        }
        return Array(collected.prefix(maxHits))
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
