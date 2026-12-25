import SlidePilotCore
import SwiftUI

/// The Presenter pane (#302): Slide padding and Time display (LAY-04, TIME-06), Crossfade
/// slides (LAY-07) and Save drawings (DRAW-06). All are global (LAY-05). Replaces the old
/// drag-and-drop layout editor with standard pickers (ADR 0010). The timer warnings (TIME-08)
/// follow as their own section (`TimerWarningSettings`).
///
/// The pane only provides form sections; `SettingsView` puts it into a form on each platform.
struct PresenterSettingsView: View {
    @Environment(AppSettings.self) private var settings
    /// With iCloud sync, Save drawings goes through the engine (DRAW-06, SYNC-02).
    @Environment(SyncService.self) private var sync: SyncService?
    /// Turning "Save drawings" off deletes every drawing, so it is confirmed first (DRAW-06).
    @State private var confirmsDeletingDrawings = false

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
            Toggle(isOn: $settings.crossfadesSlides) {
                Text("Crossfade slides")
                Text("Slides fade into each other on the presentation screen.")
            }
            Toggle(isOn: savesDrawings) {
                Text("Save drawings")
                Text("Drawings stay on their slides and are stored with the PDF. Turning this off deletes all drawings.")
            }
        }
        .queuedPresentation($confirmsDeletingDrawings) { view, isPresented in
            view.alert("Delete all drawings?", isPresented: isPresented) {
                Button("Delete Drawings", role: .destructive) {
                    setSavesDrawings(false)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Turning off Save drawings deletes the drawings of all PDFs. This cannot be undone.")
            }
        }
        TimerWarningSettings()
    }

    /// Turns the setting on at once; turning it off waits for the confirmation.
    private var savesDrawings: Binding<Bool> {
        Binding {
            settings.savesDrawings
        } set: { newValue in
            if newValue {
                setSavesDrawings(true)
            } else if settings.savesDrawings {
                confirmsDeletingDrawings = true
            }
        }
    }
}

extension PresenterSettingsView {
    /// Open documents delete their own drawings when the setting turns off (DRAW-06); the sync
    /// service removes the stored drawings of all other PDFs, through the engine if there is
    /// one. Without the service (a root view without `appServices(_:)`) nothing changes: a
    /// removal past the engine would delete the drawings in iCloud too.
    private func setSavesDrawings(_ savesDrawings: Bool) {
        guard let sync else {
            MissingService.report(SyncService.self, in: PresenterSettingsView.self)
            return
        }
        Task { await sync.setSavesDrawings(savesDrawings) }
    }
}

/// The settings panes: the Mac Settings window's tabs and the iPad sheet's pages.
enum SettingsTab: String, Hashable {
    case general
    /// Stored as "layout", the pane's name before 2.1, so a stored selection still opens it.
    case presenter = "layout"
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
