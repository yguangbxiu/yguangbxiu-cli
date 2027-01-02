import AppKit
import SwiftUI

/// The single "Add / Put in" sheet. Every entry point lands on exactly one
/// page and each page asks one question:
///
///   - Group card ＋ / context menu → 「Put into “X”」: check existing
///     workspaces (collapse / search when > 5), or jump straight to
///     new-folder / open-folder / clone / SSH for brand-new workspaces.
///   - Sidebar ＋ / ⌘O → 「Add Workspace」: pick one of four ways to add to
///     the project list.
///   - Project row ⋮ → new virtual workspace → name + colour, put that
///     workspace in.
///
/// There is no destination picker, no staging basket and no second confirm:
/// each page's primary button is the result (`Put In (n)`, `Create & Put In`,
/// `Clone & Put In`, `Add & Put In`), then the sheet closes. Membership
/// changes route through `WorkspaceStore` so the 5s undo toast still applies.
struct ProjectIntentSheet: View {
    enum Page: Equatable {
        case pick
        case chooser
        case newFolder
        case clone
        case ssh
        case newGroup

        var isForm: Bool {
            self == .newFolder || self == .clone || self == .ssh
        }
    }

    enum SourceField: Hashable {
        case folderName
        case repositoryURL
        case directoryName
        case sshHost
        case newGroupName
    }

    private struct PrimaryAction {
        let title: String
        let disabled: Bool
        let run: () -> Void
    }

    let store: WorkspaceStore
    let request: ProjectIntentRequest
    let initialParent: URL
    let dismiss: () -> Void

    private let destination: VirtualWorkspaceDestination

    @State private var page: Page
    @State private var backPage: Page
    @State private var pageNotice: String?
    @State private var inlineNotice: String?

    // Pick page
    @State private var pickSelection: Set<UUID> = []
    @State private var isPickCollapsed = false
    @State private var pickShowAll = false
    @State private var pickQuery = ""

    // New virtual workspace page
    @State private var groupWorkspaceIds: [UUID]
    @State private var newGroupName = ""
    @State private var newGroupColor: VirtualWorkspaceColor = .violet

    // New folder page
    @State private var parent: URL
    @State private var folderName = ""

    // Clone page
    @State private var repositoryURL = ""
    @State private var directoryName = ""
    @State private var directoryNameEdited = false
    @State private var lastSuggestedName: String?
    @State private var branch = ""
    @State private var shallow = false
    @State private var recurseSubmodules = false
    @State private var isAdvancedOpen = false

    // SSH page
    @State private var sshHost = ""
    @State private var sshDisplayName = ""

    @FocusState private var focus: SourceField?

    init(
        store: WorkspaceStore,
        request: ProjectIntentRequest,
        initialParent: URL,
        dismiss: @escaping () -> Void
    ) {
        self.store = store
        self.request = request
        self.initialParent = initialParent
        self.dismiss = dismiss

        // Any top-level workspace (ungrouped or owned by another group) can
        // seed a brand-new virtual workspace; worktrees never are candidates.
        let allowed = Set(
            store.workspaces
                .filter { $0.worktreeParentId == nil }
                .map(\.id)
        )
        var startPage: Page = .chooser
        var startDestination: VirtualWorkspaceDestination = .root
        var preselected: [UUID] = []
        switch request.initial {
        case .addProject:
            startPage = .chooser
            startDestination = .root
        case .group(let groupId):
            if store.virtualWorkspaces.contains(where: { $0.id == groupId }) {
                startPage = .pick
                startDestination = .group(groupId)
            } else {
                startPage = .chooser
                startDestination = .root
            }
        case .newGroup(let ids):
            startPage = .newGroup
            startDestination = .root
            preselected = ids.filter { allowed.contains($0) }
        }
        self.destination = startDestination
        _page = State(initialValue: startPage)
        _backPage = State(initialValue: .chooser)
        _groupWorkspaceIds = State(initialValue: preselected)
        _parent = State(initialValue: initialParent)
    }

    // MARK: - Derived state

    private var destinationGroup: VirtualWorkspace? {
        if case .group(let id) = destination {
            return store.virtualWorkspaces.first { $0.id == id }
        }
        return nil
    }

    private var destinationGroupName: String? { destinationGroup?.name }

    private var destinationIssue: String? {
        if case .group(let id) = destination,
           !store.virtualWorkspaces.contains(where: { $0.id == id }) {
            return String(localized: "Virtual workspace no longer exists", bundle: .ygbxResources)
        }
        return nil
    }

    private var pickCandidates: [ProjectIntentCandidate] {
        guard case .group(let gid) = destination else { return [] }
        return ProjectIntentPickList.candidates(
            workspaces: store.workspaces,
            groups: store.virtualWorkspaces,
            destinationGroupId: gid
        )
    }

    private var selectedPickIDs: [UUID] {
        pickCandidates.filter { pickSelection.contains($0.id) }.map(\.id)
    }

    private var folderCheck: AddProjectModel.NameCheck {
        AddProjectModel.checkName(folderName, in: parent)
    }

    private var cloneCheck: AddProjectModel.NameCheck {
        AddProjectModel.checkName(directoryName, in: parent)
    }

    private var repositoryURLTrimmed: String {
        repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var repositoryURLOk: Bool {
        AddProjectModel.isValidRepositoryURL(repositoryURL)
    }

    private var cloneRequest: AddProjectModel.CloneRequest? {
        guard repositoryURLOk, cloneCheck.isValid else { return nil }
        return AddProjectModel.CloneRequest(
            url: repositoryURLTrimmed,
            parent: parent,
            directoryName: cloneCheck.name,
            branch: branch,
            shallow: shallow,
            recurseSubmodules: recurseSubmodules
        )
    }

    private var sshCheck: (host: String, displayName: String?)? {
        guard let normalized = WorkspaceStore.normalizedSSHHost(sshHost) else { return nil }
        let display = sshDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return (normalized, display.isEmpty ? nil : display)
    }

    private var canGoBack: Bool { page.isForm }

    private var eyebrowText: String? {
        switch page {
        case .pick, .newGroup:
            return String(localized: "Virtual Workspace", bundle: .ygbxResources)
        case .chooser:
            return String(localized: "Workspace", bundle: .ygbxResources)
        case .newFolder, .clone, .ssh:
            return nil
        }
    }

    private var titleText: String {
        switch page {
        case .pick:
            return String.localizedStringWithFormat(
                String(localized: "Put into “%@”", bundle: .ygbxResources),
                destinationGroupName ?? ""
            )
        case .chooser:
            return String(localized: "Add Workspace", bundle: .ygbxResources)
        case .newFolder:
            return String(localized: "New Folder", bundle: .ygbxResources)
        case .clone:
            return String(localized: "Git Clone", bundle: .ygbxResources)
        case .ssh:
            return String(localized: "Connect SSH Host", bundle: .ygbxResources)
        case .newGroup:
            return String(localized: "New Virtual Workspace", bundle: .ygbxResources)
        }
    }

    private var subtitleText: String {
        switch page {
        case .pick:
            return String(localized: "Check the workspaces to put in.", bundle: .ygbxResources)
        case .chooser:
            return String(localized: "Where from?", bundle: .ygbxResources)
        case .newFolder:
            if let name = destinationGroupName {
                return String.localizedStringWithFormat(
                    String(localized: "Will be added to “%@” after creation.", bundle: .ygbxResources),
                    name
                )
            }
            return String(localized: "Will appear in the project list after creation.", bundle: .ygbxResources)
        case .clone:
            if let name = destinationGroupName {
                return String.localizedStringWithFormat(
                    String(localized: "Will be added to “%@” after cloning.", bundle: .ygbxResources),
                    name
                )
            }
            return String(localized: "Will appear in the project list after cloning.", bundle: .ygbxResources)
        case .ssh:
            if let name = destinationGroupName {
                return String.localizedStringWithFormat(
                    String(localized: "Will be added to “%@” after adding.", bundle: .ygbxResources),
                    name
                )
            }
            return String(localized: "Will appear in the project list after adding.", bundle: .ygbxResources)
        case .newGroup:
            if groupWorkspaceIds.count == 1,
               let id = groupWorkspaceIds.first,
               let workspace = store.workspaces.first(where: { $0.id == id }) {
                return String.localizedStringWithFormat(
                    String(localized: "Put “%@” in it — give it a name first.", bundle: .ygbxResources),
                    workspace.title
                )
            }
            return String(localized: "Give it a name first", bundle: .ygbxResources)
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if canGoBack {
                Button {
                    goBack()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                        Text(String(localized: "Back", bundle: .ygbxResources))
                            .font(Theme.mono(11.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.chromeMuted)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                .padding(.leading, -4)
                .padding(.bottom, 6)
            }

            if let eyebrow = eyebrowText {
                Text(verbatim: eyebrow)
                    .font(Theme.mono(10, weight: .semibold))
                    .foregroundStyle(Theme.sidebarFlowInput)
                    .tracking(1)
                    .padding(.bottom, 6)
            }

            Text(verbatim: titleText)
                .font(Theme.display(20, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)

            Text(verbatim: subtitleText)
                .font(Theme.display(12))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)

            pageBody
                .padding(.top, 13)

            footer
                .padding(.top, 14)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 24)
        .frame(width: 500, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .onChange(of: repositoryURL) { _, newValue in
            guard !directoryNameEdited else { return }
            let suggested = AddProjectModel.suggestedDirectoryName(from: newValue)
            lastSuggestedName = suggested
            directoryName = suggested ?? ""
        }
        .onChange(of: sshHost) { _, _ in
            inlineNotice = nil
        }
        .onAppear {
            if page == .newGroup {
                DispatchQueue.main.async { focus = .newGroupName }
            }
        }
    }

    @ViewBuilder
    private var pageBody: some View {
        switch page {
        case .pick:
            pickPage
        case .chooser:
            chooserPage
        case .newFolder:
            newFolderPage
        case .clone:
            clonePage
        case .ssh:
            sshPage
        case .newGroup:
            newGroupPage
        }
    }

    // MARK: - Pick page

    @ViewBuilder
    private var pickPage: some View {
        let candidates = pickCandidates
        let projection = ProjectIntentPickList.project(
            candidates,
            query: pickQuery,
            showAll: pickShowAll
        )
        let selectedCount = selectedPickIDs.count

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Text(String(localized: "Existing workspaces", bundle: .ygbxResources))
                        .font(Theme.mono(11, weight: .semibold))
                        .foregroundStyle(Theme.chromeMuted)
                    Text(verbatim: "\(candidates.count)")
                        .font(Theme.mono(10, weight: .semibold))
                        .foregroundStyle(Theme.chromeFaint)
                }
                Spacer(minLength: 6)
                if !candidates.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.12)) {
                            isPickCollapsed.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(isPickCollapsed
                                 ? String(localized: "Expand", bundle: .ygbxResources)
                                 : String(localized: "Collapse", bundle: .ygbxResources))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(isPickCollapsed ? 0 : 90))
                        }
                        .font(Theme.mono(10.5, weight: .semibold))
                        .foregroundStyle(Theme.chromeMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                }
            }
            .padding(.bottom, 7)

            if !isPickCollapsed {
                if candidates.isEmpty {
                    Text(verbatim: String.localizedStringWithFormat(
                        String(localized: "All other workspaces are already in “%@”", bundle: .ygbxResources),
                        destinationGroupName ?? ""
                    ))
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.chromeFaint)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                    )
                } else {
                    if projection.showsSearch {
                        searchRow(selectedCount: selectedCount)
                            .padding(.bottom, 7)
                    }

                    ScrollView(showsIndicators: true) {
                        LazyVStack(spacing: 1) {
                            if projection.rows.isEmpty {
                                Text(String(localized: "No matching workspaces", bundle: .ygbxResources))
                                    .font(Theme.mono(11))
                                    .foregroundStyle(Theme.chromeFaint)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 14)
                            } else {
                                ForEach(projection.rows) { candidate in
                                    pickRow(candidate)
                                }
                            }
                        }
                        .padding(1)
                    }
                    .frame(height: listHeight(rowCount: projection.rows.count, isEmpty: projection.rows.isEmpty))
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            .fill(Theme.chromeBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            .strokeBorder(Theme.chromeHairline, lineWidth: 1)
                    )

                    if projection.showsExpandToggle {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                pickShowAll.toggle()
                            }
                        } label: {
                            Text(verbatim: pickShowAll
                                 ? String(localized: "Collapse to first 5", bundle: .ygbxResources)
                                 : String.localizedStringWithFormat(
                                     String(localized: "Show %d more", bundle: .ygbxResources),
                                     max(0, candidates.count - ProjectIntentPickList.pageSize)
                                 ))
                                .font(Theme.mono(10.5, weight: .semibold))
                                .foregroundStyle(Theme.sidebarFlowInput)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .overlay(
                                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                        .strokeBorder(
                                            Theme.chromeHairline,
                                            style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                                        )
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverCursor(.pointingHand)
                        .padding(.top, 6)
                    }
                }
            }

            quickAddRow
                .padding(.top, 11)
        }
    }

    private func listHeight(rowCount: Int, isEmpty: Bool) -> CGFloat {
        if isEmpty { return 54 }
        return CGFloat(min(max(rowCount, 1), 5)) * 32 + 8
    }

    private func searchRow(selectedCount: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.chromeFaint)
            TextField(String(localized: "Search workspaces", bundle: .ygbxResources), text: $pickQuery)
                .textFieldStyle(.plain)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
                .onExitCommand {
                    if !pickQuery.isEmpty {
                        pickQuery = ""
                    } else {
                        dismiss()
                    }
                }
            if !pickQuery.isEmpty {
                Button {
                    pickQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.chromeFaint)
                }
                .buttonStyle(.plain)
                .hoverCursor(.pointingHand)
                .help(String(localized: "Clear search", bundle: .ygbxResources))
            }
            if selectedCount > 0 {
                Text(verbatim: String.localizedStringWithFormat(
                    String(localized: "Selected %d", bundle: .ygbxResources),
                    selectedCount
                ))
                .font(Theme.mono(10, weight: .semibold))
                .foregroundStyle(Theme.sidebarFlowInput)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
    }

    private func pickRow(_ candidate: ProjectIntentCandidate) -> some View {
        let isOn = pickSelection.contains(candidate.id)
        return Button {
            if isOn {
                pickSelection.remove(candidate.id)
            } else {
                pickSelection.insert(candidate.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isOn ? Theme.sidebarFlowInput : Theme.chromeMuted.opacity(0.7))
                Text(verbatim: candidate.name)
                    .font(Theme.display(12.5, weight: .medium))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if let owner = candidate.ownerGroupName {
                    Text(verbatim: String.localizedStringWithFormat(
                        String(localized: "Now in “%@”", bundle: .ygbxResources),
                        owner
                    ))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeFaint)
                    .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isOn ? Theme.sidebarFlowInput.opacity(0.08) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(candidate.pathText)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var quickAddRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Not in the list? Add a new one:", bundle: .ygbxResources))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.chromeMuted)
            HStack(spacing: 6) {
                quickButton(
                    String(localized: "New Folder", bundle: .ygbxResources),
                    systemName: "plus",
                    highlighted: true
                ) {
                    openForm(.newFolder)
                }
                quickButton(String(localized: "Open Folder…", bundle: .ygbxResources)) {
                    openDiskPanel()
                }
                quickButton(String(localized: "Clone Git…", bundle: .ygbxResources)) {
                    openForm(.clone)
                }
                quickButton(String(localized: "SSH Remote…", bundle: .ygbxResources)) {
                    openForm(.ssh)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func quickButton(
        _ title: String,
        systemName: String? = nil,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(verbatim: title)
                    .font(Theme.mono(10.5, weight: .semibold))
            }
            .foregroundStyle(highlighted ? Theme.sidebarFlowInput : Theme.chromeMuted)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(highlighted ? Theme.sidebarFlowInput.opacity(0.10) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(
                        highlighted ? Theme.sidebarFlowInput.opacity(0.65) : Theme.chromeHairline,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
    }

    // MARK: - Chooser page

    @ViewBuilder
    private var chooserPage: some View {
        VStack(spacing: 8) {
            ProjectIntentOptionRow(
                icon: "folder.badge.plus",
                title: String(localized: "Open Folder", bundle: .ygbxResources),
                detail: String(localized: "Pick a folder you already have", bundle: .ygbxResources)
            ) {
                openDiskPanel()
            }
            ProjectIntentOptionRow(
                icon: "plus.square",
                title: String(localized: "New Folder", bundle: .ygbxResources),
                detail: String(localized: "Create a new empty folder", bundle: .ygbxResources)
            ) {
                openForm(.newFolder)
            }
            ProjectIntentOptionRow(
                icon: "arrow.branch",
                title: String(localized: "Git Clone", bundle: .ygbxResources),
                detail: String(localized: "Download a repository to your computer", bundle: .ygbxResources)
            ) {
                openForm(.clone)
            }
            ProjectIntentOptionRow(
                icon: "terminal",
                title: String(localized: "SSH Remote", bundle: .ygbxResources),
                detail: String(localized: "Connect to a host over SSH", bundle: .ygbxResources)
            ) {
                openForm(.ssh)
            }
        }
    }

    // MARK: - New folder form

    @ViewBuilder
    private var newFolderPage: some View {
        let check = folderCheck
        VStack(alignment: .leading, spacing: 9) {
            fieldLabel(String(localized: "Folder name", bundle: .ygbxResources), required: true)
            TextField("my-new-project", text: $folderName)
                .textFieldStyle(.plain)
                .font(Theme.mono(12))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .bracketBorder()
                .focused($focus, equals: .folderName)
                .onSubmit { commitNewFolder() }

            HStack(spacing: 8) {
                Text(String(localized: "Save to", bundle: .ygbxResources))
                    .font(Theme.mono(10.5, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
                Text(verbatim: (parent.path as NSString).abbreviatingWithTildeInPath)
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button(String(localized: "Change…", bundle: .ygbxResources)) {
                    chooseParent()
                }
                .buttonStyle(.plain)
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.sidebarFlowInput)
                .hoverCursor(.pointingHand)
            }
            .frame(minHeight: 26)

            pathPreview(
                String(localized: "Will create:", bundle: .ygbxResources),
                destination: check.destination,
                isValid: check.isValid
            )

            if !folderName.isEmpty, let issue = check.issue {
                issueRow(issue, path: check.destination)
            }
        }
    }

    // MARK: - Clone form

    @ViewBuilder
    private var clonePage: some View {
        let check = cloneCheck
        VStack(alignment: .leading, spacing: 9) {
            fieldLabel(String(localized: "Repository URL", bundle: .ygbxResources), required: true)
            TextField("https://github.com/org/repo.git", text: $repositoryURL)
                .textFieldStyle(.plain)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .bracketBorder()
                .focused($focus, equals: .repositoryURL)
                .onSubmit { commitClone() }

            pathPreview(
                String(localized: "Will clone to:", bundle: .ygbxResources),
                destination: check.destination,
                isValid: repositoryURLOk && check.isValid
            )

            if !repositoryURLTrimmed.isEmpty, !repositoryURLOk {
                Text(String(localized: "Enter a valid repository URL", bundle: .ygbxResources))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.activityFailure)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !directoryName.isEmpty, let issue = check.issue {
                issueRow(issue, path: check.destination)
            }

            DisclosureGroup(isExpanded: $isAdvancedOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel(String(localized: "Branch (optional)", bundle: .ygbxResources), required: false)
                    TextField("Default branch", text: $branch)
                        .textFieldStyle(.plain)
                        .font(Theme.mono(11.5))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .bracketBorder()
                    fieldLabel(String(localized: "Local directory name", bundle: .ygbxResources), required: false)
                    TextField("repo", text: $directoryName)
                        .textFieldStyle(.plain)
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.chromeForeground)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .bracketBorder()
                        .focused($focus, equals: .directoryName)
                        .onSubmit { commitClone() }
                        .onChange(of: directoryName) { _, newValue in
                            if let lastSuggestedName, newValue == lastSuggestedName { return }
                            directoryNameEdited = true
                        }
                    HStack(spacing: 8) {
                        Text(String(localized: "Save location", bundle: .ygbxResources))
                            .font(Theme.mono(10.5, weight: .semibold))
                            .foregroundStyle(Theme.chromeMuted)
                        Text(verbatim: (parent.path as NSString).abbreviatingWithTildeInPath)
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.chromeForeground)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button(String(localized: "Change…", bundle: .ygbxResources)) {
                            chooseParent()
                        }
                        .buttonStyle(.plain)
                        .font(Theme.mono(10.5, weight: .semibold))
                        .foregroundStyle(Theme.sidebarFlowInput)
                        .hoverCursor(.pointingHand)
                    }
                    Toggle(String(localized: "Shallow clone (--depth 1)", bundle: .ygbxResources), isOn: $shallow)
                        .font(Theme.mono(10.5))
                    Toggle(String(localized: "Include submodules", bundle: .ygbxResources), isOn: $recurseSubmodules)
                        .font(Theme.mono(10.5))
                }
                .padding(.top, 6)
            } label: {
                Text(String(localized: "More Options", bundle: .ygbxResources))
                    .font(Theme.mono(10.5, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
            }
            .tint(Theme.chromeForeground)
        }
    }

    // MARK: - SSH form

    @ViewBuilder
    private var sshPage: some View {
        VStack(alignment: .leading, spacing: 9) {
            fieldLabel(String(localized: "SSH host", bundle: .ygbxResources), required: true)
            TextField("user@host", text: $sshHost)
                .textFieldStyle(.plain)
                .font(Theme.mono(12))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .bracketBorder()
                .focused($focus, equals: .sshHost)
                .onSubmit { commitSSH() }
            fieldLabel(String(localized: "Display name (optional)", bundle: .ygbxResources), required: false)
            TextField(String(localized: "Defaults to destination", bundle: .ygbxResources), text: $sshDisplayName)
                .textFieldStyle(.plain)
                .font(Theme.mono(12))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .bracketBorder()
            if let inlineNotice {
                Text(verbatim: inlineNotice)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.activityFailure)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - New virtual workspace form

    @ViewBuilder
    private var newGroupPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldLabel(String(localized: "Name", bundle: .ygbxResources), required: true)
            TextField(String(localized: "e.g. Rarely Used Projects / Endless series", bundle: .ygbxResources), text: $newGroupName)
                .textFieldStyle(.plain)
                .font(Theme.mono(12))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .bracketBorder()
                .focused($focus, equals: .newGroupName)
                .onSubmit { commitNewGroup() }
            HStack(spacing: 10) {
                Text(String(localized: "Color", bundle: .ygbxResources))
                    .font(Theme.mono(10.5, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
                HStack(spacing: 8) {
                    ForEach(VirtualWorkspaceColor.allCases) { candidate in
                        let isOn = newGroupColor == candidate
                        Button {
                            newGroupColor = candidate
                        } label: {
                            Circle()
                                .fill(candidate.accentColor)
                                .frame(width: 15, height: 15)
                                .overlay {
                                    if isOn {
                                        Circle().strokeBorder(Theme.chromeForeground, lineWidth: 1.5)
                                    }
                                }
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .hoverCursor(.pointingHand)
                        .help(candidate.title)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Shared field helpers

    private func fieldLabel(_ title: String, required: Bool) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: title)
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted)
            if required {
                Text(verbatim: "*")
                    .font(Theme.mono(10.5))
                    .foregroundStyle(.red)
            }
        }
    }

    private func pathPreview(_ label: String, destination: URL, isValid: Bool) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: label)
                .font(Theme.display(10.5))
                .foregroundStyle(Theme.chromeMuted)
            Text(verbatim: (destination.path as NSString).abbreviatingWithTildeInPath)
                .font(Theme.mono(10.5))
                .foregroundStyle(isValid ? Theme.sidebarFlowDone : Theme.activityFailure)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .overlay(Rectangle().stroke(Theme.chromeHairline, lineWidth: 1))
    }

    private func issueRow(_ issue: AddProjectModel.NameIssue, path: URL) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: issueMessage(issue))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.activityFailure)
                .fixedSize(horizontal: false, vertical: true)
            if issue == .alreadyExists {
                Button(String(localized: "Open it instead", bundle: .ygbxResources)) {
                    openExistingPath(path)
                }
                .buttonStyle(.plain)
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.sidebarFlowInput)
                .hoverCursor(.pointingHand)
            }
            Spacer(minLength: 0)
        }
    }

    private func issueMessage(_ issue: AddProjectModel.NameIssue) -> String {
        switch issue {
        case .empty:
            return String(localized: "Enter a folder name", bundle: .ygbxResources)
        case .dot:
            return String(localized: "Use a name other than . or ..", bundle: .ygbxResources)
        case .separatorOrControl:
            return String(localized: "Names cannot contain / or control characters", bundle: .ygbxResources)
        case .padded:
            return String(localized: "Names cannot start or end with spaces", bundle: .ygbxResources)
        case .alreadyExists:
            return String(localized: "A folder already exists here — nothing will be overwritten", bundle: .ygbxResources)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        let note = footerNote
        return HStack(spacing: 8) {
            Text(verbatim: note.text)
                .font(Theme.mono(10))
                .foregroundStyle(note.color)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            BracketButton("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if let primary = primaryAction {
                primaryButton(primary.title, disabled: primary.disabled, action: primary.run)
            }
        }
    }

    private func primaryButton(_ title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(Theme.mono(11.5, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .fill(Theme.sidebarFlowInput.opacity(disabled ? 0.06 : 0.18))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .strokeBorder(Theme.sidebarFlowInput.opacity(disabled ? 0.35 : 1), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private var primaryAction: PrimaryAction? {
        switch page {
        case .chooser:
            return nil
        case .pick:
            let count = selectedPickIDs.count
            return PrimaryAction(
                title: String.localizedStringWithFormat(
                    String(localized: "Put In (%d)", bundle: .ygbxResources),
                    count
                ),
                disabled: count == 0 || destinationIssue != nil,
                run: { commitPick() }
            )
        case .newFolder:
            let inGroup = destinationGroupName != nil
            return PrimaryAction(
                title: inGroup
                    ? String(localized: "Create & Put In", bundle: .ygbxResources)
                    : String(localized: "Create", bundle: .ygbxResources),
                disabled: !folderCheck.isValid || destinationIssue != nil,
                run: { commitNewFolder() }
            )
        case .clone:
            let inGroup = destinationGroupName != nil
            let valid = repositoryURLOk && cloneCheck.isValid && destinationIssue == nil
            return PrimaryAction(
                title: inGroup
                    ? String(localized: "Clone & Put In", bundle: .ygbxResources)
                    : String(localized: "Clone", bundle: .ygbxResources),
                disabled: !valid,
                run: { commitClone() }
            )
        case .ssh:
            let inGroup = destinationGroupName != nil
            return PrimaryAction(
                title: inGroup
                    ? String(localized: "Add & Put In", bundle: .ygbxResources)
                    : String(localized: "Add", bundle: .ygbxResources),
                disabled: sshCheck == nil || destinationIssue != nil,
                run: { commitSSH() }
            )
        case .newGroup:
            let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
            let valid = !trimmed.isEmpty
                && store.virtualWorkspaceNameError(newGroupName) == nil
                && !groupWorkspaceIds.isEmpty
            return PrimaryAction(
                title: String(localized: "Create & Put In", bundle: .ygbxResources),
                disabled: !valid,
                run: { commitNewGroup() }
            )
        }
    }

    private var footerNote: (text: String, color: Color) {
        if let issue = destinationIssue {
            return (issue, Theme.activityFailure)
        }
        switch page {
        case .pick:
            let movingFromOtherGroup = selectedPickIDs.contains { id in
                pickCandidates.first(where: { $0.id == id })?.ownerGroupName != nil
            }
            if movingFromOtherGroup {
                return (
                    String(localized: "Selected workspaces will move here from their current virtual workspace", bundle: .ygbxResources),
                    Theme.chromeMuted
                )
            }
            return (
                String(localized: "Only changes sidebar grouping; disk folders stay untouched.", bundle: .ygbxResources),
                Theme.chromeMuted
            )
        case .chooser:
            return (pageNotice ?? "", Theme.sidebarFlowApproval)
        case .newFolder:
            return (
                String(localized: "Opens automatically after creation", bundle: .ygbxResources),
                Theme.chromeMuted
            )
        case .clone:
            return (
                String(localized: "Clones in the background; you'll be notified when done.", bundle: .ygbxResources),
                Theme.chromeMuted
            )
        case .ssh:
            let host = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if !host.isEmpty, sshCheck == nil {
                return (
                    String(localized: "Enter a valid SSH destination", bundle: .ygbxResources),
                    Theme.activityFailure
                )
            }
            return (
                String(localized: "Visible in the sidebar after adding.", bundle: .ygbxResources),
                Theme.chromeMuted
            )
        case .newGroup:
            let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return (
                    String(localized: "Give it a name first", bundle: .ygbxResources),
                    Theme.sidebarFlowApproval
                )
            }
            if let error = store.virtualWorkspaceNameError(newGroupName) {
                return (error, Theme.activityFailure)
            }
            return (
                String(localized: "Only changes sidebar grouping; disk folders stay untouched.", bundle: .ygbxResources),
                Theme.chromeMuted
            )
        }
    }

    // MARK: - Navigation

    private func openForm(_ target: Page) {
        guard target.isForm else { return }
        pageNotice = nil
        inlineNotice = nil
        backPage = page
        page = target
        DispatchQueue.main.async {
            switch target {
            case .newFolder:
                focus = .folderName
            case .clone:
                focus = .repositoryURL
            case .ssh:
                focus = .sshHost
            default:
                break
            }
        }
    }

    private func goBack() {
        guard canGoBack else { return }
        pageNotice = nil
        inlineNotice = nil
        page = backPage
        focus = nil
    }

    // MARK: - NSOpenPanel

    private func openDiskPanel() {
        pageNotice = nil
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.directoryURL = store.active?.workingDirectory.deletingLastPathComponent()
            ?? FileManager.default.homeDirectoryForCurrentUser
        panel.title = String(localized: "Open Folder", bundle: .ygbxResources)
        panel.message = String(
            localized: "Choose one or more folders. Already-open folders are grouped without reopening.",
            bundle: .ygbxResources
        )
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard !urls.isEmpty else { return }
        switch destination {
        case .root:
            let classified = VirtualWorkspaceDiskFolder.classify(urls, workspaces: store.workspaces)
            guard !classified.newURLs.isEmpty else {
                pageNotice = String(
                    localized: "Already in the project list — not opened again.",
                    bundle: .ygbxResources
                )
                return
            }
            let ids = store.commitProjectIntent(urls: classified.newURLs, to: .root, activateOpened: false)
            guard !ids.isEmpty else { return }
            dismiss()
        case .group(let gid):
            guard store.virtualWorkspaces.contains(where: { $0.id == gid }) else { return }
            let ids = store.commitProjectIntent(urls: urls, to: .group(gid), activateOpened: false)
            guard !ids.isEmpty else { return }
            dismiss()
        case .new:
            dismiss()
        }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = parent
        panel.title = String(localized: "Save location", bundle: .ygbxResources)
        if panel.runModal() == .OK, let url = panel.url {
            parent = url.standardizedFileURL
        }
    }

    // MARK: - Commit

    private func commitPick() {
        let ids = selectedPickIDs
        guard !ids.isEmpty, case .group(let gid) = destination,
              store.virtualWorkspaces.contains(where: { $0.id == gid }) else { return }
        store.assignWorkspaces(ids, to: gid)
        dismiss()
    }

    private func commitNewFolder() {
        let check = folderCheck
        guard check.isValid, destinationIssue == nil else { return }
        let ids: [UUID]
        switch destination {
        case .root:
            ids = store.commitProjectIntent(
                urls: [],
                createURLs: [check.destination],
                to: .root,
                activateOpened: false
            )
        case .group(let gid):
            guard store.virtualWorkspaces.contains(where: { $0.id == gid }) else { return }
            ids = store.commitProjectIntent(
                urls: [],
                createURLs: [check.destination],
                to: .group(gid),
                activateOpened: false
            )
        case .new:
            return
        }
        guard !ids.isEmpty else { return }
        dismiss()
    }

    private func openExistingPath(_ url: URL) {
        guard destinationIssue == nil else { return }
        switch destination {
        case .root:
            store.commitProjectIntent(urls: [url], to: .root, activateOpened: false)
        case .group(let gid):
            guard store.virtualWorkspaces.contains(where: { $0.id == gid }) else { return }
            store.commitProjectIntent(urls: [url], to: .group(gid), activateOpened: false)
        case .new:
            return
        }
        dismiss()
    }

    private func commitClone() {
        guard let request = cloneRequest, destinationIssue == nil else { return }
        if case .group(let gid) = destination,
           !store.virtualWorkspaces.contains(where: { $0.id == gid }) { return }
        let item = ProjectIntentRules.makeClone(request)
        BackgroundCloneCenter.shared.enqueue([item], into: store, destination: destination)
        dismiss()
    }

    private func commitSSH() {
        guard let check = sshCheck, destinationIssue == nil else { return }
        switch destination {
        case .root:
            if store.workspaces.contains(where: { $0.sshRemoteHost == check.host }) {
                inlineNotice = String(
                    localized: "This host is already in the project list.",
                    bundle: .ygbxResources
                )
                return
            }
            store.commitProjectIntent(
                urls: [],
                sshHosts: [(check.host, check.displayName)],
                to: .root,
                activateOpened: false
            )
        case .group(let gid):
            guard store.virtualWorkspaces.contains(where: { $0.id == gid }) else { return }
            store.commitProjectIntent(
                urls: [],
                sshHosts: [(check.host, check.displayName)],
                to: .group(gid),
                activateOpened: false
            )
        case .new:
            return
        }
        dismiss()
    }

    private func commitNewGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, store.virtualWorkspaceNameError(newGroupName) == nil else { return }
        guard store.createVirtualWorkspace(
            name: name,
            color: newGroupColor,
            workspaceIds: groupWorkspaceIds
        ) != nil else { return }
        dismiss()
    }
}

// MARK: - Option row (Add Workspace chooser)

private struct ProjectIntentOptionRow: View {
    let icon: String
    let title: String
    let detail: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                        .fill(Theme.sidebarFlowInput.opacity(0.13))
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.sidebarFlowInput)
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(Theme.display(13.5, weight: .semibold))
                        .foregroundStyle(Theme.chromeForeground)
                    Text(verbatim: detail)
                        .font(Theme.display(11.5))
                        .foregroundStyle(Theme.chromeMuted)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.chromeFaint)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(isHovered ? Theme.sidebarFlowInput.opacity(0.08) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(
                        isHovered ? Theme.sidebarFlowInput.opacity(0.7) : Theme.chromeHairline,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .onHover { isHovered = $0 }
    }
}
