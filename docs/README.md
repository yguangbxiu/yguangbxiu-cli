# 文档与原型索引

仓库根目录只保留入口文件（三语 README、CHANGELOG、LICENSE、NOTICE）与源码目录；文档、原型、设计稿按用途分在 `docs/` 下。

## 目录结构

| 目录 | 用途 |
| --- | --- |
| `prototypes/` | 当前维护的交互原型，见 [prototypes/README.md](prototypes/README.md) |
| `guides/` | 现行有效的运维与发布配置文档 |
| `intro/` | 项目介绍展示页 |
| `design/` | 品牌与图标设计稿 |
| `research/` | 立项调研与二开路线规划（历史基线，功能现状以 `CHANGELOG.md` 与代码为准） |
| `archive/` | 已归档的原型、评审材料与旧截图，按日期 + 专题分目录，不再维护 |

## 现行文档

- [自动更新运维配置](guides/自动更新-运维配置.md) — Sparkle 凭据、签名、备份与不可变约束
- [性能与重构待办](2026-12-25-性能与重构待办.md) — 全库排查产出的独立立项项（主线程 IO、轮询降载、runGit 合并、旧契约退役）
- [架构与性能问题排查](2027-01-01-架构与性能问题排查.md) — 2027-01-01 全库只读排查，P0~P3 分级定位（侧栏派生数据重算、渲染路径同步 IO、HookServer 主线程阻塞、持久化主线程读改写等）；P0-1~P0-3、P1-1~P1-2、P2-1~P2-5、P2-8 已修复并附修复记录；第 8 节为后期排期待办清单
- [项目介绍页](intro/yguangbxiu-cli-intro.html) — 面向介绍场景的自包含 HTML
- [图标方案 10 款](design/branding-icons-10.html) — `YgbxMenuBarIcon.swift` 的视觉来源；现行应用图标采用火花提示符「比例再平衡」主推档（理念：终端智能体 + 灵感创造），矢量源 `branding/AppIcon.svg`，生成脚本 `scripts/render-app-icon.swift`
- [侧栏电路视觉调整 · 实现规格](design/2026-12-24-侧栏电路视觉调整实现规格.md) — 基准原型 `prototypes/sidebar-circuit-prototype.html` 的层次/配色/走线改动与 Swift 落点清单
- [虚拟工作区 · 需求与实现规格](design/2026-12-29-虚拟工作区需求与实现规格.md) — 对应原型 `prototypes/virtual-workspace-prototype.html`，含数据模型、state.json 兼容、Swift 落点、本地化文案与验收清单
- [启动 / 恢复加载链路分析与优化](design/2026-12-27-启动恢复加载链路分析与优化.md) — 冷启动时序、文件夹顺序与展开规则、加载粒度、性能/内存问题分级，延迟激活 / dsh 索引缓存 / 视图状态持久化落地方案，以及持续性能监测（内存/CPU/GPU + 节点归因 + 5 MB 上限日志，标题栏常驻读数 / 浮层面板 / 1h 详情趋势）

## 归档约定

`archive/` 下每个专题目录附一份 `README.md`，说明该目录的设计结论与代码落点；按 `YYYY-MM-DD-专题名` 命名。归档内容只作决策证据，改设计请到 `docs/prototypes/`。
