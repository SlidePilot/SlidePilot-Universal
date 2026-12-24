import Foundation
import Testing
@testable import SlidePilotCore

/// Sync as New Copy for an entry whose record in iCloud is damaged (SYNC-08, ADR 0025): the
/// damaged record is never overwritten, deleted or marked, the entry uploads as a new record, and
/// another device that does the same attaches to it and merges without a base.
@Suite
struct SyncEngineNewCopyTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()
    static let damaged = Data("not a record".utf8)

    /// Two devices of one talk; then its record is damaged and both hold it. Y adds a paragraph
    /// and strokes that X never had.
    /// `before` runs while the record is still readable (another device joining it).
    private func damagedPair(
        before: () async -> Void = {}
    ) async throws -> (x: SyncDevice, y: SyncDevice, name: String, readable: Data) {
        let (x, y) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let name = try #require(await cloud.records().keys.first)
        let readable = try #require(await cloud.records()[name]?.payload)
        await before()
        _ = await cloud.put(name, payload: Self.damaged, account: "A")
        await x.sync()
        await y.sync()
        await y.edit {
            $0.setNote(($0.note()) + "|y")
            $0.editDrawing(page: 0, adding: [7, 8], removing: [])
        }
        await y.sync()
        #expect(await cloud.records()[name]?.payload == Self.damaged)
        #expect(Array(await x.engine.status.exceptions.values) == [.damagedRecord])
        #expect(Array(await y.engine.status.exceptions.values) == [.damagedRecord])
        return (x, y, name, readable)
    }

    private func id(_ device: SyncDevice) async throws -> UUID {
        try #require(await device.entry()?.id)
    }

    private func newCopy(_ device: SyncDevice) async throws -> Bool {
        let done = await device.engine.syncAsNewCopy([try await id(device)], in: "A")
        await device.settle()
        await device.sync()
        return done
    }

    private func paragraphs(_ device: SyncDevice) async -> Set<String> {
        Set((await device.entry()?.note() ?? "").split(separator: "|").map(String.init))
    }

    @Test func bothDevicesEndWithEverythingAndTheDamagedRecordStays() async throws {
        let (x, y, name, _) = try await damagedPair()
        #expect(await x.engine.status.newCopyEntryIDs == [try await id(x)])

        #expect(try await newCopy(x))
        let records = await cloud.records()
        #expect(records.count == 2)
        #expect(records[name]?.payload == Self.damaged)
        #expect(await x.engine.status.exceptions.isEmpty)
        #expect(await x.entry()?.note() == "one")
        // Used twice: nothing more happens.
        #expect(try await newCopy(x))
        #expect(await cloud.records() == records)

        // Y keeps its note until it does the same, then attaches and merges without a base.
        await y.sync()
        #expect(Array(await y.engine.status.exceptions.values) == [.damagedRecord])
        #expect(try await newCopy(y))
        await x.sync()
        for device in [x, y] {
            #expect(await paragraphs(device) == ["one", "y"])
            #expect(await device.entry()?.strokeNumbers() == [7, 8])
            #expect(await device.engine.status.exceptions.isEmpty)
        }
        #expect(await cloud.records().count == 2)
        #expect(await cloud.records()[name]?.payload == Self.damaged)
        #expect(await cloud.marks().isEmpty)
    }

    @Test func aDeviceThatNeverActsKeepsItsDataAndItsNote() async throws {
        let z = await SyncDevice(cloud: cloud, clock: clock)
        let (x, y, name, _) = try await damagedPair {
            await z.createEntry()
            await z.sync()
        }
        await z.sync()
        let before = await z.entry()?.note()
        #expect(before == "one")
        #expect(try await newCopy(x))
        await z.sync()
        #expect(await z.entry()?.note() == before)
        #expect(Array(await z.engine.status.exceptions.values) == [.damagedRecord])
        #expect(await y.entry()?.strokeNumbers() == [7, 8])
        #expect(await cloud.records()[name]?.payload == Self.damaged)
        #expect(await cloud.marks().isEmpty)
    }

    @Test func aRecordThatTurnedReadableBeforeIsNotReplaced() async throws {
        let (x, _, name, readable) = try await damagedPair()
        _ = await cloud.put(name, payload: readable, account: "A")
        await x.sync()
        #expect(await x.engine.status.newCopyEntryIDs.isEmpty)
        _ = try await newCopy(x)
        #expect(await cloud.records().count == 1)
        #expect(await x.engine.links() == [name: try await id(x)])
        #expect(await cloud.marks().isEmpty)
    }

    @Test func aRecordThatTurnsReadableAfterLosesNothing() async throws {
        let (x, _, name, readable) = try await damagedPair()
        #expect(try await newCopy(x))
        _ = await cloud.put(name, payload: readable, account: "A")
        await x.sync()
        #expect(await x.entry()?.note() == "one")
        #expect(await cloud.records().count == 2)
        #expect(await cloud.marks().isEmpty)
    }

    @Test func aRecordOfALaterVersionIsNeverReplaced() async throws {
        let (x, _) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let name = try #require(await cloud.records().keys.first)
        let later = Data(#"{"formatVersion":99}"#.utf8)
        _ = await cloud.put(name, payload: later, account: "A")
        await x.sync()
        #expect(Array(await x.engine.status.exceptions.values) == [.recordOfLaterVersion])
        #expect(await x.engine.status.newCopyEntryIDs.isEmpty)
        _ = try await newCopy(x)
        #expect(await cloud.records().count == 1)
        #expect(await cloud.records()[name]?.payload == later)
        #expect(await x.engine.links() == [name: try await id(x)])
    }

    @Test func refusedWhileSyncIsOffOrPaused() async throws {
        let (x, _, name, _) = try await damagedPair()
        await x.setEnabled(false)
        #expect(await x.engine.status.newCopyEntryIDs.isEmpty)
        #expect(try await newCopy(x) == false)
        await x.setEnabled(true)
        await x.setStatus(.paused(.noNetwork, accountID: "A"))
        #expect(await x.engine.status.newCopyEntryIDs.isEmpty)
        #expect(try await newCopy(x) == false)
        #expect(await x.engine.links() == [name: try await id(x)])
    }
}
