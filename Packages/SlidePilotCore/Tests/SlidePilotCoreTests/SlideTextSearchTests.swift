import SlidePilotCore
import Testing

@Suite
struct SlideTextSearchTests {
    // MARK: What the field holds

    // Numbers and labels go to a page, like before the search (LAY-06).
    @Test func numbersAndLabelsGoToPages() throws {
        #expect(NavigatorQuery("3", pageCount: 10) == .page(2))
        #expect(NavigatorQuery("42", pageCount: 10) == .page(9))
        let labels = try #require(PageLabels(["i", "ii", "1", "2"], hasSplitNotes: false))
        #expect(NavigatorQuery("ii", pageCount: 4, labels: labels) == .page(1))
    }

    @Test func otherTextSearches() {
        #expect(NavigatorQuery(" Results ", pageCount: 10) == .text("Results"))
        #expect(NavigatorQuery("3a", pageCount: 10) == .text("3a"))
        #expect(NavigatorQuery("2026", pageCount: 0) == .text("2026"))
        #expect(NavigatorQuery("intro", pageCount: 10).searchText == "intro")
        #expect(NavigatorQuery("3", pageCount: 10).searchText == nil)
    }

    @Test func emptyFieldIsNothing() {
        #expect(NavigatorQuery("", pageCount: 10) == .none)
        #expect(NavigatorQuery("   ", pageCount: 10) == .none)
    }

    // A space typed over a selected number, or only spaces and line breaks, is no search: the
    // field starts no search for it.
    @Test func whitespaceOnlyIsNothing() {
        for text in [" ", "  ", "\t", "\n", " \n\t ", "\u{00A0}"] {
            #expect(NavigatorQuery(text, pageCount: 10) == .none)
            #expect(NavigatorQuery(text, pageCount: 10).searchText == nil)
        }
        #expect(NavigatorQuery(" 3 ", pageCount: 10) == .page(2))
    }

    // MARK: Comparing text

    @Test func normalizedIgnoresCaseAccentsAndLigatures() {
        #expect(SlideTextSearch.normalized("Über CAFÉ") == "uber cafe")
        #expect(SlideTextSearch.normalized("\u{FB01}nal") == "final")
        #expect(SlideTextSearch.normalized("ＡＢＣ") == "abc")
    }

    // PDF text has a line break wherever the slide does.
    @Test func normalizedJoinsLines() {
        #expect(SlideTextSearch.normalized("  Two\nlines \t here\n") == "two lines here")
    }

    // MARK: Finding pages

    private func texts(_ pages: String...) -> [String] {
        pages.map(SlideTextSearch.normalized)
    }

    @Test func findsPagesInOrder() async {
        let texts = texts("Intro", "Results of the study", "Method", "More results")
        let matches = await SlideTextSearch.matches(of: "RESULTS", in: texts, frames: DeckFrames(pageCount: 4))
        #expect(matches == [1, 3])
    }

    @Test func phraseAcrossALineBreak() async {
        let texts = texts("The final\nresult", "Final")
        #expect(await SlideTextSearch.matches(of: "final  result", in: texts, frames: DeckFrames(pageCount: 2)) == [0])
        #expect(await SlideTextSearch.matches(of: "Résult", in: texts, frames: DeckFrames(pageCount: 2)) == [0])
    }

    @Test func noMatches() async {
        let texts = texts("Intro", "Method")
        #expect(await SlideTextSearch.matches(of: "zebra", in: texts, frames: DeckFrames(pageCount: 2)) == [])
        #expect(await SlideTextSearch.matches(of: "  ", in: texts, frames: DeckFrames(pageCount: 2)) == [])
        #expect(await SlideTextSearch.matches(of: " \n\t", in: texts, frames: DeckFrames(pageCount: 2)) == [])
    }

    // A frame counts once, with the first build step that has the text: here the frame of
    // pages 1–3 shows "late" from its second step on.
    @Test func buildStepsCountOnce() async {
        let texts = texts("Title", "Items", "Items late", "Items late more", "late again")
        let frames = DeckFrames(pageCount: 5) { $0 == 2 || $0 == 3 }
        #expect(await SlideTextSearch.matches(of: "late", in: texts, frames: frames) == [2, 4])
        #expect(await SlideTextSearch.matches(of: "items", in: texts, frames: frames) == [1])
    }

    // Frames of another deck length (detection not yet done after a reload) are not used.
    @Test func framesOfAnotherDeckAreIgnored() async {
        let texts = texts("A", "A", "A")
        let frames = DeckFrames(pageCount: 2) { $0 == 1 }
        #expect(await SlideTextSearch.matches(of: "a", in: texts, frames: frames) == [0, 1, 2])
    }

    @Test func cancelledSearchReturnsNil() async {
        let texts = Array(repeating: "slide", count: 1000)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await SlideTextSearch.matches(of: "slide", in: texts, frames: DeckFrames(pageCount: 1000))
        }
        #expect(await task.value == nil)
    }

    // MARK: Stepping through matches

    // A search starts after the slide on screen, also when that slide is a match, so Return
    // shows another slide.
    @Test func startsAfterTheCurrentSlide() {
        let matches = SlideSearchMatches(pages: [7, 2, 4])
        #expect(matches.pages == [2, 4, 7])
        #expect(matches.next(after: 0) == 2)
        #expect(matches.next(after: 4) == 7)
        #expect(matches.next(after: 8) == 2)
        #expect(SlideSearchMatches(pages: [4]).next(after: 4) == 4)
    }

    @Test func nextAndPreviousWrapAround() {
        let matches = SlideSearchMatches(pages: [2, 4, 7])
        #expect(matches.next(after: 2) == 4)
        #expect(matches.next(after: 5) == 7)
        #expect(matches.next(after: 7) == 2)
        #expect(matches.previous(before: 4) == 2)
        #expect(matches.previous(before: 2) == 7)
        #expect(matches.previous(before: 0) == 7)
    }

    @Test func noMatchesToStepTo() {
        let matches = SlideSearchMatches(pages: [])
        #expect(matches.isEmpty)
        #expect(matches.next(after: 0) == nil)
        #expect(matches.previous(before: 0) == nil)
    }
}
