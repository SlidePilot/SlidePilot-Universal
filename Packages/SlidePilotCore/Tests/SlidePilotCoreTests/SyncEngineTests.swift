import Foundation
import Testing
@testable import SlidePilotCore

/// The sync engine with the fake transport (SYNC-02, ADR 0025).
@Suite
struct SyncEngineTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    private func device(account: String? = "A") async -> SyncDevice {
        await SyncDevice(cloud: cloud, clock: clock, account: account)
    }

    /// A device with a synced entry that has a note, and a second device linked to it.
    private func twoDevices() async -> (SyncDevice, SyncDevice) {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device()
        await second.createEntry()
        await second.sync()
        return (first, second)
    }

    // MARK: - Start

    // The engine passes the user's switch to the transport at launch, which starts inactive.
    @Test(arguments: [true, false])
    func startPassesTheSwitchToTheTransport(isEnabled: Bool) async throws {
        let transport = FakeTransport(cloud: cloud)
        let directory = FileManager.default.temporaryDirectory.appending(path: "SyncStart-\(UUID().uuidString)")
        let engine = SyncEngine(
            companions: CompanionStore(directory: directory.appending(path: "Documents"), locator: FakeLocator()),
            state: SyncStateStore(directory: directory.appending(path: "Sync")), transport: transport,
            isEnabled: isEnabled, carriesDrawings: true, joiningNotes: SyncSample.join,
            fingerprints: { SyncPDF(fingerprint: SyncSample.fingerprint($0.pdf.fileName), modified: nil as Date?) }
        )
        #expect(await transport.isActive == false)
        await engine.start()
        #expect(await transport.isActive == isEnabled)
        await engine.stop()
    }

    // MARK: - Records

    // A waiter whose barrier was still queued when the engine stopped returns too.
    @Test(.timeLimit(.minutes(1)))
    func waitingForIdleEndsWhenTheEngineStops() async {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        await device.createEntry { $0.setNote("one") }
        let engine: SyncEngine = device.engine
        async let first: Void = engine.waitUntilIdle()
        async let second: Void = engine.waitUntilIdle()
        await engine.stop()
        _ = await (first, second)
    }

    @Test func entryGetsRecordOnlyAfterTheFirstFetch() async throws {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.send()
        #expect(await cloud.records().isEmpty)

        await device.fetch()
        await device.send()
        let records = await cloud.decodedRecords()
        #expect(records.count == 1)
        #expect(records.first?.content.notes[0]?.text == Data("one".utf8))
        #expect(await device.engine.status.state == .upToDate)
    }

    @Test func entryWithoutSyncedContentGetsNoRecord() async {
        let device = await device()
        await device.createEntry {
            $0.settings.layout = .default
            $0.settings.isNavigatorDisplayed = true
            $0.settings.timerEndTime = Date(timeIntervalSince1970: 1_000)
        }
        await device.sync()
        #expect(await cloud.records().isEmpty)

        await device.edit { $0.settings.groupsBuildSteps = true }
        await device.sync()
        #expect(await cloud.decodedRecords().first?.content.groupsBuildSteps == true)
    }

    @Test func linkedEntryThatBecomesEmptyKeepsItsRecord() async {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        await device.setNote("")
        await device.sync()
        let records = await cloud.decodedRecords()
        #expect(records.count == 1)
        #expect(records.first?.content.notes.isEmpty == true)
    }

    @Test func editsOnTwoDevicesMeet() async {
        let (first, second) = await twoDevices()
        #expect(await second.entry()?.note() == "one")

        await first.setNote("first", page: 1)
        await second.setNote("second", page: 2)
        await first.sync()
        await second.sync()
        await first.sync()
        for device in [first, second] {
            let entry = await device.entry()
            #expect(entry?.note(page: 0) == "one")
            #expect(entry?.note(page: 1) == "first")
            #expect(entry?.note(page: 2) == "second")
        }
        #expect(await cloud.records().count == 1)
    }

    @Test func conflictByChangeTagKeepsBothTexts() async {
        let (first, second) = await twoDevices()
        await first.setNote("from first")
        await second.setNote("from second")
        await first.send()
        // The second device has not fetched: the server refuses its save and it merges first.
        await second.send()
        await second.send()
        await first.fetch()
        // Both texts are kept, the later change first.
        #expect(await first.entry()?.note() == "from second|from first")
        #expect(await second.entry()?.note() == "from second|from first")
        #expect(await cloud.decodedRecords().first?.content.notes[0]?.text == Data("from second|from first".utf8))
    }

    @Test func strokesAddedAndRemovedOnBothSidesMerge() async {
        let (first, second) = await twoDevices()
        await first.editDrawing(adding: [1, 2, 3])
        await first.sync()
        await second.sync()
        await first.editDrawing(adding: [4], removing: [1])
        await second.editDrawing(adding: [5], removing: [2])
        await first.sync()
        await second.sync()
        await first.sync()
        #expect(await first.entry()?.strokeNumbers() == [3, 4, 5])
        #expect(await second.entry()?.strokeNumbers() == [3, 4, 5])
    }

    @Test func recordWithoutEntryCreatesNoCompanionEntry() async {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device()
        await second.sync()
        #expect(await second.companions.entries().isEmpty)
    }

    @Test func twoDevicesThatEachCreatedAnEntryEndWithOneRecord() async {
        let first = await device()
        await first.createEntry { $0.setNote("first") }
        await first.sync()
        let second = await device()
        // Created before its first fetch, so it waits for the record of its deck.
        await second.createEntry { $0.setNote("second", page: 1) }
        await second.sync()
        await first.sync()
        #expect(await cloud.records().count == 1)
        for device in [first, second] {
            #expect(await device.entry()?.note(page: 0) == "first")
            #expect(await device.entry()?.note(page: 1) == "second")
        }
    }

    // MARK: - Device-only fields

    @Test func deviceOnlyFieldsNeverLeaveTheDevice() async throws {
        let device = await device()
        let orphan = UUID()
        await device.createEntry {
            $0.setNote("one")
            // The settings whose row says `syncs: false`.
            $0.settings.layout = .default
            $0.settings.isNavigatorDisplayed = true
            $0.settings.timerEndTime = Date(timeIntervalSince1970: 1_234_567)
            $0.declinedOrphans = [orphan]
            // A synced one.
            $0.settings.pointerAppearance = .targetRed
        }
        await device.sync()
        let payload = try #require(await cloud.records().values.first?.payload)
        let json = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let allowed: Set<String> = ["formatVersion", "fingerprint", "pdfModified", "lastOpened", "settings", "notes", "drawings", "changeDates", "revision", "ancestors"]
        #expect(Set(json.keys).isSubset(of: allowed))
        let settings = try #require(json["settings"] as? [String: Any])
        #expect(Set(settings.keys) == ["pointerAppearance"])
        let text = String(decoding: payload, as: UTF8.self)
        for forbidden in ["layout", "Navigator", "timerEndTime", "1234567", "declinedOrphans", orphan.uuidString, "bookmark", "/decks/"] {
            #expect(!text.contains(forbidden), "payload holds \(forbidden)")
        }
    }

    // MARK: - Paused states

    static let pauses: [SyncPauseReason] = [.signedOut, .restricted, .accountNeedsConfirmation, .noNetwork, .storageFull, .switchedOff]

    @Test(arguments: pauses)
    func pausedStateKeepsLocalDataAndResumes(_ reason: SyncPauseReason) async {
        let (first, second) = await twoDevices()
        if reason == .switchedOff {
            await first.setEnabled(false)
        } else {
            let account: String? = [.noNetwork, .storageFull].contains(reason) ? "A" : nil
            await first.setStatus(.paused(reason, accountID: account))
        }
        #expect(await first.engine.status.state == .paused(reason))
        await first.setNote("offline")
        await first.editDrawing(adding: [7])
        await first.sync()
        #expect(await cloud.decodedRecords().first?.content.notes[0]?.text == Data("one".utf8))
        #expect(await first.entry()?.note() == "offline")
        await second.setNote("meanwhile", page: 1)
        await second.sync()

        if reason == .switchedOff {
            await first.setEnabled(true)
        } else {
            await first.setStatus(.available(accountID: "A"))
        }
        await first.sync()
        await second.sync()
        for device in [first, second] {
            #expect(await device.entry()?.note() == "offline")
            #expect(await device.entry()?.note(page: 1) == "meanwhile")
            #expect(await device.entry()?.strokeNumbers() == [7])
        }
    }

    @Test func failingSendsStayPendingAndNothingIsLost() async {
        let (first, second) = await twoDevices()
        await first.transport.setFailsSends(true)
        await first.setNote("later")
        await first.sync()
        #expect(await first.engine.status.state == .syncing)
        await first.transport.setFailsSends(false)
        await first.sync()
        await second.sync()
        #expect(await second.entry()?.note() == "later")
    }

    // MARK: - Records this version cannot read

    @Test func recordOfALaterVersionIsKeptAndNeverOverwritten() async throws {
        let (first, second) = await twoDevices()
        let (name, original) = try #require(await cloud.records().first)
        guard case .record(let readable) = SyncRecord.decode(original.payload) else { Issue.record("unreadable"); return }
        let later = Data(#"{"formatVersion": 99, "future": true}"#.utf8)
        _ = await cloud.put(name, payload: later, account: "A")
        await first.sync()
        await first.setNote("edited here")
        await first.sync()
        await second.setNote("from second", page: 2)
        await second.sync()
        #expect(await cloud.records()[name]?.payload == later)
        #expect(await first.entry()?.note() == "edited here")
        #expect(await second.entry()?.note(page: 2) == "from second")
        #expect(await first.engine.status.heldEntryCount == 1)
        #expect(await second.engine.status.heldEntryCount == 1)
        #expect(Array(await first.engine.status.exceptions.values) == [.recordOfLaterVersion])

        // A readable version arrives (written by another device) and merges with the kept base:
        // the edits of both devices stay.
        var notes = readable.content.notes
        notes[1] = SyncSample.note("from elsewhere")
        let content = SyncedDeck(notes: notes, lastOpened: readable.content.lastOpened)
        let elsewhere = SyncRecord(
            fingerprint: readable.fingerprint, pdfModified: readable.pdfModified, content: content,
            dates: SyncChangeDates().stamped(from: readable.content, to: content, at: clock.now())
        )
        _ = await cloud.put(name, payload: try elsewhere.encoded(), account: "A")
        await first.sync()
        await second.sync()
        await first.sync()
        for device in [first, second] {
            let entry = await device.entry()
            #expect(entry?.note(page: 0) == "edited here")
            #expect(entry?.note(page: 1) == "from elsewhere")
            #expect(entry?.note(page: 2) == "from second")
            #expect(await device.engine.status.heldEntryCount == 0)
            #expect(await device.engine.status.exceptions.isEmpty)
        }
    }

    @Test func notesThatCannotBeJoinedHoldTheLink() async {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await SyncDevice(cloud: cloud, clock: clock, join: { _, _ in nil })
        await second.createEntry { $0.setNote("two") }
        await second.sync()
        #expect(await second.engine.status.heldEntryCount == 1)
        #expect(Array(await second.engine.status.exceptions.values) == [.notesNotJoined(page: 0)])
        #expect(await second.entry()?.note() == "two")
        #expect(await cloud.decodedRecords().first?.content.notes[0]?.text == Data("one".utf8))
    }

    // MARK: - lastOpened and fingerprints

    @Test func lastOpenedWithinADayIsNotSentAlone() async {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        let saves = await cloud.saveCount
        clock.advance(by: 3600)
        await device.createEntry()
        await device.sync()
        #expect(await cloud.saveCount == saves)

        clock.advance(by: 2 * 24 * 3600)
        await device.createEntry()
        await device.sync()
        #expect(await cloud.saveCount == saves + 1)
    }

    @Test func changedFingerprintAloneWaitsForTheDocumentToClose() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.engine.pdfDidOpen(entry: entry.id, pdf: SyncPDF(fingerprint: SyncSample.fingerprint(), modified: Date(timeIntervalSince1970: 100)))
        await device.sync()
        let saves = await cloud.saveCount

        let recompiled = DeckFingerprint(location: DeckLocation(fileName: SyncDevice.pdfName), title: nil, fileHash: "new", pageTexts: ["One", "Two", "Three", "Four"])
        await device.engine.pdfDidOpen(entry: entry.id, pdf: SyncPDF(fingerprint: recompiled, modified: Date(timeIntervalSince1970: 200)))
        await device.sync()
        #expect(await cloud.saveCount == saves)

        await device.engine.documentDidClose(entry: entry.id)
        await device.sync()
        #expect(await cloud.decodedRecords().first?.fingerprint == recompiled)
        #expect(await cloud.saveCount == saves + 1)
    }

    @Test func localNameAloneIsNeverSent() async throws {
        let (first, second) = await twoDevices()
        let entry = try #require(await second.entry())
        let renamed = SyncSample.fingerprint("Renamed on this device.pdf", contentOf: SyncDevice.pdfName)
        await second.engine.pdfDidOpen(entry: entry.id, pdf: SyncPDF(fingerprint: renamed, modified: nil as Date?))
        await second.engine.documentDidClose(entry: entry.id)
        await second.engine.appDidEnterBackground()
        await second.sync()
        await first.sync()
        #expect(await cloud.decodedRecords().first?.fingerprint.location.fileName == SyncDevice.pdfName)
    }

    // MARK: - Status

    @Test func statusCountsEntriesOfAnotherAccount() async {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        await device.setStatus(.available(accountID: "B"))
        await device.sync()
        #expect(await device.engine.status.otherAccountEntryCount == 1)
        #expect(await device.engine.status.state == .upToDate)
    }
}
