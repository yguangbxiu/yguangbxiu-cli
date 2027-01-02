import SwiftUI

/// Value snapshot behind one archived row's detail popover. Carries the
/// record plus the folder facts the row already knows (title/path, whether
/// the folder was closed with its archive), so the popover can answer "what
/// is this record?" without restoring it or mutating the store.
struct ArchivedRecordDetail: Identifiable, Equatable {
    let task: ArchivedTask
    let workspaceTitle: String
    let workspacePath: String
    let isClosedFolder: Bool

    var id: UUID { task.id }
    var title: String { task.displayTitle }

    /// Non-empty conversation id means restoring replays the agent's own
    /// `--resume`. Empty/whitespace strings are legacy noise, not a handle.
    var conversationId: String? {
        guard let raw = task.conversationId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    var hasConversation: Bool { conversationId != nil }

    /// A task that ran at its project root needs only one path row; a task
    /// that wandered (worktree, `cd`) gets the project root beside its cwd.
    var showsSeparateProjectFolder: Bool {
        let project = (workspacePath as NSString).standardizingPath
        let directory = (task.currentDirectoryPath as NSString).standardizingPath
        guard !project.isEmpty, !directory.isEmpty else { return false }
        return project != directory
    }

    init(
        task: ArchivedTask,
        workspaceTitle: String,
        workspacePath: String,
        isClosedFolder: Bool
    ) {
        self.task = task
        self.workspaceTitle = workspaceTitle
        self.workspacePath = workspacePath
        self.isClosedFolder = isClosedFolder
    }

    @MainActor
    init(entry: ArchivedTaskEntry) {
        let closed: Bool
        if case .closed = entry.source { closed = true } else { closed = false }
        self.init(
            task: entry.task,
            workspaceTitle: entry.workspaceTitle,
            workspacePath: entry.workspacePath,
            isClosedFolder: closed
        )
    }
}

/// Click-an-archived-row detail card. Read-only snapshot of the record, with
/// explicit Restore / Delete actions kept one click away so a user can check
/// what a record was before deciding whether it is still wanted — without
/// having to restore it first.
struct ArchivedRecordDetailView: View {
    let detail: ArchivedRecordDetail
    let onRestore: () -> Void
    let onDelete: () -> Void
    let onClose: () -> Void

    private var task: ArchivedTask { detail.task }
    private var agent: AgentTemplate { task.agent }

    private var kindLabel: String {
        switch task.kind {
        case .side: return String(localized: "Side task", bundle: .ygbxResources)
        case .review: return String(localized: "Review task", bundle: .ygbxResources)
        case nil: return String(localized: "Main task", bundle: .ygbxResources)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 14) {
                recordSection
                conversationSection
                Text(String(localized: "Viewing details does not restore the task.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            footer
        }
        .frame(width: 316, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .onExitCommand(perform: onClose)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 9) {
            AgentAvatarTile(agent: agent, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: detail.title)
                    .font(Theme.mono(12, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(detail.title)
                HStack(spacing: 5) {
                    Text(verbatim: agent.title)
                    Text(verbatim: "·")
                    Text(String(localized: "Archived", bundle: .ygbxResources))
                }
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
            }
            Spacer(minLength: 6)
            HoverableIconButton(
                systemName: "xmark",
                fontSize: 10,
                size: Theme.chromeCompactButtonSize,
                help: "Close",
                action: onClose
            )
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
    }

    // MARK: - Record

    private var recordSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            ArchiveDetailSectionTitle(title: String(localized: "Record", bundle: .ygbxResources))
            ArchiveDetailInlineField(label: String(localized: "Agent", bundle: .ygbxResources), value: agent.title)
            ArchiveDetailInlineField(label: String(localized: "Project", bundle: .ygbxResources), value: detail.workspaceTitle)
            if detail.isClosedFolder {
                Text(String(localized: "Folder is closed — restoring reopens it.", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if detail.showsSeparateProjectFolder {
                ArchiveDetailBlockField(
                    label: String(localized: "Project folder", bundle: .ygbxResources),
                    value: SessionInfoRules.abbreviatedPath(detail.workspacePath)
                )
            }
            ArchiveDetailBlockField(
                label: String(localized: "Directory", bundle: .ygbxResources),
                value: SessionInfoRules.abbreviatedPath(task.currentDirectoryPath)
            )
            ArchiveDetailInlineField(label: String(localized: "Task type", bundle: .ygbxResources), value: kindLabel)
            ArchiveDetailInlineField(
                label: String(localized: "Archived at", bundle: .ygbxResources),
                value: SidebarListRules.fullTime(task.archivedAt)
            )
        }
    }

    // MARK: - Conversation

    private var conversationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArchiveDetailSectionTitle(title: String(localized: "Conversation", bundle: .ygbxResources))
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: detail.hasConversation ? "checkmark.circle" : "circle.dashed")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(detail.hasConversation ? Theme.activitySuccess : Theme.chromeMuted)
                    .frame(width: 14, height: 14)
                Text(detail.hasConversation
                     ? String(localized: "Original conversation kept — restoring resumes it.", bundle: .ygbxResources)
                     : String(localized: "No saved conversation — restoring starts a new one.", bundle: .ygbxResources))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(String(localized: "Agent conversation files are kept and stay in History.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Footer actions

    private var footer: some View {
        HStack(spacing: 8) {
            ArchiveDetailActionButton(
                title: String(localized: "Restore", bundle: .ygbxResources),
                tint: Theme.activitySuccess,
                action: onRestore
            )
            ArchiveDetailActionButton(
                title: String(localized: "Delete record", bundle: .ygbxResources),
                tint: Theme.activityFailure,
                action: onDelete
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Building blocks

private struct ArchiveDetailSectionTitle: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title.uppercased())
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.2)
                .foregroundStyle(Theme.chromeMuted.opacity(0.7))
                .fixedSize()
            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(height: 1)
        }
    }
}

private struct ArchiveDetailLabel: View {
    let label: String

    var body: some View {
        Text(verbatim: label)
            .font(Theme.mono(10))
            .foregroundStyle(Theme.chromeMuted.opacity(0.8))
    }
}

private struct ArchiveDetailInlineField: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ArchiveDetailLabel(label: label)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .help(value)
        }
    }
}

private struct ArchiveDetailBlockField: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ArchiveDetailLabel(label: label)
            Text(verbatim: value)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(3)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .help(value)
        }
    }
}

private struct ArchiveDetailActionButton: View {
    let title: String
    let tint: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.mono(11, weight: .medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .fill(isHovered ? Theme.chromeHover : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .strokeBorder(tint.opacity(isHovered ? 0.65 : 0.35), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .hoverCursor(.pointingHand)
    }
}
