import Foundation
import SlidePilotCore
import Synchronization

/// The CloudKit transport of iCloud sync (ADR 0025): translates between `CKSyncEngine`, behind
/// `CloudSyncBackend`, and `SyncEngine`. It decides what to report and what to keep pending; the
/// backend only moves values.
///
/// - Every method of `SyncTransport` only records intent and returns; delegate calls happen in
///   tasks of the transport (the protocol's rule).
/// - A delegate call that throws (`SyncEngineStopped`) counts as not delivered: the session ends
///   and no engine state from that event on is persisted, so the next `start` creates the
///   session from the last persisted state, fetches the change again and keeps the save pending.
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
        /// A success starts again with the first. Also tried when the app becomes active.
        public var retryDelays: [Duration]
        /// How long a full iCloud storage waits before the transport tries again (also when the
        /// app becomes active).
        public var storageRetryDelay: Duration
        /// After this long without a success since the first failure, a failure is shown.
        public var hintDelay: Duration
        /// The account check counts as failed when it does not answer within this time.
        public var accountCheckLimit: Duration
        /// A fetch counts as failed when its session reports nothing for this long.
        public var fetchLimit: Duration
        /// A send counts as failed when its session reports nothing for this long; a batch can
        /// carry `batchBytes`.
        public var sendLimit: Duration
        /// At most this many records per sent batch, and at most about this many payload bytes.
        public var batchLimit: Int
        public var batchBytes: Int
        public var sleep: @Sendable (Duration) async throws -> Void
        public var now: @Sendable () -> ContinuousClock.Instant

        public init(
            retryDelays: [Duration] = [.seconds(15), .seconds(30), .seconds(60), .seconds(120), .seconds(300), .seconds(600)],
            storageRetryDelay: Duration = .seconds(600),
            hintDelay: Duration = .seconds(60),
            accountCheckLimit: Duration = .seconds(30),
            fetchLimit: Duration = .seconds(120),
            sendLimit: Duration = .seconds(600),
            batchLimit: Int = 100, batchBytes: Int = 32 << 20,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
        ) {
            self.retryDelays = retryDelays.isEmpty ? [.seconds(600)] : retryDelays
            self.storageRetryDelay = storageRetryDelay
            self.hintDelay = hintDelay
            self.accountCheckLimit = accountCheckLimit
            self.fetchLimit = fetchLimit
            self.sendLimit = sendLimit
            self.batchLimit = batchLimit
            self.batchBytes = batchBytes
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
    }

    private struct Running {
        let id: UUID
        let session: any CloudSession
        let accountID: String
        var hasZone = false
        var didRecreateZone = false
    }

    private enum FetchFailure {
        case network
        case other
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
    /// Saves and deletions refused for another reason than the account's, by the first refusal
    /// since their last success.
    private var failingRecords: [String: ContinuousClock.Instant] = [:]
    private var reportedFailingRecords: Set<String> = []
    /// One call delivers hints at a time: session callbacks, the send task and the command worker
    /// all update them, and two deliveries in flight could reach the engine out of order.
    private var isUpdatingHints = false
    private var hintsNeedUpdate = false
    /// Deletions refused for another reason than the account's: they have no document to show
    /// them on, so they count for the account as a whole.
    private var failingDeletions: Set<String> = []
    private var failingRecordsAccount: String?
    private var hintTask: Task<Void, Never>?
    private var hintDue: ContinuousClock.Instant?
    /// Index into `Options.retryDelays` of the next wait.
    private var retryAttempt = 0

    private var running: Running?
    private var candidateState: Data?
    /// Fetches and sends in progress, between their will and did events.
    private var operations = 0
    private var zoneFetchFailed = false
    /// Payloads of saves on their way, by record name, for the saved records' reports.
    private var inFlight: [String: Data] = [:]

    // Intents of the current account.
    /// Saves scheduled before the session runs.
    private var buffered: [SyncPendingChange] = []
    /// Deletions waiting for a fetch that started after they were scheduled: the generation of
    /// that fetch.
    private var awaitingFetch: [String: Int] = [:]
    private var retryLater: Set<SyncPendingChange> = []
    private var needsFetchRetry = false

    private var fetchGeneration = 0
    private var fetchTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var sendAgain = false
    private var fetchAgain = false
    private var ownFetchFailure: FetchFailure?
    private var ownFetchReportedFinish = false
    private var retryTask: Task<Void, Never>?
    /// Ends the running fetch or send when its session stays silent too long.
    private var watchdog: Task<Void, Never>?
    private var watchdogGeneration = 0

    /// The transport starts inactive; the engine turns it on with `setActive(_:)`, before or
    /// after `start(delegate:)`.
    /// - Parameter folder: Where the transport keeps its state; one subfolder per account.
    public init(backend: any CloudSyncBackend, folder: URL, options: Options = Options()) {
        self.backend = backend
        store = TransportStateStore(folder: folder)
        self.options = options
        (commands, commandSink) = AsyncStream.makeStream()
    }

    deinit {
        worker?.cancel()
        listener?.cancel()
        fetchTask?.cancel()
        sendTask?.cancel()
        retryTask?.cancel()
        hintTask?.cancel()
        watchdog?.cancel()
        commandSink.finish()
        running?.session.end()
    }

    // MARK: - SyncTransport

    public func start(delegate: any SyncTransportDelegate) async {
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
        }
        // Without a delegate, `start(delegate:)` reports the first status.
        if delegate != nil { commandSink.yield(.refresh(force: false)) }
    }

    public func schedule(_ changes: [SyncPendingChange], accountID: String) async {
        guard isActive, accountID == self.accountID else { return }
        var hasDeletion = false
        for change in changes {
            retryLater.remove(change)
            switch change {
            case .save:
                if running != nil {
                    addSaves([change])
                } else if !buffered.contains(change) {
                    buffered.append(change)
                }
            case .delete(let name):
                // Deleted only after a fetch, so the engine decides with the record as it is now.
                awaitingFetch[name] = fetchGeneration + 1
                hasDeletion = true
            }
        }
        if hasDeletion { requestFetch() }
    }

    // MARK: - Commands and signals

    private func process(_ command: Command) async {
        switch command {
        case .refresh(let force): await refresh(force: force)
        case .retry: await retryNow()
        case .checkHints: await updateHints()
        }
    }

    private func handle(_ signal: CloudSignal) {
        switch signal {
        case .accountChanged:
            commandSink.yield(.refresh(force: false))
        case .network(let isAvailable):
            isNetworkAvailable = isAvailable
            // The path tells nothing about the next attempt: that one shows whether it works.
            networkFailed = false
            commandSink.yield(.refresh(force: false))
        case .appBecameActive:
            if hasSomethingToRetry {
                commandSink.yield(.retry)
            } else {
                commandSink.yield(.refresh(force: false))
            }
        }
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
        let status = await checkAccount()
        // A command queued meanwhile handles a change of the switch or the delegate.
        guard isActive, delegate != nil else { return }
        let knownAccount = accountID ?? store.lastAccountID
        switch status {
        case .available(let id)?:
            accountCheckFailing = false
            if let running, running.accountID != id { endSession() }
            if accountID != id { switchAccount(to: id) }
            store.setLastAccountID(id)
            let wasAvailable = if case .available = reported { true } else { false }
            let current = availableStatus(id)
            guard await report(current, force: force) else { return }
            await updateHints()
            guard isActive, delegate != nil, accountID == id, accountChanges == changes else { return }
            if running == nil {
                startSession(accountID: id)
            } else if !wasAvailable, case .available = current {
                // Back from a pause: catch up with what changed meanwhile, and send what waited.
                requestFetch()
                requestSend()
            }
        case .noAccount?:
            await accountUnusable(.signedOut, force: force)
        case .temporarilyUnavailable?:
            await accountUnusable(.accountNeedsConfirmation, force: force)
        case .restricted?:
            await accountUnusable(.restricted, force: force)
        case .checkFailed(isNetwork: true)?:
            // A running session keeps its account.
            accountCheckFailing = false
            networkFailed = true
            scheduleRetry()
            await report(.paused(.noNetwork, accountID: knownAccount), force: force)
            await updateHints()
        case nil, .couldNotDetermine?, .checkFailed(isNetwork: false)?:
            if !isNetworkAvailable {
                accountCheckFailing = false
                await report(.paused(.noNetwork, accountID: knownAccount), force: force)
                await updateHints()
                return
            }
            // Nothing is known: the last status stays (before the first one the engine shows
            // that it is syncing) and a running session keeps its account.
            accountCheckFailing = true
            await noteFailure()
        }
    }

    private func accountUnusable(_ reason: SyncPauseReason, force: Bool) async {
        accountCheckFailing = false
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
        guard force || status != reported else { return true }
        reported = status
        return await deliver(.status(status))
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
        } catch {
            endSession()
            return false
        }
    }

    // MARK: - Accounts and sessions

    private func switchAccount(to id: String) {
        clearIntents()
        accountID = id
        isStorageFull = false
        networkFailed = false
        fetchFailing = false
        sendFailing = false
        failingRecords = [:]
        failingDeletions = []
    }

    private func leaveAccount() {
        endSession()
        clearIntents()
        accountID = nil
        fetchFailing = false
        sendFailing = false
        failingRecords = [:]
        failingDeletions = []
    }

    private func clearIntents() {
        buffered = []
        awaitingFetch = [:]
        retryLater = []
        needsFetchRetry = false
    }

    private func startSession(accountID id: String) {
        let sessionID = UUID()
        let session = backend.makeSession(id: sessionID, accountID: id, state: store.engineState(accountID: id), handler: self)
        running = Running(id: sessionID, session: session, accountID: id)
        candidateState = nil
        operations = 0
        zoneFetchFailed = false
        inFlight = [:]
        let saves = buffered
        buffered = []
        addSaves(saves)
        requestFetch()
    }

    /// Ends the session at once; the persisted state stays as it was before the last event that
    /// was not delivered.
    private func endSession() {
        guard let ended = running else { return }
        running = nil
        candidateState = nil
        operations = 0
        inFlight = [:]
        fetchTask?.cancel()
        fetchTask = nil
        sendTask?.cancel()
        sendTask = nil
        sendAgain = false
        fetchAgain = false
        disarmWatchdog()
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
        guard let running, let state = candidateState else { return }
        candidateState = nil
        store.saveEngineState(state, accountID: running.accountID)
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
        sendTask = Task { [weak self] in
            try? await session.sendPending()
            await self?.sendEnded(sessionID)
        }
        armWatchdog()
    }

    private func sendEnded(_ sessionID: UUID) async {
        guard running?.id == sessionID else { return }
        sendTask = nil
        armWatchdog()
        if !sendRoundFailed, sendFailing {
            sendFailing = false
            await updateHints()
        }
        if sendAgain {
            sendAgain = false
            requestSend()
        }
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
        ownFetchReportedFinish = false
        let generation = fetchGeneration
        let sessionID = running.id
        let session = running.session
        fetchTask = Task { [weak self] in
            var failure: FetchFailure?
            do {
                try await session.fetch()
            } catch let error as CloudOperationError where error.failure == .network {
                failure = .network
            } catch {
                failure = .other
            }
            await self?.ownFetchEnded(generation: generation, sessionID: sessionID, failure: failure)
        }
        armWatchdog()
    }

    private func ownFetchEnded(generation: Int, sessionID: UUID, failure thrown: FetchFailure?) async {
        guard running?.id == sessionID else { return }
        fetchTask = nil
        armWatchdog()
        switch thrown ?? ownFetchFailure {
        case nil:
            needsFetchRetry = false
            // Every fetch ends with fetchFinished, also when CloudKit sent no events for it.
            if !ownFetchReportedFinish {
                guard await deliver(.fetchFinished(accountID: running?.accountID ?? "")) else { return }
                guard running?.id == sessionID else { return }
            }
            await fetchWorked()
            guard running?.id == sessionID else { return }
            let due = awaitingFetch.filter { $0.value <= generation }.keys.sorted()
            for name in due { awaitingFetch[name] = nil }
            if !due.isEmpty { running?.session.add(due.map { .delete($0) }) }
        case .network?:
            needsFetchRetry = true
            await networkFailedNow()
        case .other?:
            needsFetchRetry = true
            fetchFailing = true
            await noteFailure()
        }
        if fetchAgain, running?.id == sessionID {
            fetchAgain = false
            requestFetch()
        }
    }

    // MARK: - Time limits

    /// Arms the watchdog for the running fetch or send, or disarms it when none runs. Every event
    /// of the session arms it again, so only silence counts.
    private func armWatchdog() {
        watchdog?.cancel()
        watchdog = nil
        guard running != nil, fetchTask != nil || sendTask != nil else { return }
        watchdogGeneration += 1
        let generation = watchdogGeneration
        let limit = sendTask != nil ? max(options.sendLimit, options.fetchLimit) : options.fetchLimit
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
    }

    /// The fetch or send did not answer in time: its session ends, so nothing it reports later is
    /// applied, and the retry starts a new session from the last persisted state.
    private func watchdogFired(_ generation: Int) async {
        guard generation == watchdogGeneration, running != nil else { return }
        let wasFetching = fetchTask != nil
        let wasSending = sendTask != nil
        guard wasFetching || wasSending else { return }
        endSession()
        if wasFetching {
            fetchFailing = true
            needsFetchRetry = true
        }
        if wasSending { sendFailing = true }
        await noteFailure()
    }

    // MARK: - Retrying

    private func scheduleRetry() {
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
        let changes = retryLater.sorted { "\($0)" < "\($1)" }
        retryLater = []
        addSaves(changes.filter { if case .save = $0 { true } else { false } })
        var needsFetch = needsFetchRetry || networkFailed
        for case .delete(let name) in changes {
            awaitingFetch[name] = fetchGeneration + 1
            needsFetch = true
        }
        if needsFetch, fetchTask == nil { requestFetch() }
        requestSend()
    }

    // MARK: - Failures and hints

    private var isFailing: Bool { accountCheckFailing || fetchFailing || sendFailing || !failingDeletions.isEmpty }

    /// After a failure of the account as a whole: tries again, and shows it once it is old enough.
    private func noteFailure() async {
        if failingSince == nil { failingSince = options.now() }
        scheduleRetry()
        await updateHints()
    }

    private func noteRecordFailure(_ name: String) {
        if failingRecords[name] == nil { failingRecords[name] = options.now() }
    }

    private func clearFailures() {
        accountCheckFailing = false
        fetchFailing = false
        sendFailing = false
        failingRecords = [:]
        failingDeletions = []
        retryAttempt = 0
    }

    private func fetchWorked() async {
        networkWorks()
        guard fetchFailing else { return }
        fetchFailing = false
        await updateHints()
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
        if !isFailing, !networkFailed, retryLater.isEmpty, failingRecords.isEmpty, !isStorageFull {
            retryAttempt = 0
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
        let accountID = current.accountID
        // The session answered: the running fetch or send is not silent.
        if fetchTask != nil || sendTask != nil { armWatchdog() }
        switch event {
        case .stateUpdate(let state):
            candidateState = state
            if operations == 0 { persistCandidate() }

        case .accountChange(let currentAccountID):
            // A fresh engine learning its own account is no change.
            guard currentAccountID != accountID else { return }
            accountChanges += 1
            endSession()
            commandSink.yield(.refresh(force: false))

        case .willFetch:
            operations += 1
            zoneFetchFailed = false

        case .willSend:
            operations += 1

        case .fetched(let changed, let deleted):
            guard !changed.isEmpty || !deleted.isEmpty else { return }
            guard await deliver(.fetched(changed: changed, deleted: deleted, accountID: accountID)), running?.id == id else { return }
            networkWorks()
            persistCandidate()

        case .zoneFetchEnded(let failure):
            switch failure {
            case nil, .zoneMissing?:
                // A zone that does not exist yet holds nothing to fetch.
                break
            case .zonePurged?:
                await zoneDeleted(.purged, sessionID: id)
            case .network?:
                zoneFetchFailed = true
                ownFetchFailure = .network
                // A fetch CKSyncEngine started on its own: nobody else handles its failure.
                if fetchTask == nil {
                    needsFetchRetry = true
                    await networkFailedNow()
                }
            case .account?:
                zoneFetchFailed = true
                ownFetchFailure = .other
                // The account check tells the user why.
                commandSink.yield(.refresh(force: false))
            case .some:
                zoneFetchFailed = true
                ownFetchFailure = .other
                if fetchTask == nil {
                    needsFetchRetry = true
                    fetchFailing = true
                    await noteFailure()
                }
            }

        case .didFetch:
            operations = max(0, operations - 1)
            if !zoneFetchFailed {
                ownFetchReportedFinish = true
                guard await deliver(.fetchFinished(accountID: accountID)), running?.id == id else { return }
                await fetchWorked()
                guard running?.id == id else { return }
            }
            persistCandidate()

        case .didSend:
            operations = max(0, operations - 1)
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
                await networkFailedNow()
            case .retriedByCloudKit:
                running?.hasZone = true
                sendFailing = true
                await noteFailure()
            case .account:
                running?.hasZone = true
                commandSink.yield(.refresh(force: false))
            default:
                // The saves fail with zoneMissing and come back here through retryLater.
                sendFailing = true
                await noteFailure()
            }
        }
    }

    public func session(_ id: UUID, batchFor pending: [SyncPendingChange]) async -> CloudBatch? {
        guard let current = running, current.id == id, case .available(let accountID)? = reported, accountID == current.accountID else {
            // Nothing goes out while paused; the changes stay pending and are scheduled again.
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
                } else {
                    current.session.remove([change])
                    failingRecords[name] = nil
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
                    failingDeletions.remove(name)
                }
            }
        }
        return batch.saves.isEmpty && batch.deletions.isEmpty ? nil : batch
    }

    // MARK: - Results

    private func networkWorks() {
        guard networkFailed else { return }
        networkFailed = false
        commandSink.yield(.refresh(force: false))
    }

    /// An attempt failed for lack of network: shown at once, probed on the backoff.
    private func networkFailedNow() async {
        scheduleRetry()
        guard !networkFailed else { return }
        networkFailed = true
        commandSink.yield(.refresh(force: false))
    }

    private func storageBecameFull() async {
        isStorageFull = true
        scheduleRetry()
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
        guard await deliver(event), running?.id == sessionID else { return }
        persistCandidate()
        await updateHints()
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
            case .account:
                needsAccountCheck = true
            case .retriedByCloudKit:
                // CKSyncEngine keeps it and tries again; shown if it keeps failing.
                noteRecordFailure(failed.name)
            case .zonePurged, .other:
                inFlight[failed.name] = nil
                retryLater.insert(change)
                needsRetry = true
                noteRecordFailure(failed.name)
                // A purged zone is reported by the next fetch.
                if failed.failure == .zonePurged { needsFetch = true }
            }
        }
        for failed in sent.failedDeletes {
            switch failed.failure {
            case .recordMissing, .zoneMissing, .zonePurged:
                // Already gone counts as deleted.
                deleted.append(failed.name)
            case .network:
                lacksNetwork = true
            case .account:
                needsAccountCheck = true
            case .retriedByCloudKit:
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
        if !saved.isEmpty || !deleted.isEmpty {
            networkWorks()
            if !zoneStillMissing { sendFailing = false }
        }
        persistCandidate()

        if needsRetry || !failingRecords.isEmpty { scheduleRetry() }
        if needsFetch { requestFetch() }
        if needsAccountCheck { commandSink.yield(.refresh(force: false)) }
        if lacksNetwork { await networkFailedNow() }
        if isFull { await storageBecameFull() }
        if zoneStillMissing {
            sendFailing = true
            sendRoundFailed = true
            await noteFailure()
        } else if !failingDeletions.isEmpty {
            await noteFailure()
        } else {
            await updateHints()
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
