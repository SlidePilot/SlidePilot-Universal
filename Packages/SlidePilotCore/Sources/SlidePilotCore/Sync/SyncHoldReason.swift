import Foundation

/// Why a link waits: nothing of it is sent or applied until the reason is gone.
enum SyncHoldReason: Sendable, Equatable {
    /// The record is of a later format version, or damaged.
    case unreadableRecord(isLaterVersion: Bool)
    /// The notes of a page could not be joined; `nil` if the merge did not name one.
    case cannotMerge(page: Int?)
    /// The entry is of a later companion version, or holds data a record cannot hold.
    case cannotSync(SyncEntryBlock)
    /// The record (or the deletion mark) could not be encoded; deterministic, so only a change
    /// of the content or an update of the app ends it.
    case notEncodable
    /// The record's payload did not arrive (its asset was missing when it was fetched): it is
    /// fetched again. No note: nothing for the user to do, and never Sync as New Copy.
    case notDownloaded

    /// What Stored Document Data says about an entry held for this reason (SYNC-08), in the
    /// current account or in another one; `nil` for no note.
    func exception(inCurrentAccount: Bool) -> SyncEntryException? {
        guard inCurrentAccount else {
            if case .cannotSync(let block) = self { return .otherAccountCannotSync(block) }
            // Taking it over decides it anew in the current account.
            return .otherAccount
        }
        return switch self {
        case .unreadableRecord(let isLaterVersion): isLaterVersion ? .recordOfLaterVersion : .damagedRecord
        case .cannotMerge(let page): .notesNotJoined(page: page)
        case .cannotSync(let block): .cannotSync(block)
        case .notEncodable: .notEncodable
        case .notDownloaded: nil
        }
    }

    /// Why a deletion of this device waits (SYNC-03); `nil` if the iCloud section says nothing.
    var deletionHold: SyncDeletionHold? {
        switch self {
        case .unreadableRecord(let isLaterVersion): isLaterVersion ? .recordOfLaterVersion : .damagedRecord
        case .cannotMerge: .notesNotJoined
        case .notEncodable: .notEncodable
        // An entry's own reason; a deletion has no entry.
        case .cannotSync: nil
        // Fetched again; nothing to say yet.
        case .notDownloaded: nil
        }
    }

    /// `cannotMerge` with the page a failed merge names (`SyncMergeError`).
    static func notMerged(_ error: any Error) -> SyncHoldReason {
        if case .notesNotJoined(let page)? = error as? SyncMergeError, page >= 0 { return .cannotMerge(page: page) }
        return .cannotMerge(page: nil)
    }
}
