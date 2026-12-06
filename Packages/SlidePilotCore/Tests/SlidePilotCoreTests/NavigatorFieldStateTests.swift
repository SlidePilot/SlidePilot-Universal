import SlidePilotCore
import Testing

@Suite struct NavigatorFieldStateTests {
    typealias Field = NavigatorFieldState<Int>

    /// Ten slides; `source` stands for the PDF version and split position.
    private func deck(on page: Int = 0, source: Int = 1) -> NavigatorDeck<Int> {
        NavigatorDeck(pageCount: 10, currentPage: page, source: source)
    }

    /// A field with a finished search for `text` that found `pages`.
    private func searched(_ text: String, found pages: [Int], on page: Int = 0) -> Field {
        var field = Field(text: text)
        field.apply(found: pages, for: text, in: deck(on: page))
        return field
    }

    // MARK: Input

    @Test func numberHighlightsItsPage() {
        let field = Field(text: "4")
        #expect(field.query(in: deck()) == .page(3))
        #expect(field.highlightedPage(in: deck()) == 3)
        #expect(field.matches(in: deck()) == nil)
        #expect(!field.canStep(in: deck()))
    }

    @Test func labelHighlightsItsPage() throws {
        let labels = try #require(PageLabels(["i", "ii", "1", "2"], hasSplitNotes: false))
        let deck = NavigatorDeck(pageCount: 4, labels: labels, currentPage: 0, source: 1)
        #expect(Field(text: "ii").highlightedPage(in: deck) == 1)
    }

    @Test func textSearchesAndHighlightsTheMatchAfterTheCurrentSlide() {
        var field = Field(text: "results")
        #expect(field.query(in: deck()) == .text("results"))
        // Nothing until the search finished.
        #expect(field.matches(in: deck()) == nil)
        #expect(field.highlightedPage(in: deck(on: 4)) == nil)
        field.apply(found: [1, 3, 7], for: "results", in: deck(on: 4))
        #expect(field.matches(in: deck(on: 4))?.pages == [1, 3, 7])
        #expect(field.highlightedPage(in: deck(on: 4)) == 7)
        #expect(field.canStep(in: deck(on: 4)))
    }

    @Test func emptyFieldHighlightsNothing() {
        var field = Field()
        #expect(field.query(in: deck()) == .none)
        #expect(field.highlightedPage(in: deck()) == nil)
        #expect(field.submit(in: deck()) == nil)
        #expect(field.step(forward: true, in: deck()) == .ignored)
    }

    // The matches of the search before stay while the next one runs, but Return and the
    // highlight wait for it.
    @Test func earlierMatchesStayWhileTheNextSearchRuns() {
        var field = searched("res", found: [1, 3])
        field.text = "resu"
        #expect(field.matches(in: deck())?.pages == [1, 3])
        #expect(!field.isUpToDate(in: deck()))
        #expect(field.highlightedPage(in: deck()) == nil)
        #expect(!field.canStep(in: deck()))
    }

    // Matches of another PDF version or split position are never shown.
    @Test func matchesOfAnotherSourceAreNotShown() {
        let field = searched("results", found: [1])
        #expect(field.matches(in: deck(source: 2)) == nil)
        #expect(field.highlightedPage(in: deck(source: 2)) == nil)
    }

    // MARK: Return

    @Test func returnOnANumberGoesThereAndClearsTheField() {
        var field = Field(text: "4")
        #expect(field.submit(in: deck()) == .page(3))
        #expect(field.text.isEmpty)
    }

    @Test func returnOnAnUnknownPageDoesNothing() {
        var field = Field(text: "results")
        #expect(field.submit(in: deck()) == nil)
        #expect(field.text == "results")
    }

    // Return shows the match; once the slide changed, Return again shows the next one.
    @Test func returnAndReturnAgainOnASearch() {
        var field = searched("results", found: [1, 3, 7], on: 1)
        #expect(field.submit(in: deck(on: 1)) == .match(3))
        #expect(field.text == "results")
        field.currentPageDidChange(in: deck(on: 3))
        #expect(field.submit(in: deck(on: 3)) == .match(7))
        field.currentPageDidChange(in: deck(on: 7))
        #expect(field.submit(in: deck(on: 7)) == .match(1))
    }

    // MARK: Stepping

    @Test func steppingWrapsAround() {
        var field = searched("results", found: [1, 3, 7], on: 4)
        #expect(field.highlightedPage(in: deck(on: 4)) == 7)
        #expect(field.step(forward: true, in: deck(on: 4)) == .highlighted(1))
        #expect(field.step(forward: true, in: deck(on: 4)) == .highlighted(3))
        #expect(field.step(forward: false, in: deck(on: 4)) == .highlighted(1))
        #expect(field.step(forward: false, in: deck(on: 4)) == .highlighted(7))
        // Stepping never changes the slide; Return shows the highlighted match.
        #expect(field.submit(in: deck(on: 4)) == .match(7))
    }

    // While the field holds a search, the arrows stay with it, also while it runs or when it
    // found nothing.
    @Test func arrowsStayWithASearchThatCannotStep() {
        var running = Field(text: "results")
        #expect(running.step(forward: true, in: deck()) == .held)
        var none = searched("zebra", found: [])
        #expect(!none.canStep(in: deck()))
        #expect(none.step(forward: false, in: deck()) == .held)
        var number = Field(text: "3")
        #expect(number.step(forward: true, in: deck()) == .ignored)
    }

    // MARK: Page changes

    @Test func pageChangeReplacesAHalfTypedNumber() {
        var field = Field(text: "1")
        field.currentPageDidChange(in: deck(on: 5))
        #expect(field.text.isEmpty)
    }

    @Test func pageChangeKeepsASearchAndReadiesTheNextMatch() {
        var field = searched("results", found: [1, 3, 7], on: 0)
        _ = field.step(forward: true, in: deck())
        #expect(field.highlightedPage(in: deck()) == 3)
        field.currentPageDidChange(in: deck(on: 5))
        #expect(field.text == "results")
        #expect(field.highlightedPage(in: deck(on: 5)) == 7)
    }

    // A search that has not finished keeps its text; its highlight comes with its result.
    @Test func pageChangeDuringARunningSearch() {
        var field = Field(text: "results")
        field.currentPageDidChange(in: deck(on: 5))
        #expect(field.text == "results")
        field.apply(found: [1, 7], for: "results", in: deck(on: 5))
        #expect(field.highlightedPage(in: deck(on: 5)) == 7)
    }

    // MARK: Results

    // The same search found again (after a reload) keeps its match where it still is one.
    @Test func sameSearchFoundAgainKeepsItsMatch() {
        var field = searched("results", found: [1, 3, 7])
        _ = field.step(forward: true, in: deck())
        #expect(field.highlightedPage(in: deck()) == 3)
        field.apply(found: [1, 3, 8], for: "results", in: deck(source: 2))
        #expect(field.highlightedPage(in: deck(source: 2)) == 3)
        field.apply(found: [1, 8], for: "results", in: deck(source: 3))
        #expect(field.highlightedPage(in: deck(source: 3)) == 1)
    }

    // MARK: Interleaved searches (#354)

    // Searches run while the next keystroke arrives. A search of an earlier text that finishes
    // last is dropped, so the newest text keeps its matches and its highlight.
    @Test func lateResultOfAnEarlierTextIsDropped() {
        var field = searched("slide", found: [0, 5])
        field.apply(found: [0, 5], for: "slid", in: deck())
        #expect(field.result?.query == "slide")
        #expect(field.highlightedPage(in: deck()) == 5)
        #expect(field.pendingSearch(in: deck()) == nil)
    }

    // The interleaving seen on the Mac: after Esc the word is typed again; the search of "slid"
    // finishes after "e" was typed, and no search was started for "slide". The field then
    // names "slide" as still missing, and its result brings the highlight.
    @Test func newestTextStaysPendingUntilItsSearchFinished() {
        var field = searched("slide", found: [0, 5])
        _ = field.escape(in: deck())
        field.searchDidEnd()
        field.text = "s"
        field.apply(found: [0, 1, 3, 5], for: "s", in: deck())
        field.text = "sl"
        field.apply(found: [0, 5], for: "sl", in: deck())
        field.text = "slid"
        field.text = "slide"
        field.apply(found: [0, 5], for: "slid", in: deck())
        #expect(field.result?.query == "sl")
        #expect(field.matches(in: deck())?.pages == [0, 5])
        #expect(field.highlightedPage(in: deck()) == nil)
        #expect(field.pendingSearch(in: deck()) == "slide")
        field.apply(found: [0, 5], for: "slide", in: deck())
        #expect(field.highlightedPage(in: deck()) == 5)
        #expect(field.submit(in: deck()) == .match(5))
        #expect(field.pendingSearch(in: deck()) == nil)
    }

    @Test func pendingSearchNamesOnlyASearchWithoutItsResult() {
        #expect(Field().pendingSearch(in: deck()) == nil)
        #expect(Field(text: "4").pendingSearch(in: deck()) == nil)
        #expect(Field(text: " results ").pendingSearch(in: deck()) == "results")
        let field = searched("results", found: [1])
        #expect(field.pendingSearch(in: deck()) == nil)
        // A reload or another split position needs the search again.
        #expect(field.pendingSearch(in: deck(source: 2)) == "results")
    }

    // A space typed over a selected number leaves only whitespace: no search, nothing pending,
    // and the arrows go to the slides.
    @Test func whitespaceOnlyFieldHoldsNoSearch() {
        for text in [" ", "  ", " \n\t "] {
            var field = Field(text: text)
            #expect(field.query(in: deck()) == .none)
            #expect(field.pendingSearch(in: deck()) == nil)
            #expect(!field.isUpToDate(in: deck()))
            #expect(field.matches(in: deck()) == nil)
            #expect(field.submit(in: deck()) == nil)
            #expect(field.step(forward: true, in: deck()) == .ignored)
        }
        // After a search: a space over the text ends it, nothing stays pending.
        var field = searched("slide", found: [2])
        field.text = " "
        #expect(field.pendingSearch(in: deck()) == nil)
        #expect(field.matches(in: deck()) == nil)
    }

    // The search loop of the app searches `pendingSearch` until it is nil (#354). It ends after
    // one search for any text: the result of the pending text always makes the field up to
    // date, also when the text differs from it only by surrounding whitespace.
    @Test func searchingThePendingTextEndsTheLoop() {
        for text in ["slide", " slide", "slide ", "\tslide\n", "Slide", "3a", " ", "3"] {
            var field = Field(text: text)
            if let pending = field.pendingSearch(in: deck()) {
                field.apply(found: [], for: pending, in: deck())
            }
            #expect(field.pendingSearch(in: deck()) == nil, "\(text)")
        }
    }

    // A result whose text differs from the field's only by case or inner spaces is dropped and
    // the field's own text stays pending, so the loop searches that once more and then ends.
    @Test func resultForOtherCaseOrSpacingStaysPending() {
        var field = Field(text: "slide")
        field.apply(found: [1], for: "Slide", in: deck())
        #expect(field.result == nil)
        #expect(field.pendingSearch(in: deck()) == "slide")
        field.text = "final  result"
        field.apply(found: [1], for: "final result", in: deck())
        #expect(field.pendingSearch(in: deck()) == "final  result")
        field.apply(found: [1], for: "final  result", in: deck())
        #expect(field.pendingSearch(in: deck()) == nil)
        // Surrounding spaces belong to no search text, so a result for the trimmed text counts.
        field.text = " results "
        field.apply(found: [3], for: "results", in: deck())
        #expect(field.isUpToDate(in: deck()))
        #expect(field.pendingSearch(in: deck()) == nil)
    }

    // MARK: Clearing

    @Test func escapeClearsASearchButNotANumber() {
        var search = searched("results", found: [1])
        let clearedSearch = search.escape(in: deck())
        #expect(clearedSearch)
        #expect(search.text.isEmpty)
        var number = Field(text: "3")
        let clearedNumber = number.escape(in: deck())
        #expect(!clearedNumber)
        #expect(number.text == "3")
        var empty = Field()
        let clearedEmpty = empty.escape(in: deck())
        #expect(!clearedEmpty)
    }

    // A new search never starts with the matches of an earlier one.
    @Test func endedSearchForgetsItsMatches() {
        var field = searched("results", found: [1, 3])
        field.text = ""
        field.searchDidEnd()
        #expect(field.result == nil)
        field.text = "method"
        #expect(field.matches(in: deck()) == nil)
        #expect(field.highlightedPage(in: deck()) == nil)
    }
}
