import SlidePilotCore
import Testing

// NOTES-06, DRAW-10, NOTES-11: the file names the exports suggest.
@Suite
struct ExportFileNameTests {
    struct Row: CustomTestStringConvertible, Sendable {
        let pdfFileName: String?
        let notes: String
        let drawings: String
        let slidePilotFile: String

        var testDescription: String { pdfFileName.map { "“\($0)”" } ?? "no PDF name" }
    }

    @Test(arguments: [
        Row(pdfFileName: "talk.pdf", notes: "talk-Notizen.rtf", drawings: "talk-Zeichnungen.pdf", slidePilotFile: "talk.slidepilot"),
        // Only the last extension goes.
        Row(pdfFileName: "talk.v2.pdf", notes: "talk.v2-Notizen.rtf", drawings: "talk.v2-Zeichnungen.pdf", slidePilotFile: "talk.v2.slidepilot"),
        Row(pdfFileName: "talk", notes: "talk-Notizen.rtf", drawings: "talk-Zeichnungen.pdf", slidePilotFile: "talk.slidepilot"),
        // Without a name the localized word stands alone.
        Row(pdfFileName: nil, notes: "Notizen.rtf", drawings: "Zeichnungen.pdf", slidePilotFile: "Unbenannt.slidepilot"),
        Row(pdfFileName: "", notes: "Notizen.rtf", drawings: "Zeichnungen.pdf", slidePilotFile: "Unbenannt.slidepilot"),
    ])
    func names(_ row: Row) {
        #expect(ExportFileName.notes(forPDFNamed: row.pdfFileName, localizedNotes: "Notizen") == row.notes)
        #expect(ExportFileName.drawings(forPDFNamed: row.pdfFileName, localizedDrawings: "Zeichnungen") == row.drawings)
        #expect(ExportFileName.slidePilotFile(forPDFNamed: row.pdfFileName, untitled: "Unbenannt") == row.slidePilotFile)
    }
}
