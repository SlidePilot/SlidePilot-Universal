#!/bin/zsh
# Shows which raw captures render.sh needs (docs/store-screenshots.md) are in the raw folder
# and, for each device with missing ones, what to run next. Exits 1 if any is missing.
#
# Usage, from the repository root:
#   Tools/StoreScreenshots/check-raws.sh [--complete] [<raw folder>]      (default build/store-raw)
# --complete prints only the complete devices (mac iphone ipad duo-out duo-in), one per line.
set -euo pipefail

list=0
if [[ ${1:-} == --complete ]]; then list=1; shift; fi
raw=${1:-build/store-raw}
typeset -A frames next
frames=(
  mac     "presenter draw navigator"
  iphone  "presenter remote draw navigator"
  ipad    "presenter draw navigator"
  duo-out "presenter draw navigator"
  duo-in  "presenter draw navigator"
)
next=(
  mac     "Tools/StoreScreenshots/capture-mac.sh"
  iphone  "Tools/StoreScreenshots/capture-ios.sh <UDID of a 6.9-inch iPhone simulator, e.g. iPhone 17 Pro Max>"
  ipad    "Tools/StoreScreenshots/capture-ios.sh <UDID of the iPad Pro 13-inch (M5) simulator>"
  duo-out "Fold the iPhone Duo in Simulator, then: Tools/StoreScreenshots/capture-ios.sh <UDID of the iPhone Duo>"
  duo-in  "Unfold the iPhone Duo in Simulator, then: Tools/StoreScreenshots/capture-ios.sh <UDID of the iPhone Duo>"
)

(( list )) || print "Raw captures in $raw (3 languages each):"
incomplete=0
for device in mac iphone ipad duo-out duo-in; do
  integer found=0 total=0
  absent=()
  for lang in en de fr; do
    for frame in ${=frames[$device]}; do
      (( ++total ))
      if [[ -f $raw/$device-$lang-$frame.png ]]; then (( ++found )); else absent+=($lang-$frame); fi
    done
  done
  if (( list )); then
    (( found == total )) && print $device
    continue
  fi
  if (( found == total )); then
    printf '  OK       %-8s %2d/%d\n' $device $found $total
  else
    (( ++incomplete ))
    (( found )) && missing="missing: ${(j:, :)absent}" || missing="none captured yet"
    printf '  MISSING  %-8s %2d/%d  (%s)\n' $device $found $total "$missing"
    printf '           next: %s\n' "${next[$device]}"
  fi
done

(( list )) && exit 0
if (( incomplete )); then
  print "Not complete yet. render.sh can render the complete devices only, e.g. without the Duo:"
  print "  Tools/StoreScreenshots/render.sh --raw $raw --device iphone --device iphone63 --device ipad --device mac"
  exit 1
fi
print "All 108 images can be rendered: Tools/StoreScreenshots/render.sh --raw $raw"
