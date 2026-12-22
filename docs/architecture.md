# Architecture

SlidePilot is one SwiftUI app for macOS 26 and iOS/iPadOS 26 (iPad, iPhone and the iPhone Duo, ADR 0015). Decisions are recorded in [`docs/decisions/`](decisions/), features in the [feature catalog](features.md).

## Modules

```
SlidePilot (app)
 ├── SlidePilotRendering ──► SlidePilotCore
 ├── SlidePilotRemoteProtocol ──► SlidePilotCore
 └── SlidePilotCore
```

Dependencies only point downward. Logic that can be unit-tested belongs in a package; the app target stays thin.

| Module | Contents | Must not contain |
|---|---|---|
| **SlidePilotCore** | Value-type models and rules: layout, notes mode and position, pointer, drawing model (relative strokes), timer (wall clock), per-document settings, the companion file format and its store (`CompanionStore`), the `.slidepilot` format (ADR 0019), the SlidePilot 1 notes format and file names, frames, page labels and slide numbers, the outline model, the touch gesture rules of the current slide (`SlideGestures`), Pro rules and trial timers (ADR 0020), the toolbar placement rules of the presenter and the remote (`ToolbarRules`), which key and menu command acts in which window and state (`KeyRules`, `CommandRules`, `TextInput`), the deck fingerprint and the decision matrix that matches PDFs across devices for iCloud sync (`DeckFingerprint`, `DeckMatching`), the synced part of a companion entry in a canonical form (`SyncedDeck`), its change dates (`SyncChangeDates`), the iCloud record with its JSON (`SyncRecord`) and the merge of two devices (`SyncMerge`; ADR 0025, not used by the app yet, #400) | UI frameworks, PDFKit, file system watching |
| **SlidePilotRendering** | PDF loading, page geometry for split notes (incl. rotation), render cache, thumbnails, drawing rasterization and PDF export, frame analysis, reading the deck fingerprint: file hash and page texts (`DeckFingerprinter`), outline reading, link and movie annotations, RTF for notes (needs the AppKit/UIKit attributed-string extensions), watching and reloading the PDF (`PDFFileObserver`) | SwiftUI views, app state |
| **SlidePilotRemoteProtocol** | Codable messages, framing, versioning, pairing, key derivation and encryption, the connection state machine `RemoteConnection` (ADR 0017), the `RemoteSession` actor, the `TrustStore` protocol, and the pure host and controller state (`RemoteHostState`, `RemoteControllerState`, `RemoteGestureInterpreter`) | Network sockets, the Keychain |
| **App target** | Scenes, views, `@Observable` state, commands, settings UI, folder access requests, StoreKit 2, platform glue | Logic that could be tested in a package |

## Concurrency (Swift 6, complete checking)

- **UI state** is `@Observable` and `@MainActor`. One `PresentationSession` per open document holds page, layout, notes, drawing, pointer, curtain and timer; the presenter and the presentation observe the same session. Sessions are registered in the app-owned `PresentationRegistry` (Core), which the Mac presentation window and the iPad external display read.
- **Render cache** is an `actor` that returns `Sendable` `CGImage`s and never mutates a shared `PDFPage` (no crop box changes from background work). It counts its own bytes and renders inside `autoreleasepool`; budgets in ADR 0005.
- **File observation** is an `actor` (`PDFFileObserver`) fed by an `NSFilePresenter`. It emits validated new versions through an `AsyncStream` that the session consumes while the document view lives (ADR 0013).
- **Companion file**: one `CompanionStore` actor serves all windows, so writes never interleave. Each session's `@MainActor` `DocumentCompanion` loads its entry on open and saves about 0.5 s after a change, on close and when the app leaves the foreground (ADR 0012).
- **Remote**: each connection runs in a `RemoteSession` actor that owns its `RemoteConnection` and sends all writes through one queue, so encrypted frames never reorder; the protocol logic has no I/O (ADR 0017). The app wraps Network framework connections as transports and keeps keys in a Keychain `TrustStore`. `RemoteService` (`@MainActor`) owns listener, browser and host sessions and throttles updates to about 20 a second; each remote mode window has one `RemoteControl` running the controller session.
- **Remote drawing** ([ADR 0024](decisions/0024-remote-drawing.md)): a controller that announces `ControllerFeatures.vectorDrawings` and has a `DrawingSource` on the host (`controllerVerified(_:drawingSource:)`) gets the drawing as vectors and plain slide images; every other one gets images with the drawing. `HostDrawingState` checks the commands of one controller; `RemoteService` gives each connection its own source and carries out each `performDrawing` with `DocumentDrawings.perform(_:from:)`. After the whole list of actions it calls `RemoteHostState.update` with presentations read at that moment, which settles the ended strokes together with the pages that show them; the value an `Observations` stream yields is only a trigger. Strokes in progress of the host trigger updates on their own, outside the limit of 20 a second and only while a controller gets them (`needsLiveStrokes`), and a newer list replaces one still queued for a slow connection. `ControllerDrawingState` shows the controller's own strokes until then. Strokes in progress are limited to about 30 messages a second; the time is passed in, and `nextLiveStrokesSend` says when to call `sendDueLiveStrokes`. On iPad and iPhone the canvas is not rebuilt while a local stroke is drawn or not yet reported (`CanvasStrokeState`, Core); strokes in progress of controllers are drawn above it. On the remote, `RemoteControl` is the `DrawingControlling` of the presenter's toolbar items, commands and input layers and sends each call as a command. Its `state` does not report changes of the drawing, which come with every point of a stroke; the views that show the drawing read the separate properties `drawnPages`, `liveStrokes` and `isDrawing`.
- Values crossing isolation boundaries are `Sendable` value types. No `DispatchQueue`; tasks are cancelled with their owner.

## Scenes and windows

| | macOS | iOS (iPad, iPhone) |
|---|---|---|
| Documents | `DocumentGroup(viewing:)`: open panel, Open Recent, one window per PDF | `DocumentGroup(viewing:)`: document browser at launch |
| Presenter | The PDF's document window | The PDF's document scene |
| Presentation | `WindowGroup` per document; screen choice, full screen and screen changes in `MacPresentationWindows`, rules in `PresentationScreenPolicy` (Core). The order of events (start, window attached or closed, end, reopen on another screen, document closed) is the pure state machine `PresentationWindowLifecycle` (Core, table-tested); `MacPresentationWindows` only performs the effects it returns | UIKit scene delegate for the external display (cable or AirPlay); from iPadOS 27 a scene accessory on each app window (`AppWindowTracker`) |
| Menus and shortcuts | `Commands` | Same `Commands` (shown with a hardware keyboard) |
| Settings | `Settings` scene | Sheet |
| Remote mode | Own window | Full screen in the document browser's window |

Platform differences live in small `#if os(...)` files. Layouts adapt to size classes and available size, never to the device idiom, orientation or fixed screen sizes; the iPhone Duo's inner display gets the regular layout.

## UI

Native design first ([ADR 0010](decisions/0010-native-design-first.md)): system components, SF Symbols, system colors and fonts. Custom drawing only for the slide surface, the pointer overlay and the drawing layer.

- **Drawing** ([ADR 0016](decisions/0016-drawing-engine.md)): `DocumentDrawings` (Core) is the single source of truth per document, with one undo history per page. It holds a draw mode and a stroke in progress per `DrawingSource` (this device or a remote controller, [ADR 0024](decisions/0024-remote-drawing.md)); `DrawingControlling` (Core) is one device's view of it. Each page has two canvases, the slide and the white canvas, each with its own strokes (`PageDrawing.strokes` of the visible one, `hiddenStrokes` of the other). `DrawingTools` (app) holds the state of one window's drawing controls and works with any `DrawingControlling`, so the presenter and the remote share the toolbar items, menu commands and layers. Read-only surfaces add `.drawingOverlay(_:page:section:)` on the slide; the presentation passes the drawings to its `SlideSurface` instead, which draws the drawing of the page each shown image belongs to, above the videos and with the image's crossfade generation, so slide and drawing change and fade together (LAY-07); the pointer stacks above it, and the curtain or break countdown (`CurtainState`) covers them all. The editable layer is an `NSView` on the Mac and a `PKCanvasView` on iPad, which only shows the stroke in progress above the model's strokes. Both hand the system a `DrawingUndoManager` that answers from the page's history.
- **Slide navigator** (LAY-06, LAY-11, LAY-12): the rules live in Core: `NavigatorFieldState` (what the page and search field holds and what Return, Esc, the arrows and a page change do to it), `NavigatorScrollRule` (where the thumbnails scroll), `NavigatorStyle` and `NavigatorGrid`. In the app, `NavigatorSearch` (one per session) holds the field state, reads and searches the slide text off the main actor and asks for the keyboard. The views: `SlideNavigatorSplitView` (sidebar or sheet, `SlideNavigator.swift`), `SlideNavigator` (the pane with the field and the thumbnails or `NavigatorOutline`), `PageNumberField`, `NavigatorStylePicker`, `NavigatorThumbnails`, `ThumbnailRow` and `SlideThumbnail`, each in its own file.
- **Keys and menu commands** (#336): `KeyRules` (Core) says what a key does in a window (presenter, Mac presentation window, compact navigator sheet, remote) and state; `CommandRules` (Core) whether a menu command is on; both read one `TextInput` (none, an empty or filled navigator field, notes edited, a sheet). In the app, `presenterKeys` (`WindowKeys.swift`) takes the keyboard, maps `KeyPress` and, through `WindowKeyboardAnchor`, `NSEvent` to an `InputKey`, asks the rules and performs the answer; the navigator's field, the drawing canvas and the remote ask the same rules. The window publishes one focused value, `WindowCommands` (its session or remote and its `CommandRules`), which every app menu item reads. The time commands also read `FocusedTimeControls`, which the remote shares (TIME-09); the file transfer commands keep their own focused values for now.
- **Presentations on iPad and iPhone** (#395): SwiftUI loses a sheet, alert, popover or file dialog that is requested while a presentation of another kind is still animating in, and a lost sheet blocks every later sheet of the window. So every SwiftUI presentation goes through `queuedPresentation` (`QueuedPresentation+iOS.swift`), which asks the window's `PresentationQueue` (Core, one per window in `PresentationQueues`): SwiftUI gets the request right away while nothing is on its way in, and once the earlier presentation is fully shown otherwise. From there SwiftUI decides as before (it replaces a presentation of the same view controller). On the Mac the modifier only applies the presentation, because AppKit queues a window's sheets. The app's UIKit presentations (share sheet, launch screen actions, the remote's fallback alert) are not queued; the queue waits for them like for any other presentation.
- **Zoom**: `SlideZoom` (Core) maps between slide and view coordinates, `AudienceZoom` (Core, one per session) holds the observable state. `SlideSurface` enlarges the cached image at once and renders the visible part sharply with `RenderCache.part` (never cached) once the zoom pauses. Links, videos, pointer and drawing map through `SlideZoom`, so they keep slide coordinates. The input acts on an `AudienceZoomTarget`: the session, or a remote controller that syncs with the host through `RemoteZoomSync` (Core).

## Persistence

| Data | Storage |
|---|---|
| Notes, drawings, per-document settings | One versioned **companion file** per PDF in the app container, matched by bookmark (ADR 0012). Settings-only entries expire after 12 months |
| SlidePilot 1 notes `<pdf>-notes.rtf` | Picked up on open (Mac, after a folder grant) or with Import Notes…; RTF export in the same format |
| Global preferences | `UserDefaults` through `AppSettings` (Core, `@MainActor @Observable`) with an injectable `SettingsStore`, one instance passed through the environment |
| Access to PDFs and neighboring files | Security-scoped bookmarks; folder access only when needed (videos, `run:` links, notes files) and stored as a bookmark. Videos stored inside the PDF go to the temporary folder while the document is open |
| Trusted remote devices | Keychain |

## Product configuration

- Bundle ID, team and version come from `Config/*.xcconfig`; no code assumes a bundle ID.
- Product differences (e.g. the donation hint of the free Mac download, ADR 0011) are compile-time flags set in the xcconfig, not `#if os(...)`.
- **SlidePilot Pro** (ADR 0020): the rules (`ProStatus`, `LimitedFeature`, `TrialSession`, `TrialCoordinator`, `RemoteTrialBook`) are in Core and tested without StoreKit. StoreKit 2 lives only in `ProStore` (app), one `@MainActor @Observable` instance in the environment; in the free download (`SLIDEPILOT_FREE_DOWNLOAD`) the same file compiles a stub whose status is always unlimited. The product ID is the build setting `SLIDEPILOT_PRO_PRODUCT_ID`; `Config/SlidePilot.storekit` allows local purchases. Remote trials belong to the other device, across reconnects, so they use one `RemoteTrialBook` per remote mode window and one for all controllers of a host.

## Testing

- Swift Testing in every package and for app logic. Packages run with `swift test` and in the app's test plan.
- Fixtures are in `Fixtures/` (see its README). The compiled PDFs are committed because CI has no LaTeX; package tests read them from the source tree through `#filePath`.
- Tests run in parallel on a small thread pool (three threads on the CI runner). A test that blocks its thread until a framework finishes work (PencilKit or Metal rendering, a semaphore) can starve that work and hang the whole run; mark such tests `.serialized` (see `PencilKitBridgeTests`).
- On pull requests CI runs the package tests on the Mac (`scripts/swift-test-packages.py`, with a time limit per package that names unfinished tests) and builds the macOS and iOS apps; the weekly workflow "iOS tests" runs the tests in an iPad simulator (ADR 0008). iPad and iPhone share one simulator binary.
- UI behavior is checked by Claude in the iPad and iPhone simulators and, on the Mac, through the SlidePilot Test Host (ADR 0018). PRs list under "How to verify" only what that cannot reach.
