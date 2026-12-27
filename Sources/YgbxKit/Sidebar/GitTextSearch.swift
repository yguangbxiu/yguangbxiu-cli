import Foundation

/// Fuzzy text matching shared by the History and Changes search bars.
///
/// The query is split on whitespace; every token must match at least one
/// field. A token prefers a contiguous substring hit (so highlights stay
/// readable) and falls back to a case-insensitive subsequence match.
/// Character offsets are positions in `[Character]` so callers can map them
/// straight onto `AttributedString` runs.
enum GitTextSearch {
    static func tokenize(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map { String($0).lowercased() }
    }

    static func fuzzyIndices(_ token: String, in text: String) -> [Int]? {
        let needle = Array(token.lowercased())
        guard !needle.isEmpty else { return [] }
        let hay = Array(text.lowercased())
        if needle.count <= hay.count {
            for start in 0...(hay.count - needle.count) {
                if Array(hay[start..<(start + needle.count)]) == needle {
                    return Array(start..<(start + needle.count))
                }
            }
        }
        var indices: [Int] = []
        var qi = 0
        for (ti, ch) in hay.enumerated() where qi < needle.count {
            if ch == needle[qi] {
                indices.append(ti)
                qi += 1
            }
        }
        return qi == needle.count ? indices : nil
    }

    /// Returns per-field matched character offsets, or `nil` when any token
    /// fails to match every field list.
    static func match(
        query: String,
        fields: [(key: String, text: String)]
    ) -> [String: Set<Int>]? {
        let tokens = tokenize(query)
        if tokens.isEmpty { return [:] }
        var indices: [String: Set<Int>] = [:]
        for token in tokens {
            var hit = false
            for field in fields {
                if let idx = fuzzyIndices(token, in: field.text) {
                    hit = true
                    indices[field.key, default: []].formUnion(idx)
                }
            }
            if !hit { return nil }
        }
        return indices
    }
}
