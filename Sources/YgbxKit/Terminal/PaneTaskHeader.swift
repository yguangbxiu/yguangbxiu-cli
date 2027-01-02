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
            TabBarView(pane: pane, workspace: workspace, store: store, isFocused: isFocused)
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
            ActivityMark(
                state: activity.state,
                hasFailure: activity.hasFailure,
                isDone: activity.isDone,
                isServing: activity.isServing,
                size: 11
            )

            Text(workspace.taskTitles[session.id] ?? session.title)
                .font(Theme.monoCaption(.medium))
                .foregroundStyle(
                    isFocused ? Theme.chromeForeground : Theme.chromeForeground.opacity(0.62)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .help(session.currentDirectory.path)

            kindBadge(for: session)

            // Concrete model + thinking level when known; the agent brand is
            // only the fallback (mirrors the sidebar row and the prototype's
            // `.pane-head`, which answers "which model / how deep" first).
            if let readout = session.modelReadout {
                SidebarModelReadoutView(readout: readout)
            } else {
                Text(session.displayAgent.title)
                    .font(Theme.monoCaption())
                    .foregroundStyle(Theme.chromeMuted.opacity(0.7))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            stateLabel(for: activity)

            // `.pane-close` exists only for side tasks: a main task owns the
            // page, so collapsing it would take its side tasks with it.
            if store.canArchiveTask(session, in: workspace) {
                closeButton(for: session)
            }
            if isFocused {
                SessionInfoTrigger(store: store, isFocused: isFocused)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: Theme.Height.taskHeader)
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
        return Text(isSide
                    ? String(localized: "S", bundle: .ygbxResources)
                    : String(localized: "M", bundle: .ygbxResources))
            .font(Theme.monoCaption(.medium))
            .foregroundStyle(isSide ? Theme.taskSelection : Theme.chromeMuted)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .strokeBorder(
                        isSide ? Theme.taskSelection.opacity(0.3) : Theme.chromeHairline,
                        lineWidth: 1
                    )
            )
            .help(isSide
                  ? String(localized: "Split out of the main task as a side task", bundle: .ygbxResources)
                  : String(localized: "The main task of this page", bundle: .ygbxResources))
    }

    /// `.pane-state` — right-aligned, same precedence as the rows. A running
    /// block also carries its stopwatch, so the header answers "how long has
    /// this been going" without a trip to the sidebar.
    private func stateLabel(for activity: SessionActivityReadout) -> some View {
        let label: (text: String, color: Color)
        if activity.state == .attention {
            label = (String(localized: "Waiting for you", bundle: .ygbxResources), Theme.activityAttentionInk)
        } else if activity.hasFailure {
            label = (String(localized: "Failed", bundle: .ygbxResources), Theme.activityFailureInk)
        } else if activity.state == .running {
            let text = activity.isServing
                ? String(localized: "Service running", bundle: .ygbxResources)
                : String(localized: "Running", bundle: .ygbxResources)
            label = (text, Theme.activityRunningInk)
        } else if activity.isDone {
            label = (String(localized: "Finished", bundle: .ygbxResources), Theme.activitySuccessInk)
        } else {
            label = (String(localized: "Idle", bundle: .ygbxResources), Theme.chromeMuted.opacity(0.8))
        }
        return HStack(spacing: 5) {
            Text(label.text)
                .font(Theme.monoCaption())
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
            fontSize: 10,
            size: 16,
            help: session.parentId != nil
                ? String(localized: "Put this block away (archives the side task)", bundle: .ygbxResources)
                : String(localized: "Put this block away (archives the task)", bundle: .ygbxResources),
            action: { store.archiveTask(session, in: workspace) }
        )
    }
}
