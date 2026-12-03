import Foundation
import SlidePilotCore
import Testing

@Suite
struct BreakCountdownTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000.25)

    private func after(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    @Test func countsDownWholeSecondsAndStaysAtZero() {
        let countdown = BreakCountdown(seconds: 300, at: start)
        #expect(countdown.remainingSeconds(at: start) == 300)
        #expect(countdown.remainingSeconds(at: after(0.9)) == 300)
        #expect(countdown.remainingSeconds(at: after(1)) == 299)
        #expect(countdown.remainingSeconds(at: after(299.5)) == 1)
        #expect(!countdown.isFinished(at: after(299.5)))
        #expect(countdown.remainingSeconds(at: after(300)) == 0)
        #expect(countdown.isFinished(at: after(300)))
        // No overtime.
        #expect(countdown.remainingSeconds(at: after(100_000)) == 0)
        #expect(countdown.remainingSeconds(at: .distantFuture) == 0)
    }

    // Every tick of the display shows the next second, without skips or repeats.
    @Test func everyTickChangesTheValue() {
        let countdown = BreakCountdown(seconds: 1800, at: start)
        for tick in 0...1800 {
            #expect(countdown.remainingSeconds(at: after(TimeInterval(tick))) == 1800 - tick)
        }
    }

    // TIME-07: the wall clock decides, also after sleep or a clock jump.
    @Test func clockSetBackNeverShowsMoreThanTheDuration() {
        let countdown = BreakCountdown(seconds: 60, at: start)
        #expect(countdown.remainingSeconds(at: after(-3600)) == 60)
        #expect(countdown.remainingSeconds(at: .distantPast) == 60)
    }

    @Test func clockSetBackAfterTheEndStaysAtZero() {
        var countdown = BreakCountdown(seconds: 60, at: start)
        countdown.update(at: after(59))
        #expect(!countdown.hasFinished)
        countdown.update(at: after(60))
        #expect(countdown.hasFinished)
        #expect(countdown.remainingSeconds(at: after(10)) == 0)
        #expect(countdown.isFinished(at: after(10)))
    }

    @Test func addMinuteExtendsARunningBreak() {
        var countdown = BreakCountdown(seconds: 300, at: start)
        countdown.addMinute(at: after(30))
        #expect(countdown.remainingSeconds(at: after(30)) == 330)
        #expect(countdown.start == start)
        #expect(countdown.duration == 360)
    }

    @Test(arguments: [false, true])
    func addMinuteAtZeroStartsANewMinute(isRecorded: Bool) {
        var countdown = BreakCountdown(seconds: 5, at: start)
        if isRecorded { countdown.update(at: after(5)) }
        countdown.addMinute(at: after(20))
        #expect(!countdown.hasFinished)
        #expect(countdown.remainingSeconds(at: after(20)) == 60)
        #expect(countdown.remainingSeconds(at: after(50)) == 30)
    }

    @Test(arguments: [(0, 1), (-5, 1), (300, 300), (1_000_000, BreakCountdown.maximumSeconds)])
    func durationIsClamped(seconds: Int, expected: Int) {
        #expect(BreakCountdown(seconds: seconds, at: start).duration == expected)
    }

    @Test(arguments: [(0, "0:00"), (59, "0:59"), (300, "5:00"), (1800, "30:00"), (3599, "59:59"), (3600, "1:00:00")])
    func text(seconds: Int, expected: String) {
        #expect(BreakCountdown.text(seconds: seconds, locale: Locale(identifier: "en_US")) == expected)
    }
}

/// One thing covers the presentation at a time: a break or a curtain (CUR-04).
@Suite
struct BreakAndCurtainTests {
    @Test func startingABreakHidesTheCurtainAndKeepsItsColor() {
        var state = CurtainState(shown: .white)
        state.breakCountdown = BreakCountdown(seconds: 60)
        #expect(state.shown == .none)
        #expect(state.color == .white)
        #expect(state.breakCountdown != nil)
    }

    @Test func showingACurtainEndsTheBreak() {
        var state = CurtainState()
        state.breakCountdown = BreakCountdown(seconds: 60)
        state.shown.toggle(.black)
        #expect(state.shown == .black)
        #expect(state.breakCountdown == nil)

        state.breakCountdown = BreakCountdown(seconds: 60)
        state.toggle()
        #expect(state.shown == .black)
        #expect(state.breakCountdown == nil)
    }

    @Test func hidingTheCurtainOrChoosingItsColorKeepsTheBreak() {
        var state = CurtainState()
        state.breakCountdown = BreakCountdown(seconds: 60)
        state.shown = .none
        state.setColor(.white)
        #expect(state.breakCountdown != nil)
    }

    @Test func endingTheBreakShowsTheSlide() {
        var state = CurtainState(shown: .black)
        state.breakCountdown = BreakCountdown(seconds: 60)
        state.breakCountdown = nil
        #expect(state.shown == .none)
    }

    // Space, Return and Escape end a break at any time.
    @Test func endBreak() {
        var state = CurtainState()
        let endedNothing = state.endBreak()
        #expect(!endedNothing)
        state.breakCountdown = BreakCountdown(seconds: 60)
        let ended = state.endBreak()
        #expect(ended)
        #expect(state.breakCountdown == nil)
    }

    // The slide-change keys end it only once 0:00 is reached.
    @Test func endFinishedBreak() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var state = CurtainState()
        let endedNothing = state.endFinishedBreak(at: start)
        #expect(!endedNothing)
        state.breakCountdown = BreakCountdown(seconds: 60, at: start)
        let endedEarly = state.endFinishedBreak(at: start.addingTimeInterval(59))
        #expect(!endedEarly)
        #expect(state.breakCountdown != nil)
        let ended = state.endFinishedBreak(at: start.addingTimeInterval(60))
        #expect(ended)
        #expect(state.breakCountdown == nil)
        let endedTwice = state.endFinishedBreak(at: start.addingTimeInterval(61))
        #expect(!endedTwice)
    }
}

// The break screen says when the break ends (CUR-04, "Back at 14:30").
@Suite
struct BreakEndTimeTests {
    /// The start of a minute.
    private let minute = Date(timeIntervalSinceReferenceDate: 800_000_000 - 800_000_000.truncatingRemainder(dividingBy: 60))
    private let utc = TimeZone(identifier: "UTC")!

    @Test func endIsStartPlusDuration() {
        let countdown = BreakCountdown(seconds: 300, at: minute)
        #expect(countdown.end == minute.addingTimeInterval(300))
        #expect(countdown.endTime(at: minute) == minute.addingTimeInterval(300))
    }

    // Without seconds on screen, the time is the minute by which the break is surely over.
    @Test func endTimeRoundsUpToTheMinute() {
        let countdown = BreakCountdown(seconds: 300, at: minute.addingTimeInterval(40))
        #expect(countdown.endTime(at: minute) == minute.addingTimeInterval(360))
    }

    @Test func endTimeFollowsAddOneMinute() {
        var countdown = BreakCountdown(seconds: 300, at: minute)
        countdown.addMinute(at: minute.addingTimeInterval(10))
        #expect(countdown.endTime(at: minute.addingTimeInterval(10)) == minute.addingTimeInterval(360))
    }

    @Test func endTimeIsGoneAtZero() {
        var countdown = BreakCountdown(seconds: 60, at: minute)
        #expect(countdown.endTime(at: minute.addingTimeInterval(59.5)) != nil)
        #expect(countdown.endTime(at: minute.addingTimeInterval(60)) == nil)
        countdown.update(at: minute.addingTimeInterval(60))
        // Also when the clock is set back afterwards.
        #expect(countdown.endTime(at: minute) == nil)
        // A minute added at 0:00 shows a new end.
        countdown.addMinute(at: minute.addingTimeInterval(70))
        #expect(countdown.endTime(at: minute.addingTimeInterval(70)) == minute.addingTimeInterval(180))
    }

    @Test(arguments: [("en_US", "2:30 PM"), ("de_DE", "14:30"), ("fr_FR", "14:30")])
    func endTextUsesTheSystemTimeFormat(locale: String, expected: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 14, minute: 30)))
        let text = BreakCountdown.endText(end, locale: Locale(identifier: locale), timeZone: utc)
        // The 12-hour format puts a narrow no-break space before PM.
        #expect(text.replacing("\u{202F}", with: " ") == expected)
    }
}
