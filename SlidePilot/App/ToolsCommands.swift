import SlidePilotCore
import SwiftUI

/// The Tools menu: what the presenter uses on the slides and the time while presenting
/// (product-owner decision 2026-12-03, #302). The pointer, then the Draw commands
/// (DRAW-01, DRAW-04), then the time and the break. The timer warnings (TIME-08) are in
/// Settings ▸ Presenter.
struct ToolsCommands: Commands {
    var body: some Commands {
        CommandMenu("Tools") {
            PointerMenuItems()
            Divider()
            DrawingMenuItems()
            Divider()
            TimerMenuItems()
            BreakMenuItems()
        }
    }
}

/// Start/Stop Time, Reset Time, Set Timer and Turn Off Timer with their
/// plain-letter shortcuts (TIME-02 to TIME-04). Set Timer also changes a running timer.
private struct TimerMenuItems: View {
    @FocusedValue(\.timeControls) private var timeControls
    @FocusedValue(\.windowCommands) private var commands

    var body: some View {
        Button("Start/Stop Time") {
            time(for: .startStopTime)?.controller.toggleTime()
        }
        .plainKeyShortcut("s")
        // Off while the timer counts down to an end time (TIME-10).
        .disabled(time(for: .startStopTime)?.controller.canToggleTime != true)

        Button("Reset Time") {
            time(for: .resetTime)?.controller.resetTime()
        }
        .plainKeyShortcut("r")
        // Off until an end time has passed (TIME-10).
        .disabled(time(for: .resetTime)?.controller.canResetTime != true)

        Button("Set Timer…") {
            time(for: .setTimer)?.showSetTimer?()
        }
        .plainKeyShortcut("t")
        .disabled(time(for: .setTimer)?.showSetTimer == nil)

        if let time = time(for: .turnOffTimer) {
            TurnOffTimerButton(controller: time.controller)
        } else {
            Button("Turn Off Timer") {}
                .disabled(true)
        }
    }

    /// The time controls of the focused window, if the command rules allow `command` there.
    private func time(for command: CommandRules.Command) -> FocusedTimeControls? {
        commands?.isEnabled(command) == true ? timeControls : nil
    }
}
