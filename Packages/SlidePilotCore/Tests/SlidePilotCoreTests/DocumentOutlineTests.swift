import SlidePilotCore
import Testing

/// The outline of `Fixtures/outline.pdf`: 13 pages, a Beamer deck with sections and subsections.
private let beamer = DocumentOutline([
    .init(title: "Introduction", page: 1),
    .init(title: "Method", page: 3, children: [
        .init(title: "Setup", page: 3),
        .init(title: "Measurement", page: 6),
    ]),
    .init(title: "Results", page: 8, children: [
        .init(title: "Discussion", page: 10),
    ]),
    .init(title: "Conclusion", page: 11),
    .init(title: "Appendix", page: 12, children: [
        .init(title: "Backup", page: 12),
    ]),
], pageCount: 13)

private func titles(_ ids: [OutlineEntry.ID], in outline: DocumentOutline) -> [String] {
    ids.compactMap { outline.entry(withID: $0)?.title }
}

@Suite struct DocumentOutlineTests {
    @Test func numbersEntriesFromTopToBottom() {
        #expect(beamer.entries.map(\.id) == [0, 1, 4, 6, 7])
        #expect(beamer.entries[1].children.map(\.id) == [2, 3])
        #expect(beamer.entries[2].children.map(\.id) == [5])
        #expect(beamer.entries[4].children.map(\.id) == [8])
    }

    @Test func findsEntriesAtAnyLevel() {
        #expect(beamer.entry(withID: 3)?.title == "Measurement")
        #expect(beamer.entry(withID: 5)?.title == "Discussion")
        #expect(beamer.entry(withID: 7)?.title == "Appendix")
        #expect(beamer.entry(withID: 8)?.title == "Backup")
        #expect(beamer.entry(withID: 9) == nil)
        #expect(beamer.entry(withID: -1) == nil)
    }

    @Test func emptyOutline() {
        #expect(DocumentOutline.empty.isEmpty)
        #expect(DocumentOutline.empty.path(toCurrentEntryOnPage: 0).isEmpty)
        #expect(!beamer.isEmpty)
    }

    @Test(arguments: [
        (0, [String]()),
        (1, ["Introduction"]),
        (2, ["Introduction"]),
        // A section and its first subsection start on the same page: the subsection.
        (3, ["Method", "Setup"]),
        (5, ["Method", "Setup"]),
        (6, ["Method", "Measurement"]),
        (7, ["Method", "Measurement"]),
        // A section before its first subsection.
        (8, ["Results"]),
        (9, ["Results"]),
        (10, ["Results", "Discussion"]),
        (11, ["Conclusion"]),
        (12, ["Appendix", "Backup"]),
        (40, ["Appendix", "Backup"]),
    ])
    func currentEntryIsTheDeepestOnOrBeforeThePage(page: Int, path: [String]) {
        #expect(titles(beamer.path(toCurrentEntryOnPage: page), in: beamer) == path)
    }

    @Test func entriesOutOfPageOrderStillFindTheClosestStart() {
        let outline = DocumentOutline([
            .init(title: "Backup", page: 9),
            .init(title: "Start", page: 0),
            .init(title: "Middle", page: 5),
        ], pageCount: 10)
        #expect(titles(outline.path(toCurrentEntryOnPage: 4), in: outline) == ["Start"])
        #expect(titles(outline.path(toCurrentEntryOnPage: 6), in: outline) == ["Middle"])
        #expect(titles(outline.path(toCurrentEntryOnPage: 9), in: outline) == ["Backup"])
    }

    @Test func entriesWithoutDestinationAreNeverCurrent() {
        let outline = DocumentOutline([
            .init(title: "Heading", page: nil, children: [
                .init(title: "First", page: 2),
                .init(title: "Elsewhere", page: nil),
            ]),
        ], pageCount: 5)
        #expect(titles(outline.path(toCurrentEntryOnPage: 1), in: outline) == [])
        #expect(titles(outline.path(toCurrentEntryOnPage: 4), in: outline) == ["Heading", "First"])
    }

    @Test func pagesOutsideTheDeckHaveNoDestination() {
        let outline = DocumentOutline([
            .init(title: "Before", page: -1),
            .init(title: "Inside", page: 2),
            .init(title: "After", page: 3),
        ], pageCount: 3)
        #expect(outline.entries.map(\.page) == [nil, 2, nil])
    }

    @Test func titlesLoseLineBreaksAndSurroundingSpaces() {
        let outline = DocumentOutline([
            .init(title: "  Two\nlines \r\n here ", page: 0),
            .init(title: " \n ", page: 0),
        ], pageCount: 1)
        #expect(outline.entries.map(\.title) == ["Two lines here", ""])
    }
}
