#!/usr/bin/env bash
#
# Downloads the Sparkle 2.10.1 release and installs two things:
#   1. Vendor/Sparkle.xcframework — consumed by Package.swift as a binaryTarget
#      (SwiftPM needs an xcframework; the release tarball ships a bare framework).
#   2. .build/sparkle-tools/ — generate_keys / generate_appcast / sign_update,
#      used by scripts/sparkle-appcast.sh at release time.
#
# Both destinations are gitignored, so this script must run before any build
# (build-app.sh calls it) and in CI before `swift build`. A stamp file makes
# repeat runs a no-op.

set -euo pipefail

SPARKLE_VERSION="2.10.1"
EXPECTED_SHA256="1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"
ARCHIVE_URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="$REPO_ROOT/Vendor"
FRAMEWORK_PATH="$VENDOR_DIR/Sparkle.xcframework"
STAMP_FILE="$VENDOR_DIR/.sparkle-sha"
TOOLS_DIR="$REPO_ROOT/.build/sparkle-tools"

if [[ -d "$FRAMEWORK_PATH" && -f "$STAMP_FILE" && "$(cat "$STAMP_FILE")" == "$SPARKLE_VERSION" \
      && -x "$TOOLS_DIR/bin/generate_appcast" ]]; then
    echo "Sparkle ${SPARKLE_VERSION} already installed. Skipping."
    exit 0
fi

mkdir -p "$VENDOR_DIR" "$TOOLS_DIR"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ygbx-sparkle.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
ARCHIVE_PATH="$TMP_DIR/Sparkle-${SPARKLE_VERSION}.tar.xz"

echo "Downloading Sparkle ${SPARKLE_VERSION}..."
curl --fail --show-error --location \
    --connect-timeout 10 \
    --max-time 600 \
    --retry 5 \
    --retry-delay 5 \
    --retry-all-errors \
    -o "$ARCHIVE_PATH" \
    "$ARCHIVE_URL"

ACTUAL_SHA256="$(shasum -a 256 "$ARCHIVE_PATH" | awk '{print $1}')"
if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
    echo "Checksum mismatch!" >&2
    echo "  expected: $EXPECTED_SHA256" >&2
    echo "  actual:   $ACTUAL_SHA256" >&2
    exit 1
fi

echo "Verified. Extracting..."
tar --no-same-owner -xJf "$ARCHIVE_PATH" -C "$TMP_DIR"

[[ -d "$TMP_DIR/Sparkle.framework" ]] || {
    echo "Archive did not contain Sparkle.framework at the expected path." >&2
    exit 1
}

# Wrap the bare framework into the minimal xcframework SwiftPM's binaryTarget
# expects. One slice (arm64 + x86_64 fat binary) is all Sparkle ships.
WRAP="$TMP_DIR/Sparkle.xcframework"
mkdir -p "$WRAP/macos-arm64_x86_64"
mv "$TMP_DIR/Sparkle.framework" "$WRAP/macos-arm64_x86_64/Sparkle.framework"
cat > "$WRAP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundlePackageType</key>
    <string>XFWK</string>
    <key>XCFrameworkFormatVersion</key>
    <string>1.0</string>
    <key>AvailableLibraries</key>
    <array>
        <dict>
            <key>BinaryPath</key>
            <string>Sparkle.framework/Versions/B/Sparkle</string>
            <key>LibraryIdentifier</key>
            <string>macos-arm64_x86_64</string>
            <key>LibraryPath</key>
            <string>Sparkle.framework</string>
            <key>SupportedArchitectures</key>
            <array>
                <string>arm64</string>
                <string>x86_64</string>
            </array>
            <key>SupportedPlatform</key>
            <string>macos</string>
        </dict>
    </array>
</dict>
</plist>
PLIST

rm -rf "$FRAMEWORK_PATH"
mv "$WRAP" "$FRAMEWORK_PATH"

# Keep the CLI tools for release packaging.
rm -rf "$TOOLS_DIR/bin"
mv "$TMP_DIR/bin" "$TOOLS_DIR/bin"

echo "$SPARKLE_VERSION" > "$STAMP_FILE"
echo "Installed: $FRAMEWORK_PATH"
echo "Installed tools: $TOOLS_DIR/bin"
