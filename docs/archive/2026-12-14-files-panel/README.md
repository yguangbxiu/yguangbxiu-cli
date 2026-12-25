# 项目文件搬到右侧面板：专题原型（已归档）

文件树从「左侧栏的一个模式」搬到「右侧面板的一个页面」这一轮的设计材料。功能已落地，本目录只作决策证据；`prototype-file-tree-toggle.html` 已标注 `已过时 / OUTDATED`。

结论在哪里：

- 状态与手势看 `WorkspaceStore.rightSidebarContent(.files)`、`toggleFilesPanel()`、`focusFilesPanel(on:)`、`fileTreeRoot`。
- 视图在 `Sources/YgbxKit/Sidebar/FileTreeView.swift`（面板里挂的就是这一份），面板页签在 `AgentOverviewSidebar` 的 footer。
- 入口：顶栏文件夹按钮与 `⌃⌘E` 是同一个手势（同一份代码），再按一次关面板。
- 需要改设计请改 `docs/prototypes/prototype-gui-v5.html`（当前主维护原型；谱系见 `docs/prototypes/README.md`）。

| 文件 | 内容 |
|---|---|
| `prototype-file-tree-toggle.html` | 专题稿：左列表 / 中终端 / 右 230pt 文件面板 + 面板 footer 四段（智能体 / 历史 / 信息 / 文件），含「跟随最后指过的文件夹」与选中态的三种表现 |

## 这一轮定下来的几条（免得日后翻旧账）

1. **左侧栏永远是任务列表**。文件树占用左栏会让「看一眼文件夹」的代价是丢掉「正在跑什么」。
2. **文件树的根是项目自己的文件夹**（`worktreePath ?? rootDirectory`），不跟随当前 tab 的 `cd`；
   diff pill 的「在文件树中显示」仍可临时把根指到它刚列出的仓库，关面板即丢。
3. **选中态两套、不混用**：面板指着的文件夹是紫色卡片（3pt 边 + 底纹 + hairline），
   只是「装着当前任务的文件夹」是安静 2pt 灰边；重启从恢复的活动文件夹播种，不会开局没有选中行。
4. **面板宽度真的能拖**：可拖区间 190–480，拖的是终端与面板之间那条 1pt 分隔线（旧手柄在面板内部 7pt，指针根本够不到）。

归档于 2026-12-14。
