import SwiftUI

/// The sidebar's ONE 已归档 fold — every project's archived records gathered
/// at the bottom of the tree instead of a fold inside every project. Collapsed
/// by default; rows carry their project name so a mixed list still reads.
/// Only tasks with real content (agent turns, non-navigation commands,
/// renames) are recorded, so this list never fills with empty shells.
struct SidebarArchiveSection: View {
    @Bindable var store: WorkspaceStore
    @State private var isExpanded = false

    var body: some View {
        let entries = store.archivedTaskEntries
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(Theme.chromeHairline)
                    .frame(height: 1)
                    .padding(.bottom, 3)

                Button {
                    withAnimation(.easeOut(duration: 0.12)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "archivebox")
                            .font(Theme.sidebarSystem(size: 9))
                            .frame(width: 10, height: 10)
                        Text(String(localized: "Archived", bundle: .ygbxResources))
                            .font(Theme.sidebarDisplay(10))
                        Spacer(minLength: 0)
                        Text(verbatim: "\(entries.count)")
                            .font(Theme.sidebarMono(9))
                        Image(systemName: "chevron.right")
                            .font(Theme.sidebarSystem(size: 8, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 0 : -90))
                            .frame(width: 10, height: 10)
                    }
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded
                      ? String(localized: "Collapse archived tasks", bundle: .ygbxResources)
                      : String(localized: "Expand archived tasks", bundle: .ygbxResources))

                if isExpanded {
                    ForEach(entries, id: \.task.id) { entry in
                        SidebarArchivedRow(entry: entry, store: store)
                    }
                }
            }
            .padding(.top, 4)
            .padding(.horizontal, 6)
        }
    }
}

/// `.arch-row` — 24pt line: the agent glyph and archived time carry the same
/// two columns as a live row, so archiving changes the task's state without
/// changing its identity. Title, project badge and a bordered 恢复 button fill
/// the middle. The project badge yields space first on a narrow sidebar.
private struct SidebarArchivedRow: View {
    let entry: ArchivedTaskEntry
    let store: WorkspaceStore

    @State private var isHovered = false
    @State private var isDeleteHovered = false

    private var title: String {
        entry.task.title ?? (entry.task.currentDirectoryPath as NSString).lastPathComponent
    }

    var body: some View {
        let agent = entry.task.agent
        HStack(spacing: 7) {
            // An archived task has no live state to report (the record only
            // keeps its agent, title and timestamps), so the mark is the glyph
            // in a neutral ring — the same silhouette as a live row, resized
            // to this shorter line and dimmed so the section stays quiet.
            ZStack {
                Circle().strokeBorder(Theme.chromeHairline, lineWidth: 1)
                AgentIconView(
                    asset: agent.iconAsset,
                    fallbackSymbol: agent.symbol,
                    size: Theme.sidebarArchiveMarkSize * 0.58
                )
            }
            .frame(width: Theme.sidebarArchiveMarkSize, height: Theme.sidebarArchiveMarkSize)
            .opacity(0.68)

            Text(title)
                .font(Theme.sidebarDisplay(12.5))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 3) {
                Image(systemName: "folder")
                    .font(Theme.sidebarSystem(size: 8))
                Text(entry.workspaceTitle)
                    .font(Theme.sidebarMono(9))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.taskSelection.opacity(0.7))
            .frame(maxWidth: 52, alignment: .trailing)
            .layoutPriority(-1)

            RelativeTimeLabel(
                date: entry.task.archivedAt,
                width: Theme.sidebarMetaColumnWidth,
                size: 11,
                label: String(localized: "Archived", bundle: .ygbxResources)
            )
            .help(String.localizedStringWithFormat(
                String(localized: "Archived %@", bundle: .ygbxResources),
                SidebarListRules.fullTime(entry.task.archivedAt)
            ))
            .opacity(isHovered ? 0 : 1)

        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(minHeight: Theme.sidebarArchiveRowHeight)
        .background(isHovered ? Theme.chromeForeground.opacity(0.045) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        // 恢复 / 删除 share the task row's hover-slot language: the time column
        // yields its place instead of being squeezed by a permanent button.
        .overlay(alignment: .trailing) {
            HStack(spacing: 2) {
                Button {
                    store.restoreArchivedEntry(entry)
                } label: {
                    Text(String(localized: "Restore", bundle: .ygbxResources))
                        .font(Theme.sidebarDisplay(10.5))
                        .foregroundStyle(isDeleteHovered ? Theme.activitySuccess : Theme.chromeMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Theme.activitySuccess.opacity(0.35), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                Button(action: requestDelete) {
                    Image(systemName: "trash")
                        .font(Theme.sidebarSystem(size: 9, weight: .medium))
                        .foregroundStyle(isDeleteHovered ? Theme.chromeForeground : Theme.chromeMuted)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(isDeleteHovered ? Theme.chromeHover : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isDeleteHovered = $0 }
                .hoverCursor(.pointingHand)
                .help(String(localized: "Delete record (cannot be undone; agent conversation files are kept)", bundle: .ygbxResources))
            }
            .padding(.horizontal, 1)
            .background(Theme.chromeBackground, in: RoundedRectangle(cornerRadius: 5))
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
        }
        .help(String.localizedStringWithFormat(
            String(localized: "Archived · %@ · resumes the same conversation", bundle: .ygbxResources),
            entry.workspaceTitle
        ))
    }

    /// Removing an archive entry only clears THIS app's record — the agent's
    /// conversation file is not touched, so History can still resume it.
    /// Still irreversible from the sidebar, hence the confirmation.
    private func requestDelete() {
        ConfirmDeleteRecord.request(
            title: title,
            reasons: [String(localized: "The record leaves Archived and cannot be restored here. Agent conversation files are untouched and stay in History.", bundle: .ygbxResources)]
        ) { [weak store] in
            guard let store else { return }
            store.deleteArchivedEntry(entry)
        }
    }
}
