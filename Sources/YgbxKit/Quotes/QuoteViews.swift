import SwiftUI

/// The tray that sits above the composer text view. Only rendered while the
/// session has quotes; adding one opens the composer automatically.
struct QuoteTrayView: View {
    @Bindable var session: Session
    let onRemove: (UUID) -> Void
    let onDone: () -> Void
    @State private var previewing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(verbatim: QuoteL10n.text("Quotes").uppercased())
                    .font(Theme.mono(10, weight: .medium))
                    .tracking(0.6)
                    .foregroundStyle(Theme.chromeFaint)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(session.quotes) { quote in
                            chip(quote)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(height: 24)

                Button {
                    QuoteService.shared.addRecentOutput(session: session)
                } label: {
                    Text(verbatim: "⌁ " + QuoteL10n.text("Recent"))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                .stroke(Theme.chromeHairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help(QuoteL10n.text("Quote the last ~30 rows above the cursor"))

                Button {
                    previewing = true
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.chromeMuted)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                .stroke(Theme.chromeHairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help(QuoteL10n.text("Preview exactly what will be sent"))
            }
        }
        .sheet(isPresented: $previewing) {
            QuotePromptSheet(
                title: QuoteL10n.text("Prompt preview"),
                prompt: QuoteService.shared.preview(session: session, draft: session.composerDraft),
                meta: QuoteTrayView.previewMeta(quotes: session.quotes, prompt: QuoteService.shared.preview(session: session, draft: session.composerDraft))
            )
        }
    }

    private func chip(_ quote: QuoteItem) -> some View {
        let isOpen = session.openQuoteID == quote.id
        let title = quote.chipLabel.isEmpty ? quote.source : quote.chipLabel
        return Button {
            session.openQuoteID = isOpen ? nil : quote.id
        } label: {
            HStack(spacing: 4) {
                Image(systemName: quote.origin == .recentOutput
                    ? "clock.arrow.circlepath"
                    : "text.cursor")
                    .font(.system(size: 10, weight: .semibold))
                // The chip names the CONTENT, not a generic capture mode:
                // two quotes from the same pane must read differently.
                // `chipLabel` (not `previewLine`) so an inline image badge
                // keeps its default form — see `QuoteItem.chipLabel`.
                Text(verbatim: title)
                    .lineLimit(1)
                    .frame(maxWidth: 150, alignment: .leading)
                Text("\(quote.rowCount)")
                    .foregroundStyle(Theme.chromeMuted)
                if quote.delivery == .file {
                    Text("@")
                        .foregroundStyle(Theme.chromeMuted)
                }
                if !quote.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.chromeMuted)
                }
            }
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeForeground)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(QuoteL10n.format("%@ · %d rows · %@", quote.source, quote.rowCount, byteText(quote.byteCount)))
        .accessibilityLabel(Text(verbatim: title))
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .fill(isOpen ? Theme.chromeActive : Theme.chromeHover.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .stroke(Theme.chromeHairline, lineWidth: 1)
                )
        )
        .popover(isPresented: binding(for: quote.id), arrowEdge: .bottom) {
            QuoteEditorPopover(session: session, onRemove: onRemove, onDone: onDone, quoteID: quote.id)
                // Force a fresh popover per quote. Without this SwiftUI can
                // reuse one hosting view across chips, and the second note
                // lands on the first quote — "reply 1 + reply 2 together".
                .id(quote.id)
        }
    }

    static func previewMeta(quotes: [QuoteItem], prompt: String) -> String {
        let tokens = QuotePromptBuilder.estimatedTokens(prompt)
        return QuoteL10n.format("%d quotes", quotes.count)
            + " · " + QuoteL10n.format("~%d tokens", tokens)
    }

    private func binding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { session.openQuoteID == id },
            set: { open in
                if !open, session.openQuoteID == id { session.openQuoteID = nil }
                if open { session.openQuoteID = id }
            }
        )
    }
}

/// Per-quote editor: the note, the delivery mode, and a preview. Everything
/// here binds by quote id, not array index — removing a chip while a popover
/// is open must not shift another quote's note onto the wrong block.
private struct QuoteEditorPopover: View {
    @Bindable var session: Session
    let onRemove: (UUID) -> Void
    let onDone: () -> Void
    let quoteID: UUID
    @State private var previewing = false
    /// The popover opens right after a capture; put the caret in the note so
    /// "quote → reply" lands on this block instead of the shared composer.
    @FocusState private var noteFocused: Bool
    @State private var doneHovered = false

    private var quote: QuoteItem? {
        session.quotes.first(where: { $0.id == quoteID })
    }

    var body: some View {
        if let quote {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(quote.source)
                        .font(Theme.mono(10, weight: .medium))
                        .lineLimit(1)
                    if quote.origin == .selection {
                        Text(verbatim: QuoteL10n.text("Selected text"))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                            .padding(.horizontal, 4)
                            .frame(height: 14)
                            .background(
                                Capsule()
                                    .stroke(Theme.chromeHairline, lineWidth: 1)
                            )
                    }
                    Spacer(minLength: 4)
                    Text(verbatim: QuoteL10n.format("%d rows · %@", quote.rowCount, byteText(quote.byteCount)))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                    // Close where the eye already is. The popover is large
                    // enough to bury the chip, so "click the chip again" is a
                    // guess; Esc does the same thing.
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.chromeMuted)
                            .frame(width: 17, height: 15)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                    .fill(Theme.chromeHover)
                            )
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help(QuoteL10n.text("Close (Esc)"))
                }

                ScrollView {
                    Text(quote.text)
                        .font(Theme.mono(10))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 108)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .fill(Theme.chromeBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.md)
                                .stroke(Theme.chromeHairline, lineWidth: 1)
                        )
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: QuoteL10n.text("Note for this block"))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                    TextEditor(text: noteBinding)
                        .font(Theme.mono(10.5))
                        .scrollContentBackground(.hidden)
                        .focused($noteFocused)
                        .padding(4)
                        .frame(height: 46)
                        .padding(.bottom, 20)
                        .overlay(alignment: .topLeading) {
                            if quote.note.isEmpty {
                                Text(verbatim: QuoteL10n.text("e.g. the timestamp on line 3 is wrong"))
                                    .font(Theme.mono(10))
                                    .foregroundStyle(Theme.chromeMuted.opacity(0.55))
                                    .padding(.leading, 9)
                                    .padding(.top, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            doneButton
                        }
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.md)
                                .fill(Theme.chromeBackground)
                                .overlay(
                                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                                        .stroke(Theme.chromeHairline, lineWidth: 1)
                                )
                        )
                }

                Picker("", selection: deliveryBinding) {
                    Text(verbatim: QuoteL10n.text("Inline")).tag(QuoteItem.Delivery.inline)
                    Text(verbatim: QuoteL10n.text("File (@path)")).tag(QuoteItem.Delivery.file)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(QuoteService.shared.requiresInline(session))

                Text(verbatim: QuoteL10n.text(
                    "Inline suits ≤ 30 rows; longer content is suggested as a file so the input isn't flooded."
                ))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeFaint)
                .fixedSize(horizontal: false, vertical: true)

                if QuoteService.shared.requiresInline(session) {
                    Text(verbatim: QuoteL10n.text(
                        "SSH session: file delivery is disabled — the remote agent cannot read a local path."
                    ))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button(QuoteL10n.text("Preview")) { previewing = true }
                        .buttonStyle(.plain)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                    Spacer()
                    Button(QuoteL10n.text("Remove")) {
                        onRemove(quoteID)
                    }
                    .buttonStyle(.plain)
                    .font(Theme.mono(10))
                    .foregroundStyle(.red)
                }
            }
            .padding(10)
            .frame(width: 280)
            // Esc closes from anywhere inside, including while the caret is in
            // the note field (an NSTextView swallows plain key handling; the
            // exit command is the one path that still reaches us).
            .onExitCommand(perform: close)
            .onAppear {
                // Set it now (applies when the field mounts) and once more
                // after the popover's presentation animation settles.
                noteFocused = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    guard session.openQuoteID == quoteID else { return }
                    noteFocused = true
                }
            }
            .sheet(isPresented: $previewing) {
                QuotePromptSheet(
                    title: QuoteL10n.text("Prompt preview"),
                    prompt: QuoteService.shared.preview(session: session, draft: session.composerDraft),
                    meta: QuoteTrayView.previewMeta(quotes: session.quotes, prompt: QuoteService.shared.preview(session: session, draft: session.composerDraft))
                )
            }
        }
    }

    private var doneButton: some View {
        Button {
            guard session.openQuoteID == quoteID, !previewing else { return }
            // Leave an in-progress input method composition with the editor.
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
               editor.hasMarkedText() { return }
            close()
            onDone()
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: "⌘ ↵")
                    .padding(.horizontal, 4)
                    .background(Theme.chromeHover, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                Text(verbatim: QuoteL10n.text("Done"))
            }
            .font(Theme.mono(10))
            .foregroundStyle(doneHovered ? Theme.chromeForeground : Theme.chromeMuted)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.return, modifiers: .command)
        .onHover { doneHovered = $0 }
    }

    /// One owner for "the editor is closed": `session.openQuoteID` is the only
    /// state, so a later click on any chip opens THAT quote instead of this
    /// popover resurrecting itself from a stale local binding.
    private func close() {
        if session.openQuoteID == quoteID { session.openQuoteID = nil }
    }

    private var noteBinding: Binding<String> {
        Binding(
            get: { session.quotes.first(where: { $0.id == quoteID })?.note ?? "" },
            set: { value in
                guard let index = session.quotes.firstIndex(where: { $0.id == quoteID }) else { return }
                session.quotes[index].note = value
            }
        )
    }

    private var deliveryBinding: Binding<QuoteItem.Delivery> {
        Binding(
            get: { session.quotes.first(where: { $0.id == quoteID })?.delivery ?? .inline },
            set: { value in
                guard let index = session.quotes.firstIndex(where: { $0.id == quoteID }) else { return }
                session.quotes[index].delivery = value
            }
        )
    }
}

/// Floating bar anchored at the mouse-up that finished a selection.
struct SelectionQuoteBar: View {
    let onQuote: () -> Void
    let onCopy: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onQuote) {
                Text(verbatim: QuoteL10n.text("Quote"))
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.md)
                            .fill(Theme.chromeHover)
                    )
            }
            .buttonStyle(.plain)

            Button(action: onCopy) {
                Text(verbatim: QuoteL10n.text("Copy"))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg)
                .fill(Theme.chromeBackground.opacity(0.98))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.lg)
                        .stroke(Theme.chromeHairline, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        )
    }
}

/// Read-only view of the payload. Used for "preview before send" and for
/// "view the exact prompt that went out".
struct QuotePromptSheet: View {
    let title: String
    let prompt: String
    let meta: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text(meta)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
            }
            ScrollView {
                Text(prompt)
                    .font(Theme.mono(10.5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .fill(Theme.chromeBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.md)
                            .stroke(Theme.chromeHairline, lineWidth: 1)
                    )
            )
            HStack {
                Spacer()
                Button(QuoteL10n.text("Copy")) { writeToGeneralPasteboard(prompt) }
                Button(QuoteL10n.text("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 640, height: 520)
    }
}

/// The sent record: prompt, files (with contents), failures, cleanup.
struct QuoteSentSheet: View {
    @Bindable var session: Session
    let record: QuoteSendRecord
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingPurge = false
    @State private var showingHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: QuoteL10n.text("Last quoted message"))
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text(meta)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                if session.quoteSendHistory.count > 1 {
                    Button {
                        showingHistory = true
                    } label: {
                        Text(verbatim: QuoteL10n.format("Sent (%d)", session.quoteSendHistory.count))
                            .font(Theme.mono(10, weight: .medium))
                            .foregroundStyle(Theme.semanticAccent)
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                    .help(QuoteL10n.text("Recently sent quotes"))
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(record.prompt)
                        .font(Theme.mono(10.5))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !record.failures.isEmpty {
                        ForEach(Array(record.failures.enumerated()), id: \.offset) { _, failure in
                            Text(verbatim: QuoteL10n.format(
                                "Write failed: %@ — %@. Fell back to inline.",
                                failure.url.lastPathComponent,
                                failure.reason
                            ))
                            .font(Theme.mono(10))
                            .foregroundStyle(.orange)
                        }
                    }

                    if !record.files.isEmpty {
                        Divider()
                        Text(verbatim: QuoteL10n.text("Files"))
                            .font(Theme.mono(10, weight: .medium))
                            .foregroundStyle(Theme.chromeMuted)
                        ForEach(record.files, id: \.url) { ref in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(ref.url.path)
                                        .font(Theme.mono(10))
                                        .textSelection(.enabled)
                                    Spacer()
                                    Text(verbatim: QuoteL10n.format("%d rows · %@", ref.rows, byteText(ref.bytes)))
                                        .font(Theme.mono(10))
                                        .foregroundStyle(Theme.chromeMuted)
                                }
                                Text(QuoteService.shared.contents(of: ref)
                                    ?? QuoteL10n.text("(cleaned up — this path no longer exists)"))
                                    .font(Theme.mono(10))
                                    .foregroundStyle(Theme.chromeMuted)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(5)
                                    .background(
                                        RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                            .fill(Theme.chromeBackground)
                                    )
                            }
                        }
                    }

                    if record.purged {
                        Text(verbatim: QuoteL10n.text(
                            "Files have been cleaned up. The @path in the prompt above only existed at send time."
                        ))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                    }
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .fill(Theme.chromeBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.md)
                            .stroke(Theme.chromeHairline, lineWidth: 1)
                    )
            )

            HStack(spacing: 8) {
                Button(QuoteL10n.text("Copy prompt")) { writeToGeneralPasteboard(record.prompt) }
                if !record.files.isEmpty {
                    Button(QuoteL10n.text("Clean up files")) { confirmingPurge = true }
                }
                Spacer()
                Button(QuoteL10n.text("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 680, height: 560)
        .sheet(isPresented: $showingHistory) {
            QuoteSentHistorySheet(session: session)
        }
        .confirmationDialog(
            QuoteL10n.text("Delete the files behind this prompt?"),
            isPresented: $confirmingPurge,
            titleVisibility: .visible
        ) {
            Button(QuoteL10n.text("Delete files"), role: .destructive) {
                QuoteService.shared.purge(session: session)
                dismiss()
            }
            Button(QuoteL10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: QuoteL10n.text(
                "The prompt keeps its @path text, but the agent can no longer open those files."
            ))
        }
    }

    private var meta: String {
        var bits = [QuoteL10n.format("%d quotes", record.quotes.count)]
        if !record.files.isEmpty {
            bits.append(QuoteL10n.format("%d files", record.files.count))
        }
        if record.purged {
            bits.append(QuoteL10n.text("cleaned up"))
        }
        return bits.joined(separator: " · ")
    }
}

private func byteText(_ bytes: Int) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
    return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
}


/// 原型 09：已发送引用按时间列出，标明内联 / 文件、来源、行数与时间，
/// 可一键复制再次使用。
struct QuoteSentHistorySheet: View {
    @Bindable var session: Session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: QuoteL10n.text("Sent quotes"))
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text(verbatim: QuoteL10n.format("%d quotes", session.quoteSendHistory.count))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(session.quoteSendHistory) { item in
                        row(item)
                        if item.id != session.quoteSendHistory.last?.id {
                            Rectangle()
                                .fill(Theme.chromeHairline.opacity(0.6))
                                .frame(height: 1)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .fill(Theme.chromeBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.md)
                                .stroke(Theme.chromeHairline, lineWidth: 1)
                        )
                )
            }
            HStack {
                Spacer()
                Button(QuoteL10n.text("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 460, height: 400)
    }

    private func row(_ item: QuoteSendRecord) -> some View {
        let first = item.quotes.first
        let isFile = first?.delivery == .file || !item.files.isEmpty
        let title = (first?.chipLabel.isEmpty == false ? first?.chipLabel : first?.source) ?? QuoteL10n.text("Quote")
        let rows = item.quotes.reduce(0) { $0 + $1.rowCount }
        let hasNote = item.quotes.contains { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let time = Self.timeFormatter.string(from: item.at)
        return HStack(spacing: 10) {
            Text(verbatim: isFile ? "File @" : QuoteL10n.text("Inline"))
                .font(Theme.mono(10, weight: .medium))
                .foregroundStyle(Theme.chromeMuted)
                .padding(.horizontal, 5)
                .frame(height: 16)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(title) · \(QuoteL10n.format("%d rows", rows))")
                    .font(Theme.mono(11, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                Text(verbatim: [time, hasNote ? QuoteL10n.text("with note") : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button {
                writeToGeneralPasteboard(item.prompt)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(QuoteL10n.text("Copy prompt"))
        }
        .padding(.vertical, 8)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}
