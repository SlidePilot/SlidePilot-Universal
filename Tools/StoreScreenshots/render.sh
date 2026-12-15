#!/bin/zsh
# Renders the App Store screenshots into build/store-screenshots/<device>-<lang>/.
# Usage (from the repository root):
#   Tools/StoreScreenshots/render.sh [--raw <folder>] [--lang en] [--device iphone] [--frame presenter]
# --raw defaults to build/store-raw. --lang, --device and --frame are repeatable and narrow the run.
# See docs/store-screenshots.md.
set -euo pipefail

repo=${0:A:h:h:h}
tool=$repo/Tools/StoreScreenshots
work=$repo/build/StoreScreenshots
out=$repo/build/store-screenshots
raw=$repo/build/store-raw

args=()
while (( $# )); do
    case $1 in
        --raw) raw=${2:A}; shift 2 ;;
        --lang|--device|--frame) args+=($1 $2); shift 2 ;;
        *) print -u2 "unknown option $1"; exit 2 ;;
    esac
done

# Without a filter, all 108 images need all raws: say which are missing before compiling.
if (( ! $#args )); then
    $tool/check-raws.sh $raw || { print -u2 "Capture the missing raws first, or render part with --device."; exit 1; }
fi

print "Compiling the composer…"
mkdir -p $work/tmp $work/module-cache
# swiftc writes temporary files; keep them inside the repository (the system temp folder may be blocked).
TMPDIR=$work/tmp swiftc -O -swift-version 6 -default-isolation MainActor -warnings-as-errors \
    -module-cache-path $work/module-cache -o $work/compose $tool/Sources/*.swift

print "Rendering into $out…"
$work/compose --root $tool --fixtures $repo/Fixtures --raw $raw --out $out $args
