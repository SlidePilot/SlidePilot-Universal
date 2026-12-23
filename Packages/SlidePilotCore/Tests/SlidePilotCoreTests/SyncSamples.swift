import Foundation
@testable import SlidePilotCore

/// Sync records for the tests of SYNC-02: readable ones and random ones.
enum SyncSample {
    static func time(_ seconds: Int) -> SyncTimestamp { SyncTimestamp(Date(timeIntervalSince1970: Double(seconds))) }

    static func text(_ string: String) -> Data { Data(string.utf8) }

    static func note(_ string: String, separate: Bool = false) -> SyncedPageNotes {
        SyncedPageNotes(text: text(string), isSeparate: separate)
    }

    /// Another stroke for each number.
    static func stroke(_ number: Int) -> SyncedStroke {
        SyncedStroke(DrawingStroke(color: .blue, points: [RelativePoint(x: 0.1, y: Double(number) / 100), RelativePoint(x: 0.5, y: 0.5)]))!
    }

    static func strokes(_ numbers: [Int]) -> [SyncedStroke] { numbers.map(stroke) }

    /// The fingerprint of a PDF read from a file of this name: decks of different names differ in
    /// their text too, decks of the same name are identical.
    static func fingerprint(_ name: String = "Talk.pdf", contentOf content: String? = nil) -> DeckFingerprint {
        let content = content ?? name
        return DeckFingerprint(
            location: DeckLocation(fileName: name), title: nil, fileHash: content, pageTexts: ["One \(content)", "Two \(content)", "Three \(content)"]
        )
    }

    static func record(
        _ content: SyncedDeck, _ dates: SyncChangeDates = SyncChangeDates(), fingerprint: DeckFingerprint = fingerprint(),
        pdfModified: SyncTimestamp? = nil
    ) -> SyncRecord {
        SyncRecord(fingerprint: fingerprint, pdfModified: pdfModified, content: content, dates: dates)
    }

    /// Stands in for the join of RTF, with "|" between the paragraphs (`SyncMerge.JoinNotes`).
    static func join(_ first: Data, _ second: Data) -> Data? {
        func paragraphs(_ note: Data) -> [Data] { note.split(separator: UInt8(ascii: "|")).map { Data($0) } }
        let (firstParagraphs, secondParagraphs) = (paragraphs(first), paragraphs(second))
        if secondParagraphs.allSatisfy(firstParagraphs.contains) { return first }
        if firstParagraphs.allSatisfy(secondParagraphs.contains) { return second }
        return Data(([first] + secondParagraphs.filter { !firstParagraphs.contains($0) }).joined(separator: text("|")))
    }

    static func merge(base: SyncRecord?, local: SyncRecord, remote: SyncRecord) throws -> SyncMerge.Result {
        try SyncMerge.merge(base: base, local: local, remote: remote, joiningNotes: join)
    }
}

/// The same numbers in every run (SplitMix64), so that a failure can be repeated. Draws from few
/// values, so that equal values, equal dates and every combination of changes occur.
struct SyncGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    private mutating func chance(_ oneIn: Int) -> Bool { Int.random(in: 0..<oneIn, using: &self) == 0 }
    private mutating func pick<Value>(_ values: [Value]) -> Value { values.randomElement(using: &self)! }

    mutating func strokes() -> [SyncedStroke] {
        SyncSample.strokes(Array((0..<7).shuffled(using: &self).prefix(Int.random(in: 0...4, using: &self))))
    }

    private mutating func edited(_ strokes: [SyncedStroke]) -> [SyncedStroke] {
        let kept = strokes.filter { _ in !chance(4) }
        // `SyncedPageDrawing` drops those that are there already.
        return chance(2) ? kept + self.strokes().prefix(2) : kept
    }

    private mutating func notes() -> SyncedPageNotes {
        SyncSample.note(pick(["", "", "a", "b", "c", "dd", "a|b", "b|a", "b|c"]), separate: chance(4))
    }

    private mutating func drawing() -> SyncedPageDrawing {
        SyncedPageDrawing(background: pick([.transparent, .transparent, .white]), slideStrokes: strokes(), whiteStrokes: strokes())
    }

    private mutating func fingerprint() -> DeckFingerprint { SyncSample.fingerprint(pick(["A.pdf", "B.pdf", "C.pdf"])) }
    private mutating func modified() -> SyncTimestamp? { chance(4) ? nil : SyncSample.time(Int.random(in: 100...103, using: &self)) }

    mutating func record() -> SyncRecord {
        var notes: [Int: SyncedPageNotes] = [:]
        var drawings: [Int: SyncedPageDrawing] = [:]
        for page in 0..<4 {
            notes[page] = self.notes()
            if !chance(3) { drawings[page] = drawing() }
        }
        let content = SyncedDeck(
            notesMode: pick([nil, .text, .split]), notesPosition: pick([nil, .left, .right]), groupsBuildSteps: pick([nil, true, false]),
            timerMode: pick([nil, .stopwatch, .timer]), timerDuration: pick([nil, 60, 1_800]),
            notes: notes, drawings: drawings, lastOpened: SyncSample.time(Int.random(in: 1_000...1_003, using: &self))
        )
        let empty = SyncedDeck(lastOpened: content.lastOpened)
        // Often without dates, as for data from before sync.
        let dates = chance(3) ? SyncChangeDates() : SyncChangeDates().stamped(from: empty, to: content, at: SyncSample.time(10).date)
        return SyncSample.record(content, dates, fingerprint: fingerprint(), pdfModified: modified())
    }

    /// The record after some edits on one device, each with a date of its own.
    mutating func edited(_ original: SyncRecord) -> SyncRecord {
        var record = original
        for _ in 0..<Int.random(in: 0...4, using: &self) {
            let old = record.content
            var (notes, drawings) = (old.notes, old.drawings ?? [:])
            let page = Int.random(in: 0..<4, using: &self)
            if chance(2) { notes[page] = self.notes() }
            if chance(2) {
                let drawing = drawings[page] ?? SyncedPageDrawing()
                drawings[page] = SyncedPageDrawing(
                    background: chance(3) ? pick([.transparent, .white]) : drawing.background,
                    slideStrokes: edited(drawing.slideStrokes), whiteStrokes: edited(drawing.whiteStrokes)
                )
            }
            let content = SyncedDeck(
                notesMode: chance(3) ? pick([nil, .text, .split]) : old.notesMode,
                notesPosition: chance(3) ? pick([nil, .left, .right]) : old.notesPosition,
                groupsBuildSteps: chance(3) ? pick([nil, true, false]) : old.groupsBuildSteps,
                timerMode: chance(3) ? pick([nil, .stopwatch, .timer]) : old.timerMode,
                timerDuration: chance(3) ? pick([nil, 60, 1_800]) : old.timerDuration,
                notes: notes, drawings: drawings,
                lastOpened: SyncSample.time(old.lastOpened.milliseconds / 1000 + Int.random(in: 0...1, using: &self))
            )
            let time = SyncSample.time(Int.random(in: 20...22, using: &self)).date
            let newFingerprint = chance(4) ? fingerprint() : record.fingerprint
            record = SyncSample.record(
                content, record.dates.stamped(from: old, to: content, at: time), fingerprint: newFingerprint,
                pdfModified: newFingerprint == record.fingerprint ? record.pdfModified : modified()
            )
        }
        // The same fingerprint as before is no change, so its file date is not a new one either.
        guard record.fingerprint == original.fingerprint else { return record }
        return SyncSample.record(record.content, record.dates, fingerprint: original.fingerprint, pdfModified: original.pdfModified)
    }
}
