#!/bin/zsh
# Makes all App Store screenshots on this Mac in one run (STORE-03). It shows a table of the raw
# captures that updates while it works, with the steps below it, and asks only when there is a
# choice: which store devices to make, what to capture, which simulator, and what to do after a failure. It captures with
# capture-mac.sh and capture-ios.sh (one language per run, with a time limit and one retry,
# because the test runner can hang when switching languages) and renders with render.sh.
# The manual steps are on the iPhone Duo: fold or unfold it in Device Hub, which the script opens on the Duo (it sees which
# display is lit and goes on by itself), and turn it: folded portrait, unfolded landscape.
#
# Usage, from the repository root (Mac unlocked; Mac capture windows and, for the Duo, Device Hub come to the front):
#   Tools/StoreScreenshots/make-screenshots.sh [--raw <folder>]      (default build/store-raw)
# Logs of every step: build/store-logs/. See docs/store-screenshots.md.
emulate -L zsh
setopt no_unset pipe_fail extended_glob no_bg_nice no_monitor

cd ${0:A:h:h:h}
tools=Tools/StoreScreenshots
raw=build/store-raw
out=build/store-screenshots
logs=build/store-logs
if [[ ${1:-} == --raw ]]; then raw=${2%/}; shift 2; fi
mkdir -p $raw $logs
work=$(mktemp -d)

# A language run takes about two minutes, with a new capture every half minute; seven minutes
# without one means the test runner hangs.
integer limit=420

# MARK: - Terminal

if [[ -t 1 ]]; then
  tty=1
  BOLD=$'\e[1m' DIM=$'\e[2m' RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' CYAN=$'\e[36m'
  SEL=$'\e[1;30;46m' RESET=$'\e[0m'
else
  tty=0 BOLD= DIM= RED= GREEN= YELLOW= CYAN= SEL= RESET=
fi

job=0
interrupted=0
kill_tree() {
  local child
  for child in $(pgrep -P $1 2>/dev/null); do kill_tree $child; done
  kill -TERM $1 2>/dev/null
}
cleanup() {
  (( job )) && kill_tree $job
  (( tty )) && { tput cnorm; stty echo icanon 2>/dev/null; }
  rm -rf $work
  (( interrupted )) && print "\n\n${YELLOW}Stopped.${RESET} The finished raw captures stay in $raw/; run the script again to go on."
}
trap cleanup EXIT
# Ctrl-C stops the running capture (and its xcodebuild) and keeps what is finished.
trap 'interrupted=1; exit 130' INT TERM
(( tty )) && { tput civis; stty -echo 2>/dev/null; }

clock() { printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )); }

# MARK: - Devices and the status table

# Raw capture devices (rows of the table) and the store devices they make (render.sh folders).
all=(mac iphone ipad duo-out duo-in)
# The languages are the caption files.
langs=($tools/captions/*.json(:t:r))
typeset -A label=(
  mac "Mac" iphone "iPhone 6.9-inch" ipad "iPad 13-inch"
  duo-out "iPhone Duo, folded" duo-in "iPhone Duo, unfolded"
)
typeset -A frames=(
  mac "presenter draw navigator" iphone "presenter remote draw navigator"
  ipad "presenter draw navigator" duo-out "remote" duo-in "presenter draw navigator"
)
rows=($all)
stores=(mac iphone ipad duo)
typeset -A store_label=(mac "Mac" iphone "iPhone (6.9 and 6.3-inch)" ipad "iPad 13-inch" duo "iPhone Duo")
typeset -A store_raws=(mac mac iphone iphone ipad ipad duo "duo-out duo-in")
typeset -A store_folders=(mac mac iphone "iphone iphone63" ipad ipad duo duo)
# Every store folder gets 6 frames per language.
integer per_folder=$(( 6 * $#langs ))
typeset -A language=(en English de German fr French es Spanish pt-BR Portuguese ja Japanese it Italian)

nframes() {  # device → number of its frames (a one-word list would count letters with ${#…})
  local list=(${=frames[$1]})
  print $#list
}

count() {  # device lang → raws present
  local frame; integer n=0
  for frame in ${=frames[$1]}; do [[ -f $raw/$1-$2-$frame.png ]] && (( ++n )); done
  print $n
}

# The cell being captured ("device lang"), the log of the running step, and a message or
# question under the steps.
current=""
current_log=""
message=""
rendered=""
integer spin=0

# The steps as a tree: text, level (1–3), parent index (0 for the top), state (pending, running,
# done, failed, skipped), note, start and end (SECONDS). Running steps show their children.
ntext=() nlevel=() nparent=() nstate=() nnote=() nt0=() nt1=()
node() {  # text level parent → REPLY = index
  ntext+=($1); nlevel+=($2); nparent+=($3); nstate+=(pending); nnote+=(""); nt0+=(0); nt1+=(0)
  REPLY=$#ntext
}
title() {  # index → "parent – text" for language steps
  if (( nlevel[$1] == 3 )); then print -r -- "${ntext[${nparent[$1]}]} – ${ntext[$1]}"
  else print -r -- ${ntext[$1]}; fi
}

cell() {  # device lang
  integer n=$(count $1 $2) total=$(nframes $1)
  local text="$n/$total"
  if [[ "$1 $2" == $current || ( $1 == mac && $current == mac ) ]]; then
    print -rn -- "${CYAN}● ${(r:5:)text}${RESET}"
  elif (( n == total )); then
    print -rn -- "${GREEN}✓ ${(r:5:)text}${RESET}"
  elif (( n )); then
    print -rn -- "${YELLOW}◐ ${(r:5:)text}${RESET}"
  else
    print -rn -- "${DIM}· ${(r:5:)text}${RESET}"
  fi
}

draw() {
  local buf="" device lang i symbol
  buf+="${BOLD}SlidePilot App Store screenshots${RESET}\n\n"
  buf+="  ${DIM}Raw captures${RESET}  $raw/\n"
  buf+="  ${DIM}Store images${RESET}  $out/\n"
  buf+="  ${DIM}Logs${RESET}          $logs/\n\n"
  buf+="  ${BOLD}${(r:22:)${:-Device}}"
  for lang in $langs; do buf+="${(r:8:)lang}"; done
  buf+="${RESET}\n"
  for device in $rows; do
    buf+="  ${(r:22:)label[$device]}"
    for lang in $langs; do buf+="$(cell $device $lang) "; done
    buf+="\n"
  done
  [[ -n $rendered ]] && buf+="\n  ${BOLD}${(r:22:)${:-Store images}}${RESET}$rendered\n"
  if (( $#ntext )); then
    buf+="\n  ${BOLD}Steps${RESET}\n"
    draw_children 0
  fi
  if [[ -n $current_log ]]; then
    local frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏) line
    line=$(activity)
    (( ++spin ))
    buf+="\n    ${CYAN}${frames[$(( spin % 10 + 1 ))]}${RESET} ${DIM}${line:-working…}${RESET}\n"
  fi
  [[ -n $message ]] && buf+="\n$message\n"
  (( tty )) && print -n $'\e[H\e[J'
  print -n -- $buf
}

draw_children() {  # parent
  local i
  for i in {1..$#ntext}; do (( nparent[i] == $1 )) && draw_node $i; done
}

draw_node() {  # index; appends to draw's buf
  local i=$1 symbol note indent=${(l:$(( 2 + 3 * (nlevel[$1] - 1) )):: :)${:-}}
  case ${nstate[$i]} in
    done)    symbol="${GREEN}✓${RESET}" ;;
    running) symbol="${CYAN}▶${RESET}" ;;
    failed)  symbol="${RED}✗${RESET}" ;;
    skipped) symbol="${YELLOW}–${RESET}" ;;
    *)       symbol="${DIM}·${RESET}" ;;
  esac
  note=${nnote[$i]}
  if [[ -z $note ]]; then
    case ${nstate[$i]} in
      running) note=$(clock $(( SECONDS - nt0[i] ))) ;;
      done|failed) (( nt1[i] > nt0[i] )) && note=$(clock $(( nt1[i] - nt0[i] ))) ;;
    esac
  fi
  if [[ ${nstate[$i]} == pending ]]; then
    buf+="$indent$symbol ${DIM}${ntext[$i]}${RESET}\n"
  elif [[ ${nstate[$i]} == running ]]; then
    buf+="$indent$symbol ${BOLD}${ntext[$i]}${RESET}${note:+  ${DIM}$note${RESET}}\n"
    draw_children $i
  else
    buf+="$indent$symbol ${ntext[$i]}${note:+  ${DIM}$note${RESET}}\n"
  fi
}

# The live line: what the running step does now, from the UI test's capture-activity.txt or
# the newest meaningful line of the step's log.
cat >$work/activity.py <<'PY'
import os, re, sys
path, width = sys.argv[1], int(sys.argv[2])
try:
    lines = open(path, errors="replace").read().splitlines()[-80:]
except OSError:
    lines = []
noise = re.compile(r"^objc\[|^\d{4}-\d\d-\d\d |IDE\w+:|DVT\w+|Writing result bundle|^note:|^Command line invocation|^\*\*|^Testing started|^\d{4}-\d\d-\d\d .*xcodebuild")
verbs = {"SwiftCompile": "Compiling", "CompileSwift": "Compiling", "CompileC": "Compiling", "Ld": "Linking",
         "CodeSign": "Signing", "CompileAssetCatalog": "Compiling assets", "CompileXCStrings": "Compiling strings",
         "ProcessInfoPlistFile": "Processing Info.plist", "SwiftDriver": "Planning", "SwiftEmitModule": "Emitting module",
         "CopySwiftLibs": "Copying Swift libraries", "GenerateAssetSymbols": "Generating asset symbols",
         "ResolvePackageGraph": "Resolving packages", "CreateBuildDescription": "Planning the build",
         "CreateBuildOperation": "Planning the build", "ComputeTargetDependencyGraph": "Planning the build",
         "Resolved": "Resolving packages", "Resolve": "Resolving packages", "ProcessProductPackaging": "Packaging",
         "Touch": "Packaging", "RegisterExecutionPolicyException": "Packaging", "Validate": "Validating",
         "Copy": "Copying files", "CpResource": "Copying resources", "ScanDependencies": "Scanning dependencies"}
def tidy(line):
    m = re.match(r"Test Case '-\[\S+ (\w+)\]' (started|passed|failed)", line)
    if m: return ("Running " if m[2] == "started" else m[2].capitalize() + ": ") + m[1]
    m = re.search(r"Test (\w+)\(\) (started|passed|failed)", line)
    if m: return ("Running " if m[2] == "started" else m[2].capitalize() + ": ") + m[1]
    m = re.match(r"==> (?:\d+/\d+ )?(.*)", line)
    if m: return m[1]
    m = re.match(r"wrote (\S+)", line)
    if m: return "Rendered " + os.path.basename(m[1])
    words = line.split()
    if words:
        words[0] = words[0].split("\\")[0]
    if words and words[0] in verbs:
        target = re.search(r"\(in target '([^']+)'", line)
        files = [os.path.basename(w) for w in words[1:] if re.search(r"\.(swift|m|c|xcassets|xcstrings|plist|app|xctest)$", w)]
        return " ".join([verbs[words[0]]] + files[-1:] + (["· " + target[1]] if target else []))
    if words and re.fullmatch(r"[A-Z][a-z]+(?:[A-Z][a-z]*)+", words[0]):
        target = re.search(r"\(in target '([^']+)'", line)
        return "Building" + (" · " + target[1] if target else "")
    return re.sub(r"(?:/[^\s/]+)+/([^\s/]+)", r"\1", line)
for line in reversed(lines):
    if line.strip() and not line[0].isspace() and not noise.search(line):
        text = tidy(line.strip())
        print(text if len(text) <= width else text[: width - 1] + "…")
        break
PY

activity() {
  local file=$raw/capture-activity.txt
  if [[ -f $file && ( ! -f $current_log || $file -nt $current_log ) ]]; then
    print -r -- "$(<$file)"
  elif [[ -f $current_log ]]; then
    python3 -I $work/activity.py $current_log $(( ${$(tput cols 2>/dev/null):-100} - 8 ))
  fi
}

# MARK: - Questions

# choose TITLE DEFAULT OPTION… → REPLY is the index of the chosen option.
choose() {
  local title=$1 key rest i; integer sel=$2; shift 2
  local choices=("$@")
  if (( ! tty )); then REPLY=$sel; return; fi
  while true; do
    message="  ${BOLD}$title${RESET} ${DIM}(↑/↓, Enter)${RESET}"
    for i in {1..$#choices}; do
      if (( i == sel )); then message+="\n  ${CYAN}${BOLD}▶${RESET} ${SEL} ${choices[$i]} ${RESET}"
      else message+="\n     ${choices[$i]}"; fi
    done
    draw
    read -s -k 1 key
    case $key in
      $'\e') rest=""; read -s -k 2 -t 0.05 rest
             case $rest in
               '[A') (( sel > 1 )) && (( sel -= 1 )) ;;
               '[B') (( sel < $#choices )) && (( sel += 1 )) ;;
               '') exit 130 ;;
             esac ;;
      k) (( sel > 1 )) && (( sel -= 1 )) ;;
      j) (( sel < $#choices )) && (( sel += 1 )) ;;
      $'\n'|$'\r') message=""; REPLY=$sel; return ;;
      q) exit 130 ;;
    esac
  done
}

# pick_many TITLE OPTION… → reply holds the indexes of the checked options; all start checked.
pick_many() {
  local title=$1 key rest i box; integer sel=1; shift
  local choices=("$@")
  local checked=()
  for i in {1..$#choices}; do checked+=(1); done
  reply=()
  if (( ! tty )); then reply=({1..$#choices}); return; fi
  while true; do
    message="  ${BOLD}$title${RESET} ${DIM}(↑/↓, Space: select or deselect, Enter: go on)${RESET}"
    for i in {1..$#choices}; do
      (( checked[i] )) && box="${GREEN}[✓]${RESET}" || box="${DIM}[ ]${RESET}"
      if (( i == sel )); then message+="\n  ${CYAN}${BOLD}▶${RESET} $box ${SEL} ${choices[$i]} ${RESET}"
      else message+="\n    $box ${choices[$i]}"; fi
    done
    draw
    read -s -k 1 key
    case $key in
      $'\e') rest=""; read -s -k 2 -t 0.05 rest
             case $rest in
               '[A') (( sel > 1 )) && (( sel -= 1 )) ;;
               '[B') (( sel < $#choices )) && (( sel += 1 )) ;;
               '') exit 130 ;;
             esac ;;
      k) (( sel > 1 )) && (( sel -= 1 )) ;;
      j) (( sel < $#choices )) && (( sel += 1 )) ;;
      ' '|x) (( checked[sel] = ! checked[sel] )) ;;
      $'\n'|$'\r')
        for i in {1..$#choices}; do (( checked[i] )) && reply+=($i); done
        if (( $#reply )); then message=""; return; fi ;;
      q) exit 130 ;;
    esac
  done
}

# MARK: - Simulators

# Prints "udid<TAB>name (runtime)<TAB>state" for available simulators whose name matches $1,
# booted and newer ones first.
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

typeset -A udids
pick() {  # device pattern → udids[device]; 1 if there is none
  local rows=(${(f)"$(simulators $2)"}) i
  (( $#rows )) || return 1
  REPLY=1
  if (( $#rows > 1 )); then
    local choices=()
    for i in {1..$#rows}; do choices+=("${${rows[$i]#*$'\t'}%%$'\t'*}  ${DIM}${rows[$i]##*$'\t'}${RESET}"); done
    choose "Which simulator for ${label[$1]}?" 1 $choices
  fi
  udids[$1]=${rows[$REPLY]%%$'\t'*}
}

# MARK: - What to capture

draw
# Not "options": zsh keeps the shell's options in that array.
store_options=()
for store in $stores; do store_options+=(${store_label[$store]}); done
pick_many "Which store screenshots do you want to make?" $store_options
chosen=()
for i in $reply; do chosen+=(${stores[$i]}); done
wanted=()
for store in $chosen; do wanted+=(${=store_raws[$store]}); done
# Keep the table's order.
wanted=(${all:*wanted})
rows=($wanted)

complete=(${(f)"$($tools/check-raws.sh --complete $raw)"})
todo=(${wanted:|complete})
# Keep finished languages of a device (e.g. after Ctrl-C) unless it is captured anew.
keep=1
if (( ${#${wanted:*complete}} )); then
  choose "What do you want to capture?" 1 \
    "Only what is missing (${#todo} of ${#wanted} capture devices)" "Everything anew" "Nothing, only render"
  case $REPLY in
    2) todo=($wanted); keep=0 ;;
    3) todo=() ;;
  esac
  # Remove the old raws of what is captured anew, so the table counts from zero.
  (( keep )) || for device in $todo; do rm -f $raw/$device-*.png(N); done
fi

typeset -A pattern=(
  iphone 'iPhone (1[6-9]|[2-9][0-9]) Pro Max' ipad '^iPad Pro 13-inch' duo-out 'iPhone Duo' duo-in 'iPhone Duo'
)
for device in ${todo:#mac}; do
  if [[ $device == duo-in && -n ${udids[duo-out]:-} ]]; then
    udids[duo-in]=${udids[duo-out]}; continue
  fi
  if ! pick $device ${pattern[$device]}; then
    message="  ${YELLOW}!${RESET} No ${label[$device]} simulator: add one in Xcode (Window › Devices and Simulators). Skipping it."
    todo=(${todo:#$device})
    [[ $device == duo-out ]] && todo=(${todo:#duo-in})
    draw; sleep 3; message=""
  fi
done

# MARK: - Steps

ios=(${todo:#mac})
typeset -A leaf
if (( $#todo )); then
  node "Capture raw screenshots" 1 0; capture=$REPLY
  if (( ${todo[(Ie)mac]} )); then node "Mac" 2 $capture; leaf[mac]=$REPLY; fi
  if (( $#ios )); then node "Build the iOS capture tests" 2 $capture; leaf[build]=$REPLY; fi
  for device in $ios; do
    node ${label[$device]} 2 $capture; parent=$REPLY
    for lang in $langs; do node ${language[$lang]} 3 $parent; leaf[$device-$lang]=$REPLY; done
  done
fi
node "Render store images" 1 0; leaf[render]=$REPLY
integer step=0

begin() {  # leaf index; marks it and its parents running
  local i=$1
  step=$1
  while (( i )); do
    if [[ ${nstate[$i]} != running ]]; then nstate[$i]=running; nt0[$i]=$SECONDS; nnote[$i]=""; fi
    i=${nparent[$i]}
  done
}

# finish STATE [NOTE]: ends the running leaf; a parent ends once all its children did.
finish() {
  local i=$step p c state
  nstate[$i]=$1; nnote[$i]=${2:-}; nt1[$i]=$SECONDS
  p=${nparent[$i]}
  while (( p )); do
    state=done
    integer open=0 failures=0 skips=0 children=0
    for c in {1..$#ntext}; do
      (( nparent[c] == p )) || continue
      (( ++children ))
      case ${nstate[$c]} in pending|running) (( ++open )) ;; failed) (( ++failures )) ;; skipped) (( ++skips )) ;; esac
    done
    (( open )) && break
    (( failures )) && state=failed
    (( skips == children )) && state=skipped
    nstate[$p]=$state; nt1[$p]=$SECONDS
    p=${nparent[$p]}
  done
  rm -f $raw/capture-activity.txt
  current=""; current_log=""; message=""; draw
}

# run LOG COMMAND… in the background and redraw every second. With LIMIT set, stops it once no
# new raw capture appeared for LIMIT seconds. Returns the command's status, 124 on a hang.
run() {
  local log=$1; shift
  integer started=$SECONDS last=$SECONDS files=0 now rc
  current_log=$log
  "$@" >$log 2>&1 </dev/null &
  job=$!
  while kill -0 $job 2>/dev/null; do
    now=$(print -l $raw/*.png(N) | wc -l)
    if (( now != files )); then files=now; last=SECONDS; fi
    if (( step == ${leaf[render]:-0} )) && [[ -f $work/render-start ]]; then
      rendered="${CYAN}● $(find $out -name '*.png' -newer $work/render-start 2>/dev/null | wc -l | tr -d ' ') images${RESET}"
    fi
    draw
    if (( ${LIMIT:-0} && SECONDS - last > LIMIT )); then
      kill_tree $job; wait $job 2>/dev/null; job=0
      return 124
    fi
    sleep 0.5
  done
  wait $job; rc=$?
  job=0
  return rc
}

# Asks what to do after a failure: 0 retries, 1 skips, Quit exits.
retry_or_skip() {
  nstate[$step]=failed
  nnote[$step]=$1
  current_log=""
  choose "${RED}✗${RESET} $(title $step): $1" 1 "Retry" "Skip" "Quit"
  case $REPLY in
    1) nstate[$step]=running; nnote[$step]=""; return 0 ;;
    2) return 1 ;;
    *) exit 1 ;;
  esac
}

# MARK: - iPhone Duo posture

# Prints "in" or "out": the lit display of the Duo (the dark one gives a tiny, black PNG).
lit_display() {
  local displays=(${(f)"$(xcrun simctl io $1 screenshot $work/probe.png 2>&1 | sed -n 's/.*--display=\([0-9]*\).* \([0-9]*x[0-9]*\)$/\1 \2/p')"})
  local entry best=""; integer bytes bestBytes=0
  for entry in $displays; do
    xcrun simctl io $1 screenshot --display=${entry% *} $work/display.png >/dev/null 2>&1 || continue
    bytes=$(stat -f %z $work/display.png)
    if (( bytes > bestBytes )); then bestBytes=bytes; best=${entry#* }; fi
  done
  (( bestBytes > 500000 )) || return 0
  case $best in
    1398x2034|2034x1398) print out ;;
    2007x2853|2853x2007|2006x2852|2852x2006) print in ;;
  esac
}

# Opens Device Hub (Xcode's app for simulators and devices) on the simulator $1, which otherwise
# runs without a window. A Device Hub that does not know the URL still comes to the front.
show_device() {
  open "devices://open?deviceIdentifiers=$1" 2>/dev/null || open -b com.apple.dt.Devices 2>/dev/null
}

# Waits until the Duo shows the display for $2 (in/out); Enter goes on anyway, s skips.
wait_for_posture() {
  local want=$2 key verb
  [[ $want == out ]] && verb=Fold || verb=Unfold
  [[ $(lit_display $1) == $want ]] && return 0
  show_device $1
  local turn=portrait; [[ $want == in ]] && turn=landscape
  message="  ${YELLOW}${BOLD}→ $verb the iPhone Duo in Device Hub and turn it to $turn.${RESET}\n    ${DIM}Waiting until it is ${(L)verb}ed… (Enter: go on anyway, s: skip)${RESET}"
  nnote[$step]="waiting for you"
  draw
  while true; do
    if read -s -k 1 -t 2 key; then
      message=""; nnote[$step]=""
      [[ $key == [sS] ]] && return 1
      return 0
    fi
    if [[ $(lit_display $1) == $want ]]; then
      message="  ${GREEN}✓ ${verb}ed.${RESET}"; nnote[$step]=""; draw; sleep 2; message=""
      return 0
    fi
  done
}

# MARK: - Capture

failed=()
skip_duo=""
typeset -A waited
key=""

if (( ${todo[(Ie)mac]} )); then
  begin ${leaf[mac]}; current=mac
  while true; do
    LIMIT=0 run $logs/mac.log $tools/capture-mac.sh --raw $raw --verbose && { finish done; break; }
    retry_or_skip "failed, see $logs/mac.log" || { finish failed "see $logs/mac.log"; failed+=(Mac); break; }
  done
fi

if (( $#ios )); then
  begin ${leaf[build]}
  while true; do
    LIMIT=0 run $logs/build.log xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilotStoreCaptures \
      -destination "platform=iOS Simulator,id=${udids[${ios[1]}]}" -derivedDataPath build/StoreCapturesIOS \
      build-for-testing && { finish done; break; }
    if ! retry_or_skip "build failed, see $logs/build.log"; then
      finish failed "see $logs/build.log"
      for device in $ios; do
        failed+=(${label[$device]})
        for lang in $langs; do begin ${leaf[$device-$lang]}; finish skipped; done
      done
      ios=()
      break
    fi
  done
fi

for device in $ios; do
  udid=${udids[$device]}
  for lang in $langs; do
    begin ${leaf[$device-$lang]}
    if [[ $skip_duo == $device ]]; then finish skipped; continue; fi
    if (( keep && $(count $device $lang) == $(nframes $device) )); then
      finish done "already there"; continue
    fi
    current="$device $lang"
    if [[ $device == duo-* && -z ${waited[$device]:-} ]]; then
      waited[$device]=1
      xcrun simctl bootstatus $udid -b >/dev/null 2>&1
      if ! wait_for_posture $udid ${device#duo-}; then
        skip_duo=$device; failed+=(${label[$device]}); finish skipped; continue
      fi
    fi
    integer hangs=0
    while true; do
      LIMIT=$limit run $logs/$device-$lang.log $tools/capture-ios.sh $udid --raw $raw --lang $lang --no-build --verbose
      result=$?
      (( result == 0 )) && { finish done; break; }
      reason=""
      [[ -f $raw/capture-error.txt ]] && reason=$(<$raw/capture-error.txt)
      if (( result == 124 && hangs == 0 )); then
        hangs=1; nnote[$step]="the test runner hung, trying again"; draw; sleep 2; nnote[$step]=""; continue
      fi
      if [[ $reason == *"Device Hub"* ]]; then
        show_device $udid
        message="  ${YELLOW}${BOLD}→ $reason${RESET}\n    ${DIM}Press Enter when done (s: skip)${RESET}"
        nnote[$step]="waiting for you"; current_log=""; draw
        read -s -k 1 key; message=""; nnote[$step]=""
        if [[ $key == [sS] ]]; then finish skipped; failed+=("${label[$device]} ${language[$lang]}"); break; fi
        continue
      fi
      if (( result == 124 )); then reason="the test runner hung"; fi
      reason=${reason:-"failed, see $logs/$device-$lang.log"}
      retry_or_skip $reason || { finish failed $reason; failed+=("${label[$device]} ${language[$lang]}"); break; }
    done
  done
done

# MARK: - Render

begin ${leaf[render]}
complete=(${(f)"$($tools/check-raws.sh --complete $raw)"})
# The chosen store devices whose raws are all there.
folders=()
for store in $chosen; do
  ready=1
  for device in ${=store_raws[$store]}; do (( ${complete[(Ie)$device]} )) || ready=0; done
  (( ready )) && folders+=(${=store_folders[$store]})
done
integer expected=0
for store in $chosen; do (( expected += ${#${=store_folders[$store]}} * per_folder )); done
if (( ! $#folders )); then
  finish skipped "no chosen device has all its raw captures yet"
else
  args=()
  (( $#chosen == $#stores && $#folders == 5 )) || for folder in $folders; do args+=(--device $folder); done
  marker=$work/render-start; : >$marker
  rendered="${CYAN}rendering…${RESET}"
  if LIMIT=0 run $logs/render.log $tools/render.sh --raw $raw $args; then
    integer made=$(find $out -name '*.png' -newer $marker | wc -l)
    rendered="${GREEN}✓ $made of $expected${RESET}"
    finish done
  else
    rendered="${RED}✗${RESET}"
    finish failed "see $logs/render.log"
  fi
fi

if (( $#failed )) || [[ ${rendered:-} != *"$expected of $expected"* ]]; then
  message="  ${YELLOW}${BOLD}Not complete yet.${RESET} Run the script again; it captures only what is missing."
else
  message="  ${GREEN}${BOLD}✓ Done.${RESET} The store images are in $out/."
fi
draw
