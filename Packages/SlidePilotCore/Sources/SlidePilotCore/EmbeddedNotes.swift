import Foundation

/// Notes stored in the PDF itself as text annotations ("sticky notes", `/Text`), whichever
/// tool wrote them: Ipe, the LaTeX packages pdfpc and pdfcomment, Preview, Acrobat
/// (NOTES-15). Read-only: SlidePilot never writes to the PDF.
public struct EmbeddedNotes: Sendable, Equatable {
    /// The notes of every page in PDF order, cleaned up; empty for pages without notes.
    public let pages: [[String]]

    /// A PDF without text annotations.
    public static let none = EmbeddedNotes(pages: [])

    /// `pages` holds the raw annotation texts; empty ones are dropped.
    public init(pages: [[String]]) {
        self.pages = pages.map { $0.compactMap(Self.cleaned) }
    }

    /// Whether no page has a note, so the Embedded Notes choice is off.
    public var isEmpty: Bool { pages.allSatisfy(\.isEmpty) }

    /// The notes of a page as one plain text, separated by blank lines; `nil` if the page
    /// has none.
    public func text(forPage page: Int) -> String? {
        guard pages.indices.contains(page), !pages[page].isEmpty else { return nil }
        return pages[page].joined(separator: "\n\n")
    }

    /// PDF text uses CR or CRLF line ends (Acrobat writes CR); the notes show LF. Leading and
    /// trailing white space is left out, so notes are separated by exactly one blank line.
    static func cleaned(_ raw: String) -> String? {
        let text = raw
            .replacing("\r\n", with: "\n")
            .replacing("\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
