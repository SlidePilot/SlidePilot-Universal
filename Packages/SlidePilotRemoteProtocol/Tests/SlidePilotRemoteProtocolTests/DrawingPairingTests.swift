import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

/// The JSON a peer of version 2.2 writes, and what it can read (ADR 0017, ADR 0024).
@Suite("Remote drawing between old and new versions (REM-08)")
struct DrawingCompatibilityTests {
    let deck = PresentationID()
    var id: String { deck.rawValue.uuidString }

    /// The messages 2.2 knows; it skips every other type.
    static let oldHostMessageTypes: Set = ["presentations", "status", "slideImages", "presentationClosed", "trustRemoved", "time", "zoom"]

    /// `selectPresentation` as 2.2 reads it.
    struct OldSelection: Decodable {
        struct Payload: Decodable {
            let presentationID: UUID
            let imageSize: PixelSize
        }
        let type: String
        let payload: Payload
    }

    @Test func newHostWithAnOldController() throws {
        var hosted = HostedPresentation(
            id: deck, title: "Talk", slideIndex: 0, slideCount: 5, curtain: .none, notesRTF: nil, contentVersion: 0
        )
        var host = RemoteHostState<Int>()
        _ = host.update([hosted])
        _ = host.controllerVerified(1, drawingSource: .remote(UUID()))
        // As 2.2 sends it, without `features`.
        let select = #"{"type":"selectPresentation","payload":{"presentationID":"\#(id)","imageSize":{"width":800,"height":600}}}"#
        var actions = host.receive(try #require(try ControllerMessage.fromWire(Data(select.utf8))), from: 1)
        #expect(actions.count == 4)

        let drawing = PageDrawing(strokes: [DrawingStroke(color: .black, points: [RelativePoint(x: 0.1, y: 0.1)])])
        hosted.currentDrawing = drawing
        hosted.currentDrawingHistory = HostedDrawingHistory(undo: .stroke)
        hosted.liveStrokes = [.local: LiveStroke(page: 0, stroke: drawing.strokes[0])]
        hosted.slideSection = RelativeRect(x: 0, y: 0, width: 0.5, height: 1)
        let change = host.update([hosted])
        // Today's answer to a drawing: new images that show it, and nothing else.
        #expect(change == [.sendImages(SlideImageRequest(
            presentationID: deck, slideIndex: 0, nextSlideIndex: 1, size: PixelSize(width: 800, height: 600), contentVersion: 0,
            currentDrawing: drawing
        ), to: 1)])
        #expect(host.nextLiveStrokesSend == nil)

        actions += change + host.controllerLeft(1)
        for case .send(let message, to: _) in actions {
            #expect(Self.oldHostMessageTypes.contains(try Wire.type(of: message.wireData())))
        }
        #expect(!actions.contains { if case .performDrawing = $0 { true } else { false } })
    }

    @Test func oldHostWithANewController() throws {
        var controller = RemoteControllerState(features: ControllerFeatures(vectorDrawings: true))
        controller.connectionVerified()
        func receive(_ json: String) throws -> [ControllerMessage] {
            controller.receive(try #require(try HostMessage.fromWire(Data(json.utf8))))
        }
        // The only presentation is selected at once; 2.2 reads the message and ignores the
        // new field.
        let selection = try receive(#"{"type":"presentations","payload":[{"id":"\#(id)","title":"Talk","slideCount":5}]}"#)
        #expect(selection.count == 1)
        let read = try JSONDecoder().decode(OldSelection.self, from: try #require(selection.first).wireData())
        #expect(read.type == "selectPresentation")
        #expect(read.payload.presentationID == deck.rawValue)
        #expect(read.payload.imageSize == PixelSize(width: 1, height: 1))

        // Everything a 2.2 host sends for a selection.
        let image = #"{"format":"jpeg","pixelWidth":10,"pixelHeight":10,"data":"AQID"}"#
        for json in [
            #"{"type":"status","payload":{"presentationID":"\#(id)","slideIndex":0,"slideCount":5,"curtain":"none"}}"#,
            #"{"type":"time","payload":{"presentationID":"\#(id)","time":{"mode":"stopwatch","timerDuration":0,"elapsed":0,"isRunning":false}}}"#,
            #"{"type":"zoom","payload":{"presentationID":"\#(id)","zoom":{"scale":1,"x":0,"y":0}}}"#,
            #"{"type":"slideImages","payload":{"presentationID":"\#(id)","slideIndex":0,"current":\#(image)}}"#,
        ] {
            #expect(try receive(json).isEmpty)
        }
        #expect(controller.images != nil)
        #expect(!controller.canDraw)
        #expect(controller.draw(.startDrawing).isEmpty)
        #expect(controller.draw(.beginStroke(page: 0, points: [RelativePoint(x: 0, y: 0)], color: .black)).isEmpty)
        #expect(controller.command(.nextSlide) == [.nextSlide])
        #expect(controller.deselect() == [.pointerFinished])
    }
}

/// Both states and the host's drawing model together, with every message going over the wire,
/// as the app will connect them (#403, #406).
@MainActor
@Suite("Remote drawing end to end (REM-08)")
struct DrawingEndToEndTests {
    let deck = PresentationID()
    let source = DrawingSource.remote(UUID())
    let drawings = DocumentDrawings()
    let points = [RelativePoint(x: 0.1, y: 0.1), RelativePoint(x: 0.2, y: 0.2)]

    /// The connected states.
    struct Pair {
        var host = RemoteHostState<Int>()
        var controller = RemoteControllerState(features: ControllerFeatures(vectorDrawings: true))
    }

    var hosted: HostedPresentation {
        HostedPresentation(
            id: deck, title: "Talk", slideIndex: 0, slideCount: 3, curtain: .none, notesRTF: nil, contentVersion: 0,
            currentDrawing: drawings.drawing(onPage: 0), nextDrawing: drawings.drawing(onPage: 1),
            currentDrawingHistory: HostedDrawingHistory(undo: drawings.undoChange(onPage: 0), redo: drawings.redoChange(onPage: 0)),
            nextDrawingHistory: HostedDrawingHistory(undo: drawings.undoChange(onPage: 1), redo: drawings.redoChange(onPage: 1)),
            liveStrokes: drawings.liveStrokes
        )
    }

    func perform(_ command: RemoteDrawingCommand) {
        switch command {
        case .startDrawing: drawings.startDrawing(source: source)
        case .stopDrawing: drawings.stopDrawing(source: source)
        case .beginStroke(let page, let points, let color): drawings.beginLiveStroke(onPage: page, at: points, color: color, source: source)
        case .extendStroke(let points): drawings.extendLiveStroke(with: points, source: source)
        case .endStroke(let points):
            drawings.extendLiveStroke(with: points, source: source)
            drawings.commitLiveStroke(source: source)
        case .cancelStroke: drawings.cancelLiveStroke(source: source)
        case .clear(let page): drawings.clear(page: page)
        case .setBackground(let background, let page): drawings.setBackground(background, onPage: page)
        case .undo(let page): drawings.undo(onPage: page)
        case .redo(let page): drawings.redo(onPage: page)
        }
    }

    /// Sends the host's messages to the controller and its answers back, until both are quiet.
    func deliver(_ actions: [HostAction<Int>], _ pair: inout Pair) throws {
        for action in actions {
            switch action {
            case .send(let message, to: _):
                let received = try #require(try HostMessage.fromWire(message.wireData()))
                try send(pair.controller.receive(received), &pair)
            case .performDrawing(let command, from: _, on: _): perform(command)
            case .sendImages, .sendTime, .perform: break
            }
        }
    }

    func send(_ messages: [ControllerMessage], _ pair: inout Pair) throws {
        for message in messages {
            let received = try #require(try ControllerMessage.fromWire(message.wireData()))
            try deliver(pair.host.receive(received, from: 1), &pair)
            try deliver(pair.host.update([hosted]), &pair)
        }
    }

    func draw(_ command: RemoteDrawingCommand, _ pair: inout Pair) throws {
        let messages = pair.controller.draw(command)
        try send(messages, &pair)
    }

    func connectedPair() throws -> Pair {
        var pair = Pair()
        pair.controller.connectionVerified()
        _ = pair.host.update([hosted])
        try deliver(pair.host.controllerVerified(1, drawingSource: source), &pair)
        try draw(.startDrawing, &pair)
        return pair
    }

    @Test func aStrokeOfTheControllerLandsOnTheHostAndComesBack() throws {
        var pair = try connectedPair()
        #expect(drawings.drawingSources == [source])
        try draw(.beginStroke(page: 0, points: [points[0]], color: .magenta), &pair)
        #expect(drawings.liveStrokes(onPage: 0).count == 1)
        #expect(pair.controller.liveStrokes(onPage: 0).count == 1)
        try draw(.endStroke(points: [points[1]]), &pair)
        let stroke = DrawingStroke(color: .magenta, points: points)
        #expect(drawings.drawing(onPage: 0).strokes == [stroke])
        // The host's stroke replaced the echo.
        #expect(pair.controller.drawing(onPage: 0).strokes == [stroke])
        #expect(pair.controller.liveStrokes(onPage: 0).isEmpty)

        try draw(.undo(page: 0), &pair)
        #expect(pair.controller.drawing(onPage: 0).isEmpty)
        #expect(pair.controller.redoChange(onPage: 0) == .stroke)
        try draw(.redo(page: 0), &pair)
        try draw(.setBackground(.white, page: 0), &pair)
        #expect(pair.controller.drawing(onPage: 0) == PageDrawing(background: .white))
        #expect(pair.controller.undoChange(onPage: 0) == .background)
    }

    @Test func switchingTheCanvasOnTheHostEndsTheStrokeOfTheController() throws {
        var pair = try connectedPair()
        try draw(.beginStroke(page: 0, points: points, color: .magenta), &pair)
        drawings.setBackground(.white, onPage: 0)
        try deliver(pair.host.update([hosted]), &pair)
        #expect(pair.controller.liveStrokes(onPage: 0).isEmpty)
        #expect(pair.controller.draw(.endStroke(points: points)).isEmpty)
        #expect(drawings.drawing(onPage: 0).strokes.isEmpty)
    }

    @Test func disconnectingStopsTheSourceAndCancelsItsStroke() throws {
        var pair = try connectedPair()
        try draw(.beginStroke(page: 0, points: points, color: .magenta), &pair)
        try deliver(pair.host.controllerLeft(1), &pair)
        #expect(!drawings.isInDrawSession)
        #expect(drawings.liveStrokes.isEmpty)
        #expect(drawings.drawing(onPage: 0).isEmpty)
    }
}
