# 交互原型

所有原型为自包含单文件 HTML，可直接在浏览器打开。

## 当前维护

| 文件 | 定位 | 主题 |
| --- | --- | --- |
| [prototype-gui-v5.html](prototype-gui-v5.html) | 完整工作台主原型（侧栏、任务流、分屏、文件面板、设置），设计改动的基准 | 深浅双主题，默认深色，标题栏 ☀/🌙 切换 |
| [sidebar-circuit-prototype.html](sidebar-circuit-prototype.html) | 侧栏电路联动与性能优先专题原型；三语 README 的在线试玩链接指向此文件 | 深浅双主题 |

`sidebar-circuit-prototype.html` 是本轮侧栏排版/层次/走线改动的视觉基准，对应的实现规格（含 Swift 落点）见 [侧栏电路视觉调整 · 实现规格](../design/sidebar-circuit-redesign-2026-12-24.md)。

## 主题实现约定

- 主题色值走 `var(--lt-xxxxxx, 原深色值)` token 与 `var(--ltw-α, rgba(255,255,255,α))` token；浅色覆盖块 `:root[data-theme="light"]` 位于 `<style>` 末尾。
- 黑色 rgba（投影 / 遮罩 / mask）两套主题共用，不套 token。
- 主题选择持久化在 `localStorage("ygbx-proto-theme")`，`<head>` 内有防闪屏初始化脚本。

## 历史原型

早期主原型与专题稿按日期归档在 `docs/archive/`，包括 `2026-12-17-gui-v3-v4/`、`2026-12-21-sidebar-perf/`、`2026-12-23-sidebar-task-flow/` 以及更早的专题目录；只作对照，不再修改。

**所有归档原型 HTML 均已添加过时标记**（`<title>` 前 `OUTDATED` 注释、标题前缀【已过时】、页面顶部橙色横幅），打开或检索时可直接识别；请勿在标注【已过时】的文件上继续改设计。
