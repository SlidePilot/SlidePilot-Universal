/// Tracks the stroke drawn on an input canvas that reports it only after it ended, i.e.
/// PencilKit on iPad and iPhone (ADR 0016), and says when the canvas may be replaced.
///
/// The canvas also follows changes of other devices (ADR 0024). Replacing its drawing while a
/// stroke is drawn, or before the finished one was reported, would lose that stroke, so these
/// changes wait. Nothing looks outdated meanwhile: the canvas only shows the stroke in
/// progress, and the drawing below it is already up to date.
public struct CanvasStrokeState: Sendable, Equatable {
    /// Where a stroke began. The slide can change until it is reported.
    public struct Start: Sendable, Equatable {
        public let page: Int
        public let background: CanvasBackground

        public init(page: Int, background: CanvasBackground) {
            self.page = page
            self.background = background
        }
    }

    /// The start of the stroke in progress or of the last one.
    private var start: Start?
    private var isTouching = false
    private var isUsingTool = false
    private var awaitsReport = false

    public init() {}

    /// Whether the canvas may be replaced now: no stroke is drawn or still to be reported.
    public var canReplaceCanvas: Bool { !isTouching && !isUsingTool && !awaitsReport }

    /// A finger or pencil that may draw touched the canvas, which can be before the canvas
    /// recognizes a stroke.
    public mutating func touchBegan(_ start: Start) {
        self.start = start
        isTouching = true
    }

    /// The touch ended or was cancelled.
    public mutating func touchEnded() {
        guard isTouching else { return }
        isTouching = false
        awaitsReport = true
    }

    /// The canvas recognized a stroke.
    public mutating func toolBegan(_ start: Start) {
        if !isTouching { self.start = start }
        isUsingTool = true
    }

    /// The canvas finished the stroke, whether or not the touch was seen to end.
    public mutating func toolEnded() {
        guard isUsingTool else { return }
        isUsingTool = false
        isTouching = false
        awaitsReport = true
    }

    /// The canvas reported a finished stroke, or nothing for a while, because the stroke was
    /// too short or cancelled. A stroke in progress is a later one and goes on.
    public mutating func reportEnded() {
        awaitsReport = false
    }

    /// The page that gets a reported stroke; `nil` drops it, because its page switched the
    /// canvas since it began (ADR 0024). `background` gives the visible canvas of a page.
    public func targetPage(current: Int, background: (Int) -> CanvasBackground) -> Int? {
        guard let start else { return current }
        return background(start.page) == start.background ? start.page : nil
    }
}
