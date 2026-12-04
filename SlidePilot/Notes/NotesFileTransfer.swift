import SlidePilotCore
import SlidePilotRendering
import SwiftUI
import UniformTypeIdentifiers

extension FolderAccessStore {
    /// The folders the user allowed the app to read (ADR 0012), shared by all windows.
    static let app = FolderAccessStore(settings: UserDefaults.standard)
}

/// Import ▸ Notes… and Export ▸ Notes… of the focused presenter window (NOTES-06), in
/// `FileTransferCommands`. They replace the old Open and Save Notes; ⌘S is not used.
struct FocusedNotesFile {
    let importNotes: () -> Void
    let exportNotes: () -> Void
}

extension FocusedValues {
    @Entry var notesFile: FocusedNotesFile?
}

extension EnvironmentValues {
    /// The same commands for the iPad toolbar menu, which focused values do not reach.
    @Entry var notesFile: FocusedNotesFile?
}

extension View {
    /// Imports and exports the notes as legacy RTF files (NOTES-06, NOTES-09) and loads a
    /// legacy notes file next to the PDF when it opens (NOTES-08).
    func notesFileTransfer(_ session: PresentationSession, fileURL: URL?) -> some View {
        modifier(NotesFileTransferModifier(session: session, fileURL: fileURL))
    }
}

#if os(macOS)
/// An RTF notes file for the export panel.
private struct RTFNotesFile: FileDocument {
    static let readableContentTypes: [UTType] = [.rtf]
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif

private struct NotesFileTransferModifier: ViewModifier {
    let session: PresentationSession
    let fileURL: URL?

    /// What the open panel picks: a notes file, or the folder of a legacy notes file.
    private enum Picking: Equatable {
        case notesFile
        case folder(of: URL)
    }

    private struct Failure {
        let title: LocalizedStringKey
        let message: Text
    }

    /// Imported notes waiting for the user to confirm that they replace the current ones.
    private struct PendingImport: Identifiable {
        let id = UUID()
        let notes: CompanionNotes
    }

    /// What the open panel picks; kept after it closes, because SwiftUI resets the
    /// presentation before it calls the completion handler.
    @State private var picking = Picking.notesFile
    @State private var isPicking = false
    #if os(macOS)
    @State private var exportFile: RTFNotesFile?
    #else
    /// The exported notes on their way to the share sheet.
    @State private var sharedFile: TemporaryShareFile?
    #endif
    /// The running export; a new value per command, so every one starts its own task.
    @State private var exportRequest: UUID?
    @State private var legacyNotesFile: URL?
    /// Imported notes confirmed in draw mode, waiting for it to end (DRAW-05).
    @State private var deferredImport: PendingImport?
    @State private var pendingImport: PendingImport?
    @State private var failure: Failure?

    private var companion: DocumentCompanion { session.companion }
    private var pageCount: Int { session.cache.info.pageCount }

    /// Off in draw mode, like the rest of the Notes menu (DRAW-05): an import would change
    /// the locked layout.
    private var notesFileCommands: FocusedNotesFile? {
        session.notes.isAvailable && !session.drawing.isActive ? FocusedNotesFile(
            importNotes: { pick(.notesFile) },
            exportNotes: { if exportRequest == nil { exportRequest = UUID() } }
        ) : nil
    }

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.notesFile, notesFileCommands)
            .environment(\.notesFile, notesFileCommands)
            // On iPad the commands are also in the toolbar's Import and Export menu
            // (FileTransferMenu.swift).
            // The importer's unstructured tasks are short and stay on the main actor; a result that
            // arrives after the window closed is dropped by the checks in `importNotes`.
            // One importer for both cases: two importers on the same view would not both work.
            .fileImporter(
                isPresented: $isPicking,
                allowedContentTypes: picking == .notesFile ? [.rtf] : [.folder]
            ) { result in
                switch (result, picking) {
                case (.success(let url), .notesFile):
                    Task { await importNotes(from: url, accessing: url) }
                case (.success(let url), .folder(let notesFile)):
                    Task { await grantFolder(url, for: notesFile) }
                case (.failure(let error), _) where !error.isUserCancellation:
                    failure = Failure(title: "The Notes Couldn’t Be Imported", message: Text(error.localizedDescription))
                case (.failure, _):
                    break
                }
            }
            .fileDialogDefaultDirectory(defaultDirectory)
            #if os(macOS)
            .fileDialogMessage(dialogMessage)
            #endif
            .fileDialogConfirmationLabel(dialogConfirmationLabel)
            #if os(macOS)
            .fileExporter(
                isPresented: $exportFile.isPresented,
                document: exportFile,
                contentType: .rtf,
                defaultFilename: exportName
            ) { result in
                if case .failure(let error) = result, !error.isUserCancellation {
                    failure = Failure(
                        title: "The Notes Couldn’t Be Exported",
                        message: Text(error.localizedDescription)
                    )
                }
            }
            #else
            .exportShareSheet($sharedFile)
            #endif
            // Ends with the window: the export waits for the frames.
            .task(id: exportRequest) {
                guard let request = exportRequest else { return }
                await export()
                if exportRequest == request { exportRequest = nil }
            }
            // NOTES-08: offer a legacy notes file found next to the PDF once its entry is loaded.
            // Not after the user deleted the PDF's stored data (SET-07): its new entry must not
            // bring the notes back. Another entry taken over (NOTES-12) is checked again.
            .task(id: companion.entry?.id) {
                guard !companion.hasDeletedStoredData else { return }
                await loadLegacyNotes()
            }
            // Imported notes confirmed while draw mode had started are asked for again once
            // it ends (DRAW-05).
            .onChange(of: session.drawing.isActive) { _, isActive in
                guard !isActive, let deferred = deferredImport else { return }
                deferredImport = nil
                pendingImport = deferred
            }
            .alert(
                Text("Import Notes for This PDF?"),
                isPresented: $legacyNotesFile.isPresented,
                presenting: legacyNotesFile
            ) { notesFile in
                Button("Allow Access…") {
                    pick(.folder(of: notesFile))
                }
                Button("Don’t Import", role: .cancel) {
                    companion.updateSettings { $0.declinedLegacyNotes = true }
                }
            } message: { notesFile in
                Text("SlidePilot found the notes file “\(notesFile.lastPathComponent)” next to this PDF. To import it, allow SlidePilot to read the PDF’s folder. You only need to do this once per folder. You can also import the notes later.")
            }
            .alert(
                Text("Replace the Notes of This PDF?"),
                isPresented: $pendingImport.isPresented,
                presenting: pendingImport
            ) { pending in
                Button("Replace Notes", role: .destructive) {
                    if session.drawing.isActive {
                        // Draw mode started while the confirmation was up (DRAW-05).
                        deferredImport = pending
                    } else {
                        apply(pending.notes)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The imported notes replace the current notes of every slide.")
            }
            .alert(
                failure.map { Text($0.title) } ?? Text(verbatim: ""),
                isPresented: $failure.isPresented,
                presenting: failure
            ) { _ in
                Button("OK") {}
            } message: { failure in
                failure.message
            }
    }

    // MARK: - Open panel

    private func pick(_ target: Picking) {
        picking = target
        isPicking = true
    }

    private var defaultDirectory: URL? {
        if case .folder(let notesFile) = picking {
            return notesFile.deletingLastPathComponent()
        }
        return fileURL?.deletingLastPathComponent()
    }

    private var dialogMessage: Text {
        if case .folder(let notesFile) = picking {
            return Text("Allow SlidePilot to read the folder that contains “\(notesFile.lastPathComponent)”.")
        }
        return Text("Choose a SlidePilot notes file in RTF format.")
    }

    private var dialogConfirmationLabel: Text {
        if case .folder = picking {
            return Text("Allow Access")
        }
        return Text("Import")
    }

    // MARK: - Import

    /// Loads the legacy notes file next to the PDF if the PDF has no notes yet (NOTES-08).
    /// The app sees the file on macOS; on iPadOS only after a folder grant.
    private func loadLegacyNotes() async {
        guard let fileURL, companion.entry != nil else { return }
        let notesFile = LegacyNotesFileName.firstExisting(forPDFAt: fileURL) {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }
        let action = LegacyNotesAutoLoad.action(
            notesFile: notesFile,
            hasNotes: !(companion.notes?.isEmpty ?? true),
            declined: companion.settings.declinedLegacyNotes == true,
            grantedFolder: notesFile.flatMap { FolderAccessStore.app.grantedFolder(containing: $0) }
        )
        switch action {
        case .none:
            break
        case .load(let file, let folder):
            await importNotes(from: file, accessing: folder, isAutoLoad: true)
        case .askForFolder(let file):
            legacyNotesFile = file
        }
    }

    /// Stores the folder grant the user gave in the open panel and loads the notes file.
    private func grantFolder(_ folder: URL, for notesFile: URL) async {
        let isAccessing = folder.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { folder.stopAccessingSecurityScopedResource() }
        }
        guard FolderAccessStore.folderContains(folder, notesFile) else {
            failure = Failure(
                title: "The Notes Couldn’t Be Imported",
                message: Text("Choose the folder that contains “\(notesFile.lastPathComponent)”.")
            )
            return
        }
        // Without a bookmark the access still lasts until the app quits.
        try? FolderAccessStore.app.addGrant(for: folder)
        await importNotes(from: notesFile, accessing: folder, isAutoLoad: true)
    }

    /// Reads a SlidePilot 1 notes file. Notes that are not empty are only replaced after the
    /// user confirms; on failure the current notes stay.
    /// A file that fails to load on open is not tried again for this PDF, so the error shows
    /// once and not on every open; Import Notes… stays available.
    private func importNotes(from file: URL, accessing scope: URL, isAutoLoad: Bool = false) async {
        let entryID = companion.entry?.id
        do {
            let notes = try await Self.readNotes(from: file, accessing: scope, pageCount: pageCount)
            // The window may have closed, another entry's data been taken over (NOTES-12), or
            // draw mode started (DRAW-05) while the file was read: the import is dropped, like
            // the export. A file next to the PDF is loaded on its next open.
            guard !Task.isCancelled, companion.entry?.id == entryID, session.notes.isAvailable,
                  !session.drawing.isActive else { return }
            if companion.notes?.isEmpty ?? true {
                apply(notes)
            } else {
                pendingImport = PendingImport(notes: notes)
            }
        } catch is LegacyNotesRTFError {
            if isAutoLoad {
                companion.updateSettings { $0.declinedLegacyNotes = true }
            }
            failure = Failure(
                title: "The Notes Couldn’t Be Imported",
                message: Text("“\(file.lastPathComponent)” is not a SlidePilot notes file in RTF format.")
            )
        } catch {
            // Reading failed (no access, a download that failed): the format is not the cause.
            // Not marked as declined: the next open may succeed.
            failure = Failure(title: "The Notes Couldn’t Be Imported", message: Text(error.localizedDescription))
        }
    }

    /// Shows the imported notes (NOTES-06, NOTES-08).
    private func apply(_ notes: CompanionNotes) {
        // Never in draw mode (DRAW-05): the layout is locked.
        guard session.notes.isAvailable, !session.drawing.isActive else { return }
        session.notes.finishEditing()
        companion.setNotes(notes)
        session.layout.setVisible(.notes, true)
        // Switch to text notes so the imported notes are visible, like the old auto-load.
        // The old Open Notes… kept the mode (changed, NOTES-01).
        session.setNotesMode(.text)
    }

    /// Reads and parses off the main actor: large RTF files take a noticeable time.
    @concurrent
    private static func readNotes(from file: URL, accessing scope: URL, pageCount: Int) async throws -> CompanionNotes {
        let isAccessing = scope.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { scope.stopAccessingSecurityScopedResource() }
        }
        let data = try CoordinatedFileRead.data(at: file)
        return try LegacyNotesTransfer.notes(fromLegacyRTF: data, pageCount: pageCount)
    }

    // MARK: - Export

    private var exportName: String {
        LegacyNotesFileName.exportName(
            forPDFBaseName: fileURL?.deletingPathExtension().lastPathComponent,
            localizedNotes: String(
                localized: "NotesFileNameSuffix",
                defaultValue: "Notes",
                comment: "Suffix of the suggested notes file name: <pdf>-Notes.rtf"
            )
        )
    }

    /// Writes the notes as a legacy RTF file, one section per page (NOTES-06). A note shared by
    /// build steps is on each of their pages (NOTES-14).
    private func export() async {
        session.notes.finishEditing()
        // Right after opening, the build steps that share a note may not be known yet.
        await session.waitForFrames()
        // Draw mode may have started meanwhile; the command is off in it.
        guard !Task.isCancelled, session.notes.isAvailable, !session.drawing.isActive else { return }
        let notes = session.notes.forExport
        let pageCount = pageCount
        let data: Data
        do {
            data = try await Self.rtf(from: notes, pageCount: pageCount)
        } catch {
            failure = Failure(
                title: "The Notes Couldn’t Be Exported",
                message: Text("SlidePilot couldn’t convert the notes to RTF.")
            )
            return
        }
        guard !Task.isCancelled else { return }
        #if os(macOS)
        exportFile = RTFNotesFile(data: data)
        #else
        do {
            sharedFile = try await TemporaryShareFile.writing(data, named: exportName)
        } catch {
            failure = Failure(title: "The Notes Couldn’t Be Exported", message: Text(error.localizedDescription))
        }
        #endif
    }

    @concurrent
    private static func rtf(from notes: CompanionNotes?, pageCount: Int) async throws -> Data {
        try LegacyNotesTransfer.legacyRTF(from: notes, pageCount: pageCount)
    }
}

extension Error {
    /// The user cancelled an open or save panel: no failure to show.
    nonisolated var isUserCancellation: Bool {
        (self as? CocoaError)?.code == .userCancelled
    }
}
