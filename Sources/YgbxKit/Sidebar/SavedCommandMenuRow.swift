import SwiftUI

/// One row in the task menu's in-place 常用命令 list. Two lines on purpose:
/// the name people remember, then the literal command that will be typed.
/// `YgbxMenuRow` is single-line by design, so this is its own component.
struct SavedCommandMenuRow: View {
    let command: SavedCommand
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: command.isPinned ? "★" : "·")
                    .font(Theme.mono(11))
                    .foregroundStyle(command.isPinned ? Theme.taskSelection : Theme.chromeMuted)
                    .frame(width: 10, alignment: .center)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: command.displayTitle)
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.chromeForeground)
                        .lineLimit(1)
                    Text(verbatim: command.command)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(command.command)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuRowHover(isHovered)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .onHover { isHovered = $0 }
    }
}
