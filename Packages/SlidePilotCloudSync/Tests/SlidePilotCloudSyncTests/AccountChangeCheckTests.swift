import Foundation
import SlidePilotCore
import Synchronization
import Testing
@testable import SlidePilotCloudSync

/// CloudKit with one zone per account. As with `CKContainer.privateCloudDatabase`, a session
/// talks to the database of the account that is signed in when the session is made, whatever
/// account the transport believes it runs for.
final class AccountsBackend: CloudSyncBackend {
    private struct State {
        var account: CloudAccountStatus
        var sessions: [FakeSession] = []
        var signals: AsyncStream<CloudSignal>.Continuation?
    }

    private let state: Mutex<State>
    let servers: [String: FakeServer]

    init(account: String, servers: [String: FakeServer]) {
        state = Mutex(State(account: .available(accountID: account)))
        self.servers = servers
    }

    var account: CloudAccountStatus {
        get { state.withLock { $0.account } }
        set { state.withLock { $0.account = newValue } }
    }

    var sessions: [FakeSession] { state.withLock { $0.sessions } }
    var session: FakeSession? { sessions.last }

    func accountStatus() async -> CloudAccountStatus { account }

    func makeSession(id: UUID, accountID: String, state data: Data?, handler: any CloudSessionHandler) -> any CloudSession {
        let signedIn: String? = if case .available(let id) = account { id } else { nil }
        let session = FakeSession(id: id, accountID: accountID, state: data, handler: handler, server: signedIn.flatMap { servers[$0] })
        state.withLock { $0.sessions.append(session) }
        return session
    }

    func signals() -> AsyncStream<CloudSignal> {
        let (stream, continuation) = AsyncStream<CloudSignal>.makeStream()
        state.withLock { $0.signals = continuation }
        return stream
    }

    /// The device signs in to `account`: the status changes and the system posts its notice.
    func signIn(_ account: String?) {
        self.account = account.map { .available(accountID: $0) } ?? .noAccount
        _ = state.withLock { $0.signals?.yield(.accountChanged) }
    }
}

/// An independent check of the account change in the CloudKit transport (SYNC-08, ADR 0025):
/// what is pending for one account never reaches another account's database, and the engine
/// state of each account stays its own.
@Suite struct AccountChangeCheckTests {
    let folder = temporaryFolder()
    let keeper = Keeper()
    let serverA = FakeServer()
    let serverB = FakeServer()
    let clock = FakeClock()

    private func backend() -> AccountsBackend {
        AccountsBackend(account: "A", servers: ["A": serverA, "B": serverB])
    }

    private func started(_ backend: AccountsBackend) async -> (CloudSyncTransport, RecordingDelegate) {
        let transport = CloudSyncTransport(backend: backend, folder: folder, options: .init(retryDelays: [.seconds(1)], sleep: ManualTimer().sleep, now: clock.now))
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        return (transport, delegate)
    }

    // MARK: - The transport alone

    /// The account changes while the payloads of a batch are built, which takes longer than the
    /// first check counts for, before its signal: the batch does not go out, and the save stays
    /// pending for its account.
    @Test func aBatchWhoseAccountChangedWhileItWasBuiltStaysHome() async throws {
        let backend = backend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await delegate.setPayload(Data("of A".utf8), for: "a")
        await delegate.setOnPayload { [clock] in
            backend.account = .available(accountID: "B")
            clock.advance(by: .seconds(6))
        }
        await transport.schedule([.save("a")], accountID: "A")
        await first.send()
        #expect(await delegate.payloadRequests == ["a"])
        #expect(await serverA.allRecords.isEmpty)
        #expect(await serverB.allRecords.isEmpty)
        #expect(first.pending == [.save("a")] || first.isEnded)
    }

    @Test func savesPendingForTheOldAccountNeverReachTheNewAccountsDatabase() async throws {
        let backend = backend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await delegate.setPayload(Data("of A".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        #expect(first.pending == [.save("a")])

        // The engine reports the change while the save is pending.
        backend.account = .available(accountID: "B")
        await first.report(.accountChange(currentAccountID: "B"))
        #expect(first.isEnded)
        await eventually { await delegate.statuses.last == .available(accountID: "B") }
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        #expect(second.accountID == "B")
        #expect(second.initialState == nil)
        await eventually { await delegate.fetchFinishedCount == 2 }
        #expect(second.pending.isEmpty)

        // Neither session sends it, and a late schedule for A is dropped.
        await first.send()
        await second.send()
        await transport.schedule([.save("a")], accountID: "A")
        await second.send()
        #expect(second.pending.isEmpty)
        #expect(await delegate.payloadRequests.isEmpty)
        #expect(await serverB.allRecords.isEmpty)
        #expect(await serverA.allRecords.isEmpty)
    }

    /// The batch of account A is on its way when the account changes: its result, the state
    /// updates and a late batch request of the ended session reach nobody.
    @Test func resultsOfTheOldAccountsSessionAreDroppedAfterTheChange() async throws {
        let backend = backend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await first.report(.stateUpdate(Data("A1".utf8)))
        await delegate.setPayload(Data("of A".utf8), for: "a")
        await transport.schedule([.save("a")], accountID: "A")
        await first.report(.willSend)
        #expect(await first.nextBatch()?.saves.map(\.name) == ["a"])

        backend.signIn("B")
        await eventually { await delegate.statuses.last == .available(accountID: "B") }
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        await eventually { await delegate.fetchFinishedCount == 2 }
        await second.report(.stateUpdate(Data("B1".utf8)))
        await delegate.clear()

        // As `CKSyncEngine` might still report for the engine that was cancelled.
        await transport.session(first.id, didReport: .stateUpdate(Data("A2 after the change".utf8)))
        await transport.session(first.id, didReport: .sent(CloudSentChanges(saved: [.init(name: "a", changeTag: "t")])))
        await transport.session(first.id, didReport: .fetched(changed: [SyncFetchedRecord(name: "x", payload: Data("x".utf8), changeTag: "t")], deleted: []))
        await transport.session(first.id, didReport: .didSend)
        #expect(await transport.session(first.id, batchFor: [.save("a")]) == nil)
        await settle()
        #expect(await delegate.events.isEmpty)
        #expect(await delegate.payloadRequests == ["a"])
        let store = TransportStateStore(folder: folder)
        #expect(store.engineState(accountID: "A") == Data("A1".utf8))
        #expect(store.engineState(accountID: "B") == Data("B1".utf8))

        // Each account resumes its own state, several rounds.
        for round in 1...3 {
            backend.signIn("A")
            await eventually { backend.session?.accountID == "A" && backend.sessions.count == 1 + round * 2 }
            #expect(backend.session?.initialState == Data("A1".utf8))
            backend.signIn("B")
            await eventually { backend.session?.accountID == "B" && backend.sessions.count == 2 + round * 2 }
            #expect(backend.session?.initialState == Data("B1".utf8))
        }
    }

    /// Signing out and in to another account: no session runs in between, and what was buffered
    /// for the old account before its session ran is dropped, not handed to the new one.
    @Test func savesBufferedForTheOldAccountAreDroppedOnSignOut() async throws {
        let backend = backend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await delegate.setPayload(Data("of A".utf8), for: "a")
        await transport.schedule([.save("a"), .delete("d")], accountID: "A")
        await delegate.setDeletes("d", true)

        backend.signIn(nil)
        await eventually { await delegate.statuses.last == .paused(.signedOut, accountID: nil) }
        #expect(first.isEnded)
        await transport.schedule([.save("a")], accountID: "A")
        backend.signIn("B")
        await eventually { backend.sessions.count == 2 }
        let second = try #require(backend.session)
        await eventually { await delegate.fetchFinishedCount >= 2 }
        await settle()
        await second.send()
        #expect(second.pending.isEmpty)
        #expect(await delegate.deleteRequests.isEmpty)
        #expect(await serverB.allRecords.isEmpty)
    }

    /// Documents an assumption, it does not prove safety: a state update that `CKSyncEngine`
    /// sends for the new account before its account change event is stored under the old
    /// account. The transport cannot tell; it relies on the account change event coming first.
    @Test func aStateUpdateBeforeTheAccountChangeEventIsStoredUnderTheOldAccount() async throws {
        let backend = backend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let first = try #require(backend.session)
        await first.report(.stateUpdate(Data("A1".utf8)))
        backend.account = .available(accountID: "B")
        await first.report(.stateUpdate(Data("reset for B".utf8)))
        await first.report(.accountChange(currentAccountID: "B"))
        await eventually { backend.sessions.count == 2 }
        #expect(TransportStateStore(folder: folder).engineState(accountID: "A") == Data("reset for B".utf8))
        #expect(backend.session?.initialState == nil)
    }

    // MARK: - With the engine

    private struct Parts {
        let backend: AccountsBackend
        let engine: SyncEngine
        let companions: CompanionStore
    }

    private func engine() async -> Parts {
        let backend = backend()
        let transport = CloudSyncTransport(backend: backend, folder: folder.appending(path: "Transport"))
        let companions = CompanionStore(directory: folder.appending(path: "Documents"), locator: EngineFitTests.PathLocator())
        let engine = SyncEngine(
            companions: companions, state: SyncStateStore(directory: folder.appending(path: "Sync")), transport: transport,
            isEnabled: true, carriesDrawings: true, joiningNotes: { first, _ in first },
            fingerprints: { entry in
                SyncPDF(fingerprint: DeckFingerprint(unreadAt: DeckLocation(fileName: entry.pdf.fileName), pageCount: entry.pdf.pageCount), modified: nil)
            }
        )
        await engine.start()
        return Parts(backend: backend, engine: engine, companions: companions)
    }

    private func setNotesMode(_ mode: NotesMode, in companions: CompanionStore) async throws {
        var entry: CompanionEntry
        if let stored = await companions.entries().first {
            entry = stored
        } else {
            entry = try #require(await companions.open(pdfAt: URL(filePath: "/decks/Talk.pdf"), pageCount: 3)).entry
        }
        entry.settings.notesMode = mode
        await companions.save(entry)
    }

    /// The engine and the transport together: an edit is pending for A when the account
    /// changes. B gets nothing before the user's answer; back in A the edit goes to A.
    @Test func anEditPendingForTheOldAccountGoesOnlyThereAfterSwitchingBack() async throws {
        let parts = await engine()
        let (backend, engine, companions) = (parts.backend, parts.engine, parts.companions)
        await eventually { await engine.status.state == .upToDate }
        let first = try #require(backend.session)
        try await setNotesMode(.split, in: companions)
        await engine.waitUntilIdle()
        await eventually { first.pending.count == 1 }
        await first.send()
        await engine.waitUntilIdle()
        let inA = try #require(await serverA.allRecords.first)
        #expect(EngineFitTests.notesMode(inA) == .split)

        try await setNotesMode(.text, in: companions)
        await engine.waitUntilIdle()
        await eventually { first.pending.count == 1 }

        backend.signIn("B")
        await eventually {
            let status = await engine.status
            return status.accountID == "B" && status.canTakeOver
        }
        let second = try #require(backend.session)
        #expect(second.accountID == "B")
        await first.send()
        await second.send()
        await engine.waitUntilIdle()
        #expect(second.pending.isEmpty)
        #expect(await serverB.allRecords.isEmpty)
        #expect(await serverA.allRecords == [inA])
        #expect(await engine.status.otherAccountQuestionCount == 1)

        // More edits under B change nothing in either account.
        try await setNotesMode(.split, in: companions)
        try await setNotesMode(.text, in: companions)
        await engine.waitUntilIdle()
        await second.send()
        #expect(await serverB.allRecords.isEmpty)
        #expect(await serverA.allRecords == [inA])

        backend.signIn("A")
        await eventually {
            let status = await engine.status
            return status.accountID == "A" && status.canTakeOver
        }
        let third = try #require(backend.session)
        await eventually { third.pending.count == 1 }
        await third.send()
        await engine.waitUntilIdle()
        let after = try #require(await serverA.allRecords.first)
        #expect(await serverA.allRecords.count == 1)
        #expect(EngineFitTests.notesMode(after) == .text)
        #expect(await serverB.allRecords.isEmpty)
        await eventually { await engine.status.state == .upToDate }
        await engine.stop()
    }

    /// The same with a takeover in between: the edit pending for A goes to B with the entry,
    /// and A's record stays as it was, also after switching back.
    @Test func aTakeoverSendsThePendingEditToTheNewAccountOnly() async throws {
        let parts = await engine()
        let (backend, engine, companions) = (parts.backend, parts.engine, parts.companions)
        await eventually { await engine.status.state == .upToDate }
        let first = try #require(backend.session)
        try await setNotesMode(.split, in: companions)
        await engine.waitUntilIdle()
        await eventually { first.pending.count == 1 }
        await first.send()
        await engine.waitUntilIdle()
        let inA = try #require(await serverA.allRecords.first)
        try await setNotesMode(.text, in: companions)
        await engine.waitUntilIdle()
        await eventually { first.pending.count == 1 }

        backend.signIn("B")
        await eventually {
            let status = await engine.status
            return status.accountID == "B" && status.canTakeOver
        }
        let second = try #require(backend.session)
        #expect(await engine.takeOverOtherAccountEntries(into: "B"))
        await eventually { second.pending.count == 1 }
        await second.send()
        await engine.waitUntilIdle()
        let inB = try #require(await serverB.allRecords.first)
        #expect(await serverB.allRecords.count == 1)
        #expect(EngineFitTests.notesMode(inB) == .text)
        #expect(await serverA.allRecords == [inA])
        await eventually { await engine.status.state == .upToDate }

        backend.signIn("A")
        await eventually {
            let status = await engine.status
            return status.accountID == "A" && status.canTakeOver
        }
        let third = try #require(backend.session)
        await settle()
        await third.send()
        await engine.waitUntilIdle()
        #expect(third.pending.isEmpty)
        #expect(await serverA.allRecords == [inA])
        #expect(await serverB.allRecords == [inB])
        #expect(await engine.status.otherAccountQuestionCount == 1)
        await engine.stop()
    }
}
