import SlidePilotCore
import SwiftUI

/// What the time display and the time controls show and drive: the presenter's own
/// presentation, or the host's presentation in remote mode (TIME-09). The views take this
/// instead of a `PresentationSession`, so the presenter and the remote share them.
@MainActor
protocol TimeControlling: AnyObject {
    /// The stopwatch or timer; `nil` hides the time and its controls (a remote host that
    /// sends no time).
    var presentationTimer: PresentationTimer? { get }
    /// The presentation whose break the Time menu also offers (CUR-04); `nil` where there
    /// is no break countdown, like the remote.
    var breakSession: PresentationSession? { get }
    /// The warnings of the host in remote mode (TIME-08, TIME-09, #299), so the remote warns
    /// at the same moments; `nil` uses this device's settings (the presenter, or a host that
    /// sends none).
    var hostTimerWarnings: TimerWarningThresholds? { get }
    func toggleTime()
    func resetTime()
    /// Sets or changes the timer, also a running one (TIME-03, TIME-04).
    func setTimer(seconds: Int)
    func turnOffTimer()
}

extension PresentationSession: TimeControlling {
    var presentationTimer: PresentationTimer? { timer }
    var breakSession: PresentationSession? { self }
    var hostTimerWarnings: TimerWarningThresholds? { nil }
    func toggleTime() { timer.toggle() }
    func resetTime() { timer.reset() }
    func setTimer(seconds: Int) { timer.setTimer(seconds: seconds) }
    func turnOffTimer() { timer.turnOffTimer() }
}

/// The time controls of the focused window, for the Moderator menu's Start/Stop, Reset and
/// timer commands (TIME-02 to TIME-04).
struct FocusedTimeControls {
    let controller: any TimeControlling
    /// `nil` where the window cannot show the Set Timer sheet (the Mac presentation window).
    let showSetTimer: (() -> Void)?
}

extension FocusedValues {
    @Entry var timeControls: FocusedTimeControls?
}

extension View {
    /// The clock and the stopwatch/timer above the slides; hidden while the controller has
    /// no time.
    func timeDisplay(_ controller: some TimeControlling) -> some View {
        modifier(TimeDisplayModifier(controller: controller))
    }

    /// The Set Timer sheet and the menu commands of the time. The toolbar's Time button
    /// opens the same sheet through `isSettingTimer`. `isBlocked` turns the commands off
    /// while another sheet with text fields is open.
    func timeControls(
        _ controller: some TimeControlling,
        isSettingTimer: Binding<Bool>,
        isBlocked: Bool = false
    ) -> some View {
        modifier(TimeControlsModifier(controller: controller, isSettingTimer: isSettingTimer, isBlocked: isBlocked))
    }
}

private struct TimeDisplayModifier<Controller: TimeControlling>: ViewModifier {
    let controller: Controller
    // TIME-06: global, set in the Layout settings (LAY-04). Optional, so snapshots and
    // previews without settings use the default.
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.isCompactHeight) private var isCompactHeight
    @Environment(\.presenterMakesRoomForDrawing) private var makesRoomForDrawing

    private var size: TimeDisplaySize { settings?.timeDisplaySize ?? .default }
    private var warnings: TimerWarningThresholds {
        controller.hostTimerWarnings ?? settings?.timerWarnings ?? .default
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                // Drawing on iPhone and iPad gives the slide the room of the clock (#152).
                if size != .hidden, !makesRoomForDrawing, let timer = controller.presentationTimer {
                    TimeDisplay(timer: timer, size: size, warnings: warnings)
                        // Aligned with the slides' 30 pt padding; the old app's top margin,
                        // the small one in compact height like the smaller display there.
                        .padding(.horizontal, 30)
                        .padding(.top, size == .small || isCompactHeight ? 5 : 20)
                }
            }
            .timerWarningHaptics(timer: controller.presentationTimer, warnings: warnings)
    }
}

private struct TimeControlsModifier<Controller: TimeControlling>: ViewModifier {
    let controller: Controller
    @Binding var isSettingTimer: Bool
    let isBlocked: Bool

    func body(content: Content) -> some View {
        let isOff = isSettingTimer || isBlocked
        content
            .sheet(isPresented: $isSettingTimer) {
                SetTimerSheet(duration: controller.presentationTimer?.timerDuration ?? 0) { seconds in
                    controller.setTimer(seconds: seconds)
                }
            }
            // While a sheet is open, the plain-letter shortcuts must not fire from its text
            // fields: the timer commands are off, and `isEditingText` turns off the other
            // plain-letter shortcuts (layout, navigator, draw).
            .focusedSceneValue(\.timeControls, isOff || controller.presentationTimer == nil ? nil : FocusedTimeControls(
                controller: controller,
                showSetTimer: { isSettingTimer = true }
            ))
            .focusedSceneValue(\.isEditingText, isOff ? true : nil)
    }
}
