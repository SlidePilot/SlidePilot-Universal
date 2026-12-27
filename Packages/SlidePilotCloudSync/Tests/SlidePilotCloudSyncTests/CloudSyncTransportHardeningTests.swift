import Foundation
import SlidePilotCore
import Synchronization
import Testing
@testable import SlidePilotCloudSync

/// Refetches, the send before the app leaves, the account check of every batch, events the engine
/// could not store, and fetches when the app becomes active (ADR 0025).
@Suite struct CloudSyncTransportHardeningTests {
    let folder = temporaryFolder()
    let keeper = Keeper()
    let timer = ManualTimer()
    let clock = FakeClock()

    func started(_ backend: FakeBackend = FakeBackend(), folder: URL? = nil) async -> (CloudSyncTransport, RecordingDelegate) {
        let options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        let transport = CloudSyncTransport(backend: backend, folder: folder ?? self.folder, options: options)
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        return (transport, delegate)
    }

    // MARK: - Refetch by name

    /// Outside a fetch, a refetch starts one at once: the zone first, then the names, each
    /// asked for once.
    @Test func aRefetchOutsideAFetchStartsOne() async throws {
        let server = FakeServer()
        let record = await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.clear()

        await transport.refetch(["r", "gone"], accountID: "A")
        await transport.refetch(["other"], accountID: "B")
        await eventually { await delegate.fetchFinishedCount == 1 }
        #expect(session.fetches == 2)
        #expect(session.recordFetches == [["r", "gone"]], "Another account's names are ignored")
        #expect(await delegate.events == [
            .fetched(changed: [record], deleted: ["gone"], accountID: "A"),
            .fetchFinished(accountID: "A"),
        ])

        // Asked once: the fetch after it does not fetch them again.
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 2 }
        #expect(session.recordFetches.count == 1)
    }

    /// The zone comes first: a fetch by name that hangs does not hold it back.
    @Test func aHangingFetchByNameDoesNotHoldBackTheZone() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        let gate = SendTurns()
        await gate.take()
        session.setRecordFetchHook { await gate.take() }
        let record = await server.put("new", payload: Data("n".utf8))

        await transport.refetch(["r"], accountID: "A")
        await eventually("The zone was fetched") { await delegate.events.contains(.fetched(changed: [record], deleted: [], accountID: "A")) }
        // The request by name follows the zone after its account check.
        await eventually { session.recordFetches == [["r"]] }
        #expect(await delegate.fetchFinishedCount == 1, "Finished only after the names")
        gate.give()
        await eventually { await delegate.fetchFinishedCount == 2 }
    }

    /// Names a fetch could not get are fetched again on the backoff, without a hint.
    @Test func namesStillOpenAtTheEndOfAFetchAreRetriedWithoutAHint() async throws {
        let server = FakeServer()
        let record = await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setRecordFetchFailure(.other)
        await delegate.clear()

        await transport.refetch(["r"], accountID: "A")
        await eventually { await delegate.fetchFinishedCount == 1 }
        await eventually("Retried on the backoff") { timer.isWaiting }
        #expect(!(await delegate.events.contains { if case .health(let health) = $0 { health != .fine } else { false } }))

        session.setRecordFetchFailure(nil)
        timer.fire()
        await eventually { await delegate.events.contains(.fetched(changed: [record], deleted: [], accountID: "A")) }
        #expect(session.recordFetches == [["r"], ["r"]])
    }

    /// Names that keep failing are no arrival, so the engine's limit never ends them: the
    /// backoff grows as for any failure, still without a hint.
    @Test func namesThatKeepFailingWaitLongerEachTime() async throws {
        let server = FakeServer()
        await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let options = CloudSyncTransport.Options(
            retryDelays: [.seconds(1), .seconds(2)], storageRetryDelay: .seconds(1), hintDelay: .seconds(60),
            accountCheckLimit: .seconds(30), fetchLimit: .seconds(120), sendLimit: .seconds(600), sleep: timer.sleep, now: clock.now
        )
        let transport = CloudSyncTransport(backend: backend, folder: folder, options: options)
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setRecordFetchFailure(.other)

        await transport.refetch(["r"], accountID: "A")
        await eventually("First wait") { timer.isWaiting(for: .seconds(1)) }
        timer.fire(.seconds(1))
        await eventually("Second wait, longer") { timer.isWaiting(for: .seconds(2)) }
        #expect(session.recordFetches == [["r"], ["r"]])
        #expect(!(await delegate.events.contains { if case .health(let health) = $0 { health != .fine } else { false } }))
    }

    // MARK: - Refetch everything

    @Test func refetchAllStartsFromNoStateUntilAFetchFinished() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await first.report(.stateUpdate(Data("old".utf8)))
        #expect(TransportStateStore(folder: folder).engineState(accountID: "A") == Data("old".utf8))

        await transport.refetchAll(accountID: "B")
        await settle()
        #expect(backend.sessions.count == 1, "Another account's request is ignored")

        backend.setNextSessionHoldsFetches(true)
        await transport.refetchAll(accountID: "A")
        await eventually { backend.sessions.count == 2 }
        #expect(first.isEnded)
        let fresh = try #require(backend.session)
        #expect(fresh.initialState == nil)
        // The engine schedules what waits again into the fresh session.
        await eventually { await delegate.statuses.count == 2 }

        // A relaunch before that fetch finished starts from no state again.
        let relaunched = FakeBackend()
        relaunched.setNextSessionHoldsFetches(true)
        let (_, other) = await started(relaunched)
        await eventually { relaunched.session != nil }
        let again = try #require(relaunched.session)
        #expect(again.initialState == nil)
        await again.report(.stateUpdate(Data("new".utf8)))
        await again.releaseFetch()
        await eventually { await other.fetchFinishedCount == 1 }

        // Done: the next launch resumes from the state.
        let later = FakeBackend()
        // The transport holds its delegate weakly.
        keeper.keep(await started(later).1)
        await eventually { later.session != nil }
        #expect(later.session?.initialState == Data("new".utf8))
    }

    @Test func aFullRefetchIsReportedFinishedOnce() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await delegate.clear()
        await transport.refetchAll(accountID: "A")
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 2 }
        let finished = await delegate.events.count { $0 == .fullRefetchFinished(accountID: "A") }
        #expect(finished == 1)
    }

    /// A full refetch is a fact of the account: one whose session ended midway goes on from
    /// the partial state and is still reported finished, without a relaunch.
    @Test func aFullRefetchCutShortIsReportedWhenItsResumedFetchFinishes() async throws {
        let backend = FakeBackend()
        backend.setNextSessionHoldsFetches(true)
        let (_, delegate) = await started(backend)
        await eventually { backend.session != nil }
        let first = try #require(backend.session)
        #expect(first.initialState == nil)
        await first.report(.stateUpdate(Data("partial".utf8)))

        await eventually { timer.isWaiting(for: .seconds(120)) }
        timer.fire(.seconds(120))
        await eventually { first.isEnded }
        await eventually("Retried on the backoff") { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        let resumed = try #require(backend.session)
        #expect(resumed.initialState == Data("partial".utf8))
        await resumed.releaseFetch()
        await eventually { await delegate.fetchFinishedCount == 1 }
        await eventually { await delegate.events.contains(.fullRefetchFinished(accountID: "A")) }
    }

    /// A report of the full refetch the engine could not store is made again by the next fetch.
    @Test func aFullRefetchReportNotStoredIsReportedAgain() async throws {
        let backend = FakeBackend()
        backend.setNextSessionHoldsFetches(true)
        let (_, delegate) = await started(backend)
        await eventually { backend.session != nil }
        let first = try #require(backend.session)
        await first.report(.stateUpdate(Data("partial".utf8)))
        await delegate.failToStore { $0 == .fullRefetchFinished(accountID: "A") }
        await first.releaseFetch()
        await eventually { first.isEnded }
        await delegate.clear()

        await eventually("Retried on the backoff") { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        let resumed = try #require(backend.session)
        #expect(resumed.initialState != nil)
        await resumed.releaseFetch()
        await eventually { await delegate.events.contains(.fullRefetchFinished(accountID: "A")) }
    }

    /// A state the disk refuses is tried once per event, not twice.
    @Test func aStateThatCannotBeWrittenIsTriedOnce() async throws {
        let attempts = Mutex(0)
        var store = TransportStateStore(folder: folder)
        store.refusesWrite = { url in
            guard url.lastPathComponent == "engine-state" else { return false }
            attempts.withLock { $0 += 1 }
            return true
        }
        let backend = FakeBackend()
        let transport = CloudSyncTransport(
            backend: backend, store: store, options: CloudSyncTransportTests.options(timer: timer, clock: clock)
        )
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        attempts.withLock { $0 = 0 }
        await session.report(.stateUpdate(Data("s".utf8)))
        #expect(attempts.withLock { $0 } == 1)
    }

    @Test func aPendingSaveArrivesInTheFreshSessionAfterRefetchAll() async throws {
        let backend = FakeBackend()
        let transport = CloudSyncTransport(
            backend: backend, folder: folder, options: CloudSyncTransportTests.options(timer: timer, clock: clock)
        )
        keeper.keep(transport)
        await transport.setActive(true)
        // Schedules its save each time it learns the account is available, as the engine does.
        let engine = ReportingScheduler(transport: transport)
        await transport.start(delegate: engine)
        await eventually { backend.session?.pending == [.save("r")] }
        let first = try #require(backend.session)

        await transport.refetchAll(accountID: "A")
        await eventually { backend.sessions.count == 2 }
        #expect(first.isEnded)
        await eventually { backend.session?.pending == [.save("r")] }
    }

    // MARK: - Send now

    @Test func sendNowWaitsForOneSendOfWhatIsPending() async throws {
        let backend = FakeBackend(server: FakeServer())
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        let requests = session.sendRequests

        // Nothing pending: no send.
        await transport.sendNow()
        #expect(session.sendRequests == requests)

        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.sendNow()
        #expect(session.sendRequests == requests + 1)
        #expect(session.pending.isEmpty)
        #expect(await delegate.events.contains { if case .saved(let records, _) = $0 { records.map(\.name) == ["a"] } else { false } })

        // Paused: nothing goes out.
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        await transport.schedule([.save("b")], accountID: "A")
        await transport.sendNow()
        #expect(session.sendRequests == requests + 1)
    }

    @Test func sendNowDuringASendWaitsForOneMoreSendAfterIt() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setHoldsSends(true)
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        let first = Flag()
        Task {
            await transport.sendNow()
            first.set()
        }
        await eventually { session.isSendHeld }

        // The running send may have started before this change.
        await delegate.setPayload(Data("b".utf8), for: "b")
        await transport.schedule([.save("b")], accountID: "A")
        let second = Flag()
        Task {
            await transport.sendNow()
            second.set()
        }
        await settle()
        session.releaseSend()
        await eventually { first.isSet }
        await eventually("One more send after it") { session.isSendHeld }
        #expect(!second.isSet)
        session.releaseSend()
        await eventually { second.isSet }
        #expect(session.sendRequests == 2)
    }

    @Test func sendNowWithASendThatHangsReturnsOnceTheTimeLimitEndsTheSession() async throws {
        let backend = FakeBackend(server: FakeServer())
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        // Held without an answer to cancelling, as a CKSyncEngine that hangs.
        session.setHoldsSends(true)
        await transport.schedule([.save("a")], accountID: "A")
        let done = Flag()
        Task {
            await transport.sendNow()
            done.set()
        }
        await eventually { session.isSendHeld }
        await eventually { timer.isWaiting(for: .seconds(600)) }
        timer.fire(.seconds(600))
        await eventually { session.isEnded }
        await eventually("sendNow returns") { done.isSet }
        session.releaseSend()
    }

    @Test func sendNowWithoutSessionReturns() async {
        let transport = CloudSyncTransport(backend: FakeBackend(), folder: folder)
        keeper.keep(transport)
        await transport.sendNow()
        await transport.setActive(true)
        await transport.sendNow()
    }

    // MARK: - Account of a batch

    @Test func aBatchGoesOutOnlyToTheAccountCloudKitReportsNow() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")

        // Changed without a signal yet: the cached status still says A.
        backend.account = .available(accountID: "B")
        #expect(await session.nextBatch() == nil)
        #expect(await delegate.payloadRequests.isEmpty)
        #expect(session.pending == [.save("a")])
    }

    /// An account check that tells nothing refuses the batch and tries the send again, so the
    /// save does not wait for the next edit.
    @Test func aBatchRefusedByAnInconclusiveCheckIsSentAgain() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data("a".utf8), for: "a")
        backend.account = .couldNotDetermine
        await transport.schedule([.save("a")], accountID: "A")
        #expect(await session.nextBatch() == nil)
        #expect(await server.record("a") == nil)

        backend.account = .available(accountID: "A")
        await eventually("Tried again on the backoff") { timer.isWaiting }
        timer.fire()
        await eventually { await server.record("a") != nil }
    }

    // MARK: - Events the engine could not store

    @Test func anEventNotStoredIsDeliveredAgainAndNoStatePastItIsPersisted() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.stateUpdate(Data("before".utf8)))
        let store = TransportStateStore(folder: folder)
        #expect(store.engineState(accountID: "A") == Data("before".utf8))

        let record = await server.put("s", payload: Data("s".utf8))
        await delegate.failToStore { if case .fetched = $0 { true } else { false } }
        await session.report(.willFetch)
        await session.report(.stateUpdate(Data("after".utf8)))
        await session.report(.fetched(changed: [record], deleted: []))
        await session.report(.didFetch)
        #expect(await delegate.notStored.count == 1)
        #expect(session.isEnded)
        #expect(store.engineState(accountID: "A") == Data("before".utf8))

        await eventually("Tried again on the backoff") { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        #expect(backend.session?.initialState == Data("before".utf8))
        await eventually("The change arrives again") {
            await delegate.events.contains { if case .fetched(let changed, _, _) = $0 { changed.contains(record) } else { false } }
        }
        #expect(!(await delegate.events.contains { if case .health(.notResponding) = $0 { true } else { false } }))
        #expect(store.engineState(accountID: "A") == Data("before".utf8))
    }

    @Test func aStateThatCouldNotBeWrittenIsWrittenLater() async throws {
        // A file where the account's folder goes: nothing can be written there.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let blocker = folder.appending(path: "A")
        try Data().write(to: blocker)
        let store = TransportStateStore(folder: folder)
        #expect(!store.saveEngineState(Data("x".utf8), accountID: "A"))

        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.stateUpdate(Data("1".utf8)))
        #expect(store.engineState(accountID: "A") == nil)

        try FileManager.default.removeItem(at: blocker)
        await session.report(.willSend)
        #expect(store.engineState(accountID: "A") == Data("1".utf8))
    }

    // MARK: - App activation

    @Test func becomingActiveFetchesAtMostEveryThirtySeconds() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)

        // Right after the launch fetch: none.
        backend.signal(.appBecameActive)
        await settle()
        #expect(session.fetches == 1)

        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { session.fetches == 2 }
        await eventually { await delegate.fetchFinishedCount == 2 }

        backend.signal(.appBecameActive)
        clock.advance(by: .seconds(29))
        backend.signal(.appBecameActive)
        await settle()
        #expect(session.fetches == 2)

        clock.advance(by: .seconds(1))
        backend.signal(.appBecameActive)
        await eventually { session.fetches == 3 }
    }
}

/// Set once by a task, read by the test.
final class Flag: Sendable {
    private let value = Mutex(false)

    var isSet: Bool { value.withLock { $0 } }

    func set() {
        value.withLock { $0 = true }
    }
}
