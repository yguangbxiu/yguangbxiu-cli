import AppKit
import SwiftUI

/// Read-only transcript sheet for one DSH conversation, opened from a DSH
/// History row's read button. The log is decoded off the main actor into a
/// `DshTranscript` (see `DshTranscript.swift`); the sheet only lays it out and
/// offers "Continue in DSH", which runs the same resume path a row click takes.
///
/// Nothing here writes to the DSH store — the conversation itself lives in
/// `dsh-tui`, and continuing it means handing the id back to `dsh-tui --resume`.
struct DshTranscriptSheet: View {
    let record: AgentSessionRecord
    /// Same resume path as a History row click; returns nil on success (the
    /// sheet closes itself) or a refusal message shown inline in the footer.
    let onResume: () -> String?
    let onClose: () -> Void

    private enum LoadState {
        case loading
        case loaded(DshTranscript)
        case unavailable
    }

    @State private var state: LoadState = .loading
    @State private var resumeError: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.chromeSeparator).frame(height: 1)
            content
            Rectangle().fill(Theme.chromeSeparator).frame(height: 1)
            footer
        }
        .frame(width: 820, height: 640, alignment: .top)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .task(id: record.id) { await load() }
    }

    // MARK: Loading

    private var transcript: DshTranscript? {
        if case .loaded(let transcript) = state { return transcript }
        return nil
    }

    private var template: AgentTemplate? {
        // `historyTemplate(for:)` is MainActor-isolated; the view body is too.
        AgentTemplate.historyTemplate(for: record.agentId)
    }

    private var title: String {
        let resolved = transcript?.title ?? record.title
        return resolved.isEmpty ? String(localized: "untitled", bundle: .ygbxResources) : resolved
    }

    private var abbreviatedCwd: String {
        ((transcript?.cwd ?? record.cwd.path) as NSString).abbreviatingWithTildeInPath
    }

    private func load() async {
        let record = record
        let loaded = await Task.detached(priority: .userInitiated) { () -> DshTranscript? in
            DshTranscriptLoader.load(record: record)
        }.value
        guard !Task.isCancelled else { return }
        state = loaded.map(LoadState.loaded) ?? .unavailable
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            AgentIconView(
                asset: template?.iconAsset ?? AgentTemplate.dshBrandIconAsset,
                fallbackSymbol: template?.symbol ?? AgentTemplate.dshBrandSymbol,
                size: 18
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(Theme.mono(13, weight: .semibold))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(verbatim: template?.title ?? "DSH TUI")
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeMuted)
                    Text(verbatim: "·")
                        .foregroundStyle(Theme.chromeMuted.opacity(0.6))
                    Text(verbatim: abbreviatedCwd)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let transcript, transcript.messageCount > 0 {
                        Text(verbatim: "·")
                            .foregroundStyle(Theme.chromeMuted.opacity(0.6))
                        Text(String.localizedStringWithFormat(
                            String(localized: "%d messages", bundle: .ygbxResources),
                            transcript.messageCount
                        ))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .fixedSize()
                    }
                }
            }
            Spacer(minLength: 8)
            HoverableIconButton(
                systemName: "xmark",
                fontSize: 10,
                size: Theme.chromeCompactButtonSize,
                help: "Close",
                action: onClose
            )
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text(String(localized: "loading transcript…", bundle: .ygbxResources))
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.chromeMuted)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                PanelEmptyState(symbol: "exclamationmark.triangle", message: "could not read this conversation log")
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let transcript):
            if transcript.entries.isEmpty {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    PanelEmptyState(symbol: "text.bubble", message: "no messages in this conversation")
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(transcript.entries) { entry in
                            DshTranscriptEntryView(entry: entry)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(alignment: .center, spacing: 10) {
            if let resumeError {
                Text(verbatim: resumeError)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.activityFailure)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            } else if let transcript, transcript.truncated {
                Text(String(localized: "log too large — transcript cut short", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
            }
            Spacer(minLength: 0)
            BracketButton("Close") { onClose() }
                .keyboardShortcut(.cancelAction)
            BracketButton("Continue in DSH") { resume() }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func resume() {
        if let message = onResume() {
            resumeError = message
        } else {
            resumeError = nil
            onClose()
        }
    }
}

// MARK: - Entries

private struct DshTranscriptEntryView: View {
    let entry: DshTranscript.Entry

    var body: some View {
        switch entry.kind {
        case .user(let text, let imageCount):
            VStack(alignment: .leading, spacing: 6) {
                DshRoleLine(
                    label: String(localized: "you", bundle: .ygbxResources),
                    tint: Theme.sidebarFlowInput,
                    time: entry.time
                )
                VStack(alignment: .leading, spacing: 8) {
                    if !text.isEmpty { DshMarkdownContent(text: text) }
                    if imageCount > 0 { DshImageCountLine(count: imageCount) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.chromeHover, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            }
        case .assistant(let text, let reasoning, let toolCalls, let interrupted):
            VStack(alignment: .leading, spacing: 6) {
                DshRoleLine(label: "DSH", tint: nil, time: entry.time, interrupted: interrupted)
                VStack(alignment: .leading, spacing: 10) {
                    if !reasoning.isEmpty { DshReasoningView(text: reasoning) }
                    if !text.isEmpty { DshMarkdownContent(text: text) }
                    if !toolCalls.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(toolCalls) { call in
                                DshToolCallView(call: call)
                            }
                        }
                    }
                }
            }
        case .toolResult(let result):
            DshOrphanToolResultView(result: result, time: entry.time)
        }
    }
}

private struct DshRoleLine: View {
    let label: String
    let tint: Color?
    let time: Date?
    var interrupted = false

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: label)
                .font(Theme.mono(10, weight: .semibold))
                .foregroundStyle(tint ?? Theme.chromeMuted)
            if interrupted {
                Text(String(localized: "interrupted", bundle: .ygbxResources))
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(Theme.activityFailure)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Theme.activityFailure.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    )
            }
            if let time {
                Text(verbatim: time.formatted(.dateTime.month(.defaultDigits).day().hour().minute()))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted.opacity(0.75))
            }
        }
    }
}

/// Assistant text through the shared file-preview Markdown block renderer, so
/// headings, lists, tables and fenced code read the same as in the file preview.
private struct DshMarkdownContent: View {
    let text: String

    var body: some View {
        let blocks = FilePreviewFormatter.parseMarkdown(text).blocks
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks) { block in
                MarkdownBlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DshReasoningView: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 9)
                    Text(String(localized: "thinking", bundle: .ygbxResources))
                        .font(Theme.mono(10, weight: .medium))
                    Text(verbatim: "\(text.count)")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted.opacity(0.7))
                }
                .foregroundStyle(Theme.chromeMuted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Text(verbatim: text)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        Theme.chromeHover.opacity(0.55),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    )
            }
        }
    }
}

private struct DshToolCallView: View {
    let call: DshTranscript.ToolCall
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 8)
                        .foregroundStyle(Theme.chromeMuted)
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.chromeMuted)
                    Text(verbatim: call.name)
                        .font(Theme.mono(10, weight: .semibold))
                        .foregroundStyle(Theme.chromeForeground)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if !call.summary.isEmpty {
                        Text(verbatim: call.summary)
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    statusMark
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !call.arguments.isEmpty {
                        DshLabeledCodeBlock(
                            label: String(localized: "tool arguments", bundle: .ygbxResources),
                            text: call.arguments,
                            truncated: call.areArgumentsTruncated,
                            characterCount: call.argumentCharacterCount,
                            isError: false
                        )
                    }
                    if let result = call.result {
                        DshLabeledCodeBlock(
                            label: String(localized: "output", bundle: .ygbxResources),
                            text: result.text.isEmpty
                                ? String(localized: "no text output", bundle: .ygbxResources)
                                : result.text,
                            truncated: result.isTruncated,
                            characterCount: result.characterCount,
                            isError: result.isError,
                            imageCount: result.imageCount
                        )
                    } else {
                        Text(String(localized: "no result recorded", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 9)
            }
        }
        .background(
            Theme.chromeHover.opacity(0.5),
            in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusMark: some View {
        if let result = call.result {
            if result.isError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.activityFailure)
            } else {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.activitySuccess)
            }
        } else {
            Image(systemName: "minus")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted.opacity(0.6))
        }
    }
}

private struct DshOrphanToolResultView: View {
    let result: DshTranscript.ToolResult
    let time: Date?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DshRoleLine(
                label: String(localized: "tool result", bundle: .ygbxResources),
                tint: nil,
                time: time
            )
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 8)
                            .foregroundStyle(Theme.chromeMuted)
                        Text(result.isError
                            ? String(localized: "tool failed", bundle: .ygbxResources)
                            : String(localized: "tool result", bundle: .ygbxResources))
                        .font(Theme.mono(10, weight: .medium))
                        .foregroundStyle(Theme.chromeMuted)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expanded {
                    DshLabeledCodeBlock(
                        label: String(localized: "output", bundle: .ygbxResources),
                        text: result.text.isEmpty
                            ? String(localized: "no text output", bundle: .ygbxResources)
                            : result.text,
                        truncated: result.isTruncated,
                        characterCount: result.characterCount,
                        isError: result.isError,
                        imageCount: result.imageCount
                    )
                    .padding(.horizontal, 9)
                    .padding(.bottom, 9)
                }
            }
            .background(
                Theme.chromeHover.opacity(0.5),
                in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(Theme.chromeHairline, lineWidth: 1)
            )
        }
    }
}

private struct DshLabeledCodeBlock: View {
    let label: String
    let text: String
    let truncated: Bool
    let characterCount: Int
    let isError: Bool
    var imageCount: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: label)
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(isError ? Theme.activityFailure : Theme.chromeMuted)
                if imageCount > 0 {
                    Text(String.localizedStringWithFormat(
                        String(localized: "%d images", bundle: .ygbxResources), imageCount
                    ))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                }
                Spacer(minLength: 0)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: text)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(9)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isError ? Theme.activityFailure.opacity(0.08) : Color(nsColor: CircuitPalette.elev),
                in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(
                        isError ? Theme.activityFailure.opacity(0.35) : Theme.chromeHairline,
                        lineWidth: 1
                    )
            )
            if truncated {
                Text(String.localizedStringWithFormat(
                    String(localized: "truncated (showing %d of %d characters)", bundle: .ygbxResources),
                    text.count, characterCount
                ))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
            }
        }
    }
}

private struct DshImageCountLine: View {
    let count: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "photo")
                .font(.system(size: 10))
            Text(String.localizedStringWithFormat(
                String(localized: "%d images", bundle: .ygbxResources), count
            ))
            .font(Theme.mono(10))
        }
        .foregroundStyle(Theme.chromeMuted)
    }
}
