#!/bin/zsh
# Makes all App Store screenshots on this Mac in one run (STORE-03): captures the Mac, iPhone,
# iPad and iPhone Duo raws with capture-mac.sh and capture-ios.sh, then renders with render.sh.
# It picks the simulators, asks only when there is a choice, and waits for the one manual step:
# folding or unfolding the iPhone Duo in Simulator, which it detects by itself.
#
# Usage, from the repository root (Mac unlocked; windows and Simulator come to the front):
#   Tools/StoreScreenshots/make-screenshots.sh [--raw <folder>]      (default build/store-raw)
# See docs/store-screenshots.md.
set -uo pipefail

cd ${0:A:h:h:h}
tools=Tools/StoreScreenshots
raw=build/store-raw
if [[ ${1:-} == --raw ]]; then raw=$2; shift 2; fi
mkdir -p $raw build
raw=${raw:A}
work=$(mktemp -d)
trap 'rm -rf $work' EXIT

say()   { print -P "\n%B==> $*%b"; }
note()  { print "    $*"; }
ask()   { local answer; read "answer?    $1 " ; print -r -- $answer; }

# MARK: - What to capture

# Order of the run; the Duo comes last because it needs the manual steps.
all=(mac iphone ipad duo-out duo-in)
typeset -A label=(
  mac "Mac" iphone "iPhone 6.9-inch" ipad "iPad 13-inch"
  duo-out "iPhone Duo, folded (outer display)" duo-in "iPhone Duo, unfolded (inner display)"
)

say "SlidePilot App Store screenshots"
$tools/check-raws.sh $raw
complete=(${(f)"$($tools/check-raws.sh --complete $raw)"})
todo=(${all:|complete})

if (( $#complete )); then
  print "\n    What do you want to capture?"
  print "      1) Only what is missing (${(j:, :)todo:-nothing})"
  print "      2) Everything anew"
  print "      3) Choose devices"
  case $(ask "Choice [1]:") in
    2) todo=($all) ;;
    3) todo=()
       for device in $all; do
         [[ $(ask "Capture ${label[$device]}? [y/N]") == [yY]* ]] && todo+=($device)
       done ;;
  esac
fi

# MARK: - Simulators

# Prints "udid<TAB>name (runtime)<TAB>state" for available simulators whose name matches $1.
simulators() {
  xcrun simctl list devices available --json | python3 -I -c '
import json, re, sys
pattern = re.compile(sys.argv[1])
rows = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"(iOS|xrOS|tvOS|watchOS)-(\d+)-(\d+)", runtime)
    version = f"{match[1]} {match[2]}.{match[3]}" if match else runtime
    for d in devices:
        if pattern.search(d["name"]):
            rows.append((d["state"] != "Booted", runtime, d["udid"], d["name"] + " (" + version + ")", d["state"]))
rows.sort(key=lambda r: (r[0], [-int(n) for n in re.findall(r"\d+", r[1])]))
for row in rows:
    print("\t".join(row[2:]))
' "$1"
}

# Sets $udid to the simulator for $2 (a label), matching $1; asks if there are several.
typeset -A udids
pick() {
  local rows=(${(f)"$(simulators $1)"}) choice
  if (( ! $#rows )); then
    note "No $2 simulator found. Add one in Xcode (Window › Devices and Simulators) and run again."
    return 1
  fi
  if (( $#rows == 1 )); then
    udid=${rows[1]%%$'\t'*}
  else
    print "    Several $2 simulators:"
    local i
    for i in {1..$#rows}; do print "      $i) ${${rows[$i]#*$'\t'}%%$'\t'*}  [${rows[$i]##*$'\t'}]"; done
    choice=$(ask "Which one? [1]:")
    [[ $choice == <1-> && $choice -le $#rows ]] || choice=1
    udid=${rows[$choice]%%$'\t'*}
  fi
  local row=${(M)rows:#$udid*}
  note "$2: ${${row#*$'\t'}%%$'\t'*}"
}

needs() { (( ${todo[(Ie)$1]} )); }
if needs iphone || needs ipad || needs duo-out || needs duo-in; then
  say "Simulators"
  if needs iphone; then pick 'iPhone (1[6-9]|[2-9][0-9]) Pro Max' "iPhone 6.9-inch" && udids[iphone]=$udid || todo=(${todo:#iphone}); fi
  if needs ipad; then pick '^iPad Pro 13-inch' "iPad 13-inch" && udids[ipad]=$udid || todo=(${todo:#ipad}); fi
  if needs duo-out || needs duo-in; then
    if pick 'iPhone Duo' "iPhone Duo"; then udids[duo-out]=$udid; udids[duo-in]=$udid
    else todo=(${todo:#duo-*}); fi
  fi
fi

if (( ! $#todo )); then
  note "Nothing to capture."
fi

# MARK: - iPhone Duo posture

# Prints "in" or "out": the lit display of the Duo (the dark one gives a tiny, black PNG),
# or nothing if that cannot be told.
lit_display() {
  local displays=(${(f)"$(xcrun simctl io $1 screenshot $work/probe.png 2>&1 | sed -n 's/.*--display=\([0-9]*\).* \([0-9]*x[0-9]*\)$/\1 \2/p')"})
  local entry n size best="" bestBytes=0 bytes
  for entry in $displays; do
    n=${entry% *}; size=${entry#* }
    xcrun simctl io $1 screenshot --display=$n $work/display-$n.png >/dev/null 2>&1 || continue
    bytes=$(stat -f %z $work/display-$n.png)
    if (( bytes > bestBytes )); then bestBytes=$bytes; best=$size; fi
  done
  (( bestBytes > 500000 )) || return 0
  case $best in
    1398x2034|2034x1398) print out ;;
    2007x2853|2853x2007|2006x2852|2852x2006) print in ;;
  esac
}

# Waits until the Duo shows the display of $2 (in/out); Enter continues anyway, s skips.
wait_for_posture() {
  local want=$2 state key
  [[ $want == out ]] && state=folded || state=unfolded
  if [[ $(lit_display $1) == $want ]]; then
    note "The iPhone Duo is $state."
    return 0
  fi
  open -a Simulator 2>/dev/null
  note "In Simulator, ${state%ed} the iPhone Duo and turn it to portrait."
  note "Waiting until it is $state… (Enter: go on anyway, s: skip)"
  while true; do
    if read -s -t 3 -k 1 key; then
      [[ $key == [sS] ]] && return 1
      return 0
    fi
    if [[ $(lit_display $1) == $want ]]; then
      note "Detected: $state."
      sleep 2
      return 0
    fi
  done
}

# MARK: - Capture

# Runs a capture command until it succeeds; on a failure asks what to do.
run_capture() {
  local answer
  while true; do
    "$@" && return 0
    if [[ -f $raw/capture-error.txt && $(<$raw/capture-error.txt) == *landscape* ]]; then
      answer=$(ask "Turn the iPhone Duo to portrait in Simulator (Device › Rotate Left or Right), then press Enter (s: skip):")
    else
      answer=$(ask "The capture failed. [r]etry, [s]kip or [q]uit? [r]:")
    fi
    case $answer in
      [sS]*) return 1 ;;
      [qQ]*) exit 1 ;;
    esac
  done
}

failed=()
integer step=0
for device in $todo; do
  (( ++step ))
  say "$step/$#todo ${label[$device]}"
  case $device in
    mac) run_capture $tools/capture-mac.sh --raw $raw || failed+=($device) ;;
    iphone|ipad) run_capture $tools/capture-ios.sh ${udids[$device]} --raw $raw || failed+=($device) ;;
    duo-*)
      xcrun simctl bootstatus ${udids[$device]} -b >/dev/null
      if wait_for_posture ${udids[$device]} ${device#duo-}; then
        run_capture $tools/capture-ios.sh ${udids[$device]} --raw $raw || failed+=($device)
      else
        failed+=($device)
      fi ;;
  esac
done

# MARK: - Render

say "Rendering"
complete=(${(f)"$($tools/check-raws.sh --complete $raw)"})
if (( $#complete == $#all )); then
  $tools/render.sh --raw $raw
else
  # Folders of the rendered devices; the Duo frames also use the iPhone raws.
  folders=()
  (( ${complete[(Ie)mac]} )) && folders+=(mac)
  (( ${complete[(Ie)ipad]} )) && folders+=(ipad)
  if (( ${complete[(Ie)iphone]} )); then
    folders+=(iphone iphone63)
    (( ${complete[(Ie)duo-out]} )) && folders+=(duoout)
    (( ${complete[(Ie)duo-in]} )) && folders+=(duoin)
  fi
  $tools/check-raws.sh $raw
  if (( ! $#folders )); then
    note "Nothing can be rendered yet."
    exit 1
  fi
  if [[ $(ask "Render the complete devices only (${(j:, :)folders})? [Y/n]") != [nN]* ]]; then
    args=()
    for folder in $folders; do args+=(--device $folder); done
    $tools/render.sh --raw $raw $args
  fi
fi

say "Done"
note "Images: build/store-screenshots/"
(( $#failed )) && note "Skipped or failed: ${(j:, :)failed}. Run this script again to capture them."
true
