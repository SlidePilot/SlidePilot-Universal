import Foundation
import OSLog
import SlidePilotCore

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
///
/// One actor in several files, `CloudSyncTransport+….swift`, because all parts decide from the
/// same state: account and session, sending, fetching, and what follows from a failure. What is
/// not `private` here is for those files only.
public actor CloudSyncTransport: SyncTransport, CloudSessionHandler {
    enum Command: Sendable {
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

    typealias Kind = TransportFailures.Kind

    let backend: any CloudSyncBackend
    let store: TransportStateStore
    let options: Options

    weak var delegate: (any SyncTransportDelegate)?
    /// Starts inactive: no CloudKit call until `setActive(true)`, and none without a delegate.
    var isActive = false
    /// Commands run one after another, so status reports keep their order. Hints (health and
    /// failing records) are also updated from session callbacks; `updateHints` keeps their order.
    private let commands: AsyncStream<Command>
    let commandSink: AsyncStream<Command>.Continuation
    private var worker: Task<Void, Never>?
    private var listener: Task<Void, Never>?

    /// The account of the last available account status; `nil` while there is none.
    var accountID: String?
    var reported: SyncTransportStatus?
    var isNetworkAvailable = true
    /// Raised by every account change the engine reports, so a refresh that was suspended
    /// meanwhile does not start a session for the old account.
    var accountChanges = 0
    /// Account changes the system signalled (`CKAccountChanged`).
    var accountSignals = 0
    /// The last account CloudKit confirmed, for `confirmAccount(…reusing:)`.
    var lastConfirmation: (sessionID: UUID, accountID: String, at: ContinuousClock.Instant, signals: Int)?

    var health = SyncTransportHealth.fine
    var reportedFailingRecords: Set<String> = []
    /// One call delivers hints at a time: session callbacks, the send task and the command worker
    /// all update them, and two deliveries in flight could reach the engine out of order.
    var isUpdatingHints = false
    var hintsNeedUpdate = false
    var failingRecordsAccount: String?
    var hintTask: Task<Void, Never>?
    var hintDue: ContinuousClock.Instant?

    var running: RunningSession?
    var work = AccountWork()
    var failures = TransportFailures()
    /// Engine states the delegate stored but the disk refused, by account: written with the next
    /// write or session event, and a new session of the account starts from them.
    var unwrittenStates: [String: Data] = [:]
    /// A session ended before its state was persisted: what was added to it since may be lost,
    /// so the next available status is reported also when it did not change, which makes the
    /// engine schedule everything that waits again.
    var needsReschedule = false

    /// Names the engine scheduled while an available status was delivered; nil outside one.
    var scheduledDuringReport: Set<String>?
    /// One status at a time is delivered, in the order they arose: the command worker and
    /// operations that worked report them, and two deliveries in flight could reach the engine
    /// out of order.
    var isReporting = false
    var reportTurns: [CheckedContinuation<Void, Never>] = []

    /// When the last fetch or retry of this transport started, for the rate of activations.
    var lastAttemptStart: ContinuousClock.Instant?
    /// The app is in front. From the launch on: its first activation can come before the
    /// transport listens.
    private var isAppActive = true
    /// The registration for pushes failed: CKSyncEngine hears of no change of another device.
    private var lacksPushes = false
    /// Fetches every `pushFallbackInterval` while the app is active and pushes are missing.
    private var pushFallback: Task<Void, Never>?

    var fetchGeneration = 0
    var retryTask: Task<Void, Never>?
    /// An activation that came too early for a retry: it comes again when the interval ends.
    var lateActivation: Task<Void, Never>?
    var watchdogGeneration = 0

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
        retryTask?.cancel()
        lateActivation?.cancel()
        hintTask?.cancel()
        pushFallback?.cancel()
        commandSink.finish()
        running?.end()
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
            work.retryLater.remove(change)
            switch change {
            case .save(let name), .delete(let name): scheduledDuringReport?.insert(name)
            }
            switch change {
            case .save(let name):
                work.saveSchedules[name, default: 0] += 1
                // The engine's newer intent: a deletion that still waits for a fetch would
                // replace this save in CKSyncEngine once added, and the save would be lost.
                work.awaitingFetch[name] = nil
                work.retryLater.remove(.delete(name))
                if work.failingDeletions.remove(name) != nil { commandSink.yield(.checkHints) }
                if running != nil {
                    addSaves([change])
                } else if !work.buffered.contains(change) {
                    work.buffered.append(change)
                }
            case .delete(let name):
                // The newer intent: a save waiting for a retry would replace the deletion in
                // CKSyncEngine and then be withdrawn, and the deletion would wait for nothing.
                work.retryLater.remove(.save(name))
                if work.failingRecords.removeValue(forKey: name) != nil { commandSink.yield(.checkHints) }
                // Deleted only after a fetch, so the engine decides with the record as it is now.
                // Scheduled again as a pause ends, it keeps the fetch it already waits for.
                let known = scheduledDuringReport == nil ? nil : work.awaitingFetch[name]
                work.awaitingFetch[name] = known ?? fetchGeneration + 1
                hasDeletion = true
            }
        }
        guard hasDeletion else { return }
        // What waited already, scheduled again as a pause ends, does not hurry a retry.
        if scheduledDuringReport != nil { catchUp(fetches: true) } else { requestFetch() }
    }

    public func refetch(_ names: Set<String>, accountID: String) async {
        guard accountID == self.accountID, !names.isEmpty else { return }
        work.refetchNames.formUnion(names)
        // A running fetch asks for them after its zone stage. A record that comes without its
        // payload again is asked for again by the engine, within its limit.
        if scheduledDuringReport != nil, running?.fetchTask == nil {
            catchUp(fetches: true)
        } else {
            fetchOnActivation(checksInterval: false)
        }
    }

    public func refetchAll(accountID: String) async {
        guard accountID == self.accountID else { return }
        syncLog.notice("Full refetch requested")
        // Without its state a session fetches everything, also after a relaunch: removing works
        // also where a write fails. The fresh session writes its own, which a relaunch resumes.
        store.removeEngineState(accountID: accountID)
        unwrittenStates[accountID] = nil
        work.refetchNames = []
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
        let wasSending = running?.sendTask != nil
        if wasSending {
            running?.sendAgain = true
        } else {
            guard current.session.hasPendingChanges else { return }
            requestSend()
        }
        guard let after = running, after.id == current.id, after.sendTask != nil else { return }
        let target = after.endedSends + (wasSending ? 2 : 1)
        await withCheckedContinuation { running?.sendWaiters.append((target, $0)) }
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
    func updatePushFallback() {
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
            failures.network = false
            commandSink.yield(.refresh(force: false))
            // News from outside, unlike a success: a retry that waits does not wait on.
            if isAvailable { commandSink.yield(.activation) }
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
        guard isActivationAttemptDue else {
            activateAgainWhenDue()
            return
        }
        // The account first, as without a failure. Without a session the retry's own refresh
        // checks it: a refresh here could start a session the backoff waits for.
        if running != nil { await refresh(force: false) }
        await retryNow()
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
    /// transport knows: switched off, no session, a paused status. The engine's own pauses are
    /// not known here: a sync state of a later app version (`needsNewerVersion`), and a removal
    /// from iCloud the user has not answered. There an activation still fetches, and the engine
    /// keeps what it cannot use yet.
    private func fetchOnActivation(checksInterval: Bool = true) {
        guard isActive, delegate != nil, let running, case .available(let id)? = reported, id == running.accountID,
              running.fetchTask == nil, !checksInterval || isActivationAttemptDue else { return }
        requestFetch()
    }

    private var hasSomethingToRetry: Bool {
        failures.storageFull || failures.network || isFailing || !work.retryLater.isEmpty || !work.failingRecords.isEmpty
            || retryTask != nil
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
        case .willFetch: running?.fetchOperations += 1
        case .willSend: running?.sendOperations += 1
        case .didFetch: if let count = running?.fetchOperations { running?.fetchOperations = max(0, count - 1) }
        case .didSend: if let count = running?.sendOperations { running?.sendOperations = max(0, count - 1) }
        default: break
        }
        // Armed again before the event is handled (handling can take a while), and once more
        // after it, for what runs then.
        if isProgress { armWatchdog() }
        defer { if isProgress, running?.id == id { armWatchdog() } }
        switch event {
        case .stateUpdate(let state):
            running?.candidateState = state
            if running?.operations == 0 { persistCandidate() }

        case .accountChange(let currentAccountID):
            // A fresh engine learning its own account is no change.
            guard currentAccountID != accountID else { return }
            accountChanges += 1
            failures.accountDisagrees = true
            endSession()
            commandSink.yield(.refresh(force: false))

        case .willFetch:
            running?.zoneFetchFailed = false
            running?.zoneFetchWorked = false

        case .willSend:
            break

        case .fetched(let changed, let deleted):
            guard !changed.isEmpty || !deleted.isEmpty else { return }
            await networkWorks(after: .fetch)
            guard running?.id == id else { return }
            guard await deliver(.fetched(changed: changed, deleted: deleted, accountID: accountID)), running?.id == id else { return }
            persistCandidate()

        case .zoneFetchEnded(let failure):
            let reaction = failure.map { FailureTable.reaction(to: $0, at: .zoneFetch) } ?? .done
            switch reaction {
            case .done:
                running?.zoneFetchWorked = true
            case .dataRemoved:
                await zoneDeleted(.purged, sessionID: id)
            default:
                running?.zoneFetchFailed = true
                running?.ownFetchFailure = failure
                if running?.fetchTask == nil {
                    // A fetch CKSyncEngine started on its own: nobody else handles its failure.
                    await carryOut(reaction, of: .fetch, failure)
                } else if reaction == .retry(.accountCheck) {
                    // Here too: the fetch as a whole may throw another failure.
                    commandSink.yield(.refresh(force: false))
                }
            }

        case .didFetch:
            // The transport's own fetch is finished when `fetch()` returns. One CKSyncEngine started
            // itself is finished only with evidence: its zone stage worked. Without a zone stage
            // (nothing changed, or the database stage failed) it proves neither way.
            if let current = running, current.fetchTask == nil, current.zoneFetchWorked, !current.zoneFetchFailed {
                await networkWorks(after: .fetch)
                guard running?.id == id else { return }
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
            let reaction = FailureTable.reaction(to: failure, at: .zoneSave)
            // Else the saves fail with a missing zone and come back through `retryLater`.
            running?.hasZone = reaction == .cloudKitRetries
            running?.sendRoundFailed = true
            await carryOut(reaction, of: .send, failure)
        }
    }

    private func zoneDeleted(_ reason: ZoneDeletion, sessionID: UUID) async {
        guard let current = running, current.id == sessionID else { return }
        // Nothing of the old zone goes up again by itself; the engine decides what to upload.
        current.session.removeAllPending()
        running?.hasZone = false
        running?.inFlight = [:]
        work = AccountWork()
        let event: SyncTransportEvent = switch reason {
        case .purged: .removedFromICloud(accountID: current.accountID)
        case .encryptedDataReset, .deleted: .encryptedDataReset(accountID: current.accountID)
        }
        guard await deliver(event), running?.id == sessionID else { return }
        persistCandidate()
        await updateHints()
        // The engine fetches anew before it uploads; a fetch CloudKit started itself reports no
        // zone stage here, so it never finishes it. The user's purge waits for the user.
        if reason != .purged, running?.id == sessionID, running?.fetchTask == nil { requestFetch() }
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
