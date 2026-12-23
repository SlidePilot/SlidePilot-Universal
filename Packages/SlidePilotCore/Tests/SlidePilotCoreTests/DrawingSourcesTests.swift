import Foundation
import SlidePilotCore
import Testing

/// Several devices draw on one document (ADR 0024, REM-08).
@MainActor
@Suite
struct DrawingSourcesTests {
    private let a = RelativePoint(x: 0.1, y: 0.1)
    private let b = RelativePoint(x: 0.2, y: 0.3)
    private let c = RelativePoint(x: 0.6, y: 0.7)
    private let first = DrawingSource.remote(UUID())
    private let second = DrawingSource.remote(UUID())

    /// The host and the first controller draw; drawings are kept.
    private func sharedDrawings() -> DocumentDrawings {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        drawings.startDrawing(source: first)
        return drawings
    }

    private func draw(
        _ drawings: DocumentDrawings, onPage page: Int = 0, color: StrokeColor = .black, source: DrawingSource = .local
    ) {
        drawings.beginLiveStroke(onPage: page, at: [a], ink: .pen(color), source: source)
        drawings.extendLiveStroke(with: [b], source: source)
        drawings.commitLiveStroke(source: source)
    }

    // MARK: Strokes in progress

    @Test func twoSourcesDrawAtTheSameTimeInTheirOwnColor() {
        let drawings = sharedDrawings()
        drawings.selectInk(.pen(.orange))
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 0, at: [b], ink: .pen(.blue), source: first)
        drawings.extendLiveStroke(with: [c])
        drawings.extendLiveStroke(with: [a], source: first)

        let local = DrawingStroke(color: .orange, points: [a, c])
        let remote = DrawingStroke(color: .blue, points: [b, a])
        #expect(drawings.liveStrokes == [
            .local: LiveStroke(page: 0, stroke: local), first: LiveStroke(page: 0, stroke: remote),
        ])
        #expect(drawings.liveStroke?.stroke == local)
        #expect(drawings.ink == .pen(.orange))

        #expect(drawings.commitLiveStroke(source: first) == 0)
        #expect(drawings.drawing(onPage: 0).strokes == [remote])
        #expect(drawings.liveStroke?.stroke == local)

        #expect(drawings.commitLiveStroke() == 0)
        #expect(drawings.drawing(onPage: 0).strokes == [remote, local])
        #expect(drawings.liveStrokes.isEmpty)
    }

    // A stable order, so crossing strokes do not flicker; the own stroke is on top.
    @Test func liveStrokesOfAPageAreInAStableOrder() {
        let drawings = sharedDrawings()
        let low = DrawingSource.remote(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        let high = DrawingSource.remote(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.green), source: high)
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: low)
        drawings.beginLiveStroke(onPage: 1, at: [a], ink: .pen(.magenta), source: first)
        #expect(drawings.liveStrokes(onPage: 0).map(\.color) == [.blue, .green, .black])
        #expect(drawings.liveStrokes(onPage: 1).map(\.color) == [.magenta])
        #expect(drawings.liveStrokes(onPage: 2).isEmpty)
        #expect(drawings.liveStrokesWithoutOwn(onPage: 0).map(\.color) == [.blue, .green])
    }

    @Test func secondBeginDropsTheStrokeInProgress() {
        let drawings = sharedDrawings()
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        drawings.beginLiveStroke(onPage: 1, at: [b], ink: .pen(.green), source: first)
        #expect(drawings.liveStrokes == [first: LiveStroke(page: 1, stroke: DrawingStroke(color: .green, points: [b]))])
        #expect(drawings.commitLiveStroke(source: first) == 1)
        #expect(drawings.drawing(onPage: 0).isEmpty)
        #expect(drawings.commitLiveStroke(source: first) == nil)
    }

    @Test func cancelDropsOnlyTheStrokeOfItsSource() {
        let drawings = sharedDrawings()
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 0, at: [b], ink: .pen(.blue), source: first)
        drawings.cancelLiveStroke()
        #expect(Set(drawings.liveStrokes.keys) == [first])
        drawings.cancelLiveStroke(source: first)
        #expect(drawings.liveStrokes.isEmpty)
        #expect(drawings.pages.isEmpty)
    }

    // A controller keeps sending points until the finger lifts, also after its stroke was
    // cancelled.
    @Test func pointsAfterACancelAreIgnoredWithoutAnUpdate() async {
        let drawings = sharedDrawings()
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        drawings.setBackground(.white, onPage: 0)
        await confirmation(expectedCount: 0) { updated in
            withObservationTracking {
                _ = drawings.liveStrokes
            } onChange: {
                updated()
            }
            drawings.extendLiveStroke(with: [b], source: first)
        }
        #expect(drawings.commitLiveStroke(source: first) == nil)
    }

    // PencilKit reports the strokes of this device only.
    @Test func replacingStrokesKeepsTheStrokesInProgressOfOthers() {
        let drawings = sharedDrawings()
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 0, at: [b], ink: .pen(.blue), source: first)
        drawings.replaceStrokes([DrawingStroke(color: .black, points: [a, b])], onPage: 0)
        #expect(Set(drawings.liveStrokes.keys) == [first])
        drawings.commitLiveStroke(source: first)
        #expect(drawings.drawing(onPage: 0).strokes.map(\.color) == [.black, .blue])
    }

    @Test func reportedStrokesReplaceTheOwnStrokeInProgress() {
        let drawings = sharedDrawings()
        draw(drawings, color: .blue, source: first)
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 0, at: [c], ink: .pen(.green), source: second)
        #expect(drawings.liveStrokesWithoutOwn(onPage: 0).map(\.color) == [.green])
        #expect(drawings.liveStrokesWithoutOwn(onPage: 1).isEmpty)
        let reported = DrawingStroke(color: .black, points: [a, c])
        #expect(drawings.addStrokes([reported], drawnOn: .transparent, onPage: 0))
        // On top of what the others drew meanwhile, as one step of undo.
        #expect(drawings.drawing(onPage: 0).strokes == [DrawingStroke(color: .blue, points: [a, b]), reported])
        #expect(Set(drawings.liveStrokes.keys) == [second])
        drawings.undo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes.map(\.color) == [.blue])
    }

    // ADR 0024: a stroke never lands on a canvas it was not drawn on.
    @Test func reportedStrokesOfAnotherCanvasAreDropped() {
        let drawings = sharedDrawings()
        drawings.setBackground(.white, onPage: 0)
        let stroke = DrawingStroke(color: .black, points: [a, b])
        #expect(!drawings.addStrokes([stroke], drawnOn: .transparent, onPage: 0))
        #expect(!drawings.addStrokes([], drawnOn: .white, onPage: 0))
        #expect(drawings.drawing(onPage: 0).strokes.isEmpty)
        #expect(drawings.addStrokes([stroke], drawnOn: .white, onPage: 0))
        #expect(drawings.drawing(onPage: 0).strokes == [stroke])
    }

    // MARK: Draw session

    @Test func aRemoteDoesNotTurnOnTheHostsDrawMode() {
        let drawings = DocumentDrawings()
        #expect(!drawings.isInDrawSession)
        drawings.startDrawing(source: first)
        #expect(!drawings.isDrawing)
        #expect(drawings.isInDrawSession)
        drawings.startDrawing()
        #expect(drawings.isDrawing)
        #expect(drawings.drawingSources == [.local, first])
        drawings.stopDrawing()
        #expect(!drawings.isDrawing)
        #expect(drawings.isInDrawSession)
        drawings.stopDrawing(source: first)
        #expect(!drawings.isInDrawSession)
    }

    // DRAW-06 (off): the first start and the last stop delete, nothing in between.
    @Test func withoutSavingOnlyTheFirstStartAndTheLastStopDelete() {
        let drawings = DocumentDrawings()
        drawings.loadStoredPages([3: PageDrawing(background: .white)])
        drawings.startDrawing(source: first)
        #expect(drawings.pages.isEmpty)
        draw(drawings, onPage: 0, source: first)
        drawings.startDrawing()
        draw(drawings, onPage: 1)
        drawings.startDrawing(source: second)
        #expect(Set(drawings.pages.keys) == [0, 1])
        drawings.stopDrawing(source: first)
        drawings.stopDrawing()
        #expect(Set(drawings.pages.keys) == [0, 1])
        drawings.stopDrawing(source: second)
        #expect(drawings.pages.isEmpty)
    }

    @Test func withSavingTheDrawingsOutliveTheSession() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing(source: first)
        draw(drawings, source: first)
        drawings.stopDrawing(source: first)
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
    }

    // DRAW-08: the histories live as long as the session.
    @Test func historiesLiveUntilTheLastSourceStops() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        draw(drawings)
        drawings.startDrawing(source: first)
        #expect(drawings.canUndo(onPage: 0))
        drawings.stopDrawing()
        #expect(drawings.canUndo(onPage: 0))
        drawings.startDrawing()
        #expect(drawings.canUndo(onPage: 0))
        drawings.stopDrawing(source: first)
        #expect(drawings.canUndo(onPage: 0))
        drawings.stopDrawing()
        #expect(!drawings.canUndo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
    }

    @Test func repeatedStartsAndUnknownStopsChangeNothing() {
        let drawings = DocumentDrawings()
        drawings.startDrawing(source: first)
        draw(drawings, source: first)
        drawings.startDrawing(source: first)
        drawings.stopDrawing(source: second)
        drawings.stopDrawing()
        #expect(drawings.drawingSources == [first])
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
        #expect(drawings.canUndo(onPage: 0))
    }

    @Test(arguments: [true, false])
    func stoppingCancelsOnlyTheOwnStrokeInProgress(stopsLocal: Bool) {
        let drawings = sharedDrawings()
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 0, at: [b], ink: .pen(.blue), source: first)
        drawings.stopDrawing(source: stopsLocal ? .local : first)
        #expect(Set(drawings.liveStrokes.keys) == [stopsLocal ? first : .local])
        #expect(drawings.pages.isEmpty)
    }

    // MARK: Shared changes

    @Test func undoTakesBackTheLatestChangeWhoeverMadeIt() {
        let drawings = sharedDrawings()
        draw(drawings, color: .orange)
        draw(drawings, color: .blue, source: first)
        draw(drawings, color: .green)
        drawings.undo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes.map(\.color) == [.orange, .blue])
        drawings.undo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes.map(\.color) == [.orange])
        drawings.redo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes.map(\.color) == [.orange, .blue])
        // A new stroke of any source drops the redo steps of all.
        draw(drawings, color: .magenta, source: first)
        #expect(!drawings.canRedo(onPage: 0))
    }

    @Test func undoAndRedoKeepAStrokeInProgress() {
        let drawings = sharedDrawings()
        draw(drawings, color: .orange)
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        let live = drawings.liveStrokes
        #expect(drawings.undo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).isEmpty)
        #expect(drawings.liveStrokes == live)
        #expect(drawings.redo(onPage: 0))
        #expect(drawings.liveStrokes == live)
        #expect(drawings.commitLiveStroke(source: first) == 0)
        #expect(drawings.drawing(onPage: 0).strokes.map(\.color) == [.orange, .blue])
    }

    @Test func clearKeepsAStrokeInProgress() {
        let drawings = sharedDrawings()
        draw(drawings, color: .orange)
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        #expect(drawings.clear(page: 0))
        #expect(drawings.drawing(onPage: 0).isEmpty)
        drawings.extendLiveStroke(with: [b], source: first)
        drawings.commitLiveStroke(source: first)
        #expect(drawings.drawing(onPage: 0).strokes == [DrawingStroke(color: .blue, points: [a, b])])
    }

    @Test func switchingTheCanvasCancelsTheStrokesInProgressOfItsPage() {
        let drawings = sharedDrawings()
        drawings.startDrawing(source: second)
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        drawings.beginLiveStroke(onPage: 1, at: [a], ink: .pen(.green), source: second)
        // The canvas that is already shown: nothing happens.
        drawings.setBackground(.transparent, onPage: 0)
        #expect(drawings.liveStrokes.count == 3)
        drawings.setBackground(.white, onPage: 0)
        #expect(Set(drawings.liveStrokes.keys) == [second])
        #expect(drawings.commitLiveStroke(source: first) == nil)
        #expect(drawings.drawing(onPage: 0) == PageDrawing(background: .white))
    }

    // Undoing or redoing White Canvas switches the canvas too.
    @Test func undoingACanvasSwitchCancelsTheStrokesInProgressOfItsPage() {
        let drawings = sharedDrawings()
        drawings.setBackground(.white, onPage: 0)
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        drawings.undo(onPage: 0)
        #expect(drawings.liveStrokes.isEmpty)
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        drawings.redo(onPage: 0)
        #expect(drawings.liveStrokes.isEmpty)
    }

    // An import can switch the canvas while only a controller draws.
    @Test func loadingAnotherCanvasCancelsTheStrokesInProgressOfItsPage() {
        let drawings = sharedDrawings()
        drawings.beginLiveStroke(onPage: 0, at: [a], ink: .pen(.blue), source: first)
        drawings.loadStoredPages([0: PageDrawing(strokes: [DrawingStroke(color: .black, points: [a, b])])])
        #expect(Set(drawings.liveStrokes.keys) == [first])
        drawings.loadStoredPages([0: PageDrawing(background: .white)])
        #expect(drawings.liveStrokes.isEmpty)
    }

    @Test func shorterDeckCancelsTheStrokesInProgressOfRemovedPages() {
        let drawings = sharedDrawings()
        drawings.startDrawing(source: second)
        drawings.beginLiveStroke(onPage: 4, at: [a])
        drawings.beginLiveStroke(onPage: 3, at: [a], ink: .pen(.blue), source: first)
        drawings.beginLiveStroke(onPage: 2, at: [a], ink: .pen(.green), source: second)
        drawings.pageCountChanged(to: 3)
        #expect(Set(drawings.liveStrokes.keys) == [second])
    }

    @Test func deleteAllCancelsEveryStrokeInProgress() {
        let drawings = sharedDrawings()
        draw(drawings)
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.beginLiveStroke(onPage: 1, at: [a], ink: .pen(.blue), source: first)
        drawings.deleteAll()
        #expect(drawings.liveStrokes.isEmpty)
        #expect(drawings.pages.isEmpty)
        #expect(drawings.drawingSources == [.local, first])
    }

    // MARK: DrawingControlling

    @Test func theLocalControllerActsForTheHostOnly() {
        let drawings = DocumentDrawings()
        let controller: any DrawingControlling = drawings
        drawings.startDrawing(source: first)
        drawings.beginLiveStroke(onPage: 0, at: [b], ink: .pen(.blue), source: first)
        controller.startDrawing()
        controller.selectInk(.pen(.orange))
        controller.beginLiveStroke(onPage: 0, at: [a])
        controller.extendLiveStroke(with: [b])
        #expect(controller.liveStrokes(onPage: 0).map(\.color) == [.blue, .orange])
        #expect(controller.commitLiveStroke() == 0)
        #expect(controller.undoChange(onPage: 0) == .stroke)
        #expect(controller.canUndo(onPage: 0))
        controller.undo(onPage: 0)
        #expect(controller.canRedo(onPage: 0))
        controller.stopDrawing()
        #expect(!controller.isDrawing)
        #expect(drawings.drawingSources == [first])
        #expect(Set(drawings.liveStrokes.keys) == [first])
    }
}
