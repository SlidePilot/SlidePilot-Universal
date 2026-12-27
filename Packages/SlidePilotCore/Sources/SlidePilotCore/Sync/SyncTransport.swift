import Foundation

/// Moves sync records between this device and iCloud (SYNC-02, ADR 0025). It only moves data and
/// reports facts; `SyncEngine` decides everything. Shaped so that `CKSyncEngine` fits behind it
/// (#402): the engine names records with pending saves and deletions, the transport asks for a
/// payload when it is ready to send it, and everything it learns arrives as an event.
///
/// The engine calls the transport while it holds its queue, and every delegate call waits for that
/// queue. So no method of a transport may call its delegate before it returned, nor await anything
/// that waits for a delegate call (a send or fetch in progress, `cancelOperations()`): the methods
/// only record intent and return. The transport holds its delegate weakly.
///
/// A transport always ends a fetch with `.fetchFinished`, also one that found nothing, and fetches
/// again whenever it became available (started, sync turned on, the account available again or
/// another one). Entries without a record wait from becoming available until the first
/// `.fetchFinished` after it, and from the first `.fetched` of a fetch until its `.fetchFinished`
/// (ADR 0025, "How a match is carried out"); only `.fetchFinished` ends that wait.
public protocol SyncTransport: AnyObject, Sendable {
    /// Starts reporting to `delegate`, beginning with the current status. Called once per engine;
    /// a new engine on the same transport (after a restart) replaces the delegate.
    func start(delegate: any SyncTransportDelegate) async
    /// `delegate` stopped: if it is still the delegate, no more delegate calls until the next
    /// `start`. A change the transport could not hand over stays pending in its own state (a
    /// fetched change is fetched again).
    func stop(delegate: any SyncTransportDelegate) async
    /// The user's switch. A transport is inactive until `setActive(true)`, and it fetches and
    /// sends only while it is active and has a delegate. Either order of `setActive` and
    /// `start(delegate:)` works.
    func setActive(_ isActive: Bool) async
    /// Adds pending changes for the account. A save asks the delegate for its payload and a
    /// deletion whether it still holds, both when the transport is ready to send them. Adding one
    /// twice is harmless.
    func schedule(_ changes: [SyncPendingChange], accountID: String) async
    /// Fetches these records of the account again, as the server holds them now, and reports
    /// them as `.fetched` (those that are gone as deleted), when it fetches next. Asked for
    /// records whose payload did not arrive (`SyncRecord.decode` of an empty payload).
    func refetch(_ names: Set<String>, accountID: String) async
    /// Fetches every record of the account again, as if this device had never fetched it, and
    /// ends with `.fetchFinished`. Asked when the engine's state of the account is incomplete.
    func refetchAll(accountID: String) async
    /// Sends what is pending now and returns once that send ended, failed or could not start
    /// (sync off, paused, nothing pending). Unlike every other method it waits, and it asks the
    /// delegate for payloads meanwhile: never call it from the engine's queue. The app calls it
    /// before it quits or goes to the background (`SyncService`). A save that waits for a retry
    /// after a failure is not sent early; it goes with that retry or at the next launch.
    func sendNow() async
}

/// Called by the transport, also from other tasks. Every call returns when the engine has stored
/// what it learned, so the transport may then forget it (and persist its own state).
public protocol SyncTransportDelegate: AnyObject, Sendable {
    /// Throws `SyncEngineStopped` if the engine stopped before it stored the event: the transport
    /// keeps it (fetches the change again, keeps the save pending).
    func transport(didReport event: SyncTransportEvent) async throws
    /// The record to save now, built at this moment from the engine's state; `nil` if there is
    /// nothing to send any more, which removes the pending save.
    /// Throws `SyncEngineStopped` if the engine stopped: the save stays pending.
    func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord?
    /// Whether to delete the record now, decided at this moment from the record as last fetched;
    /// `false` removes the pending deletion (`CKSyncEngine` can drop it from its state).
    /// Throws `SyncEngineStopped` if the engine stopped: the deletion stays pending.
    func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool
}

/// The engine stopped before it handled a transport call; the call counts as not made.
public struct SyncEngineStopped: Error, Sendable {
    public init() {}
}

/// The engine handled the event, but could not write all of its state to disk: the event counts
/// as not stored. The transport keeps it (does not persist its own state past it) and delivers
/// it again later, on its usual retry, without telling the user. The engine is still running.
public struct SyncEventNotStored: Error, Sendable {
    public init() {}
}

public enum SyncPendingChange: Sendable, Hashable {
    case save(String)
    case delete(String)
}

/// A record as iCloud holds it.
public struct SyncFetchedRecord: Sendable, Equatable {
    /// Made by the device that created the record: derived from the PDF's file hash
    /// (`SyncRecordName.derived`), or a UUID string for a PDF without one or a taken name.
    public let name: String
    /// `SyncRecord.encoded()`, also of a version this app cannot read.
    public let payload: Data
    /// Opaque; identifies this version of the record on the server (the record's system fields).
    public let changeTag: String

    public init(name: String, payload: Data, changeTag: String) {
        self.name = name
        self.payload = payload
        self.changeTag = changeTag
    }
}

/// A record to save.
public struct SyncOutgoingRecord: Sendable, Equatable {
    public let name: String
    public let payload: Data
    /// The version this one replaces; `nil` for a record that this device never saw on the server.
    /// The server refuses the save if it holds another version.
    public let changeTag: String?

    public init(name: String, payload: Data, changeTag: String?) {
        self.name = name
        self.payload = payload
        self.changeTag = changeTag
    }
}

/// Why sync does not talk to iCloud right now. Local data keeps working in every case.
public enum SyncPauseReason: Sendable, Equatable {
    /// The user's switch in Settings is off.
    case switchedOff
    /// No iCloud account, or iCloud turned off for this app (CloudKit reports both alike).
    case signedOut
    /// Signed in, but the account must be confirmed in the system settings before CloudKit works
    /// (`CKAccountStatus.temporarilyUnavailable`).
    case accountNeedsConfirmation
    /// iCloud is restricted on this device, for example by Screen Time or device management
    /// (`CKAccountStatus.restricted`).
    case restricted
    /// The network path is down, or the last attempt failed for lack of network.
    case noNetwork
    case storageFull
    /// This build cannot sync (no iCloud entitlement).
    case unavailable
    /// The sync state of this account was written by a later app version.
    case needsNewerVersion
    /// The user removed the app's data from iCloud in the system settings. Sync waits until the
    /// app turns it on again; then the entries upload as new records.
    case removedFromICloud
}

/// What the transport knows about the account.
public enum SyncTransportStatus: Sendable, Equatable {
    /// `accountID` is opaque and stable for one iCloud account.
    case available(accountID: String)
    /// `accountID` where the account is still known, as with no network or a full storage.
    case paused(SyncPauseReason, accountID: String?)

    var accountID: String? {
        switch self {
        case .available(let accountID): accountID
        case .paused(_, let accountID): accountID
        }
    }
}

/// Facts from the transport. Those about records name the account they belong to; the engine
/// ignores events of an account that is not the current one any more.
public enum SyncTransportEvent: Sendable, Equatable {
    case status(SyncTransportStatus)
    /// Records that changed or were deleted on the server since the last fetch.
    case fetched(changed: [SyncFetchedRecord], deleted: [String], accountID: String)
    /// A fetch reached the server's current state.
    case fetchFinished(accountID: String)
    /// The fetch that `refetchAll` asked for finished, after its `.fetchFinished`: every record
    /// of the account arrived again. Only that fetch sends it, never one that was on its way
    /// already; a transport that cannot tell them apart never sends it.
    case fullRefetchFinished(accountID: String)
    /// The server saved these records, each with its new change tag.
    case saved([SyncFetchedRecord], accountID: String)
    /// The server refused these saves because it holds another version: that one.
    case saveConflicts([SyncFetchedRecord], accountID: String)
    /// The server refused these saves because the record was deleted there.
    case savedRecordsMissing([String], accountID: String)
    /// The server deleted these records, as this device asked.
    case deleted([String], accountID: String)
    /// The user removed all the app's data from iCloud in the system settings (`CKSyncEngine`
    /// reports the zone as purged).
    case removedFromICloud(accountID: String)
    /// The account's encrypted data was reset: every record is gone.
    case encryptedDataReset(accountID: String)
    /// How the transport's own attempts go (SYNC-03). Only shown: it changes neither what the
    /// engine sends nor what it decides.
    case health(SyncTransportHealth)
    /// The records whose save keeps failing while the account as a whole works, all of them at
    /// once: each replaces the previous set. Only shown, like `health`.
    case recordsFailing(Set<String>, accountID: String)
}

/// Whether the transport's attempts succeed (SYNC-03). Lack of network is a pause of its own
/// (`SyncPauseReason.noNetwork`), never this.
public enum SyncTransportHealth: Sendable, Equatable {
    /// The last attempts succeeded, or nothing failed.
    case fine
    /// An attempt failed, the transport tries again: not up to date, not yet a hint either.
    case retrying
    /// No attempt succeeded for a while (an account check, a fetch, the zone, or one that did not
    /// answer in time); the transport keeps trying and the first success ends it.
    case notResponding
}
