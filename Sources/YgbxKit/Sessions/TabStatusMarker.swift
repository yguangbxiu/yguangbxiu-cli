import Darwin
import Foundation

/// OSC 21337 tab-status: an agent *declares* its own working phase straight to
/// the terminal, no hook socket and no agent update required on ygbx's side.
/// dsh-tui writes it (when `DSH_TUI_TAB_STATUS=1`), iTerm2 / WezTerm / kitty
/// render it as a dot in the tab; libghostty has no action for it so the bytes
/// are otherwise discarded. `ghostty_pty_tee_cb` hands us the raw stream before
/// the VT parser eats it, and this type recovers the signal.
///
/// Wire shape (from dsh-tui's `tabStatus()`):
///   ESC ] 21337 ; indicator=#RRGGBB;status=Working…;status-color=#RRGGBB BEL
/// Fields are `key=value` pairs separated by `;`; `\;` and `\\` are escaped
/// inside values. `status` is the only field ygbx consumes — the dot colours
/// are terminal chrome and our own UI has its own palette. Known statuses:
/// `Idle`, `Working…`, `Waiting`. Empty status (or the exit-time CLEAR) means
/// the agent stopped declaring and we fall back to observation.
///
/// The byte stream is not a trust boundary: any program can print this OSC.
/// So parsing is strictly bounded (bounded buffer, bounded payload, no control
/// characters reaching SwiftUI) and an unrecognised status is ignored rather
/// than shown.
enum TabStatusMarker {
    /// The one field we care about.
    static let oscCode = 21337

    /// The semantic phase an agent declares. Deliberately NOT
    /// `SessionActivityState`: a declaration is weaker than a hook event and
    /// stronger than CPU observation, so it needs its own slot in the merge.
    enum Phase: Equatable {
        case idle
        case working
        case waiting
    }

    /// A complete parsed status update. `nil` phase = the agent cleared its
    /// declaration (exit / opt-out) and observation should take over again.
    struct Update: Equatable {
        let phase: Phase?
    }

    /// Highest number of payload bytes retained before a terminator. OSC 21337
    /// carries three short fields; 512 is generous and keeps a unterminated
    /// malicious sequence from growing without bound.
    static let maxPayloadBytes = 512

    // MARK: - Incremental decoding

    /// Stateful decoder for a byte stream that may split an OSC across several
    /// PTY reads (and may interleave other escapes). Fed by the IO thread; owns
    /// no shared state beyond itself, so one instance per surface is enough.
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

        /// Feed one chunk; returns every complete tab-status update found in
        /// it, in stream order. Incomplete sequences are held for the next call.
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
                    if Int(String(decoding: digits, as: UTF8.self)) == TabStatusMarker.oscCode {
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
                } else if payload.count < TabStatusMarker.maxPayloadBytes {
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

    /// Decode `key=value;key=value` with `\;` / `\\` escapes. Only `status`
    /// matters; `indicator` and `status-color` are parsed but ignored so a
    /// future field order change can't confuse us.
    static func parsePayload(_ bytes: [UInt8]) -> Update? {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        var status: String?
        var currentKey = ""
        var currentValue = ""
        var inValue = false
        var escaped = false

        for ch in text {
            if escaped {
                if inValue { currentValue.append(ch) } else { currentKey.append(ch) }
                escaped = false
                continue
            }
            if ch == "\\" { escaped = true; continue }
            if ch == ";" {
                if inValue { assign(key: currentKey, value: currentValue, status: &status) }
                currentKey = ""
                currentValue = ""
                inValue = false
                continue
            }
            if ch == "=" && !inValue { inValue = true; continue }
            if inValue { currentValue.append(ch) } else { currentKey.append(ch) }
        }
        if inValue { assign(key: currentKey, value: currentValue, status: &status) }

        guard let status else { return nil }
        return Update(phase: phase(for: status))
    }

    private static func assign(key: String, value: String, status: inout String?) {
        if key == "status" { status = value }
    }

    /// dsh-tui presets are `Idle` / `Working…` / `Waiting`. Match case- and
    /// ellipsis-insensitively so a minor string tweak upstream can't break us.
    /// Anything else (including the empty CLEAR value) returns nil = cleared.
    private static func phase(for raw: String) -> Phase? {
        let folded = raw.lowercased()
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch folded {
        case "idle": return .idle
        case "working", "work": return .working
        case "waiting", "wait": return .waiting
        default: return nil
        }
    }
}
