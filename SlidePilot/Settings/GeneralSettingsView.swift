import SlidePilotCore
import SwiftUI

/// The General pane (SET-05): Appearance and Keep display awake. The Pro offer and the
/// stored data are sections of their own (`SettingsView`).
///
/// The pane only provides form sections; `SettingsView` puts it into a form on each platform.
struct GeneralSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppAppearance.allCases, id: \.self) { appearance in
                    Text(appearance.title).tag(appearance)
                }
            }
            // The display always stays awake while an audience screen shows the
            // presentation (SET-04, #302); the setting decides about the rest of the time.
            Toggle(isOn: $settings.keepsDisplayAwake) {
                Text("Keep display awake")
                Text("While a presentation is shown, the display always stays awake. This keeps it awake the rest of the time too.")
            }
        }
    }
}

private extension AppAppearance {
    var title: LocalizedStringResource {
        switch self {
        case .system: LocalizedStringResource("Appearance.System", defaultValue: "System")
        case .light: LocalizedStringResource("Appearance.Light", defaultValue: "Light")
        case .dark: LocalizedStringResource("Appearance.Dark", defaultValue: "Dark")
        }
    }
}
