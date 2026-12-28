# 交互原型

所有原型为自包含单文件 HTML，可直接在浏览器打开。

## 当前维护

| 文件 | 定位 | 主题 |
| --- | --- | --- |
| [prototype-gui-v5.html](prototype-gui-v5.html) | 完整工作台主原型（侧栏、任务流、分屏、文件面板、设置），设计改动的基准 | 深浅双主题，默认深色，标题栏 ☀/🌙 切换 |
| [sidebar-circuit-prototype.html](sidebar-circuit-prototype.html) | 侧栏电路联动与性能优先专题原型；三语 README 的在线试玩链接指向此文件 | 深浅双主题 |
| [git-files-redesign-prototype.html](git-files-redesign-prototype.html) | 文件 / Git 面板改版「简略原型图」：顶栏分段铺满左列 → 刷新 → 侧栏开关（34px 同高，开关居中压在左右分栏缝隙正上方，文件视图对齐树卡 / 预览卡缝）；文件视图的折叠/展开全部文件夹 + 定位当前文件 + 项目操作（折叠/展开 / 定位 / Finder / IDE / 复制路径）以图标直接放在树卡标题行文件夹名右侧（折叠/展开合用一个随状态变图标的按钮）；分支胶囊合并 `main → origin/main`（同步尾部 ✓），拉取 / 推送同组卡片紧挨在后；点开分支在下方整行展开可搜索列表（不悬浮）；文件树与更改树默认全部折叠；搜索框内嵌「文档」筛选；预览头部 `源代码 | 预览`；卡片式主区；无变更单卡空态，窄栏单列；可切换 Git / 文件 / 窄栏 / 干净状态 | 深浅双主题 |
| [git-interaction-prototype.html](git-interaction-prototype.html) | 同一套改版设计的完整交互原型（已落地 Swift：`FileTreeView` / `GitWorkspaceView` / `GitWorkspaceChrome`）：顶栏分段铺满左列 + 刷新 + 对齐分栏缝的侧栏开关、文件树标题行文件夹名右侧的折叠/展开全部 + 定位当前文件 + 项目操作图标组（折叠/展开合一 / 定位 / Finder / IDE / 复制路径）、单胶囊分支 `main → origin/main` + 紧邻拉取 / 推送组、下方就地展开的可搜索分支列表、文件树 / 更改树默认折叠、搜索框内嵌「文档」筛选、预览头部中文 `源代码 | 预览`（源码 / 渲染切换）、卡片式变更 / 差异、提交收进变更卡、无变更空态、危险动作就地确认 | 深浅双主题 |
| [git-branch-history-flatlist-prototype.html](git-branch-history-flatlist-prototype.html) | 三项新需求原型（已落地 Swift：`GitWorkspaceView` / `GitWorkspaceModel` / `GitChangeTree` / `FileTreeModel` / `FileTreeView`）：① 展开的分支列表只占左列宽度（右缘停在分栏缝的侧边按钮下方，不再占满整行），列表分三段：本地分支 / 远程分支 / Worktree（分支名+路径+当前/主仓库标签），每组可点标题折叠/展开（默认本地展开、远程与 Worktree 收起，搜索时自动全展开），搜索框统一过滤，底部「新建分支」「Worktree」；② Git 左卡加「历史 / 更改」页签（默认优先展示历史）：提交历史含 sha、标题、作者、相对时间、ref 标签、合并节点，点提交在右侧先看该提交的文件清单（状态 / 文件名 / 目录 / 增删行数），点文件再下钻到该文件差异（双行号 + 增删行底色，可返回文件列表；卡头「差异 / 全文」两态切换，全文展示修改后的完整文件，工作区更改差异卡同样适用；均已落地 Swift：提交全文取 `git show sha:path`，工作区读磁盘，二进制/已删除给空态）；③ 文件树与更改树标题行同一枚图标做树形 ⇄ 平铺切换（平铺去掉目录层、按文件名排、右侧灰色相对路径，仅改显示）；④ 已落地 Swift（`FileOperations` / `FileContextAction` / `FileContextMenuContent` / `InlineRenameField` / `FileInlineConfirmCard`；路径解析 `FileTreeSearch.swift` 的 `FilePathQuery`；回滚 `GitWorkspaceModel.rollbackChanges`）：变更树 / 提交文件清单 / 文件树共用一套右键菜单组件与动作表（查看差异、打开文件、用 IDE 打开、在 Finder 中显示、复制路径 / 相对路径、插入路径到终端、重命名、回滚更改、移到废纸篓；回滚与废纸篓共用一个就地危险确认浮层，提交文件清单只保留只读动作），文件树升级为可展开嵌套树并与变更树共享路径模型（重命名 / 删除两棵树与差异卡同步）；两处文件搜索框共用路径解析与匹配，支持输入绝对路径（自动映射项目相对路径 / 越界提示）、相对路径（含 ./ 与目录前缀）直达，↵ 打开或定位首个命中 | 深浅双主题 |
| [performance-monitor-prototype.html](performance-monitor-prototype.html) | 右上角性能监测「简略原型图」：CPU / 内存 / GPU 读数直接常驻在标题栏右上角（紧凑胶囊，2s 刷新，默认 3 项、可勾选 1–5 项自定义常驻）；点击标题栏仪表盘图标展开其余指标面板，内含 ⚙ 常驻项配置、开关（或 ⌘⇧M 一键隐藏/恢复标题栏读数）与「性能详情」入口；详情为连续时间趋势（1m/5m/15m/1h 时间窗、CPU/GPU 与内存双图、80% 阈值虚线、图例筛选、悬停同步准线与读数）；含高负载演示与深浅双主题 | 深浅双主题，默认深色，标题栏 ☀/🌙 切换 |
| [eye-care-themes-prototype.html](eye-care-themes-prototype.html) | 长时护眼主题设计原型（已落地 Swift：`EyeCareTheme` / `EyeCarePalette` / `Theme.Resolved` / `YgbxSettingsUI.themeControl`；底色、线框与选区忠于原型，终端 ANSI/光标与界面小字前景按 WCAG AA 校准亮度，色调与护眼基调不变）：日间 5 款（纸月 / 晨雾 / 青釉 / 宣纸 / 晨曦）+ 夜间 5 款（暖炭 / 青黛 / 暮紫 / 松墨 / 浪墨），以独立 `eye-care-*` 内置主题共存；数据驱动（顶部 `THEMES` 数组含色板、场景、护眼说明），卡片内嵌工作台预览 + 正文对比度实时计算，点击放大（←/→ 切换、Esc 关闭，支持 `#theme-id` 深链），预览含令牌侧栏与一键复制 CSS 变量 | 独立主题画廊（页面 chrome 为中性深色，10 套主题各自内嵌） |
| [menubar-popover-redesign-prototype.html](menubar-popover-redesign-prototype.html) | 菜单栏弹窗优化对比「简略原型图」（已落地 Swift：`AgentMenuBar.swift` / `AgentMonitor.Entry.lastActivityAt` / `zh-Hans.lproj`）：左栏 1:1 复刻原护眼·宣纸暖主题下的弹窗（系统蓝 focus ring / segmented、四条分割线、截断的打开/退出文案、单薄空态），右栏为同色板重设计（品牌概览头「73 运行中 · 0 待读」、主题化胶囊 tab 与三段保持唤醒、可实时过滤标题/路径/Agent/标签的搜索框（自动聚焦、命中数、Esc 清空、跨 tab 命中跳转）、单分割线、可跳转「查看全部」的空态卡、带未读色条与时间列的任务行、不截断的页脚短标签）；支持空未读 / 3 条未读 / 全部 73 状态切换与宣纸暖 / 浅色 / 深色主题切换 | 三主题切换，默认宣纸暖（对应护眼主题截图） |

`sidebar-circuit-prototype.html` 是本轮侧栏排版/层次/走线改动的视觉基准，对应的实现规格（含 Swift 落点）见 [侧栏电路视觉调整 · 实现规格](../design/2026-12-24-侧栏电路视觉调整实现规格.md)。

## 主题实现约定

- 主题色值走 `var(--lt-xxxxxx, 原深色值)` token 与 `var(--ltw-α, rgba(255,255,255,α))` token；浅色覆盖块 `:root[data-theme="light"]` 位于 `<style>` 末尾。
- 黑色 rgba（投影 / 遮罩 / mask）两套主题共用，不套 token。
- 主题选择持久化在 `localStorage("ygbx-proto-theme")`，`<head>` 内有防闪屏初始化脚本。

## 历史原型

早期主原型与专题稿按日期归档在 `docs/archive/`，包括 `2026-12-17-gui-v3-v4/`、`2026-12-21-sidebar-perf/`、`2026-12-23-sidebar-task-flow/` 以及更早的专题目录；只作对照，不再修改。

**所有归档原型 HTML 均已添加过时标记**（`<title>` 前 `OUTDATED` 注释、标题前缀【已过时】、页面顶部橙色横幅），打开或检索时可直接识别；请勿在标注【已过时】的文件上继续改设计。
