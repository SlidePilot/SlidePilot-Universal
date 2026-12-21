import SlidePilotCore
import Testing

@Suite("Strokes on an input canvas (DRAW-01, ADR 0024)")
struct CanvasStrokeStateTests {
    private let first = Self.start(page: 2)
    private let second = Self.start(page: 3, background: .white)

    private static func start(page: Int, background: CanvasBackground = .transparent) -> CanvasStrokeState.Start {
        CanvasStrokeState.Start(page: page, background: background, mapping: CanvasMapping(canvasWidth: 400, canvasHeight: 300), lineWidth: 1)
    }

    /// The tool ends sometimes before and sometimes after the touch.
    @Test(arguments: [true, false])
    func theCanvasStaysUntilTheStrokeIsReported(touchEndsFirst: Bool) {
        var state = CanvasStrokeState()
        #expect(state.canReplaceCanvas)
        state.touchBegan(first)
        #expect(!state.canReplaceCanvas)
        state.toolBegan(second)
        if touchEndsFirst { state.touchEnded() } else { state.toolEnded() }
        #expect(!state.canReplaceCanvas)
        if touchEndsFirst { state.toolEnded() } else { state.touchEnded() }
        #expect(!state.canReplaceCanvas)
        // The stroke began with the touch, even if the slide changed before it was recognized.
        #expect(state.reported(1) == [first])
        #expect(state.canReplaceCanvas)
    }

    /// Two quick dots: the second one ends before the first one is reported.
    @Test func everyStrokeIsWaitedForAndKeepsItsOwnStart() {
        var state = CanvasStrokeState()
        for start in [first, second] {
            state.touchBegan(start)
            state.toolBegan(start)
            state.touchEnded()
            state.toolEnded()
        }
        #expect(state.reported(1) == [first])
        #expect(!state.canReplaceCanvas)
        #expect(state.reported(1) == [second])
        #expect(state.canReplaceCanvas)
    }

    @Test func severalStrokesInOneReport() {
        var state = CanvasStrokeState()
        for start in [first, second] {
            state.toolBegan(start)
            state.toolEnded()
        }
        #expect(state.reported(3) == [first, second, nil])
        #expect(state.canReplaceCanvas)
    }

    /// Fast handwriting: the next touch begins before the last stroke ended or was reported.
    @Test func aReportDuringTheNextStrokeDoesNotFreeTheCanvas() {
        var state = CanvasStrokeState()
        state.touchBegan(first)
        state.toolBegan(first)
        state.touchBegan(second)
        state.toolEnded()
        #expect(state.reported(1) == [first])
        #expect(!state.canReplaceCanvas)
        state.toolBegan(second)
        state.reportTimedOut()
        #expect(!state.canReplaceCanvas)
        state.toolEnded()
        #expect(state.reported(1) == [second])
        #expect(state.canReplaceCanvas)
    }

    @Test func aStrokeReportedBeforeItsEndIsNotWaitedForAgain() {
        var state = CanvasStrokeState()
        state.toolBegan(first)
        #expect(state.reported(1) == [first])
        #expect(!state.canReplaceCanvas)
        state.toolEnded()
        #expect(state.canReplaceCanvas)
    }

    /// A touch that draws nothing, and a stroke that a second finger cancelled.
    @Test(arguments: [true, false])
    func theCanvasIsFreeOnceNoReportCame(isRecognized: Bool) {
        var state = CanvasStrokeState()
        state.touchBegan(first)
        state.reportTimedOut()
        #expect(!state.canReplaceCanvas)
        if isRecognized { state.toolBegan(first) }
        state.touchEnded()
        if isRecognized { state.toolEnded() }
        #expect(!state.canReplaceCanvas)
        state.reportTimedOut()
        #expect(state.canReplaceCanvas)
    }

    /// A second finger zooms or changes the slide, and the next stroke begins at once.
    @Test(arguments: [true, false])
    func theNextStrokeAfterACancelledOneKeepsItsOwnStart(toolEndsFirst: Bool) {
        var state = CanvasStrokeState()
        state.touchBegan(first)
        state.toolBegan(first)
        if toolEndsFirst { state.toolEnded() }
        state.touchCancelled()
        if !toolEndsFirst { state.toolEnded() }
        state.touchBegan(second)
        state.toolBegan(second)
        state.touchEnded()
        state.toolEnded()
        #expect(state.reported(1) == [second])
        #expect(!state.canReplaceCanvas)
        state.reportTimedOut()
        #expect(state.canReplaceCanvas)
    }

    @Test func aCancelledStrokeThatIsReportedKeepsItsStart() {
        var state = CanvasStrokeState()
        state.touchBegan(first)
        state.toolBegan(first)
        state.touchCancelled()
        state.toolEnded()
        #expect(state.reported(1) == [first])
        #expect(state.canReplaceCanvas)
    }

    @Test func aCancelledStrokeReportedWithTheNextOneKeepsTheOrder() {
        var state = CanvasStrokeState()
        state.touchBegan(first)
        state.toolBegan(first)
        state.touchCancelled()
        state.toolEnded()
        state.toolBegan(second)
        state.toolEnded()
        #expect(state.reported(2) == [first, second])
        #expect(state.canReplaceCanvas)
    }

    @Test func aTapRecognizedAfterItEndedKeepsItsStart() {
        var state = CanvasStrokeState()
        state.touchBegan(first)
        state.touchEnded()
        state.toolBegan(second)
        state.toolEnded()
        #expect(state.reported(1) == [first])
    }

    @Test func endsWithoutABeginningChangeNothing() {
        var state = CanvasStrokeState()
        state.touchEnded()
        state.toolEnded()
        #expect(state.reported(1) == [nil])
        #expect(state == CanvasStrokeState())
    }
}
