import Foundation
import Testing
@testable import SlidePilotCore

/// Records this version cannot read yet (SYNC-08, ADR 0025, "Unreadable records"): a record of a
/// later version under the name of the file, and a record whose payload was not downloaded.
@Suite
struct SyncEngineRecordStateTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()
    static let laterVersion = Data(#"{"formatVersion":99,"future":true}"#.utf8)

    private func device() async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        device.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        return device
    }

    private var derivedName: String {
        get throws { try #require(SyncRecordName.derived(from: MatchingPDF.original)) }
    }

    // MARK: - B1: a later-version record under the file's name

    /// The entry joins the record a later version wrote for its file, instead of a second record
    /// under a random name.
    @Test(arguments: [false, true])
    func anEntryJoinsTheLaterVersionRecordOfItsFile(opensAfterTheFetch: Bool) async throws {
        let name = try derivedName
        _ = await cloud.put(name, payload: Self.laterVersion, account: "A")
        let device = await device()
        if opensAfterTheFetch { await device.sync() }
        let entry = await device.createEntry { $0.setNote("mine") }
        for _ in 0..<2 { await device.sync() }
        #expect(await device.engine.links() == [name: entry.id])
        #expect(await cloud.records().keys.sorted() == [name])
        #expect(await cloud.records()[name]?.payload == Self.laterVersion, "Never overwritten")
        #expect(await device.entry()?.note() == "mine")
    }

    /// A second entry of the same file, while the first holds the record: a record of its own.
    @Test func aSecondEntryOfTheFileGetsARecordOfItsOwn() async throws {
        let name = try derivedName
        _ = await cloud.put(name, payload: Self.laterVersion, account: "A")
        let device = await device()
        device.pdfs["Copy.pdf"] = MatchingPDF.copy
        let first = await device.createEntry { $0.setNote("one") }
        for _ in 0..<2 { await device.sync() }
        let second = await device.createEntry(named: "Copy.pdf") { $0.setNote("two") }
        for _ in 0..<2 { await device.sync() }
        let links = await device.engine.links()
        #expect(links[name] == first.id)
        let other = try #require(links.first { $0.value == second.id }?.key)
        #expect(other != name)
        #expect(UUID(uuidString: other) != nil, "Random name")
        #expect(await cloud.records().count == 2)
    }

    // MARK: - B4: state writes that fail

    /// The fetch is reported as not stored, so the transport delivers it again; the write is
    /// tried again at the next step and nothing is lost after a restart.
    @Test func aFailedStateWriteIsRetriedAndTheFetchComesAgain() async throws {
        let (x, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        await x.setNote("two")
        await x.sync()
        y.writeFailures.isOn = true
        await y.fetch()
        await y.settle()
        #expect(await y.transport.notStoredCount == 1)
        // The app ends before a write succeeded: the state on disk is the old one.
        await y.restart()
        y.writeFailures.isOn = false
        await y.sync()
        #expect(await y.entry()?.note() == "two")
        await y.setNote("three")
        await y.sync()
        await x.sync()
        #expect(await x.entry()?.note() == "three")
        #expect(await cloud.records().count == 1)
        #expect(await y.transport.notStoredCount == 1)
    }

    @Test func aFailedStateWriteIsWrittenWhenTheAppLeavesTheForeground() async throws {
        let (x, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        await x.setNote("two")
        await x.sync()
        y.writeFailures.isOn = true
        await y.fetch()
        await y.settle()
        y.writeFailures.isOn = false
        await y.engine.appDidEnterBackground()
        let name = try #require(await cloud.records().keys.first)
        let accounts = await SyncStateStore(directory: y.root.appending(path: "Sync")).loadState().accounts
        let fetched = try #require(accounts.first { $0.accountID == "A" }?.links[name]?.fetched)
        #expect(fetched.record == (await cloud.records()[name]))
        await y.sync()
        #expect(await y.transport.notStoredCount == 1)
        #expect(await y.entry()?.note() == "two")
    }

    /// Content that cannot be encoded is not kept as a failed write: it would never be written,
    /// and every event of the account would count as not stored for good.
    @Test func contentThatCannotBeEncodedBlocksNothing() async throws {
        let store = SyncStateStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        await store.saveAccount(SyncAccountState(accountID: "A"))
        var link = SyncLink(name: "bad", entryID: UUID())
        link.local = SyncSample.record(SyncedDeck(settings: ["notesMode": .number(.nan)], lastOpened: SyncSample.time(0)))
        #expect(await store.save(link, accountID: "A") == false)
        #expect(await store.hasFailedWrites == false)
        #expect(await store.save(SyncLink(name: "good", entryID: UUID()), accountID: "A"))
    }

    // MARK: - D2: leaving the foreground

    /// The change of the last save goes up with the one send the app waits for.
    @Test func leavingTheForegroundSendsWhatTheLastSaveChanged() async throws {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        await device.edit { $0.setNote("two") }
        await device.engine.waitUntilIdle()
        await device.engine.appDidEnterBackground()
        await device.engine.sendNow()
        #expect(await device.transport.sendNowCount == 1)
        #expect(await cloud.decodedRecords().first?.content.notes[0]?.text == SyncSample.text("two"))
    }

    // MARK: - B6: clocks that differ

    /// X's clock is an hour ahead. Y edits the note after it got X's version: Y's change is dated
    /// after X's, not an hour before it.
    @Test func aChangeAfterAVersionFromAClockAheadIsDatedAfterIt() async throws {
        let ahead = SyncTestClock()
        ahead.advance(by: 3600)
        let x = await SyncDevice(cloud: cloud, clock: ahead)
        await x.createEntry { $0.setNote("x") }
        await x.sync()
        let y = await SyncDevice(cloud: cloud, clock: clock)
        await y.createEntry()
        await y.sync()
        // The first version carries no dates; a change after it does.
        await x.setNote("x2")
        await x.sync()
        await y.sync()
        #expect(await y.entry()?.note() == "x2")
        let xDate = try #require(await cloud.decodedRecords().first?.dates.notes[0])
        await y.setNote("y")
        await y.sync()
        let yDate = try #require(await cloud.decodedRecords().first?.dates.notes[0])
        #expect(yDate > xDate)
        await x.sync()
        #expect(await x.entry()?.note() == "y")
    }

    // MARK: - B2: a record whose payload was not downloaded

    @Test func aRecordThatWasNotDownloadedIsFetchedAgain() async throws {
        let (x, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let name = try #require(await cloud.records().keys.first)
        let id = try #require(await y.entry()?.id)
        await x.setNote("from x")
        await x.sync()
        let readable = try #require(await cloud.records()[name]?.payload)
        await cloud.replacePayloadQuietly(name, payload: Data())
        await y.fetch()
        await y.settle()

        let status = await y.engine.status
        #expect(status.exceptions.isEmpty, "Not damaged: no note")
        #expect(status.newCopyEntryIDs.isEmpty)
        #expect(status.state == .syncing)
        #expect(await y.transport.refetchRequests["A"] == [name])
        await y.engine.syncAsNewCopy([id], in: "A")
        #expect(await y.engine.links() == [name: id], "Refused: the entry keeps its record")
        #expect(await cloud.records().count == 1)
        #expect(await cloud.records()[name]?.payload == Data(), "Never overwritten")

        await cloud.replacePayloadQuietly(name, payload: readable)
        await y.sync()
        #expect(await y.entry()?.note() == "from x")
        #expect(await y.engine.status.state == .upToDate)
        #expect(await y.engine.status.exceptions.isEmpty)
    }

    /// A first conflict whose server version came without its payload is not decided on it: the
    /// payload is asked for, and the entry is matched against the version once it arrives. Here
    /// another deck holds the name, so the entry gives the name up.
    @Test func aFirstConflictWithoutItsPayloadIsDecidedOnceThePayloadArrives() async throws {
        let name = try derivedName
        let device = await device()
        await device.transport.setFailsSends(true)
        let entry = await device.createEntry { $0.setNote("mine") }
        for _ in 0..<2 { await device.sync() }
        #expect(await device.engine.links() == [name: entry.id])
        let theirs = SyncSample.record(
            SyncedDeck(settings: [:], notes: [0: SyncSample.note("theirs")], lastOpened: SyncSample.time(1)), fingerprint: MatchingPDF.budget
        )
        let record = await cloud.put(name, payload: try theirs.encoded(), account: "A")

        let bare = SyncFetchedRecord(name: name, payload: Data(), changeTag: record.changeTag)
        await device.transport.deliver(.saveConflicts([bare], accountID: "A"))
        await device.settle()
        #expect(await device.transport.refetchRequests["A"] == [name])
        #expect(await cloud.records()[name]?.payload == record.payload, "Never overwritten")

        await device.transport.setFailsSends(false)
        for _ in 0..<2 { await device.sync() }
        let links = await device.engine.links()
        #expect(links[name] != entry.id, "Matched against the version that arrived")
        #expect(links.values.contains(entry.id))
        #expect(await cloud.records()[name]?.payload == record.payload)
        #expect(await device.entry()?.note() == "mine")
    }

    /// Delivers the record `name` as it is in iCloud now, as the answer to a refetch.
    private func answerRefetch(_ name: String, on device: SyncDevice) async throws {
        let record = try #require(await cloud.records()[name])
        await device.transport.deliver(.fetched(changed: [record], deleted: [], accountID: "A"))
        await device.transport.deliver(.fetchFinished(accountID: "A"))
        await device.settle()
    }

    /// A payload that does not come with three refetches counts as damaged: the note and Sync as
    /// New Copy, instead of Syncing for good. The count survives a relaunch.
    @Test func aRecordStillNotDownloadedAfterThreeRefetchesIsDamaged() async throws {
        let (_, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let name = try #require(await cloud.records().keys.first)
        let id = try #require(await y.entry()?.id)
        await cloud.replacePayloadQuietly(name, payload: Data())
        try await answerRefetch(name, on: y)
        try await answerRefetch(name, on: y)
        await y.restart()
        try await answerRefetch(name, on: y)
        var status = await y.engine.status
        #expect(status.exceptions.isEmpty, "Two answers without a payload: still fetched again")
        #expect(status.state == .syncing)

        try await answerRefetch(name, on: y)
        status = await y.engine.status
        #expect(status.exceptions[id] == .damagedRecord)
        #expect(status.newCopyEntryIDs == [id])
        let asked = await y.transport.refetchCount
        try await answerRefetch(name, on: y)
        #expect(await y.transport.refetchCount == asked, "Not asked for again")
    }

    /// Past the limit the record is asked for once more at every launch and whenever the account
    /// becomes available, not after each answer; a payload that arrives then heals it.
    @Test func aDamagedRecordWithoutPayloadIsAskedForAgainAtLaunchAndWhenAvailable() async throws {
        let (_, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let name = try #require(await cloud.records().keys.first)
        let id = try #require(await y.entry()?.id)
        let readable = try #require(await cloud.records()[name]?.payload)
        await cloud.replacePayloadQuietly(name, payload: Data())
        for _ in 0..<4 { try await answerRefetch(name, on: y) }
        #expect(await y.engine.status.exceptions[id] == .damagedRecord)
        let asked = await y.transport.refetchCount

        await y.restart()
        #expect(await y.transport.refetchCount == asked + 1)
        try await answerRefetch(name, on: y)
        #expect(await y.transport.refetchCount == asked + 1, "Not after the answer")
        #expect(await y.engine.status.exceptions[id] == .damagedRecord)

        await y.setStatus(.paused(.signedOut, accountID: nil))
        await y.setStatus(.available(accountID: "A"))
        #expect(await y.transport.refetchCount == asked + 2)
        #expect(await y.engine.status.exceptions[id] == .damagedRecord)

        await cloud.replacePayloadQuietly(name, payload: readable)
        await y.restart()
        try await answerRefetch(name, on: y)
        #expect(await y.engine.status.exceptions.isEmpty)
        #expect(await y.engine.status.newCopyEntryIDs.isEmpty)
        #expect(await y.entry()?.note() == "one")
    }

    /// Sync state that could not be written is not up to date: it shows Syncing until the write
    /// goes through.
    @Test func stateThatCouldNotBeWrittenShowsSyncing() async throws {
        let (_, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        #expect(await y.engine.status.state == .upToDate)
        y.writeFailures.file = "records"
        y.writeFailures.isOn = true
        await y.setNote("two")
        await y.sync()
        #expect(await y.engine.status.state == .syncing)
        y.writeFailures.isOn = false
        await y.sync()
        #expect(await y.engine.status.state == .upToDate)
    }

    /// A payload in between starts the count over.
    @Test func aPayloadStartsTheRefetchCountOver() async throws {
        let (_, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let name = try #require(await cloud.records().keys.first)
        let readable = try #require(await cloud.records()[name]?.payload)
        await cloud.replacePayloadQuietly(name, payload: Data())
        for _ in 0..<3 { try await answerRefetch(name, on: y) }
        await cloud.replacePayloadQuietly(name, payload: readable)
        try await answerRefetch(name, on: y)
        await cloud.replacePayloadQuietly(name, payload: Data())
        for _ in 0..<3 { try await answerRefetch(name, on: y) }
        #expect(await y.engine.status.exceptions.isEmpty)
        #expect(await y.engine.status.newCopyEntryIDs.isEmpty)
    }

    /// Bytes that do not decode stay damaged: Sync as New Copy is offered, nothing is refetched.
    @Test func bytesThatDoNotDecodeStayDamaged() async throws {
        let (_, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let name = try #require(await cloud.records().keys.first)
        _ = await cloud.put(name, payload: Data("not a record".utf8), account: "A")
        await y.sync()
        let status = await y.engine.status
        #expect(Array(status.exceptions.values) == [.damagedRecord])
        #expect(status.newCopyEntryIDs.count == 1)
        #expect(await y.transport.refetchRequests.isEmpty)
    }
}
