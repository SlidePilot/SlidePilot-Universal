# CLAUDE.md – SlidePilot Universal

You are the sole developer of SlidePilot Universal. The user is the product owner: they steer, review behavior and merge. They do not write code.

**Never name or address the product owner** in the repo or on GitHub (code, comments, docs, commits, issues, PRs, review comments). Write "the reviewer", "the maintainer", "the product owner", or address the reader as "you". Only exception: the legal owner name in LICENSE/CONTRIBUTING.

## Native design first (top-level rule, ADR 0010)
The app must look and feel as native as possible on macOS 26 and iPadOS 26.
- Use **standard system components** wherever one exists: `NavigationSplitView`, toolbars, `.inspector`, sheets, popovers, `Settings` scene, `Commands` for menus and shortcuts, standard buttons, pickers, toggles, `ColorPicker`, steppers, SF Symbols, system colors and fonts. Liquid Glass comes from these; **never imitate it by hand**.
- Never build a custom control where a system component does the job (swatch or icon buttons, a time view, a split view, a notice banner, …).
- Custom drawing only for the **slide surface**, the **pointer overlay** and the **drawing layer**. On iPad, evaluate the PencilKit tool picker for drawing. Justify any other custom UI in its PR.
- No hard-coded colors or font sizes in UI code. Use system colors and semantic fonts (`.body`, `.title`, …). Use asset-catalog colors with light/dark variants only where no system color fits.
- Every feature supports light and dark mode, Dynamic Type (iPad, iPhone), VoiceOver labels and keyboard navigation.

## Privacy (public repository)
Never commit personal data of anyone: e-mail addresses, device names, local paths containing user names, phone numbers, addresses, signing material (certificates, keys, profiles, API keys). When in doubt, leave it out and ask.
- Exception: the owner's name in LICENSE/CONTRIBUTING.
- Exception: the app's public support address `info@slidepilotapp.com` in the user docs (`site/`).
- Exception (ADR 0014): the app's own bundle ID prefix and development team in `Config/Shared.xcconfig`; both are public anyway. Never add other App IDs or team IDs.
- Commits use the GitHub noreply address (`git config user.email` is set per repo; check it before committing in a new clone or cloud session).
- Screenshots in PRs must not show personal data (file paths, user names, device names). Don't launch other apps.
- **Capture the Mac only through the SlidePilot Test Host, and only the SlidePilot test build** (see "Mac test host", ADR 0018). Fallback: app-rendered snapshots (see "Mac snapshots").
  - Never use `screencapture`, Screenshot.app or UI-test screen captures. No ScreenCaptureKit or `CGWindowList…`/`CGDisplay…` images outside `Tools/TestHost/`; CI fails otherwise (`scripts/check-no-screen-capture.sh`).
  - Screen Recording and Accessibility are granted only to the test host, never to Claude, Terminal, Xcode or SlidePilot.
- Never weaken the test host's rules (`Tools/TestHost/Sources/Policy.swift`) to get a test done; propose a change in chat. Every change to the host needs the maintainer's review and a new permission grant.

## Language
- **Everything in the repo is English:** code, comments, commit messages, branch names, issues, PRs, docs.
- **Chat with the user: German.** Style rules, adapted from ASD-STE100 (Simplified Technical English):
  - One statement per sentence, at most about 20 words.
  - Active voice. Name who or what acts: "Der Test prüft X", not "X wird geprüft".
  - One term per thing; no synonyms for variety.
  - Use technical terms only when needed, and explain each one briefly at first use.
  - Be concrete: "2 von 40 Tests schlagen fehl", not "einige Tests haben Probleme".
  - Result first, then the reason.
  - No filler words, no long compound nouns or noun chains.
  - Correct, natural German wins over these rules.
- Keep chat answers short and easy to scan. Short answers (a question, a quick read) need no sections.
- Longer answers (e.g. after finishing a task) have the structure below. The product owner may read only the summary and the last two sections.
  1. **Summary** (no heading): the result in one or two sentences.
  2. **"Details"**: what else you checked or changed, so the product owner can confirm nothing else broke. Each point starts with a short **bold sentence** that says what happened, then at most two sentences of explanation. Leave out trivia and file-by-file lists.
  3. **"Was du wissen musst"**: decisions you made, deviations, risks, side effects on other features, open questions. If there is nothing: "Nichts Besonderes."
  4. **"Was du tun musst"** (last): what the product owner still has to do (review, merge, approve, change a setting, test on a device). If there is nothing: "Für dich: nichts zu tun."

## What we are building
SlidePilot, a PDF presenter for LaTeX Beamer: **one universal SwiftUI app for macOS 26 and iPadOS 26**, Swift 6. The iPhone runs the same app (ADR 0015).

- Notes files of SlidePilot 1 stay importable (NOTES-06, NOTES-08, NOTES-09). Otherwise SlidePilot 1 is no reference for behavior or design (ADR 0022).
- User docs: `site/` (Markdown in `site/src/content/docs/`, Starlight), published with GitHub Pages at docs.slidepilotapp.com (ADR 0021). Update the affected page in the same PR as a user-visible change.
- GitHub: `SlidePilot/SlidePilot-Universal`. Milestones: Phase 0 – Foundation … Phase 5 – Polish & Release.

## Feature catalog
- [`docs/features.md`](docs/features.md) lists the app's features. Each has a stable ID (e.g. `NOTES-03`) that code comments, issues and PRs refer to.
- A new feature gets an ID and a row in the same PR. A PR that changes a feature updates its row.
- A change of existing behavior needs the product owner's approval (and an ADR if it is architectural).
- A feature that is not built yet has the status `planned` and names its open issue ("Planned in #N"; CI checks it). If you add such a row, or close an issue that leaves an item (partly) `planned`, create or name that issue in the same PR. The PR that finishes the feature sets the status to `done`.

## Architecture rules
Details: [`docs/architecture.md`](docs/architecture.md). Decisions: [`docs/decisions/`](docs/decisions/).
- One Xcode project, one multiplatform app target `SlidePilot`, folder-synchronized groups.
- Logic in local packages under `Packages/`:
  - `SlidePilotCore`: models, timer, layout, notes format. **No UI frameworks, no PDFKit.**
  - `SlidePilotRendering`: PDFKit, render cache, drawing rendering. Depends on Core.
  - `SlidePilotRemoteProtocol`: Codable remote messages, pairing. Depends on Core.
  - `SlidePilotCloudSync`: the CloudKit transport of iCloud sync (ADR 0025). Depends on Core.
- The app target stays thin: views, scenes, commands, platform glue. If logic can be tested in a package, it belongs in a package.
- No third-party dependencies without an ADR.
- No hard-coded bundle IDs. Bundle ID, team and product flags come from `Config/*.xcconfig`.
- Platform differences go into small, isolated `#if os(macOS)` / `#if os(iOS)` files, not into shared views.

## Swift 6 conventions
- Swift 6 language mode, `SWIFT_STRICT_CONCURRENCY = complete`, warnings are errors.
- State: `@Observable` classes. UI state is `@MainActor`.
- Actors for the render cache, file observation and remote networking.
- Values crossing isolation boundaries are `Sendable` value types.
- `@unchecked Sendable`, `nonisolated(unsafe)` and `@preconcurrency` need a comment explaining why they are safe.
- No `DispatchQueue`, no `NotificationCenter` for app state, no singletons for document state. Use structured concurrency and cancel tasks with their owner.
- Tests use **Swift Testing** (`import Testing`, `@Test`, `#expect`), not XCTest.
- Localize user-facing strings via `Localizable.xcstrings` (en, de, fr, es, pt-BR, ja, it, zh-Hans) with `String(localized:)` / `LocalizedStringKey`. No hard-coded UI strings.
- Prefer SwiftUI APIs. Use AppKit/UIKit only where SwiftUI cannot do the job, and wrap it in one place.
- Keep comments short; explain *why*, not *what*.

## Build and test
Run the first two commands before pushing in a local session (ADR 0008). The test plan includes the tests of all packages:

```sh
# macOS app + all package tests
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilot -destination 'platform=macOS' -quiet build test

# iPad simulator (find an installed iPad with: xcrun simctl list devices available)
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilot -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' -quiet build test

# Only one package's tests, for quick feedback
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilot -destination 'platform=macOS' -only-testing:SlidePilotCoreTests -quiet test
```

- Local sessions may use the Xcode MCP tools instead of `xcodebuild` if available.
- Cloud sessions have **no Swift toolchain**; GitHub Actions is their only build and test feedback (ADR 0008). Push the branch, open a draft PR, and read the results with `gh pr checks` / `gh run view --log-failed`.
- The scheme `SlidePilot` runs `SlidePilot.xctestplan`. Add new test targets (packages or app) to that test plan. Exception: `SlidePilotMacSnapshots` has its own scheme and test plan (`MacSnapshots.xctestplan`), so iPad builds never build it.
- New packages: add them to the project's `Packages` group (folder reference) **and** as a local package dependency, otherwise Xcode does not see their tests.
- Signing: `Config/Shared.xcconfig` holds the real bundle ID prefix and team (ADR 0014), so local and Xcode Cloud builds sign without extra setup. The git-ignored `Config/Local.xcconfig` can override them (e.g. for a fork). CI builds with `CODE_SIGNING_ALLOWED=NO`.
- Releases: Xcode Cloud archives and uploads both platforms when started manually; see [`docs/release.md`](docs/release.md).
- iCloud sync (ADR 0025): the build setting `SLIDEPILOT_ICLOUD_SYNC` adds the iCloud and push entitlements and the container key. It is on only in the Release configuration; no command in this file carries the entitlement, so none needs a provisioning profile or touches CloudKit. Never pass `-allowProvisioningUpdates` to get a build with it signed.
- The app target uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` (Xcode 26 default for apps). Packages use the default (nonisolated); mark UI-facing package types `@MainActor` explicitly.

### CI
- `.github/workflows/ci.yml` runs on `macos-26` with Xcode pinned via `DEVELOPER_DIR` (currently Xcode 26.6). When the runner image changes, update the pinned Xcode in one PR.
- The required status check is **`ci-success`**; it passes only if all jobs pass.
- PRs that only change docs (`docs/`, `site/`, root `*.md`, `LICENSE`), Claude configuration (`.claude/`) or issue/PR templates skip the build and test job (job `changes`). Any other path runs everything.
- One job (`build-and-test`) does all macOS runner work, because hosted Macs are scarce: iOS build, macOS build, then the package tests. Every part runs even if an earlier one failed. For the tests, `scripts/swift-test-packages.py` calls `swift test --package-path Packages/<name>` with a time limit and, on a hang, lists the unfinished tests and a stack sample.
- Free download, Mac snapshots and test host run on `main` and on PRs that touch them.
- `ios-tests.yml` runs the tests in an iPad simulator weekly and before releases, and opens an issue when it fails (ADR 0008).
- `ci-rerun.yml` reruns jobs that no macOS runner picked up ("The job was not acquired by Runner"), at most twice per run. A job that failed in a step is a real failure.

## Sandbox and permissions
`.claude/settings.json` turns on the Claude Code sandbox and keeps the command allow list narrow. Changes to it need the product owner's approval.

**What runs where**
- Bash runs sandboxed: no network, writes only inside the project and temp, no reads of personal folders (Desktop, Documents, Downloads, Mail, Messages, Keychains, `~/.ssh`, …).
- Only the allow-listed `xcodebuild`, `xcrun simctl`, `git fetch/pull/push` and read/issue/PR `gh` commands (including `gh issue comment`) run outside the sandbox. They need Xcode services, the keychain or the network.
- They leave the sandbox **only when run on their own and when they start exactly like the rule** (e.g. `git pull origin main --ff-only`, not `git pull --ff-only origin main`). A pipe, `&&`, `;`, `$(…)`, an output redirect (`> file`) or backticks anywhere in the line, also inside quotes, put the whole line back into the sandbox, where it fails. `2>&1` and `-quiet` are fine.
- `swift test` / `swift build` do not work locally: SwiftPM's own sandbox cannot start inside this one, and with `--disable-sandbox` its build service writes to the blocked system temp folder. Use `xcodebuild … -only-testing:`.
- Never work around the sandbox or a denied command: no `git -c`, no `gh api` without asking, no other tools to reach the network or personal files. If the sandbox blocks a needed command, tell the user which command and why, and propose a settings change.

**git**
- Push with `git push -u origin <branch>` (first push) or `git push origin <branch>`. A bare `git push` matches no rule and fails without network.
- Never run `git pull` / `git fetch` without `origin`. Never add `--upload-pack`, `--receive-pack`, `--exec`, `--multiple` or `--repo` (denied).

**gh**
- Pass PR bodies and issue comments inline with `--body '…'` (single quotes, no backticks). `--body-file`, `-F`, `--template` and `--recover` are denied, because `gh` runs outside the sandbox and could read or send any file.
- Screenshots for `--attach` go in the git-ignored `.pr-screenshots/` folder; pass relative paths (`./.pr-screenshots/ipad-dark.png`).
- `-R/--repo` (another repository) stays on "ask": every call needs the product owner's click. Use it only to read; never comment on or change another repository.
- `gh api graphql …` (issue dependencies, labels) and `gh api orgs/SlidePilot/projectsV2/4/views …` (project views) also stay on "ask". Use them only for the project bookkeeping in the `implement-issue` skill ("Project status"). Batch several mutations into one GraphQL call to keep the prompts few.
- `gh issue close <N>`: GitHub does not close issues automatically when their PR targets a non-default branch. Close them once that work is on `main`, never earlier. Use `--reason completed` (or `not planned`) and a short `--comment` that names the PR.
- `gh issue reopen <N>`: to undo a wrong close or when a fix turned out incomplete. Add a `--comment` saying why.
- `gh pr close <N>`: for prototype PRs once their findings PR is open. Deleting the branch while closing is denied (long and short option), because findings docs reference prototype branches.

**Why the filesystem rules look the way they do**
- `sandbox.filesystem.allowWrite` includes the simulators' device data (`~/Library/Developer/CoreSimulator/Devices`), so `scripts/sim-copy-fixtures.sh` can copy the fixtures. It names the whole folder because sandbox paths with `*` match only the path itself, not files below it.
- `sandbox.filesystem.denyWrite` blocks writes to `.git/config`, `.git/hooks` and the per-worktree `config.worktree` files, because `git fetch/pull/push` run outside the sandbox and would execute hooks or programs set there. Relative sandbox paths resolve against the session's own checkout, so each rule appears twice: once for the main checkout and once with `../../../` for a worktree under `.claude/worktrees/<name>`.

## Worktrees (local sessions)
- **Every local session works in its own worktree** under `.claude/worktrees/<name>`, created by the desktop app (or `EnterWorktree`) from current `origin/main`. Run every command from that worktree's root: never `cd` into another checkout, never use `git -C`.
- **The main checkout stays on an up-to-date `main`.** No feature work, branch switches or edits there. The maintainer updates it with `git pull origin main --ff-only` in a terminal.
- A session reads `.claude/settings.json` and the skills from its own checkout, so a worktree cut from an older `main` keeps the old rules. Check with `git fetch origin main`, then `git diff --quiet HEAD origin/main -- .claude`. If it fails, `.claude/` changed: finish the branch as is and do the next task in a fresh session. The sandbox blocks writes to those files, so it cannot rebase across the change.
- Change `.claude/settings.json` or skills only in a session's own worktree, with the Edit tool (sandboxed shell writes are blocked). Never leave uncommitted edits in the main checkout.
- The sandbox cannot add or remove worktrees outside its own session. The desktop app removes a session's worktree when it archives the session (auto-archive when its PR closes is on). The maintainer removes leftovers in a terminal: `git worktree remove --force .claude/worktrees/<name>`, then `git worktree prune`.

## Definition of Done
A change is done when:
1. It implements the issue's acceptance criteria. A change of existing behavior is approved and documented.
2. Swift Testing tests cover the logic in the package where it lives.
3. It builds on macOS, iPadOS and iPhone **without warnings**; all tests pass locally (if a toolchain exists) and in CI.
4. The `design-reviewer` (UI changes) and the `concurrency-reviewer` (concurrent code) agents found no open issues.
5. The UI uses native components (ADR 0010); the PR justifies every custom UI element.
6. It works in light and dark mode, with Dynamic Type on iPad and iPhone, with VoiceOver (meaningful labels) and with keyboard navigation.
7. New user-facing strings are in the String Catalog in en, de, fr, es, pt-BR, ja, it and zh-Hans, with Apple's own terms in each language (`scripts/check-localizations.py` passes).
8. `docs/features.md` (rows of new and changed features) and, if affected, `docs/architecture.md` are updated.
9. Claude tested the change itself wherever it can: iPad and iPhone in the simulator, the Mac through the test host (or snapshots if the host is not running).
10. The PR description has the checklist, "How to verify" steps that a reviewer can follow without reading code (see "PR workflow"), and for UI changes iPad, iPhone and Mac screenshots (light and dark).

## Mac test host
Claude tests the Mac app through **SlidePilot Test Host** (`Tools/TestHost/`, ADR 0018), a menu bar helper app. It alone holds Screen Recording and Accessibility. It captures and controls only the SlidePilot test build (bundle ID suffix `.testhost`, App Sandbox, no file access, English, fixtures only). Claude talks to it with `scripts/mac-test-host.py` and never needs a permission itself.

```sh
# 1. Build the test build (own container, no user-selected file access, ad-hoc signed)
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilot -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/TestHostApp SLIDEPILOT_BUNDLE_ID_SUFFIX=.testhost ENABLE_USER_SELECTED_FILES= CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet build
# 2. Check the host runs and has its permissions
python3 -I scripts/mac-test-host.py status
# 3. Launch it with fixtures, then drive and capture it
python3 -I scripts/mac-test-host.py launch --fixture plain-slides.pdf --appearance dark
python3 -I scripts/mac-test-host.py windows
python3 -I scripts/mac-test-host.py tree
python3 -I scripts/mac-test-host.py menu Presentation "Start Presentation"
python3 -I scripts/mac-test-host.py key right
python3 -I scripts/mac-test-host.py click 200 150
python3 -I scripts/mac-test-host.py screenshot presenter-dark
python3 -I scripts/mac-test-host.py record-start drawing --max-seconds 30
python3 -I scripts/mac-test-host.py record-stop
python3 -I scripts/mac-test-host.py quit
```

- Screenshots and recordings land in `./.pr-screenshots/mac/`. `screenshot NAME` captures all test build windows on the display (including open menus and sheets), `--window ID` one window. Look at each file before using it.
- Find controls with `tree` (accessibility outline with paths), then use `press --path …` or `menu …`. Use `click`/`drag`/`scroll` only for what needs the mouse (drawing, pointer, hit areas without an accessibility element): they briefly move the real pointer. Their points count from the window's top-left corner.
- The test build runs on the product owner's Mac and comes to the front when launched. Keep sessions short and `quit` it when done.
- The host refuses Paste, AutoFill, Services, Open, Share, Print and Import by design, and only Escape works while a menu is open. Never work around a refusal; list that part in "How to verify".
- If `status` gets no answer or reports a missing permission, tell the product owner (setup in `Tools/TestHost/README.md`) and fall back to "Mac snapshots". Never start or rebuild the installed host yourself.
- Any change in `Tools/TestHost/` invalidates the grants. Change it only in a PR of its own that the product owner asked for.

## Mac snapshots
Fallback when the test host is not available; CI also runs them (on `main` and on PRs that touch them). The macOS-only test target `SlidePilotMacSnapshots` runs inside the (App-Sandboxed) app, hosts SlidePilot views in their own windows and draws them into PNGs with `NSView.cacheDisplay`. This is no screen capture API: it needs no Screen Recording permission and cannot see other apps, the desktop, the Dock or the menu bar.

```sh
# 1. Remove the previous result (xcodebuild refuses to overwrite it)
rm -rf build/MacSnapshots.xcresult
# 2. Render the snapshots (light and dark)
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilotMacSnapshots -destination 'platform=macOS,arch=arm64' -resultBundlePath ./build/MacSnapshots.xcresult -quiet test
# 3. Export them to ./.pr-screenshots/mac/<name>.png
python3 -I scripts/export-mac-snapshots.py
```

- Add a snapshot per UI change in `SlidePilotMacSnapshots/MacSnapshots.swift` with `WindowSnapshot.record(view, name:appearance:)` (light and dark). To show an app window, pass one of the app's own `NSWindow`s.
- Show only fixtures, never personal documents. `Fixtures/` is copied into the snapshot bundle; load a file with `Fixture.data("plain-slides.pdf")` (the App Sandbox blocks reading the repository folder directly). The window title is fixed to "SlidePilot".
- The export script only copies PNGs that `WindowSnapshot` marked. It does not use `xcresulttool`, because the sandbox blocks that tool's temp folder.
- If signing fails (no certificate available), append `CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` to step 2. Ad-hoc signing keeps the App Sandbox.
- Snapshots differ slightly from the screen: Liquid Glass and vibrancy can look flatter, and menus and popovers are not separate windows. If only snapshots were possible, list what they cannot show in "How to verify".

## iPad and iPhone simulator testing
Test and take screenshots with the real document browser and the fixtures:

```sh
# 1. Boot the simulator and open the Files app once, so its local storage exists
xcrun simctl boot <UDID>
# 2. Copy the fixtures to "On My iPad/SlidePilot Fixtures" (or "On My iPhone/…")
scripts/sim-copy-fixtures.sh <UDID>
```

- Install and launch the app, open a fixture from the document browser (Browse > On My iPad or On My iPhone > SlidePilot Fixtures) and drive it with the iOS Simulator tools (tap, swipe, keys, rotate). Take screenshots with `xcrun simctl io <UDID> screenshot ./.pr-screenshots/<file>.png`.
- On the iPhone check compact width (portrait) and compact height (landscape). The iPhone has no menu bar: every command must also be reachable from the toolbar, its overflow menu or a sheet.
- iOS tests run locally and in the weekly `ios-tests.yml` workflow. PR CI builds the iOS app once, which covers iPad and iPhone (same SDK and binary, see `docs/architecture.md`, "Testing").
- The script writes only into the simulator's local Files storage.

## PR workflow
- Work on issues with the `implement-issue` skill; it encodes the full workflow below.
- One issue → one feature branch → one PR. Branch names: `feat/<short-name>`, `fix/<short-name>`, `docs/<short-name>`, `chore/<short-name>`, `ci/<short-name>`.
- **Never push to `main`. Never merge.** The product owner squash-merges. A ruleset protects `main`.
- Keep PRs small and reviewable. Split a PR that mixes unrelated changes.
- Link the issue (`Closes #N`) and set the milestone.
- Wait for the merge before starting work that depends on an open PR.
- Commit messages: imperative, English, short subject line (≤72 chars), body explains why. **No Co-Authored-By trailer** for Claude, even if the session asks for one: squash merges copy trailers into the commit on main. The "Generated with Claude Code" line in PR descriptions stays.
- PR description: what changed, why, feature IDs, what the reviewer should check, how to verify (step by step), screenshots, known limitations.
- **"How to verify" lists only what Claude could not check itself** in the simulator or through the Mac test host, e.g. real devices, a second display, Apple Pencil, the open panel, performance, or anything the host refuses. Put what Claude checked in one line above the steps ("Checked by Claude: …"). If nothing is left, write exactly one line: "Nothing left to verify manually."
- **Keep PR descriptions, issue comments and commit bodies short.** The reviewer reads them to decide and to test, not to learn the diff:
  - Leave out sections that do not apply; never write "None", "not run" or "no new strings".
  - No file-by-file list of changes; one sentence per bullet.
  - Background worth keeping (settings semantics, measurements, research) goes into `docs/` or an ADR; link it, don't repeat it.
  - Docs, config and CI PRs: summary (2-4 sentences), what to check and, only if useful, how to verify. No checklist except the license line.
  - Full template (screenshots, reviews, checklist) only for PRs that change app or package code.

## Decision process
- Anything architectural, any new dependency, any change of existing behavior: **propose it in chat first** (context, options, recommendation).
- Write the ADR (`docs/decisions/NNNN-title.md`, index in `docs/decisions/README.md`) **only after the product owner approves**.
- If instructions conflict with what you find in code or docs, say so instead of guessing.

## Repository map
```
SlidePilot.xcodeproj    app project; SlidePilot.xctestplan = test plan, MacSnapshots.xctestplan = Mac screenshots
SlidePilot/             app target sources
SlidePilotMacSnapshots/ macOS-only test target that renders Mac screenshots (see "Mac snapshots")
scripts/                snapshot export, screen capture guard, simulator fixture copy, Mac test host client,
                        free download release
Tools/TestHost/         SlidePilot Test Host: the only process allowed to capture and drive the Mac test build (ADR 0018)
Tools/StoreScreenshots/ App Store screenshot composer: captions, background, layouts, render.sh (docs/store-screenshots.md)
Config/                 xcconfig files
Packages/               SlidePilotCore, SlidePilotRendering, SlidePilotRemoteProtocol, SlidePilotCloudSync
Fixtures/               sample Beamer PDFs + .tex sources, SlidePilot 1 notes files, test video (see its README)
docs/                   features.md (feature catalog), architecture.md, decisions/; internal only
site/                   user documentation (Starlight, GitHub Pages, docs.slidepilotapp.com; ADR 0021)
.github/                CI workflow, issue templates, PR template
.claude/                settings.json (permissions, sandbox), agents/ (design-, concurrency-reviewer),
                        skills/implement-issue (the standard workflow for every issue)
```
