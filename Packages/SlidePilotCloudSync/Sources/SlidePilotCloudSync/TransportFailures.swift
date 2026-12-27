import Foundation
import SlidePilotCore

/// What failed for the account as a whole, as one value. What is shown (`health`) and how long
/// the next retry waits follow from it.
struct TransportFailures: Equatable {
    /// What failed, for the backoff: it starts over only once each failed kind worked again, so
    /// a fetch that works does not reset the wait of sends that keep failing.
    enum Kind: Hashable {
        case account
        case fetch
        case send
    }

    /// Each failed kind since it last worked: shown counts for `health`; one not shown (a
    /// network failure, records CloudKit retries) only keeps the backoff going.
    private var kinds: [Kind: Bool] = [:]
    /// The last attempt failed for lack of network; ends with the next one the server answered,
    /// also with a failure (`CloudFailure.isAnswer`), or a path change.
    var network = false
    var storageFull = false
    /// Since when a shown failure lasts.
    var since: ContinuousClock.Instant?
    /// Index into the retry delays of the next wait.
    var attempt = 0
    /// A session reported another account (or none) than the account check gave: the next
    /// session starts on the backoff, and only a fetch that worked ends it.
    var accountDisagrees = false
    /// Fetches that timed out in a row: each doubles the next one's limit.
    var fetchTimeouts = 0

    var failedKinds: Set<Kind> { Set(kinds.keys) }

    func isShown(_ kind: Kind) -> Bool { kinds[kind] == true }

    /// `kind` failed and is shown.
    mutating func show(_ kind: Kind) {
        kinds[kind] = true
    }

    /// No longer shown; still failed for the backoff until it worked.
    mutating func stopShowing(_ kind: Kind) {
        if kinds[kind] == true { kinds[kind] = false }
    }

    /// `kind` failed: the backoff goes on.
    mutating func failed(_ kind: Kind) {
        if kinds[kind] == nil { kinds[kind] = false }
    }

    /// `kind` worked: the backoff starts over once nothing that failed is still failing.
    mutating func worked(_ kind: Kind) {
        kinds[kind] = nil
        if kinds.isEmpty { attempt = 0 }
    }

    /// The account went: what its fetches and sends showed ends with it; the backoff goes on.
    mutating func accountLeft() {
        stopShowing(.fetch)
        stopShowing(.send)
        network = false
        accountDisagrees = false
        fetchTimeouts = 0
    }

    /// Something is shown: a failed kind, or deletions refused.
    func isFailing(deletionsFailing: Bool) -> Bool {
        kinds.values.contains(true) || deletionsFailing
    }

    /// The health to show at `now`, and when to look again: a failure is shown as not responding
    /// once it lasted `hintDelay`.
    func health(at now: ContinuousClock.Instant, hintDelay: Duration, deletionsFailing: Bool) -> (SyncTransportHealth, recheckAfter: Duration?) {
        guard isFailing(deletionsFailing: deletionsFailing) else { return (.fine, nil) }
        let elapsed = (since ?? now).duration(to: now)
        return elapsed >= hintDelay ? (.notResponding, nil) : (.retrying, hintDelay - elapsed)
    }

    /// The wait before the next retry, and whether it is a step of the backoff. Storage that is
    /// full alone waits its own delay.
    func wait(retryDelays: [Duration], storageRetryDelay: Duration, deletionsFailing: Bool) -> (Duration, isBackoff: Bool) {
        if storageFull, !isFailing(deletionsFailing: deletionsFailing), !network { return (storageRetryDelay, false) }
        return (retryDelays[min(attempt, retryDelays.count - 1)], true)
    }
}
