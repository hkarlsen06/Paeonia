#!/usr/bin/env bash
# Selects Xcode for this process only. DEVELOPER_DIR wins when set. Otherwise the
# newest iOS SDK installed wins, so the custom Siri tools, which need SDK 27.3
# (ios/SiriAI.xcconfig), keep compiling while only a beta has it.
paeonia_sdk_number() {
  local major minor patch
  IFS=. read -r major minor patch _ <<< "$1"
  [[ "$major" =~ ^[0-9]+$ && "${minor:-0}" =~ ^[0-9]+$ && "${patch:-0}" =~ ^[0-9]+$ ]] || return 1
  echo $(( major * 10000 + ${minor:-0} * 100 + ${patch:-0} ))
}

# Only a beta ships BetaVersion.plist. Build numbers can't tell: Xcode 16.2 shipped as 16C5032a.
paeonia_is_release_xcode() {
  [ -f "$1/../version.plist" ] && [ ! -e "$1/../Resources/BetaVersion.plist" ]
}

paeonia_select_xcode() {
  local candidate version number best="" best_number=0 stable_siri=""
  local repo_root
  repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  local installed=("${DEVELOPER_DIR:-}" "$(xcode-select -p 2>/dev/null || true)" /Applications/Xcode*.app/Contents/Developer)
  for candidate in "${installed[@]}"; do
    [ -d "$candidate" ] || continue
    version="$(DEVELOPER_DIR="$candidate" xcrun --sdk iphoneos --show-sdk-version 2>/dev/null)" || continue
    number="$(paeonia_sdk_number "$version")" || continue
    (( number >= 270000 )) || continue
    if (( number >= 270300 )) && [ -z "$stable_siri" ] && paeonia_is_release_xcode "$candidate"; then
      stable_siri="$candidate"
    fi
    if [ -n "${DEVELOPER_DIR:-}" ]; then
      [ "$candidate" = "$DEVELOPER_DIR" ] && [ -z "$best" ] && best="$candidate" && best_number="$number"
    elif (( number > best_number )); then
      best="$candidate"
      best_number="$number"
    fi
  done

  if [ -z "$best" ]; then
    echo "Paeonia requires Xcode with iOS SDK 27.0 or newer${DEVELOPER_DIR:+ at DEVELOPER_DIR=$DEVELOPER_DIR}. Install it in /Applications or set DEVELOPER_DIR to its Contents/Developer directory." >&2
    return 1
  fi
  if (( best_number < 270300 )); then
    echo "[paeonia-xcode] $best has iOS SDK $(( best_number / 10000 )).$(( best_number / 100 % 100 )), so this build leaves out the custom Siri tools, which need SDK 27.3 (ios/SiriAI.xcconfig)." >&2
  fi
  if [ -n "$stable_siri" ] && [ -f "$repo_root/ios/SiriAI.xcconfig" ]; then
    echo "[paeonia-xcode] NOTICE: $stable_siri is a stable Xcode with iOS SDK 27.3 or newer. Delete the SIRI_AI gate now. ios/SiriAI.xcconfig lists every part of it." >&2
  fi
  printf '%s\n' "$best"
}

PAEONIA_SELECTED_DEVELOPER_DIR="$(paeonia_select_xcode)" || return 1
export DEVELOPER_DIR="$PAEONIA_SELECTED_DEVELOPER_DIR"
unset PAEONIA_SELECTED_DEVELOPER_DIR
unset -f paeonia_select_xcode paeonia_sdk_number paeonia_is_release_xcode
