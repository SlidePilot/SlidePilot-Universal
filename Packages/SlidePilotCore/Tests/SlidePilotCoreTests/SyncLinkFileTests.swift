import Foundation
import Testing
@testable import SlidePilotCore

/// The file of a link: each content is in it once (the shape is pinned here), and files of test
/// versions before the first release still load as the same link.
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

    /// As version 1 wrote it.
    private var oldFile: String {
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

    /// The same link in the current version: base, local side and apply share the payloads that
    /// hold their content, and the three PDFs are one.
    private var file: String {
        """
        {"apply":{"base":0,"expected":2,"local":3},"base":0,"due":"send","entryID":"\(entryID.uuidString)",\
        "fetched":{"changeTag":"tag","payload":0},"formatVersion":2,"isFingerprintDue":true,"isNew":true,"local":3,\
        "missingPayloadFetches":2,"name":"deck","ownPDF":0,"payloads":["\(record("base", revision: "r1", ancestors: ["r0"]))",\
        "\(record("first", revision: "r2", ancestors: ["r1", "r0"]))","\(record("second", revision: "r3", ancestors: ["r1", "r0"]))",\
        "\(record("third"))"],"pdfs":[{"fingerprint":\(Self.fingerprint),"modified":5000}],"sentOwnPDF":0,"syncedOwnPDF":0,\
        "unconfirmed":[1,2]}
        """
    }

    private func object(_ data: Data) throws -> NSDictionary { try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary) }

    /// The file `link` is saved in, and the link it loads as.
    private func saved(_ link: SyncLink) async throws -> (file: NSDictionary, loaded: SyncLink?) {
        await store.saveAccount(SyncAccountState(accountID: "A"))
        #expect(await store.save(link, accountID: "A"))
        let url = directory.appending(path: SyncStateStore.folderName(of: "A")).appending(path: "records")
            .appending(path: SyncStateStore.fileName(of: "deck") + ".json")
        return (try object(Data(contentsOf: url)), await loaded()?.links["deck"])
    }

    @Test(arguments: [false, true]) func aStoredFileLoadsAsTheSameLinkAndIsSavedInTheCurrentVersion(isOld: Bool) async throws {
        _ = try await write(isOld ? oldFile : file)
        let loaded = try #require(await loaded()?.links["deck"])
        #expect(loaded == (try link()))
        #expect(loaded.unconfirmed.map(\.record.content.notes[0]?.text) == [Data("first".utf8), Data("second".utf8)])

        let (stored, again) = try await saved(loaded)
        #expect(stored == (try object(Data(file.utf8))))
        #expect(again == loaded)
    }

    /// The usual state of every deck: iCloud, the base and this device hold the same.
    @Test func aSyncedDeckIsStoredOnce() async throws {
        var link = try link()
        (link.local, link.apply, link.unconfirmed, link.due) = (link.base, nil, [], nil)
        let (stored, loaded) = try await saved(link)
        #expect((stored["payloads"] as? [String])?.count == 1)
        #expect((stored["pdfs"] as? [Any])?.count == 1)
        #expect(loaded == link)
    }

    /// A setting that only passes through this version is in the fetched record alone. Shared, a
    /// later version that knows it would take it for one this device held and removed, and would
    /// remove it in iCloud too.
    @Test func aRecordWithASettingThatPassesThroughIsNotShared() async throws {
        let json = String(decoding: try link().fetched!.record.payload, as: UTF8.self)
            .replacingOccurrences(of: #""revision":"r1","settings":{}"#, with: #""revision":"r1","settings":{"laterSetting":true}"#)
        let fetched = SyncServerRecord(SyncFetchedRecord(name: "deck", payload: Data(json.utf8), changeTag: "tag"))
        guard case .record(let record) = fetched.decoding else { Issue.record("unreadable"); return }
        #expect(!record.passThrough.isEmpty)
        var link = SyncLink(name: "deck", entryID: entryID, fetched: fetched)
        link.base = record
        link.local = record
        let (stored, loaded) = try await saved(link)
        #expect(loaded == link)
        #expect((stored["fetched"] as? [String: Any])?["payload"] as? Int == 0)
        #expect(stored["base"] as? Int == 1 && stored["local"] as? Int == 1)
        let payloads = try #require(stored["payloads"] as? [String]).map { String(decoding: Data(base64Encoded: $0)!, as: UTF8.self) }
        #expect(payloads.map { $0.contains("laterSetting") } == [true, false])
    }

    /// Damaged, not downloaded, or of a later version: kept byte for byte.
    @Test(arguments: ["", "{}", #"{"formatVersion":9,"new":1}"#]) func anUnreadablePayloadIsKeptAsItIs(payload: String) async throws {
        var link = try link()
        link.fetched = SyncServerRecord(SyncFetchedRecord(name: "deck", payload: Data(payload.utf8), changeTag: "tag"))
        #expect(try await saved(link).loaded == link)
    }

    @Test(arguments: [#""base":0"#, #""local":3"#, #""payload":0"#, #""ownPDF":0"#, #""expected":2"#])
    func aFileThatNamesAMissingPartIsDamaged(part: String) async throws {
        let index = try #require(part.last)
        for other in ["9", "-1"] {
            _ = try await write(file.replacingOccurrences(of: part, with: part.replacingOccurrences(of: ":\(index)", with: ":\(other)")))
            let account = try #require(await loaded())
            #expect(account.links.byName.isEmpty && account.damagedFiles.count == 1, "\(part) as \(other)")
        }
    }

    @Test func aFileOfALaterVersionIsLeftAlone() async throws {
        let url = try await write(file.replacingOccurrences(of: #""formatVersion":2,"isF"#, with: #""formatVersion":3,"isF"#))
        let before = try Data(contentsOf: url)
        let account = try #require(await loaded())
        #expect(account.links.byName.isEmpty && account.damagedFiles.isEmpty && account.laterVersionFiles.count == 1)
        await store.removeDamagedLinkFiles(account.laterVersionFiles, accountID: "A")
        #expect(try Data(contentsOf: url) == before)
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
        _ = try await write(oldFile.replacingOccurrences(of: sent, with: record("first")))
        #expect(await loaded()?.links["deck"]?.unconfirmed.map(\.lineage.revision) == ["r3"])
    }
}
