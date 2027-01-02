import AppKit
import SwiftUI

// MARK: - Fuzzy matcher

/// Subsequence-based fuzzy match — query characters must appear in target
/// in order. Case-insensitive. Higher score = better match; nil = no match.
/// Bonuses: prefix (+10), word-boundary (+5), consecutive (+3). The
/// boundary set covers the separators ygbx labels actually use: space,
/// `-`, `_`, `/`, `.` (path-like titles, hyphenated slugs, camelCase via
/// `.`).
enum FuzzyMatcher {
    static func score(query: String, against target: String) -> Int? {
        guard !query.isEmpty else { return 0 }
        let q = Array(query.lowercased())
        let t = Array(target.lowercased())
        guard q.count <= t.count else { return nil }

        var qi = 0
        var score = 0
        var prevMatchedAt = -2
        var prevIsBoundary = true

        for ti in 0..<t.count {
            let ch = t[ti]
            if qi < q.count, ch == q[qi] {
                var bonus = 1
                if ti == 0 {
                    bonus += 10
                } else if prevIsBoundary {
                    bonus += 5
                }
                if ti == prevMatchedAt + 1 { bonus += 3 }
                score += bonus
                qi += 1
                prevMatchedAt = ti
                // No need to scan the tail once the whole query has matched.
                if qi == q.count { break }
            }
            prevIsBoundary = (ch == " " || ch == "-" || ch == "_" || ch == "/" || ch == ".")
        }

        return qi == q.count ? score : nil
    }
}

// MARK: - Index

/// What a palette row represents. Carries enough id information for the
/// activate path to find the target without re-walking the entire window
/// set later.
enum PaletteItemKind: Hashable, Sendable {
    case workspace(workspaceId: UUID, windowId: UUID)
    case tab(sessionId: UUID, workspaceId: UUID, windowId: UUID)
    case createWorktree(workspaceId: UUID, windowId: UUID)
    /// Spawn a new tab with this agent / preset in the active workspace.
    case agent(templateId: String)
    /// Open the SSH-workspace destination sheet in the active window.
    case createSSHWorkspace
    /// Open a recently used project folder as a new workspace in the
    /// active window (issue #28 — "pick from my projects" without ⌘O).
    case openRecentFolder(path: String)
    /// Type a shelved command into the active shell's input line.
    case savedCommand(id: UUID)
    /// The query did not match anything — offer to shelve it verbatim.
    case saveCommandDraft(text: String)
    /// Open Settings → 常用命令.
    case manageSavedCommands
}

/// Visual section in the palette. The view draws one header per contiguous
/// run, so ordering must keep each group together (see `match`). `scope`
/// carries the section title of the commands-only list (`全局` / folder name).
enum PaletteGroup: Hashable, Sendable {
    case savedCommands
    case navigation
    case scope(String)
}

struct PaletteItem: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let kind: PaletteItemKind
    let symbol: String
    let iconAsset: String?
    /// Extra search terms (a saved command's literal text / aliases). Scored
    /// below the title so a name hit still wins.
    var keywords: [String] = []
    var group: PaletteGroup? = nil
    /// Saved-command rows that press keys carry a compact glyph badge (⏎, ⇥,
    /// ⌫×3…). Nil on every other row, which then draws nothing extra.
    var keyBadge: String? = nil
    /// Task-switcher rows: the "current" pill beside the title. Nil elsewhere.
    var badge: String? = nil
    /// Task-switcher rows: relative last-used time on the trailing edge.
    var trailing: String? = nil

    init(
        id: String,
        title: String,
        subtitle: String,
        kind: PaletteItemKind,
        symbol: String,
        iconAsset: String?,
        keywords: [String] = [],
        group: PaletteGroup? = nil,
        keyBadge: String? = nil,
        badge: String? = nil,
        trailing: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.symbol = symbol
        self.iconAsset = iconAsset
        self.keywords = keywords
        self.group = group
        self.keyBadge = keyBadge
        self.badge = badge
        self.trailing = trailing
    }
}

@MainActor
enum PaletteIndex {
    /// Build the live index from every open window + the settings model's
    /// visible templates. Rebuilt fresh on every palette open so additions
    /// / closures / renames all show up without cache invalidation.
    /// `savedCommands` is the caller's list; `nil` means "read the live shelf
    /// for this project". An explicit empty array must stay empty — otherwise a
    /// test (or a future caller with its own source) would silently pick up the
    /// developer's real `commands.json`.
    static func build(
        controllers: [YgbxWindowController],
        model: YgbxSettingsModel,
        recentFolders: [URL] = [],
        savedCommands: [SavedCommand]? = nil,
        projectPath: String? = nil,
        cwdPath: String? = nil,
        bundle: Bundle = .ygbxResources
    ) -> [PaletteItem] {
        var items: [PaletteItem] = []
        let multiWindow = controllers.count > 1
        for (idx, controller) in controllers.enumerated() {
            let winLabel = multiWindow
                ? String.localizedStringWithFormat(
                    String(localized: " · window %d", bundle: bundle),
                    idx + 1
                )
                : ""
            for ws in controller.store.workspaces {
                items.append(PaletteItem(
                    id: "ws-\(ws.id.uuidString)",
                    title: ws.title,
                    subtitle: String(localized: "workspace", bundle: bundle) + winLabel,
                    kind: .workspace(workspaceId: ws.id, windowId: controller.windowId),
                    symbol: "folder",
                    iconAsset: nil
                ))
                if ws.worktreeParentId == nil, GitWatcher.findGitDir(near: ws.workingDirectory) != nil {
                    items.append(PaletteItem(
                        id: "create-worktree-\(ws.id.uuidString)",
                        title: String.localizedStringWithFormat(
                            String(localized: "Create Worktree for %@", bundle: bundle),
                            ws.title
                        ),
                        subtitle: String(localized: "worktree", bundle: bundle) + winLabel,
                        kind: .createWorktree(workspaceId: ws.id, windowId: controller.windowId),
                        symbol: "arrow.triangle.branch",
                        iconAsset: nil
                    ))
                }
                for pane in ws.root.allPanes {
                    for tab in pane.tabs {
                        items.append(PaletteItem(
                            id: "tab-\(tab.id.uuidString)",
                            title: tab.title,
                            subtitle: String.localizedStringWithFormat(
                                String(localized: "tab in %@", bundle: bundle),
                                ws.title
                            ) + winLabel,
                            kind: .tab(sessionId: tab.id, workspaceId: ws.id, windowId: controller.windowId),
                            symbol: tab.displayAgent.symbol,
                            iconAsset: tab.displayAgent.iconAsset
                        ))
                    }
                }
            }
        }
        for template in AgentTemplate.visibleOrdered(model: model) {
            items.append(PaletteItem(
                id: "agent-\(template.id)",
                title: String.localizedStringWithFormat(
                    String(localized: "Open %@", bundle: bundle),
                    template.title
                ),
                subtitle: String(
                    localized: String.LocalizationValue(
                        template.isShell ? "shell" : "agent"
                    ),
                    bundle: bundle
                ),
                kind: .agent(templateId: template.id),
                symbol: template.symbol,
                iconAsset: template.iconAsset
            ))
        }
        items.append(PaletteItem(
            id: "create-ssh-workspace",
            title: String(localized: "New SSH Workspace…", bundle: bundle),
            subtitle: String(localized: "workspace on a remote host", bundle: bundle),
            kind: .createSSHWorkspace,
            symbol: "network",
            iconAsset: nil
        ))
        // Recent project folders — skip ones already open as a workspace
        // (their workspace entry above is the better jump target).
        let openPaths = Set(controllers.flatMap { controller in
            controller.store.workspaces.map { $0.workingDirectory.standardizedFileURL.path }
        })
        for url in recentFolders where !openPaths.contains(url.standardizedFileURL.path) {
            items.append(PaletteItem(
                id: "recent-\(url.path)",
                title: url.lastPathComponent,
                subtitle: String(localized: "recent", bundle: bundle)
                    + " · "
                    + (url.path as NSString).abbreviatingWithTildeInPath,
                kind: .openRecentFolder(path: url.path),
                symbol: "clock.arrow.circlepath",
                iconAsset: nil
            ))
        }
        // Everything above is a "jump" target; saved commands get their own
        // section at the top so ⌘P's empty state reads "commands first".
        for index in items.indices where items[index].group == nil {
            items[index].group = .navigation
        }
        let commands = SavedCommandStore.shared.ordered(
            savedCommands ?? SavedCommandStore.shared.visible(projectPath: projectPath, cwd: cwdPath)
        )
        let commandItems = commands.map { command -> PaletteItem in
            PaletteItem(
                id: "cmd-\(command.id.uuidString)",
                title: command.displayTitle,
                subtitle: Self.commandSubtitle(command, bundle: bundle),
                kind: .savedCommand(id: command.id),
                symbol: command.isPinned ? "pin.fill" : "terminal",
                iconAsset: nil,
                keywords: [command.command] + command.aliases,
                group: .savedCommands,
                keyBadge: command.keyBadge
            )
        }
        return commandItems + items
    }

    /// Commands-only list for ⌘⇧P / the sidebar footer: every visible command,
    /// grouped by scope, with no 20-row cap and no jump rows.
    static func buildCommands(
        _ commands: [SavedCommand],
        projectPath: String?,
        bundle: Bundle = .ygbxResources
    ) -> [PaletteItem] {
        let projectName = projectPath.map {
            URL(fileURLWithPath: $0).lastPathComponent
        }
        let ordered = SavedCommandStore.shared.ordered(commands)
        var items: [PaletteItem] = []
        let scopes: [(String, [SavedCommand])] = [
            (String(localized: "global", bundle: bundle), ordered.filter { $0.scope == .global }),
            (projectName ?? String(localized: "project", bundle: bundle),
             ordered.filter { $0.scope != .global })
        ]
        for (title, group) in scopes where !group.isEmpty {
            for command in group {
                items.append(PaletteItem(
                    id: "cmd-\(command.id.uuidString)",
                    title: command.displayTitle,
                    subtitle: Self.commandSubtitle(command, bundle: bundle, showsScope: false),
                    kind: .savedCommand(id: command.id),
                    symbol: command.isPinned ? "pin.fill" : "terminal",
                    iconAsset: nil,
                    keywords: [command.command] + command.aliases,
                    group: .scope(title),
                    keyBadge: command.keyBadge
                ))
            }
        }
        return items
    }

    private static func commandSubtitle(
        _ command: SavedCommand,
        bundle: Bundle,
        showsScope: Bool = true
    ) -> String {
        var parts: [String] = [command.command]
        if showsScope {
            let scopeName = command.scope.projectPath.map {
                URL(fileURLWithPath: $0).lastPathComponent
            } ?? String(localized: "global", bundle: bundle)
            parts.append(scopeName)
        }
        parts.append(String.localizedStringWithFormat(
            String(localized: "used %d times", bundle: bundle),
            command.useCount
        ))
        return parts.joined(separator: " · ")
    }

    /// Rank items by fuzzy score against `query`. Empty query keeps the build
    /// order but caps the saved-command section at four rows, so the existing
    /// workspace/tab jump list stays visible. Pure; `nonisolated` so tests can
    /// call it without hopping to the main actor.
    nonisolated static func match(
        query: String,
        in items: [PaletteItem],
        limit: Int = 20,
        offersSaveDraft: Bool = true
    ) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            let commands = items.filter { $0.group == .savedCommands }.prefix(4)
            let jumps = items.filter { $0.group != .savedCommands }
            return Array((Array(commands) + jumps).prefix(limit))
        }
        // Title first; keywords (the literal command) at 0.8; subtitle at half
        // so searching a kind still surfaces its rows. Saved commands get a
        // flat bonus so "pull" prefers the command over a same-named folder.
        let scored: [(item: PaletteItem, score: Int, index: Int)] = items.enumerated().compactMap { index, item in
            var best: Int?
            if let s = FuzzyMatcher.score(query: trimmed, against: item.title) { best = s }
            for keyword in item.keywords {
                if let s = FuzzyMatcher.score(query: trimmed, against: keyword) {
                    best = max(best ?? 0, s * 8 / 10)
                }
            }
            if best == nil, let s = FuzzyMatcher.score(query: trimmed, against: item.subtitle) {
                best = s / 2
            }
            guard var scoreValue = best else { return nil }
            if item.group == .savedCommands { scoreValue += 8 }
            return (item, scoreValue, index)
        }
        // Keep groups contiguous: a command hit must not be sandwiched between
        // two navigation rows, or the section header repeats mid-list.
        var groupRank: [PaletteGroup?: Int] = [:]
        for item in items where groupRank[item.group] == nil {
            groupRank[item.group] = groupRank.count
        }
        let ranked = scored
            .sorted { lhs, rhs in
                let leftRank = groupRank[lhs.item.group] ?? Int.max
                let rightRank = groupRank[rhs.item.group] ?? Int.max
                if leftRank != rightRank { return leftRank < rightRank }
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.index < rhs.index
            }
        // No exact hit for what was typed: offer to shelve it verbatim. This
        // is the zero-friction path — type the command in the palette, press
        // Return, and it is saved (then you can still run it from the shelf).
        // The task switcher opts out: a query that matches no task is simply
        // empty, never a command draft.
        if offersSaveDraft {
            let hasExactCommand = items.contains { item in
                guard item.group == .savedCommands else { return false }
                return item.keywords.first?.caseInsensitiveCompare(trimmed) == .orderedSame
                    || item.title.caseInsensitiveCompare(trimmed) == .orderedSame
            }
            if !hasExactCommand {
                let draft = PaletteItem(
                    id: "save-draft-\(trimmed)",
                    title: String.localizedStringWithFormat(
                        String(localized: "Save as Saved Command: %@", bundle: .ygbxResources),
                        trimmed
                    ),
                    subtitle: String(localized: "This text becomes a command", bundle: .ygbxResources),
                    kind: .saveCommandDraft(text: trimmed),
                    symbol: "plus",
                    iconAsset: nil
                )
                return ranked.prefix(max(1, limit - 1)).map(\.item) + [draft]
            }
        }
        return ranked.prefix(limit).map(\.item)
    }
}

// MARK: - SwiftUI view

struct CommandPaletteView: View {
    let items: [PaletteItem]
    /// Returns true when the pick was handled and the panel may close. False
    /// keeps it open with `notice` so "nothing happened" has an explanation
    /// (e.g. the foreground program owns the keyboard, so no command could be
    /// typed into the shell).
    let onActivate: (PaletteItem) -> Bool
    let onDismiss: () -> Void
    var onManage: (() -> Void)? = nil
    /// Commands-only mode passes the shelf cap so a long list is not silently
    /// truncated at the mixed palette's 20-row budget.
    var resultLimit: Int = 20
    /// Shown instead of 「No matches.」 when a scoped panel has nothing at all.
    var emptyMessage: String? = nil
    /// Row preselected on open. The task switcher lands on the previous task
    /// (index 1) so one Return jumps back; the mixed palette keeps 0.
    var initialSelection: Int = 0
    /// Task switcher overrides the search placeholder / footer copy.
    var searchPlaceholder: String? = nil
    var footerHint: String? = nil
    /// The task switcher never offers to save a query as a command.
    var allowsSaveDraft: Bool = true
    /// The task switcher lets Tab advance the selection like ↓.
    var advancesOnTab: Bool = false

    @State private var query: String = ""
    @State private var selected: Int = 0
    @State private var results: [PaletteItem] = []
    @State private var notice: String?
    @FocusState private var focusField: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
            resultsList
            if let notice {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 10))
                    Text(notice)
                        .font(Theme.mono(10.5))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.chromeMuted)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Theme.chromeHover)
            }
            footer
        }
        // NSHostingController sizes the host panel to the view's
        // intrinsic frame — without this, the panel shrinks to the
        // narrowest the rows can wrap to and ignores the NSPanel
        // contentRect width entirely.
        .frame(width: 720)
        .glassWindowBackground(fallback: Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .onAppear {
            focusField = true
            results = PaletteIndex.match(
                query: query,
                in: items,
                limit: resultLimit,
                offersSaveDraft: allowsSaveDraft
            )
            selected = min(max(0, initialSelection), max(0, results.count - 1))
        }
        // Recompute ranks only when the query actually changes — bodies
        // re-evaluate on every keystroke and every selection step, and
        // a computed `results` would re-rank N items per access (6× per
        // keystroke in the worst case).
        .onChange(of: query) { _, newValue in
            selected = 0
            notice = nil
            results = PaletteIndex.match(
                query: newValue,
                in: items,
                limit: resultLimit,
                offersSaveDraft: allowsSaveDraft
            )
        }
        // Pressing the task switcher's shortcut again while its panel is up
        // advances the selection, the same as ↓.
        .onReceive(NotificationCenter.default.publisher(for: .ygbxTaskSwitcherAdvance)) { _ in
            guard !results.isEmpty else { return }
            selected = (selected + 1) % results.count
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let onManage {
                Button(action: onManage) {
                    Text(String(localized: "Manage Saved Commands…", bundle: .ygbxResources))
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.chromeMuted)
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
            }
            Spacer(minLength: 0)
            Text(footerHint ?? String(localized: "↑↓ select · ↵ fill", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted.opacity(0.8))
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Height.panelHeader)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.chromeHairline).frame(height: 1)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.chromeMuted)
            TextField(searchPlaceholder ?? String(localized: "Search a workspace, tab, worktree, agent, or preset…", bundle: .ygbxResources), text: $query)
                .textFieldStyle(.plain)
                .font(Theme.mono(13))
                .foregroundStyle(Theme.chromeForeground)
                .focused($focusField)
                .onSubmit { activateSelected() }
                .onKeyPress(.escape) {
                    onDismiss()
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    selected = min(results.count - 1, selected + 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selected = max(0, selected - 1)
                    return .handled
                }
                .onKeyPress(.tab) {
                    guard advancesOnTab, !results.isEmpty else { return .ignored }
                    selected = (selected + 1) % results.count
                    return .handled
                }
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Height.titlebar)
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { idx, item in
                        if showsGroupHeader(at: idx) {
                            groupHeader(item.group)
                        }
                        CommandPaletteRow(item: item, isSelected: idx == selected, isSwitcher: advancesOnTab)
                            .id(item.id)
                            .onTapGesture { activate(item) }
                    }
                    if results.isEmpty {
                        emptyState
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 360)
            .onChange(of: selected) { _, newIdx in
                guard results.indices.contains(newIdx) else { return }
                proxy.scrollTo(results[newIdx].id, anchor: .center)
            }
        }
    }

    private func showsGroupHeader(at index: Int) -> Bool {
        guard index == 0 || results[index - 1].group != results[index].group else { return false }
        return groupTitle(results[index].group) != nil
    }

    private func groupHeader(_ group: PaletteGroup?) -> some View {
        Text(groupTitle(group) ?? "")
            .font(Theme.mono(10, weight: .medium))
            .tracking(0.6)
            .foregroundStyle(Theme.chromeMuted.opacity(0.9))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Theme.chromeHairline)
                    .frame(height: 1)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 1)
            }
    }

    private func groupTitle(_ group: PaletteGroup?) -> String? {
        switch group {
        case .savedCommands:
            return String(localized: "Saved Commands", bundle: .ygbxResources)
        case .navigation:
            return String(localized: "Go to", bundle: .ygbxResources)
        case .scope(let title):
            return title
        case nil:
            return nil
        }
    }

    private var emptyState: some View {
        Text(emptyMessage ?? String(localized: "No matches.", bundle: .ygbxResources))
            .font(Theme.mono(12))
            .foregroundStyle(Theme.chromeMuted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
    }

    private func activateSelected() {
        guard results.indices.contains(selected) else { return }
        activate(results[selected])
    }

    private func activate(_ item: PaletteItem) {
        guard onActivate(item) else {
            // `CommandInsert` already beeped; the line below says why nothing
            // was typed, so a click never reads as a dead control.
            notice = String(
                localized: "The active task is running a foreground program, so the command could not be typed.",
                bundle: .ygbxResources
            )
            return
        }
        onDismiss()
    }
}

private struct CommandPaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool
    /// Task-switcher rows are the taller two-line variant (42pt); the mixed
    /// palette stays single-line at 34pt with the subtitle folded inline as
    /// muted mono text.
    var isSwitcher: Bool = false
    @State private var isHovered: Bool = false

    private var fill: Color {
        if isSwitcher {
            return isSelected ? Theme.taskSelection.opacity(0.14)
                 : isHovered  ? Theme.chromeHover
                 : Color.clear
        }
        return isSelected ? Theme.chromeActive
             : isHovered  ? Theme.chromeHover
             : Color.clear
    }

    var body: some View {
        HStack(spacing: isSwitcher ? 9 : 8) {
            AgentIconView(asset: item.iconAsset, fallbackSymbol: item.symbol, size: 14)
            if isSwitcher {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(Theme.fontLabel(.medium))
                        .foregroundStyle(Theme.chromeForeground)
                        .lineLimit(1)
                    Text(item.subtitle)
                        .font(Theme.monoCaption())
                        .foregroundStyle(Theme.chromeMuted)
                        .lineLimit(1)
                }
            } else {
                Text(item.title)
                    .font(Theme.fontLabel(.semibold))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(item.subtitle)
                    .font(Theme.monoCaption())
                    .foregroundStyle(Theme.chromeMuted.opacity(0.8))
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            if let badge = item.badge {
                Text(badge)
                    .font(Theme.monoCaption(.medium))
                    .foregroundStyle(isSwitcher ? Theme.semanticAccent : Theme.taskSelection)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm)
                            .fill((isSwitcher ? Theme.semanticAccent : Theme.taskSelection).opacity(0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                    .strokeBorder((isSwitcher ? Theme.semanticAccent : Theme.taskSelection).opacity(0.32), lineWidth: 1)
                            )
                    )
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            if let trailing = item.trailing {
                Text(trailing)
                    .font(Theme.monoCaption())
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
            }
            if let badge = item.keyBadge {
                Text(verbatim: badge)
                    .font(Theme.monoCaption(.medium))
                    .foregroundStyle(
                        badge == SavedCommandKey.enter.symbol
                            ? Theme.activityFailure
                            : Theme.chromeMuted
                    )
                    .help(String(localized: "This command presses keys — ⏎ submits it for you.", bundle: .ygbxResources))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: isSwitcher ? 42 : Theme.Height.panelHeader)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(fill))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        // Hover ≠ selection on purpose. Keyboard ↑↓ drives the strong
        // `chromeActive` highlight; mouse hover gives a subtle wash so
        // the row reads as clickable. Decoupling them avoids: (a) the
        // mouse stealing selection mid-keyboard-nav, and (b) the scroll-
        // to-center fire that an onChange(of:selected) would otherwise
        // do on every cursor twitch.
        .onHover { isHovered = $0 }
    }
}

// MARK: - Floating panel host

/// Floating-panel controllers ⌘W can dismiss (`AppDelegate.handleCloseTask`
/// dispatches off the key window's `windowController`). Keeps the
/// "how does this panel close" knowledge on the panel — a new floating
/// panel opts in by conforming, no AppDelegate branch needed.
@MainActor
protocol DismissablePanel: AnyObject {
    func dismiss()
}

/// Singleton NSPanel host. Reusing one panel across opens preserves the
/// last frame and avoids the alloc churn of rebuilding `NSWindow` infra
/// every ⌘P. Anchors to the active window's top-third so the palette
/// reads as window-scoped, not system-scoped (Spotlight-style positioning
/// is the convention for app-internal "go to anything" panels).
@MainActor
final class CommandPaletteWindowController: NSWindowController, DismissablePanel {
    static let shared = CommandPaletteWindowController()

    private static let panelSize = NSSize(width: 720, height: 440)

    /// True while the shared panel is showing the task switcher rather than
    /// the mixed/commands palette. Pressing the switcher shortcut again
    /// advances its selection instead of reopening the panel.
    private(set) var showsTaskSwitcher = false

    var isTaskSwitcherVisible: Bool {
        window?.isVisible == true && showsTaskSwitcher
    }

    convenience init() {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        // hidesOnDeactivate only fires when the *app* deactivates. For
        // "click anywhere outside the palette" → dismiss, we need to also
        // listen for didResignKey (any sibling window becomes key).
        panel.hidesOnDeactivate = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.appearance = Theme.windowAppearance
        panel.applyGlassBacking()
        self.init(window: panel)
        NotificationCenter.default.addObserver(
            self, selector: #selector(panelResignedKey(_:)),
            name: NSWindow.didResignKeyNotification, object: panel
        )
    }

    @objc private func panelResignedKey(_ note: Notification) {
        // Fires on any background click that hands key to another window.
        // Dismiss instead of leaving a ghost panel floating with stale
        // focus.
        dismiss()
    }

    func show(
        items: [PaletteItem],
        anchor: NSWindow?,
        onActivate: @escaping (PaletteItem) -> Bool,
        onManage: (() -> Void)? = nil,
        resultLimit: Int = 20,
        emptyMessage: String? = nil
    ) {
        guard let panel = window else { return }
        showsTaskSwitcher = false
        let view = CommandPaletteView(
            items: items,
            onActivate: { item in onActivate(item) },
            onDismiss: { [weak self] in self?.dismiss() },
            onManage: onManage,
            resultLimit: resultLimit,
            emptyMessage: emptyMessage
        )
        // Always build a fresh `NSHostingController`. Just swapping
        // `rootView` keeps SwiftUI's view identity stable across opens
        // so `@State` (query, selected, results) survives `orderOut` —
        // user would reopen the palette to last session's query and
        // stale results. The panel auto-releases the previous host.
        panel.contentViewController = NSHostingController(rootView: view)
        positionAtTop(of: anchor)
        panel.makeKeyAndOrderFront(nil)
    }

    func toggle(
        items: () -> [PaletteItem],
        anchor: NSWindow?,
        onActivate: @escaping (PaletteItem) -> Bool,
        onManage: (() -> Void)? = nil,
        resultLimit: Int = 20,
        emptyMessage: String? = nil
    ) {
        if window?.isVisible == true {
            dismiss()
        } else {
            show(
                items: items(),
                anchor: anchor,
                onActivate: onActivate,
                onManage: onManage,
                resultLimit: resultLimit,
                emptyMessage: emptyMessage
            )
        }
    }

    /// ⌥⌘P — the task switcher reuses this panel's frame, glass and row
    /// styling in a tasks-only mode: MRU order, previous task preselected,
    /// no saved commands and no "save draft" fallback.
    func showTaskSwitcher(
        items: [PaletteItem],
        anchor: NSWindow?,
        initialSelection: Int,
        onActivate: @escaping (PaletteItem) -> Bool
    ) {
        guard let panel = window else { return }
        showsTaskSwitcher = true
        let footerHint = String.localizedStringWithFormat(
            String(
                localized: "↑↓ select · ↵ switch · esc cancel · press %@ again to move down",
                bundle: .ygbxResources
            ),
            ShortcutAction.taskSwitcher.currentHint
        )
        let view = CommandPaletteView(
            items: items,
            onActivate: { item in onActivate(item) },
            onDismiss: { [weak self] in self?.dismiss() },
            onManage: nil,
            resultLimit: max(20, items.count),
            emptyMessage: String(localized: "No matching tasks", bundle: .ygbxResources),
            initialSelection: initialSelection,
            searchPlaceholder: String(
                localized: "Switch task… (type to filter)",
                bundle: .ygbxResources
            ),
            footerHint: footerHint,
            allowsSaveDraft: false,
            advancesOnTab: true
        )
        panel.contentViewController = NSHostingController(rootView: view)
        positionAtTop(of: anchor)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Re-press of the switcher shortcut while the panel is open: move the
    /// selection one row down (wrapping), same as pressing ↓.
    func advanceTaskSelection() {
        NotificationCenter.default.post(name: .ygbxTaskSwitcherAdvance, object: nil)
    }

    func dismiss() {
        showsTaskSwitcher = false
        window?.orderOut(nil)
    }

    /// Centred horizontally over `anchor`, parked ~120pt below its top edge
    /// (Spotlight-style sweet spot), then clamped to the anchor's display so
    /// a narrow/off-edge window can't strand part of the palette off-screen.
    private func positionAtTop(of anchor: NSWindow?) {
        guard let panel = window else { return }
        panel.setContentSize(Self.panelSize)
        let referenceFrame = anchor?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        // `frameRect(forContentRect:)` is synchronous and includes any titled
        // panel chrome without depending on the freshly-swapped host settling.
        let frameSize = panel.frameRect(
            forContentRect: NSRect(origin: .zero, size: Self.panelSize)
        ).size
        let preferred = NSPoint(
            x: referenceFrame.midX - frameSize.width / 2,
            y: referenceFrame.maxY - 120 - frameSize.height
        )
        let visibleFrame = anchor?.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? referenceFrame
        panel.setFrameOrigin(PanelPlacement.clampedOrigin(
            preferred: preferred,
            panelSize: frameSize,
            visibleFrame: visibleFrame
        ))
    }
}

// MARK: - Top-chrome trigger pill

/// Clicks the floating palette open — same target as ⌘P. Rendered as
/// an overlay on `WindowDragHandle` (scoped to the area right of the
/// sidebar toggle) so the pill consumes its own clicks while drags on
/// the surrounding empty area still move the window. The ordered
/// `ViewThatFits` presentations retain a useful trigger while progressively
/// condensing from full to truncated to icon + shortcut to icon-only; only
/// the final fallback disappears. Visually minimal — just a faint
/// theme-derived wash that brightens on hover.
struct SearchTriggerPill: View {
    /// 28pt icon-only pill plus the 15pt safety gap on each side.
    static let minimumContainerWidth: CGFloat = 58

    let onOpen: () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            candidate(width: 280, showsLabel: true)
            candidate(width: 180, showsLabel: true)
            candidate(width: 52, showsLabel: false)
            candidate(width: 28, showsLabel: false, showsShortcut: false)
            EmptyView()
        }
    }

    /// Keep the safety gap inside each `ViewThatFits` candidate so its width
    /// participates in the fit decision instead of being compressed after a
    /// presentation has already been selected.
    private func candidate(
        width: CGFloat,
        showsLabel: Bool,
        showsShortcut: Bool = true
    ) -> some View {
        pill(width: width, showsLabel: showsLabel, showsShortcut: showsShortcut)
            .padding(.horizontal, 15)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func pill(width: CGFloat, showsLabel: Bool, showsShortcut: Bool = true) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.chromeMuted)
            if showsLabel {
                Text(String(localized: "search workspace, tab, agent…", bundle: .ygbxResources))
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
                Spacer(minLength: 14)
            }
            if showsShortcut {
                Text("⌘P")
                    .font(Theme.mono(10, weight: .medium))
                    .foregroundStyle(Theme.chromeMuted.opacity(0.55))
            }
        }
        .padding(.horizontal, showsLabel ? 10 : 6)
        .padding(.vertical, 4)
        .frame(width: width, height: 22)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(isHovered ? Theme.chromeActive : Theme.chromeHover)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .padding(.vertical, 5)
        .onHover { isHovered = $0 }
        .onTapGesture { onOpen() }
    }
}
