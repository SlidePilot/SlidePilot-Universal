import Foundation
import SlidePilotCore
import Testing

/// Frame detection on extracted data (NAV-10).
@Suite struct FrameDetectionTests {
    /// The first pages of all frames.
    private func starts(
        labels: [String?] = [], ranges: [ClosedRange<Int>?] = [], text: [[String]], hasSplitNotes: Bool = false
    ) -> [Int] {
        let pages = text.indices.map { index in
            FramePage(
                label: labels.isEmpty ? nil : labels[index],
                navigationRange: ranges.isEmpty ? nil : ranges[index]
            )
        }
        let frames = FrameDetection.frames(
            of: pages, labels: PageLabels(labels, hasSplitNotes: hasSplitNotes), lines: { text[$0] }, title: { text[$0].first ?? "" }
        )
        return text.indices.filter { frames.frame(containing: $0).lowerBound == $0 }
    }

    private let noText = Array(repeating: [String](), count: 5)

    // MARK: Navigation symbols

    @Test func readsNavigationRange() {
        // Page 3 of 10 (zero-based 2), frame of pages 1 to 3, as Beamer writes it.
        let links: [Int?] = [1, nil, 3, 0, 1, 3, 4, 0, 0, 9, 9]
        #expect(FramePage.navigationRange(links: links, page: 2, pageCount: 10) == 1...3)
    }

    @Test func readsNavigationRangeAfterOtherLinks() {
        // Headline and body links come first; the symbols are the only full sequence.
        let links: [Int?] = [5, nil, 0, 4, nil, 6, 3, 4, 5, 6]
        #expect(FramePage.navigationRange(links: links, page: 5, pageCount: 10) == 4...5)
    }

    @Test func readsNavigationRangeAtTheEnds() {
        #expect(FramePage.navigationRange(links: [0, nil, 1, 0, 0, 0, 1], page: 0, pageCount: 3) == 0...0)
        #expect(FramePage.navigationRange(links: [1, nil, 2, 0, 1, 2, 2], page: 2, pageCount: 3) == 1...2)
    }

    @Test(arguments: [
        [],
        [1, nil, 3],
        // The frame does not hold the page.
        [1, nil, 3, 3, 4, 5, 6],
        // Previous and next frame do not touch this one.
        [1, nil, 3, 0, 2, 2, 4],
        // Without the previous page, named action and next page first.
        [1, 2, 3, 1, 2, 2, 3],
    ] as [[Int?]])
    func ignoresOtherLinks(_ links: [Int?]) {
        #expect(FramePage.navigationRange(links: links, page: 2, pageCount: 10) == nil)
    }

    @Test func usesNavigationRanges() {
        #expect(starts(ranges: [0...0, 1...3, 1...3, 1...3, 4...4], text: noText) == [0, 1, 4])
    }

    // Not a tiling, so e.g. pages were removed or reordered: nothing is taken from the links.
    @Test func ignoresContradictingRanges() {
        #expect(starts(ranges: [0...0, 1...3, 1...3, 2...4, 2...4], text: noText) == [0, 1, 2, 3, 4])
        #expect(starts(ranges: [0...0, 1...9, nil, nil, nil], text: noText) == [0, 1, 2, 3, 4])
    }

    // plain frames have no symbols; they are never merged with a frame that has them.
    @Test func plainFrameAmongNavigationSymbols() {
        let text = [["A"], ["A"], ["B", "x"], ["B", "x", "y"], ["B", "x", "y"]]
        #expect(starts(ranges: [0...1, 0...1, nil, nil, 4...4], text: text) == [0, 2, 4])
    }

    // allowframebreaks: one range, but numbered and titled like slides of their own.
    @Test func frameBreaksWithLabels() {
        let ranges: [ClosedRange<Int>?] = [0...1, 0...1, 2...3, 2...3, 4...4]
        #expect(starts(labels: ["1", "1", "2", "3", "4"], ranges: ranges, text: noText) == [0, 2, 3, 4])
    }

    // In split-notes decks the labels are wrong, so the titles tell.
    @Test func frameBreaksWithoutLabels() {
        let ranges: [ClosedRange<Int>?] = [0...1, 0...1, 2...3, 2...3, 4...4]
        let text = [["Long I", "a"], ["Long II", "b"], ["Only", "a"], ["Only", "b"], ["End"]]
        #expect(starts(labels: ["1", "1", "1", "2", "1"], ranges: ranges, text: text, hasSplitNotes: true) == [0, 1, 2, 4])
    }

    // MARK: Labels

    private let labels = ["1", "2", "2", "2", "3"]

    @Test func equalLabelsWithTheSameTitle() {
        // \only replaces everything but the title.
        let text = [["Talk"], ["Title", "a"], ["Title", "b"], ["Title", "c"], ["End"]]
        #expect(starts(labels: labels, text: text) == [0, 1, 4])
    }

    @Test func equalLabelsWithContainedText() {
        let text = [["Talk"], ["one two"], ["one two three"], ["three"], ["End"]]
        #expect(starts(labels: labels, text: text) == [0, 1, 4])
    }

    // Themes may show the section above the title: not the title, even if only these pages have it.
    @Test func sectionNameAboveTheTitle() {
        let pages = [("Backup", "Proof A"), ("Backup", "Proof B"), ("Backup", "Proof B")]
        let frames = FrameDetection.frames(
            of: pages.map { _ in FramePage(label: "1") }, labels: PageLabels(["1", "1", "1"], hasSplitNotes: false),
            lines: { [pages[$0].0, pages[$0].1, "text \($0)"] }, title: { pages[$0].1 }
        )
        #expect(frames.frame(containing: 0) == 0..<1)
        #expect(frames.frame(containing: 1) == 1..<3)
    }

    // A frame shown again later has no text of its own.
    @Test func repeatedFrame() {
        let text = [["Title", "a"], ["Title", "a", "b"], ["Other", "c"], ["Title", "a"], ["Title", "a", "b"]]
        #expect(starts(labels: ["1", "1", "2", "3", "3"], text: text) == [0, 2, 3])
    }

    // A noframenumbering frame has the previous frame's label; footer and section name are
    // on other pages too and say nothing.
    @Test func noFrameNumbering() {
        let text = [
            ["Section", "Talk", "Name 1 / 3"], ["Section", "Title", "a", "Name 2 / 3"],
            ["Section", "Title", "a", "b", "Name 2 / 3"], ["Section", "Break", "c d e", "Name 2 / 3"],
            ["Section", "End", "Name 3 / 3"],
        ]
        #expect(starts(labels: labels, text: text) == [0, 1, 3, 4])
    }

    // Pages without any text are not grouped: in doubt, don't.
    @Test func equalLabelsWithoutText() {
        #expect(starts(labels: labels, text: noText) == [0, 1, 2, 3, 4])
    }

    @Test func emptyLabelsNeverGroup() {
        let text = Array(repeating: ["Title", "a", "b"], count: 4)
        #expect(starts(labels: ["i", "", "", "1"], text: text) == [0, 1, 2, 3])
    }

    @Test func differentLabelsNeverGroup() {
        let text = Array(repeating: ["Title", "a", "b"], count: 3)
        #expect(starts(labels: ["1", "1", "A-1"], text: text) == [0, 2])
    }

    // MARK: Text only

    @Test func textGrows() {
        let text = [["Talk"], ["Title", "a"], ["Title", "a", "b"], ["Title", "a", "b", "c"], ["Next", "a"]]
        #expect(starts(text: text) == [0, 1, 4])
    }

    // The slide number tells frames apart.
    @Test func slideNumberInFooter() {
        let text = [["Title", "a", "1 / 3"], ["Title", "a", "b", "2 / 3"], ["Title", "a", "b", "c", "2 / 3"]]
        #expect(starts(text: text) == [0, 1])
    }

    @Test func differentTitlesStayApart() {
        #expect(starts(text: [["One", "a"], ["Two", "One", "a"]]) == [0, 1])
    }

    // Slides with only a figure often share a title and a footer.
    @Test func titleAndFooterAreNotEnough() {
        let text = (0..<6).map { page in page < 4 ? ["Results", "Name"] : ["Title", "a\(page)", "Name"] }
        #expect(starts(text: text) == [0, 1, 2, 3, 4, 5])
    }

    @Test func replacedTextStaysApart() {
        #expect(starts(text: [["Title", "a"], ["Title", "b"]]) == [0, 1])
    }

    @Test func singlePage() {
        #expect(starts(text: [["Title", "a"]]) == [0])
    }
}

@Suite struct DeckFramesTests {
    /// Frames 0, 1–3, 4–5, 6.
    private let frames = DeckFrames(pageCount: 7) { [2, 3, 5].contains($0) }

    @Test func frameOfPage() {
        #expect((0..<7).map { frames.frame(containing: $0) } == [0..<1, 1..<4, 1..<4, 1..<4, 4..<6, 4..<6, 6..<7])
        #expect(frames.frame(containing: -1) == 0..<1)
        #expect(frames.frame(containing: 99) == 6..<7)
    }

    @Test func nextFrame() {
        #expect((0..<7).map { frames.nextFrameStart(after: $0) } == [1, 4, 4, 4, 6, 6, nil])
    }

    // A later step goes to the start of its own frame first.
    @Test func previousFrame() {
        #expect((0..<7).map { frames.previousFrameStart(before: $0) } == [nil, 0, 1, 1, 1, 4, 4])
    }

    @Test func singlePages() {
        let frames = DeckFrames(pageCount: 3)
        #expect(!frames.hasBuildSteps)
        #expect(frames.nextFrameStart(after: 0) == 1)
        #expect(frames.previousFrameStart(before: 2) == 1)
        #expect(self.frames.hasBuildSteps)
    }

    @Test func emptyDeck() {
        #expect(DeckFrames(pageCount: 0).frame(containing: 0) == 0..<1)
    }
}

@Suite struct PageLabelsTests {
    @Test func findsTheFirstPageIgnoringCase() throws {
        let labels = try #require(PageLabels(["i", "ii", "1", "2", "2", "A-1", ""], hasSplitNotes: false))
        #expect(labels.firstPage(labeled: "II") == 1)
        #expect(labels.firstPage(labeled: " 2 ") == 3)
        #expect(labels.firstPage(labeled: "a-1") == 5)
        #expect(labels.firstPage(labeled: "3") == nil)
        #expect(labels.firstPage(labeled: "") == nil)
        #expect(labels.label(ofPage: 4) == "2")
        #expect(labels.label(ofPage: 6) == nil)
        #expect(labels.label(ofPage: 7) == nil)
        #expect(labels.longest == ["2", "A-1", "ii", "i"])
    }

    @Test func labelsThatSayNothing() {
        #expect(PageLabels([], hasSplitNotes: false) == nil)
        #expect(PageLabels([nil, nil], hasSplitNotes: false) == nil)
        #expect(PageLabels(["1", "2", "3"], hasSplitNotes: false) == nil)
    }

    @Test func splitNotesLabelsAreNotTrusted() {
        #expect(PageLabels(["1", "1", "2"], hasSplitNotes: true) == nil)
        // Opened without the split position: the numbers go back and forth.
        #expect(PageLabels(["1", "1", "3", "2", "4"], hasSplitNotes: false) == nil)
    }

    // The appendix may count from 1 again; the first page with the number is meant.
    @Test func appendixCountsAgain() throws {
        let labels = try #require(PageLabels(["1", "2", "2", "3", "1", "2"], hasSplitNotes: false))
        #expect(labels.firstPage(labeled: "2") == 1)
    }

    // Stored per document and optional (SET-02).
    @Test func groupingSetting() throws {
        var settings = DocumentSettings()
        settings.groupsBuildSteps = false
        #expect(!settings.isEmpty)
        #expect(try JSONDecoder().decode(DocumentSettings.self, from: JSONEncoder().encode(settings)) == settings)
        #expect(try JSONDecoder().decode(DocumentSettings.self, from: Data(#"{"groupsBuildSteps":"x"}"#.utf8)).isEmpty)
    }

    // The label wins; without a match the page number counts as before.
    @Test func pageField() throws {
        let labels = try #require(PageLabels(["i", "1", "2", "2", "3"], hasSplitNotes: false))
        #expect(NavigatorPageField.page(for: "3", pageCount: 5, labels: labels) == 4)
        #expect(NavigatorPageField.page(for: "I", pageCount: 5, labels: labels) == 0)
        #expect(NavigatorPageField.page(for: "5", pageCount: 5, labels: labels) == 4)
        #expect(NavigatorPageField.page(for: "4", pageCount: 5, labels: labels) == 3)
        #expect(NavigatorPageField.page(for: "99", pageCount: 5, labels: labels) == 4)
        #expect(NavigatorPageField.page(for: "x", pageCount: 5, labels: labels) == nil)
        #expect(NavigatorPageField.page(for: "3", pageCount: 5) == 2)
        // A deck that got shorter, until it is read again.
        #expect(NavigatorPageField.page(for: "3", pageCount: 2, labels: labels) == 1)
    }
}
