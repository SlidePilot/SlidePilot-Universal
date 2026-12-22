import CoreGraphics
import Foundation
import SlidePilotCore

/// What the host's time display counts (TIME-04).
public enum RemoteTimeMode: String, Codable, Sendable {
    case stopwatch, timer

    /// A mode added by a newer peer throws `UnknownWireValue`; the time message is skipped
    /// (ADR 0017).
    public init(from decoder: any Decoder) throws {
        self = try UnknownWireValue.decode(Self.self, from: decoder)
    }

    public init(_ mode: TimeMode) {
        self = switch mode {
        case .stopwatch: .stopwatch
        case .timer: .timer
        }
    }

    public var timeMode: TimeMode {
        switch self {
        case .stopwatch: .stopwatch
        case .timer: .timer
        }
    }
}

/// The stopwatch or timer of a host's presentation (REM-04, TIME-02 to TIME-04).
///
/// `elapsed` is the time measured when the host sent the message. The controller continues
/// it on its own clock (`timer(at:)`), so the clocks of the two devices need not agree
/// (TIME-07); the host sends it again on every change, not every second.
public struct RemoteTime: Codable, Sendable, Equatable {
    public let mode: RemoteTimeMode
    /// The time the timer counts down from, in whole seconds; kept while the timer is off.
    public let timerDuration: Int
    /// Seconds measured since the last reset, at sending.
    public let elapsed: Double
    public let isRunning: Bool
    /// The host's timer warnings (TIME-08, #299); `nil` from a host that sends none.
    public let warnings: RemoteTimerWarnings?
    /// The timer counts down to an end time (TIME-10, new in 2.3). The four fields above then
    /// describe it as a running timer with the same remaining time, so a controller that
    /// does not know this field shows the right countdown: `timerDuration - elapsed` seconds
    /// are left (negative in overtime). `nil` from older hosts and without an end time.
    public let endTime: RemoteEndTime?
    /// The host understands `ControllerMessage.setEndTime` (2.3); `nil` from older hosts, so
    /// the controller does not offer an end time there.
    public let acceptsEndTime: Bool?

    public init(
        mode: RemoteTimeMode, timerDuration: Int, elapsed: Double, isRunning: Bool, warnings: RemoteTimerWarnings? = nil,
        endTime: RemoteEndTime? = nil, acceptsEndTime: Bool? = nil
    ) {
        self.mode = mode
        self.timerDuration = timerDuration
        self.elapsed = elapsed
        self.isRunning = isRunning
        self.warnings = warnings
        self.endTime = endTime
        self.acceptsEndTime = acceptsEndTime
    }

    /// The host's `timer` as measured at `now`, with its warnings.
    public init(_ timer: PresentationTimer, warnings: TimerWarningThresholds? = nil, at now: Date) {
        let warnings = warnings.map(RemoteTimerWarnings.init)
        guard let endTime = timer.endTime else {
            self.init(
                mode: RemoteTimeMode(timer.mode), timerDuration: timer.timerDuration,
                elapsed: timer.elapsed(at: now), isRunning: timer.isRunning,
                warnings: warnings, acceptsEndTime: true
            )
            return
        }
        // The remaining time as a duration in whole seconds and the part of a second that
        // has passed of it; in overtime a duration of zero and the time since the end.
        let remaining = endTime.timeIntervalSince(now)
        let duration = max(0, Int(remaining.rounded(.up)))
        self.init(
            mode: .timer, timerDuration: duration, elapsed: Double(duration) - remaining, isRunning: true,
            warnings: warnings, endTime: RemoteEndTime(setDuration: timer.timerDuration), acceptsEndTime: true
        )
    }

    /// The time as the controller shows it, received at `now`.
    public func timer(at now: Date) -> PresentationTimer {
        if let endTime {
            return PresentationTimer(endingIn: Double(timerDuration) - elapsed, timerDuration: endTime.setDuration, at: now)
        }
        return PresentationTimer(mode: mode.timeMode, timerDuration: timerDuration, elapsed: elapsed, isRunning: isRunning, at: now)
    }
}

/// Marks a host's time as tied to an end time (TIME-10). The remaining time travels in
/// `RemoteTime` itself, relative like every time, so the clocks of the two devices need not
/// agree (TIME-07).
public struct RemoteEndTime: Codable, Sendable, Equatable {
    /// The duration that was set last, in whole seconds: what Reset Time falls back to after
    /// the end and what Set Timer offers as duration.
    public let setDuration: Int

    public init(setDuration: Int) {
        self.setDuration = setDuration
    }
}

/// When the host's timer warns (TIME-08): whole minutes of remaining time, `0` for off.
/// Added in 2.1 (#299); older peers ignore it.
public struct RemoteTimerWarnings: Codable, Sendable, Equatable {
    public let firstMinutes: Int
    public let secondMinutes: Int

    public init(firstMinutes: Int, secondMinutes: Int) {
        self.firstMinutes = firstMinutes
        self.secondMinutes = secondMinutes
    }

    public init(_ thresholds: TimerWarningThresholds) {
        self.init(firstMinutes: thresholds.firstMinutes, secondMinutes: thresholds.secondMinutes)
    }

    /// Negative values, which no host sends, count as off.
    public var thresholds: TimerWarningThresholds {
        TimerWarningThresholds(firstMinutes: max(0, firstMinutes), secondMinutes: max(0, secondMinutes))
    }
}

/// The part of the current slide the audience sees (PRE-03): the magnification and the
/// slide point at the top-left corner, in slide coordinates (0…1, origin top left).
public struct RemoteZoom: Codable, Sendable, Equatable {
    public let scale: Double
    public let x: Double
    public let y: Double

    public init(scale: Double, x: Double, y: Double) {
        self.scale = scale
        self.x = x
        self.y = y
    }

    public init(_ zoom: SlideZoom) {
        self.init(scale: zoom.scale, x: zoom.origin.x, y: zoom.origin.y)
    }

    /// Limited to what the slide can show, whatever the peer sent.
    public var slideZoom: SlideZoom {
        SlideZoom(scale: scale, origin: CGPoint(x: x, y: y))
    }
}
