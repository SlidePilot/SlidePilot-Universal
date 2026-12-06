import Foundation

/// The file names that the exports suggest (NOTES-06, DRAW-10, NOTES-11): the PDF's name
/// without its extension and a suffix, or a localized word alone when the PDF has no name.
public enum ExportFileName {
    /// `<pdf>-<Notes>.rtf`, or `<Notes>.rtf` without a PDF name.
    /// - Parameter localizedNotes: The localized word for "Notes" (the app passes it in).
    public static func notes(forPDFNamed pdfFileName: String?, localizedNotes: String) -> String {
        name(pdfFileName, suffix: localizedNotes, fallback: localizedNotes, pathExtension: LegacyNotesFileName.pathExtension)
    }

    /// `<pdf>-<Drawings>.pdf`, or `<Drawings>.pdf` without a PDF name.
    public static func drawings(forPDFNamed pdfFileName: String?, localizedDrawings: String) -> String {
        name(pdfFileName, suffix: localizedDrawings, fallback: localizedDrawings, pathExtension: "pdf")
    }

    /// `<pdf>.slidepilot`, or `<Untitled>.slidepilot` without a PDF name.
    public static func slidePilotFile(forPDFNamed pdfFileName: String?, untitled: String) -> String {
        name(pdfFileName, suffix: nil, fallback: untitled, pathExtension: SlidePilotFileFormat.fileExtension)
    }

    /// The PDF's file name without its extension; `nil` for no name or an empty one.
    private static func baseName(ofPDFNamed pdfFileName: String?) -> String? {
        guard let pdfFileName else { return nil }
        let baseName = (pdfFileName as NSString).deletingPathExtension
        return baseName.isEmpty ? nil : baseName
    }

    private static func name(_ pdfFileName: String?, suffix: String?, fallback: String, pathExtension: String) -> String {
        let stem = baseName(ofPDFNamed: pdfFileName).map { base in suffix.map { "\(base)-\($0)" } ?? base } ?? fallback
        return "\(stem).\(pathExtension)"
    }
}
