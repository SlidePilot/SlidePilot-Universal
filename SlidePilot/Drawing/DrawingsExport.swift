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
    /// The same export for the iPad and iPhone toolbar menu, which focused values do not
    /// reach.
    @Entry var drawingsExport: FocusedDrawingsExport?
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

    func pdfData() throws -> Data {
        try DrawingsPDFExporter.export(pdf: pdf, drawings: drawings, region: region)
    }
}

private struct DrawingsExportModifier: ViewModifier {
    let session: PresentationSession
    let fileURL: URL?

    /// The running export (`fileExport`).
    @State private var exportRequest: UUID?

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.drawingsExport, drawingsExportCommand)
            .environment(\.drawingsExport, drawingsExportCommand)
            .fileExport($exportRequest, failureTitle: "The Drawings Couldn’t Be Exported") { _ in
                try await exportFile()
            }
    }

    private var drawingsExportCommand: FocusedDrawingsExport {
        FocusedDrawingsExport(export: { if exportRequest == nil { exportRequest = UUID() } })
    }

    /// The copy with the drawings at the moment of the command, written off the main actor.
    private func exportFile() async throws -> ExportedFile {
        let item = DrawingsPDF(
            pdf: session.data,
            drawings: session.drawing.drawings.pages,
            region: session.audienceRegion
        )
        let data: Data
        do {
            data = try await Self.pdfData(of: item)
        } catch {
            throw ExportFailure(String(localized: "SlidePilot couldn’t add the drawings to a copy of the PDF."))
        }
        return ExportedFile(
            data: data,
            contentType: .pdf,
            fileName: ExportFileName.drawings(forPDFNamed: fileURL?.lastPathComponent)
        )
    }

    @concurrent
    private static func pdfData(of item: DrawingsPDF) async throws -> Data {
        try item.pdfData()
    }
}
