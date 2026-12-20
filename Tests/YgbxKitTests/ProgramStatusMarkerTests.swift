import Foundation
import Testing
@testable import YgbxKit

@Suite struct ProgramStatusMarkerTests {
    /// The exact shape dsh-tui's `programStatus()` emits: colon-separated
    /// key=value pairs, ST-terminated. `msg` is base64 of a one-line prompt.
    private func sequence(_ body: String) -> [UInt8] {
        Array("\u{1B}]7501;\(body)\u{1B}\\".utf8)
    }

    private func b64(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    // MARK: - State mapping

    @Test func decodesIdleAndWorking() {
        var decoder = ProgramStatusMarker.Decoder()
        #expect(decoder.feed(sequence("state=idle:app=dsh-tui")) == [.init(phase: .idle, message: nil)])
        #expect(decoder.feed(sequence("state=working:app=dsh-tui")) == [.init(phase: .working, message: nil)])
    }

    @Test func decodesBlockedQuestionWithDecodedMessage() {
        // The exact ABCD-questionnaire report: blocked / question / base64 msg.
        let msg = b64("等待回答：选择哪种方案？")
        var decoder = ProgramStatusMarker.Decoder()
        let updates = decoder.feed(sequence("state=blocked:app=dsh-tui:kind=question:msg=\(msg)"))
        #expect(updates == [.init(phase: .blocked(kind: .question), message: "等待回答：选择哪种方案？")])
    }

    @Test func decodesBlockedPermissionAndAuth() {
        var decoder = ProgramStatusMarker.Decoder()
        let permission = decoder.feed(sequence("state=blocked:kind=permission:msg=\(b64("等待授权：rm -rf"))"))
        #expect(permission == [.init(phase: .blocked(kind: .permission), message: "等待授权：rm -rf")])
        let auth = decoder.feed(sequence("state=blocked:kind=auth"))
        #expect(auth == [.init(phase: .blocked(kind: .auth), message: nil)])
    }

    @Test func blockedWithoutKindStillMapsToAttention() {
        var decoder = ProgramStatusMarker.Decoder()
        #expect(decoder.feed(sequence("state=blocked:app=dsh-tui")) == [.init(phase: .blocked(kind: nil), message: nil)])
    }

    @Test func decodesDoneErrorAndClear() {
        var decoder = ProgramStatusMarker.Decoder()
        #expect(decoder.feed(sequence("state=done:app=dsh-tui")) == [.init(phase: .done, message: nil)])
        #expect(decoder.feed(sequence("state=error:app=dsh-tui")) == [.init(phase: .error, message: nil)])
        #expect(decoder.feed(sequence("state=clear:app=dsh-tui")) == [.init(phase: nil, message: nil)])
    }

    // MARK: - Wire robustness

    @Test func belTerminatorIsAccepted() {
        var decoder = ProgramStatusMarker.Decoder()
        let bytes = Array("\u{1B}]7501;state=working\u{7}".utf8)
        #expect(decoder.feed(bytes) == [.init(phase: .working, message: nil)])
    }

    @Test func survivesChunkBoundariesAnywhere() {
        let bytes = sequence("state=blocked:kind=question:msg=\(b64("等待回答：A / B / C / D"))")
        let expected = ProgramStatusMarker.Update(phase: .blocked(kind: .question), message: "等待回答：A / B / C / D")
        for split in 0...bytes.count {
            var decoder = ProgramStatusMarker.Decoder()
            var updates = decoder.feed(Array(bytes[..<split]))
            updates += decoder.feed(Array(bytes[split...]))
            #expect(updates == [expected], "split at \(split)")
        }
    }

    @Test func multipleUpdatesInOneChunkStayOrdered() {
        var decoder = ProgramStatusMarker.Decoder()
        let bytes = sequence("state=working") + sequence("state=blocked:kind=permission") + sequence("state=done")
        #expect(decoder.feed(bytes) == [
            .init(phase: .working, message: nil),
            .init(phase: .blocked(kind: .permission), message: nil),
            .init(phase: .done, message: nil),
        ])
    }

    @Test func otherOscSequencesAnd21337AreIgnored() {
        var decoder = ProgramStatusMarker.Decoder()
        let noise = Array("\u{1B}]2;ygbx-command:npm test\u{7}\u{1B}]21337;status=Working\u{7}".utf8)
        #expect(decoder.feed(noise).isEmpty)
        #expect(decoder.feed(sequence("state=blocked:kind=question")) == [.init(phase: .blocked(kind: .question), message: nil)])
    }

    @Test func unknownStateAndMalformedAreIgnored() {
        var decoder = ProgramStatusMarker.Decoder()
        #expect(decoder.feed(sequence("state=bogus")).isEmpty)
        #expect(decoder.feed(sequence("app=dsh-tui")).isEmpty)  // no state field
        let partial = Array("\u{1B}]7501;state=blocked".utf8)
        var incomplete = ProgramStatusMarker.Decoder()
        #expect(incomplete.feed(partial).isEmpty)
    }

    @Test func numericCodeMustBeExact() {
        var decoder = ProgramStatusMarker.Decoder()
        let near = Array("\u{1B}]75010;state=working\u{1B}\\\u{1B}]750;state=working\u{1B}\\".utf8)
        #expect(decoder.feed(near).isEmpty)
    }

    @Test func controlCharactersInMessageAreStripped() {
        var decoder = ProgramStatusMarker.Decoder()
        // A malicious OSC smuggling ESC + newline into msg must not pass through.
        let raw = "等待\n授权\u{1B}[31mred"
        #expect(decoder.feed(sequence("state=blocked:kind=permission:msg=\(b64(raw))")) ==
                [.init(phase: .blocked(kind: .permission), message: "等待 授权[31mred")])
    }

    @Test func oversizedPayloadIsDropped() {
        var decoder = ProgramStatusMarker.Decoder()
        var bytes = Array("\u{1B}]7501;state=blocked:msg=".utf8)
        bytes += Array(repeating: UInt8(ascii: "x"), count: ProgramStatusMarker.maxPayloadBytes + 1)
        bytes += Array("\u{1B}\\".utf8)
        #expect(decoder.feed(bytes).isEmpty)
        // Decoder returned to ground — a following valid sequence still works.
        #expect(decoder.feed(sequence("state=working")) == [.init(phase: .working, message: nil)])
    }

    @Test func plainTextPrefixIsSkippedWithoutLosingAFollowingSequence() {
        var decoder = ProgramStatusMarker.Decoder()
        let plain = Array(repeating: UInt8(ascii: "a"), count: 200_000)
        #expect(decoder.feed(plain).isEmpty)
        #expect(decoder.feed(sequence("state=working")) == [.init(phase: .working, message: nil)])

        var combined = ProgramStatusMarker.Decoder()
        #expect(combined.feed(plain + sequence("state=idle")) == [.init(phase: .idle, message: nil)])
    }
}
