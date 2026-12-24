#if DEBUG && os(macOS)
import SwiftUI

/// The Debug menu of a Debug build on the Mac (SYNC-03, SYNC-08): every state of the sync UI at
/// run time, and the folder transport in the app's own container. The Mac test build always
/// launches with the same arguments, so this menu is its way to reach them. Not in Release
/// builds; not localized, as no user sees it.
struct SyncDebugCommands: Commands {
    let sync: SyncService
    @AppStorage(SyncTransportFactory.debugFolderTransportKey) private var usesFolderTransport = false
    @AppStorage(SyncTransportFactory.debugFolderAccountKey) private var folderAccount = ""
    @AppStorage(SettingsPaneDebug.smallScreenKey) private var simulatesSmallScreen = false

    var body: some Commands {
        CommandMenu(Text(verbatim: "Debug")) {
            Picker(selection: Binding {
                sync.debugOverride?.state ?? .live
            } set: { state in
                Task { await sync.applyDebugState(state) }
            }) {
                ForEach(SyncDebugState.allCases) { state in
                    Text(verbatim: state.title).tag(state)
                }
            } label: {
                Text(verbatim: "Sync State")
            }
            Divider()
            // Read at launch only: quit and open the app again after changing these.
            Toggle(isOn: $usesFolderTransport) {
                Text(verbatim: "Folder Transport at Next Launch")
            }
            Picker(selection: $folderAccount) {
                Text(verbatim: "Account A").tag("")
                Text(verbatim: "Account B").tag("debug-account-b")
            } label: {
                Text(verbatim: "Folder Transport Account at Next Launch")
            }
            Divider()
            Toggle(isOn: $simulatesSmallScreen) {
                Text(verbatim: "Settings as on a 1280 × 800 Screen")
            }
        }
    }
}
#endif
