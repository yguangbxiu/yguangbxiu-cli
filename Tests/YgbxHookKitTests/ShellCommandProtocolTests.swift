import XCTest
import YgbxHookKit

final class ShellCommandProtocolTests: XCTestCase {
    func testCommandNormalizationRejectsControlsAndOversizedUTF8() {
        XCTAssertEqual(YgbxHookKit.normalizedShellCommand("git switch '中文'\r"), "git switch '中文'")
        for command in ["", "\r", "nvm use v22\nexit", "nvm\0use", "\u{1B}evil", String(repeating: "a", count: 4097), String(repeating: "中", count: 1366)] {
            XCTAssertNil(YgbxHookKit.normalizedShellCommand(command))
        }
    }

    func testRequestCarriesSessionAndShellIdentity() throws {
        let id = UUID()
        let request = YgbxShellCommandRequest(surface: id, shellPID: 123)
        let line = try XCTUnwrap(YgbxCLIProtocol.encodeLine(request))
        let decoded = try XCTUnwrap(YgbxCLIProtocol.decodeLine(YgbxShellCommandRequest.self, from: line))
        XCTAssertEqual(decoded.kind, "shellCommand")
        XCTAssertEqual(decoded.surface, id)
        XCTAssertEqual(decoded.shellPID, 123)
    }
}
