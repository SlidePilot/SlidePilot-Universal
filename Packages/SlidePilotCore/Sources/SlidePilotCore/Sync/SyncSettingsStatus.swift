import Foundation

/// What the iCloud section in Settings shows (SYNC-03): one pure mapping from the engine's
/// `SyncStatus`, so every state has exactly one text and the app only turns the cases into
/// localized strings.
public struct SyncSettingsStatus: Sendable, Equatable {
    /// The status row: exactly one of these.
    public enum Message: Sendable, Equatable {
        case upToDate
        case syncing
        /// iCloud does not answer; SlidePilot keeps trying and nothing is paused.
        case retrying
        case paused(Pause)
    }

    /// Why sync is paused, as the user reads it. Every paused text also says that the data on
    /// this device is safe.
    public enum Pause: Sendable, Equatable, CaseIterable {
        case signedOut
        case accountNeedsConfirmation
        case restricted
        case noNetwork
        case storageFull
        /// The user removed the app's data from iCloud; sync waits until they turn it on again
        /// (ADR 0025, rule 8).
        case removedFromICloud
        /// A later app version synced with this account; only an update helps.
        case needsNewerVersion
        /// This build does not sync. A build that syncs never reports it; the text is the
        /// build's own line, so it is true wherever it shows.
        case unavailable
    }

    /// Deletions of this device that have not reached the other devices yet, by why they wait
    /// (SYNC-03): one line each, apart from the documents.
    public struct HeldDeletions: Sendable, Equatable {
        public var hold: SyncDeletionHold
        public var count: Int

        public init(hold: SyncDeletionHold, count: Int) {
            self.hold = hold
            self.count = count
        }
    }

    /// The extra line below the status, only when documents do not sync.
    public enum NotSynced: Sendable, Equatable {
        /// All of them were synced with another iCloud account (ADR 0025, "Switch to another
        /// account").
        case otherAccount(Int)
        /// Some wait for an answer (SYNC-04), are held back or belong to another account. Each has
        /// a note in Stored Document Data (`SyncEntryNote`).
        case documents(Int)
    }

    /// Documents of another iCloud account that this one can take (SYNC-08): the line "belong to
    /// another iCloud account" with Sync with This Account next to it. Its count is the count of
    /// the once-question. Only while the action works: before, the status row gives the reason.
    public struct TakeOver: Sendable, Equatable {
        public var count: Int

        public init(count: Int) {
            self.count = count
        }
    }

    public var message: Message
    /// The other documents that do not sync; never those of `takeOver`.
    public var notSynced: NotSynced?
    public var takeOver: TakeOver?
    /// In the order of `SyncDeletionHold.allCases`; empty while sync is off or paused.
    public var heldDeletions: [HeldDeletions] = []

    /// A given state, for previews and snapshots.
    public init(message: Message, notSynced: NotSynced? = nil, takeOver: TakeOver? = nil, heldDeletions: [HeldDeletions] = []) {
        self.message = message
        self.notSynced = notSynced
        self.takeOver = takeOver
        self.heldDeletions = heldDeletions
    }

    /// `nil` (the engine has not reported yet) reads as syncing: the engine is starting.
    public init(_ status: SyncStatus?) {
        guard let status else {
            self.message = .syncing
            self.notSynced = nil
            self.takeOver = nil
            return
        }
        self.message = Self.message(for: status.state)
        heldDeletions = SyncDeletionHold.allCases.compactMap { hold in
            status.heldDeletions[hold].flatMap { $0 > 0 ? HeldDeletions(hold: hold, count: $0) : nil }
        }
        // Counted from the entries' reasons, so every counted entry has a note in Stored Document
        // Data (`SyncEntryNote`). Empty while sync is off or paused: the status row says why.
        var counts: [SyncEntryNote.Line: Int] = [:]
        for exception in status.shownExceptions.values { counts[exception.line, default: 0] += 1 }
        let takeable = counts[.takeOver] ?? 0
        let otherAccount = counts[.otherAccountNotSynced] ?? 0
        let rest = otherAccount + (counts[.notSynced] ?? 0)
        takeOver = takeable > 0 ? TakeOver(count: takeable) : nil
        if rest == 0 {
            self.notSynced = nil
        } else if rest == otherAccount, takeable == 0 {
            self.notSynced = .otherAccount(rest)
        } else {
            // Next to the line of `takeOver`, documents it cannot take are counted here.
            self.notSynced = .documents(rest)
        }
    }

    /// Only after the data was removed from iCloud does sync need the user to turn it on again.
    public var offersTurnOnAgain: Bool { message == .paused(.removedFromICloud) }

    private static func message(for state: SyncStatus.State) -> Message {
        switch state {
        case .upToDate: .upToDate
        case .syncing: .syncing
        case .notResponding: .retrying
        case .paused(let reason):
            switch reason {
            // The row shows only while the switch is on; this is the moment before the engine
            // took the new value.
            case .switchedOff: .syncing
            case .signedOut: .paused(.signedOut)
            case .accountNeedsConfirmation: .paused(.accountNeedsConfirmation)
            case .restricted: .paused(.restricted)
            case .noNetwork: .paused(.noNetwork)
            case .storageFull: .paused(.storageFull)
            case .removedFromICloud: .paused(.removedFromICloud)
            case .needsNewerVersion: .paused(.needsNewerVersion)
            case .unavailable: .paused(.unavailable)
            }
        }
    }
}

/// Whether Settings offers the iCloud switch (SYNC-03).
public enum SyncSettingsAvailability: Sendable, Equatable {
    /// The switch and the status.
    case available
    /// The free Mac download (ADR 0011) does not sync (#405, decided on 2026-12-23).
    case notInFreeDownload
    /// Any other build without the iCloud container, such as Debug.
    case notInThisBuild
    /// A build that syncs, but the companion store or the sync state could not be opened at
    /// launch: only a new launch tries again.
    case couldNotStart

    /// - Parameters:
    ///   - hasEngine: the app created the sync engine (it has a companion store).
    ///   - transportSyncs: the transport talks to iCloud or the debug folder, not the
    ///     unavailable one; for a build without an engine, whether it would.
    ///   - isFreeDownload: the build is the free Mac download.
    public init(hasEngine: Bool, transportSyncs: Bool, isFreeDownload: Bool) {
        if hasEngine && transportSyncs {
            self = .available
        } else if transportSyncs && !isFreeDownload {
            self = .couldNotStart
        } else if isFreeDownload {
            self = .notInFreeDownload
        } else {
            self = .notInThisBuild
        }
    }
}
