import SlidePilotCore
import SlidePilotRendering
import SwiftUI
import UniformTypeIdentifiers

extension FolderAccessStore {
    /// The folders the user allowed the app to read (ADR 0012), shared by all windows.
    static let app = FolderAccessStore(settings: UserDefaults.standard)
}

/// Import ▸ Notes… and Export ▸ Notes… of the focused presenter window (NOTES-06), in
/// `FileTransferCommands`. Notes are saved automatically, so ⌘S is not used.
struct FocusedNotesFile {
    /// `nil` in draw mode (DRAW-05), where an import would change the locked layout.
    let importNotes: (() -> Void)?
    let exportNotes: () -> Void
}

extension FocusedValues {
    @Entry var notesFile: FocusedNotesFile?
}

extension EnvironmentValues {
    /// The same commands for the iPad and iPhone toolbar menu, which focused values do not
    /// reach.
    @Entry var notesFile: FocusedNotesFile?
}

extension View {
    /// Imports and exports the notes as RTF files (NOTES-06, NOTES-09) and loads a notes file
    /// next to the PDF when it opens (NOTES-08).
    func notesFileTransfer(_ session: PresentationSession, fileURL: URL?) -> some View {
        modifier(NotesFileTransferModifier(session: session, fileURL: fileURL))
    }
}

private struct NotesFileTransferModifier: ViewModifier {
    let session: PresentationSession
    let fileURL: URL?

    /// What the open panel picks: a notes file, or the folder of a legacy notes file.
    private enum Picking: Hashable {
        case notesFile
        case folder(of: URL)
    }

    private struct PickedImport: Hashable {
        let file: PickedFile
        let picking: Picking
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
    /// What the open panel picked, until it is imported (`requestTask`).
    @State private var picked: PickedImport?
    /// The running export (`fileExport`).
    @State private var exportRequest: UUID?
    @State private var legacyNotesFile: URL?
    /// Imported notes confirmed in draw mode, waiting for it to end (DRAW-05).
    @State private var deferredImport: PendingImport?
    @State private var pendingImport: PendingImport?
    @State private var failure: Failure?

    private var companion: DocumentCompanion { session.companion }
    private var pageCount: Int { session.cache.info.pageCount }

    /// Import is off in draw mode, like the rest of the Notes menu (DRAW-05): it would change
    /// the locked layout. Export changes nothing and stays on.
    private var notesFileCommands: FocusedNotesFile? {
        session.notes.isAvailable ? FocusedNotesFile(
            importNotes: session.drawing.isActive ? nil : { pick(.notesFile) },
            exportNotes: { if exportRequest == nil { exportRequest = UUID() } }
        ) : nil
    }

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.notesFile, notesFileCommands)
            .environment(\.notesFile, notesFileCommands)
            // On iPad and iPhone the commands are also in the toolbar's Import and Export menu
            // (FileTransferMenu.swift).
            // One importer for both cases: two importers on the same view would not both work.
            .queuedPresentation($isPicking) { view, isPresented in
                view.fileImporter(
                    isPresented: isPresented,
                    allowedContentTypes: picking == .notesFile ? [.rtf] : [.folder]
                ) { result in
                    switch result {
                    case .success(let url):
                        picked = PickedImport(file: PickedFile(url: url), picking: picking)
                    case .failure(let error) where !error.isUserCancellation:
                        failure = Failure(title: "The Notes Couldn’t Be Imported", message: Text(error.localizedDescription))
                    case .failure:
                        break
                    }
                }
            }
            // Ends with the window: a file read after it closed is dropped.
            .requestTask($picked) { picked in
                switch picked.picking {
                case .notesFile:
                    await importNotes(from: picked.file.url, accessing: picked.file.url)
                case .folder(let notesFile):
                    await grantFolder(picked.file.url, for: notesFile)
                }
            }
            .fileDialogDefaultDirectory(defaultDirectory)
            .fileDialogMessage(dialogMessage)
            .fileDialogConfirmationLabel(dialogConfirmationLabel)
            .fileExport($exportRequest, failureTitle: "The Notes Couldn’t Be Exported") { _ in
                try await exportFile()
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
            .queuedPresentation($legacyNotesFile.isPresented) { view, isPresented in
                view.alert(
                    Text("Import Notes for This PDF?"),
                    isPresented: isPresented,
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
            }
            .queuedPresentation($pendingImport.isPresented) { view, isPresented in
                view.alert(
                    Text("Replace the Notes of This PDF?"),
                    isPresented: isPresented,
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
            }
            .queuedPresentation($failure.isPresented) { view, isPresented in
                view.alert(
                    failure.map { Text($0.title) } ?? Text(verbatim: ""),
                    isPresented: isPresented,
                    presenting: failure
                ) { _ in
                    Button("OK") {}
                } message: { failure in
                    failure.message
                }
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

    /// Loads the notes file next to the PDF if the PDF has no notes yet (NOTES-08).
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

    /// Reads a notes file in the RTF format (NOTES-09). Notes that are not empty are only
    /// replaced after the user confirms; on failure the current notes stay.
    /// A file that fails to load on open is not tried again for this PDF, so the error shows
    /// once and not on every open; Import Notes… stays available.
    private func importNotes(from file: URL, accessing scope: URL, isAutoLoad: Bool = false) async {
        let entryID = companion.entry?.id
        do {
            let notes = try await Self.readNotes(from: file, accessing: scope, pageCount: pageCount)
            // A file next to the PDF that is dropped here is loaded on its next open.
            guard session.acceptsImport(readFor: entryID), session.notes.isAvailable else { return }
            if companion.notes?.isEmpty ?? true {
                apply(notes)
            } else {
                pendingImport = PendingImport(notes: notes)
            }
        } catch is LegacyNotesRTFError {
            // The window closed or another entry took over: nothing to mark or show.
            guard !Task.isCancelled else { return }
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
            guard !Task.isCancelled else { return }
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
        // Text notes, so the imported notes are visible (NOTES-01).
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

    /// The notes as an RTF file, one section per page (NOTES-06). A note shared by build steps
    /// is on each of their pages (NOTES-14).
    private func exportFile() async throws -> ExportedFile? {
        session.notes.finishEditing()
        // Right after opening, the build steps that share a note may not be known yet.
        await session.waitForFrames()
        guard !Task.isCancelled, session.notes.isAvailable else { return nil }
        let data: Data
        do {
            data = try await Self.rtf(from: session.notes.forExport, pageCount: pageCount)
        } catch {
            throw ExportFailure(String(localized: "SlidePilot couldn’t convert the notes to RTF."))
        }
        return ExportedFile(
            data: data,
            contentType: .rtf,
            fileName: ExportFileName.notes(forPDFNamed: fileURL?.lastPathComponent)
        )
    }

    @concurrent
    private static func rtf(from notes: CompanionNotes?, pageCount: Int) async throws -> Data {
        try LegacyNotesTransfer.legacyRTF(from: notes, pageCount: pageCount)
    }
}
