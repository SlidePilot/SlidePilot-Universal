import Foundation
import Testing
@testable import SlidePilotCore

/// A send whose confirmation was lost (the app quit right after it) ends exactly as a confirmed
/// one, because the version another device builds on it names it as an ancestor (ADR 0025, The
/// engine).
@Suite
struct SyncEngineLineageTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    /// A device with a synced entry that has a note, and a second device linked to it.
    private func twoDevices() async -> (SyncDevice, SyncDevice) {
        let first = await SyncDevice(cloud: cloud, clock: clock)
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await SyncDevice(cloud: cloud, clock: clock)
        await second.createEntry()
        await second.sync()
        return (first, second)
    }

    @Test func aTextReplacedOnTheOtherDeviceStaysReplaced() async {
        let (first, second) = await twoDevices()
        await first.setNote("two")
        await first.send(dropsConfirmations: true)
        await first.restart()
        await second.sync()
        #expect(await second.entry()?.note() == "two")
        await second.setNote("three")
        await second.sync()
        await first.sync()
        await second.sync()
        #expect(await first.entry()?.note() == "three")
        #expect(await second.entry()?.note() == "three")
    }

    @Test func aParagraphRemovedOnTheOtherDeviceStaysRemoved() async {
        let (first, second) = await twoDevices()
        await first.setNote("one|two")
        await first.send(dropsConfirmations: true)
        await second.sync()
        await second.setNote("one")
        await second.sync()
        await first.sync()
        await second.sync()
        #expect(await first.entry()?.note() == "one")
        #expect(await second.entry()?.note() == "one")
    }

    @Test func aStrokeErasedOnTheOtherDeviceStaysErased() async {
        let (first, second) = await twoDevices()
        await first.editDrawing(adding: [1, 2])
        await first.send(dropsConfirmations: true)
        await second.sync()
        #expect(await second.entry()?.strokeNumbers() == [1, 2])
        await second.editDrawing(removing: [1])
        await second.sync()
        await first.sync()
        await second.sync()
        #expect(await first.entry()?.strokeNumbers() == [2])
        #expect(await second.entry()?.strokeNumbers() == [2])
        #expect(await cloud.decodedRecords().first?.content.drawings?[0]?.slideStrokes.count == 1)
    }

    // Save drawings went off and on while a send with strokes waited for its confirmation: the
    // send no longer holds them, so taking it as the base never removes them elsewhere.
    @Test(arguments: [false, true])
    func drawingsOffAndOnWhileASendIsUnconfirmedKeepTheStrokes(confirmedLater: Bool) async {
        let (first, second) = await twoDevices()
        await first.editDrawing(adding: [1, 2])
        if confirmedLater {
            await first.fetch()
            let outgoing = await first.transport.payloads()
            await first.setCarriesDrawings(false)
            await first.setCarriesDrawings(true)
            for record in outgoing {
                if case .saved(let tag) = await cloud.save(record, account: "A") {
                    let saved = SyncFetchedRecord(name: record.name, payload: record.payload, changeTag: tag)
                    await first.transport.deliver(.saved([saved], accountID: "A"))
                }
            }
            await first.settle()
        } else {
            await first.send(dropsConfirmations: true)
            await first.setCarriesDrawings(false)
            await first.setCarriesDrawings(true)
        }
        await first.sync()
        await second.sync()
        await first.sync()
        #expect(await second.entry()?.strokeNumbers() == [1, 2])
        #expect(await cloud.decodedRecords().first?.content.drawings?[0]?.slideStrokes.count == 2)
    }

    // A send built while Save drawings was off passed the record's strokes through. After it is
    // turned on again, with the entry held by a window that refuses the strokes, that send becomes
    // the base: it must not hold them, or they would look erased here and go everywhere.
    @Test(arguments: [false, true])
    func aSendWithoutDrawingsNeverMakesTheirStrokesLookErased(foundThroughLineage: Bool) async throws {
        let (first, second) = await twoDevices()
        await second.editDrawing(adding: [1, 2])
        await second.sync()
        await first.sync()
        await first.setCarriesDrawings(false)
        await first.sync()
        await second.sync()
        await first.setNote("sent while drawings were off")
        await first.fetch()
        let outgoing = await first.transport.payloads()
        let owner = RefusingOwner()
        _ = await first.companions.open(pdfAt: first.pdfURL, pageCount: 3, owner: owner)
        await first.setCarriesDrawings(true)
        for record in outgoing {
            guard case .saved(let tag) = await cloud.save(record, account: "A") else { continue }
            if !foundThroughLineage {
                let saved = SyncFetchedRecord(name: record.name, payload: record.payload, changeTag: tag)
                await first.transport.deliver(.saved([saved], accountID: "A"))
            }
        }
        if foundThroughLineage {
            await second.sync()
            await second.setNote("edited on second", page: 1)
            await second.sync()
            await first.fetch()
        }
        await first.settle()
        await first.sync()
        await second.sync()
        let id = try #require(await first.entry()?.id)
        await first.companions.release(id, owner: owner)
        await first.settle()
        for _ in 0..<2 {
            await first.sync()
            await second.sync()
        }
        #expect(await second.entry()?.strokeNumbers() == [1, 2])
        #expect(await cloud.decodedRecords().first?.content.drawings?[0]?.slideStrokes.count == 2)
    }

    // The mark names the send it replaced, so the text of a send whose confirmation was lost is
    // deleted as a synced one (rule 3), not kept and uploaded again.
    @Test func aMarkDeletesTheTextOfASendWhoseConfirmationWasLost() async throws {
        let (first, second) = await twoDevices()
        await first.setNote("one|two")
        await first.send(dropsConfirmations: true)
        await first.restart()
        await second.sync()
        #expect(await second.entry()?.note() == "one|two")
        let id = try #require(await second.entry()?.id)
        await second.companions.delete(id)
        await second.settle()
        await second.sync()
        await first.sync()
        await second.sync()
        #expect(await first.companions.entries().isEmpty)
        #expect(await second.companions.entries().isEmpty)
        #expect(await cloud.marks().count == 1)
        #expect(await cloud.decodedRecords().isEmpty)
    }

    // A refused send never reached the server: no version descends from it, both texts stay.
    @Test func aRefusedSendIsNeverAnAncestor() async {
        let (first, second) = await twoDevices()
        await second.setNote("from second")
        await second.sync()
        await first.setNote("from first")
        await first.send()
        await first.sync()
        await second.sync()
        let expected = "from first|from second"
        #expect(await first.entry()?.note() == expected)
        #expect(await second.entry()?.note() == expected)
    }

    // More versions than the lineage holds came after the send: it falls back to the stored base
    // and loses nothing.
    @Test func beyondTheLimitNothingIsLost() async {
        let (first, second) = await twoDevices()
        await first.setNote("two")
        await first.editDrawing(adding: [1])
        await first.send(dropsConfirmations: true)
        await second.sync()
        for number in 0...SyncLineage.ancestorLimit {
            await second.setNote("edit \(number)", page: 1)
            await second.sync()
        }
        await first.sync()
        await second.sync()
        for device in [first, second] {
            let entry = await device.entry()
            #expect(entry?.note() == "two")
            #expect(entry?.note(page: 1) == "edit \(SyncLineage.ancestorLimit)")
            #expect(entry?.strokeNumbers() == [1])
        }
    }

    @Test func payloadsCarryALineage() async throws {
        let (first, _) = await twoDevices()
        let records = await cloud.records()
        let initial = try #require(records.values.first.flatMap { SyncRecord.lineage(of: $0.payload) })
        #expect(initial.ancestors.isEmpty)
        await first.setNote("two")
        await first.sync()
        let next = try #require(await cloud.records().values.first.flatMap { SyncRecord.lineage(of: $0.payload) })
        #expect(next.ancestors.first == initial.revision)
        #expect(next.revision != initial.revision)
    }
}
