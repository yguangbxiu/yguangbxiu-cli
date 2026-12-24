#!/usr/bin/env bash
# Build a distributable DMG from dist/YguangbxiuCli.app — standard
# drag-to-Applications layout with /Applications symlink.
#
# Run scripts/build-app.sh first (or invoke this with --build to chain).
# The chained build passes --no-install: a DMG is packaging for *other*
# machines, it must not overwrite the copy this machine already runs.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="YguangbxiuCli"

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

# dist/ 是构建产物目录，不是发布归档：旧版本 dmg / 校验文件 / 发布说明留在这里
# 只会被当成多余副本（历史版本已归档在 GitHub Release 和 workflow artifact）。
# 生成新包前清掉所有旧版本产物，只保留本次这一份；dist/ 里手动放的预览图、
# 备份 .app 等不属版本产物，不动。
for old in dist/*.dmg dist/*.dmg.sha256 dist/release-notes-v*.md dist/release-body-v*.md; do
    [ -e "$old" ] || continue
    case "$(basename "$old")" in
        "${APP_NAME}-v${VERSION}.dmg"|"${APP_NAME}-v${VERSION}.dmg.sha256") continue ;;
    esac
    echo "==> 删除旧版本产物：${old}"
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

(cd dist && shasum -a 256 "${DMG##*/}" > "${DMG##*/}.sha256")

SIZE="$(du -h "$DMG" | awk '{print $1}')"
echo ""
echo "✓ Built ${DMG} (${SIZE})"
echo "  open ${DMG}                # mount + see drag-to-install layout"
echo "  cat ${DMG}.sha256          # checksum for release notes"
