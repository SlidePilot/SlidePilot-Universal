import SlidePilotCore

/// The remote shows and controls the host's time with the presenter's time views (TIME-09):
/// the time display, the Time toolbar item, the Set Timer sheet and the Moderator menu's
/// time commands. A host older than 2.1 sends no time, so all of them stay hidden.
extension RemoteControl: TimeControlling {
    var presentationTimer: PresentationTimer? { timer }
    /// The break countdown stays with the host.
    var breakSession: PresentationSession? { nil }
    /// The warnings would only color the remote's own display, so they stay with the host.
    var offersTimerWarnings: Bool { false }
}
