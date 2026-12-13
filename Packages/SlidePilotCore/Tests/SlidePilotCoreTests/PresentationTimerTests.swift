import Foundation
import SlidePilotCore
import Testing

@Suite
struct PresentationTimerTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    // TIME-04: the app starts in stopwatch mode.
    @Test func startsStoppedInStopwatchModeAtZero() {
        let timer = PresentationTimer()
        #expect(timer.mode == .stopwatch)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(100)) == 0)
        #expect(timer.tickAnchor == nil)
    }

    // TIME-02: counts up in whole seconds once a full second has passed.
    @Test func stopwatchCountsUp() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        #expect(timer.isRunning)
        #expect(timer.displayedSeconds(at: at(0.999)) == 0)
        #expect(timer.displayedSeconds(at: at(1)) == 1)
        #expect(timer.displayedSeconds(at: at(3_725.4)) == 3_725)
    }

    // TIME-07: the value comes from the elapsed wall-clock time, not from counted ticks,
    // so a run of one hour shows exactly one hour (TIME-07).
    @Test func doesNotDrift() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        #expect(timer.displayedSeconds(at: at(3_600)) == 3_600)
    }

    // Release check (#41): a long day of teaching with breaks, and a timer far into
    // overtime, still shows the exact time (docs/performance.md).
    @Test func longPresentationWithBreaksStaysExact() {
        var timer = PresentationTimer()
        var now: TimeInterval = 0
        var running: TimeInterval = 0
        // Eight 90-minute blocks with a 15.4-second remainder and breaks in between.
        for _ in 0..<8 {
            timer.toggle(at: at(now))
            now += 5_415.4
            running += 5_415.4
            timer.toggle(at: at(now))
            now += 900.3
        }
        #expect(timer.displayedSeconds(at: at(now)) == Int(running))

        var countdown = PresentationTimer()
        countdown.setTimer(seconds: 45 * 60)
        countdown.toggle(at: at(0))
        #expect(countdown.displayedSeconds(at: at(10 * 3_600)) == 45 * 60 - 10 * 3_600)
        #expect(countdown.isOvertime(at: at(10 * 3_600)))
    }

    @Test func stopKeepsValueAndStartContinues() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.toggle(at: at(10.6))
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(500)) == 10)
        timer.toggle(at: at(500))
        #expect(timer.displayedSeconds(at: at(500.3)) == 10)
        #expect(timer.displayedSeconds(at: at(500.4)) == 11)
    }

    // The display refreshes every second from the anchor, exactly when the value changes,
    // also after a pause with a fractional second.
    @Test func tickAnchorAlignsWithValueChanges() throws {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.toggle(at: at(10.6))
        timer.toggle(at: at(500))
        let anchor = try #require(timer.tickAnchor)
        #expect(anchor == at(500 - 10.6))
        #expect(timer.displayedSeconds(at: anchor.addingTimeInterval(11)) == 11)
        #expect(timer.displayedSeconds(at: anchor.addingTimeInterval(10.99)) == 10)
    }

    @Test func resetStopsAndGoesToZero() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.reset()
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(50)) == 0)
    }

    // TIME-03: the timer counts down from the set time and goes negative.
    @Test func timerCountsDownIntoOvertime() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 90)
        #expect(timer.mode == .timer)
        #expect(timer.displayedSeconds(at: at(0)) == 90)
        timer.toggle(at: at(0))
        #expect(timer.displayedSeconds(at: at(0.5)) == 90)
        #expect(timer.displayedSeconds(at: at(1)) == 89)
        #expect(timer.displayedSeconds(at: at(90)) == 0)
        #expect(!timer.isOvertime(at: at(90)))
        #expect(timer.displayedSeconds(at: at(91)) == -1)
        #expect(timer.isOvertime(at: at(91)))
    }

    // TIME-03: Reset goes back to the set time.
    @Test func timerResetGoesBackToSetTime() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 300)
        timer.toggle(at: at(0))
        timer.reset()
        #expect(timer.mode == .timer)
        #expect(timer.displayedSeconds(at: at(100)) == 300)
    }

    // TIME-04 (changed): setting a time switches a running stopwatch to a stopped timer.
    @Test func settingTimerSwitchesFromStopwatch() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.setTimer(seconds: 120)
        #expect(timer.mode == .timer)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(50)) == 120)
    }

    // TIME-03: setting the time while the timer is on stops it and shows the new time.
    @Test func changingTimerStopsAndShowsNewTime() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 300)
        timer.toggle(at: at(0))
        timer.setTimer(seconds: 600)
        #expect(timer.mode == .timer)
        #expect(!timer.isRunning)
        #expect(timer.timerDuration == 600)
        #expect(timer.displayedSeconds(at: at(100)) == 600)
    }

    // TIME-04 (changed): setting zero turns the timer off.
    @Test func settingZeroTurnsTimerOff() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 300)
        timer.toggle(at: at(0))
        timer.setTimer(seconds: 0)
        #expect(timer.mode == .stopwatch)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(10)) == 0)
        #expect(timer.timerDuration == 300)
    }

    // Setting zero or less in stopwatch mode changes nothing, a running stopwatch keeps running.
    @Test func settingZeroInStopwatchModeChangesNothing() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.setTimer(seconds: -5)
        #expect(timer.mode == .stopwatch)
        #expect(timer.isRunning)
        #expect(timer.timerDuration == 0)
        #expect(timer.displayedSeconds(at: at(10)) == 10)
    }

    // TIME-04 (changed): turning the timer off stops and goes back to the stopwatch at zero.
    @Test func turningTimerOffStopsAndResets() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 300)
        timer.toggle(at: at(0))
        timer.turnOffTimer()
        #expect(timer.mode == .stopwatch)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(50)) == 0)
    }

    @Test func turningTimerOffInStopwatchModeChangesNothing() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.turnOffTimer()
        #expect(timer.isRunning)
        #expect(timer.displayedSeconds(at: at(10)) == 10)
    }

    // The set time is kept when the timer is turned off, so Set Timer offers it again.
    @Test func turningTimerOffKeepsDuration() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 300)
        timer.turnOffTimer()
        #expect(timer.timerDuration == 300)
    }

    // TIME-05, NAV-09: the first "next slide" starts the time, later ones do nothing.
    @Test func firstNextSlideStartsTime() {
        var timer = PresentationTimer()
        #expect(timer.startsOnNextSlide)
        #expect(timer.autoStart == .onAnyNextSlide)
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(0))
        #expect(timer.isRunning)
        #expect(!timer.startsOnNextSlide)
        timer.toggle(at: at(5))
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(6))
        #expect(!timer.isRunning)
    }

    // TIME-05: pressing Start/Stop manually turns the auto-start off.
    @Test func manualStartStopDisablesAutoStart() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.toggle(at: at(1))
        #expect(!timer.startsOnNextSlide)
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(2))
        #expect(!timer.isRunning)
    }

    // TIME-05: after opening a document the first "next slide" starts the time on any page.
    @Test func afterOpeningNextSlideStartsAnywhere() {
        var timer = PresentationTimer()
        timer.nextSlideCommandWasUsed(fromPage: 7, at: at(0))
        #expect(timer.isRunning)
        #expect(timer.autoStart == .off)
    }

    // Set Timer and Turn Off Timer keep the auto-start as it is.
    @Test func modeChangesKeepAutoStart() {
        var timer = PresentationTimer()
        timer.reset()
        timer.setTimer(seconds: 60)
        timer.turnOffTimer()
        timer.setTimer(seconds: 60)
        #expect(timer.autoStart == .onAnyNextSlide)
        timer.nextSlideCommandWasUsed(fromPage: 3, at: at(0))
        #expect(timer.isRunning)
    }

    // TIME-05: Reset Time arms the auto-start again, but only from the first page.
    @Test func resetTimeStartsOnlyFromFirstPage() {
        var timer = PresentationTimer()
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(0))
        timer.resetTime()
        #expect(!timer.isRunning)
        #expect(timer.autoStart == .onNextSlideFromFirstPage)
        #expect(timer.startsOnNextSlide)

        // A next slide in the middle of the deck leaves the time at zero and stays armed.
        timer.nextSlideCommandWasUsed(fromPage: 3, at: at(10))
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(20)) == 0)
        #expect(timer.autoStart == .onNextSlideFromFirstPage)

        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(30))
        #expect(timer.isRunning)
        #expect(timer.autoStart == .off)
        #expect(timer.displayedSeconds(at: at(35)) == 5)
    }

    // TIME-05: Reset Time also arms it after a manual start, and in timer mode.
    @Test func resetTimeRearmsAfterManualStartInTimerMode() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 600)
        timer.toggle(at: at(0))
        timer.resetTime()
        #expect(timer.displayedSeconds(at: at(5)) == 600)
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(10))
        #expect(timer.displayedSeconds(at: at(15)) == 595)
    }

    // TIME-05: Set Timer and Turn Off Timer do not arm the auto-start again.
    @Test func setAndTurnOffTimerDoNotRearm() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.setTimer(seconds: 60)
        #expect(timer.autoStart == .off)
        timer.turnOffTimer()
        #expect(timer.autoStart == .off)
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(1))
        #expect(!timer.isRunning)
    }

    // TIME-05: after Reset Time, a manual Start/Stop turns the auto-start off again.
    @Test func manualStartStopAfterResetDisablesAutoStart() {
        var timer = PresentationTimer()
        timer.resetTime()
        timer.toggle(at: at(0))
        timer.toggle(at: at(1))
        #expect(timer.autoStart == .off)
        timer.resetTime()
        timer.setRunning(false, at: at(2))
        #expect(timer.autoStart == .off)
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(3))
        #expect(!timer.isRunning)
    }

    // The plain reset (used by Set Timer and Turn Off Timer) keeps the auto-start.
    @Test func plainResetKeepsAutoStart() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.reset()
        #expect(timer.autoStart == .off)
    }
}

@Suite
struct TimerValueFormatTests {
    @Test func formatsHoursMinutesSeconds() {
        #expect(TimerValueFormat.string(seconds: 0) == "00:00:00")
        #expect(TimerValueFormat.string(seconds: 59) == "00:00:59")
        #expect(TimerValueFormat.string(seconds: 3_725) == "01:02:05")
        #expect(TimerValueFormat.string(seconds: 100 * 3600) == "100:00:00")
    }

    @Test func formatsOvertimeWithMinus() {
        #expect(TimerValueFormat.string(seconds: -1) == "- 00:00:01")
        #expect(TimerValueFormat.string(seconds: -3_725) == "- 01:02:05")
    }
}

@Suite
struct TimerDurationComponentsTests {
    @Test func splitsAndJoins() {
        let components = TimerDurationComponents(totalSeconds: 3_725)
        #expect(components == TimerDurationComponents(hours: 1, minutes: 2, seconds: 5))
        #expect(components.totalSeconds == 3_725)
    }

    @Test func clampsFieldsToTheirRange() {
        #expect(TimerDurationComponents(hours: 30, minutes: 75, seconds: -4).totalSeconds == 23 * 3600 + 59 * 60)
        #expect(TimerDurationComponents(totalSeconds: 100 * 3600) == TimerDurationComponents(hours: 23, minutes: 59, seconds: 59))
        #expect(TimerDurationComponents(totalSeconds: -10).totalSeconds == 0)
    }
}

@Suite
struct TimeDisplaySizeTests {
    // TIME-06: SlidePilot 1's key and values, so the setting carries over; normal is the default.
    @Test func keepsTheStoredKeyAndValues() {
        #expect(TimeDisplaySize.defaultsKey == "timeSize")
        #expect(TimeDisplaySize(rawValue: 0) == .hidden)
        #expect(TimeDisplaySize(rawValue: 1) == .small)
        #expect(TimeDisplaySize(rawValue: 2) == .normal)
        #expect(TimeDisplaySize.default == .normal)
    }
}

@Suite
struct TimerStageTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let thresholds = TimerWarningThresholds(firstMinutes: 5, secondMinutes: 1)

    // TIME-08: a warning starts when the remaining time reaches its threshold and lasts
    // through zero; past zero is overtime.
    @Test func stagesByRemainingTime() {
        #expect(thresholds.stage(remainingSeconds: 301) == .normal)
        #expect(thresholds.stage(remainingSeconds: 300) == .firstWarning)
        #expect(thresholds.stage(remainingSeconds: 61) == .firstWarning)
        #expect(thresholds.stage(remainingSeconds: 60) == .secondWarning)
        #expect(thresholds.stage(remainingSeconds: 0) == .secondWarning)
        #expect(thresholds.stage(remainingSeconds: -1) == .overtime)
    }

    @Test func thresholdsCanBeOff() {
        let firstOff = TimerWarningThresholds(firstMinutes: 0, secondMinutes: 1)
        #expect(firstOff.stage(remainingSeconds: 120) == .normal)
        #expect(firstOff.stage(remainingSeconds: 60) == .secondWarning)
        let bothOff = TimerWarningThresholds(firstMinutes: 0, secondMinutes: 0)
        #expect(bothOff.stage(remainingSeconds: 0) == .normal)
        #expect(bothOff.stage(remainingSeconds: -1) == .overtime)
    }

    // A second threshold at or above the first takes over where both apply.
    @Test func secondWinsWhenNotBelowFirst() {
        let swapped = TimerWarningThresholds(firstMinutes: 2, secondMinutes: 5)
        #expect(swapped.stage(remainingSeconds: 300) == .secondWarning)
        #expect(swapped.stage(remainingSeconds: 60) == .secondWarning)
        #expect(swapped.stage(remainingSeconds: 301) == .normal)
    }

    // A timer set below a threshold starts in that stage, also while stopped.
    @Test func timerStageFollowsTheDisplayedValue() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 360)
        #expect(timer.stage(at: start, thresholds: thresholds) == .normal)
        timer.toggle(at: start)
        #expect(timer.stage(at: start.addingTimeInterval(60), thresholds: thresholds) == .firstWarning)
        #expect(timer.stage(at: start.addingTimeInterval(300), thresholds: thresholds) == .secondWarning)
        #expect(timer.stage(at: start.addingTimeInterval(361), thresholds: thresholds) == .overtime)
        timer.setTimer(seconds: 30)
        #expect(timer.stage(at: start, thresholds: thresholds) == .secondWarning)
    }

    // The stopwatch has no end, so it never warns.
    @Test func stopwatchStaysNormal() {
        var timer = PresentationTimer()
        timer.toggle(at: start)
        #expect(timer.stage(at: start.addingTimeInterval(10_000), thresholds: thresholds) == .normal)
    }

    @Test func defaultsAndChoices() {
        #expect(TimerWarningThresholds.default == TimerWarningThresholds(firstMinutes: 5, secondMinutes: 1))
        #expect(TimerWarningThresholds.choices.first == 0)
        #expect(TimerWarningThresholds.choices.contains(5))
        #expect(TimerWarningThresholds.choices.contains(1))
    }
}

/// A host's time on a remote controller (REM-04, TIME-07).
@Suite
struct RemotePresentationTimerTests {
    private let received = Date(timeIntervalSinceReferenceDate: 5_000)

    @Test func runningTimeContinuesOnThisClock() {
        let timer = PresentationTimer(mode: .stopwatch, timerDuration: 0, elapsed: 61.5, isRunning: true, at: received)
        #expect(timer.isRunning)
        #expect(timer.displayedSeconds(at: received) == 61)
        #expect(timer.displayedSeconds(at: received.addingTimeInterval(0.5)) == 62)
        #expect(timer.tickAnchor == received.addingTimeInterval(-61.5))
    }

    @Test func stoppedTimeStays() {
        let timer = PresentationTimer(mode: .timer, timerDuration: 600, elapsed: 30, isRunning: false, at: received)
        #expect(!timer.isRunning)
        #expect(timer.mode == .timer)
        #expect(timer.displayedSeconds(at: received.addingTimeInterval(100)) == 570)
        #expect(timer.tickAnchor == nil)
    }

    @Test func overtimeAndStagesWorkLikeTheHosts() {
        let timer = PresentationTimer(mode: .timer, timerDuration: 60, elapsed: 59, isRunning: true, at: received)
        #expect(!timer.isOvertime(at: received.addingTimeInterval(1)))
        #expect(timer.isOvertime(at: received.addingTimeInterval(2)))
        #expect(timer.stage(at: received, thresholds: .default) == .secondWarning)
    }

    @Test func doesNotStartOnTheNextSlide() {
        var timer = PresentationTimer(mode: .stopwatch, timerDuration: 0, elapsed: 0, isRunning: false, at: received)
        #expect(!timer.startsOnNextSlide)
        timer.nextSlideCommandWasUsed(fromPage: 0, at: received)
        #expect(!timer.isRunning)
    }

    @Test func invalidValuesAreLimited() {
        let timer = PresentationTimer(mode: .timer, timerDuration: -5, elapsed: .nan, isRunning: false, at: received)
        #expect(timer.timerDuration == 0)
        #expect(timer.elapsed(at: received) == 0)
        let negative = PresentationTimer(mode: .stopwatch, timerDuration: 0, elapsed: -10, isRunning: true, at: received)
        #expect(negative.elapsed(at: received) == 0)
    }

    // REM-05: start and stop are not toggles, so a repeated command does not undo itself.
    @Test func setRunningIsIdempotentAndEndsTheAutoStart() {
        var timer = PresentationTimer()
        timer.setRunning(true, at: received)
        timer.setRunning(true, at: received.addingTimeInterval(5))
        #expect(!timer.startsOnNextSlide)
        #expect(timer.elapsed(at: received.addingTimeInterval(10)) == 10)
        timer.setRunning(false, at: received.addingTimeInterval(10))
        timer.setRunning(false, at: received.addingTimeInterval(20))
        #expect(!timer.isRunning)
        #expect(timer.elapsed(at: received.addingTimeInterval(30)) == 10)
    }

    @Test func stoppingAStoppedTimeEndsTheAutoStart() {
        var timer = PresentationTimer()
        timer.setRunning(false, at: received)
        #expect(!timer.startsOnNextSlide)
        #expect(!timer.isRunning)
    }
}

/// TIME-08 (#299): when a warning signals, e.g. with a haptic on iPhone.
@Suite
struct TimerWarningSignalTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let thresholds = TimerWarningThresholds(firstMinutes: 5, secondMinutes: 1)

    /// Follows a running timer second by second, like the display, and records each signal
    /// with the displayed value.
    private func signals(
        of timer: PresentationTimer, from: Int, through: Int, signal: inout TimerWarningSignal
    ) -> [(Int, TimerStage)] {
        var fired: [(Int, TimerStage)] = []
        for second in from...through {
            let now = start.addingTimeInterval(TimeInterval(second))
            if let stage = signal.update(stage: timer.stage(at: now, thresholds: thresholds), isRunning: timer.isRunning) {
                fired.append((timer.displayedSeconds(at: now), stage))
            }
        }
        return fired
    }

    @Test func signalsEachStageOnceWhenItStarts() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 360)
        timer.toggle(at: start)
        var signal = TimerWarningSignal(stage: timer.stage(at: start, thresholds: thresholds))
        let fired = signals(of: timer, from: 0, through: 400, signal: &signal)
        #expect(fired.map(\.0) == [300, 60, -1])
        #expect(fired.map(\.1) == [.firstWarning, .secondWarning, .overtime])
        #expect(signal.signalCount == 3)
        #expect(signal.lastSignal == .overtime)
    }

    @Test func stopAndStartDoNotSignalAgain() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 360)
        timer.toggle(at: start)
        var signal = TimerWarningSignal(stage: .normal)
        #expect(signals(of: timer, from: 0, through: 70, signal: &signal).map(\.1) == [.firstWarning])
        timer.toggle(at: start.addingTimeInterval(70))
        #expect(signal.update(stage: timer.stage(at: start.addingTimeInterval(80), thresholds: thresholds), isRunning: false) == nil)
        timer.toggle(at: start.addingTimeInterval(100))
        #expect(signals(of: timer, from: 100, through: 110, signal: &signal).isEmpty)
        #expect(signal.signalCount == 1)
    }

    @Test func startingStateSignalsNothing() {
        var signal = TimerWarningSignal(stage: .secondWarning)
        #expect(signal.update(stage: .secondWarning, isRunning: true) == nil)
        #expect(signal.update(stage: .overtime, isRunning: true) == .overtime)
    }

    // A timer set below a threshold while stopped takes the stage over quietly.
    @Test func stageReachedWhileStoppedIsQuiet() {
        var signal = TimerWarningSignal(stage: .normal)
        #expect(signal.update(stage: .secondWarning, isRunning: false) == nil)
        #expect(signal.update(stage: .secondWarning, isRunning: true) == nil)
        #expect(signal.update(stage: .overtime, isRunning: true) == .overtime)
    }

    // Reset or a longer timer goes back; the warnings signal again.
    @Test func goingBackLetsStagesSignalAgain() {
        var signal = TimerWarningSignal(stage: .normal)
        #expect(signal.update(stage: .firstWarning, isRunning: true) == .firstWarning)
        #expect(signal.update(stage: .normal, isRunning: false) == nil)
        #expect(signal.update(stage: .firstWarning, isRunning: true) == .firstWarning)
        #expect(signal.signalCount == 2)
        #expect(signal.lastSignal == .firstWarning)
    }

    // A timer changed while it runs can skip stages: only the stage reached signals.
    @Test func jumpSignalsOnlyTheStageReached() {
        var signal = TimerWarningSignal(stage: .normal)
        #expect(signal.update(stage: .secondWarning, isRunning: true) == .secondWarning)
        #expect(signal.signalCount == 1)
    }

    // A warning set to Off gives no signal; the stopwatch never signals.
    @Test func offWarningsAndStopwatchAreQuiet() {
        let firstOff = TimerWarningThresholds(firstMinutes: 0, secondMinutes: 1)
        var timer = PresentationTimer()
        timer.setTimer(seconds: 360)
        timer.toggle(at: start)
        var signal = TimerWarningSignal(stage: .normal)
        var fired: [TimerStage] = []
        for second in 0...400 {
            let stage = timer.stage(at: start.addingTimeInterval(TimeInterval(second)), thresholds: firstOff)
            if let signaled = signal.update(stage: stage, isRunning: true) { fired.append(signaled) }
        }
        #expect(fired == [.secondWarning, .overtime])

        var stopwatch = PresentationTimer()
        stopwatch.toggle(at: start)
        var quiet = TimerWarningSignal(stage: .normal)
        #expect(quiet.update(stage: stopwatch.stage(at: start.addingTimeInterval(10_000), thresholds: thresholds), isRunning: true) == nil)
    }
}

extension TimerWarningSignalTests {
    // The burst grows as the end comes closer, so the stages differ without looking.
    @Test func burstsGrowTowardsTheEnd() {
        #expect(TimerStage.normal.signalPulses == 0)
        #expect(TimerStage.firstWarning.signalPulses > 1)
        #expect(TimerStage.firstWarning.signalPulses < TimerStage.secondWarning.signalPulses)
        #expect(TimerStage.secondWarning.signalPulses < TimerStage.overtime.signalPulses)
    }
}
