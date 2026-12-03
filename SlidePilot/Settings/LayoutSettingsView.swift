import SlidePilotCore
import SwiftUI

/// The Layout pane (LAY-04, TIME-06): padding around the presenter's slots and the size of
/// the time display. Both are global (LAY-05). Replaces the old drag-and-drop layout editor
/// with standard pickers (ADR 0010). The timer warnings (TIME-08) follow as their own
/// section (`TimerWarningSettings`, #299).
///
/// The pane only provides form sections; `SettingsView` puts it into a form on each platform.
struct LayoutSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker(selection: $settings.layoutPadding) {
                ForEach(LayoutPadding.allCases, id: \.self) { padding in
                    Text(padding.title).tag(padding)
                }
            } label: {
                Text("Slide padding")
                Text("Space around each slide in the presenter view.")
            }
            Picker(selection: $settings.timeDisplaySize) {
                ForEach(TimeDisplaySize.allCases, id: \.self) { size in
                    Text(size.title).tag(size)
                }
            } label: {
                Text("Time display")
                Text("Size of the clock and timer above the slides.")
            }
        }
        TimerWarningSettings()
    }
}

/// The settings panes: the Mac Settings window's tabs and the iPad sheet's pages.
enum SettingsTab: String, Hashable {
    case general
    case layout
    case pointer
    case remote
    /// The stored data overview (SET-07); a page of the iPad sheet, a sheet of the General
    /// tab on the Mac.
    case storedData

    /// The Mac Settings window's selected tab, kept until the window opens again.
    static let storageKey = "selectedSettingsTab"
}

private extension LayoutPadding {
    /// Own keys, because French needs other forms here than for the time display sizes.
    var title: LocalizedStringResource {
        switch self {
        case .none: LocalizedStringResource("Padding.None", defaultValue: "None")
        case .small: LocalizedStringResource("Padding.Small", defaultValue: "Small")
        case .normal: LocalizedStringResource("Padding.Normal", defaultValue: "Normal")
        }
    }
}

private extension TimeDisplaySize {
    var title: LocalizedStringKey {
        switch self {
        case .hidden: "Hidden"
        case .small: "Small"
        case .normal: "Normal"
        }
    }
}
