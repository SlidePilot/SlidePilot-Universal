import Foundation
import Testing
@testable import SlidePilotCore

/// The engine does no more than an event needs, also with many documents, and a PDF that is slow
/// to read holds nothing else up (#450).
@Suite(.timeLimit(.minutes(1)))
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
