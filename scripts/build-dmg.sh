#!/usr/bin/env bash
# Build a distributable DMG from dist/yguangbxiu-cli.app — standard
# drag-to-Applications layout with /Applications symlink.
#
# Run scripts/build-app.sh first (or invoke this with --build to chain).
# The chained build passes --no-install: a DMG is packaging for *other*
# machines, it must not overwrite the copy this machine already runs.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="yguangbxiu-cli"

if [ "${1:-}" = "--build" ]; then
    ./scripts/build-app.sh --no-install
fi

APP="dist/${APP_NAME}.app"
[ -d "$APP" ] || {
    echo "build-dmg.sh: ${APP} not found. Run scripts/build-app.sh first (or pass --build)." >&2
    exit 1
}

VERSION="$(plutil -extract CFBundleShortVersionString raw "${APP}/Contents/Info.plist")"
DMG="dist/${APP_NAME}-v${VERSION}.dmg"
STAGING="dist/dmg-staging"

# dist/ 是构建产物目录，不是发布归档：旧版本 dmg 留在这里只会被当成多余副本
# （构建产物、废纸篓、/Applications 混在一起时更难分辨哪份是最新的）。
# 生成新包前清掉所有旧版本 dmg，只保留本次这一份。
for old in dist/"${APP_NAME}"-v*.dmg; do
    [ -e "$old" ] || continue
    [ "$old" = "$DMG" ] && continue
    echo "==> 删除旧版本 dmg：${old}"
    rm -f "$old"
done

echo "==> Staging ${APP} for DMG (v${VERSION})"
rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

echo "==> Creating ${DMG}"
# UDZO = zlib-compressed read-only — standard format for distribution.
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "$STAGING" \
    -ov \
    -format UDZO \
    "$DMG" >/dev/null

# Adhoc-sign the DMG itself so macOS doesn't flag the *file* as unsigned
# even before the user mounts it. Inner .app already has its own adhoc sig.
codesign --force --sign - "$DMG"

rm -rf "$STAGING"

SIZE="$(du -h "$DMG" | awk '{print $1}')"
echo ""
echo "✓ Built ${DMG} (${SIZE})"
echo "  open ${DMG}                # mount + see drag-to-install layout"
echo "  shasum -a 256 ${DMG}       # checksum for release notes"
