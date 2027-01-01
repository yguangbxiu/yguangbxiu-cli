import XCTest
@testable import YgbxKit

final class WindowVisibilityRulesTests: XCTestCase {
    private func visible(
        hasWindow: Bool = true,
        hidden: Bool = false,
        windowIsVisible: Bool = true,
        miniaturized: Bool = false,
        appHidden: Bool = false,
        occlusionVisible: Bool = true,
        reportedVisible: Bool = true
    ) -> Bool {
        WindowVisibilityRules.isVisible(
            hasWindow: hasWindow,
            isHiddenOrHasHiddenAncestor: hidden,
            windowIsVisible: windowIsVisible,
            isMiniaturized: miniaturized,
            appHidden: appHidden,
            occlusionVisible: occlusionVisible,
            hasReportedVisibleOcclusion: reportedVisible
        )
    }

    func testOnScreenWindowIsVisible() {
        XCTAssertTrue(visible())
    }

    func testNoWindowIsNotVisible() {
        XCTAssertFalse(visible(hasWindow: false))
    }

    func testHiddenOrderedOutMiniaturizedOrAppHiddenAreNotVisible() {
        XCTAssertFalse(visible(hidden: true))
        XCTAssertFalse(visible(windowIsVisible: false))
        XCTAssertFalse(visible(miniaturized: true))
        XCTAssertFalse(visible(appHidden: true))
    }

    func testFullyOccludedWindowIsNotVisibleOnceItReportedVisible() {
        XCTAssertFalse(visible(occlusionVisible: false, reportedVisible: true))
    }

    func testHostThatNeverReportedVisibleIsTreatedAsVisible() {
        // Tests / CLI launches may never report `.visible`; must not freeze.
        XCTAssertTrue(visible(occlusionVisible: false, reportedVisible: false))
    }

    func testOcclusionVisibleCountsAsReportedVisible() {
        // Passing occlusionVisible=true is enough regardless of the prior flag.
        XCTAssertTrue(visible(occlusionVisible: true, reportedVisible: false))
    }
}
