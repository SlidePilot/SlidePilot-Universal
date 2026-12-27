import Foundation
import Testing
@testable import SlidePilotCore

/// The rules of ADR 0025, "Deleting": content leaves a device only through a user action on a
/// device that had seen it. One or more tests per rule.
@Suite
struct SyncEngineDeletionTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    private func twoDevices() async -> (SyncDevice, SyncDevice) {
        await SyncDevice.pair(cloud: cloud, clock: clock)
    }

    private func delete(on device: SyncDevice) async throws {
        let id = try #require(await device.entry()?.id)
        await device.companions.delete(id)
        await device.settle()
    }

    // MARK: - Rule 1: only a deletion mark deletes on other devices

    @Test func userDeletionWritesAMarkThatDeletesOnOtherDevices() async throws {
        let (first, second) = await twoDevices()
        try await delete(on: first)
        await first.sync()
        let marks = await cloud.marks()
        #expect(marks.count == 1)
        #expect(await cloud.records().count == 1)
        // The mark holds the format version, the date and the lineage only.
        let payload = try #require(await cloud.records().values.first?.payload)
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(Set(object.keys) == ["formatVersion", "deleted", "revision", "ancestors"])
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
        // A device that applied a mark sends nothing of its own.
        #expect(await second.transport.pending.isEmpty)
        #expect(await cloud.marks() == marks)
        #expect(await cloud.records().count == 1)
    }

    // The record's first upload was never confirmed: the deletion still knows what it sent.
    @Test func deletionAfterAnUnconfirmedFirstUploadWritesAMark() async throws {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        await device.createEntry { $0.setNote("sent, never confirmed") }
        await device.fetch()
        await device.send(dropsConfirmations: true)
        #expect(await cloud.decodedRecords().count == 1)
        try await delete(on: device)
        await device.sync()
        await device.sync()
        #expect(await cloud.marks().count == 1)
        #expect(await cloud.decodedRecords().isEmpty)
    }

    // A send from before the deletion is confirmed after it: the mark still goes up.
    @Test func aSendConfirmedAfterTheDeletionKeepsTheMarkPending() async throws {
        let (first, second) = await twoDevices()
        await second.setNote("edited before the deletion")
        let outgoing = try #require(await second.transport.payloads().first)
        try await delete(on: second)
        guard case .saved(let tag) = await cloud.save(outgoing, account: "A") else {
            Issue.record("the save was refused")
            return
        }
        let saved = SyncFetchedRecord(name: outgoing.name, payload: outgoing.payload, changeTag: tag)
        await second.transport.deliver(.saved([saved], accountID: "A"))
        await second.settle()
        await second.sync()
        await second.sync()
        #expect(await cloud.marks().count == 1)
        await first.sync()
        #expect(await first.companions.entries().isEmpty)
    }

    @Test func deletionWhilePausedIsSentAfterThePauseAndARestart() async throws {
        let (first, second) = await twoDevices()
        await first.setStatus(.paused(.noNetwork, accountID: "A"))
        try await delete(on: first)
        await first.restart()
        #expect(await cloud.marks().isEmpty)
        await first.setStatus(.available(accountID: "A"))
        await first.sync()
        await second.sync()
        #expect(await cloud.marks().count == 1)
        #expect(await second.companions.entries().isEmpty)
    }

    @MainActor
    @Test func deletionThroughAnOpenDocumentWritesAMark() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: first.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: first.pdfURL, pageCount: 3)
        await document.deleteStoredData()
        await first.settle()
        await first.sync()
        await second.sync()
        #expect(await cloud.marks().count == 1)
        #expect(await second.companions.entries().isEmpty)
    }

    @MainActor
    @Test func aMarkClearsAnOpenDocument() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: second.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: second.pdfURL, pageCount: 3)
        #expect(document.entry?.note() == "one")
        try await delete(on: first)
        await first.sync()
        await second.sync()
        #expect(document.entry?.note() == "")
        #expect(document.hasDeletedStoredData)
        #expect(await second.companions.entries().isEmpty)
        #expect(await second.transport.pending.isEmpty)
    }

    // A deletion that arrives while the document refuses waits, and clears it afterwards.
    @MainActor
    @Test func aRefusedMarkIsTriedAgain() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: second.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: second.pdfURL, pageCount: 3)
        let gate = SyncGate()
        document.acceptsSyncedChange = { _ in gate.accepts() }
        try await delete(on: first)
        await first.sync()
        await second.sync()
        #expect(document.entry?.note() == "one")
        #expect(!document.hasDeletedStoredData)
        #expect(await second.companions.entries().count == 1)

        gate.refuses = false
        await document.syncedChangesMayFollow()
        await second.settle()
        #expect(document.entry?.note() == "")
        #expect(document.hasDeletedStoredData)
        #expect(await second.companions.entries().isEmpty)
    }

    // During a talk only the deletion waits: a changed note still lands.
    @MainActor
    @Test func aDocumentCanRefuseOnlyTheDeletion() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: second.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: second.pdfURL, pageCount: 3)
        var isTalkRunning = true
        document.acceptsSyncedChange = { change in change == .newContent || !isTalkRunning }
        await first.setNote("new")
        await first.sync()
        await second.sync()
        #expect(document.entry?.note() == "new")

        try await delete(on: first)
        await first.sync()
        await second.sync()
        #expect(document.entry?.note() == "new")
        #expect(!document.hasDeletedStoredData)

        isTalkRunning = false
        await document.syncedChangesMayFollow()
        await second.settle()
        #expect(document.entry?.note() == "")
        #expect(await second.companions.entries().isEmpty)
    }

    /// What this device changed itself stays, and until the talk ends so does everything else.
    @MainActor
    @Test func anOwnChangeDuringTheTalkDoesNotLetTheDeletionThrough() async throws {
        let (first, second) = await twoDevices()
        let document = DocumentCompanion(store: second.companions, saveDelay: .milliseconds(10))
        await document.open(pdfAt: second.pdfURL, pageCount: 3)
        var isTalkRunning = true
        document.acceptsSyncedChange = { change in change == .newContent || !isTalkRunning }
        try await delete(on: first)
        await first.sync()
        await second.sync()
        document.setNotes(CompanionNotes(format: .rtf, pages: [Data("one".utf8), Data("own".utf8)]))
        await document.flush()
        await second.sync()
        #expect(document.entry?.note() == "one")
        #expect(document.entry?.note(page: 1) == "own")

        isTalkRunning = false
        await document.syncedChangesMayFollow()
        await second.settle()
        #expect(document.entry?.note() == "")
        #expect(document.entry?.note(page: 1) == "own")
    }

    /// The mark arrived while sync was on; the user turns sync off before the window lets go.
    /// Nothing is applied while off, and the mark is applied once sync is on again.
    @Test func aMarkIsNotAppliedAfterSyncWasTurnedOff() async throws {
        let (first, second) = await twoDevices()
        let owner = RefusingOwner()
        _ = await second.companions.open(pdfAt: second.pdfURL, pageCount: 3, owner: owner)
        try await delete(on: first)
        await first.sync()
        await second.sync()
        let secondID = try #require(await second.entry()?.id)
        await second.setEnabled(false)
        await second.companions.release(secondID, owner: owner)
        await second.settle()
        #expect(await second.entry()?.note() == "one", "Sync is off: nothing is deleted")
        await second.restart()
        await second.settle()
        #expect(await second.entry()?.note() == "one")
        await second.setEnabled(true)
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
    }

    @Test func aMarkWhileAWindowClosesDeletesOnceItIsReleased() async throws {
        let (first, second) = await twoDevices()
        let owner = RefusingOwner()
        _ = await second.companions.open(pdfAt: second.pdfURL, pageCount: 3, owner: owner)
        try await delete(on: first)
        await first.sync()
        await second.sync()
        // Held by the closing window: still there, and nothing goes up.
        let secondID = try #require(await second.entry()?.id)
        #expect(await cloud.decodedRecords().isEmpty)
        await second.companions.release(secondID, owner: owner)
        await second.settle()
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
        #expect(await cloud.decodedRecords().isEmpty)
    }

    // MARK: - Rule 2: a record that disappears deletes nothing

    @Test func aRecordThatDisappearsDeletesNothing() async throws {
        let (first, second) = await twoDevices()
        let name = try #require(await cloud.records().keys.first)
        await cloud.delete(name, account: "A")
        await second.sync()
        #expect(await second.entry()?.note() == "one")
        // The entry gets a record again.
        let records = await cloud.decodedRecords()
        #expect(records.count == 1)
        #expect(records.first?.content.notes[0]?.text == Data("one".utf8))
        await first.sync()
        #expect(await first.entry()?.note() == "one")
    }

    // Both devices upload it again under its name, so the deck stays one record.
    @Test func aDisappearedRecordStaysOneRecord() async throws {
        let (first, second) = await twoDevices()
        let name = try #require(await cloud.records().keys.first)
        await cloud.delete(name, account: "A")
        await first.setNote("edited on first", page: 1)
        await second.setNote("edited on second", page: 2)
        await first.sync()
        await second.sync()
        await first.sync()
        #expect(await cloud.records().keys.sorted() == [name])
        for device in [first, second] {
            let entry = try #require(await device.entry())
            #expect(entry.note(page: 0) == "one")
            #expect(entry.note(page: 1) == "edited on first")
            #expect(entry.note(page: 2) == "edited on second")
        }
    }

    @Test func aSaveOfAMissingRecordDeletesNothing() async throws {
        let (first, _) = await twoDevices()
        let name = try #require(await cloud.records().keys.first)
        await cloud.delete(name, account: "A")
        await first.setNote("edited")
        await first.send()
        await first.sync()
        #expect(await first.entry()?.note() == "edited")
        #expect(await cloud.decodedRecords().first?.content.notes[0]?.text == Data("edited".utf8))
    }

    // MARK: - Rule 3: a deletion never removes changes it did not know

    @Test func aMarkKeepsWhatTheReceivingDeviceHadNotSynced() async throws {
        let (first, second) = await twoDevices()
        await second.edit { $0.settings.groupsBuildSteps = true }
        await second.sync()
        await first.sync()
        await second.setNote("unsynced", page: 1)
        try await delete(on: first)
        await first.sync()
        await second.fetch()
        let entry = try #require(await second.entry())
        #expect(entry.note(page: 1) == "unsynced")
        #expect(entry.note(page: 0) == "")
        #expect(entry.settings.groupsBuildSteps == nil)
        // It gets a record of its own again, which the deleting device does not take.
        await second.sync()
        await first.sync()
        let records = await cloud.decodedRecords()
        #expect(records.count == 1)
        #expect(records.first?.content.notes[1]?.text == Data("unsynced".utf8))
        #expect(records.first?.content.notes[0] == nil)
        #expect(await first.companions.entries().isEmpty)
    }

    @Test func aDeletionKeepsChangesTheDeletingDeviceNeverSaw() async throws {
        let (first, second) = await twoDevices()
        await second.setNote("from second", page: 2)
        await second.editDrawing(page: 1, adding: [7])
        await second.send()
        try await delete(on: first)
        await first.sync()
        await first.sync()
        #expect(await cloud.marks().isEmpty)
        let record = try #require(await cloud.decodedRecords().first)
        // What the deleting device had seen is gone; what it never saw stays.
        #expect(record.content.notes[0] == nil)
        #expect(record.content.notes[2]?.text == Data("from second".utf8))
        #expect(record.content.drawings?[1]?.slideStrokes.map(\.identity) == [SyncSample.stroke(7).identity])
        await second.sync()
        let entry = try #require(await second.entry())
        #expect(entry.note(page: 0) == "")
        #expect(entry.note(page: 2) == "from second")
        #expect(entry.strokeNumbers(page: 1) == [7])
        #expect(await first.companions.entries().isEmpty)
        // Nothing moves any more.
        let saves = await cloud.saveCount
        await first.sync()
        await second.sync()
        #expect(await cloud.saveCount == saves)
    }

    @Test func anEditOfAPageTheDeletingDeviceHadSeenStays() async throws {
        let (first, second) = await twoDevices()
        await second.setNote("edited on second")
        await second.send()
        try await delete(on: first)
        await first.sync()
        await first.sync()
        await second.sync()
        #expect(await second.entry()?.note() == "edited on second")
        #expect(await first.companions.entries().isEmpty)
    }

    @Test func syncedChangesOfOtherDevicesAreDeleted() async throws {
        let (first, second) = await twoDevices()
        await second.setNote("synced on second", page: 1)
        await second.editDrawing(page: 0, adding: [2])
        await second.sync()
        await first.sync()
        try await delete(on: first)
        await first.sync()
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
        #expect(await cloud.marks().count == 1)
    }

    @Test func aDeviceWithoutDrawingsNeverDeletesThem() async throws {
        let (first, second) = await twoDevices()
        await second.editDrawing(page: 0, adding: [3])
        await second.sync()
        await first.setCarriesDrawings(false)
        await first.sync()
        try await delete(on: first)
        await first.sync()
        await first.sync()
        await second.sync()
        let entry = try #require(await second.entry())
        #expect(entry.strokeNumbers() == [3])
        #expect(entry.note() == "")
        #expect(await cloud.marks().isEmpty)
    }

    // MARK: - Rule 4: an expiry never writes a mark (see also SyncEngineRuleTests)

    @Test func anExpiryOnlyDropsTheLinkOfARecordWithNotes() async throws {
        let first = await SyncDevice(cloud: cloud, clock: clock)
        await first.createEntry { $0.settings.groupsBuildSteps = true }
        await first.sync()
        let second = await SyncDevice(cloud: cloud, clock: clock)
        await second.createEntry()
        await second.sync()
        await second.setNote("added on second")
        await second.sync()
        clock.advance(by: 400 * 24 * 3600)
        _ = await first.companions.removeExpiredEntries()
        await first.settle()
        #expect(await first.companions.entries().isEmpty)
        await first.sync()
        await second.sync()
        #expect(await cloud.marks().isEmpty)
        #expect(await cloud.records().count == 1)
        #expect(await second.entry()?.note() == "added on second")
    }

    // MARK: - Rule 5: other ways an entry disappears never touch iCloud

    @Test func entryMissingWithoutANoticeOnlyLosesItsLink() async throws {
        let (first, second) = await twoDevices()
        let id = try #require(await first.entry()?.id)
        try FileManager.default.removeItem(at: first.root.appending(path: "Documents/\(id.uuidString).json"))
        await first.restart()
        await first.sync()
        await second.sync()
        #expect(await cloud.records().count == 1)
        #expect(await cloud.marks().isEmpty)
        #expect(await second.entry()?.note() == "one")
    }

    // MARK: - Rule 6: with the switch off a deletion stays on the device

    @Test func deletionWithTheSwitchOffStaysOnTheDevice() async throws {
        let (first, second) = await twoDevices()
        await first.setEnabled(false)
        try await delete(on: first)
        await first.setEnabled(true)
        await first.sync()
        await second.sync()
        #expect(await cloud.records().count == 1)
        #expect(await cloud.marks().isEmpty)
        #expect(await second.entry()?.note() == "one")
        #expect(await first.companions.entries().isEmpty)
    }

    // MARK: - Rule 7: what cannot be read is never empty

    @Test(arguments: [
        Data("not a record".utf8), Data(#"{"formatVersion":1}"#.utf8), Data(#"{"deleted":5,"formatVersion":1,"x":1}"#.utf8),
    ])
    func unreadableRecordsNeverDelete(payload: Data) async throws {
        let (_, second) = await twoDevices()
        let name = try #require(await cloud.records().keys.first)
        _ = await cloud.put(name, payload: payload, account: "A")
        await second.sync()
        #expect(await second.entry()?.note() == "one")
        #expect(await cloud.records()[name]?.payload == payload)
        #expect(await second.engine.status.heldEntryCount == 1)
        #expect(Array(await second.engine.status.exceptions.values) == [.damagedRecord])
    }

    @Test func aFailingFetchChangesNothing() async throws {
        let (first, second) = await twoDevices()
        await second.transport.setFailsFetches(true)
        try await delete(on: first)
        await first.sync()
        await second.sync()
        #expect(await second.entry()?.note() == "one")
        await second.transport.setFailsFetches(false)
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
    }

    // MARK: - Rule 8: data removed from iCloud, encrypted data reset

    @Test func dataRemovedFromICloudPausesAndUploadsAgain() async throws {
        let (first, second) = await twoDevices()
        await cloud.removeAll(account: "A")
        for device in [first, second] {
            await device.transport.deliver(.removedFromICloud(accountID: "A"))
            await device.settle()
            #expect(await device.engine.status.state == .paused(.removedFromICloud))
            #expect(await device.entry()?.note() == "one")
        }
        await first.setNote("edited while paused")
        await first.sync()
        #expect(await cloud.records().isEmpty)
        await first.restart()
        #expect(await first.engine.status.state == .paused(.removedFromICloud))
        await first.setEnabled(true)
        await first.sync()
        let records = await cloud.decodedRecords()
        #expect(records.count == 1)
        #expect(records.first?.content.notes[0]?.text == Data("edited while paused".utf8))
        #expect(await second.entry()?.note() == "one")
    }

    // The second device fetches the first one's new upload while it is still paused: once on
    // again, it links that record instead of uploading the deck a second time.
    @Test func afterARemovalTheDeckStaysOneRecord() async throws {
        let (first, second) = await twoDevices()
        await cloud.removeAll(account: "A")
        for device in [first, second] {
            await device.transport.deliver(.removedFromICloud(accountID: "A"))
            await device.settle()
        }
        await first.setEnabled(true)
        await first.sync()
        #expect(await cloud.decodedRecords().count == 1)
        await second.fetch()
        #expect(await second.engine.status.state == .paused(.removedFromICloud))
        await second.setNote("edited on second", page: 1)
        await second.setEnabled(true)
        await second.sync()
        await first.sync()
        #expect(await cloud.records().count == 1)
        #expect(await first.entry()?.note(page: 1) == "edited on second")
        #expect(await second.entry()?.note(page: 0) == "one")
    }

    @Test func anEncryptedDataResetUploadsAgain() async throws {
        let (first, _) = await twoDevices()
        await cloud.removeAll(account: "A")
        await first.transport.deliver(.encryptedDataReset(accountID: "A"))
        await first.settle()
        await first.sync()
        #expect(await first.entry()?.note() == "one")
        #expect(await cloud.decodedRecords().count == 1)
    }
}
