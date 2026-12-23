import Foundation
import Testing
@testable import SlidePilotCore

private typealias Sample = SyncSample

/// Every document setting syncs as one unit, decided only by `DocumentSettings` (SYNC-02, ADR 0025).
@Suite("Synced settings (SYNC-02)") struct SyncSettingsTests {
    private func entry(_ change: (inout CompanionEntry) -> Void = { _ in }) -> CompanionEntry {
        var entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "Talk.pdf", pageCount: 3), lastOpened: Date(timeIntervalSince1970: 1_000)
        )
        change(&entry)
        return entry
    }

    private func decoded(_ data: Data) throws -> SyncRecord {
        guard case .record(let record) = SyncRecord.decode(data) else { throw Undecoded() }
        return record
    }

    private struct Undecoded: Error {}

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Merging per setting

    @Test func theTimerSettingsMergeEachOnTheirOwn() throws {
        func side(_ mode: TimeMode, _ duration: Int, _ end: Int?, changed: (mode: Int, duration: Int, end: Int)) -> SyncRecord {
            var dates = SyncChangeDates()
            dates.timerMode = Sample.time(changed.mode)
            dates.timerDuration = Sample.time(changed.duration)
            dates.timerEndTime = Sample.time(changed.end)
            let deck = SyncedDeck(
                timerMode: mode, timerDuration: duration, timerEndTime: end.map { Date(timeIntervalSince1970: Double($0)) },
                lastOpened: Sample.time(0)
            )
            return Sample.record(deck, dates)
        }
        // Both devices changed all three: per setting, the later change wins. No grouping: every
        // combination is a valid timer (`PresentationTimer.applyStoredTimer`).
        let base = Sample.record(
            SyncedDeck(timerDuration: 600, timerEndTime: Date(timeIntervalSince1970: 50_000), lastOpened: Sample.time(0))
        )
        let local = side(.timer, 900, 60_000, changed: (5, 8, 4))
        let remote = side(.stopwatch, 1_200, nil, changed: (6, 7, 9))
        let result = try Sample.merge(base: base, local: local, remote: remote)
        #expect(result.record.content.timerMode == .stopwatch && result.record.dates.timerMode == Sample.time(6))
        #expect(result.record.content.timerDuration == 900 && result.record.dates.timerDuration == Sample.time(8))
        #expect(result.record.content.timerEndTime == nil && result.record.dates.timerEndTime == Sample.time(9))
        #expect(result.needsApply && result.needsSend)
        // Only one side changed a setting: that change wins, whatever its date.
        let one = try Sample.merge(base: local, local: local, remote: remote).record.content
        #expect(one.timerMode == .stopwatch && one.timerDuration == 1_200 && one.timerEndTime == nil)
    }

    @Test func anEndTimeAndItsRemovalReachTheOtherDevice() async {
        let clock = SyncTestClock()
        let cloud = FakeCloud()
        let (first, second) = await SyncDevice.pair(cloud: cloud, clock: clock)
        let end = Date(timeIntervalSince1970: 1_900_000_000)
        await first.edit { $0.settings.timerMode = .timer; $0.settings.timerDuration = 600; $0.settings.timerEndTime = end }
        await first.sync()
        await second.sync()
        #expect(await second.entry()?.settings.timerEndTime == end)

        // Reset Time after the end, or the drop of a passed end time at open.
        clock.advance(by: 10)
        await first.edit { $0.settings.timerEndTime = nil }
        await first.sync()
        await second.sync()
        let settings = await second.entry()?.settings
        #expect(settings?.timerEndTime == nil && settings?.timerMode == .timer && settings?.timerDuration == 600)
    }

    @Test func timerSettingsChangedOnTwoDevicesMeet() async {
        let clock = SyncTestClock()
        let cloud = FakeCloud()
        let (first, second) = await SyncDevice.pair(cloud: cloud, clock: clock)
        await first.edit { $0.settings.timerMode = .timer; $0.settings.timerDuration = 600 }
        await first.sync()
        await second.sync()
        #expect(await second.entry()?.settings.timerMode == .timer)
        #expect(await second.entry()?.settings.timerDuration == 600)

        // Both change the set time before they sync, only one the mode: per setting, the later change wins.
        clock.advance(by: 10)
        await first.edit { $0.settings.timerMode = .stopwatch }
        clock.advance(by: 10)
        await second.edit { $0.settings.timerDuration = 1_800 }
        clock.advance(by: 10)
        await first.edit { $0.settings.timerDuration = 900 }
        await second.sync()
        await first.sync()
        await second.sync()
        for device in [first, second] {
            let settings = await device.entry()?.settings
            #expect(settings?.timerMode == .stopwatch && settings?.timerDuration == 900)
        }
    }

    @Test func aSettingThatNeverSyncsStaysOnItsDevice() async throws {
        let clock = SyncTestClock()
        let cloud = FakeCloud()
        let (first, second) = await SyncDevice.pair(cloud: cloud, clock: clock)
        await second.edit { $0.settings.isNavigatorDisplayed = false }
        await first.edit {
            $0.settings.layout = .default
            $0.settings.isNavigatorDisplayed = true
            $0.settings.groupsBuildSteps = false
        }
        await first.sync()
        await second.sync()
        for record in await cloud.decodedRecords() {
            #expect(record.content.settings.keys.allSatisfy { DocumentSettings.syncedKeys.contains($0) })
            #expect(record.content.documentSettings.isNavigatorDisplayed == nil && record.content.documentSettings.layout == nil)
            #expect(record.passThrough.isEmpty)
        }
        for payload in await cloud.records().values.map(\.payload) {
            let text = String(decoding: payload, as: UTF8.self)
            #expect(!text.contains("layout") && !text.contains("Navigator"))
        }
        // The apply changed the synced setting and nothing else.
        let settings = try #require(await second.entry()?.settings)
        #expect(settings.groupsBuildSteps == false)
        #expect(settings.isNavigatorDisplayed == false && settings.layout == nil)
    }

    // An unchanged setting keeps its exact stored value when another one is applied.
    @Test func applyingKeepsTheExactValueOfAnUnchangedSetting() throws {
        let end = Date(timeIntervalSince1970: 1_800_000_000.875)
        let source = entry { $0.settings.timerEndTime = end; $0.settings.notesMode = .text }
        var incoming = source.settings
        incoming.notesMode = .split
        let deck = SyncedDeck(settings: try #require(incoming.syncedValues()), notes: [:], drawings: nil, lastOpened: Sample.time(1_000))
        let applied = deck.applied(to: source).settings
        #expect(applied.notesMode == .split && applied.timerEndTime == end)
        // A changed end time arrives in whole seconds; a missing one is removed.
        incoming.timerEndTime = Date(timeIntervalSince1970: 1_800_000_100.5)
        let changed = source.settings.replacingSynced(with: try #require(incoming.syncedValues()))
        #expect(changed.timerEndTime == Date(timeIntervalSince1970: 1_800_000_100))
        incoming.timerEndTime = nil
        #expect(source.settings.replacingSynced(with: try #require(incoming.syncedValues())).timerEndTime == nil)
    }

    // MARK: - The canonical form

    @Test func anEndTimeAndItsStoredWholeSecondAreEqual() throws {
        var open = DocumentSettings()
        open.timerEndTime = Date(timeIntervalSince1970: 1_800_000_000.875)
        let stored = try CompanionFileFormat.decode(CompanionFileFormat.encode(entry { $0.settings = open })).entry.settings
        #expect(stored.timerEndTime != open.timerEndTime)
        #expect(open.canonicalValues() == stored.canonicalValues())
        #expect(open.canonicalValues()?["timerEndTime"] == .integer(1_800_000_000))
    }

    @Test func twoEncodingsOfTheSameSettingsAreEqual() throws {
        let settings = DocumentSettingsKeysTests.everyField()
        let reloaded = try CompanionFileFormat.decode(CompanionFileFormat.encode(entry { $0.settings = settings })).entry.settings
        #expect(settings.syncedValues() == reloaded.syncedValues())
        #expect(settings.syncedValues() == settings.syncedValues())
        let decoder = JSONDecoder()
        let first = try decoder.decode(JSONValue.self, from: Data(#"{"a":1,"b":[true,null,"x"],"c":{"d":2.5}}"#.utf8))
        let second = try decoder.decode(JSONValue.self, from: Data(#"{"c":{"d":2.50},"b":[true,null,"x"],"a":1.0}"#.utf8))
        #expect(first == second)
        #expect(try decoder.decode(JSONValue.self, from: JSONEncoder().encode(first)) == first)
        #expect(String(decoding: try JSONEncoder().encode(JSONValue.integer(30)), as: UTF8.self) == "30")
        #expect(try decoder.decode(JSONValue.self, from: Data("1.0".utf8)) == .integer(1))
    }

    @Test func integersPassThroughExactly() throws {
        // 2^53 + 1: a Double cannot hold it.
        let big: Int64 = 9_007_199_254_740_993
        let payload = String(decoding: try laterPayload(), as: UTF8.self).replacingOccurrences(of: #""size":2"#, with: "\"size\":\(big)")
        let remote = try decoded(Data(payload.utf8))
        #expect(remote.passThrough.values["laterSetting"] == .object(["kind": .string("new"), "size": .integer(big)]))
        let sent = String(decoding: try remote.encoded(lineage: .replacing(nil)), as: UTF8.self)
        #expect(sent.contains("\"size\":\(big)"))
        // Integers and Bools of this version still read back.
        var settings = DocumentSettings()
        settings.timerDuration = 1_500
        settings.groupsBuildSteps = true
        let values = try #require(settings.syncedValues())
        #expect(values["timerDuration"] == .integer(1_500) && values["groupsBuildSteps"] == .bool(true))
        let back = DocumentSettings(canonicalValues: values)
        #expect(back.timerDuration == 1_500 && back.groupsBuildSteps == true)
    }

    // MARK: - What this version cannot hold

    /// A payload as a later version might write it: a setting this version does not know and a value
    /// it cannot read for one it knows, both with dates, besides a setting it holds.
    private func laterPayload() throws -> Data {
        var dates = SyncChangeDates()
        dates.settings["groupsBuildSteps"] = Sample.time(3)
        let record = Sample.record(SyncedDeck(groupsBuildSteps: true, notes: [0: Sample.note("a")], lastOpened: Sample.time(1)), dates)
        var json = try object(try record.encoded(lineage: SyncLineage(revision: "r1", ancestors: [])))
        var settings = try #require(json["settings"] as? [String: Any])
        settings["laterSetting"] = ["kind": "new", "size": 2]
        settings["notesMode"] = "hologram"
        json["settings"] = settings
        var changeDates = try #require(json["changeDates"] as? [String: Any])
        var settingDates = try #require(changeDates["settings"] as? [String: Any])
        settingDates["laterSetting"] = 5_000
        settingDates["notesMode"] = 6_000
        settingDates["laterRemoved"] = 7_000
        changeDates["settings"] = settingDates
        json["changeDates"] = changeDates
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    private var laterPassThrough: SyncPassThroughSettings {
        var passThrough = SyncPassThroughSettings()
        passThrough.values = ["laterSetting": .object(["kind": .string("new"), "size": .integer(2)]), "notesMode": .string("hologram")]
        passThrough.dates = [
            "laterSetting": SyncTimestamp(milliseconds: 5_000)!, "notesMode": SyncTimestamp(milliseconds: 6_000)!,
            "laterRemoved": SyncTimestamp(milliseconds: 7_000)!,
        ]
        return passThrough
    }

    @Test func whatThisVersionCannotHoldIsNeverInADeck() throws {
        let remote = try decoded(laterPayload())
        #expect(remote.passThrough == laterPassThrough)
        #expect(remote.content.settings == ["groupsBuildSteps": .bool(true)])
        #expect(remote.dates.settings == ["groupsBuildSteps": Sample.time(3)])
        #expect(remote.content.notesMode == nil)
        // Applied, it counts as not saved on this device.
        let applied = remote.content.applied(to: entry { $0.settings.notesMode = .text })
        #expect(applied.settings.notesMode == nil && applied.settings.groupsBuildSteps == true)
    }

    @Test func whatThisVersionCannotHoldSurvivesAMergeAndASend() throws {
        let remote = try decoded(laterPayload())
        let base = remote.withoutPassThrough()
        var dates = base.dates
        dates.notes[1] = Sample.time(9)
        let local = Sample.record(
            SyncedDeck(groupsBuildSteps: true, notes: [0: Sample.note("a"), 1: Sample.note("b")], lastOpened: Sample.time(1)), dates
        )
        let result = try Sample.merge(base: base, local: local, remote: remote)
        #expect(result.record.passThrough == laterPassThrough)
        #expect(result.local.passThrough.isEmpty && result.local.content.notesMode == nil)
        #expect(result.needsSend && !result.needsApply)
        let sent = try object(try result.record.encoded(lineage: .replacing(nil)))
        let settings = try #require(sent["settings"] as? [String: Any])
        #expect(settings["notesMode"] as? String == "hologram")
        #expect((settings["laterSetting"] as? [String: Any])?["kind"] as? String == "new")
        #expect(settings["groupsBuildSteps"] as? Bool == true)
        let settingDates = try #require((sent["changeDates"] as? [String: Any])?["settings"] as? [String: Int])
        #expect(settingDates == ["groupsBuildSteps": 3_000, "laterSetting": 5_000, "notesMode": 6_000, "laterRemoved": 7_000])
        // The other device decodes the same, and merging again changes nothing.
        let again = try decoded(try result.record.encoded(lineage: .replacing(nil)))
        #expect(again == result.record)
        let next = try Sample.merge(base: result.local, local: result.local, remote: again)
        #expect(!next.needsSend && !next.needsApply)
    }

    /// The merge of `laterPayload` (`"notesMode": "hologram"`, changed at 6 s) with a local side.
    private func mergedWithUnreadable(local mode: NotesMode?, changed: Int?, base baseMode: NotesMode?) throws -> SyncMerge.Result {
        let remote = try decoded(laterPayload())
        var dates = remote.dates
        dates.notesMode = changed.map(Sample.time)
        let local = Sample.record(
            SyncedDeck(notesMode: mode, groupsBuildSteps: true, notes: [0: Sample.note("a")], lastOpened: Sample.time(1)), dates
        )
        let base = Sample.record(
            SyncedDeck(notesMode: baseMode, groupsBuildSteps: true, notes: [0: Sample.note("a")], lastOpened: Sample.time(1)),
            remote.dates
        )
        return try Sample.merge(base: base, local: local, remote: remote)
    }

    // A value this version cannot read takes part in the merge with its own date.
    @Test func aValueThisVersionCannotReadMergesLikeAnyOther() throws {
        // Local unchanged: the unreadable value stays, this device's own value is removed, nothing is sent.
        let unchanged = try mergedWithUnreadable(local: .text, changed: 2, base: .text)
        #expect(unchanged.record.passThrough == laterPassThrough)
        #expect(unchanged.local.content.notesMode == nil && unchanged.needsApply && !unchanged.needsSend)

        // Local changed later than the unreadable value: the local value replaces it.
        let later = try mergedWithUnreadable(local: .split, changed: 9, base: .text)
        #expect(later.record.content.notesMode == .split && later.record.dates.notesMode == Sample.time(9))
        #expect(later.record.passThrough.values.keys.sorted() == ["laterSetting"])
        #expect(later.record.passThrough.dates.keys.sorted() == ["laterRemoved", "laterSetting"])
        let sent = try object(try later.record.encoded(lineage: .replacing(nil)))
        #expect((sent["settings"] as? [String: Any])?["notesMode"] as? String == "split")
        #expect(((sent["changeDates"] as? [String: Any])?["settings"] as? [String: Int])?["notesMode"] == 9_000)

        // Changed earlier: the unreadable value stays and the local value is removed.
        let earlier = try mergedWithUnreadable(local: .split, changed: 5, base: .text)
        #expect(earlier.record.passThrough == laterPassThrough)
        #expect(earlier.local.content.notesMode == nil && earlier.needsApply && !earlier.needsSend)
    }

    @Test func withoutABaseAnUnreadableValueMergesLikeAReadableOne() throws {
        let remote = try decoded(laterPayload())
        func local(_ mode: NotesMode?, opened: Int) -> SyncRecord {
            Sample.record(SyncedDeck(notesMode: mode, groupsBuildSteps: true, notes: [0: Sample.note("a")], lastOpened: Sample.time(opened)))
        }
        // Opened last here: the local value.
        let mine = try Sample.merge(base: nil, local: local(.split, opened: 5), remote: remote).record
        #expect(mine.content.notesMode == .split && mine.passThrough.values["notesMode"] == nil)
        // Opened last on the other device, or at the same time: the unreadable value stays.
        for opened in [0, 1] {
            let theirs = try Sample.merge(base: nil, local: local(.split, opened: opened), remote: remote)
            #expect(theirs.record.passThrough.values["notesMode"] == .string("hologram"), "\(opened)")
            #expect(theirs.local.content.notesMode == nil)
        }
        // No local value: the unreadable one stays.
        #expect(try Sample.merge(base: nil, local: local(nil, opened: 5), remote: remote).record.passThrough == laterPassThrough)
    }

    // An app update learns a setting: the base stored by the older version never held it, so the
    // remote's value is a change and is applied, not removed.
    @Test func aSettingLearnedByAnUpdateIsApplied() throws {
        var dates = SyncChangeDates()
        dates.timerMode = Sample.time(5)
        let remote = Sample.record(SyncedDeck(timerMode: .timer, notes: [0: Sample.note("a")], lastOpened: Sample.time(1)), dates)
        // What the older version stored: the record without the setting it passed through.
        let base = Sample.record(SyncedDeck(notes: [0: Sample.note("a")], lastOpened: Sample.time(1)))
        let local = base
        let result = try Sample.merge(base: base, local: local, remote: remote)
        #expect(result.local.content.timerMode == .timer && result.needsApply && !result.needsSend)

        // The copies stored on a device never hold what passed through.
        let later = try decoded(laterPayload())
        var link = SyncLink(name: "a")
        link.base = later
        link.local = later
        #expect(link.base?.passThrough.isEmpty == true && link.local?.passThrough.isEmpty == true)
        #expect(SyncSentRecord(record: later, lineage: .replacing(nil)).record.passThrough.isEmpty)
        #expect(SyncLink.Apply(base: later, local: later, expected: later.content).base?.passThrough.isEmpty == true)
        #expect(SyncRecord.decode(try link.base!.encoded()) == .record(later.withoutPassThrough()))
    }

    @Test func aKnownSettingThatTheRemoteRemovedIsRemoved() throws {
        let base = Sample.record(SyncedDeck(notesMode: .text, notes: [0: Sample.note("a")], lastOpened: Sample.time(1)))
        var dates = SyncChangeDates()
        dates.notesMode = Sample.time(5)
        let payload = try Sample.record(SyncedDeck(notes: [0: Sample.note("a")], lastOpened: Sample.time(1)), dates).encoded()
        let remote = try decoded(payload)
        #expect(remote.passThrough.isEmpty && remote.dates.notesMode == Sample.time(5))
        let result = try Sample.merge(base: base, local: base, remote: remote)
        #expect(result.local.content.notesMode == nil && result.needsApply)
        #expect(result.record.dates.notesMode == Sample.time(5))
    }

    // MARK: - Drawings

    @Test func everyStrokeToolSyncs() throws {
        for tool in StrokeTool.allCases {
            let stroke = DrawingStroke(color: .blue, points: [RelativePoint(x: 0.25, y: 0.5), RelativePoint(x: 0.75, y: 0.5)], tool: tool)
            let source = entry { $0.drawings = CompanionDrawings(pages: [0: PageDrawing(strokes: [stroke])]) }
            let deck = try #require(SyncedDeck(source, includingDrawings: true))
            let record = try decoded(try Sample.record(deck).encoded(lineage: .replacing(nil)))
            let applied = record.content.applied(to: entry())
            #expect(applied.drawings?.pages[0]?.strokes.first?.tool == tool, "\(tool)")
        }
    }
}
