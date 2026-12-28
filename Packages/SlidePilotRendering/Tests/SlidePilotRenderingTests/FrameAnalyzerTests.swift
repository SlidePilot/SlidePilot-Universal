import CoreGraphics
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

/// The first pages (1-based) of all frames.
private func starts(of frames: DeckFrames) -> [Int] {
    var starts = [1]
    while let next = frames.nextFrameStart(after: starts[starts.count - 1] - 1) {
        starts.append(next + 1)
    }
    return starts
}

@Suite struct FrameAnalyzerTests {
    /// Title 1, Uncovered items 2–4, Break 5, Only 6–7, Pause 8–9, Long frame 10 and 11,
    /// Repeated 12, other frame 13, \againframe 14, Appendix 15–16.
    private let overlayStarts = [1, 2, 5, 6, 8, 10, 11, 12, 13, 14, 15]

    // The links of the navigation symbols: the noframenumbering frame (5) has the label of
    // the frame before it, the pages of the allowframebreaks frame (10, 11) share their links.
    @Test func navigationSymbols() async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData("overlays.pdf"), notesPosition: .none))
        #expect(starts(of: analysis.frames) == overlayStarts)
        #expect((0..<16).map { analysis.labels?.label(ofPage: $0) }
            == ["1", "2", "2", "2", "2", "3", "3", "4", "4", "5", "6", "7", "8", "9", "10", "10"])
    }

    // Read with CoreGraphics; must be the targets PDFKit finds.
    @Test(arguments: ["overlays.pdf", "links.pdf"])
    func linkTargets(_ file: String) throws {
        let document = try #require(PDFDocument(data: fixtureData(file)))
        let targets = PDFLinkTargets(document: try #require(document.documentRef))
        var count = 0
        for index in 0..<document.pageCount {
            let expected = try #require(document.page(at: index)).annotations.filter { $0.type == "Link" }.map {
                ($0.action as? PDFActionGoTo)?.destination.page.map(document.index(for:))
            }
            #expect(targets.links(onPage: index) == expected, "page \(index)")
            count += expected.compactMap { $0 }.count
        }
        #expect(count > 0)
    }

    // Without navigation symbols the labels and the text have to tell.
    @Test func labelsAndText() throws {
        let analysis = try #require(
            FrameAnalyzer.analyze(fixtureData("overlays.pdf"), notesPosition: .none, readsLinks: false)
        )
        #expect(analysis.labels != nil)
        #expect(starts(of: analysis.frames) == overlayStarts)
    }

    // Labels of split-notes decks are wrong and this one has no navigation symbols, so only
    // the text is left: the \only frame (6–7) stays ungrouped, nothing is grouped wrongly.
    @Test func splitNotesWithoutNavigationSymbols() async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData("overlays-notes-right.pdf"), notesPosition: .right))
        #expect(analysis.labels == nil)
        #expect(starts(of: analysis.frames) == [1, 2, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15])
    }

    // The same deck before the split position is set: its labels contradict themselves.
    @Test func splitNotesWithoutPosition() async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData("overlays-notes-right.pdf"), notesPosition: .none))
        #expect(analysis.labels == nil)
    }

    // pgfpages keeps the labels of the pages it combines, so they run past the last page; these
    // would read 1, 1, 1, 2. Also when the deck is opened without the split position.
    @Test(arguments: ["keyword-lowercase.pdf", "notes-right.pdf", "store-en.pdf"])
    func splitNotesLabelsRunPastTheLastPage(_ file: String) async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData(file), notesPosition: .none))
        #expect(analysis.labels == nil)
    }

    // Decks with build steps keep their labels; in media-embedded.pdf the last range starts
    // on the last page.
    @Test(arguments: ["video-options.pdf", "media-embedded.pdf"])
    func labelsThatFit(_ file: String) async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData(file), notesPosition: .none))
        #expect(analysis.labels != nil)
    }

    // A label tree split into nodes, as the PDF format allows: roman numbers, then 1.
    @Test func labelTreeWithKids() async throws {
        let data = TestPDF.make(pages: 3, pageLabels: "<< /Kids [6 0 R 7 0 R] >>", objects: [
            "<< /Limits [0 1] /Nums [0 << /S /r >>] >>",
            "<< /Limits [2 2] /Nums [2 << /S /D >>] >>",
        ])
        let analysis = try #require(await FrameAnalyzer.analyze(data, notesPosition: .none))
        #expect((0..<3).map { analysis.labels?.label(ofPage: $0) } == ["i", "ii", "1"])
    }

    @Test func labelTreeWithKidsPastTheLastPage() async throws {
        let data = TestPDF.make(pages: 3, pageLabels: "<< /Kids [6 0 R 7 0 R] >>", objects: [
            "<< /Limits [0 1] /Nums [0 << /S /r >>] >>",
            "<< /Limits [2 3] /Nums [2 << /S /D >> 3 << /S /D >>] >>",
        ])
        let analysis = try #require(await FrameAnalyzer.analyze(data, notesPosition: .none))
        #expect(analysis.labels == nil)
    }

    // Split-notes decks whose slides have no build steps: four or six frames whatever the labels.
    @Test(arguments: [
        ("notes-right.pdf", NotesPosition.right), ("notes-left.pdf", .left),
        ("notes-top.pdf", .top), ("notes-bottom.pdf", .bottom),
        ("rotated-notes-right.pdf", .right),
        ("store-en.pdf", .right), ("store-de.pdf", .right), ("store-fr.pdf", .right),
        ("store-es.pdf", .right), ("store-pt-BR.pdf", .right), ("store-ja.pdf", .right), ("store-it.pdf", .right),
        // Opened without the split position.
        ("notes-right.pdf", .none), ("store-en.pdf", .none),
        ("plain-slides.pdf", .none), ("links.pdf", .none), ("rotated.pdf", .none),
        ("large-deck.pdf", .none),
    ])
    func decksWithoutBuildSteps(_ file: String, _ position: NotesPosition) async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData(file), notesPosition: position))
        #expect(!analysis.frames.hasBuildSteps, "\(starts(of: analysis.frames))")
    }

    // Labels that only repeat the page numbers are not used.
    @Test func plainLabels() async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData("plain-slides.pdf"), notesPosition: .none))
        #expect(analysis.labels == nil)
    }

    // Three overlay steps of one video frame.
    @Test func videoBuildSteps() async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(fixtureData("video-options.pdf"), notesPosition: .none))
        #expect(starts(of: analysis.frames) == [1, 2, 3, 4, 5, 6, 7, 8, 11])
    }

    // A PDF without labels, links and text: every page is a frame.
    @Test func emptyPages() async throws {
        let analysis = try #require(await FrameAnalyzer.analyze(TestPDF.make(pages: 3), notesPosition: .none))
        #expect(!analysis.frames.hasBuildSteps)
        #expect(analysis.labels == nil)
    }

    @Test func unreadableData() async {
        #expect(await FrameAnalyzer.analyze(Data("no PDF".utf8), notesPosition: .none) == nil)
    }

    @Test func cancelledTask() async throws {
        let data = try fixtureData("overlays.pdf")
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await FrameAnalyzer.analyze(data, notesPosition: .none)
        }
        task.cancel()
        #expect(await task.value == nil)
    }

    // Reading runs off the main actor; this only guards against a much slower approach.
    @Test func largeDeckIsFast() async throws {
        let data = try fixtureData("large-deck.pdf")
        let time = await ContinuousClock().measure {
            _ = await FrameAnalyzer.analyze(data, notesPosition: .none)
        }
        #expect(time < .seconds(10))
    }

    // The audience's half on the unrotated page.
    @Test(arguments: [
        (0, CGRect(x: 0, y: 0, width: 50, height: 60)),
        (90, CGRect(x: 0, y: 0, width: 100, height: 30)),
        (180, CGRect(x: 50, y: 0, width: 50, height: 60)),
        (270, CGRect(x: 0, y: 30, width: 100, height: 30)),
    ])
    func leftHalfOnRotatedPage(_ rotation: Int, _ expected: CGRect) throws {
        let data = try TestPDF.rotating(TestPDF.make(pages: 1, size: CGSize(width: 100, height: 60)), by: [rotation])
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        #expect(FrameAnalyzer.pageRect(of: .leftHalf, on: page) == expected)
    }
}
