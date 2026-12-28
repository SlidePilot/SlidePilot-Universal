#!/bin/zsh
# Shows which raw captures render.sh needs (docs/store-screenshots.md) are in the raw folder.
# Exits 1 if any is missing.
#
# Usage, from the repository root:
#   Tools/StoreScreenshots/check-raws.sh [--complete] [<raw folder>]      (default build/store-raw)
# --complete prints only the complete devices (mac iphone ipad duo-out duo-in), one per line.
set -euo pipefail

# The languages are the caption files.
langs=(${0:A:h}/captions/*.json(:t:r))
list=0
if [[ ${1:-} == --complete ]]; then list=1; shift; fi
raw=${1:-build/store-raw}
typeset -A frames=(
  mac     "presenter draw navigator"
  iphone  "presenter remote draw navigator"
  ipad    "presenter draw navigator"
  duo-out "remote"
  duo-in  "presenter draw navigator"
)
if [[ -t 1 ]]; then GREEN=$'\e[32m' RED=$'\e[31m' DIM=$'\e[2m' RESET=$'\e[0m'; else GREEN= RED= DIM= RESET=; fi

(( list )) || print "Raw captures in ${raw#$PWD/}:"
incomplete=0
for device in mac iphone ipad duo-out duo-in; do
  integer found=0 total=0
  absent=()
  for lang in $langs; do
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
    printf "  ${GREEN}✓${RESET} %-8s %2d/%d\n" $device $found $total
  else
    (( ++incomplete ))
    (( found )) && missing="missing ${(j:, :)absent}" || missing="none yet"
    printf "  ${RED}✗${RESET} %-8s %2d/%d  ${DIM}%s${RESET}\n" $device $found $total "$missing"
  fi
done
(( list )) && exit 0
(( ! incomplete ))
