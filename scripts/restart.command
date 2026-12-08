#!/usr/bin/env bash
#
# 一键：停止旧实例 → release 打包 → 打开新包。
#
# 用法（任选一种）：
#   双击 dist/「重启 yguangbxiu-cli.app」   ← 推荐，不弹终端窗口
#   ./scripts/restart.command               # 打包 + 重启 + 打开（终端里看输出）
#   ./scripts/restart.command --no-build    # 只重启，不重新编译
#   ./scripts/restart.command --dry-run     # 只打印将要做什么，不动任何东西
#   ./scripts/restart.command --install     # 装进 /Applications，重启后打开那份
#   ./scripts/restart.command -- --cwd ~/x  # `--` 之后透传给应用
#
# 和 scripts/run.sh 的分工：run.sh 是管道本体（停旧进程 → 构建 → open），
# 这个文件负责「双击/外壳可用」的那层：补 Finder 与应用外壳里缺失的 PATH、
# 把日志落到固定位置、SwiftPM 沙箱不可用时自动重试一次。
#
# 停下来用 SIGTERM 而不是 -9：旧实例要先把 state.json 落盘、把 PTY 回收，
# 强杀会留下脏状态和孤儿 shell。同理，重启会结束旧窗口里正在跑的终端和
# agent 会话 —— 这是这个脚本唯一有破坏性的地方，所以先把它说清楚。
#
# 注意：本机 /bin/bash 是 3.2，`set -u` 遇到空数组会直接退出（曾经就是
# 这么炸的），所以这里不开 nounset，数组一律先用 ${#arr[@]} 判长度。

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="yguangbxiu-cli"
APP="$ROOT/dist/$APP_NAME.app"
EXE="$APP/Contents/MacOS/$APP_NAME"
RUN="$ROOT/scripts/run.sh"

# 双击 / do shell script 起来时 PATH 往往只有 /usr/bin:/bin:/usr/sbin:/sbin。
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

# 日志固定在一个地方：失败时那句「日志在哪」就是它，图形外壳读的也是它。
LOG_DIR="$HOME/Library/Logs/yguangbxiu-cli"
LOG="$LOG_DIR/restart.log"

DRY_RUN=0
PASSTHRU=()
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        *) PASSTHRU+=("$arg") ;;
    esac
done

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m==>\033[0m %s\n' "$*"; }

# RESTART_UI=1 是图形外壳调的：没有 tty、也没有窗口可留，不要等按键。
pause_if_in_terminal() {
    if [ "${RESTART_UI:-0}" != "1" ] && [ -t 0 ]; then
        echo
        read -n 1 -s -r -p "按任意键关闭窗口…" || true
        echo
    fi
}

# 没有终端窗口可看（图形外壳调起）时，失败必须自己"说出来"：弹一个系统对话框，
# 里面放日志尾巴。文本走临时文件，避免把中文/引号塞进 AppleScript 字符串。
show_failure_alert() {
    local rc=$1
    local msg_file="$LOG_DIR/last-failure.txt"
    {
        echo "退出码 $rc · 日志：$LOG"
        echo
        tail -n 8 "$LOG" 2>/dev/null
    } > "$msg_file" 2>/dev/null || return 0
    osascript -e "display alert \"一键重启失败\" message (read (POSIX file \"$msg_file\") as «class utf8») as critical" >/dev/null 2>&1 || true
}

fail() {
    local rc=$1
    warn "失败（退出码 $rc）"
    echo "    完整日志：$LOG"
    # 旧实例已经被停了；构建失败时绝不能让人对着一个空桌面。build-app.sh 是先
    # 编译成功才 rm -rf 包的，所以这里包通常还在，直接把它开回来。
    if [ -n "$OLD_PIDS" ] && [ -d "$APP" ]; then
        warn "构建失败，先把还在的旧包打开：$APP"
        open "$APP" 2>/dev/null || true
    fi
    if [ "${RESTART_UI:-0}" = "1" ]; then
        show_failure_alert "$rc"
    else
        pause_if_in_terminal
    fi
    exit "$rc"
}

OLD_PIDS="$(pgrep -f "$EXE" 2>/dev/null | tr '\n' ' ' || true)"
BUILD_MTIME="$(date -r "$EXE" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 未知)"

if [ "$DRY_RUN" = "1" ]; then
    say "dry run：只报告，不改动"
    if [ -n "$OLD_PIDS" ]; then
        echo "    将停止的旧实例：$OLD_PIDS"
        echo "    （其中的终端与 agent 会话会一起结束）"
    else
        echo "    没有正在运行的实例"
    fi
    if [ -d "$APP" ]; then
        echo "    现有包：$APP"
        echo "    打包产物 mtime：$BUILD_MTIME"
    else
        echo "    现有包：不存在（首次运行会先构建）"
    fi
    echo "    将执行：$RUN ${PASSTHRU[*]:-}"
    OPEN_APP="$APP"
    case " ${PASSTHRU[*]:-} " in
        *" --install "*) OPEN_APP="${INSTALL_DIR:-/Applications}/$APP_NAME.app" ;;
    esac
    echo "    完成后打开：$OPEN_APP"
    exit 0
fi

# 图形外壳里看不到终端；清屏 + 抬头只服务「真在终端里跑」的那条路。
if [ "${RESTART_UI:-0}" != "1" ]; then
    printf '\033[2J\033[H'
fi

mkdir -p "$LOG_DIR" 2>/dev/null || true
: > "$LOG" 2>/dev/null || LOG="/tmp/yguangbxiu-restart.log"

say "打包（release）并重启 $APP_NAME"
if [ -n "$OLD_PIDS" ]; then
    warn "先停止旧实例 $OLD_PIDS —— 里面的终端与 agent 会话会一起结束"
    say "旧包构建于 $BUILD_MTIME"
fi

START_TS="$(date +%s)"

# 空数组不能直接展开（bash 3.2 下 "${arr[@]}" 会报 unbound），所以分两条路走。
if [ ${#PASSTHRU[@]} -gt 0 ]; then
    "$RUN" "${PASSTHRU[@]}" 2>&1 | tee -a "$LOG"
else
    "$RUN" 2>&1 | tee -a "$LOG"
fi
RC="${PIPESTATUS[0]}"

# 容器 / 某些 macOS 配置会禁掉 SwiftPM 自己的 sandbox-exec；run.sh 只在日志里
# 给提示，这里直接替用户重试一次，双击场景不用再去读报错。
if [ "$RC" -ne 0 ] && grep -q "sandbox_apply" "$LOG"; then
    warn "SwiftPM 沙箱不可用，自动改用 --disable-sandbox 重试"
    if [ ${#PASSTHRU[@]} -gt 0 ]; then
        SWIFTPM_DISABLE_SANDBOX=1 "$RUN" "${PASSTHRU[@]}" 2>&1 | tee -a "$LOG"
    else
        SWIFTPM_DISABLE_SANDBOX=1 "$RUN" 2>&1 | tee -a "$LOG"
    fi
    RC="${PIPESTATUS[0]}"
fi

[ -d "$APP" ] || fail "${RC:-1}"
[ "$RC" -eq 0 ] || fail "$RC"

NEW_MTIME="$(date -r "$EXE" '+%H:%M:%S' 2>/dev/null || echo 未知)"
say "已启动：$NEW_MTIME 构建的包，用时 $(( $(date +%s) - START_TS ))s"
echo "    日志：$LOG"
# 图形外壳已经把窗口交出去了，这里补一条通知当作"构建成功"的回执。
if [ "${RESTART_UI:-0}" = "1" ]; then
    osascript -e "display notification \"已重启，用的是 $NEW_MTIME 构建的包\" with title \"yguangbxiu-cli\"" >/dev/null 2>&1 || true
fi
exit 0
