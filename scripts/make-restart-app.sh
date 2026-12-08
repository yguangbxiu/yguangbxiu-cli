#!/usr/bin/env bash
#
# 编译「一键重启」图形外壳到 dist/重启 yguangbxiu-cli.app。
#
# 为什么单独一步：dist/ 是构建产物（也在 .gitignore 里），换个 clone 就没有
# 这个 .app 了；源文件 scripts/restart-app.applescript 才是可版本化的那一半。
# 重装/换机器后跑一次本脚本即可（build-app.sh 之后再跑，好借用产品图标）。
#
#   ./scripts/make-restart-app.sh

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="重启 yguangbxiu-cli"
OUT="$ROOT/dist/$NAME.app"
SOURCE="$ROOT/scripts/restart-app.applescript"
PRODUCT_ICON="$ROOT/dist/yguangbxiu-cli.app/Contents/Resources/AppIcon.icns"

[ -f "$SOURCE" ] || { echo "make-restart-app.sh: 缺少 $SOURCE" >&2; exit 1; }

mkdir -p "$ROOT/dist"
rm -rf "$OUT"
osacompile -o "$OUT" "$SOURCE"

# 借用产品图标，Dock / Finder 里一眼能认出来；产品包还没构建时跳过。
if [ -f "$PRODUCT_ICON" ]; then
    cp "$PRODUCT_ICON" "$OUT/Contents/Resources/applet.icns"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile applet" "$OUT/Contents/Info.plist" >/dev/null 2>&1 || true
fi

# osacompile 不给 CFBundleIdentifier，而系统通知（display notification）是按
# bundle id 归档的 —— 没有它通知会被静默丢掉，这里补上；顺手把显示名改成人话。
PLIST="$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.yguangbxiu.cli.restart" "$PLIST" >/dev/null 2>&1 \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string com.yguangbxiu.cli.restart" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $NAME" "$PLIST" >/dev/null 2>&1 \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleName string $NAME" "$PLIST"

# 本地构建的 app 也走 ad-hoc 签名：和 build-app.sh 同一条口径，避免新版 macOS
# 对未签名 bundle 的启动拦截。
codesign --force --deep --sign - "$OUT" >/dev/null 2>&1 || true
touch "$OUT"

echo "built: $OUT"
