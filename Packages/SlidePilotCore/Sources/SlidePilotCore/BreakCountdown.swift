import Foundation

/// The countdown the audience sees during a break (CUR-04).
///
/// The remaining time is measured from the start instant on the wall clock, like the
/// stopwatch and timer (TIME-07), so it is right after sleep or a clock change. Every method
/// takes the current time, so tests can drive it without waiting. At 0:00 it stays there;
/// only the presenter ends the break. Not persisted (CUR-03).
public struct BreakCountdown: Sendable, Equatable {
    /// The durations the menus offer, in seconds.
    public static let presets = [5, 10, 15, 30].map { $0 * 60 }
    /// What Start Break uses until another duration was chosen.
    public static let defaultSeconds = 5 * 60
    /// The longest duration the picker offers.
    public static let maximumSeconds = 23 * 3600 + 59 * 60 + 59
    /// The user-defaults key of the duration chosen last.
    public static let durationKey = "breakDuration"

    public private(set) var start: Date
    /// The whole length of the break in seconds.
    public private(set) var duration: Int
    /// Set once 0:00 was reached, so setting the clock back does not start it again.
    public private(set) var hasFinished = false

    /// `seconds` is clamped to one second up to the picker's maximum.
    public init(seconds: Int, at now: Date = Date()) {
        start = now
        duration = min(max(seconds, 1), Self.maximumSeconds)
    }

    /// The value to show: the full duration at first, one less once a full second has
    /// passed, never below zero. A clock set back before the start shows the full duration.
    public func remainingSeconds(at now: Date) -> Int {
        guard !hasFinished else { return 0 }
        // The tolerance absorbs floating-point error when a display tick lands exactly on a
        // whole second. Compared before the conversion: a far clock jump overflows Int.
        let elapsed = (max(0, now.timeIntervalSince(start)) + 0.001).rounded(.down)
        return elapsed >= TimeInterval(duration) ? 0 : duration - Int(elapsed)
    }

    /// Whether 0:00 is reached.
    public func isFinished(at now: Date) -> Bool {
        remainingSeconds(at: now) == 0
    }

    /// When the break ends on the wall clock; it follows Add 1 Minute.
    public var end: Date {
        start.addingTimeInterval(TimeInterval(duration))
    }

    /// The end time the audience sees below the countdown ("Back at 14:30"), rounded up to a
    /// whole minute: the time shows no seconds, and whoever is back by then has not missed
    /// anything. `nil` once 0:00 is reached, when there is nothing left to wait for.
    public func endTime(at now: Date) -> Date? {
        guard !isFinished(at: now) else { return nil }
        let seconds = end.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (seconds / 60).rounded(.up) * 60)
    }

    /// The end time in the system's time format, hours and minutes.
    public static func endText(_ end: Date, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = locale
        style.timeZone = timeZone
        return end.formatted(style)
    }

    /// Remembers that 0:00 is reached.
    public mutating func update(at now: Date = Date()) {
        // Only written when it changes, so observers do not see every check.
        if !hasFinished, isFinished(at: now) { hasFinished = true }
    }

    /// Makes the break one minute longer. At 0:00 a new minute starts.
    public mutating func addMinute(at now: Date = Date()) {
        if isFinished(at: now) {
            self = BreakCountdown(seconds: 60, at: now)
        } else {
            duration += 60
        }
    }

    /// `m:ss`, from one hour on `h:mm:ss`.
    public static func text(seconds: Int, locale: Locale = .autoupdatingCurrent) -> String {
        Duration.seconds(seconds).formatted(
            .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond).locale(locale)
        )
    }
}
