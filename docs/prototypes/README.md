# 交互原型

所有原型为自包含单文件 HTML，可直接在浏览器打开。

## 当前维护

| 文件 | 定位 | 主题 |
| --- | --- | --- |
| [prototype-gui-v5.html](prototype-gui-v5.html) | 完整工作台主原型（侧栏、任务流、分屏、文件面板、设置），设计改动的基准 | 深浅双主题，默认深色，标题栏 ☀/🌙 切换 |
| [sidebar-circuit-prototype.html](sidebar-circuit-prototype.html) | 侧栏电路联动与性能优先专题原型；三语 README 的在线试玩链接指向此文件 | 深浅双主题 |
| [git-files-redesign-prototype.html](git-files-redesign-prototype.html) | 文件 / Git 面板改版「简略原型图」：顶栏分段铺满左列 → 刷新 → 侧栏开关（34px 同高，开关居中压在左右分栏缝隙正上方，文件视图对齐树卡 / 预览卡缝）；文件视图的折叠/展开全部文件夹 + 定位当前文件 + 项目操作（折叠/展开 / 定位 / Finder / IDE / 复制路径）以图标直接放在树卡标题行文件夹名右侧（折叠/展开合用一个随状态变图标的按钮）；分支胶囊合并 `main → origin/main`（同步尾部 ✓），拉取 / 推送同组卡片紧挨在后；点开分支在下方整行展开可搜索列表（不悬浮）；文件树与更改树默认全部折叠；搜索框内嵌「文档」筛选；预览头部 `源代码 | 预览`；卡片式主区；无变更单卡空态，窄栏单列；可切换 Git / 文件 / 窄栏 / 干净状态 | 深浅双主题 |
| [git-interaction-prototype.html](git-interaction-prototype.html) | 同一套改版设计的完整交互原型（已落地 Swift：`FileTreeView` / `GitWorkspaceView` / `GitWorkspaceChrome`）：顶栏分段铺满左列 + 刷新 + 对齐分栏缝的侧栏开关、文件树标题行文件夹名右侧的折叠/展开全部 + 定位当前文件 + 项目操作图标组（折叠/展开合一 / 定位 / Finder / IDE / 复制路径）、单胶囊分支 `main → origin/main` + 紧邻拉取 / 推送组、下方就地展开的可搜索分支列表、文件树 / 更改树默认折叠、搜索框内嵌「文档」筛选、预览头部中文 `源代码 | 预览`（源码 / 渲染切换）、卡片式变更 / 差异、提交收进变更卡、无变更空态、危险动作就地确认 | 深浅双主题 |
| [git-branch-history-flatlist-prototype.html](git-branch-history-flatlist-prototype.html) | 三项新需求原型（已落地 Swift：`GitWorkspaceView` / `GitWorkspaceModel` / `GitChangeTree` / `FileTreeModel` / `FileTreeView`）：① 展开的分支列表只占左列宽度（右缘停在分栏缝的侧边按钮下方，不再占满整行），列表分三段：本地分支 / 远程分支 / Worktree（分支名+路径+当前/主仓库标签），每组可点标题折叠/展开（默认本地展开、远程与 Worktree 收起，搜索时自动全展开），搜索框统一过滤，底部「新建分支」「Worktree」；② Git 左卡加「历史 / 更改」页签（默认优先展示历史）：提交历史含 sha、标题、作者、相对时间、ref 标签、合并节点，点提交在右侧看详情；③ 文件树与更改树标题行同一枚图标做树形 ⇄ 平铺切换（平铺去掉目录层、按文件名排、右侧灰色相对路径，仅改显示） | 深浅双主题 |
| [eye-care-themes-prototype.html](eye-care-themes-prototype.html) | 长时护眼主题设计原型（已落地 Swift：`EyeCareTheme` / `EyeCarePalette` / `Theme.Resolved` / `YgbxSettingsUI.themeControl`；底色、线框与选区忠于原型，终端 ANSI/光标与界面小字前景按 WCAG AA 校准亮度，色调与护眼基调不变）：日间 5 款（纸月 / 晨雾 / 青釉 / 宣纸 / 晨曦）+ 夜间 5 款（暖炭 / 青黛 / 暮紫 / 松墨 / 浪墨），以独立 `eye-care-*` 内置主题共存；数据驱动（顶部 `THEMES` 数组含色板、场景、护眼说明），卡片内嵌工作台预览 + 正文对比度实时计算，点击放大（←/→ 切换、Esc 关闭，支持 `#theme-id` 深链），预览含令牌侧栏与一键复制 CSS 变量 | 独立主题画廊（页面 chrome 为中性深色，10 套主题各自内嵌） |

`sidebar-circuit-prototype.html` 是本轮侧栏排版/层次/走线改动的视觉基准，对应的实现规格（含 Swift 落点）见 [侧栏电路视觉调整 · 实现规格](../design/2026-12-24-侧栏电路视觉调整实现规格.md)。

## 主题实现约定

- 主题色值走 `var(--lt-xxxxxx, 原深色值)` token 与 `var(--ltw-α, rgba(255,255,255,α))` token；浅色覆盖块 `:root[data-theme="light"]` 位于 `<style>` 末尾。
- 黑色 rgba（投影 / 遮罩 / mask）两套主题共用，不套 token。
- 主题选择持久化在 `localStorage("ygbx-proto-theme")`，`<head>` 内有防闪屏初始化脚本。

## 历史原型

早期主原型与专题稿按日期归档在 `docs/archive/`，包括 `2026-12-17-gui-v3-v4/`、`2026-12-21-sidebar-perf/`、`2026-12-23-sidebar-task-flow/` 以及更早的专题目录；只作对照，不再修改。

**所有归档原型 HTML 均已添加过时标记**（`<title>` 前 `OUTDATED` 注释、标题前缀【已过时】、页面顶部橙色横幅），打开或检索时可直接识别；请勿在标注【已过时】的文件上继续改设计。
