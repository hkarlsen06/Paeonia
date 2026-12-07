#!/usr/bin/env bash
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_PATH="$REPOSITORY_ROOT/ios/BuildNumber.xcconfig"

# Keep local Debug build numbers stable so minute rollovers don't invalidate
# Info.plist processing, signing, and incremental builds across targets.
# Release, archive, CI, and --bump always stamp a fresh timestamp.
STABLE=0
if [ "${1:-}" = "--if-missing" ] || { [ -z "${CI:-}" ] && [ "${CONFIGURATION:-}" = "Debug" ] && [ "${ACTION:-}" != "install" ]; }; then
  STABLE=1
fi
if [ "${1:-}" = "--bump" ]; then
  STABLE=0
fi

EXISTING_BUILD_NUMBER=""
if [ -f "$OUTPUT_PATH" ]; then
  EXISTING_BUILD_NUMBER="$(sed -n 's/^CURRENT_PROJECT_VERSION = //p' "$OUTPUT_PATH")"
fi

if [ "$STABLE" = "1" ]; then
  BUILD_NUMBER="${EXISTING_BUILD_NUMBER:-1}"
else
  BUILD_NUMBER="$(TZ=Europe/Oslo date +%Y%m%d.%H%M)"
fi
GIT_COMMIT="$(git -C "$REPOSITORY_ROOT" rev-parse --short HEAD 2>/dev/null || true)"
if [ -n "$GIT_COMMIT" ] && [ -n "$(git -C "$REPOSITORY_ROOT" status --porcelain 2>/dev/null)" ]; then
  GIT_COMMIT="$GIT_COMMIT-dirty"
fi
TEMP_PATH="$(mktemp "${TMPDIR:-/tmp}/Paeonia-BuildNumber.XXXXXX")"

cleanup() {
  rm -f "$TEMP_PATH"
}
trap cleanup EXIT

printf 'CURRENT_PROJECT_VERSION = %s\nPAEONIA_GIT_COMMIT = %s\n' "$BUILD_NUMBER" "$GIT_COMMIT" > "$TEMP_PATH"

if [ ! -f "$OUTPUT_PATH" ] || ! cmp -s "$TEMP_PATH" "$OUTPUT_PATH"; then
  mv "$TEMP_PATH" "$OUTPUT_PATH"
fi

echo "Generated CURRENT_PROJECT_VERSION=$BUILD_NUMBER PAEONIA_GIT_COMMIT=$GIT_COMMIT"
