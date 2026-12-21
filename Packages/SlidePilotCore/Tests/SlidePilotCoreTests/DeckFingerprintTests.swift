import Foundation
import Testing
@testable import SlidePilotCore

/// Page texts as PDFKit reads them from a Beamer deck: title, content, footline with the date
/// and slide number. Pages differ in letters, as digits do not count in the page hashes.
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

    /// Compiled again later, with one more slide.
    var recompiled: SampleDeck {
        var deck = self
        deck.date = "3 January 2027"
        deck.slides.insert("completely new", at: slides.count / 2)
        return deck
    }

    func fingerprint(_ location: DeckLocation = local(), title: String? = nil, fileHash: String? = nil) -> DeckFingerprint {
        DeckFingerprint(location: location, title: title, fileHash: fileHash, pageTexts: pageTexts)
    }

    /// A different word for each number: "xa", "xb", …, "xba".
    private static func word(_ number: Int) -> String {
        "x" + String(number, radix: 26).map { character in
            String(UnicodeScalar(UInt8(97 + Int(String(character), radix: 26)!)))
        }.joined()
    }
}

private func local(_ fileName: String = "Flows.pdf") -> DeckLocation {
    DeckLocation(fileName: fileName)
}

private func cloud(_ fileName: String = "Flows.pdf", _ folderNames: [String] = ["Talks", "Berlin"]) -> DeckLocation {
    DeckLocation(fileName: fileName, storage: "com~apple~CloudDocs", folderNames: folderNames)
}

/// A PDF without text, like scanned slides.
private func scan(_ location: DeckLocation, pages: Int = 10, title: String? = nil, fileHash: String? = nil) -> DeckFingerprint {
    DeckFingerprint(location: location, title: title, fileHash: fileHash, pageTexts: Array(repeating: "", count: pages))
}

/// `count` pages of which the first `shared` are also in every other fingerprint made here.
private func hashed(
    _ count: Int, shared: Int, id: String, at location: DeckLocation = local(), title: String? = nil, algorithm: Int = 1
) -> DeckFingerprint {
    let hashes = (0..<count).map { $0 < shared ? "shared\($0)" : "\(id)\($0)" }
    return DeckFingerprint(
        algorithm: algorithm, location: location, title: title, pageCount: count,
        pageHashes: DeckPageHashes(allLines: hashes, without90: hashes, without70: hashes), textHash: id
    )
}

// MARK: - Page text

@Suite("Deck page text (SYNC-01)") struct DeckPageTextTests {
    private func normalized(_ texts: [String], without percentage: Int? = 90) -> [String] {
        DeckPageText.Pages(texts).normalized(withoutLinesOn: percentage)
    }

    @Test func dropsDigitsCaseLineBreaksAndOrder() {
        #expect(normalized(["Table 12\n  Alpha   40 %\n"]) == ["% alpha table"])
        #expect(normalized(["b a\nC"]) == normalized(["c\nA\nb"]))
    }

    @Test func treatsUnicodeFormsAndLigaturesAlike() {
        #expect(normalized(["Gr\u{F6}\u{DF}e of\u{FB01}ce"]) == normalized(["Gro\u{308}\u{DF}e office"]))
    }

    // PDFKit joins parts of a Madrid footline with slide text, so no footline line is on most pages.
    @Test func dropsAFootlineThatIsSplitDifferently() {
        let pages = (0..<10).map { page in
            page.isMultiple(of: 2)
                ? "Slide \(["a", "b", "c", "d", "e"][page / 2])\nA. Author\nFlow Networks 21 December 2026 \(page)"
                : "Slide \(["f", "g", "h", "i", "j"][page / 2])\nA. Author Flow Networks 21 December 2026 \(page)"
        }
        #expect(normalized(pages)[0] == "a slide")
        #expect(normalized(pages).allSatisfy { !$0.contains("december") && !$0.contains("author") })
        #expect(normalized(pages, without: nil).allSatisfy { $0.contains("december") })
    }

    // On a few pages, content repeats as often as a footline.
    @Test(arguments: 1...4, [90, 70]) func keepsEveryLineOfAShortDeck(pageCount: Int, percentage: Int) {
        let pages = Array(repeating: "Overlay step\nA. Author", count: pageCount)
        #expect(normalized(pages, without: percentage) == Array(repeating: "a. author overlay step", count: pageCount))
    }

    @Test(arguments: [(10, false, false), (9, false, false), (8, true, false), (7, true, false), (6, true, true)])
    func theVariantsDropLinesFromTheirLimitOn(_ pagesWithLine: Int, _ staysIn90: Bool, _ staysIn70: Bool) {
        let pages = SampleDeck(slides: 10).slides.enumerated().map { $0.offset < pagesWithLine ? "\($0.element)\nA. Author" : $0.element }
        #expect(normalized(pages, without: nil)[0].contains("author"))
        #expect(normalized(pages, without: 90)[0].contains("author") == staysIn90)
        #expect(normalized(pages, without: 70)[0].contains("author") == staysIn70)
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
        #expect(DeckPageText.hashes(of: ["", " \n ", "12 40"]).variants == Array(repeating: [nil, nil, nil], count: 3))
        #expect(DeckPageText.hashes(of: []).variants == [[], [], []])
    }

    // Computed with another SHA-256 implementation: hashes are stored in iCloud and must never change.
    @Test func hashIsFixed() {
        #expect(DeckPageText.hashes(of: ["Hello"]).variants == Array(repeating: ["2cf24dba5fb0a30e"], count: 3))
        #expect(DeckPageText.hashes(of: ["the Gr\u{F6}\u{DF}e 3\naugment Flow"]).allLines == ["e34a7e111928b015"])
    }
}

// MARK: - Fingerprint

@Suite("Deck fingerprint (SYNC-01)") struct DeckFingerprintTests {
    // The JSON is part of the iCloud record, so this text must keep decoding after the release.
    private let json = """
        {"algorithm":1,"fileHash":"aa11","fileName":"Flows.pdf","folderNames":["Talks","Berlin"],"isContentRead":true,"pageCount":2,\
        "pageHashes":{"allLines":["00ff",null],"without70":["22ff",null],"without90":["11ff",null]},\
        "storage":"com~apple~CloudDocs","textHash":"fedc","title":"Flow Networks"}
        """

    private func encoded(_ fingerprint: DeckFingerprint) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try String(decoding: encoder.encode(fingerprint), as: UTF8.self)
    }

    private func decoded(_ json: String) throws -> DeckFingerprint {
        try JSONDecoder().decode(DeckFingerprint.self, from: Data(json.utf8))
    }

    @Test func jsonShape() throws {
        let fingerprint = DeckFingerprint(
            location: cloud(), title: "Flow Networks", pageCount: 2, fileHash: "aa11",
            pageHashes: DeckPageHashes(allLines: ["00ff", nil], without90: ["11ff", nil], without70: ["22ff", nil]), textHash: "fedc"
        )
        #expect(try encoded(fingerprint) == json)
        #expect(try decoded(json) == fingerprint)
    }

    @Test func roundTrips() throws {
        for fingerprint in [
            SampleDeck(slides: 8).fingerprint(cloud("a.pdf", []), fileHash: "aa"), scan(local()),
            DeckFingerprint(unreadAt: cloud()), DeckFingerprint(unreadAt: local(), title: "Flow Networks", pageCount: 4),
        ] {
            #expect(try decoded(encoded(fingerprint)) == fingerprint)
        }
        #expect(try encoded(DeckFingerprint(unreadAt: local())) == #"{"algorithm":1,"fileName":"Flows.pdf","isContentRead":false}"#)
    }

    @Test func decodesANewerAlgorithmAndUnknownFields() throws {
        let newer = try decoded("""
            {"algorithm":7,"fileName":"Flows.pdf","isContentRead":true,"pageCount":1,"pageHashes":{"other":["v7:any/format"]},"layout":{"a":1}}
            """)
        #expect(newer.algorithm == 7)
        #expect(newer.pageHashes == DeckPageHashes())
        #expect(newer.contentMatch(with: newer) == .unknown)
    }

    @Test(arguments: [
        (#""pageCount":2"#, #""pageCount":-1"#), (#""pageCount":2"#, #""pageCount":100001"#),
        (#""pageCount":2"#, #""pageCount":9223372036854775807"#), (#""pageCount":2"#, #""pageCount":3"#),
        (#""pageCount":2,"#, ""), (#"["11ff",null]"#, #"["11ff"]"#), (#""isContentRead":true"#, #""isContentRead":false"#),
    ])
    func decodingRejectsImpossibleValues(_ part: String, _ replacement: String) throws {
        #expect(json.contains(part))
        #expect(throws: DecodingError.self) { try decoded(json.replacing(part, with: replacement)) }
    }

    @Test func decodesWithoutHashes() throws {
        #expect(try decoded(#"{"algorithm":1,"fileName":"a.pdf","isContentRead":true,"pageCount":100000}"#).pageCount == 100_000)
    }

    @Test func blankTitleIsNoTitle() {
        #expect(scan(local(), title: " \n").title == nil)
    }

    @Test func foldersOfALocalFileAreNotKept() throws {
        #expect(DeckLocation(fileName: "a.pdf", folderNames: ["Users", "Someone"]).folderNames == [])
        let local = try decoded(#"{"algorithm":1,"fileName":"a.pdf","folderNames":["Someone"],"isContentRead":false}"#)
        #expect(try !encoded(local).contains("Someone"))
    }

    @Test(arguments: [
        ("/Users/someone/Talks/Flows.pdf", nil, []),
        ("/Flows.pdf", nil, []),
        ("/Users/someone/Library/Mobile%20Documents/com~apple~CloudDocs/Flows.pdf", "com~apple~CloudDocs", []),
        ("/Users/someone/Library/Mobile%20Documents/com~apple~CloudDocs/Talks/My%20Berlin/Flows.pdf", "com~apple~CloudDocs", ["Talks", "My Berlin"]),
        ("/private/var/mobile/Library/Mobile%20Documents/com~apple~CloudDocs/Talks/Flows.pdf", "com~apple~CloudDocs", ["Talks"]),
        ("/private/var/mobile/Library/Mobile%20Documents/iCloud~org~example/Documents/Flows.pdf", "iCloud~org~example", ["Documents"]),
        // Only the first one is the system's folder, and only in a Library folder.
        ("/a/Library/Mobile%20Documents/com~apple~CloudDocs/Library/Mobile%20Documents/x/Flows.pdf", "com~apple~CloudDocs", ["Library", "Mobile Documents", "x"]),
        ("/Users/someone/Mobile%20Documents/Talks/Flows.pdf", nil, []),
        ("/Users/someone/Library/Mobile%20Documents/Flows.pdf", nil, []),
    ] as [(String, String?, [String])])
    func locationOfAURL(_ path: String, _ storage: String?, _ folderNames: [String]) throws {
        let location = DeckLocation(url: try #require(URL(string: "file://\(path)")))
        #expect(location.fileName == "Flows.pdf")
        #expect(location.storage == storage)
        #expect(location.folderNames == folderNames)
    }
}

// MARK: - Matching

@Suite("Deck matching (SYNC-01)") struct DeckMatchingTests {
    private let deck = SampleDeck(slides: 20)

    /// Both directions, which must agree.
    private func match(_ first: DeckFingerprint, _ second: DeckFingerprint) -> DeckMatch {
        let result = first.match(with: second)
        #expect(second.match(with: first) == result)
        return result
    }

    /// The matches at the same place, with the same name and with another name.
    private func matches(_ first: (DeckLocation) -> DeckFingerprint, _ second: (DeckLocation) -> DeckFingerprint) -> [DeckMatch] {
        [
            match(first(cloud()), second(cloud())), match(first(cloud()), second(cloud("Flows.pdf", ["Talks", "Munich"]))),
            match(first(cloud()), second(cloud("Other.pdf"))),
        ]
    }

    // MARK: The table

    @Test func identicalContentIsStrongEverywhere() {
        #expect(matches({ deck.fingerprint($0) }, { deck.fingerprint($0) }) == [.strong, .strong, .strong])
        // The same file: also with one page, without text and when the names say nothing.
        for texts in [["Poster"], [""], Array(repeating: "", count: 9)] {
            func copy(_ location: DeckLocation) -> DeckFingerprint {
                DeckFingerprint(location: location, title: nil, fileHash: "aa", pageTexts: texts)
            }
            #expect(matches(copy, copy) == [.strong, .strong, .strong])
        }
    }

    @Test(arguments: [10, 20, 60], ["Flows.pdf", "main.pdf"]) func recompiledDeckIsSimilar(slides: Int, name: String) {
        let before = SampleDeck(slides: slides)
        var removed = before
        removed.date = "3 January 2027"
        removed.slides.remove(at: 4)
        for after in [before.recompiled, removed] {
            #expect(before.fingerprint().contentMatch(with: after.fingerprint()) == .similar)
            #expect(match(before.fingerprint(cloud(name)), after.fingerprint(cloud(name))) == .strong)
            #expect(match(before.fingerprint(cloud(name)), after.fingerprint(cloud(name, ["Archive"]))) == .weak)
            #expect(match(before.fingerprint(cloud(name)), after.fingerprint(local(name))) == .weak)
            // A local folder is not the same on another device.
            #expect(match(before.fingerprint(local(name)), after.fingerprint(local(name))) == .weak)
            #expect(match(before.fingerprint(local(name)), after.fingerprint(local("Networks.pdf"))) == .weak)
        }
    }

    @Test(arguments: [(10, DeckContentMatch.similar), (5, .similar), (4, .loose), (3, .loose), (2, .different), (0, .different)])
    func overlapDecidesTheClass(_ shared: Int, _ expected: DeckContentMatch) {
        #expect(hashed(10, shared: shared, id: "aa").contentMatch(with: hashed(10, shared: shared, id: "bb")) == expected)
    }

    // The overlap is 0.5 and 0.67, but two equal pages can be a title and a last slide.
    @Test(arguments: [3, 4]) func twoEqualPagesAreOnlyLoose(count: Int) {
        let first = hashed(count, shared: 2, id: "aa", at: cloud())
        #expect(first.contentMatch(with: hashed(count, shared: 2, id: "bb")) == .loose)
        #expect(match(first, hashed(count, shared: 2, id: "bb")) == .weak)
        #expect(match(first, hashed(count, shared: 2, id: "bb", at: cloud())) == .weak)
    }

    @Test func looseContentAlwaysAsks() {
        #expect(matches({ hashed(10, shared: 4, id: "aa", at: $0) }, { hashed(10, shared: 4, id: "bb", at: $0) }) == [.weak, .weak, .weak])
    }

    @Test func differentContent() {
        let other = SampleDeck("graph", slides: 20)
        #expect(matches({ deck.fingerprint($0) }, { other.fingerprint($0) }) == [.weak, .weak, .none])
        // A title or a generic name does not help.
        #expect(match(deck.fingerprint(local("a.pdf"), title: "Flows"), other.fingerprint(local("b.pdf"), title: "Flows")) == .none)
        #expect(match(deck.fingerprint(local("main.pdf")), other.fingerprint(local("main.pdf"))) == .none)
        #expect(match(deck.fingerprint(cloud("main.pdf")), other.fingerprint(cloud("main.pdf"))) == .weak)
        #expect(match(deck.fingerprint(local("main.pdf")), other.fingerprint(cloud("main.pdf"))) == .none)
    }

    @Test(arguments: [(10, 8, DeckMatch.weak), (10, 7, .none), (10, 12, .weak), (10, 13, .none)])
    func differentContentNeedsASimilarPageCount(_ first: Int, _ second: Int, _ expected: DeckMatch) {
        #expect(match(SampleDeck(slides: first).fingerprint(), SampleDeck("graph", slides: second).fingerprint()) == expected)
    }

    @Test func scanAgainstADeckWithText() {
        #expect(deck.fingerprint().contentMatch(with: scan(local(), pages: 20)) == .different)
        #expect(matches({ deck.fingerprint($0, title: "Flows") }, { scan($0, pages: 20, title: "Flows") }) == [.weak, .weak, .none])
    }

    @Test func scans() {
        #expect(matches({ scan($0) }, { scan($0) }) == [.strong, .weak, .none])
        #expect(matches({ scan($0) }, { scan($0, pages: 11) }) == [.weak, .weak, .none])
        #expect(matches({ scan($0) }, { scan($0, pages: 20) }) == [.weak, .none, .none])
        #expect(matches({ scan($0, title: "Flows") }, { scan($0, pages: 20, title: "Flows") }) == [.weak, .weak, .weak])
        #expect(match(scan(local("main.pdf")), scan(cloud("main.pdf"))) == .none)
        // Byte-identical under another name.
        #expect(match(scan(local("a.pdf"), fileHash: "aa"), scan(cloud("b.pdf"), fileHash: "aa")) == .strong)
        #expect(match(scan(local("a.pdf"), fileHash: "aa"), scan(cloud("b.pdf"), fileHash: "bb")) == .none)
    }

    @Test func hashesOfAnotherAlgorithmSayNothing() {
        func first(_ location: DeckLocation) -> DeckFingerprint { hashed(10, shared: 10, id: "aa", at: location) }
        func newer(_ location: DeckLocation) -> DeckFingerprint { hashed(10, shared: 10, id: "aa", at: location, algorithm: 2) }
        #expect(first(local()).contentMatch(with: newer(local())) == .unknown)
        #expect(first(local()).overlap(with: newer(local())) == 0)
        #expect(matches(first, newer) == [.strong, .weak, .none])
    }

    @Test func aPDFThatWasNotRead() {
        #expect(matches({ deck.fingerprint($0) }, { DeckFingerprint(unreadAt: $0) }) == [.weak, .none, .none])
        // A known page count helps the name, but is never enough to attach silently.
        #expect(matches({ deck.fingerprint($0) }, { DeckFingerprint(unreadAt: $0, pageCount: 20) }) == [.weak, .weak, .none])
        #expect(matches({ DeckFingerprint(unreadAt: $0) }, { DeckFingerprint(unreadAt: $0) }) == [.weak, .none, .none])
    }

    // MARK: Cases that were wrong before

    // Next year's lecture, or the talk for another venue: similar text, same name, another folder.
    @Test func otherVersionWithTheSameNameAsks() {
        var munich = deck
        munich.slides[7] = "munich only"
        munich.slides[12] = "munich too"
        #expect(deck.fingerprint().overlap(with: munich.fingerprint()) == 0.9)
        #expect(match(deck.fingerprint(cloud("Talk.pdf", ["2026"])), munich.fingerprint(cloud("Talk.pdf", ["2027"]))) == .weak)
    }

    // Two reports from one template, with other numbers in the text and nothing else.
    @Test func decksThatDifferOnlyInDigitsAsk() {
        func report(_ week: Int, _ location: DeckLocation) -> DeckFingerprint {
            var deck = SampleDeck(slides: 12)
            deck.slides = deck.slides.map { "\($0) \(week * 7) %" }
            return deck.fingerprint(location)
        }
        let first = report(1, cloud("Report.pdf", ["One"]))
        let second = report(2, cloud("Report.pdf", ["Two"]))
        #expect(first.overlap(with: second) == 1)
        #expect(match(first, second) == .weak)
        // With both, each PDF finds its own record, also when it was moved.
        #expect(best(report(2, local("Copy.pdf")), among: [("first", first), ("second", second)]) == "second")
    }

    @Test(arguments: [1, 2]) func shortPDFs(pages: Int) {
        func poster(_ prefix: String, _ date: String = "2026", at location: DeckLocation) -> DeckFingerprint {
            var deck = SampleDeck(prefix, slides: pages)
            deck.date = date
            return deck.fingerprint(location)
        }
        // Different ones with the same names, and one that was compiled again.
        for other in [poster("graph", at: cloud()), poster("flow", "2027", at: cloud())] {
            #expect(poster("flow", at: cloud()).contentMatch(with: other) == .different)
            #expect(match(poster("flow", at: cloud()), other) == .weak)
            #expect(match(poster("flow", at: local()), other) == .weak)
        }
        // The same text on one or two pages is not enough to attach silently elsewhere.
        #expect(matches({ poster("flow", at: $0) }, { poster("flow", at: $0) }) == [.strong, .weak, .weak])
    }

    @Test func threePagesWithTheSameTextAreIdentical() {
        let short = SampleDeck(slides: 3)
        #expect(short.fingerprint(local("a.pdf")).contentMatch(with: short.fingerprint(local("b.pdf"))) == .identical)
    }

    // A line on 16 of 20 pages is on fewer than 80 % after one more slide.
    @Test(arguments: ["December", "January"]) func sectionLineAndOneMoreSlide(month: String) {
        func texts(_ deck: SampleDeck, _ month: String) -> [String] {
            deck.slides.enumerated().map { ($0.offset < 16 ? "Examples and Results\n" : "") + "\($0.element)\nA. Author 21 \(month)" }
        }
        let before = DeckFingerprint(location: cloud(), title: nil, fileHash: nil, pageTexts: texts(deck, "December"))
        var pages = texts(deck, month)
        pages.insert("completely new\nA. Author 21 \(month)", at: 10)
        let after = DeckFingerprint(location: cloud(), title: nil, fileHash: nil, pageTexts: pages)
        #expect(before.overlap(with: after) >= 0.95)
        #expect(match(before, after) == .strong)
    }

    @Test func footlineOnThreeQuartersOfThePages() {
        func fingerprint(_ month: String) -> DeckFingerprint {
            let texts = deck.slides.enumerated().map { $0.offset < 15 ? "\($0.element)\nA. Author \(month)" : $0.element }
            return DeckFingerprint(location: cloud(), title: nil, fileHash: nil, pageTexts: texts)
        }
        #expect(fingerprint("December").overlap(with: fingerprint("January")) == 1)
    }

    // A limit that remains (ADR 0025): below five pages no footline can be told from content.
    @Test func fromFourToFivePages() {
        let four = SampleDeck(slides: 4)
        var five = four
        five.slides.append("completely new")
        #expect(four.fingerprint().overlap(with: five.fingerprint()) == 0.8)
        #expect(four.fingerprint().overlap(with: four.recompiled.fingerprint()) == 0)
        #expect(match(four.fingerprint(cloud()), four.recompiled.fingerprint(cloud())) == .weak)
    }

    @Test func hugePageCountsDoNotTrap() {
        for (first, second) in [(Int.max, 1), (Int.max, Int.max), (Int.min, Int.max), (0, Int.max), (0, 0)] {
            let one = DeckFingerprint(unreadAt: local(), pageCount: first)
            #expect(match(one, DeckFingerprint(unreadAt: local(), pageCount: second)) == (first == second ? .weak : .none))
        }
    }

    // MARK: Names

    @Test(arguments: [
        "main", "MAIN", "Präsentation", "Praesentation", "Présentation", "slides_v1.2", "beamer copy 2", "Copy of talk",
        "Folien - Kopie (3)", "lecture 05", "untitled", "2026-12-21", "PowerPoint Presentation", "Microsoft PowerPoint", "Keynote",
    ])
    func genericNames(_ name: String) {
        #expect(DeckFingerprint.isGenericName(name))
        #expect(match(scan(local("\(name).pdf")), scan(cloud("\(name).pdf"))) == .none)
        #expect(match(scan(local("a.pdf"), title: name), scan(local("b.pdf"), title: name)) == .none)
    }

    @Test(arguments: ["Flows", "main-flows", "lecture algebra", "slides berlin 2026", "maintenance", "网络流"])
    func ownNames(_ name: String) {
        #expect(!DeckFingerprint.isGenericName(name))
        #expect(match(scan(local("\(name).pdf")), scan(cloud("\(name).pdf"))) == .weak)
        #expect(match(scan(local("a.pdf"), title: name), scan(local("b.pdf"), title: name)) == .weak)
    }

    @Test func placesCompareWithoutCaseExtensionAndUnicodeForm() {
        let place = scan(cloud("Fl\u{FC}sse.pdf", ["\u{DC}bung", "B"]))
        #expect(place.placeMatch(with: scan(cloud("FLU\u{308}SSE.PDF", ["U\u{308}bung", "b"]))) == .samePlace)
        #expect(place.placeMatch(with: scan(cloud("Fl\u{FC}sse.pdf", ["B"]))) == .sameName)
        #expect(place.placeMatch(with: scan(cloud("Fl\u{FC}sse.pdf", ["\u{DC}bung B"]))) == .sameName)
        #expect(place.placeMatch(with: scan(local("Fl\u{FC}sse.pdf"))) == .sameName)
        #expect(place.placeMatch(with: scan(cloud("Fluesse.pdf", ["\u{DC}bung", "B"]))) == .other)
        // The same path in the container of another app.
        let other = DeckLocation(fileName: "Fl\u{FC}sse.pdf", storage: "iCloud~org~example", folderNames: ["\u{DC}bung", "B"])
        #expect(place.placeMatch(with: scan(other)) == .sameName)
        // Two local files are never at the same place, two at the top level of iCloud Drive are.
        #expect(scan(local()).placeMatch(with: scan(local())) == .sameName)
        #expect(scan(cloud("a.pdf", [])).placeMatch(with: scan(cloud("a.pdf", []))) == .samePlace)
    }

    // MARK: Several candidates

    private func best(_ fingerprint: DeckFingerprint, among candidates: [(String, DeckFingerprint)]) -> String? {
        fingerprint.bestMatch(among: candidates.map { (id: $0.0, fingerprint: $0.1) })?.id
    }

    @Test func noCandidates() {
        #expect(best(deck.fingerprint(), among: []) == nil)
        #expect(best(deck.fingerprint(), among: [("other", SampleDeck("graph", slides: 40).fingerprint())]) == nil)
    }

    // The PDF's own record and the one of an identical backup copy.
    @Test func theOwnRecordWinsOverABackupCopy() {
        let own = ("own", deck.fingerprint(cloud()))
        let backup = ("backup", deck.fingerprint(cloud("Flows backup.pdf")))
        let archived = ("archived", deck.fingerprint(cloud("Flows.pdf", ["Archive"])))
        #expect(best(deck.fingerprint(cloud()), among: [own, backup, archived]) == "own")
        #expect(best(deck.fingerprint(local()), among: [own, backup]) == "own")
        #expect(best(deck.fingerprint(local("Flows backup.pdf")), among: [own, backup]) == "backup")
        // Two with the name, or none with it.
        #expect(best(deck.fingerprint(local()), among: [own, backup, archived]) == nil)
        #expect(best(deck.fingerprint(local("Renamed.pdf")), among: [own, backup]) == nil)
    }

    @Test func theOwnRecordWinsOverASimilarVersion() {
        var sibling = deck.recompiled
        sibling.slides[2] = "munich only"
        let own = ("own", deck.fingerprint(cloud()))
        let other = ("other", sibling.fingerprint(cloud("Munich.pdf")))
        // Compiled again at its place, it has more pages in common with the other one.
        let recompiled = deck.recompiled.fingerprint(cloud())
        #expect(recompiled.overlap(with: other.1) >= recompiled.overlap(with: own.1))
        #expect(best(recompiled, among: [own, other]) == "own")
        #expect(best(deck.fingerprint(local("Renamed.pdf")), among: [own, other]) == "own")
    }

    // The same path is the same file on every device, an identical file elsewhere is another one.
    @Test func thePlaceComesBeforeIdenticalContent() {
        // The PDF was compiled again and copied; its own record still has the text from before.
        let stale = ("own", deck.fingerprint(cloud()))
        let recompiled = deck.recompiled
        for location in [cloud("Copy.pdf"), cloud("Flows.pdf", ["Archive"]), local()] {
            let candidates = [stale, ("copy", recompiled.fingerprint(location, fileHash: "aa"))]
            #expect(best(recompiled.fingerprint(cloud(), fileHash: "aa"), among: candidates) == "own")
        }
        let scans = [("own", scan(cloud())), ("copy", scan(local("Copy.pdf"), fileHash: "aa"))]
        #expect(best(scan(cloud(), fileHash: "aa"), among: scans) == "own")
    }

    @Test func identicalContentDecidesAtTheSamePlace() {
        let similar = ("similar", deck.recompiled.fingerprint(cloud()))
        #expect(best(deck.fingerprint(cloud()), among: [similar, ("identical", deck.fingerprint(cloud()))]) == "identical")
        // For a local file the identical one is strong and the similar one weak, whatever the names.
        for name in ["Flows.pdf", "Copy.pdf"] {
            #expect(best(deck.fingerprint(local()), among: [similar, ("identical", deck.fingerprint(cloud(name, [])))]) == "identical")
        }
    }

    @Test(arguments: [(10, 8, "best"), (10, 9, nil), (9, 7, "best"), (6, 4, "best"), (5, 4, nil)] as [(Int, Int, String?)])
    func theLeadDecidesAtTheSameRank(_ first: Int, _ second: Int, _ expected: String?) {
        let candidates = [("best", hashed(10, shared: first, id: "bb")), ("next", hashed(10, shared: second, id: "cc"))]
        #expect(best(hashed(10, shared: 10, id: "aa"), among: candidates) == expected)
        // A better place comes first, whatever the lead.
        let named = candidates + [("named", hashed(10, shared: 3, id: "dd", at: local("Talk.pdf")))]
        #expect(best(hashed(10, shared: 10, id: "aa", at: local("Talk.pdf")), among: named) == "named")
    }

    @Test func scansWithTheSameSignsGiveNone() {
        #expect(best(scan(local()), among: [("a", scan(cloud())), ("b", scan(local()))]) == nil)
    }

    @Test func aWeakBestMatchIsOffered() throws {
        let result = try #require(deck.recompiled.fingerprint(local()).bestMatch(among: [(id: 1, fingerprint: deck.fingerprint(cloud()))]))
        #expect(result.id == 1)
        #expect(result.match == .weak)
    }
}

// MARK: - Properties

@Suite("Deck matching properties (SYNC-01)") struct DeckMatchingPropertyTests {
    /// The same numbers in every run (SplitMix64), so that a failure can be repeated.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// From few values, so that all classes of content and place occur.
    private func randomFingerprint(using random: inout SeededGenerator) -> DeckFingerprint {
        let location = [
            local(), local("main.pdf"), local("Other.pdf"), cloud(), cloud("main.pdf"), cloud("Flows.pdf", []), cloud("Other.pdf"),
        ].randomElement(using: &random)!
        let title = [nil, nil, "Flow Networks", "Untitled"].randomElement(using: &random)!
        if Int.random(in: 0..<10, using: &random) == 0 {
            return DeckFingerprint(unreadAt: location, title: title, pageCount: [nil, 4, 10].randomElement(using: &random)!)
        }
        let fileHash = [nil, nil, nil, "aa", "bb"].randomElement(using: &random)!
        let count = [1, 2, 3, 4, 10, 10, 11].randomElement(using: &random)!
        let isScan = Int.random(in: 0..<5, using: &random) == 0
        let shared = Int.random(in: 0...count, using: &random)
        let own = ["p", "q"].randomElement(using: &random)!
        let texts = (0..<count).map { page in
            isScan ? "" : "\(page < shared ? "common" : own) \(UnicodeScalar(UInt8(97 + page))) \(Int.random(in: 0...1, using: &random) / count)"
        }
        let fingerprint = DeckFingerprint(location: location, title: title, fileHash: fileHash, pageTexts: texts)
        guard Int.random(in: 0..<10, using: &random) == 0 else { return fingerprint }
        return DeckFingerprint(
            algorithm: 2, location: location, title: title, pageCount: count, fileHash: fileHash,
            pageHashes: fingerprint.pageHashes, textHash: fingerprint.textHash
        )
    }

    @Test func symmetryAndNoUnfoundedSilentMatch() {
        var random = SeededGenerator(state: 1)
        var contents: Set<DeckContentMatch> = []
        for _ in 0..<20_000 {
            let first = randomFingerprint(using: &random)
            let second = randomFingerprint(using: &random)
            let match = first.match(with: second)
            let content = first.contentMatch(with: second)
            contents.insert(content)
            let isSymmetric = match == second.match(with: first) && content == second.contentMatch(with: first)
                && first.placeMatch(with: second) == second.placeMatch(with: first) && first.overlap(with: second) == second.overlap(with: first)
            #expect(isSymmetric, "\(first) and \(second)")
            #expect(match != .strong || content == .identical || first.placeMatch(with: second) == .samePlace, "\(first) and \(second)")
        }
        #expect(contents.count == DeckContentMatch.allCases.count)
    }

    @Test func theOrderOfTheCandidatesDoesNotMatter() {
        var random = SeededGenerator(state: 2)
        var found = 0
        for _ in 0..<3_000 {
            let fingerprint = randomFingerprint(using: &random)
            var candidates = (0..<Int.random(in: 2...5, using: &random)).map { (id: $0, fingerprint: randomFingerprint(using: &random)) }
            let result = fingerprint.bestMatch(among: candidates)
            found += result == nil ? 0 : 1
            // The result is never worse than another candidate's.
            if let result { #expect(candidates.allSatisfy { fingerprint.match(with: $0.fingerprint) <= result.match }) }
            for _ in 0..<4 {
                candidates.shuffle(using: &random)
                let other = fingerprint.bestMatch(among: candidates)
                #expect(other?.id == result?.id && other?.match == result?.match)
            }
        }
        #expect(found > 500)
    }

    @Test func betterContentOrPlaceNeverLowersTheResult() {
        let contents: [DeckContentMatch] = [.different, .loose, .similar, .identical]
        let places = DeckPlaceMatch.allCases.sorted()
        for flags in 0..<8 {
            func match(_ content: DeckContentMatch, _ place: DeckPlaceMatch) -> DeckMatch {
                DeckMatchRules.match(
                    content: content, place: place, hasEqualPageCount: flags & 1 != 0, hasOwnName: flags & 2 != 0 && place != .other,
                    hasSameTitle: flags & 4 != 0
                )
            }
            for place in places {
                for (worse, better) in zip(contents, contents.dropFirst()) { #expect(match(worse, place) <= match(better, place)) }
            }
            for content in DeckContentMatch.allCases {
                for (worse, better) in zip(places, places.dropFirst()) { #expect(match(content, worse) <= match(content, better)) }
            }
        }
    }
}
