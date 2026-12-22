# 0016 – Drawing: shared relative model, PencilKit input on iPad, own toolbar

- Status: Accepted
- Date: 2026-11-16

## Context
The old app draws with a custom `NSView` (DRAW-01/02): one drawing per page, points relative to the page, a fixed 2 pt line, half-page sections when split notes are shown, and read-only copies on the presentation window, the next-slide preview and the thumbnails. ADR 0010 asks to evaluate PencilKit and its tool picker on the iPad.

The Phase 1 prototype (#11, [findings](../prototypes/drawing.md)) compared a custom SwiftUI layer with `PKCanvasView` on real iPads with Apple Pencil, and the custom layer on the Mac:
- The relative model converts to and from `PKDrawing` exactly and cheaply, for every page section.
- With the Pencil, the custom layer draws visibly angular curves and lags slightly; PencilKit does not.
- PencilKit reports a stroke only when it ends. A passive touch tracker mirrors strokes live from the first contact, also slow finger strokes.
- PencilKit adapts ink to dark mode and stores larger points than the tool width (see the 2026-12-03 amendment on the line width); both need handling.
- `PKToolPicker` can be restricted to one monoline pen, but it brings its own colors and undo stack, floats over the slide and has no commands for clearing the page, the canvas background or leaving draw mode.

## Decision
**Model and rendering (both platforms)**
- One drawing model in `SlidePilotCore` is the single source of truth: per page, strokes of points relative to the displayed page (0…1), a stroke color and the canvas background (transparent or white). Half-page sections are a mapping between a canvas and the page, not separate drawings.
- Read-only views (presentation, next-slide preview, thumbnails) and the PDF export (DRAW-10) render the model with Core Graphics. They never use PencilKit.

**Input**
- **iPad (and iPhone, ADR 0015):** `PKCanvasView` is the input layer on top of the model, with monoline ink as wide as the rendered stroke, the canvas forced to light colors, strokes sampled along PencilKit's rendered curve, and strokes rebuilt from the model with PencilKit's own point size. A passive touch tracker feeds the stroke in progress to the read-only views from the first contact; a second finger cancels it.
- **Mac:** a custom drawing layer for mouse and trackpad (allowed by ADR 0010).
- No custom drawing layer on the iPad.

**Controls**
- **No `PKToolPicker` for now.** Drawing is controlled by our own toolbar and `Commands`, the same on Mac and iPad: the six preset colors of the old app, clear, transparent or white canvas, done (DRAW-03, DRAW-04). Only standard components are used (ADR 0010).
- **Changing the color must be quick:** the toolbar shows the current color, and the six presets are reachable in one step from the toolbar, without opening a settings sheet or a nested menu.
- **Apple Pencil double-tap and squeeze** (new, beyond parity) follow the user's system setting: "switch to last used" switches to the previously used color, "show color palette" opens the color choice, "off" does nothing (DRAW-11).
- Whether the iPad shows the tool picker (and more pens) is revisited in 2.1, as a new decision.

**Undo**
- One undo history per page, through the model and the system `UndoManager` (DRAW-08). Undo only changes the visible slide. Clearing and changing the canvas background are part of the history.

## Consequences
- Pencil-quality ink, palm rejection and a Pencil-only policy come from PencilKit on the iPad; the Mac keeps its own layer, so the input code differs per platform while model, rendering and export are shared.
- Without the tool picker there are no extra pens, no stroke eraser, no ruler and no Pencil Pro squeeze palette; the scope stays at parity (DRAW-03). Adding the picker later needs undo routed through the model and a decision on how its colors map to the presets.
- PencilKit's own undo stack is not used; the canvas is rebuilt from the model after undo and redo.
- Strokes are stored compactly in the companion file (#25), not as JSON `Double`s.
- Parity items DRAW-01 and DRAW-03 note the decision; their status stays `planned` until implemented in Phase 3.

## Amendment (2026-12-03, #297)
- The model has two canvases per page, the slide and the white canvas, each with its own strokes; switching between them deletes nothing, and clearing removes only the visible strokes (DRAW-04). The input layers and renderers keep drawing the visible strokes only.
- The PDF export keeps everything that was drawn: the slide's strokes go onto its page, and a white canvas with strokes becomes an extra page right after it (a copy of the slide under a white square annotation with the canvas strokes), whichever canvas was visible (DRAW-10). Exporting only the visible canvas, or only the slide's strokes, was rejected because it loses strokes.
- Slides can change in draw mode whether or not drawings are saved (NAV-04); without "Save drawings" every drawing is deleted when draw mode ends (DRAW-06).

## Amendment (2026-12-03, #315): PencilKit line width
- A monoline tool of width `w` renders a stroke `2w` wide and gives its points the size `w + 2`. Measured with `PKDrawing.image` on macOS and iOS and on the live canvas for widths 0.5 to 8; PencilKit does not clamp to `validWidthRange` (0.5…4).
- The iPad canvas therefore uses the tool width `lineWidth / 2` (`PencilKitBridge.inkingTool`), so the stroke in progress is exactly as wide as the stroke the model renders after it ends (2 pt × zoom). Width 2 had drawn it twice as wide.
- Strokes rebuilt from the model use the matching point size (3 pt at the normal width). They are invisible, so the point size only keeps rebuilt and drawn strokes consistent. Stored drawings do not change.

## Amendment (2026-12-20, #397): line width relative to the slide
- A stroke is `PageDrawing.lineWidth(slideWidth:)` wide: the slide width on that surface divided by 400, at least 1 pt, times the zoom scale. The fixed 2 pt line was 0.58 % of the slide on an iPhone but 0.10 % on a 1920 pt audience slide; the same drawing now has the same weight relative to the slide everywhere, about the stem weight of Beamer body text. The divisor was chosen from renderings on iPhone, iPad, the Mac presenter and the audience view.
- The slide width is the width of the unzoomed slide as shown, the audience half with split notes. `DrawingCanvas` takes it from its own size, so presenter slots, draw mode, thumbnails, navigator, presentation window and external display all follow it. Remote slide images use the image width, the PDF export the width of the page section (DRAW-10).
- The iPad input layer gives PencilKit the same width. The point padding of the 2026-12-03 amendment (`w + 2`) is measured once at whatever width the first stroke has and reused for every width.
- Stored drawings do not change: points stay relative and no width is stored.

## Amendment (2026-12-22, #300): highlighter
- A stroke has a **tool**, pen or highlighter, which sets its width and opacity; the model stores no width. The highlighter is a 30th of the slide width (about one line of Beamer body text, the pen is a 400th) at 40 % opacity, in one fixed yellow. `PageDrawing.lineWidth(of:slideWidth:)` and `StrokeTool.opacity` hold the values for every surface.
- **Choosing:** the highlighter is the seventh entry of the color list, below the six pen colors and a separator; choosing a pen color switches back to the pen (`DrawingInk`). There is no toolbar item for it: the color control shows the ring swatch for a pen and a wide translucent bar for the highlighter. The Apple Pencil's "switch to last used" therefore also switches between pen and highlighter (DRAW-11). Rejected: a highlighter toggle in the toolbar (one more item in a bar that is full in draw mode on iPad) and several highlighter colors.
- **Order:** every stroke lies where it was drawn, on every surface and in the PDF export; a highlighter stroke over a pen stroke tints it (product-owner decision, 2026-12-22). Rejected: always drawing highlighter strokes below pen strokes. On iPad and iPhone PencilKit draws the stroke in progress on top, so a highlighter stroke drawn over pen strokes visibly jumped below them when it ended.
- **Blending:** normal alpha blending with one opacity per stroke. A stroke that crosses itself does not get darker there; two strokes on top of each other do. Multiply blending looks better on light slides but shows nothing on dark ones and cannot be written as a PDF annotation.
- **iPad and iPhone input:** the same monoline ink as the pen, wider and in the translucent color, not PencilKit's marker ink. Measured with `PKDrawing.image` for 16, 34 and 64 pt: PencilKit renders exactly the width asked for and one even opacity, also where the stroke crosses itself, so the stroke in progress matches what `DrawingRenderer` draws afterwards. The marker ink has a slanted tip and builds up opacity, which Core Graphics cannot reproduce.
- **PDF export:** one ink annotation per highlighter stroke, in the translucent color and the highlighter width, in drawing order (DRAW-10). PDFKit writes the color's alpha as the annotation's opacity.
- **Stored form:** in the normal stroke lists with a fully transparent color and an optional `tool` field, format version unchanged; see ADR 0012, amendment 2026-12-22.
- **Known limitations in versions before the highlighter**, which do not show these strokes but keep them: Clear Drawing there also removes the invisible highlighter strokes of the visible canvas, undo can take back one without a visible change, and their PDF export writes them as invisible annotations.
