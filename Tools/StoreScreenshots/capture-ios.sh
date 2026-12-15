#!/bin/zsh
# Captures the raw iPhone, iPhone Duo and iPad App Store screenshots (STORE-03) in en, de and fr
# with the UI tests in SlidePilotStoreCaptures: each test opens the store fixture from the
# document browser in a debug scene and saves <device>-<lang>-<frame>.png into the raw folder
# (default build/store-raw). The remote frame runs on the iPhone only, against the debug demo host.
#
# Usage, from the repository root, once per simulator:
#   Tools/StoreScreenshots/capture-ios.sh <simulator UDID> [--raw <folder>] [xcodebuild settings…]
# The simulator must be booted. The script copies the fixtures and sets the status bar to 9:41.
# iPhone Duo: run it twice, folded (duo-out) and unfolded in portrait (duo-in); set the posture
# and rotation in Simulator first.
set -euo pipefail

udid=${1:?usage: capture-ios.sh <simulator UDID> [--raw <folder>] [xcodebuild settings…]}
shift
raw=build/store-raw
if [[ ${1:-} == --raw ]]; then raw=$2; shift 2; fi
mkdir -p "$raw"
raw=${raw:A}

scripts/sim-copy-fixtures.sh "$udid"
xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100

result=build/StoreCapturesIOS-$udid.xcresult
rm -rf "$result"
TEST_RUNNER_STORE_RAW_DIR=$raw xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilotStoreCaptures \
  -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/StoreCapturesIOS \
  -resultBundlePath "$result" -quiet test "$@"
ls "$raw"
