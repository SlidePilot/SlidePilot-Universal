import PDFKit
import SlidePilotCore

/// Reads a PDF's outline (bookmarks) for the navigator's contents (LAY-12).
enum PDFOutlineReader {
    /// Limits for damaged or hostile files: an outline that refers back to itself would
    /// otherwise never end. Real decks stay far below them.
    static let maximumDepth = 16
    static let maximumEntries = 5_000

    /// Runs on any thread: it only reads a `PDFDocument` the caller owns.
    static func outline(of document: PDFDocument) -> DocumentOutline {
        guard let root = document.outlineRoot else { return .empty }
        var remaining = maximumEntries
        return DocumentOutline(items(below: root, in: document, depth: 0, remaining: &remaining), pageCount: document.pageCount)
    }

    private static func items(
        below parent: PDFOutline,
        in document: PDFDocument,
        depth: Int,
        remaining: inout Int
    ) -> [DocumentOutline.Item] {
        guard depth < maximumDepth else { return [] }
        var items: [DocumentOutline.Item] = []
        for index in 0..<parent.numberOfChildren {
            guard remaining > 0 else { break }
            guard let child = parent.child(at: index) else { continue }
            remaining -= 1
            items.append(DocumentOutline.Item(
                title: child.label ?? "",
                page: page(of: child, in: document),
                children: Self.items(below: child, in: document, depth: depth + 1, remaining: &remaining)
            ))
        }
        return items
    }

    /// The page an entry goes to inside this PDF: its destination, or the destination of its
    /// go-to action. Other actions (web links, other files) have none.
    private static func page(of entry: PDFOutline, in document: PDFDocument) -> Int? {
        let destination = entry.destination ?? (entry.action as? PDFActionGoTo)?.destination
        guard let page = destination?.page else { return nil }
        let index = document.index(for: page)
        return index == NSNotFound ? nil : index
    }
}
