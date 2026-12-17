#!/usr/bin/env bash
# Print release notes for a version from CHANGELOG.md.
#
# CI calls this before packaging so a tag can never publish a binary whose
# About/Info.plist version disagrees with the tag: the same displayVersion in
# AppInfo.swift is what build-app.sh writes into the bundle. A dated CHANGELOG
# section is also required — otherwise the release would have no notes.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail() {
    echo "release-notes.sh: $*" >&2
    exit 1
}

raw="${1:-}"
if [[ -z "$raw" ]]; then
    echo "usage: ./scripts/release-notes.sh <version|tag>" >&2
    exit 2
fi

version="${raw#v}"
if [[ ! "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    fail "version must be three non-negative integers like 0.52.1: ${raw}"
fi

app_version="$(grep -E 'static let displayVersion' Sources/YgbxKit/App/AppInfo.swift \
    | sed -E 's/.*= "([^"]+)".*/\1/')"
[[ -n "$app_version" ]] || fail "cannot read displayVersion from AppInfo.swift"
[[ "$app_version" == "$version" ]] \
    || fail "AppInfo.swift displayVersion is ${app_version}, but the tag asks for ${version}"

heading="## v${version} — "
if ! grep -Eq "^## v${version//./\\.} — [0-9]{4}-[0-9]{2}-[0-9]{2}$" CHANGELOG.md; then
    fail "CHANGELOG.md has no dated section for v${version}"
fi

notes="$(awk -v heading="$heading" '
    index($0, heading) == 1 { found = 1; next }
    found && /^## v/ { exit }
    found { print }
' CHANGELOG.md)"
# `${var//[[:space:]]/}` is quadratic in bash and hangs once release notes grow
# past a few KB (the fork's first section is ~60 KB). `grep -q '[^[:space:]]'`
# answers the same "is there any non-blank content" question in linear time.
grep -q '[^[:space:]]' <<<"$notes" || fail "the v${version} section in CHANGELOG.md is empty"

printf '%s\n' "$notes"
