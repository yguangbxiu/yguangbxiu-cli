import XCTest
@testable import YgbxKit

/// The archive's "real work only" gate. Navigation and printing commands must
/// not count; compound lines count if any segment does real work.
final class CommandMeaningfulnessTests: XCTestCase {
    func testNavigationAndPrintingDoNotCount() {
        XCTAssertFalse(CommandMeaningfulness.isMeaningful(nil))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful(""))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful("cd ~/code"))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful("  cd ..  "))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful("ls -la"))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful("pwd && ls && clear"))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful("echo hello"))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful("export FOO=1"))
        XCTAssertFalse(CommandMeaningfulness.isMeaningful("history | tail -20"))
    }

    func testRealWorkCounts() {
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("git status"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("npm test"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("mkdir build"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("vim Package.swift"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("claude"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("cd repo && swift build"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("cd repo && ls && npm test"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("FOO=1 git commit -m x"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("sudo rm -rf .build"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("/usr/local/bin/git status"))
        XCTAssertTrue(CommandMeaningfulness.isMeaningful("time swift test"))
    }
}
