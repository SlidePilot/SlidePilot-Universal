import Foundation
import PDFKit
import SlidePilotCore

/// The text on the slides, for the navigator's search (#169).
public enum SlideText {
    /// The text of each page, `SlideTextSearch.normalized(_:)`. `notesPosition` is the split
    /// position: only the half the audience sees counts, as only that half is in the
    /// navigator. Reads `data` off the calling actor, which takes a moment on long decks.
    /// `nil` if the PDF cannot be read or the task was cancelled.
    @concurrent
    public static func pages(of data: Data, notesPosition: NotesPosition) async -> [String]? {
        guard let document = PDFDocument(data: data), !document.isLocked else { return nil }
        let region = PageRegion.audience(notesPosition)
        var texts: [String] = []
        texts.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            if Task.isCancelled { return nil }
            texts.append(autoreleasepool {
                guard let page = document.page(at: index) else { return "" }
                let text = page.selection(for: FrameAnalyzer.pageRect(of: region, on: page))?.string ?? ""
                return SlideTextSearch.normalized(text)
            })
        }
        return texts
    }
}
