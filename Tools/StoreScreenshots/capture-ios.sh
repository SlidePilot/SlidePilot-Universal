#!/bin/zsh
# Captures the raw iPhone, iPhone Duo and iPad App Store screenshots (STORE-03) in every store language
# with the UI tests in SlidePilotStoreCaptures: each test opens the store fixture from the
# document browser in a debug scene and saves <device>-<lang>-<frame>.png into the raw folder
# (default build/store-raw). The remote frame runs on the iPhone and the folded iPhone Duo, against
# the debug demo host.
#
# Usage, from the repository root, once per simulator:
#   Tools/StoreScreenshots/capture-ios.sh <simulator UDID> [--raw <folder>] [--lang <lang>] [--no-build] [--verbose] [xcodebuild settings…]
# --lang captures one language only (e.g. pt-BR); --no-build reuses an earlier build-for-testing in
# build/StoreCapturesIOS; --verbose shows xcodebuild's full output. make-screenshots.sh uses all three.
# Find the UDID with: xcrun simctl list devices available
# The script boots the simulator, prepares its Files storage, copies the fixtures and sets the
# status bar to 9:41. The tests turn the device themselves (iPad landscape, iPhone portrait).
# iPhone Duo: run the script twice, once folded in portrait (outer display, duo-out: the remote)
# and once unfolded in landscape (inner display, duo-in: presenter, draw, navigator). Fold or
# unfold and turn it in Device Hub before each run: neither simctl nor XCTest can set the hinge,
# and Simulator ignores the tests' rotation on the Duo. The tests stop with a hint if it is turned
# the wrong way.
set -euo pipefail

udid=${1:?usage: capture-ios.sh <simulator UDID> [--raw <folder>] [--lang <lang>] [--no-build] [xcodebuild settings…]}
shift
raw=build/store-raw
configuration=()
action=test
quiet=(-quiet)
while (( $# )); do
  case $1 in
    --raw) raw=$2; shift 2 ;;
    --lang) configuration=(-only-test-configuration $2); shift 2 ;;
    --no-build) action=test-without-building; shift ;;
    --verbose) quiet=(); shift ;;
    *) break ;;
  esac
done
mkdir -p "$raw"
raw=${raw:A}

step() { print "\n==> $*"; }

name=$(xcrun simctl list devices | sed -n "s/^ *\(.*\) ($udid).*/\1/p")
[[ -n $name ]] || { print -u2 "No simulator with UDID $udid. List them with: xcrun simctl list devices available"; exit 64; }
print "Capturing store raws on $name into $raw"
if [[ $name == *Duo* ]]; then
  print "iPhone Duo: the tests capture the lit display, folded duo-out in portrait and unfolded duo-in in landscape."
  print "Fold or unfold and turn it in Device Hub first; then run again for the other one."
fi

step "1/4 Booting the simulator"
xcrun simctl bootstatus "$udid" -b >/dev/null
print "booted"

step "2/4 Copying the fixtures"
if ! scripts/sim-copy-fixtures.sh "$udid" 2>/dev/null; then
  # The local Files storage exists only after the Files app ran once.
  print "Opening the Files app once to create its storage…"
  xcrun simctl launch "$udid" com.apple.DocumentsApp >/dev/null
  sleep 8
  xcrun simctl terminate "$udid" com.apple.DocumentsApp >/dev/null 2>&1 || true
  scripts/sim-copy-fixtures.sh "$udid"
fi

step "3/4 Setting the status bar to 9:41"
xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
print "done"

step "4/4 Running the UI tests (${configuration[2]:-all languages}; a few minutes, the simulator shows each step)"
marker=$(mktemp)
result=build/StoreCapturesIOS-$udid.xcresult
rm -rf "$result" "$raw/capture-error.txt" "$raw/capture-activity.txt" "$raw/not-found.txt" "$raw"/*-not-found.png(N)
if ! TEST_RUNNER_STORE_RAW_DIR=$raw xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilotStoreCaptures \
  -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/StoreCapturesIOS \
  -resultBundlePath "$result" $configuration $quiet $action "$@"; then
  print -u2 "\nThe UI tests failed."
  if [[ -f $raw/capture-error.txt ]]; then
    print -u2 "Reason: $(<$raw/capture-error.txt)"
  else
    print -u2 "Details: open $result in Xcode."
  fi
  exit 1
fi

step "Captured in this run"
find "$raw" -name '*.png' -newer "$marker" -exec basename {} \; | sort | sed 's/^/  /'
rm -f "$marker"

step "Status of all raws"
Tools/StoreScreenshots/check-raws.sh "$raw" || true
