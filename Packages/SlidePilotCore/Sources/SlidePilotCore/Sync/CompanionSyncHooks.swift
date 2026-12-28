import Foundation

/// Why an entry left the companion store; iCloud sync treats each cause differently (SYNC-02).
public enum CompanionDeletionCause: Sendable, Equatable {
    /// The user deleted the data (SET-07): the record is deleted everywhere.
    case user
    /// Settings-only data expired (SET-03): the record is deleted only if it expired too.
    case expired
    /// The entry gave way to another one that took over its PDF (NOTES-12): the record stays.
    /// `by` is the entry that took the PDF over.
    case replaced(by: UUID)
    /// iCloud deleted the record; this deletion only follows it.
    case sync
}

/// A change in the companion store, reported to iCloud sync.
public enum CompanionChange: Sendable, Equatable {
    case written(UUID)
    case deleted(UUID, cause: CompanionDeletionCause)
    /// The open document that held the entry closed.
    case released(UUID)
    /// The open document has no NOTES-12 decision left about its entry: nothing was offered, the
    /// offer was declined or a takeover did not happen. Sync then decides the entry as any other.
    case orphanSettled(UUID)
}

/// What the store reported about an entry it no longer has, in this run (SYNC-02). Sync treats
/// an entry as gone only with such a report: one merely missing keeps its state (ADR 0025).
enum CompanionGoneReport: Sendable, Equatable {
    /// Deleted, with its cause; for a takeover also an entry that was never stored.
    case deleted(CompanionDeletionCause)
    /// Never stored, and the document that held it let it go.
    case released
}

/// An open document that holds an entry in memory (SYNC-02). While it does, the entry has this
/// one owner: sync reads what it saved and changes the entry only through it, or its next save
/// would put the old content back.
public protocol CompanionEntryOwner: AnyObject, Sendable {
    /// Takes `deck` if the synced content of the entry still is `expected`, and returns once the
    /// result is saved. `false` if the content changed meanwhile, the entry is another one, the
    /// document released it or does not accept `change` now. `.deletion`: another device deleted
    /// the deck's data, and `deck` is what this device had changed and not synced yet.
    func applySynced(
        _ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, includingDrawings: Bool, change: DocumentCompanion.SyncedChange
    ) async -> Bool
    /// Another device deleted the deck's data and this device has nothing of its own left in it:
    /// clears the document's data as a deletion in Stored Document Data does (SET-07), if the
    /// synced content of the entry still is `expected`. `false` if it changed meanwhile, the entry
    /// is another one or the document released it.
    func deleteSynced(entry id: UUID, expected: SyncedDeck, includingDrawings: Bool) async -> Bool
    /// Stores the entry as it is, as declining a NOTES-12 offer does, so the PDF keeps it after
    /// the document closes (a no to a SYNC-04 question). `false` if the entry is another one or
    /// the document released it.
    func storeEntry(_ id: UUID) async -> Bool
}

/// The stored entry and who holds it, for iCloud sync.
struct SyncTarget: Sendable {
    var entry: CompanionEntry
    /// Written by a later app version: its writes are never stored, so it does not sync.
    var isReadOnly: Bool
    var owner: (any CompanionEntryOwner)?
    /// It has a file; else only an open document holds it.
    var isStored = true
    /// `entry` is on disk (`CompanionStore.isWritten`), or was never stored.
    var isWritten = true
}

enum SyncApplyOutcome: Sendable, Equatable {
    case applied
    /// The content differs from the expected one.
    case changed
    /// An open document holds the entry.
    case held
    case missing
}
