import SlidePilotCore
import SlidePilotRendering
import SwiftUI

extension View {
    /// The drawing of `page`, read-only, over a slide surface (DRAW-01): presentation, current
    /// slide outside draw mode, next-slide preview, thumbnails and the remote's slides (REM-08).
    /// Apply it to the slide itself, so it has the slide's frame; `section` is the part of the
    /// page that the slide shows. Later layers (e.g. the pointer)
    /// stack as further overlays on top. `isOutlined` keeps the slide's hairline visible over
    /// a white canvas; the presentation has none.
    func drawingOverlay(
        _ drawings: any DrawingControlling, page: Int, section: RelativeRect, zoom: SlideZoom = SlideZoom(),
        isOutlined: Bool = true
    ) -> some View {
        overlay {
            ReadOnlyDrawingLayer(drawings: drawings, page: page, section: section, zoom: zoom)
                .slideOutline(isOutlined && drawings.drawing(onPage: page).background == .white)
        }
    }
}

/// Shows the stored drawing and the strokes in progress of every device (ADR 0024), so the
/// audience sees a line while it is drawn. Never takes clicks or touches, so links below keep
/// working. The presentation's `SlideSurface` draws it on each slide image, so it fades with its
/// slide (LAY-07).
struct ReadOnlyDrawingLayer: View {
    let drawings: any DrawingControlling
    let page: Int
    let section: RelativeRect
    let zoom: SlideZoom

    var body: some View {
        let drawing = drawings.drawing(onPage: page)
        let live = drawings.liveStrokes(onPage: page)
        if !drawing.isEmpty || !live.isEmpty {
            DrawingCanvas(drawing: drawing, liveStrokes: live, section: section, zoom: zoom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Renders a page's drawing with Core Graphics, like every read-only view and the export
/// (ADR 0016). Part of the drawing layer, one of the custom-drawn surfaces of ADR 0010.
struct DrawingCanvas: View {
    let drawing: PageDrawing
    /// The strokes in progress, bottom to top.
    var liveStrokes: [DrawingStroke] = []
    var section: RelativeRect = .fullPage
    /// The visible part of `section`; its lines get thicker like the rest of the slide (PRE-03).
    var zoom = SlideZoom()

    var body: some View {
        StrokeCanvas(drawing: drawing, section: section, zoom: zoom)
            .equatable()
            // Above it, as the strokes in progress are above all finished ones.
            .overlay {
                if !liveStrokes.isEmpty {
                    StrokeCanvas(drawing: PageDrawing(strokes: liveStrokes), section: section, zoom: zoom)
                        // Finished strokes are in the layer below at once: nothing may fade.
                        .transition(.identity)
                }
            }
            // Strokes outside the visible part of a zoomed slide.
            .clipped()
    }
}

/// One layer of a drawing. The finished strokes have one of their own, so a new point of a stroke
/// in progress does not draw all of them again.
private struct StrokeCanvas: View, Equatable {
    let drawing: PageDrawing
    let section: RelativeRect
    let zoom: SlideZoom

    var body: some View {
        Canvas { context, size in
            let mapping = CanvasMapping(section: zoom.visiblePart(of: section), canvasWidth: size.width, canvasHeight: size.height)
            context.withCGContext { cgContext in
                // The canvas has the frame of the unzoomed section, so its width is the slide
                // width of DRAW-02 on every surface.
                DrawingRenderer.draw(drawing, in: cgContext, mapping: mapping, slideWidth: size.width, scale: zoom.scale)
            }
        }
    }
}

/// The editable drawing of the current slide in draw mode, in the presenter and on the remote
/// (DRAW-01, REM-08): the Mac layer for mouse and trackpad, PencilKit on iPad and iPhone
/// (ADR 0016).
struct EditableDrawingLayer: View {
    let model: DrawingTools
    let page: Int
    /// The part of the page that the slide shows.
    let section: RelativeRect
    /// The part of the slide that is shown and drawn on (PRE-03).
    var zoom = SlideZoom()
    /// Esc while the canvas has the keyboard leaves draw mode (DRAW-01). The canvas gets
    /// the key before SwiftUI's key handlers do.
    var onEscape: () -> Void = {}

    var body: some View {
        Group {
            #if os(macOS)
            MacDrawingLayer(model: model, page: page, section: section, zoom: zoom, onEscape: onEscape)
            #else
            PencilDrawingLayer(model: model, page: page, section: section, zoom: zoom, onEscape: onEscape)
            #endif
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Drawing Canvas"))
        .accessibilityHint(Text("Draw on the current slide"))
        .accessibilityAddTraits(.allowsDirectInteraction)
    }
}

#if os(macOS)
/// Mouse and trackpad drawing on the Mac (ADR 0016). Each drag is one stroke; the stroke is
/// shown live on the presentation while it is drawn.
private struct MacDrawingLayer: View {
    let model: DrawingTools
    let page: Int
    let section: RelativeRect
    let zoom: SlideZoom
    let onEscape: () -> Void

    var body: some View {
        let drawings = model.drawings
        let live = drawings.liveStrokes(onPage: page)
        DrawingCanvas(drawing: drawings.drawing(onPage: page), liveStrokes: live, section: section, zoom: zoom)
            .overlay {
                MacDrawingInput(model: model, page: page, section: zoom.visiblePart(of: section), onEscape: onEscape)
            }
    }
}

/// Takes the mouse and, as first responder in draw mode, gives the Edit menu the drawing's
/// undo manager (DRAW-08). AppKit only for that: a SwiftUI view cannot provide one.
private struct MacDrawingInput: NSViewRepresentable {
    let model: DrawingTools
    let page: Int
    let section: RelativeRect
    let onEscape: () -> Void

    func makeNSView(context: Context) -> DrawingInputView {
        DrawingInputView(model: model)
    }

    func updateNSView(_ view: DrawingInputView, context: Context) {
        view.page = page
        view.drawingUndoManager.page = page
        view.section = section
        view.onEscape = onEscape
    }
}

private final class DrawingInputView: NSView, PassesSlideKeysToWindow {
    let model: DrawingTools
    /// Undo and redo for the slide this view shows (DRAW-08).
    let drawingUndoManager: DrawingUndoManager
    var page = 0
    var section = RelativeRect.fullPage
    var onEscape: () -> Void = {}

    init(model: DrawingTools) {
        self.model = model
        drawingUndoManager = DrawingUndoManager(tools: model)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { drawingUndoManager }

    // A click into an inactive window draws right away, like the old canvas.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    // Edit ▸ Undo and Redo reach the first responder; the window itself would use the
    // document's undo manager.
    @objc func undo(_ sender: Any?) {
        drawingUndoManager.undo()
    }

    @objc func redo(_ sender: Any?) {
        drawingUndoManager.redo()
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }

    override func keyDown(with event: NSEvent) {
        // Esc only; `WindowKeyboardAnchor` takes the slide keys, "." and Esc before they get
        // here, so this is a fallback.
        if event.keyCode == 53 {
            onEscape()
        } else {
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let point = relativePoint(of: event) else { return }
        model.drawings.beginLiveStroke(onPage: page, at: [point])
    }

    override func mouseDragged(with event: NSEvent) {
        guard let point = relativePoint(of: event) else { return }
        model.drawings.extendLiveStroke(with: [point])
    }

    override func mouseUp(with event: NSEvent) {
        model.drawings.commitLiveStroke()
    }

    private func relativePoint(of event: NSEvent) -> RelativePoint? {
        let mapping = CanvasMapping(section: section, canvasWidth: bounds.width, canvasHeight: bounds.height)
        guard mapping.isValid else { return nil }
        let location = convert(event.locationInWindow, from: nil)
        return mapping.relative(x: location.x, y: location.y)
    }
}

extension DrawingInputView: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let undoManager = drawingUndoManager
        switch menuItem.action {
        case #selector(undo(_:)):
            menuItem.title = undoManager.undoMenuItemTitle
            return undoManager.canUndo
        case #selector(redo(_:)):
            menuItem.title = undoManager.redoMenuItemTitle
            return undoManager.canRedo
        default:
            return true
        }
    }
}
#endif
