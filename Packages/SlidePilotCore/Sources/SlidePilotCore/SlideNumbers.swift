/// The position of a page among the build steps of its slide: step `index` of `count`, both
/// one-based (NAV-10).
public struct SlideStep: Sendable, Hashable {
    public let index: Int
    public let count: Int

    public init(index: Int, count: Int) {
        self.index = index
        self.count = count
    }
}

/// The slide numbers of a deck with page labels (NAV-10), as the audience sees them on the
/// slides: the navigator, the slide counters and the remote all show these.
public struct SlideNumbers: Sendable, Equatable {
    private let frames: DeckFrames
    private let labels: PageLabels
    /// The highest number of the count each page belongs to; `nil` for a page without a number.
    private let counts: [Int?]
    /// The texts to reserve room for in the navigator: the longest number, with and without a
    /// step, and, as letters differ in width, the longest others.
    public let widest: [String]

    public init(frames: DeckFrames, labels: PageLabels) {
        self.frames = frames
        self.labels = labels
        let pages = 0..<frames.pageCount
        counts = Self.counts(pages.map { labels.label(ofPage: $0).flatMap { Int($0) } })

        var numbers = Set<String>()
        var steppedNumbers = Set<String>()
        var others = Set<String>()
        for page in pages {
            guard let label = labels.label(ofPage: page) else { continue }
            let step = Self.step(ofPage: page, frames: frames, labels: labels)
            // Capped, so an unusual label does not squeeze the thumbnails.
            let text = Self.text(String(label.prefix(8)), step)
            if !label.allSatisfy(\.isNumber) {
                others.insert(text)
            } else if step == nil {
                numbers.insert(text)
            } else {
                steppedNumbers.insert(text)
            }
        }
        let longest = { (texts: Set<String>, limit: Int) in
            texts.sorted { ($0.count, $0) > ($1.count, $1) }.prefix(limit)
        }
        widest = Array(longest(numbers, 1) + longest(steppedNumbers, 1) + longest(others, 3))
    }

    /// The build step a page is; `nil` for a slide with a single page.
    public func step(ofPage page: Int) -> SlideStep? {
        Self.step(ofPage: page, frames: frames, labels: labels)
    }

    /// The navigator's number of a page, with the build step in brackets if the slide has
    /// several: "2 (1)". `nil` if the page has no label.
    public func text(ofPage page: Int) -> String? {
        labels.label(ofPage: page).map { Self.text($0, step(ofPage: page)) }
    }

    /// The slide counter; `nil` if the page's label is not a number. The total is the highest
    /// number of the count the page belongs to: an appendix that starts again at 1 counts for itself.
    public func counter(ofPage page: Int) -> SlideCounter? {
        guard counts.indices.contains(page), let count = counts[page],
              let number = labels.label(ofPage: page).flatMap({ Int($0) })
        else { return nil }
        return SlideCounter(number: number, count: count, step: step(ofPage: page))
    }

    private static func text(_ label: String, _ step: SlideStep?) -> String {
        step.map { "\(label) (\($0.index))" } ?? label
    }

    /// Pages that are grouped but labeled on their own have a number each, so no step.
    private static func step(ofPage page: Int, frames: DeckFrames, labels: PageLabels) -> SlideStep? {
        let frame = frames.frame(containing: page)
        guard frame.count > 1, frame.contains(page), let label = labels.label(ofPage: page),
              frame.allSatisfy({ labels.label(ofPage: $0) == label })
        else { return nil }
        return SlideStep(index: page - frame.lowerBound + 1, count: frame.count)
    }

    private static func counts(_ numbers: [Int?]) -> [Int?] {
        // A lower number than before starts a new count.
        var countOfPage: [Int] = []
        var highest = [Int.min]
        for number in numbers {
            if let number {
                if number < highest[highest.count - 1] { highest.append(number) }
                highest[highest.count - 1] = number
            }
            countOfPage.append(highest.count - 1)
        }
        return zip(numbers, countOfPage).map { number, count in number.map { _ in highest[count] } }
    }
}
