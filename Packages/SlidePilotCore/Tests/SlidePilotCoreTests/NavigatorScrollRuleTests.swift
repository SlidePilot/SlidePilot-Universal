import SlidePilotCore
import Testing

@Suite struct NavigatorScrollRuleTests {
    private let shown = Self.base

    private func scrolls(from old: NavigatorScrollState?, to new: NavigatorScrollState) -> [NavigatorScroll] {
        NavigatorScrollRule.scrolls(from: old, to: new)
    }

    // MARK: Appearing

    @Test func appearingShowsTheCurrentSlide() {
        #expect(scrolls(from: nil, to: shown) == [
            NavigatorScroll(page: 4),
            NavigatorScroll(page: 4, waitsForLayout: true),
        ])
    }

    // A page number typed in the contents shows the thumbnails with its page highlighted.
    @Test func appearingWithAHighlightScrollsToIt() {
        var new = shown
        new.highlightedPage = 8
        #expect(scrolls(from: nil, to: new) == [NavigatorScroll(page: 4), NavigatorScroll(page: 8, isAnimated: true)])
    }

    @Test func appearingDuringASearchWithoutAHighlight() {
        var new = shown
        new.isSearching = true
        #expect(scrolls(from: nil, to: new) == [NavigatorScroll(page: 4)])
    }

    // MARK: Changes

    @Test func nothingChangedNothingScrolls() {
        #expect(scrolls(from: shown, to: shown).isEmpty)
    }

    private static let base = NavigatorScrollState(
        style: .list, columns: 1, width: 200, currentPage: 4,
        highlightedPage: nil, isSearching: false, isDisplayed: true
    )

    private static let arrangements: [NavigatorScrollState] = {
        var grid = base
        grid.style = .grid
        var columns = base
        columns.columns = 2
        var wider = base
        wider.width = 320
        return [grid, columns, wider]
    }()

    @Test(arguments: arrangements)
    func newArrangementShowsTheCurrentSlide(new: NavigatorScrollState) {
        #expect(scrolls(from: Self.base, to: new) == [NavigatorScroll(page: 4)])
    }

    @Test func slideChangeShowsTheNewSlide() {
        var new = shown
        new.currentPage = 9
        #expect(scrolls(from: shown, to: new) == [NavigatorScroll(page: 9)])
    }

    // A slide change, a new width and opening the navigator at once scroll once.
    @Test func severalChangesScrollOnce() {
        var old = shown
        old.isDisplayed = false
        var new = shown
        new.currentPage = 9
        new.width = 320
        #expect(scrolls(from: old, to: new) == [NavigatorScroll(page: 9)])
    }

    @Test func newHighlightScrollsToIt() {
        var new = shown
        new.highlightedPage = 7
        #expect(scrolls(from: shown, to: new) == [NavigatorScroll(page: 7, isAnimated: true)])
        var cleared = new
        cleared.highlightedPage = nil
        #expect(scrolls(from: new, to: cleared).isEmpty)
    }

    // A slide change during a search readies the next match: the current slide first, then
    // the match.
    @Test func slideChangeDuringASearch() {
        var old = shown
        old.isSearching = true
        old.highlightedPage = 6
        var new = old
        new.currentPage = 6
        new.highlightedPage = 8
        #expect(scrolls(from: old, to: new) == [NavigatorScroll(page: 6), NavigatorScroll(page: 8, isAnimated: true)])
    }

    @Test func clearedSearchShowsTheCurrentSlideOnceLaidOut() {
        var old = shown
        old.isSearching = true
        old.highlightedPage = 6
        #expect(scrolls(from: old, to: shown) == [NavigatorScroll(page: 4, waitsForLayout: true)])
    }

    // A page number replacing a search scrolls to that page, not to the current slide.
    @Test func searchReplacedByANumber() {
        var old = shown
        old.isSearching = true
        var new = shown
        new.highlightedPage = 2
        #expect(scrolls(from: old, to: new) == [NavigatorScroll(page: 2, isAnimated: true)])
    }

    @Test func startingASearchDoesNotScroll() {
        var new = shown
        new.isSearching = true
        #expect(scrolls(from: shown, to: new).isEmpty)
    }

    // A closed sidebar does not scroll; it shows the current slide when it opens again.
    @Test func openingTheNavigatorShowsTheCurrentSlide() {
        var closed = shown
        closed.isDisplayed = false
        #expect(scrolls(from: shown, to: closed).isEmpty)
        #expect(scrolls(from: closed, to: shown) == [NavigatorScroll(page: 4)])
    }
}

@Suite struct NavigatorStyleTests {
    @Test func contentsNeedAnOutline() {
        #expect(NavigatorStyle.contents.shown(hasOutline: true) == .contents)
        #expect(NavigatorStyle.contents.shown(hasOutline: false) == .list)
    }

    @Test(arguments: [NavigatorStyle.list, .grid], [true, false])
    func listAndGridStay(style: NavigatorStyle, hasOutline: Bool) {
        #expect(style.shown(hasOutline: hasOutline) == style)
    }

    // The stored choice must keep its raw values: they are in user defaults.
    @Test func storedValues() {
        #expect(NavigatorStyle.allCases.map(\.rawValue) == ["list", "grid", "contents"])
        #expect(NavigatorStyle.storageKey == "navigatorStyle")
    }
}
