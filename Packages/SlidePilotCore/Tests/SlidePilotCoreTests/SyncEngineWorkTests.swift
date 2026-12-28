import Foundation
import Testing
@testable import SlidePilotCore

/// The engine does no more than an event needs, also with many documents, and a PDF that is slow
/// to read holds nothing else up (#450).
@Suite(.timeLimit(.minutes(5)))
struct SyncEngineWorkTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    /// A device with a synced deck "Other.pdf", whose record is free on every other device.
    private func uploadOther() async {
        let other = await SyncDevice(cloud: cloud, clock: clock)
        await other.createEntry(named: "Other.pdf") { $0.setNote("other") }
        await other.sync()
    }

    private func keptPDFs(of device: SyncDevice) async -> [UUID: SyncPDF] {
        await SyncStateStore(directory: device.root.appending(path: "Sync")).loadUnlinkedPDFs()
    }

    private func pdf(_ name: String, contentOf content: String? = nil) -> SyncPDF {
        SyncPDF(fingerprint: SyncSample.fingerprint(name, contentOf: content), modified: nil as Date?)
    }

    // MARK: - Work per event

    @Test func emptyEntriesNeedNoFingerprintWithoutFreeRecords() async {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        for number in 0..<200 { await device.createEntry(named: "Deck \(number).pdf") }
        await device.sync()
        #expect(device.pdfs.reads.isEmpty)
        #expect(await device.engine.status.state == .upToDate)

        // A record without an entry may belong to any of them.
        await uploadOther()
        await device.sync()
        #expect(device.pdfs.reads.count == 200)
    }

    @Test func eventsWithoutAChangeReadAndWriteNothing() async {
        await uploadOther()
        let device = await SyncDevice(cloud: cloud, clock: clock)
        for number in 0..<200 {
            await device.createEntry(named: "Deck \(number).pdf") { if number % 2 == 0 { $0.setNote("note \(number)") } }
        }
        await device.sync()
        #expect(device.pdfs.reads.count == 200)
        #expect(device.pdfs.reads.values.allSatisfy { $0 == 1 })
        #expect(await device.engine.links().count == 101)

        let writes = device.writeFailures.writes
        await device.transport.reportStatus()
        await device.sync()
        await device.setStatus(.paused(.noNetwork, accountID: "A"))
        await device.setStatus(.available(accountID: "A"))
        #expect(device.writeFailures.writes == writes)
        #expect(device.pdfs.reads.values.allSatisfy { $0 == 1 })

        // One edit writes the file of its record alone: the change, the send and its confirmation.
        await device.edit(named: "Deck 0.pdf") { $0.setNote("changed") }
        #expect(device.writeFailures.writes == writes + 1)
        await device.sync()
        #expect(device.writeFailures.writes <= writes + 4)
        #expect(await device.engine.status.state == .upToDate)
    }

    /// The file of the kept fingerprints holds those of every entry: it is written once for all
    /// PDFs that are read in a row, not once per PDF.
    @Test func readingManyPDFsWritesTheirFingerprintsOnce() async {
        await uploadOther()
        let device = await SyncDevice(cloud: cloud, clock: clock)
        for number in 0..<100 { await device.createEntry(named: "Deck \(number).pdf") }
        await device.sync()
        #expect(await keptPDFs(of: device).count == 100)
        #expect(device.writeFailures.writes(of: "unlinked-pdfs.json") == 1)

        // Each gets a record now; its fingerprint goes from this file to its link.
        for number in 0..<100 { await device.edit(named: "Deck \(number).pdf") { $0.setNote("note \(number)") } }
        await device.sync()
        #expect(await keptPDFs(of: device).isEmpty)
        #expect(await cloud.records().count == 101)
    }

    /// The app may end in the background: what was read so far is kept.
    @Test func whatWasReadIsKeptWhenTheAppLeavesTheForeground() async throws {
        await uploadOther()
        let device = await SyncDevice(cloud: cloud, clock: clock)
        var entries: [CompanionEntry] = []
        for number in 0..<5 { entries.append(await device.createEntry(named: "Deck \(number).pdf")) }
        let last = try #require(entries.max { $0.id.uuidString < $1.id.uuidString }).pdf.fileName
        device.pdfs.hold(last)
        await device.transport.fetch()
        await device.pdfs.waitUntilHeld(last)
        #expect(await keptPDFs(of: device).isEmpty)
        await device.engine.appDidEnterBackground()
        #expect(await keptPDFs(of: device).count == 4)
        device.pdfs.release(last)
        await device.settle()
        #expect(await keptPDFs(of: device).count == 5)
    }

    // MARK: - The launch

    /// Starts `device` again and runs `body` while documents may open but the state is not loaded.
    private func restart(_ device: SyncDevice, whileLoading body: () async throws -> Void) async rethrows {
        device.crashes.pause(at: .observing)
        async let restarted: Void = device.restart()
        await device.crashes.waitUntilPaused()
        await device.engine.waitUntilObserving()
        do {
            try await body()
        } catch {
            device.crashes.resume()
            await restarted
            throw error
        }
        device.crashes.resume()
        await restarted
    }

    /// Documents do not wait for the sync state, and nothing they do before it is loaded is lost.
    @Test func whatHappensWhileTheStateLoadsIsSynced() async throws {
        let (first, second) = await SyncDevice.pair(cloud: cloud, clock: clock)
        await first.createEntry(named: "Gone.pdf") { $0.setNote("gone") }
        await first.sync()
        await second.createEntry(named: "Gone.pdf")
        await second.sync()
        #expect(await second.entry(named: "Gone.pdf")?.note() == "gone")

        try await restart(first) {
            var talk = try #require(await first.companions.open(pdfAt: first.pdfURL, pageCount: 3)).entry
            talk.setNote("edited", page: 1)
            await first.companions.save(talk)
            var new = try #require(await first.companions.open(pdfAt: first.locator.add("New.pdf"), pageCount: 3)).entry
            new.setNote("new")
            await first.companions.save(new)
            await first.companions.delete(try #require(await first.entry(named: "Gone.pdf")).id)
        }
        await first.sync()
        await second.createEntry(named: "New.pdf")
        await second.sync()
        #expect(await second.entry()?.note() == "one")
        #expect(await second.entry()?.note(page: 1) == "edited")
        #expect(await second.entry(named: "New.pdf")?.note() == "new")
        #expect(await second.entry(named: "Gone.pdf") == nil)
        #expect(await first.engine.status.state == .upToDate)
    }

    /// The app ended inside a merge, and the user edits the deck before the engine finished it.
    @Test(arguments: [SyncEngine.Checkpoint.applyNoted, .entryWritten, .committed], [0, 1])
    func anEditBeforeAnInterruptedMergeIsFinishedKeepsBothSides(point: SyncEngine.Checkpoint, page: Int) async throws {
        let (first, second) = await SyncDevice.pair(cloud: cloud, clock: clock)
        await second.setNote("one and theirs")
        await second.sync()
        first.crashes.crash(at: point)
        await first.transport.fetch()
        #expect(first.crashes.didCrash)

        try await restart(first) {
            var entry = try #require(await first.companions.open(pdfAt: first.pdfURL, pageCount: 3)).entry
            entry.setNote(entry.note(page: page) + " mine", page: page)
            await first.companions.save(entry)
        }
        await first.sync()
        await second.sync()
        for device in [first, second] {
            let notes = [await device.entry()?.note(), await device.entry()?.note(page: 1)].compactMap { $0 }.joined(separator: "|")
            #expect(notes.contains("theirs") && notes.contains("mine"), "\(notes)")
        }
        #expect(await first.entry()?.notes == second.entry()?.notes)
    }

    /// Opening the deck, or deleting its data, before an interrupted merge is finished does not
    /// cost the base: what the other device removed stays removed, and a deletion reaches it.
    @Test(arguments: [SyncEngine.Checkpoint.applyNoted, .entryWritten], [false, true])
    func openingBeforeAnInterruptedMergeIsFinishedKeepsTheBase(point: SyncEngine.Checkpoint, deletes: Bool) async throws {
        let (first, second) = await SyncDevice.pair(cloud: cloud, clock: clock)
        await first.editDrawing(adding: [1, 2])
        await first.sync()
        await second.sync()
        // The other device opened the deck last, so the merge changes the date as well.
        clock.advance(by: 60)
        var theirs = try #require(await second.companions.open(pdfAt: second.pdfURL, pageCount: 3)).entry
        theirs.setNote("")
        await second.companions.save(theirs)
        await second.editDrawing(removing: [1])
        await second.sync()
        first.crashes.crash(at: point)
        await first.transport.fetch()
        #expect(first.crashes.didCrash)

        clock.advance(by: 60)
        try await restart(first) {
            let opened = try #require(await first.companions.open(pdfAt: first.pdfURL, pageCount: 3)).entry
            await first.companions.save(opened)
            if deletes { await first.companions.delete(opened.id) }
        }
        await first.sync()
        await second.sync()
        await first.sync()
        for device in [first, second] {
            if deletes {
                #expect(await device.entry() == nil)
            } else {
                #expect(await device.entry()?.strokeNumbers() == [2])
                #expect(await (device.entry()?.note() ?? "").isEmpty)
            }
        }
    }

    @Test func aStoppedEngineHoldsNoDocumentBack() async {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        await device.engine.stop()
        await device.engine.waitUntilObserving()
        let neverStarted = SyncEngine(
            companions: device.companions, state: SyncStateStore(directory: device.root.appending(path: "Sync")), transport: device.transport,
            isEnabled: true, carriesDrawings: true, joiningNotes: SyncSample.join,
            fingerprints: { _ in SyncPDF(fingerprint: SyncSample.fingerprint(), modified: nil as Date?) }
        )
        async let waiting: Void = neverStarted.waitUntilObserving()
        await neverStarted.stop()
        await waiting
    }

    // MARK: - A PDF that is slow to read

    /// A device whose entry "Slow.pdf", with a note, waits for its fingerprint after a fetch.
    private func readingDevice() async -> (device: SyncDevice, slow: CompanionEntry) {
        await uploadOther()
        let device = await SyncDevice(cloud: cloud, clock: clock)
        let slow = await device.createEntry(named: "Slow.pdf") { $0.setNote("slow") }
        device.pdfs.hold("Slow.pdf")
        await device.transport.fetch()
        await device.pdfs.waitUntilHeld("Slow.pdf")
        return (device, slow)
    }

    @Test func anotherPDFOpensAndSyncsMeanwhile() async throws {
        let (device, _) = await readingDevice()
        #expect(await device.engine.status.state == .syncing)

        let url = device.locator.add("Other.pdf")
        let opened = try #require(await device.companions.open(pdfAt: url, pageCount: 3)).entry
        await device.companions.save(opened)
        #expect(await device.engine.pdfDidOpen(entry: opened.id, pdf: pdf("Other.pdf")) == .synced)
        #expect(await device.engine.links().values.contains(opened.id))
        await device.engine.waitForStoredChanges()
        await device.engine.sendNow()
        #expect(await device.entry(named: "Other.pdf")?.note() == "other")
        #expect(await device.engine.status.state == .syncing, "Slow.pdf is not decided yet")

        device.pdfs.release("Slow.pdf")
        await device.settle()
        await device.sync()
        #expect(await cloud.records().count == 2)
        #expect(await device.engine.status.state == .upToDate)
        #expect(device.pdfs.reads == ["Slow.pdf": 1])
    }

    @Test func theStatusIsSyncingUntilTheLastPDFIsRead() async {
        // Nothing to send in the end: only the fingerprint is missing.
        await uploadOther()
        let device = await SyncDevice(cloud: cloud, clock: clock)
        await device.createEntry(named: "Slow.pdf")
        device.pdfs.hold("Slow.pdf")
        await device.transport.fetch()
        await device.pdfs.waitUntilHeld("Slow.pdf")
        #expect(await device.engine.status.state == .syncing)
        device.pdfs.release("Slow.pdf")
        await device.settle()
        #expect(await device.engine.status.state == .upToDate)
    }

    @Test func anEntryDeletedMeanwhileLeavesNothing() async {
        let (device, slow) = await readingDevice()
        await device.companions.delete(slow.id)
        await device.engine.waitForStoredChanges()
        device.pdfs.release("Slow.pdf")
        await device.settle()
        await device.sync()
        #expect(await keptPDFs(of: device).isEmpty)
        #expect(await cloud.records().count == 1)
        #expect(await device.engine.status.state == .upToDate)
    }

    @Test func thePDFOfAnEntryOpenedMeanwhileCounts() async throws {
        await uploadOther()
        let device = await SyncDevice(cloud: cloud, clock: clock)
        let slow = await device.createEntry(named: "Slow.pdf")
        device.pdfs.hold("Slow.pdf")
        await device.transport.fetch()
        await device.pdfs.waitUntilHeld("Slow.pdf")
        // Compiled again since the source began to read it.
        let new = pdf("Slow.pdf", contentOf: "new")
        #expect(await device.engine.pdfDidOpen(entry: slow.id, pdf: new) == .none)
        device.pdfs.release("Slow.pdf")
        await device.settle()
        #expect(await keptPDFs(of: device) == [slow.id: new])
    }

    @Test func anEntryLinkedMeanwhileKeepsItsLink() async throws {
        let (device, slow) = await readingDevice()
        // Its open document says that it is the deck of the free record.
        _ = await device.engine.pdfDidOpen(entry: slow.id, pdf: pdf("Slow.pdf", contentOf: "Other.pdf"))
        let links = await device.engine.links()
        #expect(links.values.compactMap { $0 } == [slow.id])
        device.pdfs.release("Slow.pdf")
        await device.settle()
        #expect(await device.engine.links() == links)
        #expect(await keptPDFs(of: device).isEmpty)
    }

    enum Interruption: CaseIterable { case switchedOff, paused, fetchRunning }

    /// Nothing is lost by it: the next finished fetch asks for them again.
    @Test(arguments: Interruption.allCases)
    func noFurtherPDFIsReadWhileNothingMayBeDecided(_ interruption: Interruption) async throws {
        await uploadOther()
        let device = await SyncDevice(cloud: cloud, clock: clock)
        var entries: [CompanionEntry] = []
        for number in 0..<5 {
            entries.append(await device.createEntry(named: "Deck \(number).pdf") { $0.setNote("note \(number)") })
        }
        // The engine asks in the order of the IDs.
        let first = try #require(entries.min { $0.id.uuidString < $1.id.uuidString }).pdf.fileName
        device.pdfs.hold(first)
        await device.transport.fetch()
        await device.pdfs.waitUntilHeld(first)

        switch interruption {
        case .switchedOff: await device.engine.setEnabled(false)
        case .paused: await device.transport.setStatus(.paused(.noNetwork, accountID: "A"))
        case .fetchRunning: try await device.engine.transport(didReport: .fetched(changed: [], deleted: [], accountID: "A"))
        }
        device.pdfs.release(first)
        await device.settle()
        #expect(device.pdfs.reads == [first: 1])
        #expect(await device.engine.status.state != .upToDate)
        #expect(await cloud.records().count == 1)

        switch interruption {
        case .switchedOff: await device.setEnabled(true)
        case .paused: await device.setStatus(.available(accountID: "A"))
        case .fetchRunning: break
        }
        await device.sync()
        #expect(device.pdfs.reads.count == 5)
        #expect(device.pdfs.reads.values.allSatisfy { $0 == 1 })
        #expect(await cloud.records().count == 6)
        #expect(await device.engine.status.state == .upToDate)
    }

    @Test func aStopEndsTheReading() async {
        let (device, _) = await readingDevice()
        let engine = device.engine!
        async let idle: Void = engine.waitUntilIdle()
        await engine.waitForStoredChanges()
        await engine.stop()
        await idle
        device.pdfs.release("Slow.pdf")
        #expect(await engine.links().values.compactMap { $0 }.isEmpty)
        #expect(await keptPDFs(of: device).isEmpty)

        await device.restart()
        await device.sync()
        #expect(device.pdfs.reads["Slow.pdf"] == 2)
        #expect(await cloud.records().count == 2)
    }
}
