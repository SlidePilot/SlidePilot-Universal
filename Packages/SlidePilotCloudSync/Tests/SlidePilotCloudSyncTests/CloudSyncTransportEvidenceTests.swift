import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// A delegate whose engine edits a record while its payload is asked for: the answer (nothing to
/// send) is older than the save scheduled meanwhile.
actor EditsWhileAsked: SyncTransportDelegate {
    private(set) var events: [SyncTransportEvent] = []
    private var transport: CloudSyncTransport?

    func attach(_ transport: CloudSyncTransport) {
        self.transport = transport
    }

    func transport(didReport event: SyncTransportEvent) async throws {
        events.append(event)
    }

    func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        await transport?.schedule([.save(name)], accountID: accountID)
        return nil
    }

    func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool {
        true
    }
}

/// The second review of PR 446 (#445): a fetch counts as finished only with evidence, failures
/// end with the switch, and the remaining edge cases of retries and time limits.
@Suite struct CloudSyncTransportEvidenceTests {
    let folder = temporaryFolder()
    let keeper = Keeper()
    let timer = ManualTimer()
    let clock = FakeClock()

    func started(
        _ backend: FakeBackend, delegate: some SyncTransportDelegate, options: CloudSyncTransport.Options? = nil
    ) async -> CloudSyncTransport {
        let options = options ?? CloudSyncTransportTests.options(timer: timer, clock: clock)
        let transport = CloudSyncTransport(backend: backend, folder: folder, options: options)
        keeper.keep(transport)
        await transport.setActive(true)
        await transport.start(delegate: delegate)
        return transport
    }

    func healths(_ delegate: RecordingDelegate) async -> [SyncTransportHealth] {
        await delegate.events.compactMap { if case .health(let health) = $0 { health } else { nil } }
    }

    func failing(_ delegate: RecordingDelegate) async -> Set<String>? {
        await delegate.events.compactMap { if case .recordsFailing(let names, _) = $0 { names } else { nil } }.last
    }

    var growingOptions: CloudSyncTransport.Options {
        var options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        options.retryDelays = [.seconds(1), .seconds(2), .seconds(3)]
        return options
    }

    // MARK: - A. A fetch is finished only with evidence

    /// The database stage fails: CKSyncEngine reports the fetch's start and end with no zone
    /// event, then `fetchChanges()` throws. Not finished, shown, and the wait grows.
    @Test func anOwnFetchThatThrowsAfterItsEndIsNotFinished() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate, options: growingOptions)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setLateFetchFailure(.other)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { await healths(delegate) == [.retrying] }
        await eventually { timer.isWaiting(for: .seconds(1)) }
        timer.fire(.seconds(1))
        await eventually("Each failed attempt waits longer") { timer.isWaiting(for: .seconds(2)) }
        #expect(await delegate.fetchFinishedCount == 1, "No decision against a stale list")
        #expect(!session.pending.contains(.delete("d")))

        session.setLateFetchFailure(nil)
        timer.fire(.seconds(2))
        await eventually { await delegate.fetchFinishedCount == 2 }
        await eventually { await healths(delegate) == [.retrying, .fine] }
    }

    @Test func aFetchCloudKitStartedItselfIsFinishedOnlyWithItsZoneStage() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.willFetch)
        await session.report(.didFetch)
        await settle()
        #expect(await delegate.fetchFinishedCount == 1, "No zone stage proves nothing")
        await session.report(.willFetch)
        await session.report(.zoneFetchEnded(nil))
        await session.report(.didFetch)
        await eventually { await delegate.fetchFinishedCount == 2 }
    }

    // MARK: - B. Failures end with the switch

    /// Off and on again while the worker waits for an account check: the off is never seen by
    /// the worker, and the failure must not outlive it.
    @Test func aQuickOffAndOnDuringAnAccountCheckEndsTheFailures() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.zoneSaveFailed(.other))
        await eventually { await healths(delegate) == [.retrying] }
        backend.setHoldsAccountChecks(true)
        backend.signal(.accountChanged)
        await eventually { backend.heldAccountChecks == 1 }
        await transport.setActive(false)
        await transport.setActive(true)
        backend.setHoldsAccountChecks(false)
        backend.releaseAccountChecks()
        await eventually { await healths(delegate) == [.retrying, .fine] }
    }

    // MARK: - C. Edge cases

    /// C1: a whole send that throws a failure of single records leaves a retry behind it.
    @Test func aWholeSendThrowingARecordFailureIsTriedAgain() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setSendFailure(.recordMissing)
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { timer.isWaiting }
    }

    /// C2: a deletion scheduled after a save that waits for a retry is not replaced by it.
    @Test func aDeletionAfterARetriedSaveIsKept() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .other)])))
        await eventually { timer.isWaiting }
        await transport.schedule([.delete("a")], accountID: "A")
        await eventually { session.pending.contains(.delete("a")) }
        timer.fire()
        await settle()
        #expect(session.pending.contains(.delete("a")))
        #expect(!session.pending.contains(.save("a")))
    }

    /// C3: the zone missing a second time in one session is saved again by the retry.
    @Test func aZoneMissingTwiceIsSavedAgainOnTheRetry() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        let zoneSaves = session.zoneSaves
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .zoneMissing)])))
        await eventually { session.zoneSaves == zoneSaves + 1 }
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .zoneMissing)])))
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually("The retry saves the zone first") { session.zoneSaves == zoneSaves + 2 }
    }

    /// C4: the account check says A, the engine says another account: the new session starts on
    /// the backoff, and the wait grows while they keep disagreeing.
    @Test func anEngineThatDisagreesWithTheAccountCheckWaitsLonger() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate, options: growingOptions)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await backend.session?.report(.accountChange(currentAccountID: "B"))
        await eventually { timer.isWaiting(for: .seconds(1)) }
        #expect(backend.sessions.count == 1, "No session at once")
        // The engine says so again before its first fetch works.
        backend.setNextSessionHoldsFetches(true)
        timer.fire(.seconds(1))
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        await eventually { second.isFetchHeld }
        await second.report(.accountChange(currentAccountID: "B"))
        await eventually("The wait grows") { timer.isWaiting(for: .seconds(2)) }
        #expect(backend.sessions.count == 2)
        await second.releaseFetch()
    }

    /// C4: while the two disagree, a pause that ended is still told, though no session starts.
    @Test func aDisagreementStillTellsThatAPauseEnded() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await backend.session?.report(.accountChange(currentAccountID: "B"))
        await eventually { timer.isWaiting }
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        #expect(backend.sessions.count == 1, "No session at once")
    }

    /// C5: a save the engine scheduled again while its payload was asked for stays pending.
    @Test func aSaveScheduledWhileItsPayloadIsAskedForIsNotWithdrawn() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = EditsWhileAsked()
        let transport = await started(backend, delegate: delegate)
        await delegate.attach(transport)
        await eventually { await delegate.events.contains { if case .fetchFinished = $0 { true } else { false } } }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        _ = await session.nextBatch()
        #expect(session.pending.contains(.save("a")))
    }

    /// C6: a record CloudKit was retrying itself ended with its session; the engine no longer
    /// needs it, so it is no hint any more.
    @Test func aRecordCloudKitRetriedEndsWithItsSession() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .retriedByCloudKit)])))
        await eventually { timer.isWaiting(for: .seconds(60)) }
        clock.advance(by: .seconds(60))
        timer.fire(.seconds(60))
        await eventually { await failing(delegate) == ["a"] }
        await session.report(.willSend)
        await eventually { timer.isWaiting(for: .seconds(600)) }
        timer.fire(.seconds(600))
        await eventually { session.isEnded }
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        await eventually { await failing(delegate) == [] }
    }

    /// C7: a delegate that takes over without a stop gets the health shown now.
    @Test func aNewDelegateGetsTheHealthAgain() async throws {
        let backend = FakeBackend()
        let first = RecordingDelegate()
        let transport = await started(backend, delegate: first)
        await eventually { await first.fetchFinishedCount == 1 }
        await backend.session?.report(.zoneSaveFailed(.other))
        await eventually { await healths(first) == [.retrying] }
        let second = RecordingDelegate()
        await transport.start(delegate: second)
        await eventually { await healths(second) == [.retrying] }
    }

    /// C8: a save refused for another reason fetches on the retry, so the engine sees the
    /// server's record; not at once, or a save refused again and again would loop.
    @Test func aRefusedSaveFetchesTheServersRecord() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        let fetches = session.fetches
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .other)])))
        await eventually { timer.isWaiting }
        await settle()
        #expect(session.fetches == fetches, "No fetch before the backoff")
        timer.fire()
        await eventually { session.fetches == fetches + 1 }
    }

    /// C9: an upload reports nothing until it ends; a large batch gets the time it needs at the
    /// slowest line allowed for (here 8 MB at 8000 bytes per second: 1000 s).
    @Test func aLargeBatchGetsTheTimeItsUploadNeeds() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data(count: 8_000_000), for: "big")
        await transport.schedule([.save("big")], accountID: "A")
        await session.report(.willSend)
        _ = await session.nextBatch()
        await eventually { timer.isWaiting(for: .seconds(1000)) }
        #expect(!timer.isWaiting(for: .seconds(600)))
    }

    /// C9: a page of a fetch reports nothing until it arrived; each fetch that timed out doubles
    /// the next one's limit.
    @Test func aFetchThatTimedOutGetsLongerNextTime() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        first.setHoldsFetches(true)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { timer.isWaiting(for: .seconds(120)) }
        timer.fire(.seconds(120))
        await eventually { first.isEnded }
        await first.releaseFetch()
        backend.setNextSessionHoldsFetches(true)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        await eventually { timer.isWaiting(for: .seconds(240)) }
        await backend.session?.releaseFetch()
    }

    // MARK: - Third review: stuck or silent states

    /// 1: a zone deletion reported by a fetch CloudKit started itself has no zone stage; the
    /// transport fetches itself, so the engine gets its fetchFinished and uploads again.
    @Test func aZoneDeletedDuringAnAutomaticFetchIsFetchedAgain() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.willFetch)
        await session.report(.zoneDeleted(.encryptedDataReset))
        await session.report(.didFetch)
        await eventually { await delegate.fetchFinishedCount == 2 }
    }

    @Test func aPurgedZoneWaitsForTheUser() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        let fetches = session.fetches
        await session.report(.zoneDeleted(.purged))
        await settle()
        #expect(session.fetches == fetches)
    }

    /// 2: a whole send that throws zoneMissing: the retry saves the zone, also with no save
    /// waiting, and the failure is shown.
    @Test func aWholeSendThrowingZoneMissingSavesTheZoneOnTheRetry() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        let zoneSaves = session.zoneSaves
        session.setSendFailure(.zoneMissing)
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await healths(delegate).last == .retrying }
        await eventually { timer.isWaiting }
        session.setSendFailure(nil)
        timer.fire()
        await eventually { session.zoneSaves == zoneSaves + 1 }
    }

    /// 2: a whole send that throws a conflict: the retry fetches first, and the failure is shown.
    @Test func aWholeSendThrowingAConflictFetchesOnTheRetry() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setSendFailure(.recordMissing)
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await healths(delegate).last == .retrying }
        await eventually { timer.isWaiting }
        session.setSendFailure(nil)
        let fetches = session.fetches
        timer.fire()
        await eventually { session.fetches == fetches + 1 }
    }

    /// The retry of a save refused for another reason sends only after its fetch finished.
    @Test func theRetryOfARefusedSaveSendsAfterItsFetch() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .other)])))
        // As CKSyncEngine: a refused save is no longer pending.
        session.remove([.save("a")])
        await eventually { timer.isWaiting }
        session.setHoldsFetches(true)
        timer.fire()
        await eventually { session.isFetchHeld }
        await settle()
        #expect(!session.pending.contains(.save("a")), "Not sent before the fetch")
        await session.releaseFetch()
        await eventually { session.pending.contains(.save("a")) }
    }

    /// 3: a send that hangs while an own fetch only waits behind it does not lengthen the next
    /// fetch's limit.
    @Test func aSendTimeoutDoesNotLengthenAQueuedFetch() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        first.setHoldsFetches(true)
        await first.report(.willSend)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { first.isFetchHeld }
        await eventually { timer.isWaiting(for: .seconds(600)) }
        timer.fire(.seconds(600))
        await eventually { first.isEnded }
        await first.releaseFetch()
        backend.setNextSessionHoldsFetches(true)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        await eventually { timer.isWaiting(for: .seconds(120)) }
        #expect(!timer.isWaiting(for: .seconds(240)))
        await backend.session?.releaseFetch()
    }

    /// 4: a refused save keeps its hint and its clock across a new session, as long as the
    /// engine still schedules it.
    @Test func aRefusedSaveKeepsItsHintAcrossSessions() async throws {
        let backend = FakeBackend()
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.statuses == [.available(accountID: "A")] }
        await eventually { backend.session != nil }
        let first = try #require(backend.session)
        await eventually { await engine.fetchesFinished == 1 }
        await engine.edit("a", Data("a".utf8))
        await eventually { first.pending.contains(.save("a")) }
        await first.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .other)])))
        await eventually { timer.isWaiting }
        clock.advance(by: .seconds(60))
        await first.report(.willSend)
        // The send's time limit: fired until it ended the session, wherever its timer was set.
        await eventually {
            timer.fire(.seconds(600))
            return first.isEnded
        }
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        await second.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .other)])))
        await settle()
        #expect(await engine.failingRecords == ["a"], "Shown: refused for 60 s already")
    }
}
