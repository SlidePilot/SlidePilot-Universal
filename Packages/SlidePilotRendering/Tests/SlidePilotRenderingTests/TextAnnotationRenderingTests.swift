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

/// Whether every pixel of `rect` (in page points, origin bottom left) is paper white.
private func isWhite(_ image: CGImage, rect: CGRect, pageSize: CGSize) -> Bool {
    let scaleX = CGFloat(image.width) / pageSize.width
    let scaleY = CGFloat(image.height) / pageSize.height
    let pixels = CGRect(
        x: rect.minX * scaleX, y: (pageSize.height - rect.maxY) * scaleY,
        width: rect.width * scaleX, height: rect.height * scaleY
    ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let width = image.width, height = image.height
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
        data: &buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    for y in Int(pixels.minY)..<Int(pixels.maxY) {
        for x in Int(pixels.minX)..<Int(pixels.maxX) {
            let offset = (y * width + x) * 4
            if buffer[offset] < 250 || buffer[offset + 1] < 250 || buffer[offset + 2] < 250 { return false }
        }
    }
    return true
}

/// How many pixels of two images of the same size differ by more than a glyph edge would.
private func strongDifferences(_ first: CGImage, _ second: CGImage) -> Int {
    guard first.width == second.width, first.height == second.height else { return Int.max }
    func bytes(_ image: CGImage) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(
            data: &buffer, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
    let a = bytes(first), b = bytes(second)
    guard a.count == b.count, !a.isEmpty else { return Int.max }
    var count = 0
    for offset in stride(from: 0, to: a.count, by: 4) {
        let red = abs(Int(a[offset]) - Int(b[offset]))
        let green = abs(Int(a[offset + 1]) - Int(b[offset + 1]))
        let blue = abs(Int(a[offset + 2]) - Int(b[offset + 2]))
        if max(red, green, blue) > 128 { count += 1 }
    }
    return count
}

@Suite struct TextAnnotationRenderingTests {
    /// NOTES-15: sticky-note icons are never drawn on a slide, so the audience does not see
    /// the presenter's notes. The fixture's notes on page 2 sit on white paper.
    @Test func noteIconsAreNotDrawn() async throws {
        let data = try fixtureData("text-annotations.pdf")
        let info = try PDFInspector.inspect(data)
        let document = try #require(PDFDocument(data: data))
        let page = try #require(document.page(at: 1))
        let notes = page.annotations.filter { $0.type == "Text" }
        #expect(notes.count == 2)
        let cache = RenderCache(data: data, info: info)
        let rendered = try await cache.image(page: 1, region: .full, fitting: PixelSize(width: 1452, height: 1089))
        for note in notes {
            #expect(isWhite(rendered.image, rect: note.bounds, pageSize: info.pageSizes[1]), "icon at \(note.bounds)")
        }
    }

    /// The same on the rotated page 6 (`/Rotate 90`), whose notes lie over the slide text:
    /// the page looks like a copy of the PDF without them. The copy is written anew, so the
    /// renders differ at glyph edges (about 70 pixels on macOS 26); an icon changes thousands.
    @Test func noteIconsAreNotDrawnOnRotatedPages() async throws {
        let data = try fixtureData("text-annotations.pdf")
        let info = try PDFInspector.inspect(data)
        let box = PixelSize(width: 1089, height: 1452)
        let rendered = try await RenderCache(data: data, info: info).image(page: 5, region: .full, fitting: box)
        let document = try #require(PDFDocument(data: data))
        let page = try #require(document.page(at: 5))
        #expect(page.rotation == 90)
        for note in page.annotations where note.type == "Text" { page.removeAnnotation(note) }
        let stripped = try #require(document.dataRepresentation())
        let reference = try await RenderCache(data: stripped, info: PDFInspector.inspect(stripped))
            .image(page: 5, region: .full, fitting: box)
        // Compare counts only: a failed `==` on the pixel arrays would print all of them.
        let differing = strongDifferences(rendered.image, reference.image)
        #expect(differing < 1_000, "\(differing) pixels differ")
    }

    /// Other annotation types are still drawn: the fixture's square on page 7.
    @Test func otherAnnotationsAreDrawn() async throws {
        let data = try fixtureData("text-annotations.pdf")
        let info = try PDFInspector.inspect(data)
        let document = try #require(PDFDocument(data: data))
        let square = try #require(document.page(at: 6)?.annotations.first { $0.type == "Square" })
        let cache = RenderCache(data: data, info: info)
        let rendered = try await cache.image(page: 6, region: .full, fitting: PixelSize(width: 1452, height: 1089))
        #expect(!isWhite(rendered.image, rect: square.bounds, pageSize: info.pageSizes[6]))
    }
}

@Suite struct EmbeddedNotesReaderTests {
    /// NOTES-15: every text annotation in PDF order, hidden ones included, other types and
    /// empty notes left out; CR line ends and UTF-16 text are read.
    @Test func readsFixtureNotes() throws {
        let notes = try PDFInspector.inspect(fixtureData("text-annotations.pdf")).embeddedNotes
        #expect(notes.pages.count == 7)
        #expect(notes.pages[0].isEmpty)
        #expect(notes.text(forPage: 0) == nil)
        #expect(notes.pages[1] == ["First visible note on page 2.", "Second visible note on page 2.\nIt has a second line."])
        #expect(notes.text(forPage: 1) == "First visible note on page 2.\n\nSecond visible note on page 2.\nIt has a second line.")
        #expect(notes.pages[2] == ["Hidden note on page 3.", "Hidden UTF-16 note: Grüße, été, 東京."])
        // Build steps of one frame show the notes of their own page (NOTES-14).
        #expect(notes.pages[3] == ["Step 1 of the frame on page 4."])
        #expect(notes.pages[4] == ["Step 2 of the frame on page 5.", "A visible note after it on step 2."])
        #expect(notes.pages[5] == ["Note on the rotated page 6.", "Visible note on the rotated page 6."])
        #expect(notes.pages[6] == ["Only this note shows on page 7."])
        #expect(!notes.isEmpty)
    }

    @Test func pdfWithoutNotes() throws {
        let notes = try PDFInspector.inspect(fixtureData("links.pdf")).embeddedNotes
        #expect(notes.isEmpty)
        #expect(notes.pages.count == 5)
    }

    /// DOC-08: a reload reads the notes of the new version.
    @Test func reloadReadsNewNotes() throws {
        let before = try PDFInspector.inspect(fixtureData("plain-slides.pdf"))
        let after = try PDFInspector.inspect(fixtureData("text-annotations.pdf"))
        #expect(before.embeddedNotes.isEmpty)
        #expect(after.embeddedNotes != before.embeddedNotes)
        #expect(after != before)
    }
}
