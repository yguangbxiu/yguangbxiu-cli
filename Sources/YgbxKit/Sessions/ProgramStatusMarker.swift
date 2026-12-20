import Darwin
import Foundation

/// OSC 7501 Program Status Protocol — a public, declarative status protocol
/// (`https://www.superlogical.com/rex/docs/build/program-status`) implemented
/// by dsh-tui (on by default when stdout is a TTY), Gradle, Tuist, opentui and
/// others. Unlike the private OSC 21337 tab-status, this needs no opt-in env
/// var and carries a richer state machine: idle / working / blocked / done /
/// error. `blocked` is exactly the "waiting on the user" state the byte stream
/// cannot infer — dsh-tui emits it when its ABCD questionnaire is up.
///
/// Wire shape (from dsh-tui's `programStatus()`):
///   ESC ] 7501 ; state=blocked:app=dsh-tui:kind=question:msg=<base64> ESC \
/// Fields are `key=value` pairs separated by `:` (NOT `;` — that is 21337).
/// `msg` / `title` are base64 of single-line, control-free UTF-8. `kind` is
/// only legal on `blocked` (permission / question / auth). ST (ESC \) is the
/// normal terminator; BEL is accepted too.
///
/// libghostty has no action for 7501, so `ghostty_pty_tee_cb` hands us the raw
/// stream before the VT parser eats it and this type recovers the signal —
/// zero vendor changes, zero CLI changes.
///
/// The byte stream is not a trust boundary: any program can print this OSC.
/// Parsing is bounded (payload cap, decoded-text cap, no control characters
/// reaching SwiftUI), and an unknown state is ignored rather than shown.
enum ProgramStatusMarker {
    static let oscCode = 7501

    /// Protocol cap is 4096 bytes for the whole sequence. Keeping the same
    /// bound on the payload alone is generous and stops a unterminated
    /// malicious sequence from growing without limit.
    static let maxPayloadBytes = 4096

    /// Cap on decoded free text (the protocol allows 2048 for `msg`); we keep
    /// less because ygbx only surfaces a one-line hint, never a wall of text.
    static let maxDecodedTextBytes = 512

    /// Why a program is blocked on the user. Kept as a value so the UI can
    /// distinguish "needs approval" from "answer my question" later without
    /// re-parsing; today all three map to `.attention`.
    enum BlockKind: Equatable {
        case permission
        case question
        case auth
    }

    /// The semantic state a program declares. Deliberately NOT
    /// `SessionActivityState`: a declaration is weaker than a hook event and
    /// stronger than CPU observation, so it needs its own slot in the merge.
    enum Phase: Equatable {
        case idle
        case working
        case blocked(kind: BlockKind?)
        case done
        case error
    }

    /// A complete parsed status update. `nil` phase = the program cleared its
    /// declaration (`state=clear`) and observation should take over again.
    /// `message` is the decoded one-line prompt for a `blocked` state, if any.
    struct Update: Equatable {
        let phase: Phase?
        let message: String?
    }

    // MARK: - Incremental decoding

    /// Stateful decoder for a byte stream that may split an OSC across several
    /// PTY reads (and may interleave other escapes). Fed by the IO thread;
    /// owns no shared state beyond itself, so one instance per surface is enough.
    struct Decoder {
        private enum State {
            case ground
            case esc            // after ESC — waiting for ']' to start an OSC
            case osc            // after ESC ] — collecting a command number
            case payload
            case oscEscape      // after ESC inside payload (ST = ESC \)
        }

        private var state: State = .ground
        private var digits = [UInt8]()
        private var payload = [UInt8]()

        /// Feed one chunk; returns every complete program-status update found
        /// in it, in stream order. Incomplete sequences are held for the next call.
        mutating func feed(_ bytes: UnsafeRawBufferPointer) -> [Update] {
            var updates = [Update]()
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return updates }
            var index = 0
            while index < bytes.count {
                if case .ground = state {
                    // Fast path: in the ground state only ESC changes state,
                    // so skip ordinary output runs with `memchr` instead of a
                    // Swift state-machine step per byte on every PTY read.
                    let cursor = base.advanced(by: index)
                    let remaining = bytes.count - index
                    guard let hit = memchr(cursor, Int32(0x1B), remaining) else {
                        return updates
                    }
                    let offset = cursor.distance(to: UnsafeRawPointer(hit))
                    consume(0x1B, into: &updates)
                    index += offset + 1
                    continue
                }
                consume(bytes[index], into: &updates)
                index += 1
            }
            return updates
        }

        /// Convenience for tests and non-PTY callers.
        mutating func feed(_ bytes: [UInt8]) -> [Update] {
            bytes.withUnsafeBytes { feed($0) }
        }

        private mutating func consume(_ byte: UInt8, into updates: inout [Update]) {
            switch state {
            case .ground:
                if byte == 0x1B { state = .esc }

            case .esc:
                if byte == 0x5D {                           // ']' — OSC starts
                    digits.removeAll(keepingCapacity: true)
                    state = .osc
                } else if byte == 0x1B {
                    state = .esc                            // consecutive ESC
                } else {
                    state = .ground                         // e.g. CSI — not our OSC
                }

            case .osc:
                if byte >= 0x30 && byte <= 0x39 {           // 0-9
                    if digits.count <= 8 { digits.append(byte) } else { state = .ground }
                } else if byte == 0x3B {                    // ';' — digits done
                    if Int(String(decoding: digits, as: UTF8.self)) == ProgramStatusMarker.oscCode {
                        payload.removeAll(keepingCapacity: true)
                        state = .payload
                    } else {
                        state = .ground                     // some other OSC — ignore
                    }
                } else if byte == 0x1B {
                    state = .esc
                } else {
                    state = .ground
                }

            case .payload:
                if byte == 0x07 {                           // BEL terminator
                    if let update = parsePayload(payload) { updates.append(update) }
                    state = .ground
                } else if byte == 0x1B {
                    state = .oscEscape
                } else if payload.count < ProgramStatusMarker.maxPayloadBytes {
                    payload.append(byte)
                } else {
                    state = .ground                         // oversized — drop
                }

            case .oscEscape:
                if byte == 0x5C {                           // '\' — ST terminator
                    if let update = parsePayload(payload) { updates.append(update) }
                }
                state = .ground
            }
        }
    }

    /// Decode `key=value:key=value` (colon-separated!) and map `state` /
    /// `kind` to a phase. `msg` is base64-decoded into a bounded one-liner.
    static func parsePayload(_ bytes: [UInt8]) -> Update? {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        var fields: [String: String] = [:]
        for part in text.split(separator: ":", omittingEmptySubsequences: false) {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = String(part[part.startIndex..<eq])
            let value = String(part[part.index(after: eq)...])
            fields[key] = value
        }
        guard let raw = fields["state"] else { return nil }

        let phase: Phase?
        switch raw {
        case "idle":         phase = .idle
        case "working":      phase = .working
        case "blocked":
            var kind: BlockKind?
            switch fields["kind"] {
            case "permission": kind = .permission
            case "question":   kind = .question
            case "auth":       kind = .auth
            default:           kind = nil
            }
            phase = .blocked(kind: kind)
        case "done":         phase = .done
        case "error":        phase = .error
        case "clear":        phase = nil
        default:             return nil                     // unknown state — ignore
        }

        var message: String?
        if let encoded = fields["msg"],
           let data = Data(base64Encoded: encoded),
           !data.isEmpty {
            // Sanitize: strip controls so a malicious OSC can't smuggle
            // escape sequences / newlines into a SwiftUI Text.
            let clean = String(decoding: data.prefix(maxDecodedTextBytes), as: UTF8.self)
                .filter { $0 == "\n" || $0 == "\t" || ($0 >= " " && $0 != "\u{7F}") }
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { message = clean }
        }

        return Update(phase: phase, message: message)
    }
}
