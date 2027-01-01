# Changelog

Notable changes per release. Tagged commits use `vX.Y.Z` shortform.

> **Fork note.** YguangbxiuCli starts from kooky v0.52.1. Every entry up to
> and including that release is inherited from the upstream
> [kooky](https://github.com/iAmCorey/kooky) project (MIT) and keeps its
> original wording — rewriting it to the fork's name would misattribute work
> that upstream did. Entries from the first fork release onward describe this
> repository.

## Unreleased — 2027-01-01

- Performance: main-thread probe & polling cleanup — `ForegroundActivityMonitor` now only schedules on the main thread while `Session.beginForegroundProbe` / `sampleForegroundProbe` (nonisolated syscalls on a serial utility queue) / `finishForegroundProbe` (main-actor commit, out-of-order samples dropped) split the foreground probe (S-1); `ForegroundActivityProbe` drops `@MainActor` and guards its CPU samples with a lock
- Performance: `GitStatusFetcher` / `WorktreeManager` / `AddProjectModel` share one `GitRunner` (concurrent stdout+stderr drain, terminate → SIGKILL escalation, shared PATH)
- Performance: `CodexUsageMonitor` runs its launch rollout snapshot on a serial work queue and only commits `preexisting` under the generation check, so a stop → start race can never adopt a stale snapshot
- Performance: `gitRepoAvailability` / `linkedWorktreeProbes` answers expire after a 30s TTL (`SidebarRenderCache.probeTTL`); stale values keep showing while a fresh probe runs (S-2)
- Performance: pure-UI polling pauses while its window is minimized, hidden, closed into the background, or fully occluded — new `WindowVisibilityRules` / `WindowVisibilityReader` / `onWindowVisibilityChange` drive `SessionInfoView`'s 2s process poll and the 30s "next run" clocks of `ScheduledTasksPanel` / `ScheduledTaskRunsWindow`, refreshing immediately on return; foreground probe, scheduler, orphan tool-call check, `SleepGuard` and `PerfMonitor` stay on (S-4)
- Performance: `bulkSelectableIds` is memoized until an observed input (filter, query, workspace list, pane tree, session title / pin) changes, via the new `SidebarSnapshot` (S-6 / S-5 phase 1)
- Refactor: `WorkspaceStore` split — the git status pipeline (`GitStatusFetcher`, per-gitdir shared `GitWatcher` hub + 60ms fan-in, file-tree diff piggyback, `gitRepoAvailability` / `linkedWorktreeProbes` probe caches) moved to `GitStatusCoordinator`, and debounced persistence (`scheduleSave` / `flushPersistence` / `snapshot`) moved to `PersistenceController`; the store keeps thin forwarders (S-5 phases 2–3)
- Refactor: the sidebar render path (`SidebarHeader` filter counts, `SidebarView` project / virtual-workspace / workspace trees) now reads one `SidebarSnapshot` per render (`workspaces`, `viewDimension`, normalized query, `isNarrowing`, `filterCounts(scopedFolderId:)`) (S-5 phase 1 remainder)
- Changed: `HookServer` reads connections on a dedicated serial queue so processing order matches accept order (S-7); `AppPersistence.flush()` waits at most 2s and logs on timeout
- Added: ⇧⌘L "New Task from List…" (`FolderPlusLaunchList`) and ⇧⌘K "New Task Wheel…" (`LaunchWheel`) — list and wheel forms of the folder `+` launch options; `FileTreeView` file-type glyph tints (`FileTypeTint`), active indent guides, selected-row accent bar
- Fixed: window-level overlays (`SidebarTitleHintLayer`, folder `+` wheel) were pinned to the `.offset` children's bounds instead of the full container, so the right ~395pt of the scrim swallowed no clicks
- Removed: dead sidebar contracts (`SidebarFlowMotion.rowBorderStyle` / `rowScanCycle` / `flowProgress`, `TaskTreeView.displayTitles`)
- Docs: new `docs/2027-01-01-主线程定时器暂停语义确定.md`; `docs/2027-01-01-架构与性能问题排查.md` S-1 / S-2 / S-4 / S-6 / S-7 marked done; `docs/2026-12-25-性能与重构待办.md` items 1–4 marked done; prototype registry updated for the three landed prototypes

## v0.63.0 — 2026-12-31

- Added: virtual workspaces as aggregate sidebar folders (`VirtualWorkspaceModel`, `VirtualWorkspaceFolderView`, `PersistedState.virtualWorkspaces` + `sidebarFolderOrder`) — pure view containers that hold no folder and never touch workspaces or sessions; same pinned / all-projects groups and shared manual drag order as real folders, expandable to full member folder blocks (tasks, worktrees, menus, drag/drop intact), aggregate status dot with attention > failure > running > unread > done > idle precedence, inline rename, pin, dissolve / move out, 5-second undo that restores only membership and folder order (close-undo hands back the member's slot; closing a folder drops its membership), search auto-expansion plus folder-scoped search, `⌥⌘1…9` entries, and a P1 smart-cleanup suggestion sheet for projects unused 30+ days (never applied automatically). Top-level folder order is always the user's drag order — task activity never reshuffles folders (`sidebarSortKey` now orders tasks inside a folder and the 会话 list only).
- Added: unified **Add / File Projects** sheet (`ProjectIntentModel` / `ProjectIntentSheet`) replacing the separate add-project and move-into-group forms — a fixed destination (No group / existing virtual workspace / new group), five peer sources (existing projects, local folders with multi-select + Finder drop, new folder, Git clone, SSH remote), and one cross-source staging basket committed atomically (`WorkspaceStore.commitProjectIntent`). Paths dedupe on `canonicalDiskPath`; an already-open folder downgrades to “file only”; `.new` destinations resolve to an existing group on retry; one 5-second undo reverts membership only. New-folder rows create their directory at commit time. `AddProjectModel` covers name validation, repository URL parsing, shell-quoted `git clone` arguments and progress parsing; `GitCloneRunner` runs clones with `GIT_TERMINAL_PROMPT=0`, streams progress, escalates cancel to SIGKILL after 2s and only cleans up directories it created. Clones now run in the background (`BackgroundCloneCenter`, per-window store ownership, cancelled on window terminate) and finish with an in-app notice plus a system notification and Dock attention request when ygbx isn't frontmost. Sidebar ＋, ⌘O, the aggregate-card ＋, project-row “Move to Virtual Workspace…” / “Move Out to Ungrouped”, and drag-and-drop all open this one entry point.
- Changed: sidebar folder rows and file entries — clicking a folder head (or its leading chevron) only folds / unfolds its task tree and returns to the terminal when the center file view is up; the folder brick beside `>` is the center Files / Git tab switch (lit while that folder's tree is showing; clicking it on Files returns to the terminal, on Git switches back to Files, `⌃⌘E` shares the switch). The top-bar folder button, the right-panel files page and the diff pill's “Show in File Tree” are gone. Expanded folders show a single row “文件 · 查看详情 ›” (`FolderViewEntryBar`) whose tooltip carries change counts / detail (`FolderChangeSummary`: Git added / modified / deleted buckets, non-Git file / folder / 24h counts, cached per folder off-main with 0.8s throttling). Folder name and branch share independent clamped widths (`SidebarNameBranchLayout`), the active brick uses the accent palette, and task rows show a relative time column again (`2d` for the day before yesterday) with status expressed only by the leading mark.
- Changed: right sidebar collapsed to a single Session History page (`RightSidebarContent.history`; legacy `"files"` / `"agents"` / `"info"` decode to `.history`) with refresh + close buttons; the active-tab inspector became an on-demand `ⓘ` popover on the focused pane header / tab bar (`SessionInfoTrigger`, 2s process polling only while open). The retired `showAgentPanelTag` setting and right-panel compact file tree were removed, old `settings.json` keys cleaned on save, and `AgentMonitor` stays for the menu bar.
- Added: Git branch workflow — `GitBranchTree` groups shared `/` prefixes (single-child chains collapse to the nearest fork, a real prefix branch keeps its row actions, search expands all with full names, `limited` pages rendered rows) with a section-level expand / collapse button; the branch list gained “Recent branches” from reflog (current branch pinned, up to 6, default 3 + More), section cards with icons / accent / count capsules and “Show N more” paging every 6 rows; clicking a branch (local or remote checkout) asks in place before touching the working tree (`confirmSwitch` / `confirmCheckoutRemote`); a merge composer picks From (local or remote) → Into (local): `mergeBranches` checks out a non-current target first, aborts conflicts and restores the original branch, and dirty trees offer Go to commit / Merge anyway. `PushFailure` classifies non-fast-forward / hook rejection / authentication / network / other and keeps raw stderr behind an expandable details block with copy; error notices stay until dismissed while success still fades after 3.6s. Shared AppKit search field `YgbxSearchField` replaces SwiftUI `TextField` in sidebar / Files / Git searches so IME composition never submits or triggers Esc / ↑↓.
- Added: Files tree header shows the current Git branch for plain repositories too (`probeRepository` reads repo availability + branch in one `rev-parse`; detached HEAD shows the short SHA, unborn HEAD its symbolic ref) and refreshes on git-view / session branch changes.
- Changed: session restore and closing — `resumeAgentSession` reveals an already-open tab for the same conversation instead of spawning a duplicate `--resume`, lands new resumes in the project that owns the cwd (deepest ancestor, active wins) or opens one there, `reopenLastClosedTab` follows the same rule, and restore folds tabs that share a conversation id into one (active task wins) and terminates the dropped engines. Closing a tab in a multi-tab pane is now a plain tab close (no archive sheet, no archive record).
- Changed: window geometry is no longer persisted; every window launches filling the main screen's visible frame (extra windows cascade). `YgbxMainWindow` overrides `constrainFrameRect(_:to:)` to keep a reachable frame untouched when AppKit re-constrains after a display / lock wake cycle (overlap ≥ 60pt with any screen's visible frame), still deferring to AppKit for genuinely off-screen frames, and minimum-width expansion uses the AppKit constraint explicitly.
- Fixed: review pass — `commitProjectIntent` now creates “New folder” directories at commit time (previously staged `.create` rows were classified as missing and never opened); `PushFailure.parse` skips `remote:` object-transfer progress lines so “Resolving deltas” can't be reported as the failure reason; remote branch-group rows match hover state by the real full remote name after origin stripping; keyboard highlight navigation only walks rendered, non-paged-out local branch rows; `FolderChangeSummaryStore` queues a `force` refresh requested while a load is in flight and reruns it; `GitCloneRunner` detaches its pipe readability handler at EOF.
- Docs: the three READMEs describe manual folder order, the unified ⌘O entry and the new Files entry; added `docs/design/2026-12-29-虚拟工作区需求与实现规格.md` (indexed in `docs/README.md`); `docs/prototypes/README.md` registers 9 new prototypes (`git-branch-merge-prototype.html`, `virtual-workspace-prototype.html`, `virtual-workspace-add-folder-prototype.html`, `project-intent-unified-prototype.html`, `workspace-create-clone-prototype.html`, `right-panel-top-tabs-prototype.html`, `right-panel-footer-redesign-prototype.html`, `folder-change-summary-prototype.html`, `folder-fold-files-toggle-prototype.html`).

## v0.62.0 — 2026-12-28

- Added: scheduled tasks — `ScheduledTask` / `ScheduledTaskStore` (`scheduled-tasks.json`, 0600 atomic writes, corrupt-file backup, 200-rule cap, fired-occurrence dedup) / `ScheduledTaskSchedule` (daily, weekly or once in any time zone; DST-safe next-fire calculation, occurrence keys and a 30-minute lookback) / `ScheduledTaskScheduler` (launchd callbacks, in-app timer fallback, manual / retry / trial runs, notifications) / `ScheduledTaskLaunchAgent` (per-rule plists synced via `launchctl bootstrap` / `bootout` on a background queue). Title-bar clock pill with an exceptions-first panel (failed / missed / recent / upcoming; retry, edit rule, ignore), Settings → Scheduled Tasks (folder / rule / editor three-column view with wheel time picker, calendar date sheet, quick-relative chips, time zones, validation, Run now / Trial and run history) and a standalone Run History window. Folder rows show a rule-count badge tinted by failed / missed alerts with right-click entries. Fill-only is the default; auto-submit requires explicit confirmation and is blocked for high-risk commands (`ShellCommandRisk`); content supports `{{date}}` / `{{time}}` and key tokens.
- Added: `ygbx-cli send` (fills text; `--submit` presses Enter after `ShellCommandRisk`) and `scheduled-run` for launchd callbacks; both cold-start through `open -g` so unattended runs never steal focus.
- Changed: sidebar folder heads are now "row is the view" — clicking a folder always shows its file tree in the center column and unfolds its tasks; clicking a task returns to the terminal; folding belongs only to the small left chevron; `⌃⌘E` / Esc round-trip and the file-tree header shows a quiet `⌃⌘E Back to Terminal` hint; only one row is highlighted at a time.
- Added: menu-bar task window (`1d` / `3d` / `7d` / `14d` / `30d` / `all`, default 7 days, persisted as `general.menuBarTaskWindow`) filters the Unread and All tabs, switchable from the popover footer, the empty state (`N older tasks · View all time`) or Settings → General → Task window; the header count, badge and Mark all read keep whole-app counts.
- Fixed: review pass — launchd sync runs off the main thread and skips repeated `launchctl` calls when only history or alerts changed (task-set fingerprint); CLI fire callbacks must fall inside the rule's scheduled window (60s jitter tolerance) so cross-time-zone calendar mismatches cannot trigger early; a deleted target agent template fails the run before opening a tab; the popover's initial height uses the time-window-filtered list; `ScheduledTaskUIModels` caches and reuses `DateFormatter` instances.
- Docs: all three READMEs cover scheduled tasks and the menu-bar task window; `docs/prototypes/README.md` registers the scheduled-tasks and files-toggle-button prototypes and the `--ltw-α` token naming note.

## v0.61.0 — 2026-12-27

- Added: startup / restore optimizations — `DshModelConfigReadout` caches the parsed `session-index.json` model map per file (inode / size / mtime fingerprint, invalidated on rewrite), restored tasks stay dormant until first reveal (`Session.pendingActivation`, woken by surface creation, tab activation, folder switch or `attachSession`) so git / environment / Codex / Kiro / foreground probes no longer run for every restored tab, sidebar sort / dimension / filter / folded folders persist in `state.json`, and a cold start folds inactive folders and mounts folder views / task pages lazily with a bounded focus retry on first reveal.
- Added: continuous performance monitor (`PerfMonitor`, `PerfSampler`, `PerfAlerter`, `PerfLogStore`, `PerfSpanRecorder`) — samples every 2 s (app footprint / peak / CPU, system CPU / memory / swap, GPU utilisation / memory via IOKit, subprocess tree attributed through the controlling tty, operation span summaries), appends to a 5 MB-capped `perf-log.jsonl`, and raises attributed alerts for memory high / jump, sustained app CPU / GPU, system memory, slow spans and main-thread hangs. Adds the title-bar readout (1–5 pinned metrics, `⌘⇧M` visibility toggle), floating panel with metric customization, 1 / 5 / 15 / 60 minute detail charts and the Settings → Performance page.
- Added: Git commit file drill-down and diff / full-file toggle — selecting a commit lists its files with status and +/- totals; selecting a file shows that file's diff with a full final-content mode (`GitPatchParser.commitFileContent` via `git show sha:path`, worktree reads, binary / deleted empty states). Add shared file actions (`FileOperations`, `FileContextAction`, `FileContextMenuContent`, `InlineRenameField`, `FileInlineConfirmCard`) across the changes tree, commit file list and Files tree: view diff, open, open in IDE, reveal in Finder, copy path / relative path, insert path, inline rename, rollback changes and move to trash with inline danger confirmation; `GitRollback` rolls back tracked, staged-new, untracked and renamed (both sides) paths safely. Files and Changes search share `FilePathQuery` for absolute, `~/`, relative `./` and directory-prefix queries with outside-project fallback and Return-to-open.
- Performance: split `GitWorkspaceModel` into `GitPatchParser` / `GitRollback` (git orchestration stays in `GitWorkspaceModel`); `WorkspaceStore.perfWorkloadContext()` walks `liveTaskRows` directly instead of double-building `taskRows` + `taskTitles` — a 501-tab benchmark drops the per-tick context build from 108.6 ms to 0.31 ms.
- Fixed: review pass — full-file card shows an empty state instead of an endless spinner on a stale selection; slow spans survive the top-six display cap so `slowSpan` alerts cannot be starved; critical memory alerts use their own cooldown key; shared cached `DateFormatter` and cached `FilePathQuery` parsing; search-hit change map precomputed once; folder rename blocked when a contained preview has unsaved edits; rollback validates every path segment and checks `git rm` failures; jumping to diff clears a stale filter; `PerfSampler` reuses `SessionProcessScanner.rusage(of:)` instead of duplicating Mach timebase handling.
- Docs: added `docs/design/2026-12-27-启动恢复加载链路分析与优化.md` and `docs/prototypes/performance-monitor-prototype.html`; updated `docs/prototypes/git-branch-history-flatlist-prototype.html` and the `docs/README.md` / `docs/prototypes/README.md` indexes for the landed features.
- Added: **Eye Care** theme group — 5 day themes (Paper Moon / Morning Mist / Celadon / Solarized Dawn / Rosé Dawn) and 5 night themes (Ember / Nord / Rosé Pine / Everforest / Kanagawa) shipped as bundled `eye-care-*` Ghostty presets. Each file carries its prototype palette in a `# Ygbx eye-care tokens:` comment parsed into `EyeCareTokens`; `EyeCarePalette` and `Theme.Resolved` feed the same surface / ink / accent / selection values to the terminal, sidebar circuit, Git / Files panels and flow accents, with small-text / status / ANSI colors brightness-calibrated to WCAG AA while keeping hue and the soft eye-care surfaces. `Theme.resolved` caches on the parsed tokens. Prototype: `docs/prototypes/eye-care-themes-prototype.html`.
- Added: task-row selection and locate cues derived per theme (`TaskSelectionStyle`, contrast floors for fill / stroke / locate highlight on every surface family, surfaced as `Theme.taskSelectionStyle` for selected task rows, the locate button and selection accents). "回到当前任务" now plays a dedicated accent pulse (`SidebarLocateHighlight`) distinct from the success green.
- Added: Git workspace **History | Changes** tabs (opens on History). History renders commits in a lane graph (`GitCommitGraph`: multi-lane layout with fork / merge edges, refs and merge nodes, clamped outermost lanes), supports all-fields or author-only fuzzy search (`GitTextSearch`, highlighted hits), paged loading (`git log --topo-order` first page + load more), and a commit detail card with parsed file diffs, copy SHA, create branch here, cherry-pick and revert (conflicts abort automatically). The branch list is confined to the card width and split into collapsible Local / Remote / Worktrees sections (search expands all and filters across them) with right-click switch / merge / rebase / rename / copy / delete (remote rows: checkout / merge / copy / delete), fetch-all and worktree rows. The Changes tab separates tracked and untracked changes, adds a change-file search box, and shares the tree ⇄ flat toggle.
- Added: Files tree flat mode (files sorted by name with the relative folder on the right, same toggle in the Git change tree) and `.gitignore` support: `FileTreeGitIgnore` scans the repo off-main, ignored paths are hidden by default and the header's eye-slash button reveals them (`FileTreeModel.setShowIgnored`). Directory listing moved to POSIX `readdir` off-main with batched sibling reads (`FileTreeLister.childrenBatch`), flat / Docs scans became level-order walks, and the file search runner is injectable for tests.
- Performance: main-thread stalls when opening the Files view — fill-style `NSViewRepresentable` hosts (pane tree, terminal tabs, circuit layers, activity marks, file preview, click / drag catchers) now implement `sizeThatFits` instead of letting AutoLayout size the whole subtree; `SidebarView` / `TaskTreeView` are `Equatable` so chrome state changes no longer re-run sidebar sorting and circuit schedules; the Files overlay mounts `FileTreeView` only for the active workspace; the loading shimmer moved from SwiftUI `repeatForever` to a CA gradient layer; compact right-panel mode skips git probe / reload.
- Fixed: review pass on the batch — "Go to commit" in the dirty-merge / dirty-rebase guard now switches the left card to Changes before focusing the message field (it previously focused a field only rendered on the Changes tab while History was showing); `selectedTerminalTheme` prefers an exact picker id match before the stored-value resolver so a user theme whose filename matches a bundled preset id cannot shadow the selected bundled theme.
- Docs: the three READMEs document the Eye Care group, the Files tree / flat toggle + git-ignore visibility, and the Git History / Changes tabs, branch sections and commit actions; `docs/prototypes/README.md` lists the two new prototypes (`eye-care-themes-prototype.html`, `git-branch-history-flatlist-prototype.html`) and the updated `git-interaction-prototype.html`.

## v0.60.0 — 2026-12-26

- Docs: the three READMEs gained a short **app icon** section — the ivory prompt and amber spark of the spark-prompt-rebalance mark, and the idea behind the app: **terminal agent + inspiration creation**; `docs/README.md`'s icon bullet notes the same.
- Added: Files / Git two-page files panel. The full-center Files view is a three-card layout (tree / preview / dismissible outline) with a draggable tree width, fuzzy name+content search, Docs-only filter, per-file source editing (⌘S, `*` dirty markers in the preview header and tree row, Save changes to %@ before switching files? prompt on file switch, Discard/Save actions, atomic write, Latin-1 fallback files stay read-only), `Source | Pretty` toggle, copy-source and outline navigation. The new Git tab (`⌘⇧G` or the top-bar `Files | Git n` segment) renders `GitWorkspaceView`: branch row (`⎇ main → origin/main ✓` capsule + pull/push group, compact under 344pt), inline searchable branch list expanded under the row (switch, hover merge, new-branch form, Esc cascades), default-collapsed change tree with per-row checkboxes and directory `+/-` totals, commit area embedded at the card foot (⌘↵ commit, ⇧⌘↵ commit & push, commit only selected paths), diff card parsed from `git diff HEAD` (untracked files shown as additions) and a clean-state card + bottom toast. `GitWorkspaceModel` / `GitChangeTree` / `GitDiffParser` hold the pure parsing/git orchestration; `WorkspaceStore.gitWorkspace` shares one `GitWorkspaceState` between the tab and the top-bar refresh (⌘R) / pull / push, and the old 264pt `BranchPopoverView` is retired. Prototypes: `docs/prototypes/git-files-redesign-prototype.html` and `git-interaction-prototype.html`.
- Added: project folder brick in the sidebar toggles a center-column Files overlay (`WorkspaceStore.centerFilesFolderId`, runtime-only; follows the pointed folder, opening the right panel's files page retires it, and focus bookkeeping from `engine.onFocus` / `PaneView` no longer dismisses it — the menu / popover dismissal that wiped the Git tab is fixed via `activateTab(dismissesFilesOverlay:)`). Sidebar rows gained the prototype's project-head grammar: 3px fold-state rail replaces the dedicated chevron, bare `⎇ branch` mark with a dirty dot opens the Git view for that folder, the files brick wears a wt wash + breathing halo while active, task rows show a always-visible fold chevron + side-task count, status flips cross-fade (0.25s), and the unused `+N` new-task badge (`SidebarCircuitModel.newTaskCount`) is removed. Recency reorders are stabilized: `SidebarOrderStabilizer` + coordinator-driven folder (pinned / others) and 会话 orders freeze the on-screen list until the new order holds 1.5s (3s cooldown); sort toggles, drag reorders and filter narrowing settle immediately, and `⌥⌘N` / `⌥⌘1…9` count the displayed order. Sidebar rows animate 0.3s (task rows 0.28s); row hover no longer pauses the circuit stream.
- Changed: app icon replaced with the spark-prompt-rebalance mark (deep navy plate, ivory chevron + underscore, amber four-point spark) — vector source `branding/AppIcon.svg`, `scripts/render-app-icon.swift` redrawn on the 120×120 design grid, regenerated `branding/AppIcon.png` and all `branding/icons/icon-*.png` slots at their own pixel sizes.
- Fixed: review pass on the batch — Git status / numstat parsing now reads `git status --porcelain -z` / `git diff --numstat -z` (raw paths, no C-quoting for spaces or Chinese filenames; `-z` rename fields handled); diffs and line counts compare against HEAD (falling back to the index on an unborn HEAD) so staged-only edits no longer show "No diff available" or 0/0 totals; `GitChangeTree` diff parsing keeps hunk lines like `-- x` / `++ x` as delete/add instead of file headers; JSON pretty view keys colour as keys again (regex capture-group index); `stashCreate` / filtered-row inline confirmations render at the top of the branch panel when their row is not visible; out-of-order diff loads are dropped by token and the previous file's diff is cleared while loading; commit-then-push-failure clears the draft and reloads (commit is reported as landed); the Git change tree is cached per snapshot instead of rebuilt per access; dead `mergeMode` / `mergeCounts` state removed; newly added preview tooltips/placeholder/error strings are wired through `.ygbxResources` with zh-Hans translations.
- Added: one state-aware folder toggle left of the Files tree header's locate button — `rectangle.compress.vertical` "Collapse all folders" when any folder is open, `rectangle.expand.vertical` "Expand all folders" when all are closed; collapse clears the expansion sets instantly (selection pinned), expand runs a bounded off-main BFS walk (`FileTreeLister.expandAll`, caps 256 directories / 4000 entries) and Docs-only mode expands its in-memory pruned tree instantly. Prototypes mirror the toggle.
- Fixed: Files panel — collapsing the folder that holds the selected file no longer drops the selection / switches the preview to another file: `FileTreeModel.rebuildRows` now clears `selectedId` only when the path is gone from the known tree (deleted or filtered out), not merely hidden under a collapsed ancestor; `reveal` also holds a pending selection across async ancestor listings so search-hit landing and "Locate in file tree" keep pointing at the target. The outline header's `Outline` label now reads through the bundled `.ygbxResources` table (Chinese: 目录).
- Added: "Locate in file tree" (`scope`) button in the Files tree header right of the folder name (first of the header's trailing icon group) — clears an active search, drops a Docs-only filter that would hide the file, expands the needed ancestors and scrolls the current file's row to center. The preview header's `Source | Pretty` toggle now uses localized labels (源代码 / 预览), and the Markdown / HTML outline pane gained an `×` that temporarily dismisses it (restoring when another file is previewed or via the header's Show outline button).
- Changed: the Files tab's project actions moved out of the shared top bar into the Files tree header as three inline icons right of the folder name — Show in Finder (`tray`) / Open in IDE (`chevron.left.forwardslash.chevron.right`) / Copy Path (`doc.on.doc`), quiet 24×22 `GitInlineIconButton`s in the Git card palette with hover highlight (refresh stays in the top bar; compact right-panel tree unchanged). Both prototypes mirror the inline icon row.
- Changed: the Git changes-card header is now one expand/collapse hit target — clicking the title, the count badge, blank row space or the trailing 全部展开 / 全部收起 label toggles all folders (the leading checkbox keeps its select-all action; ⌘E still works). The interaction prototype mirrors the whole-row click.
- Changed: Files panel search + Docs filter unified into one 34pt control — the separate bordered "Docs only" chip row is gone and a compact Docs count pill now sits at the trailing edge of the search field (divider-separated, accent-tinted when active, localized as 文档 with zh-Hans strings for the file view's placeholders and empty states). Both the Docs-only tree and the two maintained prototypes now default every folder to collapsed like the normal file tree and Git change tree, and switching projects resets the Git change tree to collapsed.
- Changed: sidebar mote flow switched to the prototype's shared trunk beat grid (continuous stream). `computeSchedule` now lays one departure grid per folder (`trunkBeatMs` ≥ 300ms × speed tier, cycle `P = N × beat`), partitions **every** slot across active tasks (2 guaranteed each, the rest by largest-remainder on `densityWeight`, interleaved with smooth weighted round-robin), and computes flight time from exact arc length at a constant 46 pt/s — so photons always ride the trunk ~13.8pt apart and the flow never reads as a one-shot pulse followed by an idle gap. The flow-speed tiers were re-baselined so **标准 IS the prototype tempo** (scale 1.0 = 46 pt/s, 300 ms grid; 快速 0.65×, 缓慢 1.8×) — the old standard ran at 1.8× durations, which stretched the per-point arrival interval to ~540ms and made the stream read as pulses again. Row wash bands widened to the prototype's 210pt with sprites redrawn 1:1 from the CSS (prism skew + crest line, twin rails + edge haloes, veil, masked grid bars, base comet), edge glow reuses the halo pulse window ×0.85, and multi-frame mote sprites (cursor/prompt/bars) now breathe on one global wall-clock cycle (900/1000/840ms × tier) shared by every mote instead of stretching with each flight. Row rects are now quantized to whole points (`SidebarCircuitModel.quantized`) before they reach the schedule: SwiftUI re-reports each row frame on every body pass (hover, the 1 Hz running clock, sibling state changes), and sub-pixel jitter was changing the mote `FlightKey` → `removeAllAnimations` + rebuild every pass, so the stream never completed a flight and read as intermittent — this was the second root cause behind the pulses.
- Fixed: sidebar flow still blinked out as a whole stream on light cards because the shared sprite cycle dimmed every mote in lockstep (cursor block 1 → 0.22, prompt underline 0.85 → 0.28) for half of each 900/1000ms cycle — the stream vanished together and came back, reading as "one flow ended, a gap, then another flow". The breathing floor is now 0.6–1.0 for the cursor block and 0.55–0.95 for the prompt underline (bars start at 0.45), and the cursor's trail was lengthened to ≈18pt so neighbours on the 300ms grid (≈13.8pt apart) overlap into one continuous streak (native `CircuitSprites.particle` and prototype `drawParticleFrame` kept 1:1). The trunk slot ceiling moved from 16 to 32 so a default 5-row folder (longest flight ≈6s) stays on the 300ms / 13.8pt grid instead of stretching the beat into sparse pulses; row wash/ripple keys now quantize the row size to whole points (no sub-pixel rebuilds). Ripple rings were re-proportioned to the prototype's 150px CSS geometry (outer 50% of the box, inner rings at 17%/33% inset with 7/6/5 glows), the halo ring became the prototype's 1.6pt border, the dark-theme arrival highlight mix was corrected to 58% tone + 42% white, and the folder-head relay now uses the prototype's profile-specific crest period (approval/fail 6.0s, question 7.2s, unread 8.4s, running 9.6s) with two continuously sweeping bands. Row-level reactions (wash/ripple/halo/mark beat/edge glow) now fire on a paced subset of arrivals (`SlotPlan.reactionArrLocals`, greedy cyclic thinning to ≥900ms × speed): every 300ms slot still carries a mote on a dense single-task stream, but ripples/washes no longer pile up into overlapping rings/bands, while sparse multi-task arrivals keep reacting on every arrival (stride 1). Hovering a row no longer pauses or freezes its sweep/halo/mark/mote animations (the sidebar flow now matches the settings preview even while the pointer rests on a row; hover still tints the row surface).
- Fixed: running a shell script in a terminal task (e.g. `bash build-app.sh`) made the sidebar particle flow stutter in bursts. `ForegroundActivityProbe.readWorking` treated any foreground process named like a shell as "back at prompt", so a script's shell owner (`bash`/`sh`) was reported `.quiet` on every probe tick; each PTY output burst lit the row via `notePTYOutput`, then the wake-up probe 150ms later cleared it — running↔idle flickered at the log cadence and the flow restarted each burst. A foreground shell with an open command boundary (OSC 133 / preexec) now stays in flight (falling to `quietCommand` while silent, so long compiles remain 运行中/常驻), and without a boundary only a canonical-tty shell with fresh output counts as working — an interactive line editor at its prompt still reads idle. `Session.notePTYOutput` also ignores PTY output outside an open command boundary once an integrated shell has announced itself (`shellControlPID`): keystroke echo/redraw while typing at the prompt no longer flashes 运行中 (and restarts the flow) between characters.
- Added: three README sections the feature docs had missed — cross-folder/window task switching (`⌥⌘P` / `⌥⌘` / `⌥⌘N`, rebindable under Settings → Keyboard Shortcuts), quoting terminal output into the next message (`⌘⇧C`), and replaying a task's last command with the busy-terminal **Stop and replay** path; the circuit-motion paragraph now names the flow-speed picker. (All three languages.)
- Changed: dead-code sweep after the circuit migration — removed the unused `SidebarFlowTiming` CA helper enum, `SidebarFlowGradients.horizontalFadeMask`, the orphaned `SidebarFlowMotion` scan/border constants and helpers (`scanBandX` / `borderPerimeter` / `borderDash` / `phase` / `shifted` and the constants only they used), `Theme.sidebarHeaderFill`, and `SidebarListRules.matchesProject` (superseded by `projectMatches`, comment reference fixed). No behavior change.
- Fixed: docs — the three READMEs advertised `⌘L` for the prompt composer (the default is `⌘⇧L`; `⌘L` locates the current task), understated the `main`-push CI artifacts (they include `appcast.xml`), and claimed 1400+ tests (actual: 1805). `NOTICE.md` gained the missing Sparkle 2.10.1 third-party notice and `deepseek.png` in the lobe-icons list. The v0.53 CHANGELOG entry's doc path now points at `docs/guides/`. In `docs/guides/自动更新-运维配置.md` the one-time-migration section is historical (first Sparkle release was v0.53.0), and the key-restore commands use the real keychain account `yguangbxiu-cli` — verified via `generate_keys -p` against the shipped `SUPublicEDKey`; the previously documented `YguangbxiuCli` never existed.
- Removed: `script/build_and_run.sh` (thin duplicate of `scripts/run.sh`), the two dead `scripts/kooky-libghostty-*.patch` files (the real patching uses the `.bsdiff` siblings), the stale `dist/release-notes-v*.md` / `release-body-v*.md` cleanup globs in `build-dmg.sh`, and the empty `docs/preview/` and `Sources/YgbxKit/Settings/` directories. `.gitignore` now covers `.trae/`, `.trae-html-share-packages/` and `.screenshots/`.
- Added: `docs/2026-12-25-性能与重构待办.md` — four independently-scoped perf/refactor candidates found in the sweep (main-thread IO in `CodexUsageMonitor.start`, the 0.5s main-Runloop probe, the duplicated `runGit` implementations, and retiring the test-only legacy motion contracts), each with current-state line references, an approach and acceptance criteria.

## v0.59.0 — 2026-12-24

- Changed: sidebar circuit motes now flow per task instead of one serialized trunk stream. `computeSchedule` gives every non-stationary task its own cycle (`SlotPlan.periodMs` + evenly spaced `startMs`) sized so `flowConcurrent` motes (approval/question/fail 3, unread/running 2) are always in flight on that task's wire — more tasks no longer dilute anyone's flow; row wash, halo and mark beats re-lock to each task's own period, the trunk beat only drives the running-arc spin.
- Added: sidebar flow speed setting. New `CircuitFlowSpeed` (缓慢/标准/快速, `sidebar.flowSpeed`, default 标准 ≈ 0.55× of the original tempo) scales the whole timeline — flight time, departure gap, wash cap and the running-arc beat — so mote concurrency stays identical across tiers; the settings sidebar-motion section gains a Flow speed picker and the live preview re-tempoed with it.
- Fixed: a terminal left blank after a pure display sleep/wake (idle screen off while keep-awake assertions hold the system awake, so `NSWorkspace.didWake` never fires). The post-wake rebuild now also listens to `NSWorkspace.screensDidWakeNotification`, marks surfaces for rebuild instead of dropping the attempt when the window is not render-visible (lock screen, occluded/hidden), defers while the screen is locked, and retries on `com.apple.screenIsUnlocked` (plus activation / window key / reveal) — so the active pane repaints without a task switch.
- Fixed: the main window no longer stays shifted down after a display sleep/wake. The wake burst transiently exposes a shorter display (e.g. a 1920×1080 pass between 2048×1152 modes) and AppKit clamps a full-height window to it keeping the bottom edge anchored (top edge drops ~72pt); `YgbxWindowController` now opens the settle window already at `screensDidSleep` / `screensDidWake` (before AppKit's clamp can reach `windowDidResize`), debounces `didChangeScreenParameters` and re-settles shortly after `com.apple.screenIsUnlocked`, keeps transient clamped frames out of intent and persistence, and restores the intended layout (full-fill screens re-fill the settled visible frame; user-sized frames come back fitted inside it).
- Fixed: a command run through shell-control replay (`eval` inside the zle widget, bypassing zsh preexec) no longer drops a quiet long-running process to 空闲 after the output hold; the fetch opens the command boundary and the widget's `finished` marker closes it.

## v0.58.0 — 2026-12-23

- Added: sidebar circuit motion system. `SidebarCircuitModel`, `SidebarCircuitCALayers`, `SidebarCircuitGlyphs`, `SidebarCircuitStyles`, `SidebarCircuitReadCoordinator` and `SidebarMotionPreview` replace the v4 unread wire and row-flow layers with a shared beat schedule, arc-length parameterized particle flights, pre-baked CGImage sprites and cached Core Animation layers (no per-frame drawing; zero animations in Eco static mode or Reduce Motion). Settings gains particle-flow and task-sweep style pickers with a live preview; the sidebar header gains a battery-saver static-motion toggle. New zh-Hans strings cover every style, tooltip and preview state.
- Changed: the sidebar task tree adopts the circuit prototype's card grammar — project group cards, underline filter tabs including a new Unread filter, urgency-tier ordering with defer-on-read, 2-second dwell-to-read, continuous viewport-filling task loading, and a compact model/time readout. The v4 `SidebarUnreadWire`, `SidebarRowFlowLayer`, `SidebarFlowCALayers`, `SidebarV4RowViews` and `AgentStatusMark` were retired.
- Changed: Codex turn lifecycle separates startup from real work. The legacy notify hook maps `agent-turn-complete` to `done`, the wrapper starts at `idle`, and `CodexUsageMonitor` parses rollout `task_started` / `task_complete` / `turn_aborted` to drive `Session.applyCodexTurn`; agent startup lifecycle no longer marks an untouched conversation meaningful. Empty tasks close without confirmation (single close, bulk delete and delete record alike), while contentful tasks still archive behind the confirm sheet. Restored windows select their saved display and fill its visible area.
- Added: quote composer Done/dismiss button, image-only paste support, and a guard against auto-repeat Return submitting the draft while the quote popover closes.
- Fixed: review fixes — particle texture keyframe `values`/`keyTimes` count mismatch, unformatted `%@` in the worktree last-task delete reason, duplicate 256 KB rollout tail splitting, unstable quota tiebreak, overly strict hook argv count, and redundant English localization entries. `swift test --disable-sandbox`: 1780 tests / 3 skipped / 0 failures.

## v0.57.0 — 2026-12-22

- Added: app-wide task switching across folders and windows. `⌥⌘P` opens a task switcher panel in MRU order (current task pinned first, previous task preselected, re-pressing the shortcut or Tab advances the selection, typing filters by title/project, and no "save as command" draft is ever offered). `⌥⌘` jumps straight back to the previous task and repeated presses ping-pong between the last two; `⌥⌘N` walks the next task needing attention in priority order attention → unread → failed → running → idle, skipping quiet tasks. `TaskMRU` is memory-only (capacity 50, pruned against live tasks) and every folder/tab/pane/task gesture records its exact target; new zh-Hans strings cover the menu rows, panel copy and current badge.
- Added: worktree detection for folders the app did not create. A plain folder opened or restored while already a linked worktree (`git worktree add` run outside ygbx) is recognized from git's on-disk shape — subprocess-free `stat`s plus two small file reads, batched off-main at open/restore and re-checked by a TTL-cached hover lane. It gains the sidebar worktree mark/branch badge, tooltip branch + root, and Dock-menu branch title while keeping plain-folder close semantics (no remove-worktree action or grouping); `detectedWorktree` is runtime-only and self-heals when the worktree disappears.
- Fixed: task-switcher review fixes — folder activation no longer records the folder's previous active task when a task gesture is about to replace it (so `⌥⌘` returns to the task the user actually came from); open/restore worktree probes skip same-value writes so they don't invalidate every plain sidebar row; relative `gitdir:` pointers resolve against the worktree directory even when the base URL lacks a trailing slash; a discovered worktree's header mark no longer advertises a removal it doesn't perform.

## v0.56.0 — 2026-12-21

- Changed: ⌘W now ARCHIVES the focused task instead of dropping it. Any task with real content (an agent event, a non-navigation command, a rename, a resumed conversation) closes through the same confirm sheet and, on agree, moves to 已归档 with a resumable record; only an empty shell with no live process closes outright. A running process or a folder's last task still confirms first. The sheet's title, body and button switch to archive wording and new zh-Hans strings cover every reason (archiving terminates a live process; the last task leaves the folder open and empty).
- Changed: sidebar 更多 N now reveals one page of five tasks at a time instead of dumping the whole folder. Scrolling the 更多 row into the viewport's bottom edge loads the next page; a click loads exactly one batch (the scroll gate is disarmed on click/locate/collapse), and 收起 folds back to the first page. The scroll gate is a pure value type (`TaskFoldScrollGate`) with its own tests; the sidebar reports its viewport height once per resize to every task tree.
- Performance: the sticky sort tier's running state is now written only on a real transition. `syncSortTier` is called on every probe tick, and its two `@Observable` properties are read by the sidebar's sort inside a view body — same-value writes would notify and re-sort the whole project list on every heartbeat. Guarding the writes keeps the list stable without the redraw cost; a regression test pins the no-notify contract.
- Added: dsh-tui tasks now resolve their model per conversation. `DshModelConfigReadout` reads `entries[id].derived.model` from `~/.dsh-tui/session-index.json` when a conversation id is known (the global `{model,effort}.json` only names the last pick across all TUIs) and falls back to the global config for a brand-new session; thinking level stays on the global file. Every shell→agent upgrade path (hook, OSC marker, process sniff, conversation-id update, restore) re-derives the readout through one shared `Session.refreshModelReadout`.
- Fixed: display sleep/wake or a mode reconfiguration that left a defunct Metal renderer (blank pane, healthy PTY) now repairs itself. A Core Graphics reconfiguration callback plus `NSWorkspace.didWake` coalesce into one delayed rebuild pass that forces an unrealize/realize transaction on every visible surface via `ghostty_surface_rebuild_renderer`, re-realizing on the visibility path if the direct rebuild fails.

## v0.55.0 — 2026-12-21

- Performance: sidebar implemented the performance-first variant of `prototype-gui-v5-perf.html` (archived). Continuous motion now lives entirely in cached Core Animation textures/layers on the render server: scan bands bake a 128px gradient into a cached bitmap instead of re-shading a `CAGradientLayer` each sweep, folder/row/wire glowing sprites are pre-rendered once and keyed by colour, and each renderer updates incrementally (only rows/branches whose frame or state changed rebuild, one status flip no longer restarts every animation in the folder). Border arcs, trunk flow and branch rails became static layers; particles are one fewer per state, drawn without live shadow blur; the unread delivery spark is gone. New `MotionVisibilityHostView` freezes each CA subtree (wall-clock phase preserved) while its window is hidden/minimized/occluded/⌘H, so invisible effects are genuinely free. Activity glyphs/spinner/attention ring, running clock and relative-time labels moved off per-row `TimelineView` to cached CA layers and shared 1Hz/20s tickers that sleep when no label is registered. `swift test --disable-sandbox`: 1736 tests / 3 skipped / 0 failures.
- Performance: terminal + probe hot paths. `GhosttySurfaceView` now releases its Metal renderer (`set_renderer_realized(false)`) and reports occlusion when hidden, minimized, ordered out or fully occluded (~19 MB GPU per tab reclaimed, PTY/scrollback intact), re-realizes and repaints on return, adapts to ⌘H/occlusion notifications, and caps the display link at 60fps; inactive task pages keep their views mounted but actually `isHidden` (SwiftUI `.opacity(0)` alone left every page creating a surface). Foreground probing collapsed from one 1.5s `Task.sleep` loop per session to a single 0.5s shared monitor with per-session backoff (1.5s → 6s, PTY output pulls it forward) plus cached process-name sniffing (4 ticks) so idle tabs cost no syscalls/sleepers. OSC 7501/21337 decoders skip plain-text runs with `memchr` instead of a Swift step per byte; persistence reads/decodes `state.json` once per save and skips byte-identical writes; `KiroConversationMonitor` no longer re-reads up to 4MB of JSONL on every duplicate hook event.
- Added: 常驻运行 presentation for quiet long-lived shell commands (dev servers, watchers, `sleep`). A still-in-flight foreground command that stays quiet past 10s settles into a calm service state (no spinner/halo, static border) while remaining running for every state decision; an `outputWorkingHold` (6s) stops low-CPU services flickering running→idle between log lines, and fresh PTY output returns the row to active. New `.serving` row/wire/flow state flows exactly like running so motion never stops/restarts on quiet flips (`SidebarRowStatus`/`StatusFlowKind`/probe tests updated).
- Changed: ⌘N / ⌘T now always create a plain Terminal task (new `Settings → Startup` "新建任务默认项", `AgentTemplate.newTaskTemplate`, stale/hidden ids fall back to Terminal) instead of opening an agent picker or inheriting the `+` default. ⌘W now closes the focused task through the existing undoable `ConfirmCloseTab` path (running/last-tab confirm); "Close Window" stays in the File menu without a key equivalent. Floating panels/sheets still own ⌘W and dismiss themselves.
- Added: dsh-tui model/thinking readout — `DshModelConfigReadout` reads `~/.dsh-tui/{model,effort}.json` when the launch command carries no explicit flags, so dsh tasks show the concrete model in the sidebar row, pane header and tooltip instead of the bare agent name. New zh-Hans strings for the settings row, service state and close-task action.

## v0.54.0 — 2026-12-19

- Fixed: an interactive program typed directly into a shell tab (`vim`, `less`, a `python` REPL, any readline / raw-mode TUI) no longer stays 运行中 forever after its prompt settles. While a shell command boundary is open, a quiet foreground process now yields to idle only when its controlling tty is in non-canonical mode (ZLE / readline / vim turn `ICANON` off while reading keys; `sleep`, servers, builds and network waits leave it canonical), CPU is quiet and no PTY output arrived in the last 1.8s. Recent output keeps redrawing dashboards like `top`/`htop` working, and declared TUIs (OSC 7501 / 21337), known agents promoted by process sniffing and OSC protocols still outrank the heuristic. Canonical blocking readers (`cat`, `python -c 'input()'`) intentionally still count as running until the command exits. `swift test --disable-sandbox`: 1726 tests / 3 skipped / 0 failures (added prompt-mode / tty-mode / PTY-output timestamp tests).
- Fixed: sidebar scan/particle effects stopped shortly after a foreground shell command began even though the command was still running. Live frame capture showed the running row going idle ~1.5s in: the preexec marker lit `foregroundBusy`, then `ForegroundActivityProbe.readWorking` cleared it on the next CPU tick because a quiet command (`sleep`, a server, a network wait) burns ~0% CPU. Shell tabs now keep a `shellCommandActive` boundary from preexec (`ygbx-command:*`) until `OSC 133;D`; while that boundary is open a non-shell foreground process stays `.working` regardless of CPU, and declared TUIs (OSC 7501 / 21337) still outrank it, so a dsh-tui at its prompt still reads idle. `swift test --disable-sandbox`: 1719 tests / 3 skipped / 0 failures (added boundary + quiet-command tests). Core Animation motion itself was verified live with ~37fps window capture: bands/particles advance on every frame while the running state is held.
- Fixed: sidebar motion still felt stiff/stuttering and the scan had dry stretches. All motion is now rendered with Core Animation layers on the render server (folder head + whole-block curtain bands, folder border arc, per-row scan bands and perimeter borders, tile state rings, trunk dashes/beads, branch dashes, per-state particles and the unread delivery spark) instead of SwiftUI `TimelineView`/`Canvas` frames, so motion keeps native display cadence even while the main thread is busy with terminal output. Scans sweep for the full lap with no 28% parked rest (two 48%-wide bands half a lap apart always overlap a visible pass), and every active state's scan/particles loop continuously. The vertical trunk now runs live (flow + beads) only from the header to the last row in a live state (running / waiting / unread / failed / done); rows below keep a faint static rail that no longer flows, and an all-idle folder keeps only that faint rail. `swift test --disable-sandbox`: 1717 tests / 3 skipped / 0 failures (added trunk-extent geometry tests); layer orientation/continuous motion verified with an off-screen host snapshot.
- Fixed: sidebar flow animations froze / stuttered instead of running like `prototype-gui-v5.html`. Two causes: (1) every motion timeline paused on `controlActiveState != .active`, but a normal focused macOS window reports `.key` (macOS 15+ strictly maps active → `.key`, inactive → `.inactive`), so scan bands, row borders, tile rings, wire dashes and particles were held on one static frame and only jumped on incidental redraws; the timelines no longer pause on window focus at all, so motion runs continuously like the CSS prototype. (2) the 24/30fps frame caps made the wide 48% scan bands step between frames; all motion layers now tick at native display cadence (up to 120Hz). Also restored the folder scan / block curtain's prototype 72%-travel + 28%-rest keyframes (two half-cycle bands still cover every phase), light-theme scan bands use the prototype's full alphas and `#3d6fc4` ink (no 0.62 dimming), the trunk flow + beads stay the fixed cold blue bus while branches keep their state hue, and finished runs scan at the prototype's 3.6s lap. `swift test --disable-sandbox`: 1714 tests / 3 skipped / 0 failures; measured `TimelineView` delivery on this Mac at 60Hz (p95 16.7ms/frame).
- Fixed: sidebar flow could visibly stop/start and vanished once a terminal run returned to its prompt. Scan bands now sweep the whole 3.6s lap with no parked rest phase (two half-cycle-offset bands cover every phase), the neutral trunk is always drawn as a continuous base line (active 30% / idle 7%, 1.5pt) with three staggered state-coloured beads sliding down it in addition to the existing branch particles, and a watched run that finishes cleanly now becomes 已完成 instead of falling back to dead idle: a successful shell command (`lastCompletedCommand.exit == 0`) stamps `completedAt` like an agent turn, `完成` is a `StatusFlowKind` of its own (green, calm 0.40s wire / 3.2s ring / 3.8s border / 4.0s scan) and flows for a bounded 5s celebration window — tile ring, row border, row scan, folder scan, trunk + beads and wire particle flow are live only during that window, then settle to a static green ✓ / border (idle rows and folders mount zero animated layers again, so completed history cannot accumulate running Core Animation work); unseen results still outrank done as gold 待查看. `swift test --disable-sandbox`: 1714 tests / 3 skipped / 0 failures (scan coverage + done-state flow + shell completion tests added).
- Changed: sidebar parity with the latest `prototype-gui-v5.html` state language. Inactive wires drop to half strength (idle trunk 0.032, idle branches fade 0.042 → 0.021 → 0.006 toward the tile) while live branches (0.16 track, 2.2pt 92% flow) and a live trunk (0.14 track, 1.9pt 72% flow) lift. Palette refreshed to running blue `#8fb6e4`, approval orange `#d4975f`, input violet `#ab9ee8`, unread gold `#d9b47a`, failure rose `#c98b95` (light equivalents `#3d6fc4` / `#c2731f` / `#7b5fd4` / `#8a6820` / `#c05666`). Avatar tiles gain a flowing state ring around the rounded-square edge, task rows gain a whole-perimeter flowing border and state-coloured scan bands, and each state has its own ring/border dash pattern, lap duration and step cadence plus scan duration (failure 1.3s → running 3.4s); folder-level scans stay on the fixed 3.6s cold lap. Reduce Motion keeps static tracks/arcs, hides scan bands and pulse ticks; `flow-off` hides row borders. The second line now shows concrete model + thinking level (`--model` / `--effort` / `model_reasoning_effort` etc. parsed from the launch command/options, e.g. `deepseek-v4.1-flash max`) when present, falling back to the agent name; model/effort also join row search and hover metadata. Verified with `swift test --disable-sandbox`: 1712 tests / 3 skipped / 0 failures.
- Changed: the Swift sidebar now matches `prototype-gui-v5.html`. Folder activity uses the single cold palette: one shared 3.6s scan layer per active folder (two half-cycle-offset bands, 48% wide, peaking at 55%, sweeping the 44pt header while the same light crosses the whole folder block behind the rows, plus a 16% border arc riding the rounded perimeter by dash phase and the 3.4s folder-glyph breath); idle folders mount no timeline. Wires adopt v5 cadence — trunk 0.72s neutral bus, running 0.34s linear, unread 0.30s linear, input 0.26s linear, approval 0.18s `steps(4)`, failure 0.13s `steps(5)` — with per-state particles (running 3 small circles, unread 2 large bright circles + a 2.1s delivery spark, input 2 breathing circles, approval 2 hopping squares, failure 3 flashing diamonds). Agent avatars keep the neutral glass tile and brand glyph but carry the state on the tile's border + soft glow from the same tokens as the wire (blue running / amber approval / slate-blue input / gold unread / rose failure / green done / grey-blue queued), using render-server repeats instead of per-tile timelines; only the failed state uses a cheap 2Hz tick. The second line drops the state glyph/word and now reads `[worktree mark] agent`.
- Changed: worktree display and hover-only removal detection. Every task row's second line leads with a worktree mark (cyan icon when the task belongs to a worktree, faint dashed placeholder otherwise) and worktree workspace rows carry the same cyan mark; tooltips show branch + path and clicking asks to remove the worktree through the existing confirm sheet. Hovering a worktree row/mark schedules a `stat`-only probe after a 120ms dwell on a utility task (directory + `.git` marker; never a git subprocess), coalesced to one in-flight probe per workspace and cached for 4s; leaving early cancels it. A worktree whose directory has vanished is closed straight from the sidebar with a notice (no confirm sheet or `git worktree remove` run).
- Performance: sidebar motion runs one 24fps folder scan layer, one 30fps row-flow Canvas (scan + perimeter border) and one 30fps wire Canvas per *active* folder, plus a tiny 24fps ring Canvas only on tiles carrying a live state — all paused while the window is inactive and reduced to static tracks/arcs under Reduce Motion; idle folders render a static Canvas once. v4's per-header sheen/glint, breathing container border, body sheen and shadow filters are gone; wire glows are radial-gradient halos and translucent strokes, tile pulses are render-server animations. Verified with a dark-theme rendered snapshot of the mounted sidebar and `swift test --disable-sandbox`: 1701 tests / 3 skipped / 0 failures (including v5 scan/particle/geometry timing assertions and 7 worktree-hover monitor tests).

- Fixed: the v5 sidebar's flow was nearly invisible under light terminal themes — the prototype's pale icy alphas and thin strokes only read on dark chrome. Light themes now use saturated ink-on-light flow colours (#1261cc running, #b55c0d approval, #4a4fc7 input, #a8700f unread, #c4263d failed, #0d8052 done, #5c7394 queued), a visible active-folder header tint / hairline / container stroke, saturated blue scan bands at 0.62 alpha strength with a full-strength border arc, translucent halos under the flowing dashes, larger particles/sparks (1.28x radius, 1.8x halo), stronger avatar-tile border / ring / glow opacities and readable worktree placeholders. Dark-theme tokens, geometry and cadences stay on the prototype's exact values. Verified with light and dark mounted-sidebar snapshots plus `swift test --disable-sandbox`: 1701 tests / 3 skipped / 0 failures.

- Fixed: 「重放上一条命令」 still printed a literal `^X^_` and ran nothing for zsh sessions. The earlier fix gated the raw-key trigger on an OSC-title `zle` marker, which made correctness depend on a side channel: if that marker was never observed (a user's line-init widget, a prompt theme, or a replay before the first prompt cycle), the app fell back to writing the bytes during `precmd`, where the still-cooked tty echoes them as `^X^_` and ZLE discards them on mode switch. Replay now wakes zsh through the shell's own event loop instead of the keyboard: the bridge rc creates a per-shell FIFO at `${TMPDIR}/ygbx-control-<uid>-$$` and registers a `zle -F` fd callback, which dispatches only while the line editor is actually reading keys (raw, no echo). `Session.runShellCommand` writes one byte to that FIFO — nothing reaches the PTY, so the stray-`^X^_` window is gone, and wakes written while a foreground command held the terminal coalesce into a single fetch when ZLE resumes. The `^X^_` binding and the `available`/`zle`/`finished` gate remain as a fallback for bash, fish and older wrapper rcs that have no `zle -F`; `shellWakeSender` is injectable so either path is testable. Verified with a pty run of the real generated rc (FIFO wake executes the fetched command, no `^X^_` echo, both markers still fire) and 5 new tests; 1686 tests / 3 skipped / 0 failures.

## v0.53.0 — 2026-12-17

- 审查与修复: `HookServer.hasLiveListener` probed a shared socket path with a non-blocking `connect()` but read `errno` *after* Swift unwound `withUnsafePointer` / `withMemoryRebound`; another syscall on that thread could have replaced it, misclassifying a live listener as stale (or vice versa) and reintroducing the socket take-over this batch fixes. errno is now captured inside the closure next to `connect()`. Also removed the sidebar code the v4 redesign orphaned: warm head wash, horizontal scan layer, whole-folder veil, per-row washes/bars, the flowing row border and their geometry helpers, the wrapped chip `Layout`, the gathered-row fill/bar, and five unused `Theme` tokens — production had zero callers; only their tests still referenced them. Those 8 now-meaningless assertions went with them (the live five-state rhythm — speed, dash period, step quantisation, row status — stays pinned in `UnreadWireTests`), so "tests all green" cannot vouch for components that no longer render. 1681 tests / 3 skipped / 0 failures.

- Fixed: 「重放上一条命令」 could print a literal `^X^_` into the terminal and run nothing. The replay trigger is the raw control sequence `\x18\x1F` that zsh's ZLE has bound to `_ygbx_shell_control` — it only means anything while ZLE is reading keys, and the app was writing it the instant `available` arrived. That marker comes from a `precmd` hook, i.e. before the prompt is drawn and before ZLE switches the tty to raw mode: the line discipline echoes the bytes as `^X^_` and, when ZLE changes modes, discards the pending canonical input, so the widget never ran and the click left only `^X^_` on screen. zsh now also reports `zle` from a `zle-line-init` widget (`add-zle-hook-widget line-init`, so a user's own line-init widget keeps working) — by then the tty is `-icanon -echo` and ZLE is about to read, which a pty test with the real wrapper rc confirms runs the widget with no echo. `Session.canRunShellCommand` requires that `zle` ready state whenever the shell has ever announced it (a preexec `ygbx-command:` title closes it again until the next prompt), replays queued behind a busy shell are released on `zle` instead of `available`, `finished` re-opens it when the widget returns to ZLE, and bash/fish/older wrapper rcs that never send `zle` keep the old `available`-only release. 6 new tests pin the gate (available-but-not-zle queues, zle releases, preexec closes, finished re-opens, fallback intact).

- Changed: the Swift sidebar now matches the refined `prototype-gui-v4.html` design and its light-mode palette. Task list gutter tightened to 14pt + 8pt with the trunk at x=10 and rows at 8pt leading + 6pt vertical padding; task rows use 13pt medium titles, 10.5pt meta with 5pt state dots, muted state hues, and idle rows show only the agent name on the second line (state word + separator are hidden). Row hover is a 3.5% neutral lighten and the selected card is an 11pt radius quiet slate fill with a hairline (light and dark specific tokens). Wires are thinner/quieter: 1.45pt 85% flowing branch strokes with a 2pt soft shadow, 1.25pt 46% icy trunk at 1.6s/cycle, tracks at 9/13/11% and softer spark. Folder headers are 44pt quiet strips with plain muted mono counts, outline folder glyphs and ghost actions (22pt icons, invisible at rest, revealed on header hover; pinned folders keep only their pin visible); container is 14pt radius with lighter border; active-folder pill stays. Whole-folder activity chrome, header sheen, hairline glint and glyph breath are attenuated to match the refined prototype, and light mode gets dedicated cool-slate tokens instead of dark-tuned transparencies. Filter chips are a single horizontally scrolling quiet row of neutral 24pt pills (no blue active pill, muted mono counts, 5pt running dot). Conversation rows share the refined card/meta treatment (idle rows omit the state word), and the task time column widens to 50pt at 10.5pt so long labels like “10小时前” no longer truncate.

- Changed: `prototype-gui-v4.html` got a visual refinement pass to make the sidebar calmer and more cohesive. Folder headers are now quiet title lines (14pt radius container, 44pt neutral strip, outline folder glyph, plain muted task count, 22pt ghost action buttons that appear on hover/focus, and pinned folders reveal only their pin), with softer active-folder cold-blue chrome (container breath, body sheen, header sheen, hairline glint and glyph glow all attenuated). Filter chips stay on one horizontal line with neutral active state and subdued counts. Task rows get 9pt tile gap, softer 30/20 glass tiles, 6px-line meta typography and 13pt titles; idle/queued rows now show only the agent name on the second line instead of a '闲置' word and dot, while stateful rows keep glyph + state word + · + agent. Task gutter narrowed to 14/8pt with the wire trunk at x=10 so branches are short compact elbows into the tile; flow strokes are thinner (1.45pt), dimmer (85%), state colours are muted (running #7fa8e3, approval #d4975f, input #9889d2, unread #d2ab72, failed #d07d89), tracks/idle branches are quieter, and the trunk flow is softer. The selected card is a quiet slate fill with a 1px hairline; unread count pip became a faint glass chip instead of a solid amber pill, and conversation rows share the same quieter card and meta treatment.

- Changed: the Swift sidebar now implements the `prototype-gui-v4.html` redesign. Task rows are two-line (neutral glass avatar tile + title/time line over a state-glyph/word/·/agent line) and flat — no per-row state washes, leading bars or flowing border frames; selection is a single quiet full-width card drawn behind the rows and the wire, wrapping the trunk, rounded branch and landing. Wires are always drawn (every visible row reports its frame and its avatar tile's leading edge; idle/done rows get a static structural branch), while the trunk and stateful branches (running / approval / input / unread / failure) flow in their own colour, speed and cadence; the unread-only delivery bead remains. Folders are neutral rounded containers whose header is a quiet top-lit strip with an outline folder glyph, always-visible glass action buttons and a neutral count capsule; the active folder is marked by a short cool-blue pill that stays while a task is selected. Folders holding any stateful task carry a restrained activity chrome over the whole block — breathing cool-blue container border, full-height body sheen, header sheen band, hairline glint toward the trunk exit and a breathing glyph glow (all disabled to a static hint under Reduce Motion); idle folders stay still. The conversation list and archive rows use the same avatar tile and quiet selected card; folder-head unread badge is a calm glass capsule and the live badge a static blue dot. Row height rises to 48pt; new `sidebar*` tokens live in the `SidebarV4RowViews` extension.

- Changed: the folder activity effect in `prototype-gui-v4.html` now covers the whole folder block, not just its header. `syncFlowGuides` marks the active `.project` container with `flow-loop` too, which adds (1) a breathing cool-blue 1px container border with a soft outer/inner glow (4.8s), and (2) a faint cool-blue light band sweeping top-to-bottom across the entire folder body (36% tall, 5.8s, peak 8.5%) behind rows/cards and wires. The header keeps its horizontal sheen, divider glint and icon glow on top; idle folders keep none of it. Reduced-motion disables the container breathing and body sweep while keeping the static cool border tint; force-motion re-enables both.

- Changed: strengthened the folder-level activity effect in `prototype-gui-v4.html` (still `.project-head.flow-loop` only) so it actually reads at a glance: a soft cool-blue light band now sweeps across the folder header face every 4.8s (44% wide, peak 16%), the bottom glint is a 2px icy-blue dash with a hot core and long tail plus a 6px glow (38% wide, 3.4s, right-to-left toward the trunk exit), the icon glow breathes harder (2.8s, 2→7px), the name lifts to `#f5f9ff`, and the header's bottom hairline carries a permanent cool tint (`rgba(169,216,255,.22)`). No warm glow, no row tint, no badge shake; reduced-motion keeps a static cool hairline, mid-line glint and one soft icon glow; force-motion restores all three.

- Added: a restrained activity hint on folders that contain stateful tasks (`prototype-gui-v4.html`, `.project-head.flow-loop` only). A 1px icy-blue glint slides right-to-left along the header's bottom hairline toward the trunk exit (27% wide, 4.2s ease-in-out, soft drop shadow), and the outline folder glyph gets a faint cold breathing glow (`folder-hint`, 3.4s) with the folder name lifted a hair. No background wash, no title glow, no badge shake; idle folders keep no animation. Reduced-motion freezes the glint to a static line in the middle and removes the glow; force-motion re-enables both.

- Fixed: 「重放上一条命令」 could do nothing at all, silently. Replay runs through the app's hook socket — the shell's widget fetches the pending command from `~/Library/Application Support/yguangbxiu-cli/socket` — and a second copy of the app used to unlink that path before binding (and unlink it again on exit), leaving the live instance listening on an orphaned socket nobody could reach. Every `YgbxHook` call then failed to connect, and the replay was reported as executed while the widget got nothing. `HookServer` now probes the path first and leaves a live listener alone, and `stop()` only removes a path it bound itself. Replay also confirms its receipt: a trigger the shell never fetched within its deadline now beeps and shows a notice ("Replay did not reach the shell…") instead of leaving the click silent.

- Fixed: `prototype-gui-v4.html`'s folder-level flow had become nearly invisible after the neutral cleanup. Branch flows were still running, and the trunk flow still existed whenever a folder held a stateful task, but its old parameters (1.2px, 55% opacity, pale gray-blue 26/6 dash, 1.8s) read as static. The trunk flow is now a clearly visible icy-blue moving dash (`#a9d8ff`, 18/14 within the same 32px period for seamless looping, 1.25s, 1.55px, 85% opacity, keeping its glow), running the full height of the folder and bending into each state-coloured branch; the folder header itself stays neutral and static as in the reference.

- Changed: `prototype-gui-v4.html`'s folder level now follows the reference folder block instead of the old violet card/glow accents. Each `.project` is a quiet neutral container (12px radius, 1px cool-gray outline, faint lighter fill, clipped) whose header is an in-container strip with a subtle bottom hairline that disappears when collapsed. The folder glyph is a plain cool-blue outline; project action buttons are always-visible glass squares (pinned shows as the blue-tinted pin button rather than a violet-washed header); pinned count chips are neutral. The active folder is always marked (even while a task is selected) by a short bright cool-blue pill on the header's left edge instead of the old violet inset bar and violet outline. Folder state no longer warms the header: `.flow-loop` leaves the name neutral and the unread badge stays a calm glass pill, the live badge a static blue dot.

- Fixed: `prototype-gui-v4.html` still showed the old blue-accent highlight when a task row was hovered (hover linkage `.task-row.peer`: blue tint + 2px blue inset bar, plus `.pane.peer`'s blue outline). `.task-row.peer` is now a neutral `rgba(255,255,255,.05)` lightening with no bar (and `.task-row.selected.peer` stays transparent so the quiet selection card is never double-highlighted), and `.pane.peer` uses a neutral cool-gray 1px outline. Batch-select checked rows and project-head check marks also dropped their blue tint/blue bars for the same quiet slate fill (or transparent when it is the selected row, whose `.sel-card` already carries the highlight).

- Changed: `prototype-gui-v4.html` finishes aligning the three row situations with the reference sidebar. Wire arms now end on the agent tile's left border (rounded corner tightened to 5–9px) instead of stopping at the row edge, and the terminal glow dot is gone, so both running and idle branches plug directly into the tile; the idle branch tint is lifted slightly to stay readable. The collapse chevron is hidden at rest and reveals on row hover / focus / when children are collapsed, so it no longer interrupts the line into the tile. All task titles are now bright `--ink` at weight 500 regardless of status (previously approval / input / queued titles fell back to gray); status reads only from the status line and the wire. Running rows use a 2×4 pulsing dot-matrix status glyph (the reference's Running mark); all other states keep a single state-colored dot; both task rows and the conversation list use the same glyph helper.

- Changed: `prototype-gui-v4.html`'s unselected task rows are now flat like the reference sidebar. Removed the per-row state frames entirely (`.flow-frame` emission in `taskRow`/`conversationHTML` plus its CSS, including reduced-motion / force-motion hooks), removed the state-tint washes and accent bars that belonged to the old framed design (running blue gradient, unread amber background + left amber bar, repeated `flow-row-hit` background loop), and flattened the recessed task-panel box (`.project-tasks` border/background/shadow) so tasks sit directly on the sidebar below the folder header while keeping the left gutter for the trunk wire. Unselected rows now carry state only through the flowing wire (per-state colour/speed/bead), the second-line status dot + word, the unread pip and the live clock; the selected row remains the single full-width quiet card.

- Fixed: `prototype-gui-v4.html`'s selected-row wrapping was incomplete across surfaces. Now every selection presentation uses the same quiet full-width `.sel-card` (or equivalent quiet card) instead of leaving legacy violet/blue bars and tints on some paths: search/filter narrowing wraps the result cursor row (`.task-row.pick`, previously a white tint + violet left bar confined to the row content) and the pick moves the card; select-mode checked+selected rows no longer paint a blue inner tint or blue left bar over the selected card; the conversation list's selected running item clears its blue gradient (full `background` reset) so the quiet fill wins; archived rows now carry `.selected` (in `archiveBlock` and `paintSelection`) and get the same full-row quiet card. The card re-syncs on click via `paintSelection`, on pick moves via `syncSelectionCard`, and on window resize.

- Changed: `prototype-gui-v4.html`'s task-row agent tiles are now uniform neutral glass squares — 26pt, radius 9, clear 1px cool-gray outline (`rgba(160,180,212,.30)`) with a faint top highlight, and brand colour kept **only on the glyph** (Claude orange, GPT green, Gemini blue) instead of tinting the tile's own fill and border. Glyph grows 15→16pt. Selected row keeps the quiet card look with a slightly brighter tile outline/glass, hover lifts the outline, and the plain command-line tile stays a dashed `>_` placeholder. Archive rows and the conversation list inherit the same tile.

- Changed: `prototype-gui-v4.html`'s selected task row is now a quiet full-width card matching the reference sidebar — a uniform low-contrast cool slate fill with a 1px subtle border, no violet left bar, no selection gradient and no animated flow-frame on the selected row. The card is a `.sel-card` overlay drawn behind the row content and the wire, spanning the project section edge-to-edge, so the trunk, rounded branch and landing dot run *inside* the card instead of stopping at the row's edge. Selection is now decoupled from state colour (state remains on the wire and status line); the conversation list's selected item gets the same quiet card. During sidebar search narrowing the card steps aside for the result cursor as before.

- New: `prototype-gui-v4.html` — a copy of the maintained prototype that redesigns the sidebar task row around the reference sidebar's "avatar + status line" pattern. The agent icon moves **out of the state ring**: it becomes a rounded-square avatar tile that answers only "who is running" (Claude warm orange, GPT green, Gemini blue, other agents neutral), while plain command-line tasks get a dashed shell-prompt tile (`>_` terminal glyph) as a placeholder instead of pretending to be an agent. State moves to a second line under the title: colored dot + state word + `·` + agent name (`● 运行中 · Claude Code`), with the dot/word tinted per state (running blue, approval orange, input violet, done green, failed red, queued grey). The conversation list uses the same tile and shows the state inline before the folder, and the archive row shrinks the tile to 22pt. Row height grows 40→48pt to fit the two lines; wires still land at row centre and the five-state flow frame is untouched. The old `.agent-mark` ring (glyph + status ring in one mark) is fully replaced — no residual references.

- Fixed: the prototype's folder → task branch no longer meets the trunk at a hard right angle. When the per-branch path was split out, the corner collapsed into a degenerate quadratic (`M xLine y Q xLine y xLine+r y`), which draws a straight T-junction; the branch now descends from `y - r`, curves a quarter-round through `Q`, then runs horizontally into the task row. Radius scales with row height and the horizontal run and is clamped to 4..12pt, so short rows still read as rounded rather than square. The unread delivery bead already rode the same rounded route.

- Changed: the prototype's folder → task wire is now always present for every visible task row — the connection expresses the hierarchy, not a reward for having a state. Idle and finished rows get a faint static grey branch; only rows with a real state (running / unread / approval / input / failed) layer on the colour, the dashed flow, the landing dot and — for unread — the one-shot delivery bead. The trunk is likewise static unless the folder actually holds a stateful row, so a folder whose tasks are all idle reads as a connected but quiet tree, and the folder head's warm cue is gated on the same condition. The five-state speed/rhythm language is unchanged.

- Fixed: replaying a remote-code command can no longer slip past the destructive-command confirmation when the pipe has no surrounding spaces. `curl url|sh` (and `| sh`, `|sh`) is the common form, but the risk scan only recognised a standalone, space-delimited `|`, so those commands replayed straight through with no prompt. The scan now splits on the pipe character and flags a downloader before it followed by a shell interpreter after it, regardless of spacing; a download with no interpreter still passes.

- Changed: the sidebar now carries the prototype's five-state flow language on both the folder → task wire and the row border, so a running task, a blocked one, a question, unread results and a failure each speak with their own speed, rhythm and display rule instead of sharing one colour. The trunk is a neutral, slow-moving bus; each branch is stroked independently in its state's hue and dash — running is a mid-speed smooth conveyor (22/10, 1.05s per cycle), 待确认 the fastest short dashes in four discrete knocks (6/10, .4s), 待输入 a medium smooth 16/16, 未读 a slow 17/15 with one delivery bead per 4.2s, 失败 the fastest dotted 4/12 in five stepped knocks. Only 未读 is settled by looking and drops off the current row; the other four keep flowing even when selected. `StatusFlowKind.forRow` is now the single decision shared by the wire, the border and the frame report, so one row can never claim two states; the OSC 7501 block kind distinguishes 待确认 (permission/auth) from 待输入 (question), matching the status ring's dashed vs dotted glyph. Reduced motion keeps every route static and removes the bead; urgent states' border dashes knock while the outline keeps breathing. 7 new tests cover distinct speeds, step quantisation, whole-period dash patterns, bead exclusivity and per-branch kinds. 1675 tests / 3 skipped / 0 failures.

- Changed: the prototype (`prototype-gui-v3-quote-breathe.html`) now defines one shared state-flow language for the folder → task wire and the row border, so each state differs in *speed, rhythm and display logic* instead of only in colour. Running = steady mid-speed long dashes (a conveyor, keeps flowing even on the selected row, stops when the run ends); approval = fastest short dashes with stepped cadence (a knock, not settled by clicking); input = medium even dashes; unread = slow dashes plus one travelling delivery bead per cycle (settled — and therefore dropped — on the selected row); failed = fastest stepped dot dashes (an alarm). The trunk is a neutral shared bus with its own slow flow, and each branch carries its own state's colour/dash/speed via CSS variables shared by the flow line, landing dot and rail, so one folder can show a running blue, an unread gold and a failed red at once without bleeding into one colour. A `flowKind()` helper is now the single source of truth for both the wire and the row frame; a 「状态流对照」 demo button stages all five states in one screen. Reduced-motion keeps the paths static and hides the delivery bead; force-motion re-enables each state's own cadence rather than flattening them to one speed.

- Changed: the sidebar's folder → task wire now flows while a terminal is *running*, not only once its result lands. Before this, a wire was drawn only into rows that owed you a look (an unread result) or an answer (a blocked task), so a folder whose only activity was a command in flight showed no connection at all until the command finished. Running rows are now wire targets too: the path still runs down the folder gutter and bends into each row with the same continuously travelling dash, but it lights up from the moment work starts. A running row keeps its wire even when it is the current row — watching a run does not settle it the way reading a result does, and it is exactly the row you are most likely looking at. When a folder has several signals the wire speaks in the most urgent one, matching the head badge's own order (blocked → unread → running): blocked stays orange, unread stays gold, and a running-only folder gets a cool-blue pipe with matching beam and spark, so the light leaving the head agrees with the light arriving at the rows. Folded or unrealized rows still get no branch, since the wire is measured from laid-out frames. 6 tests cover running on/off the selected row, debts still dropping off it, and the folder-signal precedence.

- Fixed: ⌘W inside a terminal now closes the WINDOW instead of deleting the focused task. It used to be bound to Close Tab, which tore down the session and — when it was a folder's last task — cascaded into closing and archiving the whole workspace. The key now follows the same path as the traffic-light close button (`windowShouldClose` → `performClose`): the last window is hidden with its sessions and sidebar rows intact, one of several windows really closes, and an empty window can be closed too. Panels, sheets and other auxiliary windows still take ⌘W themselves. Close Tab remains available by clicking the tab's ✕, middle-clicking it or its right-click menu (no longer labelled with ⌘W), and the Settings › 快捷键 row is now “Close Window” — its saved `settings.json` id stays `closeTab`, so an existing rebind keeps working.

- Fixed: the app no longer crashes in libghostty's CoreText release thread (`cf_release`, `EXC_BREAKPOINT` / `SIGTRAP` at `CFRelease`). The vendored engine was pinned to a build predating upstream ghostty `daeed25`: CoreText creation calls (`CFStringCreateWithCharactersNoCopy`, `CTTypesetterCreateLine`) can return NULL, and the shaper appended the result to its deferred-release pool, so the background `cf_release` thread called `CFRelease(NULL)` after a font-cache rebuild (e.g. moving a window across displays with different backing scale). `scripts/ygbx-libghostty-coretext-null.patch` backports the upstream NULL/OOM handling and flushes the shaper pool with `defer` on every frame exit; `Vendor/GhosttyKit.xcframework` is rebuilt as a stacked bsdiff (`scripts/ygbx-libghostty-coretext-null.bsdiff`) with the existing issue53 + URL-continuation patches untouched, so `setup-libghostty.sh` reproduces the same library byte-for-byte. 1658 tests / 3 skipped / 0 failures.

- New: 常用命令 supports key variables — a command can now press keys for you, not just type text. Reserved words `{{tab}}`, `{{enter}}`, `{{backspace}}`, `{{delete}}`, `{{left}}`, `{{right}}`, `{{up}}`, `{{down}}`, `{{home}}`, `{{end}}`, `{{esc}}` and `{{ctrl-c}}` are keystrokes, not fill fields: they never open an input box, and a suffix repeats the key (`{{backspace:5}}` presses Backspace five times, 1–20). Ordinary `{{name}}` / `{{name:default}}` variables are unchanged and can be mixed freely (`git checkout {{branch}}{{tab}}` asks for the branch, then presses Tab). Keys are sent in order through the terminal's real key-event path, so arrows and Enter stay correct when a program switches DECCKM or the kitty keyboard protocol on; the whole sequence shares one prompt gate, and `{{enter}}` must be the last item — it is the single, explicit exception to the "only types, never runs" rule, shown as ⏎ with a warning in both the save and fill sheets and labelled 「填入并提交」 on confirm. A repeat outside 1–20, a repeated `{{enter}}`, or text after `{{enter}}` is rejected on save (and on import), so a hand-edited `commands.json` cannot smuggle in a half-parsed line. The palette and the task menu's command list carry a compact key badge (⏎ for a submitting command, in red; otherwise ⇥ / ⌫ / ← …), so you can see a command presses keys before picking it. Validation is live in the save and fill sheets: a malformed key such as `{{tab:abc}}` or `{{tab:}}`, and a near-miss such as `{{Tab}}` or `{{ctrl_c}}`, now show an immediate correction hint and block saving instead of silently becoming a fill field that is never asked for. Ordinary variables such as `{{branch}}` / `{{branch:main}}` are unaffected. 27 tests cover parsing order, repeats, reserved-word isolation from fill variables, validation and typo detection, the preview glyphs, the badges and the segmented delivery path.

- New: 设置 › 常用命令的详情面板底部多了「可用变量与试看」——一张可折叠的速查表（从按键词表自动生成，每个变量可「复制」或「插入」到命令末尾），加一个逐步回放：把命令拆成"键入文本 / 填入变量 / 每一次按键 / 提交"的时间线，可播放、单步、点任一步跳转，并显示执行完那一步后的输入行。`{{tab:5}}` 会展开成 5 个独立的按键步骤，所以按错次数或回车位置不对时能直接定位到第几步。回放和真实投递共用同一个 `SavedCommandPlan` 解析结果、同一份变量词表，不维护第二套真相。

- Changed: the sidebar's 「重放上一条命令」 now actually runs the command instead of only typing it. The row used to fill the input line and stop — safe, but a click that did nothing visible until you pressed Return, and the item vanished entirely whenever an agent or a command held the foreground. Replay is now an explicit run: a non-destructive command goes out through the shell-control hook the moment the shell is at the prompt; when the shell is busy it is held in a single slot and released on the next `available` marker (the same one that ends a command), so you can replay from a running task without waiting or interrupting it, and the newest click wins. A short note says a replay is queued; a remote shell or a tab with no shell integration refuses with a beep and a note instead of silently dropping the click. Because a run no longer stops at the input line, `ShellCommandRisk` now scans the command for destructive shapes before Release — `rm -rf /` / `~` / `$HOME`, `git reset --hard`, `git clean -f`, `sudo`, `mkfs`/`dd of=`/`> /dev/`, `curl|sh`, a fork bomb, shutdown and `kill -9 -1` — and routes those through a confirmation sheet showing the exact command and why it was flagged, with the same cancel/Esc semantics as the delete confirmation. Routine cleanup such as `rm -rf build` is deliberately not flagged, so the prompt stays meaningful. Only this sidebar action changed: the 上次 bar, saved commands, and the status-bar pills still type-and-don't-run. Tests cover the risk corpus, run-now vs queue-vs-refuse, prompt release (including a marker that races the foreground pid), and menu visibility while busy.

- Changed: the sidebar speaks English too. It was the last region whose copy was written straight into the views as Chinese literals (`Text("已选")`, `help: "归档任务"`, `"\(count) 个任务正在运行"`), which worked only because a missing translation falls back to the key: the Chinese build read fine and an English build would have printed Chinese. Every user-visible string in the sidebar now goes through `Localizable.strings` with an English key and a Chinese translation — dimensions, filter chips, sort keys, the four section labels, row and folder actions and their tooltips, the archive section, the bulk bar, the unread badges' accessibility labels, the delete/close confirmations and their reason lists, and the two surfaces that shipped this week (the close-undo bar, the 上次 bar and its buttons). The relative time column keeps three-character English (`now` / `12m` / `2h` / `1d` / `3d`) because its label is a fixed 46pt; the Chinese stays 刚刚 / 12分前 / 2小时前 / 昨天 / 3天前. Two places compared a *translated* string to decide what to do — the chip tooltip (`title == SidebarTaskFilter.running.title`) and the bulk bar's help (`switch title`) — and both now switch on the enum, because the comparison silently became wrong the moment the copy changed. Three genuine key collisions surfaced while translating and were split rather than left to `.strings`' undefined last-one-wins: `Remove` (quote tray 移除 vs command row 删除), `Done` (quote sheet 完成 vs task filter 已完成, now `Finished` for the filter and status line), and `Running` (filter 运行中 vs the tooltip's 正在执行, now `Working`) — plus `name (optional)` and the duplicate menu/agent rows deduped. The ghostty-import alert had been showing English in the Chinese build since the rename: its key said `…into ygbx?` while the table still had `…into yguangbxiu-cli?`, so the two never met. A new `LocalizationCoverageTests` now holds the line: every key used in `Sources` must exist in the Chinese table, no key may appear twice, and a translation must carry exactly the placeholders its key carries (`%d` → `%@` is a garbled row, not a compile error).

- Fixed: copying out of a rendered code block gives back the command instead of the box. Agent replies draw fenced code as a widget — a `│` gutter on every row, `┌─ bash ─` / `└────` frame rows, everything padded to a fixed column — and a mouse selection copies those cells verbatim, so `│ curl …` pasted back as `command not found: │`. Every copy route already funnelled through `TerminalCopySanitizer` (⌘C, right-click, the floating bar, copy-on-select, OSC 52, and the `readSelection()` that Quote / 保存为常用命令 / Ask-agent share), but the sanitizer only recognised a gutter at column 0 — and agents indent the whole block inside their reply, so the gutter almost never sits there and the whole selection passed through untouched. The gutter is now found behind any indentation, and that indentation is dropped with it (the box's placement, not the command's), while indentation *after* the gutter is still the command's own. The frame rows hugging the block are dropped too, and the right-edge scrollbar was never the only decoration. Still a no-op for everything that is not a code block: a table row ends in `│`, a tree row's first glyph after the gutter is another box stroke, `└── README.md` closes on a letter rather than a horizontal, a frame row needs both a corner and a closing stroke *and* to touch the block, and a selection with no gutter line at all is returned untouched. 20 tests cover the shapes (indented gutter, frame rows with and without indentation, wrapped continuation row, tree, table, plain text, idempotency). Edit ▸ Copy joins the same path: that row is a nil-target responder action and the terminal surface never answered `copy:`, so the menu entry stayed permanently greyed while ⌘C worked — the surface answers it now with the same cleaned selection, and enables the row only while a selection exists (a disabled key equivalent falls through, so ⌘C with nothing selected still reaches the key handler).

- New: 常用命令 now work from inside the terminal, not just the sidebar. A pane's right-click menu gains 「常用命令 N ›」 beside the existing 「另存为常用命令」 — the take-back half of the shelf. It drills down in place (the same popover, no nested flyout): a 返回 row, up to five commands scoped to that pane's workspace and shell cwd, then 查看全部… / 管理常用命令… at the foot. Picking one follows the same fill-only path as everywhere else — the command is typed into THIS pane's input line with `{{name}}` placeholders raising the fill form first, no Return, so you can read and edit it before anything runs. Empty shelf keeps the row disabled with 「（还没有）」.

- Changed: the right panel resizes by dragging the divider. It always had a drag gesture, but the handle was a 7pt invisible strip *inside* the panel's leading edge while the pointer aims at the 1pt separator between terminal and panel — the line itself was outside the hit area — and the panel's floor equalled its design width, so at the default 230 the only direction that moved was wider. The grip now lives in the window and straddles the separator (10pt), shows a violet hairline and the resize cursor on hover, drags 190–480, and persists per window like the left sidebar. The floor is decoupled from the design width (`minWidth` vs `fullWidth`) so narrowing actually works, and a stale `rightSidebarWidth` below 190 restores clamped to it.

- New: Settings › 快捷键 rebinds the menu bar. Every app command that carries a key is a row — its current combination on the right — and clicking it records the next keystroke instead of asking anyone to type `⌃⌘E` by hand. Esc backs out, a bare letter is refused (it would swallow terminal typing), and a combination already spoken for is refused with the name of the command holding it: the check covers both this table and the rest of the menu bar, so a rebind cannot quietly take ⌘O from Open Folder or the hidden ⌘T alias. Rebindings write to `settings.json` under `"shortcuts"` (deviations only, keyed by action id, `"⌃⌘E"`-style so the file stays hand-editable; `"ctrl+cmd+e"` parses too) and the menu bar is rebuilt on the spot, so the new key works before the Settings window closes. Rows that deviate offer 默认 to restore one, the page offers 全部恢复默认, and the shipped keys live on `ShortcutAction.defaultBinding` rather than in the menu code — one place to read what a shortcut currently is.

- Changed: a project's files open in the right panel, never in the left sidebar. The left column is the task list and stays the task list; the file tree used to replace it, which made "look at the folder" cost you the list of what is running in it. The tree is now one of the right panel's pages (智能体 / 历史 / 信息 / 文件), with its own segment in that panel's footer, and the top strip's folder button opens the panel on it — the button and ⌃⌘E are the same gesture, and pressing again closes the panel. The root is unchanged: the project's pinned folder (`worktreePath ?? rootDirectory`), never the active task's `cd`, with the diff pill's "Show in File Tree" still free to root it at the repo it just listed for as long as that workspace + session stay active; closing the panel drops that temporary root. `sidebarContent` is retired — files saved by the build that had it decode as a task list, and the panel's own page is what restores. The tree follows the folder you last pointed at — clicking a project's row in the sidebar re-roots the panel without moving the terminal you are reading, and clicking one of its tasks claims it back (a task belongs to its folder). The sidebar now says which folder that is: the panel's folder wears a selected card — violet wash, 3pt violet edge, violet hairline — while a folder that merely holds the task on screen keeps a quiet 2pt grey edge, so the two states never read as two selections. A relaunch seeds the selection from the restored active folder instead of starting with nothing selected. The rows themselves were rebuilt for a 230pt column: the disclosure chevron has a lane of its own instead of being drawn on top of the folder glyph (a stray "v" stuck to every directory), folders are outline rather than the filled lozenge the old 252pt sidebar wanted, names and badges follow the panel's type scale instead of the sidebar's (so the 侧栏字号 setting no longer inflates them), rows sit at 28pt with a 5pt selection radius, indent guides are one notch quieter, and the diff badge is a tinted number pair rather than a chip that competed with the name.

- Changed: Settings › 常用命令 is a two-pane editor now — a list on the left, the selected command's full detail on the right, opened on the first row. The detail is not a preview with a pencil: every field *is* the input control (command, name, scope pills, aliases, a live "types into the input line" preview that fills `{{name:default}}` in green and leaves still-asked variables amber), so looking at a command and editing it are the same act. Edits write themselves back to `commands.json` 700ms after the last keystroke and say so in the footer — `编辑中…` while typing, a green `已保存 · 23:58` for 1.6s, then back to a quiet 已保存 — and the reminder fires **only when the content actually differs from what is stored**: typing and then undoing to the original text, or opening a row without touching it, stays silent. A blank command never overwrites the stored row (it turns the field amber and keeps the last usable text on the left, because the list reads the store and never the half-typed draft). New commands have no row until the first character is typed; a failed save (duplicate in the same scope, or the 200-row cap) reports the reason inline instead of swallowing it. Deleting still offers undo for five seconds, import/export/reveal moved to the page footer, and the settings window became resizable (860×580, min 720×500) because the right pane is a real editor — every other page is leading + Spacer + trailing, so extra room only adds breathing space. The save/edit floating panel is untouched and still serves the terminal entry points (task right-click, ☆, a ⌘P draft), which need a form over the terminal rather than a settings page. 1543 tests / 3 skipped / 0 failures.

- Changed: typing no longer starts a sidebar search. Clicking a sidebar row used to hand the keyboard to the sidebar, so the next printable key opened a folder-scoped query — swallowed, then replayed into the search field. The intent was "no shortcut needed", but in practice a stray keystroke next to a click could turn into a search the user never asked for, and the field was no longer the thing that decided whether a search happens. That path is gone: the search field is the only doorway, `⌘F` / `⌘⇧F` open it and put the caret in it, and a printable key typed while the sidebar is merely *selected* goes wherever AppKit's first responder points. `↑↓` still walks a narrowed result list. Removes the `handleTypeAhead` key monitor, its deferred key replay, and the sheet guard that existed only to stop it from eating a form's letters.

- Fixed: a clipped sidebar title can be read again. A long task name ends in `…` and the row keeps only its beginning, and hovering over it showed nothing at all — the row is covered end to end by `RightClickCatcher`'s AppKit view and its time column re-renders on a `TimelineView`, so the system `.help` tooltip never got a stable owner and never appeared. ygbx now draws the full name itself: after 180ms of hover a card opens below the row (above it near the bottom edge, clamped to the window horizontally), in the sidebar's own display face and theme colours, over one quiet line naming the folder, the agent and the state. It only appears when the title was genuinely clipped — the row compares the text's ideal width against the width the column gave it, so an untruncated row stays quiet — and never while a context menu, the rename field, the ⌘ key chips or 批量选择 owns the row. One card per window in a layer above every pane: the sidebar's `ScrollView` cannot clip it, and a single shared timer serves the whole list instead of one per row. Covers task-tree rows and the flat 会话 list.

- Fixed: the saved-command form accepts typing. It is now a floating panel keyed by `makeKeyAndOrderFront` (the same host as ⌘P) with native `NSTextField` inputs and an explicit `makeFirstResponder` on open, instead of an AppKit sheet carrying SwiftUI `TextField`s — a shape where the window drew, took clicks, and then swallowed every keystroke. The sidebar's bare-typing search also stops intercepting keys while a sheet is attached to the window. New commands now default to the **global** scope (editing keeps the row's own scope): saving always happens with some folder open, so following it made a command disappear as soon as the user switched windows.

- New: saved commands — the remaining P2 pass. `{{name:default}}` gives a variable a default that pre-fills the fill form without changing the saved text, and an opt-in "remember these values" checkbox stores the last values per command (`false` on upgrade, stale keys dropped when the command's variables change). A terminal right-click with a selection now offers 保存为常用命令…, taking the selection snapshot from the moment of the click because presenting the sheet clears the terminal selection. Project scope is now resolved through `git rev-parse --git-common-dir` at query time, so commands saved in one worktree appear in the others while old `commands.json` rows need no rewrite. Settings › 常用命令 gains Export… / Import… panels: imports re-id every row, skip duplicates by command + resolved scope, leave the shelf untouched when the file is unreadable, and stop cleanly at the 200-row cap. 1509 tests / 3 skipped / 0 failures.

- New: saved commands. Shelve the commands you retype — `git pull --rebase`, `pnpm dev`, a kubectl port-forward — and they come back as a section at the top of ⌘P and as a five-row shortcut list in a task's right-click menu. Saving is always an explicit act (task menu, tab menu, the 上次 bar's ☆, a ⌘P query that matched nothing, or Settings › 常用命令), never a scrape of shell history. What is stored is text, and what a pick does is type that text into the shell's input line through the same `CommandInsert` path as 重新执行: no Return, no control-protocol run, so a shelved command is visible, editable and ⌃C-able before it can do anything. `{{name}}` placeholders raise a small form instead (suggested values for `branch` / `service` / ports, a live preview, and a confirmation that stays disabled until every value is non-blank) and the assembled line still stops at the input line; a blank value never becomes an empty argument. Commands are scoped to the folder they were saved from or to every project, the shelf follows the shell into subdirectories, and the list is ordered by pin → manual drag order → use count → recency. `⌘⇧P` (or the sidebar footer's terminal glyph) opens the whole shelf grouped by scope, while the right-click entry is a five-row in-place drill-down in the same popover — a menu is not a scrolling browser. Storage is its own `commands.json` in Application Support (owner-only, atomic, corrupt files quarantined instead of dropped) because `state.json` is written per window and app-global data mixed into it would race. A duplicate command + scope is refused rather than silently overwritten, multi-line commands are refused (join with `&&`), a credential-shaped line is flagged before saving, and 200 rows is the cap.

- New: a shell task's last command survives a relaunch — including the relaunch after that. Nothing of the old screen can (the PTY is gone, see `Persistence`'s header), so a restored pane used to come back completely blank; it now opens with one line between the pane header and the fresh shell — 上次 · the command, its exit code, how long ago — and that line steps aside the moment the user types. The line is stored verbatim: its whole purpose is to be handed back to the shell, and any rewrite would make a rerun run something the user never typed, so there is no masking pass and no "keep the raw text" switch — `state.json` is a plain-text file and this is what it holds. The restore also echoes the record back on the next save: a relaunch has no completed command of its own, and without that echo the first snapshot blanked the line, so the second relaunch showed nothing at all. 重新执行 no longer RUNS anything: both the bar's ⤵ and the sidebar's 重新执行上一条命令 only type the command into the shell's input line (`CommandInsert.fill` → `sendInput`, no Return, no control-protocol key sequence), hand focus back to the surface, and stop there — the text may predate the restart, so the line editor is the one place where it is visible, editable and cancellable with ⌃C before anything happens, and a multi-line command is refused outright because a newline would execute on arrival. The sidebar menu keeps its plain verb rather than embedding the command in its title. The same rule now covers the status-bar pills that used to fire immediately — the Node / git-branch switchers and the proxy `unset` type their command instead of running it, so the pill's label refreshes from the environment probe only after that Return: a moment of "still shows the old version" in exchange for nothing leaving ygbx's chrome without the user's own keystroke. `Session.runShellCommand` survives as the deliberate exception for the CLI / hook control path, where an automated caller really does mean "run it now". No cleanup code: `state.json` is rebuilt from the live model, so deleting a task deletes its record with it.

- New: a task's right-click menu leads every row with an icon. The six verbs borrow the glyphs the row's hover buttons already taught — `pin` / `archivebox` / `trash` — so the menu and the icon cluster name the same action the same way, and the three verbs with no hover button take the shape of their outcome: `pencil` edits the name, `rectangle.split.2x1` is the split the new side task is born into, `arrow.clockwise` is one more run of the same command. The glyph column is a fixed 15pt so every title starts on the same x whatever the symbol's natural width, icons inherit their row's ink (the 删除记录 row is red end to end), and `pin.slash` marks 取消置顶. The shared `YgbxMenuRow` gained an optional `systemName` rather than a new row type, so the rest of the app's menus are untouched — they are dense lists where a glyph per row would only add noise.

- Changed: closing a folder no longer asks — it offers the folder back for five seconds. The old flow ended every emptied folder with a modal "close it?" question (in the four-button shape: keep/close crossed with "ask again"/"never ask again"), which interrupted a routine tidy-up to demand a policy the user could not know yet. Two things replace it. First, removing a folder's last task (archived or deleted) simply leaves the folder open and empty in the sidebar, with no prompt at all; closing stays the user's own gesture (the row's ×, its right-click menu, ⌘⇧W). Second, that gesture is now reversible: a plain folder — no worktrees, nothing touched on disk — closes immediately, its engines deliberately kept alive, and a hairline bar rises from the bottom of the window with 已关闭「folder」· 撤销. Clicking 撤销 re-inserts the *same* workspace object at the same index with its tabs, their running commands, its pin state, its 已归档 records (pulled back out of the window-level stash) and its git/usage watchers re-armed; letting the bar drain is what finally terminates the sessions. A second close replaces the offer and tears the first one down at once, quitting commits it, and closing the window's last folder is final — there would be no window left to host the bar. Worktrees and source folders keep their existing sheets, because those can remove a directory from disk and no toast should promise that back.

- New: `⌘F` / `⌘⇧F` search the sidebar. With the keyboard in the sidebar (a row or the field was just clicked), `⌘F` searches the folder you are in — its tasks and side tasks, and the field wears a 仅：<folder> chip whose 搜索全部 returns to the whole list; anywhere else `⌘F` keeps its old job, the terminal's own find bar, and the menu row retitles itself accordingly. `⌘⇧F` opens the same field across every folder. (Plain typing no longer starts a search from a clicked row — see the entry above; the field, `⌘F` and `⌘⇧F` are the only ways in.) `↑↓` walks the results and `Enter` opens the row under that cursor (a folder-name-only hit falls back to the folder itself), then leaves search mode; `Esc` clears the needle, a second `Esc` leaves the field. Archived records stay out of the results, matching the tree.
- New: while the sidebar is narrowed, the search cursor owns the selected state. The row under `↑↓` wears the violet bar and fill, the live current task steps back to plain text (one violet bar per list, or neither reads as "where the keyboard is"), clicking a row moves the cursor to it, and the list scrolls to keep the cursor on screen; the current task's chrome comes back the moment the search ends. Context parents — a row drawn only because one of its side tasks matched — stay visible but are stepped over: they matched nothing, so neither `↑↓` nor `Enter` stops on them. The prototype (`prototype-gui-v3-quote-breathe.html`) carries the same rule — `.task-row.pick`, `#tree.is-narrowing` handing `.selected` over — so the interaction can't drift away from the design.

- New: hold ⌘ and the sidebar shows where a keystroke lands. Folders wear `⌥⌘1…⌥⌘9` in the list's own order (已置顶 first, then 全部项目), and the tasks of the folder you are in wear `⌘1…⌘9` — numbering restarts inside each folder, and only rows actually drawn take a number, so a row folded behind 更多 N is neither numbered nor reachable, and a search narrows both sets to what is on screen. Chips appear after a 170ms hold (a quick ⌘C never flashes them) and give way again on release, and a row's clock, unread pip and action cluster step aside while they are up. `⌘1…⌘9` moves off Tab switching to make room; tabs stay on `⌃⇥` / `⌃⇧⇥` and in the View menu. Folder shortcuts use ⌥⌘ rather than ⌘⇧ because ⌘⇧3/4/5 are macOS's screenshot keys and never reach the app; that displaces the old ⌥⌘ workspace switch, whose menu rows stay clickable.

- New: in-app auto-update via Sparkle. The app checks GitHub once a day, and `Check for Updates…` runs the same check on demand; when a newer release is found Sparkle shows its standard window, downloads the DMG, verifies its EdDSA signature, replaces the app and relaunches — all after the user confirms (no silent install). The old GitHub-API-only manual checker and its custom prompt window are removed. **One-time migration:** the first Sparkle-enabled release must be installed by hand; upgrades work automatically from then on. Signing uses the fixed `yguangbxiu-cli Release` certificate (leaf pinned in CI) and a CLI-specific EdDSA key, so this build cannot be superseded by a differently-signed package. Release config and credential handling are documented in `docs/guides/自动更新-运维配置.md`.
- New: quote terminal output and send it with your next message (`⌘⇧C`). A finished selection raises a floating Quote / Copy bar; each capture becomes a chip above the composer with its own note (针对这段的补充), its own delivery mode (inline, or a disposable `@…` file once the block passes 900 bytes) and a preview of the exact payload. Drag-selecting a second range still works, and a full-screen program that owns the mouse falls back to quoting the ~30 rows above the cursor — the notice says so instead of pretending it read a selection. A block over 8 KB whose file cannot be written cancels the send rather than blowing up the prompt, SSH panes always send inline (a remote agent cannot read a local path), and the sent record keeps the prompt plus its files so they can be inspected or cleaned up afterwards.
- New: gather sidebar tasks and act on them in one go. The checklist button at the right of the sidebar header switches the list into selection mode; the filter chips give way to a bar with 已选 count, 归档, 删除, 全选, 反选 and 取消. In the mode every row's chevron becomes a leading checkbox (the lane stays reserved either way, so titles don't shift), project and worktree heads show 全选 / 半选 and a ✓N badge, a folder with no tasks can be gathered too (its row has no task ids, so it joins the batch by itself and the delete closes it), and a click anywhere on a row toggles it (⇧-click extends from the anchor). Dragging across rows draws a selection band. Works in both the 项目 tree and the 会话 list, and the set can span projects. Archiving keeps the usual 已归档 records; deleting asks once for the whole batch and spells out how many are running and how many side tasks stay. Unlike single-row archive/delete, a batch does not stack a "close this folder?" sheet per emptied project. The header's 批量选择 glyph is the prototype's own path (two ticks + two bars) rather than SF's checklist. The sidebar's minimum width moves from 220 to 252 so the header's four buttons and the 项目/会话 labels stay on one line.
- New: the sidebar's text size is a setting (`sidebar.fontSize` in Settings, 10–20, default 16). It scales the sidebar only — the terminal keeps its own `font-size` — because the two columns are read at different distances.
- New: an agent is identified from the process holding the terminal, not from the name typed. A shell alias, a symlink, the agent's own second entry point (`dst` beside `dsh-tui`), an absolute path or a custom agent's own binary all bypass the `bin/` wrapper, and the tab used to stay an anonymous "Terminal N"; its argv is read through `KERN_PROCARGS2` instead. Generic interpreters (`node`, `npx`, `python`, …) are deliberately never used as an identity — matching those would turn every node process into the same custom agent.
- New: a release pipeline. `.github/workflows/package.yml` runs the same local packaging scripts, attaches the DMG + `.sha256` to every `main` push as an artifact, and publishes them to GitHub Releases for a `vX.Y.Z` tag. The job fails early when the tag, `AppInfo.swift`'s `displayVersion` and the CHANGELOG heading disagree.
- Fixed: a relaunch no longer turns every restored task's 结束时间 into 刚刚. A restored tab starts with nothing running, then the program itself boots — dsh-tui paints its first frame and re-declares the `working` phase it resumed from — and the CPU probe / that declaration ended the short "run" a second later. Because `running → stopped` was treated as "the turn ended", that boot transient stamped `lastTurnEndedAt = now`, overwriting the honest time the last real turn had left in `state.json`; the sidebar then read 刚刚 down the whole column instead of 昨天, and 「最近结束」 sorted by launch order. A run now only books a turn end when the user drove it — a keystroke into that tab or a submitted prompt — while an explicit turn end (a hook `done`, an OSC 7501 done/error) keeps stamping unconditionally. A program starting up is not a conversation finishing.
- Fixed: the floating Quote / Copy bar no longer swallows the next drag, so selecting a second range still offers the same actions. The bar also stays available while the per-quote note editor is open, which is the normal multi-quote path.
- Fixed: a task's agent identity and its conversation name survive a relaunch. A hand-typed `claude` in a plain terminal only ever lived in `transientAgent` (runtime-only) and the OSC title only in memory, so both tasks came back as an anonymous "Terminal N" with no icon even though the tab itself survived.
- Fixed: ⌘Q and `pkill` no longer lose the last second of work. SIGTERM/SIGINT are handled explicitly (the debounced save is flushed before exit), a store that is tearing down refuses to detach tabs or close folders, and engines are silenced before they are killed so an exit callback cannot be read as "the user closed this tab". `state.json` is also backed up before every write, an unreadable file is quarantined instead of overwritten, and the backup is promoted when `state.json` is missing — instead of a single bad write leaving nothing to recover from.
- Fixed: two DSH TUI tasks in one folder no longer fight over one conversation on restart. Every dsh-tui tab used to be replayed as `dsh-tui --continue` — a *runtime* lookup for "the newest session in this folder" — so restoring two of them in the same folder (36 ms apart, measured) resolved both to the same conversation, and `dsh-tui`'s cross-process mount ledger (correctly) refused the second writer: `cannot resume session "…": it is mounted by another TUI terminal (pid N)`, leaving a tab stuck on the error page. A tab now remembers which conversation it is driving and resumes exactly that id (`--resume <id>`, idempotent); the id is learned with no vendor hook by intersecting the ledger's owner pids with the pids on the tab's own pty (every process on a pty belongs to exactly one tab). A tab whose id was never learned — an upgraded state file — still gets the `--continue` lookup, but only once per folder per launch; the others start their own session, which can never collide. A conversation a live TUI outside ygbx still mounts is not attempted at all (the launch starts a new session instead of a refusal page), a repeated id inside one restore goes to the first tab only, and each decision is logged to `stderr.log`. This reproduces on *any* restart with two or more DSH TUI tabs — a normal quit, ⌘Q, or an update — not just a crash.
- Fixed: a DSH TUI task whose conversation refused to come back after ⌘Q. `dsh-tui` gates every resume on its own cross-process mount ledger and decides occupancy with a bare `kill(pid, 0)`, so once macOS recycled the pid of a TUI that had died, the dead record read as a live terminal and `dsh-tui --continue` failed with `cannot resume session …: it is mounted by another TUI terminal (pid N)` until that unrelated process happened to exit. Before launching a DSH TUI tab ygbx now drops the records that provably cannot still be driving a session — their stamp predates the process that currently owns the pid — and leaves every record it cannot disprove alone. The ledger is only rewritten when something is actually stale.
- Changed: the product rename is finished. Environment variables are `YGBX_CLI_*`, the SSH wrapper is `ygbx-cli-ssh` (the old `ygbx-ssh` wrapper is removed), deep links are `ygbx-cli://resume?…` — the bare `ygbx://` scheme no longer resolves — and settings live in `~/.ygbx-cli/settings.json`. Existing state is carried over at launch from the `kooky` support directory and from `~/.kooky` / `~/.ygbx`: files are copied only when the destination is absent, and settings are merged key by key with the newer file winning, so an upgrade never opens an empty app.

## v0.52.1 — 2026-11-28

- Fixed: closing a sheet with Esc no longer stops it from opening again. After pressing Esc on New SSH Workspace, File › New SSH Workspace stopped opening it, and the sheet could pop back up on its own when the sidebar was shown again. New Worktree and the close confirmations had the same problem, so a worktree whose confirmation you closed with Esc couldn't be closed again. Thanks @kaijianding for the report, the diagnosis and a draft fix. (#88)
- Fixed: closing a worktree while the sidebar is hidden (with ⌘⇧W, with ⌘W on its last tab, or by exiting its last shell) now brings the sidebar back and asks for confirmation instead of doing nothing.

## v0.52.0 — 2026-11-28

- New: drag a tab onto a workspace in the sidebar to move it there. The tab keeps running, and the window switches to that workspace to show it. Drop the tab on an empty part of the sidebar to give it a workspace of its own. Works from another window too.
- Fixed: closing one pane of a split no longer leaves the terminals in the remaining panes blank. Dragging a pane's only tab into its neighbour did the same. Thanks @uuuyuqi for the report, the diagnosis and a draft fix. (#89)
- Fixed: a worktree could disappear from the sidebar on the next launch when its source workspace's active tab was sitting inside that worktree, or in a different repository.

## v0.51.14 — 2026-11-27

- Fixed: closing one pane of a split no longer leaves the terminals in the remaining panes blank. Dragging a pane's only tab into its neighbour did the same. Thanks @uuuyuqi for the report, the diagnosis and a draft fix. (#89)

## v0.51.13 — 2026-11-26

- Fixed an issue where ⌘-clicking a URL could append text from the next line of terminal output. For example, a dev server URL followed by `9 assets` could open at `/9`. Long URLs that wrap at the edge of the window still open in full.

## v0.51.12 — 2026-10-12

- New: keyboard shortcuts that match Ghostty, Warp and cmux. ⌥⌘ + arrow moves focus to the split in that direction, ⌃⌘ + arrow moves the nearest divider, and ⌘Home / ⌘End / ⌘Page Up / ⌘Page Down scroll the terminal to the top, to the bottom, or by a page — following your Ghostty config if you've rebound them.
- New: ⌃⌘[ / ⌃⌘] step to the previous / next workspace, wrapping at the ends. The sidebar scrolls to the workspace you land on and unfolds its group if it was collapsed. Thanks @kaijianding for the idea and a draft implementation. (#84)
- Changed: ⌘9 now jumps to the last tab, as in Ghostty, Warp and browsers.
- New: hide sessions from the History panel. Hover a row and click the eye to hide it; "show hidden" brings them back so you can restore them. kooky only remembers what you hid — the agents' own conversation data is never touched. Thanks @kaijianding for the idea and a draft implementation. (#83)
- Fixed: running `omp update` inside kooky now updates omp itself. omp used to mistake kooky's launcher for its own program and overwrite it, so the update didn't stick and the agent's status dot went dark until kooky restarted. Thanks @kaijianding for the diagnosis and a draft fix. (#82)

## v0.51.11 — 2026-09-23

- Fixed: switching Node versions or Git branches, or unsetting proxy variables from the status bar preserves unfinished shell input and the cursor position, even when you keep typing during the switch. Actions run in the current zsh, bash, or fish session without mixing commands with your input or executing unfinished text. Proxy unsetting clears both lowercase and uppercase variables, supports fish, and leaves other terminals' settings alone.
- Fixed: zsh prompts refresh after a status-bar switch, so cached version and branch information stays current. macOS Bash 3.2 preserves your input but refreshes its cached prompt on the next normal command submission.
- Changed: bundled themes now live in individual Ghostty-style files, making new themes easier to add while preserving all existing colors and theme selections. Palette entries keep their explicit color indices regardless of line order. Thanks @kaijianding for the refactor. (#77)
- Fixed: closing an agent tab or quitting kooky keeps terminal I/O available while the foreground processes finish their shutdown hooks and cleanup, avoiding unnecessary waits caused by stopping I/O first. Cleanup waits for the whole foreground process group, with a bounded grace period and forced termination for unresponsive processes. Thanks @kaijianding for the diagnosis and initial fix. (#76)

## v0.51.10 — 2026-09-03

- Changed: closing the last window no longer quits kooky. The window is hidden with its terminals and agents still running, the app stays in the Dock like Terminal and iTerm do, and clicking its icon brings the same window back exactly as you left it. ⌘Q still quits.

## v0.51.9 — 2026-09-03

- New: windows come back where you left them. Each window's size and position is restored on the next launch; one whose display is gone lands centered on the main screen at its old size. A new window (⌘⇧N) takes the current window's size. Thanks @kaijianding for the draft implementation. (#75)
- Fixed: Shift+Enter in Claude Code, pi, omp and other TUI programs now inserts a newline instead of typing a literal `\`. Return is handed to libghostty the way Ghostty does it, so Ctrl+Enter and Option+Enter reach programs as themselves and a `keybind = shift+enter=…` line in your Ghostty config takes effect. The old shell line-continuation shortcut goes with it; add `keybind = shift+enter=text:\\\r` to your Ghostty config to keep it. Thanks @kchen0x for the report and diagnosis. (#72)

## v0.51.8 — 2026-09-02

- Fixed: quitting kooky with ⌘Q while an agent was running no longer turns that tab into a plain terminal on the next launch — the agent comes back and resumes its conversation, as it did before v0.50.1. Thanks @kaijianding for the diagnosis and a draft fix. (#70)

## v0.51.7 — 2026-09-02

- New: the session history panel can be narrowed to the current workspace — tick "only this workspace" under the agent chips to list only conversations that ran inside the active workspace's project (its git repository, or the workspace folder outside git), so a busy machine's history stops burying the project you're in. The agent chips follow the workspace filter, and the header count follows every filter that's active. Thanks @kaijianding for the idea and a draft implementation. (#71)

## v0.51.6 — 2026-09-01

- Fixed: the numeric keypad Enter key now sends Return instead of being ignored. (#67)
- New: middle-click a tab to close it. (#66)
- Fixed: resizing the left sidebar no longer makes the terminal jitter, and the right sidebar can be dragged again. (#65)
- Faster: clicking between tabs now switches immediately, without waiting on the double-click-to-zoom gesture. (#64)
- Fixed: Ghostty user theme files now load their complete configuration, so settings such as selection and cursor colors take effect. (#68)

## v0.51.5 — 2026-08-26

- Fixed: a tab opened with `kooky-cli open --no-focus` now actually starts working in the background — the shell (and any `-e` command or agent) runs immediately instead of waiting for the tab to be clicked, while everything the flag promised still holds: kooky stays in the background and what you're looking at doesn't change. Rendering stays paused for hidden tabs, so a busy background tab costs no GPU. (#59)

## v0.51.3 — 2026-08-24

- New: `kooky-cli open` takes `--title <title>` to name the tab from the start (it outranks the automatic title, exactly like renaming the tab by hand), and `--no-focus` to open it in the background — kooky isn't brought to the front (including when the CLI has to launch it first) and the tab doesn't replace what you're looking at; like kooky's own restored background tabs, it starts running when first shown, and `kooky-cli focus` brings it forward. A new `rename --tab <uuid> --title <title>` command retitles an existing tab. Requires this version of the app; an older kooky ignores the new options. (#57)

## v0.51.1 — 2026-08-21

- Improved: `kooky-cli open` no longer needs `--cwd`. Without it the tab opens where the active workspace already is, so `kooky-cli open` on its own means "give me a new tab" and `--agent` alone starts an agent right there. (#56)

## v0.51.0 — 2026-08-21

- New: `kooky-cli` — control kooky from scripts, launchers, and other apps. `open` opens a tab at a directory, optionally running a command or starting an agent there; `resume` reopens an agent conversation; `list` prints every window, workspace, and tab with their ids; `focus` and `close` target one tab; `status` reports whether kooky is running. Everything but `status` launches kooky first if it isn't running. See the README for the full command list and where the binary lives.

## v0.50.7 — 2026-08-18

- Fixed: Ctrl+Space, Ctrl+digit, and Ctrl+punctuation combos sent nothing at all — e.g. Ctrl+Space as a tmux prefix was dead. They now send the standard terminal bytes, and Ctrl+Option combos and the kitty keyboard protocol work too. Thanks @h0hmj for the report and a draft fix. (#54)

## v0.50.6 — 2026-08-18

- New: `kooky://` deep links — external tools can reopen an agent conversation in kooky. `kooky://resume?agent=<agent>&id=<conversation-id>[&cwd=<path>]` resumes the conversation in a new tab at its own project directory; if it's already open in a tab, kooky jumps there instead of spawning a duplicate. Works from a cold start, accepts the `cwd` parameter for conversations older than the session scan keeps, and every refused link explains itself in a visible sheet. Links can't inject prompts, commands, or arbitrary directories — conversation ids are strictly validated and only agents kooky already reads session stores for are accepted.
- Fixed: picking a workspace or creating a worktree via ⌘P now restores the target window from the Dock when it was minimized.

## v0.50.5 — 2026-08-12

- Fixed: switching windows could crash the whole app with a renderer segfault, typically on terminals that had been running for hours. The bundled terminal engine now guards the cursor render path, recovers cleanly from interrupted render updates, and no longer tears down its render state every frame on long-lived terminals. (#53)

## v0.50.4 — 2026-08-10

- Improved: refreshed the main-window UI with softer selection states, quieter dividers, clearer typography, and tighter spacing across tabs, workspaces, and the Agent panel.

## v0.50.3 — 2026-08-10

- Fixed: a workspace created while the app is running (⌘N or the sidebar `+`) showed up blank — no tab bar, no terminal — until the window was resized. New workspaces now appear immediately. (#52)

## v0.50.2 — 2026-08-08

- Fixed: a program updating the terminal title at output speed (e.g. a TUI ticking token counts into OSC 0/2) no longer pegs a CPU core on SwiftUI layout while it streams. Title changes now coalesce to a few updates per second — the first change still shows instantly, and the latest one always lands. (#51)

## v0.50.1 — 2026-08-07

- Fixed: closing a tab or window now reliably terminates its foreground agent processes, including Pi sessions that previously could survive the terminal and keep issuing requests in the background. App quit waits for terminal teardown without blocking the main thread. (#50)

## v0.50.0 — 2026-08-07

- Workspace switching is now instant: every workspace stays alive inside the window and switching simply reveals it — no flicker, no terminal re-mounting, and keyboard focus lands back on the pane you left.
- An open ⌘L composer or ⌘F search bar keeps its draft and keyboard focus across workspace switches.
- Hidden workspaces pause their terminal rendering, and restored background tabs start their shells only when first shown.
- Fixed: the ⌘F search bar was clipped at both edges in narrow split panes — it now adapts to the pane width.
- Fixed: the status-bar zoom and compose buttons could briefly tear (background moving before the icon) when toggling pane zoom.

## v0.49.0 — 2026-08-06

- Refined the UI with better alignment, consistent button and hover states, and polished sidebar, file-tree, Session Info, and status-bar styling across light and dark themes.

## v0.48.4 — 2026-08-06

- Faster: the sidebar file tree now performs every directory listing off the main thread and cancels queued work when hidden; Session Info refreshes only its process section; status-bar layout measurements and bundled-resource lookup are cached; and tabs in the same repository share Git status queries.
- Fixed: terminal panes now target a 200pt minimum width across window resizing, repeated splits, restored layouts, and divider dragging. The window expands only up to the current screen, nested pane trees reserve the correct space, and physically constrained layouts compress panes proportionally instead of pushing the rightmost pane off-screen.

## v0.48.3 — 2026-08-06

- Fixed: running Claude and Pi tool calls no longer drive a per-second SwiftUI layout loop that could peg a CPU core. The status-bar pill and history popover now show a stable running state, then switch to the final duration when the tool finishes; VoiceOver also avoids repeating the running status. (#49)

## v0.48.2 — 2026-08-06

- Improved: the Session Info "Last command" card reads tighter — short commands share one line with their duration and exit code, the exit code itself is tinted green or red, and the redundant pass/fail word and status dot are gone.

## v0.48.1 — 2026-08-05

- New: the Session Info panel is now hands-on — hover a field for a one-click copy of its full value, click a port chip to open it in the browser, and right-click a process to copy its PID or end it (with an in-menu confirm that double-checks the process is still the one you meant). Processes show live CPU and memory with busy rows highlighted, and ports sit on their own line under the process name.
- New: a failed command in a local session gets an "Ask AI" button — one click hands the command, exit code, and directory to an AI agent in a new tab. The button remembers the agent you last picked; its dropdown lists your enabled agents in Settings order.
- Improved: collapsed Session Info sections survive a relaunch, the process list no longer pops in after the page opens or shows another tab's processes during a switch, and SSH sessions say outright that remote processes aren't visible.

## v0.48.0 — 2026-08-05

- New: Session Info panel — a third page in the right sidebar inspecting the active tab: workspace, directory, remote host, git branch/repo/diff, Python venv, Node version, proxy, a live process tree showing what's running and which ports it listens on, the last completed command with its exit code and duration (zsh/fish), and the terminal title. Sections collapse, and everything updates live as you work. Command lines are kept in memory only and never written to disk.
- Fixed: on dark themes, the tab restored at app launch silently lost its shell integration — no failed-command red dot, no title or directory tracking, no agent detection — until it was closed and reopened. Restored tabs now spawn with their integration intact.

## v0.47.2 — 2026-08-04

- Fixed split-pane Composer focus: clicking or focusing a Composer now activates its pane immediately, while each tab keeps its own draft and sends to the correct session.
- Fixed terminal shortcuts while Settings, About, Quick Open, notifications, or a sheet is in front, so commands no longer mutate a terminal window hidden behind auxiliary UI; Reopen Closed Tab is disabled when there is nothing to reopen.
- Kept Quick Open and notification panels on-screen near display edges, anchored Settings file and folder pickers to the Settings window, and prevented hover cursors from getting stuck when UI disappears under the pointer.

## v0.47.1 — 2026-08-03

- Refined the main-window layout so the workspace header, pane tab bar, and Agent panel header share one aligned 40pt content baseline.
- Matched workspace and Agent panel row density with 11pt vertical padding, and clarified worktree hierarchy with indented child rows and an always-discoverable disclosure control.
- Made toolbar, Open In, and popover hover states theme-aware for consistent contrast across light and dark appearances.

## v0.47.0 — 2026-07-31

- New: native Simplified Chinese localization across kooky's settings, menus, sheets, popovers, notifications, status bar, command palette, and other app chrome; English remains the development language.
- New: Settings → General gains an app-language picker for Follow System, English, and 简体中文. It writes macOS's native per-app language preference and applies after a restart, preserving terminal sessions until the user chooses to restart.
- Fixed: Follow System now uses Foundation's localization matching, so unsupported variants such as Traditional Chinese fall back exactly as the app bundle does; the selected-language preview, restart copy, relative-time labels, and VoiceOver tool-count labels all use the correct target language.
- Fixed: runtime names such as git branches, installed apps, Node versions, and custom agents stay verbatim instead of being mistaken for localization keys.

## v0.46.0 — 2026-07-29

- New: paste protection. Pasting text that could run commands the moment it lands shows a confirmation with a content preview first (`clipboard-paste-protection`, on by default). ⌘W / Esc cancel; file, image, and SSH-upload pastes are unaffected.
- New: OSC 52 clipboard support, guarded — remote programs (tmux, nvim over SSH) can read your clipboard after you approve it, and `clipboard-write = ask` asks before a program replaces your clipboard.
- New: secure keyboard input at password prompts — typing a sudo/ssh password blocks other processes from monitoring keystrokes (`macos-auto-secure-input`, on by default).
- New: the terminal bell works. `\a` requests Dock attention by default; `bell-features` configures a system beep or a custom sound (`bell-audio-path`, `bell-audio-volume`).
- New: desktop notifications from terminal programs (OSC 9/777) — a system banner when the tab isn't visible, and every notification lands in kooky's notification inbox either way.
- New: `mouse-hide-while-typing` — the pointer disappears while you type, reappears on movement.
- New: middle-click pastes, through the same protected paste path as ⌘V.
- New: `focus-follows-mouse` — with splits open, hovering any part of a pane moves keyboard focus there without a click. Hovering never steals the caret from the composer or search field.
- New: terminal programs get the right light/dark answer (CSI ?996n queries, mode 2031 reports) — nvim/delta-style auto theming follows your kooky theme, and `theme = light:X,dark:Y` conditional themes in an inherited ghostty config resolve correctly.
- New: window translucency without Liquid Glass — `background-opacity` takes effect with liquid-glass or a numeric `background-blur` (the traditional frosted look, any macOS), and Settings → appearance gains a background-opacity slider.
- New: `confirm-close-surface` — opt in and closing a tab with a running process asks first. Off by default: agent tabs are long-running by nature.
- New: link previews — ⌘-hover a URL (or an OSC 8 hyperlink) and a badge shows the full target, revealing where "click me" text really points.
- Fixed: switching macOS input sources refreshes the terminal's keyboard mapping immediately, so Option-as-Alt stays correct after a layout change.

## v0.45.10 — 2026-07-29

- New: terminal programs get the right light/dark answer. kooky reports its active theme's appearance to the terminal (CSI ?996n queries, mode 2031 reports), so nvim/delta-style auto theming follows your kooky theme — and `theme = light:X,dark:Y` conditional themes in an inherited ghostty config resolve correctly.
- New: window translucency without Liquid Glass. `background-opacity` takes effect when paired with a frosting layer — liquid-glass or a numeric `background-blur` (the traditional frosted look, works on any macOS). Bare opacity with no frosting stays opaque by design. Settings → appearance gains a background-opacity slider that shows and can override an inherited value.
- New: `confirm-close-surface` — opt in and closing a tab with a running process (vim, a build, an agent) asks first, in kooky's own confirm sheet. Off by default: agent tabs are long-running by nature and shouldn't tax ⌘W.

## v0.45.9 — 2026-07-29

- New: the terminal bell works. `\a` requests Dock attention by default; `bell-features` configures a system beep or a custom sound file (`bell-audio-path`, `bell-audio-volume`).
- New: desktop notifications from terminal programs (OSC 9/777, `printf '\e]9;done\a'`) — a system banner when the tab isn't visible, and every notification lands in kooky's notification inbox either way. Kooky's master notification toggle is respected.
- New: `mouse-hide-while-typing` — the pointer disappears while you type, reappears on movement.
- New: middle-click pastes, through the same protected paste path as ⌘V.
- New: `focus-follows-mouse` — with splits open, hovering any part of a pane (terminal, tab bar, status bar) moves keyboard focus there without a click. Hovering never steals the caret while you're typing in the composer or search field.

## v0.45.8 — 2026-07-29

- New: paste protection. Pasting text that could run commands the moment it lands (multi-line content outside bracketed-paste framing) now shows a confirmation with a content preview first (`clipboard-paste-protection`, on by default). ⌘W / Esc cancel; file, image, and SSH-upload pastes are unaffected.
- New: OSC 52 clipboard support, guarded — remote programs (tmux, nvim over SSH) can read your clipboard after you approve it, and `clipboard-write = ask` asks before a program replaces your clipboard.
- New: secure keyboard input at password prompts — typing a sudo/ssh password now blocks other processes from monitoring keystrokes (`macos-auto-secure-input`, on by default).
- Fixed: switching macOS input sources now refreshes the terminal's keyboard mapping immediately, so Option-as-Alt stays correct after a layout change.

## v0.45.7 — 2026-07-29

- Fixed: `macos-option-as-alt` now works. Set it under `terminal` in settings.json (`true` / `false` / `"left"` / `"right"`) to send Option+letter to terminal programs as Alt/ESC sequences (zellij, tmux, emacs bindings); with `"left"`, the right Option keeps typing macOS special characters. When unset, kooky keeps the macOS-native behavior — Option types special characters — instead of inheriting ghostty's per-keyboard-layout guess. (#46)

## v0.45.6 — 2026-07-29

- Fixed: new tabs opening as a bare shell — no aliases, no PATH, no prompt theme — after kooky ran for a few days. macOS periodically deletes temp files it considers stale, taking kooky's zsh/bash shell-integration bridge with it, and kooky never rebuilt it until the app was restarted. The bridge is now recreated on the spot whenever a terminal spawns; if that ever fails, new shells load your own config directly instead of pointing at a dead path. (#45)

## v0.45.5 — 2026-07-28

- Fixed: clicking a split pane now focuses it. Clicking anywhere in a pane — terminal content, its tab bar, or its status bar — moves keyboard focus there. Previously focus only moved via ⌘[/⌘] or tab switches, and with Liquid Glass enabled, clicks on the original pane after a split were swallowed entirely by the glass layer. Clicks that land in the search bar or the prompt composer keep their caret where you clicked.

## v0.45.4 — 2026-07-28

Performance round 2 — paste, file tree, and launch-path waste.

- Fixed: pasting a large screenshot froze the terminal for up to a second while it transcoded. The conversion now runs off the main thread and the path pastes when ready — ⌘V, right-click Paste, and the composer all covered, with a fallback to the clipboard's text when the image can't be converted.
- Faster: expanding a huge directory (10k+ entries) in the sidebar file tree no longer stalls the UI — the row opens instantly and its contents appear the moment the listing lands (measured: a 10k-entry folder used to block for ~235ms).
- Faster: resuming Codex tabs no longer re-walks the entire session history on every retry, so launch cost stops growing with months of Codex usage; steady-state launches skip rewriting ~30 unchanged config files; and the menu-bar agent counter stops re-rendering on every terminal title change.

## v0.45.3 — 2026-07-28

Performance round — a deep audit plus adversarial review, no new features.

- Fixed: a native memory leak in the terminal engine — every settings change and each system light/dark switch permanently leaked engine configuration memory, so long-lived instances grew forever. Settings changes also no longer run a redundant second per-pane update pass.
- Faster: tabs open in the same repository now share one git watcher — a commit refreshes all of them with a single git call instead of a burst of dozens of subprocesses, and fish users no longer pay a doubled git refresh on every prompt.
- Fixed: creating or removing a worktree could freeze the UI for seconds on slow filesystems and stall on very large git output; both now run fully off the main thread with reliable output handling.

## v0.45.2 — 2026-07-28

- Fixed: select-to-copy now works for everyone. kooky inherits your Ghostty config, so a `copy-on-select = false` there silently disabled it — text highlighted on selection but never reached the clipboard. (#32)
- New: Settings → General → Clipboard gains a `copy-on-select` toggle for turning it off deliberately.

## v0.45.1 — 2026-07-27

- New: Session history now covers thirteen agents — Pi, Oh My Pi, Kimi Code, OpenCode, Grok Build, Cursor CLI, Copilot CLI, Kiro CLI, Gemini CLI, Droid, and Reasonix join Claude Code and Codex. Each store is read in its agent's own on-disk format, and conversations started outside kooky appear too. Amp stores threads server-side and can't join; Antigravity is pending format verification.
- Fixed: Copilot CLI conversation resume — the CLI ships resume-by-id as `--resume=<id>`, not the `--session-id` flag kooky passed, so resumed Copilot tabs silently started fresh. History clicks and relaunch resume both work now.
- Fixed: the History pane keeps its agent filter and search text when the panel is collapsed or its mode is cycled — they no longer reset to "all".
- Faster: history scans read all stores in parallel and each Codex rollout once — a full scan of ~200 real conversations dropped from roughly half a second to ~0.15s, always off the main thread.

## v0.45.0 — 2026-07-27

- New: **Session history** — flip the agent panel to its second page (the clock at the bottom) to browse every Claude Code and Codex conversation on your Mac, newest first, including ones started outside kooky. Search by title or project, filter by agent, and click a row to pick the conversation back up: a new tab opens in the conversation's own folder and resumes it with the agent's exact session ID.
- Polish: the agent panel's top-bar toggle now uses the right-sidebar icon, mirroring the left sidebar's button.

## v0.44.0 — 2026-07-27

- New: an optional Kooky item in the macOS menu bar mirrors the live agent list across every window. The count appears only while agents are present; open the menu to see each tab title and project path on two lines, then pick one to jump straight to it.
- Convenience: the same menu provides Open Kooky, Settings, Keep Awake (Off / Auto / Always), and Quit. Turn the item on or off under Settings → General → `show-in-menu-bar`.

## v0.43.1 — 2026-07-27

- New: 28 additional MIT-licensed open-source terminal palettes — including Ayu, Catppuccin, Everforest, GitHub, Gruvbox, Material, Night Owl, Nord, One Dark Pro, and Rosé Pine Moon — bring the built-in collection to more than 40 themes. Attribution is included in `NOTICE.md`.
- Polish: Light and Dark theme menus are sorted alphabetically and use the clearer **Built-in** / **Custom** section labels.
- Compatibility: built-in selections now use an explicit `kooky:` namespace. Existing unprefixed values prefer a matching file in `~/.config/ghostty/themes` before falling back to an old built-in id, so adding a same-named built-in theme cannot silently replace a user's colors after upgrading.

## v0.43.0 — 2026-07-26

- New: Appearance now keeps two independent terminal palettes — one for Light and one for Dark — while System / Light / Dark is a separate mode. System follows macOS live, switching both the terminal and the whole window without reopening Settings.
- New: **Ghostty Dark** preserves the former zero-config Ghostty colours as an explicit bundled dark theme. Theme files in `~/.config/ghostty/themes` remain available and are placed in the Light or Dark picker from their background colour.
- Compatibility: upgrading users who left the old **Default** selected keep inheriting their existing Ghostty configuration until they choose a theme in Appearance. An explicitly selected legacy theme migrates to the matching Light or Dark slot instead of being overwritten.
- Fixed: switching Light → System, or changing macOS appearance while System is selected, no longer leaves chrome and terminal colours out of sync or produces a mixed pale-grey theme.

## v0.42.0 — 2026-07-26

- New: Oh My Pi (`omp`) joins the built-in agents — a fork of Pi that adds LSP, a real debugger, and subagents. Fully wired: the sidebar dot tracks whether it's working or waiting on you, the status bar shows the tool it's running right now, and conversations resume after a kooky restart.
- New: Reasonix (`reasonix`) joins the built-in agents — a DeepSeek-native coding agent. Same full support: activity dot, tool-call pill, and conversation resume.
- New: the sidebar dot now shows when Oh My Pi is waiting for you to approve a tool. It previously stayed on "working" for the whole approval prompt, so nothing told you it needed an answer.

## v0.41.1 — 2026-07-26

- Fixed: the Keep Awake status light no longer animates non-stop. It now pulses twice when you change the setting and then stays lit. Anything that keeps changing on screen — however few pixels it covers — holds the whole display at its full refresh rate, which showed up as high WindowServer CPU and battery drain on an otherwise idle terminal. (#39)

## v0.41.0 — 2026-07-26

- New: colour-tag a workspace to tell it apart at a glance. Right-click any workspace in the sidebar and pick one of seven colours, or **Custom Tag…** for your own colour and a name; the tag shows as a stripe down the left edge of the row in both sidebar widths. Click the colour it already has to clear it. (#43)
- New: tagged workspaces carry their colour into the agent panel too, so every agent belonging to one project reads as a group in a list that's otherwise sorted by who needs you first. Turn it off under Settings → Appearance → `show-agent-panel-tag`.
- Changed: a named tag appears as `#name` when you hover the workspace, alongside the title and location.

## v0.40.1 — 2026-07-25

- New: hovering a workspace in the sidebar now shows its title above its location, so several workspaces running the same agent — which look identical when the sidebar is narrowed to icons — can be told apart without opening them. Workspaces running more than one agent list which ones, and worktrees show their branch alongside the folder they live in. (#43)
- New: the agent panel shows hover text when expanded, not just when collapsed, and each row now leads with what the agent is working on instead of repeating the agent's name. Rows for an agent working over SSH name the remote host rather than the local folder the connection started from.
- Changed: tooltips throughout kooky appear after half a second instead of the system's much longer delay.

## v0.40.0 — 2026-07-25

- New: custom agents can use your own logo. Settings → Agents → expand a custom agent → **icon** → choose a PNG, JPEG, or SVG (64×64 or larger recommended). The icon shows up on tabs, the sidebar, the agent panel, Quick Open, and notifications. Clear it to fall back to the "based on" agent's mark. (#40)
- Fixed: clicking near the edge of the `choose` button in Settings → Terminals did nothing; the whole button is now clickable.

## v0.39.1 — 2026-07-24

- Fixed: ⌘W pressed while Settings, About, or another auxiliary window is in front now closes that window itself — panels and dialogs dismiss — instead of closing a terminal tab hidden behind it. ⌘⇧W no longer closes a hidden workspace either. (#38)

## v0.39.0 — 2026-07-23

- New: ⌘-click a file path printed in the terminal to open the underlying local file, including common `path:line[:column]` and `path#Lline[Ccolumn]` spellings. File links can use a preferred editor and web links a preferred browser under Settings → General → Open With; both fall back to the macOS default.
- Safety: file links are suppressed inside SSH / mosh sessions so a remote path can never accidentally open a same-named local file, while ordinary web links remain openable.
- Polish: Settings now uses clearer 18 pt subsection headings. The search-pill toggle moved to Appearance → Window Chrome, with the old `general.showSearchPill` setting migrated automatically.

## v0.38.0 — 2026-07-23

- New: automatic conversation resume now works across all 13 built-in AI agents. Codex, Gemini CLI, OpenCode, Amp, Cursor CLI, Copilot CLI, Grok Build, Antigravity CLI, Kimi Code, Kiro CLI, and Droid join Claude Code and Pi; each agent reopens with its own native session ID and resume command after restarting kooky.
- Fixed: OpenCode child-agent sessions can no longer replace the root conversation's resume ID, and restored Codex sessions reconnect their usage gauge to the original rollout.

## v0.37.6 — 2026-07-23

- Fixed: Pi conversations now resume reliably after reopening kooky — canonical session UUIDs are saved instead of timestamped transcript filenames, legacy IDs are migrated, and non-persistent Pi / Claude sessions are no longer recorded as resumable. (#37)

## v0.37.5 — 2026-07-23

- Fixed: the Keep Awake breathing light no longer drives full-window SwiftUI layout every frame; it now uses a compositor-backed Core Animation layer, preventing excessive idle CPU usage. (#35)

## v0.37.4 — 2026-07-23

- Fixed: Quick Open search pill overlap at narrow window widths, including compact and hidden sidebar states. (#36)

## v0.37.3 — 2026-07-21

- New: click the git diff pill (±) in the status bar to see which files changed — one row per file with its own +/− line counts, adding up to the totals on the pill. A "Show in File Tree" shortcut at the bottom jumps to the file tree, where changed files carry the same badges.
- Fixed: status bar pill menus (Node version, git branch, git repo, proxy) could open blank or show "No … found" even when the data existed — most visibly on macOS 26.5, where an affected menu could stay stuck that way permanently. Menus now display their content reliably every time they open.

## v0.37.2 — 2026-07-20

- Fixed: clicking the Node version, git branch, or git repo pill in the status bar could show a wrong empty menu ("No nvm versions found" / "No remote configured") even when versions, branches, or a remote existed. The menu now loads its list reliably every time it opens.

## v0.37.1 — 2026-07-19

- Fixed: programs running inside kooky that ask for macOS privacy-protected data — Calendars, Reminders, Contacts, Photos, Apple Events, local network, and more — now get the system permission prompt, and kooky appears under System Settings → Privacy & Security. Previously these requests were silently denied with no way to grant access. (#31)

## v0.37.0 — 2026-07-19

- New: git repo in the status bar — the pane status bar now shows the active tab's repository name. Click it to open the repo on GitHub (GitLab / Bitbucket and self-hosted instances are recognized too), copy the repo URL, or reveal the repo folder in Finder.
- The slot sits next to the git branch and can be reordered or hidden in Settings → Status Bar like every other slot.

## v0.36.0 — 2026-07-17

- New: keep-awake — kooky can stop your Mac from sleeping while work is running. A breathing status light sits at the top right; click it to cycle Off → Auto → Always (also in Settings → General).
- Auto keeps the Mac awake while an agent is working or an SSH session is connected — lid closed included, after a one-time admin authorization — and lets it sleep normally again the moment the work ends.
- Always keeps the Mac awake unconditionally until you switch it down, like a caffeinate you can see.
- Changes made outside kooky stay in sync: turning sleep-disable on in any terminal shows up as Always within seconds, turning it off externally switches the dial off.
- Fixed: an SSH session's remote-login state (status bar host, keep-awake) no longer drops after the first remote command finishes on hosts with their own shell integration.

## v0.35.0 — 2026-07-10

- New: recent project folders — kooky now remembers every folder you open a workspace on. Reopen one from File → Open Recent, or press ⌘P and type the project's name: folders you've closed show up as "recent" entries and reopen with a single Enter. (#28)
- The list keeps the 20 most recent folders with no setup: deleted folders hide automatically (and come back if the volume remounts), and worktree or SSH workspace directories are never recorded.

## v0.34.0 — 2026-07-10

- New: SSH workspaces — File → New SSH Workspace… (also in ⌘P) creates a workspace that lives on a remote machine: every new tab, split, and restored tab connects to the same host automatically.
- Agent tabs in an SSH workspace start their agent on the remote, with the remote's own shell setup loaded — so tools installed through nvm and friends are found.
- Pasting a local file or screenshot into an SSH workspace uploads it to the remote first and pastes the remote path, so an agent on the other side can actually open it. Uploads run in the background; a failed transfer beeps instead of pasting a dead local path.
- Connections to the same host are shared: extra tabs connect instantly, and password-authenticated workspaces can paste files too.
- SSH workspaces carry a network badge and their host in the sidebar; the new-tab menu labels entries "on SSH".

## v0.33.0 — 2026-07-10

- New: git changes show in the file tree — a modified file's row carries its `+X −Y` line counts (same numbers and colors as the status bar's diff, and they add up to its totals); a collapsed folder rolls up its subtree's changes.
- New: the sidebar is resizable — drag its right edge to widen it (the default width is the minimum), per-window width persists across restarts.
- Fixed: switching the sidebar from compact to hidden no longer flashes it at full width during the transition.
- Fixed: reading large git output (thousands of changed files or branches) could silently stall and drop the result — git output is now streamed while the command runs.

## v0.32.0 — 2026-07-08

- New: sidebar file tree — a toggle at the bottom of the sidebar switches between the workspace list and a file tree of the active workspace's folder. Expand directories, double-click to open a file, right-click for Open / Reveal in Finder / Copy Path / Insert Path into Terminal.
- Drag a file or folder from the tree into the terminal to insert its path — same as dragging from Finder.
- The tree follows the active tab's directory and refreshes live as files change on disk; symlinked project folders are supported.

## v0.31.6 — 2026-07-07

- Fixed: every modifier key press (Shift / Cmd / Option) triggered an internal AppKit exception — invisible in normal use, but undefined behavior that could corrupt a long-lived session, and the prime suspect for rare "app suddenly quits" crashes.
- New: crash black box — if kooky ever dies unexpectedly, its last words are saved to ~/Library/Logs/kooky/stderr.log so the cause can be diagnosed instead of lost.

## v0.31.5 — 2026-07-01

- Fixed: showing or hiding the sidebar or agent panel no longer flickers the terminal while it resizes. (#29)

## v0.31.4 — 2026-07-01

- Fixed: dragging a split divider to resize panes no longer flickers the prompt or clears scrollback on every frame — the resize fix now covers split dividers too, not just the window edge. (#29)

## v0.31.3 — 2026-07-01

- Fixed: resizing the window by dragging its edge no longer flickers the prompt or clears scrollback on every frame — the terminal now reflows once when you release the drag. (#29)

## v0.31.2 — 2026-06-30

- Performance: trims redundant per-prompt work — kooky skips re-detecting the project environment and re-saving state on shell prompts that don't change directory (git status and live change-tracking still refresh every prompt).

## v0.31.1 — 2026-06-30

- Fixed: scrolling Claude Code / Codex no longer stutters or tears on high-refresh (ProMotion / 120Hz) displays — rendering is now synced to the screen's refresh rate. (#29)

## v0.31.0 — 2026-06-29

- Status-bar icons refreshed: the Node version slot now shows a hexagon (Node's logo) and the git diff slot a ± symbol, for clearer glyphs at a glance.

## v0.30.0 — 2026-06-29

- New: Codex usage gauge — a Codex tab's status bar now shows how much of your 5-hour and weekly rate-limit windows are left (matching the Codex client), turning amber then red as you run low. Click it for the reset countdowns, your plan, and current context-window usage. Toggle it under Settings → Status Bar → Codex.

## v0.29.1 — 2026-06-29

- Settings reorganized: theme, font, cursor, and Liquid Glass moved into a new "Appearance" section, and the rest regrouped so each section does one thing.

## v0.29.0 — 2026-06-29

- New: "Open in" — a top-bar button opens the current tab's folder in your editor, terminal, or Finder. Click the icon to reopen in your last-used app, or the chevron to pick from any supported app installed on your Mac (VS Code, Cursor, Zed, iTerm, Ghostty, and more). Reorder or hide them under Settings → Open in.

## v0.28.2 — 2026-06-26

- New: Liquid Glass on macOS 26 — kooky's windows can take on the system's translucent glass material. Turn it on in Settings → General → liquid-glass (Regular or Clear). (#26)

## v0.28.1 — 2026-06-24

- New: six more built-in themes — Tokyo Night / Tokyo Day, Gruvbox Dark / Gruvbox Light, One Dark / One Light. The theme picker now groups choices by Dark and Light.

## v0.28.0 — 2026-06-24

- New: Droid (Factory.ai's coding CLI) is now a built-in agent — pick it from the `+` menu, and a manually-typed `droid` lights up the sidebar like the others.

## v0.27.0 — 2026-06-24

- New: fish shell support — fish users now get the same integration as zsh and bash (manually-typed agents light up the sidebar, cwd tracking, status-bar slots, one-click agent launch), and it keeps working alongside shell autocomplete tools like Fig / Amazon Q / kiro.
- Fixed: typing `gemini` by hand now lights its icon immediately, like every other agent.

## v0.26.8 — 2026-06-15

- Fixed: switching workspaces now keeps keyboard focus on the pane you left it on, instead of jumping to the last split pane (#24).

## v0.26.7 — 2026-06-15

- Fixed: the elapsed time on the Claude Code / Pi tool-call pill (and its popover) now shows hours and days for long spans — e.g. `2d 2:00:00` instead of a giant raw minute count like `3000:00`.

## v0.26.6 — 2026-06-15

- Fixed: an agent another tool launches in the background — e.g. `codex:review` running inside Claude Code in a kooky tab — no longer hangs. kooky's agent wrapper now steps aside for background, tool-driven calls instead of trying to report their status.

## v0.26.5 — 2026-06-09

- New: a "Remote Login" status-bar slot shows the `user@host` you're SSHed into. Toggle it in Settings → Status Bar (needs "remote agent detection" on under Settings → SSH).

## v0.26.4 — 2026-06-09

- New: hide the top-bar search box if you don't want it — Settings → General → "top bar search". ⌘P still opens search either way.

## v0.26.3 — 2026-06-09

- Polish: selected and hover states read more clearly now — stronger contrast on the active tab, workspace, buttons, and Settings rows, in both light and dark themes.

## v0.26.2 — 2026-06-09

- Polish: tidied up a handful of mismatched button-icon and input-field sizes across the sidebar, tab bar, and Settings so same-kind controls line up.

## v0.26.1 — 2026-06-09

- Pasting a file or image into the prompt composer now inserts its full path (same as ⌘V in the terminal), not just the filename.

## v0.26.0 — 2026-06-08

- **Prompt composer (⌘L)** — a chat-style box that rises from the bottom of the pane for writing long, multi-line prompts without a stray Return firing them off mid-thought. Return sends to the current agent (or shell), Shift+Return adds a newline, Esc cancels and keeps your draft. Open it with ⌘L or the compose button in the pane status bar.

## v0.25.0 — 2026-06-04

- **Agent panel** — a right-side sidebar (top-bar toggle, three collapse states like the left one) listing every agent across all your windows, sorted by who needs you first: waiting on you, then failed, running, idle. Click a row to jump straight to that tab; compact mode shrinks it to a rail of status-tinted icons.

## v0.24.1 — 2026-06-03

- **Notification center** — a bell in the top bar (⇧⌘I) collects agent alerts from every window: who's waiting on you, what failed, what finished. A red dot marks unread; click any entry to jump straight to that tab.
- Looking at a tab clears its alerts — whether you open it, jump in from the inbox, or just switch back to kooky — so a notification you've already seen doesn't keep the bell lit.

## v0.24.0 — 2026-06-03

- **Notifications** — get a macOS notification when an agent in a hidden tab starts waiting on you, or a command there fails. Turn each kind on or off in Settings → Notifications.
- Fixed: the red "command failed" dot now clears the moment you start your next command (type, paste, or recall from history), instead of lingering until that command finishes — which never happened for a long-running one like an agent.

## v0.23.0 — 2026-06-02

- **Kiro CLI** — AWS's `kiro-cli` agent joins the launcher. Pick it from the `+` menu or set it as your default agent; the sidebar activity dot tracks when it's running.

## v0.22.6 — 2026-06-02

- Right-click the Dock icon to open a new window, or jump straight to any workspace or tab across all your open windows.
- Quick Open (⌘P) now pops a minimized window back open when you jump to a tab inside it, instead of leaving it tucked in the Dock.

## v0.22.5 — 2026-06-02

- Rename a tab with ⌘R and a workspace with ⌘⇧R — the rename field opens right where you're working, instead of only through the right-click menu (which now shows the shortcuts too).

## v0.22.4 — 2026-06-02

- Fixed terminal text overflowing the pane after switching workspaces and back, when kooky is on a non-Retina external monitor — a follow-up to the display-scale fix in v0.19.2. (Relates to #8.)

## v0.22.3 — 2026-06-01

- Fixed agent activity not updating when you launch an agent by typing its command (`claude` / `codex` / …) directly in the terminal — macOS had been silently killing the small helper kooky uses to detect it. Claude's hooks and the tool-call pill are restored too.

## v0.22.2 — 2026-06-01

- Split a pane straight from its tab bar — two buttons on the right (split right / split down) do the same thing as ⌘D / ⌘⇧D, so splitting is right there instead of behind a shortcut.

## v0.22.1 — 2026-06-01

- Pi sessions now show the tool Pi is running right now in the pane status bar (`bash` / `read` / `edit` / etc.) with elapsed time — click the pill for the full session history, the same readout Claude Code already had.
- Settings → Status Bar lets you show or hide the tool-call pill per agent, so Claude Code and Pi toggle independently.

## v0.22.0 — 2026-06-01

- **Pi** — Earendil's `pi` coding agent ([pi.dev](https://pi.dev)) joins the launcher. Pick it from the `+` menu or set it as your default agent; the sidebar dot tracks when it's working and when it's waiting on you, and pi conversations resume across kooky restarts.

## v0.21.0 — 2026-06-01

- Remote agent detection over SSH (opt-in) — `ssh` into a machine from kooky and run an agent there (Claude, Codex, …), and the sidebar now shows that agent's icon and activity instead of treating the tab as a plain terminal. Turn it on in Settings → SSH. (Resolves #19.)

## v0.20.1 — 2026-05-30

- Agent icons now show on light themes — the monochrome marks (OpenCode, Cursor, Copilot, Grok, Kimi) were invisible on light color schemes and now adapt to the theme so they're visible everywhere.

## v0.20.0 — 2026-05-30

- **Kimi Code** — Moonshot AI's `kimi` CLI joins the agent launcher. Pick it from the `+` menu or set it as your default agent; the sidebar activity dot tracks when it's running.

## v0.19.3 — 2026-05-30

- **Custom Ghostty themes** — themes in your Ghostty themes folder now appear in Settings and recolor the terminal and whole window when selected. (Resolves #17.)

## v0.19.2 — 2026-05-29

- Fixed the layout breaking when you drag the window between displays with different scale factors (e.g. a Retina laptop screen and a 1x external monitor) — the terminal now re-flows to the new display's resolution instead of leaving a blank gutter on the right or letting input overflow the viewport. (Resolves #8.)

## v0.19.1 — 2026-05-29

- Fixed the terminal getting stuck mid-screen after a resize, fullscreen toggle, or the status bar appearing — when an agent like Claude Code is streaming output, the view now stays pinned to the latest output and the input box instead of stranding them below the fold. Scroll up to read history and it stays where you left it. (Resolves #7.)

## v0.19.0 — 2026-05-28

- Watch Claude Code work in real time — kooky now shows a pill in the bottom status bar with the tool Claude is running (Bash / Edit / Read / etc.), how long it's been running, and whether it succeeded or failed. Click the pill to see the full session history.
- Failed tool calls turn red immediately, not after a 60-second wait.
- Settings → Status Bar gets a Claude Code section with a toggle for the activity pill.

## v0.18.3 — 2026-05-28

- Worktree close is safe by default — closing a worktree now only removes it from the sidebar; the directory and branch stay on disk. Tick "also delete worktree directory and branch" in the confirm sheet for the v0.18.x destructive behaviour.
- Adopt existing worktrees — Create Worktree → "adopt" mode lists every `git worktree list` entry not already in the sidebar. Pick the ones you want kooky to manage.
- Kooky no longer auto-imports CLI-created worktrees at launch. Only worktrees you explicitly created or adopted show up in the sidebar.

## v0.18.2 — 2026-05-27

- Paste a file or image — copy a file in Finder (Cmd+C) and Cmd+V into kooky now pastes the full file path instead of just the filename, so Claude / Codex / Cursor can read it as an argument.
- Paste a screenshot — take a screenshot to the clipboard (Cmd+Ctrl+Shift+4), Cmd+V into kooky, and the image gets saved to `~/Library/Caches/kooky/pastes/` with its path pasted into the terminal. Drop a screenshot straight into a Claude prompt with no save-to-disk detour. (Resolves #15.)

## v0.18.1 — 2026-05-27

- Worktree sidebar polish — worktree rows now show a branch badge in their subtitle, source rows reveal a hover-only chevron for collapsing the worktree group, and the disclosure no longer steals a leading column from the (already narrow) sidebar.
- Right-click a worktree → "Go to Source Workspace" jumps back to the source repo. Right-click a source → "Refresh Worktrees" picks up worktrees you created in another terminal without restarting kooky.
- Closing a worktree now also cleans up its branch — `git branch -d` runs after `git worktree remove`. Merged branches go away (next worktree of the same name builds cleanly); unmerged branches stay (git itself refuses, no data loss). Reads the worktree's real current branch from git at delete time, so `git switch`ing inside the worktree no longer leaves the wrong branch behind.
- "Create Worktree…" sheet opens noticeably faster (git enumeration runs in parallel), and the existing-branch picker hides itself when every local branch is already checked out somewhere.
- Worktrees you created from the command line now spawn with your default agent (the one you picked in Settings → Agents) instead of a plain Terminal.

## v0.18.0 — 2026-05-26

- **Git worktrees** — right-click a git workspace → "Create Worktree…" to spin one up on a new branch (or check out an existing one). Each worktree gets its own sidebar entry nested under its source repo, its own tabs, and its own agent — work on a feature branch with Claude without touching what's running on main. Closing a worktree deletes the directory; closing a source repo removes its whole worktree group in one confirm. Worktrees you create from the command line show up automatically next launch.

## v0.17.0 — 2026-05-26

- **Theme picker** — choose a theme in Settings. Theme changes apply immediately across the terminal and the whole window.

## v0.16.3 — 2026-05-25

- **Pane zoom (⌘⇧E)** — expand the active pane to fill the workspace; the other panes slide off-screen but their processes keep running. Toggle from ⌘⇧E, the zoom button in each pane's bottom status bar, the View menu, or right-click → "Zoom Pane".

## v0.16.2 — 2026-05-25

- **Settings → Status Bar** — drag to reorder the pane bottom status bar's slots (Python venv / Node version / Proxy / Git branch / Git diff), toggle individual ones off, or hide the whole row. Reset to defaults if you change your mind.

## v0.16.1 — 2026-05-25

- Fixed the Quick Open search pill overlapping the sidebar toggle when the window was dragged narrow. The pill now stays in the drag-handle area and hides automatically when there isn't room for it — ⌘P and the File menu still open the palette.

## v0.16.0 — 2026-05-25

- **Quick Open (⌘P)** — fuzzy-search across every window's workspaces and tabs, plus every visible agent and Terminal preset. Type to filter, ↑↓ to navigate, Enter to jump; clicking a workspace or tab focuses its owning window, picking an agent or preset spawns a new tab with it. Triggers from ⌘P or the search pill in the top chrome.

## v0.15.0 — 2026-05-25

- **Terminal presets** — define "Terminal at <path>" entries that show up in the `+` menu, each opening a new tab at a fixed folder regardless of the active workspace. Configure under Settings → Terminals: name + path (with `~/foo` shorthand or a folder picker), drag to reorder, toggle visibility, delete. Handy when you keep jumping to the same project folders.
- Settings sidebar reorganized — first category renamed `General` (was `Terminal`) to make room for the new `Terminals` category in between. The `default-new-tab` picker moved to `General` since it now controls both presets and agents.

## v0.14.4 — 2026-05-24

- File → Open Folder… (⌘O) opens any folder as a new workspace.

## v0.14.3 — 2026-05-23

- Drag a folder from Finder onto the sidebar to open it as a new workspace.

## v0.14.2 — 2026-05-23

- Right-click any tab → "Move to New Window" sends it to its own new window — the terminal, scrollback, and any running process all come along.

## v0.14.1 — 2026-05-22

- Drag a tab from one window's tab bar onto another window's to move it across — the terminal, its scrollback, and any running process all come with it.

## v0.14.0 — 2026-05-22

- Multiple windows — press ⌘⇧N to open a new window. Each window keeps its own workspaces, tabs, and sidebar, and every open window is restored when you relaunch kooky.

## v0.13.0 — 2026-05-22

- Custom agents based on Claude Code can now carry their own environment variables — set `ANTHROPIC_BASE_URL` / `ANTHROPIC_AUTH_TOKEN` in a custom agent's new `env` field (Settings → Agents) to point it at a Claude-compatible mirror or proxy.

## v0.12.4 — 2026-05-21

- Fixed: arrow keys in `vim` (and other full-screen programs) now work over SSH to older remote machines.

## v0.12.3 — 2026-05-21

- The tab and sidebar name now follow the terminal title — `ssh` into a remote host and the tab shows its `user@host` instead of the local folder, then reverts when you exit.

## v0.12.2 — 2026-05-20

- Antigravity CLI joins the agent menu — Google's Go-based successor to Gemini CLI.
- Fixed: picking Antigravity from the `+` menu when only the IDE is installed now surfaces a clear CLI install hint instead of accidentally opening the IDE app.

## v0.12.1 — 2026-05-19

- Check for Updates in the Kooky menu — see what's new and download the latest DMG in one click.

## v0.12.0 — 2026-05-19

- Grok Build (xAI) joins the agent menu.

## v0.11.6 — 2026-05-18

- Fixed: shell history and Tab completion now survive kooky restarts.
- Fixed: environment variables in `~/.zshenv`, `~/.zprofile`, and `~/.bash_profile` now load in kooky terminals.

## v0.11.5 — 2026-05-18

- Fixed: long Chinese / Japanese / Korean inputs no longer leave a phantom space mid-line.
- Fixed: when a long input wraps to a second line, the first line no longer disappears.

## v0.11.4 — 2026-05-18

- Fixed: Chinese / Japanese / Korean IME candidate window now shows right under the cursor instead of flying off-screen.

## v0.11.3 — 2026-05-16

- Drag a file or folder from Finder onto any kooky terminal pane → its path drops in at the cursor. Multi-file drag = space-separated paths.

## v0.11.2 — 2026-05-16

- Click anywhere on your zsh prompt to jump the cursor there.

## v0.11.1 — 2026-05-15

- Right-click menu redesigned to match kooky's brutalist style.
- Fixed: right-clicking selections that start with `-` no longer crashes the agent.
- Fixed: paste in the right-click menu now matches ⌘V behavior in zsh / vim.
- Fixed: right-clicking inside an inactive split now activates that pane first.

## v0.11.0 — 2026-05-15

- Right-click selection → "Ask <agent>". Select any text in a terminal, right-click, pick an agent → a new tab spawns with the selection as the first prompt.

## v0.10.8 — 2026-05-15

- Claude conversations resume across kooky restarts. Quit mid-conversation → next launch picks up where you left off.
- Settings → Agents → `resume-conversation-when-reopen` toggle.

## v0.10.7 — 2026-05-15

- GitHub Copilot tabs now show the mid-run "attention" dot.

## v0.10.6 — 2026-05-15

- Custom agents can inherit from a builtin — pick **Claude Code** as the base and your custom (e.g. "Claude Opus") inherits the icon, brand tint, and lifecycle tracking.
- Fixed: custom-based-on-Claude tabs now revert to Terminal when the agent exits.

## v0.10.5 — 2026-05-15

- Define your own agent. Settings → Agents → `+ add custom agent` wires any CLI as a first-class kooky agent.

## v0.10.4 — 2026-05-15

- GitHub Copilot CLI joins the agent menu.

## v0.10.3 — 2026-05-15

- Default agent for `+` and `⌘T`. Pick any agent in Settings → Agents → default to skip the popover.

## v0.10.2 — 2026-05-14

- Per-agent launch options. Each agent row in Settings has a chevron to add options like `--model opus`.

## v0.10.1 — 2026-05-14

- Customise the `+` menu — hide agents you don't use, reorder the rest.
- Settings UI redesigned with a brutalist-minimal aesthetic.

## v0.10.0 — 2026-05-14

- Cursor CLI joins the agent menu.

## v0.9.12 — 2026-05-14

- Cleaner "agent not installed" message.
- Fixed: tab icon reverts to Terminal when the agent's CLI is missing.

## v0.9.11 — 2026-05-14

- Mac-style text editing shortcuts in the shell:
  - `Cmd+←` / `Cmd+→` — beginning / end of line
  - `Option+←` / `Option+→` (or `Ctrl+←` / `Ctrl+→`) — jump by word
  - `Cmd+Backspace` — delete to start of line
  - `Option+Backspace` — delete previous word

## v0.9.10 — 2026-05-14

- Friendlier "agent not installed" message.
- Fixed: `curl | bash` installers now write to your real `~/.zshrc`.

## v0.9.9 — 2026-05-13

- Non-focused panes fully dim, including terminal content.

## v0.9.8 — 2026-05-13

- Spot the focused pane at a glance — non-focused panes dim their chrome.

## v0.9.7 — 2026-05-12

- New Settings window (`⌘,`) backed by `~/.kooky/settings.json`. v1 surfaces Font Family / Font Size / Cursor Style.
- First-launch onboarding offers to import `~/.config/ghostty/config`.

## v0.9.6 — 2026-05-12

- Smoother sidebar-collapse animation.
- Per-row Unset button in the proxy popover.
- New app icon.

## v0.9.5 — 2026-05-11

- `Shift+Enter` inserts a newline. Plain Enter still submits.
- About panel polish.

## v0.9.4 — 2026-05-11

- Status bar git state auto-refreshes during agent sessions.
- Network proxy slot in the status bar.
- Tab icon promotes when you manually launch an agent.

## v0.9.3 — 2026-05-11

- Tab icon promotes when you manually launch an agent inside a Terminal tab.

## v0.9.2 — 2026-05-11

- `exit` / `logout` closes the tab automatically.
- Reveal in Finder — right-click any tab pill or workspace row.
- Reopen Closed Tab (`⌘⇧T`).
- `⌃⇥` / `⌃⇧⇥` for per-pane tab cycling.

## v0.9.1 — 2026-05-11

- Reveal in Finder for tabs and workspaces.
- Reopen Closed Tab (`⌘⇧T`) restores agent + cwd + custom title.
- `⌃⇥` / `⌃⇧⇥` per-pane tab cycling.

## v0.9.0 — 2026-05-10

- Pane status bar showing live working-tree state — Python venv, Node version, git branch, git diff.
- Click the Node version pill → switch between installed nvm versions. Click the git branch pill → switch branches.

## v0.8.0 — 2026-05-10

- Find in scrollback (`⌘F`) per-pane. `⌘G` / `⌘⇧G` for next / previous match.
- Gemini CLI activity dot.
- OpenCode activity dot.
- Amp activity dot.

## v0.7.6 — 2026-05-09

- App icon.
- macOS 14 minimum (was 15).

## v0.7.5 — 2026-05-09

- `.app` bundle. Drag `dist/Kooky.app` into `/Applications` and launch from Spotlight.

## v0.7.4 — 2026-05-09

- Workspace-level command-failure dot — red dot on the sidebar row when any tab has a non-zero last exit.

## v0.7.3 — 2026-05-09

- Per-tab last-command status — small red dot when the most recent command exited non-zero. Hover for `exit N · 12.4s`.
- `⌘↑` / `⌘↓` to jump between prompts.

## v0.7.2 — 2026-05-09

- Manual rename for tabs and workspaces. Right-click → *Rename…*. Persists.

## v0.7.1 — 2026-05-09

- URL `⌘+click` opens in your default browser.
- Mouse shape follows libghostty (pointing-hand on URLs, resize on TUI splits).
- Font size shortcuts: `⌘=` increase, `⌘-` decrease, `⌘0` reset.
- Clear Pane (`⌘K`).
- Sidebar mode persists across launches.

## v0.7.0 — 2026-05-09

- Three-state sidebar (`full` / `compact` / `hidden`), `⌘⌃S` cycles.
- Top chrome strip with dedicated drag handle, sidebar toggle, traffic-light clearance.
- View menu becomes the navigation hub — Tab `⌘1`-`⌘9`, Workspace `⌥⌘1`-`⌥⌘9`, splits, sidebar toggle. New Help menu.
- Custom About panel.

## v0.6.0 — 2026-05-09

- Drag-reorder workspaces and tabs with animated drop indicators.
- Cross-pane tab move via drag.
- View menu with `Tab 1`-`9` and `Workspace 1`-`9` switches.
- Double-click tab bar zooms the window.
- Right-click menus show keyboard shortcut hints.

## v0.5.0 — 2026-05-08

- Recursive splits — `⌘D` splits right, `⌘⇧D` splits down, `⌘[` / `⌘]` cycles focus, `⌘W` closes a tab and collapses an empty pane.
- Right-click context menus on tabs and sidebar rows.
- Click-to-focus across panes.

## v0.4.0 — 2026-05-08

- Codex integration — sidebar shows the Codex icon while it's running.
- Auto-promote agent on hook — plain Terminal tabs that report a Claude / Codex hook upgrade to the matching template.
- IME — Chinese / Japanese / Korean / Vietnamese compose properly.

## v0.3.0 — 2026-05-08

- Agent activity dot in the sidebar — blue when processing, amber when waiting on input, hidden when idle.
- Real Claude Code integration.

## v0.2.0 — 2026-05-08

- Keyboard shortcuts: `⌘T` new tab, `⌘N` new workspace, `⌘W` close tab, `⌘⇧W` close workspace, `⌘1`-`⌘9` switch tab.
- Persistence — workspaces, tabs, agent type, and cwd survive relaunch.
- Hidden title bar; tab bar sits at the window top edge.

## v0.1.0 — 2026-05-08

First public release. Native macOS terminal with vertical-tab workspaces and one-click AI agent sessions (Claude Code / Codex / Gemini CLI / OpenCode / Amp).
