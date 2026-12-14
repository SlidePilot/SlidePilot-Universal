# App Store screenshots

The App Store screenshots (STORE-01) are rendered by one command from files in [`Tools/StoreScreenshots/`](../Tools/StoreScreenshots/): 6 frames × 6 device sizes × 3 languages = 108 PNGs without alpha. Neither the raw captures nor the rendered images are committed.

## What to edit

| To change | Edit |
|---|---|
| A headline, subline or the LaTeX Beamer labels | `captions/<lang>.json` (`en`, `de`, `fr`) |
| The background or the text colors | `background.json` |
| Devices, sizes, frame order or what a frame shows | `layouts.json` |
| The drawing itself (device frames, spacing, fonts) | `Sources/*.swift` |

Captions are JSON: each frame ID (`presenter`, `remote`, `pointer`, `draw`, `beamer`, `navigator`) has a `headline`, a `subline` and, for `beamer`, `labels`. Write `\n` for a line break in a headline. A caption is shared by all six devices of its language, so changing one renders six images anew and leaves the others as they were.

`background.json` holds the "dune lights" background of the website: `base` (the color under the dunes), `palette` (sRGB 0–1 for the background, three dune tones and the blue tips), `scale` and `centerY` (size and position, relative to the image height), `time` (the frozen moment of the website's animation), `grain`, `gain` (strength), `panorama` (one wide picture across the six frames of a device), and the colors `ink`, `secondaryInk` and `accent` (hex).

In `layouts.json`, each device lists the images of every frame. `{raw}` is the folder of raw captures, `{fixtures}` the repository's `Fixtures/`, `{lang}` the language. Suffixes: `file.pdf#3` renders page 3, `#3L` its left half (the slide of a Beamer notes page), `@crop:x,y,w,h` crops and `@clear:x,y,w,h` paints a rect white (normalized, y from top). `screenFill` is the color around a shot in a laptop screen (white for the Mac, as in 2.1).

## Render

From the repository root:

```sh
Tools/StoreScreenshots/render.sh --raw <folder with the raw captures>
```

The images land in `build/store-screenshots/<device>-<lang>/`, named `<device>-<lang>-<n>-<frame>.png` in App Store order. `--lang`, `--device` and `--frame` (each repeatable) render only part, e.g. `--lang de --frame pointer`. The script compiles the composer with `swiftc` (Xcode only, no other tools) into `build/StoreScreenshots/`.

## Raw captures

The composer needs these files in the raw folder (`<lang>` is `en`, `de`, `fr`):

- iPhone 6.9 inch (also used for 6.3 inch, the remote and the Beamer frame of the Duo): `iphone-<lang>-presenter`, `-remote`, `-draw`, `-navigator`
- iPhone Duo: `duo-out-<lang>-…` and `duo-in-<lang>-…` with `presenter`, `draw`, `navigator`
- iPad 13 inch: `ipad-<lang>-presenter`, `-draw`, `-navigator`
- Mac: `mac-<lang>-presenter`, `-draw`, `-navigator`

They show only the store fixtures (`Fixtures/store-<lang>.pdf`) with the clock at 9:41. Debug and test builds fix the app's clock with the launch argument `-SlidePilotDemoClock 9:41`, or with the build flag `SLIDEPILOT_DEBUG_FLAGS=SLIDEPILOT_DEMO_CLOCK` for the Mac test host, which passes no arguments (STORE-02). On iOS the status bar is set with `xcrun simctl status_bar <device> override --time 9:41`.

Capturing them with tests in a manually started workflow, which keeps the raw captures and the images as workflow artifacts, is planned in #375; the upload to App Store Connect in #376.
