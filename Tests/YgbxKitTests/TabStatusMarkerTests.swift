import Foundation
import Testing
@testable import YgbxKit

@Suite struct TabStatusMarkerTests {
    /// The exact sequence dsh-tui's `tabStatus()` emits for its three presets.
    private func sequence(_ status: String) -> [UInt8] {
        Array("\u{1B}]21337;indicator=#00D75F;status=\(status);status-color=#888888\u{7}".utf8)
    }

    @Test func decodesWorkingPreset() {
        var decoder = TabStatusMarker.Decoder()
        let updates = decoder.feed(sequence("Working…"))
        #expect(updates == [.init(phase: .working)])
    }

    @Test func decodesIdleAndWaitingPresets() {
        var idle = TabStatusMarker.Decoder()
        #expect(idle.feed(sequence("Idle")) == [.init(phase: .idle)])
        var waiting = TabStatusMarker.Decoder()
        #expect(waiting.feed(sequence("Waiting")) == [.init(phase: .waiting)])
    }

    @Test func clearSequenceYieldsNilPhase() {
        // dsh-tui's CLEAR_TAB_STATUS on exit.
        let clear = Array("\u{1B}]21337;indicator=;status=;status-color=\u{7}".utf8)
        var decoder = TabStatusMarker.Decoder()
        #expect(decoder.feed(clear) == [.init(phase: nil)])
    }

    @Test func stTerminatorIsAccepted() {
        let st = Array("\u{1B}]21337;status=Working\u{1B}\\".utf8)
        var decoder = TabStatusMarker.Decoder()
        #expect(decoder.feed(st) == [.init(phase: .working)])
    }

    @Test func survivesChunkBoundariesAnywhere() {
        // Split at every possible byte offset and assert the update still lands.
        let bytes = sequence("Working…")
        for split in 0...bytes.count {
            var decoder = TabStatusMarker.Decoder()
            var updates = decoder.feed(Array(bytes[..<split]))
            updates += decoder.feed(Array(bytes[split...]))
            #expect(updates == [.init(phase: .working)], "split at \(split)")
        }
    }

    @Test func multipleUpdatesInOneChunkStayOrdered() {
        var decoder = TabStatusMarker.Decoder()
        let bytes = sequence("Working") + sequence("Waiting") + sequence("Idle")
        #expect(decoder.feed(bytes) == [
            .init(phase: .working), .init(phase: .waiting), .init(phase: .idle)
        ])
    }

    @Test func otherOscSequencesAreIgnored() {
        var decoder = TabStatusMarker.Decoder()
        let noise = Array("\u{1B}]2;ygbx-command:npm test\u{7}\u{1B}]7;file:///tmp\u{7}".utf8)
        #expect(decoder.feed(noise).isEmpty)
        // A real status right after still decodes — state machine recovered.
        #expect(decoder.feed(sequence("Waiting")) == [.init(phase: .waiting)])
    }

    @Test func escapedSemicolonInStatusIsHandled() {
        // `\;` inside a value must not split the pair. Unknown status → nil.
        let bytes = Array("\u{1B}]21337;status=foo\\;bar\u{7}".utf8)
        var decoder = TabStatusMarker.Decoder()
        #expect(decoder.feed(bytes) == [.init(phase: nil)])
    }

    @Test func unknownOrMalformedStatusIsIgnored() {
        var bogus = TabStatusMarker.Decoder()
        #expect(bogus.feed(sequence("Bogus")) == [.init(phase: nil)])
        // No terminator at all: nothing emitted, decoder holds the partial.
        let partial = Array("\u{1B}]21337;status=Working".utf8)
        var incomplete = TabStatusMarker.Decoder()
        #expect(incomplete.feed(partial).isEmpty)
    }

    @Test func numericCodeMustBeExact() {
        // 213370 / 2133 must not match.
        let near = Array("\u{1B}]213370;status=Working\u{7}\u{1B}]2133;status=Working\u{7}".utf8)
        var decoder = TabStatusMarker.Decoder()
        #expect(decoder.feed(near).isEmpty)
    }

    @Test func oversizedPayloadIsDropped() {
        var decoder = TabStatusMarker.Decoder()
        var bytes = Array("\u{1B}]21337;status=".utf8)
        bytes += Array(repeating: UInt8(ascii: "x"), count: TabStatusMarker.maxPayloadBytes + 1)
        bytes.append(0x07)
        #expect(decoder.feed(bytes).isEmpty)
        // Decoder returned to ground — a following valid sequence still works.
        #expect(decoder.feed(sequence("Idle")) == [.init(phase: .idle)])
    }

    @Test func plainTextPrefixIsSkippedWithoutLosingAFollowingSequence() {
        var decoder = TabStatusMarker.Decoder()
        let plain = Array(repeating: UInt8(ascii: "a"), count: 200_000)
        #expect(decoder.feed(plain).isEmpty)
        #expect(decoder.feed(sequence("Working")) == [.init(phase: .working)])

        var combined = TabStatusMarker.Decoder()
        #expect(combined.feed(plain + sequence("Idle")) == [.init(phase: .idle)])
    }
}
