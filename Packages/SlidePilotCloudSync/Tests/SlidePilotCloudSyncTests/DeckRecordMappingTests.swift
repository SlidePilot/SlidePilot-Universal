import CloudKit
import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// The translation between CKRecord and the sync records; a CKRecord needs no container.
@Suite struct DeckRecordMappingTests {
    let folder: URL

    init() throws {
        folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func assetURL() -> URL { folder.appending(path: UUID().uuidString) }

    @Test func payloadGoesIntoAnAssetAndBack() throws {
        let outgoing = SyncOutgoingRecord(name: "8C2D", payload: Data("payload".utf8), changeTag: nil)
        let record = try DeckRecordMapping.record(for: outgoing, assetURL: assetURL())
        #expect(record.recordType == "Deck")
        #expect(record.recordID == CKRecord.ID(recordName: "8C2D", zoneID: CKRecordZone.ID(zoneName: "Decks", ownerName: CKCurrentUserDefaultName)))
        #expect(record.allKeys() == ["payload"])
        let fetched = DeckRecordMapping.fetchedRecord(record)
        #expect(fetched.name == "8C2D")
        #expect(fetched.payload == Data("payload".utf8))
        #expect(!fetched.changeTag.isEmpty)
    }

    @Test func changeTagCarriesTheSystemFields() throws {
        let original = CKRecord(recordType: "Deck", recordID: DeckRecordMapping.recordID("R1"))
        let tag = DeckRecordMapping.changeTag(of: original)
        let rebuilt = try #require(DeckRecordMapping.record(fromChangeTag: tag))
        #expect(rebuilt.recordID == original.recordID)
        #expect(rebuilt.recordType == "Deck")
        #expect(DeckRecordMapping.changeTag(of: rebuilt) == tag)

        // A save with the change tag sends that version, so the server can refuse another one.
        let outgoing = SyncOutgoingRecord(name: "R1", payload: Data("p".utf8), changeTag: tag)
        let record = try DeckRecordMapping.record(for: outgoing, assetURL: assetURL())
        #expect(record.recordID == original.recordID)
        #expect(record.creationDate == original.creationDate)
    }

    @Test func unreadableOrForeignChangeTagMakesANewRecord() throws {
        let other = DeckRecordMapping.changeTag(of: CKRecord(recordType: "Deck", recordID: DeckRecordMapping.recordID("other")))
        for tag in ["not base64!", Data("junk".utf8).base64EncodedString(), other] {
            let outgoing = SyncOutgoingRecord(name: "R1", payload: Data("p".utf8), changeTag: tag)
            let record = try DeckRecordMapping.record(for: outgoing, assetURL: assetURL())
            #expect(record.recordID.recordName == "R1")
        }
        #expect(DeckRecordMapping.record(fromChangeTag: "not base64!") == nil)
    }

    @Test func recordWithoutAssetHasEmptyPayload() throws {
        let record = CKRecord(recordType: "Deck", recordID: DeckRecordMapping.recordID("R1"))
        #expect(DeckRecordMapping.fetchedRecord(record).payload.isEmpty)

        // An asset whose file is gone: still the record, with empty payload, never dropped.
        let url = assetURL()
        let withAsset = try DeckRecordMapping.record(for: SyncOutgoingRecord(name: "R2", payload: Data("p".utf8), changeTag: nil), assetURL: url)
        try FileManager.default.removeItem(at: url)
        let fetched = DeckRecordMapping.fetchedRecord(withAsset)
        #expect(fetched.name == "R2")
        #expect(fetched.payload.isEmpty)
    }

    @Test func conflictIsReportedOnlyWithTheServerPayload() throws {
        let url = assetURL()
        let server = try DeckRecordMapping.record(for: SyncOutgoingRecord(name: "S", payload: Data("server".utf8), changeTag: nil), assetURL: url)
        let conflict = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        #expect(DeckRecordMapping.saveFailure(conflict) == .failure(.conflict(DeckRecordMapping.fetchedRecord(server))))
        #expect(DeckRecordMapping.saveFailure(CKError(.unknownItem)) == .failure(.recordMissing))

        // As CloudKit delivers it: the server record's asset was not downloaded.
        let withoutAsset = CKRecord(recordType: DeckRecordMapping.recordType, recordID: DeckRecordMapping.recordID("S"))
        let bare = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: withoutAsset])
        #expect(DeckRecordMapping.saveFailure(bare) == .conflictWithoutPayload(withoutAsset.recordID))
        #expect(DeckRecordMapping.failure(bare) == .other)

        #expect(DeckRecordMapping.conflict(afterFetching: .success(server)) == .conflict(DeckRecordMapping.fetchedRecord(server)))
        #expect(DeckRecordMapping.conflict(afterFetching: .success(withoutAsset)) == .other)
        #expect(DeckRecordMapping.conflict(afterFetching: .failure(CKError(.unknownItem))) == .recordMissing)
        #expect(DeckRecordMapping.conflict(afterFetching: .failure(CKError(.networkFailure))) == .other)
        #expect(DeckRecordMapping.conflict(afterFetching: nil) == .other)
    }

    @Test func fetchedRecordsWithoutPayloadTakeTheirFetchedAgainVersion() throws {
        let full = try DeckRecordMapping.record(for: SyncOutgoingRecord(name: "A", payload: Data("a".utf8), changeTag: nil), assetURL: assetURL())
        let bareA = CKRecord(recordType: DeckRecordMapping.recordType, recordID: DeckRecordMapping.recordID("A"))
        let bareB = CKRecord(recordType: DeckRecordMapping.recordType, recordID: DeckRecordMapping.recordID("B"))
        let bareC = CKRecord(recordType: DeckRecordMapping.recordType, recordID: DeckRecordMapping.recordID("C"))
        let withPayload = try DeckRecordMapping.record(for: SyncOutgoingRecord(name: "D", payload: Data("d".utf8), changeTag: nil), assetURL: assetURL())

        #expect(DeckRecordMapping.recordsNeedingPayload([bareA, withPayload, bareB]) == [bareA.recordID, bareB.recordID])
        let completed = DeckRecordMapping.completing([bareA, bareB, bareC, withPayload], with: [
            bareA.recordID: .success(full),
            // Still without its asset, or not fetched: delivered as it came, with an empty payload.
            bareB.recordID: .success(bareB),
            bareC.recordID: .failure(CKError(.networkFailure)),
        ])
        #expect(completed.map(\.name) == ["A", "B", "C", "D"])
        #expect(completed.map(\.payload) == [Data("a".utf8), Data(), Data(), Data("d".utf8)])
    }

    @Test func recordsFetchedByNameAreChangedOrMissing() throws {
        let full = try DeckRecordMapping.record(for: SyncOutgoingRecord(name: "A", payload: Data("a".utf8), changeTag: nil), assetURL: assetURL())
        let fetched = DeckRecordMapping.fetchedRecords([
            full.recordID: .success(full),
            DeckRecordMapping.recordID("gone"): .failure(CKError(.unknownItem)),
            DeckRecordMapping.recordID("later"): .failure(CKError(.networkFailure)),
        ])
        #expect(fetched == CloudFetchedRecords(changed: [DeckRecordMapping.fetchedRecord(full)], missing: ["gone"]))
    }

    @Test func errorsMapToFailures() throws {
        let server = try DeckRecordMapping.record(for: SyncOutgoingRecord(name: "S", payload: Data("server".utf8), changeTag: nil), assetURL: assetURL())
        let conflict = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        #expect(DeckRecordMapping.failure(conflict) == .conflict(DeckRecordMapping.fetchedRecord(server)))
        #expect(DeckRecordMapping.failure(CKError(.serverRecordChanged)) == .other)
        #expect(DeckRecordMapping.failure(CKError(.unknownItem)) == .recordMissing)
        #expect(DeckRecordMapping.failure(CKError(.zoneNotFound)) == .zoneMissing)
        #expect(DeckRecordMapping.failure(CKError(.userDeletedZone)) == .zonePurged)
        #expect(DeckRecordMapping.failure(CKError(.quotaExceeded)) == .quotaExceeded)
        #expect(DeckRecordMapping.failure(CKError(.networkUnavailable)) == .network)
        #expect(DeckRecordMapping.failure(CKError(.networkFailure)) == .network)
        // The account is checked again; the rest CloudKit retries itself.
        #expect(DeckRecordMapping.failure(CKError(.notAuthenticated)) == .account)
        #expect(DeckRecordMapping.failure(CKError(.accountTemporarilyUnavailable)) == .account)
        for code in [CKError.Code.requestRateLimited, .serviceUnavailable, .zoneBusy] {
            #expect(DeckRecordMapping.failure(CKError(code)) == .retriedByCloudKit)
        }
        #expect(DeckRecordMapping.failure(CKError(.invalidArguments)) == .other)
        #expect(DeckRecordMapping.failure(CocoaError(.fileNoSuchFile)) == .other)
    }

    @Test func zoneDeletionReasons() {
        #expect(DeckRecordMapping.zoneDeletion(.purged) == .purged)
        #expect(DeckRecordMapping.zoneDeletion(.encryptedDataReset) == .encryptedDataReset)
        #expect(DeckRecordMapping.zoneDeletion(.deleted) == .deleted)
    }

    @Test func accountIDIsAnOpaqueStableHash() {
        let id = CloudAccountID.make(userRecordName: "_abc123")
        #expect(id == CloudAccountID.make(userRecordName: "_abc123"))
        #expect(id != CloudAccountID.make(userRecordName: "_abc124"))
        #expect(id.count == 64)
        #expect(!id.contains("abc123"))
    }
}
