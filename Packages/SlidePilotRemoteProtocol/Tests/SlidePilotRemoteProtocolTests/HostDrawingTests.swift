import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

@Suite("Remote host state: drawing (REM-08, ADR 0024)")
struct HostDrawingTests {
    typealias State = RemoteHostState<Int>
    typealias Action = HostAction<Int>

    let deckA = PresentationID()
    let deckB = PresentationID()
    let size = PixelSize(width: 800, height: 600)
    /// The source of controller 1.
    let source = DrawingSource.remote(UUID())
    let vectors = ControllerFeatures(vectorDrawings: true)
    let start = ContinuousClock.now
    let points = [RelativePoint(x: 0.1, y: 0.1), RelativePoint(x: 0.2, y: 0.3)]
    let drawing = PageDrawing(strokes: [DrawingStroke(color: .blue, points: [RelativePoint(x: 0.5, y: 0.5)])])

    func presentation(_ id: PresentationID? = nil, slide: Int = 0, count: Int = 5) -> HostedPresentation {
        HostedPresentation(id: id ?? deckA, title: "Talk", slideIndex: slide, slideCount: count, curtain: .none, notesRTF: nil, contentVersion: 0)
    }

    /// Deck A and B open, controller 1 on deck A.
    func selectedState(features: ControllerFeatures? = ControllerFeatures(vectorDrawings: true), isDrawing: Bool = false) -> State {
        var state = State()
        _ = state.update([presentation(), presentation(deckB)], at: start)
        _ = state.controllerVerified(1, drawingSource: source)
        _ = state.receive(.selectPresentation(deckA, imageSize: size, features: features), from: 1, at: start)
        if isDrawing { _ = state.receive(.setDrawing(true), from: 1, at: start) }
        return state
    }

    func begin(_ id: UInt32, page: Int = 0) -> ControllerMessage {
        .beginStroke(RemoteStrokeStart(id: id, page: page, ink: .pen(.green), points: points))
    }

    func updates(in actions: [Action]) -> [RemoteDrawingUpdate] {
        actions.compactMap { if case .send(.drawing(_, let update), to: _) = $0 { update } else { nil } }
    }

    func liveStrokes(in actions: [Action]) -> [[RemoteLiveStroke]] {
        actions.compactMap { if case .send(.liveStrokes(_, let strokes), to: _) = $0 { strokes } else { nil } }
    }

    func imageRequests(in actions: [Action]) -> [SlideImageRequest] {
        actions.compactMap { if case .sendImages(let request, to: _) = $0 { request } else { nil } }
    }

    // MARK: - Vectors or images

    /// The app skips updates for strokes in progress while no controller gets them.
    @Test func strokesInProgressAreNeededOnlyByCapableControllersWithASelection() {
        var state = State()
        _ = state.update([presentation()], at: start)
        #expect(!state.needsLiveStrokes)
        _ = state.controllerVerified(1, drawingSource: source)
        #expect(!state.needsLiveStrokes)
        _ = state.receive(.selectPresentation(deckA, imageSize: size, features: nil), from: 1, at: start)
        #expect(!state.needsLiveStrokes)
        _ = state.receive(.selectPresentation(deckA, imageSize: size, features: vectors), from: 1, at: start)
        #expect(state.needsLiveStrokes)
        _ = state.controllerLeft(1)
        #expect(!state.needsLiveStrokes)
    }

    @Test func strokesInProgressAreNotNeededAfterThePresentationClosed() {
        var state = selectedState()
        #expect(state.needsLiveStrokes)
        _ = state.update([presentation(deckB)], at: start)
        #expect(!state.needsLiveStrokes)
    }

    /// A stroke cancelled while updates were skipped must not reach a new selection.
    @Test func updateBeforeASelectionDropsAStrokeThatIsGone() {
        var state = State()
        var deck = presentation()
        deck.liveStrokes = [.local: LiveStroke(page: 0, stroke: DrawingStroke(color: .black, points: points))]
        _ = state.update([deck], at: start)
        _ = state.controllerVerified(1, drawingSource: source)
        _ = state.update([presentation()], at: start)
        let actions = state.receive(.selectPresentation(deckA, imageSize: size, features: vectors), from: 1, at: start)
        #expect(liveStrokes(in: actions) == [[]])
    }

    @Test func capableControllerGetsTheDrawingAndPlainImages() {
        var deck = presentation()
        deck.currentDrawing = drawing
        deck.currentDrawingHistory = HostedDrawingHistory(undo: .stroke, redo: .clear)
        var state = State()
        _ = state.update([deck])
        _ = state.controllerVerified(1, drawingSource: source)
        let actions = state.receive(.selectPresentation(deckA, imageSize: size, features: vectors), from: 1)
        #expect(updates(in: actions) == [RemoteDrawingUpdate(revision: 1, pages: [
            RemotePageDrawing(page: 0, drawing: drawing, undo: .stroke, redo: .clear),
            RemotePageDrawing(page: 1, drawing: PageDrawing()),
        ])])
        #expect(imageRequests(in: actions) == [SlideImageRequest(presentationID: deckA, slideIndex: 0, nextSlideIndex: 1, size: size, contentVersion: 0)])
        // The drawing of a slide arrives before its image.
        if case .sendImages? = actions.last {} else { Issue.record("images are not last") }
    }

    @Test(arguments: [nil, ControllerFeatures(), ControllerFeatures(vectorDrawings: false)])
    func otherControllersGetImagesWithTheDrawing(features: ControllerFeatures?) {
        var state = selectedState(features: features)
        var deck = presentation()
        deck.currentDrawing = drawing
        deck.liveStrokes = [.local: LiveStroke(page: 0, stroke: DrawingStroke(color: .black, points: points))]
        let actions = state.update([deck, presentation(deckB)])
        #expect(actions == [.sendImages(SlideImageRequest(
            presentationID: deckA, slideIndex: 0, nextSlideIndex: 1, size: size, contentVersion: 0, currentDrawing: drawing
        ), to: 1)])
        #expect(state.receive(.setDrawing(true), from: 1).isEmpty)
        #expect(state.receive(begin(1), from: 1).isEmpty)
    }

    /// The app does not offer drawing to this controller, whatever it can do.
    @Test func withoutADrawingSourceEverythingStaysAsBefore() {
        var state = State()
        var deck = presentation()
        deck.currentDrawing = drawing
        _ = state.update([deck])
        _ = state.controllerVerified(1)
        let actions = state.receive(.selectPresentation(deckA, imageSize: size, features: vectors), from: 1)
        #expect(updates(in: actions).isEmpty)
        #expect(imageRequests(in: actions).first?.currentDrawing == drawing)
        #expect(state.receive(.setDrawing(true), from: 1).isEmpty)
    }

    @Test func changedPageIsResentAloneAndWithoutImages() {
        var state = selectedState()
        var deck = presentation()
        deck.nextDrawing = drawing
        #expect(state.update([deck, presentation(deckB)]) == [
            .send(.drawing(deckA, RemoteDrawingUpdate(revision: 2, pages: [RemotePageDrawing(page: 1, drawing: drawing)])), to: 1),
        ])
        deck.currentDrawingHistory.redo = .stroke
        #expect(state.update([deck, presentation(deckB)]) == [
            .send(.drawing(deckA, RemoteDrawingUpdate(revision: 3, pages: [RemotePageDrawing(page: 0, drawing: PageDrawing(), redo: .stroke)])), to: 1),
        ])
        #expect(state.update([deck, presentation(deckB)]).isEmpty)
    }

    @Test func slideChangeSendsBothShownPages() {
        var state = selectedState()
        #expect(updates(in: state.update([presentation(slide: 1), presentation(deckB)])).first?.pages.map(\.page) == [1, 2])
        #expect(updates(in: state.update([presentation(slide: 4), presentation(deckB)])).first?.pages.map(\.page) == [4])
    }

    @Test func changeOnTheHiddenCanvasSendsNothing() {
        var state = selectedState()
        var deck = presentation()
        deck.currentDrawing = drawing
        _ = state.update([deck, presentation(deckB)])
        deck.currentDrawing?.hiddenStrokes = drawing.strokes
        #expect(state.update([deck, presentation(deckB)]).isEmpty)
    }

    @Test func sectionOfSplitNotesIsSent() {
        var state = selectedState()
        var deck = presentation()
        let half = RelativeRect(x: 0, y: 0, width: 0.5, height: 1)
        deck.slideSection = half
        #expect(updates(in: state.update([deck, presentation(deckB)])) == [
            RemoteDrawingUpdate(revision: 2, pages: [], section: RemoteSection(half)),
        ])
    }

    // MARK: - Commands

    @Test func commandsBecomeActionsOfTheController() {
        var state = selectedState()
        func perform(_ message: ControllerMessage) -> [Action] { state.receive(message, from: 1) }
        func action(_ command: RemoteDrawingCommand) -> [Action] { [.performDrawing(command, from: 1, on: deckA)] }
        #expect(perform(.setDrawing(true)) == action(.startDrawing))
        #expect(perform(.setDrawing(true)).isEmpty)
        // A page that is not shown: the slide changed on the way.
        #expect(perform(begin(1, page: 4)) == action(.beginStroke(page: 4, points: points, ink: .pen(.green))))
        #expect(perform(.extendStroke(id: 1, points: RemotePoints(points))) == action(.extendStroke(points: points)))
        #expect(perform(.endStroke(id: 1, points: RemotePoints(points))) == action(.endStroke(points: points)))
        #expect(perform(begin(2)).count == 1)
        #expect(perform(.cancelStroke(id: 2)) == action(.cancelStroke))
        #expect(perform(.clearDrawing(page: 0)) == action(.clear(page: 0)))
        #expect(perform(.setCanvas(.white, page: 1)) == action(.setBackground(.white, page: 1)))
        #expect(perform(.undoDrawing(page: 0)) == action(.undo(page: 0)))
        #expect(perform(.redoDrawing(page: 0)) == action(.redo(page: 0)))
        #expect(perform(.setDrawing(false)) == action(.stopDrawing))
    }

    @Test func commandsOfAControllerThatIsNotDrawingAreDroppedAndSettled() {
        var state = selectedState()
        #expect(state.receive(.clearDrawing(page: 0), from: 1).isEmpty)
        #expect(state.receive(.setCanvas(.white, page: 0), from: 1).isEmpty)
        #expect(state.receive(.undoDrawing(page: 0), from: 1).isEmpty)
        #expect(state.receive(.redoDrawing(page: 0), from: 1).isEmpty)
        #expect(state.receive(begin(1), from: 1) == [
            .send(.drawing(deckA, RemoteDrawingUpdate(revision: 2, pages: [], settledStrokeID: 1)), to: 1),
        ])
        // Already settled.
        #expect(state.receive(.extendStroke(id: 1, points: RemotePoints(points)), from: 1).isEmpty)
        #expect(state.receive(.endStroke(id: 1, points: RemotePoints(points)), from: 1).isEmpty)
        #expect(state.update([presentation(), presentation(deckB)]).isEmpty)
    }

    @Test(arguments: [-1, 5, Int.max, Int.min])
    func pagesOutsideTheDocumentAreDropped(page: Int) {
        var state = selectedState(isDrawing: true)
        #expect(state.receive(.clearDrawing(page: page), from: 1).isEmpty)
        #expect(state.receive(.setCanvas(.white, page: page), from: 1).isEmpty)
        #expect(state.receive(.undoDrawing(page: page), from: 1).isEmpty)
        #expect(state.receive(.redoDrawing(page: page), from: 1).isEmpty)
        #expect(updates(in: state.receive(begin(1, page: page), from: 1)).map(\.settledStrokeID) == [1])
    }

    /// A stroke whose points or color cannot be read.
    func message(_ type: String, points: String, color: String = "[0,0,0]") throws -> ControllerMessage {
        let json = #"{"type":"\#(type)","payload":{"id":1,"page":0,"color":\#(color),"points":\#(points)}}"#
        return try #require(try ControllerMessage.fromWire(Data(json.utf8)))
    }

    @Test func malformedStrokesAreDroppedAndSettled() throws {
        for begin in [
            try message("beginStroke", points: "[1]"),
            try message("beginStroke", points: "[0,\(Int.max)]"),
            try message("beginStroke", points: "[1,2]", color: "[0]"),
        ] {
            var state = selectedState(isDrawing: true)
            let actions = state.receive(begin, from: 1)
            #expect(actions.count == 1)
            #expect(updates(in: actions).map(\.settledStrokeID) == [1])
        }
        // Points on the way are left out; a stroke without its end is cancelled.
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(1), from: 1)
        #expect(state.receive(try message("extendStroke", points: "[1]"), from: 1).isEmpty)
        #expect(state.receive(try message("endStroke", points: "[1]"), from: 1) == [.performDrawing(.cancelStroke, from: 1, on: deckA)])
        #expect(updates(in: state.update([presentation(), presentation(deckB)])).map(\.settledStrokeID) == [1])
    }

    // MARK: - Settling

    @Test func aStrokeIsSettledTogetherWithItsPage() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(1), from: 1)
        // Something else changed before the stroke ended.
        #expect(updates(in: state.update([presentation(slide: 1), presentation(deckB)])).map(\.settledStrokeID) == [nil])
        #expect(updates(in: state.receive(.endStroke(id: 1, points: RemotePoints([])), from: 1)).isEmpty)
        // Not yet: the app has not reported the committed stroke.
        #expect(updates(in: state.receive(.setImageSize(PixelSize(width: 10, height: 10)), from: 1)).isEmpty)
        var deck = presentation(slide: 1)
        deck.currentDrawing = drawing
        #expect(updates(in: state.update([deck, presentation(deckB)])) == [
            RemoteDrawingUpdate(revision: 3, pages: [RemotePageDrawing(page: 1, drawing: drawing)], settledStrokeID: 1),
        ])
    }

    @Test func aStrokeWithoutEffectIsSettledWithoutPages() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(3), from: 1)
        _ = state.receive(.cancelStroke(id: 3), from: 1)
        #expect(state.update([presentation(), presentation(deckB)]) == [
            .send(.drawing(deckA, RemoteDrawingUpdate(revision: 2, pages: [], settledStrokeID: 3)), to: 1),
        ])
    }

    @Test func aStrokeTheHostDroppedIsSettledWhileItIsDrawn() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(1), from: 1)
        var deck = presentation()
        // An update made before the stroke began does not count.
        #expect(state.update([deck, presentation(deckB)]).isEmpty)
        deck.liveStrokes[source] = LiveStroke(page: 0, stroke: DrawingStroke(color: .green, points: points))
        #expect(state.update([deck, presentation(deckB)]).isEmpty)
        // The host switched the canvas, which cancels the stroke (ADR 0024, amendment).
        deck.liveStrokes = [:]
        #expect(updates(in: state.update([deck, presentation(deckB)])).map(\.settledStrokeID) == [1])
        #expect(state.receive(.extendStroke(id: 1, points: RemotePoints(points)), from: 1).isEmpty)
        #expect(state.receive(.endStroke(id: 1, points: RemotePoints(points)), from: 1).isEmpty)
    }

    /// Settling an id covers the ones below, so a dropped stroke waits for the ended one.
    @Test func aDroppedStrokeNeverSettlesAnEarlierOneTooSoon() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(1), from: 1)
        _ = state.receive(.endStroke(id: 1, points: RemotePoints([])), from: 1)
        #expect(state.receive(begin(2, page: 99), from: 1).isEmpty)
        #expect(updates(in: state.update([presentation(), presentation(deckB)])).map(\.settledStrokeID) == [2])
        // A stroke in progress is cancelled with it.
        _ = state.receive(begin(3), from: 1)
        #expect(state.receive(begin(4, page: 99), from: 1) == [.performDrawing(.cancelStroke, from: 1, on: deckA)])
        #expect(updates(in: state.update([presentation(), presentation(deckB)])).map(\.settledStrokeID) == [4])
    }

    @Test func aNewStrokeReplacesOneThatHasNotEnded() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(1), from: 1)
        #expect(state.receive(begin(2), from: 1) == [.performDrawing(.beginStroke(page: 0, points: points, ink: .pen(.green)), from: 1, on: deckA)])
        #expect(updates(in: state.update([presentation(), presentation(deckB)])).map(\.settledStrokeID) == [1])
        // Ids increase; an old one starts nothing.
        #expect(state.receive(begin(1), from: 1).isEmpty)
        #expect(state.receive(begin(2), from: 1).isEmpty)
        #expect(state.receive(.endStroke(id: 2, points: RemotePoints([])), from: 1).count == 1)
    }

    // MARK: - Leaving

    @Test func leavingStopsTheSource() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(1), from: 1)
        // Stopping cancels the stroke in progress (`DocumentDrawings.stopDrawing`).
        #expect(state.controllerLeft(1) == [
            .perform(.pointerFinished, on: deckA), .performDrawing(.stopDrawing, from: 1, on: deckA),
        ])
        #expect(state.receive(begin(2), from: 1).isEmpty)
        #expect(state.controllerLeft(1).isEmpty)
    }

    @Test func selectingAnotherPresentationStopsTheSource() {
        var state = selectedState(isDrawing: true)
        _ = state.receive(begin(1), from: 1)
        let actions = state.receive(.selectPresentation(deckB, imageSize: size, features: vectors), from: 1)
        #expect(actions.prefix(2) == [.perform(.pointerFinished, on: deckA), .performDrawing(.stopDrawing, from: 1, on: deckA)])
        // Revisions go on, and the controller has to start again.
        #expect(updates(in: actions).map(\.revision) == [2])
        #expect(updates(in: actions).map(\.settledStrokeID) == [1])
        #expect(updates(in: state.receive(begin(2), from: 1)).map(\.settledStrokeID) == [2])
    }

    @Test func selectingTheSamePresentationAgainStopsTheSource() {
        var state = selectedState(isDrawing: true)
        let actions = state.receive(.selectPresentation(deckA, imageSize: size, features: vectors), from: 1)
        #expect(actions.first == .performDrawing(.stopDrawing, from: 1, on: deckA))
        #expect(updates(in: actions).first?.pages.count == 2)
    }

    @Test func selectingAClosedPresentationStopsTheSource() {
        var state = selectedState(isDrawing: true)
        let gone = PresentationID()
        #expect(state.receive(.selectPresentation(gone, imageSize: size, features: vectors), from: 1) == [
            .performDrawing(.stopDrawing, from: 1, on: deckA), .send(.presentationClosed(gone), to: 1),
        ])
        // Still no images with the drawing for the old selection.
        var deck = presentation()
        deck.currentDrawing = drawing
        #expect(imageRequests(in: state.update([deck, presentation(deckB)])).isEmpty)
        #expect(state.controllerLeft(1) == [.perform(.pointerFinished, on: deckA)])
    }

    /// A list sent before may still arrive after the selection, so an empty one is sent too.
    @Test func everySelectionSendsTheLiveStrokesOnce() {
        var state = selectedState()
        _ = state.update(deck(live: 2), at: start)
        // The end of the stroke is held back when the controller selects again.
        _ = state.update([presentation(), presentation(deckB)], at: start + .milliseconds(1))
        #expect(state.nextLiveStrokesSend != nil)
        let select = ControllerMessage.selectPresentation(deckA, imageSize: size, features: vectors)
        #expect(liveStrokes(in: state.receive(select, from: 1, at: start + .milliseconds(2))) == [[]])
        #expect(state.nextLiveStrokesSend == nil)
    }

    @Test func closingThePresentationEndsTheDrawing() {
        var state = selectedState(isDrawing: true)
        _ = state.update([presentation(deckB)])
        #expect(state.receive(begin(1), from: 1).isEmpty)
        let actions = state.receive(.selectPresentation(deckB, imageSize: size, features: vectors), from: 1)
        #expect(!actions.contains { if case .performDrawing = $0 { true } else { false } })
        #expect(updates(in: actions).count == 1)
    }

    // MARK: - Strokes in progress

    func deck(live points: Int, source: DrawingSource = .local, page: Int = 0) -> [HostedPresentation] {
        var deck = presentation()
        let stroke = DrawingStroke(color: .black, points: (0..<points).map { RelativePoint(x: Double($0) / 100, y: 0.5) })
        deck.liveStrokes = [source: LiveStroke(page: page, stroke: stroke)]
        return [deck, presentation(deckB)]
    }

    @Test func liveStrokesOfOthersOnShownPagesAreSent() {
        var state = selectedState()
        #expect(liveStrokes(in: state.update(deck(live: 2), at: start)).map { $0.map(\.points.values.count) } == [[4]])
        #expect(state.update(deck(live: 2, page: 1), at: start + .seconds(1)).count == 1)
        // Not on a shown page, and the controller's own.
        #expect(liveStrokes(in: state.update(deck(live: 2, page: 2), at: start + .seconds(2))) == [[]])
        #expect(state.update(deck(live: 2, source: source), at: start + .seconds(3)).isEmpty)
    }

    @Test func liveStrokesAreLimitedAndTheLastStateArrives() throws {
        var state = selectedState()
        var sent: [(time: Duration, points: Int)] = []
        func record(_ actions: [Action], at time: Duration) {
            sent += liveStrokes(in: actions).map { (time, $0.first?.points.values.count ?? 0) }
        }
        // 120 changes in one second.
        for change in 1...120 {
            let time = Duration.milliseconds(change * 1000 / 120)
            if let due = state.nextLiveStrokesSend, due <= start + time {
                record(state.sendDueLiveStrokes(at: start + time), at: time)
            }
            record(state.update(deck(live: change), at: start + time), at: time)
        }
        #expect((20...31).contains(sent.count))
        #expect(zip(sent, sent.dropFirst()).allSatisfy { $1.time - $0.time >= .milliseconds(33) })
        let due = try #require(state.nextLiveStrokesSend)
        #expect(state.sendDueLiveStrokes(at: due - .milliseconds(1)).isEmpty)
        #expect(liveStrokes(in: state.sendDueLiveStrokes(at: due)).first?.first?.points.values.count == 240)
        #expect(state.nextLiveStrokesSend == nil)
        #expect(state.sendDueLiveStrokes(at: due + .seconds(1)).isEmpty)
    }

    /// The committed stroke and its end as a stroke in progress go out together.
    @Test func aFinishedStrokeOfTheHostIsNotShownTwice() {
        var state = selectedState()
        _ = state.update(deck(live: 2), at: start)
        var finished = presentation()
        finished.currentDrawing = drawing
        let actions = state.update([finished, presentation(deckB)], at: start + .milliseconds(1))
        #expect(updates(in: actions).count == 1)
        #expect(liveStrokes(in: actions) == [[]])
        #expect(state.nextLiveStrokesSend == nil)
    }

    @Test func aChangeThatIsTakenBackSendsNothing() {
        var state = selectedState()
        _ = state.update(deck(live: 2), at: start)
        _ = state.update(deck(live: 3), at: start + .milliseconds(1))
        #expect(state.nextLiveStrokesSend != nil)
        _ = state.update(deck(live: 2), at: start + .milliseconds(2))
        #expect(state.nextLiveStrokesSend == nil)
    }
}
