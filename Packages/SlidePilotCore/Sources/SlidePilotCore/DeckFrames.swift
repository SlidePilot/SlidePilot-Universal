/// The frames of a deck (NAV-10): runs of consecutive pages that are the build steps of one
/// slide, like LaTeX Beamer's overlays. Every page belongs to exactly one frame.
public struct DeckFrames: Sendable, Equatable {
    public let pageCount: Int
    /// The first page of every frame, ascending; always starts with 0.
    private let starts: [Int]

    /// Every page is a frame of its own.
    public init(pageCount: Int) {
        self.init(pageCount: pageCount) { _ in false }
    }

    /// `continuesFrame(page)` says whether `page` belongs to the frame of the page before it.
    public init(pageCount: Int, continuesFrame: (Int) -> Bool) {
        self.pageCount = max(pageCount, 1)
        starts = [0] + (1..<max(pageCount, 1)).filter { !continuesFrame($0) }
    }

    /// Whether any frame has more than one page.
    public var hasBuildSteps: Bool { starts.count < pageCount }

    /// The pages of the frame that holds `page`.
    public func frame(containing page: Int) -> Range<Int> {
        let page = min(max(page, 0), pageCount - 1)
        // The last start at or before the page; `starts` is sorted.
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= page { low = middle } else { high = middle }
        }
        let end = low + 1 < starts.count ? starts[low + 1] : pageCount
        return starts[low]..<end
    }

    /// The first page of the next frame, or `nil` in the last frame.
    public func nextFrameStart(after page: Int) -> Int? {
        let end = frame(containing: page).upperBound
        return end < pageCount ? end : nil
    }

    /// Where "previous frame" goes: to the first page of the current frame when a later step
    /// is shown, so nothing is skipped on the way back, else to the first page of the frame
    /// before. `nil` on the first page.
    public func previousFrameStart(before page: Int) -> Int? {
        let page = min(max(page, 0), pageCount - 1)
        let start = frame(containing: page).lowerBound
        if page > start { return start }
        return start > 0 ? frame(containing: start - 1).lowerBound : nil
    }
}
