import XCTest
@testable import YgbxKit

final class FileTypeTintTests: XCTestCase {
    func testCategoriesCoverRepresentativeExtensions() {
        XCTAssertEqual(FileTypeTint.category(forName: "Main.swift"), "code")
        XCTAssertEqual(FileTypeTint.category(forName: "package.json"), "code")
        XCTAssertEqual(FileTypeTint.category(forName: "README.md"), "docs")
        XCTAssertEqual(FileTypeTint.category(forName: "Localizable.strings"), "docs")
        XCTAssertEqual(FileTypeTint.category(forName: "index.html"), "markup")
        XCTAssertEqual(FileTypeTint.category(forName: "app.css"), "markup")
        XCTAssertEqual(FileTypeTint.category(forName: "logo.PNG"), "images")
    }

    func testUnknownAndExtensionlessFilesHaveNoTint() {
        XCTAssertNil(FileTypeTint.category(forName: "Makefile"))
        XCTAssertNil(FileTypeTint.category(forName: "notes"))
        XCTAssertNil(FileTypeTint.category(forName: "archive.xyz"))
    }
}
