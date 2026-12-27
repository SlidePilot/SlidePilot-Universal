import Foundation
import OSLog
import SlidePilotCore
import Synchronization

/// Sync's log (D7): kinds and counts only. Never record names (they derive from file hashes),
/// file names, text, payload sizes or account identifiers.
let syncLog = Logger(subsystem: "SlidePilot", category: "Sync")

/// The CloudKit transport of iCloud sync (ADR 0025): translates between `CKSyncEngine`, behind
/// `CloudSyncBackend`, and `SyncEngine`. It decides what to report and what to keep pending; the
/// backend only moves values.
///
/// - Every method of `SyncTransport` only records intent and returns; delegate calls happen in
///   tasks of the transport (the protocol's rule).
/// - A delegate call that throws (`SyncEngineStopped`) counts as not delivered: the session ends
///   and no engine state from that event on is persisted, so the next `start` creates the
///   session from the last persisted state, fetches the change again and keeps the save pending.
///   An event the engine could not store (`SyncEventNotStored`) is handled the same way, except
///   that the transport starts that new session itself, on the backoff.
/// - The engine state is persisted only where it cannot run ahead of what the delegate stored:
///   at once outside a fetch or send, else after the next delivered event or when the fetch or
///   send ends.
/// - Every failure is tried again on a backoff, and becomes a hint once nothing succeeded for
///   `Options.hintDelay` (ADR 0025, "Status"): `.health(.notResponding)` for the account as a
///   whole, `.recordsFailing` for single records. A fetch or send that does not answer in time
///   ends its session; an ended session reports nothing any more, so a late answer is never
///   applied.
public actor CloudSyncTransport: SyncTransport, CloudSessionHandler {
    public struct Options: Sendable {
        /// The waits before trying again after a failure, one after another; the last one repeats.
        /// The first again once every kind that failed (account check, fetch, send) worked and no
        /// record waits for a retry. Also tried when the app becomes active, at most once per
        /// `activationFetchInterval`; an activation never starts the waits over.
        public var retryDelays: [Duration]
        /// How long a full iCloud storage waits before the transport tries again (also when the
        /// app becomes active, as for `retryDelays`).
        public var storageRetryDelay: Duration
        /// After this long without a success since the first failure, a failure is shown.
        public var hintDelay: Duration
        /// The account check counts as failed when it does not answer within this time.
        public var accountCheckLimit: Duration
        /// A fetch counts as failed when its session reports nothing for this long. CKSyncEngine
        /// reports nothing while one page downloads, and a page's size is not known before, so the
        /// limit doubles with each fetch that timed out in a row, across sessions, until one
        /// works (up to 8 times): a large record still arrives on a slow line, after some tries.
        public var fetchLimit: Duration
        /// A send counts as failed when its session reports nothing for this long. CKSyncEngine
        /// reports nothing while a batch uploads, so a batch larger than `sendLimit` allows at
        /// `minimumBytesPerSecond` gets the time it needs at that speed.
        public var sendLimit: Duration
        /// The slowest line the time limits allow for: 8000 bytes per second (64 kbit/s).
        public var minimumBytesPerSecond: Int
        /// At most this many records per sent batch, and at most about this many payload bytes:
        /// small enough that a slow uplink sends a batch within `sendLimit` (4 MiB in 10 min
        /// needs about 0.06 Mbit/s). A larger record goes alone.
        public var batchLimit: Int
        public var batchBytes: Int
        /// The app becoming active fetches, or retries what failed, unless a fetch or retry started
        /// less than this long ago.
        public var activationFetchInterval: Duration
        /// Without pushes (their registration failed), the app fetches this often while active.
        public var pushFallbackInterval: Duration
        /// How long an account CloudKit confirmed for a batch counts for the check before it goes
        /// out, unless an account change was signalled meanwhile (`confirmAccount`).
        public var accountConfirmationReuse: Duration
        public var sleep: @Sendable (Duration) async throws -> Void
        public var now: @Sendable () -> ContinuousClock.Instant

        public init(
            retryDelays: [Duration] = [.seconds(15), .seconds(30), .seconds(60), .seconds(120), .seconds(300), .seconds(600)],
            storageRetryDelay: Duration = .seconds(600),
            hintDelay: Duration = .seconds(60),
            accountCheckLimit: Duration = .seconds(30),
            fetchLimit: Duration = .seconds(120),
            sendLimit: Duration = .seconds(600),
            minimumBytesPerSecond: Int = 8_000,
            batchLimit: Int = 100, batchBytes: Int = 4 << 20,
            activationFetchInterval: Duration = .seconds(30),
            pushFallbackInterval: Duration = .seconds(300),
            accountConfirmationReuse: Duration = .seconds(5),
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
        ) {
            self.retryDelays = retryDelays.isEmpty ? [.seconds(600)] : retryDelays
            self.storageRetryDelay = storageRetryDelay
            self.hintDelay = hintDelay
            self.accountCheckLimit = accountCheckLimit
            self.fetchLimit = fetchLimit
            self.sendLimit = sendLimit
            self.minimumBytesPerSecond = max(1, minimumBytesPerSecond)
            self.batchLimit = batchLimit
            self.batchBytes = batchBytes
            self.activationFetchInterval = activationFetchInterval
            self.pushFallbackInterval = pushFallbackInterval
            self.accountConfirmationReuse = accountConfirmationReuse
            self.sleep = sleep
            self.now = now
        }
    }

    private enum Command: Sendable {
        /// Reads the account, reports the status, starts or ends the session. `force` reports the
        /// status also when it did not change.
        case refresh(force: Bool)
        case retry
        /// Shows failures that are now old enough.
        case checkHints
        /// The app became active: retries what failed, or checks the account.
        case activation
        /// The fetch when the app becomes active: queued after that activation's refresh or
        /// retry, so it never runs before an account change is noticed.
        case activationFetch
    }

    /// What an account check tells, read the same way for a refresh and for a request.
    private enum AccountCheck {
        case account(String)
        case unusable(SyncPauseReason)
        case noNetwork
        /// The check told nothing.
        case unknown

        init(_ status: CloudAccountStatus?) {
            switch status {
            case .available(let id)?: self = .account(id)
            case .noAccount?: self = .unusable(.signedOut)
            case .temporarilyUnavailable?: self = .unusable(.accountNeedsConfirmation)
            case .restricted?: self = .unusable(.restricted)
            case .checkFailed(isNetwork: true)?: self = .noNetwork
            case nil, .couldNotDetermine?, .checkFailed(isNetwork: false)?: self = .unknown
            }
        }
    }

    /// What `confirmAccount` found for a session's account.
    private enum AccountConfirmation {
        /// The cached status and CloudKit both report the session's account.
        case confirmed
        case sessionEnded
        /// The cached status is not available for the session's account (a pause), or the check
        /// found no network, which the refresh it queued shows as one.
        case paused
        /// The account check told nothing.
        case unknown
        /// CloudKit reports another account or none; a refresh is queued.
        case differs
    }

    private struct Running {
        let id: UUID
        let session: any CloudSession
        let accountID: String
        var hasZone = false
        var didRecreateZone = false
        /// Started from no state (`refetchAll`): its first finished fetch ends the request.
        var isFullRefetch: Bool
    }

    private enum FetchFailure {
        case network
        case other
    }

    private enum SendOutcome {
        case sent
        case cancelled
        case failed(CloudFailure)
    }

    /// What failed, for the backoff: it starts over only once each failed kind worked again, so
    /// a fetch that works does not reset the wait of sends that keep failing.
    private enum Kind {
        case account
        case fetch
        case send
    }

    private let backend: any CloudSyncBackend
    private let store: TransportStateStore
    private let options: Options

    private weak var delegate: (any SyncTransportDelegate)?
    /// Starts inactive: no CloudKit call until `setActive(true)`, and none without a delegate.
    private var isActive = false
    /// Commands run one after another, so status reports keep their order. Hints (health and
    /// failing records) are also updated from session callbacks; `updateHints` keeps their order.
    private let commands: AsyncStream<Command>
    private let commandSink: AsyncStream<Command>.Continuation
    private var worker: Task<Void, Never>?
    private var listener: Task<Void, Never>?

    /// The account of the last available account status; `nil` while there is none.
    private var accountID: String?
    private var reported: SyncTransportStatus?
    private var isNetworkAvailable = true
    /// The last attempt failed for lack of network; ends with the next success or a path change.
    private var networkFailed = false
    private var isStorageFull = false
    /// Raised by every account change the engine reports, so a refresh that was suspended
    /// meanwhile does not start a session for the old account.
    private var accountChanges = 0
    /// Account changes the system signalled (`CKAccountChanged`).
    private var accountSignals = 0
    /// The last account CloudKit confirmed, for `confirmAccount(…reusing:)`.
    private var lastConfirmation: (sessionID: UUID, accountID: String, at: ContinuousClock.Instant, signals: Int)?
    /// A session reported another account (or none) than the account check gave: the next
    /// session starts on the backoff, and only a fetch that worked ends it.
    private var accountDisagrees = false

    // Failures of the account as a whole (shown as `.health`).
    /// The account check failed, did not answer, or could not tell.
    private var accountCheckFailing = false
    /// The last fetch failed or did not answer in time.
    private var fetchFailing = false
    /// The zone could not be saved, or a send did not answer in time.
    private var sendFailing = false
    /// A failure in the running send; a send that ends without one ends `sendFailing`.
    private var sendRoundFailed = false
    private var failingSince: ContinuousClock.Instant?
    private var health = SyncTransportHealth.fine
    /// Saves refused, by the first refusal since their last success.
    private var failingRecords: [String: ContinuousClock.Instant] = [:]
    private var reportedFailingRecords: Set<String> = []
    /// One call delivers hints at a time: session callbacks, the send task and the command worker
    /// all update them, and two deliveries in flight could reach the engine out of order.
    private var isUpdatingHints = false
    private var hintsNeedUpdate = false
    /// Deletions refused: they have no document to show them on, so they count for the account
    /// as a whole.
    private var failingDeletions: Set<String> = []
    private var failingRecordsAccount: String?
    private var hintTask: Task<Void, Never>?
    private var hintDue: ContinuousClock.Instant?
    /// Index into `Options.retryDelays` of the next wait.
    private var retryAttempt = 0
    /// The kinds that failed since they last worked.
    private var failedKinds: Set<Kind> = []

    private var running: Running?
    private var candidateState: Data?
    /// Engine states the delegate stored but the disk refused, by account: written with the next
    /// write or session event, and a new session of the account starts from them.
    private var unwrittenStates: [String: Data] = [:]
    /// Accounts whose next session starts from no state; also on disk, in case it cannot be written.
    private var fullRefetchAccounts: Set<String> = []
    /// A session ended before its state was persisted: what was added to it since may be lost,
    /// so the next available status is reported also when it did not change, which makes the
    /// engine schedule everything that waits again.
    private var needsReschedule = false
    /// Fetches and sends in progress, between their will and did events (also those
    /// CKSyncEngine starts on its own).
    /// Operations CKSyncEngine started and has not ended: it pairs every will… event with its
    /// did… event (observed, not documented by Apple). A session that ends resets them.
    private var fetchOperations = 0
    private var sendOperations = 0
    private var operations: Int { fetchOperations + sendOperations }
    /// The running send's batch request met a paused status: it sent nothing.
    private var sendRefused = false
    private var zoneFetchFailed = false
    /// The running fetch fetched the Decks zone without a failure: the only evidence of success
    /// a fetch CKSyncEngine started on its own gives (`didFetchChanges` carries no error).
    private var zoneFetchWorked = false
    /// Fetches that timed out in a row: each doubles the next one's limit.
    private var fetchTimeouts = 0
    /// Payloads of saves on their way, by record name, for the saved records' reports.
    private var inFlight: [String: Data] = [:]

    // Intents of the current account.
    /// Saves scheduled before the session runs.
    private var buffered: [SyncPendingChange] = []
    /// Deletions waiting for a fetch that started after they were scheduled: the generation of
    /// that fetch.
    private var awaitingFetch: [String: Int] = [:]
    private var retryLater: Set<SyncPendingChange> = []
    /// How often the engine scheduled each save: a save scheduled again while its payload was
    /// asked for is not withdrawn by the answer to the earlier one.
    private var saveSchedules: [String: Int] = [:]
    private var needsFetchRetry = false
    /// A whole send failed for a missing zone: the retry saves it again, also with no save.
    private var zoneNeedsSave = false
    /// A failure the server's record explains: the retry fetches, and sends after that fetch.
    private var fetchBeforeSend = false
    /// The fetch generation the retry's send waits for.
    private var sendAfterFetch: Int?
    /// Names the engine scheduled while an available status was delivered; nil outside one.
    private var scheduledDuringReport: Set<String>?

    /// Records the engine asked for again by name (`refetch`): fetched after the zone stage of
    /// the running fetch, or of one started for them.
    private var refetchNames: Set<String> = []
    /// When the last fetch or retry of this transport started, for the rate of activations.
    private var lastAttemptStart: ContinuousClock.Instant?
    /// The user removed the app's data from iCloud: nothing is fetched on activation until the
    /// engine turns sync on again (`setActive(true)`), which is the user's answer.
    private var isRemovedFromICloud = false
    /// The app is in front. From the launch on: its first activation can come before the
    /// transport listens.
    private var isAppActive = true
    /// The registration for pushes failed: CKSyncEngine hears of no change of another device.
    private var lacksPushes = false
    /// Fetches every `pushFallbackInterval` while the app is active and pushes are missing.
    private var pushFallback: Task<Void, Never>?

    private var fetchGeneration = 0
    private var fetchTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var sendAgain = false
    /// Sends of the running session that ended, for `sendNow`.
    private var endedSends = 0
    /// `sendNow` calls waiting for `endedSends` to reach their target; all resume when the
    /// session ends, so none waits for a send that hangs past its time limit.
    private var sendWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var fetchAgain = false
    private var ownFetchFailure: FetchFailure?
    private var retryTask: Task<Void, Never>?
    /// An activation that came too early for a retry: it comes again when the interval ends.
    private var lateActivation: Task<Void, Never>?
    /// Ends the running fetch or send when its session stays silent too long.
    private var watchdog: Task<Void, Never>?
    private var watchdogGeneration = 0

    /// The transport starts inactive; the engine turns it on with `setActive(_:)`, before or
    /// after `start(delegate:)`.
    /// - Parameter folder: Where the transport keeps its state; one subfolder per account.
    public init(backend: any CloudSyncBackend, folder: URL, options: Options = Options()) {
        self.init(backend: backend, store: TransportStateStore(folder: folder), options: options)
    }

    init(backend: any CloudSyncBackend, store: TransportStateStore, options: Options) {
        self.backend = backend
        self.store = store
        self.options = options
        (commands, commandSink) = AsyncStream.makeStream()
    }

    deinit {
        worker?.cancel()
        listener?.cancel()
        fetchTask?.cancel()
        sendTask?.cancel()
        retryTask?.cancel()
        lateActivation?.cancel()
        hintTask?.cancel()
        watchdog?.cancel()
        pushFallback?.cancel()
        commandSink.finish()
        running?.session.end()
    }

    // MARK: - SyncTransport

    public func start(delegate: any SyncTransportDelegate) async {
        if self.delegate !== delegate {
            // A new delegate knows none of these: they are delivered to it again.
            health = .fine
            reportedFailingRecords = []
        }
        self.delegate = delegate
        if worker == nil {
            let commands = commands
            worker = Task { [weak self] in
                for await command in commands {
                    guard let self else { return }
                    await self.process(command)
                }
            }
            let signals = backend.signals()
            listener = Task { [weak self] in
                for await signal in signals {
                    guard let self else { return }
                    await self.handle(signal)
                }
            }
        }
        commandSink.yield(.refresh(force: true))
    }

    public func stop(delegate stopped: any SyncTransportDelegate) async {
        guard let delegate, delegate === stopped else { return }
        self.delegate = nil
        endSession()
        // A delegate that starts later knows none of these: they are delivered to it again.
        health = .fine
        reportedFailingRecords = []
    }

    public func setActive(_ isActive: Bool) async {
        let wasActive = self.isActive
        self.isActive = isActive
        if isActive { isRemovedFromICloud = false }
        if isActive, wasActive {
            // Turned on again without having been off (after the app's data was removed from
            // iCloud): the status does not change, so fetch here, as after any activation.
            requestFetch()
        }
        if !isActive {
            endSession()
            retryTask?.cancel()
            retryTask = nil
            lateActivation?.cancel()
            lateActivation = nil
            // Here, not only when the worker sees the switch off: a quick off and on while it
            // waits for an account check would keep the failures.
            clearFailures()
        }
        updatePushFallback()
        // Without a delegate, `start(delegate:)` reports the first status.
        if delegate != nil { commandSink.yield(.refresh(force: false)) }
    }

    public func schedule(_ changes: [SyncPendingChange], accountID: String) async {
        guard isActive, accountID == self.accountID else { return }
        var hasDeletion = false
        for change in changes {
            retryLater.remove(change)
            switch change {
            case .save(let name), .delete(let name): scheduledDuringReport?.insert(name)
            }
            switch change {
            case .save(let name):
                saveSchedules[name, default: 0] += 1
                // The engine's newer intent: a deletion that still waits for a fetch would
                // replace this save in CKSyncEngine once added, and the save would be lost.
                awaitingFetch[name] = nil
                retryLater.remove(.delete(name))
                if failingDeletions.remove(name) != nil { commandSink.yield(.checkHints) }
                if running != nil {
                    addSaves([change])
                } else if !buffered.contains(change) {
                    buffered.append(change)
                }
            case .delete(let name):
                // The newer intent: a save waiting for a retry would replace the deletion in
                // CKSyncEngine and then be withdrawn, and the deletion would wait for nothing.
                retryLater.remove(.save(name))
                if failingRecords.removeValue(forKey: name) != nil { commandSink.yield(.checkHints) }
                // Deleted only after a fetch, so the engine decides with the record as it is now.
                awaitingFetch[name] = fetchGeneration + 1
                hasDeletion = true
            }
        }
        if hasDeletion { requestFetch() }
    }

    public func refetch(_ names: Set<String>, accountID: String) async {
        guard accountID == self.accountID, !names.isEmpty else { return }
        refetchNames.formUnion(names)
        // A running fetch asks for them after its zone stage. A record that comes without its
        // payload again is asked for again by the engine, within its limit.
        fetchOnActivation(checksInterval: false)
    }

    public func refetchAll(accountID: String) async {
        guard accountID == self.accountID else { return }
        syncLog.notice("Full refetch requested")
        fullRefetchAccounts.insert(accountID)
        if !store.setNeedsFullRefetch(true, accountID: accountID) { syncLog.error("Full refetch flag not written") }
        // Also without the flag on disk (it may not be written), a relaunch must not resume from
        // the old change token: the state goes too. The fresh session writes its own.
        store.removeEngineState(accountID: accountID)
        unwrittenStates[accountID] = nil
        refetchNames = []
        guard let running, running.accountID == accountID else { return }
        // The change token goes with the session's state: a new session starts from none and
        // fetches everything. Ending it reports the status again, so the engine schedules what
        // waits into the new one.
        endSession()
        commandSink.yield(.refresh(force: false))
    }

    public func sendNow() async {
        guard isActive, delegate != nil, let current = running, case .available(let id)? = reported, id == current.accountID else { return }
        // A send that runs may have started before the latest changes: one more after it.
        let wasSending = sendTask != nil
        if wasSending {
            sendAgain = true
        } else {
            guard current.session.hasPendingChanges else { return }
            requestSend()
        }
        guard sendTask != nil, running?.id == current.id else { return }
        let target = endedSends + (wasSending ? 2 : 1)
        await withCheckedContinuation { sendWaiters.append((target, $0)) }
    }

    /// Resumes the `sendNow` calls whose sends ended; all of them when `all` (the session ended).
    private func resumeSendWaiters(all: Bool = false) {
        let due = sendWaiters.filter { all || $0.target <= endedSends }
        sendWaiters.removeAll { all || $0.target <= endedSends }
        for waiter in due { waiter.continuation.resume() }
    }

    /// Whether the app's registration for pushes worked. Without pushes CKSyncEngine hears of
    /// no change of another device: the app then fetches every `pushFallbackInterval` while it is
    /// active, until a later registration works.
    public func pushRegistration(succeeded: Bool) {
        lacksPushes = !succeeded
        updatePushFallback()
    }

    /// Runs only while it could fetch: active, switched on and an account available (not
    /// signed out or paused).
    private func updatePushFallback() {
        let isAvailable = if case .available? = reported { true } else { false }
        guard lacksPushes, isAppActive, isActive, isAvailable else {
            pushFallback?.cancel()
            pushFallback = nil
            return
        }
        guard pushFallback == nil else { return }
        let sleep = options.sleep
        let interval = options.pushFallbackInterval
        pushFallback = Task { [weak self] in
            while true {
                do {
                    try await sleep(interval)
                } catch {
                    return
                }
                guard await self?.pushFallbackFired() == true else { return }
            }
        }
    }

    /// The same as the app becoming active, with its rules (the account first, then the fetch);
    /// `false` once the fallback was stopped.
    private func pushFallbackFired() -> Bool {
        guard !Task.isCancelled else { return false }
        commandSink.yield(.activation)
        return true
    }

    // MARK: - Commands and signals

    private func process(_ command: Command) async {
        switch command {
        case .refresh(let force): await refresh(force: force)
        case .retry: await retryNow()
        case .checkHints: await updateHints()
        case .activation: await activated()
        case .activationFetch: fetchOnActivation()
        }
    }

    private func handle(_ signal: CloudSignal) {
        switch signal {
        case .accountChanged:
            accountSignals += 1
            lastConfirmation = nil
            commandSink.yield(.refresh(force: false))
        case .network(let isAvailable):
            isNetworkAvailable = isAvailable
            // The path tells nothing about the next attempt: that one shows whether it works.
            networkFailed = false
            commandSink.yield(.refresh(force: false))
        case .appBecameActive:
            isAppActive = true
            updatePushFallback()
            commandSink.yield(.activation)
        case .appResignedActive:
            isAppActive = false
            updatePushFallback()
        }
    }

    /// No fetch or retry started within `activationFetchInterval`.
    private var isActivationAttemptDue: Bool {
        guard let lastAttemptStart else { return true }
        return lastAttemptStart.duration(to: options.now()) >= options.activationFetchInterval
    }

    /// The app became active: what failed is tried again before its backoff ends, but at most once
    /// per `activationFetchInterval`, and the backoff goes on where it was. Then the activation
    /// fetch, queued after this, so it runs once an account change is noticed.
    private func activated() async {
        guard isActive, delegate != nil else { return }
        guard hasSomethingToRetry else {
            await refresh(force: false)
            commandSink.yield(.activationFetch)
            return
        }
        guard !isRemovedFromICloud else { return }
        guard isActivationAttemptDue else {
            activateAgainWhenDue()
            return
        }
        // The account first, as without a failure. Without a session the retry's own refresh
        // checks it: a refresh here could start a session the backoff waits for.
        if running != nil { await refresh(force: false) }
        let fetches = fetchGeneration
        await retryNow()
        // The retry was this activation's attempt: its fetch, unless the retry started one.
        if fetchGeneration == fetches { fetchOnActivation(checksInterval: false) }
    }

    private func activateAgainWhenDue() {
        guard lateActivation == nil, let lastAttemptStart else { return }
        let wait = options.activationFetchInterval - lastAttemptStart.duration(to: options.now())
        let sleep = options.sleep
        lateActivation = Task { [weak self] in
            do {
                try await sleep(wait)
            } catch {
                return
            }
            await self?.lateActivationFired()
        }
    }

    private func lateActivationFired() {
        guard !Task.isCancelled else { return }
        lateActivation = nil
        commandSink.yield(.activation)
    }

    /// CKSyncEngine fetches on push notifications, which can be late or missing: the app becoming
    /// active catches up, at most once per `activationFetchInterval`. Not during a pause this
    /// transport knows: switched off, no session, a paused status, or a removal from iCloud the
    /// user has not answered. The engine's own pauses are not known here: a sync state of a later
    /// app version (`needsNewerVersion`), and a removal from iCloud noted in an earlier run. There
    /// an activation still fetches, and the engine keeps what it cannot use yet.
    private func fetchOnActivation(checksInterval: Bool = true) {
        guard isActive, delegate != nil, let running, case .available(let id)? = reported, id == running.accountID,
              !isRemovedFromICloud, fetchTask == nil, !checksInterval || isActivationAttemptDue else { return }
        requestFetch()
    }

    private var hasSomethingToRetry: Bool {
        isStorageFull || networkFailed || isFailing || !retryLater.isEmpty || !failingRecords.isEmpty || needsFetchRetry
            || retryTask != nil
    }

    private func refresh(force: Bool) async {
        guard delegate != nil else { return }
        guard isActive else {
            endSession()
            clearFailures()
            await report(.paused(.switchedOff, accountID: accountID ?? store.lastAccountID), force: force)
            await updateHints()
            return
        }
        let changes = accountChanges
        let check = AccountCheck(await checkAccount())
        // A command queued meanwhile handles a change of the switch or the delegate.
        guard isActive, delegate != nil else { return }
        let knownAccount = accountID ?? store.lastAccountID
        switch check {
        case .account(let id):
            if accountDisagrees, running == nil, !force, accountID == id {
                // The check and the engine disagree: a new session at once would only end again.
                accountCheckFailing = true
                // The status is still told: an earlier pause (no network, say) is over.
                guard await report(availableStatus(id), force: false) else { return }
                await noteFailure(of: .account)
                return
            }
            if let running, running.accountID != id { endSession() }
            if accountID != id { switchAccount(to: id) }
            // After the switch: another account than before starts with no disagreement.
            if !accountDisagrees {
                accountCheckFailing = false
                worked(.account)
            }
            store.setLastAccountID(id)
            let wasAvailable = if case .available = reported { true } else { false }
            let current = availableStatus(id)
            guard await report(current, force: force) else { return }
            await updateHints()
            guard isActive, delegate != nil, accountID == id, accountChanges == changes else { return }
            if running == nil {
                startSession(accountID: id)
                // A session that ended while the status was delivered may have taken changes
                // with it: the engine schedules them again into this one.
                if needsReschedule, case .available = current {
                    await report(current, force: false)
                }
            } else if !wasAvailable, case .available = current {
                // Back from a pause: catch up with what changed meanwhile, and send what waited.
                requestFetch()
                requestSend()
            }
        case .unusable(let reason):
            await accountUnusable(reason, force: force)
        case .noNetwork:
            // A running session keeps its account.
            accountCheckFailing = false
            networkFailed = true
            scheduleRetry(after: .account)
            await report(.paused(.noNetwork, accountID: knownAccount), force: force)
            await updateHints()
        case .unknown:
            if !isNetworkAvailable {
                accountCheckFailing = false
                await report(.paused(.noNetwork, accountID: knownAccount), force: force)
                await updateHints()
                return
            }
            // Nothing is known: the last status stays (before the first one the engine shows
            // that it is syncing) and a running session keeps its account.
            accountCheckFailing = true
            await noteFailure(of: .account)
        }
    }

    private func accountUnusable(_ reason: SyncPauseReason, force: Bool) async {
        accountCheckFailing = false
        worked(.account)
        leaveAccount()
        await report(.paused(reason, accountID: nil), force: force)
        await updateHints()
    }

    /// The account status, or `nil` when the check did not answer within the limit. An abandoned
    /// check is not awaited, so the commands after it are not blocked.
    private func checkAccount() async -> CloudAccountStatus? {
        let backend = backend
        let sleep = options.sleep
        let limit = options.accountCheckLimit
        let answer = FirstAnswer<CloudAccountStatus?>()
        return await withCheckedContinuation { continuation in
            answer.wait(with: continuation)
            let timer = Task {
                do {
                    try await sleep(limit)
                } catch {
                    return
                }
                answer.give(nil)
            }
            Task {
                answer.give(await backend.accountStatus())
                timer.cancel()
            }
        }
    }

    private func availableStatus(_ id: String) -> SyncTransportStatus {
        if !isNetworkAvailable || networkFailed { return .paused(.noNetwork, accountID: id) }
        if isStorageFull { return .paused(.storageFull, accountID: id) }
        return .available(accountID: id)
    }

    @discardableResult
    private func report(_ status: SyncTransportStatus, force: Bool) async -> Bool {
        let isAvailable = if case .available = status { true } else { false }
        guard force || status != reported || (needsReschedule && isAvailable) else { return true }
        reported = status
        updatePushFallback()
        // The engine schedules everything that waits while it handles an available status.
        // Cleared before, so a session that ends during the delivery sets it again and wins.
        if isAvailable {
            needsReschedule = false
            scheduledDuringReport = []
        }
        let isDelivered = await deliver(.status(status))
        if !isDelivered, isAvailable { needsReschedule = true }
        if isAvailable, let scheduled = scheduledDuringReport {
            scheduledDuringReport = nil
            // The engine scheduled all it still needs: a hint of a name it did not is over
            // (withdrawn, or a record CloudKit was retrying itself). Kept otherwise, with its clock.
            if isDelivered { dropHints(notIn: scheduled) }
        }
        return isDelivered
    }

    /// Hands an event to the delegate; `false` if it was not delivered, which ends the session.
    private func deliver(_ event: SyncTransportEvent) async -> Bool {
        guard let delegate else {
            endSession()
            return false
        }
        do {
            try await delegate.transport(didReport: event)
            return true
        } catch is SyncEventNotStored {
            syncLog.error("Event not stored by the engine: \(event.kind, privacy: .public)")
            // The engine runs, but the event is not on its disk: a new session from the last
            // persisted state brings it again, on the backoff and without a hint.
            endSession()
            scheduleRetry(after: .fetch)
            return false
        } catch {
            endSession()
            return false
        }
    }

    // MARK: - Accounts and sessions

    private func switchAccount(to id: String) {
        clearIntents()
        isRemovedFromICloud = false
        accountDisagrees = false
        fetchTimeouts = 0
        accountID = id
        failedKinds = []
        retryAttempt = 0
        isStorageFull = false
        networkFailed = false
        fetchFailing = false
        sendFailing = false
        failingRecords = [:]
        failingDeletions = []
    }

    private func leaveAccount() {
        endSession()
        accountDisagrees = false
        fetchTimeouts = 0
        clearIntents()
        accountID = nil
        fetchFailing = false
        sendFailing = false
        failingRecords = [:]
        failingDeletions = []
    }

    private func clearIntents() {
        saveSchedules = [:]
        zoneNeedsSave = false
        fetchBeforeSend = false
        sendAfterFetch = nil
        buffered = []
        awaitingFetch = [:]
        retryLater = []
        needsFetchRetry = false
        refetchNames = []
    }

    private func startSession(accountID id: String) {
        let sessionID = UUID()
        let isFullRefetch = fullRefetchAccounts.contains(id) || store.needsFullRefetch(accountID: id)
        let state = isFullRefetch ? nil : unwrittenStates[id] ?? store.engineState(accountID: id)
        syncLog.info("Session started, full refetch: \(isFullRefetch, privacy: .public)")
        let session = backend.makeSession(id: sessionID, accountID: id, state: state, handler: self)
        running = Running(id: sessionID, session: session, accountID: id, isFullRefetch: isFullRefetch)
        candidateState = nil
        fetchOperations = 0
        sendOperations = 0
        zoneFetchFailed = false
        zoneFetchWorked = false
        inFlight = [:]
        let saves = buffered
        buffered = []
        addSaves(saves)
        requestFetch()
    }

    /// Ends the session at once; the persisted state stays as it was before the last event that
    /// was not delivered. Changes added since may be missing from it: the next available status
    /// is reported again, so the engine schedules them anew (`needsReschedule`).
    private func endSession() {
        guard let ended = running else { return }
        syncLog.info("Session ended")
        running = nil
        needsReschedule = true
        candidateState = nil
        fetchOperations = 0
        sendOperations = 0
        sendRefused = false
        inFlight = [:]
        fetchTask?.cancel()
        fetchTask = nil
        sendTask?.cancel()
        sendTask = nil
        sendAgain = false
        fetchAgain = false
        disarmWatchdog()
        endedSends = 0
        resumeSendWaiters(all: true)
        ended.session.end()
    }

    private func addSaves(_ saves: [SyncPendingChange]) {
        guard let running, !saves.isEmpty else { return }
        ensureZone()
        running.session.add(saves)
    }

    private func ensureZone() {
        guard let current = running, !current.hasZone else { return }
        current.session.saveZone()
        running?.hasZone = true
    }

    private func persistCandidate() {
        if let running, let state = candidateState {
            candidateState = nil
            // Newer than an unwritten one of the account, which it replaces.
            unwrittenStates[running.accountID] = state
        }
        writeUnwrittenStates()
    }

    private func writeUnwrittenStates() {
        for (accountID, state) in unwrittenStates where store.saveEngineState(state, accountID: accountID) {
            unwrittenStates[accountID] = nil
        }
        if !unwrittenStates.isEmpty { syncLog.error("Engine states not written: \(self.unwrittenStates.count, privacy: .public)") }
    }

    // MARK: - Sending

    /// Asks the session to send what is pending. A batch request answered with nil (while paused)
    /// means "nothing more to send" to CKSyncEngine, and Apple does not document when it asks
    /// again; changes already pending may wait for the next edit. In a task of its own, never
    /// awaited by a handler; failures arrive as events.
    private func requestSend() {
        guard let running else { return }
        guard sendTask == nil else {
            // The running send may have met a paused status: send once more after it.
            sendAgain = true
            return
        }
        let sessionID = running.id
        let session = running.session
        sendRoundFailed = false
        sendRefused = false
        sendTask = Task { [weak self] in
            let outcome: SendOutcome
            do {
                try await session.sendPending()
                outcome = .sent
            } catch is CancellationError {
                // Ended with its session; proves neither way.
                outcome = .cancelled
            } catch let error as CloudOperationError {
                outcome = .failed(error.failure)
            } catch {
                outcome = .failed(.other)
            }
            await self?.sendEnded(sessionID, outcome: outcome)
        }
        armWatchdog()
    }

    /// Records that failed arrive as events; a send that throws failed as a whole. One that
    /// sent nothing because the status was paused proves nothing.
    private func sendEnded(_ sessionID: UUID, outcome: SendOutcome) async {
        guard running?.id == sessionID else { return }
        sendTask = nil
        // Counted at once: a `sendNow` during the awaits below waits for the send after this one.
        endedSends += 1
        // A send that threw is over, also if CKSyncEngine reported no end for it.
        if case .failed = outcome { sendOperations = 0 }
        armWatchdog()
        switch outcome {
        case .cancelled:
            break
        case .failed(.network):
            await networkFailedNow(after: .send)
        case .failed(.retriedByCloudKit):
            // CKSyncEngine tries again after the wait the server asked for: shown only.
            sendFailing = true
            failedKinds.insert(.send)
            await updateHints()
        case .failed(.quotaExceeded):
            await storageBecameFull()
        case .failed(.conflict), .failed(.recordMissing), .failed(.zoneMissing), .failed(.zonePurged):
            // Thrown for the send as a whole: no record event names the cause. The retry repairs
            // it (saves the zone, or fetches the server's records before it sends) and is shown.
            if case .failed(.zoneMissing) = outcome {
                running?.hasZone = false
                zoneNeedsSave = true
            } else {
                needsFetchRetry = true
                fetchBeforeSend = true
            }
            sendFailing = true
            await noteFailure(of: .send)
        case .failed(.account):
            // The account check tells the user why; if the account is fine, it is retried.
            commandSink.yield(.refresh(force: false))
            sendFailing = true
            await noteFailure(of: .send)
        case .failed:
            sendFailing = true
            await noteFailure(of: .send)
        case .sent:
            if !sendRoundFailed, !sendRefused {
                sendFailing = false
                worked(.send)
            }
            await updateHints()
        }
        guard running?.id == sessionID else { return }
        if sendAgain {
            sendAgain = false
            requestSend()
        }
        // After the next send started, which the waiters for two sends wait for.
        resumeSendWaiters()
    }

    // MARK: - Fetching

    private func requestFetch() {
        guard let running else { return }
        guard fetchTask == nil else {
            fetchAgain = true
            return
        }
        fetchGeneration += 1
        ownFetchFailure = nil
        lastAttemptStart = options.now()
        let generation = fetchGeneration
        let sessionID = running.id
        let session = running.session
        let accountID = running.accountID
        fetchTask = Task { [weak self] in
            var failure: FetchFailure?
            do {
                try await session.fetch()
            } catch let error as CloudOperationError where error.failure == .network {
                failure = .network
            } catch let error as CloudOperationError where error.failure == .zoneMissing {
                // A zone that does not exist yet holds nothing to fetch: the fetch finished.
            } catch {
                failure = .other
            }
            // After the zone: also the records it brought without their payload. A failed zone
            // fetch is retried with its names.
            if failure == nil {
                guard await self?.fetchByName(from: session, accountID: accountID, sessionID: sessionID) == true else { return }
            }
            await self?.ownFetchEnded(generation: generation, sessionID: sessionID, failure: failure)
        }
        armWatchdog()
    }

    /// Fetches the records asked for by name, after the fetch of the zone; `false` when the
    /// session ended. A fetch by name is a plain database request, not one of `CKSyncEngine`, so
    /// nothing ties it to the session's account: CloudKit must report that account before and
    /// after it, as for a batch. Otherwise the names wait, and the fetch's end retries them.
    private func fetchByName(from session: any CloudSession, accountID: String, sessionID: UUID) async -> Bool {
        guard running?.id == sessionID else { return false }
        let names = refetchNames
        refetchNames = []
        guard !names.isEmpty else { return true }
        let confirmation = await confirmAccount(sessionID: sessionID, accountID: accountID)
        guard confirmation == .confirmed else {
            keepRefetch(names, accountID: accountID)
            return running?.id == sessionID
        }
        let fetched = try? await session.fetchRecords(named: names)
        return await refetched(fetched, asked: names, accountID: accountID, sessionID: sessionID)
    }

    /// Reports the records fetched by name; `false` when the session ended. What was not answered
    /// is asked for with the next fetch.
    private func refetched(_ fetched: CloudFetchedRecords?, asked names: Set<String>, accountID: String, sessionID: UUID) async -> Bool {
        let answered = Set((fetched?.changed.map(\.name) ?? []) + (fetched?.missing ?? []))
        guard running?.id == sessionID else {
            keepRefetch(names, accountID: accountID)
            return false
        }
        guard let fetched, !fetched.changed.isEmpty || !fetched.missing.isEmpty else {
            keepRefetch(names, accountID: accountID)
            return true
        }
        // The account may have changed while the request ran: its answer could be another one's.
        guard await confirmAccount(sessionID: sessionID, accountID: accountID) == .confirmed else {
            keepRefetch(names, accountID: accountID)
            return running?.id == sessionID
        }
        keepRefetch(names.subtracting(answered), accountID: accountID)
        guard await deliver(.fetched(changed: fetched.changed, deleted: fetched.missing, accountID: accountID)) else {
            keepRefetch(answered, accountID: accountID)
            return false
        }
        guard running?.id == sessionID else { return false }
        armWatchdog()
        return true
    }

    private func keepRefetch(_ names: Set<String>, accountID: String) {
        // Never into another account's intents.
        if self.accountID == accountID { refetchNames.formUnion(names) }
    }

    private func ownFetchEnded(generation: Int, sessionID: UUID, failure thrown: FetchFailure?) async {
        guard running?.id == sessionID else { return }
        fetchTask = nil
        // A fetch that threw is over, also if CKSyncEngine reported no end for it.
        if thrown != nil { fetchOperations = 0 }
        armWatchdog()
        switch thrown ?? ownFetchFailure {
        case nil:
            // Names still open (refused, not answered, or asked for again during their own
            // stage) are fetched again on the backoff, without a hint: the engine's limit ends it.
            needsFetchRetry = !refetchNames.isEmpty
            if needsFetchRetry { scheduleRetry(after: .fetch) }
            // Finished only once `fetch()` returned without throwing: a failure before the zone
            // stage reports no zone event.
            guard await deliver(.fetchFinished(accountID: running?.accountID ?? "")) else { return }
            guard let finished = running, finished.id == sessionID else { return }
            if finished.isFullRefetch {
                // Every record arrived again. A flag that cannot be removed only refetches once more.
                fullRefetchAccounts.remove(finished.accountID)
                store.setNeedsFullRefetch(false, accountID: finished.accountID)
                running?.isFullRefetch = false
                guard await deliver(.fullRefetchFinished(accountID: finished.accountID)), running?.id == sessionID else { return }
            }
            await fetchWorked()
            guard running?.id == sessionID else { return }
            let due = awaitingFetch.filter { $0.value <= generation }.keys.sorted()
            for name in due { awaitingFetch[name] = nil }
            if !due.isEmpty { running?.session.add(due.map { .delete($0) }) }
            if let target = sendAfterFetch, generation >= target {
                sendAfterFetch = nil
                let saves = retryLater.filter { if case .save = $0 { true } else { false } }
                retryLater.subtract(saves)
                addSaves(saves.sorted { "\($0)" < "\($1)" })
                requestSend()
            }
        case .network?:
            needsFetchRetry = true
            await networkFailedNow(after: .fetch)
        case .other?:
            needsFetchRetry = true
            fetchFailing = true
            await noteFailure(of: .fetch)
        }
        if fetchAgain, running?.id == sessionID {
            fetchAgain = false
            requestFetch()
        }
    }

    // MARK: - Time limits

    private var isFetching: Bool { fetchTask != nil || fetchOperations > 0 }
    private var isSending: Bool { sendTask != nil || sendOperations > 0 }

    /// Arms the watchdog for the running fetch or send, also one CKSyncEngine started on its own,
    /// or disarms it when none runs. Every event of the session that comes from the operation
    /// arms it again, so only silence counts. A send gets the send limit, also with a fetch
    /// behind it.
    private func armWatchdog() {
        watchdog?.cancel()
        watchdog = nil
        guard running != nil, isFetching || isSending else { return }
        watchdogGeneration += 1
        let generation = watchdogGeneration
        let fetchLimit = options.fetchLimit * (1 << min(fetchTimeouts, 3))
        // The payloads on their way: each leaves `inFlight` once its result is reported.
        let sendingBytes = inFlight.values.reduce(0) { $0 + $1.count }
        let uploadTime = Duration.seconds(Double(sendingBytes) / Double(options.minimumBytesPerSecond))
        let limit = isSending ? max(options.sendLimit, uploadTime, fetchLimit) : fetchLimit
        let sleep = options.sleep
        watchdog = Task { [weak self] in
            do {
                try await sleep(limit)
            } catch {
                return
            }
            await self?.watchdogFired(generation)
        }
    }

    private func disarmWatchdog() {
        watchdog?.cancel()
        watchdog = nil
        // A firing already on its way finds another generation.
        watchdogGeneration += 1
    }

    /// The fetch or send did not answer in time: its session ends, so nothing it reports later is
    /// applied, and the retry starts a new session from the last persisted state.
    private func watchdogFired(_ generation: Int) async {
        guard generation == watchdogGeneration, running != nil else { return }
        let wasFetching = isFetching
        let wasSending = isSending
        let fetchStarted = fetchOperations > 0
        guard wasFetching || wasSending else { return }
        endSession()
        if wasFetching {
            fetchFailing = true
            needsFetchRetry = true
            // Only a fetch CloudKit had started: one queued behind a hanging send was not slow.
            if fetchStarted || !wasSending { fetchTimeouts += 1 }
            failedKinds.insert(.fetch)
        }
        if wasSending {
            sendFailing = true
            failedKinds.insert(.send)
        }
        await noteFailure(of: wasSending ? .send : .fetch)
    }

    // MARK: - Retrying

    /// Tries again on the backoff after a failure of `kind`.
    private func scheduleRetry(after kind: Kind) {
        failedKinds.insert(kind)
        guard retryTask == nil else { return }
        let delay: Duration
        if isStorageFull, !isFailing, !networkFailed {
            delay = options.storageRetryDelay
        } else {
            delay = options.retryDelays[min(retryAttempt, options.retryDelays.count - 1)]
            retryAttempt += 1
        }
        let sleep = options.sleep
        retryTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self?.retryTimerFired()
        }
    }

    private func retryTimerFired() {
        // A timer cancelled after its sleep ended must not drop a newer one.
        guard !Task.isCancelled else { return }
        retryTask = nil
        commandSink.yield(.retry)
    }

    private func retryNow() async {
        retryTask?.cancel()
        retryTask = nil
        lateActivation?.cancel()
        lateActivation = nil
        lastAttemptStart = options.now()
        let wasFull = isStorageFull
        isStorageFull = false
        guard isActive, delegate != nil else {
            if wasFull { await refresh(force: true) }
            return
        }
        if running == nil || accountCheckFailing || wasFull {
            // Reporting the status again makes the engine schedule its pending saves; a missing
            // session (none yet, or ended by a time limit) starts with a fetch.
            await refresh(force: true)
        }
        guard isActive, running != nil else { return }
        if zoneNeedsSave {
            zoneNeedsSave = false
            ensureZone()
        }
        // After a failure the server's record explains, saves wait for the fetch: sent before
        // it, they would be refused again with the same change tag.
        // Also when the last such fetch failed: its send still waits.
        let fetchFirst = fetchBeforeSend || sendAfterFetch != nil
        fetchBeforeSend = false
        let changes = retryLater.sorted { "\($0)" < "\($1)" }
        retryLater = fetchFirst ? Set(changes.filter { if case .save = $0 { true } else { false } }) : []
        if !fetchFirst { addSaves(changes.filter { if case .save = $0 { true } else { false } }) }
        var hasDeletions = false
        for case .delete(let name) in changes {
            awaitingFetch[name] = fetchGeneration + 1
            hasDeletions = true
        }
        // A running fetch is the retry of a failed one; deletions wait for the fetch after it.
        if fetchFirst {
            sendAfterFetch = fetchGeneration + 1
            requestFetch()
            return
        }
        if hasDeletions || (fetchTask == nil && (needsFetchRetry || networkFailed)) { requestFetch() }
        requestSend()
    }

    // MARK: - Failures and hints

    private var isFailing: Bool { accountCheckFailing || fetchFailing || sendFailing || !failingDeletions.isEmpty }

    /// After a failure of the account as a whole: tries again, and shows it once it is old enough.
    private func noteFailure(of kind: Kind) async {
        if failingSince == nil { failingSince = options.now() }
        scheduleRetry(after: kind)
        await updateHints()
    }

    /// Ends the hints of names the engine no longer schedules.
    private func dropHints(notIn scheduled: Set<String>) {
        let records = failingRecords.filter { scheduled.contains($0.key) || retryLater.contains(.save($0.key)) }
        let deletions = failingDeletions.filter { scheduled.contains($0) || retryLater.contains(.delete($0)) }
        guard records.count != failingRecords.count || deletions.count != failingDeletions.count else { return }
        failingRecords = records
        failingDeletions = deletions
        commandSink.yield(.checkHints)
    }

    private func noteRecordFailure(_ name: String) {
        if failingRecords[name] == nil { failingRecords[name] = options.now() }
    }

    /// `kind` worked: the backoff starts over once nothing that failed is still failing.
    private func worked(_ kind: Kind) {
        // Other records going out prove nothing for one that keeps failing.
        if kind == .send, !retryLater.isEmpty || !failingRecords.isEmpty || !failingDeletions.isEmpty { return }
        failedKinds.remove(kind)
        if failedKinds.isEmpty { retryAttempt = 0 }
    }

    /// With the switch off nothing is tried, so nothing stays failed: no timer would end it.
    private func clearFailures() {
        failingSince = nil
        accountDisagrees = false
        fetchTimeouts = 0
        accountCheckFailing = false
        fetchFailing = false
        sendFailing = false
        failingRecords = [:]
        failingDeletions = []
        isStorageFull = false
        networkFailed = false
        failedKinds = []
        retryAttempt = 0
    }

    private func fetchWorked() async {
        networkWorks()
        worked(.fetch)
        fetchTimeouts = 0
        // Every flag first, then one update: an await in between could undo a failure noted meanwhile.
        let wasFailing = accountDisagrees || fetchFailing
        if accountDisagrees {
            accountDisagrees = false
            accountCheckFailing = false
            worked(.account)
        }
        fetchFailing = false
        if wasFailing { await updateHints() }
    }

    /// Reports `health` and the failing records as they are now, and checks again when the next
    /// failure becomes old enough to show. A call during a delivery makes that one run again, so
    /// the last value delivered is always the current one.
    private func updateHints() async {
        guard !isUpdatingHints else {
            hintsNeedUpdate = true
            return
        }
        isUpdatingHints = true
        defer { isUpdatingHints = false }
        repeat {
            hintsNeedUpdate = false
            guard await updateHintsOnce() else { return }
        } while hintsNeedUpdate
    }

    /// One round of `updateHints`; `false` when the delegate stopped taking events.
    private func updateHintsOnce() async -> Bool {
        let now = options.now()
        var next: Duration?
        let target: SyncTransportHealth
        if isFailing {
            let since = failingSince ?? now
            failingSince = since
            let elapsed = since.duration(to: now)
            if elapsed >= options.hintDelay {
                target = .notResponding
            } else {
                target = .retrying
                next = options.hintDelay - elapsed
            }
        } else {
            failingSince = nil
            target = .fine
        }
        if target != health {
            health = target
            guard await deliver(.health(target)) else { return false }
        }
        var due: Set<String> = []
        for (name, since) in failingRecords {
            let elapsed = since.duration(to: now)
            if elapsed >= options.hintDelay {
                due.insert(name)
            } else {
                next = min(next ?? .seconds(Int64.max), options.hintDelay - elapsed)
            }
        }
        // Reported for the account they belong to; another account starts with none.
        if failingRecordsAccount != accountID, !reportedFailingRecords.isEmpty, let previous = failingRecordsAccount {
            reportedFailingRecords = []
            guard await deliver(.recordsFailing([], accountID: previous)) else { return false }
        }
        if due != reportedFailingRecords, let accountID {
            reportedFailingRecords = due
            failingRecordsAccount = accountID
            guard await deliver(.recordsFailing(due, accountID: accountID)) else { return false }
        }
        if let next { scheduleHintCheck(after: next) }
        return true
    }

    private func scheduleHintCheck(after delay: Duration) {
        let due = options.now() + delay
        if let hintDue, hintDue <= due, hintTask != nil { return }
        hintTask?.cancel()
        hintDue = due
        let sleep = options.sleep
        hintTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self?.hintTimerFired()
        }
    }

    private func hintTimerFired() {
        guard !Task.isCancelled else { return }
        hintTask = nil
        hintDue = nil
        commandSink.yield(.checkHints)
    }

    // MARK: - CloudSessionHandler

    public func session(_ id: UUID, didReport event: CloudSessionEvent) async {
        guard let current = running, current.id == id else { return }
        syncLog.debug("Session event: \(event.kind, privacy: .public)")
        let accountID = current.accountID
        if !unwrittenStates.isEmpty { writeUnwrittenStates() }
        // The session answered: the running fetch or send is not silent. A state update can come
        // from this transport's own adds, so it proves nothing.
        let isProgress = if case .stateUpdate = event { false } else { true }
        switch event {
        case .willFetch: fetchOperations += 1
        case .willSend: sendOperations += 1
        case .didFetch: fetchOperations = max(0, fetchOperations - 1)
        case .didSend: sendOperations = max(0, sendOperations - 1)
        default: break
        }
        // Armed again before the event is handled (handling can take a while), and once more
        // after it, for what runs then.
        if isProgress { armWatchdog() }
        defer { if isProgress, running?.id == id { armWatchdog() } }
        switch event {
        case .stateUpdate(let state):
            candidateState = state
            if operations == 0 { persistCandidate() }

        case .accountChange(let currentAccountID):
            // A fresh engine learning its own account is no change.
            guard currentAccountID != accountID else { return }
            accountChanges += 1
            accountDisagrees = true
            endSession()
            commandSink.yield(.refresh(force: false))

        case .willFetch:
            zoneFetchFailed = false
            zoneFetchWorked = false

        case .willSend:
            break

        case .fetched(let changed, let deleted):
            guard !changed.isEmpty || !deleted.isEmpty else { return }
            guard await deliver(.fetched(changed: changed, deleted: deleted, accountID: accountID)), running?.id == id else { return }
            networkWorks()
            persistCandidate()

        case .zoneFetchEnded(let failure):
            switch failure {
            case nil, .zoneMissing?:
                // A zone that does not exist yet holds nothing to fetch.
                zoneFetchWorked = true
            case .zonePurged?:
                await zoneDeleted(.purged, sessionID: id)
            case .network?:
                zoneFetchFailed = true
                ownFetchFailure = .network
                // A fetch CKSyncEngine started on its own: nobody else handles its failure.
                if fetchTask == nil {
                    needsFetchRetry = true
                    await networkFailedNow(after: .fetch)
                }
            case .account?:
                zoneFetchFailed = true
                ownFetchFailure = .other
                // The account check tells the user why; if the account is fine, it is retried
                // and shown as any other failure.
                commandSink.yield(.refresh(force: false))
                if fetchTask == nil {
                    needsFetchRetry = true
                    fetchFailing = true
                    await noteFailure(of: .fetch)
                }
            case .some:
                zoneFetchFailed = true
                ownFetchFailure = .other
                if fetchTask == nil {
                    needsFetchRetry = true
                    fetchFailing = true
                    await noteFailure(of: .fetch)
                }
            }

        case .didFetch:
            // The transport's own fetch is finished when `fetch()` returns. One CKSyncEngine started
            // itself is finished only with evidence: its zone stage worked. Without a zone stage
            // (nothing changed, or the database stage failed) it proves neither way.
            if fetchTask == nil, zoneFetchWorked, !zoneFetchFailed {
                guard await deliver(.fetchFinished(accountID: accountID)), running?.id == id else { return }
                await fetchWorked()
                guard running?.id == id else { return }
            }
            persistCandidate()

        case .didSend:
            persistCandidate()

        case .zoneDeleted(let reason):
            await zoneDeleted(reason, sessionID: id)

        case .sent(let sent):
            await handleSent(sent, sessionID: id)

        case .zoneSaveFailed(let failure):
            running?.hasZone = false
            sendRoundFailed = true
            switch failure {
            case .quotaExceeded:
                await storageBecameFull()
            case .network:
                await networkFailedNow(after: .send)
            case .retriedByCloudKit:
                // CKSyncEngine tries again, after the wait the server asked for: shown only.
                running?.hasZone = true
                sendFailing = true
                failedKinds.insert(.send)
                await updateHints()
            case .account:
                // The account check tells the user why; if the account is fine, it is retried
                // and shown as any other failure.
                commandSink.yield(.refresh(force: false))
                sendFailing = true
                await noteFailure(of: .send)
            default:
                // The saves fail with zoneMissing and come back here through retryLater.
                sendFailing = true
                await noteFailure(of: .send)
            }
        }
    }

    public func session(_ id: UUID, batchFor pending: [SyncPendingChange]) async -> CloudBatch? {
        guard let current = running, current.id == id else { return nil }
        let accountID = current.accountID
        let confirmation = await confirmAccount(sessionID: id, accountID: accountID)
        switch confirmation {
        case .confirmed:
            break
        case .sessionEnded:
            return nil
        case .paused, .differs, .unknown:
            await batchRefused(confirmation)
            return nil
        }
        var batch = CloudBatch()
        var bytes = 0
        for change in pending {
            guard batch.saves.count + batch.deletions.count < options.batchLimit, bytes < options.batchBytes else { break }
            guard let delegate else {
                endSession()
                return nil
            }
            switch change {
            case .save(let name):
                guard !batch.saves.contains(where: { $0.name == name }) else { continue }
                let scheduled = saveSchedules[name]
                let outgoing: SyncOutgoingRecord?
                do {
                    // Built at this moment from the engine's state, never earlier.
                    outgoing = try await delegate.transport(payloadForRecord: name, accountID: accountID)
                } catch {
                    endSession()
                    return nil
                }
                guard running?.id == id else { return nil }
                if let outgoing, outgoing.name == name {
                    // Keyed by name: assumes CKSyncEngine asks for one batch at a time and reports its
                    // result before the next (observed, not documented by Apple).
                    batch.saves.append(outgoing)
                    inFlight[name] = outgoing.payload
                    bytes += outgoing.payload.count
                } else if saveSchedules[name] == scheduled {
                    current.session.remove([change])
                    // Withdrawn by the engine: its failure is no hint any more.
                    if failingRecords.removeValue(forKey: name) != nil { commandSink.yield(.checkHints) }
                }
            case .delete(let name):
                guard !batch.deletions.contains(name) else { continue }
                let shouldDelete: Bool
                do {
                    shouldDelete = try await delegate.transport(shouldDeleteRecord: name, accountID: accountID)
                } catch {
                    endSession()
                    return nil
                }
                guard running?.id == id else { return nil }
                if shouldDelete {
                    batch.deletions.append(name)
                } else {
                    current.session.remove([change])
                    if failingDeletions.remove(name) != nil { commandSink.yield(.checkHints) }
                }
            }
        }
        guard !batch.saves.isEmpty || !batch.deletions.isEmpty else { return nil }
        // Building the payloads waited for the engine, maybe long: the account may have changed
        // meanwhile, before its signal ended the session. Confirmed once more before it goes out.
        let stillConfirmed = await confirmAccount(sessionID: id, accountID: accountID, reusingRecent: true)
        // Another session's state is not this request's to change.
        guard stillConfirmed != .sessionEnded else { return nil }
        guard stillConfirmed == .confirmed else {
            for save in batch.saves { inFlight[save.name] = nil }
            await batchRefused(stillConfirmed)
            return nil
        }
        // The upload reports nothing until it ends: its limit allows for its size (`inFlight`).
        armWatchdog()
        return batch
    }

    /// The changes stay pending. A pause sends them when it ends. Otherwise the refresh may find
    /// the same status as before and start no send, so the send is retried as a failure (on the
    /// backoff, or on activation).
    private func batchRefused(_ confirmation: AccountConfirmation) async {
        syncLog.notice("Batch refused: \(String(describing: confirmation), privacy: .public)")
        sendRefused = true
        guard confirmation != .paused else { return }
        sendFailing = true
        await noteFailure(of: .send)
    }

    // MARK: - Account of a request

    /// Whether a request of the session may go out, or its answer be delivered: the cached status
    /// is available for the session's account, and CloudKit reports that same account now, not
    /// the one checked last. The account can change before its signal arrives, and nothing may go
    /// to, or come from, another account's zone. The one rule for batches and fetches by name.
    ///
    /// `userRecordID()` can be a request to iCloud (Apple: slower at first, "generally" faster
    /// after), so the check before a batch goes out may reuse the one before its payloads were
    /// built: the same session and account, within `accountConfirmationReuse`, and no account
    /// change signalled since. Every other check asks CloudKit; an inconclusive one refuses.
    private func confirmAccount(sessionID: UUID, accountID: String, reusingRecent: Bool = false) async -> AccountConfirmation {
        guard running?.id == sessionID else { return .sessionEnded }
        guard case .available(let id)? = reported, id == accountID else { return .paused }
        if reusingRecent, let last = lastConfirmation, last.sessionID == sessionID, last.accountID == accountID,
           last.signals == accountSignals, last.at.duration(to: options.now()) < options.accountConfirmationReuse {
            return .confirmed
        }
        let signals = accountSignals
        let now = await checkAccount()
        guard running?.id == sessionID else { return .sessionEnded }
        switch AccountCheck(now) {
        case .account(let nowID) where nowID == accountID:
            // Read again: a status reported during the check may have paused the account.
            guard case .available(let id)? = reported, id == accountID else { return .paused }
            // A signal during the check: its answer may predate the change, so it is not reused.
            lastConfirmation = signals == accountSignals ? (sessionID, accountID, options.now(), signals) : nil
            return .confirmed
        case .unknown:
            return .unknown
        case .noNetwork:
            await networkFailedNow(after: .account)
            return .paused
        case .account, .unusable:
            commandSink.yield(.refresh(force: false))
            return .differs
        }
    }

    // MARK: - Results

    private func networkWorks() {
        guard networkFailed else { return }
        networkFailed = false
        commandSink.yield(.refresh(force: false))
    }

    /// An attempt failed for lack of network: shown at once, probed on the backoff.
    private func networkFailedNow(after kind: Kind) async {
        scheduleRetry(after: kind)
        guard !networkFailed else { return }
        networkFailed = true
        commandSink.yield(.refresh(force: false))
    }

    private func storageBecameFull() async {
        isStorageFull = true
        scheduleRetry(after: .send)
        commandSink.yield(.refresh(force: false))
    }

    private func zoneDeleted(_ reason: ZoneDeletion, sessionID: UUID) async {
        guard let current = running, current.id == sessionID else { return }
        // Nothing of the old zone goes up again by itself; the engine decides what to upload.
        current.session.removeAllPending()
        running?.hasZone = false
        inFlight = [:]
        clearIntents()
        failingRecords = [:]
        failingDeletions = []
        let event: SyncTransportEvent = switch reason {
        case .purged: .removedFromICloud(accountID: current.accountID)
        case .encryptedDataReset, .deleted: .encryptedDataReset(accountID: current.accountID)
        }
        if reason == .purged { isRemovedFromICloud = true }
        guard await deliver(event), running?.id == sessionID else { return }
        persistCandidate()
        await updateHints()
        // The engine fetches anew before it uploads; a fetch CloudKit started itself reports no
        // zone stage here, so it never finishes it. The user's purge waits for the user.
        if reason != .purged, running?.id == sessionID, fetchTask == nil { requestFetch() }
    }

    private func handleSent(_ sent: CloudSentChanges, sessionID: UUID) async {
        guard let current = running, current.id == sessionID else { return }
        let accountID = current.accountID
        var saved: [SyncFetchedRecord] = []
        var conflicts: [SyncFetchedRecord] = []
        var missing: [String] = []
        var deleted = sent.deleted
        var resend: [SyncPendingChange] = []
        var isFull = false
        var lacksNetwork = false
        var needsRetry = false
        var needsFetch = false
        var needsAccountCheck = false

        for record in sent.saved {
            failingRecords[record.name] = nil
            // A payload this session did not send is not reported; a later fetch brings the record.
            if let payload = inFlight.removeValue(forKey: record.name) {
                saved.append(SyncFetchedRecord(name: record.name, payload: payload, changeTag: record.changeTag))
            }
        }
        for failed in sent.failedSaves {
            let change = SyncPendingChange.save(failed.name)
            switch failed.failure {
            case .conflict(let server):
                inFlight[failed.name] = nil
                failingRecords[failed.name] = nil
                conflicts.append(server)
            case .recordMissing:
                inFlight[failed.name] = nil
                failingRecords[failed.name] = nil
                missing.append(failed.name)
            case .zoneMissing:
                inFlight[failed.name] = nil
                resend.append(change)
            case .quotaExceeded:
                inFlight[failed.name] = nil
                isFull = true
                retryLater.insert(change)
            case .network:
                // CKSyncEngine keeps it pending; the probe sends it once the network works.
                lacksNetwork = true
            case .retriedByCloudKit:
                // CKSyncEngine keeps it and tries again, after the wait the server asked for;
                // shown if it keeps failing.
                noteRecordFailure(failed.name)
                failedKinds.insert(.send)
            case .zonePurged, .other, .account:
                inFlight[failed.name] = nil
                retryLater.insert(change)
                needsRetry = true
                noteRecordFailure(failed.name)
                // A purged zone is reported by the next fetch; the account check says why an
                // account refused it, and if the account is fine it is retried as any other. A
                // save refused otherwise (also a conflict whose server record can't be read) is
                // fetched by the retry, so the engine sees the record as the server holds it before the retry
                // (a damaged one is then held, SYNC-08), not sent with the same change tag forever.
                if failed.failure == .zonePurged { needsFetch = true }
                // On the backoff, not at once: the fetch makes the engine schedule the save again,
                // and a save that keeps being refused would otherwise loop every few seconds.
                if failed.failure == .other {
                    needsFetchRetry = true
                    fetchBeforeSend = true
                }
                if failed.failure == .account { needsAccountCheck = true }
            }
        }
        for failed in sent.failedDeletes {
            switch failed.failure {
            case .recordMissing, .zoneMissing, .zonePurged:
                // Already gone counts as deleted.
                deleted.append(failed.name)
            case .network:
                lacksNetwork = true
            case .retriedByCloudKit:
                failingDeletions.insert(failed.name)
                failedKinds.insert(.send)
            case .account:
                needsAccountCheck = true
                retryLater.insert(.delete(failed.name))
                needsRetry = true
                failingDeletions.insert(failed.name)
            case .quotaExceeded, .conflict, .other:
                retryLater.insert(.delete(failed.name))
                needsRetry = true
                failingDeletions.insert(failed.name)
            }
        }
        for name in deleted {
            failingRecords[name] = nil
            failingDeletions.remove(name)
        }
        var zoneStillMissing = false

        if !resend.isEmpty {
            // The zone is gone: create it and keep the saves pending. A second time in one
            // session waits for the retry, so a zone that cannot be created does not loop.
            if running?.didRecreateZone == true {
                retryLater.formUnion(resend)
                needsRetry = true
                zoneStillMissing = true
                // The retry saves the zone again before the saves.
                running?.hasZone = false
            } else {
                running?.didRecreateZone = true
                running?.hasZone = false
                addSaves(resend)
            }
        }

        let events: [SyncTransportEvent] = [
            saved.isEmpty ? nil : .saved(saved, accountID: accountID),
            conflicts.isEmpty ? nil : .saveConflicts(conflicts, accountID: accountID),
            missing.isEmpty ? nil : .savedRecordsMissing(missing, accountID: accountID),
            deleted.isEmpty ? nil : .deleted(deleted, accountID: accountID),
        ].compactMap { $0 }
        for event in events {
            guard await deliver(event), running?.id == sessionID else { return }
        }
        let isRetriedByCloudKit = sent.failedSaves.contains { $0.failure == .retriedByCloudKit }
            || sent.failedDeletes.contains { $0.failure == .retriedByCloudKit }
        let roundFailed = needsRetry || lacksNetwork || isFull || needsAccountCheck || zoneStillMissing || isRetriedByCloudKit
        // A send that also failed in part is no proof that sends work again (the backoff of
        // the failed part goes on), only that the network does.
        if roundFailed { sendRoundFailed = true }
        if !saved.isEmpty || !deleted.isEmpty {
            networkWorks()
            if !zoneStillMissing { sendFailing = false }
            if !roundFailed { worked(.send) }
        }
        persistCandidate()

        // Only what CKSyncEngine does not try again itself: explicit retries would ignore the
        // wait the server asked for.
        if needsRetry { scheduleRetry(after: .send) }
        if needsFetch { requestFetch() }
        if needsAccountCheck { commandSink.yield(.refresh(force: false)) }
        if lacksNetwork { await networkFailedNow(after: .send) }
        if isFull { await storageBecameFull() }
        if zoneStillMissing {
            sendFailing = true
            await noteFailure(of: .send)
        } else {
            await updateHints()
        }
    }
}

extension CloudSessionEvent {
    /// The case name only, for the log: never what the event carries.
    var kind: String {
        switch self {
        case .stateUpdate: "stateUpdate"
        case .accountChange: "accountChange"
        case .willFetch: "willFetch"
        case .fetched: "fetched"
        case .zoneFetchEnded: "zoneFetchEnded"
        case .didFetch: "didFetch"
        case .zoneDeleted: "zoneDeleted"
        case .willSend: "willSend"
        case .sent: "sent"
        case .zoneSaveFailed: "zoneSaveFailed"
        case .didSend: "didSend"
        }
    }
}

extension SyncTransportEvent {
    /// The case name only, for the log: never what the event carries.
    var kind: String {
        switch self {
        case .status: "status"
        case .health: "health"
        case .fetched: "fetched"
        case .fetchFinished: "fetchFinished"
        case .fullRefetchFinished: "fullRefetchFinished"
        case .saved: "saved"
        case .saveConflicts: "saveConflicts"
        case .savedRecordsMissing: "savedRecordsMissing"
        case .deleted: "deleted"
        case .recordsFailing: "recordsFailing"
        case .removedFromICloud: "removedFromICloud"
        case .encryptedDataReset: "encryptedDataReset"
        }
    }
}

/// The first of several answers resumes the waiting call; later ones are dropped.
private final class FirstAnswer<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, Never>?
        var answer: Value?
        var isDone = false
    }

    private let state = Mutex(State())

    func wait(with continuation: CheckedContinuation<Value, Never>) {
        let early: Value? = state.withLock { state in
            if state.isDone, let answer = state.answer { return answer }
            state.continuation = continuation
            return nil
        }
        if let early { continuation.resume(returning: early) }
    }

    func give(_ value: Value) {
        let continuation: CheckedContinuation<Value, Never>? = state.withLock { state in
            guard !state.isDone else { return nil }
            state.isDone = true
            guard let continuation = state.continuation else {
                state.answer = value
                return nil
            }
            state.continuation = nil
            return continuation
        }
        continuation?.resume(returning: value)
    }
}
