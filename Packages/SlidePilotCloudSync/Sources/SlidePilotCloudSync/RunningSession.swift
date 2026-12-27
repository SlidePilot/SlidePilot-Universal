import Foundation

/// What lives as long as one `CKSyncEngine` session of the transport: starting a session makes
/// one value, ending it drops the value with its tasks.
struct RunningSession {
    enum FetchFailure {
        case network
        case other
    }

    let id: UUID
    let session: any CloudSession
    let accountID: String
    var hasZone = false
    var didRecreateZone = false
    /// Started from no state (the first, or after `refetchAll`): its first finished fetch
    /// brought every record.
    var isFullRefetch: Bool
    /// The engine state the session reported last, written once the events before it reached
    /// the delegate.
    var candidateState: Data?
    /// Operations CKSyncEngine started and has not ended: it pairs every will… event with its
    /// did… event (observed, not documented by Apple).
    var fetchOperations = 0
    var sendOperations = 0
    /// The running send's batch request met a paused status: it sent nothing.
    var sendRefused = false
    /// A failure in the running send; a send that ends without one ends the send failure.
    var sendRoundFailed = false
    var zoneFetchFailed = false
    /// The running fetch fetched the Decks zone without a failure: the only evidence of success
    /// a fetch CKSyncEngine started on its own gives (`didFetchChanges` carries no error).
    var zoneFetchWorked = false
    /// Payloads of saves on their way, by record name, for the saved records' reports.
    var inFlight: [String: Data] = [:]
    var fetchTask: Task<Void, Never>?
    var fetchAgain = false
    /// The failure the zone stage of the transport's own fetch reported.
    var ownFetchFailure: FetchFailure?
    var sendTask: Task<Void, Never>?
    var sendAgain = false
    /// Sends of this session that ended, for `sendNow`.
    var endedSends = 0
    /// `sendNow` calls waiting for `endedSends` to reach their target; all resume when the
    /// session ends, so none waits for a send that hangs past its time limit.
    var sendWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    /// Ends the running fetch or send when the session stays silent too long.
    var watchdog: Task<Void, Never>?

    init(id: UUID, session: any CloudSession, accountID: String, isFullRefetch: Bool) {
        self.id = id
        self.session = session
        self.accountID = accountID
        self.isFullRefetch = isFullRefetch
    }

    /// Fetches and sends in progress, also those CKSyncEngine started on its own.
    var isFetching: Bool { fetchTask != nil || fetchOperations > 0 }
    var isSending: Bool { sendTask != nil || sendOperations > 0 }
    var operations: Int { fetchOperations + sendOperations }

    /// Cancels what the session runs, lets every `sendNow` go on and ends the session.
    func end() {
        fetchTask?.cancel()
        sendTask?.cancel()
        watchdog?.cancel()
        for waiter in sendWaiters { waiter.continuation.resume() }
        session.end()
    }
}
