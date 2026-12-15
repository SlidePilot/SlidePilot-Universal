#!/bin/zsh
# Uploads the rendered App Store screenshots to App Store Connect (STORE-04, docs/store-screenshots.md).
# Usage (from the repository root):
#   Tools/StoreScreenshots/upload.sh [--images <folder>] [--device mac] [--dry-run] [--check]
# --images defaults to build/store-screenshots. --device (repeatable) narrows the run.
# --check only checks the images. --dry-run reads App Store Connect and changes nothing.
# Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_PRIVATE_KEY in the environment (the workflow
# store-upload.yml sets them from repository secrets). The bundle ID comes from Config/Shared.xcconfig.
set -euo pipefail

repo=${0:A:h:h:h}
tool=$repo/Tools/StoreScreenshots
work=$repo/build/StoreUpload
images=$repo/build/store-screenshots

args=()
while (( $# )); do
    case $1 in
        --images) images=${2:A}; shift 2 ;;
        --device) args+=($1 $2); shift 2 ;;
        --dry-run|--check) args+=($1); shift ;;
        *) print -u2 "unknown option $1"; exit 2 ;;
    esac
done

prefix=$(sed -n 's/^BUNDLE_ID_PREFIX *= *//p' $repo/Config/Shared.xcconfig)
[[ -n $prefix ]] || { print -u2 "BUNDLE_ID_PREFIX not found in Config/Shared.xcconfig"; exit 1; }

print "Compiling the uploader…"
mkdir -p $work/tmp $work/module-cache
# swiftc writes temporary files; keep them inside the repository (the system temp folder may be blocked).
TMPDIR=$work/tmp swiftc -O -swift-version 6 -default-isolation MainActor -warnings-as-errors \
    -module-cache-path $work/module-cache -o $work/upload $tool/Upload/*.swift

$work/upload --layouts $tool/layouts.json --images $images --bundle-id $prefix.SlidePilot $args
