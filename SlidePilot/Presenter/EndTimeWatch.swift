import Foundation
import Observation

/// Tells views when a timer's end time passes (TIME-10), so Reset Time turns on at that
/// moment. Nothing in the timer changes then, only the clock moves on, so observing the timer
/// alone would leave the command disabled until something else redraws it.
@MainActor
@Observable
final class EndTimeWatch {
    /// Counts the end times that passed; a view that read it is drawn again on the next one.
    private var passes = 0
    /// The end time `wait` sleeps for.
    @ObservationIgnored private var watched: Date?
    @ObservationIgnored private var wait: Task<Void, Never>?

    isolated deinit {
        wait?.cancel()
    }

    /// Whether `endTime` has passed. While it has not, the calling view is drawn again when
    /// it does.
    func hasPassed(_ endTime: Date) -> Bool {
        _ = passes
        guard endTime > Date() else { return true }
        if watched != endTime {
            watched = endTime
            wait?.cancel()
            wait = Task { [weak self] in
                // In pieces of at most a minute: the end time follows the system clock, and a
                // clock set forward or back must not leave the command off (or on) for long.
                while !Task.isCancelled {
                    let remaining = endTime.timeIntervalSinceNow
                    guard remaining > 0 else { break }
                    try? await Task.sleep(for: .seconds(min(remaining, 60)))
                }
                guard !Task.isCancelled, let self else { return }
                watched = nil
                passes += 1
            }
        }
        return false
    }
}
