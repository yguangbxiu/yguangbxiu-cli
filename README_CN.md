# YguangbxiuCli

[![License](https://img.shields.io/github/license/yguangbxiu/yguangbxiu-cli?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/yguangbxiu/yguangbxiu-cli?style=flat-square)](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-007AFF?style=flat-square)](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)
> *专为 AI coding 优化的极简 macOS 终端。*

🇨🇳 中文  ·  🇬🇧 [English](README.md)  ·  🇯🇵 [日本語](README_JA.md)

[![YguangbxiuCli · 交互原型预览](img/preview-hero-dark.png)](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)

*上图为最新交互原型预览，点击即可在浏览器里体验侧栏电路动效、深浅主题与授权交互。*

专为 AI coding 优化的极简 macOS 终端。侧边栏把每个项目、每个任务都列出来 —— `⌘F` 就地搜索，按住 ⌘ 还会亮出 `⌘1…⌘9` 的行号；水平 / 垂直分屏；一键启动 agent；每个任务的状态直接写在行首那一枚标记上，未读结果与待处理事项沿任务连线以电路动效流动；pane 底部实时显示 Git、Node、Python 等工作区状态；应用内自动更新。开源，MIT 许可；不需要账号，不做遥测，应用状态都留在本机。GPU 渲染基于 [libghostty](https://github.com/ghostty-org/ghostty)。

> **关于本仓库。** YguangbxiuCli 是 [kooky](https://github.com/iAmCorey/kooky)（MIT）的下游分支。上游版权声明与全部第三方声明都保留在 [LICENSE](LICENSE) 和 [NOTICE.md](NOTICE.md) 中——这是许可证的强制条件，不是可选的礼貌。

**[下载最新版](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)**  ·  [更新日志](CHANGELOG.md)  ·  [在线试玩最新交互原型](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)

---

## 应用图标

![YguangbxiuCli 应用图标](branding/icons/icon-128.png)

*提示符，与那一瞬的火花。*

深海军蓝底板：象牙白的 `>` 与短下划线是终端，琥珀四角火花是灵感。**终端智能体 + 灵感创造**，凝成一枚标记。矢量源：[branding/AppIcon.svg](branding/AppIcon.svg)。

## 交互预览

不用安装就能先摸清界面与交互 —— 最新的 [侧边栏电路联动交互原型](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html) 是自包含 HTML，可直接在浏览器中运行（GitHub 的 README 不执行 JS，所以下面的链接会打开可交互页面）：

| 深色主题 | 浅色主题 |
| :---: | :---: |
| ![深色主题预览](img/preview-hero-dark.png) | ![浅色主题预览](img/preview-hero-light.png) |

**30 秒快速上手**（在交互原型里）：

1. 点右上角 **浅色主题** 切换深浅色。
2. 点 **模拟后台跑完** / **触发新待批准**，看未读结果与待批准任务沿连线流动；**下一个待处理** 逐条跳转。
3. 在 **粒子流动** / **任务扫描** 里切换动效样式，在 **完整动效 / 省电静态** 间切换性能档位。
4. 点琥珀色「待批准」胶囊所在行，右侧立即打开授权卡。

> 预览图取自最新交互原型，用来展示当前的视觉语言与交互设计；发行版的具体像素与文案可能略有差异。

## 功能

| 一眼看懂 | 怎么用 |
| --- | --- |
| 侧栏任务树：项目 / 会话双视图、状态标记、电路动效 | `⌘F` 搜索；按住 `⌘` 亮出 `⌘1…⌘9` |
| 跨文件夹、跨窗口的任务切换：切换器 / 回上一个 / 下一个待处理 | `⌥⌘P` / `⌥⌘` / `⌥⌘N` |
| 分屏、多窗口、tab 拖拽跨窗口 | `⌘D` / `⌘⇧D` 分屏；`⌘⇧E` 放大当前 pane |
| 15 个内置 AI agent + 自定义 agent、跨重启恢复会话 | `+` 菜单一键启动；历史页恢复 |
| Git worktree、SSH workspace、工作区状态实时显示 | 右键创建 worktree；File → New SSH Workspace… |
| Quick Open、常用命令、文件 / Git 面板、Prompt composer | `⌘P` / `⌘⇧P` / `⌃⌘E` / `⌘⇧G` / `⌘⇧L` |
| 本地优先、MIT 开源、libghostty GPU 渲染 | 无账号、无遥测、应用内自动更新 |

**侧边栏：项目与会话。** 同一批任务有两种看法。**项目**按所属文件夹分组 —— 已置顶在前，全部项目在后，worktree 缩进挂在源仓库下面，已完成的收进各自的「已归档」折叠；**会话**是跨所有项目的平铺列表，适合关心「最近谁在动」而不是「它住在哪个目录」。每一行只有一枚行首标记：字形说是哪个 agent 在跑，外面那圈说它在干什么。头部四个下划线标签把列表收窄到 全部 / 待处理 / 未读 / 运行。文件夹顺序由拖动决定，任务运行不会改变文件夹位置；排序按钮只调整文件夹内任务与会话列表的顺序。字号是设置项（10–20，默认 16），只作用于侧边栏 —— 两栏的阅读距离不一样。`⌘⌃S` 收起侧边栏；拖右边缘可以加宽，宽度按窗口记忆。

**文件夹 ＋ 号轮盘。** 点侧栏文件夹行右侧的 `＋`，以该按钮为圆心原地弹出一枚不透明圆盘：12 点固定 Terminal，其余是 `+` 菜单里全部可启动的智能体（按自定义顺序顺时针排，不限于该文件夹已打开的智能体）。图标之间只用一条很淡的弧线首尾相接，盘里没有任何扇区、刻度或轨道线；悬浮只让该图标外弹点亮，名称与命令才出现在中心圆里。智能体 + Terminal 最多 5 格：不超过 4 个智能体时全部直排；超过时固定为 Terminal · 更多（右上角第 2 格）· 前 3 个智能体，其余全进右侧「更多」列表（可滚动，点一行即新建，`Esc` / `←` 回轮盘）。`Esc` 或点圆盘外取消，数字键 `1–5` 直选。右键菜单里的 New task in project 照旧直接新建终端。

**一次收拢任务再动手。** 头部的批量选择按钮把列表切进选择模式：筛选标签让位给「已选 N / 归档 / 删除 / 全选 / 反选 / 取消」。每一行把最前面的折叠三角换成勾选框（那一格本来就留着，标题不会移位），点行内任意位置即切换，⇧ 点击从锚点连选，按住拖过若干行会画出选择带。集合可以跨项目，文件夹头显示 全选 / 半选 和一个 ✓N 角标；归档照旧留下「已归档」记录，删除只问一次并说明里面有几个正在跑。

**搜侧边栏（⌘F / ⌘⇧F）。** 键盘在侧边栏时（刚点过某一行、或点过输入框），`⌘F` 搜的是你当前所在的文件夹：它的任务和侧边任务，输入框下多一枚「仅：<文件夹>」chip，点里面的「搜索全部」就放开到所有文件夹。键盘在终端时 `⌘F` 保留原职 —— 终端自己的查找条 —— 菜单里那一行也会跟着改标题，不会承诺错的那一个。`⌘⇧F` 永远搜全部文件夹。点过某一行之后，不用任何快捷键，直接打字就进入文件夹搜索：按键被吞下再回放进输入框，所以绝不会漏进 shell；点一下终端就退出这个状态。`↑↓` 走结果，`Enter` 打开光标所在行（只命中文件夹名时退回到文件夹本身）并退出搜索，`Esc` 清空关键字，再按一次离开输入框。归档记录不参与结果，与任务树一致。

**按住 ⌘，看按键落在哪一行。** 按住 170ms 之后（顺手按一下 ⌘C 不会闪）每一行都亮出自己的快捷键：当前文件夹里看得见的任务编号 `⌘1…⌘9`，文件夹按列表自身的顺序编号 `⌥⌘1…⌥⌘9`，菜单里的编号和屏幕上是同一套。只有真正画出来的行才有号 —— 折在「更多 N」后面的行既没有号也跳不到，搜索会把两边一起收窄到屏幕上剩下的那些。因此 `⌘1…⌘9` 从标签页切换让给了任务行：标签页留在 `⌃⇥` / `⌃⇧⇥` 和 View 菜单里。文件夹用 ⌥⌘ 而不是 ⌘⇧，因为 `⌘⇧3/4/5` 是 macOS 自己的截图键，根本到不了应用。

**电路动效按紧急程度分清轻重。** 每条任务行都连着所属项目卡片：未读结果、待审批、待输入、运行中、失败各有自己的粒子形状、节奏与速度，配一道任务扫光和文件夹外缘流光；同一套节拍调度驱动连线与行扫光，整张列表像一块电路一起呼吸。设置里可挑粒子流动、任务扫光与流动速度（缓慢 / 标准 / 快速）的样式，侧栏顶部还有省电静态模式；开启「减弱动态效果」后所有动画都停住，但状态颜色与标记照常可读。想逐个对比效果，可打开[最新交互原型](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)。

![侧边栏任务流与扫光 / 粒子效果对照（交互原型）](img/preview-circuit-flow.png)

![浅色主题下的侧栏、分屏与文件面板（交互原型）](img/preview-hero-light.png)

**分屏、多窗口、来回搬东西。** 每个 pane 都有独立 tab 栏和当前 tab，用 tab 栏右侧两个按钮或 ⌘D / ⌘⇧D 就能向右 / 向下分屏。⌘R 重命名 tab、⌘⇧R 重命名项目。`⌘⇧N` 打开新窗口。tab 可以拖动排序、跨 pane 移动、拖到侧边栏里的另一个项目上，也能拖进另一个窗口 —— 实时会话整体带过去，scrollback 和正在跑的进程都在。重启后状态自动恢复，每个打开的窗口都会还原，位置和大小也回到你离开时的样子。把任意文件夹打开成新项目：从 Finder 拖到侧边栏，或者按 ⌘O（打开已有文件夹、新建文件夹，或从 Git 克隆）。按 `⌘⇧E` 把当前 pane 放大占满再按一次还原 —— 其他 pane 滑出视野但进程还在跑。

**让 workspace 一眼可分。** 右键任意 workspace 给它一个颜色 —— 七个预设，或者 **Custom Tag…** 自己选颜色、起个名字。它会在行的左边缘画一条竖条，再点一次当前颜色就取消。标签也会带到 agent 面板里，于是同一个项目的所有 agent 在那个按「谁最需要你」排序的列表里自然聚成一组（可以在 Settings → Appearance 里关掉）。hover 一个 workspace 会显示它的标题、`#标签`、正在跑哪些 agent，以及它在哪。

**一键启动各种 agent。** `+` 菜单里选一个,agent 会在第一个 prompt 出现前启动。十五个 agent 全都能跨 YguangbxiuCli 重启自动 resume,用的是每个 CLI 自己的 session ID,关掉 tab 再打开能从离开的地方接上。

| Agent | 命令 | 等你处理 | 工具 pill | 会话历史 |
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

**等你处理**：agent 停下来需要你回应时，行首那圈线型立刻切到「等你」的状态，包括在等你批准某个工具；Grok Build 和 Kiro CLI 没有这个信号，所以它们的外圈只报运行中和已结束。**工具 pill**:在 pane 底部状态栏显示当前正在跑的工具。**会话历史**:标出哪些 agent 的历史对话能在 agent 面板的历史页里翻阅和恢复——见下文。用不上的 agent 可以在 Settings → Agents 里隐藏。

**也可以自己加 agent。** 列表里没有的自己加：Settings → Agents 里填个名字和一条命令，它就会出现在 `+` 菜单里，像任何 tab 一样启动。再挑一个内置 agent 作为基础，它还会连那个 agent 的启动程序、图标和活动状态一起继承——侧边栏那枚标记是内置 agent 的 wrapper 报上来的，所以只填一条裸命令能跑，但外圈永远不变。两种配置都能传自己的 logo（PNG / JPEG / SVG，建议 64×64），tab、侧边栏、agent 面板、Quick Open 里都会用上。基于 Claude 的还能带自己的环境变量，镜像或代理端点因此可以做成一个真正的 agent，而不是一条 shell alias。

**Git worktree。** 右键任意 git workspace → "Create Worktree…",在新 branch 上(或 checkout 已有 branch)起一个 worktree。Worktree 在 sidebar 里缩进显示在源 repo 下面,有自己的 tab + agent —— 让 Claude 在 feature branch 上跑活,不打扰 main 上正在跑的进程。命令行 `git worktree add` 建的 worktree,用同一个面板里的 adopt 模式随时收进 sidebar;目录已经没了的条目会在启动时自动清理。

**SSH workspace。** File → New SSH Workspace…(或 ⌘P)创建一个"住"在远程机器上的 workspace:之后每个新 tab、分屏、重启恢复的 tab 都自动重连同一台主机。开 agent tab 时 agent 直接在远端启动 —— 远端自己的 shell 配置加载完才启动,nvm 装的工具都找得到。往里粘贴本地文件或截图时,YguangbxiuCli 先上传再粘贴远端路径,对面的 agent 才真的打得开。同一主机的连接是共享的:后续 tab 秒连,密码登录的主机也全程可用,包括粘贴上传。

**防睡眠(keep-awake)。** agent 干活时 Mac 不会睡过去。顶部一颗会呼吸的指示灯,点击在三档间循环:Off;Auto —— agent 干活或 SSH 连接期间保持清醒,合盖也不睡(首次需一次管理员授权),活一干完就恢复正常作息;Always —— 看得见的 caffeinate,机器一直醒着直到你调回来。在 YguangbxiuCli 之外改了系统禁睡(`sudo pmset`、别的工具)也没关系,几秒内档位自动跟上,双向同步。

**最近项目。** YguangbxiuCli 自动记住你开过 workspace 的每个文件夹 —— 不用配置、不用手动添加。File → Open Recent 里直接选,或者 ⌘P 输项目名回车重开:关掉的项目会以「recent」条目出现。删掉的文件夹自动隐藏,worktree / SSH 目录不会混进列表。

**不碰鼠标就能切任务。** `⌥⌘P` 打开跨所有文件夹和窗口的任务切换器（MRU 顺序，当前任务置顶、上一个预选，再按一次快捷键或 Tab 往下走，直接输入按标题 / 项目过滤）。`⌥⌘` 直接跳回上一个任务，连按就在最后两个任务之间来回切。`⌥⌘N` 按优先级走向下一个需要你的任务（等你回应 → 未读 → 失败 → 运行中 → 空闲），安静的一律跳过。所有应用级快捷键（包括这几个）都能在 设置 › 键盘快捷键 里改键。

**右键选中 → "Ask <agent>"。** 在 terminal 里选中一段 error / 日志 / 文件路径,右键挑任意 agent,新 tab 一打开,selection 已经作为第一条 prompt 发出去了,直接开始回答 —— 不用 ⌘C / ⌘V 来回切。

**把终端输出引用进下一条消息（⌘⇧C）。** 选中报错、日志块、路径 —— 浮出 Quote / Copy 条，每次截取变成输入框上方的一枚 chip：各自带补充说明、各自的投递方式（内联，超过 900 字节改用一次性 `@…` 文件）和最终载荷预览，随下一条 prompt 一起发出。第二框拖选照常工作；独占鼠标的整屏程序退而引用光标上方约 30 行。

**快速打开(⌘P)。** 一个浮动面板模糊搜索所有 window 的 workspaces、tabs、agents、Terminal presets 和最近项目。输入关键字筛选,↑↓ 选,Enter 跳过去或者新开一个。⌘P 或顶部 chrome 上的 search pill 都能触发。

**常用命令。** 把反复手打的命令存起来 —— `git pull --rebase`、`pnpm dev`、一长串 `kubectl port-forward`。任务右键、标签右键、上次命令条的 ☆、⌘P 里搜不到时的那一行，或 设置 › 常用命令，都能存。它们会出现在 ⌘P 顶部的「常用命令」组、任务右键的五条快捷区，以及终端自身的右键菜单里（与「另存为常用命令」配对，用来把命令取回输入行）；`⌘⇧P`（或侧栏底部的终端图标）按作用域分组列出整个命令架。选中一条只会把它填进 shell 输入行，回车仍由你按。命令里写 `{{branch}}`，选中时会先弹一张小表单填值（带建议值和实时预览），拼好后才落到输入行；写成 `{{branch:main}}` 会预填 `main`，表单里的「记住这次填的值」可按命令保存上次填的值。终端右键有选区时也能直接存成常用命令。可按文件夹或全局保存，同一 git 仓库的各个 worktree 之间共享；设置页的「导出… / 导入…」可在设备间搬运命令架。数据存在 Application Support 的 `commands.json`。

**重放任务的上一条命令——终端正忙也能来。** 任务右键菜单带着它上一条命令；重放把命令填进输入行就停下，运行与否仍由你定。前台还在跑时，确认框会给出**停止并重放**：先发停止信号，终端一回到提示符就自动执行重放；万一前台没停下来，重放退回队列等下一个提示符，而不是砸进正在运行的程序。

**文件面板。** 项目文件在中间列的 Files / Git tab 区域打开：点侧栏文件夹头展开 / 收起任务树，点箭头右侧的文件夹砖块在中间打开该项目的 Files 页（显示中砖块提亮，在 Files 再点一次回终端，在 Git 点它切回 Files；`⌃⌘E` 共用这一开关）—— 左侧栏始终是任务列表。完整视图是三张卡片：可拖拽宽度的文件树卡、预览卡和可关闭的目录列。树头有折叠 / 展开全部文件夹、**在文件树中定位**（`scope`）、Show in Finder、Open in IDE、复制路径；搜索框对文件名模糊匹配并搜内容（首个命中行 + 片段），尾部嵌一枚「文档」胶囊，只保留 Markdown / HTML。文件夹默认全折叠，搜索命中和「定位」会展开祖先。树头的树形 / 平铺切换钮（与 Git 更改树共用）会把列表摊平成按文件名排序、右侧带相对路径的平铺列表；被 `.gitignore` 忽略的文件默认隐藏，点树头的斜杠眼睛钮即可显示。双击用默认程序打开文件，右键有 在访达中显示 / 拷贝路径 / 把路径插入终端，文件或文件夹照样能拖进终端插入转义路径。改动过的文件保留 `+X −Y` 行数（折叠文件夹汇总子树）；根目录固定为项目自己的文件夹（`worktreePath ?? rootDirectory`），磁盘变动实时刷新。预览覆盖图片、Markdown（块渲染 + 标题目录）、HTML（本地 WKWebView + 标题目录）、JSON（两空格美化着色）与源码 / 纯文本：`源代码 | 预览` 切换模式，`⌘S` 原子写回，未保存时预览头和树行显示 `*`，切换文件会询问 保存 / 放弃 / 取消；超过 512 KB、二进制与非 UTF-8 文件只读。目录是仓库的项目行还会带 `⎇ 分支` 标记（有未提交改动时多一个琥珀圆点），点它直接进 Git 面板。

**Git 面板（⌘⇧G）。** 顶栏 `文件 | Git n` 分段把文件视图换成项目的 Git 工作区；刷新按钮（`⌘R`）重读状态 / 分支 / 差异。分支行是 `⎇ main → origin/main ✓` 胶囊 + 拉取 / 推送（有 `✓` 表示已同步，栏宽不足 344pt 时按钮只留图标和计数），点胶囊在行下方就地展开可搜索的分支列表，宽度收在本卡内并分本地 / 远程 / Worktree 三段（本地默认展开、其余折叠，搜索时全部展开并统一过滤）：点行切换、悬停行内合并、右键可重命名 / 复制 / 删除 / 合并 / 变基（远程行为切换 / 合并 / 删除），底部是新建分支与 Worktree 入口；Esc 依次退回：清搜索 → 收列表 → 关确认 → 回文件页。左卡有「历史 / 更改」两个页签，默认打开历史：提交列表带 sha、标题、作者、相对时间、ref 标签与合并节点的泳道图，支持全部字段 / 仅作者搜索、按需加载更多，选中提交后右侧显示该提交的文件差异，并可复制 SHA / 在此创建分支 / 挑拣（cherry-pick）/ 还原。更改页签把已跟踪与未跟踪改动分开，可搜索筛选，也能像文件树一样切换树形 / 平铺。变更树默认只显示目录 `+/-` 汇总：点行预览该文件差异、勾选决定提交范围，头部整行可一键展开 / 收起全部（`⌘E`，最左复选框仍负责全选）。变更卡底部内嵌提交区，只提交所选路径（`⌘↵`）或提交并推送（`⇧⌘↵`）；差异卡解析 `git diff HEAD`（未跟踪文件按新增展示），带旧 / 新行号与增删底色。工作区干净时只留一张空态卡，给拉取 / 推送 / 刷新入口。护栏确认就地展开在触发处：落后时先拉取再推送、脏工作区切换 / 新建分支先暂存、合并 / 变基冲突自动中止 —— 不会把工作区留在冲突中间。

**输入顺手。** 选中即复制：在终端里选中文本，松开鼠标那一刻就已经进了系统剪贴板，不用再按 ⌘C——不管本机 Ghostty 配置怎么写，每台机器都生效（可在 Settings → General → Clipboard 里关掉）。按住 ⌘ 点击 `/path/file.swift:42` 这样的本地文件路径，就能用指定的编辑器打开；网页链接也能指定浏览器（Settings → General → Open With）。在 zsh 提示行点哪儿光标就跳哪儿(不用按 modifier,跟 ghostty.app 一致)。从 Finder 把文件或文件夹拖到任意 pane,绝对路径会自动 escape 后插到光标位置。 按住 ⌘ 悬停任意 URL(或 OSC 8 超链接),角标会先揭示真实指向再让你点。鼠标中键即粘贴。想把 Option 当 Alt/Meta 用(zellij、Emacs 快捷键)?在 settings.json 里配 `macos-option-as-alt`(`true` / `"left"` / `"right"`),不配则保留 macOS 原生特殊字符输入。分屏时开启 `focus-follows-mouse`,鼠标滑到哪个 pane 键盘焦点就跟到哪;`mouse-hide-while-typing` 让指针在打字时自动隐藏。

**剪贴板与输入安全。** 粘贴的内容如果落地就可能执行(未受括号粘贴保护的多行文本),会先弹出带内容预览的确认框——从网页复制的带陷阱 `curl … | sh` 无法借 ⌘V 直接执行。远程程序通过 OSC 52 读你的剪贴板(tmux、SSH 里的 nvim)需要你先授权,`clipboard-write = ask` 同样把守写入。输入 sudo / ssh 密码时,YguangbxiuCli 持有 macOS 安全键盘输入,其他进程无法监听按键。

**Prompt composer (⌘⇧L)。** pane 底部升起一个聊天式输入框，让你安心写长的、多行的 prompt——不会手一抖回车就发出去。回车发给当前 agent（或 shell），Shift+回车换行，Esc 取消并保留草稿。⌘⇧L 或 pane 底部状态栏的 compose 按钮打开。

**每个任务的状态，写在行首那一枚标记上。** 侧边栏那一枚标记同时回答两件事：字形说是**谁**在跑，外面那圈说是**什么状态** —— 干活时是一段转动的弧，等你批准是虚线、等你输入是点线（批一下和答一句不是一回事，所以线型不同），完成是一条实线、失败时加粗一档，什么都还没发生时是极淡的虚线。线型和动效与颜色一起承载状态，所以开了减少动效、或者色觉不同的人，照样能读。还欠你一个回应的任务，边框会走一圈短线，数量由文件夹角标负责（只有一条未读时不写 `1` —— 边框已经指明是哪一行）。上一条命令非零退出时，tab 和文件夹头会转红；悬停可看到 `exit N · 12.4s`。上表标了工具 pill 的 agent 还会在 pane 底部状态栏显示当前正在跑的工具（Bash / Edit / Read 等）和已运行的时间 —— 点击 pill 看完整历史；失败的工具调用立刻变红。可在 Settings → Status Bar 里按 agent 单独开关这个 pill。

**zsh、bash、fish 都支持。** 手输 agent 识别、cwd 跟踪、状态栏插槽、一键启动 agent，在三种 shell 下表现一致——即使开着 Fig / Amazon Q / kiro 这类 shell 自动补全工具也照常工作。

**通知。** 你没在看的某个 tab 里 agent 开始等你处理、或那里命令失败时，YguangbxiuCli 会发一条 macOS 系统通知——每一类都能在 Settings → Notifications 里单独开关。顶栏还有个铃铛（⇧⌘I），把这些提醒跨窗口收进一个收件箱——谁在等你、什么失败了、什么跑完了——有没读的就亮红点。点一条直接跳到对应 tab；切到那个 tab，它的提醒会自己清掉。 终端程序也能自己发通知(OSC 9/777,`printf '\e]9;done\a'`):tab 不可见时弹横幅,无论如何都会进收件箱。终端响铃(`\a`)默认请求 Dock 注意;`bell-features` 可加系统提示音或自定义音频。

**Agent 面板。** 顶栏有个开关（跟左边栏一样，只有打开 / 收起两态）能拉出右侧边栏，把所有窗口里的 agent 一次性列出来，按谁最需要你排序：等你处理、失败、运行中、空闲。点任意一行直接跳到对应 tab。

**会话历史。** 把 agent 面板翻到第二页（底部的时钟图标），大部分内置 agent（见上表）的历史对话按最近排序全在这里——在 YguangbxiuCli 外面开的也算。按标题或项目搜索、按 agent 过滤或只看当前工作区（仅本地工作区——SSH 工作区的会话在远端），点一行就接着聊：YguangbxiuCli 会在那个对话原来的目录里开一个新 tab，用 agent 自己的会话 ID 把上下文完整恢复回来。自定义 agent 里的 **DSH TUI**（命令是 `dsh-tui` 或 `dst`）也在这页：直接只读 DSH 官方会话库 `~/.dsh/sessions`（`DSH_HOME` / `DSH_TUI_SESSION_ROOT` 覆盖同样生效），在外面 `dsh` 里开的对话同样列出，点一行用 `dsh-tui --resume <id>` 接着聊；会话正被别的 dsh-tui 占用时会直接提示，不会再开一个写同一份日志的 tab。悬停 DSH 行时出现的文档图标可在软件内打开**只读对话全文**：用户 / 助手消息（Markdown 排版）、可折叠的思考过程、工具调用及其参数与输出（失败标红、过长标明截断），底部还能一键「在 DSH 中继续」。项目的 DSH 历史对话还会**直接混入左侧该项目的任务列表**（未打开、未归档的那些）：点一行即用 `--resume` 开成真实任务，悬停可读全文或归档；归档只写软件自己的「已归档」（不动 DSH 数据，DSH 里仍可见），已归档里点恢复会重新打开为 DSH 任务。这些历史行与普通任务卡同一套排版（左侧状态圆环槽位、右侧时间列、第二行品牌图标 + agent 名），并同样受侧栏「最近 N 天」窗口约束，更早的收在「查看更早的记录」里；它们也计入文件夹的显示条数上限（默认 5 条，活任务优先占位，其余收进「更多 N 个任务」）。

**会话信息。** 把 agent 面板翻到第三页（底部的 ⓘ 图标），当前 tab 的一切都在这里：workspace、目录、远程主机、git 分支 / 仓库 / diff、Python venv、Node 版本、代理，一棵实时进程树带着 CPU、内存和监听端口，还有上一条完成的命令连同退出码和耗时（zsh / fish），以及终端标题。而且不只是看：悬停字段一键复制完整值，点端口直接在浏览器打开，右键进程可以复制 PID 或结束它，本地会话里失败的命令还会冒出 **Ask AI** 按钮——命令、退出码、目录原样递给你的 agent 新开一个 tab。折叠状态重启也记得，内容随操作实时更新；命令行只存在内存里，绝不写盘。

**菜单栏 Agent 概览。** macOS 菜单栏里可以显示一个 YguangbxiuCli 图标，只有存在未读结果时才带上数量。点开可一键全部标为已读，面板顶部并列「未读」「全部」两个 tab（默认只展示最近 7 天内有活动的任务，各自默认 5 条，其余收进「更多」），带项目路径并可直接跳转；菜单还提供 Open YguangbxiuCli、Settings、Keep Awake 三档切换和 Quit。时间范围可在面板底部或 Settings → General →「任务时间范围」调整；可在 Settings → General → `show-in-menu-bar` 中开关。

**定时任务。** 标题栏的时钟胶囊常驻显示下一次触发时间，执行失败或未执行时染红 / 琥珀并带待处理计数，点开是异常优先的面板（重试、编辑规则、忽略本次，以及最近执行与即将执行）。在文件夹右键菜单或 Settings → Scheduled Tasks 里建规则——每天 / 每周 / 仅一次、可选时区，目标可以是文件夹里新建任务或注入已有任务，内容支持 `{{date}}` / `{{time}}` 等变量与按键 token；默认「只填不跑」，自动提交需显式确认且会拦截高风险命令。规则保存在 `scheduled-tasks.json`，到点由 launchd 触发（应用内定时器兜底），每次执行都写入独立的「执行记录」窗口。

**在编辑器或终端里打开。** 顶栏一个分体按钮，把当前 tab 所在目录交给别的 app 打开。点图标用上次的 app 重新打开，点小箭头从你 Mac 上装了的所有支持 app 里选：VS Code · Cursor · Windsurf · Zed · Sublime Text · Antigravity · Trae · Kiro · Xcode · IntelliJ IDEA · PyCharm · WebStorm · Terminal · iTerm · Ghostty · Warp · Finder。可在 Settings → Open in 里排序或隐藏。

**工作区状态和环境一眼可见。** pane 底部状态栏显示 Git 仓库 + 分支 + diff（`N files +X −Y`）、Python venv、Node 版本、当前生效的代理（`https_proxy` / `http_proxy` / `all_proxy`），以及 SSH 到远程机器时登录的 `user@host`（在 Settings → General 里开启）。Agent 用 Bash 切分支也好,你在别的终端改了 git 状态也好,这里都会自动刷新。Node 版本和 Git 分支点一下就能切,仓库点开可以跳到 GitHub(GitLab / Bitbucket 也认)、复制仓库地址、或在 Finder 里打开,代理点开能看完整 `name=value` 并复制。

**SwiftUI 原生开发，简约风格。** Onest + JetBrains Mono 字体。自定义 About 面板、带快捷键提示的原生菜单,中日韩 IME 输入完整支持。

**Light + Dark 双主题。** Light 和 Dark 可以各选一套 terminal 配色，再单独选择 System / Light / Dark 外观模式。System 会实时跟随 macOS，同时切换 terminal 和整个窗口。50 多套内置配色中，「护眼」分组提供日间 5 款（纸月 / 晨雾 / 青釉 / 宣纸 / 晨曦）与夜间 5 款（暖炭 / 青黛 / 暮紫 / 松墨 / 浪墨），底色避开纯白纯黑、正文对比收在中段，终端与整个窗口共用同一套色板；其余包括 **Ghostty Dark**、Ayu、Catppuccin、Everforest、GitHub、Gruvbox、Material、Night Owl、Nord、Rosé Pine，以及 Codex Desktop 也在使用的其他开源主题；放在 `~/.config/ghostty/themes` 的自定义主题会按背景颜色自动出现在对应的 Light 或 Dark 下拉框。内置主题设置使用 `ygbx:` 命名空间，因此升级后也不会覆盖同名的 Ghostty 自定义主题。老用户升级时仍保留原本的 Default 行为：如果以前没有选过主题，YguangbxiuCli 会继续继承 Ghostty 配置，直到你主动修改 Appearance。 终端里的程序询问「现在是暗色吗」(nvim 的 background 自动检测、delta)会得到你当前 YguangbxiuCli 主题的答案;继承的 Ghostty 配置里 `theme = light:X,dark:Y` 条件主题也能正确解析。

**可配置。** Settings 面板（`⌘,`）还可以调字体、光标、背景透明度（搭配 liquid-glass 或数字 `background-blur`,任何 macOS 版本都能拥有传统毛玻璃）、默认新 tab 行为、Terminal 预设、agents、Open in 和 pane 底部状态栏。开启 `confirm-close-surface` 后,关闭有进程在跑的 tab 会先确认。外观修改会立即同步到所有已打开的窗口。

**更新自己送上门。** 应用每天向 GitHub 问一次，菜单里的 Check for Updates… 随时手动跑同一次检查。发现新版本时，Sparkle 的标准窗口说明改了什么、下载 DMG、校验 EdDSA 签名、替换应用并重启 —— 全程都要你确认，不会背着你装。第一个带 Sparkle 的版本仍需从下面的 DMG 手动装一次；从那以后升级是自动的，而且签名证书始终不变，你给过的隐私授权也不会因为升级再问一遍。

**深层链接。** 其他应用可以在 YguangbxiuCli 里重新打开一个 agent 会话：`ygbx-cli://resume?agent=<agent>&id=<会话id>[&cwd=<路径>]` 在会话已打开时直接跳到对应 tab，否则在会话自己的项目目录里新开一个 tab 恢复（`agent` 与 History 面板使用同一套 id：`claude-code`、`codex`、`copilot`、`cursor`、`opencode`、`kiro`、`gemini` 等）。可选的 `cwd` 让链接也能恢复超出会话扫描保留范围的更早会话。会话 id 严格校验，链接无法携带 prompt 或命令；被拒绝的链接会用弹窗说明原因。`cwd` 里的空格必须编码为 `%20`（`+` 不会被解码）。

**默认本地。** 不需要账号，不做遥测，没有云同步。YguangbxiuCli 的状态都留在本机。

**基于 libghostty。** 使用和 ghostty 同源的 GPU 终端渲染引擎，渲染跟随屏幕刷新率，在 120Hz / ProMotion 屏上滚动顺滑、不撕裂。

## CLI

`ygbx-cli` 让脚本和其他本地应用驱动正在运行的 YguangbxiuCli——开 tab 跑命令、恢复 agent 会话、查询 / 聚焦 / 关闭 tab：

```sh
ygbx-cli open --cwd ~/Github/vibex -e "npx @deepseek-ai/dsh web"   # 新 tab：cd 过去并执行命令
ygbx-cli open --cwd ~/Github/vibex --agent claude-code             # 新 tab 里启动一个 agent 模板
ygbx-cli open --agent claude-code                                  # 不给 --cwd：开在当前 workspace 所在目录
ygbx-cli open --agent preset-1                                     # Terminal 预设自带目录，可以不给 --cwd
ygbx-cli open -e "npm run dev" --title "dev server" --no-focus     # 命名 tab 并后台打开
ygbx-cli resume --agent codex --id <会话id>                        # 与 ygbx-cli://resume 深层链接同语义
ygbx-cli list --json                                               # 窗口 → workspace → tab 树，带 id
ygbx-cli focus --tab <session-uuid>                                # 把某个 tab 带到最前
ygbx-cli close --tab <session-uuid>                                # 遵循应用内的关闭确认规则
ygbx-cli rename --tab <session-uuid> --title <标题>                # 设置 tab 标题
ygbx-cli status                                                    # 版本与健康状态；未运行时退出码 1
```

除 `status` 外，每个命令都会在 YguangbxiuCli 未运行时先把它拉起。退出码 0 表示请求已受理；任何失败都在 stderr 打印一行原因。`--agent` 接受与 Settings → Agents 相同的模板 id（内置、自定义和 Terminal 预设）。`--cwd` 是可选的：不给时 tab 开在当前 workspace 所在目录，Terminal 预设则用它自带的固定目录——两种情况都可以传 `--cwd` 覆盖。`--title` 的优先级高于自动标题，效果与手动重命名 tab 完全一致；`--no-focus` 后台打开：YguangbxiuCli 不会被带到前台（包括由 CLI 拉起 YguangbxiuCli 的场景），你正在看的内容也不会被切走——tab 已经在后台跑起来了，想看的时候用 `focus` 把它带到前面。

二进制随 app 打包在 `YguangbxiuCli.app/Contents/MacOS/ygbx-cli`，YguangbxiuCli 每次启动还会把它刷新到稳定路径 `~/Library/Application Support/yguangbxiu-cli/bin/ygbx-cli` —— 外部工具建议指向后者：这个路径跨版本更新不变，而且 macOS Gatekeeper 会杀掉从 `/Applications` 内部 exec 的未公证辅助二进制，Application Support 的拷贝不受影响。想加进 PATH？做个 symlink：

```sh
ln -s ~/Library/Application Support/yguangbxiu-cli/bin/ygbx-cli /usr/local/bin/ygbx-cli
```

命令只经由 YguangbxiuCli 本地的、仅属主可访问的 socket 传递——`ygbx-cli://` URL 仍然无法携带命令。

## 安装

从 [Releases](https://github.com/yguangbxiu/yguangbxiu-cli/releases) 下载最新的 `.dmg`，打开后把 `YguangbxiuCli.app` 拖进 `Applications` 文件夹。

**第一次启动会被 Gatekeeper 拦下来**，因为每个构建都用仓库自己的固定证书签名，而不是 Apple Developer ID。这个签名是**故意固定**的 —— 只有它不变，装在机器上的副本才认得出自己的升级，你给过的隐私授权也不必每次发版重批 —— 但 macOS 从没见过这张证书，所以第一次启动照样被拒。你会看到 *"YguangbxiuCli cannot be opened because Apple cannot check it for malicious software"* 或者 *"is damaged and cannot be opened"* 这两类报错。下面三种方法任选一个即可：

<details>
<summary><b>方法 A —— 走系统设置 <i>(推荐)</i></b></summary>

1. 先双击一次 `YguangbxiuCli.app`，macOS 会弹警告，把警告窗口关掉。
2. 打开 **系统设置 → 隐私与安全性**，往下翻到 **安全性** 这一段。
3. 看到 *"YguangbxiuCli was blocked to protect your Mac"* 后，点旁边的 **Open Anyway**，输入密码。
4. 再双击一次 `YguangbxiuCli.app`，这次会有 **Open** 按钮，点它即可。
</details>

<details>
<summary><b>方法 B —— 终端一行命令</b></summary>

```sh
xattr -d com.apple.quarantine /Applications/YguangbxiuCli.app
```
</details>

<details>
<summary><b>方法 C —— 连 "Open Anyway" 按钮都没有</b></summary>

新版 Sequoia 有时对 macOS 完全认不出的 app（自签名、未公证）根本不显示 "Open Anyway" 按钮。这种情况下可以先打开旧版的 "Anywhere" 选项，再回去走方法 A：

```sh
sudo spctl --global-disable      # macOS 15+；老系统用 --master-disable
# 系统设置 → 隐私与安全性 → "Allow applications from" 选 Anywhere
# 双击 YguangbxiuCli.app，这次应该可以启动
sudo spctl --global-enable       # YguangbxiuCli 跑过一次之后，立刻把 Gatekeeper 打开
```

注意：这是**系统级开关**。关着的时候，macOS 会允许任何未签名 app 启动。YguangbxiuCli 跑过一次就把它重新打开；系统会单独记住已经信任过 YguangbxiuCli，以后不会再拦。
</details>

macOS **只拦第一次启动**。之后从 Spotlight、Dock、Finder 启动都跟普通 app 一样 —— 而且这也是你最后一次手动安装：之后的版本由应用自己的更新器送达，签名证书不变，也不用再批一遍权限。

## 从源码构建

需要 Xcode 26+ 和 macOS 14+（Sonoma，`@Observable` 的最低系统要求）。

```sh
./scripts/setup-libghostty.sh        # 一次性：把预编译的 libghostty xcframework 下到 Vendor/
./scripts/setup-sparkle.sh           # 一次性：下 Sparkle（更新引擎 + 发布用工具）
swift build
swift run                            # 开发模式直接跑
swift test                           # 1800+ 个单测
./scripts/bench.sh                   # 性能基准（release 构建，结果记录在 bench-history.jsonl）

./scripts/build-app.sh               # 产出 dist/YguangbxiuCli.app
./scripts/build-dmg.sh --build       # 产出 dist/YguangbxiuCli-vX.Y.Z.dmg
```

两个 setup 脚本都可以反复跑，`build-app.sh` 也会替你跑 —— 但 `Package.swift` 把这两个 framework 声明成 binary target，所以新克隆的仓库想直接 `swift build` / `swift test`，得先把它们下下来。`Vendor/` 和 `dist/` 都在 `.gitignore` 里。

## 自动出包

`.github/workflows/package.yml` 在 GitHub Actions 上跑的就是上面这套本地打包脚本：

- 推送到 `main`：跑测试、构建 `.app`，把 `YguangbxiuCli-vX.Y.Z.dmg`、`.sha256` 和 `appcast.xml` 作为 workflow artifact 挂到本次运行上。
- 推送 `vX.Y.Z` 标签，或在 Actions 里手动指定一个已有标签：同样构建，并把这两个文件**连同 `appcast.xml`** 发布到 [Releases](https://github.com/yguangbxiu/yguangbxiu-cli/releases)。那份 feed 就是已安装副本读取的东西，所以发布完还要把线上 appcast 下回来校验一遍，才算发完。

签名是流水线的一部分，不是本地细节：CI 导入仓库自己的固定证书，标签构建缺它就拒绝发布（ad-hoc 构建可以当 `main` 的 artifact，绝不当 release），并钉住证书的 leaf —— 同名但不对的证书会让构建失败；每条 appcast 记录用 EdDSA 私钥签名，生成的 feed 在发布前要对着它描述的那个 DMG 校验通过。两个凭据都不能轮换：证书决定 designated requirement 保持稳定，EdDSA 私钥是已安装副本验签的依据 —— 所以两份都做了备份，规则写在 [`docs/guides/自动更新-运维配置.md`](docs/guides/自动更新-运维配置.md)。

发版步骤：把 `Sources/YgbxKit/App/AppInfo.swift` 里的 `displayVersion` 改成新版本，在 `CHANGELOG.md` 里补一条 `## vX.Y.Z — YYYY-MM-DD` 记录，提交后执行：

```sh
git tag -a vX.Y.Z -m "Release vX.Y.Z"
git push origin vX.Y.Z
```

标签、`displayVersion` 和 CHANGELOG 标题三者不一致时，构建会在出包前失败。产物是自签名，首次启动照样走上面的 Gatekeeper 说明；Developer ID 签名与公证是后续单独的一步。

## Star 趋势

[![Star History Chart](https://api.star-history.com/chart?repos=yguangbxiu/yguangbxiu-cli&type=date&legend=top-left&sealed_token=ZX5h8laOXIE38b__FRNpP7ae52yRupThIRrcgidF7RI0OOzVcsKIo1iJ_iDp6UcMoxzNCL99N3RY__N7TFUszIgxzljBSBRRiAPYPt9QC9lKf7X3ShAQJg)](https://www.star-history.com/?type=date&repos=yguangbxiu%2FYguangbxiuCli)

## 许可证

MIT —— 见 [LICENSE](LICENSE)。打包进来的第三方资源保留各自的许可证，详见 [NOTICE.md](NOTICE.md)。
