import Foundation
import Testing
@testable import SlidePilotCore

@Suite("Sync record (SYNC-02)") struct SyncRecordTests {
    private func sample() -> SyncRecord {
        var dates = SyncChangeDates()
        dates.notesMode = SyncTimestamp(milliseconds: 1_234)
        dates.notes = [0: SyncTimestamp(milliseconds: 2_001)!, 5: SyncTimestamp(milliseconds: 2_002)!]
        dates.backgrounds = [3: SyncTimestamp(milliseconds: 3_003)!]
        let content = SyncedDeck(
            notesMode: .text, groupsBuildSteps: true, notes: [0: SyncSample.note("a", separate: true)],
            drawings: [3: SyncedPageDrawing(background: .white, slideStrokes: SyncSample.strokes([1]), whiteStrokes: SyncSample.strokes([2]))],
            lastOpened: SyncSample.time(9)
        )
        let fingerprint = DeckFingerprint(unreadAt: DeckLocation(fileName: "Talk.pdf"), pageCount: 4)
        return SyncSample.record(content, dates, fingerprint: fingerprint, pdfModified: SyncTimestamp(milliseconds: 7_007))
    }

    // The shape is part of the iCloud record: if this test fails, existing records break.
    @Test func hasAFixedShape() throws {
        let json = """
        {"changeDates":{"backgrounds":[{"page":3,"time":3003}],"notes":[{"page":0,"time":2001},{"page":5,"time":2002}],"settings":{"notesMode":1234}},\
        "drawings":{"format":"relative-strokes","pages":[{"background":"white",\
        "hiddenStrokes":[{"color":[0.07,0.55,0.82,1],"points":[0.1,0.01,0.5,0.5]}],"page":3,\
        "strokes":[{"color":[0.07,0.55,0.82,1],"points":[0.1,0.02,0.5,0.5]}]}]},\
        "fingerprint":{"algorithm":1,"fileName":"Talk.pdf","isContentRead":false,"pageCount":4},\
        "formatVersion":1,"lastOpened":9000,"notes":[{"isSeparate":true,"page":0,"text":"YQ=="}],"pdfModified":7007,\
        "settings":{"groupsBuildSteps":true,"notesMode":"text"}}
        """
        #expect(String(decoding: try sample().encoded(), as: UTF8.self) == json)
        #expect(SyncRecord.decode(Data(json.utf8)) == .record(sample()))
    }

    @Test func roundTripsExactly() throws {
        var random = SyncGenerator(state: 3)
        for index in 0..<1_000 {
            let base = random.record()
            let record = index.isMultiple(of: 4) ? random.edited(base).withoutDrawings() : random.edited(base)
            #expect(SyncRecord.decode(try record.encoded()) == .record(record))
        }
    }

    @Test func roundTripsDatesInMilliseconds() throws {
        var random = SyncGenerator(state: 4)
        for _ in 0..<500 {
            let time = Date(timeIntervalSince1970: .random(in: 0...3_000_000_000, using: &random))
            let content = SyncedDeck(notesMode: .text, notes: [1: SyncSample.note("a")], lastOpened: SyncSample.time(1))
            let dates = SyncChangeDates().stamped(from: SyncedDeck(lastOpened: SyncSample.time(1)), to: content, at: time)
            let record = SyncSample.record(content, dates, pdfModified: SyncTimestamp(time))
            #expect(SyncRecord.decode(try record.encoded()) == .record(record))
        }
    }

    @Test func aLaterVersionIsKeptAsItIs() {
        let data = Data(#"{ "formatVersion": 2, "notes": "something else" }"#.utf8)
        #expect(SyncRecord.decode(data) == .laterVersion(2, data: data))
    }

    // The lineage is beside the record: equality and decoding of the record never see it.
    @Test func lineageRoundTripsBesideTheRecord() throws {
        let lineage = SyncLineage(revision: "r3", ancestors: ["r2", "r1"])
        let data = try sample().encoded(lineage: lineage)
        #expect(SyncRecord.decode(data) == .record(sample()))
        #expect(SyncRecord.lineage(of: data) == lineage)
        #expect(SyncRecord.lineage(of: try sample().encoded()) == nil)
        #expect(lineage.descends(from: "r1") && lineage.descends(from: "r3") && !lineage.descends(from: "r4"))
        let next = SyncLineage.replacing(lineage)
        #expect(next.ancestors == ["r3", "r2", "r1"])
        let long = SyncLineage(revision: "x", ancestors: (0..<100).map(String.init))
        #expect(SyncLineage.replacing(long).ancestors.count == SyncLineage.ancestorLimit)
        #expect(SyncLineage.replacing(nil).ancestors.isEmpty)
    }

    // ADR 0025, Deleting: the format version and the date, nothing else.
    @Test func deletionMarks() throws {
        let date = try #require(SyncTimestamp(milliseconds: 1_800_000_000_123))
        let lineage = SyncLineage(revision: "r2", ancestors: ["r1"])
        let data = try SyncRecord.deletionMark(deletedAt: date, lineage: lineage)
        #expect(String(decoding: data, as: UTF8.self) == #"{"ancestors":["r1"],"deleted":1800000000123,"formatVersion":1,"revision":"r2"}"#)
        #expect(SyncRecord.decode(data) == .deletionMark(deleted: date))
        #expect(SyncRecord.lineage(of: data) == lineage)
        #expect(SyncRecord.decode(Data(#"{"deleted":5,"formatVersion":1}"#.utf8)) == .deletionMark(deleted: SyncTimestamp(milliseconds: 5)!))
        // Anything more or less is no mark, so it never deletes.
        for text in [#"{"deleted":5,"formatVersion":1,"x":1}"#, #"{"formatVersion":1,"deleted":"5"}"#, #"{"deleted":5}"#] {
            #expect(SyncRecord.decode(Data(text.utf8)) != .deletionMark(deleted: SyncTimestamp(milliseconds: 5)!), "\(text)")
        }
        #expect(SyncRecord.decode(Data(#"{"deleted":5,"formatVersion":2}"#.utf8)) == .laterVersion(2, data: Data(#"{"deleted":5,"formatVersion":2}"#.utf8)))
    }

    /// The JSON of the sample with `old` replaced.
    private func json(_ old: String, _ new: String) throws -> Data {
        let json = String(decoding: try sample().encoded(), as: UTF8.self)
        #expect(json.contains(old))
        return Data(json.replacingOccurrences(of: old, with: new).utf8)
    }

    @Test func ignoresUnknownFields() throws {
        let data = try json(#""formatVersion":1"#, #""formatVersion":1,"new":{"a":[1]}"#)
        #expect(SyncRecord.decode(data) == .record(sample()))
    }

    @Test func damagedRecordsAreReported() throws {
        for text in ["", "null", "[]", "{}", "not JSON", #"{"formatVersion":1}"#, #"{"formatVersion":"1"}"#, #"{"formatVersion":1.5}"#] {
            #expect(SyncRecord.decode(Data(text.utf8)) == .damaged, "\(text)")
        }
        let changes = [
            (#""formatVersion":1"#, #""formatVersion":0"#),
            (#""formatVersion":1"#, #""formatVersion":-3"#),
            (#""page":5"#, #""page":-5"#),
            (#""page":5"#, #""page":0"#),
            (#""page":5"#, #""page":9223372036854775807"#),
            (#""page":5"#, #""page":1e30"#),
            (#""page":3,"strokes""#, #""page":100000,"strokes""#),
            (#""isSeparate":true,"page":0"#, #""isSeparate":true,"page":-1"#),
            (#""isSeparate":true,"page":0"#, #""isSeparate":true,"page":100000"#),
            (#""time":2001"#, #""time":9223372036854775807"#),
            (#""time":2001"#, #""time":-9223372036854775808"#),
            (#""lastOpened":9000"#, #""lastOpened":100000000000001"#),
            (#""text":"YQ==""#, #""text":"?""#),
            ("0.02", "1e300"),
            ("0.02", "1e999"),
            ("0.02,", ""),
            ("0.07,", ""),
            // An unknown setting value passes through instead (`SyncSettingsTests`); a broken date does not.
            (#""settings":{"notesMode":1234}"#, #""settings":{"notesMode":"1234"}"#),
            (#""settings":{"notesMode":1234}"#, #""settings":{"notesMode":9223372036854775807}"#),
            (#""settings":{"groupsBuildSteps""#, #""settings":["groupsBuildSteps""#),
            (#""background":"white""#, #""background":"black""#),
            ("relative-strokes", "other"),
        ]
        for (old, new) in changes {
            #expect(SyncRecord.decode(try json(old, new)) == .damaged, "\(new)")
        }
    }

    @Test func noBytesTrap() throws {
        var random = SyncGenerator(state: 5)
        let data = try random.record().encoded()
        for _ in 0..<3_000 {
            var damaged = data
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                damaged[Int.random(in: damaged.indices, using: &random)] = Data("0123456789-e.,:{}[]\"".utf8).randomElement(using: &random)!
            }
            if Bool.random(using: &random) { damaged = damaged.prefix(Int.random(in: 0...damaged.count, using: &random)) }
            // What still decodes is a valid record.
            if case .record(let record) = SyncRecord.decode(damaged) {
                #expect(SyncRecord.decode(try record.encoded()) == .record(record))
            }
        }
    }
}
