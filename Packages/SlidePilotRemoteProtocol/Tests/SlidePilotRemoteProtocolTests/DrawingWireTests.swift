import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

@Suite("Remote drawing on the wire (REM-08, ADR 0024)")
struct DrawingWireTests {
    private static let deck = PresentationID()
    private static let points = [RelativePoint(x: 0.1, y: 0.25), RelativePoint(x: 0.5, y: 1)]
    private static let page = RemotePageDrawing(
        page: 3, drawing: PageDrawing(strokes: [DrawingStroke(color: .blue, points: points)], background: .white),
        undo: .clear, redo: .background
    )

    static let hostMessages: [HostMessage] = [
        .drawing(deck, RemoteDrawingUpdate(
            revision: 7, pages: [page, RemotePageDrawing(page: 4, drawing: PageDrawing())], settledStrokeID: 12,
            section: RemoteSection(RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1))
        )),
        .drawing(deck, RemoteDrawingUpdate(revision: 8, pages: [], settledStrokeID: 13)),
        .liveStrokes(deck, [RemoteLiveStroke(LiveStroke(page: 3, stroke: DrawingStroke(color: .orange, points: points)))]),
        .liveStrokes(deck, []),
    ]

    static let controllerMessages: [ControllerMessage] = [
        .selectPresentation(deck, imageSize: PixelSize(width: 800, height: 600), features: ControllerFeatures(vectorDrawings: true)),
        .setDrawing(true),
        .setDrawing(false),
        .beginStroke(RemoteStrokeStart(id: 1, page: 3, ink: .pen(.green), points: points)),
        .extendStroke(id: 1, points: RemotePoints(points)),
        .endStroke(id: 1, points: RemotePoints([])),
        .cancelStroke(id: .max),
        .clearDrawing(page: 3),
        .setCanvas(.white, page: 3),
        .setCanvas(.transparent, page: 0),
        .undoDrawing(page: 3),
        .redoDrawing(page: 3),
    ]

    @Test(arguments: hostMessages)
    func hostMessageRoundTrips(_ message: HostMessage) throws {
        #expect(try HostMessage.fromWire(message.wireData()) == message)
    }

    @Test(arguments: controllerMessages)
    func controllerMessageRoundTrips(_ message: ControllerMessage) throws {
        #expect(try ControllerMessage.fromWire(message.wireData()) == message)
    }

    /// The field names are the protocol: other versions read them.
    @Test func fieldNames() throws {
        let id = Self.deck.rawValue.uuidString
        let begin = #"{"type":"beginStroke","payload":{"id":1,"page":3,"color":[0.18,0.76,0.12],"points":[10000,25000,50000,100000]}}"#
        #expect(try ControllerMessage.fromWire(Data(begin.utf8)) != nil)
        guard case .beginStroke(let start)? = try ControllerMessage.fromWire(Data(begin.utf8)) else { return }
        #expect(start.color.strokeColor == .green)
        #expect(start.points.relativePoints == Self.points)
        #expect(try ControllerMessage.fromWire(Data(#"{"type":"endStroke","payload":{"id":1,"points":[]}}"#.utf8)) == .endStroke(id: 1, points: RemotePoints([])))
        #expect(try ControllerMessage.fromWire(Data(#"{"type":"cancelStroke","payload":{"id":1}}"#.utf8)) == .cancelStroke(id: 1))
        #expect(try ControllerMessage.fromWire(Data(#"{"type":"clearDrawing","payload":{"page":2}}"#.utf8)) == .clearDrawing(page: 2))
        #expect(try ControllerMessage.fromWire(Data(#"{"type":"setCanvas","payload":{"canvas":"white","page":2}}"#.utf8)) == .setCanvas(.white, page: 2))

        let drawing = #"{"type":"drawing","payload":{"presentationID":"\#(id)","drawing":{"revision":2,"settledStrokeID":5,"section":{"x":0,"y":0,"width":50000,"height":100000},"pages":[{"page":1,"background":"white","strokes":[{"color":[0,0,0,1],"points":[1,2]}],"undo":"stroke"}]}}}"#
        let expected = RemotePageDrawing(
            page: 1,
            drawing: PageDrawing(strokes: [DrawingStroke(color: .black, points: [RelativePoint(x: 0.00001, y: 0.00002)])], background: .white),
            undo: .stroke
        )
        #expect(try HostMessage.fromWire(Data(drawing.utf8)) == .drawing(Self.deck, RemoteDrawingUpdate(
            revision: 2, pages: [expected], settledStrokeID: 5, section: RemoteSection(RelativeRect(x: 0, y: 0, width: 0.5, height: 1))
        )))
        let live = #"{"type":"liveStrokes","payload":{"presentationID":"\#(id)","strokes":[{"page":1,"color":[0,0,0],"points":[1,2]}]}}"#
        guard case .liveStrokes(Self.deck, let strokes)? = try HostMessage.fromWire(Data(live.utf8)) else {
            Issue.record("no strokes")
            return
        }
        #expect(strokes.first?.liveStroke?.stroke.color == .black)
    }

    // MARK: Values of newer peers

    @Test func unknownCanvasSkipsTheMessage() throws {
        #expect(try ControllerMessage.fromWire(Data(#"{"type":"setCanvas","payload":{"canvas":"grid","page":2}}"#.utf8)) == nil)
        let id = Self.deck.rawValue.uuidString
        let drawing = #"{"type":"drawing","payload":{"presentationID":"\#(id)","drawing":{"revision":2,"pages":[{"page":1,"background":"grid","strokes":[]}]}}}"#
        #expect(try HostMessage.fromWire(Data(drawing.utf8)) == nil)
    }

    @Test func unknownChangeReadsAsStroke() throws {
        let id = Self.deck.rawValue.uuidString
        let drawing = #"{"type":"drawing","payload":{"presentationID":"\#(id)","drawing":{"revision":2,"pages":[{"page":1,"background":"white","strokes":[],"undo":"shape","redo":"clear"}]}}}"#
        guard case .drawing(_, let update)? = try HostMessage.fromWire(Data(drawing.utf8)) else {
            Issue.record("no drawing")
            return
        }
        #expect(update.pages.first?.undo == .stroke)
        #expect(update.pages.first?.redo == .clear)
    }

    // MARK: Points and colors

    @Test func pointsHaveThePrecisionOfTheCompanionFile() {
        #expect(RemotePoints([RelativePoint(x: 0.123456, y: 0.999999)]).values == [12346, 100_000])
    }

    /// Like in the host's own drawing: a stroke that leaves the slide and comes back must not
    /// run along its edge.
    @Test func pointsOutsideThePageAreKept() {
        let points = [RelativePoint(x: -0.2, y: 0.5), RelativePoint(x: 1.5, y: -3)]
        #expect(RemotePoints(points).relativePoints == points)
    }

    @Test(arguments: [[1], [1, 2, 3], [0, 100_000_000], [Int.min, 0], [0, Int.max]])
    func malformedPointsAreRecognized(_ values: [Int]) throws {
        let decoded = try JSONDecoder().decode(RemotePoints.self, from: JSONEncoder().encode(values))
        #expect(decoded.relativePoints == nil)
    }

    @Test func pointsWithoutAPositionNeverTrap() {
        let points = [
            RelativePoint(x: .nan, y: 0), RelativePoint(x: 0, y: .infinity), RelativePoint(x: 1e300, y: -1e300), RelativePoint(x: 0.5, y: 0.5),
        ]
        #expect(RemotePoints(points).relativePoints == [RelativePoint(x: 21, y: -20), RelativePoint(x: 0.5, y: 0.5)])
    }

    @Test func colorsAreLimitedAndNeedThreeOrFourComponents() throws {
        func color(_ json: String) throws -> StrokeColor? {
            try JSONDecoder().decode(RemoteColor.self, from: Data(json.utf8)).strokeColor
        }
        #expect(try color("[1,2,-1]") == StrokeColor(red: 1, green: 1, blue: 0))
        #expect(try color("[0,0,0,0.5]") == StrokeColor(red: 0, green: 0, blue: 0, alpha: 0.5))
        #expect(try color("[0,0]") == nil)
        #expect(try color("[0,0,0,1,1]") == nil)
    }

    @Test func sectionMustBePartOfThePage() throws {
        #expect(RemoteSection(.fullPage) == nil)
        let half = RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1)
        #expect(RemoteSection(half)?.relativeRect == half)
        let huge = try JSONDecoder().decode(RemoteSection.self, from: Data(#"{"x":\#(Int.max),"y":0,"width":\#(Int.max),"height":1}"#.utf8))
        #expect(huge.relativeRect == nil)
    }

    /// Edges between two units: a section that ends with the page still does after rounding.
    @Test(arguments: 1..<997)
    func roundedSectionStaysInsideThePage(step: Int) throws {
        let edge = Double(step) / 997
        let right = try #require(RemoteSection(RelativeRect(x: edge, y: 0, width: 1 - edge, height: 1)))
        #expect(right.x + right.width == 100_000)
        let bottom = try #require(RemoteSection(RelativeRect(x: 0, y: edge, width: 1, height: 1 - edge)))
        #expect(bottom.y + bottom.height == 100_000)
        #expect(right.relativeRect != nil && bottom.relativeRect != nil)
    }

    /// Both values end in half a unit; rounded on their own they add up to one unit too much.
    @Test func roundedSectionNeverExceedsThePage() throws {
        let section = try #require(RemoteSection(RelativeRect(x: 0.333335, y: 0, width: 0.666665, height: 1)))
        #expect(section.x + section.width == 100_000)
    }

    // MARK: Size

    /// ADR 0024 estimates about 270 KB for a heavily annotated page and 20 KB for a typical
    /// one. Handwriting stays inside the page, so nearly every coordinate has five digits.
    @Test(arguments: [(strokes: 150, points: 150, kilobytes: 230.0...290.0), (strokes: 20, points: 80, kilobytes: 15.0...25.0)])
    func sizeOfAnAnnotatedPage(strokes: Int, points: Int, kilobytes: ClosedRange<Double>) throws {
        let drawing = PageDrawing(strokes: (0..<strokes).map { stroke in
            DrawingStroke(color: .magenta, points: (0..<points).map { point in
                let angle = Double(point) / 9
                return RelativePoint(
                    x: 0.1 + 0.05 * Double(stroke % 15) + 0.02 * cos(angle) + 0.0007 * Double(point % 7),
                    y: 0.1 + 0.08 * Double(stroke / 15) + 0.03 * sin(angle)
                )
            })
        })
        let update = RemoteDrawingUpdate(revision: 1, pages: [RemotePageDrawing(page: 0, drawing: drawing, undo: .stroke)])
        let size = Double(try HostMessage.drawing(Self.deck, update).wireData().count) / 1000
        #expect(kilobytes.contains(size), "\(size) KB")
    }

    // MARK: Highlighter (#300)

    /// A highlighter stroke travels as a fully transparent color, in finished strokes, strokes
    /// in progress and a controller's stroke start.
    @Test func highlighterStrokesKeepTheirTool() throws {
        let highlight = DrawingStroke(ink: .highlighter, points: Self.points)
        let pen = DrawingStroke(color: .blue, points: Self.points)
        #expect(RemoteStroke(highlight).drawingStroke == highlight)
        #expect(RemoteStroke(pen).drawingStroke == pen)
        #expect(RemoteLiveStroke(LiveStroke(page: 1, stroke: highlight)).liveStroke == LiveStroke(page: 1, stroke: highlight))
        let start = RemoteStrokeStart(id: 1, page: 0, ink: .highlighter, points: Self.points)
        let color = try #require(start.color.strokeColor)
        #expect(color.alpha == 0)
        #expect(DrawingInk(storedColor: color) == .highlighter)
        #expect(DrawingInk(storedColor: .green) == .pen(.green))
    }
}
