import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// Records fetched by name reach the engine only for the account CloudKit reports before and
/// after the request, and the app becoming active fetches only after the account check (ADR 0025).
@Suite struct CloudSyncTransportAccountSafetyTests {
    let folder = temporaryFolder()
    let keeper = Keeper()
    let timer = ManualTimer()
    let clock = FakeClock()

    func started(_ backend: FakeBackend) async -> (CloudSyncTransport, RecordingDelegate) {
        let transport = CloudSyncTransport(
            backend: backend, folder: folder, options: CloudSyncTransportTests.options(timer: timer, clock: clock)
        )
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        return (transport, delegate)
    }

    func fetchedUnder(_ accountID: String, _ delegate: RecordingDelegate) async -> Bool {
        await delegate.events.contains { if case .fetched(_, _, let id) = $0 { id == accountID } else { false } }
    }

    // MARK: - Refused batches

    /// A batch refused because CloudKit named another account for a moment: the refresh finds the
    /// same account again and starts no send, so the send is retried on the backoff.
    @Test func aBatchRefusedForAnotherAccountIsSentOnTheRetry() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        backend.answerNextChecks([.available(accountID: "B")])
        await session.send()
        #expect(await server.allRecords.isEmpty)
        await eventually("Retried on the backoff") { timer.isWaiting }
        timer.fire()
        await eventually { await server.record("a") != nil }
        #expect(backend.sessions.count == 1)
    }

    /// A batch whose check failed for lack of network shows no network, as a refresh would.
    @Test func aBatchCheckWithoutNetworkShowsNoNetwork() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        backend.answerNextChecks([.checkFailed(isNetwork: true)])
        await session.send()
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        #expect(await server.allRecords.isEmpty)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { await server.record("a") != nil }
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
    }

    @Test func anActivationAfterASilentAccountSwitchFetchesNothingByNameForTheOldAccount() async throws {
        let server = FakeServer()
        await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await transport.refetch(["r"], accountID: "A")
        await delegate.clear()

        clock.advance(by: .seconds(30))
        backend.account = .available(accountID: "B")
        backend.signal(.appBecameActive)
        await eventually { await delegate.statuses.last == .available(accountID: "B") }
        await settle()
        #expect(first.recordFetches.isEmpty)
        #expect(!(await fetchedUnder("A", delegate)))
    }

    @Test func aFetchByNameWaitsForTheAccountCloudKitReportsNow() async throws {
        let server = FakeServer()
        await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await transport.refetch(["r"], accountID: "A")
        await delegate.clear()

        // Changed without a signal yet: the cached status still says A.
        backend.account = .available(accountID: "B")
        await transport.setActive(true)
        await eventually("The refresh learns the new account") { await delegate.statuses.last == .available(accountID: "B") }
        await settle()
        #expect(first.recordFetches.isEmpty)
        #expect(!(await fetchedUnder("A", delegate)))
    }

    @Test func anAnswerByNameIsDroppedWhenTheAccountIsUnknownAfterIt() async throws {
        let server = FakeServer()
        let record = await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.refetch(["r"], accountID: "A")
        await delegate.clear()

        session.setRecordFetchHook { backend.account = .couldNotDetermine }
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 1 }
        #expect(session.recordFetches == [["r"]])
        #expect(!(await fetchedUnder("A", delegate)))

        // The names were kept: the next fetch asks for them again.
        session.setRecordFetchHook(nil)
        backend.account = .available(accountID: "A")
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 2 }
        #expect(session.recordFetches == [["r"], ["r"]])
        #expect(await delegate.events.contains(.fetched(changed: [record], deleted: [], accountID: "A")))
    }

    /// A batch built quickly asks CloudKit for the account once: the check before it goes out
    /// reuses the one before its payloads were built.
    @Test func aQuickBatchChecksTheAccountOnce() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data("p".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        await settle()
        let reads = backend.accountReads
        let batch = await session.nextBatch()
        #expect(batch?.saves.map(\.name) == ["a"])
        #expect(backend.accountReads == reads + 1)

        // Slower than the reuse allows: asked again.
        await delegate.setOnPayload { [clock] in clock.advance(by: .seconds(6)) }
        await transport.schedule([.save("a")], accountID: "A")
        await settle()
        let slow = backend.accountReads
        #expect(await session.nextBatch() != nil)
        #expect(backend.accountReads == slow + 2)
    }

    /// Refused because the account was unknown: the names are asked for again on the retry,
    /// not only with the next push or activation.
    @Test(arguments: [false, true])
    func aFetchByNameRefusedForAnUnknownAccountIsRetried(afterTheRequest: Bool) async throws {
        let server = FakeServer()
        let record = await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.refetch(["r"], accountID: "A")
        await delegate.clear()

        if afterTheRequest {
            session.setRecordFetchHook { backend.account = .couldNotDetermine }
        } else {
            backend.account = .couldNotDetermine
        }
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 1 }
        #expect(!(await fetchedUnder("A", delegate)))
        await eventually("A retry is scheduled") { timer.isWaiting(for: timer.retry) }

        session.setRecordFetchHook(nil)
        backend.account = .available(accountID: "A")
        timer.fire(timer.retry)
        await eventually { await delegate.events.contains(.fetched(changed: [record], deleted: [], accountID: "A")) }
    }

    @Test func aFetchByNameThatThrowsKeepsTheNamesAndTheZoneIsStillFetched() async throws {
        let server = FakeServer()
        let record = await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.refetch(["r"], accountID: "A")

        session.setRecordFetchFailure(.network)
        await transport.setActive(true)
        await eventually("The zone fetch still runs") { await delegate.fetchFinishedCount == 2 }
        #expect(session.fetches == 2)

        session.setRecordFetchFailure(nil)
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 3 }
        #expect(session.recordFetches == [["r"], ["r"]])
        #expect(await delegate.events.contains(.fetched(changed: [record], deleted: [], accountID: "A")))
    }

    @Test func anAnswerByNameAfterItsSessionEndedIsDroppedAndTheNamesKept() async throws {
        let server = FakeServer()
        let record = await server.put("r", payload: Data("p".utf8))
        let backend = FakeBackend(server: server)
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await transport.refetch(["r"], accountID: "A")
        await delegate.clear()

        first.setRecordFetchHook { await transport.setActive(false) }
        await transport.setActive(true)
        await eventually { first.isEnded }
        await settle()
        #expect(first.recordFetches == [["r"]])
        #expect(!(await fetchedUnder("A", delegate)))

        await transport.setActive(true)
        await eventually { backend.sessions.count == 2 }
        await eventually { await fetchedUnder("A", delegate) }
        #expect(backend.session?.recordFetches == [["r"]])
        #expect(await delegate.events.contains(.fetched(changed: [record], deleted: [], accountID: "A")))
    }
}
