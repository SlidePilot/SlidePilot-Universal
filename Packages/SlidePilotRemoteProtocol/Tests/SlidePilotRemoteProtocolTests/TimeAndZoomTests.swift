import CoreGraphics
import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

@Suite("Remote time and zoom on the wire (REM-04, REM-05, ADR 0017)")
struct TimeAndZoomWireTests {
    let deck = PresentationID()

    @Test func timeOfAHostTimer() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        var timer = PresentationTimer()
        timer.setTimer(seconds: 300)
        timer.toggle(at: start)
        let time = RemoteTime(timer, at: start.addingTimeInterval(12.5))
        #expect(time == RemoteTime(mode: .timer, timerDuration: 300, elapsed: 12.5, isRunning: true, acceptsEndTime: true))
    }

    @Test func controllerContinuesTheTimeFromReceipt() {
        let received = Date(timeIntervalSinceReferenceDate: 9_000)
        let timer = RemoteTime(mode: .timer, timerDuration: 300, elapsed: 12.5, isRunning: true).timer(at: received)
        #expect(timer.mode == .timer)
        #expect(timer.displayedSeconds(at: received) == 288)
        #expect(timer.displayedSeconds(at: received.addingTimeInterval(1)) == 287)
    }

    @Test func zoomOfAndToSlideZoom() {
        let zoom = SlideZoom(scale: 2, origin: CGPoint(x: 0.25, y: 0.5))
        #expect(RemoteZoom(zoom) == RemoteZoom(scale: 2, x: 0.25, y: 0.5))
        #expect(RemoteZoom(zoom).slideZoom == zoom)
    }

    @Test func zoomFromThePeerIsLimitedToTheSlide() throws {
        let json = #"{"type":"setZoom","payload":{"zoom":{"scale":50,"x":3,"y":-2},"slideIndex":0,"animated":true}}"#
        guard case .setZoom(let zoom, slideIndex: 0, animated: true)? = try ControllerMessage.fromWire(Data(json.utf8)) else {
            Issue.record("no zoom")
            return
        }
        #expect(zoom.slideZoom == SlideZoom(scale: SlideZoom.maximumScale, origin: CGPoint(x: 1, y: 0)))
    }

    @Test func unknownTimeModeIsSkippedNotRejected() throws {
        let id = deck.rawValue.uuidString
        let json = #"{"type":"time","payload":{"presentationID":"\#(id)","time":{"mode":"countdownToLunch","timerDuration":0,"elapsed":0,"isRunning":false}}}"#
        #expect(try HostMessage.fromWire(Data(json.utf8)) == nil)
    }

    @Test func unknownFieldsInTimeAndZoomAreIgnored() throws {
        let id = deck.rawValue.uuidString
        let time = #"{"type":"time","payload":{"presentationID":"\#(id)","time":{"mode":"stopwatch","timerDuration":0,"elapsed":3,"isRunning":true,"lap":1}}}"#
        #expect(try HostMessage.fromWire(Data(time.utf8)) == .time(deck, RemoteTime(mode: .stopwatch, timerDuration: 0, elapsed: 3, isRunning: true)))
        let zoom = #"{"type":"zoom","payload":{"presentationID":"\#(id)","zoom":{"scale":2,"x":0,"y":0,"rotation":0}}}"#
        #expect(try HostMessage.fromWire(Data(zoom.utf8)) == .zoom(deck, RemoteZoom(scale: 2, x: 0, y: 0)))
    }

    @Test func malformedTimeAndZoomAreRejected() {
        #expect(throws: RemoteProtocolError.invalidMessage) {
            try ControllerMessage.fromWire(Data(#"{"type":"setTimer","payload":"ten"}"#.utf8))
        }
        #expect(throws: RemoteProtocolError.invalidMessage) {
            try ControllerMessage.fromWire(Data(#"{"type":"setZoom","payload":{"zoom":{"scale":2,"x":0,"y":0},"animated":true}}"#.utf8))
        }
    }
}

@Suite("Remote host state: time and zoom (REM-04, REM-05)")
struct HostTimeAndZoomTests {
    typealias State = RemoteHostState<Int>

    let deckA = PresentationID()
    let deckB = PresentationID()
    let size = PixelSize(width: 800, height: 600)

    func presentation(_ id: PresentationID, timer: PresentationTimer = PresentationTimer(), zoom: SlideZoom = SlideZoom(), slide: Int = 0) -> HostedPresentation {
        HostedPresentation(
            id: id, title: "Talk", slideIndex: slide, slideCount: 5, curtain: .none, notesRTF: nil, contentVersion: 0,
            timer: timer, zoom: zoom
        )
    }

    var runningTimer: PresentationTimer {
        var timer = PresentationTimer()
        timer.toggle(at: Date(timeIntervalSinceReferenceDate: 0))
        return timer
    }

    let zoomed = SlideZoom(scale: 2, origin: CGPoint(x: 0.5, y: 0.5))

    func selectedState(_ presentations: [HostedPresentation]? = nil) -> State {
        var state = State()
        _ = state.update(presentations ?? [presentation(deckA)])
        _ = state.controllerVerified(1)
        _ = state.receive(.selectPresentation(deckA, imageSize: size), from: 1)
        return state
    }

    @Test func selectionSendsTimeAndZoomBeforeTheImages() {
        var state = State()
        _ = state.update([presentation(deckA, timer: runningTimer, zoom: zoomed)])
        _ = state.controllerVerified(1)
        let actions = state.receive(.selectPresentation(deckA, imageSize: size), from: 1)
        #expect(actions.count == 4)
        #expect(actions[1] == .sendTime(runningTimer, of: deckA, to: 1))
        #expect(actions[2] == .send(.zoom(deckA, RemoteZoom(zoomed)), to: 1))
        guard case .sendImages = actions[3] else {
            Issue.record("images last")
            return
        }
    }

    @Test func timeChangeSendsOnlyTheTime() {
        var state = selectedState()
        #expect(state.update([presentation(deckA, timer: runningTimer)]) == [.sendTime(runningTimer, of: deckA, to: 1)])
        #expect(state.update([presentation(deckA, timer: runningTimer)]).isEmpty)
    }

    @Test func zoomChangeSendsOnlyTheZoom() {
        var state = selectedState()
        #expect(state.update([presentation(deckA, zoom: zoomed)]) == [.send(.zoom(deckA, RemoteZoom(zoomed)), to: 1)])
        #expect(state.update([presentation(deckA, zoom: zoomed)]).isEmpty)
        #expect(state.update([presentation(deckA)]) == [.send(.zoom(deckA, RemoteZoom(SlideZoom())), to: 1)])
    }

    @Test func otherPresentationsDoNotSendTimeOrZoom() {
        var state = selectedState([presentation(deckA), presentation(deckB)])
        #expect(state.update([presentation(deckA), presentation(deckB, timer: runningTimer, zoom: zoomed)]).isEmpty)
    }

    @Test func reconnectSendsTimeAndZoomAgain() {
        var state = selectedState([presentation(deckA, timer: runningTimer)])
        _ = state.controllerLeft(1)
        _ = state.controllerVerified(1)
        let actions = state.receive(.selectPresentation(deckA, imageSize: size), from: 1)
        #expect(actions.contains(.sendTime(runningTimer, of: deckA, to: 1)))
        #expect(actions.contains(.send(.zoom(deckA, RemoteZoom(SlideZoom())), to: 1)))
    }

    @Test func commandsApplyToTheSelection() {
        var state = selectedState()
        #expect(state.receive(.setTimeRunning(true), from: 1) == [.perform(.setTimeRunning(true), on: deckA)])
        #expect(state.receive(.resetTime, from: 1) == [.perform(.resetTime, on: deckA)])
        #expect(state.receive(.setTimer(seconds: 600), from: 1) == [.perform(.setTimer(seconds: 600), on: deckA)])
        #expect(state.receive(.turnOffTimer, from: 1) == [.perform(.turnOffTimer, on: deckA)])
        #expect(state.receive(.setZoom(RemoteZoom(zoomed), slideIndex: 0, animated: true), from: 1) == [.perform(.setZoom(zoomed, animated: true), on: deckA)])
    }

    // PRE-03: a zoom still on its way when the slide changed does not zoom the new slide.
    @Test func zoomForAnotherSlideIsIgnored() {
        var state = selectedState()
        _ = state.update([presentation(deckA, slide: 1)])
        #expect(state.receive(.setZoom(RemoteZoom(zoomed), slideIndex: 0, animated: false), from: 1).isEmpty)
        #expect(state.receive(.setZoom(RemoteZoom(zoomed), slideIndex: 1, animated: false), from: 1) == [.perform(.setZoom(zoomed, animated: false), on: deckA)])
    }

    @Test func zoomCommandIsLimitedToTheSlide() {
        var state = selectedState()
        let actions = state.receive(.setZoom(RemoteZoom(scale: 9, x: 4, y: .nan), slideIndex: 0, animated: false), from: 1)
        #expect(actions == [.perform(.setZoom(SlideZoom(), animated: false), on: deckA)])
    }

    @Test func unverifiedOrUnselectedControllersCannotCommand() {
        var state = State()
        _ = state.update([presentation(deckA)])
        #expect(state.receive(.setTimeRunning(true), from: 1).isEmpty)
        _ = state.controllerVerified(1)
        #expect(state.receive(.setTimeRunning(true), from: 1).isEmpty)
        #expect(state.receive(.setZoom(RemoteZoom(zoomed), slideIndex: 0, animated: true), from: 1).isEmpty)
    }
}

@Suite("Remote controller state: time and zoom (REM-04, REM-05)")
struct ControllerTimeAndZoomTests {
    let deckA = PresentationSummary(id: PresentationID(), title: "Talk A", slideCount: 5)
    let deckB = PresentationSummary(id: PresentationID(), title: "Talk B", slideCount: 3)
    let received = Date(timeIntervalSinceReferenceDate: 1_000)
    let time = RemoteTime(mode: .stopwatch, timerDuration: 0, elapsed: 10, isRunning: true)
    let zoom = SlideZoom(scale: 2, origin: CGPoint(x: 0.5, y: 0))

    func selectedState() -> RemoteControllerState {
        var state = RemoteControllerState()
        state.connectionVerified()
        _ = state.receive(.presentations([deckA, deckB]))
        _ = state.select(deckA.id)
        return state
    }

    /// Deck A selected; the host sent its time and zoom.
    func stateWithTimeAndZoom() -> RemoteControllerState {
        var state = selectedState()
        _ = state.receive(.time(deckA.id, time), at: received)
        _ = state.receive(.zoom(deckA.id, RemoteZoom(zoom)))
        _ = state.receive(.status(PresentationStatus(presentationID: deckA.id, slideIndex: 2, slideCount: 5, curtain: .none, notesRTF: nil)))
        return state
    }

    // ADR 0017: a host older than 2.1 never sends them, so the views hide the controls.
    @Test func nothingUntilTheHostSendsIt() {
        let state = selectedState()
        #expect(state.timer == nil)
        #expect(state.zoom == nil)
        #expect(state.command(.setTimeRunning(true)).isEmpty)
        #expect(state.command(.resetTime).isEmpty)
        #expect(state.command(.setTimer(seconds: 60)).isEmpty)
        #expect(state.command(.turnOffTimer).isEmpty)
        #expect(state.command(.setZoom(zoom, animated: true)).isEmpty)
    }

    @Test func timeContinuesFromReceipt() throws {
        let state = stateWithTimeAndZoom()
        let timer = try #require(state.timer)
        #expect(timer.isRunning)
        #expect(timer.displayedSeconds(at: received.addingTimeInterval(5)) == 15)
        #expect(state.zoom == zoom)
    }

    @Test func otherPresentationsAreIgnored() {
        var state = selectedState()
        _ = state.receive(.time(deckB.id, time), at: received)
        _ = state.receive(.zoom(deckB.id, RemoteZoom(zoom)))
        #expect(state.timer == nil)
        #expect(state.zoom == nil)
    }

    @Test func commandsOnceTheHostSentTimeAndZoom() {
        let state = stateWithTimeAndZoom()
        #expect(state.command(.setTimeRunning(false)) == [.setTimeRunning(false)])
        #expect(state.command(.resetTime) == [.resetTime])
        #expect(state.command(.setTimer(seconds: 60)) == [.setTimer(seconds: 60)])
        #expect(state.command(.turnOffTimer) == [.turnOffTimer])
        #expect(state.command(.setZoom(zoom, animated: false)) == [.setZoom(RemoteZoom(zoom), slideIndex: 2, animated: false)])
    }

    @Test func forgottenWithTheSelection() {
        var state = stateWithTimeAndZoom()
        _ = state.select(deckB.id)
        #expect(state.timer == nil)
        #expect(state.zoom == nil)

        state = stateWithTimeAndZoom()
        _ = state.deselect()
        #expect(state.timer == nil)
        #expect(state.zoom == nil)

        state = stateWithTimeAndZoom()
        _ = state.receive(.presentationClosed(deckA.id))
        #expect(state.timer == nil)
        #expect(state.zoom == nil)

        state = stateWithTimeAndZoom()
        state.connectionVerified()
        #expect(state.timer == nil)
        #expect(state.zoom == nil)
    }
}

/// TIME-08 (#299): the host sends its timer warnings with the time, so the controller warns at
/// the same moments.
@Suite("Remote timer warnings (TIME-08, ADR 0017)")
struct RemoteTimerWarningsTests {
    let deck = PresentationID()
    let warnings = TimerWarningThresholds(firstMinutes: 10, secondMinutes: 2)

    @Test func timeCarriesTheWarningsOverTheWire() throws {
        let time = RemoteTime(PresentationTimer(), warnings: warnings, at: Date(timeIntervalSinceReferenceDate: 0))
        #expect(time.warnings == RemoteTimerWarnings(firstMinutes: 10, secondMinutes: 2))
        let message = HostMessage.time(deck, time)
        #expect(try HostMessage.fromWire(message.wireData()) == message)
        #expect(time.warnings?.thresholds == warnings)
    }

    // A host older than this change sends no warnings.
    @Test func timeWithoutWarningsDecodes() throws {
        let id = deck.rawValue.uuidString
        let json = #"{"type":"time","payload":{"presentationID":"\#(id)","time":{"mode":"timer","timerDuration":60,"elapsed":0,"isRunning":false}}}"#
        let message = try #require(try HostMessage.fromWire(Data(json.utf8)))
        guard case .time(_, let time) = message else {
            Issue.record("no time")
            return
        }
        #expect(time.warnings == nil)
    }

    @Test func negativeMinutesCountAsOff() {
        #expect(RemoteTimerWarnings(firstMinutes: -3, secondMinutes: 1).thresholds == TimerWarningThresholds(firstMinutes: 0, secondMinutes: 1))
    }

    @Test func changedWarningsResendTheTime() {
        let size = PixelSize(width: 800, height: 600)
        func presentation(_ warnings: TimerWarningThresholds) -> HostedPresentation {
            HostedPresentation(
                id: deck, title: "Talk", slideIndex: 0, slideCount: 5, curtain: .none, notesRTF: nil, contentVersion: 0,
                timerWarnings: warnings
            )
        }
        var state = RemoteHostState<Int>()
        _ = state.update([presentation(.default)])
        _ = state.controllerVerified(1)
        let actions = state.receive(.selectPresentation(deck, imageSize: size), from: 1)
        #expect(actions.contains(.sendTime(PresentationTimer(), warnings: .default, of: deck, to: 1)))
        #expect(state.update([presentation(warnings)]) == [.sendTime(PresentationTimer(), warnings: warnings, of: deck, to: 1)])
        #expect(state.update([presentation(warnings)]).isEmpty)
    }

    @Test func controllerKeepsTheHostsWarningsWithTheSelection() {
        let summary = PresentationSummary(id: deck, title: "Talk", slideCount: 5)
        var state = RemoteControllerState()
        state.connectionVerified()
        _ = state.receive(.presentations([summary]))
        _ = state.select(deck)
        #expect(state.timerWarnings == nil)
        let time = RemoteTime(mode: .timer, timerDuration: 600, elapsed: 0, isRunning: true, warnings: RemoteTimerWarnings(warnings))
        _ = state.receive(.time(deck, time), at: Date(timeIntervalSinceReferenceDate: 0))
        #expect(state.timerWarnings == warnings)
        _ = state.receive(.time(deck, RemoteTime(mode: .timer, timerDuration: 600, elapsed: 0, isRunning: true)), at: Date(timeIntervalSinceReferenceDate: 1))
        #expect(state.timerWarnings == nil)
        _ = state.receive(.time(deck, time), at: Date(timeIntervalSinceReferenceDate: 2))
        _ = state.deselect()
        #expect(state.timerWarnings == nil)
    }
}
