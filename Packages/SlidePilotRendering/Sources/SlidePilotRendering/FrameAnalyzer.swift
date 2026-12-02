import CoreGraphics
import Foundation
import PDFKit
import SlidePilotCore

/// The frames and page labels of one PDF (NAV-10).
public struct DeckAnalysis: Sendable, Equatable {
    public let frames: DeckFrames
    /// `nil` if the PDF has no labels that tell more than the page numbers.
    public let labels: PageLabels?
    /// Follows the other two; built here, as that takes a moment on long decks.
    public let numbers: SlideNumbers?

    public init(frames: DeckFrames, labels: PageLabels?) {
        self.frames = frames
        self.labels = labels
        numbers = labels.map { SlideNumbers(frames: frames, labels: $0) }
    }
}

/// Reads what `FrameDetection` (Core) needs from a PDF.
public enum FrameAnalyzer {
    /// Reads `data` off the calling actor; it takes a moment on long decks. `notesPosition` is
    /// the split position: only the half the audience sees counts. `nil` if the PDF cannot be
    /// read or the task was cancelled.
    @concurrent
    public static func analyze(_ data: Data, notesPosition: NotesPosition) async -> DeckAnalysis? {
        analyze(data, notesPosition: notesPosition, readsLinks: true)
    }

    /// `readsLinks` is off only in tests, for a deck without navigation symbols: PDFKit cannot
    /// write one without links, as it drops the page labels on macOS 26.
    static func analyze(_ data: Data, notesPosition: NotesPosition, readsLinks: Bool) -> DeckAnalysis? {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else { return nil }
        let labels = hasFittingPageLabels(document) ? (0..<document.pageCount).map { document.page(at: $0)?.label } : nil
        let linkTargets = readsLinks ? document.documentRef.map(PDFLinkTargets.init) : nil
        var pages: [FramePage] = []
        for index in 0..<document.pageCount {
            if Task.isCancelled { return nil }
            pages.append(FramePage(
                label: labels?[index],
                navigationRange: FramePage.navigationRange(
                    links: linkTargets?.links(onPage: index) ?? [], page: index, pageCount: document.pageCount
                )
            ))
        }
        let pageLabels = labels.flatMap { PageLabels($0, hasSplitNotes: notesPosition != .none) }
        let region = PageRegion.audience(notesPosition)
        let selection = { (index: Int) -> PDFSelection? in
            guard !Task.isCancelled, let page = document.page(at: index) else { return nil }
            return page.selection(for: pageRect(of: region, on: page))
        }
        let frames = FrameDetection.frames(of: pages, labels: pageLabels) { index in
            autoreleasepool { lines(of: selection(index)?.string ?? "") }
        } title: { index in
            autoreleasepool { selection(index)?.attributedString.map(title(of:)) ?? "" }
        }
        return Task.isCancelled ? nil : DeckAnalysis(frames: frames, labels: pageLabels)
    }

    /// Whether the PDF has page labels whose ranges all start on pages it has. PDFKit numbers
    /// the pages itself when there are none. pgfpages (split notes) keeps the labels of the
    /// pages it combines, so their ranges run past the last page and PDFKit gives each page
    /// the label of another one, whatever split position the deck is opened with.
    private static func hasFittingPageLabels(_ document: PDFDocument) -> Bool {
        guard let catalog = document.documentRef?.catalog else { return false }
        var labels: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "PageLabels", &labels), let labels,
              let last = lastRangeStart(in: labels)
        else { return false }
        return last < document.pageCount
    }

    /// The highest page a range of this page label number tree starts on; `nil` without
    /// ranges or if the tree is malformed.
    private static func lastRangeStart(in node: CGPDFDictionaryRef, depth: Int = 0) -> Int? {
        // A tree of a few levels is enough for any deck; deeper ones are taken as malformed.
        guard depth < 16 else { return nil }
        var last: Int?
        var nums: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Nums", &nums), let nums {
            // Pairs of a page index and the label range starting there.
            for index in stride(from: 0, to: CGPDFArrayGetCount(nums), by: 2) {
                var start: CGPDFInteger = 0
                guard CGPDFArrayGetInteger(nums, index, &start) else { return nil }
                last = max(last ?? start, start)
            }
        }
        var kids: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
            for index in 0..<CGPDFArrayGetCount(kids) {
                var kid: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(kids, index, &kid), let kid,
                      let start = lastRangeStart(in: kid, depth: depth + 1)
                else { return nil }
                last = max(last ?? start, start)
            }
        }
        return last
    }

    /// The lines without empty ones, spaces collapsed.
    private static func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(collapsed).filter { !$0.isEmpty }
    }

    private static func collapsed(_ line: some StringProtocol) -> String {
        line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The first line in the largest font.
    private static func title(of text: NSAttributedString) -> String {
        var title = ""
        var largest: CGFloat = -1
        let string = text.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byLines) { line, range, _, _ in
            let line = collapsed(line ?? "")
            guard !line.isEmpty else { return }
            let size = (text.attribute(.font, at: range.location, effectiveRange: nil) as? NotesFont)?.pointSize ?? 0
            if size > largest {
                largest = size
                title = line
            }
        }
        return title
    }

    /// `region` is measured on the displayed page; PDFKit selects on the unrotated one.
    static func pageRect(of region: PageRegion, on page: PDFPage) -> CGRect {
        let box = page.bounds(for: .mediaBox)
        let displayed = region.unitRect
        // `/Rotate` turns the page clockwise. Page space has its origin bottom left.
        let unit = switch ((page.rotation % 360) + 360) % 360 {
        case 90: CGRect(x: displayed.minY, y: displayed.minX, width: displayed.height, height: displayed.width)
        case 180: CGRect(x: 1 - displayed.maxX, y: displayed.minY, width: displayed.width, height: displayed.height)
        case 270: CGRect(x: 1 - displayed.maxY, y: 1 - displayed.maxX, width: displayed.height, height: displayed.width)
        default: CGRect(x: displayed.minX, y: 1 - displayed.maxY, width: displayed.width, height: displayed.height)
        }
        return CGRect(
            x: box.minX + unit.minX * box.width, y: box.minY + unit.minY * box.height,
            width: unit.width * box.width, height: unit.height * box.height
        )
    }
}
