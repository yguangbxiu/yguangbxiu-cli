import AppKit
import SwiftUI

/// One DSH history conversation projected into the sidebar task tree — mixed
/// directly into the project's task list (see `DshSidebarProjection`).
///
/// It is a view, not a `Session`: nothing spawns until the row is clicked,
/// which resumes the exact conversation through the normal
/// `dsh-tui --resume <id>` path and turns into a real live task. Hovering
/// reveals the read-transcript and archive actions; archiving moves the
/// conversation into the app's 已归档 fold (app state only — the DSH log
/// stays untouched and DSH's own `/resume` keeps listing it).
///
/// Laid out with the same grammar as a live task card (`TaskRowView`): 24pt
/// mark socket on the left, title + trailing time column on line one, and the
/// worktree / brand slots + muted mono agent label on line two. Only the mark
/// is the stationary `idle` ring — a projected row has no live run state.
struct DshHistoryTaskRow: View {
    let record: AgentSessionRecord
    @Bindable var workspace: Workspace
    let store: WorkspaceStore

    @State private var isHovered = false
    @State private var transcriptOpen = false
    @State private var errorMessage: String?
    @State private var errorDismissTask: Task<Void, Never>?
    @State private var rowTapSuppressedUntil: Date = .distantPast

    private func suppressRowTap() {
        rowTapSuppressedUntil = Date().addingTimeInterval(0.25)
    }

    private var template: AgentTemplate {
        AgentTemplate.historyTemplate(for: record.agentId) ?? .dshTuiFallback
    }

    private var displayTitle: String {
        record.title.isEmpty
            ? String(localized: "untitled", bundle: .ygbxResources)
            : record.title
    }

    private var rowSurface: Color {
        Color(nsColor: CircuitPalette.rowSurface(
            profile: nil, isFocus: false, isSelected: false, isHovered: isHovered
        ))
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            historyMark
            VStack(alignment: .leading, spacing: 3) {
                lineOne
                lineTwo
                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(Theme.sidebarMono(10))
                        .foregroundStyle(Theme.activityFailure)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("\(displayTitle)\n\((record.cwd.path as NSString).abbreviatingWithTildeInPath)")
        }
        .padding(.leading, SidebarCircuitModel.rowLeadingPad)
        .padding(.trailing, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { rowBackdrop }
        .contentShape(Rectangle())
        .onTapGesture {
            guard Date() >= rowTapSuppressedUntil else { return }
            SidebarFocus.shared.sidebarTookFocus()
            resumeFromRow()
        }
        .onHover { isHovered = $0 }
        .hoverCursor(.pointingHand)
        .contextMenu {
            Button(String(localized: "Read conversation", bundle: .ygbxResources)) {
                transcriptOpen = true
            }
            Button(String(localized: "Continue in DSH", bundle: .ygbxResources)) {
                resumeFromRow()
            }
            Divider()
            Button(String(localized: "Archive conversation", bundle: .ygbxResources)) {
                archiveConversation()
            }
        }
        .sheet(isPresented: $transcriptOpen) {
            DshTranscriptSheet(
                record: record,
                onResume: { resumeResultMessage() },
                onClose: { transcriptOpen = false }
            )
        }
        .onDisappear {
            errorDismissTask?.cancel()
        }
    }

    // MARK: - Row content (mirrors TaskRowView's line grid)

    /// The live task mark is a 24pt socket the circuit wire terminates in.
    /// A projected conversation has no run state, so it gets the same socket
    /// with the stationary `idle` ring — muted ring + dot — which keeps every
    /// card in the project on one vertical grid without pretending to be live.
    private var historyMark: some View {
        ZStack {
            Circle().fill(rowSurface)
            CircuitStatusGlyph(
                kind: "idle",
                tone: .muted,
                size: SidebarCircuitModel.glyphSize
            )
        }
        .frame(width: SidebarCircuitModel.markSize, height: SidebarCircuitModel.markSize)
        .accessibilityHidden(true)
    }

    private var lineOne: some View {
        HStack(spacing: 8) {
            Text(verbatim: displayTitle)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color(nsColor: CircuitPalette.taskText))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Hover trades the time column for the two row actions, the same
            // slot swap a selected live row performs (`rowActions`).
            if isHovered {
                hoverActions
            } else {
                RelativeTimeLabel(
                    date: record.lastActivity,
                    width: Theme.sidebarMetaColumnWidth,
                    size: 10.5
                )
            }
        }
    }

    private var lineTwo: some View {
        HStack(spacing: 3) {
            CircuitWorktreeSlot(hasWorktree: false)
            CircuitBrandSlot(template: template)
            Text(verbatim: template.title)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color(nsColor: CircuitPalette.muted))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)
        }
        .frame(minHeight: 18)
    }

    private var rowBackdrop: some View {
        let stroke: Color = isHovered
            ? Color(nsColor: CircuitPalette.text).opacity(0.13)
            : Color(nsColor: CircuitPalette.taskLine)
        return RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            .fill(rowSurface)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 1)
            )
            .modifier(CircuitShadowStack(specs: CircuitPalette.taskShadow))
    }

    private var hoverActions: some View {
        HStack(spacing: 2) {
            HoverableIconButton(
                systemName: "doc.plaintext",
                fontSize: 10.5,
                size: 22,
                help: "Read conversation",
                action: {
                    suppressRowTap()
                    transcriptOpen = true
                }
            )
            HoverableIconButton(
                systemName: "archivebox",
                fontSize: 10.5,
                size: 22,
                help: "Archive conversation",
                action: {
                    suppressRowTap()
                    archiveConversation()
                }
            )
        }
        .fixedSize()
    }

    /// Same resume path as a History row click; returns nil on success or the
    /// refusal message (also shown inline on the row).
    private func resumeResultMessage() -> String? {
        switch store.resumeAgentSession(record) {
        case .success:
            clearError()
            return nil
        case .failure(let refusal):
            let message = refusal.message(
                agentId: record.agentId, conversationId: record.conversationId
            )
            showError(message)
            return message
        }
    }

    private func resumeFromRow() {
        _ = resumeResultMessage()
    }

    private func archiveConversation() {
        store.archiveExternalDshConversation(record, in: workspace)
    }

    private func showError(_ message: String) {
        errorMessage = message
        errorDismissTask?.cancel()
        errorDismissTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            errorMessage = nil
        }
    }

    private func clearError() {
        errorDismissTask?.cancel()
        errorDismissTask = nil
        if errorMessage != nil { errorMessage = nil }
    }
}
