# 侧栏电路视觉调整 · 实现规格（2026-12-24）

> 目的：把基准原型上的侧栏排版/层次调整同步到 Swift 桌面端电路侧栏实现。
> 视觉唯一基准：`docs/prototypes/sidebar-circuit-prototype.html`（支持深浅双主题，标题栏按钮切换，或 `<html data-theme="light">`）。
> **不要参考 `docs/prototypes/prototype-gui-v5.html` 的侧栏**——那是旧版工作台原型，结构与现行 Swift 电路侧栏不对应。

## 0. 范围与约束

- **只做视觉与几何**：配色 token、圆角、描边/阴影、字号字重、图标/容器尺寸、行内边距、任务组底板、走线主干与粒子路径的几何位置。
- **不改**：数据模型、状态判定/分组（approval / question / fail / unread / running / quiet）、折叠/筛选/搜索/聚焦/批量选择/拖拽/快捷键逻辑、动效时长与开关（减弱动态效果、省电静态）。
- **状态色语义不变**：approval = amber，question = violet，fail = red，unread = mint，running = cyan；静态 done/idle 统一为中性图标。
- CSS 的 `color-mix(in srgb, A p%, B)` 对应 `CircuitPalette.mix(A, into: B, fraction: p)`；`color-mix(in srgb, currentColor p%, transparent)` 等价于「当前 tone 色 / `--muted` 取 p% 不透明度叠在透明底上」。
- 侧栏怪颜色/阴影随系统外观切换（dark / light 两套值各自生效）。
- **范围例外**：worktree 子行（`SidebarWorkspaceRow` 的 `isWorktreeRow` 分支）与文件夹头不是同一种行，保持现有紧凑样式，不套用第 2.2 节的 46pt 头部规格。

## 1. 主题 token

新增或改值的 token（其余 token 保持原值）：

| Token | 深色 | 浅色 | 说明 |
|---|---|---|---|
| `--side` | `#141923` | `#f6f7fa`（不变） | 侧栏底；深色微压深衬托托盘 |
| `--proj-bg` | `#1a202c`（不变） | `#eef1f7` | 文件夹托盘底；浅色由纯白改为冷灰蓝托底 |
| `--proj-head` | `#253045` | `#d9e3f1` | 文件夹头「重标题条」底色 |
| `--proj-line` | `rgba(255,255,255,.09)` | `rgba(18,24,38,.10)` | 托盘描边（不变） |
| `--head-line` | `rgba(255,255,255,.09)` | `rgba(18,24,38,.12)` | 文件夹头底部分隔线 |
| `--proj-shadow` | `0 1px 2px rgba(0,0,0,.26), 0 12px 26px -16px rgba(0,0,0,.6)` | `0 1px 2px rgba(18,24,38,.06), 0 10px 24px -14px rgba(18,24,38,.18)` | 托盘外投影（新增） |
| `--proj-hl` | `rgba(255,255,255,.07)` | `rgba(255,255,255,.85)` | 文件夹头顶部 1px 内高光（新增） |
| `--group-bg` | `#181e29` | `#ebeff6` | 任务组凹槽底（新增） |
| `--group-shadow` | `inset 0 1px 2px rgba(0,0,0,.22), inset 0 0 0 1px rgba(255,255,255,.03)` | `inset 0 1px 2px rgba(18,24,38,.045), inset 0 0 0 1px rgba(18,24,38,.03)` | 凹槽内影 + 1px 内描边（新增） |
| `--task-bg` | `#1f2634` | `#ffffff` | 任务卡默认底色（新增；旧实现与托盘同色） |
| `--task-sel` | `#273148` | `#e9effb` | quiet / running 任务被选中时的卡底（新增） |
| `--task-line` | `rgba(255,255,255,.072)` | `rgba(18,24,38,.09)` | 任务卡 1px 内描边（新增） |
| `--task-shadow` | `0 1px 2px rgba(0,0,0,.32), 0 2px 6px rgba(0,0,0,.14)` | `0 1px 2px rgba(18,24,38,.08), 0 2px 6px rgba(18,24,38,.04)` | 任务卡默认投影（新增） |
| `--task-shadow-sel` | `0 2px 5px rgba(0,0,0,.38), 0 10px 22px rgba(0,0,0,.22)` | `0 2px 5px rgba(18,24,38,.14), 0 10px 22px rgba(18,24,38,.08)` | 选中卡双层柔影（新增） |

**层级读法**（从底到顶）：侧栏底 → 文件夹托盘 → 任务组凹槽 → 任务卡（未选中）→ 选中卡；文件夹头作为「重标题条」压在托盘顶部，视觉重量高于任务卡与选中卡（深色下靠更亮的冷蓝厚条 + 大号粗体名称 + 彩色图标徽章；浅色下靠比白卡深一档的冷灰蓝厚条）。

## 2. 组件规格

### 2.1 文件夹托盘（`.proj`）

- `margin: 2px 3px 12px`（首项 `margin-top: 2px`）；`border-radius: 13px`；`border: 1px solid var(--proj-line)`；`background: var(--proj-bg)`；`box-shadow: var(--proj-shadow)`；`overflow: hidden`。

### 2.2 文件夹头（`.proj-head`）

- 容器：`background: var(--proj-head)`；`border-bottom: 1px solid var(--head-line)`；`border-radius: 12px 12px 0 0`；`box-shadow: inset 0 1px 0 var(--proj-hl)`；层级在头部流光带（`.head-fx`，z0）之上。
- 折叠态（`.is-collapsed`）：`border-bottom-color: transparent`；`border-radius: 12px`。
- 头内布局 `.head-inner`：`min-height: 46px`；`padding: 10px 12px 10px 10px`；`gap: 10px`；垂直居中。
- 折叠按钮/名称区：
  - 行内 `gap: 8px`；折叠箭头 13×13（折叠态旋转 -90°），色 `--muted`。
  - 名称：**14.5px / 700**、`letter-spacing: .01em`、色 `--text`、单行截断。
  - 文件夹图标徽章 `.f-ico`：**26×26**、圆角 **8px**、背景 `color-mix(in srgb, currentColor 15%, transparent)`、1px 内描边 `color-mix(in srgb, currentColor 28%, transparent)`，内部图标 **16×16**。颜色：默认 `--muted`；若该文件夹有主导状态（`dominantGroup`）则取对应 tone 色（amber / violet / red / mint / cyan，沿用现有映射）。
- 右侧元信息 `.head-meta`（`gap: 5px`，均不改语义，只改尺寸）：
  - 置顶图钉：12×12，`opacity: .7`；
  - 新增徽章 `.h-new`（`+N`）：`padding: 2px 6px`、胶囊圆角、`600 11px/1.3` monospace、`color: var(--green)`、底 `green 12%`、边 `green 26%`；
  - 计数 `.h-count`：`min-width: 12px`、右对齐、`500 12px/1.3` monospace、`--muted`、`opacity: .92`；
  - 状态聚合徽章 `.h-badge`：`padding: 2px 8px`、胶囊、`600 11.5px/1.25` monospace、底 `currentColor 12%`、边 `currentColor 24%`；amber 态为实心 amber 底 + `--on-amber` 文字（不变）。
- Swift 端文件夹头现有额外操作按钮（pin / branch / plus）属原生功能，保留按钮与命中区域，按新头高（≥46pt）重新配平字号与间距，不要按原型删减。

### 2.3 任务区容器与任务组凹槽（`.tasks` / `.tasks::before`）

- `.tasks`：`position: relative`；`padding: 5px 6px 9px 5px`。
- 任务组凹槽 `.tasks::before`：绝对定位 `inset: 2px 2px 4px 2px`；`border-radius: 10px`；`z-index: 0`；`background: var(--group-bg)`；`box-shadow: var(--group-shadow)`；`pointer-events: none`。折叠时随任务区一起隐藏。
- 凹槽强度刻意低于任务卡与选中卡，只作为整组任务的「浅底板」。
- 「展开其余 N 条」按钮 `.more-btn`：`position: relative; z-index: 2`（必须压在凹槽之上）；`width: 100%`；`margin: 4px 0 1px`；`padding: 6px 8px`；`border-radius: 7px`；`font-size: 12px; font-weight: 500`；色 `--muted`；hover `background: var(--elev)`、色 `--text`。

### 2.4 任务卡（`.task-row`）

- 定位与层叠：`position: relative`，**不设 z-index**（卡底排在连线层之下，行内容/图标在连线之上）。
- 形状/底：`margin: 3px 0`（卡间距 3px）；`border-radius: 9px`；`background: var(--row-bg)`，默认 `--row-bg = --tint-bg = --task-bg`；`box-shadow: inset 0 0 0 1px var(--task-line), var(--task-shadow)`；过渡 `background-color .14s ease, box-shadow .14s ease`。
- 悬停（非选中）：`--row-bg = color-mix(in srgb, var(--text) 4.5%, var(--tint-bg))`；`box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--text) 13%, transparent), var(--task-shadow)`。
- 选中：`box-shadow: inset 0 0 0 1.5px color-mix(in srgb, var(--text) 28%, transparent), var(--task-shadow-sel)`；quiet / running 选中时 `--row-bg: var(--task-sel)`。
- 状态染底（基于 `--task-bg` 而非托盘底）：approval `amber 12%`（focus 15%，selected 17%）；question `violet 9%`（selected 13%）；fail `red 11%`（selected 15%）；unread `mint 7%`（selected 11%）；running / quiet 不染底。
- 左缘状态色条 `.task-row::before`：`left: 0`；`top: 9px; bottom: 9px`（focus 时 `top: 5px; bottom: 5px`）；宽度 approval/fail = 3px、question/unread = 2px；圆角 `0 3px 3px 0`；颜色为 tone 色；`z-index: 4`。
- 行内容 `.row-body`：`z-index: 4`；`display: flex; align-items: center; gap: 8px`；`padding: 7px 9px 7px 26px`。
- 正文：`.l1 { gap: 8px }`；标题 **13px**，色 `--task-text`；未读标题 `font-weight: 600; color: var(--text)`；未读点 5×5；状态胶囊 `.state-text` 维持现状（11px、各状态底/边不变，running 为 cyan 72% 混 muted、quiet 为 muted 0.85；focus 追加 `›`）。
- 第二行 `.l2`：`gap: 3px`；`min-height: 18px`；
  - worktree 槽：宽 18px，图标 14×14（默认 `muted` 0.4；有 worktree 时为 `--wt`、不透明度 1）；
  - 智能体槽：宽 20px、居中、`opacity: .95`；图标 **17×17**（claude `--claude`、deepseek `--deepseek`、codex `--codex`）；
  - 型号文本：`11.5px/1.4` monospace、`--muted`，允许截断；
  - 思考等级：`11px/1.4` monospace、`--muted`、`opacity: .78`，左侧 `4px` 间距；
  - 时间：`11px/1.4` monospace、`--muted`、`opacity: .85`、`padding-left: 4px`、`margin-left: auto`；running 为 `color-mix(cyan 62%, muted)` 且不透明度 1；选中行隐藏时间、显示右侧操作按钮（22×22，不变）。

### 2.5 状态图标（`.mark` 与 20×20 符号集）

- 容器 `.mark`：**24×24** 圆形，底色必须等于当前 `--row-bg`（遮住走线端点形成「插口」）；`z-index: 5`。
- 外环 `.halo`：`inset: -1px`；`border: 1.6px solid currentColor`。
- 内部画布 `.m-ico` / `.m-spin` / `.m-glyph svg` / `.m-hot svg`：**20×20**（viewBox 20×20）。
- 六个符号（`stroke-linecap/linejoin: round`）统一圈径：
  - `approval`：环 r 7.6 / 1.8 + 竖线 (10,6)→(10,11) / 2 + 实心点 (10,14) r 1.1（不变）；
  - `question`：环 r 7.6 / **1.8**（原 1.7）+ 问号钩（线宽 1.6）+ 实心点 (10,13.7) r 1；
  - `running`：开口弧 r 7.2 / 2 + 中心实心点 r 2.4（不变）；
  - `fail`：环 r 7.6 / 1.8 + 叉（1.8）（不变）；
  - `done`：**环 r 7.6 / 1.8 + 对勾 `m6.5 10.3 2.4 2.4 4.7-5`（线宽 2）**（原为无环纯对勾）；
  - `idle`：**环 r 7.4 / 1.7 + 中心实心点 r 2.2**（原为 r 5 / 1.5 的空圆）。
- 目的：计时/完成/空闲等静态图标与旋转中图标拥有同一尺度外环与画幅，不再「静止时显小」。

### 2.6 走线、粒子与状态图标的几何

坐标以任务区容器（`.tasks` 的 padding-box）为原点：

| 量 | 值 | 说明 |
|---|---|---|
| 任务卡左缘 | x = 5 | 容器左内边距 5px（右侧留 6px） |
| 走线槽 | x ∈ [5, 31] | 卡左缘到图标环左缘（`padding-left: 26px`） |
| 主干 `trunkX` | **x = 18** | 距卡左缘 13px、距图标环左缘 13px，正好居中于走线槽 |
| 状态图标 | 环 24×24，左 x = 31，**中心 x = 43** | 卡左缘 + 26 + 12；相对卡内 38px |
| 标题左缘 | x = 63 | 5 + 26 + 24 + 8 |
| 主干→图标中心 | **25px** | 圆角弧 9 + 水平段 16 |
| 竖线起点 | `yStart = headRect.bottom − originY − 0.5` | 文件夹头下沿 |
| 分支半径 | `CORNER_R = min(9, max(3, firstIconY − yStart − 7))` | 保持原式 |
| 路径 | `M 18 yStart L 18 (lastIconY − R)`；分支 `M 18 (iconY − R) Q 18 iconY (18 + R) iconY L iconX iconY` | 实线/虚线、粒子、光晕共用同一几何 |

- 粒子精灵 26×14（鼻尖锚点 23px、`margin-left: -23px`、`margin-top: -7px`）；沿上述路径飞行，终点为图标中心，由图标圆环底色覆盖线端。
- 粒子轨迹与分支必须留在任务卡轮廓内（卡左缘 x=5 < trunk 18）；不出现「线在框外、图标在框内」的割裂。
- 层级（自底向上）：任务组凹槽(z0) → 卡片背景（`.task-row` 无 z）→ 连线 `.rail-svg`(z1) → 卡片扫光/光晕 `.row-fx`(z1，后序) → 行内容 `.row-body`(z4) / 状态条(z4) → 图标 `.mark`(z5) / 粒子层 `.mote-layer`(z5)。折叠时 `.tasks[hidden]` 与凹槽、粒子、走线一并隐藏。

## 3. Swift 落点清单

| 文件 | 位置 / 符号 | 对应改动 |
|---|---|---|
| `Sources/YgbxKit/Sidebar/SidebarCircuitModel.swift` | `CircuitPalette`（L12–107） | 更新 `projBg`/`projHead`/`projLine` 深浅值；新增 `taskBg`/`taskSel`/`taskLine`/`taskShadow`/`taskShadowSel`/`groupBg`/`groupShadow`/`projShadow`/`projHl`；`tintFraction` 改为第 2.4 节百分比；`rowSurface` 改用 `taskBg` 基准并补 selected 加深/悬停规则 |
| 同上 | `trunkXInRowSpace`（L295）及 `trunkX: CGFloat = 12` 默认参数（L788 附近、L680 附近） | 12 → 18（或改为「卡左缘 + 13」推导，避免两处再漂移） |
| `Sources/YgbxKit/Sidebar/SidebarCircuitCALayers.swift` | `SidebarCircuitWireLayer` 中 `let trunkX: CGFloat = 12`（L551）及粒子重建 `rebuildRowMotes` | 改用模型常量 18；粒子/虚线/实线几何自动跟随（它们共用 `circuitWirePath` 与 `iconX`） |
| `Sources/YgbxKit/Sidebar/SidebarCircuitGlyphs.swift` | `CircuitStatusGlyph`（默认 size 15）、`CircuitMarkView`（frame 20×20）、`CircuitWorktreeSlot`、`CircuitBrandSlot`（size 14、框 22×16、opacity .88） | glyph 画幅 20（`size` 15→20）；`CircuitMarkView` 容器 20→24（含 FX 子层 frame 20→24、圆底 24）；`CircuitBrandSlot` 17×17、槽 20 宽居中、opacity .95；`CircuitWorktreeSlot` 14×14（槽 18 宽）；`CircuitStatusGlyph` 的 done/idle 补外环与中心点、question 环 1.8 |
| `Sources/YgbxKit/Sidebar/SidebarCircuitStyles.swift` | `CircuitSprites.glyph` / `drawGlyph`（L166+） | 动画态字形（done/idle/question）与静态 symbol 同几何（圆环 r 7.6/1.8 等），保持 hot 配色逻辑不变 |
| `Sources/YgbxKit/Sidebar/TaskTreeView.swift` | `TaskRowView`（L407+）：`leadingPad`/`iconXRel`、`titleFont`、`lineOne`/`lineTwo`、`rowBackdrop`、`body` 的 padding / clipShape / overlay、`SidebarShowMoreRow` | `leadingPad = 26 + depth * 10`、`iconXRel = leadingPad + 12`；标题 13；第二行 brand 17 / model 11.5 / effort 11 / time 11·pad 4、l2 间距 3、minHeight 18；行内边距 7/9/7/26、gap 8；卡圆角 9、`taskBg` 填底、1px `taskLine` 内描边 + `taskShadow`；选中 1.5px（`text 28%`）描边 + `taskShadowSel`；选中 overlay/clipShape 圆角同步 9；行间 spacing 3（或等效 margin）；任务区容器加「任务组凹槽」底层（圆角 10、inset 2/2/4/2、`groupBg` + 内影）并置于连线层之下；`SidebarShowMoreRow` 12pt/500、padding 6×8、hover `elev` |
| `Sources/YgbxKit/Sidebar/SidebarView.swift` | 项目区容器（L655–734 `.proj`） | 圆角 11→13；`projBg` 底；`projLine` 1px 描边；加 `projShadow`；分组与后续内容间距 12 |
| `Sources/YgbxKit/Sidebar/SidebarWorkspaceRow.swift` | 文件夹头 `fullBody()`（约 L278–640） | 头高 `minHeight` 40→46、内边距 10/12/10/10、gap 10；名称 13→**14.5 / 700**；折叠箭头 13；文件夹图标改 26×26 圆角 8 圆角徽章（15% 同色底 + 28% 内描边、图标 16）；`projHead` 背景 + 顶高光 `projHl` + 底分隔线 `headLine`；折叠态圆角 12 无底线；pin 0.7、`+N` 11pt（pad 2×6）、计数 12pt/0.92；保留现有 pin/branch/plus 按钮与工作区徽章逻辑；`isWorktreeRow` 分支不套用 |
| `Tests/YgbxKitTests/SidebarCircuitTests.swift` | `trunkX: 12` 固件（L115/118/149 等） | 断言更新为新几何（trunk 18、iconX 43、Lh 16 等）；新增/更新 token 与 `rowSurface` 配比断言 |

## 4. 验收清单（数值目标）

- **文件夹头**：高 46pt（实测 47 含描边）、名称 14.5/700、图标徽章 26×26 圆角 8 图标 16、折叠箭头 13；元信息 12 / 11.5；与右侧元信息不重叠、无横向溢出；折叠后保持 46pt 整块并圆角 12、展开恢复。
- **任务卡**：圆角 9、卡间 3pt、默认底色 = `taskBg`（深 `#1f2634` / 浅 `#ffffff`）、1px 内描边 + 双层投影；hover 4.5% 提亮 + 13% 描边；选中 1.5px（28%）描边 + 双层柔影，quiet/running 选中底 = `taskSel`（`#273148` / `#e9effb`）；状态染底按 12/9/11/7%（选中 17/13/15/11%）基于 `taskBg`。
- **状态图标**：容器 24、字形 20；六态同环径（r 7.4–7.6，线宽 1.7–1.8 外环），done 有环+勾、idle 有环+中心点；静态与运动同尺度。
- **字体**：标题 13、型号 11.5、agent 17、worktree 14、effort/time 11；状态胶囊 11 不变。
- **走线**：虚线/实线路径均以 `M 18 …` 起笔、分支终点 `L 43 …`；主干距卡左缘 13、距图标环左缘 13（槽内居中）；主干→图标中心 25px；粒子轨迹全程落在任务卡轮廓内。
- **任务组凹槽**：`inset 2/2/4/2`、圆角 10、底色 + 内影按 token；位于连线与任务卡之下；「展开其余 N 条」可点击（不被凹槽压住）；折叠隐藏。
- **主题**：深浅两套切换即时生效；浅色 = 冷灰蓝重文件夹头（`#d9e3f1`）+ 冷灰托盘（`#eef1f7`）+ 白任务卡 + 淡蓝凹槽（`#ebeff6`）。
- **回归**：未读筛选、搜索收窄、点击选中（含静态行切蓝卡、审批行保留琥珀底）、折叠/展开、省电静态模式、批量选择、拖拽与快捷键行为不变；无脚本崩溃、无横向溢出。
