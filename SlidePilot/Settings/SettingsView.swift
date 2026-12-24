import SwiftUI

/// The app settings (SET-01): a tab per pane in the Mac Settings window, one form in the
/// iPad settings sheet.
///
/// Each pane lives in its own file and provides form sections.
struct SettingsView: View {
    #if os(macOS)
    @AppStorage(SettingsTab.storageKey) private var selection = SettingsTab.general
    #else
    /// The pages pushed on the sheet's stack.
    @State private var path: [SettingsTab] = []
    #endif

    var body: some View {
        #if os(macOS)
        TabView(selection: $selection) {
            Tab("General", systemImage: "gearshape", value: .general) {
                SettingsPane {
                    // The offer and Restore Purchases (PRO-05); nothing in the free download.
                    ProSettingsSection()
                    GeneralSettingsView()
                    StoredDataSection()
                    SyncSettingsSection()
                }
            }
            Tab("Presenter", systemImage: "rectangle.split.2x1", value: .presenter) {
                SettingsPane { PresenterSettingsView() }
            }
            Tab("Pointer", systemImage: "scope", value: .pointer) {
                SettingsPane { PointerSettingsView() }
            }
            Tab("Remote", systemImage: "antenna.radiowaves.left.and.right", value: .remote) {
                RemoteSettingsPane()
            }
        }
        #else
        NavigationStack(path: $path) {
            Form {
                // The offer and Restore Purchases (PRO-05).
                ProSettingsSection()
                GeneralSettingsView()
                Section {
                    NavigationLink(value: SettingsTab.presenter) {
                        Label("Presenter", systemImage: "rectangle.split.2x1")
                    }
                    NavigationLink(value: SettingsTab.pointer) {
                        Label("Pointer", systemImage: "scope")
                    }
                    NavigationLink(value: SettingsTab.remote) {
                        Label("Remote", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                StoredDataSection()
                SyncSettingsSection()
                HelpSection()
            }
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsTab.self) { tab in
                switch tab {
                case .presenter:
                    Form { PresenterSettingsView() }
                        .navigationTitle("Presenter")
                case .pointer:
                    Form { PointerSettingsView() }
                        .navigationTitle("Pointer")
                case .remote:
                    RemoteSettingsPane()
                case .storedData:
                    StoredDataList()
                case .general:
                    EmptyView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            // The document's navigation would otherwise add a back button to the sheet.
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton()
                }
            }
        }
        // Here, so the pairing code shows on every page of the sheet (REM-02).
        .remoteAlerts()
        #endif
    }
}

#if os(macOS)
/// One tab of the Mac Settings window: a grouped form as wide as the system's own
/// settings panes, as high as its content; one taller than the screen leaves room for
/// scrolls instead (a long sync status on a small display).
struct SettingsPane<Content: View>: View {
    @ViewBuilder let content: Content
    #if DEBUG
    /// Debug ▸ Settings as on a 1280 × 800 Screen: the test host's display is larger.
    @AppStorage(SettingsPaneDebug.smallScreenKey) private var simulatesSmallScreen = false
    #endif

    var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 500)
        // The form's ideal height is its content's; the cap keeps the window on the screen.
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The visible height of the screen minus the window's title and toolbar.
    private var maxHeight: CGFloat {
        var visible = NSScreen.main?.visibleFrame.height ?? 800
        #if DEBUG
        // 800 pt minus the menu bar and a Dock that is always shown.
        if simulatesSmallScreen { visible = 705 }
        #endif
        return max(visible - 120, 300)
    }
}

#if DEBUG
enum SettingsPaneDebug {
    static let smallScreenKey = "SlidePilotDebugSmallScreen"
}
#endif
#else
private struct CloseButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button(role: .close) {
            dismiss()
        }
        // Escape closes the sheet with a hardware keyboard.
        .keyboardShortcut(.cancelAction)
    }
}
#endif
