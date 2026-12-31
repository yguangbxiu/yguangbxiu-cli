import AppKit
import SwiftUI

/// The single unified "Add / File Projects" sheet. Every entry point
/// (sidebar ＋ / ⌘O, aggregate-card ＋ / context menu, project-row "Move to…")
/// lands here with a different `ProjectIntentRequest.Initial`, never in a
/// second competing form:
///
///   01  Where it lands  — 不分组 / existing virtual workspace / new group
///   02  Where it comes from — existing / local disk / new folder / Git clone / SSH
///   03  Staging basket  — cross-source accumulated rows, one commit unit
///
/// Side-effect ordering: all field/destination validation happens before any
/// disk or network work. Fast sources commit through
/// `WorkspaceStore.commitProjectIntent` and close the sheet at once; clone rows
/// are handed to `BackgroundCloneCenter`, which keeps cloning after the sheet
/// closes and commits + notifies when each clone finishes.
struct ProjectIntentSheet: View {
    enum SourceField: Hashable {
        case folderName
        case repositoryURL
        case directoryName
        case sshHost
    }

    enum DestinationKind: Equatable {
        case root
        case group(UUID)
        case new
    }

    let store: WorkspaceStore
    let request: ProjectIntentRequest
    let initialParent: URL
    let onSmartSuggestions: (() -> Void)?
    let dismiss: () -> Void

    @State private var destKind: DestinationKind
    @State private var newGroupName = ""
    @State private var newGroupColor: VirtualWorkspaceColor = .violet

    @State private var source: ProjectIntentSource
    @State private var staged: [ProjectIntentItem] = []
    @State private var formError: String?
    @State private var formNotice: String?

    // Existing projects tab
    @State private var selectedExisting: Set<UUID> = []

    // Local disk tab (pending rows, not yet in the staging basket)
    @State private var selectedDiskURLs: [URL] = []
    @State private var diskNotice: String?

    // New folder tab
    @State private var parent: URL
    @State private var folderName = ""
    @State private var folderError: String?

    // Git clone tab
    @State private var repositoryURL = ""
    @State private var directoryName = ""
    @State private var directoryNameEdited = false
    @State private var lastSuggestedName: String?
    @State private var branch = ""
    @State private var shallow = false
    @State private var recurseSubmodules = false

    // SSH tab
    @State private var sshHost = ""
    @State private var sshDisplayName = ""

    @FocusState private var focus: SourceField?

    init(
        store: WorkspaceStore,
        request: ProjectIntentRequest,
        initialParent: URL,
        onSmartSuggestions: (() -> Void)? = nil,
        dismiss: @escaping () -> Void
    ) {
        self.store = store
        self.request = request
        self.initialParent = initialParent
        self.onSmartSuggestions = onSmartSuggestions
        self.dismiss = dismiss

        let owned = SidebarListRules.ownedWorkspaceIds(in: store.virtualWorkspaces)
        let allowed = Set(
            store.workspaces
                .filter { $0.worktreeParentId == nil && !owned.contains($0.id) }
                .map(\.id)
        )
        var initialDest: DestinationKind = .root
        var initialSource: ProjectIntentSource = .existing
        var preselectedStaged: [ProjectIntentItem] = []
        switch request.initial {
        case .addProject:
            initialDest = .root
            initialSource = .existing
        case .group(let groupId):
            initialDest = store.virtualWorkspaces.contains(where: { $0.id == groupId })
                ? .group(groupId)
                : .new
            initialSource = .existing
        case .newGroup(let preselected):
            initialDest = .new
            initialSource = .existing
            let chosen = Set(preselected.filter { allowed.contains($0) })
            for workspace in store.workspaces where chosen.contains(workspace.id) {
                preselectedStaged.append(ProjectIntentRules.makeAssign(workspace))
            }
        }
        _destKind = State(initialValue: initialDest)
        _source = State(initialValue: initialSource)
        _staged = State(initialValue: preselectedStaged)
        _parent = State(initialValue: initialParent)
    }

    // MARK: - Derived state

    private var destination: VirtualWorkspaceDestination {
        switch destKind {
        case .root: return .root
        case .group(let id): return .group(id)
        case .new:
            return .new(
                name: newGroupName.trimmingCharacters(in: .whitespacesAndNewlines),
                color: newGroupColor
            )
        }
    }

    private var currentDestinationError: String? {
        store.virtualWorkspaceDestinationError(destination)
    }

    private var trimmedName: String {
        newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var destinationTitle: String {
        switch destKind {
        case .root:
            return String(localized: "No group", bundle: .ygbxResources)
        case .group(let id):
            return store.virtualWorkspaces.first(where: { $0.id == id })?.name
                ?? String(localized: "No group", bundle: .ygbxResources)
        case .new:
            return trimmedName.isEmpty
                ? String(localized: "New Virtual Workspace", bundle: .ygbxResources)
                : trimmedName
        }
    }

    private var canSubmit: Bool {
        !staged.isEmpty && currentDestinationError == nil
    }

    private var folderCheck: AddProjectModel.NameCheck {
        AddProjectModel.checkName(folderName, in: parent)
    }

    private var cloneCheck: AddProjectModel.NameCheck {
        AddProjectModel.checkName(directoryName, in: parent)
    }

    private var cloneRequest: AddProjectModel.CloneRequest? {
        guard AddProjectModel.isValidRepositoryURL(repositoryURL), cloneCheck.isValid else {
            return nil
        }
        return AddProjectModel.CloneRequest(
            url: repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines),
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

    private var selectableProjects: [Workspace] {
        store.workspaces.filter { $0.worktreeParentId == nil }
    }

    private var ownedIds: Set<UUID> {
        SidebarListRules.ownedWorkspaceIds(in: store.virtualWorkspaces)
    }

    private var availableExistingIds: [UUID] {
        selectableProjects.filter { !ownedIds.contains($0.id) }.map(\.id)
    }

    private var allAvailableSelected: Bool {
        !availableExistingIds.isEmpty && availableExistingIds.allSatisfy { selectedExisting.contains($0) }
    }

    private var submitLabel: String {
        let count = staged.count
        let base: String
        if destKind == .root {
            base = String.localizedStringWithFormat(
                String(localized: "Add directly (%d)", bundle: .ygbxResources), count
            )
        } else {
            base = String.localizedStringWithFormat(
                String(localized: "Add and file into “%@” (%d)", bundle: .ygbxResources),
                destinationTitle, count
            )
        }
        return base
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "ADD / FILE PROJECT", bundle: .ygbxResources))
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted)
                .tracking(1.2)
                .padding(.bottom, 10)

            Text(String(localized: "Add / File Projects", bundle: .ygbxResources))
                .font(Theme.display(20, weight: .semibold))
                .foregroundStyle(Theme.chromeForeground)

            Text(String.localizedStringWithFormat(
                String(localized: "Destination: %@ · mix sources into one basket and commit once.", bundle: .ygbxResources),
                destinationTitle
            ))
                .font(Theme.display(12))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)

            Rectangle()
                .fill(Theme.chromeHairline)
                .frame(width: 32, height: 1)
                .padding(.vertical, 14)

            ScrollView(showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    destinationSection
                    sourceSection
                    basketSection
                }
            }
            .frame(maxHeight: 420)

            HStack(spacing: 10) {
                if let onSmartSuggestions {
                    Button(action: onSmartSuggestions) {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 9.5, weight: .medium))
                            Text(String(localized: "Smart Cleanup Suggestions", bundle: .ygbxResources))
                                .font(Theme.mono(10))
                        }
                        .foregroundStyle(Theme.chromeMuted)
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                    .help(String(localized: "Suggestions are never applied automatically.", bundle: .ygbxResources))
                }
                Spacer(minLength: 0)
                BracketButton("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                BracketButton(submitLabel, localizesTitle: false) { submit() }
                    .disabled(!canSubmit)
                    .opacity(canSubmit ? 1 : 0.4)
            }
            .padding(.top, 16)
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 24)
        .frame(width: 600, alignment: .topLeading)
        .background(Theme.chromeBackground)
        .preferredColorScheme(Theme.chromeColorScheme)
        .onChange(of: repositoryURL) { _, newValue in
            guard !directoryNameEdited else { return }
            let suggested = AddProjectModel.suggestedDirectoryName(from: newValue)
            lastSuggestedName = suggested
            directoryName = suggested ?? ""
        }
    }

    // MARK: - 01 Destination

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(
                "01",
                String(localized: "Where it lands", bundle: .ygbxResources),
                hint: String(localized: "Exclusive membership · sidebar only, disk folders untouched", bundle: .ygbxResources)
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    destinationChip(
                        kind: .root,
                        title: String(localized: "No group", bundle: .ygbxResources),
                        systemName: "folder",
                        help: String(localized: "Shown directly in the project list, not in a virtual workspace", bundle: .ygbxResources)
                    )
                    ForEach(store.virtualWorkspaces) { group in
                        destinationChip(
                            kind: .group(group.id),
                            title: group.name,
                            systemName: "square.stack"
                        )
                        .help(group.color.title)
                    }
                    destinationChip(
                        kind: .new,
                        title: String(localized: "New Virtual Workspace", bundle: .ygbxResources),
                        systemName: "plus"
                    )
                }
            }

            if destKind == .new {
                VStack(alignment: .leading, spacing: 7) {
                    TextField(
                        String(localized: "e.g. Rarely Used Projects / Endless series", bundle: .ygbxResources),
                        text: $newGroupName
                    )
                    .textFieldStyle(.plain)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .bracketBorder()

                    HStack(spacing: 8) {
                        ForEach(VirtualWorkspaceColor.allCases) { candidate in
                            let isOn = newGroupColor == candidate
                            Button {
                                newGroupColor = candidate
                            } label: {
                                Circle()
                                    .fill(candidate.accentColor)
                                    .frame(width: 16, height: 16)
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
                        }
                    }

                    if let error = currentDestinationError {
                        Text(verbatim: error)
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.activityFailure)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.bottom, 14)
    }

    private func sectionLabel(_ index: String, _ title: String, hint: String? = nil) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: index)
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.sidebarFlowInput)
            Text(verbatim: title)
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted)
            if let hint {
                Spacer(minLength: 8)
                Text(verbatim: hint)
                    .font(Theme.mono(9.5))
                    .foregroundStyle(Theme.chromeFaint)
                    .lineLimit(1)
            }
        }
    }

    private func destinationChip(
        kind: DestinationKind,
        title: String,
        systemName: String,
        help: String? = nil
    ) -> some View {
        let isOn = destKind == kind
        return Button {
            destKind = kind
            formError = nil
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(verbatim: title)
                    .font(Theme.mono(11, weight: isOn ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? Theme.chromeForeground : Theme.chromeMuted)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOn ? Theme.sidebarFlowInput.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isOn ? Theme.sidebarFlowInput : Theme.chromeHairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .help(help ?? "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - 02 Source

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel(
                "02",
                String(localized: "Where it comes from", bundle: .ygbxResources),
                hint: String(localized: "Switch tabs without losing staged items", bundle: .ygbxResources)
            )
            .padding(.bottom, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(ProjectIntentSource.allCases) { item in
                        let count = staged.filter { $0.kind == kind(for: item) }.count
                        sourceTab(item, count: count)
                    }
                }
            }
            .padding(.bottom, 10)

            switch source {
            case .existing: existingSourceView
            case .disk: diskSourceView
            case .newFolder: newFolderSourceView
            case .clone: cloneSourceView
            case .ssh: sshSourceView
            }

            if let formError {
                Text(verbatim: formError)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.activityFailure)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            if let formNotice {
                Text(verbatim: formNotice)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
        .padding(.bottom, 14)
    }

    private func kind(for source: ProjectIntentSource) -> ProjectIntentKind {
        switch source {
        case .existing: return .assign
        case .disk: return .open
        case .newFolder: return .create
        case .clone: return .clone
        case .ssh: return .ssh
        }
    }

    private func sourceTab(_ item: ProjectIntentSource, count: Int) -> some View {
        let isOn = source == item
        return Button {
            source = item
            formError = nil
            formNotice = nil
        } label: {
            HStack(spacing: 4) {
                Image(systemName: item.systemName)
                    .font(.system(size: 10, weight: .semibold))
                Text(verbatim: item.title)
                    .font(Theme.mono(11, weight: isOn ? .semibold : .regular))
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(Theme.mono(9.5, weight: .semibold))
                        .foregroundStyle(Theme.sidebarFlowInput)
                }
            }
            .foregroundStyle(isOn ? Theme.chromeForeground : Theme.chromeMuted)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOn ? Theme.chromeBackground.opacity(0.08) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isOn ? Theme.chromeHairline : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverCursor(.pointingHand)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func addToBasketButton(_ title: String = "Add to basket", action: @escaping () -> Void) -> some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                action()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                    Text(verbatim: title)
                        .font(Theme.mono(10.5, weight: .semibold))
                }
                .foregroundStyle(Theme.sidebarFlowInput)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.chromeHairline, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
        }
        .padding(.top, 8)
    }

    // MARK: - Source: existing

    private var existingSourceView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(String(localized: "Check open projects to file (exclusive ownership).", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if !availableExistingIds.isEmpty {
                    Button {
                        if allAvailableSelected {
                            for id in availableExistingIds { selectedExisting.remove(id) }
                        } else {
                            selectedExisting.formUnion(availableExistingIds)
                        }
                    } label: {
                        Text(String(localized: "Select all", bundle: .ygbxResources))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.chromeMuted)
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .hoverCursor(.pointingHand)
                }
            }

            pickList(height: 152) {
                ForEach(selectableProjects) { workspace in
                    existingPickRow(workspace)
                }
            }

            addToBasketButton(String(localized: "Add checked to basket", bundle: .ygbxResources)) {
                stageCheckedExisting()
            }
        }
    }

    private func existingPickRow(_ workspace: Workspace) -> some View {
        let owner = store.ownerVirtualWorkspace(for: workspace.id)
        let isDisabled = owner != nil
        let isOn = !isDisabled && selectedExisting.contains(workspace.id)
        let ownerText: String? = owner.map {
            String.localizedStringWithFormat(
                String(localized: "Already in “%@”", bundle: .ygbxResources), $0.name
            )
        }
        return Button {
            guard !isDisabled else { return }
            if selectedExisting.contains(workspace.id) {
                selectedExisting.remove(workspace.id)
            } else {
                selectedExisting.insert(workspace.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isOn ? Theme.sidebarFlowInput : Theme.chromeMuted.opacity(0.7))
                Text(verbatim: workspace.title)
                    .font(Theme.display(12.5))
                    .foregroundStyle(isDisabled ? Theme.chromeFaint : Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if let ownerText {
                    Text(verbatim: ownerText)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeFaint)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.75 : 1)
    }

    private func stageCheckedExisting() {
        var added = 0
        var duplicates = 0
        for workspace in selectableProjects where selectedExisting.contains(workspace.id) {
            let item = ProjectIntentRules.makeAssign(workspace)
            let outcome = ProjectIntentRules.stage(item, staged: staged, workspaces: store.workspaces)
            if outcome.duplicate {
                duplicates += 1
            } else if outcome.item != nil {
                staged.append(item)
                selectedExisting.remove(workspace.id)
                added += 1
            }
        }
        formError = nil
        formNotice = notice(added: added, duplicates: duplicates, invalid: 0, downgraded: 0)
    }

    private func notice(added: Int, duplicates: Int, invalid: Int, downgraded: Int) -> String? {
        var parts: [String] = []
        if added > 0 {
            parts.append(String.localizedStringWithFormat(
                String(localized: "%d added to basket", bundle: .ygbxResources), added
            ))
        }
        if downgraded > 0 {
            parts.append(String(localized: "Already-open folders will only be filed", bundle: .ygbxResources))
        }
        if duplicates > 0 {
            parts.append(String(localized: "Duplicate paths were skipped", bundle: .ygbxResources))
        }
        if invalid > 0 {
            parts.append(String(localized: "Some selected paths are not folders and were skipped.", bundle: .ygbxResources))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Source: local disk

    private var diskSourceView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Choose folders from disk or drop them here. Already-open folders are filed without reopening.", bundle: .ygbxResources))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.chromeMuted)
                .fixedSize(horizontal: false, vertical: true)

            Button { chooseDiskFolders() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11, weight: .medium))
                    Text(String(localized: "Add folders from disk…", bundle: .ygbxResources))
                        .font(Theme.mono(11, weight: .semibold))
                    Spacer(minLength: 0)
                    Text(String(localized: "Or drop folders here", bundle: .ygbxResources))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.chromeFaint)
                }
                .foregroundStyle(Theme.chromeMuted)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .bracketBorder()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .dropDestination(for: URL.self) { urls, _ in
                let folders = urls.filter(isDirectory)
                guard !folders.isEmpty else { return false }
                acceptDiskURLs(folders)
                return true
            }

            if !selectedDiskURLs.isEmpty {
                pickList(height: 112) {
                    ForEach(selectedDiskURLs, id: \.self) { url in
                        diskPickRow(url)
                    }
                }
            }
            if let diskNotice {
                Text(verbatim: diskNotice)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            addToBasketButton(String(localized: "Add checked to basket", bundle: .ygbxResources)) {
                stageDiskSelection()
            }
        }
    }

    private func diskPickRow(_ url: URL) -> some View {
        let key = ProjectIntentRules.diskKey(url)
        let existing = store.workspaces.first(where: { workspace in
            guard workspace.worktreeParentId == nil, workspace.sshRemoteHost == nil else { return false }
            return ProjectIntentRules.diskKey(workspace.rootDirectory) == key
        })
        return HStack(spacing: 8) {
            Image(systemName: "checkmark.square.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.sidebarFlowInput)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: url.lastPathComponent)
                    .font(Theme.display(12))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                Text(verbatim: (url.path as NSString).abbreviatingWithTildeInPath)
                    .font(Theme.mono(9.5))
                    .foregroundStyle(Theme.chromeMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Text(existing == nil
                 ? String(localized: "NEW", bundle: .ygbxResources)
                 : String(localized: "File only", bundle: .ygbxResources))
                .font(Theme.mono(9.5, weight: .semibold))
                .foregroundStyle(existing == nil ? Theme.sidebarFlowDone : Theme.chromeMuted)
                .fixedSize()
            Button {
                selectedDiskURLs.removeAll { $0 == url }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(String(localized: "Remove folder", bundle: .ygbxResources))
        }
        .padding(.horizontal, 8)
        .frame(height: 31)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chooseDiskFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.directoryURL = store.active?.workingDirectory.deletingLastPathComponent()
            ?? FileManager.default.homeDirectoryForCurrentUser
        panel.title = String(localized: "Add folders from disk", bundle: .ygbxResources)
        panel.message = String(localized: "Choose one or more folders. Already-open folders are grouped without reopening.", bundle: .ygbxResources)
        guard panel.runModal() == .OK else { return }
        acceptDiskURLs(panel.urls)
    }

    private func acceptDiskURLs(_ urls: [URL]) {
        var seen = Set(selectedDiskURLs.map { ProjectIntentRules.diskKey($0) })
        var added = 0
        var invalid = 0
        for raw in urls {
            let url = canonicalDiskPath(raw)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                invalid += 1
                continue
            }
            if seen.insert(url.path).inserted {
                selectedDiskURLs.append(url)
                added += 1
            }
        }
        var parts: [String] = []
        if added > 0 {
            parts.append(String.localizedStringWithFormat(
                String(localized: "%d folder(s) selected", bundle: .ygbxResources), added
            ))
        }
        if invalid > 0 {
            parts.append(String(localized: "Some selected paths are not folders and were skipped.", bundle: .ygbxResources))
        }
        diskNotice = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func stageDiskSelection() {
        let result = ProjectIntentRules.stageDiskURLs(
            selectedDiskURLs,
            staged: staged,
            workspaces: store.workspaces
        )
        staged.append(contentsOf: result.items)
        if result.items.count == selectedDiskURLs.count {
            selectedDiskURLs.removeAll()
            diskNotice = nil
        } else {
            let stagedKeys = Set(result.items.map(\.dedupKey))
            selectedDiskURLs.removeAll { stagedKeys.contains(ProjectIntentRules.diskKey($0).lowercased()) }
            diskNotice = String(localized: "Duplicate paths were skipped", bundle: .ygbxResources)
        }
        formError = nil
        formNotice = notice(
            added: result.items.count,
            duplicates: result.duplicate,
            invalid: result.invalid,
            downgraded: result.downgraded
        )
    }

    // MARK: - Source: new folder

    private var newFolderSourceView: some View {
        VStack(alignment: .leading, spacing: 8) {
            parentField
            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Folder name", required: true)
                TextField("my-new-project", text: $folderName)
                    .textFieldStyle(.plain)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .bracketBorder()
                    .focused($focus, equals: .folderName)
                    .onSubmit { stageNewFolder() }
                    .onChange(of: folderName) { _, _ in folderError = nil }
                pathPreview(
                    label: "Will create",
                    destination: folderCheck.destination,
                    check: folderCheck
                )
                if let issue = folderCheck.issue {
                    issueRow(issue, isClone: false)
                }
                if let folderError {
                    Text(verbatim: folderError)
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.activityFailure)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            addToBasketButton(String(localized: "Add to basket", bundle: .ygbxResources)) {
                stageNewFolder()
            }
        }
    }

    private func stageNewFolder() {
        let check = folderCheck
        guard check.isValid else { return }
        let outcome = ProjectIntentRules.stage(
            ProjectIntentRules.makeNewFolder(check),
            staged: staged,
            workspaces: store.workspaces
        )
        if outcome.duplicate {
            formError = String(localized: "Already in the basket", bundle: .ygbxResources)
            return
        }
        if let item = outcome.item {
            staged.append(item)
            folderName = ""
            formError = nil
            formNotice = notice(
                added: 1,
                duplicates: 0,
                invalid: 0,
                downgraded: outcome.downgradedToAssign ? 1 : 0
            )
        }
    }

    // MARK: - Source: Git clone

    private var cloneSourceView: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                fieldLabel("Repository URL", required: true)
                TextField("https://github.com/org/repo.git or git@host:org/repo.git", text: $repositoryURL)
                    .textFieldStyle(.plain)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .bracketBorder()
                    .focused($focus, equals: .repositoryURL)
                    .onSubmit { focus = .directoryName }
                Text(String(localized: "HTTPS / SSH / self-hosted URLs. Authentication uses your git credential helper or SSH agent; no password is collected here.", bundle: .ygbxResources))
                    .font(Theme.mono(9.5))
                    .foregroundStyle(Theme.chromeMuted.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }

            parentField

            VStack(alignment: .leading, spacing: 5) {
                fieldLabel("Local directory name", required: true)
                TextField("repo", text: $directoryName)
                    .textFieldStyle(.plain)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .bracketBorder()
                    .focused($focus, equals: .directoryName)
                    .onSubmit { stageClone() }
                    .onChange(of: directoryName) { _, newValue in
                        if let lastSuggestedName, newValue == lastSuggestedName { return }
                        directoryNameEdited = true
                    }
                pathPreview(
                    label: "Will clone to",
                    destination: cloneCheck.destination,
                    check: cloneCheck
                )
                if let issue = cloneCheck.issue {
                    issueRow(issue, isClone: true)
                }
            }

            DisclosureGroup {
                VStack(alignment: .leading, spacing: 7) {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("Branch (optional)", required: false)
                        TextField("Default branch", text: $branch)
                            .textFieldStyle(.plain)
                            .font(Theme.mono(11.5))
                            .foregroundStyle(Theme.chromeForeground)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .bracketBorder()
                    }
                    Toggle(String(localized: "Shallow clone (--depth 1)", bundle: .ygbxResources), isOn: $shallow)
                        .font(Theme.mono(10.5))
                    Toggle(String(localized: "Include submodules", bundle: .ygbxResources), isOn: $recurseSubmodules)
                        .font(Theme.mono(10.5))
                }
                .padding(.top, 6)
            } label: {
                Text(String(localized: "Advanced", bundle: .ygbxResources))
                    .font(Theme.mono(10.5, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
            }
            .tint(Theme.chromeForeground)

            addToBasketButton(String(localized: "Add to basket", bundle: .ygbxResources)) {
                stageClone()
            }

            Text(String(localized: "Cloning runs in the background — you can keep working; you'll be notified when it finishes.", bundle: .ygbxResources))
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.chromeMuted.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stageClone() {
        guard let request = cloneRequest else {
            formError = String(localized: "Enter a valid repository URL", bundle: .ygbxResources)
            return
        }
        let outcome = ProjectIntentRules.stage(
            ProjectIntentRules.makeClone(request),
            staged: staged,
            workspaces: store.workspaces
        )
        if outcome.duplicate {
            formError = String(localized: "Already in the basket", bundle: .ygbxResources)
            return
        }
        if let item = outcome.item {
            staged.append(item)
            repositoryURL = ""
            directoryName = ""
            directoryNameEdited = false
            lastSuggestedName = nil
            formError = nil
            formNotice = notice(
                added: 1,
                duplicates: 0,
                invalid: 0,
                downgraded: outcome.downgradedToAssign ? 1 : 0
            )
        }
    }

    // MARK: - Source: SSH

    private var sshSourceView: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                fieldLabel("SSH destination", required: true)
                TextField("user@host", text: $sshHost)
                    .textFieldStyle(.plain)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .bracketBorder()
                    .focused($focus, equals: .sshHost)
                    .onSubmit { stageSSH() }
                Text(String(localized: "anything your `ssh` accepts — host aliases from ~/.ssh/config work", bundle: .ygbxResources))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.chromeMuted.opacity(0.8))
            }
            VStack(alignment: .leading, spacing: 5) {
                fieldLabel("Display name (optional)", required: false)
                TextField(String(localized: "Defaults to destination", bundle: .ygbxResources), text: $sshDisplayName)
                    .textFieldStyle(.plain)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.chromeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .bracketBorder()
            }
            addToBasketButton(String(localized: "Add to basket", bundle: .ygbxResources)) {
                stageSSH()
            }
        }
    }

    private func stageSSH() {
        guard let check = sshCheck else {
            formError = String(localized: "Enter a valid SSH destination", bundle: .ygbxResources)
            return
        }
        let outcome = ProjectIntentRules.stage(
            ProjectIntentRules.makeSSH(host: check.host, displayName: check.displayName),
            staged: staged,
            workspaces: store.workspaces
        )
        if outcome.duplicate {
            formError = String(localized: "Already in the basket", bundle: .ygbxResources)
            return
        }
        if let item = outcome.item {
            staged.append(item)
            sshHost = ""
            sshDisplayName = ""
            formError = nil
            formNotice = notice(
                added: 1,
                duplicates: 0,
                invalid: 0,
                downgraded: outcome.downgradedToAssign ? 1 : 0
            )
        }
    }

    // MARK: - Shared fields

    private var parentField: some View {
        VStack(alignment: .leading, spacing: 5) {
            fieldLabel("Save location", required: false)
            HStack(spacing: 8) {
                Text((parent.path as NSString).abbreviatingWithTildeInPath)
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.chromeForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .bracketBorder()
                BracketButton("Change…") { chooseParent() }
            }
        }
    }

    private func fieldLabel(_ title: String, required: Bool) -> some View {
        HStack(spacing: 4) {
            Text(LocalizedStringKey(title), bundle: .ygbxResources)
                .font(Theme.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.chromeMuted)
            if required {
                Text(verbatim: "*").font(Theme.mono(10.5)).foregroundStyle(.red)
            }
        }
    }

    private func pathPreview(
        label: String,
        destination: URL,
        check: AddProjectModel.NameCheck
    ) -> some View {
        HStack(spacing: 6) {
            Text(LocalizedStringKey(label), bundle: .ygbxResources)
                .font(Theme.display(10.5))
                .foregroundStyle(Theme.chromeMuted)
            Text((destination.path as NSString).abbreviatingWithTildeInPath)
                .font(Theme.mono(10.5))
                .foregroundStyle(check.isValid ? Theme.taskSelection : Theme.activityFailure)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .overlay(Rectangle().stroke(Theme.chromeHairline, lineWidth: 1))
    }

    private func issueRow(_ issue: AddProjectModel.NameIssue, isClone: Bool) -> some View {
        HStack(spacing: 8) {
            Text(LocalizedStringKey(issueMessage(issue)), bundle: .ygbxResources)
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.activityFailure)
                .fixedSize(horizontal: false, vertical: true)
            if issue == .alreadyExists {
                Spacer()
                Button(String(localized: "Open it instead", bundle: .ygbxResources)) {
                    let check = isClone ? cloneCheck : folderCheck
                    stageExistingPath(check.destination)
                }
                .buttonStyle(.plain)
                .font(Theme.mono(10.5, weight: .medium))
                .foregroundStyle(Theme.taskSelection)
            }
        }
    }

    private func issueMessage(_ issue: AddProjectModel.NameIssue) -> String {
        switch issue {
        case .empty: return "Enter a folder name"
        case .dot: return "Use a name other than . or .."
        case .separatorOrControl: return "Names cannot contain / or control characters"
        case .padded: return "Names cannot start or end with spaces"
        case .alreadyExists: return "A folder already exists here — nothing will be overwritten"
        }
    }

    private func pickList<Rows: View>(height: CGFloat, @ViewBuilder rows: () -> Rows) -> some View {
        ScrollView(showsIndicators: true) {
            LazyVStack(spacing: 1) { rows() }
        }
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Theme.chromeBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.chromeHairline, lineWidth: 1)
        )
        .padding(1)
    }

    // MARK: - 03 Basket

    private var basketSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                sectionLabel("03", String(localized: "Staged to add", bundle: .ygbxResources))
                Spacer(minLength: 8)
                Text(verbatim: ProjectIntentRules.summary(staged))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.sidebarFlowDone)
                    .lineLimit(1)
            }

            if staged.isEmpty {
                Text(String(localized: "Basket is empty — add from any source above; they accumulate across tabs.", bundle: .ygbxResources))
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.chromeFaint)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(Rectangle().stroke(Theme.chromeHairline, lineWidth: 1))
            } else {
                pickList(height: min(148, max(46, CGFloat(staged.count) * 30 + 8))) {
                    ForEach(staged) { item in
                        basketRow(item)
                    }
                }
            }
        }
    }

    private func basketRow(_ item: ProjectIntentItem) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: item.kind.badge)
                .font(Theme.mono(9.5, weight: .semibold))
                .foregroundStyle(item.kind.accent)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(item.kind.accent.opacity(0.45), lineWidth: 1))
                .fixedSize()
            Text(verbatim: item.name)
                .font(Theme.display(12))
                .foregroundStyle(Theme.chromeForeground)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(verbatim: item.displayPath)
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.chromeMuted)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 210)
            Spacer(minLength: 4)
            Button {
                staged.removeAll { $0.id == item.id }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.chromeMuted)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverCursor(.pointingHand)
            .help(String(localized: "Remove from basket", bundle: .ygbxResources))
        }
        .padding(.horizontal, 8)
        .frame(height: 29)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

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

    /// A folder that already exists at a "create" / "clone" destination is
    /// staged as a direct open-or-file instead of overwriting anything.
    private func stageExistingPath(_ url: URL) {
        let outcome = ProjectIntentRules.classifyDiskURL(url, workspaces: store.workspaces)
        guard let item = outcome.item else { return }
        let stagedOutcome = ProjectIntentRules.stage(item, staged: staged, workspaces: store.workspaces)
        if stagedOutcome.duplicate {
            formError = String(localized: "Already in the basket", bundle: .ygbxResources)
            return
        }
        guard let accepted = stagedOutcome.item else { return }
        staged.append(accepted)
        formError = nil
        formNotice = notice(
            added: 1,
            duplicates: 0,
            invalid: 0,
            downgraded: stagedOutcome.downgradedToAssign ? 1 : 0
        )
    }

    private func submit() {
        guard canSubmit else { return }
        let clones = staged.filter { $0.kind == .clone }
        let fast = staged.filter { $0.kind != .clone }
        let target = destination
        if !fast.isEmpty {
            commitFast(fast)
        }
        if !clones.isEmpty {
            // Clones keep running after the sheet closes so the user can do
            // other work; the completion notice brings them back.
            BackgroundCloneCenter.shared.enqueue(
                clones,
                into: store,
                destination: store.resolvedDestination(target)
            )
        }
        dismiss()
    }

    private func commitFast(_ items: [ProjectIntentItem]) {
        var urls: [URL] = []
        var createURLs: [URL] = []
        for item in items {
            switch item.kind {
            case .open:
                if let url = item.diskURL { urls.append(url) }
            case .create:
                if let url = item.diskURL { createURLs.append(url) }
            default:
                break
            }
        }
        let existingIds = items.compactMap(\.workspaceId)
        let sshHosts = items.compactMap { item -> (host: String, customTitle: String?)? in
            guard item.kind == .ssh, let host = item.sshHost else { return nil }
            return (host, item.customTitle)
        }
        guard !urls.isEmpty || !createURLs.isEmpty || !existingIds.isEmpty || !sshHosts.isEmpty else { return }
        let dest = store.resolvedDestination(destination)
        store.commitProjectIntent(
            urls: urls,
            createURLs: createURLs,
            existingIds: existingIds,
            sshHosts: sshHosts,
            to: dest,
            activateOpened: false
        )
    }

}
