#!/bin/zsh
# Captures the raw Mac App Store screenshots (STORE-03): presenter, drawing and navigator in
# en, de and fr, rendered by the app itself through the Mac snapshot target. No screen
# capture API is used. Writes mac-<lang>-<frame>.png into the raw folder (default build/store-raw).
#
# Usage, from the repository root:
#   Tools/StoreScreenshots/capture-mac.sh [--raw <folder>] [--export-only] [xcodebuild settings…]
# --export-only skips the test run and exports build/MacSnapshots.xcresult, e.g. after running
# the xcodebuild command below on its own.
set -euo pipefail

raw=build/store-raw
run=1
while [[ $# -gt 0 ]]; do
  case $1 in
    --raw) raw=$2; shift 2 ;;
    --export-only) run=0; shift ;;
    *) break ;;
  esac
done

if (( run )); then
rm -rf build/MacSnapshots.xcresult
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilotMacSnapshots -testPlan StoreCaptures \
  -only-testing:SlidePilotMacSnapshots/StoreCaptures \
  -destination 'platform=macOS,arch=arm64' -resultBundlePath ./build/MacSnapshots.xcresult \
  -quiet test "$@"
fi
python3 -I scripts/export-mac-snapshots.py

mkdir -p "$raw"
for file in .pr-screenshots/mac/mac-store-*.png; do
  name=${file:t}
  cp "$file" "$raw/mac-${name#mac-store-}"
done
ls "$raw"/mac-*.png
