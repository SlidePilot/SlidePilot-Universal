import SlidePilotCore
import SwiftUI

/// The Tools menu: what the presenter uses on the slides and the time while presenting
/// (product-owner decision 2026-12-03, #302). The pointer, then the Draw commands
/// (DRAW-01, DRAW-04), then the time and the break.
struct ToolsCommands: Commands {
    let settings: AppSettings

    var body: some Commands {
        CommandMenu("Tools") {
            PointerMenuItems()
            Divider()
            DrawingMenuItems()
            Divider()
            TimerMenuItems(settings: settings)
            BreakMenuItems()
        }
    }
}

/// Start/Stop Time, Reset Time, Set Timer and Turn Off Timer with the old app's
/// plain-letter shortcuts (TIME-02 to TIME-04). Set Timer also changes a running timer.
/// The timer warnings (TIME-08) are app-wide, so they work without a document too.
private struct TimerMenuItems: View {
    let settings: AppSettings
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
        TimerWarningPickers(settings: settings, showsSymbols: false)
    }
}
