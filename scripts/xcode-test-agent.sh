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

# A run has two phases, so one agent's tests and another agent's compile run
# at the same time:
#   1. build-for-testing in the host build queue
#   2. test-without-building on the destination, under its simulator lock from
#      scripts/lock, or in ios-agent's queue for a phone
# Before phase 1, scripts/app-typecheck checks the app files this worktree
# changed, so a compile error stops the run in seconds instead of after the
# queue. XCODE_TEST_AGENT_TYPECHECK=0 skips it.
# Phase 1 is skipped when nothing under ios/ changed since this worktree built
# the same test bundles. XCODE_TEST_AGENT_REBUILD=1 builds anyway.
# With XCODE_TEST_AGENT_SPLIT=1, two or more UI test selections run on both
# shared iPhones at once, when both are free and the Mac is not overloaded.
# =always ignores the load.
# Audited suites prefer the approved spare returned by ios-agent; full suites
# and UI tests use the simulator. An explicit destination is preserved.
# Physical app data is never reset.
#
# xcodebuild passes when an -only-testing id matches no test. This wrapper fails
# instead, for each id that ran nothing or only skipped tests, and for any run
# that ran no test at all.

MODE="text"
INCLUDE_UI=0
EXTRA_ARGS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --json)
      MODE="json"
      shift
      ;;
    --ui)
      INCLUDE_UI=1
      shift
      ;;
    --)
      shift
      EXTRA_ARGS+=("$@")
      break
      ;;
    *)
      EXTRA_ARGS+=("$1")
      shift
      ;;
  esac
done

# The pre-commit hook only runs once core.hooksPath points at .githooks.
git config core.hooksPath >/dev/null || ./scripts/install-git-hooks.sh >&2

DEFAULT_HEARTBEAT_INTERVAL=20
MIN_HEARTBEAT_INTERVAL=15
HEARTBEAT_INTERVAL="${XCODE_TEST_AGENT_HEARTBEAT_INTERVAL:-$DEFAULT_HEARTBEAT_INTERVAL}"
PROJECT_PATH="${XCODE_TEST_AGENT_PROJECT_PATH:-ios/Paeonia.xcodeproj}"
SCHEME_NAME="${XCODE_TEST_AGENT_SCHEME:-App}"
CONFIGURATION="${XCODE_TEST_AGENT_CONFIGURATION:-Debug}"
BUILD_BUNDLE="${TMPDIR:-/tmp}/Paeonia-build-for-testing-$(date +%s)-$$.xcresult"
RESULT_BUNDLE="${TMPDIR:-/tmp}/Paeonia-test-$(date +%s)-$$.xcresult"
LOG_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-test-log.XXXXXX")"
JSON_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-test-json.XXXXXX")"
PARSED_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-test-parsed.XXXXXX")"
TESTS_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-test-tree.XXXXXX")"
SIMULATOR_FILE="$(mktemp "${TMPDIR:-/tmp}/Paeonia-test-simulator.XXXXXX")"
XCODEBUILD_PID=""
SECOND_PID=""
FIRST_BUNDLE="${RESULT_BUNDLE%.xcresult}-first.xcresult"
SECOND_BUNDLE="${RESULT_BUNDLE%.xcresult}-second.xcresult"
SECOND_LOG="${LOG_FILE}-second"
KEEP_ARTIFACTS="${XCODE_TEST_AGENT_KEEP_ARTIFACTS:-0}"

if ! [[ "$HEARTBEAT_INTERVAL" =~ ^[0-9]+$ ]]; then
  HEARTBEAT_INTERVAL="$DEFAULT_HEARTBEAT_INTERVAL"
elif [ "$HEARTBEAT_INTERVAL" -lt "$MIN_HEARTBEAT_INTERVAL" ]; then
  HEARTBEAT_INTERVAL="$MIN_HEARTBEAT_INTERVAL"
fi

# In phase 2, XCODEBUILD_PID is scripts/lock. Its child sh passes the stop on to xcodebuild.
stop_xcodebuild() {
  if [ -n "${XCODEBUILD_PID:-}" ]; then
    pkill -TERM -P "$XCODEBUILD_PID" 2>/dev/null || true
  fi
  xa_stop_xcodebuild "${XCODEBUILD_PID:-}"
  if [ -n "${SECOND_PID:-}" ]; then
    pkill -TERM -P "$SECOND_PID" 2>/dev/null || true
    xa_stop_xcodebuild "$SECOND_PID"
  fi
}

cleanup() {
  stop_xcodebuild
  xa_stop_heartbeat
  rm -f "$SECOND_LOG"
  rm -rf "$FIRST_BUNDLE" "$SECOND_BUNDLE"
  rm -f "$SIMULATOR_FILE" "${XA_STATUS_FILE:-}"
  if [ "$KEEP_ARTIFACTS" = "1" ]; then
    return
  fi
  rm -f "$LOG_FILE" "$JSON_FILE" "$PARSED_FILE" "$TESTS_FILE"
  rm -rf "$BUILD_BUNDLE" "$RESULT_BUNDLE"
}
trap cleanup EXIT
# shellcheck source=lib/xcode-agent-throttle.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/xcode-agent-throttle.sh"
xa_install_signal_traps

# Prints the name of the simulator that an xcodebuild destination names by id
# or name, and nothing for any other destination.
destination_simulator_name() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
# Read all of stdin before any exit, or simctl dies of SIGPIPE and pipefail
# stops the wrapper.
runtimes = json.load(sys.stdin)["devices"]
spec = {}
for part in sys.argv[1].split(","):
    key, _, value = part.partition("=")
    spec[key.strip()] = value.strip()
if spec.get("platform") != "iOS Simulator":
    sys.exit()
for devices in runtimes.values():
    for device in devices:
        if device["udid"] == spec.get("id") or device["name"] == spec.get("name"):
            print(device["name"])
            sys.exit()
' "$1"
}

# The simulator lock phase 2 takes: `simulator` for any shared simulator, one
# shared simulator's name, or nothing.
SIMULATOR_LOCK=simulator
DESTINATION="${XCODE_TEST_AGENT_DESTINATION:-}"
AUTO_DEVICE=1
SAFE_SELECTION=0
UNSAFE_SELECTION=0
EXPECT_DESTINATION=0
for arg in ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}; do
  if [ "$EXPECT_DESTINATION" = "1" ]; then
    [ -n "$DESTINATION" ] || DESTINATION="$arg"
    EXPECT_DESTINATION=0
    continue
  fi
  case "$arg" in
    -destination) AUTO_DEVICE=0; EXPECT_DESTINATION=1 ;;
    # Explicit hardware only. Synthetic accounts and temporary files. The two
    # WebRTC peers use loopback, generated frames and a private audio source.
    -only-testing:PaeoniaAppTests/Wave1ConcurrencyCryptoBenchmarks|-only-testing:PaeoniaAppTests/Wave1ConcurrencyCryptoBenchmarks/*|\
    -only-testing:PaeoniaAppTests/Wave2IOLocksCachesBenchmarks|-only-testing:PaeoniaAppTests/Wave2IOLocksCachesBenchmarks/*|\
    -only-testing:PaeoniaAppTests/Wave3ChatTopicsSearchBenchmarks|-only-testing:PaeoniaAppTests/Wave3ChatTopicsSearchBenchmarks/*|\
    -only-testing:PaeoniaAppTests/Wave4And5Benchmarks|-only-testing:PaeoniaAppTests/Wave4And5Benchmarks/*|\
    -only-testing:PaeoniaAppTests/Wave6RemainingHotspotsBenchmarks|-only-testing:PaeoniaAppTests/Wave6RemainingHotspotsBenchmarks/*|\
    -only-testing:PaeoniaAppTests/RealKeychainTests|\
    -only-testing:PaeoniaAppTests/CallLoopbackTests|\
    -only-testing:PaeoniaAppTests/CallSignalSealTests|\
    -only-testing:PaeoniaAppTests/EncryptedMediaTests|\
    -only-testing:PaeoniaAppTests/WidgetProjectionApprovalTests|\
    -only-testing:PaeoniaAppTests/WidgetProjectionTests|\
    "-only-testing:PaeoniaAppTests/DataExportTransferTests/completeFileProtectionOnPhysicalDevice()"|\
    -only-testing:PaeoniaAppTests/LocalStorePrivacyTests|\
    -only-testing:PaeoniaAppTests/LocalStoreDuplicateTests|\
    -only-testing:PaeoniaAppTests/EncryptionRestoreTests|\
    -only-testing:PaeoniaAppTests/EncryptionSecondaryRestoreTests|\
    -only-testing:PaeoniaAppTests/EncryptionSuffixRestoreTests|\
    -only-testing:PaeoniaAppTests/EncryptionRewindRecoveryTests|\
    -only-testing:PaeoniaAppTests/EncryptionCapacityTests|\
    -only-testing:PaeoniaAppTests/EncryptionReplacementRetryTests|\
    -only-testing:PaeoniaAppTests/EncryptionProposalRestoreTests|\
    -only-testing:PaeoniaAppTests/EncryptionDeviceTests|\
    -only-testing:PaeoniaAppTests/EncryptionPairQRTests|\
    -only-testing:PaeoniaAppTests/EncryptionIllustrationTests|\
    -only-testing:PaeoniaAppTests/EncryptionCodeEntryTests|\
    -only-testing:PaeoniaAppTests/ContentRotationTests|\
    -only-testing:PaeoniaAppTests/EncryptionTrustTests|\
    -only-testing:PaeoniaAppTests/ContentKeyAccessTests|\
    -only-testing:PaeoniaAppTests/EncryptionLifecycleTests|\
    "-only-testing:PaeoniaAppTests/AppStoragePrivacyTests/oldAndRecreatedStoryFilesAreExcludedAndProtectedWithoutLosingTheSnapshot()"|\
    "-only-testing:PaeoniaAppTests/AppStoragePrivacyTests/leftoverPlaybackCopiesAreRemovedWithoutDisturbingPendingOrUnrelatedFiles()")
      AUTO_DEVICE=0; SAFE_SELECTION=1 ;;
    -only-testing:PaeoniaAppTests/ProfilePhotoFramingTests|-only-testing:PaeoniaAppTests/ProfilePhotoFramingTests/*|-only-testing:PaeoniaAppTests/WidgetLiveConnectionParseTests|-only-testing:PaeoniaAppTests/WidgetLiveConnectionParseTests/*) SAFE_SELECTION=1 ;;
    -only-testing*|-skip-testing*|-testPlan*|-xctestrun*) AUTO_DEVICE=0; UNSAFE_SELECTION=1 ;;
  esac
done
if [ "$SAFE_SELECTION" = "0" ]; then
  AUTO_DEVICE=0
fi
if [ "${INCLUDE_UI:-0}" = "1" ] || [ "${XCODE_TEST_AGENT_INCLUDE_UI_TESTS:-0}" = "1" ]; then
  AUTO_DEVICE=0
  UNSAFE_SELECTION=1
fi
if [ -z "$DESTINATION" ] && [ "$AUTO_DEVICE" = "1" ]; then
  DESTINATION="$(xa_physical_destination)"
fi
BUILD_DESTINATION='generic/platform=iOS Simulator'
case "$DESTINATION" in
  platform=iOS,*|platform=iOS)
    if [ "$SAFE_SELECTION" != "1" ] || [ "$UNSAFE_SELECTION" = "1" ]; then
      echo "Physical tests require audited device-safe -only-testing selections; use a simulator for other suites" >&2
      exit 2
    fi
    BUILD_DESTINATION='generic/platform=iOS' ;;
esac
if [ -n "$DESTINATION" ]; then
  SIMULATOR_LOCK=""
  DESTINATION_SIMULATOR="$(destination_simulator_name "$DESTINATION" || true)"
  case "$DESTINATION_SIMULATOR" in
    'Shared iPhone'|'Shared iPhone 2'|'Shared iPhone 3'|'Shared iPad'|'Shared iPhone Duo') SIMULATOR_LOCK="$DESTINATION_SIMULATOR" ;;
  esac
fi

if [ "$CONFIGURATION" = "Debug" ] && [ -z "${CI:-}" ]; then
  ./scripts/generate-ios-build-number.sh --if-missing >&2
else
  ./scripts/generate-ios-build-number.sh >&2
fi

COMMON_ARGS=(
  -quiet
  -project "$PROJECT_PATH"
  -scheme "$SCHEME_NAME"
  -configuration "$CONFIGURATION"
)
# A generic physical destination alone lets the app's SDKROOT=auto select
# a different platform from the test host on Xcode 27.
if [ "$BUILD_DESTINATION" = "generic/platform=iOS" ]; then
  COMMON_ARGS+=(-sdk iphoneos)
fi

# Only the unit tests run by default. The UI tests take about a minute more, so
# they run with --ui, or when an -only-testing or -skip-testing argument picks tests.
PICKS_TESTS=0
for arg in ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}; do
  case "$arg" in
    -only-testing*|-skip-testing*) PICKS_TESTS=1 ;;
  esac
done
if [ "$INCLUDE_UI" = "0" ] && [ "$PICKS_TESTS" = "0" ]; then
  COMMON_ARGS+=(-only-testing:PaeoniaAppTests)
fi

# The build gets the extra arguments without their destinations.
BUILD_EXTRA_ARGS=()
SKIP_NEXT=0
for arg in ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}; do
  if [ "$SKIP_NEXT" = "1" ]; then
    SKIP_NEXT=0
  elif [ "$arg" = "-destination" ]; then
    SKIP_NEXT=1
  else
    BUILD_EXTRA_ARGS+=("$arg")
  fi
done

QUEUED=0
COMPILED=0
TESTED=0
SIMULATOR=""

# What this run compiles besides the app: each selected test bundle and the
# other build arguments.
build_contents() {
  local arg
  for arg in "${COMMON_ARGS[@]}" ${BUILD_EXTRA_ARGS[@]+"${BUILD_EXTRA_ARGS[@]}"}; do
    case "$arg" in
      -only-testing:*) arg="${arg#-only-testing:}"; printf 'bundle %s\n' "${arg%%/*}" ;;
      *) printf '%s\n' "$arg" ;;
    esac
  done | sort -u | shasum | cut -d' ' -f1
}
BUILD_CONTENTS="$(build_contents)"

# Succeeds when the last build in this worktree already made what this run needs.
can_reuse_build() {
  local note products
  [ "${XCODE_TEST_AGENT_REBUILD:-0}" != 1 ] && [ -z "${CI:-}" ] || return 1
  note="$(xa_build_note "$CONFIGURATION" "$BUILD_DESTINATION")-tests"
  [ -f "$note" ] || return 1
  products="$(xa_derived_data "$PROJECT_PATH")"
  [ -n "$products" ] || return 1
  products="$products/Build/Products/$(basename "${note%-tests}")"
  xa_unchanged_since "$note" "$products/PaeoniaApp.app" || return 1
  [ "$(cat "$note")" = "$(xa_sources) $BUILD_CONTENTS" ]
}

# Type-checks this worktree's app files outside the queue. Fails only on errors
# a build would report too: a new image, project setting or package resolves
# only in a build, and so does anything while the worktree has no build.
typecheck_passes() {
  local base status=0
  [ "${XCODE_TEST_AGENT_TYPECHECK:-1}" = 1 ] && [ -z "${CI:-}" ] && [ -x ./scripts/app-typecheck ] || return 0
  [ -n "$(xa_derived_data "$PROJECT_PATH")" ] || return 0
  base="$(git merge-base HEAD main 2>/dev/null)" || return 0
  if { git diff --name-only "$base" -- ios; git ls-files --others --exclude-standard -- ios; } |
    grep -E '\.xcassets/|\.pbxproj$|\.xcconfig$|Package\.(resolved|swift)$' >/dev/null; then
    return 0
  fi
  ./scripts/app-typecheck >"$LOG_FILE" 2>&1 || status=$?
  [ "$status" = 1 ] || return 0
  xa_log "the changed app files do not compile, so nothing was queued. XCODE_TEST_AGENT_TYPECHECK=0 skips this check"
  return 1
}

EXIT_CODE=0
if can_reuse_build; then
  xa_log "nothing under ios/ changed since these tests were built, so using that build"
elif ! typecheck_passes; then
  EXIT_CODE=65
else
xa_build_starts "$CONFIGURATION" "$BUILD_DESTINATION"
set +e
QUEUE_START="$(date +%s)"
"${XA_XCODEBUILD[@]}" \
  "${COMMON_ARGS[@]}" \
  -resultBundlePath "$BUILD_BUNDLE" \
  -destination "$BUILD_DESTINATION" \
  build-for-testing \
  ${BUILD_EXTRA_ARGS[@]+"${BUILD_EXTRA_ARGS[@]}"} >"$LOG_FILE" 2>&1 &
XCODEBUILD_PID=$!
xa_start_heartbeat build
wait "$XCODEBUILD_PID"
EXIT_CODE=$?
XCODEBUILD_PID=""
xa_stop_heartbeat
xa_build_ends "$EXIT_CODE"
[ "$EXIT_CODE" -ne 0 ] || printf '%s %s\n' "$XA_NOTED_SOURCES" "$BUILD_CONTENTS" >"$XA_NOTE-tests"
COMPILE_START="$(xa_started "$QUEUE_START")"
QUEUED=$((COMPILE_START - QUEUE_START))
COMPILED=$(($(date +%s) - COMPILE_START))
fi
set +e

# split_selections prints "first" or "second" and one -only-testing argument per
# line, sharing out the UI tests by how many tests each selection holds. It
# prints nothing when the run has to stay on one simulator.
split_selections() {
  python3 - "$@" <<'PY'
import pathlib, re, sys
ui, rest = [], []
for argument in sys.argv[1:]:
    (ui if argument.startswith("-only-testing:PaeoniaAppUITests/") else rest).append(argument)
# Any other argument, such as -testLanguage, has to reach both runs, so it keeps them together.
if len(ui) < 2 or any(not argument.startswith("-only-testing:") for argument in rest):
    sys.exit()
tests = {}
for path in pathlib.Path("ios/PaeoniaAppUITests").rglob("*.swift"):
    name = None
    for line in path.read_text(encoding="utf-8").splitlines():
        if match := re.match(r"\s*(?:@\w+\s+)*(?:final\s+)?(?:class|extension)\s+(\w+)", line):
            name = match[1]
        elif name and re.match(r"\s*(?:@\w+\s+)*func test\w*\(", line):
            tests[name] = tests.get(name, 0) + 1
def size(argument):
    parts = argument.split(":", 1)[1].split("/")
    return 1 if len(parts) > 2 else tests.get(parts[1], 1)
halves = {"first": 0, "second": 0}
print("\n".join("first " + argument for argument in rest), end="\n" if rest else "")
for argument in sorted(ui, key=size, reverse=True):
    half = min(halves, key=halves.get)
    halves[half] += size(argument)
    print(half, argument)
PY
}

# Whether both shared iPhones are free and the Mac has room for a second one.
second_simulator_free() {
  [ "${XCODE_TEST_AGENT_SPLIT:-0}" != 0 ] && [ "$SIMULATOR_LOCK" = simulator ] || return 1
  [ "$(./scripts/lock status 2>/dev/null | grep -cE '^simulator(-2)? \(Shared iPhone( 2)?\): free$')" = 2 ] || return 1
  [ "${XCODE_TEST_AGENT_SPLIT:-0}" = always ] || python3 -c 'import os, sys; sys.exit(os.getloadavg()[0] > 2 * os.cpu_count())'
}

PARSED_BUNDLE="$BUILD_BUNDLE"
if [ "$EXIT_CODE" -eq 0 ]; then
  PARSED_BUNDLE="$RESULT_BUNDLE"
  PHASE_ARGS=(
    -parallel-testing-enabled NO
    # A hung test fails after two minutes instead of holding the simulator lock.
    -test-timeouts-enabled YES
    -default-test-execution-time-allowance 120
    # A failure otherwise runs `simctl diagnose`, which held the simulator for ten minutes.
    # The result bundle still keeps the failure, screenshots and UI hierarchy.
    -collect-test-diagnostics never
    test-without-building
  )
  TEST_ARGS=(
    "${COMMON_ARGS[@]}"
    -resultBundlePath "$RESULT_BUNDLE"
    "${PHASE_ARGS[@]}"
    ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
  )
  TEST_QUEUE_START="$(date +%s)"
  : >"$XA_STATUS_FILE"
  FIRST_ARGS=("${TEST_ARGS[@]}")
  if second_simulator_free; then
    SECOND_ARGS=()
    KEPT_ARGS=()
    while read -r half argument; do
      if [ "$half" = second ]; then SECOND_ARGS+=("$argument"); else KEPT_ARGS+=("$argument"); fi
    done < <(split_selections ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"})
    if [ "${#SECOND_ARGS[@]}" -gt 0 ]; then
      # A wait of zero minutes: another agent that took it first keeps it, and every test runs on one.
      PAEONIA_LOCK_WAIT_MINUTES=0 ./scripts/lock run "Shared iPhone 2" -- sh -c '
        log="$0"
        "$@" -destination "platform=iOS Simulator,id=$AGENT_SIMULATOR_UDID" >"$log" 2>&1 &
        child=$!
        trap "kill -TERM $child 2>/dev/null" TERM INT
        while :; do
          wait "$child"
          status=$?
          kill -0 "$child" 2>/dev/null || break
        done
        xcrun simctl ui "$AGENT_SIMULATOR_UDID" content_size large >/dev/null 2>&1
        exit "$status"
      ' "$SECOND_LOG" "${XA_XCODEBUILD[@]}" "${COMMON_ARGS[@]}" -resultBundlePath "$SECOND_BUNDLE" \
        "${PHASE_ARGS[@]}" "${SECOND_ARGS[@]}" 2>/dev/null &
      SECOND_PID=$!
      SECOND_HELD=""
      SECOND_DEADLINE=$((SECONDS + 10))
      while [ "$SECONDS" -lt "$SECOND_DEADLINE" ]; do
        SECOND_HELD="$(./scripts/lock status 2>/dev/null | grep -F "simulator-2 (Shared iPhone 2): held by $XA_ROOT ")"
        [ -z "$SECOND_HELD" ] && kill -0 "$SECOND_PID" 2>/dev/null || break
        sleep 0.3
      done
      if [ -n "$SECOND_HELD" ]; then
        xa_log "running ${#SECOND_ARGS[@]} of the UI selections on Shared iPhone 2 at the same time"
        FIRST_ARGS=("${COMMON_ARGS[@]}" -resultBundlePath "$FIRST_BUNDLE" "${PHASE_ARGS[@]}" "${KEPT_ARGS[@]}")
      else
        pkill -TERM -P "$SECOND_PID" 2>/dev/null
        xa_stop_xcodebuild "$SECOND_PID"
        SECOND_PID=""
      fi
    fi
  fi
  if [ -n "$SIMULATOR_LOCK" ]; then
    # Under the simulator's lock: note when it was taken and which simulator
    # it is, then test on it. A UI test can raise the system text size to AX5
    # (WelcomeDoodleJourneyUITests), so the run puts it back to Large for the
    # next agent, even after a failure.
    ./scripts/lock run "$SIMULATOR_LOCK" -- sh -c '
      log="$1"
      shift
      printf "%s|%s\n" "$(date +%s)" "$AGENT_SIMULATOR_NAME" >"$0"
      "$@" -destination "platform=iOS Simulator,id=$AGENT_SIMULATOR_UDID" >>"$log" 2>&1 &
      child=$!
      trap "kill -TERM $child 2>/dev/null" TERM INT
      while :; do
        wait "$child"
        status=$?
        kill -0 "$child" 2>/dev/null || break
      done
      xcrun simctl ui "$AGENT_SIMULATOR_UDID" content_size large >/dev/null 2>&1
      exit "$status"
    ' "$SIMULATOR_FILE" "$LOG_FILE" \
      "${XA_XCODEBUILD[@]}" "${FIRST_ARGS[@]}" &
  else
    printf "%s|\n" "$TEST_QUEUE_START" >"$SIMULATOR_FILE"
    "${XA_XCODEBUILD[@]}" "${FIRST_ARGS[@]}" \
      -destination "$DESTINATION" >>"$LOG_FILE" 2>&1 &
  fi
  XCODEBUILD_PID=$!
  xa_start_heartbeat tests
  wait "$XCODEBUILD_PID"
  EXIT_CODE=$?
  XCODEBUILD_PID=""
  xa_stop_heartbeat
  if [ -n "$SECOND_PID" ]; then
    wait "$SECOND_PID"
    SECOND_EXIT=$?
    SECOND_PID=""
    [ "$EXIT_CODE" -ne 0 ] || EXIT_CODE=$SECOND_EXIT
    cat "$SECOND_LOG" >>"$LOG_FILE" 2>/dev/null
    xcrun xcresulttool merge --output-path "$RESULT_BUNDLE" "$FIRST_BUNDLE" "$SECOND_BUNDLE" >>"$LOG_FILE" 2>&1
  fi
  IFS='|' read -r TEST_START SIMULATOR <"$SIMULATOR_FILE" || true
  TEST_START="$(xa_started "${TEST_START:-$(date +%s)}")"
  QUEUED=$((QUEUED + TEST_START - TEST_QUEUE_START))
  TESTED=$(($(date +%s) - TEST_START))
  if [ -n "$SIMULATOR" ]; then
    DESTINATION="platform=iOS Simulator,name=$SIMULATOR"
  fi
fi
set -e

STATUS="SUCCESS"
if [ "$EXIT_CODE" -ne 0 ]; then
  STATUS="FAILURE"
  xa_controller_messages "$LOG_FILE"
fi

XCRESULT_OK=0
if [ -d "$PARSED_BUNDLE" ]; then
  set +e
  xcrun xcresulttool get --legacy --format json --path "$PARSED_BUNDLE" >"$JSON_FILE" 2>/dev/null
  XCRESULT_EXIT=$?
  set -e
  if [ "$XCRESULT_EXIT" -eq 0 ] && [ -s "$JSON_FILE" ]; then
    XCRESULT_OK=1
  fi
fi

# Which tests ran, by name. Only a run that passed needs the proof.
if [ "$STATUS" = "SUCCESS" ]; then
  xcrun xcresulttool get test-results tests --path "$PARSED_BUNDLE" >"$TESTS_FILE" 2>/dev/null || true
fi

# Exits 1 when it turns a pass into a failure.
python3 - "$MODE" "$STATUS" "$JSON_FILE" "$PARSED_FILE" "$LOG_FILE" "$XCRESULT_OK" \
  "$DESTINATION" "$SCHEME_NAME" "$PARSED_BUNDLE" "$KEEP_ARTIFACTS" \
  "$QUEUED" "$COMPILED" "$TESTED" "$SIMULATOR" "$TESTS_FILE" \
  ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} <<'PY' || EXIT_CODE=$((EXIT_CODE == 0 ? 1 : EXIT_CODE))
import json
import sys
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

(
    mode,
    status,
    json_path,
    parsed_path,
    log_path,
    xcresult_ok,
    destination,
    scheme_name,
    result_bundle_path,
    keep_artifacts,
    queued,
    compiled,
    tested,
    simulator,
    tests_path,
) = sys.argv[1:16]
only_testing = [arg[len("-only-testing:"):] for arg in sys.argv[16:] if arg.startswith("-only-testing:")]
xcresult_ok = xcresult_ok == "1"
keep_artifacts = keep_artifacts == "1"

warnings = []
errors = []
test_failures = []
tests_count = None
tests_failed = None

def add_unique(target, value):
    value = (value or "").strip()
    if value and value not in target:
        target.append(value)

def unwrap(value):
    if isinstance(value, dict) and "_value" in value:
        return value["_value"]
    return value

def node_type_name(node):
    node_type = node.get("_type")
    if isinstance(node_type, dict):
        return unwrap(node_type.get("_name")) or ""
    return ""

def normalize_location(raw_location):
    if not raw_location:
        return ""

    parsed = urlparse(raw_location)
    if parsed.scheme != "file":
        return raw_location

    path = unquote(parsed.path)
    query = parse_qs(parsed.fragment)
    line = query.get("StartingLineNumber", [None])[0]
    if line:
        return f"{path}:{line}"
    return path

def build_issue_line(message, test_case_name="", location=""):
    prefix = test_case_name.strip()
    normalized_location = normalize_location(location)

    if prefix and normalized_location:
        return f"{prefix} [{normalized_location}]: {message}"
    if prefix:
        return f"{prefix}: {message}"
    if normalized_location:
        return f"{normalized_location}: {message}"
    return message

def extract_from_xcresult(data):
    global tests_count, tests_failed

    def walk(node):
        global tests_count, tests_failed

        if isinstance(node, dict):
            summary_type = str(node_type_name(node))
            issue_type = str(unwrap(node.get("issueType")) or "").lower()
            message = unwrap(node.get("message")) or ""
            test_case_name = str(unwrap(node.get("testCaseName")) or "")
            location = ""

            docloc = node.get("documentLocationInCreatingWorkspace")
            if isinstance(docloc, dict):
                location = unwrap(docloc.get("url")) or ""

            if issue_type and message:
                line = build_issue_line(message, test_case_name=test_case_name, location=location)
                if summary_type == "TestFailureIssueSummary" or test_case_name:
                    add_unique(test_failures, line)
                    add_unique(errors, line)
                elif "warning" in issue_type:
                    add_unique(warnings, line)
                elif "error" in issue_type:
                    add_unique(errors, line)

            metrics = node.get("metrics")
            if isinstance(metrics, dict):
                tests_count_value = unwrap(metrics.get("testsCount"))
                tests_failed_value = unwrap(metrics.get("testsFailedCount"))
                if tests_count_value is not None:
                    try:
                        parsed_tests_count = int(tests_count_value)
                        tests_count = max(tests_count or 0, parsed_tests_count)
                    except Exception:
                        pass
                if tests_failed_value is not None:
                    try:
                        parsed_tests_failed = int(tests_failed_value)
                        tests_failed = max(tests_failed or 0, parsed_tests_failed)
                    except Exception:
                        pass

            for value in node.values():
                walk(value)

        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(data)

if xcresult_ok:
    try:
        with open(json_path, "r", encoding="utf-8") as file:
            data = json.load(file)
        extract_from_xcresult(data)
    except Exception:
        pass

if not warnings or not errors or not test_failures:
    text = Path(log_path).read_text(encoding="utf-8", errors="replace")

    in_testing_failed = False
    for line in text.splitlines():
        normalized_line = line.strip()
        # xcodebuild lists why testing could not start under "Testing failed:".
        if normalized_line == "Testing failed:":
            in_testing_failed = True
            continue
        if in_testing_failed:
            if line.startswith(("\t", " ")) and normalized_line:
                add_unique(errors, normalized_line)
                continue
            in_testing_failed = False
        if " warning: " in line:
            add_unique(warnings, line)
        elif " error: " in line:
            add_unique(errors, line)
        elif normalized_line.startswith("Test Case '-[") and " failed (" in normalized_line:
            add_unique(test_failures, normalized_line)

if test_failures:
    for failure in test_failures:
        add_unique(errors, failure)

def test_cases(nodes, bundle=""):
    """Each test in the result as (bundle/suite/test(), whether it was skipped)."""
    for node in nodes:
        kind = node.get("nodeType", "")
        if kind == "Test Case":
            yield f"{bundle}/{node.get('nodeIdentifier', '')}", node.get("result") == "Skipped"
            continue
        inside = node.get("name", "") if kind.lower().endswith("test bundle") else bundle
        yield from test_cases(node.get("children", []), inside)

def reasons_nothing_ran():
    """Why a run that xcodebuild passed proves less than it was asked to."""
    try:
        cases = list(test_cases(json.loads(Path(tests_path).read_text(encoding="utf-8"))["testNodes"]))
    except (ValueError, KeyError):
        return None, ["The result bundle does not say which tests ran, so this run proves nothing."]
    reasons = []
    for wanted in only_testing:
        # An XCTest id works with or without its parentheses.
        ran = [skipped for name, skipped in cases
               if name in (wanted, wanted + "()") or name.startswith(wanted + "/")]
        if not ran:
            reason = f"-only-testing:{wanted} matched no test."
            if wanted.count("/") >= 2 and not wanted.endswith(")"):
                reason += (f" A Swift Testing function needs its parentheses: '-only-testing:{wanted}()',"
                           " or its argument labels, such as 'name(seed:)'.")
            reasons.append(reason)
        elif all(ran):
            reasons.append(f"-only-testing:{wanted} ran nothing, because every test it matched was skipped.")
    if not reasons and all(skipped for _, skipped in cases):
        reasons.append("This run ran no test.")
    return sum(skipped for _, skipped in cases), reasons

tests_skipped = None
xcodebuild_passed = status == "SUCCESS"
if xcodebuild_passed:
    tests_skipped, reasons = reasons_nothing_ran()
    if reasons:
        status = "FAILURE"
        errors = reasons + errors

payload = {
    "status": status,
    "scheme": scheme_name,
    "destination": destination,
    "tests_count": tests_count,
    "tests_failed": tests_failed,
    "tests_skipped": tests_skipped,
    "warnings": warnings,
    "errors": errors,
    "test_failures": test_failures,
    "log_path": log_path if keep_artifacts else None,
    "result_bundle_path": result_bundle_path if keep_artifacts else None,
    "queued": int(queued),
    "compiled": int(compiled),
    "tested": int(tested),
    "simulator": simulator or None,
}

Path(parsed_path).write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")

if mode == "json":
    print(json.dumps(payload, ensure_ascii=False))
else:
    print(f"STATUS: {status}")
    print(f"SCHEME: {scheme_name}")
    print(f"DESTINATION: {destination}")
    if tests_count is not None or tests_failed is not None:
        print(f"TESTS: total={tests_count if tests_count is not None else 'unknown'} failed={tests_failed if tests_failed is not None else 'unknown'}"
              + (f" skipped={tests_skipped}" if tests_skipped else ""))
    if not xcodebuild_passed and not tests_count:
        print("NO TESTS RAN: the build or the test launch failed. See ERRORS below.")
    print()
    if errors:
        print("ERRORS:")
        for error in errors:
            print(error)
        print()
    elif status != "SUCCESS":
        tail = [
            line for line in Path(log_path).read_text(encoding="utf-8", errors="replace").splitlines()
            if line.strip() and " warning: " not in line
        ][-30:]
        print("ERRORS: none parsed. Last lines of the xcodebuild log:")
        for line in tail:
            print(line)
        print()
    if test_failures:
        print("TEST FAILURES:")
        for failure in test_failures:
            print(failure)
        print()
    if warnings:
        print("WARNINGS:")
        for warning in warnings:
            print(warning)
    # The last line, so `| tail -1` keeps it. queued is the time spent waiting
    # in the build queue and for a simulator or phone.
    print()
    summary = f"SUMMARY: {status} queued={queued}s compiled={compiled}s tested={tested}s"
    print(summary + (f' simulator="{simulator}"' if simulator else ""))

if xcodebuild_passed and status != "SUCCESS":
    sys.exit(1)
PY

exit "$EXIT_CODE"
