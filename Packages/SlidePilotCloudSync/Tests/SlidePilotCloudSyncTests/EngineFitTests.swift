import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// The engine of SlidePilotCore against this transport, with the fake backend and a server in
/// memory: the two fit (a save, a fetch, a conflict, a record that disappeared).
@Suite struct EngineFitTests {
    let folder = temporaryFolder()

    /// Bookmarks are paths; every PDF exists.
    struct PathLocator: PDFLocator {
        func bookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
        func resolve(_ bookmark: Data) -> ResolvedBookmark? { ResolvedBookmark(url: URL(filePath: String(decoding: bookmark, as: UTF8.self)), isStale: false) }
        func isSameFile(_ first: URL, _ second: URL) -> Bool { first == second }
        func documentIdentifier(of url: URL) -> Int? { nil }
    }

    @Test func engineSavesFetchesAndMergesThroughTheTransport() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let transport = CloudSyncTransport(backend: backend, folder: folder.appending(path: "Transport"))
        let companions = CompanionStore(directory: folder.appending(path: "Documents"), locator: PathLocator())
        let engine = SyncEngine(
            companions: companions, state: SyncStateStore(directory: folder.appending(path: "Sync")), transport: transport,
            isEnabled: true, carriesDrawings: true, joiningNotes: { first, _ in first },
            fingerprints: { entry in
                SyncPDF(fingerprint: DeckFingerprint(unreadAt: DeckLocation(fileName: entry.pdf.fileName), pageCount: entry.pdf.pageCount), modified: nil)
            }
        )
        // The transport starts inactive; SyncEngine.start() switches it on before it starts it.
        await engine.start()
        let session = try await backend.firstSession()
        await eventually { await engine.status.state == .upToDate }

        // A deck setting makes the entry's synced content not empty: it gets a record.
        let opening = try #require(await companions.open(pdfAt: URL(filePath: "/decks/Talk.pdf"), pageCount: 3))
        var entry = opening.entry
        entry.settings.notesMode = .split
        await companions.save(entry)
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        let saved = try #require(await server.allRecords.first)
        #expect(Self.notesMode(saved) == .split)
        await eventually { await engine.status.state == .upToDate }

        // A fetch brings the device's own record back: nothing changes, nothing is sent.
        try await session.fetch()
        await engine.waitUntilIdle()
        #expect(session.pending.isEmpty)

        // Another device saved meanwhile: the save is refused, merged with the server's version
        // and sent again with its change tag.
        await server.put(saved.name, payload: saved.payload)
        entry = try #require(await companions.entries().first)
        entry.settings.notesMode = .text
        await companions.save(entry)
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        let merged = try #require(await server.record(saved.name))
        #expect(Self.notesMode(merged) == .text)
        #expect(merged.changeTag != saved.changeTag)

        // The record disappears without a mark: the entry keeps its data and goes up again.
        _ = await server.apply(CloudBatch(deletions: [saved.name]))
        try await session.fetch()
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        let again = try #require(await server.record(saved.name))
        #expect(Self.notesMode(again) == .text)
        #expect(await companions.entries().first?.settings.notesMode == .text)
        await eventually { await engine.status.state == .upToDate }
        await engine.stop()
    }

    /// Sends fail for lack of network, fetches work: a fetch that ends such a pause counts, so an
    /// entry without a link gets its record without waiting for the retry of the send.
    @Test func anEntryIsDecidedWhileOnlySendsFail() async throws {
        let backend = FakeBackend(server: FakeServer())
        let timer = ManualTimer()
        let (engine, companions) = engine(backend: backend, timer: timer)
        await engine.start()
        let session = try await backend.firstSession()
        await eventually { await engine.status.state == .upToDate }

        session.setSendFailure(.network)
        session.setHoldsFetches(true)
        backend.signal(.network(isAvailable: false))
        await eventually { await engine.status.state == .paused(.noNetwork) }
        backend.signal(.network(isAvailable: true))
        await eventually { session.isFetchHeld }
        await eventually { timer.isWaiting }
        await eventually { await engine.status.state == .paused(.noNetwork) }
        try await addTalk(to: companions)
        await engine.waitUntilIdle()
        #expect(session.pending.isEmpty)

        await session.releaseFetch()
        await eventually("Decided with the fetch that ended the pause") { session.pending.count == 1 }
        #expect(timer.isWaiting, "The retry of the send still waits")
        #expect(session.fetches == 2)
        await engine.stop()
    }

    /// A refused zone save ends such a pause too, at once: a fetch that finishes before the account
    /// check after it has answered counts.
    @Test func aFetchRightAfterARefusalEndedThePauseCounts() async throws {
        let backend = FakeBackend(server: FakeServer())
        let timer = ManualTimer()
        let (engine, companions) = engine(backend: backend, timer: timer)
        await engine.start()
        let session = try await backend.firstSession()
        await eventually { await engine.status.state == .upToDate }

        session.setSendFailure(.network)
        session.setHoldsFetches(true)
        backend.signal(.network(isAvailable: false))
        await eventually { await engine.status.state == .paused(.noNetwork) }
        backend.signal(.network(isAvailable: true))
        await eventually { session.isFetchHeld }
        await eventually { timer.isWaiting }
        await eventually { await engine.status.state == .paused(.noNetwork) }
        try await addTalk(to: companions)
        await settle()
        await engine.waitUntilIdle()
        #expect(session.pending.isEmpty)

        backend.setHoldsAccountChecks(true)
        await session.report(.zoneSaveFailed(.refused))
        await eventually { backend.heldAccountChecks == 1 }
        await session.releaseFetch()
        await settle()
        await engine.waitUntilIdle()
        backend.setHoldsAccountChecks(false)
        backend.releaseAccountChecks()
        await eventually("Decided with the fetch that finished meanwhile") { session.pending.count == 1 }
        #expect(timer.isWaiting, "The retry still waits")
        #expect(session.fetches == 2)
        await engine.stop()
    }

    /// The network path is gone for hours and a fetch still ends meanwhile: it does not end the
    /// pause, and what it saw is old once the path is back. The next fetch decides.
    @Test func aFetchThatFinishesDuringThePauseDecidesNothingAfterIt() async throws {
        let backend = FakeBackend(server: FakeServer())
        let (engine, companions) = engine(backend: backend, timer: ManualTimer())
        await engine.start()
        let session = try await backend.firstSession()
        await eventually { await engine.status.state == .upToDate }

        session.setHoldsFetches(true)
        backend.signal(.network(isAvailable: false))
        await eventually { await engine.status.state == .paused(.noNetwork) }
        backend.signal(.network(isAvailable: true))
        await eventually { session.isFetchHeld }
        backend.signal(.network(isAvailable: false))
        await eventually { await engine.status.state == .paused(.noNetwork) }
        try await addTalk(to: companions)
        await session.releaseFetch()
        await settle()
        await engine.waitUntilIdle()
        #expect(await engine.status.state == .paused(.noNetwork))

        backend.signal(.network(isAvailable: true))
        await eventually("The path coming back fetches") { session.isFetchHeld }
        await settle()
        await engine.waitUntilIdle()
        #expect(session.pending.isEmpty, "Not decided with the fetch of the pause")
        await session.releaseFetch()
        await eventually { session.pending.count == 1 }
        await engine.stop()
    }

    /// Launched offline, or with sync off and then turned on, while no account check answers: what
    /// was known before gives way to Retrying once that lasted a minute.
    @Test(arguments: [SyncPauseReason.noNetwork, .switchedOff])
    func checksThatNeverAnswerEndAnOldPause(reason: SyncPauseReason) async throws {
        let backend = FakeBackend(account: .checkFailed(isNetwork: true))
        let timer = ManualTimer()
        let clock = FakeClock()
        let (engine, _) = engine(backend: backend, timer: timer, clock: clock, isEnabled: reason != .switchedOff)
        await engine.start()
        await eventually { await engine.status.state == .paused(reason) }
        // With the switch off the engine shows it before the transport reports it.
        await settle()
        backend.account = .couldNotDetermine
        if reason == .switchedOff { await engine.setEnabled(true) } else { backend.signal(.network(isAvailable: true)) }
        await eventually { timer.isWaiting(for: .seconds(60)) }
        #expect(await engine.status.state == .paused(reason))
        clock.advance(by: .seconds(60))
        timer.fire(.seconds(60))
        await eventually { await engine.status.state == .notResponding }
        #expect(backend.sessions.isEmpty)
        await engine.stop()
    }

    private func engine(
        backend: FakeBackend, timer: ManualTimer, clock: FakeClock = FakeClock(), isEnabled: Bool = true
    ) -> (SyncEngine, CompanionStore) {
        let transport = CloudSyncTransport(
            backend: backend, folder: folder.appending(path: "Transport"), options: CloudSyncTransportTests.options(timer: timer, clock: clock)
        )
        let companions = CompanionStore(directory: folder.appending(path: "Documents"), locator: PathLocator())
        let engine = SyncEngine(
            companions: companions, state: SyncStateStore(directory: folder.appending(path: "Sync")), transport: transport,
            isEnabled: isEnabled, carriesDrawings: true, joiningNotes: { first, _ in first },
            fingerprints: { entry in
                SyncPDF(fingerprint: DeckFingerprint(unreadAt: DeckLocation(fileName: entry.pdf.fileName), pageCount: entry.pdf.pageCount), modified: nil)
            }
        )
        return (engine, companions)
    }

    private func addTalk(to companions: CompanionStore) async throws {
        let opening = try #require(await companions.open(pdfAt: URL(filePath: "/decks/Talk.pdf"), pageCount: 3))
        var entry = opening.entry
        entry.settings.notesMode = .split
        await companions.save(entry)
    }

    /// The synced settings are JSON values by name, in the setting's own encoding.
    static func notesMode(_ record: SyncFetchedRecord) -> NotesMode? {
        guard case .record(let decoded) = SyncRecord.decode(record.payload),
              case .string(let rawValue) = decoded.content.settings["notesMode"]
        else { return nil }
        return NotesMode(rawValue: rawValue)
    }
}
