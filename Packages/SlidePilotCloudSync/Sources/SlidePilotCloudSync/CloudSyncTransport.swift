import Foundation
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
/// - The engine state is persisted only where it cannot run ahead of what the delegate stored:
///   at once outside a fetch or send, else after the next delivered event or when the fetch or
///   send ends.
public actor CloudSyncTransport: SyncTransport, CloudSessionHandler {
    public struct Options: Sendable {
        /// How long a failed change, a failed fetch or a full iCloud storage waits before the
        /// transport tries again (also when the app becomes active).
        public var retryDelay: Duration
        /// At most this many records per sent batch, and at most about this many payload bytes.
        public var batchLimit: Int
        public var batchBytes: Int
        public var sleep: @Sendable (Duration) async throws -> Void

        public init(
            retryDelay: Duration = .seconds(600), batchLimit: Int = 100, batchBytes: Int = 32 << 20,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        ) {
            self.retryDelay = retryDelay
            self.batchLimit = batchLimit
            self.batchBytes = batchBytes
            self.sleep = sleep
        }
    }

    private enum Command: Sendable {
        /// Reads the account, reports the status, starts or ends the session. `force` reports the
        /// status also when it did not change.
        case refresh(force: Bool)
        case retry
    }

    private struct Running {
        let id: UUID
        let session: any CloudSession
        let accountID: String
        var hasZone = false
        var didRecreateZone = false
    }

    private let backend: any CloudSyncBackend
    private let store: TransportStateStore
    private let options: Options

    private weak var delegate: (any SyncTransportDelegate)?
    /// Starts inactive: no CloudKit call until `setActive(true)`, and none without a delegate.
    private var isActive = false
    /// Commands run one after another, so status reports keep their order.
    private let commands: AsyncStream<Command>
    private let commandSink: AsyncStream<Command>.Continuation
    private var worker: Task<Void, Never>?
    private var listener: Task<Void, Never>?

    /// The account of the last available account status; `nil` while there is none.
    private var accountID: String?
    private var reported: SyncTransportStatus?
    private var isNetworkAvailable = true
    /// A send or fetch failed for lack of network; ends with the next success.
    private var networkFailed = false
    private var isStorageFull = false
    /// Raised by every account change the engine reports, so a refresh that was suspended
    /// meanwhile does not start a session for the old account.
    private var accountChanges = 0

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
    private var ownFetchFailed = false
    private var ownFetchReportedFinish = false
    private var retryTask: Task<Void, Never>?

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
        }
    }

    private func handle(_ signal: CloudSignal) {
        switch signal {
        case .accountChanged:
            commandSink.yield(.refresh(force: false))
        case .network(let isAvailable):
            isNetworkAvailable = isAvailable
            if isAvailable { networkFailed = false }
            commandSink.yield(.refresh(force: false))
        case .appBecameActive:
            if isStorageFull || !retryLater.isEmpty || needsFetchRetry || retryTask != nil {
                commandSink.yield(.retry)
            }
            commandSink.yield(.refresh(force: false))
        }
    }

    private func refresh(force: Bool) async {
        guard delegate != nil else { return }
        guard isActive else {
            endSession()
            await report(.paused(.switchedOff, accountID: accountID ?? store.lastAccountID), force: force)
            return
        }
        let changes = accountChanges
        let status = await backend.accountStatus()
        // A command queued meanwhile handles a change of the switch or the delegate.
        guard isActive, delegate != nil else { return }
        switch status {
        case .available(let id):
            if let running, running.accountID != id { endSession() }
            if accountID != id { switchAccount(to: id) }
            store.setLastAccountID(id)
            let wasAvailable = if case .available = reported { true } else { false }
            let current = availableStatus(id)
            guard await report(current, force: force) else { return }
            guard isActive, delegate != nil, accountID == id, accountChanges == changes else { return }
            if running == nil {
                startSession(accountID: id)
            } else if !wasAvailable, case .available = current {
                // Back from a pause: catch up with what changed meanwhile, and send what waited.
                requestFetch()
                requestSend()
            }
        case .noAccount, .temporarilyUnavailable:
            leaveAccount()
            await report(.paused(.signedOut, accountID: nil), force: force)
        case .restricted:
            leaveAccount()
            await report(.paused(.iCloudOff, accountID: nil), force: force)
        case .couldNotDetermine:
            // Usually no network; a running session keeps its account.
            await report(.paused(.noNetwork, accountID: accountID ?? store.lastAccountID), force: force)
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
    }

    private func leaveAccount() {
        endSession()
        clearIntents()
        accountID = nil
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
        sendTask = Task { [weak self] in
            try? await session.sendPending()
            await self?.sendEnded(sessionID)
        }
    }

    private func sendEnded(_ sessionID: UUID) {
        guard running?.id == sessionID else { return }
        sendTask = nil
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
        ownFetchFailed = false
        ownFetchReportedFinish = false
        let generation = fetchGeneration
        let sessionID = running.id
        let session = running.session
        fetchTask = Task { [weak self] in
            let succeeded: Bool
            do {
                try await session.fetch()
                succeeded = true
            } catch {
                succeeded = false
            }
            await self?.ownFetchEnded(generation: generation, sessionID: sessionID, succeeded: succeeded)
        }
    }

    private func ownFetchEnded(generation: Int, sessionID: UUID, succeeded: Bool) async {
        guard running?.id == sessionID else { return }
        fetchTask = nil
        if succeeded, !ownFetchFailed {
            needsFetchRetry = false
            // Every fetch ends with fetchFinished, also when CloudKit sent no events for it.
            if !ownFetchReportedFinish {
                guard await deliver(.fetchFinished(accountID: running?.accountID ?? "")) else { return }
                guard running?.id == sessionID else { return }
            }
            let due = awaitingFetch.filter { $0.value <= generation }.keys.sorted()
            for name in due { awaitingFetch[name] = nil }
            if !due.isEmpty { running?.session.add(due.map { .delete($0) }) }
        } else {
            needsFetchRetry = true
            scheduleRetry()
        }
        if fetchAgain {
            fetchAgain = false
            requestFetch()
        }
    }

    // MARK: - Retrying

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let delay = options.retryDelay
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
        guard isActive, running != nil else {
            if wasFull { await refresh(force: true) }
            return
        }
        let changes = retryLater.sorted { "\($0)" < "\($1)" }
        retryLater = []
        addSaves(changes.filter { if case .save = $0 { true } else { false } })
        var needsFetch = needsFetchRetry
        for case .delete(let name) in changes {
            awaitingFetch[name] = fetchGeneration + 1
            needsFetch = true
        }
        if needsFetch { requestFetch() }
        requestSend()
        // Reporting the status again makes the engine schedule its pending saves.
        if wasFull { await refresh(force: true) }
    }

    // MARK: - CloudSessionHandler

    public func session(_ id: UUID, didReport event: CloudSessionEvent) async {
        guard let current = running, current.id == id else { return }
        let accountID = current.accountID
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
                ownFetchFailed = true
                networkFailed = true
                commandSink.yield(.refresh(force: false))
            case .some:
                zoneFetchFailed = true
                ownFetchFailed = true
                needsFetchRetry = true
                scheduleRetry()
            }

        case .didFetch:
            operations = max(0, operations - 1)
            if !zoneFetchFailed {
                ownFetchReportedFinish = true
                guard await deliver(.fetchFinished(accountID: accountID)), running?.id == id else { return }
                networkWorks()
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
            switch failure {
            case .quotaExceeded:
                await storageBecameFull()
            case .network:
                networkFailed = true
                commandSink.yield(.refresh(force: false))
            case .retriedByCloudKit:
                running?.hasZone = true
            default:
                // The saves fail with zoneMissing and come back here through retryLater.
                scheduleRetry()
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
        let event: SyncTransportEvent = switch reason {
        case .purged: .removedFromICloud(accountID: current.accountID)
        case .encryptedDataReset, .deleted: .encryptedDataReset(accountID: current.accountID)
        }
        guard await deliver(event), running?.id == sessionID else { return }
        persistCandidate()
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

        for record in sent.saved {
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
                conflicts.append(server)
            case .recordMissing:
                inFlight[failed.name] = nil
                missing.append(failed.name)
            case .zoneMissing:
                inFlight[failed.name] = nil
                resend.append(change)
            case .quotaExceeded:
                inFlight[failed.name] = nil
                isFull = true
                retryLater.insert(change)
            case .network:
                // CKSyncEngine keeps it pending and sends it when the network is back.
                lacksNetwork = true
            case .retriedByCloudKit:
                break
            case .zonePurged, .other:
                inFlight[failed.name] = nil
                retryLater.insert(change)
                needsRetry = true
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
            case .retriedByCloudKit:
                break
            case .quotaExceeded, .conflict, .other:
                retryLater.insert(.delete(failed.name))
                needsRetry = true
            }
        }

        if !resend.isEmpty {
            // The zone is gone: create it and keep the saves pending. A second time in one
            // session waits for the retry, so a zone that cannot be created does not loop.
            if running?.didRecreateZone == true {
                retryLater.formUnion(resend)
                needsRetry = true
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
        if !saved.isEmpty || !deleted.isEmpty { networkWorks() }
        persistCandidate()

        if needsRetry { scheduleRetry() }
        if needsFetch { requestFetch() }
        if lacksNetwork, !networkFailed {
            networkFailed = true
            commandSink.yield(.refresh(force: false))
        }
        if isFull { await storageBecameFull() }
    }
}
