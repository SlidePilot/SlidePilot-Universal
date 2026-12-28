# App Store screenshots

The App Store screenshots (STORE-01) are rendered by one command from files in [`Tools/StoreScreenshots/`](../Tools/StoreScreenshots/): 6 frames × 5 device sizes × 7 languages = 210 PNGs without alpha. Neither the raw captures nor the rendered images are committed; a manually started workflow uploads them to App Store Connect (see "Upload to App Store Connect").

## Quick guide: all 210 images on your Mac

From the repository root, with the Mac unlocked:

```sh
Tools/StoreScreenshots/make-screenshots.sh
```

The script shows a table of the raw captures per device and language that updates while it works, the folders it writes to (raws `build/store-raw/`, images `build/store-screenshots/`, logs `build/store-logs/`) and below it the steps as a tree that opens the running device down to its languages, with a live line of what happens right now (the UI test reports each action, e.g. opening the PDF in the document browser). It first asks which store devices to make (Mac, iPhone, iPad, iPhone Duo): all are selected, Space deselects one, Enter goes on, so it captures and renders only those. Then it asks with arrow-key menus what to capture (only what is missing, everything, or nothing and only render) and, if there are several, which simulator. For the iPhone Duo it opens Device Hub on it and asks you to fold it and turn it to portrait, then to unfold it and turn it to landscape, and goes on by itself once it sees the right display lit; if the Duo is turned the wrong way, the test stops and the script asks you to turn it and press Enter. Each language runs on its own with a time limit, and a hung test runner is retried once. At the end it renders the images. Run it again any time, also after Ctrl-C: it keeps what is complete, down to single languages.

The single steps (`capture-mac.sh`, `capture-ios.sh`, `check-raws.sh`, `render.sh`) are described below; the workflow does the Mac, iPhone and iPad steps on GitHub (see "Workflow").

## What to edit

| To change | Edit |
|---|---|
| A headline, subline or the LaTeX Beamer labels | `captions/<lang>.json` (`en`, `de`, `fr`, `es`, `pt-BR`, `ja`, `it`) |
| The background or the text colors | `background.json` |
| Devices, sizes, frame order or what a frame shows | `layouts.json` |
| The drawing itself (device frames, spacing, fonts) | `Sources/*.swift` |
| The App Store Connect slot and locale of a device | `layouts.json` (`appStore`, `appStoreLocales`) |

Captions are JSON: each frame ID (`presenter`, `remote`, `pointer`, `draw`, `beamer`, `navigator`) has a `headline`, a `subline` and, for `beamer`, `labels`. Write `\n` for a line break in a headline. A caption is shared by all six devices of its language, so changing one renders six images anew and leaves the others as they were.

`background.json` holds the "dune lights" background of the website: `base` (the color under the dunes), `palette` (sRGB 0–1 for the background, three dune tones and the blue tips), `scale` and `centerY` (size and position, relative to the image height), `time` (the frozen moment of the website's animation), `grain`, `gain` (strength), `panorama` (one wide picture across the six frames of a device), `depthLimit` (how dense the dunes get in the later frames of a panorama: lower means fewer, larger dunes; the first frames stay as they are), and the colors `ink`, `secondaryInk` and `accent` (hex).

In `layouts.json`, each device lists the images of every frame. `{raw}` is the folder of raw captures, `{fixtures}` the repository's `Fixtures/`, `{lang}` the language. Suffixes: `file.pdf#3` renders page 3, `#3L` its left half (the slide of a Beamer notes page), `@crop:x,y,w,h` crops and `@clear:x,y,w,h` paints a rect white (normalized, y from top). `screenFill` is the color around a shot in a laptop screen (white for the Mac, as in 2.1).

**A new store language** needs `captions/<lang>.json`, `Fixtures/store-<lang>.tex` with its texts in `common/store-deck.tex`, a configuration in both test plans, its region and system labels in `StoreCaptureTests.swift` and its locale in `appStoreLocales`. The scripts and the workflow take the languages from the caption files.

## Render

From the repository root:

```sh
Tools/StoreScreenshots/render.sh --raw <folder with the raw captures>
```

The images land in `build/store-screenshots/<device>-<lang>/`, named `<device>-<lang>-<n>-<frame>.png` in App Store order. `--lang`, `--device` and `--frame` (each repeatable) render only part, e.g. `--lang de --frame pointer`. The script compiles the composer with `swiftc` (Xcode only, no other tools) into `build/StoreScreenshots/`.

## Raw captures

The composer needs these files in the raw folder (`<lang>` is the name of a caption file):

- iPhone 6.9 inch (also used for 6.3 inch): `iphone-<lang>-presenter`, `-remote`, `-draw`, `-navigator`
- iPhone Duo: `duo-out-<lang>-remote` (folded, portrait) and `duo-in-<lang>-presenter`, `-draw`, `-navigator` (unfolded, landscape)
- iPad 13 inch: `ipad-<lang>-presenter`, `-draw`, `-navigator`
- Mac: `mac-<lang>-presenter`, `-draw`, `-navigator`

They show only the store fixtures (`Fixtures/store-<lang>.pdf`) with the clock at 9:41. Debug and test builds fix the app's clock with the launch argument `-SlidePilotDemoClock 9:41`, or with the build flag `SLIDEPILOT_DEBUG_FLAGS=SLIDEPILOT_DEMO_CLOCK` for the Mac test host, which passes no arguments (STORE-02). On iOS the status bar is set with `xcrun simctl status_bar <device> override --time 9:41`.

## Capture the raws (STORE-03)

Tests capture the raws; nothing is committed. From the repository root:

```sh
# Mac: presenter, draw, navigator in every language (Mac snapshot target, no screen capture)
Tools/StoreScreenshots/capture-mac.sh
# iPhone 6.9 inch, iPad 13 inch, iPhone Duo: once per booted simulator
Tools/StoreScreenshots/capture-ios.sh <simulator UDID>
```

Both write into `build/store-raw` (`--raw <folder>` for another one), print each step and end with the status of all raws: which devices are complete, what is missing and what to run next. `Tools/StoreScreenshots/check-raws.sh [<raw folder>]` prints the same status on its own, and `render.sh` runs it first when no `--device`, `--lang` or `--frame` narrows the run.

- `capture-mac.sh` runs the `StoreCaptures` suite of `SlidePilotMacSnapshots` with `StoreCaptures.xctestplan` (one configuration per language). It hosts a document window on the store fixture, paints the active window buttons into the bitmap and exports `mac-<lang>-<frame>.png`.
- `capture-ios.sh` boots the simulator, opens the Files app once if its local storage is missing, copies the fixtures, sets the status bar to 9:41 and runs the UI tests of `SlidePilotStoreCaptures` (`StoreCapturesIOS.xctestplan`, one configuration per language). Each test opens `store-<lang>.pdf` from the document browser. The debug-only launch arguments `-SlidePilotDemoScene presenter|draw|navigator` and `-SlidePilotDemoLayout` then set slide 3, the 20-minute timer, the layout, the drawing or the navigator (`StoreDemoScene`). The device prefix comes from the screen size; the iPad is captured in landscape.
- The remote frame (iPhone and folded iPhone Duo) connects to a demo device: with `-SlidePilotDemoRemote <PDF>` the debug build lists "iPad Pro 13-inch (M5)", which presents the PDF inside the app over an in-memory connection (`RemoteDemoHost`). No network, no Keychain.
- The tests turn the iPad to landscape and the iPhone to portrait themselves. If a test fails, the script prints the reason (the tests leave it in `capture-error.txt` of the raw folder, because `xcodebuild -quiet` names only the failing test).
- iPhone Duo: run the script twice, folded in portrait (outer display, `duo-out`, only the remote) and unfolded in landscape (inner display, `duo-in`, the other frames); the tests capture the lit display. Folding and turning are the manual steps: neither `simctl` nor XCTest can set the hinge, and the simulator ignores the tests' rotation on the Duo, so fold or unfold and turn the Duo in Device Hub before each run. Turned the wrong way, the tests stop with what to do. When Device Hub has the Duo turned (e.g. upside down), its screenshots can come out turned although the app is upright; the tests find the app's buttons in the image and turn it back.
- App Store Connect has one iPhone Duo slot that takes both displays' sizes. The store set is landscape at the inner display's size (2853 × 2007), and the composer draws the Duo: unfolded with its fold for presenter, drawing, Beamer and navigator, folded as the remote next to the laptop for remote and pointer.

All demo code is compiled into debug builds only.

## Workflow

The manually started workflow [Store screenshots](../.github/workflows/store-screenshots.yml) has two modes:

- `capture`: captures the Mac, iPhone and iPad raws on runners, renders, and keeps `store-raw` and `store-screenshots` as artifacts for 90 days.
- `render`: renders again from the raws of the last successful run (or `raw_run_id`), for changes of captions, background or layouts only.

The runners have no iPhone Duo simulator, so the workflow renders 168 images (all devices but the Duo). All 210 come from a local run of both capture scripts and `render.sh`.

## Upload to App Store Connect (STORE-04)

The manually started workflow [Store upload](../.github/workflows/store-upload.yml) uploads the images of a Store screenshots run through the App Store Connect API. It never runs on its own.

1. Check the images of the run you want (artifact `store-screenshots`).
2. Create the new version in App Store Connect for iOS and for macOS, if it does not exist yet. The workflow only changes a version that is still editable (e.g. "Prepare for Submission").
3. Start **Store upload** with `dry_run` on (the default). Its log lists the versions it found and, per set, how many screenshots it would replace with how many.
4. Start it again with `dry_run` off. For each device and language it deletes the screenshots of the set, uploads the six new ones in App Store order and waits until App Store Connect has processed them.

Inputs: `run_id` picks the Store screenshots run (default the last successful one), `devices` narrows the upload (e.g. `mac ipad`). A failed run can simply be started again: it replaces each set anew.

What goes where comes from `layouts.json`: a device's `appStore` entry names the platform (`IOS`, `MAC_OS`) and the API's display type, `appStoreLocales` maps each caption language to its App Store Connect locale (e.g. `es` to `es-ES`). Every locale must exist in the version.

| Folder | Display type | Version |
|---|---|---|
| `iphone` | `APP_IPHONE_67` (6.9 inch) | iOS |
| `iphone63` | `APP_IPHONE_61` (6.3 inch) | iOS |
| `ipad` | `APP_IPAD_PRO_3GEN_129` (13 inch) | iOS |
| `mac` | `APP_DESKTOP` | macOS |

Before changing anything, the uploader checks every image (six per set, pixel size of the device, no alpha) and finds the app by the bundle ID in `Config/Shared.xcconfig`, the editable version per platform, the locales and the sets; anything missing stops the run. Devices without an `appStore` entry or without images stay untouched.

**iPhone Duo:** its 42 images are still uploaded by hand in the browser, from a local run (`build/store-screenshots/duo-<lang>/`). The API documents no display type for the Duo yet, and the runners render no Duo images. Planned in #388 (STORE-05).

**API key:** an App Store Connect team key with the App Manager role (Users and Access ▸ Integrations ▸ App Store Connect API). It lives only in three repository secrets, never in the repository:

| Secret | Value |
|---|---|
| `ASC_KEY_ID` | the key ID |
| `ASC_ISSUER_ID` | the issuer ID shown above the keys |
| `ASC_PRIVATE_KEY` | the whole content of the downloaded `AuthKey_<key ID>.p8` file |

`Tools/StoreScreenshots/upload.sh --check` checks the images of `build/store-screenshots` (or `--images <folder>`) without any network access.
