#!/usr/bin/env bash
set -euo pipefail

[[ $# == 2 ]] || { echo "usage: $0 PREVIOUS_INFO_PLIST NEW_BUILD" >&2; exit 1; }
: "${WHISKER_SPARKLE_PUBLIC_KEY:?Missing Sparkle public key}"

previous_build="$(plutil -extract CFBundleVersion raw -o - "$1")"
if [[ ! "$previous_build" =~ ^[0-9]+$ || ! "$2" =~ ^[0-9]+$ ]]; then
  echo "error: expected numeric build numbers (previous: '$previous_build', new: '$2')" >&2
  exit 1
fi
if (( 10#$2 <= 10#$previous_build )); then
  echo "error: build $2 must be higher than the previous build ($previous_build) to be offered as an update" >&2
  exit 1
fi

if ! previous_key="$(plutil -extract SUPublicEDKey raw -o - "$1")" || [[ "$previous_key" != "$WHISKER_SPARKLE_PUBLIC_KEY" ]]; then
  echo "error: the configured Sparkle public key must match SUPublicEDKey in the previous stable release" >&2
  exit 1
fi
echo "Build $2 follows build $previous_build and keeps its update key."
