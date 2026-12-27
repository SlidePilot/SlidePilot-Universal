import Foundation
import Testing
@testable import SlidePilotCore

/// An entry without a link is decided only after a fetch finished since sync last became able to
/// run in this process (ADR 0025, "How a match is carried out"): never from the record list of an
/// earlier run or of the time before a pause, which lacks what other devices created meanwhile.
@Suite
struct SyncEngineFreshFetchTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    static let other = "Other.pdf"

    /// A device that synced another deck once, so its account state says it has fetched; its
    /// "Talk.pdf" is the recompiled version of the deck.
    private func deviceThatSyncedBefore() async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        device.pdfs[SyncDevice.pdfName] = MatchingPDF.recompiled
        device.pdfs[Self.other] = MatchingPDF.budget
        await device.createEntry(named: Self.other) { $0.setNote("other") }
        await device.sync()
        return device
    }

    /// Another device uploads the original version of the deck with a note.
    private func uploadOriginal() async {
        let first = await SyncDevice(cloud: cloud, clock: clock)
        first.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        await first.createEntry { $0.setNote("one") }
        await first.sync()
    }

    private func talkIsLinked(_ device: SyncDevice) async throws -> Bool {
        let entry = try #require(await device.entry())
        return await device.engine.links().values.contains(entry.id)
    }

    /// The deck waits for the question: no link, no record, the original's record alone.
    private func expectsQuestion(_ device: SyncDevice) async throws {
        #expect(try await talkIsLinked(device) == false)
        #expect(await device.engine.status.waitingEntryCount == 1)
        await device.sync()
        #expect(await cloud.records().count == 2)
        #expect(await device.entry()?.note() == "two")
    }

    @Test func aNoteWrittenWhileSyncWasOffIsAskedAboutAfterTurningSyncOn() async throws {
        let second = await deviceThatSyncedBefore()
        await second.setEnabled(false)
        await uploadOriginal()
        await second.createEntry { $0.setNote("two") }

        await second.setEnabled(true)
        try await expectsQuestion(second)
    }

    @Test func anEntryWrittenBeforeARelaunchIsDecidedAfterTheFirstFetch() async throws {
        let second = await deviceThatSyncedBefore()
        await uploadOriginal()
        // Written in the last run after its last fetch, e.g. offline until the app ended.
        await second.engine.stop()
        await second.createEntry { $0.setNote("two") }
        await second.restart()

        #expect(try await talkIsLinked(second) == false)
        #expect(await second.transport.pending.isEmpty)
        #expect(await second.engine.status.state == .syncing)
        await second.fetch()
        try await expectsQuestion(second)
    }

    @Test func aNoteWrittenOfflineIsAskedAboutWhenTheNetworkIsBack() async throws {
        let second = await deviceThatSyncedBefore()
        await second.setStatus(.paused(.noNetwork, accountID: "A"))
        await uploadOriginal()
        await second.createEntry { $0.setNote("two") }

        // The transport reports the status first and fetches after it.
        await second.setStatus(.available(accountID: "A"))
        try await expectsQuestion(second)
    }

    @Test func anEntryWithoutAMatchIsUploadedAfterTheFreshFetch() async throws {
        let second = await deviceThatSyncedBefore()
        await second.engine.stop()
        await second.createEntry { $0.setNote("two") }
        await second.restart()
        #expect(await second.transport.pending.isEmpty)

        await second.fetch()
        #expect(try await talkIsLinked(second))
        #expect(await second.transport.pending.count == 1)
        await second.sync()
        #expect(await cloud.records().count == 2)
        #expect(await second.engine.status.state == .upToDate)
    }

    /// A later fetch under way, such as one a push starts, holds back decisions, so it shows
    /// Syncing until it finished.
    @Test func aLaterFetchUnderWayShowsSyncing() async throws {
        let second = await deviceThatSyncedBefore()
        #expect(await second.engine.status.state == .upToDate)
        await second.transport.deliver(.fetched(changed: [], deleted: [], accountID: "A"))
        await second.settle()
        #expect(await second.engine.status.state == .syncing)
        #expect(await second.engine.status.canTakeOver == false, "Nothing is decided while the fetch runs")
        await second.transport.deliver(.fetchFinished(accountID: "A"))
        await second.settle()
        #expect(await second.engine.status.canTakeOver)
        #expect(await second.engine.status.state == .upToDate)
    }

    /// The fetch state is not stored: an account file of an earlier version with it still loads.
    @Test func anAccountFileWithTheStoredFetchStateLoads() async throws {
        let device = await deviceThatSyncedBefore()
        await device.engine.stop()
        let file = device.root.appending(path: "Sync").appending(path: SyncStateStore.folderName(of: "A")).appending(path: "account.json")
        try Data(#"{"formatVersion": 1, "accountID": "A", "hasFetched": true, "isFetching": true, "declinesOtherAccountEntries": true}"#.utf8).write(to: file)
        let accounts = await SyncStateStore(directory: device.root.appending(path: "Sync")).loadState().accounts
        #expect(accounts.first?.declinesOtherAccountEntries == true)
        #expect(accounts.first?.links.byName.count == 1)
    }

    @Test func aFetchThatNeverFinishesUploadsAndLosesNothing() async throws {
        let second = await deviceThatSyncedBefore()
        await second.setEnabled(false)
        await uploadOriginal()
        let written = await second.createEntry { $0.setNote("two") }
        await second.transport.setFailsFetches(true)

        await second.setEnabled(true)
        await second.send()
        await second.restart()
        await second.fetch()
        await second.send()
        #expect(try await talkIsLinked(second) == false)
        #expect(await second.transport.pending.isEmpty)
        #expect(await cloud.records().count == 2)
        #expect(await second.engine.status.state == .syncing)
        #expect(await second.entry()?.note() == "two")
        #expect(await second.entry()?.id == written.id)

        // Once a fetch gets through, the question comes as usual.
        await second.transport.setFailsFetches(false)
        await second.fetch()
        try await expectsQuestion(second)
    }
}
