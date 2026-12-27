import Foundation
import SlidePilotCore
import Synchronization
import Testing
@testable import SlidePilotCloudSync

/// CloudKit as the transport sees it, driven by the test: the account, the sessions it made and
/// the signals.
final class FakeBackend: CloudSyncBackend {
    private struct State {
        var account: CloudAccountStatus
        var accountReads = 0
        var sessions: [FakeSession] = []
        var signals: AsyncStream<CloudSignal>.Continuation?
        var holdsAccountChecks = false
        var accountGates: [CheckedContinuation<Void, Never>] = []
        var newSessionsHoldFetches = false
        var nextAnswers: [CloudAccountStatus] = []
    }

    private let state: Mutex<State>
    /// The server sessions use for fetches and sends; nil: fetches find nothing.
    let server: FakeServer?

    init(account: CloudAccountStatus = .available(accountID: "A"), server: FakeServer? = nil) {
        state = Mutex(State(account: account))
        self.server = server
    }

    var account: CloudAccountStatus {
        get { state.withLock { $0.account } }
        set { state.withLock { $0.account = newValue } }
    }

    var accountReads: Int { state.withLock { $0.accountReads } }
    var sessions: [FakeSession] { state.withLock { $0.sessions } }
    var session: FakeSession? { sessions.last }

    func accountStatus() async -> CloudAccountStatus {
        let holds = state.withLock {
            $0.accountReads += 1
            return $0.holdsAccountChecks
        }
        if holds {
            await withCheckedContinuation { continuation in state.withLock { $0.accountGates.append(continuation) } }
        }
        return state.withLock { $0.nextAnswers.isEmpty ? $0.account : $0.nextAnswers.removeFirst() }
    }

    /// The next account checks answer these, one each, before `account` again: a check that
    /// tells something else than the one after it.
    func answerNextChecks(_ answers: [CloudAccountStatus]) {
        state.withLock { $0.nextAnswers = answers }
    }

    /// Account checks wait until `releaseAccountChecks()`.
    func setHoldsAccountChecks(_ holds: Bool) {
        state.withLock { $0.holdsAccountChecks = holds }
    }

    var heldAccountChecks: Int { state.withLock { $0.accountGates.count } }

    /// Sessions made from now on hold their fetches.
    func setNextSessionHoldsFetches(_ holds: Bool) {
        state.withLock { $0.newSessionsHoldFetches = holds }
    }

    func releaseAccountChecks() {
        let gates = state.withLock { state in
            defer { state.accountGates = [] }
            return state.accountGates
        }
        for gate in gates { gate.resume() }
    }

    func makeSession(id: UUID, accountID: String, state data: Data?, handler: any CloudSessionHandler) -> any CloudSession {
        let session = FakeSession(id: id, accountID: accountID, state: data, handler: handler, server: server)
        if state.withLock({ $0.newSessionsHoldFetches }) { session.setHoldsFetches(true) }
        state.withLock { $0.sessions.append(session) }
        return session
    }

    func signals() -> AsyncStream<CloudSignal> {
        let (stream, continuation) = AsyncStream<CloudSignal>.makeStream()
        state.withLock { $0.signals = continuation }
        return stream
    }

    func signal(_ signal: CloudSignal) {
        _ = state.withLock { $0.signals?.yield(signal) }
    }
}

extension FakeBackend {
    /// The newest session, once one was made: the available status is reported before that, so
    /// a test that waited only for the status can come too early.
    func firstSession(sourceLocation: SourceLocation = #_sourceLocation) async throws -> FakeSession {
        await eventually("A session is made", sourceLocation: sourceLocation) { self.session != nil }
        return try #require(session, sourceLocation: sourceLocation)
    }
}

/// One at a time, in the order asked: `CKSyncEngine` sends one batch and reports its result
/// before it asks for the next.
final class SendTurns: Sendable {
    private let state = Mutex<(isBusy: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    func take() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isFree = state.withLock { state in
                guard state.isBusy else {
                    state.isBusy = true
                    return true
                }
                state.waiting.append(continuation)
                return false
            }
            if isFree { continuation.resume() }
        }
    }

    func give() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiting.isEmpty else {
                state.isBusy = false
                return nil
            }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}

/// One `CKSyncEngine`: holds pending changes as it would and reports what the test tells it to.
final class FakeSession: CloudSession {
    private let turns = SendTurns()
    private struct State {
        var pending: [SyncPendingChange] = []
        var zoneSaves = 0
        var fetches = 0
        var sendRequests = 0
        var sendGate: CheckedContinuation<Void, Never>?
        var holdsSends = false
        var isEnded = false
        var fetchFailure: CloudFailure?
        var holdsFetches = false
        var fetchGate: CheckedContinuation<Void, Never>?
        var sendFailure: CloudFailure?
        var lateFetchFailure: CloudFailure?
        var sendsWhenAdded = false
        var automaticSends = 0
        var recordFetches: [Set<String>] = []
        var recordFetchFailure: CloudFailure?
        var recordFetchHook: (@Sendable () async -> Void)?
    }

    let id: UUID
    let accountID: String
    let initialState: Data?
    private let handler: any CloudSessionHandler
    private let server: FakeServer?
    private let state = Mutex(State())

    init(id: UUID, accountID: String, state: Data?, handler: any CloudSessionHandler, server: FakeServer?) {
        self.id = id
        self.accountID = accountID
        initialState = state
        self.handler = handler
        self.server = server
    }

    var pending: [SyncPendingChange] { state.withLock { $0.pending } }
    var zoneSaves: Int { state.withLock { $0.zoneSaves } }
    var fetches: Int { state.withLock { $0.fetches } }
    var sendRequests: Int { state.withLock { $0.sendRequests } }
    var isEnded: Bool { state.withLock { $0.isEnded } }
    /// The names of every `fetchRecords(named:)`, in order.
    var recordFetches: [Set<String>] { state.withLock { $0.recordFetches } }
    var hasPendingChanges: Bool { !pending.isEmpty }

    func setFailsFetches(_ fails: Bool) {
        setFetchFailure(fails ? .other : nil)
    }

    /// The next fetches throw `CloudOperationError(failure)`; nil: they work.
    func setFetchFailure(_ failure: CloudFailure?) {
        state.withLock { $0.fetchFailure = failure }
    }

    /// Fetches wait in `fetch` until `releaseFetch()`.
    func setHoldsFetches(_ holds: Bool) {
        state.withLock { $0.holdsFetches = holds }
    }

    var isFetchHeld: Bool { state.withLock { $0.fetchGate != nil } }

    /// Waits until a fetch is held, so a release never comes too early and is lost.
    func releaseFetch(sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("A fetch is held", sourceLocation: sourceLocation) { self.isFetchHeld }
        state.withLock { state in
            defer { state.fetchGate = nil }
            return state.fetchGate
        }?.resume()
    }

    /// As `CKSyncEngine`: a later change of a record replaces an earlier one.
    func add(_ changes: [SyncPendingChange]) {
        state.withLock { state in
            for change in changes {
                state.pending.removeAll { Self.name(of: $0) == Self.name(of: change) }
                state.pending.append(change)
            }
        }
        if state.withLock({ $0.sendsWhenAdded }) { Task { await sendAutomatically() } }
    }

    /// Every added change is sent at once, as `CKSyncEngine` does on its own: a failure for lack
    /// of network arrives as an event and the changes stay pending.
    func setSendsWhenAdded(_ sends: Bool) {
        state.withLock { $0.sendsWhenAdded = sends }
    }

    var automaticSends: Int { state.withLock { $0.automaticSends } }

    private func sendAutomatically() async {
        state.withLock { $0.automaticSends += 1 }
        guard state.withLock({ $0.sendFailure }) != nil else {
            await send()
            return
        }
        await report(.willSend)
        let failed = pending.compactMap { change -> CloudSentChanges.Failed? in
            if case .save(let name) = change { .init(name: name, failure: .network) } else { nil }
        }
        await report(.sent(CloudSentChanges(failedSaves: failed)))
        await report(.didSend)
    }

    func remove(_ changes: [SyncPendingChange]) {
        state.withLock { state in state.pending.removeAll { changes.contains($0) } }
    }

    func removeAllPending() {
        state.withLock { $0.pending = [] }
    }

    func saveZone() {
        state.withLock { $0.zoneSaves += 1 }
    }

    /// Reports what the server holds since this session's last fetch, between will and did.
    func fetch() async throws {
        let (failure, holds) = state.withLock { state in
            state.fetches += 1
            return (state.fetchFailure, state.holdsFetches)
        }
        if let failure { throw CloudOperationError(failure) }
        if holds { await withCheckedContinuation { continuation in state.withLock { $0.fetchGate = continuation } } }
        await report(.willFetch)
        if let server, state.withLock({ $0.lateFetchFailure == nil }) {
            let changes = await server.changes(since: accountID, session: id)
            if !changes.changed.isEmpty || !changes.deleted.isEmpty {
                await report(.fetched(changed: changes.changed, deleted: changes.deleted))
            }
            await report(.zoneFetchEnded(nil))
        }
        await report(.didFetch)
        if let late = state.withLock({ $0.lateFetchFailure }) { throw CloudOperationError(late) }
    }

    /// As CKSyncEngine when the database stage fails: the fetch reports its start and end with no
    /// zone event, then throws.
    func setLateFetchFailure(_ failure: CloudFailure?) {
        state.withLock { $0.lateFetchFailure = failure }
    }

    func end() {
        state.withLock { $0.isEnded = true }
    }

    /// The server's records of these names; without a server none is known, so none is answered.
    func fetchRecords(named names: Set<String>) async throws -> CloudFetchedRecords {
        let (failure, hook) = state.withLock { state in
            state.recordFetches.append(names)
            return (state.recordFetchFailure, state.recordFetchHook)
        }
        if let failure { throw CloudOperationError(failure) }
        var result = CloudFetchedRecords()
        if let server {
            for name in names.sorted() {
                if let record = await server.record(name) { result.changed.append(record) } else { result.missing.append(name) }
            }
        }
        // Runs after the server answered, before the answer reaches the transport.
        await hook?()
        return result
    }

    /// The next fetches by name throw `CloudOperationError(failure)`; nil: they work.
    func setRecordFetchFailure(_ failure: CloudFailure?) {
        state.withLock { $0.recordFetchFailure = failure }
    }

    /// Runs in every fetch by name between the server's answer and its return.
    func setRecordFetchHook(_ hook: (@Sendable () async -> Void)?) {
        state.withLock { $0.recordFetchHook = hook }
    }

    /// As `CKSyncEngine.sendChanges()`: sends one batch to the server.
    func sendPending() async throws {
        let holds = state.withLock { state in
            state.sendRequests += 1
            return state.holdsSends
        }
        if holds { await withCheckedContinuation { continuation in state.withLock { $0.sendGate = continuation } } }
        if let failure = state.withLock({ $0.sendFailure }) { throw CloudOperationError(failure) }
        await send()
    }

    /// The next sends throw `CloudOperationError(failure)` as a whole; nil: they work.
    func setSendFailure(_ failure: CloudFailure?) {
        state.withLock { $0.sendFailure = failure }
    }

    /// Sends wait in `sendPending` until `releaseSend()`.
    func setHoldsSends(_ holds: Bool) {
        state.withLock { $0.holdsSends = holds }
    }

    /// Fires the time limit until it ended this session: every event of a fetch or send still
    /// running arms the limit again, so a single shot can hit a timer that was just replaced.
    func timeOut(_ timer: ManualTimer, after limit: Duration, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("The time limit ends the session", sourceLocation: sourceLocation) {
            if !self.isEnded { timer.fire(limit) }
            return self.isEnded
        }
    }

    var isSendHeld: Bool { state.withLock { $0.sendGate != nil } }

    func releaseSend() {
        state.withLock { state in
            defer { state.sendGate = nil }
            return state.sendGate
        }?.resume()
    }

    // MARK: - Driven by the test

    func report(_ event: CloudSessionEvent) async {
        guard !isEnded else { return }
        await handler.session(id, didReport: event)
    }

    /// Asks for a batch as `CKSyncEngine` does, and removes what goes out from the pending ones.
    func nextBatch() async -> CloudBatch? {
        guard !isEnded else { return nil }
        let batch = await handler.session(id, batchFor: pending)
        if let batch {
            let sent = Set(batch.saves.map { SyncPendingChange.save($0.name) } + batch.deletions.map { .delete($0) })
            state.withLock { state in state.pending.removeAll { sent.contains($0) } }
        }
        return batch
    }

    /// Sends one batch to the server and reports the result, as `CKSyncEngine` would.
    @discardableResult
    func send() async -> CloudBatch? {
        guard let server else { return nil }
        await turns.take()
        defer { turns.give() }
        await report(.willSend)
        let batch = await nextBatch()
        if let batch {
            let sent = await server.apply(batch)
            await report(.sent(sent))
        }
        await report(.didSend)
        return batch
    }

    private static func name(of change: SyncPendingChange) -> String {
        switch change {
        case .save(let name), .delete(let name): name
        }
    }
}

/// The zone `Decks` of one account, with change tags as the server's system fields would be.
actor FakeServer {
    private var records: [String: SyncFetchedRecord] = [:]
    private var log: [String] = []
    private var positions: [UUID: Int] = [:]
    private var nextTag = 1

    func apply(_ batch: CloudBatch) -> CloudSentChanges {
        var sent = CloudSentChanges()
        for outgoing in batch.saves {
            if let current = records[outgoing.name], current.changeTag != outgoing.changeTag {
                sent.failedSaves.append(.init(name: outgoing.name, failure: .conflict(current)))
            } else if records[outgoing.name] == nil, outgoing.changeTag != nil {
                sent.failedSaves.append(.init(name: outgoing.name, failure: .recordMissing))
            } else {
                let tag = "tag-\(nextTag)"
                nextTag += 1
                records[outgoing.name] = SyncFetchedRecord(name: outgoing.name, payload: outgoing.payload, changeTag: tag)
                log.append(outgoing.name)
                sent.saved.append(.init(name: outgoing.name, changeTag: tag))
            }
        }
        for name in batch.deletions {
            records[name] = nil
            log.append(name)
            sent.deleted.append(name)
        }
        return sent
    }

    /// As another device writes it.
    @discardableResult
    func put(_ name: String, payload: Data) -> SyncFetchedRecord {
        let record = SyncFetchedRecord(name: name, payload: payload, changeTag: "tag-\(nextTag)")
        nextTag += 1
        records[name] = record
        log.append(name)
        return record
    }

    func record(_ name: String) -> SyncFetchedRecord? { records[name] }
    var allRecords: [SyncFetchedRecord] { records.values.sorted { $0.name < $1.name } }

    func changes(since account: String, session: UUID) -> (changed: [SyncFetchedRecord], deleted: [String]) {
        let start = positions[session] ?? 0
        positions[session] = log.count
        var seen: Set<String> = []
        var changed: [SyncFetchedRecord] = []
        var deleted: [String] = []
        for name in log[min(start, log.count)...].reversed() where seen.insert(name).inserted {
            if let record = records[name] { changed.append(record) } else { deleted.append(name) }
        }
        return (changed.reversed(), deleted.reversed())
    }
}

/// The engine as the transport sees it: records every event and answers as told.
actor RecordingDelegate: SyncTransportDelegate {
    private(set) var events: [SyncTransportEvent] = []
    var payloads: [String: Data] = [:]
    var changeTags: [String: String] = [:]
    var deletes: Set<String> = []
    private(set) var payloadRequests: [String] = []
    private(set) var deleteRequests: [String] = []
    /// The next call that matches throws `SyncEngineStopped`, once.
    private var stopsAt: (@Sendable (SyncTransportEvent?) -> Bool)?
    /// The next event that matches throws `SyncEventNotStored`, once (handled, not on disk).
    private var failsToStoreAt: (@Sendable (SyncTransportEvent) -> Bool)?

    /// Runs while a payload is built, as the engine's queue takes its time.
    private var onPayload: (@Sendable () -> Void)?

    func setOnPayload(_ action: (@Sendable () -> Void)?) {
        onPayload = action
    }

    func setPayload(_ payload: Data?, for name: String, changeTag: String? = nil) {
        payloads[name] = payload
        changeTags[name] = changeTag
    }

    func setDeletes(_ name: String, _ deletes: Bool) {
        if deletes { self.deletes.insert(name) } else { self.deletes.remove(name) }
    }

    /// `nil` in the predicate stands for a payload request.
    func stop(at predicate: @escaping @Sendable (SyncTransportEvent?) -> Bool) {
        stopsAt = predicate
    }

    func failToStore(at predicate: @escaping @Sendable (SyncTransportEvent) -> Bool) {
        failsToStoreAt = predicate
    }

    private func checkStop(_ event: SyncTransportEvent?) throws {
        guard let stopsAt, stopsAt(event) else { return }
        self.stopsAt = nil
        throw SyncEngineStopped()
    }

    func transport(didReport event: SyncTransportEvent) async throws {
        defer { handled.append(event) }
        try checkStop(event)
        if let failsToStoreAt, failsToStoreAt(event) {
            self.failsToStoreAt = nil
            // Handled in memory: the engine saw it, as a real one would.
            notStored.append(event)
            throw SyncEventNotStored()
        }
        events.append(event)
    }

    /// Events whose delivery ended: only then does the transport go on.
    private(set) var handled: [SyncTransportEvent] = []

    /// Events that threw `SyncEventNotStored`.
    private(set) var notStored: [SyncTransportEvent] = []

    func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        try checkStop(nil)
        payloadRequests.append(name)
        onPayload?()
        return payloads[name].map { SyncOutgoingRecord(name: name, payload: $0, changeTag: changeTags[name]) }
    }

    func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool {
        deleteRequests.append(name)
        return deletes.contains(name)
    }

    var statuses: [SyncTransportStatus] {
        events.compactMap { if case .status(let status) = $0 { status } else { nil } }
    }

    var fetchFinishedCount: Int {
        events.count { if case .fetchFinished = $0 { true } else { false } }
    }

    func clear() {
        handled = []
        events = []
    }

    /// Waits for the last event of an account's first fetch, which comes after its
    /// `fetchFinished`: for tests that then compare or clear the events.
    func firstFetchEnded(accountID: String = "A", sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("The first fetch ended", sourceLocation: sourceLocation) {
            await self.handled.contains(.fullRefetchFinished(accountID: accountID))
        }
    }
}

/// Waits until `condition` holds; the transport works in tasks of its own.
func eventually(
    _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @Sendable () async -> Bool
) async {
    for _ in 0..<2000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(comment ?? "Condition not met in time", sourceLocation: sourceLocation)
}

/// Lets the transport's tasks run, for checks that nothing happens.
func settle() async {
    for _ in 0..<20 {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(2))
    }
}

/// Timers the test fires by hand, by their duration. A cancelled sleep throws, as `Task.sleep`
/// does. `fire()` and `isWaiting` concern the retry wait the tests use (one second).
final class ManualTimer: Sendable {
    private let waiting = Mutex<[UUID: (duration: Duration, continuation: CheckedContinuation<Void, any Error>)]>([:])
    let retry: Duration

    init(retry: Duration = .seconds(1)) {
        self.retry = retry
    }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiting.withLock { $0[id] = (duration, continuation) }
                    if Task.isCancelled { cancel(id) }
                }
            } onCancel: {
                cancel(id)
            }
        }
    }

    private func cancel(_ id: UUID) {
        waiting.withLock { $0.removeValue(forKey: id) }?.continuation.resume(throwing: CancellationError())
    }

    var isWaiting: Bool { isWaiting(for: retry) }

    func isWaiting(for duration: Duration) -> Bool {
        waiting.withLock { $0.values.contains { $0.duration == duration } }
    }

    /// The durations of all sleeps that wait now.
    var waitingDurations: [Duration] { waiting.withLock { $0.values.map(\.duration).sorted() } }

    func fire() {
        fire(retry)
    }

    func fire(_ duration: Duration) {
        let due = waiting.withLock { waiting in
            let ids = waiting.filter { $0.value.duration == duration }.map(\.key)
            return ids.compactMap { waiting.removeValue(forKey: $0)?.continuation }
        }
        for continuation in due { continuation.resume() }
    }
}

/// A clock the test moves forward.
final class FakeClock: Sendable {
    private let start = ContinuousClock.now
    private let offset = Mutex(Duration.zero)

    var now: @Sendable () -> ContinuousClock.Instant {
        { [self] in start + offset.withLock { $0 } }
    }

    func advance(by duration: Duration) {
        offset.withLock { $0 += duration }
    }
}

func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "CloudSyncTests-\(UUID().uuidString)")
}

final class Keeper: Sendable {
    private let objects = Mutex<[any Sendable]>([])

    func keep(_ object: any Sendable) {
        objects.withLock { $0.append(object) }
    }
}
