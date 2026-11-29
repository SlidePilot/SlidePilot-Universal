#if os(iOS)
import SwiftUI

/// Import Notes…, Export Notes…, Export Drawings… and the `.slidepilot` file (NOTES-11) in
/// one toolbar menu on iPad and iPhone: the iPad hides its menu bar until it is pulled down,
/// the iPhone has none (NOTES-06, DRAW-10). One menu keeps the toolbar short and names each
/// command next to its symbol.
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
            Button("Import Notes…", systemImage: "square.and.arrow.down") { notesFile?.importNotes() }
                .disabled(notesFile == nil)
            Button("Export Notes…", systemImage: "square.and.arrow.up") { notesFile?.exportNotes() }
                .disabled(notesFile == nil)
            Button("Export Drawings…", systemImage: DrawingsExportCommands.symbol) { drawingsExport?.export() }
                .disabled(drawingsExport == nil)
            // Notes, drawings and settings in one file (NOTES-11).
            Section {
                Button("Import SlidePilot File…", systemImage: SlidePilotFileCommands.importSymbol) {
                    slidePilotFile?.importFile()
                }
                .disabled(slidePilotFile == nil)
                Button("Export SlidePilot File…", systemImage: SlidePilotFileCommands.exportSymbol) {
                    slidePilotFile?.exportFile()
                }
                .disabled(slidePilotFile == nil)
            }
        } label: {
            Label("Import and Export", systemImage: "tray.2")
        }
    }
}
#endif
