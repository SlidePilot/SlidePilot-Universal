import Foundation
import PDFKit
import SlidePilotCore
import Testing
@testable import SlidePilotRendering

/// Reads a file from the repository's `Fixtures/` folder (tests run unhosted).
private func fixtureData(_ name: String, filePath: String = #filePath) throws -> Data {
    let root = URL(filePath: filePath)
        .deletingLastPathComponent() // SlidePilotRenderingTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // SlidePilotRendering
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent() // repository
    return try Data(contentsOf: root.appending(path: "Fixtures/\(name)"))
}

/// Titles and pages of an outline, indented by level.
private func lines(_ entries: [OutlineEntry], depth: Int = 0) -> [String] {
    entries.flatMap { entry in
        [String(repeating: "  ", count: depth) + "\(entry.title) \(entry.page.map(String.init) ?? "-")"]
            + lines(entry.children, depth: depth + 1)
    }
}

@Suite struct PDFOutlineReaderTests {
    @Test func readsTheSectionsOfABeamerDeck() throws {
        let info = try PDFInspector.inspect(fixtureData("outline.pdf"))
        #expect(info.pageCount == 13)
        #expect(lines(info.outline.entries) == [
            "Introduction 1",
            "Method 3",
            "  Setup 3",
            "  Measurement 6",
            "Results 8",
            "  Discussion 10",
            "Conclusion 11",
            // Beamer's \appendix adds a part of its own.
            "Appendix 12",
            "  Backup 12",
        ])
    }

    @Test func aPDFWithoutBookmarksHasAnEmptyOutline() throws {
        #expect(try PDFInspector.inspect(TestPDF.make(pages: 3)).outline.isEmpty)
        #expect(try PDFInspector.inspect(fixtureData("plain-slides.pdf")).outline.isEmpty)
    }

    @Test func readsDestinationsAndGoToActions() throws {
        let document = try #require(PDFDocument(data: TestPDF.make(pages: 4)))
        let root = PDFOutline()
        let byDestination = PDFOutline()
        byDestination.label = "Destination"
        byDestination.destination = PDFDestination(page: try #require(document.page(at: 2)), at: .zero)
        let byAction = PDFOutline()
        byAction.label = "Action"
        byAction.action = PDFActionGoTo(destination: PDFDestination(page: try #require(document.page(at: 1)), at: .zero))
        let byURL = PDFOutline()
        byURL.label = "Web"
        byURL.action = PDFActionURL(url: try #require(URL(string: "https://example.com")))
        root.insertChild(byDestination, at: 0)
        root.insertChild(byAction, at: 1)
        byAction.insertChild(byURL, at: 0)
        document.outlineRoot = root

        #expect(lines(PDFOutlineReader.outline(of: document).entries) == [
            "Destination 2",
            "Action 1",
            "  Web -",
        ])
    }

    @Test func stopsAtTheDepthLimit() throws {
        let document = try #require(PDFDocument(data: TestPDF.make(pages: 1)))
        let root = PDFOutline()
        var parent = root
        for level in 0..<(PDFOutlineReader.maximumDepth + 5) {
            let child = PDFOutline()
            child.label = "Level \(level)"
            parent.insertChild(child, at: 0)
            parent = child
        }
        document.outlineRoot = root

        var depth = 0
        var entries = PDFOutlineReader.outline(of: document).entries
        while let first = entries.first {
            depth += 1
            entries = first.children
        }
        #expect(depth == PDFOutlineReader.maximumDepth)
    }
}
