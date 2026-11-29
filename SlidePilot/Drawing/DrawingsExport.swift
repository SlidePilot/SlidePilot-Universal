import SlidePilotCore
import SlidePilotRendering
import SwiftUI
import UniformTypeIdentifiers

/// Export Drawings… of the focused presenter window (DRAW-10).
struct FocusedDrawingsExport {
    /// Opens the save panel on the Mac and the share sheet on iPad and iPhone.
    let export: () -> Void
}

extension FocusedValues {
    @Entry var drawingsExport: FocusedDrawingsExport?
}

extension EnvironmentValues {
    /// The same export for the iPad toolbar menu, which focused values do not reach.
    @Entry var drawingsExport: FocusedDrawingsExport?
}

/// File ▸ Export Drawings… (⌥⌘E), next to Export Notes… (⇧⌘E). The old app used ⇧⌘S,
/// which is easily mistaken for a save (DRAW-10). On iPad and iPhone the menu item and the
/// shortcut open the share sheet.
struct DrawingsExportCommands: Commands {
    /// Shows that the drawings are exported, not the plain PDF.
    static let symbol = "pencil.and.scribble"

    var body: some Commands {
        CommandGroup(after: .importExport) {
            DrawingsExportMenuItem()
        }
    }
}

private struct DrawingsExportMenuItem: View {
    @FocusedValue(\.drawingsExport) private var drawingsExport

    var body: some View {
        Button("Export Drawings…") { drawingsExport?.export() }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(drawingsExport == nil)
    }
}

extension View {
    /// Exports a copy of the PDF with the drawings as annotations (DRAW-10).
    func drawingsExport(_ session: PresentationSession, fileURL: URL?) -> some View {
        modifier(DrawingsExportModifier(session: session, fileURL: fileURL))
    }
}

/// What gets exported: the PDF on screen and the drawings at the moment of the export.
/// A value, so the export can run off the main actor.
nonisolated struct DrawingsPDF: Sendable {
    let pdf: Data
    let drawings: [Int: PageDrawing]
    /// The part of each page the canvas covers: the audience half with split notes, so a
    /// white canvas does not hide the notes half in the copy.
    let region: PageRegion
    let fileName: String

    func pdfData() throws -> Data {
        try DrawingsPDFExporter.export(pdf: pdf, drawings: drawings, region: region)
    }
}

#if os(macOS)
/// A finished PDF for the save panel.
private struct ExportedPDFFile: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf]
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

private struct DrawingsExportModifier: ViewModifier {
    let session: PresentationSession
    let fileURL: URL?

    #if os(macOS)
    @State private var exportFile: ExportedPDFFile?
    #else
    /// The exported copy on its way to the share sheet.
    @State private var sharedFile: TemporaryShareFile?
    #endif
    @State private var failureMessage: String?
    @State private var isExporting = false

    func body(content: Content) -> some View {
        content
            // A short task on the main actor; a result that arrives after the window closed
            // only sets state that is gone. A second ⌥⌘E during an export is ignored.
            .focusedSceneValue(\.drawingsExport, drawingsExportCommand)
            .environment(\.drawingsExport, drawingsExportCommand)
            #if os(macOS)
            .fileExporter(
                isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
                document: exportFile,
                contentType: .pdf,
                defaultFilename: drawingsPDF.fileName
            ) { result in
                // Cancelling the save panel is not a failure (DEF-05).
                if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                    failureMessage = error.localizedDescription
                }
            }
            #else
            .exportShareSheet($sharedFile)
            #endif
            .alert(
                Text("The Drawings Couldn’t Be Exported"),
                isPresented: Binding(get: { failureMessage != nil }, set: { if !$0 { failureMessage = nil } }),
                presenting: failureMessage
            ) { _ in
                Button("OK") {}
            } message: { message in
                Text(message)
            }
    }

    private var drawingsExportCommand: FocusedDrawingsExport {
        FocusedDrawingsExport(export: { Task { await export() } })
    }

    private var drawingsPDF: DrawingsPDF {
        DrawingsPDF(
            pdf: session.data,
            drawings: session.drawing.drawings.pages,
            region: session.audienceRegion,
            fileName: DrawingsPDFExporter.exportName(
                forPDFBaseName: fileURL?.deletingPathExtension().lastPathComponent,
                localizedDrawings: String(
                    localized: "DrawingsFileNameSuffix",
                    defaultValue: "Drawings",
                    comment: "Suffix of the suggested drawings file name: <pdf>-Drawings.pdf"
                )
            )
        )
    }

    /// Writes the copy off the main actor, then opens the save panel or the share sheet.
    private func export() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        let item = drawingsPDF
        let data: Data
        do {
            data = try await Self.pdfData(of: item)
        } catch {
            failureMessage = String(localized: "SlidePilot couldn’t add the drawings to a copy of the PDF.")
            return
        }
        #if os(macOS)
        exportFile = ExportedPDFFile(data: data)
        #else
        do {
            sharedFile = try await TemporaryShareFile.writing(data, named: item.fileName)
        } catch {
            failureMessage = error.localizedDescription
        }
        #endif
    }

    @concurrent
    private static func pdfData(of item: DrawingsPDF) async throws -> Data {
        try item.pdfData()
    }
}
