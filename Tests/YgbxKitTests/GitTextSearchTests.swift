import XCTest
@testable import YgbxKit

final class GitTextSearchTests: XCTestCase {
    func testContiguousHitIsPreferredOverEarlierScatteredSubsequence() {
        // "swift" appears contiguously at the end; the earlier "s" in History
        // must not steal the highlight.
        let idx = GitTextSearch.fuzzyIndices("swift", in: "GitHistoryModel.swift")
        XCTAssertEqual(idx, Array(16..<21))
    }

    func testSubsequenceFallbackMatchesSkippedCharacters() {
        let idx = GitTextSearch.fuzzyIndices("gsw", in: "GitHistoryModel.swift")
        XCTAssertNotNil(idx)
        XCTAssertEqual(idx?.count, 3)
    }

    func testMatchRequiresEveryTokenToHitSomeField() {
        let fields = [
            (key: "base", text: "GitWorkspaceView.swift"),
            (key: "dir", text: "Sources/YgbxKit/Sidebar"),
        ]
        XCTAssertNotNil(GitTextSearch.match(query: "sidebar swift", fields: fields))
        XCTAssertNotNil(GitTextSearch.match(query: "git view", fields: fields))
        XCTAssertNil(GitTextSearch.match(query: "sidebar model", fields: fields))
        XCTAssertEqual(GitTextSearch.match(query: "  ", fields: fields)?.isEmpty, true)
    }

    func testMatchCollectsPerFieldIndicesAndIsCaseInsensitive() {
        let fields = [
            (key: "subject", text: "Fix Sidebar"),
            (key: "author", text: "WangHao01"),
        ]
        let match = GitTextSearch.match(query: "WANG", fields: fields)
        XCTAssertNotNil(match)
        XCTAssertEqual(match?["author"], Set(0..<4))
        XCTAssertNil(match?["subject"])
        XCTAssertNil(GitTextSearch.match(query: "zzz", fields: fields))
    }

    func testTokenizeSplitsWhitespaceAndLowercases() {
        XCTAssertEqual(GitTextSearch.tokenize("  Git   Search\tNow "), ["git", "search", "now"])
        XCTAssertEqual(GitTextSearch.tokenize("   "), [])
    }
}
