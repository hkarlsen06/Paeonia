#!/usr/bin/env bash
# Selects Xcode for this process only: DEVELOPER_DIR when set, otherwise
# xcode-select's Xcode, otherwise the first one in /Applications. It must have
# iOS SDK 27.3 or newer, which the Siri tools need.
paeonia_sdk_number() {
  local major minor patch
  IFS=. read -r major minor patch _ <<< "$1"
  [[ "$major" =~ ^[0-9]+$ && "${minor:-0}" =~ ^[0-9]+$ && "${patch:-0}" =~ ^[0-9]+$ ]] || return 1
  echo $(( major * 10000 + ${minor:-0} * 100 + ${patch:-0} ))
}

paeonia_select_xcode() {
  local candidate version number
  local installed=("$(xcode-select -p 2>/dev/null || true)" /Applications/Xcode*.app/Contents/Developer)
  [ -n "${DEVELOPER_DIR:-}" ] && installed=("$DEVELOPER_DIR")
  for candidate in "${installed[@]}"; do
    [ -d "$candidate" ] || continue
    version="$(DEVELOPER_DIR="$candidate" xcrun --sdk iphoneos --show-sdk-version 2>/dev/null)" || continue
    number="$(paeonia_sdk_number "$version")" || continue
    if (( number >= 270300 )); then
      printf '%s\n' "$candidate"
      return
    fi
  done
  echo "Paeonia requires Xcode with iOS SDK 27.3 or newer${DEVELOPER_DIR:+ at DEVELOPER_DIR=$DEVELOPER_DIR}. Install it in /Applications or set DEVELOPER_DIR to its Contents/Developer directory." >&2
  return 1
}

PAEONIA_SELECTED_DEVELOPER_DIR="$(paeonia_select_xcode)" || return 1
export DEVELOPER_DIR="$PAEONIA_SELECTED_DEVELOPER_DIR"
unset PAEONIA_SELECTED_DEVELOPER_DIR
unset -f paeonia_select_xcode paeonia_sdk_number
