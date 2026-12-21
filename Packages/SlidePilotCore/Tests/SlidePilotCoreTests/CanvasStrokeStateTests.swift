import SlidePilotCore
import Testing

@Suite("Stroke on an input canvas (DRAW-01, ADR 0024)")
struct CanvasStrokeStateTests {
    private let slide = CanvasStrokeState.Start(page: 2, background: .transparent)

    /// The tool ends sometimes before and sometimes after the touch.
    @Test(arguments: [true, false])
    func theCanvasStaysUntilTheStrokeIsReported(touchEndsFirst: Bool) {
        var state = CanvasStrokeState()
        #expect(state.canReplaceCanvas)
        state.touchBegan(slide)
        #expect(!state.canReplaceCanvas)
        state.toolBegan(slide)
        if touchEndsFirst { state.touchEnded() } else { state.toolEnded() }
        #expect(!state.canReplaceCanvas)
        if touchEndsFirst { state.toolEnded() } else { state.touchEnded() }
        #expect(!state.canReplaceCanvas)
        state.reportEnded()
        #expect(state.canReplaceCanvas)
    }

    @Test func aTouchWithoutAStrokeFreesTheCanvasOnceNoReportCame() {
        var state = CanvasStrokeState()
        state.touchBegan(slide)
        state.touchEnded()
        #expect(!state.canReplaceCanvas)
        state.reportEnded()
        #expect(state.canReplaceCanvas)
    }

    /// Fast handwriting: the next stroke begins before the last one was reported.
    @Test func aReportDuringTheNextStrokeDoesNotFreeTheCanvas() {
        var state = CanvasStrokeState()
        state.touchBegan(slide)
        state.toolBegan(slide)
        state.touchEnded()
        state.toolEnded()
        state.touchBegan(slide)
        state.reportEnded()
        #expect(!state.canReplaceCanvas)
        state.toolBegan(slide)
        state.toolEnded()
        state.touchEnded()
        state.reportEnded()
        #expect(state.canReplaceCanvas)
    }

    /// The canvas may report before the touch is seen to end; there is nothing left to wait for.
    @Test func aTouchThatEndsAfterTheReportDoesNotBlockTheCanvas() {
        var state = CanvasStrokeState()
        state.touchBegan(slide)
        state.toolBegan(slide)
        state.toolEnded()
        state.reportEnded()
        state.touchEnded()
        #expect(state.canReplaceCanvas)
    }

    @Test func endsWithoutABeginningChangeNothing() {
        var state = CanvasStrokeState()
        state.touchEnded()
        state.toolEnded()
        #expect(state == CanvasStrokeState())
    }

    @Test func aStrokeGoesToThePageItBeganOn() {
        var state = CanvasStrokeState()
        #expect(state.targetPage(current: 5) { _ in .white } == 5)
        state.touchBegan(slide)
        // The slide changed before the canvas recognized the stroke.
        state.toolBegan(CanvasStrokeState.Start(page: 3, background: .white))
        #expect(state.targetPage(current: 3) { $0 == 2 ? .transparent : .white } == 2)
    }

    @Test func aStrokeOfASwitchedCanvasIsDropped() {
        var state = CanvasStrokeState()
        state.toolBegan(slide)
        #expect(state.targetPage(current: 2) { _ in .white } == nil)
    }
}
