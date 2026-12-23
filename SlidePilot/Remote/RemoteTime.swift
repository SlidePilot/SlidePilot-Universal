import SlidePilotCore

/// The remote shows and controls the host's time with the presenter's time views (TIME-09):
/// the time display, the Time toolbar item, the Set Timer sheet and the Tools menu's
/// time commands. A host older than 2.1 sends no time, so all of them stay hidden.
extension RemoteControl: TimeControlling {
    var presentationTimer: PresentationTimer? { timer }
    /// The break countdown stays with the host.
    var breakSession: PresentationSession? { nil }
    var hostTimerWarnings: TimerWarningThresholds? { state.timerWarnings }
    /// A host older than 2.3 takes no end time, so Set Timer offers only the duration (TIME-10).
    var acceptsEndTime: Bool { state.acceptsEndTime }
}
