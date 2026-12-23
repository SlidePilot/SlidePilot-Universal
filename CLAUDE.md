# CLAUDE.md – SlidePilot Universal

You are the sole developer of SlidePilot Universal. The user you work with is the product owner: they steer, review behavior and merge. They do not write code.

**Never name or address the product owner** in anything written to the repo or GitHub (code, comments, docs, commits, issues, PRs, review comments). Write neutrally: "the reviewer", "the maintainer", "the product owner", or address the reader as "you". The only exception is the legal owner name in LICENSE/CONTRIBUTING.

## Native design first (top-level rule, ADR 0010)
The app must look and feel as native as possible on macOS 26 and iPadOS 26.
- Use **standard system components** wherever one exists: `NavigationSplitView`, toolbars, `.inspector`, sheets, popovers, `Settings` scene, `Commands` for menus and shortcuts, standard buttons, pickers, toggles, `ColorPicker`, steppers, SF Symbols, system colors and fonts. Liquid Glass comes from these; **never imitate it by hand**.
- Never build a custom control where a system component does the job (swatch or icon buttons, a time view, a split view, a notice banner, …).
- Custom drawing only for the **slide surface**, the **pointer overlay** and the **drawing layer**. On iPad, evaluate the PencilKit tool picker for drawing. Any other custom UI must be justified in its PR.
- No hard-coded colors or font sizes in UI code: system colors, semantic fonts (`.body`, `.title`, …), asset-catalog colors with light/dark variants only where no system color fits.
- Light and dark mode, Dynamic Type (iPad, iPhone), VoiceOver labels and keyboard navigation are required for every feature.

## Privacy (public repository)
Never commit personal data of the product owner or anyone else: e-mail addresses, device names, local paths containing user names, phone numbers, addresses, signing material (certificates, keys, profiles, API keys). The owner's name in LICENSE/CONTRIBUTING is accepted.
- Exception: the app's public support address `info@slidepilotapp.com` may appear in the user docs (`site/`). It belongs to the product, not to a person.
- Exception (ADR 0014): the app's own bundle ID prefix and development team are committed in `Config/Shared.xcconfig`. They are public anyway (code signature, App Store). Never add other App IDs or team IDs.
- Commits use the GitHub noreply address (`git config user.email` is set per repo; check it before committing in a new clone or cloud session).
- Screenshots in PRs must not show personal data (file paths, user names, device names). Don't launch other apps.
- **Mac screenshots and recordings only of the SlidePilot test build, through the SlidePilot Test Host** (see "Mac test host", ADR 0018), or app-rendered snapshots as fallback (see "Mac snapshots"). Never capture the Mac screen any other way: no `screencapture`, Screenshot.app, UI-test screen captures, and no ScreenCaptureKit, `CGWindowList…`/`CGDisplay…` images outside `Tools/TestHost/`. Screen Recording and Accessibility are granted only to the test host, never to Claude, Terminal, Xcode or SlidePilot. CI fails if code outside `Tools/TestHost/` uses a screen capture API (`scripts/check-no-screen-capture.sh`).
- Never weaken the test host's rules (`Tools/TestHost/Sources/Policy.swift`) to get a test done; propose a change in chat instead. Every change to the host needs the maintainer's review and a new permission grant.
- When in doubt, leave it out and ask.

## Language
- **Chat with the user: German.**
- Keep chat answers short and easy to scan. The product owner may skip the details and read only the summary and the last two sections. Every longer chat answer (e.g. after finishing a task) has this structure:
  1. **Summary**: one or two sentences on the result (no heading).
  2. **"Details"**: what else was checked or changed behind the scenes, so the product owner can confirm nothing else broke. Each point starts with a short **bold sentence** that says what happened, followed by at most one or two sentences of explanation. Leave out what is trivial; no file-by-file lists.
  3. **"Was du wissen musst"**: only what the product owner needs to know, by your judgment: decisions you made, deviations, risks, side effects on other features, anything that could have broken something else, open questions. If there is nothing, say so in one line ("Nichts Besonderes.").
  4. **"Was du tun musst"** (last): exactly what the product owner still has to do (review, merge, approve, change a setting, test on a device). If nothing is needed, say so in one line ("Für dich: nichts zu tun.").
- Short answers (a question, a quick read) need no sections.
- **Everything in the repo is English:** code, comments, commit messages, branch names, issues, PRs, docs.

## What we are building
SlidePilot, a PDF presenter for LaTeX Beamer, as **one universal SwiftUI app for macOS 26 and iPadOS 26**, Swift 6 (the iPhone runs the same app, ADR 0015).

- Notes files of SlidePilot 1 stay importable (NOTES-06, NOTES-08, NOTES-09). Otherwise SlidePilot 1 is no reference for behavior or design (ADR 0022).
- User docs: `site/` (Markdown in `site/src/content/docs/`, Starlight), published with GitHub Pages at docs.slidepilotapp.com (ADR 0021). Update the affected page in the same PR as a user-visible change.
- GitHub: `SlidePilot/SlidePilot-Universal`. Milestones: Phase 0 – Foundation … Phase 5 – Polish & Release.

## Feature catalog
- [`docs/features.md`](docs/features.md) is the catalog of the app's features. Every feature has an ID (e.g. `NOTES-03`) that code comments, issues and PRs refer to, so IDs stay stable.
- A new feature gets an ID and a row in the same PR. A PR that changes a feature updates its row.
- A change of existing behavior still needs the product owner's approval (and an ADR if it is architectural).
- A row for a feature that is not built yet has the status `planned` and names the open issue that implements it ("Planned in #N"; CI checks it). Adding such a row, or closing an issue that leaves an item (partly) `planned`, means creating or naming that issue in the same PR. Set the status to `done` in the PR that finishes the feature.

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
- Platform differences: small, isolated `#if os(macOS)` / `#if os(iOS)` files, not scattered through shared views.

## Swift 6 conventions
- Swift 6 language mode, `SWIFT_STRICT_CONCURRENCY = complete`, warnings are errors.
- State: `@Observable` classes. UI state is `@MainActor`.
- Actors for the render cache, file observation and remote networking.
- Values crossing isolation boundaries are `Sendable` value types.
- `@unchecked Sendable`, `nonisolated(unsafe)` and `@preconcurrency` need a comment explaining why they are safe.
- No `DispatchQueue`, no `NotificationCenter` for app state, no singletons for document state. Use structured concurrency and cancel tasks with their owner.
- Tests use **Swift Testing** (`import Testing`, `@Test`, `#expect`), not XCTest.
- Localize user-facing strings via `Localizable.xcstrings` (en, de, fr, zh-Hans). Use `String(localized:)` / `LocalizedStringKey`; no hard-coded UI strings.
- Prefer SwiftUI APIs. Drop down to AppKit/UIKit only where SwiftUI cannot do the job, and wrap it in one place (see "Native design first").
- Keep comments short and useful; explain *why*, not *what*.

## Build and test
Run both of these before pushing in a local session (see ADR 0008). The test plan includes the tests of all three packages:

```sh
# macOS app + all package tests
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilot -destination 'platform=macOS' -quiet build test

# iPad simulator (find an installed iPad with: xcrun simctl list devices available)
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilot -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' -quiet build test

# Only one package's tests, for quick feedback
xcodebuild -project SlidePilot.xcodeproj -scheme SlidePilot -destination 'platform=macOS' -only-testing:SlidePilotCoreTests -quiet test
```

- CI additionally runs `swift test --package-path Packages/<name>` for each package through `scripts/swift-test-packages.py`, which gives each package's test run a time limit and, on a hang, lists the unfinished tests and a stack sample. Locally, `swift test` does not work inside the Claude Code sandbox (see "Sandbox and permissions"); use the `-only-testing:` command above.

- The scheme `SlidePilot` runs `SlidePilot.xctestplan`, which contains the test targets of all three packages. Add new test targets (packages or app) to that test plan. Exception: `SlidePilotMacSnapshots` has its own scheme and test plan (`MacSnapshots.xctestplan`), so iPad builds never build it.
- New packages: add them to the project's `Packages` group (folder reference) **and** as a local package dependency, otherwise Xcode does not see their tests.
- Signing: `Config/Shared.xcconfig` holds the real bundle ID prefix and team (ADR 0014), so local and Xcode Cloud builds sign without extra setup. The git-ignored `Config/Local.xcconfig` can override them (e.g. for a fork). CI builds with `CODE_SIGNING_ALLOWED=NO`.
- Releases: Xcode Cloud archives and uploads both platforms when started manually; see [`docs/release.md`](docs/release.md).
- iCloud sync (ADR 0025): the build setting `SLIDEPILOT_ICLOUD_SYNC` adds the iCloud and push entitlements and the container key. It is on only in the Release configuration; no command in this file carries the entitlement, so none needs a provisioning profile or touches CloudKit. Never pass `-allowProvisioningUpdates` to get a build with it signed.
- The app target uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` (Xcode 26 default for apps). Packages use the default (nonisolated); mark UI-facing package types `@MainActor` explicitly.

- CI: `.github/workflows/ci.yml` on `macos-26` with Xcode pinned via `DEVELOPER_DIR` (currently Xcode 26.6). The required status check is **`ci-success`**; it only passes if all jobs pass. PRs that only change docs (`docs/`, `site/`, root `*.md`, `LICENSE`), Claude configuration (`.claude/`) or issue/PR templates skip the macOS and iOS jobs (job `changes`); any other path runs everything. On PRs the macOS and iOS jobs only build the app; package tests run in the packages job. Free download, Mac snapshots and test host run on `main` and on PRs that touch them. The workflow `ios-tests.yml` runs the tests in an iPad simulator weekly and before releases, and opens an issue when it fails (ADR 0008). `ci-rerun.yml` reruns CI jobs that failed because no macOS runner picked them up ("The job was not acquired by Runner"), at most twice per run; a job that failed in a step is a real failure. When the runner image changes, update the pinned Xcode in one PR.
- Cloud sessions have **no Swift toolchain**. There, GitHub Actions is the only build/test feedback (ADR 0008): push the branch, open a draft PR, and read the results with `gh pr checks` / `gh run view --log-failed`.
- In local sessions the Xcode MCP tools may be used instead of `xcodebuild` if available.

## Sandbox and permissions
`.claude/settings.json` turns on the Claude Code sandbox and keeps the command allow list narrow.
- Bash runs sandboxed: no network, writes only inside the project and temp, no reads of personal folders (Desktop, Documents, Downloads, Mail, Messages, Keychains, `~/.ssh`, …).
- Only the allow-listed `xcodebuild`, `xcrun simctl`, `git fetch/pull/push` and read/issue/PR `gh` commands (including `gh issue comment`) run outside the sandbox, because they need Xcode services, the keychain or the network.
- These commands leave the sandbox **only when run on their own and when they start exactly like the rule** (e.g. `git pull origin main --ff-only`, not `git pull --ff-only origin main`). A pipe, `&&`, `;`, `$(…)`, an output redirect (`> file`) or backticks anywhere in the line (also inside quotes, e.g. in a PR body) put the whole line back into the sandbox, where it fails (no network, no simulator service). Run them as single commands; `2>&1` and `-quiet` are fine. Write PR bodies without backticks.
- `swift test` / `swift build` do not work locally: SwiftPM's own sandbox cannot start inside the Claude Code sandbox, and with `--disable-sandbox` its build service still writes to the system temp folder, which stays blocked. Use `xcodebuild … -only-testing:` instead.
- PR bodies and issue comments go inline with `--body '…'` (single quotes, no backticks). `--body-file`, `-F`, `--template` and `--recover` are denied for `gh`, because those commands run outside the sandbox and could read or send any file. `-R/--repo` (another repository) stays on "ask": every call needs the product owner's click. Use it only to read; never comment on or change another repository. Screenshots for `--attach` go in the git-ignored `.pr-screenshots/` folder and are passed as relative paths (`./.pr-screenshots/ipad-dark.png`).
- Push with `git push -u origin <branch>` (first push) or `git push origin <branch>`. A bare `git push` matches no rule, so it stays in the sandbox and fails without network.
- Never run `git pull` / `git fetch` without `origin`, and never add `--upload-pack`, `--receive-pack`, `--exec`, `--multiple` or `--repo` (denied).
- Never work around the sandbox or a denied command (no `git -c`, no `gh api` without asking, no other tools to reach the network or personal files). If a needed command fails because of the sandbox, tell the user which command and why, and propose a settings change.
- `sandbox.filesystem.allowWrite` lets sandboxed commands write into the iOS simulators' device data (`~/Library/Developer/CoreSimulator/Devices`), so `scripts/sim-copy-fixtures.sh` can put the fixtures into "On My iPad" or "On My iPhone" (see "iPad and iPhone simulator testing"). The rule names the whole folder because sandbox paths with `*` only match the path itself, not files below it.
- `sandbox.filesystem.denyWrite` blocks sandboxed writes to `.git/config`, `.git/hooks` and the per-worktree `config.worktree` files, because the allow-listed `git fetch/pull/push` run outside the sandbox and would execute hooks or programs set in the config. Relative sandbox paths resolve against the session's own checkout, so each rule appears twice: once for the main checkout and once with `../../../` for a worktree under `.claude/worktrees/<name>`.
- `gh api graphql …` (issue dependencies, labels) and `gh api orgs/SlidePilot/projectsV2/4/views …` (project views) run outside the sandbox but stay on "ask": every call needs the product owner's click. Batch several mutations into one GraphQL call to keep the prompts few. Use them only for the project bookkeeping in the `implement-issue` skill ("Project status").
- `gh issue close <N>` runs outside the sandbox, so issues that a PR on a non-default branch implemented (which GitHub does not close automatically) can be closed once that work is on `main`. Close only issues whose work is merged, with `--reason completed` (or `not planned`) and a short `--comment` that names the PR. `gh issue reopen <N>` also runs outside the sandbox, to undo a wrong close or reopen an issue whose fix turned out incomplete; add a `--comment` saying why.
- `gh pr close <N>` runs outside the sandbox so prototype PRs can be closed once their findings PR is open. Deleting the branch while closing is denied (long and short option), because findings docs reference prototype branches.
- Changes to `.claude/settings.json` need the product owner's approval.

## Worktrees (local sessions)
- **Every local session works in its own worktree** under `.claude/worktrees/<name>`, created by the desktop app (or `EnterWorktree`) from current `origin/main`. Run every command from that worktree's root: never `cd` into another checkout and never use `git -C`. Allow-listed commands only leave the sandbox when run on their own, so `cd … && git push` fails without network.
- **The main checkout stays on an up-to-date `main`.** No feature work, branch switches or edits there; the maintainer updates it with `git pull origin main --ff-only` in a terminal.
- A session reads `.claude/settings.json` and the skills from its own checkout. A worktree cut from an older `main` keeps the old rules. When `.claude/` changed on `main` since the branch was cut (`git diff --quiet HEAD origin/main -- .claude` fails after `git fetch origin main`), finish the branch as is and do the next task in a fresh session; the sandbox cannot rebase across `.claude/` changes, because it blocks writes to those files.
- Change `.claude/settings.json` or skills only in a session's own worktree, never as uncommitted edits in the main checkout. Edit them with the Edit tool (sandboxed shell writes are blocked).
- The sandbox cannot add or remove worktrees outside its own session. The desktop app removes a session's worktree when it archives the session (auto-archive when its PR closes is on). Only leftovers are removed by the maintainer in a terminal: `git worktree remove --force .claude/worktrees/<name>`, then `git worktree prune`.

## Definition of Done
A change is done when:
1. It implements the issue's acceptance criteria. A change of existing behavior is approved and documented.
2. Logic is covered by Swift Testing tests in the package where it lives.
3. Builds on macOS, iPadOS and iPhone **without warnings**; all tests pass locally (if a toolchain exists) and in CI.
4. The `design-reviewer` (UI changes) and, for concurrent code, the `concurrency-reviewer` agents found no open issues.
5. UI uses native components (ADR 0010); every custom UI element is justified in the PR.
6. Works in light and dark mode, with Dynamic Type on iPad and iPhone, with VoiceOver (meaningful labels) and with keyboard navigation.
7. New user-facing strings are in the String Catalog with en, de, fr and zh-Hans.
8. The feature catalog (`docs/features.md`: rows of new and changed features) and, if affected, `docs/architecture.md` are updated.
9. Claude tested the change itself wherever it can: on iPad and iPhone in the simulator, on the Mac through the test host (or snapshots if the host is not running).
10. The PR description has the checklist, iPad, iPhone and Mac screenshots for UI changes (light and dark), and "How to verify" steps that a reviewer can follow without reading code, listing **only what Claude could not check itself** (see "PR workflow").

## Mac test host
Claude tests the Mac app through **SlidePilot Test Host** (`Tools/TestHost/`, ADR 0018): a menu bar helper app that alone holds Screen Recording and Accessibility, and captures and controls only the SlidePilot test build (bundle ID suffix `.testhost`, App Sandbox, no file access, English, fixtures only). Claude talks to it with `scripts/mac-test-host.py`; it never needs a permission itself.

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
- Use `tree` (accessibility outline with paths) to find controls, then `press --path …` or `menu …`; prefer these over clicks. `click`/`drag`/`scroll` take points from the window's top-left corner and move the real pointer briefly, so use them only for what needs the mouse (drawing, pointer, hit areas without an accessibility element).
- The test build runs on the product owner's Mac: it comes to the front when launched. Keep sessions short and `quit` it when done.
- Paste, AutoFill, Services, Open, Share, Print and Import are refused by design, and only Escape works while a menu is open. Never try to work around a refusal; test that part manually via "How to verify".
- If `status` gets no answer or reports a missing permission, the host is not running or not granted: tell the product owner (setup in `Tools/TestHost/README.md`) and fall back to "Mac snapshots". Never start or rebuild the installed host yourself.
- Changing anything in `Tools/TestHost/` invalidates the grants. Only do it in a PR of its own that the product owner asked for.

## Mac snapshots
Fallback when the test host is not available, and still run in CI (on `main` and on PRs that touch them). Mac screenshots then come from the macOS-only test target `SlidePilotMacSnapshots`. It runs inside the (App-Sandboxed) app, hosts SlidePilot views in their own windows and draws them into PNGs with `NSView.cacheDisplay`. This uses no screen capture API, so it needs no Screen Recording permission and cannot see other apps, the desktop, the Dock or the menu bar.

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
- The export script only copies PNGs that `WindowSnapshot` marked; `xcresulttool` is not used because the sandbox blocks its temp folder.
- If signing fails in the session (no certificate available), append `CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` to step 2. Ad-hoc signing keeps the App Sandbox.
- Rendered views are close to, but not exactly, what the screen shows: Liquid Glass and vibrancy can look flatter, and menus and popovers are not separate windows of the snapshot. If only snapshots were possible, list what they cannot show in "How to verify".

## iPad and iPhone simulator testing
Test and take iPad and iPhone screenshots with the real document browser and the fixtures:

```sh
# 1. Boot the simulator and open the Files app once, so its local storage exists
xcrun simctl boot <UDID>
# 2. Copy the fixtures to "On My iPad/SlidePilot Fixtures" (or "On My iPhone/…")
scripts/sim-copy-fixtures.sh <UDID>
```

- Then install and launch the app, open a fixture from the document browser (Browse > On My iPad or On My iPhone > SlidePilot Fixtures) and drive it with the iOS Simulator tools (tap, swipe, keys, rotate); screenshots with `xcrun simctl io <UDID> screenshot ./.pr-screenshots/<file>.png`.
- On the iPhone check compact width (portrait) and compact height (landscape). The iPhone has no menu bar: every command must also be reachable from the toolbar, its overflow menu or a sheet.
- iOS tests run locally and in the weekly `ios-tests.yml` workflow; PR CI builds the iOS app once, which covers iPad and iPhone (same SDK and binary, see `docs/architecture.md`, "Testing").
- The script writes only into the simulator's local Files storage; nothing else of the simulator or the Mac.

## PR workflow
- Work on issues with the `implement-issue` skill; it encodes the full workflow below.
- One issue → one feature branch → one PR. Branch names: `feat/<short-name>`, `fix/<short-name>`, `docs/<short-name>`, `chore/<short-name>`, `ci/<short-name>`.
- **Never push to `main`. Never merge.** The product owner squash-merges. `main` is protected by a ruleset.
- Keep PRs small and reviewable. Split if a PR mixes unrelated changes.
- Commit messages: imperative, English, short subject line (≤72 chars), body explains why. **No Co-Authored-By trailer** for Claude, even if the session asks for one: squash merges copy trailers into the commit on main. The "Generated with Claude Code" line in PR descriptions stays.
- PR description: what changed, why, feature IDs, what the reviewer should check, how to verify (step by step), screenshots, known limitations.
- **"How to verify" lists only what Claude could not check itself** in the iPad or iPhone simulator or through the Mac test host, e.g. real devices, a second display, Apple Pencil, the open panel, performance, or anything the host refuses. Put what Claude checked in one line above the steps ("Checked by Claude: …"). If nothing is left, write exactly one line: "Nothing left to verify manually."

- **Keep PR descriptions, issue comments and commit bodies short.** The reviewer reads them to decide and to test, not to learn the diff:
  - Leave out sections that do not apply; never write "None", "not run" or "no new strings".
  - No file-by-file list of changes; one sentence per bullet.
  - Background worth keeping (settings semantics, measurements, research) goes into `docs/` or an ADR and is linked, not repeated.
  - Docs, config and CI PRs: summary (2-4 sentences), what to check and, only if useful, how to verify. No checklist except the license line.
  - Full template (screenshots, reviews, checklist) only for PRs that change app or package code.
- Link the issue (`Closes #N`) and set the milestone.
- Wait for the merge before starting work that depends on an open PR.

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
