import SwiftUI

/// File ▸ Import and File ▸ Export (product-owner decision 2026-12-03, #302): one submenu
/// each instead of five items. Import: Notes… (⇧⌘O, NOTES-06) and SlidePilot File…
/// (NOTES-11). Export: Notes… (⇧⌘E), PDF with Drawings… (⌥⌘E, DRAW-10) and SlidePilot
/// File…. The exports open a save panel on the Mac and the share sheet on iPad and iPhone.
/// Notes are saved automatically, so ⌘S stays unused (ADR 0019).
struct FileTransferCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .importExport) {
            FileImportMenu()
            FileExportMenu()
        }
    }
}

/// The symbols of the Import and Export items on iPhone and iPad.
enum FileTransferSymbols {
    static let importMenu = "square.and.arrow.down"
    static let exportMenu = "square.and.arrow.up"
    static let notes = "note.text"
    /// Shows that the drawings are exported, not the plain PDF (DRAW-10).
    static let drawings = "pencil.and.scribble"
    static let importSlidePilotFile = "arrow.down.doc"
    static let exportSlidePilotFile = "doc.badge.arrow.up"
}

private struct FileImportMenu: View {
    @FocusedValue(\.notesFile) private var notesFile
    @FocusedValue(\.slidePilotFile) private var slidePilotFile

    var body: some View {
        Menu("Import") {
            FileImportItems(notesFile: notesFile, slidePilotFile: slidePilotFile, hasShortcuts: true)
        }
        .disabled(notesFile?.importNotes == nil && slidePilotFile?.importFile == nil)
    }
}

private struct FileExportMenu: View {
    @FocusedValue(\.notesFile) private var notesFile
    @FocusedValue(\.drawingsExport) private var drawingsExport
    @FocusedValue(\.slidePilotFile) private var slidePilotFile

    var body: some View {
        Menu("Export") {
            FileExportItems(
                notesFile: notesFile,
                drawingsExport: drawingsExport,
                slidePilotFile: slidePilotFile,
                hasShortcuts: true
            )
        }
        .disabled(notesFile == nil && drawingsExport == nil && slidePilotFile == nil)
    }
}

/// The items of the Import menus in the menu bar and the iPhone and iPad toolbar.
struct FileImportItems: View {
    let notesFile: FocusedNotesFile?
    let slidePilotFile: FocusedSlidePilotFile?
    /// Only the menu bar declares the shortcuts, so they exist once.
    var hasShortcuts = false

    var body: some View {
        Button { notesFile?.importNotes?() } label: { label("Notes…", FileTransferSymbols.notes) }
            // Import and Export both have a Notes item; VoiceOver and Voice Control tell them apart.
            .accessibilityLabel(Text("Import Notes"))
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("o", modifiers: [.command, .shift]) : nil)
            .disabled(notesFile?.importNotes == nil)
        // Notes, drawings and settings in one file (NOTES-11).
        Button { slidePilotFile?.importFile?() } label: { label("SlidePilot File…", FileTransferSymbols.importSlidePilotFile) }
            .accessibilityLabel(Text("Import SlidePilot File"))
            .disabled(slidePilotFile?.importFile == nil)
    }

    /// No symbols in the menu bar, where the File menu's items have none.
    @ViewBuilder private func label(_ title: LocalizedStringKey, _ systemImage: String) -> some View {
        if hasShortcuts { Text(title) } else { Label(title, systemImage: systemImage) }
    }
}

/// The items of the Export menus in the menu bar and the iPhone and iPad toolbar.
struct FileExportItems: View {
    let notesFile: FocusedNotesFile?
    let drawingsExport: FocusedDrawingsExport?
    let slidePilotFile: FocusedSlidePilotFile?
    var hasShortcuts = false

    var body: some View {
        Button { notesFile?.exportNotes() } label: { label("Notes…", FileTransferSymbols.notes) }
            .accessibilityLabel(Text("Export Notes"))
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("e", modifiers: [.command, .shift]) : nil)
            .disabled(notesFile == nil)
        // Not ⇧⌘S, which is easily mistaken for a save (DRAW-10).
        Button { drawingsExport?.export() } label: { label("PDF with Drawings…", FileTransferSymbols.drawings) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("e", modifiers: [.command, .option]) : nil)
            .disabled(drawingsExport == nil)
        Button { slidePilotFile?.exportFile() } label: { label("SlidePilot File…", FileTransferSymbols.exportSlidePilotFile) }
            .accessibilityLabel(Text("Export SlidePilot File"))
            .disabled(slidePilotFile == nil)
    }

    @ViewBuilder private func label(_ title: LocalizedStringKey, _ systemImage: String) -> some View {
        if hasShortcuts { Text(title) } else { Label(title, systemImage: systemImage) }
    }
}
