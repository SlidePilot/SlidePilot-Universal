import SlidePilotCore
import SwiftUI
import UniformTypeIdentifiers

/// A `.slidepilot` file handed to an open document by the file's own window (NOTES-11).
struct SlidePilotFileRequest: Identifiable {
    let id = UUID()
    let file: SlidePilotFile
    /// The `.slidepilot` file's name, for messages.
    let fileName: String
}

extension SlidePilotFileImportCheck {
    /// The text of the confirmation, one paragraph per reason; `nil` when the import needs
    /// no confirmation.
    func confirmationMessage(for file: SlidePilotFile, named fileName: String, pageCount: Int) -> String? {
        guard needsConfirmation else { return nil }
        return reasons.map { reason in
            switch reason {
            case .replacesData:
                replacedDataParagraph(fileName: fileName)
            case .fileName:
                String(localized: "The file was exported for “\(file.pdfFileName)”.")
            case .pageCount:
                String(localized: "The file was exported for a PDF with a different number of pages (\(file.pdfPageCount) instead of \(pageCount)).")
            case .skipsDrawings:
                String(localized: "The drawings in the file aren’t imported because Save drawings is off.")
            }
        }
        .joined(separator: "\n\n")
    }

    /// Names only what the PDF has and loses; the file's settings are applied in every case.
    private func replacedDataParagraph(fileName: String) -> String {
        if replaced.isSuperset(of: [.notes, .drawings]) {
            String(localized: "The notes and drawings of this PDF are replaced by those in “\(fileName)”, and its settings are applied. This can’t be undone.")
        } else if replaced.contains(.notes) {
            String(localized: "The notes of this PDF are replaced by those in “\(fileName)”, and its settings are applied. This can’t be undone.")
        } else if replaced.contains(.drawings) {
            String(localized: "The drawings of this PDF are replaced by those in “\(fileName)”, and its settings are applied. This can’t be undone.")
        } else {
            String(localized: "The settings of this PDF are replaced by those in “\(fileName)”. This can’t be undone.")
        }
    }
}

/// Import and Export SlidePilot File… of the focused presenter window (NOTES-11).
struct FocusedSlidePilotFile {
    let importFile: () -> Void
    /// Opens the save panel on the Mac and the share sheet on iPad and iPhone.
    let exportFile: () -> Void
}

extension FocusedValues {
    @Entry var slidePilotFile: FocusedSlidePilotFile?
}

extension EnvironmentValues {
    /// The same commands for the iPad toolbar menu, which focused values do not reach.
    @Entry var slidePilotFile: FocusedSlidePilotFile?
}

extension View {
    /// Exports the document's notes, drawings and settings as a `.slidepilot` file and
    /// imports one (NOTES-11).
    func slidePilotFileTransfer(_ session: PresentationSession, fileURL: URL?) -> some View {
        modifier(SlidePilotFileTransferModifier(session: session, fileURL: fileURL))
    }
}

private struct SlidePilotFileTransferModifier: ViewModifier {
    let session: PresentationSession
    let fileURL: URL?

    /// Missing in snapshots; drawings then are not imported, as with the setting off.
    @Environment(AppSettings.self) private var settings: AppSettings?

    /// A file waiting for the user to confirm the import.
    private struct PendingImport: Identifiable {
        let id = UUID()
        let file: SlidePilotFile
        let fileName: String
        let message: String
        let replacesData: Bool
    }

    private struct Failure {
        let title: LocalizedStringKey
        let message: String
    }

    /// Runs the request check again when a request arrives, the entry loads or draw mode
    /// ends.
    private struct RequestTrigger: Hashable {
        let requestID: UUID?
        let entryID: UUID?
        let isDrawing: Bool
    }

    @State private var isImporting = false
    #if os(macOS)
    @State private var exportDocument: SlidePilotFileDocument?
    #else
    /// The exported file on its way to the share sheet.
    @State private var sharedFile: TemporaryShareFile?
    #endif
    @State private var pendingImport: PendingImport?
    @State private var failure: Failure?

    private var companion: DocumentCompanion { session.companion }
    private var savesDrawings: Bool { settings?.savesDrawings ?? false }

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.slidePilotFile, slidePilotFileCommands)
            .environment(\.slidePilotFile, slidePilotFileCommands)
            .onChange(of: fileURL, initial: true) { _, fileURL in
                session.fileURL = fileURL
            }
            // On a view of its own: the notes' importer is on the content, and two importers
            // on the same view would not both work.
            .background {
                Color.clear
                    .fileImporter(isPresented: $isImporting, allowedContentTypes: UTType.slidePilotFileTypes) { result in
                        switch result {
                        case .success(let url):
                            // A short task on the main actor; a result after the window closed
                            // is dropped because the entry is gone.
                            Task { await read(url) }
                        case .failure(let error) where !error.isUserCancellation:
                            failure = Failure(title: "The SlidePilot File Couldn’t Be Imported", message: error.localizedDescription)
                        case .failure:
                            break
                        }
                    }
                    #if os(macOS)
                    .fileDialogMessage(Text("Choose a SlidePilot file to import into this PDF."))
                    #endif
                    .fileDialogConfirmationLabel(Text("Import"))
            }
            #if os(macOS)
            .fileExporter(
                isPresented: $exportDocument.isPresented,
                document: exportDocument,
                contentType: .slidePilotFile,
                defaultFilename: exportName
            ) { result in
                if case .failure(let error) = result, !error.isUserCancellation {
                    failure = Failure(title: "The SlidePilot File Couldn’t Be Exported", message: error.localizedDescription)
                }
            }
            #else
            .exportShareSheet($sharedFile)
            #endif
            // A `.slidepilot` file opened on its own and applied to this PDF. It waits while
            // draw mode is on (DRAW-05): the import would replace the drawing being edited.
            .task(id: RequestTrigger(
                requestID: session.slidePilotFileRequest?.id,
                entryID: companion.entry?.id,
                isDrawing: session.drawing.isActive
            )) {
                guard companion.entry != nil, !session.drawing.isActive,
                      let request = session.slidePilotFileRequest else { return }
                session.slidePilotFileRequest = nil
                begin(request.file, named: request.fileName)
            }
            .alert(
                Text(pendingImport?.replacesData == true ? "Replace the Data of This PDF?" : "Import the SlidePilot File?"),
                isPresented: $pendingImport.isPresented,
                presenting: pendingImport
            ) { pending in
                Button("Import", role: pending.replacesData ? .destructive : nil) {
                    if session.drawing.isActive {
                        // Draw mode started while the confirmation was up (DRAW-05): the file
                        // waits like one handed over, and is asked for again when it ends.
                        session.slidePilotFileRequest = SlidePilotFileRequest(file: pending.file, fileName: pending.fileName)
                    } else {
                        apply(pending.file)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(pending.message)
            }
            .alert(
                failure.map { Text($0.title) } ?? Text(verbatim: ""),
                isPresented: $failure.isPresented,
                presenting: failure
            ) { _ in
                Button("OK") {}
            } message: { failure in
                Text(failure.message)
            }
    }

    /// Off in draw mode (DRAW-05): an import would replace the drawing being edited.
    private var slidePilotFileCommands: FocusedSlidePilotFile? {
        companion.entry != nil && !session.drawing.isActive ? FocusedSlidePilotFile(
            importFile: { isImporting = true },
            exportFile: export
        ) : nil
    }

    // MARK: - Export

    private var exportName: String {
        SlidePilotFile.exportName(forPDFNamed: fileURL?.lastPathComponent)
    }

    private func export() {
        session.notes.finishEditing()
        guard let file = companion.exportFile() else { return }
        #if os(macOS)
        exportDocument = SlidePilotFileDocument(file: file)
        #else
        let name = exportName
        // A short task on the main actor; a result after the window closed sets state that
        // is gone.
        Task {
            do {
                sharedFile = try await Self.shareFile(file, named: name)
            } catch {
                failure = Failure(title: "The SlidePilot File Couldn’t Be Exported", message: error.localizedDescription)
            }
        }
        #endif
    }

    #if os(iOS)
    /// Encodes and writes off the main actor.
    @concurrent
    private static func shareFile(_ file: SlidePilotFile, named name: String) async throws -> TemporaryShareFile {
        try TemporaryShareFile.write(SlidePilotFileFormat.encode(file), named: name)
    }
    #endif

    // MARK: - Import

    private func read(_ url: URL) async {
        let entryID = companion.entry?.id
        do {
            let file = try await Self.readFile(url)
            // The window may have closed, or draw mode started (DRAW-05), while a file in
            // iCloud Drive was downloaded: the import is dropped, like the notes export.
            guard !Task.isCancelled, entryID != nil, companion.entry?.id == entryID,
                  !session.drawing.isActive else { return }
            begin(file, named: url.lastPathComponent)
        } catch let error as SlidePilotFileFormat.DecodingError {
            failure = Failure(title: "The SlidePilot File Couldn’t Be Imported", message: SlidePilotFileView.message(for: error, fileName: url.lastPathComponent))
        } catch {
            failure = Failure(title: "The SlidePilot File Couldn’t Be Imported", message: error.localizedDescription)
        }
    }

    /// Reads and decodes off the main actor; coordinated, so a file in iCloud Drive is
    /// downloaded first. That blocks one thread of the pool meanwhile, which is acceptable for
    /// a single import the user started.
    @concurrent
    private static func readFile(_ url: URL) async throws -> SlidePilotFile {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }
        return try SlidePilotFileFormat.decode(CoordinatedFileRead.data(at: url))
    }

    /// Imports at once when nothing would be replaced and nothing differs; asks otherwise.
    private func begin(_ file: SlidePilotFile, named fileName: String) {
        guard let entry = companion.entry else { return }
        let pageCount = session.cache.info.pageCount
        // Drawings on screen count only with Save drawings on: otherwise the import keeps them.
        let check = SlidePilotFileImportCheck(
            file: file, pdfFileName: fileURL?.lastPathComponent, pageCount: pageCount,
            entry: entry, savesDrawings: savesDrawings,
            hasDrawingsOnScreen: !session.drawing.drawings.pages.isEmpty
        )
        if let message = check.confirmationMessage(for: file, named: fileName, pageCount: pageCount) {
            pendingImport = PendingImport(file: file, fileName: fileName, message: message, replacesData: check.replacesData)
        } else {
            apply(file)
        }
    }

    private func apply(_ file: SlidePilotFile) {
        // Never in draw mode (DRAW-05): it would replace the drawing being edited.
        guard !session.drawing.isActive else { return }
        session.notes.finishEditing()
        let savesDrawings = savesDrawings
        guard let settings = companion.importFile(file, includingDrawings: savesDrawings) else { return }
        if savesDrawings {
            // Replaces the drawings on screen; their changes reach the companion again.
            session.drawing.deleteAll()
            session.drawing.drawings.loadStoredPages(file.drawings?.pages ?? [:])
        }
        session.applyStoredSettings(settings)
    }
}
