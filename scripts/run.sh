#!/usr/bin/env bash
#
# Build the .app and launch it — the one command for "I want to try my change".
#
#   ./scripts/run.sh                  # build (release) + relaunch the dist bundle
#   ./scripts/run.sh --install        # build + 装进 /Applications + 重启 + 打开
#   ./scripts/run.sh --no-build       # relaunch the existing bundle, no compile
#   ./scripts/run.sh --dry-run        # 只打印将要做什么，不动任何东西
#   ./scripts/run.sh --yes            # 跳过 3 秒等待（CI / 脚本里用）
#   ./scripts/run.sh -- --cwd ~/code  # anything after `--` is passed to the app
#
# Why a script instead of `open dist/...`:
#   • `open` on an already-running copy just brings the OLD process forward;
#     replacing the binary underneath a live app leaves the running instance
#     on deleted code. So the script stops the previous instance first.
#   • `swift run` would launch a bare executable: no bundle, no icon, no
#     LaunchServices identity, and the CLI/hook helpers can't find it. The
#     bundle is the only faithful way to run the product.
#
# Order matters: compile first, stop second, swap the bundle in third. The
# build takes ~40s and nothing touches the bundle on disk while it runs, so the
# window is only dark for the second it takes to replace and relaunch.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="yguangbxiu-cli"
DIST_APP="$ROOT/dist/${APP_NAME}.app"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
INSTALLED_APP="${INSTALL_DIR}/${APP_NAME}.app"

BUILD=1
INSTALL=0
ASSUME_YES=0
DRY_RUN=0
APP_ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --install) INSTALL=1; shift ;;
        --no-build|--skip-build) BUILD=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --yes|-y) ASSUME_YES=1; shift ;;
        --) shift; APP_ARGS=("$@"); break ;;
        -h|--help)
            sed -n '3,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "run.sh: unknown argument '$1' (try --help)" >&2; exit 2 ;;
    esac
done

if [ "$INSTALL" = "1" ]; then
    TARGET_APP="$INSTALLED_APP"
else
    TARGET_APP="$DIST_APP"
fi
TARGET_EXE="$TARGET_APP/Contents/MacOS/${APP_NAME}"

# Both copies carry the same bundle id, so leaving one running while opening
# the other means two processes fighting over one LaunchServices identity.
STOP_EXES=("$TARGET_EXE")
if [ "$INSTALL" = "1" ]; then
    STOP_EXES+=("$DIST_APP/Contents/MacOS/${APP_NAME}")
fi

running_pids() {
    pgrep -f "$1" 2>/dev/null | tr '\n' ' ' || true
}

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

# ── 0. Dry run ───────────────────────────────────────────────────────────────
if [ "$DRY_RUN" = "1" ]; then
    say "dry run：只报告，不改动"
    saw_running=0
    for exe in "${STOP_EXES[@]}"; do
        pids="$(running_pids "$exe")"
        [ -n "$pids" ] || continue
        saw_running=1
        echo "    将停止：$pids"
        echo "            （${exe}）"
        echo "            其中的终端与 agent 会话会一起结束"
    done
    [ "$saw_running" = "1" ] || echo "    没有正在运行的实例"
    if [ "$BUILD" = "1" ]; then
        echo "    将编译：scripts/build-app.sh --no-install（产出 dist/${APP_NAME}.app）"
    else
        echo "    跳过编译（--no-build），复用现有 dist/${APP_NAME}.app"
    fi
    if [ "$INSTALL" = "1" ]; then
        echo "    将安装：$INSTALLED_APP"
    else
        echo "    不安装（未指定 --install），只产出 dist"
    fi
    echo "    将打开：$TARGET_APP"
    exit 0
fi

# ── 1. Build (compile + assemble dist; the installed bundle is untouched) ────
if [ "$BUILD" = "1" ]; then
    LOG="$(mktemp -t yguangbxiu-run)"
    trap 'rm -f "$LOG"' EXIT
    # pipefail is on, so a failed build fails this pipeline; tee still lets the
    # user watch progress and lets us grep the failure afterwards.
    if ! "$ROOT/scripts/build-app.sh" --no-install 2>&1 | tee "$LOG"; then
        if grep -q "sandbox_apply" "$LOG"; then
            cat >&2 <<'HINT'

Hint: SwiftPM couldn't apply its own sandbox (containers / some CI runners
forbid sandbox_apply outright). Re-run with:

    SWIFTPM_DISABLE_SANDBOX=1 ./scripts/run.sh

HINT
        fi
        # Nothing has been stopped yet, so the old copy is still there — say so
        # instead of leaving the user staring at a failed script.
        [ -d "$TARGET_APP" ] && echo "    旧包未改动，仍可运行：open \"$TARGET_APP\"" >&2
        exit 1
    fi
fi

[ -d "$DIST_APP" ] || { echo "run.sh: $DIST_APP is missing — build it first" >&2; exit 1; }

# ── 2. Stop the previous instance ────────────────────────────────────────────
# SIGTERM, not SIGKILL: the app flushes state.json and tears its PTYs down on
# the way out. A kill -9 here would leave a stale state and orphaned shells.
STOPPED=0
for exe in "${STOP_EXES[@]}"; do
    pids="$(running_pids "$exe")"
    [ -n "$pids" ] || continue
    if [ "$STOPPED" = "0" ]; then
        say "停止正在运行的实例（其中的终端/agent 会话会结束）"
        # A visible grace period rather than a prompt: still one keystroke-free
        # command, but Ctrl-C works if this fired at the wrong moment.
        if [ "$ASSUME_YES" = "0" ] && [ -t 0 ]; then
            echo "    3 秒后继续（Ctrl-C 可取消）…"
            sleep 3
        fi
    fi
    STOPPED=1
    pkill -f "$exe" 2>/dev/null || true
    for _ in $(seq 1 30); do
        pgrep -f "$exe" >/dev/null 2>&1 || break
        sleep 0.1
    done
    if pgrep -f "$exe" >/dev/null 2>&1; then
        echo "run.sh: the old instance didn't quit after 3s — quit it manually" >&2
        exit 1
    fi
done

# ── 3. Install (ditto + signature check + LaunchServices registration) ───────
if [ "$INSTALL" = "1" ]; then
    say "安装到 ${INSTALLED_APP}"
    "$ROOT/scripts/build-app.sh" --install-only
fi

# ── 4. Launch ────────────────────────────────────────────────────────────────
say "启动 ${TARGET_APP}"
if [ ${#APP_ARGS[@]} -gt 0 ]; then
    open "$TARGET_APP" --args "${APP_ARGS[@]}"
else
    open "$TARGET_APP"
fi
