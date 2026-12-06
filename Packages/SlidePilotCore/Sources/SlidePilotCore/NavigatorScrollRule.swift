/// What decides where the navigator's thumbnails scroll to (LAY-11).
public struct NavigatorScrollState: Equatable, Sendable {
    /// The arrangement: the thumbnails move when it changes.
    public var style: NavigatorStyle
    public var columns: Int
    public var width: Double
    public var currentPage: Int
    /// The typed page or the highlighted match, which Return shows.
    public var highlightedPage: Int?
    /// Whether the field holds a search, so the thumbnails show only its matches.
    public var isSearching: Bool
    /// Whether the navigator is open. A closed sidebar stays in the window but does not scroll.
    public var isDisplayed: Bool

    public init(
        style: NavigatorStyle,
        columns: Int,
        width: Double,
        currentPage: Int,
        highlightedPage: Int?,
        isSearching: Bool,
        isDisplayed: Bool
    ) {
        self.style = style
        self.columns = columns
        self.width = width
        self.currentPage = currentPage
        self.highlightedPage = highlightedPage
        self.isSearching = isSearching
        self.isDisplayed = isDisplayed
    }
}

/// One scroll of the navigator's thumbnails to a page.
public struct NavigatorScroll: Equatable, Sendable {
    public var page: Int
    /// Only toward the highlighted page, unless motion is reduced.
    public var isAnimated: Bool
    /// Waits until the rows are laid out: a cleared search shows all slides again, and the
    /// scroll must reach the current one among them.
    public var waitsForLayout: Bool

    public init(page: Int, isAnimated: Bool = false, waitsForLayout: Bool = false) {
        self.page = page
        self.isAnimated = isAnimated
        self.waitsForLayout = waitsForLayout
    }
}

/// The navigator's one scroll rule (LAY-06, LAY-11): the current slide stays in view, and a
/// typed page or highlighted match scrolls into view.
public enum NavigatorScrollRule {
    /// The scrolls, in order, when the thumbnails go from `old` to `new`; `old` is `nil` when
    /// they appear. Empty if nothing scrolls.
    ///
    /// - Appearing, the thumbnails show the current slide, then the highlighted page; also a
    ///   page number typed in the contents, which shows the thumbnails.
    /// - A new width or arrangement, a slide change and opening the navigator show the
    ///   current slide.
    /// - A new highlighted page scrolls to it.
    /// - A cleared search shows all slides again, and the current one among them, once they
    ///   are laid out.
    public static func scrolls(from old: NavigatorScrollState?, to new: NavigatorScrollState) -> [NavigatorScroll] {
        let current = NavigatorScroll(page: new.currentPage)
        let afterClearedSearch = NavigatorScroll(page: new.currentPage, waitsForLayout: true)
        var scrolls: [NavigatorScroll] = []
        guard let old else {
            scrolls.append(current)
            if let page = new.highlightedPage {
                scrolls.append(NavigatorScroll(page: page, isAnimated: true))
            } else if !new.isSearching {
                scrolls.append(afterClearedSearch)
            }
            return scrolls
        }
        if old.style != new.style || old.columns != new.columns || old.width != new.width
            || old.currentPage != new.currentPage {
            scrolls.append(current)
        }
        if old.highlightedPage != new.highlightedPage, let page = new.highlightedPage {
            scrolls.append(NavigatorScroll(page: page, isAnimated: true))
        }
        if old.isSearching, !new.isSearching, new.highlightedPage == nil {
            scrolls.append(afterClearedSearch)
        }
        if !old.isDisplayed, new.isDisplayed, scrolls.last != current {
            scrolls.append(current)
        }
        return scrolls
    }
}
