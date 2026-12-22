import Foundation
import Testing
@testable import SlidePilotCore

/// The rules around the reconcile step: deletions, accounts, NOTES-12, Save drawings, open
/// documents, crashes and the sync state (SYNC-02, ADR 0025).
@Suite
struct SyncEngineRuleTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    private func twoDevices() async -> (SyncDevice, SyncDevice) {
        await SyncDevice.pair(cloud: cloud, clock: clock)
    }

    // MARK: - Deletions

    @Test(arguments: [false, true])
    func userDeletionWinsOverEditsOfAnotherDevice(otherDeviceSendsFirst: Bool) async throws {
        let (first, second) = await twoDevices()
        await second.setNote("edited on second")
        let id = try #require(await first.entry()?.id)
        await first.companions.delete(id)
        await first.settle()
        await first.sync()
        #expect(await cloud.records().isEmpty)
        if otherDeviceSendsFirst {
            await second.send()
        }
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
        #expect(await cloud.records().isEmpty)
        await first.sync()
        #expect(await first.companions.entries().isEmpty)
    }

    @Test func deletionWhilePausedIsSentAfterThePauseAndARestart() async throws {
        let (first, second) = await twoDevices()
        await first.setStatus(.paused(.noNetwork, accountID: "A"))
        let id = try #require(await first.entry()?.id)
        await first.companions.delete(id)
        await first.settle()
        await first.restart()
        #expect(await cloud.records().count == 1)
        await first.setStatus(.available(accountID: "A"))
        await first.sync()
        await second.sync()
        #expect(await cloud.records().isEmpty)
        #expect(await second.companions.entries().isEmpty)
    }

    @Test func deletionWithTheSwitchOffStaysOnTheDevice() async throws {
        let (first, second) = await twoDevices()
        await first.setEnabled(false)
        let id = try #require(await first.entry()?.id)
        await first.companions.delete(id)
        await first.settle()
        await first.setEnabled(true)
        await first.sync()
        await second.sync()
        #expect(await cloud.records().count == 1)
        #expect(await second.entry()?.note() == "one")
        #expect(await first.companions.entries().isEmpty)
    }

    @MainActor
    @Test func deletionThroughAnOpenDocumentDeletesTheRecord() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: first.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: first.pdfURL, pageCount: 3)
        await document.deleteStoredData()
        await first.settle()
        await first.sync()
        await second.sync()
        #expect(await cloud.records().isEmpty)
        #expect(await second.companions.entries().isEmpty)
    }

    @MainActor
    @Test func deletionFromICloudClearsAnOpenDocument() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: second.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: second.pdfURL, pageCount: 3)
        #expect(document.entry?.note() == "one")
        let id = try #require(await first.entry()?.id)
        await first.companions.delete(id)
        await first.settle()
        await first.sync()
        await second.sync()
        #expect(document.entry?.note() == "")
        #expect(document.hasDeletedStoredData)
        #expect(await second.companions.entries().isEmpty)
        // A deletion from iCloud is never sent back as a deletion of its own.
        #expect(await second.transport.pending.isEmpty)
    }

    /// A window that is closing holds the entry but no longer clears it.
    private final class ClosingOwner: CompanionEntryOwner {
        func applySynced(_ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, includingDrawings: Bool) async -> Bool { false }
        func deleteSynced(entry id: UUID) async -> Bool { false }
    }

    @Test func deletionFromICloudWhileAWindowClosesIsNotUploadedAgain() async throws {
        let (first, second) = await twoDevices()
        let owner = ClosingOwner()
        _ = await second.companions.open(pdfAt: second.pdfURL, pageCount: 3, owner: owner)
        let id = try #require(await first.entry()?.id)
        await first.companions.delete(id)
        await first.settle()
        await first.sync()
        await second.sync()
        // Held by the closing window: still there, and nothing goes up.
        #expect(await second.entry() != nil)
        let secondID = try #require(await second.entry()?.id)
        await second.companions.release(secondID, owner: owner)
        await second.settle()
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
        #expect(await cloud.records().isEmpty)
    }

    @Test func entryMissingWithoutANoticeOnlyLosesItsLink() async throws {
        let (first, second) = await twoDevices()
        let id = try #require(await first.entry()?.id)
        try FileManager.default.removeItem(at: first.root.appending(path: "Documents/\(id.uuidString).json"))
        await first.restart()
        await first.sync()
        await second.sync()
        #expect(await cloud.records().count == 1)
        #expect(await second.entry()?.note() == "one")
    }

    @Test func expiryDeletesTheRecordOnlyIfItExpiredToo() async throws {
        let first = await SyncDevice(cloud: cloud, clock: clock)
        await first.createEntry { $0.settings.groupsBuildSteps = true }
        await first.sync()
        let second = await SyncDevice(cloud: cloud, clock: clock)
        await second.createEntry()
        await second.sync()

        clock.advance(by: 400 * 24 * 3600)
        // Opened on the second device: the record is not expired.
        await second.createEntry()
        await second.sync()
        await first.companions.removeExpiredEntries()
        await first.settle()
        await first.sync()
        await second.sync()
        #expect(await cloud.records().count == 1)
        #expect(await second.entry() != nil)

        // Not opened anywhere for long enough: the record goes too.
        clock.advance(by: 400 * 24 * 3600)
        await second.companions.removeExpiredEntries()
        await second.settle()
        await second.sync()
        #expect(await cloud.records().isEmpty)
    }

    // MARK: - Accounts

    @Test func entriesOfAnotherAccountAreNeverUploaded() async throws {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        await device.setStatus(.available(accountID: "B"))
        await device.setNote("edited with B")
        await device.createEntry(named: "Other.pdf") { $0.setNote("new with B") }
        await device.sync()
        let recordsOfB = await cloud.decodedRecords(account: "B")
        #expect(recordsOfB.count == 1)
        #expect(recordsOfB.first?.content.notes[0]?.text == Data("new with B".utf8))
        #expect(await device.engine.status.otherAccountEntryCount == 1)

        // Signed out: nothing syncs, changes keep being dated.
        await device.setStatus(.paused(.signedOut, accountID: nil))
        await device.setNote("signed out")
        await device.restart()

        // Back to the first account: the edits merge into its record, the new entry stays with B.
        await device.setStatus(.available(accountID: "A"))
        await device.sync()
        let recordsOfA = await cloud.decodedRecords(account: "A")
        #expect(recordsOfA.count == 1)
        #expect(recordsOfA.first?.content.notes[0]?.text == Data("signed out".utf8))
        #expect(await cloud.decodedRecords(account: "B").count == 1)
        #expect(await device.engine.status.otherAccountEntryCount == 1)
    }

    // MARK: - NOTES-12

    @Test func takingOverAnOrphanKeepsItsLinkAndRecord() async throws {
        let (first, second) = await twoDevices()
        let name = try #require(await cloud.records().keys.first)
        // The PDF was replaced by a copy that the bookmark does not find.
        first.locator.files[SyncDevice.pdfName] = nil
        let copy = first.locator.add(SyncDevice.pdfName, id: "copy")
        let opening = try #require(await first.companions.open(pdfAt: copy, pageCount: 3))
        let orphan = try #require(opening.orphan)
        let taken = try #require(await first.companions.takeOver(orphan.id, for: opening.entry))
        #expect(taken.id == orphan.id)
        await first.settle()
        await first.setNote("after the takeover")
        await first.sync()
        await second.sync()
        #expect(Array(await cloud.records().keys) == [name])
        #expect(await second.entry()?.note() == "after the takeover")
    }

    // MARK: - Save drawings

    @Test(arguments: [false, true])
    func turningSaveDrawingsOffNeverDeletesDrawingsInICloud(restarting: Bool) async {
        let (first, second) = await twoDevices()
        await first.editDrawing(adding: [1, 2])
        await first.sync()
        await second.sync()
        #expect(await second.entry()?.strokeNumbers() == [1, 2])

        await second.setEnabled(false)
        await second.setCarriesDrawings(false)
        #expect(await second.entry()?.strokeNumbers() == [])
        if restarting { await second.restart() }
        await second.setCarriesDrawings(true)
        if restarting { await second.restart() }
        await second.setEnabled(true)
        await second.sync()
        await first.sync()
        #expect(await cloud.decodedRecords().first?.content.drawings?[0]?.slideStrokes.count == 2)
        #expect(await first.entry()?.strokeNumbers() == [1, 2])
        #expect(await second.entry()?.strokeNumbers() == [1, 2])
    }

    @Test func deviceWithoutDrawingsKeepsThoseOfTheRecord() async {
        let (first, second) = await twoDevices()
        await first.editDrawing(adding: [1, 2])
        await first.sync()
        await second.setCarriesDrawings(false)
        await second.sync()
        await second.setNote("notes only")
        await second.sync()
        await first.sync()
        #expect(await first.entry()?.note() == "notes only")
        #expect(await first.entry()?.strokeNumbers() == [1, 2])
        #expect(await second.entry()?.drawings == nil)
    }

    // MARK: - Open documents

    @MainActor
    @Test func unsavedEditWhileAChangeArrives() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: second.companions, saveDelay: .seconds(60))
        await document.open(pdfAt: second.pdfURL, pageCount: 3)
        var notes = try #require(document.notes)
        notes.pages = [Data("one".utf8), Data("unsaved".utf8)]
        document.setNotes(notes)
        var refreshes = 0
        document.onSyncedChange = { refreshes += 1 }

        await first.setNote("remote", page: 2)
        await first.sync()
        await second.fetch()
        // Not written over the unsaved edit, and not lost: it waits for the save.
        #expect(document.entry?.note(page: 1) == "unsaved")
        await document.flush()
        await second.settle()
        #expect(document.entry?.note(page: 1) == "unsaved")
        #expect(document.entry?.note(page: 2) == "remote")
        #expect(refreshes == 1)
        await second.sync()
        await first.sync()
        #expect(await first.entry()?.note(page: 1) == "unsaved")
        #expect(await second.entry()?.note(page: 2) == "remote")
    }

    @MainActor
    @Test func documentThatOpensWhileAMergeIsApplied() async throws {
        let (first, second) = await twoDevices()
        await first.setNote("remote")
        await first.sync()
        second.crashes.pause(at: .applyNoted)
        let transport = second.transport
        let fetch = Task { await transport.fetch() }
        await second.crashes.waitUntilPaused()
        let document = DocumentCompanion(store: second.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: second.pdfURL, pageCount: 3)
        second.crashes.resume()
        await fetch.value
        await second.settle()
        #expect(document.entry?.note() == "remote")
        #expect(await second.entry()?.note() == "remote")

        // Closed, the store owns the entry again.
        await document.close()
        await first.setNote("after close")
        await first.sync()
        await second.sync()
        #expect(await second.entry()?.note() == "after close")
        #expect(document.entry?.note() == "remote")
    }

    // MARK: - Crashes

    @Test(arguments: [SyncEngine.Checkpoint.applyNoted, .entryWritten, .committed])
    func crashDuringAnApply(at point: SyncEngine.Checkpoint) async {
        let (first, second) = await twoDevices()
        await first.editDrawing(adding: [1, 2])
        await first.setNote("remote")
        await first.sync()
        await second.editDrawing(adding: [3])
        second.crashes.crash(at: point)
        await second.fetch()
        #expect(second.crashes.didCrash)
        await second.restart()
        await second.sync()
        await first.sync()
        await second.sync()
        for device in [first, second] {
            #expect(await device.entry()?.strokeNumbers() == [1, 2, 3])
            #expect(await device.entry()?.note() == "remote")
        }
        // The base survived: a stroke removed on the other device does not come back.
        await first.editDrawing(removing: [1])
        await first.sync()
        await second.sync()
        await first.sync()
        #expect(await second.entry()?.strokeNumbers() == [2, 3])
        #expect(await first.entry()?.strokeNumbers() == [2, 3])
    }

    @Test(arguments: [false, true])
    func crashAfterASend(confirmed: Bool) async {
        let (first, second) = await twoDevices()
        await second.setNote("sent")
        await second.editDrawing(adding: [4])
        await second.send(dropsConfirmations: !confirmed)
        await second.restart()
        await second.sync()
        await first.sync()
        await second.sync()
        let saves = await cloud.saveCount
        await first.sync()
        await second.sync()
        #expect(await cloud.saveCount == saves)
        for device in [first, second] {
            #expect(await device.entry()?.note() == "sent")
            #expect(await device.entry()?.strokeNumbers() == [4])
        }
    }

    // MARK: - Sync state

    @Test func stateOfALaterVersionIsLeftAlone() async throws {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        let syncFolder = device.root.appending(path: "Sync")
        let accountFolder = try #require(try FileManager.default.contentsOfDirectory(at: syncFolder, includingPropertiesForKeys: nil).first)
        let later = Data(#"{"formatVersion": 99, "accountID": "A"}"#.utf8)
        try later.write(to: accountFolder.appending(path: "account.json"))
        await device.restart()
        #expect(await device.engine.status.state == .paused(.needsNewerVersion))
        await device.setNote("edited")
        await device.sync()
        #expect(try Data(contentsOf: accountFolder.appending(path: "account.json")) == later)
        #expect(await cloud.decodedRecords().first?.content.notes[0]?.text == Data("one".utf8))
        #expect(await device.entry()?.note() == "edited")
    }

    @Test func unreadableStateIsNeverFatal() async throws {
        let device = await SyncDevice(cloud: cloud, clock: clock, linksByName: false)
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        let syncFolder = device.root.appending(path: "Sync")
        for folder in try FileManager.default.contentsOfDirectory(at: syncFolder, includingPropertiesForKeys: nil) {
            for file in try FileManager.default.contentsOfDirectory(at: folder.appending(path: "records"), includingPropertiesForKeys: nil) {
                try Data("damaged".utf8).write(to: file)
            }
        }
        await device.restart()
        await device.sync()
        // Without its link the entry syncs as a new one; nothing is lost.
        #expect(await device.entry()?.note() == "one")
        #expect(await cloud.records().count == 2)
    }
}
