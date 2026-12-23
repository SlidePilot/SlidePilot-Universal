#if os(iOS)
import PencilKit
import SlidePilotCore
import SlidePilotRendering
import SwiftUI
import UIKit

/// Apple Pencil and finger drawing on iPad and iPhone: `PKCanvasView` as the input layer on top
/// of the model (ADR 0016). The model stays the source of truth; the canvas is rebuilt from it after
/// every stroke, undo, clear, background change or new size, but never while a stroke is drawn
/// (`CanvasStrokeState`), so changes of other devices do not interrupt it (ADR 0024).
struct PencilDrawingLayer: View {
    let model: DrawingTools
    let page: Int
    let section: RelativeRect
    let zoom: SlideZoom
    let onEscape: () -> Void

    var body: some View {
        // The canvas is transparent. The background (DRAW-04) and the strokes of the model
        // are drawn below it, like on the Mac; PencilKit shows only the stroke being drawn.
        // It sometimes left parts of the strokes it was given undrawn, e.g. stored ones
        // (DRAW-07) after a slide change in draw mode.
        DrawingCanvas(drawing: model.drawings.drawing(onPage: page), section: section, zoom: zoom)
            .overlay {
                GeometryReader { proxy in
                    PencilCanvas(
                        model: model,
                        page: page,
                        mapping: CanvasMapping(
                            section: zoom.visiblePart(of: section),
                            canvasWidth: proxy.size.width, canvasHeight: proxy.size.height
                        ),
                        ink: model.drawings.ink,
                        // As wide as `DrawingCanvas` below draws a stroke of that tool (DRAW-02).
                        lineWidth: PageDrawing.lineWidth(of: model.drawings.ink.tool, slideWidth: proxy.size.width) * zoom.scale,
                        drawing: model.drawings.drawing(onPage: page),
                        onEscape: onEscape
                    )
                }
            }
            // Not part of the canvas: PencilKit only knows the strokes of this device.
            .overlay {
                OtherLiveStrokes(drawings: model.drawings, page: page, section: section, zoom: zoom)
            }
    }
}

/// The strokes in progress of the other devices over the canvas, and on the remote the own ones
/// the host has not added yet (REM-08). A view of its own, so their points do not update the
/// canvas.
private struct OtherLiveStrokes: View {
    let drawings: any DrawingControlling
    let page: Int
    let section: RelativeRect
    let zoom: SlideZoom

    var body: some View {
        let strokes = drawings.liveStrokesWithoutOwn(onPage: page)
        if !strokes.isEmpty {
            DrawingCanvas(drawing: PageDrawing(), liveStrokes: strokes, section: section, zoom: zoom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct PencilCanvas: UIViewRepresentable {
    let model: DrawingTools
    let page: Int
    let mapping: CanvasMapping
    /// The pen color or the highlighter (#300).
    let ink: DrawingInk
    /// The width the layer below draws strokes with; PencilKit's ink matches it.
    let lineWidth: Double
    /// Passed in so a change of the model updates the canvas.
    let drawing: PageDrawing
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> DrawingInputContainer {
        let canvas = UndoFreeCanvasView()
        context.coordinator.canvas = canvas
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        // PencilKit adapts ink to dark mode (black would show as white); slides are light.
        canvas.overrideUserInterfaceStyle = .light
        canvas.delegate = context.coordinator

        // PencilKit reports a stroke only when it ends, and with a finger its gesture starts
        // only after a clear movement. This tracker follows the touch from the first contact,
        // so the presentation shows the stroke while it is drawn (ADR 0016).
        let tracker = TouchTracker()
        tracker.delegate = context.coordinator
        tracker.onTouches = { [weak coordinator = context.coordinator] phase, points, isPencil in
            coordinator?.followTouches(phase, points, isPencil: isPencil)
        }
        canvas.addGestureRecognizer(tracker)

        // Apple Pencil double-tap and squeeze (DRAW-11).
        let pencil = UIPencilInteraction(delegate: context.coordinator)
        canvas.addInteraction(pencil)
        return DrawingInputContainer(canvas: canvas, undoManager: DrawingUndoManager(tools: model))
    }

    func updateUIView(_ container: DrawingInputContainer, context: Context) {
        let canvas = container.canvas
        let coordinator = context.coordinator
        container.onEscape = onEscape
        container.drawingUndoManager.page = page
        // Follows the system's "Only Draw with Apple Pencil" setting. `.default` would follow
        // a tool picker, which this canvas does not have (ADR 0016).
        canvas.drawingPolicy = UIPencilInteraction.prefersPencilOnlyDrawing ? .pencilOnly : .anyInput
        coordinator.page = page
        coordinator.mapping = mapping
        coordinator.tool = Tool(ink: ink, lineWidth: lineWidth)
        coordinator.applyTool(to: canvas)
        coordinator.syncCanvas()
    }

    struct Tool: Equatable {
        var ink: DrawingInk
        var lineWidth: Double
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
        let model: DrawingTools
        var page = 0
        var mapping = CanvasMapping(canvasWidth: 0, canvasHeight: 0)
        var tool: Tool?
        private var appliedTool: Tool?
        /// The canvas of this coordinator, for changes that waited for a stroke to end.
        weak var canvas: PKCanvasView?
        /// The strokes that are not in the model yet, which the canvas must not lose.
        private var strokeState = CanvasStrokeState()
        private var isUsingTool = false
        /// The model's drawing that the canvas shows; `nil` when it shows something else.
        private var synced: PageDrawing?
        private var syncedMapping: CanvasMapping?
        private var syncedPage: Int?
        /// The number of PencilKit strokes that are already in the model.
        private var syncedStrokeCount = 0
        private var isApplying = false
        /// Waits for PencilKit to report the stroke that ended last.
        private var reportTimeout: Task<Void, Never>?
        /// Whether the tracked touch draws; a rejected finger's moves are ignored.
        private var isFollowing = false

        init(model: DrawingTools) {
            self.model = model
        }

        isolated deinit {
            reportTimeout?.cancel()
        }

        /// Shows the model in the canvas, unless it already does. Waits while a stroke is drawn:
        /// replacing the canvas would lose it (ADR 0024).
        func syncCanvas() {
            guard let canvas, strokeState.canReplaceCanvas else { return }
            let drawing = model.drawings.drawing(onPage: page)
            // Not for another zoom: the canvas' own strokes are invisible, and rebuilding them
            // for every step of a pinch would be slow (PRE-03).
            let isResized = mapping.canvasWidth != syncedMapping?.canvasWidth
                || mapping.canvasHeight != syncedMapping?.canvasHeight
            if drawing != synced || isResized || page != syncedPage {
                rebuild(canvas, from: drawing)
            }
        }

        private func rebuild(_ canvas: PKCanvasView, from drawing: PageDrawing) {
            let pointSize = PencilKitBridge.pointSize(
                forLineWidth: tool?.lineWidth ?? 0, padding: model.pencilKitPointPadding ?? PencilKitBridge.defaultPointPadding
            )
            isApplying = true
            var pkDrawing = PencilKitBridge.pkDrawing(from: drawing, mapping: mapping, pointSize: pointSize)
            // The layer below draws these strokes; PencilKit keeps them invisible and only
            // counts them.
            pkDrawing.strokes = pkDrawing.strokes.map { stroke in
                var stroke = stroke
                stroke.ink = PKInk(stroke.ink.inkType, color: .clear)
                return stroke
            }
            canvas.drawing = pkDrawing
            isApplying = false
            synced = drawing
            syncedMapping = mapping
            syncedPage = page
            syncedStrokeCount = canvas.drawing.strokes.count
        }

        /// Not during a stroke, which keeps the width it began with.
        func applyTool(to canvas: PKCanvasView) {
            guard !isUsingTool, let tool, tool != appliedTool else { return }
            appliedTool = tool
            canvas.tool = PencilKitBridge.inkingTool(ink: tool.ink, lineWidth: tool.lineWidth)
        }

        // MARK: PKCanvasViewDelegate

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            isUsingTool = true
            reportTimeout?.cancel()
            strokeState.toolBegan(strokeStart)
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            isUsingTool = false
            strokeState.toolEnded()
            applyTool(to: canvasView)
            waitForReport()
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isApplying else { return }
            // Without a new stroke (PencilKit has no eraser here) this shows the model again.
            if !takeStrokes(from: canvasView), canvasView.drawing.strokes.count != syncedStrokeCount { synced = nil }
            syncCanvas()
        }

        /// Adds the strokes the canvas finished to the model. Returns whether there were any.
        private func takeStrokes(from canvas: PKCanvasView) -> Bool {
            let pkStrokes = canvas.drawing.strokes
            guard pkStrokes.count > syncedStrokeCount else { return false }
            let added = pkStrokes[syncedStrokeCount...]
            let drawings = model.drawings
            for (pkStroke, start) in zip(added, strokeState.reported(added.count)) {
                // The padding is the same at every line width, so any stroke can measure it.
                if model.pencilKitPointPadding == nil, let lineWidth = start?.lineWidth,
                   let size = pkStroke.path.first?.size, size.width > 0 {
                    model.pencilKitPointPadding = PencilKitBridge.pointPadding(pointSize: size.width, lineWidth: lineWidth)
                }
                // Added on the slide and canvas where the stroke began. Only the new stroke is
                // converted; sampling the older ones again would let them drift a little with
                // every stroke.
                let strokes = PencilKitBridge.strokes(
                    from: PKDrawing(strokes: [pkStroke]), mapping: start?.mapping ?? mapping, ink: (start ?? strokeStart).ink
                )
                let origin = start ?? strokeStart
                drawings.addStrokes(strokes, drawnOn: origin.background, onPage: origin.page)
            }
            // From now on the layer below draws them, like every other stroke. If the next one has
            // already begun, the canvas is rebuilt when that one was reported.
            syncedStrokeCount = pkStrokes.count
            synced = nil
            return true
        }

        private var strokeStart: CanvasStrokeState.Start {
            CanvasStrokeState.Start(
                page: page, background: model.drawings.drawing(onPage: page).background, mapping: mapping,
                lineWidth: appliedTool?.lineWidth, ink: appliedTool?.ink
            )
        }

        /// PencilKit reports a stroke shortly after it ended. If it adds none, for example after a
        /// second finger, the mirrored stroke goes and the canvas follows the model again.
        private func waitForReport() {
            reportTimeout?.cancel()
            reportTimeout = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                // The report itself may be late when the main thread was busy.
                if let canvas { _ = takeStrokes(from: canvas) }
                strokeState.reportTimedOut()
                guard strokeState.canReplaceCanvas else { return }
                model.drawings.cancelLiveStroke()
                syncCanvas()
            }
        }

        // MARK: Live mirror

        func followTouches(_ phase: TouchTracker.Phase, _ locations: [CGPoint], isPencil: Bool) {
            let points = locations.map { mapping.relative(x: $0.x, y: $0.y) }
            let drawings = model.drawings
            switch phase {
            case .began:
                // Fingers do not draw when the system setting says Apple Pencil only.
                guard mapping.isValid, isPencil || !UIPencilInteraction.prefersPencilOnlyDrawing else { return }
                isFollowing = true
                reportTimeout?.cancel()
                strokeState.touchBegan(strokeStart)
                drawings.beginLiveStroke(onPage: page, at: points)
            case .moved:
                guard isFollowing, mapping.isValid else { return }
                drawings.extendLiveStroke(with: points)
            case .ended:
                guard isFollowing else { return }
                isFollowing = false
                strokeState.touchEnded()
                // The stroke stays until PencilKit reports it, so the mirror never flashes empty.
                waitForReport()
            case .cancelled:
                guard isFollowing else { return }
                isFollowing = false
                strokeState.touchCancelled()
                drawings.cancelLiveStroke()
                waitForReport()
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }

        // MARK: Apple Pencil (DRAW-11)

        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            perform(UIPencilInteraction.preferredTapAction)
        }

        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            guard squeeze.phase == .ended else { return }
            perform(UIPencilInteraction.preferredSqueezeAction)
        }

        private func perform(_ action: UIPencilPreferredAction) {
            switch action {
            case .switchPrevious:
                // Also between pen and highlighter: both are entries of the color list (#300).
                model.drawings.switchToPreviousInk()
            case .showColorPalette, .showInkAttributes, .showContextualPalette:
                model.isColorPaletteShown = true
            default:
                // Off, the eraser (there is none) and system shortcuts: nothing to do here.
                break
            }
        }
    }
}

/// Holds the canvas and, as first responder in draw mode, gives ⌘Z, the Edit menu and the
/// undo gestures the drawing's undo manager (DRAW-08).
final class DrawingInputContainer: UIView {
    let canvas: PKCanvasView
    var onEscape: () -> Void = {}
    /// Undo and redo for the slide the canvas shows (DRAW-08).
    let drawingUndoManager: DrawingUndoManager

    init(canvas: PKCanvasView, undoManager: DrawingUndoManager) {
        self.canvas = canvas
        drawingUndoManager = undoManager
        super.init(frame: .zero)
        canvas.frame = bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(canvas)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var canBecomeFirstResponder: Bool { true }
    override var undoManager: UndoManager? { drawingUndoManager }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            becomeFirstResponder()
        }
    }

    // Esc on a hardware keyboard goes to the key rules (a break ends first, then draw mode);
    // other keys go on up the chain.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) {
            onEscape()
        } else {
            super.pressesBegan(presses, with: event)
        }
    }
}

/// A canvas that keeps PencilKit's own undo actions out of the drawing's undo manager. Undo
/// goes through the model, one history per page (DRAW-08, ADR 0016).
private final class UndoFreeCanvasView: PKCanvasView {
    private let ownUndoManager = UndoManager()

    override var undoManager: UndoManager? { ownUndoManager }
}

/// Observes the touches of one stroke from the first contact on and never recognizes, so it
/// does not interfere with PencilKit's own gestures. A second finger cancels the stroke,
/// because PencilKit does not draw then.
final class TouchTracker: UIGestureRecognizer {
    enum Phase { case began, moved, ended, cancelled }

    var onTouches: ((Phase, [CGPoint], Bool) -> Void)?
    private var tracked: UITouch?

    override init(target: Any? = nil, action: Selector? = nil) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if tracked != nil || (event.allTouches?.count ?? 0) > 1 {
            finish(.cancelled)
            return
        }
        guard let touch = touches.first else { return }
        tracked = touch
        onTouches?(.began, locations(of: touch, event), touch.type == .pencil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        onTouches?(.moved, locations(of: tracked, event), tracked.type == .pencil)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        finish(.ended)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(.cancelled)
    }

    override func reset() {
        tracked = nil
    }

    private func finish(_ phase: Phase) {
        if let tracked {
            onTouches?(phase, [], tracked.type == .pencil)
        }
        tracked = nil
        state = .failed
    }

    private func locations(of touch: UITouch, _ event: UIEvent) -> [CGPoint] {
        (event.coalescedTouches(for: touch) ?? [touch]).map { $0.location(in: view) }
    }
}
#endif
