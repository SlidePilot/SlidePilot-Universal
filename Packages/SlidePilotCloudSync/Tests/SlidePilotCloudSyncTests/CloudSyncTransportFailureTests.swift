import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// How the CloudKit transport retries failures and when it shows them (SYNC-03, ADR 0025,
/// "Status"). Time is the test's: a fake clock and timers fired by hand, no real waiting.
/// Waits: retries 1 s, the account check 30 s, hints 60 s, fetches 120 s, sends 600 s.
@Suite struct CloudSyncTransportFailureTests {
    let folder = temporaryFolder()
    let keeper = Keeper()
    let timer = ManualTimer()
    let clock = FakeClock()

    func started(
        _ backend: FakeBackend = FakeBackend(), options: CloudSyncTransport.Options? = nil
    ) async -> (CloudSyncTransport, RecordingDelegate) {
        let options = options ?? CloudSyncTransportTests.options(timer: timer, clock: clock)
        let transport = CloudSyncTransport(backend: backend, folder: folder, options: options)
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        return (transport, delegate)
    }

    /// Moves the clock past the hint delay and fires the hint check.
    func passHintDelay() async {
        await eventually("A hint check waits") { timer.isWaiting(for: .seconds(60)) }
        clock.advance(by: .seconds(60))
        timer.fire(.seconds(60))
    }

    func healths(_ delegate: RecordingDelegate) async -> [SyncTransportHealth] {
        await delegate.events.compactMap { if case .health(let health) = $0 { health } else { nil } }
    }

    /// Drops the network and brings it back, which asks for a fetch and a send. Waits for the
    /// drop to be seen: two signals in a row can be read as one unchanged path.
    func reconnect(_ backend: FakeBackend, _ delegate: RecordingDelegate) async {
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
    }

    // MARK: - Launch and account check

    @Test func launchReportsNoStatusUntilTheAccountAnswers() async {
        let backend = FakeBackend()
        backend.setHoldsAccountChecks(true)
        let (_, delegate) = await started(backend)
        await eventually { backend.heldAccountChecks == 1 }
        await settle()
        #expect(await delegate.events.isEmpty, "The engine shows Syncing… until the first status")
        backend.setHoldsAccountChecks(false)
        backend.releaseAccountChecks()
        await eventually { await delegate.statuses == [.available(accountID: "A")] }
        #expect(await delegate.events.first == .status(.available(accountID: "A")), "The status is the first event")
    }

    @Test func accountCheckWithoutAnswerBecomesNotRespondingAndEndsWithTheFirstAnswer() async {
        let backend = FakeBackend()
        backend.setHoldsAccountChecks(true)
        let (_, delegate) = await started(backend)
        await eventually { timer.isWaiting(for: .seconds(30)) }
        timer.fire(.seconds(30))
        await eventually { await healths(delegate) == [.retrying] }
        #expect(await delegate.statuses.isEmpty)

        // The late answer of the abandoned check is dropped: it reports nothing.
        backend.account = .noAccount
        backend.releaseAccountChecks()
        await settle()
        #expect(await delegate.statuses.isEmpty)

        await passHintDelay()
        await eventually { await healths(delegate) == [.retrying, .notResponding] }

        backend.setHoldsAccountChecks(false)
        backend.account = .available(accountID: "A")
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { await delegate.statuses == [.available(accountID: "A")] }
        await eventually { await healths(delegate) == [.retrying, .notResponding, .fine] }
    }

    @Test(arguments: [CloudAccountStatus.couldNotDetermine, .checkFailed(isNetwork: false)])
    func unknownAccountIsRetriedOnATimer(_ unknown: CloudAccountStatus) async {
        let backend = FakeBackend(account: unknown)
        let (_, delegate) = await started(backend)
        await eventually { await healths(delegate) == [.retrying] }
        let reads = backend.accountReads
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually("Checked again without any signal") { backend.accountReads > reads }
        backend.account = .noAccount
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { await delegate.statuses == [.paused(.signedOut, accountID: nil)] }
        await eventually { await healths(delegate) == [.retrying, .fine] }
    }

    @Test func accountFailureOfASaveChecksTheAccount() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        _ = await session.nextBatch()
        backend.account = .temporarilyUnavailable
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .account)])))
        await eventually { await delegate.statuses.last == .paused(.accountNeedsConfirmation, accountID: nil) }
    }

    // MARK: - Backoff

    @Test func failuresWaitLongerEachTimeAndASuccessStartsOver() async throws {
        let backend = FakeBackend()
        var options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        options.retryDelays = [.seconds(1), .seconds(2), .seconds(3)]
        let (_, delegate) = await started(backend, options: options)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setFetchFailure(.other)
        backend.signal(.appBecameActive)
        await reconnect(backend, delegate)
        for delay in [1, 2, 3] {
            await eventually("Waits \(delay) s") { timer.isWaiting(for: .seconds(delay)) }
            timer.fire(.seconds(delay))
        }
        await eventually("The last wait repeats") { timer.isWaiting(for: .seconds(3)) }
        session.setFetchFailure(nil)
        timer.fire(.seconds(3))
        await eventually { await healths(delegate).last == .fine }
        session.setFetchFailure(.other)
        await reconnect(backend, delegate)
        await eventually("A success starts with the first wait again") { timer.isWaiting(for: .seconds(1)) }
    }

    // MARK: - Fetches

    @Test func failingFetchesAreRetryingThenNotRespondingAndEndWithASuccess() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await delegate.firstFetchEnded()
        let session = try #require(backend.session)
        // A deletion goes in once the fetch it waited for is booked as a success: that success
        // must not count after the failure below.
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { session.pending == [.delete("d")] }
        await session.report(.willFetch)
        await session.report(.zoneFetchEnded(.other))
        await session.report(.didFetch)
        await eventually { await healths(delegate) == [.retrying] }
        session.setFetchFailure(.other)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually("The retry fails as well") { session.fetches == 3 }
        await eventually { timer.isWaiting }
        await passHintDelay()
        await eventually { await healths(delegate) == [.retrying, .notResponding] }
        #expect(await delegate.statuses.last == .available(accountID: "A"), "Never a pause: sends go on")

        session.setFetchFailure(nil)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { await healths(delegate) == [.retrying, .notResponding, .fine] }
        #expect(await delegate.fetchFinishedCount == 3)
    }

    @Test func fetchWithoutAnswerEndsItsSessionAndItsLateAnswerIsDropped() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        first.setHoldsFetches(true)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { first.isFetchHeld }
        await first.timeOut(timer, after: .seconds(120))
        await eventually { await healths(delegate) == [.retrying] }

        // The abandoned fetch answers late: nothing of it reaches the engine.
        let finished = await delegate.fetchFinishedCount
        await first.releaseFetch()
        await first.report(.fetched(changed: [SyncFetchedRecord(name: "late", payload: Data(), changeTag: "t")], deleted: []))
        await settle()
        #expect(await delegate.fetchFinishedCount == finished)
        #expect(!(await delegate.events.contains { if case .fetched = $0 { true } else { false } }))

        await eventually { timer.isWaiting }
        timer.fire()
        await eventually("A new session from the persisted state") { backend.sessions.count == 2 }
        await eventually { await delegate.fetchFinishedCount == finished + 1 }
        await eventually { await healths(delegate) == [.retrying, .fine] }
    }

    @Test func eventsOfTheSessionKeepAFetchAlive() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setHoldsFetches(true)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { session.isFetchHeld }
        await eventually { timer.isWaiting(for: .seconds(120)) }
        await session.report(.fetched(changed: [], deleted: []))
        // The watchdog was armed again; the old one was cancelled and only one waits.
        await eventually { timer.waitingDurations.filter { $0 == .seconds(120) }.count == 1 }
        #expect(!session.isEnded)
        await session.releaseFetch()
    }

    // MARK: - Sends

    @Test func sendWithoutAnswerEndsItsSession() async throws {
        let backend = FakeBackend(server: FakeServer())
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setHoldsSends(true)
        await reconnect(backend, delegate)
        await eventually { session.isSendHeld }
        await session.timeOut(timer, after: .seconds(600))
        await eventually { await healths(delegate) == [.retrying] }
        session.releaseSend()
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
    }

    @Test func zoneThatCannotBeSavedIsNotResponding() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.zoneSaveFailed(.other))
        await eventually { await healths(delegate) == [.retrying] }
        await passHintDelay()
        await eventually { await healths(delegate) == [.retrying, .notResponding] }
    }

    // MARK: - Single records

    @Test func oneRecordThatKeepsFailingIsNamedAndEndsWithItsSuccess() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a"), .save("b")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        await delegate.setPayload(Data("b".utf8), for: "b")
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(
            saved: [.init(name: "b", changeTag: "t1")], failedSaves: [.init(name: "a", failure: .other)]
        )))
        await settle()
        #expect(await healths(delegate).isEmpty, "One record does not make the account fail")
        await passHintDelay()
        await eventually { await delegate.events.last == .recordsFailing(["a"], accountID: "A") }

        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { session.pending.contains(.save("a")) }
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(saved: [.init(name: "a", changeTag: "t2")])))
        await eventually { await delegate.events.last == .recordsFailing([], accountID: "A") }
        #expect(await healths(delegate).isEmpty)
    }

    @Test func recordsRetriedByCloudKitAreNamedToo() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("n")], accountID: "A")
        await delegate.setPayload(Data("n".utf8), for: "n")
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "n", failure: .retriedByCloudKit)])))
        await passHintDelay()
        await eventually { await delegate.events.last == .recordsFailing(["n"], accountID: "A") }
    }

    @Test func failingRecordsEndWithTheAccount() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .other)])))
        await passHintDelay()
        await eventually { await delegate.events.last == .recordsFailing(["a"], accountID: "A") }
        backend.account = .available(accountID: "B")
        backend.signal(.accountChanged)
        await eventually { await delegate.events.contains(.recordsFailing([], accountID: "A")) }
    }

    // MARK: - Network

    @Test func networkFailureOfAFetchIsShownAndProbedWithoutFlapping() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setFetchFailure(.network)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        await delegate.clear()

        // Still no network: the probe fails, the status stays as it is.
        await eventually { timer.isWaiting }
        let fetches = session.fetches
        timer.fire()
        await eventually { session.fetches > fetches }
        await eventually { timer.isWaiting }
        #expect(await delegate.statuses.isEmpty)

        session.setFetchFailure(nil)
        timer.fire()
        await eventually("Ends by itself") { await delegate.statuses.last == .available(accountID: "A") }
        #expect(await healths(delegate).isEmpty, "Lack of network is no failure of iCloud")
    }

    @Test func networkFailureOfASaveIsRetriedOnATimer() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .network)])))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        await eventually("A timed probe, not only a path change") { timer.isWaiting }
        let fetches = session.fetches
        timer.fire()
        await eventually { session.fetches > fetches }
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
    }

    @Test func networkProbeRunsWhenTheAppBecomesActive() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.zoneSaveFailed(.network))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        let fetches = session.fetches
        // An activation retries at most every 30 s.
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { session.fetches > fetches }
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
    }

    @Test func networkErrorOfTheAccountCheckIsNoNetworkAndRetried() async {
        let backend = FakeBackend(account: .checkFailed(isNetwork: true))
        let (_, delegate) = await started(backend)
        await eventually { await delegate.statuses == [.paused(.noNetwork, accountID: nil)] }
        backend.account = .available(accountID: "A")
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
    }

    // MARK: - Deletions

    @Test func aDeletionThatKeepsFailingCountsForTheAccount() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setDeletes("d", true)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { session.pending == [.delete("d")] }
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(failedDeletes: [.init(name: "d", failure: .other)])))
        await eventually { await healths(delegate) == [.retrying] }
        await passHintDelay()
        await eventually { await healths(delegate) == [.retrying, .notResponding] }
        await session.report(.sent(CloudSentChanges(deleted: ["d"])))
        await eventually { await healths(delegate) == [.retrying, .notResponding, .fine] }
    }

    // MARK: - What survives a time limit

    /// A send that does not answer ends its session. Intents of the transport stay, the status is
    /// reported again so the engine schedules its saves anew, and a save that had in fact
    /// arrived comes back as a conflict, which the engine merges: nothing that waited to be sent
    /// is dropped. The next session starts from the state stored then.
    @Test func aTimeLimitKeepsIntentsAndASaveThatArrivedIsAConflict() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await first.report(.stateUpdate(Data("persisted".utf8)))
        let store = TransportStateStore(folder: folder)
        #expect(store.engineState(accountID: "A") == Data("persisted".utf8))

        // A save is on its way and its answer never comes.
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        first.setHoldsSends(true)
        await reconnect(backend, delegate)
        await eventually { first.isSendHeld }
        // The save reached the server, as if only its answer were lost.
        let arrived = await server.put("a", payload: Data("a".utf8))
        await first.report(.willSend)
        await first.report(.stateUpdate(Data("during the send".utf8)))

        await first.timeOut(timer, after: .seconds(600))
        let stored = store.engineState(accountID: "A")
        first.releaseSend()

        let statusesBefore = await delegate.statuses.count
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        #expect(second.initialState == stored, "The new session starts from the persisted state")
        await eventually("Reported again, so the engine schedules its saves") { await delegate.statuses.count > statusesBefore }

        // The engine schedules the save again; it never saw a confirmation, so no change tag.
        await transport.schedule([.save("a")], accountID: "A")
        await eventually { second.pending.contains(.save("a")) }
        await second.send()
        await eventually {
            await delegate.events.contains(.saveConflicts([arrived], accountID: "A"))
        }
    }
}
