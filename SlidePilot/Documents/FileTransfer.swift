import SlidePilotCore
import SwiftUI
import UniformTypeIdentifiers

// What the imports and exports of notes, drawings and SlidePilot files share (NOTES-06,
// DRAW-10, NOTES-11, SET-07).

/// A finished export: the file's contents and how to offer it.
nonisolated struct ExportedFile: Sendable {
    let data: Data
    let contentType: UTType
    let fileName: String
}

/// An export that failed with a message of its own instead of a system error.
nonisolated struct ExportFailure: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

/// A file the open panel picked, waiting for its import task. Its own ID, so picking the same
/// file again starts a new import.
struct PickedFile: Hashable {
    let id = UUID()
    let url: URL
}

extension View {
    /// Runs `perform` when `request` gets a value and sets it back to `nil` when it is done.
    ///
    /// The task belongs to the view: it is cancelled when the window closes, so an import or
    /// export that finishes later sees `Task.isCancelled` and changes nothing. A new request
    /// cancels a running one: the imports let the newer pick win, while the exports set
    /// `request` only while it is `nil`, so a second command during an export is ignored.
    func requestTask<Request: Hashable>(
        _ request: Binding<Request?>,
        perform: @escaping @MainActor (Request) async -> Void
    ) -> some View {
        modifier(RequestTaskModifier(request: request, perform: perform))
    }

    /// Runs an export when `request` gets a value and offers the file: a save panel on the
    /// Mac, the share sheet on iPad and iPhone.
    ///
    /// The work runs in a `requestTask`, so a result after the window closed is dropped.
    /// `request` is `nil` again once the file is offered. `makeFile` returns
    /// `nil` when there is nothing to export; an error it throws shows as an alert with
    /// `failureTitle`. Cancelling the save panel shows none.
    func fileExport<Request: Hashable>(
        _ request: Binding<Request?>,
        failureTitle: LocalizedStringKey,
        makeFile: @escaping @MainActor (Request) async throws -> ExportedFile?
    ) -> some View {
        modifier(FileExportModifier(request: request, failureTitle: failureTitle, makeFile: makeFile))
    }

    /// Opens the panel that picks a file, or a folder, for an import. Two on the same view do
    /// not both work. An error sets `failureMessage`, for `failureAlert`; cancelling does not.
    func fileImport(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        failureMessage: Binding<String?>,
        picked: @escaping (URL) -> Void
    ) -> some View {
        queuedPresentation(isPresented) { view, isPresented in
            view.fileImporter(isPresented: isPresented, allowedContentTypes: allowedContentTypes) { result in
                switch result {
                case .success(let url):
                    picked(url)
                case .failure(let error) where !error.isUserCancellation:
                    failureMessage.wrappedValue = error.localizedDescription
                case .failure:
                    break
                }
            }
        }
    }

    /// Tells the user that an import or export failed, while `message` has a value.
    func failureAlert(_ title: LocalizedStringKey, message: Binding<String?>) -> some View {
        queuedPresentation(message.isPresented) { view, isPresented in
            view.alert(Text(title), isPresented: isPresented, presenting: message.wrappedValue) { _ in
                Button("OK") {}
            } message: { message in
                Text(message)
            }
        }
    }
}

private struct RequestTaskModifier<Request: Hashable>: ViewModifier {
    @Binding var request: Request?
    let perform: @MainActor (Request) async -> Void

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                guard let current = request else { return }
                await perform(current)
                // Not when cancelled: if the view comes back, the task it starts for the same
                // request resets it, and a reset here would cancel that one.
                if !Task.isCancelled, request == current { request = nil }
            }
    }
}

private struct FileExportModifier<Request: Hashable>: ViewModifier {
    @Binding var request: Request?
    let failureTitle: LocalizedStringKey
    let makeFile: @MainActor (Request) async throws -> ExportedFile?

    #if os(macOS)
    /// The file the save panel writes.
    @State private var savedFile: ExportedFile?
    #else
    /// The file on its way to the share sheet; removed when the sheet is done.
    @State private var sharedFile: TemporaryShareFile?
    #endif
    @State private var failureMessage: String?

    func body(content: Content) -> some View {
        content
            .requestTask($request) { await run($0) }
            #if os(macOS)
            .fileExporter(
                isPresented: $savedFile.isPresented,
                document: savedFile.map { ExportedDocument(data: $0.data) },
                contentType: savedFile?.contentType ?? .data,
                defaultFilename: savedFile?.fileName
            ) { result in
                if case .failure(let error) = result, !error.isUserCancellation {
                    failureMessage = error.localizedDescription
                }
            }
            #else
            .exportShareSheet($sharedFile)
            #endif
            .failureAlert(failureTitle, message: $failureMessage)
    }

    private func run(_ request: Request) async {
        do {
            guard let file = try await makeFile(request), !Task.isCancelled else { return }
            #if os(macOS)
            savedFile = file
            #else
            let shared = try await TemporaryShareFile.writing(file.data, named: file.fileName)
            guard !Task.isCancelled else {
                shared.remove()
                return
            }
            sharedFile = shared
            #endif
        } catch {
            guard !Task.isCancelled else { return }
            failureMessage = error.localizedDescription
        }
    }
}

#if os(macOS)
/// Any finished export for the save panel, which writes it as it is. Nonisolated like the
/// app's other file documents: SwiftUI may call it off the main actor.
nonisolated private struct ExportedDocument: FileDocument {
    /// The exports' types, and `.data` for the closed save panel.
    static var readableContentTypes: [UTType] { [.rtf, .pdf, .slidePilotFile, .data] }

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

extension ExportFileName {
    /// `<pdf>-<localized "Notes">.rtf` (NOTES-06).
    static func notes(forPDFNamed pdfFileName: String?) -> String {
        notes(
            forPDFNamed: pdfFileName,
            localizedNotes: String(
                localized: "NotesFileNameSuffix",
                defaultValue: "Notes",
                comment: "Suffix of the suggested notes file name: <pdf>-Notes.rtf"
            )
        )
    }

    /// `<pdf>-<localized "Drawings">.pdf` (DRAW-10).
    static func drawings(forPDFNamed pdfFileName: String?) -> String {
        drawings(
            forPDFNamed: pdfFileName,
            localizedDrawings: String(
                localized: "DrawingsFileNameSuffix",
                defaultValue: "Drawings",
                comment: "Suffix of the suggested drawings file name: <pdf>-Drawings.pdf"
            )
        )
    }

    /// `<pdf>.slidepilot` (NOTES-11).
    static func slidePilotFile(forPDFNamed pdfFileName: String?) -> String {
        slidePilotFile(forPDFNamed: pdfFileName, untitled: String(localized: "Untitled"))
    }
}

extension PresentationSession {
    /// Whether a file read for an import may still be used once it is read. The window may
    /// have closed, the PDF's data been taken over (NOTES-12) or deleted (SET-07), or draw
    /// mode started (DRAW-05) while the file was read: then the import is dropped.
    /// - Parameter entryID: The companion entry when the read started.
    func acceptsImport(readFor entryID: UUID?) -> Bool {
        !Task.isCancelled && entryID != nil && companion.entry?.id == entryID && !drawing.isActive
    }
}

extension Error {
    /// The user cancelled an open or save panel: no failure to show.
    nonisolated var isUserCancellation: Bool {
        (self as? CocoaError)?.code == .userCancelled
    }
}
