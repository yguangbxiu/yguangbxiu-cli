import SwiftUI

/// One block's header — `.pane-head` from `prototype-gui-v3.html`.
///
/// A 27pt monospaced strip: [dot · title · 主/侧 · agent · 状态 · ×]. One line
/// at 9.5pt, so the terminal keeps the height a 42pt tab bar used to eat.
///
/// A pane that still holds several tabs — legacy state, or a tab dropped into
/// this pane — keeps the real `TabBarView`: hiding tabs behind a header would
/// strand sessions with no way to switch.
struct PaneTaskHeader: View {
    @Bindable var pane: Pane
    @Bindable var workspace: Workspace
    let store: WorkspaceStore
    let isFocused: Bool

    var body: some View {
        if pane.tabs.count > 1 || pane.activeTab == nil {
            TabBarView(pane: pane, workspace: workspace, store: store)
        } else if let session = pane.activeTab {
            header(for: session)
        }
    }

    private func header(for session: Session) -> some View {
        let activity = SessionActivityReadout(session: session)
        return HStack(spacing: 6) {
            // `.pane-head .status-dot` — 11pt, the same shape-coded mark the
            // sidebar uses: a spinning arc while this block executes, `!` when
            // it waits on you, `✕` on a failed command.
            ActivityMark(state: activity.state, hasFailure: activity.hasFailure, isDone: activity.isDone, size: 11)

            Text(workspace.taskTitles[session.id] ?? session.title)
                .font(Theme.mono(9.5))
                .foregroundStyle(
                    isFocused ? Theme.chromeForeground : Theme.chromeForeground.opacity(0.62)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .help(session.currentDirectory.path)

            kindBadge(for: session)

            Text(session.displayAgent.title)
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.chromeMuted.opacity(0.7))
                .lineLimit(1)

            Spacer(minLength: 0)

            stateLabel(for: activity)

            // `.pane-close` exists only for side tasks: a main task owns the
            // page, so collapsing it would take its side tasks with it.
            if store.canArchiveTask(session, in: workspace) {
                closeButton(for: session)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: 27)
        .background(isFocused ? Theme.chromeForeground.opacity(0.03) : Color.clear)
        .background(Theme.chromeBackground)
        // `.pane.active { box-shadow: inset 0 1px 0 rgba(110,168,254,.35) }`
        .overlay(alignment: .top) {
            if isFocused {
                Rectangle()
                    .fill(Theme.activityRunning.opacity(0.35))
                    .frame(height: 1)
            }
        }
    }

    /// `.pane-kind` — 主 / 侧, bordered, 8.5pt.
    private func kindBadge(for session: Session) -> some View {
        let isSide = session.parentId != nil
        return Text(isSide ? "侧" : "主")
            .font(Theme.mono(8.5))
            .foregroundStyle(isSide ? Theme.taskSelection : Theme.chromeMuted)
            .padding(.horizontal, 4)
            .frame(height: 13)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(
                        isSide ? Theme.taskSelection.opacity(0.3) : Theme.chromeHairline,
                        lineWidth: 1
                    )
            )
            .help(isSide ? "从主任务分屏出来的侧边任务" : "这个页面的主任务")
    }

    /// `.pane-state` — right-aligned, same precedence as the rows. A running
    /// block also carries its stopwatch, so the header answers "how long has
    /// this been going" without a trip to the sidebar.
    private func stateLabel(for activity: SessionActivityReadout) -> some View {
        let label: (text: String, color: Color)
        if activity.state == .attention {
            label = ("等你处理", Theme.activityAttentionInk)
        } else if activity.hasFailure {
            label = ("失败", Theme.activityFailureInk)
        } else if activity.state == .running {
            label = ("运行中", Theme.activityRunningInk)
        } else if activity.isDone {
            label = ("已完成", Theme.activitySuccessInk)
        } else {
            label = ("空闲", Theme.chromeMuted.opacity(0.8))
        }
        return HStack(spacing: 5) {
            Text(verbatim: label.text)
                .font(Theme.mono(9.5))
                .foregroundStyle(label.color)
                .lineLimit(1)
            if activity.isRunning {
                RunningClock(since: activity.runningSince, tint: label.color)
            }
        }
    }

    /// `.pane-close` — 16pt hit area; the prototype tints it red on hover.
    private func closeButton(for session: Session) -> some View {
        HoverableIconButton(
            systemName: "xmark",
            fontSize: 8,
            size: 16,
            help: "收起这块（归档该子任务）",
            action: { store.archiveTask(session, in: workspace) }
        )
    }
}
