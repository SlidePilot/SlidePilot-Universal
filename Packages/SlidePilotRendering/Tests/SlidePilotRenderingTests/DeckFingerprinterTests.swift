import CoreGraphics
import CoreText
import CryptoKit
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
    /// Without a given name, a PDF gets one of its own.
    private func fingerprint(_ data: Data, name: String = "\(UUID().uuidString).pdf") async throws -> DeckFingerprint {
        try #require(await DeckFingerprinter.fingerprint(of: data, location: DeckLocation(fileName: name)))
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
        ("plain-slides.pdf", "26ce6ba89e1d7779", DeckPageHashes(
            allLines: [
                "72c7a9bd6c19ee52", "fdec97a075bcb6cc", "d1c12e9aeabf8537", "02054b09c0f43ba3", "fb63f2737aca8891",
                "8b1747cd241ecbf2",
            ],
            without90: [
                "45ac5f17eaac8511", "effff58f02c6dd7e", "da99ddcec66550ff", "de604b1190c95aac", "20383cc44482441b",
                "cbbec03b93f18622",
            ],
            without70: [
                "45ac5f17eaac8511", "effff58f02c6dd7e", "da99ddcec66550ff", "de604b1190c95aac", "20383cc44482441b",
                "cbbec03b93f18622",
            ]
        )),
        // Umlauts, bullets and formulas.
        ("store-de.pdf", "9a295f24c7fbc87c", DeckPageHashes(
            allLines: [
                "52c5f8714e280bc0", "6b56b54e36c74e9d", "d88d91b488e4178e", "db505abb2a4421d2", "90c991b417d397e6",
                "88d0f690ccf8c4b6",
            ],
            without90: [
                "51ec46fb81501838", "c6ee0bdf680a84a5", "8ece53d03f9ed9bb", "73ebb0820fe3bf30", "de81b313a7cd4b54",
                "354364e3e97e78b7",
            ],
            without70: [
                "51ec46fb81501838", "c6ee0bdf680a84a5", "8ece53d03f9ed9bb", "73ebb0820fe3bf30", "de81b313a7cd4b54",
                "354364e3e97e78b7",
            ]
        )),
        // Split notes, a footline and accents drawn on their own.
        ("recompiled-right-before.pdf", "894990a269e14ca5", DeckPageHashes(
            allLines: [
                "232dc063e733eed3", "5cd48a81f454b0a8", "307b4908bbbaae2d", "d5a73968f98bd02a", "ce9b529d15bdf50c",
                "3961d6d252d04e48", "11390b26f31ed7bb", "91677313ede593af", "7243e1355b59f063", "a97f117b0a2aaf32",
                "b704aceea2ea6297", "20246437ca1979d3", "bd72f545e40a9b65", "7ef2c0645b408caf", "56f13976e29e7936",
                "ba9459bd86c22943", "1a6f32d77f7bd400", "932a40bce54a2a1e", "f110a2a0efbc7d8b",
            ],
            without90: [
                nil, "16456543290838f4", "7d1e990d5303e71e", "ffb39cfef9e46abe", "136086baffa45cf0", "fe77199b68e475cb",
                "3d51cc887550c5a2", "ff95c35736e9d5e7", "24ed009955fbe032", "66782428f649f2b4", "88f0186475cc1711",
                "443fc19206b5b2a6", "c75b8a3050516756", "fc53eaa05d62b587", "6dbf7ef101530ab7", "776ecd6d4fa444a4",
                "c45bcf18426fc6e7", "5d34f5f0c141936f", "d0c815d499b18710",
            ],
            without70: [
                nil, "16456543290838f4", "7d1e990d5303e71e", "ffb39cfef9e46abe", "136086baffa45cf0", "fe77199b68e475cb",
                "3d51cc887550c5a2", "ff95c35736e9d5e7", "24ed009955fbe032", "66782428f649f2b4", "88f0186475cc1711",
                "443fc19206b5b2a6", "c75b8a3050516756", "fc53eaa05d62b587", "6dbf7ef101530ab7", "776ecd6d4fa444a4",
                "c45bcf18426fc6e7", "5d34f5f0c141936f", "d0c815d499b18710",
            ]
        )),
    ])
    func hashesAreTheSameOnEveryPlatform(_ name: String, _ textHash: String, _ expected: DeckPageHashes) async throws {
        let data = try fixtureData(name)
        let fingerprint = try await fingerprint(data)
        #expect(fingerprint.pageHashes == expected)
        #expect(fingerprint.textHash == textHash)
        #expect(fingerprint.algorithm == 1)
        #expect(fingerprint.fileHash == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    // From another implementation.
    @Test func fileHashIsFixed() async throws {
        #expect(try await fingerprint(fixtureData("plain-slides.pdf")).fileHash == "caea990c277df8bba3025bac934a376e9af75698c83f242c4d6a60ff51ebca42")
    }

    @Test func readsNamesTitleAndPageCount() async throws {
        let location = DeckLocation(url: URL(filePath: "/Library/Mobile Documents/com~apple~CloudDocs/Talks/Flows.pdf"))
        let fingerprint = try #require(await DeckFingerprinter.fingerprint(of: fixtureData("plain-slides.pdf"), location: location))
        #expect(fingerprint.location == DeckLocation(fileName: "Flows.pdf", storage: "com~apple~CloudDocs", folderNames: ["Talks"]))
        #expect(fingerprint.title == "Plain Slides - SlidePilot test fixture")
        #expect(fingerprint.pageCount == 6)
    }

    // Real Beamer decks before and after a recompile with a later month and one more slide.
    // PDFKit joins parts of their footline with slide text, so comparing whole lines found no
    // equal page (ADR 0025).
    @Test(arguments: ["plain", "right", "bottom"]) func recompiledBeamerDeckIsSimilar(kind: String) async throws {
        let place = DeckLocation(fileName: "Flows.pdf", storage: "com~apple~CloudDocs", folderNames: ["Talks"])
        let before = try #require(await DeckFingerprinter.fingerprint(of: fixtureData("recompiled-\(kind)-before.pdf"), location: place))
        let after = try #require(await DeckFingerprinter.fingerprint(of: fixtureData("recompiled-\(kind)-after.pdf"), location: place))
        #expect(try #require(after.pageCount) == #require(before.pageCount) + 1)
        #expect(before.overlap(with: after) >= 0.9)
        #expect(before.match(with: after) == .strong)
        // Elsewhere, also with the same name: the app asks.
        for name in ["Flows.pdf", "Networks.pdf"] {
            let other = try await fingerprint(fixtureData("recompiled-\(kind)-after.pdf"), name: name)
            #expect(before.match(with: other) == .weak)
        }
    }

    @Test func renamedAndMovedCopyIsIdentical() async throws {
        let data = try fixtureData("plain-slides.pdf")
        let first = try await fingerprint(data)
        let second = try await fingerprint(data)
        #expect(first.contentMatch(with: second) == .identical)
        #expect(first.match(with: second) == .strong)
    }

    // All of these have the generic name main.pdf.
    @Test func differentDecksDoNotMatch() async throws {
        let names = [
            "plain-slides", "links", "media", "outline", "overlays", "rotated", "store-de", "store-en", "store-fr",
            "store-es", "store-pt-BR", "store-ja", "store-it",
            "text-annotations", "video-options", "notes-right", "recompiled-plain-before", "recompiled-bottom-before", "large-deck",
        ]
        var prints: [(String, DeckFingerprint)] = []
        for name in names {
            prints.append((name, try await fingerprint(fixtureData("\(name).pdf"), name: "main.pdf")))
        }
        for (index, first) in prints.enumerated() {
            for second in prints.dropFirst(index + 1) {
                #expect(first.1.match(with: second.1) == .none, "\(first.0) and \(second.0)")
            }
        }
    }

    // Its pages differ only in their numbers: every line is on all of them.
    @Test func largeDeckHasOneHashForAllPages() async throws {
        let fingerprint = try await fingerprint(fixtureData("large-deck.pdf"))
        #expect(fingerprint.pageCount == 320)
        #expect(Set(fingerprint.pageHashes.allLines).count == 1)
        #expect(fingerprint.pageHashes.without90.allSatisfy { $0 == nil })
    }

    // Usually far below a second; the limit only guards against a much slower approach on a
    // busy runner. The time is in the test log.
    @Test func largeDeckIsFast() async throws {
        let data = try fixtureData("large-deck.pdf")
        let time = await ContinuousClock().measure {
            _ = await DeckFingerprinter.fingerprint(of: data, location: DeckLocation(fileName: "large-deck.pdf"))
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
        #expect(first.pageHashes.without70.allSatisfy { $0 != nil })
        let dated = try await fingerprint(deck(words, month: "June"), name: first.location.fileName)
        #expect(first.pageHashes.without90 == dated.pageHashes.without90)
        #expect(first.contentMatch(with: dated) == .similar)
        #expect(try await first.contentMatch(with: fingerprint(deck(words + ["eta"], month: "June"))) == .similar)
    }

    @Test func pdfWithoutText() async throws {
        let fingerprint = try await fingerprint(TestPDF.make(pages: 4), name: "Photos.pdf")
        #expect(fingerprint.pageHashes.allLines == [nil, nil, nil, nil])
        #expect(fingerprint.textHash == nil)
        #expect(fingerprint.title == nil)
        #expect(try await fingerprint.match(with: self.fingerprint(TestPDF.make(pages: 4), name: "Other.pdf")) == .none)
    }

    @Test func unreadableAndLockedPDFs() async throws {
        let location = DeckLocation(fileName: "a.pdf")
        #expect(await DeckFingerprinter.fingerprint(of: Data("not a PDF".utf8), location: location) == nil)
        #expect(try await DeckFingerprinter.fingerprint(of: textPDF([["Secret"]], password: "test"), location: location) == nil)
    }

    @Test func cancelledTask() async throws {
        let data = try fixtureData("overlays.pdf")
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await DeckFingerprinter.fingerprint(of: data, location: DeckLocation(fileName: "a.pdf"))
        }
        task.cancel()
        #expect(await task.value == nil)
    }
}
