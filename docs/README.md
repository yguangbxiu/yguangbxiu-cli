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
- [项目介绍页](intro/yguangbxiu-cli-intro.html) — 面向介绍场景的自包含 HTML
- [图标方案 10 款](design/branding-icons-10.html) — `YgbxMenuBarIcon.swift` 的视觉来源；现行应用图标采用火花提示符「比例再平衡」主推档（理念：终端智能体 + 灵感创造），矢量源 `branding/AppIcon.svg`，生成脚本 `scripts/render-app-icon.swift`
- [侧栏电路视觉调整 · 实现规格](design/2026-12-24-侧栏电路视觉调整实现规格.md) — 基准原型 `prototypes/sidebar-circuit-prototype.html` 的层次/配色/走线改动与 Swift 落点清单

## 归档约定

`archive/` 下每个专题目录附一份 `README.md`，说明该目录的设计结论与代码落点；按 `YYYY-MM-DD-专题名` 命名。归档内容只作决策证据，改设计请到 `docs/prototypes/`。
