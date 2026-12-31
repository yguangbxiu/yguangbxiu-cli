import AppKit
import SwiftUI

/// 文件夹头下方、第一个任务上方的文件摘要数据。
/// Git 仓库展示新增 / 变动 / 删除三桶；非 Git 目录展示文件总览，
/// 不带任何 A/M/D 色彩语义（`docs/prototypes/folder-change-summary-prototype.html`）。
struct FolderChangeSummary: Equatable, Sendable {
    var isGit: Bool = false
    var added: Int = 0
    var modified: Int = 0
    var deleted: Int = 0
    var fileCount: Int = 0
    var directoryCount: Int = 0
    var recentlyModified: Int = 0

    static let empty = FolderChangeSummary()

    var changedTotal: Int { added + modified + deleted }

    /// 摘要条的三种呈现形态：有变动 / 干净仓库 / 非 Git 目录。
    enum Presentation: Equatable, Sendable {
        case changed(added: Int, modified: Int, deleted: Int)
        case clean
        case overview(files: Int, dirs: Int, recentlyModified: Int)
    }

    var presentation: Presentation {
        if isGit {
            return changedTotal > 0
                ? .changed(added: added, modified: modified, deleted: deleted)
                : .clean
        }
        return .overview(files: fileCount, dirs: directoryCount, recentlyModified: recentlyModified)
    }

    /// 把 `git status --porcelain` 的变更码归入新增 / 变动 / 删除三桶。
    /// 未跟踪 `?` 与拷贝 `C` 算新增，重命名 `R` 与冲突 `U` 算变动。
    static func counts(
        changes: [GitWorkspaceModel.ChangedFile]
    ) -> (added: Int, modified: Int, deleted: Int) {
        var added = 0
        var modified = 0
        var deleted = 0
        for change in changes {
            switch change.code {
            case "A", "?", "C": added += 1
            case "D": deleted += 1
            default: modified += 1
            }
        }
        return (added, modified, deleted)
    }

    /// 后台加载一个目录的摘要。所有子进程 / 目录枚举都在 utility 分离任务上，
    /// 主线程只接收结果。Git 探测失败（非仓库、git 不可用或超时）时退化为文件总览。
    static func load(cwd: URL) async -> FolderChangeSummary {
        await Task.detached(priority: .utility) {
            let path = cwd.standardizedFileURL.path
            guard isGitRepository(at: path) else {
                return nonGitOverview(at: cwd)
            }
            let porcelain = GitStatusFetcher.runGit(
                ["-C", path, "--no-optional-locks", "status", "--porcelain", "-z"],
                timeout: 1.0
            ) ?? ""
            let c = counts(changes: GitWorkspaceModel.parsePorcelain(porcelain))
            return FolderChangeSummary(
                isGit: true,
                added: c.added,
                modified: c.modified,
                deleted: c.deleted
            )
        }.value
    }

    private static func isGitRepository(at path: String) -> Bool {
        GitStatusFetcher.runGit(
            ["-C", path, "--no-optional-locks", "rev-parse", "--is-inside-work-tree"],
            timeout: 1.0
        ) == "true"
    }

    private static func nonGitOverview(at url: URL) -> FolderChangeSummary {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return FolderChangeSummary(isGit: false) }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let cap = 2000
        var files = 0
        var dirs = 0
        var recent = 0
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if values?.isDirectory == true { dirs += 1 } else { files += 1 }
            if let mtime = values?.contentModificationDate, mtime >= cutoff { recent += 1 }
            if files + dirs >= cap {
                enumerator.skipDescendants()
                break
            }
        }
        return FolderChangeSummary(
            isGit: false,
            fileCount: files,
            directoryCount: dirs,
            recentlyModified: recent
        )
    }
}

/// 按目录路径缓存摘要，避免侧栏每次重绘都重跑 git / 目录枚举；
/// 命令完成带来的 git 状态刷新会触发节流后的按需重取。
@MainActor
@Observable
final class FolderChangeSummaryStore {
    static let shared = FolderChangeSummaryStore()

    private var summaries: [String: FolderChangeSummary] = [:]
    private var inFlight: Set<String> = []
    /// A `force` refresh asked for while a load for the same folder was still
    /// running. That load may have read git before the change that triggered
    /// the force request, so it is re-run once it lands instead of dropping
    /// the request on the floor.
    private var pendingForce: Set<String> = []
    private var lastRequest: [String: Date] = [:]
    private let minRefreshInterval: TimeInterval = 0.8

    func summary(for path: String) -> FolderChangeSummary? {
        summaries[path]
    }

    func request(for path: String, force: Bool = false) {
        let key = URL(fileURLWithPath: path).standardizedFileURL.path
        if !force, summaries[key] != nil { return }
        if let at = lastRequest[key], Date().timeIntervalSince(at) < minRefreshInterval { return }
        guard !inFlight.contains(key) else {
            if force { pendingForce.insert(key) }
            return
        }
        lastRequest[key] = Date()
        inFlight.insert(key)
        let url = URL(fileURLWithPath: key)
        Task.detached(priority: .utility) {
            let result = await FolderChangeSummary.load(cwd: url)
            await MainActor.run {
                self.summaries[key] = result
                self.inFlight.remove(key)
                if self.pendingForce.remove(key) != nil {
                    // Bypass the throttle: the in-flight load may predate the
                    // git event that requested this forced refresh.
                    self.lastRequest[key] = nil
                    self.request(for: key, force: true)
                }
            }
        }
    }
}

/// 文件夹头下方、第一个任务上方的「文件」导航行：圆形文件夹图标 + 名称 +
/// 右侧动作提示「查看详情 ›」，点击把右侧切到该文件夹的文件视图。
/// 轻底与细描边让它与透明的任务行区分开，激活后提示转为「查看中」；
/// 变动数量与明细退到悬停提示，不占常驻空间。
struct FolderViewEntryBar: View {
    let workspace: Workspace
    let store: WorkspaceStore

    @State private var isHovered = false

    private var path: String { workspace.diskPath.standardizedFileURL.path }
    private var data: FolderChangeSummary? {
        FolderChangeSummaryStore.shared.summary(for: path)
    }
    private var isActive: Bool { store.filesPanelActiveFolderId == workspace.id }

    var body: some View {
        Button {
            SidebarFocus.shared.sidebarTookFocus()
            withAnimation(Theme.chromeTransition) {
                store.selectFilesPanelPage(.files, on: workspace.id)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder.open")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isActive ? GitChrome.accentStrong : GitChrome.accent)
                    .frame(width: 18, height: 18)
                    .background(
                        Circle()
                            .fill(GitChrome.accent.opacity(isActive ? 0.16 : (isHovered ? 0.13 : 0.09)))
                    )

                Text(String(localized: "Files", bundle: .ygbxResources))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isActive || isHovered ? GitChrome.ink : GitChrome.dim)
                    .lineLimit(1)

                Spacer(minLength: 0)

                HStack(spacing: 2) {
                    Text(verbatim: isActive
                        ? String(localized: "Viewing", bundle: .ygbxResources)
                        : String(localized: "View details", bundle: .ygbxResources))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isActive || isHovered ? GitChrome.accentStrong : GitChrome.faint)
                        .lineLimit(1)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(isActive || isHovered ? GitChrome.accentStrong : GitChrome.faint)
                        .opacity(isActive || isHovered ? 1 : 0.75)
                        .rotationEffect(.degrees(isActive ? 90 : 0))
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? GitChrome.accent.opacity(0.11)
                        : (isHovered ? GitChrome.accent.opacity(0.07) : GitChrome.hover))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isActive ? GitChrome.accent.opacity(0.30)
                        : (isHovered ? GitChrome.line : GitChrome.lineSoft), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .help(helpText)
        .accessibilityLabel(Text(verbatim: helpText))
        .onHover { isHovered = $0 }
        .onAppear { FolderChangeSummaryStore.shared.request(for: path) }
        .onChange(of: path) { _, newPath in
            FolderChangeSummaryStore.shared.request(for: newPath)
        }
        .onChange(of: store.gitStatusDispatchCount) { _, _ in
            FolderChangeSummaryStore.shared.request(for: path, force: true)
        }
    }

    /// 悬停时补一句文件信息：变动数量、明细或文件总数，常驻只保留「文件」。
    private var helpText: String {
        let title = String(localized: "Files", bundle: .ygbxResources)
        guard let data else { return title }
        let info: String
        switch data.presentation {
        case let .changed(added, modified, deleted):
            let changed = String.localizedStringWithFormat(
                String(localized: "%d files changed", bundle: .ygbxResources),
                added + modified + deleted
            )
            let detail = detailText(from: data)
            info = detail.isEmpty ? changed : "\(changed) — \(detail)"
        case .clean:
            info = String(localized: "No changes", bundle: .ygbxResources)
        case let .overview(files, _, _):
            info = files == 0
                ? String(localized: "Empty folder", bundle: .ygbxResources)
                : String.localizedStringWithFormat(
                    String(localized: "%d files", bundle: .ygbxResources),
                    files
                )
        }
        return "\(title) · \(info)"
    }

    private func detailText(from data: FolderChangeSummary) -> String {
        switch data.presentation {
        case let .changed(added, modified, deleted):
            var bits: [String] = []
            if added > 0 { bits.append("+\(added) \(String(localized: "Added", bundle: .ygbxResources))") }
            if modified > 0 { bits.append("\(modified) \(String(localized: "Modified", bundle: .ygbxResources))") }
            if deleted > 0 { bits.append("−\(deleted) \(String(localized: "Deleted", bundle: .ygbxResources))") }
            return bits.joined(separator: " · ")
        case let .overview(files, dirs, recent):
            guard files > 0 else { return "" }
            var bits: [String] = []
            if dirs > 0 { bits.append("\(dirs) \(String(localized: "Subfolders", bundle: .ygbxResources))") }
            if recent > 0 { bits.append("\(recent) \(String(localized: "Recently modified", bundle: .ygbxResources))") }
            return bits.joined(separator: " · ")
        case .clean:
            return ""
        }
    }
}
