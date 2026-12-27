import Foundation
import Testing
@testable import SlidePilotCore

/// An entry whose file cannot be written, as on a full disk (SYNC-02, ADR 0025): sync neither
/// commits nor sends it before it is on disk, so the older file never replaces newer data.
@Suite struct SyncEngineUnwrittenEntryTests {
    /// When the entry of `second` can be written again.
    enum Recovery: CaseIterable {
        /// While the app runs: the store writes it again.
        case retry
        /// Only after the app ended: the launch finds the old file.
        case restart
    }

    private func recover(_ device: SyncDevice, by recovery: Recovery) async {
        device.entryWriteFailures.isOn = false
        switch recovery {
        case .retry:
            #expect(await device.companions.retryFailedWrites())
            await device.settle()
        case .restart:
            await device.restart()
        }
    }

    private func converge(_ first: SyncDevice, _ second: SyncDevice) async {
        for device in [second, first, second] { await device.sync() }
    }

    @Test(arguments: Recovery.allCases)
    func fetchedNoteIsNotLost(recovery: Recovery) async {
        let (first, second) = await SyncDevice.pair(cloud: FakeCloud(), clock: SyncTestClock())
        await first.setNote("two")
        await first.sync()

        second.entryWriteFailures.isOn = true
        await second.sync()
        #expect(await second.entry()?.note() == "two", "Shown, though not on disk")
        #expect(await second.engine.status.state == .syncing)

        await recover(second, by: recovery)
        await converge(first, second)
        #expect(await first.entry()?.note() == "two")
        #expect(await second.entry()?.note() == "two")
        #expect(await second.engine.status.state == .upToDate)
    }

    @Test(arguments: Recovery.allCases)
    func fetchedStrokesAreNotLost(recovery: Recovery) async {
        let (first, second) = await SyncDevice.pair(cloud: FakeCloud(), clock: SyncTestClock())
        await first.editDrawing(adding: [1, 2, 3])
        await first.sync()

        second.entryWriteFailures.isOn = true
        await second.sync()
        await recover(second, by: recovery)
        await converge(first, second)
        #expect(await first.entry()?.strokeNumbers() == [1, 2, 3])
        #expect(await second.entry()?.strokeNumbers() == [1, 2, 3])
    }

    /// The write that failed is committed as it was noted, not dated as a change of this device:
    /// what the other device writes meanwhile wins, and no text is joined twice.
    @Test func aNewerChangeMeanwhileMergesWithoutDuplicates() async {
        let (first, second) = await SyncDevice.pair(cloud: FakeCloud(), clock: SyncTestClock())
        await first.setNote("two")
        await first.sync()
        second.entryWriteFailures.isOn = true
        await second.sync()
        await first.setNote("three")
        await first.sync()
        await second.sync()

        await recover(second, by: .retry)
        await converge(first, second)
        #expect(await first.entry()?.note() == "three")
        #expect(await second.entry()?.note() == "three")
    }

    @Test func ownChangeIsSentOnlyOnceItIsOnDisk() async {
        let (first, second) = await SyncDevice.pair(cloud: FakeCloud(), clock: SyncTestClock())
        second.entryWriteFailures.isOn = true
        await second.setNote("two")
        await second.sync()
        await first.sync()
        #expect(await first.entry()?.note() == "one")

        await recover(second, by: .retry)
        await converge(first, second)
        #expect(await first.entry()?.note() == "two")
    }

    /// The app ends before the own change could be written: it is gone, but the older file does
    /// not replace what the other device wrote.
    @Test func lostOwnChangeReplacesNothing() async {
        let (first, second) = await SyncDevice.pair(cloud: FakeCloud(), clock: SyncTestClock())
        second.entryWriteFailures.isOn = true
        await second.setNote("two")
        await second.sync()
        await first.sync()
        await first.setNote("three")
        await first.sync()

        await recover(second, by: .restart)
        await converge(first, second)
        #expect(await first.entry()?.note() == "three")
        #expect(await second.entry()?.note() == "three")
    }

    /// An open document applies the change and shows it; the state still waits for the disk.
    @MainActor
    @Test(arguments: Recovery.allCases)
    func fetchedNoteOfAnOpenDocumentIsNotLost(recovery: Recovery) async {
        let (first, second) = await SyncDevice.pair(cloud: FakeCloud(), clock: SyncTestClock())
        var document: DocumentCompanion? = DocumentCompanion(store: second.companions, saveDelay: .zero)
        await document?.open(pdfAt: second.pdfURL, pageCount: 3)
        await second.settle()
        await first.setNote("two")
        await first.sync()

        second.entryWriteFailures.isOn = true
        await second.sync()
        #expect(document?.entry?.note() == "two")
        if recovery == .restart { document = nil }

        await recover(second, by: recovery)
        await converge(first, second)
        #expect(await first.entry()?.note() == "two")
        #expect(await second.entry()?.note() == "two")
        await document?.close()
    }

    /// A deletion on another device that could not be written here is carried out later.
    @Test(arguments: Recovery.allCases)
    func deletionMarkIsAppliedOnceItCanBeWritten(recovery: Recovery) async throws {
        let (first, second) = await SyncDevice.pair(cloud: FakeCloud(), clock: SyncTestClock())
        // Not synced yet, so it stays when the rest is deleted.
        await second.setNote("own", page: 1)
        let id = try #require(await first.entry()?.id)
        await first.companions.delete(id)
        await first.settle()
        await first.sync()

        second.entryWriteFailures.isOn = true
        await second.fetch()
        await recover(second, by: recovery)
        await converge(first, second)
        #expect(await second.entry()?.note() == "")
        #expect(await second.entry()?.note(page: 1) == "own")
    }
}
