#!/bin/zsh
# Captures the raw Mac App Store screenshots (STORE-03): presenter, drawing and navigator in
# every store language, rendered by the app itself through the Mac snapshot target. No screen
# capture API is used. Writes mac-<lang>-<frame>.png into the raw folder (default build/store-raw).
#
# Usage, from the repository root:
#   Tools/StoreScreenshots/capture-mac.sh [--raw <folder>] [--export-only] [--verbose] [xcodebuild settings…]
# --verbose shows xcodebuild's full output (make-screenshots.sh reads it for its live line).
# --export-only skips the test run and exports build/MacSnapshots.xcresult, e.g. after running
# the xcodebuild command below on its own.
set -euo pipefail

raw=build/store-raw
run=1
quiet=(-quiet)
while [[ $# -gt 0 ]]; do
  case $1 in
    --raw) raw=$2; shift 2 ;;
    --export-only) run=0; shift ;;
    --verbose) quiet=(); shift ;;
    *) break ;;
  esac
done

step() { print "\n==> $*"; }

if (( run )); then
step "Rendering the Mac captures in all languages (a few minutes; windows open briefly)"
rm -rf build/MacSnapshots.xcresult
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilotMacSnapshots -testPlan StoreCaptures \
  -only-testing:SlidePilotMacSnapshots/StoreCaptures \
  -destination 'platform=macOS,arch=arm64' -resultBundlePath ./build/MacSnapshots.xcresult \
  $quiet test "$@"
fi
step "Exporting them into $raw"
python3 -I scripts/export-mac-snapshots.py >/dev/null
files=(.pr-screenshots/mac/mac-store-*.png(N))
if (( ! $#files )); then
  print -u2 "No store captures in build/MacSnapshots.xcresult. Run the script without --export-only."
  exit 1
fi
mkdir -p "$raw"
for file in $files; do
  name=${file:t}
  cp "$file" "$raw/mac-${name#mac-store-}"
  print "  mac-${name#mac-store-}"
done

step "Status of all raws"
Tools/StoreScreenshots/check-raws.sh "$raw" || true
