import Foundation
import SlidePilotCore

/// What the transport has to do for the current account: replaced as a whole when the account
/// changes or goes, or its zone is deleted, so nothing of one account reaches another.
struct AccountWork {
    /// What the next retry does, in this order: save the zone, fetch, then send.
    struct NextAttempt: Equatable {
        /// A whole send failed for a missing zone: the zone is saved again, also with no save.
        var savesZone = false
        var fetches = false
        /// Saves that wait for a fetch: a failure the server's record explains would only be
        /// refused again with the same change tag.
        var sendWaits: SendWait?
    }

    enum SendWait: Equatable {
        /// Until the next retry, which fetches.
        case retry
        /// Until the fetch of this generation finished.
        case fetch(generation: Int)
    }

    /// Saves scheduled before the session runs.
    var buffered: [SyncPendingChange] = []
    /// Deletions waiting for a fetch that started after they were scheduled: the generation of
    /// that fetch.
    var awaitingFetch: [String: Int] = [:]
    var retryLater: Set<SyncPendingChange> = []
    /// How often the engine scheduled each save: a save scheduled again while its payload was
    /// asked for is not withdrawn by the answer to the earlier one.
    var saveSchedules: [String: Int] = [:]
    /// Records the engine asked for again by name (`refetch`): fetched after the zone stage of
    /// the running fetch, or of one started for them.
    var refetchNames: Set<String> = []
    /// Saves refused, by the first refusal since their last success.
    var failingRecords: [String: ContinuousClock.Instant] = [:]
    /// Deletions refused: they have no document to show them on, so they count for the account
    /// as a whole.
    var failingDeletions: Set<String> = []
    var next = NextAttempt()
    /// A session started from no state (the first, or after `refetchAll`), and no fetch has
    /// finished since: the next one that does brought every record.
    var isFullRefetch = false
}
