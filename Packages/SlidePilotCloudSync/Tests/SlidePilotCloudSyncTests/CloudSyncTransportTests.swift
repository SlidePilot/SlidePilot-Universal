import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// The logic between CKSyncEngine and SyncEngine (ADR 0025, #402), with a fake backend.
@Suite struct CloudSyncTransportTests {
    let folder = temporaryFolder()
    /// Keeps every transport of the test alive: its tasks hold it weakly.
    let keeper = Keeper()

    /// A started transport for account A with its running session.
    func started(
        _ backend: FakeBackend = FakeBackend(), isActive: Bool = true, timer: ManualTimer = ManualTimer(),
        clock: FakeClock = FakeClock()
    ) async -> (CloudSyncTransport, RecordingDelegate) {
        let transport = CloudSyncTransport(backend: backend, folder: folder, options: Self.options(timer: timer, clock: clock))
        
        keeper.keep(transport)
        if isActive { await transport.setActive(true) }
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        return (transport, delegate)
    }

    /// Every wait of its own length, so a test fires exactly the one it means: retries 1 s, the
    /// account check 30 s, hints 60 s, fetches 120 s, sends 600 s.
    static func options(timer: ManualTimer, clock: FakeClock) -> CloudSyncTransport.Options {
        .init(
            retryDelays: [timer.retry], storageRetryDelay: timer.retry, hintDelay: .seconds(60), accountCheckLimit: .seconds(30),
            fetchLimit: .seconds(120), sendLimit: .seconds(600), sleep: timer.sleep, now: clock.now
        )
    }

    // MARK: - Status

    @Test(arguments: [
        (CloudAccountStatus.available(accountID: "A"), SyncTransportStatus.available(accountID: "A")),
        (.noAccount, .paused(.signedOut, accountID: nil)),
        (.restricted, .paused(.restricted, accountID: nil)),
        (.temporarilyUnavailable, .paused(.accountNeedsConfirmation, accountID: nil)),
        (.checkFailed(isNetwork: true), .paused(.noNetwork, accountID: nil)),
    ])
    func reportsTheStatusOfEveryAccountStateFirst(account: CloudAccountStatus, expected: SyncTransportStatus) async {
        let backend = FakeBackend(account: account)
        let (_, delegate) = await started(backend)
        await eventually { await delegate.events.first == .status(expected) }
        if case .available = account {
            // The session starts once the delegate took the status.
            await eventually { backend.sessions.count == 1 }
            await settle()
            #expect(backend.sessions.count == 1)
        } else {
            await settle()
            #expect(backend.sessions.isEmpty)
        }
    }

    @Test(arguments: [CloudAccountStatus.couldNotDetermine, .checkFailed(isNetwork: false)])
    func anUnknownAccountKeepsTheLastStatusAndSession(_ unknown: CloudAccountStatus) async {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        backend.account = unknown
        backend.signal(.accountChanged)
        await eventually { await delegate.events.last == .health(.retrying) }
        #expect(await delegate.statuses == [.available(accountID: "A")])
        #expect(backend.session?.isEnded == false)
    }

    @Test func couldNotDetermineWithoutPathIsNoNetwork() async {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        backend.account = .couldNotDetermine
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        #expect(!(await delegate.events.contains(.health(.retrying))))
    }

    @Test func networkLossPausesAndItsReturnFetches() async {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        await eventually("Fetches again once available") { await delegate.fetchFinishedCount == 2 }
    }

    @Test func startsInactiveAndWorksOnlyWithSwitchAndDelegate() async {
        let backend = FakeBackend()
        let transport = CloudSyncTransport(backend: backend, folder: folder)
        keeper.keep(transport)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        await eventually { await delegate.statuses == [.paused(.switchedOff, accountID: nil)] }
        #expect(backend.accountReads == 0)
        await transport.setActive(true)
        await eventually { await delegate.statuses.last == .available(accountID: "A") }

        // The other order: switched on first, nothing happens until a delegate is there.
        let otherBackend = FakeBackend()
        let other = CloudSyncTransport(backend: otherBackend, folder: folder.appending(path: "Other"))
        keeper.keep(other)
        await other.setActive(true)
        await settle()
        #expect(otherBackend.accountReads == 0)
        #expect(otherBackend.sessions.isEmpty)
        let otherDelegate = RecordingDelegate()
        await other.start(delegate: otherDelegate)
        await eventually { await otherDelegate.statuses == [.available(accountID: "A")] }
        await eventually { otherBackend.session != nil }
    }

    @Test func switchedOffTouchesNothing() async {
        let store = TransportStateStore(folder: folder)
        store.setLastAccountID("A")
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend, isActive: false)
        await eventually { await delegate.statuses == [.paused(.switchedOff, accountID: "A")] }
        await transport.schedule([.save("r")], accountID: "A")
        await settle()
        #expect(backend.accountReads == 0)
        #expect(backend.sessions.isEmpty)

        await transport.setActive(true)
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        let session = backend.session
        #expect(session != nil)

        await transport.setActive(false)
        await eventually { await delegate.statuses.last == .paused(.switchedOff, accountID: "A") }
        #expect(session?.isEnded == true)
        let reads = backend.accountReads
        backend.signal(.accountChanged)
        backend.signal(.appBecameActive)
        await settle()
        #expect(backend.accountReads == reads)
        #expect(backend.sessions.count == 1)
    }

    // MARK: - Accounts

    @Test func accountSwitchAndBackResumeTheirOwnState() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        #expect(first.initialState == nil)
        await first.report(.stateUpdate(Data("A1".utf8)))

        backend.account = .available(accountID: "B")
        backend.signal(.accountChanged)
        await eventually { await delegate.statuses.last == .available(accountID: "B") }
        await eventually { backend.sessions.count == 2 }
        #expect(first.isEnded)
        let second = try #require(backend.session)
        #expect(second.accountID == "B")
        #expect(second.initialState == nil)
        await second.report(.stateUpdate(Data("B1".utf8)))

        backend.account = .available(accountID: "A")
        backend.signal(.accountChanged)
        await eventually { backend.sessions.count == 3 }
        #expect(backend.session?.initialState == Data("A1".utf8))
    }

    @Test func accountChangeEventOfTheEngineEndsTheSession() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        // A fresh engine learning its own account changes nothing.
        await session.report(.accountChange(currentAccountID: "A"))
        #expect(!session.isEnded)

        backend.account = .noAccount
        await session.report(.accountChange(currentAccountID: nil))
        #expect(session.isEnded)
        await eventually { await delegate.statuses.last == .paused(.signedOut, accountID: nil) }
    }

    @Test func scheduleOfAnotherAccountIsIgnored() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.schedule([.save("r"), .delete("d")], accountID: "B")
        await settle()
        let session = try #require(backend.session)
        #expect(session.pending.isEmpty)
        #expect(session.fetches == 1)
    }

    @Test func savesScheduledBeforeTheSessionRunsArePending() async throws {
        let backend = FakeBackend()
        let transport = CloudSyncTransport(backend: backend, folder: folder)
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = ReportingScheduler(transport: transport)
        await transport.start(delegate: delegate)
        await eventually { backend.session?.pending == [.save("r")] }
        #expect(backend.session?.zoneSaves == 1)
    }

    // MARK: - Sending

    @Test func payloadIsAskedWhenTheBatchIsBuiltAndNilRemovesTheSave() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.schedule([.save("a"), .save("b")], accountID: "A")
        let session = try #require(backend.session)
        #expect(session.pending == [.save("a"), .save("b")])
        #expect(session.zoneSaves == 1)
        #expect(await delegate.payloadRequests.isEmpty)

        await delegate.setPayload(Data("pa".utf8), for: "a", changeTag: "t1")
        let batch = await session.nextBatch()
        #expect(batch == CloudBatch(saves: [SyncOutgoingRecord(name: "a", payload: Data("pa".utf8), changeTag: "t1")]))
        #expect(await delegate.payloadRequests == ["a", "b"])
        #expect(session.pending.isEmpty)
    }

    @Test func nothingGoesOutWhilePaused() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("pa".utf8), for: "a")
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        let session = try #require(backend.session)
        #expect(await session.nextBatch() == nil)
        #expect(session.pending == [.save("a")])
        #expect(await delegate.payloadRequests.isEmpty)
    }

    @Test func savesRefusedWhilePausedAreSentWhenAvailableAgain() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        let requestsBefore = session.sendRequests
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("pa".utf8), for: "a")
        await eventually { session.pending == [.save("a")] }
        #expect(await session.nextBatch() == nil)

        backend.signal(.network(isAvailable: true))
        await eventually("A send is requested") { session.sendRequests > requestsBefore }
        await eventually("The save goes out") {
            await delegate.events.contains { if case .saved(let records, _) = $0 { records.map(\.name) == ["a"] } else { false } }
        }
        #expect(session.pending.isEmpty)
    }

    @Test func sendRequestedDuringASendRunsAfterIt() async throws {
        let backend = FakeBackend(server: FakeServer())
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setHoldsSends(true)
        let before = session.sendRequests
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { session.isSendHeld }
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        #expect(session.sendRequests == before + 1)
        session.setHoldsSends(false)
        session.releaseSend()
        await eventually("The second request runs after the first send") { session.sendRequests == before + 2 }
    }

    @Test func deletionWaitsForAFetchAndIsAskedAgain() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.delete("old"), .delete("kept")], accountID: "A")
        await eventually { session.pending.count == 2 }
        #expect(session.fetches == 2)
        #expect(await delegate.fetchFinishedCount == 2)

        await delegate.setDeletes("old", true)
        let batch = await session.nextBatch()
        #expect(batch == CloudBatch(deletions: ["old"]))
        #expect(await delegate.deleteRequests.sorted() == ["kept", "old"])
        #expect(session.pending.isEmpty, "A refused deletion is removed")
    }

    @Test func sendResultsAreReported() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a"), .save("b"), .save("c"), .delete("d")], accountID: "A")
        for name in ["a", "b", "c"] { await delegate.setPayload(Data(name.utf8), for: name) }
        await delegate.setDeletes("d", true)
        await eventually { session.pending.count == 4 }
        _ = await session.nextBatch()
        await delegate.clear()

        let server = SyncFetchedRecord(name: "b", payload: Data("server".utf8), changeTag: "s1")
        await session.report(.sent(CloudSentChanges(
            saved: [.init(name: "a", changeTag: "t2")],
            failedSaves: [.init(name: "b", failure: .conflict(server)), .init(name: "c", failure: .recordMissing)],
            failedDeletes: [.init(name: "d", failure: .recordMissing)]
        )))
        #expect(await delegate.events == [
            .saved([SyncFetchedRecord(name: "a", payload: Data("a".utf8), changeTag: "t2")], accountID: "A"),
            .saveConflicts([server], accountID: "A"),
            .savedRecordsMissing(["c"], accountID: "A"),
            .deleted(["d"], accountID: "A"),
        ])
    }

    @Test func zoneNotFoundCreatesTheZoneAndKeepsTheSave() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        _ = await session.nextBatch()
        #expect(session.pending.isEmpty)
        await delegate.clear()

        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .zoneMissing)])))
        #expect(session.pending == [.save("a")])
        #expect(session.zoneSaves == 2)
        #expect(await delegate.events.isEmpty)
    }

    @Test func otherFailuresStayPendingAndAreTriedAgain() async throws {
        let backend = FakeBackend()
        let timer = ManualTimer()
        let (transport, delegate) = await started(backend, timer: timer)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a"), .save("n")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        await delegate.setPayload(Data("n".utf8), for: "n")
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(failedSaves: [
            .init(name: "a", failure: .other), .init(name: "n", failure: .retriedByCloudKit),
        ])))
        #expect(session.pending.isEmpty)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { session.pending == [.save("a")] }
    }

    // MARK: - Storage full

    @Test func fullStoragePausesAndIsTriedAgain() async throws {
        let backend = FakeBackend()
        let timer = ManualTimer()
        let (transport, delegate) = await started(backend, timer: timer)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        _ = await session.nextBatch()
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .quotaExceeded)])))
        await eventually { await delegate.statuses.last == .paused(.storageFull, accountID: "A") }
        #expect(await session.nextBatch() == nil)

        await delegate.clear()
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually("The status again, so the engine schedules its saves") {
            await delegate.statuses == [.available(accountID: "A")]
        }
        #expect(session.pending == [.save("a")])
    }

    @Test func fullStorageIsTriedAgainWhenTheAppBecomesActive() async throws {
        let backend = FakeBackend()
        let clock = FakeClock()
        let (_, delegate) = await started(backend, clock: clock)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.zoneSaveFailed(.quotaExceeded))
        await eventually { await delegate.statuses.last == .paused(.storageFull, accountID: "A") }
        // An activation retries at most every 30 s.
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
    }

    // MARK: - Zone deletions

    @Test func purgedZoneIsRemovedFromICloud() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.clear()
        await session.report(.zoneDeleted(.purged))
        #expect(await delegate.events == [.removedFromICloud(accountID: "A")])
        #expect(session.pending.isEmpty)

        // The zone is created again only for the next save.
        await transport.schedule([.save("b")], accountID: "A")
        #expect(session.zoneSaves == 2)
    }

    @Test(arguments: [ZoneDeletion.encryptedDataReset, .deleted])
    func otherZoneDeletionsAreAReset(_ deletion: ZoneDeletion) async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.clear()
        await session.report(.zoneDeleted(deletion))
        #expect(await delegate.events == [.encryptedDataReset(accountID: "A")])
    }

    // MARK: - Fetches

    @Test func everyFetchEndsWithFetchFinished() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually("The first fetch, which found nothing") { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)

        // A fetch the engine scheduled on its own.
        let record = SyncFetchedRecord(name: "r", payload: Data("p".utf8), changeTag: "t")
        await session.report(.willFetch)
        await session.report(.fetched(changed: [record], deleted: ["gone"]))
        await session.report(.zoneFetchEnded(nil))
        await session.report(.didFetch)
        #expect(await delegate.events.suffix(2) == [.fetched(changed: [record], deleted: ["gone"], accountID: "A"), .fetchFinished(accountID: "A")])

        // A failed one does not reach the server's state.
        await session.report(.willFetch)
        await session.report(.zoneFetchEnded(.other))
        await session.report(.didFetch)
        #expect(await delegate.fetchFinishedCount == 2)
    }

    /// The engine decides entries without a record only after a fetch since sync could run
    /// again, so every return to available ends a fetch, also one that found nothing.
    @Test func switchingOnAgainFetchesAgain() async {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.setActive(false)
        await eventually { await delegate.statuses.last == .paused(.switchedOff, accountID: "A") }
        await transport.setActive(true)
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        await eventually("A fetch of the new session") { await delegate.fetchFinishedCount == 2 }
    }

    /// After the app's data was removed from iCloud the switch stays on; turning sync on again
    /// changes no status, and still fetches.
    @Test func switchingOnWhileOnFetchesAgain() async {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 2 }
        #expect(backend.sessions.count == 1)
    }

    @Test func fullStorageThatIsAvailableAgainFetchesAgain() async throws {
        let backend = FakeBackend()
        let clock = FakeClock()
        let (_, delegate) = await started(backend, clock: clock)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.zoneSaveFailed(.quotaExceeded))
        await eventually { await delegate.statuses.last == .paused(.storageFull, accountID: "A") }
        // An activation retries at most every 30 s.
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        await eventually { await delegate.fetchFinishedCount == 2 }
    }

    @Test func failedOwnFetchIsTriedAgain() async throws {
        let backend = FakeBackend()
        let timer = ManualTimer()
        let (transport, delegate) = await started(backend, timer: timer)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setFailsFetches(true)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { timer.isWaiting }
        #expect(session.pending.isEmpty, "No deletion before a fetch finished")
        session.setFailsFetches(false)
        timer.fire()
        await eventually { session.pending == [.delete("d")] }
    }

    // MARK: - Stopped engine

    @Test func stoppedDuringAFetchPersistsNothingPastIt() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.stateUpdate(Data("before".utf8)))

        let record = SyncFetchedRecord(name: "r", payload: Data("p".utf8), changeTag: "t")
        await delegate.stop { if case .fetched = $0 { true } else { false } }
        await session.report(.willFetch)
        await session.report(.stateUpdate(Data("after".utf8)))
        await session.report(.fetched(changed: [record], deleted: []))
        #expect(session.isEnded)
        await session.report(.didFetch)
        #expect(TransportStateStore(folder: folder).engineState(accountID: "A") == Data("before".utf8))

        // The next start creates the engine from the last persisted state: the change comes again.
        await transport.stop(delegate: delegate)
        let restarted = RecordingDelegate()
        await transport.start(delegate: restarted)
        await eventually { backend.sessions.count == 2 }
        #expect(backend.session?.initialState == Data("before".utf8))
        await eventually { await restarted.events.first == .status(.available(accountID: "A")) }
        await backend.session?.report(.fetched(changed: [record], deleted: []))
        #expect(await restarted.events.contains(.fetched(changed: [record], deleted: [], accountID: "A")))
    }

    @Test func stoppedDuringASendKeepsTheSavePending() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.stateUpdate(Data("before".utf8)))
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")

        await delegate.stop { $0 == nil }
        await session.report(.willSend)
        await session.report(.stateUpdate(Data("after".utf8)))
        #expect(await session.nextBatch() == nil)
        #expect(session.isEnded)
        #expect(session.pending == [.save("a")])
        #expect(TransportStateStore(folder: folder).engineState(accountID: "A") == Data("before".utf8))

        await transport.start(delegate: delegate)
        await eventually { backend.sessions.count == 2 }
        #expect(backend.session?.initialState == Data("before".utf8))
    }

    @Test func stoppedWhileReportingASendResultPersistsNothingPastIt() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.stateUpdate(Data("before".utf8)))
        await transport.schedule([.save("a")], accountID: "A")
        await delegate.setPayload(Data("a".utf8), for: "a")
        await session.report(.willSend)
        _ = await session.nextBatch()
        await session.report(.stateUpdate(Data("sent".utf8)))
        await delegate.stop { if case .saved = $0 { true } else { false } }
        await session.report(.sent(CloudSentChanges(saved: [.init(name: "a", changeTag: "t")])))
        await session.report(.didSend)
        #expect(session.isEnded)
        #expect(TransportStateStore(folder: folder).engineState(accountID: "A") == Data("before".utf8))
    }

    @Test func stateIsPersistedOutsideOperationsAndAfterDeliveredEvents() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        let store = TransportStateStore(folder: folder)
        await session.report(.stateUpdate(Data("1".utf8)))
        #expect(store.engineState(accountID: "A") == Data("1".utf8))

        await session.report(.willFetch)
        await session.report(.stateUpdate(Data("2".utf8)))
        #expect(store.engineState(accountID: "A") == Data("1".utf8))
        await session.report(.fetched(changed: [], deleted: ["x"]))
        #expect(store.engineState(accountID: "A") == Data("2".utf8))
        await session.report(.stateUpdate(Data("3".utf8)))
        await session.report(.didFetch)
        #expect(store.engineState(accountID: "A") == Data("3".utf8))
    }

    @Test func stopDetachesOnlyTheSameDelegate() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.stop(delegate: RecordingDelegate())
        #expect(backend.session?.isEnded == false)
        await transport.stop(delegate: delegate)
        #expect(backend.session?.isEnded == true)
    }
}

/// An engine that schedules a save as soon as it learns the account, while the transport is
/// still reporting that status: the save must not get lost before the session runs.
actor ReportingScheduler: SyncTransportDelegate {
    let transport: CloudSyncTransport

    init(transport: CloudSyncTransport) {
        self.transport = transport
    }

    func transport(didReport event: SyncTransportEvent) async throws {
        if case .status(.available(let accountID)) = event {
            await transport.schedule([.save("r")], accountID: accountID)
        }
    }

    func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? { nil }
    func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool { false }
}
