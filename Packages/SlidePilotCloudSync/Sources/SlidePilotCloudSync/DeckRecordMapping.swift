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

    static func failure(_ error: any Error) -> CloudFailure {
        guard let error = error as? CKError else {
            syncLog.notice("Failure without a CloudKit error")
            return .other
        }
        syncLog.notice("CloudKit error code \(error.code.rawValue, privacy: .public)")
        switch error.code {
        case .serverRecordChanged:
            // Apple documents (`CKAsset.fileURL`) that the server record of this error usually
            // comes without its asset: then with an empty payload, which the engine fetches again.
            guard let server = error.serverRecord else { return .other }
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
        case .serverRejectedRequest, .permissionFailure, .limitExceeded, .incompatibleVersion, .constraintViolation, .changeTokenExpired:
            return .refused
        // Among them errors a lack of network can cause (`serverResponseLost`, `internalError`, a
        // `partialFailure` of any cause) and errors of this device.
        default:
            return .other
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
