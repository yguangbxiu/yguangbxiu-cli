import Foundation

/// Restores terminal-selected text to something a shell can actually run.
///
/// Agent TUIs (Claude Code, DSH TUI, …) render fenced code blocks as a box
/// widget: every line starts with a light vertical stroke (`│ `), the right
/// edge carries a scrollbar (`▴ ▾ ━ ─`), lines are padded to a fixed column,
/// and the block is wrapped in `┌─ bash ───` / `└──────` frame rows. Those
/// glyphs are real characters written into terminal cells, so a mouse
/// selection copies them verbatim — pasting `│ curl … ▾` into a shell fails
/// with `command not found: │`.
///
/// A terminal cannot tell decoration from content at the character level, so
/// this sanitizer only acts on a **block-level signature**: at least one line
/// opening with a box vertical as its gutter. Everything else — `tree` output,
/// box tables, ASCII art, a single `│`, plain commands — passes through
/// untouched. The gutter may sit at column 0 or behind the message body's
/// indentation (agents indent the whole block inside their reply, so the
/// `│` rarely starts at column 0); the indentation belongs to the box, not to
/// the command, and is dropped with the gutter. The transform is idempotent.
enum TerminalCopySanitizer {
    /// Vertical strokes used as the left gutter of a rendered code block.
    private static let gutterStrokes: Set<Character> = [
        "\u{2502}", // │ light vertical
        "\u{2503}", // ┃ heavy vertical
        "\u{2551}", // ║ double vertical
        "\u{2506}", // ┆ light vertical and left
        "\u{250A}", // ┊ dashed vertical
    ]

    /// Corners a rendered box opens with — `┌─ bash ─────` above the block,
    /// `└───────────` below it.
    private static let frameCorners: Set<Character> = [
        "\u{250C}", // ┌
        "\u{2514}", // └
        "\u{256D}", // ╭
        "\u{2570}", // ╰
        "\u{2554}", // ╔
        "\u{255A}", // ╚
        "\u{250F}", // ┏
        "\u{2517}", // ┗
        "\u{251C}", // ├ (mid separator)
        "\u{255E}", // ╞
    ]

    /// Glyphs a frame row may end with — `─────`, `─────────┐`.
    private static let frameTrailers: Set<Character> = [
        "\u{2500}", "\u{2501}", "\u{2550}",  // ─ ━ ═
        "\u{2510}", "\u{2518}", "\u{256E}", "\u{256F}",  // ┐ ┘ ╮ ╯
        "\u{2557}", "\u{255D}", "\u{2513}", "\u{251B}",  // ╗ ╝ ┓ ┛
    ]

    static func sanitize(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let hadTrailingNewline = text.hasSuffix("\n")
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        // Clean each gutter line independently so selecting a single command
        // from a code block works too. The isGutterLine guards keep tree
        // branches and box tables from being mistaken for a code block.
        var changed = false
        var sawGutter = false
        var gutterFlags = [Bool](repeating: false, count: lines.count)
        for j in lines.indices where isGutterLine(lines[j]) {
            sawGutter = true
            gutterFlags[j] = true
            let cleaned = stripGutter(lines[j])
            if cleaned != lines[j] {
                lines[j] = cleaned
                changed = true
            }
        }

        // Frame rows only mean anything wrapped directly around a block we just
        // cleaned; without that signature `└── README.md` is tree output and a
        // far-away `┌────┐` is a box table, both of which must survive verbatim.
        if sawGutter {
            var kept: [String] = []
            kept.reserveCapacity(lines.count)
            for j in lines.indices {
                let framesBlock = !gutterFlags[j]
                    && isFrameLine(lines[j])
                    && ((j > 0 && gutterFlags[j - 1])
                        || (j + 1 < lines.count && gutterFlags[j + 1]))
                if framesBlock {
                    changed = true
                    continue
                }
                kept.append(lines[j])
            }
            lines = kept
        }
        guard changed else { return text }

        var result = lines.joined(separator: "\n")
        if hadTrailingNewline && !result.hasSuffix("\n") { result += "\n" }
        return result
    }

    /// A line belongs to a rendered code block when its first visible glyph is
    /// a gutter stroke and it does not look like a tree branch or a table row.
    /// Leading indentation is allowed — that is where the box sits in the
    /// agent's reply, not part of the command.
    private static func isGutterLine(_ line: String) -> Bool {
        let body = stripTrailingScroll(line).drop { $0 == " " || $0 == "\t" }
        guard let first = body.first, gutterStrokes.contains(first) else { return false }
        // `│ cell │ cell │` is a table, not a code block gutter.
        if body.count > 1, let last = body.last, gutterStrokes.contains(last) {
            return false
        }
        // `│   ├── child` is a tree branch; the first glyph after the gutter
        // is itself a box-drawing character.
        let rest = body.dropFirst().drop { $0 == " " || $0 == "\t" }
        if let meaningful = rest.first, isBoxStroke(meaningful) { return false }
        return true
    }

    /// Drops the indentation, the gutter, and exactly one separator after it.
    /// Deeper indentation belongs to the command and is preserved.
    private static func stripGutter(_ line: String) -> String {
        let trimmed = stripTrailingScroll(line)
        let body = trimmed.drop { $0 == " " || $0 == "\t" }
        guard let first = body.first, gutterStrokes.contains(first) else { return trimmed }
        let rest = body.dropFirst()
        let meaningful = rest.drop { $0 == " " || $0 == "\t" }.first
        if let meaningful, isBoxStroke(meaningful) { return trimmed }
        if let sep = rest.first, sep == " " || sep == "\t" {
            return String(rest.dropFirst())
        }
        return String(rest)
    }

    /// `┌─ bash ─────` / `└────────────` / `├──────────`: decoration around a
    /// block, not content. Requires a corner to open the row **and** a
    /// horizontal stroke (or a right corner) to close it, which is what keeps
    /// tree rows like `└── README.md` out.
    private static func isFrameLine(_ line: String) -> Bool {
        // Deliberately not `stripTrailingScroll`: that one eats trailing `─`
        // as a scrollbar, which would turn `└──────────` into a bare `└`.
        let body = line.drop { $0 == " " || $0 == "\t" }
        guard let first = body.first, frameCorners.contains(first) else { return false }
        let tail = body.reversed().drop { $0 == " " || $0 == "\t" }
        guard let last = tail.first, frameTrailers.contains(last) else { return false }
        // A corner line needs room for `┌─` at least; `├` alone is not a frame.
        return body.count >= 2
    }

    /// Drops the right-edge scrollbar glyphs and the padding spaces before
    /// them. ASCII `-` is untouched (only box-drawing `─`/`━` count), so a
    /// trailing flag such as `curl -X-` survives.
    private static func stripTrailingScroll(_ line: String) -> String {
        var chars = Array(line)
        while let last = chars.last, last == " " || last == "\t" {
            chars.removeLast()
        }
        while let last = chars.last, isScrollGlyph(last) {
            chars.removeLast()
            while let space = chars.last, space == " " || space == "\t" {
                chars.removeLast()
            }
        }
        return String(chars)
    }

    private static func isScrollGlyph(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        if (0x25B2...0x25BF).contains(v) { return true } // ▲ △ ▴ ▵ ▼ ▽ ▾ ▿
        if (0x2581...0x2588).contains(v) { return true } // ▁ ▂ … █
        if v == 0x2500 || v == 0x2501 || v == 0x2550 { return true } // ─ ━ ═
        return false
    }

    private static func isBoxStroke(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        return (0x2500...0x257F).contains(v) || (0x2580...0x259F).contains(v)
    }
}
