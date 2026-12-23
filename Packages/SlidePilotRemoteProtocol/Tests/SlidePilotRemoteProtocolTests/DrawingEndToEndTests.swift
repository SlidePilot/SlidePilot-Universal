import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

/// The app's host side without I/O: `RemoteHostState` and a real `DocumentDrawings`, with
/// controllers that run `RemoteControllerState`. Every message goes over the wire, and the
/// host updates its controllers in the same order as `RemoteService`.
@MainActor
private final class DrawingRig {
    let deck = PresentationID()
    let drawings = DocumentDrawings()
    private(set) var host = RemoteHostState<Int>()
    private(set) var controllers: [Int: RemoteControllerState] = [:]
    private(set) var imageRequests: [Int: [SlideImageRequest]] = [:]
    private var sources: [Int: DrawingSource] = [:]
    var slideIndex = 0
    var section = RelativeRect.fullPage
    /// Moves on with every call, so the rate limit holds nothing back.
    private var now = ContinuousClock.now

    init() {
        drawings.keepsDrawings = true
        update()
    }

    private var hosted: HostedPresentation {
        HostedPresentation(
            id: deck, title: "Talk", slideIndex: slideIndex, slideCount: 3, curtain: .none, notesRTF: nil, contentVersion: 0,
            currentDrawing: drawings.drawing(onPage: slideIndex), nextDrawing: drawings.drawing(onPage: slideIndex + 1),
            currentDrawingHistory: HostedDrawingHistory(of: drawings, page: slideIndex),
            nextDrawingHistory: HostedDrawingHistory(of: drawings, page: slideIndex + 1),
            liveStrokes: drawings.liveStrokes, slideSection: section
        )
    }

    /// Something changed on the host.
    func update() {
        now += .milliseconds(100)
        carryOut(host.update([hosted], at: now))
    }

    func connect(_ id: Int, features: ControllerFeatures? = ControllerFeatures(vectorDrawings: true)) {
        let source = DrawingSource.remote(UUID())
        sources[id] = source
        var controller = RemoteControllerState(features: features)
        controller.connectionVerified()
        controllers[id] = controller
        carryOut(host.controllerVerified(id, drawingSource: source))
    }

    func disconnect(_ id: Int) {
        controllers[id] = nil
        carryOut(host.controllerLeft(id))
    }

    func draw(_ command: RemoteDrawingCommand, from id: Int) {
        guard let messages = controllers[id]?.draw(command) else { return }
        send(messages, from: id)
    }

    func addStrokes(_ strokes: [DrawingStroke], from id: Int) {
        guard let messages = controllers[id]?.addStrokes(strokes, drawnOn: .transparent, onPage: slideIndex) else { return }
        send(messages, from: id)
    }

    func deselect(_ id: Int) {
        guard let messages = controllers[id]?.deselect() else { return }
        send(messages, from: id)
    }

    /// All commands of the list first, then one update with the drawings as they are then.
    private func carryOut(_ actions: [HostAction<Int>]) {
        var answers: [(Int, [ControllerMessage])] = []
        var hasDrawn = false
        for action in actions {
            switch action {
            case .send(let message, to: let id):
                guard let received = try? HostMessage.fromWire(message.wireData()) else {
                    Issue.record("unreadable message")
                    continue
                }
                if let answer = controllers[id]?.receive(received) { answers.append((id, answer)) }
            case .performDrawing(let command, from: let id, on: let presentation):
                #expect(presentation == deck)
                if let source = sources[id] { drawings.perform(command, from: source) }
                hasDrawn = true
            case .sendImages(let request, to: let id):
                imageRequests[id, default: []].append(request)
            case .sendTime, .perform:
                break
            }
        }
        if hasDrawn { update() }
        for (id, messages) in answers { send(messages, from: id) }
    }

    private func send(_ messages: [ControllerMessage], from id: Int) {
        for message in messages {
            guard let received = try? ControllerMessage.fromWire(message.wireData()) else {
                Issue.record("unreadable message")
                continue
            }
            now += .milliseconds(100)
            carryOut(host.receive(received, from: id, at: now))
        }
    }
}

@MainActor
@Suite("Remote drawing end to end (REM-08)")
struct DrawingEndToEndTests {
    private let rig = DrawingRig()
    private let points = [RelativePoint(x: 0.1, y: 0.1), RelativePoint(x: 0.2, y: 0.2), RelativePoint(x: 0.3, y: 0.1)]

    private var drawings: DocumentDrawings { rig.drawings }
    private var magenta: DrawingStroke { DrawingStroke(color: .magenta, points: points) }

    /// Controllers in draw mode.
    private func connectDrawing(_ ids: Int...) {
        for id in ids {
            rig.connect(id)
            rig.draw(.startDrawing, from: id)
        }
    }

    @Test func aStrokeOfTheControllerLandsOnTheHostAndComesBack() {
        connectDrawing(1)
        #expect(drawings.isInDrawSession)
        // The host's own layout and commands do not change (DRAW-05).
        #expect(!drawings.isDrawing)
        rig.draw(.beginStroke(page: 0, points: [points[0], points[1]], ink: .pen(.magenta)), from: 1)
        #expect(drawings.liveStrokes(onPage: 0).first?.points.count == 2)
        #expect(rig.controllers[1]?.liveStrokes(onPage: 0).count == 1)
        rig.draw(.endStroke(points: [points[2]]), from: 1)
        #expect(drawings.drawing(onPage: 0).strokes == [magenta])
        #expect(drawings.liveStrokes.isEmpty)
        // The host's stroke replaced the echo.
        #expect(rig.controllers[1]?.drawing(onPage: 0).strokes == [magenta])
        #expect(rig.controllers[1]?.liveStrokes(onPage: 0).isEmpty == true)
    }

    /// PencilKit on the controller: the stroke is live from its touches, then its own curve
    /// replaces it.
    @Test func aReportedStrokeReplacesTheLiveOneOnTheHost() {
        connectDrawing(1)
        rig.draw(.beginStroke(page: 0, points: [points[0]], ink: .pen(.magenta)), from: 1)
        rig.draw(.extendStroke(points: [points[2]]), from: 1)
        #expect(drawings.liveStrokes.count == 1)
        rig.addStrokes([magenta], from: 1)
        #expect(drawings.liveStrokes.isEmpty)
        #expect(drawings.drawing(onPage: 0).strokes == [magenta])
        #expect(rig.controllers[1]?.drawing(onPage: 0).strokes == [magenta])
        #expect(rig.controllers[1]?.liveStrokes(onPage: 0).isEmpty == true)
    }

    @Test func threeDevicesDrawAtOnceInTheirOwnColors() {
        connectDrawing(1, 2)
        drawings.startDrawing()
        rig.draw(.beginStroke(page: 0, points: [points[0]], ink: .pen(.magenta)), from: 1)
        drawings.beginLiveStroke(onPage: 0, at: [points[0]])
        rig.update()
        rig.draw(.beginStroke(page: 0, points: [points[0]], ink: .pen(.green)), from: 2)
        rig.draw(.extendStroke(points: [points[1]]), from: 1)
        #expect(drawings.liveStrokes(onPage: 0).count == 3)
        #expect(drawings.liveStrokes(onPage: 0).last?.color == .black)
        // Each controller sees the others and its own echo once.
        for id in [1, 2] {
            #expect(Set(rig.controllers[id]?.liveStrokes(onPage: 0).map(\.color) ?? []) == [.magenta, .green, .black])
            #expect(rig.controllers[id]?.liveStrokes(onPage: 0).count == 3)
        }
        drawings.commitLiveStroke()
        rig.update()
        rig.draw(.endStroke(points: [points[2]]), from: 1)
        rig.draw(.endStroke(points: []), from: 2)
        #expect(drawings.drawing(onPage: 0).strokes.map(\.color) == [.black, .magenta, .green])
        for id in [1, 2] {
            #expect(rig.controllers[id]?.drawing(onPage: 0) == drawings.drawing(onPage: 0))
            #expect(rig.controllers[id]?.liveStrokes(onPage: 0).isEmpty == true)
        }
    }

    @Test func undoTakesBackTheStrokeOfTheOtherDevice() {
        connectDrawing(1, 2)
        drawings.startDrawing()
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        rig.draw(.endStroke(points: []), from: 1)
        // The other controller.
        #expect(rig.controllers[2]?.undoChange(onPage: 0) == .stroke)
        rig.draw(.undo(page: 0), from: 2)
        #expect(drawings.drawing(onPage: 0).isEmpty)
        #expect(rig.controllers[1]?.drawing(onPage: 0).isEmpty == true)
        #expect(rig.controllers[1]?.redoChange(onPage: 0) == .stroke)
        rig.draw(.redo(page: 0), from: 1)
        #expect(drawings.drawing(onPage: 0).strokes == [magenta])
        // The host.
        drawings.undo(onPage: 0)
        rig.update()
        #expect(rig.controllers[1]?.drawing(onPage: 0).isEmpty == true)
    }

    /// The controller still draws on the slide it began on while the host moves on.
    @Test func commandsActOnThePageTheyName() {
        connectDrawing(1)
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        rig.slideIndex = 2
        rig.update()
        rig.draw(.endStroke(points: []), from: 1)
        #expect(drawings.drawing(onPage: 0).strokes == [magenta])
        #expect(drawings.drawing(onPage: 2).isEmpty)
        rig.draw(.setBackground(.white, page: 1), from: 1)
        #expect(drawings.pages.keys.sorted() == [0, 1])
        rig.draw(.clear(page: 0), from: 1)
        rig.draw(.undo(page: 1), from: 1)
        #expect(drawings.pages.isEmpty)
        #expect(drawings.redoChange(onPage: 1) == .background)
        #expect(drawings.undoChange(onPage: 0) == .clear)
    }

    @Test func switchingTheCanvasOnTheHostEndsTheStrokeOfTheController() {
        connectDrawing(1)
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        drawings.setBackground(.white, onPage: 0)
        rig.update()
        #expect(rig.controllers[1]?.liveStrokes(onPage: 0).isEmpty == true)
        rig.draw(.endStroke(points: points), from: 1)
        #expect(drawings.drawing(onPage: 0).strokes.isEmpty)
    }

    @Test(arguments: [true, false])
    func leavingMidStrokeLeavesNoStroke(byDisconnecting: Bool) {
        connectDrawing(1, 2)
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        #expect(rig.controllers[2]?.liveStrokes(onPage: 0).count == 1)
        if byDisconnecting { rig.disconnect(1) } else { rig.deselect(1) }
        #expect(drawings.liveStrokes.isEmpty)
        #expect(drawings.drawing(onPage: 0).isEmpty)
        #expect(drawings.drawingSources.count == 1)
        #expect(rig.controllers[2]?.liveStrokes(onPage: 0).isEmpty == true)
    }

    @Test func withoutSaveDrawingsTheLastDeviceThatStopsDeletesThem() {
        drawings.keepsDrawings = false
        connectDrawing(1)
        drawings.startDrawing()
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        rig.draw(.endStroke(points: []), from: 1)
        drawings.stopDrawing()
        rig.update()
        #expect(drawings.drawing(onPage: 0).strokes == [magenta])
        #expect(drawings.canUndo(onPage: 0))
        rig.disconnect(1)
        #expect(drawings.pages.isEmpty)
        #expect(!drawings.canUndo(onPage: 0))
    }

    /// Each gets what it can show, also while both are connected.
    @Test func onlyTheOlderControllerGetsNewImagesForAStroke() {
        connectDrawing(1)
        rig.connect(2, features: nil)
        let before = [1, 2].map { rig.imageRequests[$0]?.count ?? 0 }
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        #expect(rig.imageRequests[2]?.count == before[1])
        rig.draw(.endStroke(points: []), from: 1)
        #expect(rig.imageRequests[1]?.count == before[0])
        #expect(rig.imageRequests[1]?.last?.currentDrawing == nil)
        #expect(rig.imageRequests[2]?.count == before[1] + 1)
        #expect(rig.imageRequests[2]?.last?.currentDrawing?.strokes == [magenta])
        #expect(rig.controllers[2]?.canDraw == false)
    }

    @Test func theSectionOfSplitNotesReachesTheController() {
        rig.section = RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1)
        rig.update()
        rig.connect(1)
        #expect(rig.controllers[1]?.slideSection == rig.section)
    }

    /// A stroke drawn on the zoomed slide (PRE-03) lands on the place of the page it was drawn
    /// on, also when the slide is one half of a page with split notes.
    @Test(arguments: [RelativeRect.fullPage, RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1)])
    func aStrokeOnAZoomedSlideLandsOnTheRightPlace(section: RelativeRect) throws {
        rig.section = section
        rig.update()
        connectDrawing(1)
        var zoom = SlideZoom()
        zoom.zoom(to: 2.5, at: CGPoint(x: 0.9, y: 0.4))
        let controllerSection = try #require(rig.controllers[1]?.slideSection)
        // The canvas of the controller, as the drawing layers map it.
        let mapping = CanvasMapping(section: zoom.visiblePart(of: controllerSection), canvasWidth: 400, canvasHeight: 300)
        let touches = [CGPoint(x: 40, y: 60), CGPoint(x: 200, y: 150), CGPoint(x: 390, y: 290)]
        rig.draw(.beginStroke(page: 0, points: [mapping.relative(x: touches[0].x, y: touches[0].y)], ink: .pen(.magenta)), from: 1)
        rig.draw(.endStroke(points: touches.dropFirst().map { mapping.relative(x: $0.x, y: $0.y) }), from: 1)

        let landed = try #require(drawings.drawing(onPage: 0).strokes.first?.points)
        #expect(landed.count == touches.count)
        for (point, touch) in zip(landed, touches) {
            // Where the host shows this place of the slide under the same zoom. The wire rounds
            // to a hundred-thousandth of the page, far below a point on the canvas.
            let slidePoint = CGPoint(x: (point.x - section.x) / section.width, y: (point.y - section.y) / section.height)
            let shown = zoom.viewPoint(of: slidePoint)
            #expect(abs(shown.x * 400 - touch.x) < 0.05 && abs(shown.y * 300 - touch.y) < 0.05)
        }
    }

    /// The second finger of a pinch cancels the stroke of the first one (PRE-03).
    @Test func aCancelledStrokeLeavesNothingOnTheHost() {
        connectDrawing(1)
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        #expect(drawings.liveStrokes.count == 1)
        rig.draw(.cancelStroke, from: 1)
        #expect(drawings.liveStrokes.isEmpty)
        #expect(drawings.drawing(onPage: 0).strokes.isEmpty)
        #expect(!drawings.canUndo(onPage: 0))
        #expect(rig.controllers[1]?.liveStrokes(onPage: 0).isEmpty == true)
        // The next stroke is drawn as usual.
        rig.draw(.beginStroke(page: 0, points: points, ink: .pen(.magenta)), from: 1)
        rig.draw(.endStroke(points: []), from: 1)
        #expect(drawings.drawing(onPage: 0).strokes == [magenta])
    }
}
