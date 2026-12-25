# 常用命令（Saved Commands）：设计与原型（已归档）

这一批材料对应「常用命令」从需求到落地的全过程，功能已经完整上线（P1 + P2 + 设置页双栏编辑器），
本目录只作决策证据，不再维护；两份原型 HTML 均已标注 `已过时 / OUTDATED`。

结论在哪里：

- 行为契约看 `Sources/YgbxKit/Sessions/SavedCommands.swift`（存储、作用域、变量、排序、导入导出）
  与 `Sources/YgbxKit/App/SavedCommandSheets.swift`（保存 / 填值两张表单）。
- 铁律仍是**只填不跑**：激活 = `CommandInsert.fill`，命令进输入行、聚焦、不回车。
- 存储是独立的 `commands.json`（不塞进 `state.json`，那份文件按窗口 debounce 写，会互相覆盖）。
- 需要改设计请改 `docs/prototypes/prototype-gui-v5.html`（当前主维护原型；谱系见 `docs/prototypes/README.md`）。

| 文件 | 内容 |
|---|---|
| `prototype-saved-commands.html` | 专题稿 v2：左列表 + 右详情的双栏形态，字段即输入控件、改完自动保存、「只在真的改了才提醒」。全局外观仍以 quote-breathe 为准 |
| `常用命令-原型.html` | 最早的专题原型（单文件、浅/深色可切），P1 那一轮的交互草案 |
| `常用命令-设计.md` | 设计稿：数据模型、作用域、变量语法、入口清单、P2 范围 |
| `2026-12-13-saved-commands-settings-light.png` / `-dark.png` | 设置页双栏编辑器的浅色 / 深色实机截图（落地后的样子） |
| `优化命令保存修改查看的交互.miora` | 「优化命令保存修改查看的交互」这轮讨论的设计工具源文件 |

## 落地形态（与原型的三处差异）

1. **默认作用域 = 全局**（原型里是「当前文件夹」）。保存总发生在某个文件夹开着的时候，跟着文件夹走会让命令在切窗口后凭空消失。
   编辑保持原作用域，由 `SavedCommandScopeDefault.startsGlobal(editing:)` 单点决定。
2. **表单不是 sheet**。带文本输入的浮层改成浮动 `NSPanel` + 原生 `NSTextField`
   （AppKit `beginSheet` + SwiftUI `TextField` 实测拿不到 field editor：窗口能画、能点，但每个按键都被吞掉）。
3. **设置页可缩放**（860×580，最小 720×500）。右栏是真的编辑器，不是预览。

归档于 2026-12-14。
