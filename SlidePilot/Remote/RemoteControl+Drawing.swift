import SlidePilotCore
import SlidePilotRemoteProtocol

/// The remote draws with the presenter's tools and input layers (REM-08, ADR 0024). Every call
/// goes to the host as a command; the own stroke shows at once, and the host's drawing replaces
/// it. Draw mode and the color belong to this device.
extension RemoteControl: DrawingControlling {
    /// The slide the drawing commands and the canvas act on: the one that is shown, also while
    /// the images of the host's next one are on their way.
    var drawingPage: Int {
        slides?.slideIndex ?? state.status?.slideIndex ?? 0
    }

    func startDrawing() {
        // One finger draws from now on; a pointer it moved ends (REM-07).
        cancelTouch()
        draw(.startDrawing)
    }

    func stopDrawing() {
        draw(.stopDrawing)
    }

    func drawing(onPage page: Int) -> PageDrawing {
        drawnPages[page]?.drawing ?? PageDrawing()
    }

    func liveStrokes(onPage page: Int) -> [DrawingStroke] {
        liveStrokes.filter { $0.page == page }.map(\.stroke)
    }

    func liveStrokesWithoutOwn(onPage page: Int) -> [DrawingStroke] {
        liveStrokesWithoutOwn.filter { $0.page == page }.map(\.stroke)
    }

    func beginLiveStroke(onPage page: Int, at points: [RelativePoint]) {
        draw(.beginStroke(page: page, points: points, color: color))
    }

    func extendLiveStroke(with points: [RelativePoint]) {
        draw(.extendStroke(points: points))
    }

    func cancelLiveStroke() {
        draw(.cancelStroke)
    }

    @discardableResult
    func commitLiveStroke() -> Int? {
        draw(.endStroke(points: [])) ? liveStrokes.last?.page : nil
    }

    // What there is to do is up to the host, whose drawing may be newer; the results say
    // whether the command was sent.

    @discardableResult
    func clear(page: Int) -> Bool {
        draw(.clear(page: page))
    }

    @discardableResult
    func setBackground(_ background: CanvasBackground, onPage page: Int) -> Bool {
        draw(.setBackground(background, page: page))
    }

    func undoChange(onPage page: Int) -> DrawingChange? {
        drawnPages[page]?.undo
    }

    func redoChange(onPage page: Int) -> DrawingChange? {
        drawnPages[page]?.redo
    }

    @discardableResult
    func undo(onPage page: Int) -> Bool {
        draw(.undo(page: page))
    }

    @discardableResult
    func redo(onPage page: Int) -> Bool {
        draw(.redo(page: page))
    }
}
