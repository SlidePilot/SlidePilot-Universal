import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import SlidePilotCore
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

@Suite("Deck fingerprinter (SYNC-01)") struct DeckFingerprinterTests {
    /// Without a given name, a PDF gets one of its own; its folder is named like it.
    private func fingerprint(_ data: Data, name: String = "\(UUID().uuidString).pdf") async throws -> DeckFingerprint {
        try #require(await DeckFingerprinter.fingerprint(of: data, location: DeckLocation(fileName: name, folderNames: [name])))
    }

    /// Pages with one text line per entry, drawn with Core Text.
    private func textPDF(_ pages: [[String]], title: String? = nil, password: String? = nil) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: TestPDF.pageSize)
        var info: [CFString: Any] = [:]
        info[kCGPDFContextTitle] = title
        info[kCGPDFContextUserPassword] = password
        info[kCGPDFContextOwnerPassword] = password
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for lines in pages {
            context.beginPDFPage(nil)
            for (index, line) in lines.enumerated() {
                let text = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                context.textPosition = CGPoint(x: 20, y: 240 - 30 * CGFloat(index))
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    // The point of the fingerprint: the same hashes on every device and system version. If this
    // fails on one platform, strengthen the normalization, never the expected values.
    @Test(arguments: [
        ("plain-slides.pdf", "26ce6ba89e1d7779", [
            "596bf1be02d5e39b", "ed0b2fd514ae80f2", "5dda4a5f7de55975", "03d6d951e4d994b6", "0a3ff54bbe9607e5",
            "da9b5387e3a8ffc9",
        ]),
        // Umlauts, bullets and formulas.
        ("store-de.pdf", "9a295f24c7fbc87c", [
            "2f3386b52d9125fa", "044b7e3b9dff4ab1", "17f491011408279e", "32a43a42d18c96a6", "0d5cfbfd7800a148",
            "b62988c36311076f",
        ]),
        // Split notes, a footline and accents drawn on their own.
        ("recompiled-right-before.pdf", "894990a269e14ca5", [
            nil, "924cb3b6206e8ddd", "02d649b2f9fcc9c8", "4e1e864e7ae687c4", "8d982ae20e0c384a", "c87130cfc81cdff8",
            "48c1fcc796529684", "3f2a04f44ecb9e21", "010c2cdfb16cf6e2", "24dc320da4340890", "8e9af795d055d168",
            "d1bf3a249d196432", "d145c211a5be6c04", "7da84ee88b50f17f", "cfb572666cd15db2", "9698fb6ef8a1ec53",
            "2a8ad8d0a4a30490", "666234d0613b7b70", "61e2c2d404c9b1f2",
        ]),
    ] as [(String, String, [String?])])
    func hashesAreTheSameOnEveryPlatform(_ name: String, _ textHash: String, _ expected: [String?]) async throws {
        let fingerprint = try await fingerprint(fixtureData(name))
        #expect(fingerprint.pageHashes == expected)
        #expect(fingerprint.textHash == textHash)
        #expect(fingerprint.algorithm == 1)
    }

    @Test func readsNamesTitleAndPageCount() async throws {
        let location = DeckLocation(url: URL(filePath: "/Talks/Berlin/Flows.pdf"))
        let fingerprint = try #require(await DeckFingerprinter.fingerprint(of: fixtureData("plain-slides.pdf"), location: location))
        #expect(fingerprint.fileName == "Flows.pdf")
        #expect(fingerprint.folderNames == ["Talks", "Berlin"])
        #expect(fingerprint.title == "Plain Slides - SlidePilot test fixture")
        #expect(fingerprint.pageCount == 6)
    }

    // Real Beamer decks before and after a recompile with a later month and one more slide.
    // PDFKit joins parts of their footline with slide text, so comparing whole lines found no
    // equal page (ADR 0025, amendment).
    @Test(arguments: ["plain", "right", "bottom"]) func recompiledBeamerDeckIsStrong(kind: String) async throws {
        let before = try await fingerprint(fixtureData("recompiled-\(kind)-before.pdf"), name: "Flows.pdf")
        let after = try await fingerprint(fixtureData("recompiled-\(kind)-after.pdf"), name: "Flows.pdf")
        #expect(after.pageCount == before.pageCount + 1)
        #expect(before.overlap(with: after) >= 0.9)
        #expect(before.match(with: after) == .strong)
        // Renamed as well: the app asks.
        let renamed = try await fingerprint(fixtureData("recompiled-\(kind)-after.pdf"), name: "Networks.pdf")
        #expect(before.match(with: renamed) == .weak)
    }

    @Test func renamedAndMovedCopyIsExact() async throws {
        let data = try fixtureData("plain-slides.pdf")
        let first = try await fingerprint(data)
        let second = try await fingerprint(data)
        #expect(first.isExactMatch(with: second))
        #expect(first.match(with: second) == .strong)
    }

    // All of these have the generic name main.pdf in different folders.
    @Test func differentDecksAreNeverStrong() async throws {
        let names = [
            "plain-slides", "links", "media", "outline", "overlays", "rotated", "store-de", "store-en", "store-fr",
            "text-annotations", "video-options", "notes-right", "recompiled-plain-before", "recompiled-bottom-before", "large-deck",
        ]
        var prints: [(String, DeckFingerprint)] = []
        for name in names {
            let location = DeckLocation(fileName: "main.pdf", folderNames: ["Talks", name])
            let print = try #require(await DeckFingerprinter.fingerprint(of: fixtureData("\(name).pdf"), location: location))
            prints.append((name, print))
        }
        for (index, first) in prints.enumerated() {
            for second in prints.dropFirst(index + 1) {
                // The two recompiled decks have the same title, which is worth a question.
                let sharesTitle = first.1.title == second.1.title
                #expect(first.1.match(with: second.1) == (sharesTitle ? .weak : .none), "\(first.0) and \(second.0)")
            }
        }
    }

    // Its pages differ only in their numbers, so there is nothing to tell them apart by.
    @Test func largeDeckHasNoHashes() async throws {
        let fingerprint = try await fingerprint(fixtureData("large-deck.pdf"))
        #expect(fingerprint.pageCount == 320)
        #expect(fingerprint.pageHashes.allSatisfy { $0 == nil })
    }

    // Usually far below a second; the limit only guards against a much slower approach on a
    // busy runner. The time is in the test log.
    @Test func largeDeckIsFast() async throws {
        let data = try fixtureData("large-deck.pdf")
        let time = await ContinuousClock().measure {
            _ = await DeckFingerprinter.fingerprint(of: data, location: DeckLocation(fileName: "large-deck.pdf", folderNames: []))
        }
        print("Fingerprint of large-deck.pdf: \(time)")
        #expect(time < .seconds(5))
    }

    @Test func generatedDeckWithText() async throws {
        let words = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta"]
        func deck(_ words: [String], month: String) throws -> Data {
            try textPDF(words.enumerated().map { ["About \($1)", "A. Author 1 \(month) 2026 \($0 + 1)"] }, title: "Letters")
        }
        let first = try await fingerprint(deck(words, month: "May"))
        #expect(first.title == "Letters")
        #expect(first.pageHashes.allSatisfy { $0 != nil })
        let dated = try await fingerprint(deck(words, month: "June"), name: first.fileName)
        #expect(first.pageHashes == dated.pageHashes)
        #expect(!first.isExactMatch(with: dated))
        #expect(first.match(with: dated) == .strong)
        #expect(try await first.match(with: fingerprint(deck(words + ["eta"], month: "June"), name: first.fileName)) == .strong)
    }

    @Test func pdfWithoutText() async throws {
        let fingerprint = try await fingerprint(TestPDF.make(pages: 4), name: "Photos.pdf")
        #expect(fingerprint.pageHashes == [nil, nil, nil, nil])
        #expect(fingerprint.title == nil)
        // Different pictures would look the same, so the name alone is never enough.
        #expect(try await fingerprint.match(with: self.fingerprint(TestPDF.make(pages: 4), name: "Other.pdf")) == .none)
    }

    @Test func unreadableAndLockedPDFs() async throws {
        let location = DeckLocation(fileName: "a.pdf", folderNames: [])
        #expect(await DeckFingerprinter.fingerprint(of: Data("not a PDF".utf8), location: location) == nil)
        #expect(try await DeckFingerprinter.fingerprint(of: textPDF([["Secret"]], password: "test"), location: location) == nil)
    }

    @Test func cancelledTask() async throws {
        let data = try fixtureData("overlays.pdf")
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await DeckFingerprinter.fingerprint(of: data, location: DeckLocation(fileName: "a.pdf", folderNames: []))
        }
        task.cancel()
        #expect(await task.value == nil)
    }
}
