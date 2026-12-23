import Foundation
import SlidePilotCore
import SlidePilotRemoteProtocol

extension RemoteControl {
    // The host's time and zoom of the selected presentation (REM-04, REM-05). Both are `nil`
    // until the host sent them: a host older than 2.1 never does, so the views hide their
    // controls. The commands do nothing then.

    /// The host's stopwatch or timer, continued on this device's clock (TIME-02 to TIME-04,
    /// TIME-07). Show it like the presenter's time display: `displayedSeconds(at:)`,
    /// `tickAnchor`, `stage(at:thresholds:)`.
    var timer: PresentationTimer? { state.timer }

    /// What the audience sees of the current slide (PRE-03).
    var zoom: SlideZoom? { state.zoom }

    /// Start/Stop Time (TIME-02).
    func toggleTime() {
        guard let timer else { return }
        perform(.setTimeRunning(!timer.isRunning))
    }

    /// Reset Time (TIME-02, TIME-03).
    func resetTime() {
        perform(.resetTime)
    }

    /// Set Timer (TIME-03): whole seconds; zero turns the timer off.
    func setTimer(seconds: Int) {
        perform(.setTimer(seconds: seconds))
    }

    /// Turn Off Timer (TIME-04).
    func turnOffTimer() {
        perform(.turnOffTimer)
    }

    /// Set Timer with an end time (TIME-10); only a host from 2.3 on takes it.
    func setEndTime(_ endTime: Date) {
        perform(.setEndTime(endTime))
    }

    /// Shows `zoom` to the audience (PRE-03). Pass `animated: false` while a pinch follows
    /// the fingers; the host animates otherwise, unless Reduce Motion is on there.
    func setZoom(_ zoom: SlideZoom, animated: Bool) {
        perform(.setZoom(zoom, animated: animated))
    }
}
