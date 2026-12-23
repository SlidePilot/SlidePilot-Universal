import Foundation
import SlidePilotCore
import Testing

@Suite
struct PageDrawingTests {
    private let stroke = DrawingStroke(color: .blue, points: [RelativePoint(x: 0.1, y: 0.2)])

    @Test func clearKeepsTheBackground() {
        var drawing = PageDrawing(strokes: [stroke], background: .white)
        drawing.clear()
        #expect(drawing.strokes.isEmpty)
        #expect(drawing.background == .white)
    }

    // DRAW-04 (#297): each canvas keeps its own strokes.
    @Test func switchingTheCanvasKeepsItsStrokes() {
        let other = DrawingStroke(color: .orange, points: [RelativePoint(x: 0.5, y: 0.5)])
        var drawing = PageDrawing(strokes: [stroke])
        drawing.setBackground(.white)
        #expect(drawing.strokes.isEmpty)
        #expect(drawing.hiddenStrokes == [stroke])
        #expect(drawing.background == .white)
        #expect(!drawing.isEmpty)

        drawing.strokes = [other]
        drawing.setBackground(.transparent)
        #expect(drawing == PageDrawing(strokes: [stroke], background: .transparent, hiddenStrokes: [other]))
        #expect(drawing.strokes(on: .white) == [other])
        #expect(drawing.strokes(on: .transparent) == [stroke])

        // Showing the visible canvas again changes nothing.
        drawing.setBackground(.transparent)
        #expect(drawing.strokes == [stroke])
    }

    // DRAW-04 (#297): Clear removes only the visible strokes.
    @Test func clearKeepsTheHiddenStrokes() {
        var drawing = PageDrawing(strokes: [stroke], background: .white, hiddenStrokes: [stroke])
        drawing.clear()
        #expect(drawing.strokes.isEmpty)
        #expect(drawing.hiddenStrokes == [stroke])
        drawing.setBackground(.transparent)
        #expect(!drawing.isEmpty)
        drawing.clear()
        #expect(drawing.isEmpty)
    }

    // The remote host sends drawings as JSON; one from 2.0 has no hidden strokes.
    @Test func decodesDrawingsWithoutHiddenStrokes() throws {
        let json = #"{"strokes":[],"background":"white"}"#
        let drawing = try JSONDecoder().decode(PageDrawing.self, from: Data(json.utf8))
        #expect(drawing == PageDrawing(background: .white))
        let encoded = try JSONEncoder().encode(drawing)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("hiddenStrokes"))
        let withHidden = PageDrawing(strokes: [], background: .white, hiddenStrokes: [stroke])
        #expect(try JSONDecoder().decode(PageDrawing.self, from: JSONEncoder().encode(withHidden)) == withHidden)
    }

    @Test func presetsAreTheOldToolbarColorsInOrder() {
        #expect(StrokeColor.presets == [.black, .white, .blue, .green, .magenta, .orange])
        #expect(StrokeColor.orange == StrokeColor(red: 1, green: 0.67, blue: 0))
    }

    @Test func presetMatchingToleratesRounding() {
        let rounded = StrokeColor(red: 18 / 255, green: 140 / 255, blue: 209 / 255)
        #expect(rounded.matchingPreset() == .blue)
        #expect(StrokeColor(red: 0.5, green: 0.5, blue: 0.5).matchingPreset() == nil)
    }
}

@Suite
struct CanvasMappingTests {
    @Test func fullPageScalesToTheCanvas() {
        let mapping = CanvasMapping(canvasWidth: 400, canvasHeight: 300)
        let point = mapping.relative(x: 100, y: 150)
        #expect(point == RelativePoint(x: 0.25, y: 0.5))
        let back = mapping.canvas(point)
        #expect(back.x == 100)
        #expect(back.y == 150)
    }

    // DRAW-02: a canvas that shows the right half of a split-notes page.
    @Test func halfPageSectionMapsIntoThatHalf() {
        let right = RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1)
        let mapping = CanvasMapping(section: right, canvasWidth: 200, canvasHeight: 300)
        #expect(mapping.relative(x: 0, y: 0) == RelativePoint(x: 0.5, y: 0))
        #expect(mapping.relative(x: 200, y: 300) == RelativePoint(x: 1, y: 1))
        #expect(mapping.relative(x: 100, y: 150) == RelativePoint(x: 0.75, y: 0.5))
    }

    // The same stroke lands on the same spot of the slide on a small presenter canvas and a
    // large presentation canvas.
    @Test func sameRelativePointOnDifferentCanvasSizes() {
        let presenter = CanvasMapping(canvasWidth: 640, canvasHeight: 480)
        let presentation = CanvasMapping(canvasWidth: 1920, canvasHeight: 1440)
        let point = presenter.relative(x: 320, y: 120)
        let onPresentation = presentation.canvas(point)
        #expect(onPresentation.x == 960)
        #expect(onPresentation.y == 360)
    }

    @Test func emptyCanvasIsInvalid() {
        #expect(!CanvasMapping(canvasWidth: 0, canvasHeight: 10).isValid)
        #expect(!CanvasMapping(section: RelativeRect(x: 0, y: 0, width: 0, height: 1), canvasWidth: 10, canvasHeight: 10).isValid)
        #expect(CanvasMapping(canvasWidth: 10, canvasHeight: 10).isValid)
    }
}

@MainActor
@Suite
struct DocumentDrawingsTests {
    private let a = RelativePoint(x: 0.1, y: 0.1)
    private let b = RelativePoint(x: 0.2, y: 0.3)

    private func draw(_ drawings: DocumentDrawings, onPage page: Int) {
        drawings.beginLiveStroke(onPage: page, at: [a])
        drawings.extendLiveStroke(with: [b])
        drawings.commitLiveStroke()
    }

    @Test func startsOutsideDrawModeWithBlack() {
        let drawings = DocumentDrawings()
        #expect(!drawings.isDrawing)
        #expect(drawings.ink == .pen(.black))
    }


    @Test func liveStrokeIsShownUntilCommitted() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        drawings.selectInk(.pen(.orange))
        drawings.beginLiveStroke(onPage: 2, at: [a])
        drawings.extendLiveStroke(with: [b])
        #expect(drawings.liveStroke == LiveStroke(page: 2, stroke: DrawingStroke(color: .orange, points: [a, b])))
        #expect(drawings.drawing(onPage: 2).strokes.isEmpty)

        #expect(drawings.commitLiveStroke() == 2)
        #expect(drawings.liveStroke == nil)
        #expect(drawings.drawing(onPage: 2).strokes == [DrawingStroke(color: .orange, points: [a, b])])
    }

    @Test func cancelledLiveStrokeAddsNothing() {
        let drawings = DocumentDrawings()
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.cancelLiveStroke()
        #expect(drawings.commitLiveStroke() == nil)
        #expect(drawings.pages.isEmpty)
    }

    // DRAW-06 (off), NAV-04 (#297): slides change while drawing; leaving draw mode deletes
    // the drawings of every slide drawn on, including a white canvas.
    @Test func withoutSavingLeavingDrawModeDeletesEveryDrawing() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        draw(drawings, onPage: 1)
        draw(drawings, onPage: 2)
        drawings.setBackground(.white, onPage: 3)
        #expect(drawings.pages.count == 3)
        drawings.stopDrawing()
        #expect(drawings.pages.isEmpty)
    }

    // DRAW-06 (on, #32): drawings stay per page across draw mode and slide changes.
    @Test func keptDrawingsSurviveDrawMode() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        draw(drawings, onPage: 3)
        drawings.stopDrawing()
        drawings.startDrawing()
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
        #expect(drawings.drawing(onPage: 3).strokes.count == 1)
    }

    // DRAW-04 (#297): Clear removes the visible strokes; each canvas keeps its own.
    @Test func clearAndBackground() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        let onSlide = drawings.drawing(onPage: 0).strokes
        #expect(drawings.setBackground(.white, onPage: 0))
        #expect(drawings.drawing(onPage: 0) == PageDrawing(background: .white, hiddenStrokes: onSlide))
        draw(drawings, onPage: 0)
        #expect(drawings.clear(page: 0))
        #expect(drawings.drawing(onPage: 0) == PageDrawing(background: .white, hiddenStrokes: onSlide))
        #expect(drawings.setBackground(.transparent, onPage: 0))
        #expect(drawings.drawing(onPage: 0) == PageDrawing(strokes: onSlide))
        #expect(drawings.clear(page: 0))
        #expect(drawings.pages.isEmpty)
    }

    // DRAW-04, DRAW-08 (#297): strokes survive switching the canvas in both directions, and
    // undo and redo step through the switches.
    @Test func strokesSurviveTheCanvasToggleWithUndo() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        drawings.setBackground(.white, onPage: 0)
        draw(drawings, onPage: 0)
        draw(drawings, onPage: 0)
        drawings.setBackground(.transparent, onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
        #expect(drawings.drawing(onPage: 0).hiddenStrokes.count == 2)
        drawings.setBackground(.white, onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes.count == 2)

        #expect(drawings.undo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).background == .transparent)
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
        #expect(drawings.undo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).background == .white)
        #expect(drawings.drawing(onPage: 0).strokes.count == 2)
        #expect(drawings.undo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
        #expect(drawings.redo(onPage: 0))
        #expect(drawings.redo(onPage: 0))
        #expect(drawings.redo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).background == .white)
        #expect(drawings.drawing(onPage: 0).strokes.count == 2)
        #expect(drawings.drawing(onPage: 0).hiddenStrokes.count == 1)
    }

    @Test func noOpChangesRecordNoUndo() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        #expect(!drawings.clear(page: 0))
        #expect(!drawings.setBackground(.transparent, onPage: 0))
        #expect(!drawings.canUndo(onPage: 0))
    }

    // DRAW-08: strokes, clear and background change are undoable, one history per page.
    @Test func undoAndRedoPerPage() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        drawings.setBackground(.white, onPage: 0)
        draw(drawings, onPage: 1)

        #expect(drawings.undo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
        #expect(drawings.drawing(onPage: 0).background == .transparent)
        // Page 1 is untouched by undo on page 0.
        #expect(drawings.drawing(onPage: 1).strokes.count == 1)

        #expect(drawings.undo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).isEmpty)
        #expect(!drawings.undo(onPage: 0))

        #expect(drawings.redo(onPage: 0))
        #expect(drawings.redo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).background == .white)
        #expect(drawings.drawing(onPage: 0).strokes.isEmpty)
        #expect(drawings.drawing(onPage: 0).hiddenStrokes.count == 1)
        #expect(!drawings.canRedo(onPage: 0))
    }

    // DRAW-08 (#238): with "Save drawings" slides change in draw mode. Undo on the visible
    // slide never reaches back into another slide's history, and that history is still
    // there when the presenter comes back.
    @Test func undoStopsAtTheVisiblePagesOwnHistory() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        draw(drawings, onPage: 1)

        #expect(drawings.undo(onPage: 1))
        #expect(!drawings.canUndo(onPage: 1))
        #expect(!drawings.undo(onPage: 1))
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
        // A slide without changes in this draw session has nothing to undo or redo.
        #expect(!drawings.canUndo(onPage: 2))
        #expect(!drawings.canRedo(onPage: 2))

        // Back on the first slide: its own undo, and the second slide keeps its redo.
        #expect(drawings.canUndo(onPage: 0))
        #expect(!drawings.canRedo(onPage: 0))
        #expect(drawings.undo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).isEmpty)
        #expect(drawings.canRedo(onPage: 1))
        #expect(drawings.redo(onPage: 1))
        #expect(drawings.drawing(onPage: 1).strokes.count == 1)
        #expect(drawings.drawing(onPage: 0).isEmpty)
    }

    // DRAW-08: the Edit menu names the step of the visible slide ("Undo Clear Drawings").
    @Test func undoAndRedoNameTheChangeOfTheirPage() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        #expect(drawings.undoChange(onPage: 0) == nil)
        #expect(drawings.redoChange(onPage: 0) == nil)

        draw(drawings, onPage: 0)
        drawings.clear(page: 0)
        drawings.setBackground(.white, onPage: 1)
        #expect(drawings.undoChange(onPage: 0) == .clear)
        #expect(drawings.undoChange(onPage: 1) == .background)

        drawings.undo(onPage: 0)
        #expect(drawings.undoChange(onPage: 0) == .stroke)
        #expect(drawings.redoChange(onPage: 0) == .clear)
        #expect(drawings.redoChange(onPage: 1) == nil)

        drawings.redo(onPage: 0)
        #expect(drawings.undoChange(onPage: 0) == .clear)
        #expect(drawings.redoChange(onPage: 0) == nil)

        drawings.replaceStrokes([DrawingStroke(color: .black, points: [a, b])], onPage: 1)
        #expect(drawings.undoChange(onPage: 1) == .stroke)
    }

    @Test func newChangeDropsRedo() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        drawings.undo(onPage: 0)
        #expect(drawings.canRedo(onPage: 0))
        draw(drawings, onPage: 0)
        #expect(!drawings.canRedo(onPage: 0))
    }

    // DRAW-08: the undo history ends with draw mode.
    @Test func leavingDrawModeClearsUndo() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        drawings.stopDrawing()
        #expect(!drawings.canUndo(onPage: 0))
        #expect(drawings.drawing(onPage: 0).strokes.count == 1)
    }

    // PencilKit reports all strokes of the page when a stroke ends.
    @Test func replacingStrokesEndsTheLiveStrokeAndIsUndoable() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        drawings.beginLiveStroke(onPage: 0, at: [a])
        let reported = [DrawingStroke(color: .black, points: [a, b])]
        #expect(drawings.replaceStrokes(reported, onPage: 0))
        #expect(drawings.liveStroke == nil)
        #expect(!drawings.replaceStrokes(reported, onPage: 0))
        drawings.undo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).isEmpty)
    }

    // DRAW-11: switch to the previously used color.
    @Test func previousColor() {
        let drawings = DocumentDrawings()
        drawings.switchToPreviousInk()
        #expect(drawings.ink == .pen(.black))
        drawings.selectInk(.pen(.green))
        drawings.selectInk(.pen(.green))
        #expect(drawings.previousInk == .pen(.black))
        drawings.switchToPreviousInk()
        #expect(drawings.ink == .pen(.black))
        drawings.switchToPreviousInk()
        #expect(drawings.ink == .pen(.green))
    }

    // DOC-08, DRAW-07: drawings of pages a shorter deck no longer has are kept, like the
    // notes, so they come back when the pages do; their history and live stroke end.
    @Test func shorterDeckKeepsDrawingsOfRemovedPages() {
        let drawings = DocumentDrawings()
        drawings.keepsDrawings = true
        drawings.startDrawing()
        draw(drawings, onPage: 0)
        draw(drawings, onPage: 4)
        drawings.beginLiveStroke(onPage: 4, at: [a])
        drawings.pageCountChanged(to: 3)
        #expect(Set(drawings.pages.keys) == [0, 4])
        #expect(drawings.liveStroke == nil)
        #expect(!drawings.canUndo(onPage: 4))
    }

    // DRAW-06: without "Save drawings" no drawing outlives draw mode, also not one on a page
    // the reload removed (the page is clamped, so ending draw mode clears another page).
    @Test func shorterDeckDropsRemovedPagesWithoutSaving() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        draw(drawings, onPage: 4)
        drawings.pageCountChanged(to: 3)
        drawings.stopDrawing()
        #expect(drawings.pages.isEmpty)
    }
}

/// The line width follows the slide width (DRAW-02).
@Suite
struct LineWidthTests {
    @Test(arguments: [
        // An iPhone slide, a Mac presenter slot, a 1920 pt audience slide.
        (slideWidth: 345.0, expected: 1.0),
        (slideWidth: 800.0, expected: 2.0),
        (slideWidth: 1920.0, expected: 4.8),
    ])
    func isAFourHundredthOfTheSlide(slideWidth: Double, expected: Double) {
        #expect(abs(PageDrawing.lineWidth(slideWidth: slideWidth) - expected) < 0.000_001)
    }

    @Test func neverGoesBelowOnePoint() {
        #expect(PageDrawing.lineWidth(slideWidth: 120) == 1)
        #expect(PageDrawing.lineWidth(slideWidth: 0) == 1)
        #expect(PageDrawing.lineWidth(slideWidth: 400) == 1)
        #expect(PageDrawing.lineWidth(slideWidth: 401) > 1)
    }

    @Test func keepsItsShareOfTheSlideAboveTheMinimum() {
        for width in [500.0, 1024, 2732, 3840] {
            #expect(abs(PageDrawing.lineWidth(slideWidth: width) / width - 1.0 / 400) < 0.000_001)
        }
    }

    /// Zoom multiplies the width of the unzoomed slide, like the rest of the slide (PRE-03).
    @Test func zoomScalesTheUnzoomedWidth() {
        let zoom = SlideZoom(scale: 2, origin: .zero)
        #expect(PageDrawing.lineWidth(slideWidth: 800) * zoom.scale == 4)
        #expect(PageDrawing.lineWidth(slideWidth: 200) * zoom.scale == 2)
    }
}
