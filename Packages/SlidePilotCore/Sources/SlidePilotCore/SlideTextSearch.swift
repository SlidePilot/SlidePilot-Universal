import Foundation

/// What the navigator's field holds (LAY-06): a page to go to, or text to search the slides for.
///
/// New (#169): the old app only went to pages and left text search as a TODO in the same
/// field. A number or page label still goes to that page; any other text searches.
public enum NavigatorQuery: Equatable, Sendable {
    case none
    /// The zero-based page that the number or label points to.
    case page(Int)
    /// The text to search for, without surrounding spaces.
    case text(String)

    public init(_ text: String, pageCount: Int, labels: PageLabels? = nil) {
        if let page = NavigatorPageField.page(for: text, pageCount: pageCount, labels: labels) {
            self = .page(page)
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self = trimmed.isEmpty ? .none : .text(trimmed)
    }

    /// The text to search for, if this is a search.
    public var searchText: String? {
        if case .text(let text) = self { text } else { nil }
    }
}

/// Searches the slide text for the navigator (#169).
public enum SlideTextSearch {
    /// `text` as it is compared: without case, accents, ligatures or width differences, and
    /// with every run of spaces and line breaks as one space, so words that a line break
    /// separates on the slide still match.
    public static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// The pages whose text contains `query`, in order. A frame's build steps count once,
    /// with the first step that has the text; `frames` that do not fit `texts` are ignored.
    /// `texts` are already `normalized(_:)`. Runs off the calling actor; `nil` if cancelled.
    @concurrent
    public static func matches(of query: String, in texts: [String], frames: DeckFrames) async -> [Int]? {
        let needle = normalized(query)
        guard !needle.isEmpty else { return [] }
        let groupsFrames = frames.pageCount == texts.count
        var pages: [Int] = []
        var frame: Range<Int>?
        for (page, text) in texts.enumerated() {
            if page.isMultiple(of: 64), Task.isCancelled { return nil }
            if let frame, frame.contains(page) { continue }
            guard text.contains(needle) else { continue }
            pages.append(page)
            frame = groupsFrames ? frames.frame(containing: page) : nil
        }
        return Task.isCancelled ? nil : pages
    }
}

/// The pages a search found, and the match before or after a page. Both directions wrap
/// around, like Find Next and Find Previous.
public struct SlideSearchMatches: Equatable, Sendable {
    /// Zero-based, ascending.
    public let pages: [Int]

    public init(pages: [Int]) {
        self.pages = pages.sorted()
    }

    public var isEmpty: Bool { pages.isEmpty }

    /// The first match after `page`, or the first one. A new search starts here from the
    /// slide on screen, so Return shows another slide.
    public func next(after page: Int) -> Int? {
        pages.first { $0 > page } ?? pages.first
    }

    /// The last match before `page`, or the last one.
    public func previous(before page: Int) -> Int? {
        pages.last { $0 < page } ?? pages.last
    }
}
