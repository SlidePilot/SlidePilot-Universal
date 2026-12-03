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
    @FocusedValue(\.timeControls) private var time

    var body: some View {
        Button("Start/Stop Time") {
            time?.controller.toggleTime()
        }
        .plainKeyShortcut("s")
        .disabled(time == nil)

        Button("Reset Time") {
            time?.controller.resetTime()
        }
        .plainKeyShortcut("r")
        .disabled(time == nil)

        Button("Set Timer…") {
            time?.showSetTimer?()
        }
        .plainKeyShortcut("t")
        .disabled(time?.showSetTimer == nil)

        if let time {
            TurnOffTimerButton(controller: time.controller)
        } else {
            Button("Turn Off Timer") {}
                .disabled(true)
        }
    }
}
