import Foundation

/// Why an entry does not sync like the rest (SYNC-08), as the engine reports it per entry.
public enum SyncEntryException: Sendable, Hashable {
    /// It is linked to a record of another iCloud account, and the current one can take it.
    case otherAccount
    /// It is linked to a record of another iCloud account, which holds it back: the current one
    /// could not sync it either.
    case otherAccountCannotSync(SyncEntryBlock)
    /// It waits for the answer to a question (SYNC-04), asked when its PDF is open.
    case waitingForAnswer
    /// Its record was written by a later version of the app; it is never overwritten.
    case recordOfLaterVersion
    /// Its record cannot be read; it is never overwritten.
    case damagedRecord
    /// Both sides changed the notes of a page and they could not be joined (`SyncMergeError`).
    /// The page is an index; `nil` if the merge did not name one.
    case notesNotJoined(page: Int?)
    /// The current account holds the entry back.
    case cannotSync(SyncEntryBlock)
    /// Its record could not be encoded for iCloud. Encoding gives the same result every time, so
    /// only a change of the entry (here or synced from another device) or an update of the app
    /// ends it.
    case notEncodable
    /// Its save keeps failing while others succeed (SYNC-03); the transport keeps trying.
    case notUploadedYet
}

/// Why an entry cannot sync from this device.
public enum SyncEntryBlock: Sendable, Hashable, CaseIterable {
    /// A later version of the app wrote the entry, or its notes in a format this one does not
    /// sync. An update of the app on this device ends it.
    case laterAppVersion
    /// The entry holds data a record cannot hold (a stroke with impossible values, a page
    /// beyond the deck's range, a setting that does not encode).
    case unsupportedData
}

/// The note on an entry's row in Stored Document Data (SYNC-08, SET-07): one table for every
/// entry that does not sync like the rest. Each says what is the case and what helps, or that
/// nothing does yet. Which line of the iCloud section counts the entry comes from here too, so
/// every counted entry has a note. The data on the device is safe in every case; the iCloud
/// section says so, not each row.
public enum SyncEntryNote: Sendable, Hashable {
    /// "Belongs to another iCloud account": Sync with This Account syncs it here.
    case otherAccount
    /// Belongs to another iCloud account and needs a later app version.
    case otherAccountNeedsUpdate
    /// Belongs to another iCloud account and holds data that cannot sync.
    case otherAccountUnsupportedData
    /// SlidePilot asks when the PDF opens.
    case waitingForAnswer
    /// As `waitingForAnswer`, but the PDF is not found: the question comes once it opens again.
    case waitingForAnswerPDFNotFound
    /// A later app version synced or saved it: update the app on this device.
    case needsUpdate
    /// The record in iCloud cannot be read and is kept as it is.
    case damagedRecord
    /// The notes of a page changed on two devices and could not be joined; it syncs again once
    /// they are the same on both, or one of them leaves the page empty. The page is an index.
    case notesNotJoined(page: Int?)
    /// The entry holds data that cannot sync.
    case unsupportedData
    /// It could not be prepared for iCloud; a change of it or an update of the app ends it.
    case notEncodable
    /// Its upload keeps failing; SlidePilot keeps trying.
    case notUploadedYet

    /// What the list offers for the entry, where an action helps.
    public enum Remedy: Sendable, Hashable {
        /// Sync with This Account (`SyncEngine.takeOverOtherAccountEntries`).
        case takeOver
        /// Sync as New Copy (`SyncEngine.syncAsNewCopy`), after a confirmation.
        case syncAsNewCopy
    }

    /// The line of the iCloud section that counts the entry (SYNC-03).
    public enum Line: Sendable, Hashable {
        /// "… belong to another iCloud account", with Sync with This Account.
        case takeOver
        /// "… belong to another iCloud account and are not synced", or with others
        /// "… are not synced right now".
        case otherAccountNotSynced
        /// "… are not synced right now".
        case notSynced
    }

    public init(_ exception: SyncEntryException, isPDFFound: Bool) {
        self = switch exception {
        case .otherAccount: .otherAccount
        case .otherAccountCannotSync(.laterAppVersion): .otherAccountNeedsUpdate
        case .otherAccountCannotSync(.unsupportedData): .otherAccountUnsupportedData
        case .waitingForAnswer: isPDFFound ? .waitingForAnswer : .waitingForAnswerPDFNotFound
        case .recordOfLaterVersion, .cannotSync(.laterAppVersion): .needsUpdate
        case .damagedRecord: .damagedRecord
        case .notesNotJoined(let page): .notesNotJoined(page: page)
        case .cannotSync(.unsupportedData): .unsupportedData
        case .notEncodable: .notEncodable
        case .notUploadedYet: .notUploadedYet
        }
    }

    public var remedy: Remedy? {
        switch self {
        case .otherAccount: .takeOver
        case .damagedRecord: .syncAsNewCopy
        case .otherAccountNeedsUpdate, .otherAccountUnsupportedData, .waitingForAnswer,
             .waitingForAnswerPDFNotFound, .needsUpdate, .notesNotJoined, .unsupportedData, .notEncodable,
             .notUploadedYet: nil
        }
    }

    public var line: Line {
        switch self {
        case .otherAccount: .takeOver
        case .otherAccountNeedsUpdate, .otherAccountUnsupportedData: .otherAccountNotSynced
        case .waitingForAnswer, .waitingForAnswerPDFNotFound, .needsUpdate, .damagedRecord, .notesNotJoined,
             .unsupportedData, .notEncodable, .notUploadedYet: .notSynced
        }
    }
}

extension SyncStatus {
    /// The reasons Settings shows (SYNC-08): `exceptions`, without the takeable entries while
    /// this account cannot take them yet (before its first finished fetch). Their note and
    /// action would promise what does not work; the status row says that sync is still busy.
    public var shownExceptions: [UUID: SyncEntryException] {
        canTakeOver ? exceptions : exceptions.filter { $0.value != .otherAccount && $0.value != .damagedRecord }
    }
}

extension SyncEntryException {
    /// The line of the iCloud section that counts the entry; independent of where its PDF is.
    public var line: SyncEntryNote.Line { SyncEntryNote(self, isPDFFound: true).line }
}
