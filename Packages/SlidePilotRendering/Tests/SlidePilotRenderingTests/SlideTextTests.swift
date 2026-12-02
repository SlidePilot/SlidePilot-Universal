import Foundation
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

@Suite struct SlideTextTests {
    private func search(_ query: String, in texts: [String], frames: DeckFrames? = nil) async -> [Int]? {
        await SlideTextSearch.matches(of: query, in: texts, frames: frames ?? DeckFrames(pageCount: texts.count))
    }

    @Test func readsEveryPage() async throws {
        let texts = try #require(await SlideText.pages(of: fixtureData("overlays.pdf"), notesPosition: .none))
        #expect(texts.count == 16)
        // The \only text of the second step is on that page alone.
        #expect(await search("something else in its place", in: texts) == [6])
        // The frame title is on all three build steps.
        #expect(await search("Uncovered Items", in: texts) == [1, 2, 3])
    }

    // With the detected frames, the build steps count once (#169).
    @Test func buildStepsOfDetectedFrames() async throws {
        let data = try fixtureData("overlays.pdf")
        let texts = try #require(await SlideText.pages(of: data, notesPosition: .none))
        let analysis = try #require(await FrameAnalyzer.analyze(data, notesPosition: .none))
        #expect(await search("Uncovered Items", in: texts, frames: analysis.frames) == [1])
        #expect(await search("something else", in: texts, frames: analysis.frames) == [6])
    }

    // Only the half the audience sees is searched, as only that half is in the navigator.
    @Test func splitNotesSearchTheAudienceHalf() async throws {
        let data = try fixtureData("notes-right.pdf")
        let audience = try #require(await SlideText.pages(of: data, notesPosition: .right))
        #expect(await search("audience half shows", in: audience) == [1])
        #expect(await search("pgfpages does not move", in: audience) == [])
        let whole = try #require(await SlideText.pages(of: data, notesPosition: .none))
        #expect(await search("pgfpages does not move", in: whole) == [1])
    }

    @Test func unreadableData() async {
        #expect(await SlideText.pages(of: Data("not a PDF".utf8), notesPosition: .none) == nil)
    }
}
