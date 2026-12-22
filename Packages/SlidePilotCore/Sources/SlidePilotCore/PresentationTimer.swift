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

    public var isRunning: Bool { runningSince != nil }

    /// Time measured since the last reset.
    public func elapsed(at now: Date) -> TimeInterval {
        guard let runningSince else { return accumulated }
        return accumulated + max(0, now.timeIntervalSince(runningSince))
    }

    /// The value to show in whole seconds: the stopwatch counts up, the timer counts down
    /// from `timerDuration` and becomes negative in overtime. The value changes once a full
    /// second has passed.
    public func displayedSeconds(at now: Date) -> Int {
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
        runningSince.map { $0.addingTimeInterval(-accumulated) }
    }

    // MARK: - Commands

    /// Start/Stop Time pressed by the presenter (TIME-02). A manual start or stop turns
    /// off the auto-start (TIME-05).
    public mutating func toggle(at now: Date = Date()) {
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
    public mutating func resetTime() {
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
    /// stopped, also when the timer was already on. Zero turns the timer off.
    public mutating func setTimer(seconds: Int) {
        guard seconds > 0 else {
            turnOffTimer()
            return
        }
        timerDuration = seconds
        mode = .timer
        reset()
    }

    /// Turn Off Timer (TIME-04): goes back to the stopwatch at zero. Like the old mode switch
    /// this stops and resets the time; the set duration is kept. Does nothing in stopwatch mode,
    /// so a running stopwatch keeps running.
    public mutating func turnOffTimer() {
        guard mode == .timer else { return }
        mode = .stopwatch
        reset()
    }

    /// Shows the mode and set time stored for the document (TIME-03, TIME-04, SET-02), after
    /// opening it, importing a SlidePilot file (NOTES-11) or taking over orphaned data
    /// (NOTES-12). A changed timer shows its full time, stopped, like Set Timer; unchanged
    /// values and a new set time while the stopwatch shows leave the time alone. The
    /// auto-start stays as it is, so a newly opened document starts on the first next slide
    /// (TIME-05). A timer mode without a set time above zero reads as the stopwatch.
    public mutating func applyStoredTimer(from settings: DocumentSettings) {
        let duration = settings.timerDuration.map { max($0, 0) } ?? timerDuration
        var newMode = settings.timerMode ?? mode
        if newMode == .timer, duration == 0 { newMode = .stopwatch }
        let shownTimeChanges = newMode != mode || (newMode == .timer && duration != timerDuration)
        timerDuration = duration
        mode = newMode
        if shownTimeChanges { reset() }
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
