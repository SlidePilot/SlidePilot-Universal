import Foundation
import Testing
@testable import SlidePilotCore

/// Page texts as PDFKit reads them from a Beamer deck: title, content, footline with the date
/// and slide number. Pages differ in letters, as digits do not count.
private struct SampleDeck {
    var slides: [String]
    var date = "21 December 2026"
    var footline = "A. Author Flow Networks"

    init(_ prefix: String = "flow", slides: Int) {
        self.slides = (0..<slides).map { "\(prefix) \(Self.word($0))" }
    }

    var pageTexts: [String] {
        slides.enumerated().map { index, slide in
            "About \(slide)\nWe look at the \(slide) case\n\(footline) \(date) \(index + 1) / \(slides.count)"
        }
    }

    func fingerprint(
        _ fileName: String = "Flows.pdf", in folderNames: [String] = ["Talks", "Berlin"], title: String? = nil
    ) -> DeckFingerprint {
        DeckFingerprint(
            location: DeckLocation(fileName: fileName, folderNames: folderNames), title: title, pageTexts: pageTexts
        )
    }

    /// A different word for each number: "xa", "xb", …, "xba".
    private static func word(_ number: Int) -> String {
        "x" + String(number, radix: 26).map { character in
            String(UnicodeScalar(UInt8(97 + Int(String(character), radix: 26)!)))
        }.joined()
    }
}

/// A PDF without text, like scanned slides.
private func scan(
    _ fileName: String, pages: Int = 10, in folderNames: [String] = ["Talks", "Berlin"], title: String? = nil
) -> DeckFingerprint {
    DeckFingerprint(
        location: DeckLocation(fileName: fileName, folderNames: folderNames), title: title,
        pageTexts: Array(repeating: "", count: pages)
    )
}

@Suite("Deck page text (SYNC-01)") struct DeckPageTextTests {
    @Test func dropsDigitsLineBreaksAndOrder() {
        #expect(DeckPageText.normalized(["Table 12\n  Alpha   40 %\n"]) == ["% Alpha Table"])
        #expect(DeckPageText.normalized(["b a\nc"]) == DeckPageText.normalized(["c\na\nb"]))
    }

    @Test func treatsUnicodeFormsAndLigaturesAlike() {
        #expect(DeckPageText.normalized(["Gr\u{F6}\u{DF}e of\u{FB01}ce"]) == DeckPageText.normalized(["Gro\u{308}\u{DF}e office"]))
    }

    // PDFKit joins parts of a Madrid footline with slide text, so no footline line is on most pages.
    @Test func dropsAFootlineThatIsSplitDifferently() {
        let pages = (0..<10).map { page in
            page.isMultiple(of: 2)
                ? "Slide \(["a", "b", "c", "d", "e"][page / 2])\nA. Author\nFlow Networks 21 December 2026 \(page)"
                : "Slide \(["f", "g", "h", "i", "j"][page / 2])\nA. Author Flow Networks 21 December 2026 \(page)"
        }
        #expect(DeckPageText.normalized(pages).allSatisfy { !$0.contains("December") && !$0.contains("Author") })
        #expect(DeckPageText.normalized(pages)[0] == "Slide a")
    }

    // On a few pages, content repeats as often as a footline.
    @Test(arguments: 1...4) func keepsEveryLineOfAShortDeck(pageCount: Int) {
        let pages = Array(repeating: "Overlay step\nA. Author", count: pageCount)
        #expect(DeckPageText.normalized(pages) == Array(repeating: "A. Author Overlay step", count: pageCount))
    }

    @Test func dropsRepeatedLinesFromFivePages() {
        let words = ["one", "two", "three", "four", "five"]
        #expect(DeckPageText.normalized(words.map { "\($0)\nA. Author" }) == words)
        // On 3 of 5 pages it is content.
        let some = words.enumerated().map { $0.offset < 3 ? "\($0.element)\nA. Author" : $0.element }
        #expect(DeckPageText.normalized(some)[0] == "A. Author one")
    }

    @Test func strictHashKeepsDigitsLinesAndPages() {
        let hash = DeckPageText.strictHash(of: ["Table 12\nAlpha", "Beta"])
        #expect(hash == DeckPageText.strictHash(of: [" table  12 ALPHA\n", "beta"]))
        for other in [["Table 13\nAlpha", "Beta"], ["Alpha\nTable 12", "Beta"], ["Table 12", "Alpha Beta"], ["Table 12\nAlpha Beta", ""]] {
            #expect(DeckPageText.strictHash(of: other) != hash)
        }
        #expect(DeckPageText.strictHash(of: ["", " \n"]) == nil)
        #expect(DeckPageText.strictHash(of: ["12"]) != nil)
    }

    @Test func pagesWithoutTextHaveNoHash() {
        #expect(DeckPageText.hashes(of: ["", " \n ", "12 40"]) == [nil, nil, nil])
        #expect(DeckPageText.hashes(of: []) == [])
    }

    // Computed with another SHA-256 implementation: hashes are stored in iCloud and must never change.
    @Test func hashIsFixed() {
        #expect(DeckPageText.hashes(of: ["Hello"]) == ["185f8db32271fe25"])
        #expect(DeckPageText.hashes(of: ["the Gr\u{F6}\u{DF}e 3\naugment Flow"]) == ["5bb3518ff5e00ac6"])
    }
}

@Suite("Deck fingerprint (SYNC-01)") struct DeckFingerprintTests {
    private let location = DeckLocation(fileName: "Flows.pdf", folderNames: ["Talks", "Berlin"])

    // The JSON is part of the iCloud record, so this text must keep decoding.
    private let json = """
        {"algorithm":1,"fileName":"Flows.pdf","folderNames":["Talks","Berlin"],"pageCount":3,\
        "pageHashes":["00ff00ff00ff00ff",null,"0123456789abcdef"],"textHash":"fedcba9876543210","title":"Flow Networks"}
        """

    @Test func jsonShape() throws {
        let fingerprint = DeckFingerprint(
            location: location, title: "Flow Networks", pageCount: 3,
            pageHashes: ["00ff00ff00ff00ff", nil, "0123456789abcdef"], textHash: "fedcba9876543210"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try String(decoding: encoder.encode(fingerprint), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(DeckFingerprint.self, from: Data(json.utf8)) == fingerprint)
    }

    @Test func roundTripWithoutTitleAndHashes() throws {
        let fingerprint = DeckFingerprint(
            location: DeckLocation(fileName: "a.pdf", folderNames: []), title: nil, pageCount: 4, pageHashes: []
        )
        #expect(try JSONDecoder().decode(DeckFingerprint.self, from: JSONEncoder().encode(fingerprint)) == fingerprint)
    }

    @Test func decodesANewerAlgorithmAndUnknownFields() throws {
        let newer = """
            {"algorithm":7,"fileName":"Flows.pdf","folderNames":[],"pageCount":1,"pageHashes":["v7:any/format"],"layout":{"a":1}}
            """
        let fingerprint = try JSONDecoder().decode(DeckFingerprint.self, from: Data(newer.utf8))
        #expect(fingerprint.algorithm == 7)
        #expect(fingerprint.pageHashes == ["v7:any/format"])
        #expect(fingerprint.textHash == nil)
    }

    @Test func blankTitleIsNoTitle() {
        #expect(DeckFingerprint(location: location, title: " \n", pageTexts: []).title == nil)
    }

    @Test(arguments: [
        ("/a/b/c/Flows.pdf", ["b", "c"]), ("/c/Flows.pdf", ["c"]), ("/Flows.pdf", []), ("/a/b%20b/c/Flows.pdf", ["b b", "c"]),
    ])
    func locationOfAURL(_ path: String, _ folderNames: [String]) throws {
        let url = try #require(URL(string: "file://\(path)"))
        #expect(DeckLocation(url: url) == DeckLocation(fileName: "Flows.pdf", folderNames: folderNames))
    }
}

@Suite("Deck matching (SYNC-01)") struct DeckMatchingTests {
    private let deck = SampleDeck(slides: 20)

    // MARK: The same deck

    // The folders differ and there is no title. A generic name counts as the same name, as the
    // overlap is the evidence.
    @Test(arguments: [10, 20, 60], ["Flows.pdf", "main.pdf"]) func recompiledDeckIsStrong(slides: Int, name: String) {
        let deck = SampleDeck(slides: slides)
        var dated = deck
        dated.date = "3 January 2027"
        var inserted = dated
        inserted.slides.insert("completely new", at: 4)
        var removed = dated
        removed.slides.remove(at: 4)
        let original = deck.fingerprint(name)
        for variant in [dated, inserted, removed] {
            let other = variant.fingerprint(name, in: ["Elsewhere"])
            #expect(original.match(with: other) == .strong)
            #expect(other.match(with: original) == .strong)
            #expect(!original.isExactMatch(with: other))
            // Recompiled and renamed: the app asks.
            let renamed = variant.fingerprint("Flows 2.pdf", in: ["Elsewhere"])
            #expect(original.match(with: renamed) == .weak)
            #expect(renamed.match(with: original) == .weak)
        }
    }

    @Test func renamedOrMovedCopyIsExact() {
        for copy in [
            deck.fingerprint("Renamed.pdf"), deck.fingerprint(in: ["Archive", "2025"]), deck.fingerprint("main.pdf", in: []),
        ] {
            #expect(deck.fingerprint().isExactMatch(with: copy))
            #expect(deck.fingerprint().match(with: copy) == .strong)
        }
    }

    // Two reports from one template, with other numbers in the text and nothing else.
    @Test func decksThatDifferOnlyInDigits() {
        func report(_ week: Int, _ fileName: String, in folder: String) -> DeckFingerprint {
            var deck = SampleDeck(slides: 12)
            deck.slides = deck.slides.map { "\($0) \(week * 7) %" }
            return deck.fingerprint(fileName, in: ["Reports", folder])
        }
        let first = report(1, "Week 1.pdf", in: "One")
        let second = report(2, "Week 2.pdf", in: "Two")
        #expect(first.overlap(with: second) == 1)
        #expect(!first.isExactMatch(with: second))
        // Alone, with another name: asks. Digits in names count.
        #expect(first.match(with: second) == .weak)
        // With both, each PDF finds its own record, also when it was renamed.
        #expect(best(report(2, "Copy.pdf", in: "Three"), among: [("first", first), ("second", second)]) == "second")
        // The limit that stays: equal names in different folders.
        #expect(report(1, "Report.pdf", in: "One").match(with: report(2, "Report.pdf", in: "Two")) == .strong)
    }

    // About 90 % equal, as the only candidate.
    @Test func similarVersionAsTheOnlyCandidate() {
        var other = deck
        other.slides[7] = "munich only"
        other.slides[12] = "munich too"
        let munich = other.fingerprint("Munich.pdf", in: ["Talks", "Munich"])
        #expect(munich.bestMatch(among: [(id: 1, fingerprint: deck.fingerprint("Berlin.pdf"))])?.match == .weak)
        // The limit that stays: equal names in different folders.
        #expect(other.fingerprint(in: ["Talks", "Munich"]).bestMatch(among: [(id: 1, fingerprint: deck.fingerprint())])?.match == .strong)
    }

    @Test func withoutATextHashNoMatchIsExact() {
        var older = deck.fingerprint()
        older.textHash = nil
        #expect(!older.isExactMatch(with: older))
        #expect(older.match(with: deck.fingerprint()) == .strong)
        #expect(older.match(with: deck.fingerprint("Renamed.pdf")) == .weak)
    }

    // A word of the content is on 80 % of the pages in one version and on fewer in the other.
    @Test func commonWordThatCrossesTheLimitKeepsTheMatch() {
        // "the" is on every page of the sample, except where it is taken out.
        func fingerprint(_ deck: SampleDeck, without pages: Set<Int>) -> DeckFingerprint {
            let texts = deck.pageTexts.enumerated().map { index, text in
                pages.contains(index) ? text.replacing(" the ", with: " ") : text
            }
            return DeckFingerprint(location: DeckLocation(fileName: "a.pdf", folderNames: []), title: nil, pageTexts: texts)
        }
        let before = SampleDeck(slides: 10)
        var after = before
        after.slides.insert("completely new", at: 5)
        // 8 of 10 pages and 8 of 11.
        let atLimit = fingerprint(before, without: [0, 1])
        let belowLimit = fingerprint(after, without: [0, 1, 5])
        #expect(atLimit.overlap(with: belowLimit) >= 0.9)
        #expect(atLimit.match(with: belowLimit) == .strong)
        #expect(belowLimit.match(with: atLimit) == .strong)
    }

    // A limit that remains (ADR 0025): a line that is as a whole on about 80 % of the pages, like
    // a title most slides share, changes those pages when it crosses. The deck is only offered.
    @Test func wholeLineThatCrossesTheLimitIsOnlyWeak() {
        func fingerprint(slides: Int, plain: Set<Int>) -> DeckFingerprint {
            let texts = SampleDeck(slides: slides).slides.enumerated().map { index, slide in
                plain.contains(index) ? slide : "Example\n\(slide)"
            }
            return DeckFingerprint(location: DeckLocation(fileName: "Flows.pdf", folderNames: []), title: nil, pageTexts: texts)
        }
        #expect(fingerprint(slides: 10, plain: [0, 1]).match(with: fingerprint(slides: 11, plain: [0, 1, 10])) == .weak)
    }

    // The other limit that remains: a footline on fewer than 80 % of the pages stays in the text,
    // so a new month changes those pages.
    @Test func rareFootlineWithANewDateIsOnlyWeak() {
        func fingerprint(_ month: String) -> DeckFingerprint {
            let texts = SampleDeck(slides: 10).slides.enumerated().map { index, slide in
                index < 7 ? "\(slide)\nA. Author \(month)" : slide
            }
            return DeckFingerprint(location: DeckLocation(fileName: "Flows.pdf", folderNames: []), title: nil, pageTexts: texts)
        }
        #expect(fingerprint("December").match(with: fingerprint("December")) == .strong)
        #expect(fingerprint("December").match(with: fingerprint("January")) == .weak)
    }

    // MARK: Thresholds

    /// `count` pages with their own hash, of which `shared` are also in every other fingerprint.
    private func hashed(
        _ count: Int, shared: Int, id: String, name: String? = nil, title: String? = nil, folders: [String] = [], algorithm: Int = 1
    ) -> DeckFingerprint {
        DeckFingerprint(
            algorithm: algorithm, location: DeckLocation(fileName: name ?? "\(id).pdf", folderNames: folders), title: title,
            pageCount: count, pageHashes: (0..<count).map { $0 < shared ? "shared\($0)" : "\(id)\($0)" }
        )
    }

    @Test(arguments: [(10, DeckMatch.weak), (8, .weak), (3, .weak), (2, .none), (0, .none)])
    func overlapWithOtherNames(_ shared: Int, _ expected: DeckMatch) {
        #expect(hashed(10, shared: shared, id: "aa").match(with: hashed(10, shared: shared, id: "bb")) == expected)
    }

    // The generic name counts as equal, but is no sign of its own below 0.8.
    @Test(arguments: [(8, DeckMatch.strong), (7, .weak), (3, .weak), (2, .none)])
    func overlapWithTheSameGenericName(_ shared: Int, _ expected: DeckMatch) {
        let second = hashed(10, shared: shared, id: "bb", name: "Main.pdf")
        #expect(hashed(10, shared: shared, id: "aa", name: "main.pdf").match(with: second) == expected)
    }

    @Test(arguments: [(5, DeckMatch.strong), (4, .weak)])
    func overlapWithOneMoreSign(_ shared: Int, _ expected: DeckMatch) {
        func match(_ make: (String) -> DeckFingerprint) -> DeckMatch { make("aa").match(with: make("bb")) }
        #expect(match { hashed(10, shared: shared, id: $0, name: "Flows.pdf") } == expected)
        #expect(match { hashed(10, shared: shared, id: $0, name: "main.pdf", title: "Flow Networks") } == expected)
        #expect(match { hashed(10, shared: shared, id: $0, name: "main.pdf", folders: ["Talks", "Berlin"]) } == expected)
        // With other names, the title or folders only make it worth a question.
        #expect(match { hashed(10, shared: shared, id: $0, title: "Flow Networks", folders: ["Talks", "Berlin"]) } == .weak)
    }

    @Test func overlapCountsEqualPagesOnce() {
        func fingerprint(_ hashes: [String?]) -> DeckFingerprint {
            DeckFingerprint(
                location: DeckLocation(fileName: "a.pdf", folderNames: []), title: nil, pageCount: hashes.count, pageHashes: hashes
            )
        }
        #expect(fingerprint(["a", "a", "a", "b"]).overlap(with: fingerprint(["a", "c", "d", nil])) == 0.25)
        #expect(fingerprint([nil, nil]).overlap(with: fingerprint([nil, nil])) == 0)
    }

    // Two equal pages say too little for a silent match.
    @Test func fewerThanThreeHashedPagesAreNotEnough() {
        #expect(hashed(2, shared: 2, id: "aa").match(with: hashed(2, shared: 2, id: "bb")) == .weak)
        let twoPages = SampleDeck(slides: 2).fingerprint()
        #expect(!twoPages.isExactMatch(with: twoPages))
        let threePages = SampleDeck(slides: 3).fingerprint()
        #expect(threePages.isExactMatch(with: threePages))
    }

    @Test(arguments: [(10, 8, DeckMatch.weak), (10, 7, .none), (10, 12, .weak), (10, 13, .none)])
    func sameNameNeedsASimilarPageCount(_ first: Int, _ second: Int, _ expected: DeckMatch) {
        let other = SampleDeck("graph", slides: second).fingerprint(in: [])
        #expect(SampleDeck(slides: first).fingerprint().match(with: other) == expected)
    }

    // MARK: Names

    @Test(arguments: ["main.pdf", "slides.pdf", "presentation.pdf", "Main (1).pdf", "slides-v2.pdf", "Vortrag Kopie.pdf"])
    func differentDecksNeverMatchOnAGenericName(_ name: String) {
        let first = SampleDeck("flow", slides: 12).fingerprint(name, in: ["Talks", "Berlin"])
        let second = SampleDeck("graph", slides: 12)
        #expect(first.match(with: second.fingerprint(name, in: ["Talks", "Munich"])) == .none)
        #expect(first.match(with: second.fingerprint(name, in: [])) == .none)
        // In the same folders with the same page count: worth a question, never silent.
        #expect(first.match(with: second.fingerprint(name)) == .weak)
    }

    @Test(arguments: [
        "main", "MAIN", "Präsentation", "Praesentation", "Présentation", "slides_v1.2", "beamer copy 2", "Copy of talk",
        "Folien - Kopie (3)", "lecture 05", "untitled", "2026-12-21", "PowerPoint Presentation",
    ])
    func genericNames(_ name: String) {
        #expect(DeckFingerprint.isGenericName(name))
    }

    @Test(arguments: ["Flows", "main-flows", "lecture algebra", "slides berlin 2026", "maintenance", "网络流"])
    func ownNames(_ name: String) {
        #expect(!DeckFingerprint.isGenericName(name))
    }

    @Test(arguments: ["PowerPoint Presentation", "Microsoft PowerPoint", "Keynote", "Präsentation 2", "Untitled"])
    func aGenericTitleIsNoSign(_ title: String) {
        let first = SampleDeck("flow", slides: 12).fingerprint("Flows.pdf", in: ["Berlin"], title: title)
        #expect(first.match(with: SampleDeck("graph", slides: 12).fingerprint("Graphs.pdf", in: ["Munich"], title: title)) == .none)
        // Nor does it support a smaller overlap or a PDF without text.
        let half = hashed(10, shared: 5, id: "aa", name: "main.pdf", title: title)
        #expect(half.match(with: hashed(10, shared: 5, id: "bb", name: "main.pdf", title: title)) == .weak)
        #expect(scan("Flows.pdf", title: title).match(with: scan("Flows.pdf", in: ["Archive"], title: title)) == .weak)
    }

    @Test func namesCompareWithoutCaseExtensionAndUnicodeForm() {
        let first = SampleDeck("flow", slides: 10).fingerprint("Fl\u{FC}sse.pdf", in: [])
        let second = SampleDeck("graph", slides: 10)
        #expect(first.match(with: second.fingerprint("FLU\u{308}SSE.PDF", in: [])) == .weak)
        #expect(first.match(with: second.fingerprint("Fluesse.pdf", in: [])) == .none)
    }

    // MARK: Without text

    @Test func scanNeedsNamePageCountAndOneMoreSign() {
        let first = scan("Flows.pdf", title: "Flow Networks")
        #expect(first.match(with: scan("Flows.pdf", in: ["Archive"], title: "Flow Networks")) == .strong)
        #expect(first.match(with: scan("Flows.pdf")) == .strong)
        // The name alone, or another page count, only asks.
        #expect(first.match(with: scan("Flows.pdf", in: ["Archive"])) == .weak)
        #expect(first.match(with: scan("Flows.pdf", pages: 11, title: "Flow Networks")) == .weak)
        #expect(first.match(with: scan("Other.pdf")) == .none)
        #expect(scan("main.pdf", title: "Flow Networks").match(with: scan("main.pdf", title: "Flow Networks")) == .weak)
        #expect(scan("main.pdf").match(with: scan("main.pdf", in: [])) == .none)
        // Missing folder names are not the same folder names.
        #expect(scan("Flows.pdf", in: []).match(with: scan("Flows.pdf", in: [])) == .weak)
        #expect(!first.isExactMatch(with: first))
    }

    @Test func scanAndTextDeck() {
        #expect(scan("a.pdf", pages: 20).match(with: deck.fingerprint("b.pdf")) == .none)
    }

    // Hashes of another algorithm are not comparable, also if they happen to be equal.
    @Test func otherAlgorithmCountsAsWithoutText() {
        let first = hashed(10, shared: 10, id: "aa", name: "Flows.pdf", title: "Flow Networks")
        #expect(first.match(with: hashed(10, shared: 10, id: "bb", algorithm: 2)) == .none)
        var newerCopy = deck.fingerprint()
        newerCopy.algorithm = 2
        #expect(!deck.fingerprint().isExactMatch(with: newerCopy))
        let newer = hashed(10, shared: 0, id: "bb", name: "Flows.pdf", title: "Flow Networks", algorithm: 2)
        #expect(first.match(with: newer) == .strong)
    }

    // MARK: Several candidates

    private func best(_ fingerprint: DeckFingerprint, among candidates: [(String, DeckFingerprint)]) -> String? {
        let named = candidates.map { (id: $0.0, fingerprint: $0.1) }
        let result = fingerprint.bestMatch(among: named)
        // The order of the candidates must not matter.
        for start in named.indices {
            let rotated = Array(named[start...] + named[..<start])
            for order in [rotated, rotated.reversed()] {
                let other = fingerprint.bestMatch(among: order)
                #expect(other?.id == result?.id)
                #expect(other?.match == result?.match)
            }
        }
        return result?.id
    }

    @Test func noCandidates() {
        #expect(best(deck.fingerprint(), among: []) == nil)
        #expect(best(deck.fingerprint(), among: [("other", SampleDeck("graph", slides: 40).fingerprint("Other.pdf"))]) == nil)
    }

    @Test func aSingleExactMatchWins() {
        var similar = deck
        similar.slides[3] = "changed"
        let candidates = [("similar", similar.fingerprint()), ("exact", deck.fingerprint("copy.pdf", in: []))]
        #expect(best(deck.fingerprint(), among: candidates) == "exact")
    }

    // The PDF's own record and the one of an identical backup copy.
    @Test func theFileNameDecidesAmongExactMatches() {
        let own = ("own", deck.fingerprint("FLOWS.pdf", in: ["Elsewhere"]))
        let backup = ("backup", deck.fingerprint("Flows backup.pdf"))
        let second = ("second", deck.fingerprint("Flows.pdf", in: ["Archive"]))
        #expect(best(deck.fingerprint(), among: [own, backup]) == "own")
        #expect(best(deck.fingerprint("Flows backup.pdf"), among: [own, backup]) == "backup")
        // Two with the name, or none with it.
        #expect(best(deck.fingerprint(), among: [own, second, backup]) == nil)
        #expect(best(deck.fingerprint("Renamed.pdf"), among: [own, backup]) == nil)
        // A similar one with the name does not replace an exact one.
        var similar = deck
        similar.slides[3] = "changed"
        let candidates = [("similar", similar.fingerprint("Renamed.pdf")), own, backup]
        #expect(best(deck.fingerprint("Renamed.pdf"), among: candidates) == nil)
    }

    /// Candidates for `hashed(100, shared: 100, id: "pdf", name: "Flows.pdf")`, never exact.
    private func candidate(_ shared: Int, _ name: String, in folders: [String] = []) -> (String, DeckFingerprint) {
        (name + folders.joined(), hashed(100, shared: shared, id: name, name: name, folders: folders))
    }

    @Test func theOnlyStrongMatchWinsUnlessAnotherOverlapsMore() {
        let recompiled = hashed(100, shared: 100, id: "pdf", name: "Flows.pdf")
        #expect(best(recompiled, among: [candidate(95, "Flows.pdf"), candidate(90, "Munich.pdf")]) == "Flows.pdf")
        #expect(best(recompiled, among: [candidate(90, "Flows.pdf"), candidate(90, "Munich.pdf")]) == "Flows.pdf")
        #expect(best(recompiled, among: [candidate(82, "Flows.pdf"), candidate(97, "Munich.pdf")]) == nil)
        // Two strong ones: the lead decides as before.
        let berlin = candidate(95, "Flows.pdf", in: ["Berlin"])
        #expect(best(recompiled, among: [berlin, candidate(90, "Flows.pdf", in: ["Munich"])]) == nil)
        #expect(best(recompiled, among: [berlin, candidate(60, "Flows.pdf", in: ["Munich"])]) == "Flows.pdfBerlin")
    }

    @Test func aScanGetsItsOnlyStrongMatch() {
        let candidates = [("strong", scan("Flows.pdf")), ("weak", scan("Flows.pdf", in: ["Archive"]))]
        #expect(best(scan("Flows.pdf"), among: candidates) == "strong")
    }

    @Test(arguments: [(10, 8, "best"), (10, 9, nil), (9, 7, "best"), (8, 6, "best"), (8, 7, nil), (4, 3, nil)] as [(Int, Int, String?)])
    func theLeadDecides(_ first: Int, _ second: Int, _ expected: String?) {
        // Two pages change places, so that a candidate that shares every page is not exact.
        func candidate(_ shared: Int, _ id: String) -> DeckFingerprint {
            var result = hashed(10, shared: shared, id: id)
            result.pageHashes.swapAt(0, 1)
            return result
        }
        let candidates = [("best", candidate(first, "bb")), ("next", candidate(second, "cc"))]
        #expect(best(hashed(10, shared: 10, id: "aa"), among: candidates) == expected)
    }

    @Test func aWeakBestMatchIsOffered() throws {
        let candidates = [(id: 1, fingerprint: hashed(10, shared: 5, id: "bb"))]
        let result = try #require(hashed(10, shared: 10, id: "aa").bestMatch(among: candidates))
        #expect(result.id == 1)
        #expect(result.match == .weak)
    }

    @Test func scansWithTheSameSignsGiveNone() {
        #expect(best(scan("Flows.pdf"), among: [("a", scan("Flows.pdf")), ("b", scan("Flows.pdf"))]) == nil)
    }

    // Two versions of a talk that are 90 % equal, each in its own folder.
    @Test func similarVersionsAreNeverMixedUp() {
        var munichDeck = deck
        munichDeck.slides[7] = "munich only"
        munichDeck.slides[12] = "munich too"
        let berlin = deck.fingerprint(in: ["Talks", "Berlin"])
        let munich = munichDeck.fingerprint(in: ["Talks", "Munich"])
        #expect(berlin.overlap(with: munich) == 0.9)
        let candidates = [("berlin", berlin), ("munich", munich)]
        #expect(best(deck.fingerprint(in: []), among: candidates) == "berlin")
        #expect(best(munichDeck.fingerprint(in: []), among: candidates) == "munich")

        // Edited and compiled again, it is exactly neither, and the lead is too small.
        munichDeck.slides[2] = "edited"
        let edited = munichDeck.fingerprint(in: ["Talks", "Munich"])
        #expect(edited.overlap(with: munich) == 0.95)
        #expect(edited.overlap(with: berlin) == 0.85)
        #expect(best(edited, among: candidates) == nil)

        // Intended: alone, the other version counts as the same deck that changed.
        #expect(edited.bestMatch(among: [(id: "berlin", fingerprint: berlin)])?.match == .strong)
    }
}
