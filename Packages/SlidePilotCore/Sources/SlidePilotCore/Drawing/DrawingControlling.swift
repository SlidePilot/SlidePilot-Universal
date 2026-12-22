/// What the drawing toolbar items, the drawing commands and the input layers talk to
/// (ADR 0024): the host's own `DocumentDrawings`, or on the remote a controller that sends
/// each call to the host (REM-08).
///
/// Every call acts for this device only: its draw mode, its color and its stroke in
/// progress. The drawing and its undo history are shared by all devices.
@MainActor
public protocol DrawingControlling: AnyObject {
    /// Whether this device is in draw mode (DRAW-01).
    var isDrawing: Bool { get }
    func startDrawing()
    func stopDrawing()

    /// What this device's new strokes are drawn with: a pen color or the highlighter (DRAW-03).
    var ink: DrawingInk { get }
    /// The entry used before the current one (DRAW-11).
    var previousInk: DrawingInk? { get }
    func selectInk(_ newInk: DrawingInk)
    func switchToPreviousInk()

    func drawing(onPage page: Int) -> PageDrawing
    /// The strokes in progress of every device on `page`, bottom to top.
    func liveStrokes(onPage page: Int) -> [DrawingStroke]
    /// The same without the stroke this device is drawing, for an input layer that shows it
    /// itself (PencilKit).
    func liveStrokesWithoutOwn(onPage page: Int) -> [DrawingStroke]

    /// Starts this device's stroke in progress in its current color; one that has not ended
    /// yet is dropped.
    func beginLiveStroke(onPage page: Int, at points: [RelativePoint])
    func extendLiveStroke(with points: [RelativePoint])
    /// Drops this device's stroke in progress.
    func cancelLiveStroke()
    /// Ends this device's stroke in progress and adds it to its page. Returns the page when
    /// a stroke was added.
    @discardableResult
    func commitLiveStroke() -> Int?
    /// Adds the finished strokes an input layer reports instead of this device's stroke in
    /// progress, which ends: PencilKit's own curve replaces the points of the touches. They
    /// were drawn on the canvas `background`; if `page` shows another one by now, they are
    /// dropped (ADR 0024). Returns whether they were added.
    @discardableResult
    func addStrokes(_ strokes: [DrawingStroke], drawnOn background: CanvasBackground, onPage page: Int) -> Bool

    // The results below say whether there was something to do.

    /// Clear Drawing: the visible strokes of `page` (DRAW-04).
    @discardableResult
    func clear(page: Int) -> Bool
    /// The slide or the white canvas, each with its own strokes (DRAW-04).
    @discardableResult
    func setBackground(_ background: CanvasBackground, onPage page: Int) -> Bool

    /// The change `undo(onPage:)` would take back, `nil` when there is none (DRAW-08).
    func undoChange(onPage page: Int) -> DrawingChange?
    /// The change `redo(onPage:)` would repeat, `nil` when there is none.
    func redoChange(onPage page: Int) -> DrawingChange?
    @discardableResult
    func undo(onPage page: Int) -> Bool
    @discardableResult
    func redo(onPage page: Int) -> Bool
}

extension DrawingControlling {
    public func canUndo(onPage page: Int) -> Bool {
        undoChange(onPage: page) != nil
    }

    public func canRedo(onPage page: Int) -> Bool {
        redoChange(onPage: page) != nil
    }
}
