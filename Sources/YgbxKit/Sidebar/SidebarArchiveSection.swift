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
                            .font(.system(size: 9))
                            .frame(width: 10, height: 10)
                        Text("已归档")
                            .font(Theme.display(10))
                        Spacer(minLength: 0)
                        Text(verbatim: "\(entries.count)")
                            .font(Theme.mono(9))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 0 : -90))
                            .frame(width: 10, height: 10)
                    }
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "收起已归档任务" : "展开已归档任务")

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

/// `.arch-row` — 24pt line: muted title, its project, a bordered 恢复 button.
private struct SidebarArchivedRow: View {
    let entry: ArchivedTaskEntry
    let store: WorkspaceStore

    @State private var isHovered = false
    @State private var isDeleteHovered = false

    private var title: String {
        entry.task.title ?? (entry.task.currentDirectoryPath as NSString).lastPathComponent
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(Theme.display(10.5))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 3) {
                Image(systemName: "folder")
                    .font(.system(size: 8))
                Text(entry.workspaceTitle)
                    .font(Theme.mono(9))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.taskSelection.opacity(0.7))
            .frame(maxWidth: 84, alignment: .trailing)
            .layoutPriority(-1)

            Button {
                store.restoreArchivedEntry(entry)
            } label: {
                Text("恢复")
                    .font(Theme.display(9.5))
                    .foregroundStyle(isHovered ? Theme.activitySuccess : Theme.chromeMuted)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(
                                isHovered ? Theme.activitySuccess.opacity(0.35) : Theme.chromeHairline,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)

            // 恢复 keeps the conversation; 删除 gives it up for good. Only
            // revealed on hover so an expanded archive stays quiet. Same
            // muted tier as 恢复 and the row text — the red destructive
            // accent lives in the confirmation sheet, not on the glyph.
            if isHovered {
                Button(action: requestDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(isDeleteHovered ? Theme.chromeForeground : Theme.chromeMuted)
                        .frame(width: 18, height: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(isDeleteHovered ? Theme.chromeHover : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isDeleteHovered = $0 }
                .hoverCursor(.pointingHand)
                .help("删除记录（不可恢复，agent 会话文件仍保留）")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(minHeight: 24)
        .background(isHovered ? Theme.chromeForeground.opacity(0.04) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .help("已归档 · \(entry.workspaceTitle) · 恢复后从原对话继续")
    }

    /// Removing an archive entry only clears THIS app's record — the agent's
    /// conversation file is not touched, so History can still resume it.
    /// Still irreversible from the sidebar, hence the confirmation.
    private func requestDelete() {
        ConfirmDeleteRecord.request(
            title: title,
            reasons: ["记录会从「已归档」移除，之后无法在这里恢复。agent 会话文件不受影响，仍可在历史记录中找到。"]
        ) { [weak store] in
            guard let store else { return }
            store.deleteArchivedEntry(entry)
        }
    }
}
