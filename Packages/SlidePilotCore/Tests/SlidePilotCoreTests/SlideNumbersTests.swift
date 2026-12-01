import SlidePilotCore
import Testing

@Suite struct SlideNumbersTests {
    /// `starts` are the first pages of the frames.
    private func numbers(_ labels: [String?], starts: Set<Int>) throws -> SlideNumbers {
        SlideNumbers(
            frames: DeckFrames(pageCount: labels.count) { !starts.contains($0) },
            labels: try #require(PageLabels(labels, hasSplitNotes: false))
        )
    }

    // As in Fixtures/overlays.pdf: a break page repeats the number of the slide before.
    @Test func stepsOnlyOnSlidesWithSeveral() throws {
        let numbers = try numbers(["1", "2", "2", "2", "2", "3", "3", "4"], starts: [0, 1, 4, 5, 7])
        #expect((0..<8).map { numbers.text(ofPage: $0) } == ["1", "2 (1)", "2 (2)", "2 (3)", "2", "3 (1)", "3 (2)", "4"])
        #expect(numbers.counter(ofPage: 0) == SlideCounter(number: 1, count: 4))
        #expect(numbers.counter(ofPage: 2) == SlideCounter(number: 2, count: 4, step: SlideStep(index: 2, count: 3)))
        #expect(numbers.counter(ofPage: 4) == SlideCounter(number: 2, count: 4))
        #expect(numbers.widest == ["4", "3 (2)"])
    }

    @Test func appendixCountsForItself() throws {
        let numbers = try numbers(["1", "2", "2", "3", "1", "2", "2"], starts: [0, 1, 3, 4, 5])
        #expect(numbers.counter(ofPage: 3) == SlideCounter(number: 3, count: 3))
        #expect(numbers.counter(ofPage: 4) == SlideCounter(number: 1, count: 2))
        #expect(numbers.counter(ofPage: 6) == SlideCounter(number: 2, count: 2, step: SlideStep(index: 2, count: 2)))
    }

    @Test func appendixThatCountsOnIsPartOfTheTotal() throws {
        let numbers = try numbers(["0", "1", "1", "2", "3"], starts: [0, 1, 3, 4])
        #expect(numbers.counter(ofPage: 0) == SlideCounter(number: 0, count: 3))
    }

    // The counter shows the page number there; the navigator shows the label.
    @Test func labelsThatAreNotNumbers() throws {
        let numbers = try numbers(["i", "ii", "1", "2", "A-1", "A-1", nil, "a very long label"], starts: [0, 1, 2, 3, 4, 6, 7])
        #expect(numbers.counter(ofPage: 1) == nil)
        #expect(SlideCounter(page: 1, pageCount: 8, numbers: numbers) == SlideCounter(number: 2, count: 8))
        #expect(numbers.counter(ofPage: 2) == SlideCounter(number: 1, count: 2))
        #expect(numbers.counter(ofPage: 4) == nil)
        #expect(numbers.text(ofPage: 5) == "A-1 (2)")
        #expect(numbers.counter(ofPage: 6) == nil)
        #expect(numbers.text(ofPage: 6) == nil)
        #expect(numbers.widest == ["2", "a very l", "A-1 (2)", "A-1 (1)"])
    }

    // Grouped by the navigation symbols, but every page has its own number.
    @Test func noStepsWhereEveryPageIsNumbered() throws {
        let numbers = try numbers(["i", "1", "2", "3"], starts: [0, 1, 3])
        #expect(numbers.text(ofPage: 2) == "2")
        #expect(numbers.counter(ofPage: 2) == SlideCounter(number: 2, count: 3))
    }

    @Test func pagesOutsideTheDeck() throws {
        let numbers = try numbers(["1", "1"], starts: [0])
        #expect(numbers.counter(ofPage: 2) == nil)
        #expect(numbers.text(ofPage: -1) == nil)
        #expect(numbers.step(ofPage: 5) == nil)
    }

    @Test func slotTitleAndPlainCounter() throws {
        let numbers = try numbers(["1", "2", "2"], starts: [0, 1])
        let position = DeckPosition(page: 1, pageCount: 3)
        #expect(PresenterSlotTitle(slot: .current, position: position, numbers: numbers)
            == .current(SlideCounter(number: 2, count: 2, step: SlideStep(index: 1, count: 2))))
        #expect(PresenterSlotTitle(slot: .next, position: DeckPosition(page: 2, pageCount: 3), numbers: numbers) == .endOfPresentation)
        #expect(SlideCounter(page: 1, pageCount: 3) == SlideCounter(number: 2, count: 3))
    }
}
