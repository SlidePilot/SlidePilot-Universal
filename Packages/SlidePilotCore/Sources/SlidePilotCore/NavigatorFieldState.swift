import Foundation

/// What the navigator's field works on: what a typed number means, the slide on screen, and
/// the PDF version and split position (`source`) a search runs on (LAY-06, #169).
public struct NavigatorDeck<Source: Equatable & Sendable>: Equatable, Sendable {
    public var pageCount: Int
    /// The page labels (NAV-10), which win over page numbers.
    public var labels: PageLabels?
    public var currentPage: Int
    /// What the slide text was read from; matches of another source are not shown.
    public var source: Source

    public init(pageCount: Int, labels: PageLabels? = nil, currentPage: Int, source: Source) {
        self.pageCount = pageCount
        self.labels = labels
        self.currentPage = currentPage
        self.source = source
    }
}

/// The state of the navigator's page and search field (LAY-06, #169): the text, the query it
/// means, the last search's matches and the match that Return shows. Every rule for what
/// Return, Esc, ↓ and ↑ and a page change do to the field lives here; the app only reads the
/// slide text and moves the keyboard.
///
/// Draw mode needs no rule here: it closes the navigator (DRAW-05).
public struct NavigatorFieldState<Source: Equatable & Sendable>: Equatable, Sendable {
    /// The matches a search found.
    public struct Result: Equatable, Sendable {
        public let query: String
        /// The PDF version and split position the matches were found in.
        public let source: Source
        public let matches: SlideSearchMatches
    }

    /// What Return shows.
    public enum Submission: Equatable, Sendable {
        /// A typed page number or label; the field is cleared, so the next number starts fresh.
        case page(Int)
        /// The highlighted match; the search stays, and Return again shows the next match.
        case match(Int)
    }

    /// What ↓ and ↑ in the field, and Next Match and Previous Match, did.
    public enum Step: Equatable, Sendable {
        /// The match that is highlighted now.
        case highlighted(Int)
        /// The field holds a search that has nothing to step through (it runs, or found
        /// nothing): the arrows stay with the field and never change the slide.
        case held
        /// The field holds no search; the arrows change the slide.
        case ignored
    }

    /// What the field holds: a page number or label, or text to search for.
    public var text: String
    /// The last search that finished. It stays while the next one runs, so the thumbnails
    /// do not flash at every typed letter.
    public private(set) var result: Result?
    /// The match that Return shows, with a lighter frame in the navigator.
    private var highlight: Int?

    public init(text: String = "") {
        self.text = text
    }

    public func query(in deck: NavigatorDeck<Source>) -> NavigatorQuery {
        NavigatorQuery(text, pageCount: deck.pageCount, labels: deck.labels)
    }

    /// The matches to show for the field's search; `nil` for a page number, and while the
    /// first search, or the first after a reload or a new split position, runs. While the
    /// next search runs, the matches of the one before stay.
    public func matches(in deck: NavigatorDeck<Source>) -> SlideSearchMatches? {
        guard query(in: deck).searchText != nil, let result, result.source == deck.source else { return nil }
        return result.matches
    }

    /// Whether the matches are those of the text in the field, not of the search before.
    public func isUpToDate(in deck: NavigatorDeck<Source>) -> Bool {
        guard let text = query(in: deck).searchText, let result else { return false }
        return result.query == text && result.source == deck.source
    }

    /// The match that Return shows, if the field holds a search that found it.
    public func highlightedMatch(in deck: NavigatorDeck<Source>) -> Int? {
        isUpToDate(in: deck) ? highlight : nil
    }

    /// The page that Return shows, with a lighter frame: the typed page, or the highlighted
    /// match.
    public func highlightedPage(in deck: NavigatorDeck<Source>) -> Int? {
        switch query(in: deck) {
        case .none: nil
        case .page(let page): page
        case .text: highlightedMatch(in: deck)
        }
    }

    /// The text whose search is still missing: the field's search, if the last result is not
    /// of it. A search that finished asks this and searches again, so the newest text always
    /// gets its matches and its highlight, however the searches of earlier keystrokes
    /// interleave (#354).
    public func pendingSearch(in deck: NavigatorDeck<Source>) -> String? {
        guard let text = query(in: deck).searchText, !isUpToDate(in: deck) else { return nil }
        return text
    }

    /// Whether Next Match and Previous Match have something to do.
    public func canStep(in deck: NavigatorDeck<Source>) -> Bool {
        isUpToDate(in: deck) && result?.matches.isEmpty == false
    }

    /// Return in the field: the page to show, if any. A page number is cleared; a search stays.
    public mutating func submit(in deck: NavigatorDeck<Source>) -> Submission? {
        guard let page = highlightedPage(in: deck) else { return nil }
        guard query(in: deck).searchText != nil else {
            text = ""
            return .page(page)
        }
        return .match(page)
    }

    /// ↓ (`forward`) or ↑: highlights the next or previous match, wrapping around, starting
    /// from the highlighted match or the slide on screen.
    public mutating func step(forward: Bool, in deck: NavigatorDeck<Source>) -> Step {
        guard canStep(in: deck), let matches = result?.matches else {
            return query(in: deck).searchText == nil ? .ignored : .held
        }
        let from = highlight ?? deck.currentPage
        highlight = forward ? matches.next(after: from) : matches.previous(before: from)
        return highlight.map(Step.highlighted) ?? .held
    }

    /// The slide on screen changed (`deck.currentPage`): a half-typed number is replaced, and a
    /// search stays with the match after the new slide readied, so Return goes on from there.
    public mutating func currentPageDidChange(in deck: NavigatorDeck<Source>) {
        guard query(in: deck).searchText != nil else {
            text = ""
            return
        }
        guard isUpToDate(in: deck), let matches = result?.matches else { return }
        highlight = matches.next(after: deck.currentPage)
    }

    /// Esc: clears a search, as a search field does. `false` if the field holds none; the
    /// navigator then closes.
    public mutating func escape(in deck: NavigatorDeck<Source>) -> Bool {
        guard query(in: deck).searchText != nil else { return false }
        text = ""
        return true
    }

    /// The field no longer holds a search: forgets the last one, so a new search never shows
    /// the matches or the count of an earlier one while it runs.
    public mutating func searchDidEnd() {
        result = nil
        highlight = nil
    }

    /// Takes the pages a search for `query` found in `deck.source`. A new search highlights
    /// the first match after the slide on screen, so Return always goes somewhere new; the
    /// same search found again (after a reload, or once the frames are known) keeps its match
    /// where it still is one. A search for text that is no longer in the field is dropped
    /// (#354): it can finish after the search for the newer text and would hide its highlight.
    public mutating func apply(found pages: [Int], for query: String, in deck: NavigatorDeck<Source>) {
        guard query == self.query(in: deck).searchText else { return }
        let matches = SlideSearchMatches(pages: pages)
        if result?.query != query || !(highlight.map { matches.pages.contains($0) } ?? false) {
            highlight = matches.next(after: deck.currentPage)
        }
        result = Result(query: query, source: deck.source, matches: matches)
    }
}
