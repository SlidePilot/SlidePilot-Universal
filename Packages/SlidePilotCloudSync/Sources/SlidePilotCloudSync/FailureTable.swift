import SlidePilotCore

/// What failed when CloudKit reported a `CloudFailure`.
enum FailureStage: CaseIterable {
    /// A fetch as a whole.
    case fetch
    /// The zone stage of a fetch.
    case zoneFetch
    case zoneSave
    /// A send as a whole: no record is named.
    case send
    case save
    case deletion
}

/// What follows from a failure.
enum FailureReaction: Equatable {
    /// What the retry needs besides its fetch and its send.
    enum Need: Equatable {
        case nothing
        /// The account check tells the user why; if the account is fine, it is tried again and
        /// shown as any other failure.
        case accountCheck
        /// The zone is saved again before the send.
        case zone
        /// The send waits for the retry's fetch: without the server's record it would be refused
        /// again with the same change tag, forever.
        case fetchFirst
        /// A fetch at once, which reports what happened to the zone.
        case fetchNow
    }

    /// Nothing is left to do: there was nothing to fetch or to delete.
    case done
    /// The engine decides what follows, with the server's record or, without one, knowing that
    /// it is gone.
    case engineDecides(SyncFetchedRecord?)
    /// The user removed the app's data from iCloud.
    case dataRemoved
    /// The zone is created and the save sent again at once; a second time in one session it is
    /// tried again on the backoff, so a zone that cannot be created does not loop.
    case newZone
    /// A pause until the network is back, probed on the backoff. `CKSyncEngine` keeps the change.
    case noNetwork
    /// A pause until there is storage again, tried on its own delay.
    case storageFull
    /// `CKSyncEngine` keeps the change and tries again after the wait the server asked for: a
    /// retry of the transport would ignore that wait. Only shown.
    case cloudKitRetries
    /// Shown, and tried again on the backoff.
    case retry(Need = .nothing)
}

/// The one place that decides what follows from a failure of CloudKit (#464): a new failure is a
/// new row, a new stage a new column.
enum FailureTable {
    private struct Row {
        var fetch: FailureReaction
        var zoneFetch: FailureReaction
        var zoneSave: FailureReaction
        var send: FailureReaction
        var save: FailureReaction
        var deletion: FailureReaction
    }

    static func reaction(to failure: CloudFailure, at stage: FailureStage) -> FailureReaction {
        let row = row(for: failure)
        return switch stage {
        case .fetch: row.fetch
        case .zoneFetch: row.zoneFetch
        case .zoneSave: row.zoneSave
        case .send: row.send
        case .save: row.save
        case .deletion: row.deletion
        }
    }

    private static func row(for failure: CloudFailure) -> Row {
        switch failure {
        case .network:
            Row(fetch: .noNetwork, zoneFetch: .noNetwork, zoneSave: .noNetwork,
                send: .noNetwork, save: .noNetwork, deletion: .noNetwork)
        case .quotaExceeded:
            // Fetches and deletions store nothing.
            Row(fetch: .retry(), zoneFetch: .retry(), zoneSave: .storageFull,
                send: .storageFull, save: .storageFull, deletion: .retry())
        case .retriedByCloudKit:
            Row(fetch: .retry(), zoneFetch: .retry(), zoneSave: .cloudKitRetries,
                send: .cloudKitRetries, save: .cloudKitRetries, deletion: .cloudKitRetries)
        case .account:
            Row(fetch: .retry(.accountCheck), zoneFetch: .retry(.accountCheck), zoneSave: .retry(.accountCheck),
                send: .retry(.accountCheck), save: .retry(.accountCheck), deletion: .retry(.accountCheck))
        case .zoneMissing:
            // A zone that does not exist yet holds nothing to fetch.
            Row(fetch: .done, zoneFetch: .done, zoneSave: .retry(),
                send: .retry(.zone), save: .newZone, deletion: .done)
        case .zonePurged:
            Row(fetch: .retry(), zoneFetch: .dataRemoved, zoneSave: .retry(),
                send: .retry(.fetchFirst), save: .retry(.fetchNow), deletion: .done)
        case .conflict(let server):
            Row(fetch: .retry(), zoneFetch: .retry(), zoneSave: .retry(),
                send: .retry(.fetchFirst), save: .engineDecides(server), deletion: .retry())
        case .recordMissing:
            Row(fetch: .retry(), zoneFetch: .retry(), zoneSave: .retry(),
                send: .retry(.fetchFirst), save: .engineDecides(nil), deletion: .done)
        case .refused, .other:
            // A refused save may be a conflict whose server record can't be read: fetched first,
            // so the engine sees the record as the server holds it (a damaged one is then held,
            // SYNC-08). On the backoff, not at once: the fetch makes the engine schedule the save
            // again, and one that keeps being refused would loop every few seconds. Every
            // deletion waits for a fetch anyway.
            Row(fetch: .retry(), zoneFetch: .retry(), zoneSave: .retry(),
                send: .retry(), save: .retry(.fetchFirst), deletion: .retry())
        }
    }
}

extension CloudFailure {
    /// Only a server that was reached fails like this: the network works.
    var isAnswer: Bool {
        switch self {
        case .conflict, .recordMissing, .zoneMissing, .zonePurged, .quotaExceeded, .retriedByCloudKit, .refused: true
        case .network, .account, .other: false
        }
    }
}
