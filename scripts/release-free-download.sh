#!/bin/zsh
# Builds, notarizes and publishes the free Mac download (ADR 0011) as a GitHub release.
#
# Usage (from any checkout of the repository; the build uses a clean copy of the commit):
#   scripts/release-free-download.sh                  # pick a commit of main, create a draft release
#   scripts/release-free-download.sh --commit ba323ec # release this commit (no list to pick from)
#   scripts/release-free-download.sh --notes notes.md # use these release notes instead of the template
#   scripts/release-free-download.sh --notes notes.md --publish  # publish the release right away
#   scripts/release-free-download.sh --no-release     # only build the notarized zip
#   scripts/release-free-download.sh --yes            # skip the confirmation
#
# Without --commit it lists the latest commits of origin/main to choose from (Enter takes
# the newest). The commit is checked out into a temporary worktree, so the current checkout
# may be on any branch and have uncommitted changes. The version, tag "<version>" and
# release come from that commit. Releases are only made from commits on origin/main.
# The draft's notes come from docs/release-notes/<version>.md of that commit, or a template;
# once published they appear in the changelog of the user documentation (ADR 0023).
#
# Needs the signing identity of the Xcode account, the network and a signed-in gh, so run
# it in your own terminal, not in the Claude Code sandbox. See docs/release.md.
set -euo pipefail
# Background jobs (the build behind the spinner) keep their normal priority.
setopt no_bg_nice

script=${0:A}
root=${script:h:h}
# --notes takes a path relative to where the script was started.
start_dir=$PWD
cd "$root"

scheme="SlidePilot Free Download"
configuration="FreeDownload"
out="$root/build/release-free-download"
source_dir="$out/source"
archive="$out/SlidePilot-FreeDownload.xcarchive"
export_dir="$out/export"
notarized_dir="$out/notarized"
derived_data="$out/DerivedData"
logs="$out/logs"
app_name="SlidePilot.app"
# Notarization usually takes a few minutes; give up after 30 checks (about 30 minutes).
poll_interval=60
poll_attempts=30
# How many commits of main the picker lists.
picker_count=12

publish=false
create_release=true
assume_yes=false
commit_ref=""
notes_file=""
while (( $# )); do
    case $1 in
        --publish) publish=true ;;
        --no-release) create_release=false ;;
        -y|--yes) assume_yes=true ;;
        --commit) (( $# > 1 )) || { print -u2 "--commit needs a commit"; exit 64 }; commit_ref=$2; shift ;;
        --commit=*) commit_ref=${1#--commit=} ;;
        --notes) (( $# > 1 )) || { print -u2 "--notes needs a file"; exit 64 }; notes_file=$2; shift ;;
        --notes=*) notes_file=${1#--notes=} ;;
        -h|--help) sed -n '2,20p' "$script" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) print -u2 "Unknown option: $1 (see --help)"; exit 64 ;;
    esac
    shift
done

# --- Output -----------------------------------------------------------------------------

# Colors and the live spinner only on a terminal, and never when NO_COLOR is set
# (https://no-color.org). The commit picker needs a terminal for input too.
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
    bold=$'\e[1m' dim=$'\e[2m' red=$'\e[31m' green=$'\e[32m' yellow=$'\e[33m'
    blue=$'\e[34m' cyan=$'\e[36m' selected=$'\e[1;30;46m' reset=$'\e[0m'
else
    bold="" dim="" red="" green="" yellow="" blue="" cyan="" selected="" reset=""
fi
[[ -t 1 ]] && live=true || live=false
[[ -t 0 && -t 1 ]] && interactive=true || interactive=false

started=$SECONDS
step_number=0
step_title=""
$create_release && step_count=7 || step_count=6
background_pid=""

duration() { printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )) }

section() { print "\n${bold}$1${reset}${2:+ ${dim}$2${reset}}" }

step() {
    step_number=$(( step_number + 1 ))
    step_title=$1
    print "\n${bold}${blue}[$step_number/$step_count]${reset}${bold} $1${reset} ${dim}$(duration $(( SECONDS - started )))${reset}"
}

info() { print -r -- "  ${dim}$1${reset}" }
ok()   { print -r -- "  ${green}✓${reset} $1" }
warn() { print -r -- "  ${yellow}!${reset} $1" }
# One "Label  value" line of a summary block; labels share one width.
field() { printf '  %s%-9s%s %s\n' "$dim" "$1" "$reset" "$2" }

fail() {
    print -u2 "\n${bold}${red}✗ $1${reset}"
    [[ -n ${2:-} ]] && print -u2 "  $2"
    print -u2
    exit 1
}

# Runs a command with its output in a log file and a spinner with the elapsed time.
# Prints ✓ or, on failure, the end of the log, and returns the command's status.
run() {
    local label=$1 log="$logs/$2.log"
    shift 2
    local -i began=$SECONDS frame=0 code=0
    local -a frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
    "$@" >"$log" 2>&1 &
    background_pid=$!
    if $live; then
        while kill -0 $background_pid 2>/dev/null; do
            printf '\r\e[2K  %s%s%s %s %s%s%s' "$cyan" "${frames[frame % 10 + 1]}" "$reset" \
                "$label" "$dim" "$(duration $(( SECONDS - began )))" "$reset"
            frame+=1
            sleep 0.1
        done
        printf '\r\e[2K'
    fi
    wait $background_pid || code=$?
    background_pid=""
    if (( code == 0 )); then
        ok "$label ${dim}$(duration $(( SECONDS - began )))${reset}"
    else
        print "  ${red}✗${reset} Failed ${dim}(exit $code after $(duration $(( SECONDS - began ))))${reset}"
        # The error lines say most; without any, the end of the log does.
        print "${dim}"
        { grep -m 10 -E 'error:|Error:' "$log" || tail -n 15 "$log" } | sed 's/^/    /'
        print "${reset}  ${dim}Full log: ${log#$root/}${reset}"
    fi
    return $code
}

# Arrow-key menu: choose TITLE DEFAULT ITEM...; sets REPLY to the chosen index (from 1).
choose() {
    local title=$1
    local -i current=$2 count i width=0
    shift 2
    local -a items=("$@")
    count=${#items}
    for i in {1..$count}; do (( ${#items[i]} > width )) && width=${#items[i]}; done
    print "${bold}$title${reset} ${dim}(↑/↓, Enter to choose, Esc to quit)${reset}"
    tput civis 2>/dev/null || true
    local key rest drawn=false
    while true; do
        $drawn && printf '\e[%dA' $count
        drawn=true
        for i in {1..$count}; do
            if (( i == current )); then
                printf '\e[2K  %s▶%s %s %-*s %s\n' "$cyan$bold" "$reset" "$selected" $width "${items[i]}" "$reset"
            else
                printf '\e[2K     %s\n' "${items[i]}"
            fi
        done
        read -sk1 key
        case $key in
            $'\e')
                if read -sk1 -t 0.05 rest && [[ $rest == '[' ]]; then
                    read -sk1 rest
                    case $rest in
                        A) (( current > 1 )) && current+=-1 ;;
                        B) (( current < count )) && current+=1 ;;
                    esac
                else
                    cancel
                fi ;;
            k) (( current > 1 )) && current+=-1 ;;
            j) (( current < count )) && current+=1 ;;
            $'\n'|$'\r') break ;;
            q) cancel ;;
        esac
    done
    tput cnorm 2>/dev/null || true
    # Replace the menu by its title line, so the choice is printed once below it.
    printf '\e[%dA\e[J' $(( count + 1 ))
    REPLY=$current
}

cancel() {
    tput cnorm 2>/dev/null || true
    print "\n\nCancelled."
    exit 0
}

cleanup() {
    local code=$?
    [[ -n $background_pid ]] && kill $background_pid 2>/dev/null
    $live && tput cnorm 2>/dev/null
    if [[ -e $source_dir ]]; then
        git worktree remove --force "$source_dir" 2>/dev/null || rm -rf "$source_dir"
        git worktree prune 2>/dev/null
    fi
    rm -rf "$derived_data"
    if (( code != 0 && step_number > 0 )); then
        print -u2 "${dim}Stopped during [$step_number/$step_count] $step_title after $(duration $(( SECONDS - started ))).${reset}"
    fi
    return $code
}
trap cleanup EXIT
trap 'print; exit 130' INT TERM

# --- Helpers for the commit ---------------------------------------------------------------

# MARKETING_VERSION as committed in Config/Shared.xcconfig of a commit.
version_at() {
    git show "$1:Config/Shared.xcconfig" 2>/dev/null \
        | awk -F'=' '$1 ~ /^[ \t]*MARKETING_VERSION[ \t]*$/ { gsub(/[ \t]/, "", $2); print $2; exit }'
}

commit_line() { git log -1 --format='%h  %s  %C(dim)(%cs)%C(reset)' --color=$([[ -n $reset ]] && print always || print never) "$1" }

# --- Preparation --------------------------------------------------------------------------

print "\n${bold}SlidePilot free download${reset} ${dim}· build, notarize and release the Mac app${reset}"

section "Checking"
[[ -d SlidePilot.xcodeproj ]] || fail "SlidePilot.xcodeproj not found next to scripts/."
if $create_release; then
    command -v gh >/dev/null || fail "gh is not installed." "Install it with: brew install gh"
    gh auth status >/dev/null 2>&1 || fail "gh is not signed in." "Run: gh auth login"
    ok "gh is signed in"
fi
git fetch -q origin main --tags || fail "Could not fetch origin/main." "Check the network and try again."
ok "Fetched origin/main $(git rev-parse --short origin/main) and tags"

section "Commit"
if [[ -z $commit_ref ]] && $interactive; then
    picker_items=()
    picker_commits=()
    columns=${COLUMNS:-$(tput cols 2>/dev/null || print 100)}
    subject_width=$(( columns - 52 ))
    (( subject_width < 20 )) && subject_width=20
    while IFS=$'\t' read -r sha short date subject; do
        version=$(version_at "$sha")
        released=$(git tag --points-at "$sha" --list 'v*' | head -n 1)
        (( ${#subject} > subject_width )) && subject="${subject[1,subject_width-1]}…"
        label="$short  $date  ${(r:6:)version}  $subject"
        [[ -n $released ]] && label+="  [$released]"
        picker_items+=("$label")
        picker_commits+=("$sha")
    done < <(git log origin/main -n $picker_count --format='%H%x09%h%x09%cs%x09%s')
    picker_items[1]+="  (latest)"
    picker_items+=("Other commit, tag or branch…")
    choose "Which commit of main?" 1 "${picker_items[@]}"
    if (( REPLY <= ${#picker_commits} )); then
        commit_ref=${picker_commits[REPLY]}
    else
        while true; do
            commit_ref=""
            vared -p "  Commit, tag or branch: " commit_ref
            [[ -n $commit_ref ]] && git rev-parse -q --verify "$commit_ref^{commit}" >/dev/null && break
            warn "Not a commit: ${commit_ref:-(empty)}"
        done
    fi
fi
[[ -n $commit_ref ]] || commit_ref=origin/main
commit=$(git rev-parse -q --verify "$commit_ref^{commit}") || fail "Not a commit: $commit_ref"
short=$(git rev-parse --short "$commit")
ok "$(commit_line "$commit")"
if git merge-base --is-ancestor "$commit" origin/main; then
    behind=$(git rev-list --count "$commit..origin/main")
    (( behind == 0 )) && info "This is the latest commit of main." || info "$behind newer commit(s) on main are not included."
elif $create_release; then
    fail "$short is not on origin/main." "Releases are made from merged code only. Use --no-release to just build it."
else
    warn "$short is not on origin/main (fine for --no-release)."
fi

version=$(version_at "$commit")
# Apple allows one to three period-separated integers (2.0, 2.0.1); the tag uses it as is.
[[ $version =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] \
    || fail "MARKETING_VERSION '${version}' at $short is not a version like 2.0 or 2.0.1."
tag=$version
prepared_notes="docs/release-notes/$version.md"
zip="$out/SlidePilot-$version-macOS.zip"

if $create_release; then
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        fail "Tag $tag already exists (at $(git rev-parse --short "$tag^{commit}"))." \
            "Raise MARKETING_VERSION in Config/Shared.xcconfig and release a newer commit."
    fi
    gh release view "$tag" >/dev/null 2>&1 && fail "A GitHub release $tag already exists."
    if [[ -n $notes_file ]]; then
        [[ $notes_file == /* ]] || notes_file="$start_dir/$notes_file"
        [[ -s $notes_file ]] || fail "No release notes in $notes_file."
    elif $publish; then
        # Published notes go straight into the changelog of the documentation.
        fail "--publish needs --notes with the release notes." "Or leave out --publish and write them in the draft."
    fi
fi

section "Release"
field "Commit" "$(commit_line "$commit")"
field "Version" "$version"
if $create_release; then
    field "Tag" "$tag (new, at $short)"
    $publish && field "Release" "published right away" || field "Release" "draft, you publish it on GitHub"
    if [[ -n $notes_file ]]; then
        field "Notes" "$notes_file"
    elif git cat-file -e "$commit:$prepared_notes" 2>/dev/null; then
        field "Notes" "$prepared_notes, you finish them in the draft"
    else
        field "Notes" "template, you write them in the draft"
    fi
else
    field "Release" "none (--no-release)"
fi
field "Zip" "${zip#$root/}"
field "Duration" "about 10–40 minutes, mostly Apple's notarization"

if $interactive && ! $assume_yes; then
    print
    read -q "?  Start? [y/N] " || { print "\n\nCancelled."; exit 0 }
    print
fi

# The draft's notes: the prepared notes of the commit (without their HTML comments) or a
# placeholder, then the download section. Comments do not show on GitHub or in the changelog.
write_notes_template() {
    print '<!-- Finish the notes of this release here. Once you publish it, they appear in the changelog at https://docs.slidepilotapp.com/changelog/ -->'
    if git cat-file -e "$commit:$prepared_notes" 2>/dev/null; then
        git show "$commit:$prepared_notes" | sed '/^<!--.*-->$/d'
    else
        print -- '- **Main change**: what it means for the presenter.'
    fi
    cat <<'TEMPLATE'

### Download
SlidePilot for Mac is free to download. To support its development, get [SlidePilot Pro](https://docs.slidepilotapp.com/pro/) in the App Store, with automatic updates and on iPad and iPhone, or [donate](https://slidepilotapp.com/donate).
TEMPLATE
}

# --- Build --------------------------------------------------------------------------------

step "Preparing a clean copy of $short"
if [[ -e $source_dir ]]; then
    git worktree remove --force "$source_dir" 2>/dev/null || true
fi
rm -rf "$out"
git worktree prune
mkdir -p "$logs"
run "Checked out into ${source_dir#$root/}" worktree git worktree add -q --detach "$source_dir" "$commit" \
    || fail "Could not check out $short."
# A fork's own signing settings (git-ignored) apply to the copy too.
if [[ -f Config/Local.xcconfig ]]; then
    cp Config/Local.xcconfig "$source_dir/Config/Local.xcconfig"
    info "Using your Config/Local.xcconfig"
fi

step "Archiving"
run "Archived $scheme" archive xcodebuild -project "$source_dir/SlidePilot.xcodeproj" -scheme "$scheme" \
    -configuration "$configuration" -destination 'generic/platform=macOS' -archivePath "$archive" \
    -derivedDataPath "$derived_data" -allowProvisioningUpdates -quiet archive \
    || fail "Archiving failed."

# iCloud sync (ADR 0025): while SLIDEPILOT_ICLOUD_SYNC is off for this configuration, the app must
# carry no iCloud or push entitlement. With one it would need a provisioning profile, and a build
# whose profile is missing does not launch; the free download cannot be updated in place.
step "Checking the iCloud entitlements"
archived_app="$archive/Products/Applications/$app_name"
icloud_sync=$(xcodebuild -project "$source_dir/SlidePilot.xcodeproj" -scheme "$scheme" -configuration "$configuration" \
    -destination 'generic/platform=macOS' -derivedDataPath "$derived_data" -showBuildSettings 2>/dev/null \
    | awk -F' = ' '!found && $1 ~ /^ *SLIDEPILOT_ICLOUD_SYNC$/ { print $2; found = 1 }' || true)
[[ -n $icloud_sync ]] || fail "Could not read SLIDEPILOT_ICLOUD_SYNC for $configuration."
entitlements=$(codesign -d --entitlements - --xml "$archived_app" 2>/dev/null || true)
[[ -n $entitlements ]] || fail "Could not read the entitlements of the archived app."
if [[ $icloud_sync != YES && $entitlements =~ 'com\.apple\.developer\.(icloud|ubiquity)|aps-environment' ]]; then
    fail "The app carries an iCloud or push entitlement, but SLIDEPILOT_ICLOUD_SYNC is $icloud_sync." \
        "Check CODE_SIGN_ENTITLEMENTS for $configuration (see docs/release.md, iCloud sync)."
fi
ok "SLIDEPILOT_ICLOUD_SYNC is $icloud_sync; the entitlements match"

step "Signing and submitting for notarization"
run "Signed with Developer ID and uploaded to Apple" export xcodebuild -exportArchive -archivePath "$archive" \
    -exportOptionsPlist "$source_dir/Config/ExportOptions-DeveloperID.plist" \
    -exportPath "$export_dir" -allowProvisioningUpdates -quiet \
    || fail "Export or upload failed."

step "Waiting for notarization"
info "Usually a few minutes, at most $(( poll_interval * poll_attempts / 60 )). Checking every $poll_interval s."
wait_for_notarization() {
    local -i attempt
    for attempt in {1..$poll_attempts}; do
        xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$notarized_dir" && return 0
        print "Not notarized yet (check $attempt of $poll_attempts)"
        (( attempt < poll_attempts )) && sleep $poll_interval
    done
    return 1
}
run "Notarized by Apple" notarization wait_for_notarization \
    || fail "The notarized app is not available yet." \
        "Check the status in Xcode (Window > Organizer), then run: xcodebuild -exportNotarizedApp -archivePath ${archive#$root/} -exportPath ${notarized_dir#$root/}"
app="$notarized_dir/$app_name"
[[ -d $app ]] || fail "$app_name was not exported." "See ${logs#$root/}/notarization.log"

step "Verifying"
run "Code signature is valid" codesign codesign --verify --deep --strict "$app" || fail "Code signature check failed."
run "Notarization ticket is stapled" stapler xcrun stapler validate -q "$app" || fail "Stapled ticket check failed."
run "Gatekeeper accepts the app" gatekeeper spctl --assess --type execute --verbose "$app" || fail "Gatekeeper rejected the app."
info "$(tail -n 1 "$logs/gatekeeper.log")"

step "Zipping"
run "${zip#$root/}" zip ditto -c -k --keepParent "$app" "$zip" || fail "Zipping failed."
checksum=$(shasum -a 256 "$zip" | awk '{ print $1 }')
size=$(du -h "$zip" | awk '{ print $1 }')

if $create_release; then
    step "Creating the GitHub release $tag"
    draft_flag=(--draft)
    $publish && draft_flag=()
    if [[ -z $notes_file ]]; then
        notes_file="$out/release-notes.md"
        write_notes_template >"$notes_file"
    fi
    run "Release $tag at $short" release gh release create "$tag" "$zip" "${draft_flag[@]}" \
        --target "$commit" --title "$version" --notes-file "$notes_file" \
        || fail "Creating the release failed." "The zip is ready: ${zip#$root/}"
    release_url=$(tail -n 1 "$logs/release.log")
fi

# --- Summary ------------------------------------------------------------------------------

total=$(duration $(( SECONDS - started )))
step_number=0
if ! $create_release; then
    print "\n${bold}${green}✓ Built SlidePilot $version in $total${reset} ${dim}(no release, --no-release)${reset}"
elif $publish; then
    print "\n${bold}${green}✓ Published $tag in $total${reset}"
else
    print "\n${bold}${green}✓ Created the draft release $tag in $total${reset}"
fi
$create_release && field "Release" "$release_url"
field "Zip" "${zip#$root/} ($size)"
field "SHA-256" "$checksum"
field "Commit" "$(commit_line "$commit")"
if $create_release && ! $publish; then
    field "Next" "Write the notes in the draft on GitHub, then publish it; the docs update by themselves."
fi
print
