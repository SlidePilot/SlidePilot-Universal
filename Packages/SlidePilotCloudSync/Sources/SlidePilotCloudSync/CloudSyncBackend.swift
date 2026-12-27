import Foundation
import SlidePilotCore

/// What `CloudSyncTransport` needs from CloudKit, as plain values. `CloudKitBackend` is the only
/// implementation that touches CloudKit; tests use a fake. Every method only records intent or
/// reads a value: none waits for a call of the session handler.
public protocol CloudSyncBackend: Sendable {
    /// The iCloud account of the container.
    func accountStatus() async -> CloudAccountStatus
    /// Starts a `CKSyncEngine` for `accountID` from its persisted state (`nil`: a fresh one) that
    /// reports to `handler` with `id`. The session runs until `end()`.
    func makeSession(id: UUID, accountID: String, state: Data?, handler: any CloudSessionHandler) -> any CloudSession
    /// Account changes, network changes and the app becoming active or leaving the front, as
    /// long as the stream is consumed.
    func signals() -> AsyncStream<CloudSignal>
}

/// The account status of the container, the account named by `CloudAccountID`.
public enum CloudAccountStatus: Sendable, Equatable {
    case available(accountID: String)
    /// No iCloud account. CloudKit reports iCloud turned off for the app the same way; its
    /// documentation names no way to tell them apart.
    case noAccount
    /// Parental controls or device management deny iCloud to the app.
    case restricted
    /// Signed in, but not ready for CloudKit (for example, the password must be entered again).
    case temporarilyUnavailable
    /// CloudKit could not tell.
    case couldNotDetermine
    /// Reading the status or the account's user record threw; `isNetwork` when the error says the
    /// network is missing.
    case checkFailed(isNetwork: Bool)
}

public enum CloudSignal: Sendable, Equatable {
    case accountChanged
    case network(isAvailable: Bool)
    case appBecameActive
    /// The app left the front (resigned active, or went to the background).
    case appResignedActive
}

/// One `CKSyncEngine` for one account. Methods never wait for the handler.
public protocol CloudSession: AnyObject, Sendable {
    func add(_ changes: [SyncPendingChange])
    func remove(_ changes: [SyncPendingChange])
    func removeAllPending()
    /// Adds a pending save of the zone `Decks`; saving a zone that exists changes nothing.
    func saveZone()
    /// Fetches now; returns once the handler handled every event of the fetch. A failure throws
    /// `CloudOperationError` where the backend can tell its kind.
    func fetch() async throws
    /// Sends the pending changes now. Failures of single records arrive as events; a send that
    /// failed as a whole throws `CloudOperationError` where the backend can tell its kind.
    func sendPending() async throws
    /// Whether saves, deletions or the zone wait to be sent.
    var hasPendingChanges: Bool { get }
    /// Fetches these records of the zone `Decks` by name, as the server holds them now, with
    /// their payloads; the engine's change token stays as it is. A failure of the request as a
    /// whole throws `CloudOperationError` where the backend can tell its kind.
    func fetchRecords(named names: Set<String>) async throws -> CloudFetchedRecords
    /// Stops the engine without waiting: no event or batch request reaches the handler any more.
    func end()
}

/// Receives what a session's `CKSyncEngine` reports, one call at a time per session.
public protocol CloudSessionHandler: AnyObject, Sendable {
    func session(_ id: UUID, didReport event: CloudSessionEvent) async
    /// The records to send next, for these pending changes in the order the engine holds them;
    /// `nil` when there is nothing to send. Changes that are not to be sent any more are removed
    /// through `CloudSession.remove`.
    func session(_ id: UUID, batchFor pending: [SyncPendingChange]) async -> CloudBatch?
}

/// Records fetched by name: those the server holds, and the names it does not hold any more.
/// A name in neither failed on its own and is fetched again later.
public struct CloudFetchedRecords: Sendable, Equatable {
    public var changed: [SyncFetchedRecord]
    public var missing: [String]

    public init(changed: [SyncFetchedRecord] = [], missing: [String] = []) {
        self.changed = changed
        self.missing = missing
    }
}

public struct CloudBatch: Sendable, Equatable {
    public var saves: [SyncOutgoingRecord]
    public var deletions: [String]

    public init(saves: [SyncOutgoingRecord] = [], deletions: [String] = []) {
        self.saves = saves
        self.deletions = deletions
    }
}

/// A `CKSyncEngine` event of the zone `Decks`, as plain values.
public enum CloudSessionEvent: Sendable, Equatable {
    /// The engine's serialized state.
    case stateUpdate(Data)
    /// The account the engine sees now; `nil` when signed out.
    case accountChange(currentAccountID: String?)
    case willFetch
    /// Records of type `Deck` that changed or were deleted; one event per fetched batch.
    case fetched(changed: [SyncFetchedRecord], deleted: [String])
    /// The fetch of the zone ended, with the failure if it failed.
    case zoneFetchEnded(CloudFailure?)
    case didFetch
    case zoneDeleted(ZoneDeletion)
    case willSend
    case sent(CloudSentChanges)
    case zoneSaveFailed(CloudFailure)
    case didSend
}

public enum ZoneDeletion: Sendable, Equatable {
    /// The user removed the app's data from iCloud in the system settings.
    case purged
    case encryptedDataReset
    /// Deleted in any other way.
    case deleted
}

/// One sent batch of the zone `Decks`.
public struct CloudSentChanges: Sendable, Equatable {
    public struct Saved: Sendable, Equatable {
        public var name: String
        public var changeTag: String

        public init(name: String, changeTag: String) {
            self.name = name
            self.changeTag = changeTag
        }
    }

    public struct Failed: Sendable, Equatable {
        public var name: String
        public var failure: CloudFailure

        public init(name: String, failure: CloudFailure) {
            self.name = name
            self.failure = failure
        }
    }

    public var saved: [Saved]
    public var failedSaves: [Failed]
    public var deleted: [String]
    public var failedDeletes: [Failed]

    public init(saved: [Saved] = [], failedSaves: [Failed] = [], deleted: [String] = [], failedDeletes: [Failed] = []) {
        self.saved = saved
        self.failedSaves = failedSaves
        self.deleted = deleted
        self.failedDeletes = failedDeletes
    }
}

/// A failed fetch of a session, by kind.
public struct CloudOperationError: Error, Sendable, Equatable {
    public var failure: CloudFailure

    public init(_ failure: CloudFailure) {
        self.failure = failure
    }
}

/// Why CloudKit refused a save, a deletion, a zone or a fetch.
public enum CloudFailure: Sendable, Equatable {
    /// The server holds another version of the record: that one (`serverRecordChanged`).
    case conflict(SyncFetchedRecord)
    /// The record does not exist on the server (`unknownItem`).
    case recordMissing
    /// The zone does not exist (`zoneNotFound`).
    case zoneMissing
    /// The user deleted the zone in the system settings (`userDeletedZone`).
    case zonePurged
    /// The user's iCloud storage is full (`quotaExceeded`).
    case quotaExceeded
    /// No network; `CKSyncEngine` keeps the change and tries again on its own.
    case network
    /// An error that `CKSyncEngine` handles on its own, keeping the change.
    case retriedByCloudKit
    /// The account cannot be used right now (`notAuthenticated`, `accountTemporarilyUnavailable`);
    /// `CKSyncEngine` keeps the change, and the account check tells the user why.
    case account
    /// The server refused it for another reason; handled as `other`.
    case refused
    /// Anything else, also an error that may itself come from a lack of network; the transport
    /// keeps the change and tries again later.
    case other

    /// Only a server that was reached fails like this: the network works.
    var isAnswer: Bool {
        switch self {
        case .conflict, .recordMissing, .zoneMissing, .zonePurged, .quotaExceeded, .retriedByCloudKit, .refused: true
        case .network, .account, .other: false
        }
    }
}
