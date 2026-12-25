#!/usr/bin/env bash
# Build YguangbxiuCli as a real macOS .app bundle (no Xcode project required).
#
# What this does:
#   1. swift build -c release
#   2. Assemble dist/Ygbx.app/Contents/{MacOS,Resources,Info.plist,PkgInfo}
#   3. Copy Ygbx + YgbxHook binaries + the SPM resource bundle into MacOS/
#      (Bundle.module looks next to the executable, which is why fonts +
#      icons live alongside the binary, not under Resources/)
#   4. Generate Info.plist with CFBundleShortVersionString sourced from
#      Sources/YgbxKit/App/AppInfo.swift's displayVersion — single source
#      of truth, no manual sync
#   5. Codesign with the shared local dev certificate (see the block near
#      the end) so TCC keeps its identity across rebuilds
#   6. Install the bundle into /Applications so the system treats it as a
#      real app: Spotlight, Launchpad, Dock, `open -b`, and third-party
#      launchers all resolve apps by application directory, not by "some
#      folder someone remembers". A bundle left in dist/ is a build
#      artifact — nothing outside this repo knows how to find it.
#      Installing also removes stale bundles (interrupted staging dirs and
#      the previous installed copy) so only one current version remains.
#
# Output: dist/YguangbxiuCli.app (build) + /Applications/YguangbxiuCli.app
# (install). `--no-install` keeps it build-only (CI, DMG packaging);
# `--install-only` re-installs the existing dist bundle without rebuilding;
# INSTALL_DIR=~/Applications overrides the destination.
# This is local-distribution-only. The self-signed certificate lets macOS
# remember privacy grants across rebuilds; public release still needs an
# Apple Developer ID + notarytool.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

INSTALL=1
INSTALL_ONLY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-install) INSTALL=0; shift ;;
        --install-only) INSTALL_ONLY=1; shift ;;
        -h|--help)
            sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "build-app.sh: unknown argument '$1' (try --help)" >&2; exit 2 ;;
    esac
done

# Pull displayVersion from AppInfo.swift so About + Info.plist stay in sync.
VERSION="$(grep -E 'static let displayVersion' Sources/YgbxKit/App/AppInfo.swift \
    | sed -E 's/.*= "([^"]+)".*/\1/')"
if [ -z "$VERSION" ]; then
    echo "build-app.sh: failed to extract displayVersion from AppInfo.swift" >&2
    exit 1
fi

# Fork identity: the bundle id is what LaunchServices, the saved Application
# Support state and the deep-link handler key off, so the fork must not reuse
# upstream's or it would be treated as the same app. The product name is the
# fork's own (YguangbxiuCli); the MIT attribution in LICENSE / NOTICE stays
# untouched inside the bundle either way.
BUNDLE_ID="com.yguangbxiu.cli"
APP_NAME="YguangbxiuCli"
APP="dist/${APP_NAME}.app"

# ── Install ──────────────────────────────────────────────────────────────────
# Why this exists at all: a .app sitting in dist/ is invisible to every system
# surface that matters. Spotlight indexes ~/IdeaProjects but does not offer the
# bundle as an application; Launchpad, Dock pins, `open -b` and third-party
# launchers (Raycast/HapiGo/…) resolve apps from the application directories.
# The old script printed `cp -R … /Applications` as advice and left the product
# uninstalled, so "build succeeded" still meant "I cannot find my own app".
# Installing is therefore part of packaging, the same way a real product ships
# into /Applications rather than into its source tree.
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
INSTALLED_APP="${INSTALL_DIR}/${APP_NAME}.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

install_bundle() {
    [ -d "$APP" ] || { echo "install: 缺少 ${APP}，先完整构建一次" >&2; exit 1; }
    [ -d "$INSTALL_DIR" ] || { echo "install: 目标目录不存在：${INSTALL_DIR}" >&2; exit 1; }
    [ -w "$INSTALL_DIR" ] || { echo "install: 没有写权限：${INSTALL_DIR}（或用 INSTALL_DIR=~/Applications）" >&2; exit 1; }

    if pgrep -f "${INSTALLED_APP}/Contents/MacOS/${APP_NAME}" >/dev/null 2>&1; then
        # 不主动退出正在用的实例：终止它会连带结束里面的终端 / agent 会话。
        # 新包替换后旧进程继续跑已删除的旧代码，下次启动才是新版本。
        echo "==> 注意：${INSTALLED_APP} 正在运行，本次替换不会退出它（重启应用后生效）"
    fi

    echo "==> 安装到 ${INSTALLED_APP}"
    # 上次部署被打断可能留下 .staging.* 残留，直接删掉。
    local stale
    for stale in "${INSTALL_DIR}"/."${APP_NAME}".app.staging.*; do
        [ -e "$stale" ] || continue
        rm -rf "$stale"
    done
    # 先 ditto 到同目录的临时路径再整体换入：中途失败不会留下半个 .app
    # （ditto 保留签名、资源分叉、权限，cp -R 不保证）。
    STAGING="${INSTALL_DIR}/.${APP_NAME}.app.staging.$$"
    rm -rf "$STAGING"
    ditto "$APP" "$STAGING"
    # 旧包直接删掉，保证 /Applications 里永远只有一份最新包。
    rm -rf "$INSTALLED_APP"
    mv "$STAGING" "$INSTALLED_APP"
    # 改名前的旧包（yguangbxiu-cli.app）一并清掉：它和新包共用同一个 bundle id，
    # 留着会让 LaunchServices / `open -b` 在两者之间随机挑一个。
    local legacy="${INSTALL_DIR}/yguangbxiu-cli.app"
    if [ -d "$legacy" ]; then
        rm -rf "$legacy"
    fi

    # 签名是安装后的最后一次自检：搬运用了 ditto，签名理应完好；坏了就在这里
    # 失败，而不是等用户双击时才被 Gatekeeper 拦下。
    codesign --verify --strict "$INSTALLED_APP" 2>/dev/null || {
        echo "install: 安装后的签名校验失败" >&2
        exit 1
    }

    # 立刻登记，不依赖后台扫描：否则 Spotlight / 启动台 / `open -b` 要看运气，
    # 刚装完就去搜是搜不到的。
    "$LSREGISTER" -f "$INSTALLED_APP" 2>/dev/null || true

    echo "✓ 已安装 ${INSTALLED_APP} (v$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${INSTALLED_APP}/Contents/Info.plist" 2>/dev/null || echo "$VERSION"))"
}

if [ "$INSTALL_ONLY" = "1" ]; then
    install_bundle
    exit 0
fi

echo "==> Building release config"
"$ROOT/scripts/setup-libghostty.sh"
"$ROOT/scripts/setup-sparkle.sh"

# SwiftPM sandboxes its own manifest compilation with sandbox-exec. Containers
# and some CI runners forbid sandbox_apply outright, where the build dies with
# "sandbox-exec: sandbox_apply: Operation not permitted" before compiling a
# single file. Opt out explicitly there: SWIFTPM_DISABLE_SANDBOX=1 build-app.sh
SWIFT_BUILD_FLAGS=()
if [ "${SWIFTPM_DISABLE_SANDBOX:-0}" = "1" ]; then
    SWIFT_BUILD_FLAGS+=(--disable-sandbox)
fi
# Empty arrays must not be expanded directly: /bin/bash here is 3.2 and the
# `set -u` above turns `"${arr[@]}"` into "unbound variable" and kills the
# build before it starts. That is exactly what a plain double-click hit.
if [ ${#SWIFT_BUILD_FLAGS[@]} -gt 0 ]; then
    swift build -c release "${SWIFT_BUILD_FLAGS[@]}"
else
    swift build -c release
fi

echo "==> Verifying build artifacts"
for f in .build/release/Ygbx .build/release/YgbxHook .build/release/ygbx-cli; do
    [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }
done
[ -d ".build/release/Ygbx_YgbxKit.bundle" ] || {
    echo "missing SPM resource bundle: .build/release/Ygbx_YgbxKit.bundle" >&2
    exit 1
}

echo "==> Assembling ${APP} (v${VERSION})"
rm -rf "$APP"
mkdir -p "${APP}/Contents/MacOS"
mkdir -p "${APP}/Contents/Resources"

cp .build/release/Ygbx "${APP}/Contents/MacOS/${APP_NAME}"
cp .build/release/YgbxHook "${APP}/Contents/MacOS/YgbxHook"
# Control CLI: the SPM target is already named ygbx-cli, so one name holds
# across dev builds, the bundle, and the Application Support mirror the app
# refreshes at launch (Gatekeeper story in
# ShellIntegration.mirroredHelperBinaryPath).
cp .build/release/ygbx-cli "${APP}/Contents/MacOS/ygbx-cli"
# 剥离符号表与调试映射：release 构建带 -g 会把 debug map（十余 MB）和本地符号
# 一起写进可执行文件，运行时完全用不到。必须在下方 codesign 之前执行，否则
# strip 会把已签好的签名弄失效。
echo "==> Stripping debug symbols"
for bin in "${APP}/Contents/MacOS/${APP_NAME}" \
           "${APP}/Contents/MacOS/YgbxHook" \
           "${APP}/Contents/MacOS/ygbx-cli"; do
    strip -x "$bin"
done
# Bundle.module's first lookup candidate is `Bundle.main.resourceURL`
# (= Contents/Resources/), so the resource bundle has to live there or
# the running .app will silently fall back to .build/release/ on disk.
cp -R .build/release/Ygbx_YgbxKit.bundle "${APP}/Contents/Resources/"

# Sparkle.framework — embedded in Contents/Frameworks, re-signed below with
# the app's identity. The main executable needs an rpath to find it at launch;
# SwiftPM's @loader_path rpath covers the build dir but not a shipped .app.
mkdir -p "${APP}/Contents/Frameworks"
cp -R "Vendor/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" \
    "${APP}/Contents/Frameworks/Sparkle.framework"

# Sparkle 瘦身：本包和 GhosttyKit 都只有 arm64 切片，fat 里的 x86_64 永远用不上；
# Headers/PrivateHeaders/Modules 只在编译期使用；42 套本地化只保留中英常用四套。
# 改动过的 Mach-O 原 Sparkle 签名会失效，下方 codesign 段会逐个重签。
SPARKLE_FW="${APP}/Contents/Frameworks/Sparkle.framework"
for sparkle_bin in \
    "${SPARKLE_FW}/Versions/B/Sparkle" \
    "${SPARKLE_FW}/Versions/B/Autoupdate" \
    "${SPARKLE_FW}/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader" \
    "${SPARKLE_FW}/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer"; do
    lipo -thin arm64 "$sparkle_bin" -output "${sparkle_bin}.thin"
    mv "${sparkle_bin}.thin" "$sparkle_bin"
done
rm -rf "${SPARKLE_FW}/Versions/B/Headers" \
       "${SPARKLE_FW}/Versions/B/PrivateHeaders" \
       "${SPARKLE_FW}/Versions/B/Modules"
find "${SPARKLE_FW}/Versions/B/Resources" -maxdepth 1 -name '*.lproj' \
    ! -name 'Base.lproj' ! -name 'zh_CN.lproj' ! -name 'zh_TW.lproj' ! -name 'zh_HK.lproj' \
    -exec rm -rf {} +

install_name_tool -add_rpath "@executable_path/../Frameworks" \
    "${APP}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true

# License text, inside the bundle. MIT requires the copyright notice AND the
# permission text to travel with every copy of the software; shipping a .app
# or a .dmg without them is a license violation, not an oversight. The fork
# keeps LICENSE byte-identical to upstream — the copyright line in it belongs
# to the kooky contributors, and NOTICE.md carries both that attribution and
# the third-party notices (OFL fonts, lobe-icons, libghostty).
cp LICENSE "${APP}/Contents/Resources/LICENSE"
cp NOTICE.md "${APP}/Contents/Resources/NOTICE.md"

# App icon — generated from branding/AppIcon.png if present. macOS reads
# .icns from CFBundleIconFile in Info.plist; we synthesize the multi-size
# .iconset via sips, then iconutil packs it. Without a source PNG we ship
# without an icon and the OS falls back to the generic blank-document.
# Pick the largest available source from branding/icons/ — asset catalog
# format names the 1024px slot `icon-512@2x.png`. Fall back to a flat
# `icon-1024.png` (older convention) then to legacy `branding/AppIcon.png`.
for cand in branding/icons/icon-512@2x.png branding/icons/icon-1024.png branding/AppIcon.png; do
    if [ -f "$cand" ]; then
        ICON_SOURCE="$cand"
        break
    fi
done
if [ -f "$ICON_SOURCE" ]; then
    echo "==> Building AppIcon.icns from ${ICON_SOURCE}"
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET"
    # Apple's required sizes for an .icns: 16/32/128/256/512 in @1x and @2x.
    # Each slot prefers the matching pre-rendered asset from branding/icons/
    # (scripts/render-app-icon.swift draws every size from the vector, so the
    # 16px slot keeps its hairline instead of inheriting a resample kernel);
    # only a missing slot falls back to sips from the 1024 master.
    for spec in "16:icon_16x16.png:icon-16.png" "32:icon_16x16@2x.png:icon-16@2x.png" \
                "32:icon_32x32.png:icon-32.png" "64:icon_32x32@2x.png:icon-32@2x.png" \
                "128:icon_128x128.png:icon-128.png" "256:icon_128x128@2x.png:icon-128@2x.png" \
                "256:icon_256x256.png:icon-256.png" "512:icon_256x256@2x.png:icon-256@2x.png" \
                "512:icon_512x512.png:icon-512.png" "1024:icon_512x512@2x.png:icon-512@2x.png"; do
        size="${spec%%:*}"
        rest="${spec#*:}"
        name="${rest%%:*}"
        asset="branding/icons/${rest##*:}"
        if [ -f "$asset" ]; then
            cp "$asset" "${ICONSET}/${name}"
        else
            sips -z "$size" "$size" "$ICON_SOURCE" --out "${ICONSET}/${name}" >/dev/null
        fi
    done
    iconutil -c icns -o "${APP}/Contents/Resources/AppIcon.icns" "$ICONSET"
    rm -rf "$(dirname "$ICONSET")"
    APPLE_ICON_PLIST_KEYS=$(cat <<'KEYS'
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
KEYS
    )
else
    APPLE_ICON_PLIST_KEYS=""
fi

# SPM ships the resource bundle as a flat directory, but its `.bundle` suffix
# triggers codesign's bundle validator → "bundle format invalid". Promote it
# to the canonical macOS bundle layout (Contents/Info.plist +
# Contents/Resources/*) so codesign accepts it. Move every processed resource,
# including localization `.lproj` directories, rather than only fonts/icons.
RES_BUNDLE="${APP}/Contents/Resources/Ygbx_YgbxKit.bundle"
mkdir -p "${RES_BUNDLE}/Contents/Resources"
find "${RES_BUNDLE}" -mindepth 1 -maxdepth 1 ! -name Contents \
    -exec mv {} "${RES_BUNDLE}/Contents/Resources/" \;
cat > "${RES_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}.resources</string>
    <key>CFBundleName</key>
    <string>Ygbx_YgbxKit</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
</dict>
</plist>
PLIST

# PkgInfo: 4-byte CFBundlePackageType + 4-byte CFBundleSignature.
# Modern macOS doesn't require it but Finder still uses it for some legacy
# checks; harmless 8 bytes.
printf 'APPL????' > "${APP}/Contents/PkgInfo"

cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleSignature</key>
    <string>????</string>
    <!-- ygbx-cli:// deep links (resume an agent conversation from outside the
         app). Grammar + handler: Sources/YgbxKit/App/DeepLink.swift. -->
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLName</key>
            <string>${BUNDLE_ID}</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>ygbx-cli</string>
            </array>
        </dict>
    </array>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <!-- TCC attributes a child process's privacy request to the terminal app
         (the "responsible process"). Without the matching usage-description
         key the request is silently denied: no prompt, no System Settings
         entry, tccutil reset can't revive it (issue #31). A terminal can't
         know what its child processes will touch, so declare every category
         they can plausibly hit — same approach as Terminal.app / iTerm2.
         Calendars/Reminders carry both the legacy key and the macOS 14+
         FullAccess/WriteOnly split. NB: adhoc signing pins each TCC grant
         to this build's cdhash, so grants reset on every release — System
         Settings still shows the toggle on, but validation fails; toggle
         off/on (or tccutil reset) to re-grant. Durable fix is Developer ID
         signing (same deferral as notarization). -->
    <key>NSAppleEventsUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to control another application.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your calendar.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your calendar.</string>
    <key>NSCalendarsWriteOnlyAccessUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to add events to your calendar.</string>
    <key>NSRemindersUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your reminders.</string>
    <key>NSRemindersFullAccessUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your reminders.</string>
    <key>NSContactsUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your contacts.</string>
    <key>NSPhotoLibraryUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your photo library.</string>
    <key>NSPhotoLibraryAddUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to add photos to your photo library.</string>
    <key>NSAppleMusicUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your music library.</string>
    <key>NSCameraUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to use the camera.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to use the microphone.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to capture system audio.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to use speech recognition.</string>
    <key>NSLocationUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your location.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access your location.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to find and connect to devices on your local network.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to use Bluetooth.</string>
    <key>NSMotionUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access motion data.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access files in your Desktop folder.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access files in your Documents folder.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access files in your Downloads folder.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access files on a removable volume.</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to access files on a network volume.</string>
    <key>NSSystemAdministrationUsageDescription</key>
    <string>A program running in YguangbxiuCli wants to administer this computer.</string>
    <!-- Sparkle auto-update. Feed + public key live here (not in code) so
         there's one source of truth; the check cadence is daily, install
         always requires user confirmation, and packages are verified before
         extraction (required for ad-hoc/self-signed distribution). -->
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUScheduledCheckInterval</key>
    <integer>86400</integer>
    <key>SUAutomaticallyUpdate</key>
    <false/>
    <key>SUAllowsAutomaticUpdates</key>
    <false/>
    <key>SUShowReleaseNotes</key>
    <true/>
    <key>SUVerifyUpdateBeforeExtraction</key>
    <true/>
    <key>SUFeedURL</key>
    <string>https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>S5Wy3VPmFlEN0bYU9/XzNY5lA4DjZMUkEfTCqku7Vdc=</string>
${APPLE_ICON_PLIST_KEYS}
</dict>
</plist>
PLIST

# TCC usage descriptions are localized through InfoPlist.strings in the app's
# .lproj (the Info.plist above carries the English fallback). Without it a
# Chinese Mac shows a localized system dialog with an English body, because
# macOS never translates the usage-description string itself.
mkdir -p "${APP}/Contents/Resources/zh-Hans.lproj"
cat > "${APP}/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'STRINGS'
/* TCC usage descriptions — zh-Hans */
"NSAppleEventsUsageDescription" = "运行在 YguangbxiuCli 中的程序想要控制另一个应用。";
"NSCalendarsUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的日历。";
"NSCalendarsFullAccessUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的日历。";
"NSCalendarsWriteOnlyAccessUsageDescription" = "运行在 YguangbxiuCli 中的程序想要向你的日历添加日程。";
"NSRemindersUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的提醒事项。";
"NSRemindersFullAccessUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的提醒事项。";
"NSContactsUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的通讯录。";
"NSPhotoLibraryUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的照片图库。";
"NSPhotoLibraryAddUsageDescription" = "运行在 YguangbxiuCli 中的程序想要向你的照片图库添加照片。";
"NSAppleMusicUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的音乐资料库。";
"NSCameraUsageDescription" = "运行在 YguangbxiuCli 中的程序想要使用摄像头。";
"NSMicrophoneUsageDescription" = "运行在 YguangbxiuCli 中的程序想要使用麦克风。";
"NSAudioCaptureUsageDescription" = "运行在 YguangbxiuCli 中的程序想要录制系统音频。";
"NSSpeechRecognitionUsageDescription" = "运行在 YguangbxiuCli 中的程序想要使用语音识别。";
"NSLocationUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的位置信息。";
"NSLocationWhenInUseUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问你的位置信息。";
"NSLocalNetworkUsageDescription" = "运行在 YguangbxiuCli 中的程序想要查找并连接本地网络中的设备。";
"NSBluetoothAlwaysUsageDescription" = "运行在 YguangbxiuCli 中的程序想要使用蓝牙。";
"NSMotionUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问运动数据。";
"NSDesktopFolderUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问“桌面”文件夹中的文件。";
"NSDocumentsFolderUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问“文稿”文件夹中的文件。";
"NSDownloadsFolderUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问“下载”文件夹中的文件。";
"NSRemovableVolumesUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问可移除宗卷上的文件。";
"NSNetworkVolumesUsageDescription" = "运行在 YguangbxiuCli 中的程序想要访问网络宗卷上的文件。";
"NSSystemAdministrationUsageDescription" = "运行在 YguangbxiuCli 中的程序想要管理这台电脑。";
STRINGS
# plutil -lint catches a malformed .strings before it ships (a broken file is
# silently ignored by the system, falling back to English).
plutil -lint "${APP}/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" >/dev/null

# ── Codesign ─────────────────────────────────────────────────────────────────
# Shares YguangbxiuTool's local development certificate instead of signing
# ad-hoc. TCC identifies an app by bundle id + signing certificate; an ad-hoc
# signature has no certificate, so the identity is its cdhash — which changes
# on every rebuild, making macOS treat each build as a brand new app and ask
# for「访问其他 App 的数据」again. A real (even self-signed) certificate keeps
# the designated requirement stable across rebuilds, so one "允许" survives
# future deploys.
#
# The name matches several keychain copies of the same certificate
# (identical SHA-256), and `codesign --sign <name>` refuses ambiguous
# matches — hence resolving to its SHA-1 first. `YGBX_SIGN_IDENTITY`
# overrides (accepts a name or a hash); when nothing resolves we fall back to
# ad-hoc, which still launches locally.
SIGN_IDENTITY="${YGBX_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/YguangbxiuTool Local Development/ {print $1; exit}' \
        | awk '{print $NF}')"
fi
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="-"
    echo "    (未找到 YguangbxiuTool Local Development 证书，退回 ad-hoc 签名)"
fi

echo "==> Codesign (${SIGN_IDENTITY})"
# Sign inside-out: embedded framework + inner resource bundle first, then
# binaries, then the .app — each layer wants its descendants already signed.
# Sparkle's own signature is replaced with the app's identity so the
# designated requirement stays consistent across the whole bundle.
# Sparkle 内部 4 个 Mach-O 已在上方 lipo 瘦身时改写，原签名失效，必须逐个重签。
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/Resources/Ygbx_YgbxKit.bundle"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/MacOS/${APP_NAME}"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/MacOS/YgbxHook"
codesign --force --sign "$SIGN_IDENTITY" "${APP}/Contents/MacOS/ygbx-cli"
codesign --force --sign "$SIGN_IDENTITY" "${APP}" 2>&1 | tail -3

echo ""
echo "✓ Built ${APP} (v${VERSION})"

if [ "$INSTALL" = "1" ]; then
    install_bundle
    echo "  open -a ${APP_NAME}          # launch the installed copy"
else
    echo "  跳过安装（--no-install）：产物只在 ${APP}"
    echo "  open ${APP}                  # launch the uninstalled build"
fi
