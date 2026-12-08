import SwiftUI

/// Asked AFTER the last task of a folder was archived or deleted. The folder
/// is intentionally still there (empty, with its 已归档 record when the task
/// was archived), so this is a real choice, not a notice about a folder that
/// is already gone. The store parks the request; `SidebarView` hosts the sheet.
struct ConfirmCloseFolderSheet: View {
    let request: WorkspaceStore.LastTaskFolderCloseRequest
    let confirm: () -> Void
    let dismiss: () -> Void

    private var actionWord: String {
        switch request.action {
        case .archived: return "已归档"
        case .deleted: return "已删除"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "CLOSE-FOLDER")
                .font(Theme.mono(10, weight: .medium))
                .tracking(1.6)
                .foregroundStyle(Theme.chromeMuted.opacity(0.85))
                .padding(.bottom, 18)

            Text(verbatim: "关闭文件夹“\(request.folderTitle)”？")
                .font(Theme.display(20, weight: .medium))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(2)

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "“\(request.taskTitle)”\(actionWord)，这是“\(request.folderTitle)”的最后一条任务。")
                Text(verbatim: "文件夹目前仍保留在侧栏，可以关闭它，也可以留着继续新建任务。")
            }
            .font(Theme.mono(11.5))
            .foregroundStyle(Theme.chromeMuted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)

            HStack(spacing: 10) {
                Spacer()
                BracketButton("保留文件夹", localizesTitle: false, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                BracketButton("close folder", action: confirm)
            }
            .padding(.top, 22)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 28)
        .frame(width: 460, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
    }
}
