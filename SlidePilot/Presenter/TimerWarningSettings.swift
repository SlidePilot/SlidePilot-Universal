import SlidePilotCore
import SwiftUI

/// The two timer warnings (TIME-08) as a Timer section of the settings (product-owner
/// decision 2026-12-03, #299): they are app-wide and set once, so they stay out of the Time
/// menu, which keeps only the commands used during a talk. A remote uses the host's warnings
/// (TIME-09).
///
/// Only a form section; the settings pane puts it into its form.
struct TimerWarningSettings: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            WarningPicker(minutes: $settings.timerWarnings.firstMinutes) {
                Text("First warning")
                Text("Remaining time when the timer turns orange.")
            }
            WarningPicker(minutes: $settings.timerWarnings.secondMinutes) {
                Text("Second warning")
                Text("Remaining time when the timer turns purple.")
            }
        } header: {
            Text("Timer")
        }
    }
}

/// Minutes of remaining time for one timer warning, or Off.
private struct WarningPicker<Title: View>: View {
    @Binding var minutes: Int
    @ViewBuilder let title: Title

    var body: some View {
        Picker(selection: $minutes) {
            ForEach(TimerWarningThresholds.choices, id: \.self) { choice in
                if choice == 0 {
                    Text("Off").tag(choice)
                } else {
                    Text(Duration.seconds(choice * 60).formatted(.units(allowed: [.minutes], width: .abbreviated)))
                        .tag(choice)
                }
            }
        } label: {
            title
        }
    }
}
