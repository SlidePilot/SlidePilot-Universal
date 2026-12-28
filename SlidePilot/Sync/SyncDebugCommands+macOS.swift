#if DEBUG && os(macOS)
import SwiftUI

/// The Debug menu of a Debug build on the Mac (SYNC-03, SYNC-08, NOTES-16): every state of the sync
/// UI at run time, the folder transport in the app's own container, and a disk that refuses writes. The Mac test build always
/// launches with the same arguments, so this menu is its way to reach them. Not in Release
/// builds; not localized, as no user sees it.
struct SyncDebugCommands: Commands {
    let sync: SyncService
    @AppStorage(SyncTransportFactory.debugFolderTransportKey) private var usesFolderTransport = false
    @AppStorage(SyncTransportFactory.debugFolderAccountKey) private var folderAccount = ""
    @AppStorage(SettingsPaneDebug.smallScreenKey) private var simulatesSmallScreen = false
    @AppStorage(SaveProblemDebug.key) private var saveProblem = ""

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
            Picker(selection: $saveProblem) {
                Text(verbatim: "Works").tag("")
                Text(verbatim: "Storage Full").tag(SaveProblemDebug.storageFull)
                Text(verbatim: "Cannot Write").tag(SaveProblemDebug.cannotWrite)
            } label: {
                Text(verbatim: "Saving Notes and Drawings")
            }
            Divider()
            Toggle(isOn: $simulatesSmallScreen) {
                Text(verbatim: "Settings as on a 1280 × 800 Screen")
            }
        }
    }
}
#endif
