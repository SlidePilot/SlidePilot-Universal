import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// The engine as far as sending goes: what it wants in iCloud, scheduled again on every
/// available status (as `SyncEngine.scheduleAllPending`), and done once the server confirmed it.
actor ModelEngine: SyncTransportDelegate {
    private(set) var wantedSaves: [String: Data] = [:]
    private(set) var wantedDeletes: Set<String> = []
    private(set) var health = SyncTransportHealth.fine
    private(set) var failingRecords: Set<String> = []
    private(set) var statuses: [SyncTransportStatus] = []
    private(set) var log: [String] = []
    private(set) var fetchesFinished = 0
    /// Asked for again on every available status, as a record that came without its payload.
    private(set) var missingPayloads: Set<String> = []
    private var tags: [String: String] = [:]
    private var available: String?
    private var transport: CloudSyncTransport?
    private var onAvailable: (@Sendable () async -> Void)?

    /// Runs once while the engine handles the next available status, after it scheduled.
    func setOnAvailable(_ action: @escaping @Sendable () async -> Void) {
        onAvailable = action
    }

    func attach(_ transport: CloudSyncTransport) {
        self.transport = transport
    }

    func edit(_ name: String, _ payload: Data) async {
        wantedSaves[name] = payload
        wantedDeletes.remove(name)
        await schedule([.save(name)])
    }

    func delete(_ name: String) async {
        wantedSaves[name] = nil
        wantedDeletes.insert(name)
        await schedule([.delete(name)])
    }

    func setMissingPayloads(_ names: Set<String>) {
        missingPayloads = names
    }

    private func schedule(_ changes: [SyncPendingChange]) async {
        guard let transport, let available, !changes.isEmpty else { return }
        await transport.schedule(changes, accountID: available)
    }

    func transport(didReport event: SyncTransportEvent) async throws {
        switch event {
        case .saved(let records, _): log.append("saved \(records.map(\.name))")
        case .saveConflicts(let records, _): log.append("conflict \(records.map(\.name))")
        case .savedRecordsMissing(let names, _): log.append("missing \(names)")
        case .deleted(let names, _): log.append("deleted \(names)")
        case .status(let status): log.append("status \(status)")
        case .fetchFinished:
            log.append("fetchFinished")
            fetchesFinished += 1
        default: break
        }
        switch event {
        case .status(let status):
            statuses.append(status)
            if case .available(let id) = status {
                available = id
                await schedule(wantedSaves.keys.sorted().map { .save($0) } + wantedDeletes.sorted().map { .delete($0) })
                if !missingPayloads.isEmpty { await transport?.refetch(missingPayloads, accountID: id) }
                if let action = onAvailable {
                    onAvailable = nil
                    await action()
                }
            } else {
                available = nil
            }
        case .saved(let records, _):
            for record in records {
                tags[record.name] = record.changeTag
                if wantedSaves[record.name] == record.payload {
                    wantedSaves[record.name] = nil
                } else if wantedSaves[record.name] != nil {
                    await schedule([.save(record.name)])
                }
            }
        case .saveConflicts(let records, _):
            for record in records {
                tags[record.name] = record.changeTag
                if wantedSaves[record.name] != nil { await schedule([.save(record.name)]) }
            }
        case .savedRecordsMissing(let names, _):
            for name in names {
                tags[name] = nil
                if wantedSaves[name] != nil { await schedule([.save(name)]) }
            }
        case .deleted(let names, _):
            for name in names {
                tags[name] = nil
                wantedDeletes.remove(name)
            }
        case .fetched(let changed, let deleted, _):
            for record in changed { tags[record.name] = record.changeTag }
            for name in deleted { tags[name] = nil }
        case .health(let health):
            self.health = health
        case .recordsFailing(let names, _):
            failingRecords = names
        default:
            break
        }
    }

    func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        wantedSaves[name].map { SyncOutgoingRecord(name: name, payload: $0, changeTag: tags[name]) }
    }

    func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool {
        log.append("ask delete \(name) -> \(wantedDeletes.contains(name))")
        return wantedDeletes.contains(name)
    }

    var isDone: Bool { wantedSaves.isEmpty && wantedDeletes.isEmpty }
}

/// Defects found in the review of PR 446 (#445), each reproduced first: changes that wait to be
/// sent are never forgotten, the backoff grows per failed kind, and every hint ends with its
/// cause.
@Suite struct CloudSyncTransportRetryTests {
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

    func reconnect(_ backend: FakeBackend, _ statuses: @Sendable () async -> [SyncTransportStatus]) async {
        backend.signal(.network(isAvailable: false))
        await eventually { await statuses().last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await statuses().last == .available(accountID: "A") }
    }

    /// As `reconnect`, for a send that fails at once: the available status may last only a moment.
    func reconnectToFail(_ backend: FakeBackend, _ statuses: @Sendable () async -> [SyncTransportStatus]) async {
        backend.signal(.network(isAvailable: false))
        await eventually { await statuses().last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
    }

    func healths(_ delegate: RecordingDelegate) async -> [SyncTransportHealth] {
        await delegate.events.compactMap { if case .health(let health) = $0 { health } else { nil } }
    }

    // MARK: - 1. A change that waits to be sent is never forgotten

    /// A save added while a send hangs is in no persisted state when the time limit ends the
    /// session; a refresh that is not forced (here a path signal) starts the next session before
    /// the retry. The status is reported again anyway, so the engine schedules the save anew.
    @Test func aSaveAddedBeforeATimeLimitReachesTheServerAfterAnyRefresh() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.statuses == [.available(accountID: "A")] }
        let first = try await backend.firstSession()
        first.setHoldsSends(true)
        await reconnect(backend) { await engine.statuses }
        await eventually { first.isSendHeld }
        await engine.edit("a", Data("a".utf8))
        await eventually { first.pending.contains(.save("a")) }

        await first.timeOut(timer, after: .seconds(600))
        first.releaseSend()

        // Not the retry: a path signal refreshes without force.
        let reports = await engine.statuses.count
        backend.signal(.network(isAvailable: true))
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        await eventually("The unchanged status is reported again") { await engine.statuses.count > reports }
        await eventually("The engine scheduled the save again") { second.pending.contains(.save("a")) }
        await second.send()
        await eventually { await server.record("a")?.payload == Data("a".utf8) }
        #expect(await engine.isDone)
    }

    /// A session that ends while the engine handles the available status (here its time limit)
    /// takes the saves scheduled into it along; the next session gets them again.
    @Test func aSessionEndedWhileTheStatusIsDeliveredKeepsItsSaves() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.statuses == [.available(accountID: "A")] }
        let first = try await backend.firstSession()
        first.setHoldsSends(true)
        await reconnect(backend) { await engine.statuses }
        await eventually { first.isSendHeld }
        await eventually { timer.isWaiting(for: .seconds(600)) }
        backend.signal(.network(isAvailable: false))
        await eventually { await engine.statuses.last == .paused(.noNetwork, accountID: "A") }
        await engine.edit("a", Data("a".utf8))
        let manualTimer = timer
        await engine.setOnAvailable {
            await eventually { first.pending.contains(.save("a")) }
            await first.timeOut(manualTimer, after: .seconds(600))
        }
        backend.signal(.network(isAvailable: true))
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        await eventually("Scheduled again into the new session") { second.pending.contains(.save("a")) }
        first.releaseSend()
    }

    /// A fetch that ends beside a send that hangs stores a state from during that send. The next
    /// session starts from it, and the save goes out all the same: the engine schedules it again.
    @Test func aStateStoredBesideAHangingSendLosesNoSave() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        let first = try await backend.firstSession()
        await eventually { await engine.fetchesFinished == 1 }
        first.setHoldsSends(true)
        await engine.edit("a", Data("a".utf8))
        await reconnect(backend) { await engine.statuses }
        await eventually { first.isSendHeld }
        await eventually { await engine.fetchesFinished == 2 }
        await first.report(.willSend)
        await first.report(.stateUpdate(Data("during the send".utf8)))
        await first.report(.willFetch)
        await first.report(.didFetch)
        #expect(TransportStateStore(folder: folder).engineState(accountID: "A") == Data("during the send".utf8))

        await first.timeOut(timer, after: .seconds(600))
        first.releaseSend()
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        #expect(second.initialState == Data("during the send".utf8))
        // The retry sends at once; otherwise the save waits in the new session.
        await eventually { await server.record("a") != nil || second.pending.contains(.save("a")) }
        if second.pending.contains(.save("a")) { await second.send() }
        await eventually { await server.record("a")?.payload == Data("a".utf8) }
        await eventually { await engine.isDone }
    }

    /// The same after the session's own account change that turns out to be the same account.
    @Test func aSessionEndedByAnAccountChangeOfTheSameAccountKeepsItsSaves() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.statuses == [.available(accountID: "A")] }
        let first = try await backend.firstSession()
        await first.report(.willSend)
        await engine.edit("a", Data("a".utf8))
        await eventually { first.pending.contains(.save("a")) }
        await first.report(.accountChange(currentAccountID: "B"))
        // The account check still says A: the next session starts on the backoff.
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        // The retry sends at once; otherwise the save waits in the new session.
        await eventually { await server.record("a") != nil || second.pending.contains(.save("a")) }
        if second.pending.contains(.save("a")) { await second.send() }
        await eventually { await server.record("a") != nil }
    }

    /// Found by the property test: a deletion that waits for a fetch would replace, once added, a
    /// save the engine scheduled after it; asked, the engine declines the deletion and the save
    /// was gone. The newer intent wins.
    @Test func aSaveAfterADeletionThatWaitsForAFetchIsKept() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.statuses == [.available(accountID: "A")] }
        let session = try await backend.firstSession()
        await eventually { await engine.fetchesFinished == 1 }
        session.setHoldsFetches(true)
        await engine.delete("a")
        await eventually { session.isFetchHeld }
        await engine.edit("a", Data("a".utf8))
        session.setHoldsFetches(false)
        await session.releaseFetch()
        await eventually { await engine.fetchesFinished == 2 }
        await settle()
        #expect(session.pending == [.save("a")])
        await session.send()
        await eventually { await server.record("a")?.payload == Data("a".utf8) }
        #expect(await engine.isDone)
    }

    // MARK: - 2. The backoff grows while sends keep failing

    private func growingOptions(_ delays: [Duration] = [.seconds(1), .seconds(2), .seconds(3)]) -> CloudSyncTransport.Options {
        var options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        options.retryDelays = delays
        return options
    }

    /// Each send fails before the fetch beside it ends. That fetch ends the pause the failure
    /// caused, and still nothing is tried before the timer: one fetch and one send per wait.
    @Test func sendsThatKeepFailingWaitLongerAlthoughFetchesWork() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate, options: growingOptions())
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        session.setSendFailure(.network)
        session.setHoldsFetches(true)
        await reconnectToFail(backend) { await delegate.statuses }
        for (round, delay) in [1, 2, 3, 3].enumerated() {
            await eventually("Waits \(delay) s") { timer.isWaiting(for: .seconds(delay)) }
            await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
            await session.releaseFetch()
            await eventually("The fetch ends the pause") { await delegate.statuses.last == .available(accountID: "A") }
            await settle()
            #expect(session.fetches == 2 + round)
            #expect(session.sendRequests == 1 + round)
            if round == 3 { break }
            timer.fire(.seconds(delay))
        }

        session.setHoldsFetches(false)
        session.setSendFailure(nil)
        timer.fire(.seconds(3))
        await eventually { await server.record("a")?.payload == Data("a".utf8) }
        // A send that worked starts over.
        await eventually { await delegate.events.contains { if case .saved = $0 { true } else { false } } }
        session.setSendFailure(.network)
        await reconnectToFail(backend) { await delegate.statuses }
        await eventually("A success starts with the first wait again") { timer.isWaiting(for: .seconds(1)) }
    }

    /// The other way round: saves that arrive end the pause a failed fetch caused.
    @Test func fetchesThatKeepFailingWaitLongerAlthoughSendsWork() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate, options: growingOptions())
        await delegate.firstFetchEnded()
        let session = try #require(backend.session)
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        #expect(await session.nextBatch()?.saves.count == 1)
        session.setFetchFailure(.network)
        await reconnectToFail(backend) { await delegate.statuses }
        for (round, delay) in [1, 2, 3].enumerated() {
            await eventually("Waits \(delay) s") { timer.isWaiting(for: .seconds(delay)) }
            await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
            await session.report(.sent(CloudSentChanges(saved: [.init(name: "a", changeTag: "\(round)")])))
            await eventually("The save ends the pause") { await delegate.statuses.last == .available(accountID: "A") }
            await settle()
            #expect(session.fetches == 2 + round)
            #expect(session.sendRequests == 1 + round)
            await transport.schedule([.save("a")], accountID: "A")
            #expect(await session.nextBatch()?.saves.count == 1)
            if round == 2 { session.setFetchFailure(nil) }
            timer.fire(.seconds(delay))
        }
        await eventually { await delegate.fetchFinishedCount == 2 }
    }

    /// Waits until `counts` stay the same for a while; a loop never comes to rest.
    private func comesToRest(sourceLocation: SourceLocation = #_sourceLocation, _ counts: () async -> [Int]) async {
        var last = await counts()
        var unchanged = 0
        for _ in 0..<100 {
            await settle()
            let now = await counts()
            unchanged = now == last ? unchanged + 1 : 0
            if unchanged == 8 { return }
            last = now
        }
        Issue.record("Does not come to rest: \(last)", sourceLocation: sourceLocation)
    }

    /// The engine schedules everything that waits again when the pause ends, also what needs a
    /// fetch. That fetch must not end the next pause at once, or both would repeat without a wait.
    @Test(arguments: [true, false])
    func whatTheEngineSchedulesAgainWaitsForTheRetry(isDeletion: Bool) async throws {
        let server = FakeServer()
        await server.put("d", payload: Data("d".utf8))
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine, options: growingOptions())
        await engine.attach(transport)
        let session = try await backend.firstSession()
        await eventually { await engine.fetchesFinished == 1 }
        session.setSendsWhenAdded(true)
        session.setSendFailure(.network)
        if isDeletion {
            await engine.delete("d")
            await eventually { await engine.fetchesFinished == 2 }
        } else {
            await engine.setMissingPayloads(["d"])
        }
        await engine.edit("a", Data("a".utf8))
        for delay in [1, 2, 3] {
            await eventually("Waits \(delay) s") { timer.isWaiting(for: .seconds(delay)) }
            await comesToRest {
                await [session.fetches, session.sendRequests, session.automaticSends, engine.statuses.count]
            }
            #expect(timer.isWaiting(for: .seconds(delay)), "At rest while the retry waits")
            if delay < 3 { timer.fire(.seconds(delay)) }
        }
        #expect(session.fetches < 20, "Only a safety net: how often a wait tries depends on what overlaps")

        session.setSendFailure(nil)
        timer.fire(.seconds(3))
        await eventually { await server.record("a")?.payload == Data("a".utf8) }
        if isDeletion { await eventually("The deletion goes out") { await server.record("d") == nil } }
        await eventually { await engine.isDone }
    }

    /// A fetch is held and a send has failed beside it for lack of network, so the status is
    /// paused and the retry waits. `prepare` asks for that fetch.
    private func pausedBesideAFetch(
        _ backend: FakeBackend, engine: ModelEngine, prepare: (CloudSyncTransport) async -> Void
    ) async throws -> FakeSession {
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        let session = try await backend.firstSession()
        await eventually { await engine.fetchesFinished == 1 }
        session.setHoldsFetches(true)
        await prepare(transport)
        await eventually { session.isFetchHeld }
        await engine.edit("a", Data("a".utf8))
        session.setSendFailure(.network)
        await transport.sendNow()
        await eventually { await engine.statuses.last == .paused(.noNetwork, accountID: "A") }
        await eventually { timer.isWaiting }
        return session
    }

    /// The pause ends before the records without their payload are asked for by name, so the
    /// fetch that ended it also brings them while sends keep failing.
    @Test func theFetchThatEndsThePauseAsksForMissingPayloads() async throws {
        let server = FakeServer()
        await server.put("d", payload: Data("d".utf8))
        let engine = ModelEngine()
        let session = try await pausedBesideAFetch(FakeBackend(server: server), engine: engine) { transport in
            await engine.setMissingPayloads(["d"])
            await transport.refetch(["d"], accountID: "A")
        }
        #expect(session.recordFetches.isEmpty)
        await session.releaseFetch()
        await eventually { session.recordFetches == [["d"]] }
        #expect(timer.isWaiting, "The retry of the send still waits")
    }

    /// A deletion the engine schedules again as the pause ends keeps the fetch it waits for: it
    /// goes out after the one that ended the pause, not after another.
    @Test func theFetchThatEndsThePauseReleasesADeletion() async throws {
        let server = FakeServer()
        await server.put("d", payload: Data("d".utf8))
        let engine = ModelEngine()
        let session = try await pausedBesideAFetch(FakeBackend(server: server), engine: engine) { _ in await engine.delete("d") }
        #expect(!session.pending.contains(.delete("d")))
        await session.releaseFetch()
        await eventually { session.pending.contains(.delete("d")) }
        #expect(session.fetches == 2)
        #expect(timer.isWaiting, "The retry of the send still waits")
    }

    /// Two operations work at once: the result of the second waits as well until the engine has
    /// the available status, or it would still count as part of the pause.
    @Test func noResultOvertakesTheEndOfThePause() async throws {
        let engine = ModelEngine()
        let session = try await pausedBesideAFetch(FakeBackend(server: FakeServer()), engine: engine) { transport in
            await transport.refetch(["d"], accountID: "A")
        }
        let (gate, open) = AsyncStream<Void>.makeStream()
        await engine.setOnAvailable { for await _ in gate { break } }
        let sent = Task { await session.report(.sent(CloudSentChanges(deleted: ["x"]))) }
        await eventually { await engine.statuses.last == .available(accountID: "A") }
        await session.releaseFetch()
        await settle()
        #expect(await engine.fetchesFinished == 1)
        open.yield()
        await eventually { await engine.fetchesFinished == 2 }
        await sent.value
    }

    /// The path coming back is news from outside: it does not wait for a long backoff, but counts
    /// as an activation, so a path that comes and goes tries at most every 30 s.
    @Test func thePathComingBackRetriesBeforeALongWaitEnds() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate, options: growingOptions([.seconds(700)]))
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        session.setSendFailure(.network)
        await reconnectToFail(backend) { await delegate.statuses }
        await eventually { timer.isWaiting(for: .seconds(700)) }
        await eventually { await delegate.fetchFinishedCount == 2 }
        #expect(session.sendRequests == 1)

        for _ in 0..<3 { await reconnect(backend) { await delegate.statuses } }
        await eventually("Once more when the 30 s are over") { timer.isWaiting(for: .seconds(30)) }
        await settle()
        #expect(session.fetches == 2)
        #expect(session.sendRequests == 1)

        session.setSendFailure(nil)
        await server.put("other", payload: Data("o".utf8))
        clock.advance(by: .seconds(30))
        await reconnect(backend) { await delegate.statuses }
        await eventually { await server.record("a")?.payload == Data("a".utf8) }
        await eventually { await fetchedNames(delegate).contains("other") }
        #expect(session.fetches == 3)
        #expect(session.sendRequests == 2)
        #expect(!timer.isWaiting(for: .seconds(700)))
    }

    /// The path went and came back within 30 s while a retry waits: that retry is then the only
    /// one to catch up, so it also fetches what another device changed meanwhile.
    @Test func aRetryThatWaitsFetchesWhatChangedDuringThePause() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setSendFailure(.network)
        await reconnectToFail(backend) { await delegate.statuses }
        await eventually { timer.isWaiting }
        await eventually { await delegate.fetchFinishedCount == 2 }

        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        await server.put("other", payload: Data("o".utf8))
        session.setSendFailure(nil)
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        await eventually { timer.isWaiting(for: .seconds(30)) }
        #expect(session.fetches == 2)
        timer.fire()
        await eventually { await fetchedNames(delegate).contains("other") }
    }

    // MARK: - An account check that tells nothing

    /// The path came back: the pause ends although no check answers, before the engine gets the
    /// result of the fetch that catches up.
    @Test func aPauseEndsWithThePathAlthoughNoCheckAnswers() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.fetchesFinished == 1 }
        backend.signal(.network(isAvailable: false))
        await eventually { await engine.statuses.last == .paused(.noNetwork, accountID: "A") }
        await engine.edit("a", Data("a".utf8))
        let before = await engine.log.count

        backend.account = .couldNotDetermine
        backend.signal(.network(isAvailable: true))
        await eventually { await engine.fetchesFinished == 2 }
        let available = SyncTransportStatus.available(accountID: "A")
        #expect(await Array(engine.log.dropFirst(before)) == ["status \(available)", "fetchFinished"])

        backend.account = .available(accountID: "A")
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually("What waited is sent") { await server.record("a")?.payload == Data("a".utf8) }
    }

    /// A fetch that began before the pause may miss what changed during it: another one follows.
    @Test func aFetchFromBeforeThePauseIsFollowedByAnother() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await delegate.firstFetchEnded()
        let session = try #require(backend.session)
        session.setHoldsFetches(true)
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { session.isFetchHeld }
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.account = .couldNotDetermine
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        await eventually { timer.isWaiting }

        session.setHoldsFetches(false)
        await session.releaseFetch()
        await eventually { await delegate.fetchFinishedCount == 3 }
        await settle()
        #expect(session.fetches == 3, "One more is enough")
    }

    /// The retry tries a full storage again: the status says so although no check answers, and
    /// the fetch of the retry counts.
    @Test func aRetryEndsStorageFullAlthoughNoCheckAnswers() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.fetchesFinished == 1 }
        let session = try #require(backend.session)
        await engine.edit("a", Data("a".utf8))
        session.setSendFailure(.quotaExceeded)
        await transport.sendNow()
        await eventually { await engine.statuses.last == .paused(.storageFull, accountID: "A") }
        await eventually { timer.isWaiting }

        session.setSendFailure(nil)
        backend.account = .couldNotDetermine
        timer.fire()
        await eventually { await engine.statuses.last == .available(accountID: "A") }
        await eventually { await engine.fetchesFinished >= 2 }
        backend.account = .available(accountID: "A")
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { await server.record("a")?.payload == Data("a".utf8) }
    }

    /// Sends fail for lack of network while no check answers: the user sees that cause.
    @Test func aNetworkFailurePausesAlthoughNoCheckAnswers() async throws {
        let backend = FakeBackend(server: FakeServer())
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.fetchesFinished == 1 }
        let session = try #require(backend.session)
        await engine.edit("a", Data("a".utf8))
        backend.account = .couldNotDetermine
        session.setSendFailure(.network)
        await transport.sendNow()
        await eventually { await engine.statuses.last == .paused(.noNetwork, accountID: "A") }
    }

    /// Off and on again while no check answers: the pause ends with the path although no session
    /// runs. What is scheduled then waits for the session, and only for one of its account.
    @Test(arguments: ["A", "B"])
    func withoutASessionWhatIsScheduledWaitsForItsAccount(nextAccount: String) async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let delegate = RecordingDelegate()
        await delegate.setPayload(Data("a".utf8), for: "a")
        let transport = await started(backend, delegate: delegate)
        await delegate.firstFetchEnded()
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        await transport.setActive(false)
        await eventually { await delegate.statuses.last == .paused(.switchedOff, accountID: "A") }
        backend.account = .couldNotDetermine
        await transport.setActive(true)
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.statuses.last == .available(accountID: "A") }
        await eventually("Never up to date") { await healths(delegate).last == .retrying }
        await transport.schedule([.save("a")], accountID: "A")
        await settle()
        #expect(backend.sessions.count == 1)
        #expect(await delegate.fetchFinishedCount == 1)

        backend.account = .available(accountID: nextAccount)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        #expect(second.accountID == nextAccount)
        await eventually { await delegate.fetchFinishedCount >= 2 }
        #expect(await delegate.statuses.last == .available(accountID: nextAccount))
        if nextAccount == "A" {
            await eventually { await server.record("a")?.payload == Data("a".utf8) }
        } else {
            await settle()
            #expect(await delegate.payloadRequests.isEmpty)
            #expect(second.pending.isEmpty)
        }
    }

    /// No check ever answers and fetches work, while sends find no network or a full storage:
    /// nothing is tried before the timer.
    @Test(arguments: [CloudFailure.network, .quotaExceeded])
    func checksThatNeverAnswerDoNotLoop(failure: CloudFailure) async throws {
        let server = FakeServer()
        await server.put("d", payload: Data("d".utf8))
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine, options: growingOptions())
        await engine.attach(transport)
        await eventually { await engine.fetchesFinished == 1 }
        let session = try #require(backend.session)
        backend.account = .couldNotDetermine
        // The fake reports sends of its own as failed for lack of network only.
        if failure == .network { session.setSendsWhenAdded(true) }
        session.setSendFailure(failure)
        await engine.setMissingPayloads(["d"])
        await engine.edit("a", Data("a".utf8))
        await transport.sendNow()
        for _ in 0..<4 {
            await eventually { timer.waitingDurations.contains { $0 <= .seconds(3) } }
            await comesToRest {
                await [backend.accountReads, session.fetches, session.sendRequests, session.automaticSends, engine.statuses.count]
            }
            let wait = try #require(timer.waitingDurations.first { $0 <= .seconds(3) }, "At rest while the retry waits")
            timer.fire(wait)
        }

        session.setSendFailure(nil)
        backend.account = .available(accountID: "A")
        await engine.setMissingPayloads([])
        await eventually {
            if let wait = timer.waitingDurations.first(where: { $0 <= .seconds(3) }) { timer.fire(wait) }
            return await engine.isDone
        }
    }

    /// The engine cannot store the end of the pause, which ends the session: that no check answers
    /// is noted all the same.
    @Test func aStatusThatIsNotStoredHidesNoFailure() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await delegate.firstFetchEnded()
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        backend.account = .couldNotDetermine
        await delegate.failToStore { $0 == .status(.available(accountID: "A")) }
        backend.signal(.network(isAvailable: true))
        await eventually { await delegate.notStored.count == 1 }
        await eventually { await healths(delegate).last == .retrying }
    }

    // MARK: - No network means the last try

    /// A send that failed for lack of network has paused sync; its retry waits one second.
    private func pausedByAFailedSend(_ backend: FakeBackend, engine: ModelEngine) async throws -> FakeSession {
        let transport = await started(backend, delegate: engine, options: growingOptions())
        await engine.attach(transport)
        await eventually { await engine.fetchesFinished == 1 }
        let session = try #require(backend.session)
        await engine.edit("a", Data("a".utf8))
        session.setSendFailure(.network)
        await transport.sendNow()
        await eventually { await engine.statuses.last == .paused(.noNetwork, accountID: "A") }
        await eventually { timer.isWaiting(for: .seconds(1)) }
        return session
    }

    /// The server refuses the retry, so it was reached: the network is no longer the cause, and
    /// nothing is tried before the timer. The send alone shows it too.
    @Test(arguments: [CloudFailure.refused, .other])
    func aRefusedRetryEndsNoNetwork(fetchFailure: CloudFailure) async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let session = try await pausedByAFailedSend(backend, engine: engine)
        session.setFetchFailure(fetchFailure)
        session.setSendFailure(.refused)
        timer.fire(.seconds(1))
        for delay in [2, 3, 3] {
            await eventually("Waits \(delay) s") { timer.isWaiting(for: .seconds(delay)) }
            await comesToRest {
                await [backend.accountReads, session.fetches, session.sendRequests, engine.statuses.count]
            }
            #expect(await engine.statuses.last == .available(accountID: "A"))
            #expect(await engine.health == .retrying)
            #expect(timer.isWaiting(for: .seconds(delay)), "At rest while the retry waits")
            timer.fire(.seconds(delay))
        }
        await eventually { timer.isWaiting(for: .seconds(3)) }
        session.setFetchFailure(nil)
        session.setSendFailure(nil)
        await eventually {
            timer.fire(.seconds(3))
            return await server.record("a")?.payload == Data("a".utf8)
        }
    }

    /// An error that can itself come from a lack of network proves nothing.
    @Test func anUnclearFailureKeepsNoNetwork() async throws {
        let backend = FakeBackend(server: FakeServer())
        let engine = ModelEngine()
        let session = try await pausedByAFailedSend(backend, engine: engine)
        session.setFetchFailure(.other)
        session.setSendFailure(.other)
        timer.fire(.seconds(1))
        await eventually { timer.isWaiting(for: .seconds(2)) }
        await comesToRest { await [backend.accountReads, session.fetches, session.sendRequests, engine.statuses.count] }
        #expect(await engine.statuses.last == .paused(.noNetwork, accountID: "A"))
    }

    /// Without a network that is the cause, not a failure shown before. Once it is back, that
    /// failure gets its whole minute again.
    @Test func noNetworkHidesAnotherFailureAndRestartsItsMinute() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await delegate.firstFetchEnded()
        let session = try #require(backend.session)
        session.setFetchFailure(.other)
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { timer.isWaiting(for: .seconds(60)) }
        clock.advance(by: .seconds(60))
        timer.fire(.seconds(60))
        await eventually { await healths(delegate) == [.retrying, .notResponding] }

        backend.signal(.network(isAvailable: false))
        await eventually { await healths(delegate) == [.retrying, .notResponding, .fine] }
        clock.advance(by: .seconds(300))
        backend.signal(.network(isAvailable: true))
        await eventually { await healths(delegate) == [.retrying, .notResponding, .fine, .retrying] }
        await eventually { timer.isWaiting(for: .seconds(60)) }
        clock.advance(by: .seconds(60))
        timer.fire(.seconds(60))
        await eventually { await healths(delegate).last == .notResponding }
    }

    /// Launched offline: an account no check has confirmed in this run is never available.
    @Test func anAccountOnlyKnownFromEarlierIsNotAvailable() async throws {
        TransportStateStore(folder: folder).setLastAccountID("A")
        let backend = FakeBackend(account: .checkFailed(isNetwork: true))
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.statuses == [.paused(.noNetwork, accountID: "A")] }
        backend.account = .couldNotDetermine
        backend.signal(.network(isAvailable: true))
        await eventually { await healths(delegate).last == .retrying }
        await settle()
        #expect(await delegate.statuses == [.paused(.noNetwork, accountID: "A")])
        #expect(backend.sessions.isEmpty)
    }

    /// Signed out stays signed out until a check answers, also after a network failure.
    @Test func aPauseOfTheAccountStaysWhileNoCheckAnswers() async throws {
        let backend = FakeBackend(account: .checkFailed(isNetwork: true))
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.statuses == [.paused(.noNetwork, accountID: nil)] }
        backend.account = .noAccount
        backend.signal(.accountChanged)
        await eventually { await delegate.statuses.last == .paused(.signedOut, accountID: nil) }
        backend.account = .couldNotDetermine
        backend.signal(.accountChanged)
        await eventually { await healths(delegate).last == .retrying }
        await settle()
        #expect(await delegate.statuses.last == .paused(.signedOut, accountID: nil))
    }

    /// While the path is down, a fetch that still works neither ends the pause nor asks for the
    /// account.
    @Test func aFetchThatWorksWithoutAPathChangesNothing() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await delegate.firstFetchEnded()
        let session = try #require(backend.session)
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        await settle()
        let counts = { await [backend.accountReads, session.fetches, session.sendRequests, delegate.statuses.count] }
        let before = await counts()

        for round in 0..<3 {
            await session.report(.willFetch)
            await session.report(.fetched(changed: [SyncFetchedRecord(name: "d", payload: Data(), changeTag: "\(round)")], deleted: []))
            await session.report(.zoneFetchEnded(nil))
            await session.report(.didFetch)
        }
        await comesToRest(counts)
        #expect(await delegate.fetchFinishedCount == 4)
        #expect(await counts() == before)
    }

    private func fetchedNames(_ delegate: RecordingDelegate) async -> [String] {
        await delegate.events.flatMap { event -> [String] in
            if case .fetched(let changed, _, _) = event { changed.map(\.name) } else { [] }
        }
    }

    /// Other records that go out prove nothing for one that keeps failing.
    @Test func aRecordThatKeepsFailingWaitsLongerAlthoughOthersAreSent() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        var options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        options.retryDelays = [.seconds(1), .seconds(2), .seconds(3)]
        let transport = await started(backend, delegate: delegate, options: options)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("r")], accountID: "A")
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "r", failure: .other)])))
        await eventually { timer.isWaiting(for: .seconds(1)) }
        await delegate.setPayload(Data("b".utf8), for: "b")
        await transport.schedule([.save("b")], accountID: "A")
        await session.send()
        await eventually { await delegate.events.contains { if case .saved = $0 { true } else { false } } }
        // The retry: its send stands for CKSyncEngine's, which fails r again.
        session.setHoldsSends(true)
        timer.fire(.seconds(1))
        await eventually { session.isSendHeld }
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "r", failure: .other)])))
        await eventually("The wait grows") { timer.isWaiting(for: .seconds(2)) }
        session.setHoldsSends(false)
        session.releaseSend()
    }

    /// A send that fails as a whole for full storage pauses as storage full, not as a failure.
    @Test func aWholeSendRefusedForFullStoragePauses() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setSendFailure(.quotaExceeded)
        await reconnectToFail(backend) { await delegate.statuses }
        await eventually { await delegate.statuses.last == .paused(.storageFull, accountID: "A") }
        await settle()
        #expect(await healths(delegate).isEmpty)
    }

    // MARK: - 3. Time limits for what CKSyncEngine runs on its own

    @Test func anUploadCloudKitStartedItselfHasATimeLimit() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.willSend)
        await session.timeOut(timer, after: .seconds(600))
        await eventually { await healths(delegate) == [.retrying] }
    }

    @Test func aFetchBehindAnUploadGetsTheSendLimit() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.willSend)
        session.setHoldsFetches(true)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { session.isFetchHeld }
        await settle()
        #expect(timer.waitingDurations.contains(.seconds(600)))
        #expect(!timer.waitingDurations.contains(.seconds(120)), "Would end a healthy upload")
        await session.releaseFetch()
    }

    // MARK: - 4. A retried deletion while a fetch runs

    @Test func aDeletionRetriedWhileAFetchRunsWaitsForTheNextFetch() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { session.pending.contains(.delete("d")) }
        // CKSyncEngine drops a deletion that failed for good; the transport keeps it.
        session.remove([.delete("d")])
        await session.report(.sent(CloudSentChanges(failedDeletes: [.init(name: "d", failure: .other)])))
        await eventually { timer.isWaiting }

        session.setHoldsFetches(true)
        await transport.schedule([.delete("e")], accountID: "A")
        await eventually { session.isFetchHeld }
        timer.fire()
        await settle()
        session.setHoldsFetches(false)
        await session.releaseFetch()
        await eventually { session.pending.contains(.delete("e")) }
        await eventually("Asked again after the next fetch") { session.pending.contains(.delete("d")) }
    }

    // MARK: - 5. Hints end with their cause

    @Test func aWithdrawnSaveEndsItsHint() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await delegate.setPayload(Data("a".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .other)])))
        await eventually { timer.isWaiting(for: .seconds(60)) }
        clock.advance(by: .seconds(60))
        timer.fire(.seconds(60))
        await eventually { await failing(delegate) == ["a"] }

        await delegate.setPayload(nil, for: "a")
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually("Withdrawn by the engine: no note any more") { await failing(delegate) == [] }
    }

    @Test func aWithdrawnDeletionEndsNotResponding() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { session.pending.contains(.delete("d")) }
        session.remove([.delete("d")])
        await session.report(.sent(CloudSentChanges(failedDeletes: [.init(name: "d", failure: .other)])))
        await eventually { await healths(delegate) == [.retrying] }
        // The engine no longer wants it deleted.
        await delegate.setDeletes("d", false)
        await eventually { timer.isWaiting }
        timer.fire()
        // After a fetch the next send asks the engine, which withdraws the deletion; the retry's
        // own send can come first.
        await eventually("Asked again after a fetch") {
            await delegate.deleteRequests.contains("d") || session.pending.contains(.delete("d"))
        }
        if session.pending.contains(.delete("d")) { await session.send() }
        #expect(await delegate.deleteRequests.contains("d"))
        await eventually { await healths(delegate) == [.retrying, .fine] }
        #expect(!session.pending.contains(.delete("d")))
    }

    func failing(_ delegate: RecordingDelegate) async -> Set<String>? {
        await delegate.events.compactMap { if case .recordsFailing(let names, _) = $0 { names } else { nil } }.last
    }

    // MARK: - 6. A send that failed or sent nothing is no success

    @Test func aSendThatThrowsIsAFailure() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setSendFailure(.other)
        await reconnect(backend) { await delegate.statuses }
        await eventually { await healths(delegate) == [.retrying] }
        await eventually { timer.isWaiting }
    }

    @Test func aSendRefusedWhilePausedDoesNotEndAFailure() async throws {
        let backend = FakeBackend(server: FakeServer())
        let delegate = RecordingDelegate()
        _ = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.zoneSaveFailed(.other))
        await eventually { await healths(delegate) == [.retrying] }
        await delegate.setPayload(Data("a".utf8), for: "a")
        session.add([.save("a")])
        session.setHoldsSends(true)
        await eventually { timer.isWaiting }
        timer.fire()
        await eventually { session.isSendHeld }
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        session.setHoldsSends(false)
        session.releaseSend()
        await settle()
        #expect(await healths(delegate) == [.retrying, .fine], "Without a network that is the cause")
        backend.signal(.network(isAvailable: true))
        await eventually("Nothing was sent, so nothing worked") {
            await healths(delegate).prefix(3) == [.retrying, .fine, .retrying]
        }
    }

    // MARK: - 7. Storage full ends with the switch

    @Test func storageFullEndsWhenSyncIsTurnedOffAndOn() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .quotaExceeded)])))
        await eventually { await delegate.statuses.last == .paused(.storageFull, accountID: "A") }
        await transport.setActive(false)
        await eventually { await delegate.statuses.last == .paused(.switchedOff, accountID: "A") }
        await transport.setActive(true)
        await eventually("Tried again, not storage full without a timer") {
            await delegate.statuses.last == .available(accountID: "A")
        }
    }

    // MARK: - Further cases of the review

    @Test func anAccountFailureOfASaveIsRetriedAndShown() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .account)])))
        await eventually("The account is fine: tried again") { timer.isWaiting }
        await eventually { timer.isWaiting(for: .seconds(60)) }
        clock.advance(by: .seconds(60))
        timer.fire(.seconds(60))
        await eventually { await failing(delegate) == ["a"] }
    }

    @Test func aRecordCloudKitRetriesItselfIsNotSentAgainEarly() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await transport.schedule([.save("a")], accountID: "A")
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .retriedByCloudKit)])))
        await eventually { timer.isWaiting(for: .seconds(60)) }
        await settle()
        #expect(!timer.isWaiting, "The server's retry-after is CKSyncEngine's to keep")
    }

    @Test func aFetchOfAZoneThatDoesNotExistYetFinishes() async throws {
        let backend = FakeBackend()
        let delegate = RecordingDelegate()
        let transport = await started(backend, delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setFetchFailure(.zoneMissing)
        await transport.schedule([.delete("d")], accountID: "A")
        await eventually { await delegate.fetchFinishedCount == 2 }
        await eventually { session.pending.contains(.delete("d")) }
        #expect(await healths(delegate).isEmpty)
    }

    // MARK: - Property: nothing waiting is forgotten

    /// Random interleavings of edits, deletions, sends, time limits, network signals, account
    /// answers and retries. Once everything works again, every save and deletion the engine
    /// wanted is on the server and nothing shows a failure.
    @Test(arguments: 0..<200)
    func nothingThatWaitsIsForgotten(seed: UInt64) async throws {
        var random = SplitMix64(seed: seed)
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let engine = ModelEngine()
        let transport = await started(backend, delegate: engine)
        await engine.attach(transport)
        await eventually { await engine.statuses.contains(.available(accountID: "A")) }
        var expected: [String: Data?] = [:]
        let names = ["a", "b", "c", "d"]
        var version = 0

        var trace: [String] = []
        for _ in 0..<60 {
            let session = backend.session
            let step = random.next() % 10
            switch step {
            case 0, 1:
                let name = names[Int(random.next() % 4)]
                version += 1
                let payload = Data("\(name)\(version)".utf8)
                expected[name] = payload
                await engine.edit(name, payload)
            case 2:
                let name = names[Int(random.next() % 4)]
                expected[name] = .some(nil)
                await engine.delete(name)
            case 3:
                if let session, !session.isEnded { await session.send() }
            case 4:
                if random.next() % 2 == 0 {
                    // A send that hangs: the app becoming active sends at once.
                    session?.setHoldsSends(true)
                    backend.signal(.appBecameActive)
                } else if random.next() % 2 == 0 {
                    // One CKSyncEngine started on its own that hangs.
                    if let session, !session.isEnded { await session.report(.willSend) }
                } else {
                    session?.setHoldsSends(false)
                    session?.releaseSend()
                }
            case 5:
                if timer.isWaiting(for: .seconds(600)) {
                    timer.fire(.seconds(600))
                } else if timer.isWaiting(for: .seconds(120)) {
                    timer.fire(.seconds(120))
                }
            case 6:
                backend.signal(.network(isAvailable: random.next() % 3 != 0))
            case 7:
                backend.account = random.next() % 3 == 0 ? .couldNotDetermine : .available(accountID: "A")
                backend.signal(.accountChanged)
            case 8:
                session?.setFetchFailure([nil, .other, .network][Int(random.next() % 3)])
                session?.setSendFailure(random.next() % 4 == 0 ? .network : nil)
                // A fetch whose database stage fails: its end comes, then it throws.
                session?.setLateFetchFailure(random.next() % 4 == 0 ? .other : nil)
            default:
                if random.next() % 2 == 0 { timer.fire() } else { backend.signal(.appBecameActive) }
            }
            await settle()
            trace.append("step \(step) sessions \(backend.sessions.count) ended \(backend.session?.isEnded ?? true) pending \(backend.session?.pending ?? []) last \(await engine.statuses.last.map { "\($0)" } ?? "-") wanted \(await engine.wantedSaves.keys.sorted()) deletes \(await engine.wantedDeletes.sorted()) log \(await engine.log.suffix(6)) timers \(timer.waitingDurations)")
        }

        // Everything works again; time goes on and CKSyncEngine sends on its own.
        backend.account = .available(accountID: "A")
        backend.signal(.accountChanged)
        backend.signal(.network(isAvailable: true))
        for session in backend.sessions {
            session.setHoldsSends(false)
            session.setFetchFailure(nil)
            session.setLateFetchFailure(nil)
            session.setSendFailure(nil)
            session.releaseSend()
        }
        var isSettled = false
        for _ in 0..<150 {
            for duration in [Duration.seconds(1), .seconds(30), .seconds(60)] where timer.isWaiting(for: duration) {
                clock.advance(by: duration)
                timer.fire(duration)
            }
            if let session = backend.session, !session.isEnded {
                session.setFetchFailure(nil)
                session.setLateFetchFailure(nil)
                session.setSendFailure(nil)
                await session.send()
            }
            await settle()
            if await engine.isDone, await engine.health == .fine { isSettled = true; break }
        }
        let waiting = await engine.wantedSaves.keys.sorted() + engine.wantedDeletes.sorted()
        if !isSettled {
            // The steps and what reached the engine, to follow the interleaving that failed.
            let steps = trace.joined(separator: "\n")
            let log = await engine.log.suffix(25).joined(separator: "\n")
            Issue.record("Seed \(seed): still waiting: \(waiting)\nSteps:\n\(steps)\nEvents:\n\(log)")
        }
        for (name, payload) in expected {
            #expect(await server.record(name)?.payload == payload, "Seed \(seed): \(name)")
        }
        #expect(await engine.statuses.last == .available(accountID: "A"))
        #expect(await engine.failingRecords.isEmpty)
    }
}

/// A small seeded generator, so a failing interleaving can be run again.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &+ 0x9E37_79B9_7F4A_7C15
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
