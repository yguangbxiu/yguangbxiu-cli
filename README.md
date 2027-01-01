# YguangbxiuCli

[![License](https://img.shields.io/github/license/yguangbxiu/yguangbxiu-cli?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/yguangbxiu/yguangbxiu-cli?style=flat-square)](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-007AFF?style=flat-square)](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)
> *A minimal modern terminal for AI coding.*

🇬🇧 English  ·  🇨🇳 [中文](README_CN.md)  ·  🇯🇵 [日本語](README_JA.md)

[![YguangbxiuCli — interactive prototype preview](img/preview-hero-dark.png)](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)

*Latest interactive prototype preview — click the image to try the sidebar circuit motion, light/dark theme and approval flow right in your browser.*

A minimal modern terminal built for AI coding. A sidebar that lists every project and every task — searchable with ⌘F, numbered with ⌘1…⌘9 while ⌘ is held; horizontal / vertical split panes; one-click agent launch; each task's status read off its own mark, with unread results and pending work travelling along circuit-style wires; live workspace state with one-click Node and branch switching; in-app updates. Open-source, MIT-licensed. No accounts, no telemetry; app state stays local. GPU rendering via [libghostty](https://github.com/ghostty-org/ghostty).

> **Fork note.** YguangbxiuCli is a downstream fork of [kooky](https://github.com/iAmCorey/kooky) (MIT). The upstream copyright notice and every third-party notice are preserved in [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md); that attribution is a condition of the license, not a courtesy.

**[Download latest](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)**  ·  [Changelog](CHANGELOG.md)  ·  [Try the latest interactive prototype](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)

---

## The app icon

![YguangbxiuCli app icon](branding/icons/icon-128.png)

*The prompt, and the spark.*

On a deep-navy plate: an ivory `>` and short underscore for the terminal, an amber four-point spark for the flash of inspiration. **Terminal agent + inspiration creation**, in one mark. Vector source: [branding/AppIcon.svg](branding/AppIcon.svg).

## Interactive preview

Explore the interface before installing anything — the latest [sidebar circuit motion prototype](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html) is a self-contained HTML page that runs directly in your browser (GitHub READMEs don't execute JavaScript, so the link opens a live interactive page):

| Dark theme | Light theme |
| :---: | :---: |
| ![Dark theme preview](img/preview-hero-dark.png) | ![Light theme preview](img/preview-hero-light.png) |

**30-second tour** (in the interactive prototype):

1. Click **浅色主题** at the top right to switch between dark and light themes.
2. Click **模拟后台跑完** / **触发新待批准** to watch unread results and approval requests flow along the task wires; **下一个待处理** steps through what needs you.
3. Pick particle-flow and task-sweep styles under **粒子流动** / **任务扫描**, and switch between **完整动效** and **省电静态**.
4. Click the amber **待批准** pill's row to open its approval card on the right.

> Preview images are rendered from the latest interactive prototype to show the current visual language and interaction design; details in the released app may differ.

## Features

| At a glance | Where / how |
| --- | --- |
| Sidebar task tree: projects / conversations, status marks, circuit motion | `⌘F` search; hold `⌘` for `⌘1…⌘9` |
| Task switching across folders and windows: switcher / previous / next needing you | `⌥⌘P` / `⌥⌘` / `⌥⌘N` |
| Split panes, multiple windows, drag tabs across windows | `⌘D` / `⌘⇧D` split; `⌘⇧E` zoom active pane |
| 15 built-in AI agents + custom agents, resume across restarts | `+` menu to launch; History page to resume |
| Git worktrees, SSH workspaces, live workspace state | Right-click → Create Worktree…; File → New SSH Workspace… |
| Quick Open, saved commands, Files / Git panel, prompt composer | `⌘P` / `⌘⇧P` / `⌃⌘E` / `⌘⇧G` / `⌘⇧L` |
| Local-first, MIT-licensed, libghostty GPU rendering | No account, no telemetry, in-app updates |

**The sidebar: Projects and Conversations.** Two lists over the same tasks. 项目 (Projects) groups them under the folder they belong to — 已置顶 first, then 全部项目 — with worktrees nested under their source repo and finished ones folded into 已归档 on each folder; 会话 (Conversations) is one flat list across every project, for when you care about recent activity rather than where it lives. Every row wears one leading mark: the agent's glyph says who is running, and the ring around it says what it is doing. Four underline tabs under the header narrow the list to 全部 / 待处理 / 未读 / 运行. Folder rows stay in the order you drag them — running tasks never reshuffle folders; the sort button orders tasks inside each folder and the 会话 list. Text size is a setting (10–20, default 16) that scales the sidebar only, since the two columns are read at different distances. `⌘⌃S` collapses the sidebar; drag its right edge to widen it, and the width sticks per window.

**Folder ＋ wheel.** Click the `＋` on a folder row and an opaque dial pops up centred on that button: Terminal is fixed at 12 o'clock, then every launchable agent from the `+` menu clockwise (in the user's saved order, including agents not yet open in that folder). Neighbouring icons are joined by one faint arc; there are no sector shapes, ticks or track rings — hovering only pops and lights the icon and reveals its name and command in the hub. The ring holds at most five slots: up to four agents sit straight on it; with more, it becomes Terminal · More (second slot, top-right) · the first three agents, and the rest move into the More list on the right (scrollable, click a row to create, `Esc` / `←` returns to the wheel). `Esc` or a click outside cancels; keys `1–5` pick directly. "New task in project" in the context menu still creates a Terminal task directly.

**Gather and act on tasks in one go.** The checklist button in the sidebar header switches the list into selection mode: the filter tabs give way to 已选 count, 归档, 删除, 全选, 反选 and 取消. Every row swaps its chevron for a leading checkbox — the lane is reserved either way, so titles never shift — a click anywhere on a row toggles it, ⇧-click extends from the anchor, and dragging across rows draws a selection band. The set can span projects, folder heads show 全选 / 半选 with a ✓N badge, and archiving keeps the usual 已归档 records while deleting asks once for the whole batch and spells out how many are running.

**Search the sidebar (⌘F / ⌘⇧F).** With the keyboard in the sidebar — a row or the field was just clicked — `⌘F` searches the folder you are in: its tasks and their side tasks, with a 仅：<folder> chip whose 搜索全部 widens the net. Anywhere else `⌘F` keeps its old job, the terminal's own find bar, and the menu row retitles itself so it never promises the wrong one. `⌘⇧F` always searches every folder. Once a row has been clicked, plain typing starts the folder search with no shortcut at all: the key is swallowed and replayed into the field, so it can never leak into a shell, and clicking the terminal ends that mode. `↑↓` walks the results, `Enter` opens the row under the cursor (a folder-name-only hit falls back to the folder itself) and leaves search, `Esc` clears the needle, a second `Esc` leaves the field. Archived records stay out of the results, matching the tree.

**Hold ⌘ to see where a keystroke lands.** After a 170ms hold — a quick `⌘C` never flashes anything — every row shows its shortcut. The folder you are in numbers its visible tasks `⌘1…⌘9`; folders number themselves `⌥⌘1…⌥⌘9` in the list's own order, and that numbering is the menu's numbering too. Only rows actually drawn take a number, so a row folded behind 更多 N is neither numbered nor reachable, and a search narrows both sets to what is on screen. `⌘1…⌘9` therefore moves off tab switching: tabs stay on `⌃⇥` / `⌃⇧⇥` and in the View menu. Folder keys use ⌥⌘ rather than ⌘⇧ because `⌘⇧3/4/5` are macOS's screenshot shortcuts and never reach the app.

**Circuit motion, tuned to urgency.** Every task row is wired into its project card: unread results, approvals, questions, running agents and failures each send a distinct particle shape, rhythm and speed along the wire, paired with a task sweep and a glow around the folder edge. One shared beat schedule drives both the wires and the sweeps, so the list breathes together. Settings offers particle-flow, task-sweep and flow-speed (slow / standard / fast) pickers plus a battery-saver static mode in the sidebar header; with Reduce Motion on, every animation stops while status colours and glyphs stay readable. See every effect side by side in the [latest interactive prototype](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html).

![Sidebar task flow and sweep / particle effect gallery (interactive prototype)](img/preview-circuit-flow.png)

![Light theme with sidebar, split panes and files panel (interactive prototype)](img/preview-hero-light.png)

**Split panes, windows, and moving things around.** Each pane owns its own tab strip and active tab; split it right or down from the two buttons on its tab bar, or with ⌘D / ⌘⇧D. Rename a tab with ⌘R, a workspace with ⌘⇧R. `⌘⇧N` opens another window. Drag a tab to reorder it, move it across panes, drop it onto another workspace in the sidebar, or drop it into a different window — the live session moves whole, scrollback and running process intact. State persists across launches; every open window is restored, at the size and position you left it. Open any folder as a new workspace: drop it onto the sidebar from Finder, or use ⌘O to open an existing folder, create a new one, or clone a Git repository. Press `⌘⇧E` to zoom the active pane to fullscreen and back — the other panes slide off-screen but their processes keep running.

**Tell your workspaces apart.** Right-click a workspace and give it a colour — seven presets, or **Custom Tag…** for your own colour plus a name. It shows as a stripe down the left edge of the row, in both sidebar widths, and clicking the colour it already has clears it. Tags carry into the agent panel too, so every agent in one project reads as a group in a list otherwise sorted by who needs you first (switch that off under Settings → Appearance). Hovering a workspace shows its title, any `#tag`, which agents are running, and where it lives.

**One-click AI agent sessions.** Pick one from the `+` menu; the agent boots before your first prompt prints. All fifteen resume their conversation across YguangbxiuCli restarts using each CLI's exact session ID, so closing and reopening a tab picks up where you left off.

| Agent | Command | Waiting signal | Tool pill | Session history |
| --- | --- | :---: | :---: | :---: |
| Claude Code | `claude` | ✓ | ✓ | ✓ |
| Codex | `codex` | ✓ | ✗ | ✓ |
| Gemini CLI | `gemini` | ✓ | ✗ | ✓ |
| OpenCode | `opencode` | ✓ | ✗ | ✓ |
| Amp | `amp` | ✓ | ✗ | ✗ |
| Cursor CLI | `cursor-agent` | ✓ | ✗ | ✓ |
| Copilot CLI | `copilot` | ✓ | ✗ | ✓ |
| Grok Build | `grok` | ✗ | ✗ | ✓ |
| Antigravity CLI | `agy` | ✓ | ✗ | ✗ |
| Kimi Code | `kimi` | ✓ | ✗ | ✓ |
| Pi | `pi` | ✓ | ✓ | ✓ |
| Oh My Pi | `omp` | ✓ | ✓ | ✓ |
| Reasonix | `reasonix` | ✓ | ✓ | ✓ |
| Kiro CLI | `kiro-cli` | ✗ | ✗ | ✓ |
| Droid | `droid` | ✓ | ✗ | ✓ |

**Waiting signal** — the ring around the agent's glyph — switches to its waiting line style the moment the agent stops and needs an answer, including a pending tool approval; Grok Build and Kiro CLI expose no such signal, so their ring only reports running and finished. **Tool pill** shows the tool running right now in the pane status bar. **Session history** marks the agents whose past conversations can be browsed and resumed from the agent panel's history page — see below. Hide any agent you don't use under Settings → Agents.

**Bring your own agent.** Not on that list? Add it in Settings → Agents: a name and a command is enough to put it in the `+` menu and launch it like any other tab. Base it on a built-in agent and it also inherits that agent's launch binary, brand mark, and activity tracking — the sidebar mark is reported by the built-in's wrapper, so a standalone command runs fine but its ring never changes. Either way you can upload your own logo (PNG, JPEG, or SVG; 64×64 recommended), and it shows up on tabs, the sidebar, the agent panel, and Quick Open. Claude-based entries can carry their own environment variables, so a mirror or proxy endpoint becomes a real agent instead of a shell alias.

**Git worktrees.** Right-click any git workspace → "Create Worktree…" to spin one up on a new branch (or check out an existing one). Each worktree shows up nested under its source repo in the sidebar with its own tabs + agent — let Claude work on a feature branch without touching what's running on main. To bring in a worktree you created from the command line, use the same sheet's adopt mode; sidebar entries whose directory is gone get cleaned up at launch.

**SSH workspaces.** File → New SSH Workspace… (or ⌘P) creates a workspace that lives on a remote machine: every new tab, split, and restored tab reconnects to the same host on its own. Agent tabs start their agent on the remote — with the remote's own shell setup loaded, so tools installed through nvm and friends are found. Paste a local file or screenshot and YguangbxiuCli uploads it first, then pastes a path the remote agent can actually open. Connections to the same host are shared: extra tabs attach instantly, and password-authenticated hosts work throughout, pasting included.

**Keep-awake.** Your Mac won't fall asleep under a working agent. A breathing status light in the top bar cycles three notches: Off; Auto — awake while an agent works or an SSH session is live, lid closed included (one-time admin authorization), asleep again the moment the work ends; and Always — a caffeinate you can see, awake until you switch it down. Flip sleep-disable anywhere else (`sudo pmset`, another tool) and the dial follows within seconds, in both directions.

**Recent projects.** YguangbxiuCli remembers every folder you open a workspace on — no setup, no manual adding. Reopen one from File → Open Recent, or press ⌘P and type the project's name: closed projects show up as "recent" entries and reopen with a single Enter. Deleted folders hide automatically, and worktree / SSH directories never clutter the list.

**Switch tasks without touching the mouse.** `⌥⌘P` opens an MRU task switcher spanning every folder and window — the current task pinned first, the previous one preselected, re-pressing the shortcut or Tab walking the list, typing filtering by title or project. `⌥⌘` jumps straight back to the previous task, and repeated presses ping-pong between the last two. `⌥⌘N` walks the next task that needs you in priority order (waiting on you → unread → failed → running → idle), skipping quiet ones. Every app-level shortcut — these included — is rebindable under Settings → Keyboard Shortcuts.

**Right-click a selection → "Ask <agent>".** Select an error / log line / file path, right-click, pick any agent — a new tab spawns with the selection already submitted as the first prompt. Zero ⌘C / ⌘V to go from "what is this" to an actual answer.

**Quote terminal output into your next message (⌘⇧C).** Select an error, a log block, a path — a floating Quote / Copy bar rises, and each capture becomes a chip above the composer with its own note, its own delivery mode (inline, or a disposable `@…` file once the block passes 900 bytes) and a preview of the exact payload; send it together with your next prompt. Drag-selecting a second range still works, and a full-screen program that owns the mouse falls back to quoting the rows above the cursor.

**Quick Open (⌘P).** Fuzzy-search across every window's workspaces, tabs, agents, Terminal presets, and recent project folders from one floating panel. Type to filter, ↑↓ to navigate, Enter to jump or spawn. Triggers from ⌘P or the search pill in the top chrome.

**Saved commands.** Shelve the lines you retype — `git pull --rebase`, `pnpm dev`, a long `kubectl port-forward` — from a task's right-click menu, a tab's menu, the 上次 bar's ☆, a ⌘P query that matched nothing, or Settings → Saved Commands. They appear as a section at the top of ⌘P, as a five-row shortcut list in the task menu, and in the terminal's own right-click menu (the 「另存为」 row's counterpart for taking one back); `⌘⇧P` (or the sidebar footer's terminal glyph) opens the whole shelf grouped by scope. Picking one types it into the shell's input line and stops there — no Return, so you can read and edit it first. Write `{{branch}}` anywhere and a small form asks for the value (with suggestions and a live preview) before the assembled line is typed; `{{branch:main}}` pre-fills `main`, and the optional "remember these values" box keeps the last values per command. Save per folder or globally — commands saved in one git worktree also appear in the others — and use Export… / Import… in Settings to move the shelf between machines; storage is `commands.json` in Application Support.

**Replay a task's last command — even while the terminal is busy.** The task's right-click menu carries the command it last ran; replaying types it at the prompt and stops there, so you can edit before running. If the foreground is still running, the sheet offers **Stop and replay**: a stop signal goes out and the replay fires the moment the shell returns to the prompt — and if the foreground refuses to stop, the replay stays queued for the next prompt instead of landing inside the running program.

**Files panel.** A project's files open in the center column's Files / Git tab view: clicking a sidebar folder head folds / unfolds its tasks, while clicking the folder brick next to the chevron opens that folder's Files tab in the center (the brick lifts while its tree is showing; click again to return to the terminal, on the Git tab it switches back to Files, and `⌃⌘E` shares the switch) — the left sidebar stays the task list. The full view is three cards: a width-draggable tree card, the preview card and a dismissible outline column. The tree header carries fold-all / expand-all, **Locate in file tree** (`scope`), Show in Finder, Open in IDE and Copy Path; its search field fuzzy-matches file names and searches contents (first matching line + snippet) and ends in a **Docs** pill that prunes the tree to Markdown / HTML. Folders start collapsed; search hits and *Locate* expand their ancestors. A tree/flat toggle in the tree header (shared with the Git change tree) flattens the list to files sorted by name with their relative folder shown on the right; files ignored by `.gitignore` are hidden by default and the eye-slash button in the header reveals them. Double-click opens a file in its default app, right-click gives Reveal in Finder / Copy Path / Insert Path into Terminal, and dragging a file or folder into a terminal still inserts its escaped path. Changed files keep their `+X −Y` badge (collapsed folders roll up subtree totals); the root is the project's own folder (`worktreePath ?? rootDirectory`) and refreshes live. The preview renders images, Markdown (blocks + heading outline), HTML (local WKWebView + heading outline), JSON (pretty two-space colouring) and source / plain text: `Source | Pretty` switches modes, `⌘S` saves edits in place atomically, unsaved files show `*` in the preview header and tree row, and switching files asks Save / Discard / Cancel. Files over 512 KB, binaries and non-UTF-8 files stay read-only. A project row whose folder is a repo also wears a `⎇ branch` mark (an amber dot when uncommitted changes exist) — clicking it jumps straight to the Git panel.

**Git panel (⌘⇧G).** The top bar's `Files | Git n` segment swaps the file view for the project's Git workspace; the refresh button (`⌘R`) re-reads status / branches / diff. The branch row shows a `⎇ main → origin/main ✓` capsule beside a Pull / Push group (a `✓` marks in sync, icon-only under 344pt), and clicking the capsule expands a searchable branch list inline below it, confined to the card width and split into collapsible Local / Remote / Worktrees sections (Local open, the others folded; search expands all and filters across them). Rows switch on click, hover for merge, and right-click for rename / copy / delete / merge / rebase (remote rows: checkout / merge / delete), with new-branch and worktree entries at the foot; Esc steps back through search → list → pending confirmation → Files. The left card has **History | Changes** tabs and opens on History: commits list sha, title, author, relative time, ref labels and merge nodes in a lane graph, with an all-fields / author search, load-more paging, and a detail card showing the selected commit's file diffs plus copy SHA / create branch here / cherry-pick / revert. The Changes tab splits tracked and untracked changes, filters rows with a search box, and switches tree ⇄ flat like the Files tree. The change tree starts folded to directory `+/-` totals: click a row to preview its diff, tick checkboxes to choose what to commit, and the header toggles all folders (`⌘E`; the leading checkbox stays select-all). The commit area embedded at the card's foot commits only the selected paths (`⌘↵`) or commits and pushes (`⇧⌘↵`), and the diff card parses `git diff HEAD` (untracked files shown as additions) with old/new line numbers and add/delete tints. A clean tree shows a single empty-state card with pull / push / refresh actions. Guard-rails confirm in place where they are triggered: pull-then-push when behind, stash-and-switch / stash-and-create when dirty (new branches included), and merge / rebase abort themselves on conflicts — the working tree never sits mid-merge.

**Friction-free input.** Selecting text copies it to the clipboard the moment you release the mouse — no ⌘C needed, on every machine regardless of your Ghostty config (turn it off under Settings → General → Clipboard). Hold ⌘ and click a local file path such as `/path/file.swift:42` to open it in your preferred editor; web links can use a preferred browser (Settings → General → Open With). Hold ⌘ over any URL — or an OSC 8 hyperlink — and a badge reveals the full target before you click. Middle-click pastes. Click anywhere on the zsh prompt to move the shell cursor there (no modifier needed, same UX as ghostty.app). Drag a file or folder from Finder onto any pane to drop its escaped absolute path at the cursor. Prefer Option as Alt/Meta for zellij or Emacs bindings? Set `macos-option-as-alt` (`true` / `"left"` / `"right"`) in settings.json — unset keeps macOS-native special characters. With splits open, `focus-follows-mouse` moves keyboard focus to the pane under the pointer, and `mouse-hide-while-typing` hides the cursor while you type.

**Clipboard & input security.** Pasting text that could run commands the moment it lands — multi-line content outside bracketed-paste framing — shows a confirmation with a content preview first, so a booby-trapped `curl … | sh` copied from a webpage can't execute on ⌘V. Remote programs reading your clipboard over OSC 52 (tmux, nvim over SSH) need your approval first, and `clipboard-write = ask` guards writes the same way. While you type a sudo or ssh password, YguangbxiuCli holds macOS secure keyboard input so other processes can't monitor keystrokes.

**Prompt composer (⌘⇧L).** A chat-style box rises from the bottom of the pane for writing a long, multi-line prompt without a stray Return firing it off mid-thought. Return sends it to the current agent (or shell), Shift+Return adds a newline, Esc cancels and keeps your draft. Open it with ⌘⇧L or the compose button in the pane status bar.

**Per-task status, read off one mark.** The sidebar's leading mark answers both halves of the question. The agent's glyph says *who*; the ring around it says *what* — a rotating arc while it works, dashes while it waits for an approval, dots while it waits for an answer (a question needs typing, an approval needs a click, so they get different line styles), a solid line once it finished, one notch heavier when it failed, and a barely-there dashed ring before anything happened. Line style and motion carry the state alongside colour, so the row still reads with reduce-motion on or to a colour-blind eye. A task that owes you something also wears a short-dash flow around its border, and the folder badge keeps the count (a single unread result doesn't write a `1` — the border already says which row). Tabs and folder heads turn red when their last command exited non-zero; hover for `exit N · 12.4s`. For the agents marked above, the pane status bar also shows the tool the agent is running right now (Bash / Edit / Read / etc.) and how long — click the pill for the full session history; failed calls turn red immediately. Toggle the pill per agent in Settings → Status Bar.

**Works with zsh, bash, and fish.** Manually-typed agent detection, cwd tracking, the status-bar slots, and one-click agent launch behave the same across all three shells — and keep working even alongside shell autocomplete tools like Fig / Amazon Q / kiro.

**Notifications.** When an agent in a tab you're not looking at starts waiting on you, or a command there fails, YguangbxiuCli posts a macOS notification — turn each kind on or off in Settings → Notifications. Terminal programs can post their own too (OSC 9/777, `printf '\e]9;done\a'`): they banner when the tab isn't visible and land in the inbox either way. The terminal bell (`\a`) requests Dock attention by default; `bell-features` adds a system beep or a custom sound. A bell in the top bar (⇧⌘I) keeps a running inbox of those alerts across every window — who's waiting, what failed, what finished — with a red dot when something's unread. Click an entry to jump straight to that tab; switching to a tab clears its alerts on its own.

**Agent panel.** A right-side sidebar — toggle in the top bar, open or collapsed like the left one — lists every agent across all your windows at once, sorted by who needs you first: waiting on you, then failed, then running, then idle. Click any row to jump straight to that tab.

**Session history.** Flip the agent panel to its second page — the clock at the bottom — to browse past conversations from most of the built-in agents (see the table above), newest first, including ones started outside YguangbxiuCli. Search by title or project, filter by agent or narrow to the current workspace (local workspaces only — an SSH workspace's sessions live on the remote), and click a row to pick that conversation back up: a new tab opens in the conversation's own folder and resumes it with the agent's exact session ID. A custom **DSH TUI** agent (command naming `dsh-tui` or `dst`) is listed here too: the page reads DSH's official session store `~/.dsh/sessions` read-only (`DSH_HOME` / `DSH_TUI_SESSION_ROOT` overrides are honoured), conversations started in `dsh` elsewhere appear as well, and a click resumes the exact session with `dsh-tui --resume <id>` — if another dsh-tui already mounts it, the click reports that instead of opening a second writer on the same log. Hovering a DSH row reveals a document button that opens the **full conversation read-only inside the app**: user / assistant messages (rendered Markdown), collapsible reasoning, tool calls with their arguments and output (failures in red, oversized text marked as truncated), plus a "Continue in DSH" button in the footer. A project's unopened, unarchived DSH history conversations are also **mixed directly into that project's task list on the left**: clicking one resumes it into a real task with `--resume`, hovering offers read / archive, and archiving only writes the app's own Archived fold (DSH data is untouched and stays visible in DSH); restoring from Archived opens it as a DSH task again. These rows share the task card grammar (the same left status-ring socket, trailing time column, and brand icon + agent name on line two) and obey the sidebar's recent-days window too, so older ones fold behind "View earlier records". They also count toward the folder's visible-task cap (5 by default; live tasks take their slots first and the rest fold behind "More N tasks").

**Session Info.** The agent panel's third page — the ⓘ at the bottom — inspects the active tab: workspace, directory, remote host, git branch / repo / diff, Python venv, Node version, proxy, a live process tree with CPU, memory, and listening ports, the last completed command with its exit code and duration (zsh/fish), and the terminal title. It's hands-on, too: hover a field to copy its full value, click a port to open it in your browser, right-click a process to copy its PID or end it, and a failed command in a local session grows an **Ask AI** button that hands the command, exit code, and directory to your agent in a new tab. Sections collapse and stay collapsed across restarts, everything updates live as you work, and command lines are kept in memory only — never written to disk.

**Menu bar agent glance.** An optional YguangbxiuCli item in the macOS menu bar shows the unread result count only while results are waiting. Open it to mark all results read in one click, switch between the Unread and All tabs (top five rows each, the rest under More; both show tasks from the last 7 days by default) with project paths and jump straight to one, open YguangbxiuCli or Settings, change Keep Awake, or quit. Adjust the task window from the popover or Settings → General → `Task window`; toggle the item under Settings → General → `show-in-menu-bar`.

**Scheduled tasks.** A clock pill in the top bar tracks your rules: it shows the next run time, turning red or amber with a pending count when a run fails or is skipped, and opens an exceptions-first panel (retry, edit, ignore, plus recent and upcoming runs). Create rules from a folder's right-click menu or Settings → Scheduled Tasks — daily, weekly or once, in any time zone, targeting a new task in a folder or an existing task, with `{{date}}` / `{{time}}` and key tokens; fill-only is the default, while auto-submit needs explicit confirmation and is blocked for high-risk commands. Rules live in `scheduled-tasks.json`, fire on schedule via launchd (with an in-app timer as fallback), and every run is recorded in the Run History window.

**Open in your editor or terminal.** A split button in the top bar hands the current tab's directory to another app. Click the icon to reopen in your last-used app, or the chevron to pick from any supported app installed on your Mac: VS Code · Cursor · Windsurf · Zed · Sublime Text · Antigravity · Trae · Kiro · Xcode · IntelliJ IDEA · PyCharm · WebStorm · Terminal · iTerm · Ghostty · Warp · Finder. Reorder or hide them under Settings → Open in.

**Live workspace state.** Pane status bar shows the git repo + branch + diff (`N files +X −Y`), Python venv, Node version, active proxy (`https_proxy` / `http_proxy` / `all_proxy`), and — when you SSH into a remote — the `user@host` you're logged into (turn it on under Settings → General). Auto-refreshes when an agent's Bash tool or another terminal switches branches. Click the Node or branch pill to switch versions / branches without typing; click the repo pill to open it on GitHub (GitLab / Bitbucket too), copy its URL, or reveal it in Finder; click the proxy pill to see and copy the full `name=value`.

**SwiftUI-native, minimal chrome.** Onest + JetBrains Mono. Custom About panel, native menus with shortcut hints, full IME support.

**Paired Light + Dark themes.** Pick a terminal palette for Light and another for Dark, then choose System / Light / Dark independently. System follows macOS live and switches both the terminal and the whole window. More than 50 built-in palettes include an **Eye Care** group of 5 day themes (Paper Moon / Morning Mist / Celadon / Solarized Dawn / Rosé Dawn) and 5 night themes (Ember / Nord / Rosé Pine / Everforest / Kanagawa) — surfaces avoid pure white and pure black, body contrast stays in the middle range, and the terminal and the whole window share one palette. The rest include **Ghostty Dark**, Ayu, Catppuccin, Everforest, GitHub, Gruvbox, Material, Night Owl, Nord, Rosé Pine, and other open-source themes also available in Codex Desktop. Theme files in `~/.config/ghostty/themes` appear automatically in the matching Light or Dark picker. Built-in selections use a `ygbx:` namespace, so a same-named custom Ghostty theme remains yours after upgrading. Upgrades also preserve the old Default behavior: if you never chose a theme, YguangbxiuCli keeps inheriting your Ghostty config until you change Appearance. Programs that ask "is this terminal dark?" (nvim's background autodetect, delta) get the answer from your active YguangbxiuCli theme, and `theme = light:X,dark:Y` conditional themes in an inherited Ghostty config resolve correctly.

**Configurable.** Settings (`⌘,`) also covers font, cursor, background opacity (pairs with liquid-glass or a numeric `background-blur` for the traditional frosted look on any macOS), default new-tab behavior, Terminal presets, agents, Open in, and the pane status bar. Opt into `confirm-close-surface` and closing a tab with a running process asks first. Appearance changes update every open window immediately.

**Updates come to you.** The app asks GitHub once a day, and Check for Updates… in the app menu runs the same check on demand. When a newer release exists, Sparkle's standard window says what changed, downloads the DMG, verifies its EdDSA signature, replaces the app and relaunches — always after you confirm; nothing installs behind your back. The first Sparkle-enabled release has to be installed by hand from the DMG below; from then on upgrades are automatic, and because the signing certificate never changes, the privacy permissions you granted survive them.

**Deep links.** Other apps can reopen an agent conversation in ygbx: `ygbx-cli://resume?agent=<agent>&id=<conversation-id>[&cwd=<path>]` jumps to the tab when the conversation is already open, otherwise resumes it in a new tab at its own project directory (`agent` takes the same ids as the History panel: `claude-code`, `codex`, `copilot`, `cursor`, `opencode`, `kiro`, `gemini`, …). The optional `cwd` lets links reach conversations older than the session scan keeps. Conversation ids are strictly validated and links can't carry prompts or commands; a refused link explains why in a sheet. Percent-encode spaces in `cwd` as `%20` (`+` is not decoded).

**Local by default.** No accounts, no telemetry, no cloud sync. YguangbxiuCli keeps its own state on your device.

**libghostty-powered.** GPU-accelerated cell rendering, same engine as ghostty — synced to your display's refresh rate, so scrolling stays smooth and tear-free on 120Hz / ProMotion screens.

## CLI

`ygbx-cli` drives a running YguangbxiuCli from scripts and other local apps — open a tab and run a command, resume an agent conversation, list / focus / close tabs:

```sh
ygbx-cli open --cwd ~/Github/vibex -e "npx @deepseek-ai/dsh web"   # new tab: cd there, run the command
ygbx-cli open --cwd ~/Github/vibex --agent claude-code             # new tab running an agent template
ygbx-cli open --agent claude-code                                  # no --cwd: opens where the active workspace already is
ygbx-cli open --agent preset-1                                     # a Terminal preset brings its own directory
ygbx-cli open -e "npm run dev" --title "dev server" --no-focus     # named tab, opened in the background
ygbx-cli resume --agent codex --id <conversation-id>               # same semantics as ygbx-cli://resume
ygbx-cli list --json                                               # windows → workspaces → tabs, with ids
ygbx-cli focus --tab <session-uuid>                                # bring a tab to the front
ygbx-cli close --tab <session-uuid>                                # in-app confirmation rules apply
ygbx-cli rename --tab <session-uuid> --title <title>               # set a tab's title
ygbx-cli status                                                    # version + health; exit 1 when not running
```

Every command except `status` launches YguangbxiuCli first when it isn't running. Exit code 0 means the request was accepted; any failure prints one reason line on stderr. `--agent` takes the same template ids as Settings → Agents (built-ins, customs, and Terminal presets). `--cwd` is optional: without it the tab opens where the active workspace already is, and a Terminal preset uses its own pinned directory — pass `--cwd` to override either. `--title` outranks the tab's automatic title, exactly like renaming it by hand; `--no-focus` opens the tab without bringing YguangbxiuCli forward (even when the CLI launches YguangbxiuCli first) or switching what you're looking at — the tab is already running in the background; `focus` brings it forward whenever you want.

The binary ships inside the app at `YguangbxiuCli.app/Contents/MacOS/ygbx-cli`, and YguangbxiuCli refreshes a stable copy at `~/Library/Application Support/yguangbxiu-cli/bin/ygbx-cli` on every launch — point external tools at that one: the path survives app updates, and macOS Gatekeeper kills unnotarized helper binaries exec'd from inside `/Applications`, which the Application Support copy sidesteps. Want it on your PATH? Symlink it:

```sh
ln -s ~/Library/Application Support/yguangbxiu-cli/bin/ygbx-cli /usr/local/bin/ygbx-cli
```

Commands only flow through YguangbxiuCli's local, owner-only socket — `ygbx-cli://` URLs still can't carry commands.

## Install

Download the latest `.dmg` from [Releases](https://github.com/yguangbxiu/yguangbxiu-cli/releases). Open it and drag `YguangbxiuCli.app` to `Applications`.

**First launch is blocked by Gatekeeper** because every build is signed with the project's own fixed certificate rather than an Apple Developer ID. That signature is stable on purpose — it is what lets an installed copy accept its own updates, and what keeps the privacy permissions you grant from being asked for again on every release — but macOS has never heard of the certificate, so the first launch is still refused. You'll see *"YguangbxiuCli cannot be opened because Apple cannot check it for malicious software"* or *"is damaged and cannot be opened"*. Pick whichever bypass works for you:

<details>
<summary><b>Path A — System Settings <i>(recommended)</i></b></summary>

1. Double-click `YguangbxiuCli.app`. If shows the warning. Dismiss it.
2. **System Settings → Privacy & Security**, scroll to **Security**.
3. Click **Open Anyway** next to *"YguangbxiuCli was blocked to protect your Mac"*. Enter your password.
4. Double-click `YguangbxiuCli.app` again → click **Open**. Done.
</details>

<details>
<summary><b>Path B — Terminal (one-liner)</b></summary>

```sh
xattr -d com.apple.quarantine /Applications/YguangbxiuCli.app
```
</details>

<details>
<summary><b>Path C — when "Open Anyway" doesn't appear at all</b></summary>

Sequoia sometimes hides the Open Anyway button entirely for apps macOS cannot identify at all. Re-enable the legacy "Anywhere" option, then redo Path A:

```sh
sudo spctl --global-disable      # macOS 15+; older systems use --master-disable
# System Settings → Privacy & Security → "Allow applications from" → Anywhere
# Open YguangbxiuCli.app → it now launches
sudo spctl --global-enable       # turn Gatekeeper back on
```

This is **system-wide** while disabled. Re-enable as soon as YguangbxiuCli launches once (the per-app whitelist persists).
</details>

macOS only blocks the first launch. After that, Spotlight / Dock / Finder all work normally — and this is the last time you install by hand: later releases arrive through the app's own updater, keep the same certificate, and ask for nothing a second time.

## Build from source

Requires Xcode 26+ and macOS 14+ (Sonoma — `@Observable` is the floor).

```sh
./scripts/setup-libghostty.sh        # one-time: fetch the libghostty xcframework
./scripts/setup-sparkle.sh           # one-time: fetch Sparkle (update engine + release tools)
swift build
swift run                            # dev mode
swift test                           # 1800+ unit tests
./scripts/bench.sh                   # performance benchmarks (release build, results in bench-history.jsonl)

./scripts/build-app.sh               # writes dist/YguangbxiuCli.app
./scripts/build-dmg.sh --build       # writes dist/YguangbxiuCli-vX.Y.Z.dmg
```

Both setup scripts are idempotent, and `build-app.sh` runs them for you — but `Package.swift` declares the two frameworks as binary targets, so a bare `swift build` or `swift test` on a fresh clone needs them fetched first. `Vendor/` and `dist/` are gitignored.

## Release pipeline

`.github/workflows/package.yml` runs the same local packaging scripts on GitHub Actions:

- A push to `main` runs tests, builds the `.app`, and attaches `YguangbxiuCli-vX.Y.Z.dmg` plus its `.sha256` and `appcast.xml` to the workflow run as an artifact.
- Pushing a `vX.Y.Z` tag — or running the workflow manually with an existing tag — does the same build and publishes those two files **and `appcast.xml`** to [GitHub Releases](https://github.com/yguangbxiu/yguangbxiu-cli/releases). That feed is what installed copies read, so a release is not finished until the published appcast is downloaded back and checked.

Signing is part of the pipeline, not a local detail: CI imports the project's fixed certificate, refuses to publish a tag without it (an ad-hoc build is fine as a `main` artifact, never as a release), pins the certificate's leaf so a same-named wrong identity fails the build, signs each appcast entry with the EdDSA key, and validates the generated feed against the DMG it describes before uploading. Neither credential can be rotated — the certificate keeps the designated requirement stable and the EdDSA key is what installed copies verify against — so both are documented, backed up, and their rules spelled out in [`docs/guides/自动更新-运维配置.md`](docs/guides/自动更新-运维配置.md).

To cut a release, bump `displayVersion` in `Sources/YgbxKit/App/AppInfo.swift`, add a dated `## vX.Y.Z — YYYY-MM-DD` section to `CHANGELOG.md`, commit, then:

```sh
git tag -a vX.Y.Z -m "Release vX.Y.Z"
git push origin vX.Y.Z
```

The build fails early if the tag, `displayVersion` and CHANGELOG heading disagree. Packages are self-signed, so the Gatekeeper notes above still apply; Developer ID signing and notarization remain a separate step.

## Star History

[![Star History Chart](https://api.star-history.com/chart?repos=yguangbxiu/yguangbxiu-cli&type=date&legend=top-left&sealed_token=ZX5h8laOXIE38b__FRNpP7ae52yRupThIRrcgidF7RI0OOzVcsKIo1iJ_iDp6UcMoxzNCL99N3RY__N7TFUszIgxzljBSBRRiAPYPt9QC9lKf7X3ShAQJg)](https://www.star-history.com/?type=date&repos=yguangbxiu%2FYguangbxiuCli)

## License

MIT — see [LICENSE](LICENSE). Bundled third-party assets retain their upstream licenses; see [NOTICE.md](NOTICE.md).
