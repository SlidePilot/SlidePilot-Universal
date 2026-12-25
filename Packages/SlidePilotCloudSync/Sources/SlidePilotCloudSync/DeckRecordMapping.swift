import CloudKit
import Foundation
import SlidePilotCore

/// The CloudKit schema of sync (ADR 0025, docs/release.md) and the pure translation between
/// `CKRecord` and the sync records of `SlidePilotCore`.
enum DeckRecordMapping {
    static let zoneName = "Decks"
    static let recordType: CKRecord.RecordType = "Deck"
    /// The sync record's payload (`SyncRecord.encoded()`) as an asset: drawings can exceed the
    /// record size limit.
    static let payloadField: CKRecord.FieldKey = "payload"

    static var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName) }

    static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// A fetched or server record. An asset that is missing or cannot be read gives empty payload
    /// data: never a dropped record and never a deletion; the engine holds it.
    static func fetchedRecord(_ record: CKRecord) -> SyncFetchedRecord {
        SyncFetchedRecord(name: record.recordID.recordName, payload: payload(of: record) ?? Data(), changeTag: changeTag(of: record))
    }

    /// The payload, or nil when the asset is missing or cannot be read.
    static func payload(of record: CKRecord) -> Data? {
        let asset = record[payloadField] as? CKAsset
        return asset?.fileURL.flatMap { try? Data(contentsOf: $0) }
    }

    /// The record's system fields, base64: identifies this version on the server.
    static func changeTag(of record: CKRecord) -> String {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData.base64EncodedString()
    }

    /// The record rebuilt from a change tag, with its system fields only.
    static func record(fromChangeTag changeTag: String) -> CKRecord? {
        guard let data = Data(base64Encoded: changeTag), let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    /// The record to save, with the payload written to `assetURL`. With a change tag the record
    /// carries those system fields, so the server refuses it when it holds another version;
    /// without one it is new, which the server refuses when the record exists. A change tag that
    /// cannot be read also gives a new record: the server then reports the conflict.
    static func record(for outgoing: SyncOutgoingRecord, assetURL: URL) throws -> CKRecord {
        try outgoing.payload.write(to: assetURL, options: .atomic)
        let id = recordID(outgoing.name)
        let record: CKRecord = if let changeTag = outgoing.changeTag, let known = Self.record(fromChangeTag: changeTag),
                                  known.recordID == id, known.recordType == recordType {
            known
        } else {
            CKRecord(recordType: recordType, recordID: id)
        }
        record[payloadField] = CKAsset(fileURL: assetURL)
        return record
    }

    /// A refused save as the adapter sees it first: a conflict whose server record came without
    /// its asset still needs that record fetched.
    enum SaveFailure: Equatable {
        case failure(CloudFailure)
        case conflictWithoutPayload(CKRecord.ID)
    }

    /// A conflict is reported only with the server record's real payload. Apple documents
    /// (`CKAsset.fileURL`) that CloudKit does not download the assets of the server record of a
    /// `serverRecordChanged` error, so its `fileURL` is usually nil: the adapter fetches it.
    static func saveFailure(_ error: any Error) -> SaveFailure {
        guard let ckError = error as? CKError, ckError.code == .serverRecordChanged else { return .failure(failure(error)) }
        guard let server = ckError.serverRecord else { return .failure(.other) }
        guard payload(of: server) != nil else { return .conflictWithoutPayload(server.recordID) }
        return .failure(.conflict(fetchedRecord(server)))
    }

    /// The conflict once the server record was fetched again; nil when the fetch did not return it.
    /// Never an empty payload: a record that still has none, or a failed fetch, keeps the save
    /// pending for a retry (`.other`, also for a network error, because CKSyncEngine has already
    /// dropped the refused change and only the transport's retry sends it again).
    static func conflict(afterFetching result: Result<CKRecord, any Error>?) -> CloudFailure {
        switch result {
        case .success(let record):
            guard payload(of: record) != nil else { return .other }
            return .conflict(fetchedRecord(record))
        case .failure(let error):
            return (error as? CKError)?.code == .unknownItem ? .recordMissing : .other
        case nil:
            return .other
        }
    }

    static func failure(_ error: any Error) -> CloudFailure {
        guard let error = error as? CKError else {
            syncLog.notice("Failure without a CloudKit error")
            return .other
        }
        syncLog.notice("CloudKit error code \(error.code.rawValue, privacy: .public)")
        switch error.code {
        case .serverRecordChanged:
            guard let server = error.serverRecord, payload(of: server) != nil else { return .other }
            return .conflict(fetchedRecord(server))
        case .unknownItem:
            return .recordMissing
        case .zoneNotFound:
            return .zoneMissing
        case .userDeletedZone:
            return .zonePurged
        case .quotaExceeded:
            return .quotaExceeded
        case .networkFailure, .networkUnavailable:
            return .network
        // The errors CKSyncEngine documents as handled on its own: it keeps the change.
        case .notAuthenticated, .accountTemporarilyUnavailable:
            return .account
        case .requestRateLimited, .serviceUnavailable, .zoneBusy:
            return .retriedByCloudKit
        default:
            return .other
        }
    }

    /// Fetched records whose asset did not arrive: the adapter fetches them once more by ID.
    static func recordsNeedingPayload(_ records: [CKRecord]) -> [CKRecord.ID] {
        records.filter { payload(of: $0) == nil }.map(\.recordID)
    }

    /// The fetched records, each without a payload replaced by its version fetched again if that
    /// one has it. Otherwise it stays as it came (an empty payload, which the engine holds as not
    /// downloaded and asks for again): never dropped.
    static func completing(_ records: [CKRecord], with fetched: [CKRecord.ID: Result<CKRecord, any Error>]) -> [SyncFetchedRecord] {
        records.map { record in
            guard payload(of: record) == nil, case .success(let again)? = fetched[record.recordID], again.recordID == record.recordID,
                  payload(of: again) != nil else { return fetchedRecord(record) }
            return fetchedRecord(again)
        }
    }

    /// Records fetched by name: a record that does not exist is missing; one that failed
    /// otherwise is neither, so it is asked for again.
    static func fetchedRecords(_ results: [CKRecord.ID: Result<CKRecord, any Error>]) -> CloudFetchedRecords {
        var fetched = CloudFetchedRecords()
        for (id, result) in results.sorted(by: { $0.key.recordName < $1.key.recordName }) {
            switch result {
            case .success(let record):
                fetched.changed.append(fetchedRecord(record))
            case .failure(let error):
                if (error as? CKError)?.code == .unknownItem { fetched.missing.append(id.recordName) }
            }
        }
        return fetched
    }

    static func zoneDeletion(_ reason: CKDatabase.DatabaseChange.Deletion.Reason) -> ZoneDeletion {
        switch reason {
        case .purged: .purged
        case .encryptedDataReset: .encryptedDataReset
        case .deleted: .deleted
        @unknown default: .deleted
        }
    }
}
