import Foundation

/// What frame detection knows about one page of a PDF (NAV-10).
public struct FramePage: Sendable, Equatable {
    /// The page label; `nil` if the PDF has no labels.
    public var label: String?
    /// The first and last page of the frame, as Beamer's navigation symbols on this page
    /// link to them; `nil` if the page has no navigation symbols.
    public var navigationRange: ClosedRange<Int>?

    public init(label: String? = nil, navigationRange: ClosedRange<Int>? = nil) {
        self.label = label
        self.navigationRange = navigationRange
    }

    /// Beamer's navigation symbols link in this order: previous page, a named action, next
    /// page, previous frame, first and last page of this frame, next frame. `nil` elements
    /// are links without a target page. Returns the frame, or `nil` if the links of `page`
    /// have no such sequence, e.g. because the theme hides the symbols.
    public static func navigationRange(links: [Int?], page: Int, pageCount: Int) -> ClosedRange<Int>? {
        guard links.count >= 7 else { return nil }
        let last = pageCount - 1
        for index in 0...(links.count - 7) {
            guard links[index] == max(page - 1, 0), links[index + 1] == nil, links[index + 2] == min(page + 1, last),
                  let previous = links[index + 3], let start = links[index + 4],
                  let end = links[index + 5], let next = links[index + 6],
                  start <= page, page <= end,
                  previous == max(start - 1, 0), next == min(end + 1, last)
            else { continue }
            return start...end
        }
        return nil
    }
}

/// Finds the frames of a deck, i.e. which pages are build steps of the same slide (NAV-10).
///
/// Beamer writes no frame data into the PDF, so this combines what it leaves there:
/// 1. Navigation symbols, whose links are exact. They are only used if all of them agree.
/// 2. Equal page labels, confirmed by the text: a `noframenumbering` frame has the label of
///    the frame before it.
/// 3. The text alone, when labels are missing or unreliable (split notes): the same title
///    and everything from the earlier step still there. Steps that only replace text
///    (`\only`) are not recognized then.
///
/// In doubt pages are not grouped: a missed step costs one key press, a wrong group hides a
/// slide from frame-wise navigation.
public enum FrameDetection {
    /// - Parameters:
    ///   - labels: `nil` if the PDF has no labels that can be trusted.
    ///   - lines: the text lines of a page, top to bottom, only of the half the audience sees.
    ///   - title: the frame title, i.e. the first line in the largest font, because themes may
    ///     put section names above it; empty without text.
    ///
    ///   `lines` and `title` are called only when needed, because reading text is slow, and
    ///   fonts (for the title) are much slower still.
    public static func frames(
        of pages: [FramePage], labels: PageLabels?,
        lines: @escaping (Int) -> [String], title: @escaping (Int) -> String
    ) -> DeckFrames {
        let ranges = navigationRanges(of: pages)
        var comparison = TextComparison(pageCount: pages.count, labels: labels, lines: lines, title: title)
        return DeckFrames(pageCount: pages.count) { page in
            if let range = ranges[page] {
                guard range.lowerBound < page else { return false }
                // Frames with `allowframebreaks` are one frame for the navigation symbols,
                // but their pages are numbered and titled like slides of their own.
                if let labels, labels.countFrames {
                    return labels.label(ofPage: page) == labels.label(ofPage: page - 1)
                }
                return comparison.hasSameTitle(page - 1, page)
            }
            // Frames without symbols (`plain`) among others with them.
            guard ranges[page - 1] == nil else { return false }
            if let labels {
                guard let label = labels.label(ofPage: page), label == labels.label(ofPage: page - 1) else { return false }
                return comparison.isSameFrame(page - 1, pageWithSameLabel: page)
            }
            return comparison.isStep(page - 1, followedBy: page)
        }
    }

    /// The frame each page's navigation symbols name, or all `nil` if they contradict each other.
    private static func navigationRanges(of pages: [FramePage]) -> [ClosedRange<Int>?] {
        let ranges = pages.map(\.navigationRange)
        // Every page of a named frame must name the same one, so frames cannot overlap.
        let agree = ranges.allSatisfy { range in
            guard let range else { return true }
            return ranges.indices.contains(range.lowerBound) && ranges.indices.contains(range.upperBound)
                && ranges[range].allSatisfy { $0 == range }
        }
        return agree ? ranges : Array(repeating: nil, count: pages.count)
    }
}

/// Compares the text of neighboring pages for `FrameDetection`.
private struct TextComparison {
    let pageCount: Int
    let labels: PageLabels?
    let readLines: (Int) -> [String]
    let readTitle: (Int) -> String
    private var knownLines: [Int: [String]] = [:]
    private var knownTitles: [Int: String] = [:]
    /// For each line, without its digits, the labels of the pages it is on.
    private var labelsOfLine: [String: Set<String>]?
    /// For each line, without its digits, the number of pages it is on.
    private var pagesOfLine: [String: Int]?

    init(
        pageCount: Int, labels: PageLabels?,
        lines: @escaping (Int) -> [String], title: @escaping (Int) -> String
    ) {
        self.pageCount = pageCount
        self.labels = labels
        readLines = lines
        readTitle = title
    }

    /// Pages without any text count as the same.
    mutating func hasSameTitle(_ first: Int, _ second: Int) -> Bool {
        title(of: first) == title(of: second)
    }

    /// Whether neighboring pages with the same label are the same frame: they share a title
    /// that no page with another label has, or (nearly) all words of one are on the other.
    /// Lines on other labels' pages, such as footers and section names, say nothing; nor do
    /// numbers, because the slide number is the same anyway.
    mutating func isSameFrame(_ first: Int, pageWithSameLabel second: Int) -> Bool {
        let sameTitle = hasSameTitle(first, second)
        let firstLines = ownLines(of: first)
        let secondLines = ownLines(of: second)
        if sameTitle, firstLines.contains(title(of: first)) { return true }
        let containment = max(
            Self.containment(of: firstLines, in: secondLines), Self.containment(of: secondLines, in: firstLines)
        )
        // A frame shown again (\againframe) has no line of its own.
        return containment >= (sameTitle ? 0.8 : 1) || isStep(first, followedBy: second)
    }

    /// Whether `second` looks like `first` with more on it. Numbers count, so a slide number
    /// in the footer tells frames apart. A title alone is not enough: slides with only a
    /// figure often share one.
    mutating func isStep(_ first: Int, followedBy second: Int) -> Bool {
        // First, because it needs no title.
        guard Self.containment(of: lines(of: first), in: lines(of: second)) == 1 else { return false }
        let title = title(of: first)
        return !title.isEmpty && hasSameTitle(first, second)
            && lines(of: first).contains { $0 != title && !isOnMostPages($0) }
    }

    private mutating func lines(of page: Int) -> [String] {
        if let known = knownLines[page] { return known }
        let new = readLines(page)
        knownLines[page] = new
        return new
    }

    private mutating func title(of page: Int) -> String {
        if let known = knownTitles[page] { return known }
        let new = readTitle(page)
        knownTitles[page] = new
        return new
    }

    /// The lines of `page` that no page with another label has.
    private mutating func ownLines(of page: Int) -> [String] {
        let labelsOfLine = labelsOfLine ?? makeLabelsOfLine()
        self.labelsOfLine = labelsOfLine
        return lines(of: page).filter { (labelsOfLine[Self.withoutDigits($0)]?.count ?? 0) <= 1 }
    }

    private mutating func makeLabelsOfLine() -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for page in 0..<pageCount {
            let label = labels?.label(ofPage: page) ?? ""
            for line in lines(of: page) {
                result[Self.withoutDigits(line), default: []].insert(label)
            }
        }
        return result
    }

    /// Short decks have too few pages to tell a footer from a slide.
    private mutating func isOnMostPages(_ line: String) -> Bool {
        guard pageCount >= 6 else { return false }
        let pagesOfLine = pagesOfLine ?? makePagesOfLine()
        self.pagesOfLine = pagesOfLine
        return (pagesOfLine[Self.withoutDigits(line)] ?? 0) * 2 > pageCount
    }

    private mutating func makePagesOfLine() -> [String: Int] {
        var result: [String: Int] = [:]
        for page in 0..<pageCount {
            for line in Set(lines(of: page).map(Self.withoutDigits)) {
                result[line, default: 0] += 1
            }
        }
        return result
    }

    private static func withoutDigits(_ line: String) -> String {
        line.filter { !$0.isNumber }
    }

    /// The share of words of `lines` that are also in `others`; 0 for no words.
    private static func containment(of lines: [String], in others: [String]) -> Double {
        var available: [Substring: Int] = [:]
        for word in others.flatMap({ $0.split(separator: " ") }) {
            available[word, default: 0] += 1
        }
        let words = lines.flatMap { $0.split(separator: " ") }
        guard !words.isEmpty else { return 0 }
        var found = 0
        for word in words where available[word, default: 0] > 0 {
            available[word, default: 0] -= 1
            found += 1
        }
        return Double(found) / Double(words.count)
    }
}
