import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

@Suite("Remote controller state: drawing (REM-08, ADR 0024)")
struct ControllerDrawingTests {
    let deckA = PresentationSummary(id: PresentationID(), title: "Talk A", slideCount: 5)
    let deckB = PresentationSummary(id: PresentationID(), title: "Talk B", slideCount: 3)
    let points = [RelativePoint(x: 0.1, y: 0.1)]
    let more = [RelativePoint(x: 0.2, y: 0.3)]
    let hostDrawing = PageDrawing(strokes: [DrawingStroke(color: .blue, points: [RelativePoint(x: 0.5, y: 0.5)])], background: .white)

    func status(_ deck: PresentationSummary, slide: Int = 0) -> HostMessage {
        .status(PresentationStatus(presentationID: deck.id, slideIndex: slide, slideCount: deck.slideCount, curtain: .none, notesRTF: nil))
    }

    func images(_ deck: PresentationSummary, slide: Int = 0) -> HostMessage {
        let image = EncodedImage(format: .jpeg, pixelWidth: 1, pixelHeight: 1, data: Data([1]))
        return .slideImages(SlideImages(presentationID: deck.id, slideIndex: slide, current: image, next: nil, notes: nil))
    }

    func drawing(_ revision: Int, pages: [RemotePageDrawing] = [], settled: UInt32? = nil, deck: PresentationSummary? = nil) -> HostMessage {
        .drawing((deck ?? deckA).id, RemoteDrawingUpdate(revision: revision, pages: pages, settledStrokeID: settled))
    }

    /// Deck A selected; with `hostDraws` the host sent its drawing.
    func selectedState(hostDraws: Bool = true, isDrawing: Bool = false) -> RemoteControllerState {
        var state = RemoteControllerState(features: ControllerFeatures(vectorDrawings: true))
        state.connectionVerified()
        _ = state.receive(.presentations([deckA, deckB]))
        _ = state.select(deckA.id)
        _ = state.receive(status(deckA))
        if hostDraws { _ = state.receive(drawing(1)) }
        if isDrawing { _ = state.draw(.startDrawing) }
        return state
    }

    @Test func selectingTellsTheFeatures() {
        var state = selectedState()
        let size = PixelSize(width: 1, height: 1)
        #expect(state.select(deckB.id) == [.selectPresentation(deckB.id, imageSize: size, features: ControllerFeatures(vectorDrawings: true))])
        // An app that does not show drawings itself keeps quiet.
        var plain = RemoteControllerState()
        _ = plain.receive(.presentations([deckA, deckB]))
        #expect(plain.select(deckA.id) == [.selectPresentation(deckA.id, imageSize: size)])
    }

    // MARK: - Commands

    @Test func noDrawBeforeTheHostSentADrawing() {
        var state = selectedState(hostDraws: false)
        #expect(!state.canDraw)
        for command in [RemoteDrawingCommand.startDrawing, .beginStroke(page: 0, points: points, ink: .pen(.black)), .clear(page: 0), .undo(page: 0)] {
            #expect(state.draw(command).isEmpty)
        }
        #expect(!state.isDrawing)
        #expect(state.liveStrokes(onPage: 0).isEmpty)
        // Of another presentation.
        _ = state.receive(drawing(1, deck: deckB))
        #expect(!state.canDraw)
        _ = state.receive(drawing(1))
        #expect(state.canDraw)
        #expect(state.draw(.startDrawing) == [.setDrawing(true)])
    }

    @Test func commandsOnlyInDrawMode() {
        var state = selectedState()
        #expect(state.draw(.stopDrawing).isEmpty)
        #expect(state.draw(.beginStroke(page: 0, points: points, ink: .pen(.black))).isEmpty)
        #expect(state.draw(.clear(page: 0)).isEmpty)
        #expect(state.draw(.startDrawing) == [.setDrawing(true)])
        #expect(state.isDrawing)
        #expect(state.draw(.startDrawing).isEmpty)
        #expect(state.draw(.clear(page: 1)) == [.clearDrawing(page: 1)])
        #expect(state.draw(.setBackground(.white, page: 1)) == [.setCanvas(.white, page: 1)])
        #expect(state.draw(.undo(page: 1)) == [.undoDrawing(page: 1)])
        #expect(state.draw(.redo(page: 1)) == [.redoDrawing(page: 1)])
        #expect(state.draw(.clear(page: 5)).isEmpty)
        #expect(state.draw(.beginStroke(page: -1, points: points, ink: .pen(.black))).isEmpty)
        #expect(state.draw(.stopDrawing) == [.setDrawing(false)])
        #expect(!state.isDrawing)
    }

    @Test func strokesHaveIncreasingIds() {
        var state = selectedState(isDrawing: true)
        #expect(state.draw(.extendStroke(points: points)).isEmpty)
        #expect(state.draw(.endStroke(points: points)).isEmpty)
        #expect(state.draw(.cancelStroke).isEmpty)
        #expect(state.draw(.beginStroke(page: 2, points: points, ink: .pen(.green))) == [.beginStroke(RemoteStrokeStart(id: 1, page: 2, ink: .pen(.green), points: points))])
        #expect(state.draw(.extendStroke(points: [])).isEmpty)
        #expect(state.draw(.extendStroke(points: more)) == [.extendStroke(id: 1, points: RemotePoints(more))])
        #expect(state.draw(.endStroke(points: [])) == [.endStroke(id: 1, points: RemotePoints([]))])
        _ = state.draw(.beginStroke(page: 2, points: points, ink: .pen(.green)))
        #expect(state.draw(.cancelStroke) == [.cancelStroke(id: 2)])
        // Also for another presentation: the host counts per connection.
        _ = state.select(deckB.id)
        _ = state.receive(drawing(2, deck: deckB))
        _ = state.draw(.startDrawing)
        #expect(state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green))) == [.beginStroke(RemoteStrokeStart(id: 3, page: 0, ink: .pen(.green), points: points))])
    }

    // MARK: - Local echo

    @Test func ownStrokesStayUntilTheyAreSettled() {
        var state = selectedState(isDrawing: true)
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        #expect(state.liveStrokes(onPage: 0) == [DrawingStroke(color: .green, points: points)])
        _ = state.draw(.endStroke(points: more))
        let first = DrawingStroke(color: .green, points: points + more)
        #expect(state.liveStrokes(onPage: 0) == [first])
        _ = state.draw(.beginStroke(page: 0, points: more, ink: .pen(.orange)))
        let second = DrawingStroke(color: .orange, points: more)
        // Above the others' strokes, in order.
        let other = LiveStroke(page: 0, stroke: DrawingStroke(color: .black, points: points))
        _ = state.receive(.liveStrokes(deckA.id, [RemoteLiveStroke(other)]))
        #expect(state.liveStrokes(onPage: 0) == [other.stroke, first, second])
        #expect(state.liveStrokes(onPage: 1).isEmpty)
        // An update that does not settle them.
        _ = state.receive(drawing(2, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        #expect(state.liveStrokes(onPage: 0).count == 3)
        _ = state.receive(drawing(3, settled: 1))
        #expect(state.liveStrokes(onPage: 0) == [other.stroke, second])
        #expect(state.drawing(onPage: 0) == hostDrawing)
    }

    /// PencilKit shows the stroke it draws itself, but not the ended ones the host has not
    /// settled yet.
    @Test func ownStrokeInProgressCanBeLeftOut() {
        var state = selectedState(isDrawing: true)
        let other = LiveStroke(page: 0, stroke: DrawingStroke(color: .black, points: points))
        _ = state.receive(.liveStrokes(deckA.id, [RemoteLiveStroke(other)]))
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        #expect(state.liveStrokesWithoutOwn == [other])
        _ = state.draw(.endStroke(points: more))
        #expect(state.liveStrokesWithoutOwn == state.liveStrokes)
        #expect(state.liveStrokes.count == 2)
    }

    /// The input layer's own curve takes the place of the stroke in progress.
    @Test func reportedStrokesReplaceTheStrokeInProgress() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(drawing(2, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        let reported = DrawingStroke(color: .green, points: points + more)
        #expect(state.addStrokes([reported], drawnOn: .white, onPage: 0) == [
            .beginStroke(RemoteStrokeStart(id: 2, page: 0, ink: .pen(.green), points: points + more)),
            .endStroke(id: 2, points: RemotePoints([])),
        ])
        #expect(state.liveStrokes(onPage: 0) == [reported])
        // Late touches of the replaced stroke do nothing.
        #expect(state.draw(.extendStroke(points: more)).isEmpty)
        #expect(state.draw(.cancelStroke).isEmpty)
        #expect(state.liveStrokes(onPage: 0) == [reported])
    }

    @Test func reportedStrokesNeedTheirCanvas() {
        var state = selectedState(isDrawing: true)
        let stroke = DrawingStroke(color: .green, points: points)
        _ = state.receive(drawing(2, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        #expect(state.addStrokes([stroke], drawnOn: .transparent, onPage: 0).isEmpty)
        // The host left the page while the stroke was drawn: it still belongs there.
        #expect(state.addStrokes([stroke], drawnOn: .white, onPage: 3).count == 2)
        _ = state.draw(.stopDrawing)
        #expect(state.addStrokes([stroke], drawnOn: .white, onPage: 0).isEmpty)
    }

    @Test func aStrokeTheHostDroppedEndsHereToo() {
        var state = selectedState(isDrawing: true)
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        _ = state.receive(drawing(2, settled: 1))
        #expect(state.liveStrokes(onPage: 0).isEmpty)
        #expect(state.draw(.extendStroke(points: more)).isEmpty)
        #expect(state.draw(.endStroke(points: more)).isEmpty)
    }

    @Test func onlyTheStrokeInProgressIsCancelled() {
        var state = selectedState(isDrawing: true)
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        _ = state.draw(.endStroke(points: []))
        _ = state.draw(.beginStroke(page: 0, points: more, ink: .pen(.green)))
        _ = state.draw(.beginStroke(page: 0, points: more, ink: .pen(.orange)))
        #expect(state.liveStrokes(onPage: 0).map(\.color) == [.green, .orange])
        _ = state.draw(.stopDrawing)
        #expect(state.liveStrokes(onPage: 0).map(\.color) == [.green])
        _ = state.draw(.startDrawing)
        #expect(state.draw(.cancelStroke).isEmpty)
    }

    // MARK: - Host drawing

    @Test func pagesAndUndoFollowTheHost() {
        var state = selectedState()
        _ = state.receive(drawing(2, pages: [
            RemotePageDrawing(page: 0, drawing: hostDrawing, undo: .background, redo: .clear), RemotePageDrawing(page: 1, drawing: PageDrawing()),
        ]))
        #expect(state.drawing(onPage: 0) == hostDrawing)
        #expect(state.undoChange(onPage: 0) == .background)
        #expect(state.redoChange(onPage: 0) == .clear)
        #expect(state.undoChange(onPage: 1) == nil)
        // Only one page changed; the other one stays.
        _ = state.receive(drawing(3, pages: [RemotePageDrawing(page: 1, drawing: hostDrawing)]))
        #expect(state.drawing(onPage: 0) == hostDrawing)
        #expect(state.drawing(onPage: 1) == hostDrawing)
    }

    @Test func staleRevisionsAreDropped() {
        var state = selectedState()
        _ = state.receive(drawing(5, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        _ = state.receive(drawing(5, pages: [RemotePageDrawing(page: 0, drawing: PageDrawing())]))
        _ = state.receive(drawing(4, pages: [RemotePageDrawing(page: 0, drawing: PageDrawing())]))
        #expect(state.drawing(onPage: 0) == hostDrawing)
    }

    /// The new slide's images arrive after its drawing; until then the old slide is shown.
    @Test func theOldSlideKeepsItsDrawingUntilTheNewImagesArrive() {
        var state = selectedState()
        _ = state.receive(images(deckA))
        _ = state.receive(drawing(2, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        _ = state.receive(status(deckA, slide: 3))
        _ = state.receive(drawing(3, pages: [RemotePageDrawing(page: 3, drawing: hostDrawing)]))
        #expect(state.drawing(onPage: 0) == hostDrawing)
        _ = state.receive(images(deckA, slide: 3))
        _ = state.receive(drawing(4))
        #expect(state.drawing(onPage: 0).isEmpty)
        #expect(state.drawing(onPage: 3) == hostDrawing)
    }

    @Test func malformedUpdatesAreDropped() throws {
        var state = selectedState()
        let id = deckA.id.rawValue.uuidString
        func receive(_ drawing: String) throws {
            let json = #"{"type":"drawing","payload":{"presentationID":"\#(id)","drawing":\#(drawing)}}"#
            _ = state.receive(try #require(try HostMessage.fromWire(Data(json.utf8))))
        }
        _ = state.receive(drawing(2, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        try receive(#"{"revision":3,"pages":[{"page":0,"background":"transparent","strokes":[{"color":[0,0,0],"points":[1]}]}]}"#)
        try receive(#"{"revision":3,"pages":[{"page":0,"background":"transparent","strokes":[]},{"page":5,"background":"white","strokes":[]}]}"#)
        try receive(#"{"revision":3,"pages":[],"section":{"x":0,"y":0,"width":0,"height":1}}"#)
        #expect(state.drawing(onPage: 0) == hostDrawing)
        #expect(state.slideSection == .fullPage)
        try receive(#"{"revision":3,"pages":[],"section":{"x":50000,"y":0,"width":50000,"height":100000}}"#)
        #expect(state.slideSection == RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1))

        let live = #"{"type":"liveStrokes","payload":{"presentationID":"\#(id)","strokes":[{"page":0,"color":[0,0,0],"points":[1,2,3]}]}}"#
        _ = state.receive(try #require(try HostMessage.fromWire(Data(live.utf8))))
        #expect(state.liveStrokes(onPage: 0).isEmpty)
    }

    // MARK: - Leaving

    @Test func goingBackToTheListStopsDrawing() {
        var state = selectedState(isDrawing: true)
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        #expect(state.deselect() == [.pointerFinished, .setDrawing(false)])
        #expect(!state.canDraw)
        #expect(!state.isDrawing)
        #expect(state.liveStrokes(onPage: 0).isEmpty)
        #expect(state.deselect().isEmpty)
    }

    @Test func aClosedPresentationOrAnotherSelectionEndsDrawing() {
        var closed = selectedState(isDrawing: true)
        _ = closed.receive(.presentationClosed(deckA.id))
        #expect(!closed.canDraw && !closed.isDrawing)
        var other = selectedState(isDrawing: true)
        _ = other.select(deckB.id)
        #expect(!other.canDraw && !other.isDrawing)
    }

    @Test func aLostConnectionEndsDrawModeButKeepsTheDrawing() {
        var state = selectedState(isDrawing: true)
        let live = LiveStroke(page: 0, stroke: DrawingStroke(color: .black, points: points))
        _ = state.receive(drawing(2, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        _ = state.receive(.liveStrokes(deckA.id, [RemoteLiveStroke(live)]))
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        _ = state.draw(.endStroke(points: []))
        state.connectionLost()
        #expect(!state.isDrawing)
        #expect(state.liveStrokes.isEmpty)
        #expect(state.canDraw)
        #expect(state.drawing(onPage: 0) == hostDrawing)
    }

    /// A new connection starts over: the host stopped this controller, and its revisions and
    /// the stroke ids begin again.
    @Test func reconnectingStartsOver() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(drawing(9, pages: [RemotePageDrawing(page: 0, drawing: hostDrawing)]))
        _ = state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green)))
        state.connectionVerified()
        #expect(!state.canDraw && !state.isDrawing)
        _ = state.receive(.presentations([deckA, deckB]))
        #expect(state.selection == deckA.id)
        _ = state.receive(status(deckA))
        _ = state.receive(drawing(1))
        #expect(state.canDraw)
        #expect(state.drawing(onPage: 0).isEmpty)
        #expect(state.liveStrokes(onPage: 0).isEmpty)
        _ = state.draw(.startDrawing)
        #expect(state.draw(.beginStroke(page: 0, points: points, ink: .pen(.green))) == [.beginStroke(RemoteStrokeStart(id: 1, page: 0, ink: .pen(.green), points: points))])
    }
}
