/// Tracks the strokes drawn on an input canvas that reports them only after they ended, i.e.
/// PencilKit on iPad and iPhone (ADR 0016), and says when the canvas may be replaced.
///
/// The canvas also follows changes of other devices (ADR 0024). Replacing its drawing while a
/// stroke is drawn, or before a finished one was reported, would lose that stroke, so these
/// changes wait. Nothing looks outdated meanwhile: the canvas only shows the strokes that are
/// not in the model yet, and the drawing below it is already up to date.
public struct CanvasStrokeState: Sendable, Equatable {
    /// How things were when a stroke began. The slide, its canvas and the zoom can change until
    /// the stroke is reported.
    public struct Start: Sendable, Equatable {
        public let page: Int
        public let background: CanvasBackground
        public let mapping: CanvasMapping
        /// The width of the tool; `nil` when unknown.
        public let lineWidth: Double?
        /// The pen color or the highlighter of the tool, which the canvas' stroke does not
        /// carry (#300); `nil` when unknown.
        public let ink: DrawingInk?

        public init(
            page: Int, background: CanvasBackground, mapping: CanvasMapping, lineWidth: Double? = nil, ink: DrawingInk? = nil
        ) {
            self.page = page
            self.background = background
            self.mapping = mapping
            self.lineWidth = lineWidth
            self.ink = ink
        }
    }

    /// A touch the canvas has not recognized as a stroke yet, and whether it is still down. A
    /// quick tap can be recognized after it ended.
    private var touch: Start?
    private var isTouching = false
    /// The stroke the canvas is drawing.
    private var drawn: Start?
    private var isDrawnReported = false
    private var isDrawnCancelled = false
    /// Finished strokes that were not reported yet, oldest first. With two quick dots the
    /// second one can end before the first one is reported.
    private var unreported: [Unreported] = []

    private struct Unreported: Sendable, Equatable {
        let start: Start
        /// Most likely never reported, but the canvas waits for it all the same.
        var isCancelled: Bool
    }

    public init() {}

    /// Whether the canvas may be replaced now: no stroke is drawn or still to be reported.
    public var canReplaceCanvas: Bool { touch == nil && drawn == nil && unreported.isEmpty }

    /// A finger or pencil that may draw touched the canvas.
    public mutating func touchBegan(_ start: Start) {
        touch = start
        isTouching = true
    }

    public mutating func touchEnded() {
        isTouching = false
    }

    /// The touch was taken away, e.g. by a second finger. A stroke it had begun is usually not
    /// reported, so a later report belongs to the next stroke.
    public mutating func touchCancelled() {
        if isTouching {
            touch = nil
            isTouching = false
        } else if drawn != nil {
            isDrawnCancelled = true
        } else if !unreported.isEmpty {
            unreported[unreported.count - 1].isCancelled = true
        }
    }

    /// The canvas recognized a stroke: the last touch, or `start` if none was seen.
    public mutating func toolBegan(_ start: Start) {
        drawn = touch ?? start
        isDrawnReported = false
        isDrawnCancelled = false
        touch = nil
        isTouching = false
    }

    public mutating func toolEnded() {
        guard let drawn else { return }
        if !isDrawnReported { unreported.append(Unreported(start: drawn, isCancelled: isDrawnCancelled)) }
        self.drawn = nil
    }

    /// The canvas reported `count` new strokes. Returns how each began, in order; `nil` for a
    /// stroke that was not seen.
    public mutating func reported(_ count: Int) -> [Start?] {
        // Cancelled strokes are the ones to leave out when fewer were reported, but the canvas
        // reports in the order they were drawn.
        let live = unreported.indices.filter { !unreported[$0].isCancelled }
        let cancelled = unreported.indices.filter { unreported[$0].isCancelled }
        let taken = (live + cancelled).prefix(count).sorted()
        var starts: [Start?] = taken.map { unreported[$0].start }
        for index in taken.reversed() { unreported.remove(at: index) }
        // Reported before the canvas says that it ended. A finished stroke comes first, also a
        // cancelled one: a late report for it is as likely as an early one for this stroke.
        if starts.count < count, let drawn, !isDrawnReported {
            isDrawnReported = true
            starts.append(drawn)
        }
        return starts + Array(repeating: nil, count: count - starts.count)
    }

    /// The canvas reported nothing for a while: what ended was too short or cancelled. A touch
    /// or stroke in progress goes on.
    public mutating func reportTimedOut() {
        unreported = []
        if !isTouching { touch = nil }
    }
}
