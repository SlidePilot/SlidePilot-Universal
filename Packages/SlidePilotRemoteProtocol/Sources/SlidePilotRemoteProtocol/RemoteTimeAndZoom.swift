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

    public init(mode: RemoteTimeMode, timerDuration: Int, elapsed: Double, isRunning: Bool) {
        self.mode = mode
        self.timerDuration = timerDuration
        self.elapsed = elapsed
        self.isRunning = isRunning
    }

    /// The host's `timer` as measured at `now`.
    public init(_ timer: PresentationTimer, at now: Date) {
        self.init(
            mode: RemoteTimeMode(timer.mode), timerDuration: timer.timerDuration,
            elapsed: timer.elapsed(at: now), isRunning: timer.isRunning
        )
    }

    /// The time as the controller shows it, received at `now`.
    public func timer(at now: Date) -> PresentationTimer {
        PresentationTimer(mode: mode.timeMode, timerDuration: timerDuration, elapsed: elapsed, isRunning: isRunning, at: now)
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
