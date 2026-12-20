#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "--devices" ]; then
  if command -v ios-agent >/dev/null 2>&1; then
    exec ios-agent devices --json
  fi
  echo "ios-agent is unavailable; use XCODE_TEST_AGENT_DESTINATION for an explicit destination" >&2
  exit 2
fi

# shellcheck source=lib/paeonia-xcode.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/paeonia-xcode.sh"

MODE="text"
EXTRA_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --json)
      MODE="json"
      shift
      ;;
    *)
      EXTRA_ARGS+=("$1")
      shift
      ;;
  esac
done

DEFAULT_HEARTBEAT_INTERVAL=20
MIN_HEARTBEAT_INTERVAL=15
HEARTBEAT_INTERVAL="${XCODE_BUILD_AGENT_HEARTBEAT_INTERVAL:-$DEFAULT_HEARTBEAT_INTERVAL}"
CONFIGURATION="${XCODE_BUILD_AGENT_CONFIGURATION:-Debug}"
DESTINATION="${XCODE_BUILD_AGENT_DESTINATION:-generic/platform=iOS Simulator}"
# build-for-testing also compiles the test targets.
ACTION="${XCODE_BUILD_AGENT_ACTION:-build}"
# A build for a phone is signed. Automatic signing needs a profile from Apple for each new
# extension or capability, and xcodebuild asks for one only with this flag. Once the profile is
# on this Mac, every later build finds it. A simulator build is not signed.
PROVISIONING="-allowProvisioningUpdates"
case "$DESTINATION" in
  *Simulator*) PROVISIONING="" ;;
esac
RESULT_BUNDLE="${TMPDIR:-/tmp}/Paeonia-build-$(date +%s)-$$.xcresult"
LOG_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-build-log.XXXXXX")"
JSON_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-build-json.XXXXXX")"
PARSED_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-build-parsed.XXXXXX")"
XCODEBUILD_PID=""

if ! [[ "$HEARTBEAT_INTERVAL" =~ ^[0-9]+$ ]]; then
  HEARTBEAT_INTERVAL="$DEFAULT_HEARTBEAT_INTERVAL"
elif [ "$HEARTBEAT_INTERVAL" -lt "$MIN_HEARTBEAT_INTERVAL" ]; then
  HEARTBEAT_INTERVAL="$MIN_HEARTBEAT_INTERVAL"
fi

cleanup() {
  xa_stop_xcodebuild "${XCODEBUILD_PID:-}"
  xa_stop_heartbeat
  rm -f "$LOG_FILE" "$JSON_FILE" "$PARSED_FILE" "${XA_STATUS_FILE:-}"
  rm -rf "$RESULT_BUNDLE"
}
trap cleanup EXIT
# shellcheck source=lib/xcode-agent-throttle.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/xcode-agent-throttle.sh"
xa_install_signal_traps

# The pre-commit hook only runs once core.hooksPath points at .githooks.
git config core.hooksPath >/dev/null || ./scripts/install-git-hooks.sh >&2

if [ "$CONFIGURATION" = "Debug" ] && [ -z "${CI:-}" ]; then
  ./scripts/generate-ios-build-number.sh --if-missing >&2
else
  ./scripts/generate-ios-build-number.sh >&2
fi

xa_build_starts "$CONFIGURATION" "$DESTINATION"
set +e
QUEUE_START="$(date +%s)"
"${XA_XCODEBUILD[@]}" \
  -quiet \
  -resultBundlePath "$RESULT_BUNDLE" \
  -project ios/Paeonia.xcodeproj \
  -scheme App \
  -configuration "$CONFIGURATION" \
  -destination "$DESTINATION" \
  ${PROVISIONING:+"$PROVISIONING"} \
  "$ACTION" \
  ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} >"$LOG_FILE" 2>&1 &
XCODEBUILD_PID=$!
xa_start_heartbeat build
wait "$XCODEBUILD_PID"
EXIT_CODE=$?
xa_stop_heartbeat
xa_build_ends "$EXIT_CODE"
[ "$EXIT_CODE" -eq 0 ] || xa_controller_messages "$LOG_FILE"
COMPILE_START="$(xa_started "$QUEUE_START")"
QUEUED=$((COMPILE_START - QUEUE_START))
COMPILED=$(($(date +%s) - COMPILE_START))
set -e

STATUS="SUCCESS"
if [ "$EXIT_CODE" -ne 0 ]; then
  STATUS="FAILURE"
fi

XCRESULT_OK=0
if [ -d "$RESULT_BUNDLE" ]; then
  set +e
  xcrun xcresulttool get --legacy --format json --path "$RESULT_BUNDLE" >"$JSON_FILE" 2>/dev/null
  XCRESULT_EXIT=$?
  set -e
  if [ "$XCRESULT_EXIT" -eq 0 ] && [ -s "$JSON_FILE" ]; then
    XCRESULT_OK=1
  fi
fi

python3 - "$MODE" "$STATUS" "$JSON_FILE" "$PARSED_FILE" "$LOG_FILE" "$XCRESULT_OK" \
  "$QUEUED" "$COMPILED" <<'PY'
import json
import re
import sys
from pathlib import Path

mode, status, json_path, parsed_path, log_path, xcresult_ok, queued, compiled = sys.argv[1:9]
xcresult_ok = xcresult_ok == "1"

warnings = []
errors = []

def add_unique(target, value):
    value = (value or "").strip()
    if value and value not in target:
        target.append(value)

def unwrap(value):
    if isinstance(value, dict) and "_value" in value:
        return value["_value"]
    return value

def extract_from_xcresult(data):
    def walk(node):
        if isinstance(node, dict):
            issue_type = unwrap(node.get("issueType"))
            message = unwrap(node.get("message")) or ""
            location = ""

            docloc = node.get("documentLocationInCreatingWorkspace")
            if isinstance(docloc, dict):
                location = unwrap(docloc.get("url")) or ""

            if issue_type and message:
                line = f"{location}: {message}" if location else message
                t = str(issue_type).lower()
                if "warning" in t:
                    add_unique(warnings, line)
                elif "error" in t or "testfailure" in t:
                    add_unique(errors, line)

            for v in node.values():
                walk(v)

        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(data)

if xcresult_ok:
    try:
        with open(json_path, "r", encoding="utf-8") as f:
            data = json.load(f)
        extract_from_xcresult(data)
    except Exception:
        pass

if not warnings and not errors:
    text = Path(log_path).read_text(encoding="utf-8", errors="replace")

    for line in text.splitlines():
        if " warning: " in line:
            add_unique(warnings, line)
        elif " error: " in line:
            add_unique(errors, line)

payload = {
    "status": status,
    "queued": int(queued),
    "compiled": int(compiled),
    "warnings": warnings,
    "errors": errors,
}

Path(parsed_path).write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")

if mode == "json":
    print(json.dumps(payload, ensure_ascii=False))
else:
    print(f"STATUS: {status}")
    print()
    if warnings:
        print("WARNINGS:")
        for w in warnings:
            print(w)
        print()
    if errors:
        print("ERRORS:")
        for e in errors:
            print(e)
PY

# Xcode reports a missing Metal toolchain only as an unreadable .dia file, and the
# toolchain belongs to one Xcode, which may not be the one xcode-select picks.
if [ "$EXIT_CODE" -ne 0 ] && grep -q "missing Metal Toolchain" "$LOG_FILE"; then
  echo "[xcode-build-agent] The Metal toolchain is not installed for $DEVELOPER_DIR, which this build uses. Ask the developer before downloading it with: DEVELOPER_DIR=\"$DEVELOPER_DIR\" xcodebuild -downloadComponent MetalToolchain" >&2
fi

# CI sets this so a compiler warning fails the build. Local builds keep warnings.
if [ "${XCODE_BUILD_AGENT_FAIL_ON_WARNINGS:-0}" = "1" ] && [ "$EXIT_CODE" -eq 0 ] &&
  python3 -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1]))["warnings"] else 1)' "$PARSED_FILE"; then
  echo "[xcode-build-agent] failing: the build has warnings" >&2
  EXIT_CODE=1
fi

# The last line, so `| tail -1` keeps it. queued is the time spent waiting in
# the build queue.
if [ "$MODE" = text ]; then
  SUMMARY_STATUS="SUCCESS"
  [ "$EXIT_CODE" -eq 0 ] || SUMMARY_STATUS="FAILURE"
  echo
  echo "SUMMARY: $SUMMARY_STATUS queued=${QUEUED}s compiled=${COMPILED}s"
fi

exit "$EXIT_CODE"
