import Foundation
import Testing
@testable import SlidePilotCore

/// PDFs whose matches are known (ADR 0025, the matrix), for the matching tests of SYNC-01.
enum MatchingPDF {
    static let texts = ["Alpha intro", "Beta method", "Gamma result", "Delta outlook", "Epsilon summary", "Zeta thanks"]
    static let place = (storage: "com~apple~CloudDocs", folders: ["Lectures"])

    /// The deck in iCloud Drive.
    static let original = read("Optics.pdf", inCloud: true, hash: "h-original", texts: texts)
    /// A copy of the same file, elsewhere: identical.
    static let copy = read("Optics copy.pdf", inCloud: false, hash: "h-original", texts: texts)
    /// Recompiled at the same place with one page changed: strong, not identical.
    static let recompiled = read("Optics.pdf", inCloud: true, hash: "h-recompiled", texts: changed(texts))
    /// Similar to both versions, under another local name: weak with each.
    static let handout = read("Optics handout.pdf", inCloud: false, hash: "h-handout", texts: ["Handout cover"] + changed(texts).dropFirst())
    /// Another deck: none.
    static let budget = read("Budget.pdf", inCloud: false, hash: "h-budget", texts: ["Income", "Costs", "Staff", "Rent", "Travel", "Total"])
    /// The deck's name only, as a PDF that is not downloaded: weak with the original.
    static let namesOnly = DeckFingerprint(unreadAt: DeckLocation(fileName: "Optics.pdf"), pageCount: texts.count)

    static func read(_ name: String, inCloud: Bool, hash: String, texts: [String]) -> DeckFingerprint {
        let location = inCloud ? DeckLocation(fileName: name, storage: place.storage, folderNames: place.folders) : DeckLocation(fileName: name)
        return DeckFingerprint(location: location, title: nil, fileHash: hash, pageTexts: texts)
    }

    static func changed(_ texts: [String]) -> [String] {
        var texts = texts
        texts[5] = "Omega questions"
        return texts
    }

    static func pdf(_ fingerprint: DeckFingerprint) -> SyncPDF { SyncPDF(fingerprint: fingerprint, modified: nil as Date?) }
}

@Suite
struct SyncMatchingTests {
    private typealias Candidate = SyncMatching.Candidate<String>

    private func decide(_ fingerprint: DeckFingerprint, notes: Bool, _ candidates: [Candidate]) -> (id: String, decision: SyncMatchDecision)? {
        SyncMatching.decide(fingerprint: fingerprint, hasNotesOrDrawings: notes, candidates: candidates).map { ($0.candidate.id, $0.decision) }
    }

    @Test func thePoolHasTheMatchesTheTestsAssume() {
        #expect(MatchingPDF.copy.match(with: MatchingPDF.original) == .strong)
        #expect(MatchingPDF.copy.contentMatch(with: MatchingPDF.original) == .identical)
        #expect(MatchingPDF.recompiled.match(with: MatchingPDF.original) == .strong)
        #expect(MatchingPDF.recompiled.contentMatch(with: MatchingPDF.original) != .identical)
        #expect(MatchingPDF.handout.match(with: MatchingPDF.original) == .weak)
        #expect(MatchingPDF.handout.match(with: MatchingPDF.recompiled) == .weak)
        #expect(MatchingPDF.namesOnly.match(with: MatchingPDF.recompiled) == .weak)
        #expect(MatchingPDF.namesOnly.match(with: MatchingPDF.original) == .weak)
        #expect(MatchingPDF.budget.match(with: MatchingPDF.original) == .none)
    }

    /// Decks without a common match key are never compared with the matrix; it would say the same.
    @Test func theMatchKeysNeverHideAMatch() {
        var random = SyncGenerator(state: 7)
        let words = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta", "Iota", "Kappa"]
        func fingerprint() -> DeckFingerprint {
            let name = ["Optics.pdf", "optics.PDF", "main.pdf", "Budget.pdf", "Waves v2.pdf"].randomElement(using: &random)!
            let location = Bool.random(using: &random)
                ? DeckLocation(fileName: name, storage: MatchingPDF.place.storage, folderNames: MatchingPDF.place.folders) : DeckLocation(fileName: name)
            let title = [nil, "Optics I", "OPTICS  I", "Presentation"].randomElement(using: &random)!
            let count = Int.random(in: 0...8, using: &random)
            if Int.random(in: 0..<5, using: &random) == 0 { return DeckFingerprint(unreadAt: location, title: title, pageCount: count) }
            let shift = [0, 0, 5].randomElement(using: &random)!
            return DeckFingerprint(
                location: location, title: title, fileHash: [nil, "h1", "h2", "h3"].randomElement(using: &random)!,
                pageTexts: (0..<count).map { "\(words[($0 + shift) % words.count]) page" }
            )
        }
        var counts: [DeckMatch: Int] = [:]
        for _ in 0..<5000 {
            let (first, second) = (fingerprint(), fingerprint())
            #expect(first.match(with: second) == first.matrixMatch(with: second))
            counts[first.match(with: second), default: 0] += 1
        }
        #expect(counts.count == 3 && counts.values.allSatisfy { $0 > 200 }, "\(counts)")
    }

    @Test func noCandidateOrNoMatchIsNoMatch() {
        #expect(decide(MatchingPDF.original, notes: true, []) == nil)
        #expect(decide(MatchingPDF.original, notes: true, [Candidate(id: "b", fingerprint: MatchingPDF.budget, hasNotesOrDrawings: true)]) == nil)
    }

    @Test func anAmbiguousMatchIsNoMatch() {
        let candidates = [
            Candidate(id: "1", fingerprint: MatchingPDF.copy, hasNotesOrDrawings: true),
            Candidate(id: "2", fingerprint: MatchingPDF.read("Optics copy.pdf", inCloud: false, hash: "h-original", texts: MatchingPDF.texts), hasNotesOrDrawings: true),
        ]
        #expect(decide(MatchingPDF.copy, notes: false, candidates) == nil)
    }

    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func strongIdenticalAttaches(own: Bool, theirs: Bool) {
        let result = decide(MatchingPDF.copy, notes: own, [Candidate(id: "r", fingerprint: MatchingPDF.original, hasNotesOrDrawings: theirs)])
        #expect(result?.id == "r")
        #expect(result?.decision == .attach)
    }

    @Test(arguments: [(false, false), (true, false), (false, true)])
    func strongNotIdenticalAttachesWithNotesOnAtMostOneSide(own: Bool, theirs: Bool) {
        let result = decide(MatchingPDF.recompiled, notes: own, [Candidate(id: "r", fingerprint: MatchingPDF.original, hasNotesOrDrawings: theirs)])
        #expect(result?.decision == .attach)
    }

    @Test func strongNotIdenticalAsksWithNotesOnBothSides() {
        let result = decide(MatchingPDF.recompiled, notes: true, [Candidate(id: "r", fingerprint: MatchingPDF.original, hasNotesOrDrawings: true)])
        #expect(result?.id == "r")
        #expect(result?.decision == .ask(joinsData: true))
    }

    @Test(arguments: [false, true])
    func weakWithoutNotesOnTheCandidateIsNoMatch(own: Bool) {
        #expect(decide(MatchingPDF.handout, notes: own, [Candidate(id: "r", fingerprint: MatchingPDF.original, hasNotesOrDrawings: false)]) == nil)
        #expect(decide(MatchingPDF.namesOnly, notes: own, [Candidate(id: "r", fingerprint: MatchingPDF.original, hasNotesOrDrawings: false)]) == nil)
    }

    @Test func weakWithNotesOnlyOnTheCandidateAsks() {
        let result = decide(MatchingPDF.handout, notes: false, [Candidate(id: "r", fingerprint: MatchingPDF.original, hasNotesOrDrawings: true)])
        #expect(result?.decision == .ask(joinsData: false))
    }

    @Test func weakWithNotesOnBothSidesAsksToJoin() {
        let result = decide(MatchingPDF.namesOnly, notes: true, [Candidate(id: "r", fingerprint: MatchingPDF.original, hasNotesOrDrawings: true)])
        #expect(result?.decision == .ask(joinsData: true))
    }

    @Test func theBestCandidateIsDecidedAlone() {
        // The identical one wins over the strong one at the same place; its notes do not matter.
        let candidates = [
            Candidate(id: "recompiled", fingerprint: MatchingPDF.recompiled, hasNotesOrDrawings: true),
            Candidate(id: "original", fingerprint: MatchingPDF.original, hasNotesOrDrawings: true),
        ]
        let result = decide(MatchingPDF.read("Optics.pdf", inCloud: true, hash: "h-original", texts: MatchingPDF.texts), notes: true, candidates)
        #expect(result?.id == "original")
        #expect(result?.decision == .attach)
    }

    @Test func derivedNamesAreTheSameForTheSameFileOnly() throws {
        let first = try #require(SyncRecordName.derived(from: MatchingPDF.original))
        #expect(SyncRecordName.derived(from: MatchingPDF.copy) == first)
        #expect(SyncRecordName.derived(from: MatchingPDF.recompiled) != first)
        #expect(SyncRecordName.derived(from: MatchingPDF.namesOnly) == nil)
        #expect(UUID(uuidString: first) != nil)
    }

    @Test func keptFingerprintsAreFullOnes() async {
        let store = SyncStateStore(directory: FileManager.default.temporaryDirectory.appending(path: "SyncMatchingTests-\(UUID().uuidString)"))
        let (full, namesOnly) = (UUID(), UUID())
        await store.saveUnlinkedPDFs([full: MatchingPDF.pdf(MatchingPDF.original), namesOnly: MatchingPDF.pdf(MatchingPDF.namesOnly)], releasedFor: [:])
        #expect(await store.loadUnlinkedPDFs() == [full: MatchingPDF.pdf(MatchingPDF.original)])
        // The account folders are not disturbed by the file.
        #expect(await store.loadState().accounts.isEmpty)
    }
}
