import Foundation

/// What the Settings row of iCloud sync shows (SYNC-02, #402).
public struct SyncStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case upToDate
        case syncing
        /// iCloud has not answered for a while (`SyncTransportHealth.notResponding`); sync keeps
        /// trying and is not paused (ADR 0025, "Status").
        case notResponding
        case paused(SyncPauseReason)
    }

    public var state: State
    /// Entries that do not sync like the rest, for Stored Document Data (SYNC-08). Empty while
    /// sync is off or paused as a whole: that reason concerns every entry.
    public var exceptions: [UUID: SyncEntryException] = [:]
    /// The number of entries of another iCloud account when the user is to be asked once whether
    /// they sync with this account (SYNC-08); 0 when no question is due. Entries this account
    /// could not take (held as data a record cannot hold) do not count.
    public var otherAccountQuestionCount = 0
    /// The current iCloud account, opaque: an answer to the question or a takeover names it, so
    /// it never applies to another account signed in meanwhile.
    public var accountID: String?
    /// The entries of another account that the current one could take (SYNC-08): those of
    /// `otherAccountEntryIDs` that hold only data a record can hold (`SyncEngine.isTakeable`).
    public var takeableEntryIDs: Set<UUID> = []
    /// Entries that were synced with another iCloud account, or released for one by a takeover,
    /// and do not sync with this one: deleting one deletes it on this device only (SET-07), as
    /// its account is not signed in here.
    public var otherAccountEntryIDs: Set<UUID> = []
    /// Entries of the current account whose record is damaged and that Sync as New Copy can
    /// release now (`SyncEngine.syncAsNewCopy`); empty while the account cannot decide.
    public var newCopyEntryIDs: Set<UUID> = []
    /// Whether `SyncEngine.takeOverOtherAccountEntries` works now: sync on and not paused, and a
    /// fetch finished since sync became able to run.
    public var canTakeOver = false
    /// Deletions of this device that did not reach iCloud and wait (SYNC-03): their entries are
    /// gone, so they have no row in Stored Document Data. Counted by why they wait.
    public var heldDeletions: [SyncDeletionHold: Int] = [:]
    /// Entries whose deletion sends a deletion mark that removes their synced data on the other
    /// devices (SET-07): linked to a record iCloud may hold, in the current account, or in any
    /// account while none is signed in. Deleting any other entry deletes it on this device only.
    public var markedOnDeletionEntryIDs: Set<UUID> = []

    public init(state: State) {
        self.state = state
    }

    init(
        state: State, exceptions: [UUID: SyncEntryException], otherAccountQuestionCount: Int, accountID: String?,
        takeableEntryIDs: Set<UUID>, otherAccountEntryIDs: Set<UUID>, newCopyEntryIDs: Set<UUID>, canTakeOver: Bool,
        heldDeletions: [SyncDeletionHold: Int], markedOnDeletionEntryIDs: Set<UUID>
    ) {
        self.state = state
        self.exceptions = exceptions
        self.otherAccountQuestionCount = otherAccountQuestionCount
        self.accountID = accountID
        self.takeableEntryIDs = takeableEntryIDs
        self.otherAccountEntryIDs = otherAccountEntryIDs
        self.newCopyEntryIDs = newCopyEntryIDs
        self.canTakeOver = canTakeOver
        self.heldDeletions = heldDeletions
        self.markedOnDeletionEntryIDs = markedOnDeletionEntryIDs
    }
}

/// Why a deletion of this device waits before it reaches the other devices (SYNC-03).
public enum SyncDeletionHold: Sendable, Hashable, CaseIterable {
    /// A later version of the app saved the record; this one never overwrites it.
    case recordOfLaterVersion
    /// The record in iCloud cannot be read; it is left as it is.
    case damagedRecord
    /// Another device changed the notes of a page the deletion removes; they could not be joined.
    case notesNotJoined
    /// The deletion could not be encoded for iCloud.
    case notEncodable
}
