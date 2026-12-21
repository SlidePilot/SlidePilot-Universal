# 0024 – Drawing from the remote

- Status: Accepted
- Date: 2026-12-20
- Refines: [0016](0016-drawing-engine.md), [0017](0017-remote-wire-format-and-pairing.md)

## Context
The remote (REM-07) shows slide images with the committed drawing baked in and cannot draw. Every stroke re-renders and resends two JPEGs, and a stroke in progress on the host reaches the remote only when it ends. Drawing lives in one model per document, `DocumentDrawings` (ADR 0016), with one stroke in progress, a draw mode that also locks the host's layout (DRAW-05, LAY-08) and one undo history per page that ends with draw mode (DRAW-08). Time and zoom control were added to the remote without a version bump: the host sends its time or zoom, the controller offers the controls only afterwards, and one small protocol (`TimeControlling`) drives the same views on host and remote.

## Decision
**Source of truth.** The host's `DocumentDrawings` stays the only drawing model. The controller owns no drawing state: it sends commands and renders what the host reports.

**Draw mode per device.** The controller's draw mode is its own UI state and never changes the host's layout. Host and controllers can draw at the same time, each with its own current color, so the color travels with each stroke. The controller's color starts black for each selected presentation.

**Draw session.** A draw session lasts while at least one device (the host or any controller) is in draw mode. Undo histories live that long, and "Save drawings" off (DRAW-06) deletes the drawings when the first device starts and when the last one stops. A controller that disconnects, goes back to the list or selects another presentation counts as stopped, and its stroke in progress is cancelled.

**Shared undo.** One undo history per page on the host, shared by all devices: undo from any device takes back the latest change of that page, whoever made it.

**Model changes in `DocumentDrawings`** (`SlidePilotCore`):
- `DrawingSource`: `.local` or `.remote(id)`, one id per controller connection, chosen by the app.
- `liveStrokes: [DrawingSource: LiveStroke]` replaces `liveStroke`; `LiveStroke` gets its color from the source (the host's `color`, or the controller's). `beginLiveStroke`, `extendLiveStroke`, `cancelLiveStroke` and `commitLiveStroke` take a source; the local calls keep their current signatures.
- `drawingSources: Set<DrawingSource>`, with `startDrawing(source:)` and `stopDrawing(source:)`. `isDrawing` stays the host's own draw mode (layout, commands); `isInDrawSession` is true while any source draws. The deletions and history resets of `startDrawing`/`stopDrawing` move to the first start and the last stop.
- `replaceStrokes(_:onPage:)` (PencilKit) ends only the local stroke in progress. `pageCountChanged(to:)` and `deleteAll()` act on every source.

**Command protocol.** `DrawingControlling` (`@MainActor`, `SlidePilotCore`) is what the drawing toolbar items, the drawing commands and the input layers (Mac layer, PencilKit layer) talk to: draw mode, color and previous color, the drawing and strokes in progress of a page, begin / extend / end / cancel stroke, clear, canvas, undo and redo with their `DrawingChange`. `DocumentDrawings` implements it for the host (source `.local`); `RemoteControl` implements it on the remote. `ToolbarRules` gives the `.remote` surface Draw and the drawing tools with the presenter's placement rules, shown only while the host sends drawings (like `hasTime`).

**Controller → host** (`ControllerMessage`, new cases; points as `RemotePoints`):
- `setDrawing(Bool)`: this controller started or stopped drawing.
- `beginStroke(RemoteStrokeStart)` with `id: UInt32` (chosen by the controller, increasing per connection), `page: Int`, `color: [Double]` (sRGB red, green, blue and an optional alpha, 0…1; alpha is 1 when missing) and the first `points`.
- `extendStroke(id: UInt32, points: RemotePoints)`, `endStroke(id: UInt32, points: RemotePoints)` (the last points), `cancelStroke(id: UInt32)`.
- `clearDrawing(page: Int)`, `setCanvas(RemoteCanvas, page: Int)`, `undoDrawing(page: Int)`, `redoDrawing(page: Int)`.
- `selectPresentation` gets the optional field `features: ControllerFeatures?` with `vectorDrawings: Bool?`. Older hosts ignore it.

Every command names its page, so a stroke still ends on its page after a slide change. The host ignores drawing commands of a controller that has not started drawing; their strokes count as settled. `RemoteCanvas` (`transparent`, `white`) is decoded with `UnknownWireValue`; `RemoteDrawingChange` (`stroke`, `clear`, `background`) reads an unknown value as `stroke`, so the undo buttons still work.

**Host → capable controllers** (`HostMessage`, new cases):
- `drawing(PresentationID, RemoteDrawingUpdate)`. `RemoteDrawingUpdate` has three fields: `revision: Int` (increasing per controller); `pages: [RemotePageDrawing]` for the pages the controller shows (current and next slide), each with `page`, `background: RemoteCanvas`, `strokes: [RemoteStroke]` (the visible canvas only) and `undo` and `redo: RemoteDrawingChange?` (for the buttons and "Undo Drawing"); and `settledStrokeID: UInt32?`, the highest stroke id of this controller the host has committed or dropped. A page is sent in full whenever its drawing or undo state changes, and when the shown pages change. An update may carry no pages when it only settles strokes, for example a stroke the host dropped. Older revisions are dropped.
- `liveStrokes(PresentationID, [RemoteLiveStroke])`: the strokes in progress of the other sources on those pages, each with `page`, `color` and `points`, sent in full at most about 30 times a second while one changes; the last state always arrives. They are kept out of `drawing` so the committed strokes are not resent for every point.
- `RemoteStroke`: `color: [Double]` (as in `beginStroke`), `points: RemotePoints`. `RemoteLiveStroke` encodes `color` and `points` the same way. `RemotePoints` are interleaved `x0, y0, x1, y1, …` as integers in 1/100 000 of the page, the precision of the companion format (`CompanionDrawings`).
- Receiving `drawing` is the host's announcement: the controller shows Draw only afterwards and sends drawing commands only then.

Slide images for capable controllers carry no drawing (`SlideImageRequest` without drawings), so a stroke no longer re-renders images. The controller renders the drawing with the host's `DrawingCanvas`, which takes several strokes in progress. Size: a heavily annotated page (150 strokes of 150 points) is about 22 500 points, about 270 KB of JSON; a typical page (20 strokes of 80 points) about 20 KB. Today the same change resends two slide JPEGs of 200 to 400 KB each. Deltas can be added later behind a new `ControllerFeatures` field.

**Live strokes and local echo.** The host shows every source's stroke in progress in the presenter and for the audience. The controller draws its own stroke at once and keeps it until `settledStrokeID` covers it, then shows the host's committed stroke instead. Pending own strokes are drawn above the host's strokes, in order.

**RemoteHostState and RemoteControllerState** (`SlidePilotRemoteProtocol`) hold this logic without I/O: the host state turns drawing commands into a new action `.performDrawing(RemoteDrawingCommand, from: Controller, on: PresentationID)`, stops the controller's source when it leaves or changes its selection, and decides per controller whether to send vectors or images with the baked-in drawing. The controller state keeps the host's pages, the others' strokes in progress, its own pending strokes and the stroke ids.

**PencilKit.** The canvas is never rebuilt while a local stroke is in progress (`isUsingTool`); changes from other devices are applied when it ends. This needs a manual check on a real iPad with Apple Pencil.

**Line width.** The rule of #397 (slide width / 400, at least 1 pt) is relative to the slide, so the vector drawing on the remote has the same weight as on the host.

**Compatibility, no version bump** (ADR 0017): an old host never sends `drawing`, so a new controller shows no Draw button and works as today. A new host gets no `features` from an old controller, keeps sending images with the baked-in drawing and receives no drawing commands. Unknown messages and fields are skipped.

**Pro.** No new gate: drawing from the remote follows the remote's trial (PRO-04). The remote pointer (PTR rows) is unchanged; on the remote it is off while drawing, like on the host.

## Consequences
- Drawing from the remote is live in both directions, and the remote shows the host's drawing sharp at any zoom.
- Draw mode on the host no longer equals "a draw session runs": code that reads `isDrawing` for the layout keeps it, code that cares about histories or deletions reads `isInDrawSession`. DRAW-01, DRAW-06, DRAW-08 and REM-04/05/07 change their rows when this is built (REM-08).
- Imports while only a controller draws are not blocked (DRAW-05 locks the host's own draw mode); an imported page replaces the drawing and its history, and controllers get the new state.
- A heavily annotated page costs a few hundred KB per change; deltas are left for later.
- PencilKit's behavior with strokes from other devices needs a real-device check that the simulator cannot give.

## Alternatives considered
- **Streaming rendered images of the stroke in progress:** many JPEGs per second, visible lag, and no vector drawing on the controller to draw into. Rejected.
- **A drawing model on the controller that is merged with the host's:** two sources of truth, conflict resolution and a shared undo that is hard to define. Rejected; the controller only echoes its own pending strokes.
- **A new protocol version:** would cut off older peers in both directions for no gain; the additions are skippable (ADR 0017). Rejected.

## Amendment (2026-12-21, #399): strokes in progress of several sources
- Undo and redo leave every stroke in progress alone and act on the latest committed change of the page.
- Clear Drawing removes the committed visible strokes. A stroke in progress goes on and is added when it ends.
- Switching the canvas of a page cancels the strokes in progress of every source on that page, so a stroke never lands on a canvas it was not drawn on. This also holds when undo, redo or an import switches the canvas.
- Stopping a source cancels only its own stroke in progress. `pageCountChanged(to:)` cancels the strokes in progress on removed pages and `deleteAll()` all of them, whatever their source; `replaceStrokes(_:onPage:)` ends only the local one.
- A source that begins a stroke while it still has one in progress drops the old one.

## Amendment (2026-12-21, #401): details of the protocol
- `RemoteDrawingUpdate` has a fourth, optional field `section` (`x`, `y`, `width`, `height` in 1/100 000 of the page): the part of the page the slide images show. Drawings are relative to the page, and with split notes the slides show only the audience half, which the controller could not know. Missing means the full page.
- Points outside the page are kept, not clamped, like in the host's own drawing: a stroke that leaves the slide and comes back must not run along its edge. More than 20 pages outside, or an odd count, is malformed; the message is dropped, and a malformed end cancels its stroke.
- A stroke is settled in the same update that shows its effect. A stroke in progress that the host drops (for example by switching the canvas) is settled right away, so the controller stops drawing it.
- When the shown pages change, both are sent; otherwise only the page that changed.
- The host sends vectors only for a controller for which the app named a `DrawingSource`, so the protocol could be built before the host side (#403).
- Measured: 274 KB for the heavily annotated page above and 20 KB for the typical one.
