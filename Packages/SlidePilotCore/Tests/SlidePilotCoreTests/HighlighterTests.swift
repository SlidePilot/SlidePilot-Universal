import Foundation
import SlidePilotCore
import Testing

private let a = RelativePoint(x: 0.1, y: 0.2)
private let b = RelativePoint(x: 0.3, y: 0.4)

private let pen = DrawingStroke(color: .blue, points: [a, b])
private let highlight = DrawingStroke(ink: .highlighter, points: [a, b])

/// The stored page and stroke of app versions before the highlighter: they read `color` and
/// `points` only and write back what they read.
private struct LegacyDrawings: Codable {
    struct Page: Codable {
        var page: Int
        var background: String
        var strokes: [Stroke]
        var hiddenStrokes: [Stroke]?
    }

    struct Stroke: Codable {
        var color: [Double]
        var points: [Double]
    }

    var format: String
    var pages: [Page]
}

/// #300: the highlighter as a tool of a stroke and as an entry of the color list.
@Suite
@MainActor
struct HighlighterTests {
    // MARK: Model

    @Test func theListHasTheSixPensAndTheHighlighter() {
        #expect(DrawingInk.choices == StrokeColor.presets.map(DrawingInk.pen) + [.highlighter])
        #expect(DrawingInk.highlighter.tool == .highlighter)
        #expect(DrawingInk.highlighter.color == .highlighter)
        #expect(DrawingInk.pen(.green).tool == .pen)
        // The highlighter's yellow is none of the pen colors.
        #expect(StrokeColor.highlighter.matchingPreset() == nil)
    }

    @Test func aStrokeIsAPenStrokeUnlessSaidOtherwise() {
        #expect(DrawingStroke(color: .black).tool == .pen)
        #expect(highlight.tool == .highlighter)
        #expect(highlight.color == .highlighter)
    }

    @Test func theHighlighterIsWideAndTranslucent() {
        #expect(StrokeTool.pen.opacity == 1)
        #expect(StrokeTool.highlighter.opacity == 0.4)
        #expect(PageDrawing.lineWidth(of: .pen, slideWidth: 1200) == 3)
        #expect(PageDrawing.lineWidth(of: .highlighter, slideWidth: 1200) == 40)
        // No minimum: on a thumbnail the highlighter keeps its share of the slide.
        #expect(PageDrawing.lineWidth(of: .highlighter, slideWidth: 150) == 5)
        #expect(PageDrawing.lineWidth(of: .pen, slideWidth: 150) == 1)
    }

    @Test func highlighterStrokesLieBelowPenStrokes() {
        let secondPen = DrawingStroke(color: .orange, points: [b])
        let secondHighlight = DrawingStroke(ink: .highlighter, points: [b])
        #expect(DrawingStroke.stacked([pen, highlight, secondPen, secondHighlight]) == [highlight, secondHighlight, pen, secondPen])
        // Strokes in progress are on top within their tool.
        let liveHighlight = DrawingStroke(ink: .highlighter, points: [a])
        let livePen = DrawingStroke(color: .green, points: [a])
        #expect(DrawingStroke.stacked([pen, highlight], live: [livePen, liveHighlight]) == [highlight, liveHighlight, pen, livePen])
    }

    // MARK: Choosing and drawing

    @Test func choosingTheHighlighterDrawsHighlighterStrokes() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        drawings.selectInk(.highlighter)
        drawings.beginLiveStroke(onPage: 0, at: [a])
        #expect(drawings.liveStroke?.stroke.tool == .highlighter)
        drawings.extendLiveStroke(with: [b])
        drawings.commitLiveStroke()
        drawings.selectInk(.pen(.blue))
        drawings.beginLiveStroke(onPage: 0, at: [a])
        drawings.extendLiveStroke(with: [b])
        drawings.commitLiveStroke()
        // The model keeps the drawing order, so undo takes back the latest stroke.
        #expect(drawings.drawing(onPage: 0).strokes == [highlight, pen])
    }

    // DRAW-11: "switch to last used" switches between pen and highlighter.
    @Test func switchingToThePreviousEntryTogglesPenAndHighlighter() {
        let drawings = DocumentDrawings()
        drawings.selectInk(.pen(.magenta))
        drawings.selectInk(.highlighter)
        drawings.switchToPreviousInk()
        #expect(drawings.ink == .pen(.magenta))
        drawings.switchToPreviousInk()
        #expect(drawings.ink == .highlighter)
    }

    @Test func undoRedoAndClearKeepTheTool() {
        let drawings = DocumentDrawings()
        drawings.startDrawing()
        drawings.selectInk(.highlighter)
        drawings.beginLiveStroke(onPage: 0, at: [a, b])
        drawings.commitLiveStroke()
        drawings.undo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).isEmpty)
        drawings.redo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes == [highlight])
        drawings.clear(page: 0)
        #expect(drawings.drawing(onPage: 0).isEmpty)
        drawings.undo(onPage: 0)
        #expect(drawings.drawing(onPage: 0).strokes == [highlight])
    }

    // MARK: Stored form (DRAW-07, ADR 0012)

    @Test func companionDrawingsRoundTrip() throws {
        let drawings = CompanionDrawings(pages: [
            0: PageDrawing(strokes: [highlight, pen], background: .white, hiddenStrokes: [highlight]),
        ])
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "talk.pdf", pageCount: 5),
            lastOpened: Date(timeIntervalSince1970: 0), drawings: drawings
        )
        let decoded = try CompanionFileFormat.decode(CompanionFileFormat.encode(entry))
        #expect(decoded.entry.drawings == drawings)
        #expect(decoded.formatVersion == 1)
    }

    // A highlighter stroke is in the stroke list with a transparent color and a tool field;
    // a pen stroke is stored as before, without the field.
    @Test func aHighlighterStrokeIsStoredTransparentWithItsTool() throws {
        let drawings = CompanionDrawings(pages: [0: PageDrawing(strokes: [pen, highlight])])
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(drawings)) as? [String: Any])
        let strokes = try #require((json["pages"] as? [[String: Any]])?.first?["strokes"] as? [[String: Any]])
        #expect(strokes[0]["tool"] == nil)
        #expect(strokes[0]["color"] as? [Double] == [0.07, 0.55, 0.82, 1])
        #expect(strokes[1]["tool"] as? String == "highlighter")
        #expect(strokes[1]["color"] as? [Double] == [1, 0.9, 0, 0])
    }

    // An earlier version reads color and points, draws the transparent stroke invisibly and
    // writes it back without the tool field. The stroke is still a highlighter stroke then.
    @Test func aStrokeSavedByAnEarlierVersionIsStillAHighlighterStroke() throws {
        let drawings = CompanionDrawings(pages: [
            0: PageDrawing(strokes: [pen, highlight], hiddenStrokes: [highlight]),
        ])
        let legacy = try JSONDecoder().decode(LegacyDrawings.self, from: JSONEncoder().encode(drawings))
        #expect(legacy.pages[0].strokes.count == 2)
        #expect(legacy.pages[0].strokes[1].color[3] == 0)
        let back = try JSONDecoder().decode(CompanionDrawings.self, from: JSONEncoder().encode(legacy))
        #expect(back == drawings)
    }

    @Test func aFileWithoutToolsReadsAsPenStrokes() throws {
        let json = #"{"format":"relative-strokes","pages":[{"page":0,"background":"transparent","strokes":[{"color":[0.07,0.55,0.82,1],"points":[0.1,0.2,0.3,0.4]}]}]}"#
        let decoded = try JSONDecoder().decode(CompanionDrawings.self, from: Data(json.utf8))
        #expect(decoded.pages[0]?.strokes == [pen])
    }

    // A tool of a later version does not make the drawings unreadable.
    @Test func anUnknownToolReadsAsAPenStroke() throws {
        let json = #"{"format":"relative-strokes","pages":[{"page":0,"background":"transparent","strokes":[{"color":[0.07,0.55,0.82,1],"points":[0.1,0.2,0.3,0.4],"tool":"brush"}]}]}"#
        let decoded = try JSONDecoder().decode(CompanionDrawings.self, from: Data(json.utf8))
        #expect(decoded.pages[0]?.strokes == [pen])
    }

    // The drawing sent to a remote uses the same form (REM-04).
    @Test func pageDrawingRoundTripsThroughCodable() throws {
        let drawing = PageDrawing(strokes: [highlight, pen], background: .white, hiddenStrokes: [highlight])
        let data = try JSONEncoder().encode(drawing)
        #expect(try JSONDecoder().decode(PageDrawing.self, from: data) == drawing)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strokes = try #require(json["strokes"] as? [[String: Any]])
        #expect((strokes[0]["color"] as? [String: Any])?["alpha"] as? Double == 0)
        #expect(strokes[0]["tool"] as? String == "highlighter")
        #expect(strokes[1]["tool"] == nil)
    }

    @Test func slidePilotFilesKeepHighlighterStrokes() throws {
        let drawings = CompanionDrawings(pages: [1: PageDrawing(strokes: [highlight, pen])])
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "talk.pdf", pageCount: 3),
            lastOpened: Date(timeIntervalSince1970: 0), drawings: drawings
        )
        let file = SlidePilotFile(entry: entry, exportedAt: Date(timeIntervalSince1970: 2_000))
        #expect(try SlidePilotFileFormat.decode(SlidePilotFileFormat.encode(file)).drawings == drawings)
    }
}
