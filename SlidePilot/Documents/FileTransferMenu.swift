#if os(iOS)
import SwiftUI

/// The File menu's Import and Export (`FileTransferCommands`) in one toolbar menu on iPad
/// and iPhone: the iPad hides its menu bar until it is pulled down, the iPhone has none
/// (NOTES-06, DRAW-10, NOTES-11). One menu keeps the toolbar short; its two sections have
/// the same items as the submenus.
///
/// The exports are plain buttons: the share sheet is presented from the presenter
/// (`exportShareSheet`), because a `ShareLink` in here loses its anchor when the menu sits in
/// the toolbar's overflow menu (#255).
struct FileTransferMenu: View {
    // From the environment: focused values do not reach a toolbar menu on iPad.
    @Environment(\.notesFile) private var notesFile
    @Environment(\.drawingsExport) private var drawingsExport
    @Environment(\.slidePilotFile) private var slidePilotFile

    var body: some View {
        Menu {
            Section("Import") {
                FileImportItems(notesFile: notesFile, slidePilotFile: slidePilotFile)
            }
            Section("Export") {
                FileExportItems(notesFile: notesFile, drawingsExport: drawingsExport, slidePilotFile: slidePilotFile)
            }
        } label: {
            Label("Import and Export", systemImage: "tray.2")
        }
    }
}
#endif
