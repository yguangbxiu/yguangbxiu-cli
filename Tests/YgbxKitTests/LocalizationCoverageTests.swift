import XCTest

/// The translation table's contract, checked against the code that reads it.
///
/// Three failures are invisible in review and only show up as wrong-language
/// UI at runtime, so they get a test instead:
///
///  1. **A key nobody translated.** `String(localized:)` falls back to the key,
///     so the Chinese build silently prints English. This is how the
///     "import your ghostty config" alert lost its translation: the key was
///     renamed to `…into ygbx?` and the table still said `…into yguangbxiu-cli?`.
///  2. **A duplicate key.** `.strings` has no "last one wins" guarantee worth
///     relying on, and two entries for one key mean one context silently reads
///     the other's wording (`Remove` was both 移除 and 删除).
///  3. **A placeholder that does not match.** A `%d` translated to `%@` is a
///     garbled line at best and a crash at worst, and it type-checks fine.
///
/// The source tree is read directly (not the runtime bundle): `Bundle.main`
/// under xctest is the test runner, and the checked-in files are what ship.
final class LocalizationCoverageTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // YgbxKitTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
    }

    private var sourcesDir: URL { repoRoot.appendingPathComponent("Sources") }

    private var chineseTable: URL {
        repoRoot.appendingPathComponent("Sources/YgbxKit/Resources/zh-Hans.lproj/Localizable.strings")
    }

    // MARK: - Parsing

    /// `"key" = "value";` — enough of the format for a table this repo keeps by
    /// hand (no comments inside values, no line continuations).
    private static func parseTable(_ text: String) -> [(key: String, value: String)] {
        var out: [(String, String)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\""), trimmed.hasSuffix(";") else { continue }
            let parts = trimmed.dropLast().components(separatedBy: "\" = \"")
            guard parts.count == 2 else { continue }
            out.append((String(parts[0].dropFirst()), parts[1]))
        }
        return out
    }

    /// Every `String(localized: "…", bundle: .ygbxResources)` and
    /// `Text("…", bundle: .ygbxResources)` in the target.
    private static func keysUsedInCode() throws -> [String: String] {
        var used: [String: String] = [:]
        let patterns = [
            #"String\(\s*localized:\s*"((?:[^"\\]|\\.)*)""#,
            #"Text\(\s*"((?:[^"\\]|\\.)*)"\s*,\s*bundle:\s*\.ygbxResources"#,
        ]
        let regexes = try patterns.map { try NSRegularExpression(pattern: $0) }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // YgbxKitTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("Sources")
        guard let files = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil
        ) else { return used }
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let range = NSRange(location: 0, length: (text as NSString).length)
            for regex in regexes {
                for match in regex.matches(in: text, range: range) where match.numberOfRanges > 1 {
                    let key = (text as NSString).substring(with: match.range(at: 1))
                    used[key] = url.lastPathComponent
                }
            }
        }
        return used
    }

    private static func formatSpecifiers(_ text: String) -> [String] {
        let pattern = try! NSRegularExpression(
            pattern: #"%(?:\d+\$)?[-+ #0]*[\d.]*(?:ll|l|h|hh|z|t|j)?[@dfsu]"#
        )
        let range = NSRange(location: 0, length: (text as NSString).length)
        return pattern.matches(in: text, range: range).map {
            (text as NSString).substring(with: $0.range)
        }
    }

    // MARK: - Tests

    func testEveryKeyInCodeHasAChineseTranslation() throws {
        let table = try String(contentsOf: chineseTable, encoding: .utf8)
        let known = Set(Self.parseTable(table).map(\.key))
        XCTAssertGreaterThan(known.count, 100, "the table failed to parse — this test would vacuously pass")

        let used = try Self.keysUsedInCode()
        XCTAssertGreaterThan(used.count, 100, "the source scan failed — no keys found")

        let missing = used.keys.filter { !known.contains($0) }.sorted()
        XCTAssertTrue(
            missing.isEmpty,
            "no Chinese for: " + missing.map { "\($0) (\(used[$0] ?? "?"))" }.joined(separator: ", ")
        )
    }

    func testNoDuplicateKeysInTheChineseTable() throws {
        let table = try String(contentsOf: chineseTable, encoding: .utf8)
        var seen = Set<String>()
        var duplicates: [String] = []
        for entry in Self.parseTable(table) {
            if !seen.insert(entry.key).inserted { duplicates.append(entry.key) }
        }
        XCTAssertTrue(duplicates.isEmpty, "duplicate keys: \(duplicates.joined(separator: ", "))")
    }

    /// A value must carry exactly the placeholders its key carries — `%d` in the
    /// key and `%@` in the value is a garbled row, not a compile error.
    func testChineseValuesKeepTheKeysPlaceholders() throws {
        let table = try String(contentsOf: chineseTable, encoding: .utf8)
        var mismatched: [String] = []
        for entry in Self.parseTable(table) {
            let keySpecs = Self.formatSpecifiers(entry.key).sorted()
            let valueSpecs = Self.formatSpecifiers(entry.value).sorted()
            if keySpecs != valueSpecs {
                mismatched.append("\(entry.key) → \(entry.value)")
            }
        }
        XCTAssertTrue(mismatched.isEmpty, "placeholder mismatch: \(mismatched.joined(separator: " | "))")
    }

    /// The English table only holds keys whose English text differs from the
    /// key itself, so a duplicate there is doubly wrong: one entry has to be
    /// stale.
    func testEnglishTableHasNoDuplicateKeys() throws {
        let url = repoRoot.appendingPathComponent("Sources/YgbxKit/Resources/en.lproj/Localizable.strings")
        let table = try String(contentsOf: url, encoding: .utf8)
        var seen = Set<String>()
        var duplicates: [String] = []
        for entry in Self.parseTable(table) {
            if !seen.insert(entry.key).inserted { duplicates.append(entry.key) }
        }
        XCTAssertTrue(duplicates.isEmpty, "duplicate keys: \(duplicates.joined(separator: ", "))")
    }
}
