import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

/// TIME-10 (#428): a timer set by end time between host and controller, and with peers
/// older than 2.3 (ADR 0017).
@Suite("Remote end time (TIME-10, REM-04, REM-05)")
struct RemoteEndTimeTests {
    let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let deck = PresentationSummary(id: PresentationID(), title: "Talk", slideCount: 5)

    func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    /// A host timer that ends 600 s after `start`, with 20 minutes set before.
    var hostTimer: PresentationTimer {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 1_200)
        timer.setEndTime(at(600), at: start)
        return timer
    }

    // MARK: - Host → controller

    @Test func theHostSendsTheTimeLeftAsARunningTimer() {
        let time = RemoteTime(hostTimer, at: at(100.4))
        #expect(time.mode == .timer)
        #expect(time.isRunning)
        #expect(time.timerDuration == 500)
        #expect(abs(time.elapsed - 0.4) < 0.000_001)
        #expect(time.endTime == RemoteEndTime(setDuration: 1_200))
        #expect(time.acceptsEndTime == true)
    }

    @Test func inOvertimeTheHostSendsTheTimeSinceTheEnd() {
        let time = RemoteTime(hostTimer, at: at(630.2))
        #expect(time.timerDuration == 0)
        #expect(abs(time.elapsed - 30.2) < 0.000_001)
        #expect(time.isRunning)
        #expect(time.endTime != nil)
    }

    // The controller's clock may differ from the host's (TIME-07): it only uses the time left.
    @Test func theControllerCountsDownToTheEndOnItsOwnClock() {
        let received = Date(timeIntervalSinceReferenceDate: 77)
        let timer = RemoteTime(hostTimer, at: at(100.4)).timer(at: received)
        #expect(timer.endTime != nil)
        #expect(!timer.canToggle)
        #expect(!timer.canResetTime(at: received))
        #expect(timer.timerDuration == 1_200)
        #expect(timer.displayedSeconds(at: received) == hostTimer.displayedSeconds(at: at(100.4)))
        #expect(timer.displayedSeconds(at: received.addingTimeInterval(499.6)) == 0)
        #expect(timer.canResetTime(at: received.addingTimeInterval(499.6)))
        #expect(timer.displayedSeconds(at: received.addingTimeInterval(520)) == hostTimer.displayedSeconds(at: at(620.4)))
    }

    // A controller older than 2.3 does not know `endTime`: the other fields alone give it a
    // running timer with the same value.
    @Test(arguments: [0, 0.4, 100.4, 599.5, 600, 600.7, 630.2, 4_000])
    func anOlderControllerShowsTheSameCountdown(sentAfter: TimeInterval) {
        let time = RemoteTime(hostTimer, at: at(sentAfter))
        let received = Date(timeIntervalSinceReferenceDate: 77)
        let legacy = PresentationTimer(
            mode: time.mode.timeMode, timerDuration: time.timerDuration, elapsed: time.elapsed, isRunning: time.isRunning, at: received
        )
        #expect(legacy.isRunning)
        for later in [0, 0.3, 1, 59.7, 600] {
            #expect(legacy.displayedSeconds(at: received.addingTimeInterval(later)) == hostTimer.displayedSeconds(at: at(sentAfter + later)))
        }
    }

    @Test func theEndTimeTravelsOverTheWire() throws {
        let message = HostMessage.time(deck.id, RemoteTime(hostTimer, warnings: .default, at: at(100.4)))
        #expect(try HostMessage.fromWire(message.wireData()) == message)
    }

    // A host older than 2.3 sends neither field.
    @Test func timeOfAnOlderHostDecodesWithoutEndTime() throws {
        let json = #"{"type":"time","payload":{"presentationID":"\#(deck.id.rawValue.uuidString)","time":{"mode":"timer","timerDuration":60,"elapsed":0,"isRunning":false}}}"#
        guard case .time(_, let time)? = try HostMessage.fromWire(Data(json.utf8)) else {
            Issue.record("not a time message")
            return
        }
        #expect(time.endTime == nil)
        #expect(time.acceptsEndTime == nil)
        #expect(time.timer(at: start).endTime == nil)
    }

    @Test func aTimerWithoutEndTimeStillSaysTheHostAcceptsOne() {
        let time = RemoteTime(PresentationTimer(), at: start)
        #expect(time.endTime == nil)
        #expect(time.acceptsEndTime == true)
    }

    // MARK: - Host state

    @Test func settingAnEndTimeResendsTheTime() {
        typealias State = RemoteHostState<Int>
        func presentation(_ timer: PresentationTimer) -> HostedPresentation {
            HostedPresentation(
                id: deck.id, title: "Talk", slideIndex: 0, slideCount: 5, curtain: .none, notesRTF: nil, contentVersion: 0, timer: timer
            )
        }
        var plain = PresentationTimer()
        plain.setTimer(seconds: 1_200)
        var state = State()
        _ = state.update([presentation(plain)])
        _ = state.controllerVerified(1)
        _ = state.receive(.selectPresentation(deck.id, imageSize: PixelSize(width: 800, height: 600)), from: 1)
        #expect(state.update([presentation(hostTimer)]) == [.sendTime(hostTimer, warnings: .default, of: deck.id, to: 1)])
        // The end time passing changes nothing in the timer, so nothing is sent again.
        #expect(state.update([presentation(hostTimer)]).isEmpty)
    }

    @Test func theHostPassesOnAnEndTimeCommand() {
        typealias State = RemoteHostState<Int>
        var state = State()
        _ = state.update([HostedPresentation(id: deck.id, title: "Talk", slideIndex: 0, slideCount: 5, curtain: .none, notesRTF: nil, contentVersion: 0)])
        _ = state.controllerVerified(1)
        // Not before a presentation is selected.
        #expect(state.receive(.setEndTime(secondsSince1970: 1_800_003_600), from: 1).isEmpty)
        _ = state.receive(.selectPresentation(deck.id, imageSize: PixelSize(width: 800, height: 600)), from: 1)
        #expect(
            state.receive(.setEndTime(secondsSince1970: 1_800_003_600), from: 1)
                == [.perform(.setEndTime(Date(timeIntervalSince1970: 1_800_003_600)), on: deck.id)]
        )
        // Values no date can hold are dropped.
        #expect(state.receive(.setEndTime(secondsSince1970: .infinity), from: 1).isEmpty)
        #expect(state.receive(.setEndTime(secondsSince1970: .nan), from: 1).isEmpty)
        #expect(state.receive(.setEndTime(secondsSince1970: 1e300), from: 1).isEmpty)
    }

    @Test func aMalformedEndTimeCommandIsRejected() {
        #expect(throws: RemoteProtocolError.invalidMessage) {
            try ControllerMessage.fromWire(Data(#"{"type":"setEndTime","payload":"noon"}"#.utf8))
        }
    }

    // MARK: - Controller state

    func controller(receiving time: RemoteTime) -> RemoteControllerState {
        var state = RemoteControllerState()
        state.connectionVerified()
        _ = state.receive(.presentations([deck]))
        _ = state.select(deck.id)
        _ = state.receive(.time(deck.id, time), at: start)
        return state
    }

    @Test func theControllerSendsAnEndTimeToAHostThatAcceptsIt() {
        let state = controller(receiving: RemoteTime(PresentationTimer(), at: start))
        #expect(state.acceptsEndTime)
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        #expect(state.command(.setEndTime(end)) == [.setEndTime(secondsSince1970: 1_800_003_600)])
    }

    // An older host would skip the message, so the app offers no end time there.
    @Test func theControllerSendsNoEndTimeToAnOlderHost() {
        let state = controller(receiving: RemoteTime(mode: .stopwatch, timerDuration: 0, elapsed: 0, isRunning: false))
        #expect(!state.acceptsEndTime)
        #expect(state.command(.setEndTime(at(600))).isEmpty)
        #expect(state.command(.setTimer(seconds: 60)) == [.setTimer(seconds: 60)])
    }

    @Test func theControllerFollowsTheHostsEndTime() throws {
        var state = controller(receiving: RemoteTime(hostTimer, at: at(100)))
        let timer = try #require(state.timer)
        #expect(timer.endTime == at(500))
        // Reset Time after the end: the host falls back to the set duration and says so.
        var reset = hostTimer
        reset.resetTime(at: at(700))
        _ = state.receive(.time(deck.id, RemoteTime(reset, at: at(700))), at: at(600))
        let after = try #require(state.timer)
        #expect(after.endTime == nil)
        #expect(!after.isRunning)
        #expect(after.displayedSeconds(at: at(600)) == 1_200)
    }

    @Test func acceptanceIsForgottenWithTheSelection() {
        var state = controller(receiving: RemoteTime(PresentationTimer(), at: start))
        _ = state.receive(.presentationClosed(deck.id))
        #expect(!state.acceptsEndTime)
    }
}
