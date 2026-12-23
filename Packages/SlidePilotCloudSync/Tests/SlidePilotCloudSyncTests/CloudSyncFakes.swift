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
        state.withLock {
            $0.accountReads += 1
            return $0.account
        }
    }

    func makeSession(id: UUID, accountID: String, state data: Data?, handler: any CloudSessionHandler) -> any CloudSession {
        let session = FakeSession(id: id, accountID: accountID, state: data, handler: handler, server: server)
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

/// One `CKSyncEngine`: holds pending changes as it would and reports what the test tells it to.
final class FakeSession: CloudSession {
    private struct State {
        var pending: [SyncPendingChange] = []
        var zoneSaves = 0
        var fetches = 0
        var sendRequests = 0
        var sendGate: CheckedContinuation<Void, Never>?
        var holdsSends = false
        var isEnded = false
        var failsFetches = false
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

    func setFailsFetches(_ fails: Bool) {
        state.withLock { $0.failsFetches = fails }
    }

    /// As `CKSyncEngine`: a later change of a record replaces an earlier one.
    func add(_ changes: [SyncPendingChange]) {
        state.withLock { state in
            for change in changes {
                state.pending.removeAll { Self.name(of: $0) == Self.name(of: change) }
                state.pending.append(change)
            }
        }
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
        let fails = state.withLock { state in
            state.fetches += 1
            return state.failsFetches
        }
        if fails { throw CancellationError() }
        await report(.willFetch)
        if let server {
            let changes = await server.changes(since: accountID, session: id)
            if !changes.changed.isEmpty || !changes.deleted.isEmpty {
                await report(.fetched(changed: changes.changed, deleted: changes.deleted))
            }
            await report(.zoneFetchEnded(nil))
        }
        await report(.didFetch)
    }

    func end() {
        state.withLock { $0.isEnded = true }
    }

    /// As `CKSyncEngine.sendChanges()`: sends one batch to the server.
    func sendPending() async throws {
        let holds = state.withLock { state in
            state.sendRequests += 1
            return state.holdsSends
        }
        if holds { await withCheckedContinuation { continuation in state.withLock { $0.sendGate = continuation } } }
        await send()
    }

    /// Sends wait in `sendPending` until `releaseSend()`.
    func setHoldsSends(_ holds: Bool) {
        state.withLock { $0.holdsSends = holds }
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

    private func checkStop(_ event: SyncTransportEvent?) throws {
        guard let stopsAt, stopsAt(event) else { return }
        self.stopsAt = nil
        throw SyncEngineStopped()
    }

    func transport(didReport event: SyncTransportEvent) async throws {
        try checkStop(event)
        events.append(event)
    }

    func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        try checkStop(nil)
        payloadRequests.append(name)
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
        events = []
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

/// A retry timer the test fires by hand. A cancelled sleep throws, as `Task.sleep` does.
final class ManualTimer: Sendable {
    private let waiting = Mutex<[UUID: CheckedContinuation<Void, any Error>]>([:])

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] _ in
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiting.withLock { $0[id] = continuation }
                    if Task.isCancelled { cancel(id) }
                }
            } onCancel: {
                cancel(id)
            }
        }
    }

    private func cancel(_ id: UUID) {
        waiting.withLock { $0.removeValue(forKey: id) }?.resume(throwing: CancellationError())
    }

    var isWaiting: Bool { waiting.withLock { !$0.isEmpty } }

    func fire() {
        let all = waiting.withLock { waiting in
            defer { waiting = [:] }
            return waiting.values
        }
        for continuation in all { continuation.resume() }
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
