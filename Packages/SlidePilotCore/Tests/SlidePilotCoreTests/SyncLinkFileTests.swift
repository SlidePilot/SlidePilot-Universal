import Foundation
import Testing
@testable import SlidePilotCore

/// The file of a link as version 2.3 first wrote it: files stored then load as the same link, and
/// a link saved now has the same keys and values.
@Suite
struct SyncLinkFileTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "SyncLinkFile-\(UUID().uuidString)")
    private let store: SyncStateStore
    private let entryID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    init() { store = SyncStateStore(directory: directory) }

    private static let fingerprint = """
        {"algorithm":1,"fileHash":"Talk.pdf","fileName":"Talk.pdf","isContentRead":true,"pageCount":3,\
        "pageHashes":{"allLines":["fdfd549e34216076","d207c03087725cf9","e8cda8cac9927622"],\
        "without70":["fdfd549e34216076","d207c03087725cf9","e8cda8cac9927622"],\
        "without90":["fdfd549e34216076","d207c03087725cf9","e8cda8cac9927622"]},"textHash":"858291a64222b2ff"}
        """

    /// The JSON of a record inside the file, in base 64 as there.
    private func record(_ note: String, revision: String? = nil, ancestors: [String] = []) -> String {
        let ancestorList = ancestors.map { "\"\($0)\"" }.joined(separator: ",")
        let json = """
            {\(revision == nil ? "" : "\"ancestors\":[\(ancestorList)],")"changeDates":{"backgrounds":[],"notes":[],"settings":{}},\
            "drawings":{"format":"relative-strokes","pages":[{"background":"transparent","page":0,\
            "strokes":[{"color":[0.07,0.55,0.82,1],"points":[0.1,0.01,0.5,0.5]}]}]},"fingerprint":\(Self.fingerprint),\
            "formatVersion":1,"lastOpened":1000,"notes":[{"isSeparate":false,"page":0,"text":"\(Data(note.utf8).base64EncodedString())"}],\
            \(revision.map { "\"revision\":\"\($0)\"," } ?? "")"settings":{}}
            """
        return Data(json.utf8).base64EncodedString()
    }

    private var file: String {
        let pdf = #"{"fingerprint":\#(Self.fingerprint),"modified":5000}"#
        return """
            {"apply":{"base":"\(record("base"))","expected":"\(record("second"))","local":"\(record("third"))"},"base":"\(record("base"))",\
            "entryID":"\(entryID.uuidString)","fetchedChangeTag":"tag","fetchedPayload":"\(record("base", revision: "r1", ancestors: ["r0"]))",\
            "formatVersion":1,"isFingerprintDue":true,"isNew":true,"local":"\(record("third"))","missingPayloadFetches":2,"name":"deck",\
            "needsDeletion":false,"needsDeletionMark":false,"needsExpiryCheck":false,"needsSend":true,"ownPDF":\(pdf),"sentOwnPDF":\(pdf),\
            "syncedOwnPDF":\(pdf),"unconfirmed":["\(record("first", revision: "r2", ancestors: ["r1", "r0"]))",\
            "\(record("second", revision: "r3", ancestors: ["r1", "r0"]))"]}
            """
    }

    /// The same link as this version builds it.
    private func link() throws -> SyncLink {
        func deck(_ note: String) -> SyncedDeck {
            SyncedDeck(
                notes: [0: SyncSample.note(note)],
                drawings: [0: SyncedPageDrawing(background: .transparent, slideStrokes: SyncSample.strokes([1]), whiteStrokes: [])],
                lastOpened: SyncSample.time(1)
            )
        }
        func record(_ note: String) -> SyncRecord { SyncSample.record(deck(note)) }
        let payload = try record("base").encoded(lineage: SyncLineage(revision: "r1", ancestors: ["r0"]))
        var link = SyncLink(name: "deck", entryID: entryID, fetched: SyncServerRecord(SyncFetchedRecord(name: "deck", payload: payload, changeTag: "tag")))
        link.base = record("base")
        link.local = record("third")
        let pdf = SyncPDF(fingerprint: SyncSample.fingerprint(), modified: SyncSample.time(5))
        (link.ownPDF, link.syncedOwnPDF, link.sentOwnPDF) = (pdf, pdf, pdf)
        link.unconfirmed = [
            try SyncSentRecord(record: record("first"), lineage: SyncLineage(revision: "r2", ancestors: ["r1", "r0"])),
            try SyncSentRecord(record: record("second"), lineage: SyncLineage(revision: "r3", ancestors: ["r1", "r0"])),
        ]
        link.due = .send
        link.isFingerprintDue = true
        link.isNew = true
        link.missingPayloadFetches = 2
        link.apply = SyncLink.Apply(base: record("base"), local: record("third"), expected: deck("second"))
        return link
    }

    private func write(_ json: String) async throws -> URL {
        await store.saveAccount(SyncAccountState(accountID: "A"))
        let url = directory.appending(path: SyncStateStore.folderName(of: "A")).appending(path: "records")
            .appending(path: SyncStateStore.fileName(of: "deck") + ".json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
        return url
    }

    private func loaded() async -> SyncAccountState? { await store.loadState().accounts.first }

    @Test func aStoredFileLoadsAsTheSameLinkAndIsSavedTheSame() async throws {
        let url = try await write(file)
        let loaded = try #require(await loaded()?.links["deck"])
        #expect(loaded == (try link()))
        #expect(loaded.unconfirmed.map(\.record?.content.notes[0]?.text) == [Data("first".utf8), Data("second".utf8)])

        try FileManager.default.removeItem(at: url)
        #expect(await store.save(loaded, accountID: "A"))
        func object(_ data: Data) throws -> NSDictionary { try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary) }
        #expect(try object(Data(contentsOf: url)) == object(Data(file.utf8)))
    }

    @Test func aSendThatCannotBeReadMakesTheFileDamaged() async throws {
        let sent = record("second", revision: "r3", ancestors: ["r1", "r0"])
        _ = try await write(file.replacingOccurrences(of: sent, with: Data("{}".utf8).base64EncodedString()))
        let account = try #require(await loaded())
        #expect(account.links.byName.isEmpty)
        #expect(account.damagedFiles.count == 1)
    }

    /// Written before sends had a lineage: it can tell nothing.
    @Test func aSendWithoutALineageIsForgotten() async throws {
        let sent = record("first", revision: "r2", ancestors: ["r1", "r0"])
        _ = try await write(file.replacingOccurrences(of: sent, with: record("first")))
        #expect(await loaded()?.links["deck"]?.unconfirmed.map(\.lineage.revision) == ["r3"])
    }
}
