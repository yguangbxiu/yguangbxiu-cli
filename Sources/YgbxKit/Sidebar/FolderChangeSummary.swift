import AppKit
import SwiftUI

/// 文件夹头下方、第一个任务上方的文件摘要数据。
/// Git 仓库展示新增 / 修改 / 删除三桶，并附带增删行数与按目录汇总的
/// 变更位置；非 Git 目录展示文件总览，不带任何 A/M/D 色彩语义
/// （`docs/prototypes/folder-change-summary-prototype.html`）。
struct FolderChangeSummary: Equatable, Sendable {
    /// 一个变更位置（文件所在目录）的汇总；`path` 为空串表示仓库根目录。
    struct Location: Equatable, Sendable {
        var path: String
        var added: Int = 0
        var modified: Int = 0
        var deleted: Int = 0
        var insertions: Int = 0
        var deletions: Int = 0

        var changed: Int { added + modified + deleted }
        var lineTotal: Int { insertions + deletions }
    }

    var isGit: Bool = false
    var added: Int = 0
    var modified: Int = 0
    var deleted: Int = 0
    /// 行级统计（numstat 的 insertions / deletions；未跟踪文件按文件行数计入新增）。
    var insertions: Int = 0
    var deletions: Int = 0
    /// 按文件所在目录汇总的变更位置，按变更数降序、行变动降序、路径升序排列。
    var locations: [Location] = []
    var fileCount: Int = 0
    var directoryCount: Int = 0
    var recentlyModified: Int = 0

    static let empty = FolderChangeSummary()

    var changedTotal: Int { added + modified + deleted }
    var lineTotal: Int { insertions + deletions }
    var changedDirectoryCount: Int { locations.count }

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

    /// 把 porcelain 变更、numstat 行数统计与未跟踪文件行数合成一份完整摘要：
    /// 三桶文件数 + 增删行数 + 按目录聚合的变更位置。
    /// 未跟踪文件没有 diff 行数，改用 `untrackedLines` 的文件行数计入新增，
    /// 且不计删除行（即便 numstat 里意外带了同名路径）。
    nonisolated static func summarize(
        changes: [GitWorkspaceModel.ChangedFile],
        numstat: [String: (insertions: Int, deletions: Int)],
        untrackedLines: [String: Int] = [:]
    ) -> FolderChangeSummary {
        var added = 0
        var modified = 0
        var deleted = 0
        var totalInsertions = 0
        var totalDeletions = 0
        var byDirectory: [String: Location] = [:]
        for change in changes {
            let stats = numstat[change.path] ?? (0, 0)
            let insertions: Int
            let deletions: Int
            let isAdded: Bool
            let isDeleted: Bool
            switch change.code {
            case "A", "?", "C":
                added += 1
                isAdded = true
                isDeleted = false
            case "D":
                deleted += 1
                isAdded = false
                isDeleted = true
            default:
                modified += 1
                isAdded = false
                isDeleted = false
            }
            if change.code == "?" {
                insertions = untrackedLines[change.path] ?? 0
                deletions = 0
            } else {
                insertions = stats.insertions
                deletions = stats.deletions
            }
            totalInsertions += insertions
            totalDeletions += deletions
            let directory = directoryKey(for: change.path)
            var location = byDirectory[directory] ?? Location(path: directory)
            if isAdded { location.added += 1 }
            else if isDeleted { location.deleted += 1 }
            else { location.modified += 1 }
            location.insertions += insertions
            location.deletions += deletions
            byDirectory[directory] = location
        }
        let locations = byDirectory.values.sorted { lhs, rhs in
            if lhs.changed != rhs.changed { return lhs.changed > rhs.changed }
            if lhs.lineTotal != rhs.lineTotal { return lhs.lineTotal > rhs.lineTotal }
            return lhs.path < rhs.path
        }
        return FolderChangeSummary(
            isGit: true,
            added: added,
            modified: modified,
            deleted: deleted,
            insertions: totalInsertions,
            deletions: totalDeletions,
            locations: locations
        )
    }

    /// 文件所在目录（仓库相对路径）；根目录文件返回空串。
    nonisolated static func directoryKey(for path: String) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        return directory == "." ? "" : directory
    }

    /// 未跟踪文件没有 diff：读取文件内容估算行数（与 Git view 的未跟踪
    /// 文件 `+N` 口径一致），超过 512 KB 或非 UTF-8 文本时返回 0。
    nonisolated static func lineCount(at url: URL) -> Int {
        guard let data = try? Data(contentsOf: url),
              data.count <= 512 * 1024,
              let text = String(data: data, encoding: .utf8)
        else { return 0 }
        return text.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    /// 摘要行里的紧凑计数：四位数起缩为 `1.2k` / `12k`，悬停明细仍给完整数字。
    nonisolated static func compactCount(_ value: Int) -> String {
        guard value >= 1000 else { return String(value) }
        let text = String(format: "%.1f", Double(value) / 1000)
        let trimmed = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        return trimmed + "k"
    }

    /// 后台加载一个目录的摘要。所有子进程 / 目录枚举都在 utility 分离任务上，
    /// 主线程只接收结果。Git 探测失败（非仓库、git 不可用或超时）时退化为文件总览。
    static func load(cwd: URL) async -> FolderChangeSummary {
        await Task.detached(priority: .utility) {
            let path = cwd.standardizedFileURL.path
            guard let top = gitTopLevel(at: path) else {
                return nonGitOverview(at: cwd)
            }
            let porcelain = GitStatusFetcher.runGit(
                ["-C", path, "--no-optional-locks", "status", "--porcelain", "-z"],
                timeout: 1.5
            ) ?? ""
            let changes = GitWorkspaceModel.parsePorcelain(porcelain)
            // 对着 HEAD 取 numstat，已暂存和未暂存的改动都算上；尚无提交的
            // 仓库退回到暂存区对比。未跟踪文件不在此列，下面单独数行。
            let numstatRaw = GitStatusFetcher.runGit(
                ["-C", top, "--no-optional-locks", "diff", "HEAD", "--numstat", "-z"],
                timeout: 2.0
            ) ?? GitStatusFetcher.runGit(
                ["-C", top, "--no-optional-locks", "diff", "--cached", "--numstat", "-z"],
                timeout: 2.0
            ) ?? ""
            let numstat = GitWorkspaceModel.parseNumstat(numstatRaw)
            // 未跟踪文件逐个读盘数行；给个上限，避免刚拉进来的大目录拖慢摘要。
            var untrackedLines: [String: Int] = [:]
            var budget = 200
            for change in changes where change.code == "?" && budget > 0 {
                guard !change.path.hasSuffix("/") else { continue }
                let url = URL(fileURLWithPath: top).appendingPathComponent(change.path)
                untrackedLines[change.path] = lineCount(at: url)
                budget -= 1
            }
            return summarize(changes: changes, numstat: numstat, untrackedLines: untrackedLines)
        }.value
    }

    private static func gitTopLevel(at path: String) -> String? {
        guard let top = GitStatusFetcher.runGit(
            ["-C", path, "--no-optional-locks", "rev-parse", "--show-toplevel"],
            timeout: 1.0
        ), !top.isEmpty else { return nil }
        return top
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

/// 文件夹头下方、第一个任务上方的「文件」导航行：保持 26px 单行不增高。
/// 左侧圆形文件夹图标 + 名称，中间常驻紧凑摘要（变更文件总数、新增 / 修改 /
/// 删除文件数、行级增删数），尾部只留一个小箭头；完整明细（含按目录汇总的
/// 变更位置）只在悬停提示里给。点击把右侧切到该文件夹的文件视图，激活后
/// 显示「查看中」。非 Git 文件夹显示文件 / 目录 / 近期修改总览。
struct FolderViewEntryBar: View {
    let workspace: Workspace
    let store: WorkspaceStore

    @State private var isHovered = false

    private var path: String { workspace.diskPath.standardizedFileURL.path }
    private var data: FolderChangeSummary? {
        FolderChangeSummaryStore.shared.summary(for: path)
    }
    private var isActive: Bool { store.filesPanelActiveFolderId == workspace.id }
    private var emphasized: Bool { isActive || isHovered }

    var body: some View {
        Button {
            SidebarFocus.shared.sidebarTookFocus()
            withAnimation(Theme.chromeTransition) {
                store.selectFilesPanelPage(.files, on: workspace.id)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder.open")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(emphasized ? GitChrome.accentStrong : GitChrome.accent)
                    .frame(width: 17, height: 17)
                    .background(
                        Circle()
                            .fill(GitChrome.accent.opacity(isActive ? 0.16 : (isHovered ? 0.13 : 0.09)))
                    )

                Text(String(localized: "Files", bundle: .ygbxResources))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(emphasized ? GitChrome.ink : GitChrome.dim)
                    .lineLimit(1)
                    .fixedSize()

                Spacer(minLength: 4)

                if let data {
                    compactSummary(data)
                        .layoutPriority(1)
                }

                if isActive {
                    Text(String(localized: "Viewing", bundle: .ygbxResources))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(GitChrome.accentStrong)
                        .lineLimit(1)
                        .fixedSize()
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(emphasized ? GitChrome.accentStrong : GitChrome.faint)
                    .opacity(emphasized ? 1 : 0.75)
                    .rotationEffect(.degrees(isActive ? 90 : 0))
            }
            .padding(.horizontal, 6)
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

    // MARK: - Compact inline summary (one line, fits the default sidebar width)

    @ViewBuilder
    private func compactSummary(_ data: FolderChangeSummary) -> some View {
        switch data.presentation {
        case let .changed(added, modified, deleted):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    totalToken(added + modified + deleted)
                    bucketTokens(added: added, modified: modified, deleted: deleted)
                    if data.lineTotal > 0 {
                        InlineSummarySeparator()
                        lineTokens(data)
                    }
                }
                HStack(spacing: 5) {
                    bucketTokens(added: added, modified: modified, deleted: deleted)
                    if data.lineTotal > 0 {
                        InlineSummarySeparator()
                        lineTokens(data)
                    }
                }
                HStack(spacing: 5) {
                    totalToken(added + modified + deleted)
                    bucketTokens(added: added, modified: modified, deleted: deleted)
                }
                bucketTokens(added: added, modified: modified, deleted: deleted)
            }
        case .clean:
            Text(String(localized: "No changes", bundle: .ygbxResources))
                .font(.system(size: 10))
                .foregroundStyle(GitChrome.faint)
                .lineLimit(1)
                .fixedSize()
        case let .overview(files, dirs, recent):
            overviewSummary(files: files, dirs: dirs, recent: recent)
        }
    }

    private func totalToken(_ total: Int) -> some View {
        HStack(spacing: 1) {
            Text(verbatim: FolderChangeSummary.compactCount(total))
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(GitChrome.dim)
            Text(String(localized: "places", bundle: .ygbxResources))
                .font(.system(size: 10))
                .foregroundStyle(GitChrome.faint)
        }
        .fixedSize()
    }

    private func bucketTokens(added: Int, modified: Int, deleted: Int) -> some View {
        HStack(spacing: 5) {
            if added > 0 {
                bucketToken(String(localized: "New", bundle: .ygbxResources), added, color: Theme.gitInsertion)
            }
            if modified > 0 {
                bucketToken(String(localized: "Edited", bundle: .ygbxResources), modified, color: GitChrome.amber)
            }
            if deleted > 0 {
                bucketToken(String(localized: "Removed", bundle: .ygbxResources), deleted, color: Theme.gitDeletion)
            }
        }
        .fixedSize()
    }

    private func bucketToken(_ label: String, _ value: Int, color: Color) -> some View {
        HStack(spacing: 1) {
            Text(verbatim: label)
                .font(.system(size: 10))
                .foregroundStyle(GitChrome.faint)
            Text(verbatim: FolderChangeSummary.compactCount(value))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .fixedSize()
    }

    private func lineTokens(_ data: FolderChangeSummary) -> some View {
        HStack(spacing: 3) {
            if data.insertions > 0 {
                Text(verbatim: "+\(FolderChangeSummary.compactCount(data.insertions))")
                    .foregroundStyle(Theme.gitInsertion)
            }
            if data.deletions > 0 {
                Text(verbatim: "−\(FolderChangeSummary.compactCount(data.deletions))")
                    .foregroundStyle(Theme.gitDeletion)
            }
        }
        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
        .fixedSize()
    }

    @ViewBuilder
    private func overviewSummary(files: Int, dirs: Int, recent: Int) -> some View {
        if files == 0 && dirs == 0 && recent == 0 {
            Text(String(localized: "Empty folder", bundle: .ygbxResources))
                .font(.system(size: 10))
                .foregroundStyle(GitChrome.faint)
                .lineLimit(1)
                .fixedSize()
        } else {
            HStack(spacing: 5) {
                if files > 0 {
                    unitToken(files, String(localized: "files", bundle: .ygbxResources))
                }
                if dirs > 0 {
                    if files > 0 { InlineSummarySeparator() }
                    unitToken(dirs, String(localized: "dirs", bundle: .ygbxResources))
                }
                if recent > 0 {
                    if files > 0 || dirs > 0 { InlineSummarySeparator() }
                    unitToken(recent, String(localized: "recently", bundle: .ygbxResources))
                }
            }
            .fixedSize()
        }
    }

    private func unitToken(_ value: Int, _ unit: String) -> some View {
        HStack(spacing: 1) {
            Text(verbatim: FolderChangeSummary.compactCount(value))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(GitChrome.dim)
            Text(verbatim: unit)
                .font(.system(size: 10))
                .foregroundStyle(GitChrome.faint)
        }
        .fixedSize()
    }

    // MARK: - Hover detail (only shown in the tooltip)

    /// 悬停时给出完整明细：文件总数、三桶、增删行数，以及按目录汇总的
    /// 变更位置（最多 4 个，其余折叠为计数）。
    private var helpText: String {
        let title = String(localized: "Files", bundle: .ygbxResources)
        guard let data else { return title }
        switch data.presentation {
        case let .changed(added, modified, deleted):
            var lines: [String] = []
            let total = String.localizedStringWithFormat(
                String(localized: "%d files changed", bundle: .ygbxResources),
                added + modified + deleted
            )
            lines.append("\(title) · \(total)")
            var detail = detailText(from: data)
            if data.lineTotal > 0 {
                let lineInfo = "+\(data.insertions) −\(data.deletions) \(String(localized: "lines", bundle: .ygbxResources))"
                detail = detail.isEmpty ? lineInfo : "\(detail) · \(lineInfo)"
            }
            if !detail.isEmpty { lines.append(detail) }
            if data.changedDirectoryCount > 0 {
                lines.append(String.localizedStringWithFormat(
                    String(localized: "%d changed directories", bundle: .ygbxResources),
                    data.changedDirectoryCount
                ))
                let visible = data.locations.prefix(4)
                for location in visible {
                    let name = location.path.isEmpty
                        ? String(localized: "Root", bundle: .ygbxResources)
                        : location.path
                    var entry = "  \(name) · " + String.localizedStringWithFormat(
                        String(localized: "%d changes", bundle: .ygbxResources),
                        location.changed
                    )
                    if location.lineTotal > 0 {
                        entry += " (+\(location.insertions) −\(location.deletions))"
                    }
                    lines.append(entry)
                }
                if data.locations.count > visible.count {
                    lines.append("  … +\(data.locations.count - visible.count)")
                }
            }
            return lines.joined(separator: "\n")
        case .clean:
            return "\(title) · \(String(localized: "No changes", bundle: .ygbxResources))"
        case let .overview(files, _, _):
            let info = files == 0
                ? String(localized: "Empty folder", bundle: .ygbxResources)
                : String.localizedStringWithFormat(
                    String(localized: "%d files", bundle: .ygbxResources),
                    files
                )
            let detail = detailText(from: data)
            let base = detail.isEmpty ? info : "\(info) — \(detail)"
            return "\(title) · \(base)"
        }
    }

    private func detailText(from data: FolderChangeSummary) -> String {
        switch data.presentation {
        case let .changed(added, modified, deleted):
            var bits: [String] = []
            if added > 0 { bits.append("\(String(localized: "Added", bundle: .ygbxResources)) \(added)") }
            if modified > 0 { bits.append("\(String(localized: "Modified", bundle: .ygbxResources)) \(modified)") }
            if deleted > 0 { bits.append("\(String(localized: "Deleted", bundle: .ygbxResources)) \(deleted)") }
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

/// 摘要行里分隔文件数与行数的细竖线。
private struct InlineSummarySeparator: View {
    var body: some View {
        Rectangle()
            .fill(GitChrome.line)
            .frame(width: 1, height: 9)
            .fixedSize()
    }
}
