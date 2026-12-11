#!/usr/bin/env bash
set -euo pipefail

# Generate a Sparkle appcast for a signed DMG, with an EdDSA signature and
# embedded release notes. The private key is read from SPARKLE_ED_PRIVATE_KEY
# and passed to generate_appcast over stdin — never written to disk or logged.
#
# Usage:
#   SPARKLE_ED_PRIVATE_KEY="$(...)" ./scripts/sparkle-appcast.sh \
#     <version> <tag> <dmg> <release-notes.md> <out-appcast.xml>
#
# Env:
#   SPARKLE_ED_PRIVATE_KEY  required. Contents of generate_keys -x export.
#   SPARKLE_VERSION         default 2.10.1.
#   SPARKLE_TOOLS_DIR       optional. Directory holding bin/generate_appcast.
#   DOWNLOAD_URL_PREFIX     optional. Defaults to this repo's release tag URL.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SPARKLE_VERSION="${SPARKLE_VERSION:-2.10.1}"
REPO="yguangbxiu/yguangbxiu-cli"

if [[ $# -ne 5 ]]; then
    echo "usage: $0 <version> <tag> <dmg> <release-notes.md> <out-appcast.xml>" >&2
    exit 1
fi

VERSION="$1"
TAG="$2"
DMG="$3"
NOTES="$4"
OUT="$5"

[[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]] || { echo "error: SPARKLE_ED_PRIVATE_KEY is not set" >&2; exit 1; }
[[ -f "$DMG" ]] || { echo "error: dmg not found: $DMG" >&2; exit 1; }
[[ -f "$NOTES" ]] || { echo "error: release notes not found: $NOTES" >&2; exit 1; }

DOWNLOAD_URL_PREFIX="${DOWNLOAD_URL_PREFIX:-https://github.com/${REPO}/releases/download/${TAG}/}"
PRODUCT_URL="${PRODUCT_URL:-https://github.com/${REPO}/releases}"
RELEASE_URL="${RELEASE_URL:-https://github.com/${REPO}/releases/tag/${TAG}}"

# tools dir: explicit override, or the one setup-sparkle.sh installed.
if [[ -n "${SPARKLE_TOOLS_DIR:-}" ]]; then
    TOOLS_DIR="$SPARKLE_TOOLS_DIR"
else
    TOOLS_DIR="$ROOT_DIR/.build/sparkle-tools"
fi
GENERATE_APPCAST="$TOOLS_DIR/bin/generate_appcast"
[[ -x "$GENERATE_APPCAST" ]] || {
    echo "error: generate_appcast not found at $GENERATE_APPCAST (run scripts/setup-sparkle.sh)" >&2
    exit 1
}

WORK_DIR="$(mktemp -d)"
cleanup() { /bin/rm -rf "$WORK_DIR"; }
trap cleanup EXIT

DMG_NAME="$(basename "$DMG")"
DMG_BASE="${DMG_NAME%.*}"
cp "$DMG" "$WORK_DIR/$DMG_NAME"
# generate_appcast treats a .md/.html/.txt next to the archive as that
# version's release notes and embeds it into the item description.
cp "$NOTES" "$WORK_DIR/${DMG_BASE}.md"

echo "==> Generating appcast for ${TAG} (${DMG_NAME})..." >&2
printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$GENERATE_APPCAST" \
    --ed-key-file - \
    --download-url-prefix "$DOWNLOAD_URL_PREFIX" \
    --maximum-deltas 0 \
    --embed-release-notes \
    --link "$PRODUCT_URL" \
    --full-release-notes-url "$RELEASE_URL" \
    -o "$WORK_DIR/appcast.xml" \
    "$WORK_DIR"

[[ -f "$WORK_DIR/appcast.xml" ]] || { echo "error: generate_appcast produced no output" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"
cp "$WORK_DIR/appcast.xml" "$OUT"

echo "==> Appcast written to $OUT" >&2
