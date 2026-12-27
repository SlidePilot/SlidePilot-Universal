import Foundation

/// What the presenter's time display counts (TIME-04). The timer is on while a time is set.
public enum TimeMode: String, Codable, Sendable, CaseIterable {
    /// Counts up from 00:00:00 (TIME-02).
    case stopwatch
    /// Counts down from the set time and continues into negative overtime (TIME-03).
    case timer
}

/// When a "next slide" starts the presentation time by itself (TIME-05).
public enum AutoStart: Sendable, Equatable {
    /// Started or stopped by hand, or a mirrored time: no slide change starts it.
    case off
    /// After opening a document: the first "next slide" starts it, on any page.
    case onAnyNextSlide
    /// After Reset Time: only a "next slide" from the first page starts it.
    case onNextSlideFromFirstPage
}

/// The stopwatch and timer of one presentation (TIME-02 to TIME-05, TIME-07).
///
/// The time is measured from the start instants, not by counting ticks, so it does not
/// drift (TIME-07). Every method takes the
/// current time, so tests can drive it without waiting.
public struct PresentationTimer: Sendable, Equatable {
    /// A new document starts in stopwatch mode (TIME-04). Setting a timer switches to timer
    /// mode, turning it off goes back to the stopwatch. Mode and set time are stored per
    /// document (SET-02, `applyStoredTimer(from:)`).
    public private(set) var mode: TimeMode = .stopwatch
    /// The time the timer counts down from, in whole seconds (TIME-03). Kept while the timer
    /// is off, so Set Timer offers it again.
    public private(set) var timerDuration: Int = 0
    /// When a "next slide" (keyboard, menu, swipe, VoiceOver, remote) still starts the time (TIME-05).
    public private(set) var autoStart: AutoStart = .onAnyNextSlide
    /// The point in time the timer counts down to (TIME-10); `nil` for a stopwatch or a timer
    /// set by duration. While it is set the timer is tied to the clock: the remaining time is
    /// always the end time minus now, it runs without Start, and Start/Stop, the auto-start
    /// and, until the end time has passed, Reset Time do nothing. `timerDuration` keeps the
    /// duration that was set last, which Reset Time falls back to after the end.
    public private(set) var endTime: Date?
    /// A mode and set time from iCloud sync that wait for Reset Time, because the time had started
    /// when they arrived (SYNC-02, `applySyncedTimer(from:)`). They are what the document stores
    /// meanwhile (`DocumentSettings.storeTimer(of:)`).
    public private(set) var waitingSetting: Setting?

    /// What a timer is set to, apart from its end time (TIME-03, TIME-04).
    public struct Setting: Sendable, Equatable {
        public let mode: TimeMode
        public let duration: Int

        /// A timer without a set time cannot count down, so it is the stopwatch.
        init(mode: TimeMode, duration: Int) {
            self.mode = duration > 0 ? mode : .stopwatch
            self.duration = duration
        }
    }

    /// Whether a "next slide" can still start the time, on any page or only on the first (TIME-05).
    public var startsOnNextSlide: Bool { autoStart != .off }

    /// Time measured in earlier runs since the last reset.
    private var accumulated: TimeInterval = 0
    /// Start of the current run; `nil` while stopped.
    private var runningSince: Date?

    public init() {}

    /// The time of another device, e.g. a remote host's (REM-04): `elapsed` was measured at
    /// `now`, so the time continues from this device's own clock (TIME-07). The auto-start
    /// is off; only the device that owns the time starts it on a slide change (TIME-05).
    public init(mode: TimeMode, timerDuration: Int, elapsed: TimeInterval, isRunning: Bool, at now: Date = Date()) {
        self.mode = mode
        self.timerDuration = max(timerDuration, 0)
        autoStart = .off
        let elapsed = elapsed.isFinite ? max(elapsed, 0) : 0
        if isRunning {
            runningSince = now.addingTimeInterval(-elapsed)
        } else {
            accumulated = elapsed
        }
    }

    /// A timer of another device that counts down to an end time (TIME-10, REM-04):
    /// `remaining` seconds were left at `now` (negative in overtime), so the end time is
    /// placed on this device's own clock (TIME-07). `timerDuration` is the duration set last.
    public init(endingIn remaining: TimeInterval, timerDuration: Int, at now: Date = Date()) {
        mode = .timer
        self.timerDuration = max(timerDuration, 0)
        autoStart = .off
        endTime = now.addingTimeInterval(remaining.isFinite ? remaining : 0)
    }

    /// A timer with an end time always runs (TIME-10).
    public var isRunning: Bool { runningSince != nil || endTime != nil }

    /// Whether the time runs or was stopped after it had run: it does not show its start value.
    /// `false` after Reset Time and until the first start.
    public var hasStarted: Bool { isRunning || accumulated > 0 }

    /// Whether the end time has been reached (TIME-10): from then on Reset Time drops it.
    /// `false` without an end time.
    public func endTimeHasPassed(at now: Date) -> Bool {
        endTime.map { now >= $0 } ?? false
    }

    /// Start/Stop has nothing to pause while the timer is tied to the clock (TIME-10).
    public var canToggle: Bool { endTime == nil }

    /// Reset Time works, except while an end time is still in the future (TIME-10).
    public func canResetTime(at now: Date) -> Bool {
        endTime == nil || endTimeHasPassed(at: now)
    }

    /// Time measured since the last reset. With an end time: the time since it passed, zero
    /// before.
    public func elapsed(at now: Date) -> TimeInterval {
        if let endTime { return max(0, now.timeIntervalSince(endTime)) }
        guard let runningSince else { return accumulated }
        return accumulated + max(0, now.timeIntervalSince(runningSince))
    }

    /// The value to show in whole seconds: the stopwatch counts up, the timer counts down
    /// from `timerDuration` and becomes negative in overtime. The value changes once a full
    /// second has passed.
    public func displayedSeconds(at now: Date) -> Int {
        // Like a duration: a second that has begun is counted down only once it is over, so
        // zero shows at the end time and for the second after it.
        if let endTime {
            return -Int((now.timeIntervalSince(endTime) + 0.001).rounded(.down))
        }
        // The tolerance absorbs floating-point error when a display tick lands exactly on
        // a whole second (see `tickAnchor`).
        let seconds = Int((elapsed(at: now) + 0.001).rounded(.down))
        switch mode {
        case .stopwatch: return seconds
        case .timer: return timerDuration - seconds
        }
    }

    /// The timer is past zero (TIME-03). Zero itself is not overtime.
    public func isOvertime(at now: Date) -> Bool {
        mode == .timer && displayedSeconds(at: now) < 0
    }

    /// While running: the instant at which the measured time would have been zero. A display
    /// that refreshes every second from this instant changes exactly when the value does.
    public var tickAnchor: Date? {
        // The value changes on whole seconds before and after the end time.
        if let endTime { return endTime }
        return runningSince.map { $0.addingTimeInterval(-accumulated) }
    }

    // MARK: - Commands

    /// Start/Stop Time pressed by the presenter (TIME-02). A manual start or stop turns
    /// off the auto-start (TIME-05).
    public mutating func toggle(at now: Date = Date()) {
        guard canToggle else { return }
        autoStart = .off
        if isRunning {
            stop(at: now)
        } else {
            start(at: now)
        }
    }

    /// Starts or stops the time, like Start/Stop Time but without toggling, so a repeated
    /// command (e.g. from a remote controller, REM-05) does not undo itself. Turns off the
    /// auto-start like a manual start or stop (TIME-05).
    public mutating func setRunning(_ running: Bool, at now: Date = Date()) {
        guard canToggle else { return }
        autoStart = .off
        if running {
            start(at: now)
        } else if isRunning {
            stop(at: now)
        }
    }

    /// A "next slide" (keyboard, menu, swipe, VoiceOver, remote) was used on the zero-based
    /// `page` shown before the move. Starts the time on the first one of a document, and after
    /// Reset Time on the first one from the first page (TIME-05, NAV-09). Later calls do nothing.
    public mutating func nextSlideCommandWasUsed(fromPage page: Int, at now: Date = Date()) {
        // A timer with an end time runs already; the auto-start stays armed for later.
        guard endTime == nil else { return }
        switch autoStart {
        case .off: return
        case .onAnyNextSlide: break
        case .onNextSlideFromFirstPage: guard page == 0 else { return }
        }
        autoStart = .off
        start(at: now)
    }

    /// Reset Time pressed by the presenter or a remote controller (TIME-02, TIME-05): resets
    /// and arms the auto-start again, but only from the first page, so a reset in the middle
    /// of the deck does not start the time on the next click.
    ///
    /// With an end time (TIME-10) it does nothing until the end time has passed. Then it
    /// drops the end time, so the presenter is not left with a growing overtime: the timer
    /// falls back to the duration that was set last, stopped, or to the stopwatch if none
    /// was ever set.
    ///
    /// A timer from iCloud sync that waited for the time to end shows now (`waitingSetting`).
    public mutating func resetTime(at now: Date = Date()) {
        guard canResetTime(at: now) else { return }
        if endTime != nil {
            endTime = nil
            mode = timerDuration > 0 ? .timer : .stopwatch
        }
        if let waitingSetting {
            mode = waitingSetting.mode
            timerDuration = waitingSetting.duration
            self.waitingSetting = nil
        }
        reset()
        autoStart = .onNextSlideFromFirstPage
    }

    /// Stops and goes back to zero (stopwatch) or to the set time (timer) (TIME-02, TIME-03).
    /// Leaves the auto-start as it is; Set Timer and Turn Off Timer use it.
    public mutating func reset() {
        runningSince = nil
        accumulated = 0
    }

    /// Set Timer (TIME-03): a time above zero switches to timer mode and shows that time,
    /// stopped, also when the timer was already on. Zero turns the timer off. Replaces an
    /// end time (TIME-10).
    public mutating func setTimer(seconds: Int) {
        guard seconds > 0 else {
            turnOffTimer()
            return
        }
        endTime = nil
        waitingSetting = nil
        timerDuration = seconds
        mode = .timer
        reset()
    }

    /// Turn Off Timer (TIME-04): goes back to the stopwatch at zero. Like the old mode switch
    /// this stops and resets the time; the set duration is kept. Does nothing in stopwatch mode,
    /// so a running stopwatch keeps running.
    public mutating func turnOffTimer() {
        guard mode == .timer else { return }
        endTime = nil
        waitingSetting = nil
        mode = .stopwatch
        reset()
    }

    /// Set Timer with an end time (TIME-10): switches to timer mode and counts down to
    /// `endTime` at once. The duration that was set last is kept for Reset Time after the
    /// end. An end time that is not in the future is ignored; the Set Timer sheet never
    /// produces one (`TimerEndTime.nextOccurrence`).
    public mutating func setEndTime(_ endTime: Date, at now: Date = Date()) {
        guard endTime > now else { return }
        waitingSetting = nil
        self.endTime = endTime
        mode = .timer
        reset()
    }

    /// Shows the mode and set time stored for the document (TIME-03, TIME-04, SET-02), after
    /// opening it, importing a SlidePilot file (NOTES-11) or taking over orphaned data
    /// (NOTES-12). A changed timer shows its full time, stopped, like Set Timer; unchanged
    /// values and a new set time while the stopwatch shows leave the time alone. The
    /// auto-start stays as it is, so a newly opened document starts on the first next slide
    /// (TIME-05). A timer mode without a set time above zero reads as the stopwatch.
    ///
    /// A stored end time (TIME-10) that is still in the future continues: the timer counts
    /// down to it. One that has passed is dropped, so a document never opens deep in
    /// overtime; mode and set time then apply as above.
    public mutating func applyStoredTimer(from settings: DocumentSettings, at now: Date = Date()) {
        let stored = setting(in: settings)
        // Unchanged: the document stores the timer that waits.
        if stored == waitingSetting, settings.timerEndTime == endTime { return }
        waitingSetting = nil
        if let storedEndTime = settings.timerEndTime, storedEndTime > now {
            timerDuration = stored.duration
            if endTime != storedEndTime { setEndTime(storedEndTime, at: now) }
            return
        }
        let shownTimeChanges = endTime != nil || stored.mode != mode || (mode == .timer && stored.duration != timerDuration)
        endTime = nil
        timerDuration = stored.duration
        mode = stored.mode
        if shownTimeChanges { reset() }
    }

    /// iCloud sync changed the settings of the open document (SYNC-02). As at open while the time
    /// has not started. Once it has, nothing changes the time the presenter sees, running, stopped
    /// or in overtime: another mode or set time waits for Reset Time (`waitingSetting`).
    public mutating func applySyncedTimer(from settings: DocumentSettings, at now: Date = Date()) {
        guard hasStarted else { return applyStoredTimer(from: settings, at: now) }
        let synced = setting(in: settings)
        if endTime == nil, mode == .stopwatch, synced.mode == .stopwatch {
            // Only what Set Timer offers next.
            timerDuration = synced.duration
        }
        waitingSetting = synced == Setting(mode: mode, duration: timerDuration) ? nil : synced
    }

    /// The mode and set time stored in `settings`; what they do not name stays as it is.
    private func setting(in settings: DocumentSettings) -> Setting {
        Setting(mode: settings.timerMode ?? mode, duration: settings.timerDuration.map { max($0, 0) } ?? timerDuration)
    }

    private mutating func start(at now: Date) {
        guard !isRunning else { return }
        runningSince = now
    }

    private mutating func stop(at now: Date) {
        accumulated = elapsed(at: now)
        runningSince = nil
    }
}

/// Formats stopwatch and timer values as `HH:MM:SS`, overtime as
/// `- HH:MM:SS` (TIME-03). Hours are not limited to two digits.
public enum TimerValueFormat {
    public static func string(seconds: Int) -> String {
        guard seconds >= 0 else { return "- " + string(seconds: -seconds) }
        let hours = seconds / 3600
        let minutes = seconds / 60 % 60
        return "\(twoDigits(hours)):\(twoDigits(minutes)):\(twoDigits(seconds % 60))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

/// The end time of the Set Timer sheet (TIME-10): a time of day, turned into the point in
/// time the timer counts down to.
public enum TimerEndTime {
    /// The next time the clock shows the hour and minute of `timeOfDay`, strictly after
    /// `now`: later today, or tomorrow if that time of day has passed or is the current
    /// minute.
    public static func nextOccurrence(ofTimeOfDay timeOfDay: Date, after now: Date, calendar: Calendar = .current) -> Date {
        let time = calendar.dateComponents([.hour, .minute], from: timeOfDay)
        let components = DateComponents(hour: time.hour, minute: time.minute, second: 0)
        // A time of day that a clock change skips moves to the next existing time.
        return calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(24 * 3600)
    }

    /// Whole minutes left until `endTime`, rounded up, so the last started minute still
    /// counts and the value agrees with the hours and minutes of the timer's display.
    public static func minutesLeft(until endTime: Date, at now: Date) -> Int {
        max(0, Int((endTime.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// The time of day the sheet shows for a set end time: the nearest whole minute. The
    /// sheet only sets whole minutes, but a remote places the host's end time on its own
    /// clock (REM-04), which may differ by some seconds.
    public static func timeOfDay(of endTime: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (endTime.timeIntervalSinceReferenceDate / 60).rounded() * 60)
    }

    /// What the sheet offers before an end time was set: the set duration from now, or half
    /// an hour, rounded up to the next five minutes.
    public static func suggestion(timerDuration: Int, at now: Date) -> Date {
        let step: TimeInterval = 5 * 60
        let target = now.timeIntervalSinceReferenceDate + TimeInterval(timerDuration > 0 ? timerDuration : 30 * 60)
        return Date(timeIntervalSinceReferenceDate: (target / step).rounded(.up) * step)
    }

    /// The farthest end time a remote controller may set (REM-05): the sheet offers the next
    /// occurrence of a time of day, which is at most a day away (25 hours when clocks go back).
    public static let longestTimeAhead: TimeInterval = 25 * 3600
}

/// Splits a duration in whole seconds into the fields of the Set Timer picker (TIME-03).
public struct TimerDurationComponents: Sendable, Equatable {
    public var hours: Int
    public var minutes: Int
    public var seconds: Int

    public static let hourRange = 0...23
    public static let minuteRange = 0...59
    public static let secondRange = 0...59

    public init(hours: Int, minutes: Int, seconds: Int) {
        self.hours = hours
        self.minutes = minutes
        self.seconds = seconds
    }

    /// Durations beyond the picker's range are shown as 23:59:59.
    public init(totalSeconds: Int) {
        let clamped = min(max(totalSeconds, 0), 23 * 3600 + 59 * 60 + 59)
        self.init(hours: clamped / 3600, minutes: clamped / 60 % 60, seconds: clamped % 60)
    }

    /// Each field clamped to its range.
    public var totalSeconds: Int {
        func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(value, range.lowerBound), range.upperBound)
        }
        return clamp(hours, Self.hourRange) * 3600
            + clamp(minutes, Self.minuteRange) * 60
            + clamp(seconds, Self.secondRange)
    }
}

/// Size of the clock and stopwatch/timer in the presenter (TIME-06). Global, not per
/// document (LAY-05). The raw values match SlidePilot 1's `timeSize` user default.
public enum TimeDisplaySize: Int, Sendable, CaseIterable {
    case hidden = 0
    case small = 1
    case normal = 2

    /// The user-defaults key, kept from SlidePilot 1 so the setting carries over.
    public static let defaultsKey = "timeSize"
    public static let `default` = TimeDisplaySize.normal
}

/// How close the timer is to its end (TIME-08). The display shows each stage in its own
/// color and says it to VoiceOver. Ordered from normal to overtime.
public enum TimerStage: Sendable, Equatable, Comparable {
    /// More time left than the first warning, or the stopwatch.
    case normal
    case firstWarning
    case secondWarning
    /// Past zero (TIME-03).
    case overtime
}

extension TimerStage {
    /// How many strong taps signal the stage on iPhone (#299): more as the end comes closer,
    /// so the stages can be told apart without looking. `0` for normal.
    public var signalPulses: Int {
        switch self {
        case .normal: 0
        case .firstWarning: 3
        case .secondWarning: 5
        case .overtime: 8
        }
    }
}

/// When the timer warns that its end comes closer (TIME-08): whole minutes of remaining
/// time, `0` for off. App-wide settings, not per document.
public struct TimerWarningThresholds: Sendable, Equatable {
    public var firstMinutes: Int
    public var secondMinutes: Int

    public init(firstMinutes: Int, secondMinutes: Int) {
        self.firstMinutes = firstMinutes
        self.secondMinutes = secondMinutes
    }

    public static let `default` = TimerWarningThresholds(firstMinutes: 5, secondMinutes: 1)

    /// The minutes the settings offer; `0` is off.
    public static let choices = [0, 1, 2, 3, 5, 10, 15, 20, 30]

    /// The stage of a timer value in whole seconds. A warning starts when the remaining
    /// time reaches its threshold (5 min: at 00:05:00) and lasts through 00:00:00. If the
    /// second threshold is not below the first, the second wins where both apply.
    public func stage(remainingSeconds seconds: Int) -> TimerStage {
        if seconds < 0 { return .overtime }
        if secondMinutes > 0, seconds <= secondMinutes * 60 { return .secondWarning }
        if firstMinutes > 0, seconds <= firstMinutes * 60 { return .firstWarning }
        return .normal
    }
}

extension PresentationTimer {
    /// The stage shown at `now` (TIME-08). The stopwatch has no end, so it is always normal.
    public func stage(at now: Date, thresholds: TimerWarningThresholds) -> TimerStage {
        guard mode == .timer else { return .normal }
        return thresholds.stage(remainingSeconds: displayedSeconds(at: now))
    }
}

/// Decides when the timer signals a warning (TIME-08), e.g. with a haptic on iPhone: once
/// when a running timer reaches the first warning, the second warning and the end of the
/// time (overtime).
///
/// The stage at creation is the starting point and signals nothing, so a display that
/// appears during a warning stays quiet. Stopping and starting the time does not change
/// the stage, so it does not signal again. A stage reached while the time is stopped (a
/// timer set below a threshold) is taken over quietly. Going back (reset, a longer timer,
/// a later warning) lets the next stage signal again. A jump over several stages signals
/// only the one reached.
public struct TimerWarningSignal: Sendable, Equatable {
    /// The stage last seen.
    public private(set) var stage: TimerStage
    /// The stage of the last signal and how many signals there were, so two signals of the
    /// same stage still differ (the trigger of a haptic).
    public private(set) var lastSignal: TimerStage?
    public private(set) var signalCount = 0

    public init(stage: TimerStage) {
        self.stage = stage
    }

    /// Takes the stage the timer shows now; returns the stage to signal, if any.
    @discardableResult
    public mutating func update(stage newStage: TimerStage, isRunning: Bool) -> TimerStage? {
        let previous = stage
        stage = newStage
        guard isRunning, newStage > previous else { return nil }
        lastSignal = newStage
        signalCount += 1
        return newStage
    }
}
