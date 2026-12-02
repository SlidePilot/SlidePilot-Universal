/// The one-line title above a presenter slot (LAY-10).
///
/// Changed against the old app ("Current Slide n / count", "Next Slide", "Notes Slide
/// n / count"; product-owner decision 2026-11-25): shorter titles, and only the current
/// slot shows the counter.
public enum PresenterSlotTitle: Sendable, Equatable {
    /// The current slide with its number and the slide count.
    case current(SlideCounter)
    /// The next slide preview.
    case next
    /// The next slot after the last slide (old app: "Finished Presentation").
    case endOfPresentation
    /// The notes slot, split notes or text notes.
    case notes

    /// `numbers` are the slide numbers of the deck (NAV-10); `nil` counts pages.
    public init(slot: PresenterSlot, position: DeckPosition, numbers: SlideNumbers? = nil) {
        switch slot {
        case .current: self = .current(SlideCounter(page: position.page, pageCount: position.pageCount, numbers: numbers))
        case .next: self = position.isOnLastPage ? .endOfPresentation : .next
        case .notes: self = .notes
        }
    }
}

/// Where the talk stands: "7 / 18" on screen, "Slide 7 of 18" for VoiceOver and the Mac
/// window subtitle (LAY-10). With the build step, "7 / 18 (2/3)", if the slide has several (NAV-10).
public struct SlideCounter: Sendable, Hashable {
    /// One-based number of the current slide.
    public let number: Int
    public let count: Int
    /// `nil` for a slide with a single page.
    public let step: SlideStep?

    public init(number: Int, count: Int, step: SlideStep? = nil) {
        self.number = number
        self.count = count
        self.step = step
    }

    /// The slide number the audience sees, or the page number if the deck or the page has none.
    public init(page: Int, pageCount: Int, numbers: SlideNumbers? = nil) {
        self = numbers?.counter(ofPage: page) ?? SlideCounter(number: page + 1, count: pageCount)
    }
}

extension DeckPosition {
    /// The current page is the deck's last one, so no slide follows (LAY-09, LAY-10).
    public var isOnLastPage: Bool {
        page == pageCount - 1
    }
}
