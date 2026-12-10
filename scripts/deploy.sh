#!/usr/bin/env bash
#
# 一键：release 打包 → 装进 /Applications → 重启并打开。
#
#   ./scripts/deploy.sh                  # 全流程（编译 + 安装 + 重启 + 打开）
#   ./scripts/deploy.sh --no-build       # 不重新编译，只重装现有 dist + 重启
#   ./scripts/deploy.sh --dry-run        # 只报告将要做什么，不动任何东西
#   ./scripts/deploy.sh --yes            # 跳过重启前的 3 秒等待
#   ./scripts/deploy.sh -- --cwd ~/code  # `--` 之后透传给应用
#
# 流水线本体在 run.sh（编译 → 停旧实例 → 换包 → 打开），这里只固定「装进
# /Applications、打开那份」这一个选择。理由：dist 与 /Applications 两份包共用一个
# bundle id，只 open dist 的话，你从启动台/Spotlight 点开的可能还是旧代码。
#
# 无论软件当前是否开着，都会先停掉旧实例再打开新包：SIGTERM 让它把
# state.json 落盘（应用装了信号处理），3 秒内没退就 SIGKILL 兜底——部署
# 不会被一个卡住的实例挡住。代价是强杀那一刻最多丢 1 秒的终端输出。
# 停实例会结束旧窗口里的终端与 agent 会话。
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

case "${1:-}" in
    -h|--help)
        sed -n '3,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
        exit 0 ;;
esac

exec "$ROOT/scripts/run.sh" --install "$@"
