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
        #expect(controller.draw(.beginStroke(page: 0, points: [RelativePoint(x: 0, y: 0)], ink: .pen(.black))).isEmpty)
        #expect(controller.command(.nextSlide) == [.nextSlide])
        #expect(controller.deselect() == [.pointerFinished])
    }
}
