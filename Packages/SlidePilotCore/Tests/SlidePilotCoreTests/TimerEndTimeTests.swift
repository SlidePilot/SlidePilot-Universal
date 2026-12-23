import Foundation
import SlidePilotCore
import Testing

// TIME-10 (#428): a timer set by end time is tied to the clock.
@Suite
struct TimerEndTimeTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    /// A timer that ends 600 s after `start`.
    private func timer(setDuration: Int = 0) -> PresentationTimer {
        var timer = PresentationTimer()
        if setDuration > 0 { timer.setTimer(seconds: setDuration) }
        timer.setEndTime(at(600), at: start)
        return timer
    }

    // MARK: - Tied to the clock

    @Test func runsAtOnceAndShowsTheTimeLeft() {
        let timer = timer()
        #expect(timer.mode == .timer)
        #expect(timer.isRunning)
        #expect(timer.endTime == at(600))
        #expect(timer.displayedSeconds(at: start) == 600)
        #expect(timer.displayedSeconds(at: at(0.5)) == 600)
        #expect(timer.displayedSeconds(at: at(1)) == 599)
        #expect(timer.displayedSeconds(at: at(599.5)) == 1)
    }

    @Test func reachesZeroAtTheEndTimeThenShowsOvertime() {
        let timer = timer()
        #expect(timer.displayedSeconds(at: at(600)) == 0)
        #expect(!timer.isOvertime(at: at(600)))
        #expect(timer.displayedSeconds(at: at(600.9)) == 0)
        #expect(timer.displayedSeconds(at: at(601)) == -1)
        #expect(timer.isOvertime(at: at(601)))
        #expect(timer.displayedSeconds(at: at(4_200)) == -3_600)
        #expect(timer.isRunning)
    }

    // The display counts like a timer set by duration that was started at the same moment.
    @Test func countsLikeADurationStartedAtTheSameMoment() {
        var byDuration = PresentationTimer()
        byDuration.setTimer(seconds: 600)
        byDuration.toggle(at: start)
        let byEndTime = timer()
        for seconds in [0, 0.25, 1, 59.999, 60, 599, 600, 600.5, 601, 725.75] {
            #expect(byEndTime.displayedSeconds(at: at(seconds)) == byDuration.displayedSeconds(at: at(seconds)))
        }
    }

    @Test func displayTicksOnWholeSecondsOfTheEndTime() {
        #expect(timer().tickAnchor == at(600))
    }

    @Test func warningsAndOvertimeWorkAsWithADuration() {
        let timer = timer()
        let thresholds = TimerWarningThresholds(firstMinutes: 5, secondMinutes: 1)
        #expect(timer.stage(at: at(299), thresholds: thresholds) == .normal)
        #expect(timer.stage(at: at(300), thresholds: thresholds) == .firstWarning)
        #expect(timer.stage(at: at(540), thresholds: thresholds) == .secondWarning)
        #expect(timer.stage(at: at(600), thresholds: thresholds) == .secondWarning)
        #expect(timer.stage(at: at(601), thresholds: thresholds) == .overtime)

        // A running end time signals each stage once (TIME-08).
        var signal = TimerWarningSignal(stage: timer.stage(at: start, thresholds: thresholds))
        #expect(signal.update(stage: timer.stage(at: at(300), thresholds: thresholds), isRunning: timer.isRunning) == .firstWarning)
        #expect(signal.update(stage: timer.stage(at: at(601), thresholds: thresholds), isRunning: timer.isRunning) == .overtime)
    }

    @Test func anEndTimeThatIsNotInTheFutureIsIgnored() {
        var timer = PresentationTimer()
        timer.setEndTime(start, at: start)
        timer.setEndTime(at(-60), at: start)
        #expect(timer == PresentationTimer())
    }

    @Test func aNewEndTimeReplacesTheOldOne() {
        var timer = timer()
        timer.setEndTime(at(900), at: at(100))
        #expect(timer.displayedSeconds(at: at(100)) == 800)
    }

    @Test func replacesARunningDurationAndKeepsItsSetTime() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 1_200)
        timer.toggle(at: at(-300))
        timer.setEndTime(at(600), at: start)
        #expect(timer.displayedSeconds(at: start) == 600)
        #expect(timer.timerDuration == 1_200)
    }

    // MARK: - Disabled commands

    @Test func startStopDoesNothing() {
        var timer = timer()
        let before = timer
        #expect(!timer.canToggle)
        timer.toggle(at: at(10))
        timer.setRunning(false, at: at(20))
        timer.setRunning(true, at: at(30))
        #expect(timer == before)
        // Also after the end time: only Reset Time ends the overtime.
        timer.toggle(at: at(700))
        timer.setRunning(false, at: at(700))
        #expect(timer == before)
        #expect(timer.displayedSeconds(at: at(700)) == -100)
    }

    @Test func autoStartDoesNotAffectIt() {
        var timer = timer()
        let before = timer
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(10))
        #expect(timer == before)
        // Still armed, so the stopwatch starts on the next slide after Turn Off Timer.
        timer.turnOffTimer()
        timer.nextSlideCommandWasUsed(fromPage: 3, at: at(20))
        #expect(timer.isRunning)
        #expect(timer.mode == .stopwatch)
    }

    @Test func resetTimeDoesNothingBeforeTheEnd() {
        var timer = timer(setDuration: 1_200)
        let before = timer
        #expect(!timer.canResetTime(at: at(599.9)))
        timer.resetTime(at: at(599.9))
        #expect(timer == before)
    }

    @Test func aTimerWithoutEndTimeCanAlwaysToggleAndReset() {
        var timer = PresentationTimer()
        #expect(timer.canToggle)
        #expect(timer.canResetTime(at: start))
        #expect(!timer.endTimeHasPassed(at: start))
        timer.setTimer(seconds: 60)
        #expect(timer.canToggle)
        #expect(timer.canResetTime(at: start))
    }

    // MARK: - Reset Time after the end

    @Test func resetTimeAfterTheEndFallsBackToTheLastSetDuration() {
        var timer = timer(setDuration: 1_200)
        #expect(timer.canResetTime(at: at(600)))
        timer.resetTime(at: at(725))
        #expect(timer.endTime == nil)
        #expect(timer.mode == .timer)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(800)) == 1_200)
        #expect(timer.canToggle)
        // Like every Reset Time it arms the auto-start from the first page (TIME-05).
        #expect(timer.autoStart == .onNextSlideFromFirstPage)
    }

    @Test func resetTimeAfterTheEndFallsBackToTheStopwatchWithoutASetDuration() {
        var timer = timer()
        timer.resetTime(at: at(600))
        #expect(timer.endTime == nil)
        #expect(timer.mode == .stopwatch)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(800)) == 0)
    }

    // MARK: - Set Timer and Turn Off Timer always work

    @Test func setTimerReplacesTheEndTime() {
        var timer = timer()
        timer.setTimer(seconds: 300)
        #expect(timer.endTime == nil)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(50)) == 300)
        #expect(timer.canToggle)
    }

    @Test func turnOffTimerGoesBackToTheStopwatch() {
        var timer = timer(setDuration: 1_200)
        timer.turnOffTimer()
        #expect(timer.endTime == nil)
        #expect(timer.mode == .stopwatch)
        #expect(!timer.isRunning)
        #expect(timer.timerDuration == 1_200)

        var passed = self.timer()
        passed.turnOffTimer()
        #expect(passed.mode == .stopwatch)
        #expect(passed.displayedSeconds(at: at(700)) == 0)
    }

    // MARK: - Time of day

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    @Test func aTimeOfDayLaterTodayIsToday() {
        let now = date(2026, 12, 22, 10, 17, 30)
        // Only hour and minute of the picked date count.
        let picked = date(2020, 1, 1, 11, 0, 42)
        let end = TimerEndTime.nextOccurrence(ofTimeOfDay: picked, after: now, calendar: calendar)
        #expect(end == date(2026, 12, 22, 11, 0))
        #expect(TimerEndTime.minutesLeft(until: end, at: now) == 43)
    }

    @Test func aPassedTimeOfDayMeansItsNextOccurrence() {
        let now = date(2026, 12, 22, 10, 17, 30)
        let end = TimerEndTime.nextOccurrence(ofTimeOfDay: date(2026, 12, 22, 9, 0), after: now, calendar: calendar)
        #expect(end == date(2026, 12, 23, 9, 0))
        #expect(TimerEndTime.minutesLeft(until: end, at: now) == 22 * 60 + 43)
    }

    @Test func theCurrentMinuteMeansTomorrow() {
        let now = date(2026, 12, 22, 10, 17, 30)
        let end = TimerEndTime.nextOccurrence(ofTimeOfDay: date(2026, 12, 22, 10, 17), after: now, calendar: calendar)
        #expect(end == date(2026, 12, 23, 10, 17))
        // Exactly on the minute it is not "after now" either.
        let onTheMinute = date(2026, 12, 22, 10, 17)
        #expect(TimerEndTime.nextOccurrence(ofTimeOfDay: onTheMinute, after: onTheMinute, calendar: calendar) == date(2026, 12, 23, 10, 17))
    }

    // 2027-03-28 has no 02:30 in Berlin: the end time is still in the future and that night.
    @Test func aTimeOfDayTheClockChangeSkipsStillGivesAFutureEndTime() {
        let now = date(2027, 3, 27, 23, 0)
        let end = TimerEndTime.nextOccurrence(ofTimeOfDay: date(2026, 12, 22, 2, 30), after: now, calendar: calendar)
        #expect(end > now)
        #expect(end <= date(2027, 3, 28, 3, 30))
    }

    @Test func minutesLeftRoundUp() {
        #expect(TimerEndTime.minutesLeft(until: at(600), at: start) == 10)
        #expect(TimerEndTime.minutesLeft(until: at(600), at: at(1)) == 10)
        #expect(TimerEndTime.minutesLeft(until: at(600), at: at(60)) == 9)
        #expect(TimerEndTime.minutesLeft(until: at(600), at: at(599)) == 1)
        #expect(TimerEndTime.minutesLeft(until: at(600), at: at(700)) == 0)
    }

    @Test func theSheetShowsTheNearestMinuteOfASetEndTime() {
        let end = date(2026, 12, 22, 11, 30)
        #expect(TimerEndTime.timeOfDay(of: end) == end)
        // A remote whose clock differs by some seconds (REM-04).
        #expect(TimerEndTime.timeOfDay(of: end.addingTimeInterval(-3)) == end)
        #expect(TimerEndTime.timeOfDay(of: end.addingTimeInterval(12.4)) == end)
    }

    @Test func theSuggestionIsTheSetDurationFromNowOnAFiveMinuteStep() {
        let now = date(2026, 12, 22, 10, 17, 30)
        #expect(TimerEndTime.suggestion(timerDuration: 20 * 60, at: now) == date(2026, 12, 22, 10, 40))
        #expect(TimerEndTime.suggestion(timerDuration: 0, at: now) == date(2026, 12, 22, 10, 50))
        #expect(TimerEndTime.suggestion(timerDuration: 0, at: now) > now)
    }

    // MARK: - Stored per document

    private func settings(mode: TimeMode?, duration: Int?, endTime: Date?) -> DocumentSettings {
        var settings = DocumentSettings()
        settings.timerMode = mode
        settings.timerDuration = duration
        settings.timerEndTime = endTime
        return settings
    }

    @Test func storesAndClearsTheEndTime() {
        var timer = timer(setDuration: 1_200)
        var settings = DocumentSettings()
        settings.storeTimer(of: timer)
        #expect(settings.timerEndTime == at(600))
        #expect(settings.timerMode == .timer)
        #expect(settings.timerDuration == 1_200)

        timer.resetTime(at: at(700))
        settings.storeTimer(of: timer)
        #expect(settings.timerEndTime == nil)
    }

    @Test func roundTripsInTheCompanionFile() throws {
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "talk.pdf", pageCount: 3),
            lastOpened: Date(timeIntervalSince1970: 1_800_000_000),
            settings: settings(mode: .timer, duration: 900, endTime: end)
        )
        let decoded = try CompanionFileFormat.decode(CompanionFileFormat.encode(entry)).entry
        #expect(decoded.settings.timerEndTime == end)
        // Files without it and damaged values read as "no end time".
        let decoder = JSONDecoder()
        #expect(try decoder.decode(DocumentSettings.self, from: Data("{}".utf8)).timerEndTime == nil)
        let damaged = try decoder.decode(DocumentSettings.self, from: Data(#"{"timerEndTime": [1], "timerDuration": 60}"#.utf8))
        #expect(damaged.timerEndTime == nil)
        #expect(damaged.timerDuration == 60)
    }

    @Test func reopeningContinuesAnEndTimeInTheFuture() {
        var timer = PresentationTimer()
        timer.applyStoredTimer(from: settings(mode: .timer, duration: 1_200, endTime: at(600)), at: at(100))
        #expect(timer.endTime == at(600))
        #expect(timer.isRunning)
        #expect(timer.displayedSeconds(at: at(100)) == 500)
        #expect(timer.timerDuration == 1_200)
    }

    @Test func reopeningDropsAPassedEndTime() {
        var timer = PresentationTimer()
        timer.applyStoredTimer(from: settings(mode: .timer, duration: 1_200, endTime: at(600)), at: at(600))
        #expect(timer.endTime == nil)
        // As #427 defines: the duration set last, stopped, with the auto-start of a new document.
        #expect(timer.mode == .timer)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(9_000)) == 1_200)
        #expect(timer.autoStart == .onAnyNextSlide)

        var withoutDuration = PresentationTimer()
        withoutDuration.applyStoredTimer(from: settings(mode: .timer, duration: 0, endTime: at(600)), at: at(9_000))
        #expect(withoutDuration == PresentationTimer())
    }

    // Import and takeover apply the stored settings again (NOTES-11, NOTES-12).
    @Test func applyingTheSameEndTimeAgainChangesNothing() {
        var timer = timer(setDuration: 1_200)
        let before = timer
        timer.applyStoredTimer(from: settings(mode: .timer, duration: 1_200, endTime: at(600)), at: at(100))
        #expect(timer == before)
    }

    @Test func storedSettingsWithoutEndTimeEndARunningOne() {
        var timer = timer()
        timer.applyStoredTimer(from: settings(mode: .timer, duration: 900, endTime: nil), at: at(100))
        #expect(timer.endTime == nil)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(200)) == 900)
    }

    // MARK: - SlidePilot files

    @Test func theEndTimeDoesNotTravelInSlidePilotFiles() throws {
        let stored = settings(mode: .timer, duration: 900, endTime: at(600))
        let file = SlidePilotFile(pdfFileName: "talk.pdf", pdfPageCount: 3, exportedAt: start, settings: stored)
        #expect(file.settings.timerEndTime == nil)
        #expect(file.settings.timerDuration == 900)

        // A file that carries one anyway does not set or replace it.
        var other = DocumentSettings()
        other.timerEndTime = at(900)
        #expect(stored.overridden(by: other).timerEndTime == at(600))
        #expect(DocumentSettings().overridden(by: other).timerEndTime == nil)
        #expect(!stored.isChanged(byOverriding: other))
    }

    // MARK: - Another device's end time (REM-04)

    @Test func aRemoteEndTimeIsPlacedOnThisDevicesClock() {
        let timer = PresentationTimer(endingIn: 432.5, timerDuration: 1_200, at: start)
        #expect(timer.endTime == at(432.5))
        #expect(timer.mode == .timer)
        #expect(timer.isRunning)
        #expect(timer.timerDuration == 1_200)
        #expect(timer.autoStart == .off)
        #expect(timer.displayedSeconds(at: start) == 433)

        let overtime = PresentationTimer(endingIn: -30.2, timerDuration: 0, at: start)
        #expect(overtime.displayedSeconds(at: start) == -30)
        #expect(overtime.canResetTime(at: start))
    }
}
