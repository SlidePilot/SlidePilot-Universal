import Foundation
import Testing
@testable import SlidePilotCore

private typealias Sample = SyncSample

/// One test per row of the table in ADR 0025, "Merging".
@Suite("Sync merge (SYNC-02)") struct SyncMergeTests {
    /// A side with one value and the date it changed.
    private func side(_ mode: NotesMode?, changed: Int? = nil, opened: Int = 0) -> SyncRecord {
        var dates = SyncChangeDates()
        dates.notesMode = changed.map(Sample.time)
        return Sample.record(SyncedDeck(notesMode: mode, lastOpened: Sample.time(opened)), dates)
    }

    private func side(_ notes: SyncedPageNotes, changed: Int? = nil, opened: Int = 0) -> SyncRecord {
        var dates = SyncChangeDates()
        dates.notes[2] = changed.map(Sample.time)
        return Sample.record(SyncedDeck(notes: [2: notes], lastOpened: Sample.time(opened)), dates)
    }

    private func side(_ drawing: SyncedPageDrawing, changed: Int? = nil, opened: Int = 0) -> SyncRecord {
        var dates = SyncChangeDates()
        dates.backgrounds[2] = changed.map(Sample.time)
        return Sample.record(SyncedDeck(drawings: [2: drawing], lastOpened: Sample.time(opened)), dates)
    }

    private func side(_ background: CanvasBackground, strokes: [Int] = [1], changed: Int? = nil, opened: Int = 0) -> SyncRecord {
        side(SyncedPageDrawing(background: background, slideStrokes: Sample.strokes(strokes)), changed: changed, opened: opened)
    }

    private func side(strokes: [Int], opened: Int = 0) -> SyncRecord { side(.transparent, strokes: strokes, opened: opened) }

    private func merged(_ base: SyncRecord?, _ local: SyncRecord, _ remote: SyncRecord) throws -> SyncRecord {
        try Sample.merge(base: base, local: local, remote: remote).record
    }

    // MARK: - Settings

    @Test func settings() throws {
        let base = side(.text, changed: 1)
        #expect(try merged(base, side(.split, changed: 5), base) == side(.split, changed: 5))
        #expect(try merged(base, base, side(.split, changed: 5)) == side(.split, changed: 5))
        #expect(try merged(base, side(.split, changed: 6), side(.embedded, changed: 5)) == side(.split, changed: 6))
        #expect(try merged(base, side(.split, changed: 5), side(.embedded, changed: 6)) == side(.embedded, changed: 6))
        #expect(try merged(base, side(.split, changed: 5), side(.embedded, changed: 5)) == side(.embedded, changed: 5))
        #expect(try merged(base, side(.split, changed: 5), side(.embedded)) == side(.split, changed: 5))
        // The same change on both sides is no conflict.
        #expect(try merged(base, side(.split, changed: 6), side(.split, changed: 5)) == side(.split, changed: 6))
        // Removing a value is a change like any other.
        #expect(try merged(base, side(nil, changed: 5), base) == side(nil, changed: 5))
        // An older date does not matter when only one side changed.
        #expect(try merged(side(.text, changed: 9), side(.split, changed: 5), side(.text, changed: 9)).content.notesMode == .split)
    }

    @Test func settingsWithoutBase() throws {
        #expect(try merged(nil, side(.split, opened: 2), side(.text, opened: 1)).content.notesMode == .split)
        #expect(try merged(nil, side(.split, opened: 1), side(.text, opened: 2)).content.notesMode == .text)
        #expect(try merged(nil, side(.split, opened: 1), side(.text, opened: 1)).content.notesMode == .text)
        #expect(try merged(nil, side(nil, opened: 2), side(.text, opened: 1)).content.notesMode == .text)
        #expect(try merged(nil, side(.split, opened: 1), side(nil, opened: 2)).content.notesMode == .split)
        // Both changed with a date: the later change, whichever side was opened last.
        #expect(try merged(nil, side(.split, changed: 5, opened: 1), side(.text, changed: 4, opened: 2)).content.notesMode == .split)
        #expect(try merged(nil, side(.split, changed: 4, opened: 2), side(.text, changed: 5, opened: 1)).content.notesMode == .text)
        // A missing or an equal date: the side opened last.
        #expect(try merged(nil, side(.split, opened: 2), side(.text, changed: 5, opened: 1)).content.notesMode == .split)
        #expect(try merged(nil, side(.split, changed: 5, opened: 1), side(.text, changed: 5, opened: 2)).content.notesMode == .text)
        // A side without a value never wins, whatever its date.
        #expect(try merged(nil, side(nil, changed: 9, opened: 2), side(.text, changed: 1, opened: 1)).content.notesMode == .text)
    }

    @Test func eachSettingMergesOnItsOwn() throws {
        let opened = Sample.time(0)
        let base = Sample.record(SyncedDeck(notesMode: .text, notesPosition: .left, groupsBuildSteps: true, lastOpened: opened))
        let local = Sample.record(SyncedDeck(notesMode: .text, notesPosition: .right, groupsBuildSteps: true, lastOpened: opened))
        let remote = Sample.record(SyncedDeck(notesMode: .split, notesPosition: .left, groupsBuildSteps: false, lastOpened: opened))
        let content = try merged(base, local, remote).content
        #expect(content.notesMode == .split && content.notesPosition == .right && content.groupsBuildSteps == false)
    }

    // MARK: - Notes

    @Test func notes() throws {
        let base = side(Sample.note("a"), changed: 1)
        let (local, remote) = (side(Sample.note("b"), changed: 5), side(Sample.note("c"), changed: 6))
        #expect(try merged(base, local, base) == local)
        #expect(try merged(base, base, remote) == remote)
        // Both changed the text: both are kept, the later change first, with equal dates the record's.
        #expect(try merged(base, local, remote) == side(Sample.note("c|b"), changed: 6))
        #expect(try merged(base, side(Sample.note("b"), changed: 7), remote) == side(Sample.note("b|c"), changed: 7))
        #expect(try merged(base, side(Sample.note("b"), changed: 6), remote) == side(Sample.note("c|b"), changed: 6))
        // The text and the separate flag merge on their own.
        #expect(try merged(base, side(Sample.note("a", separate: true), changed: 7), remote) == side(Sample.note("c", separate: true), changed: 7))
        #expect(try merged(base, side(Sample.note("b"), changed: 7), side(Sample.note("a", separate: true), changed: 8)) == side(Sample.note("b", separate: true), changed: 8))
        // Removed notes are a change, but never win over a change of the other device.
        #expect(try merged(base, side(Sample.note(""), changed: 7), base).content.notes.isEmpty)
        #expect(try merged(base, side(Sample.note(""), changed: 5), remote) == remote)
        #expect(try merged(base, side(Sample.note(""), changed: 9), remote) == remote)
        #expect(try merged(base, local, side(Sample.note(""), changed: 9)) == local)
    }

    // SYNC-02, decision of 2026-12-22: two devices that change the notes of a page before they
    // sync both keep their text.
    @Test func bothTextsAreKeptAndTheOtherDeviceSendsNothing() throws {
        let base = side(Sample.note("a"), changed: 1)
        let (first, second) = (side(Sample.note("b"), changed: 5), side(Sample.note("c"), changed: 6))
        let uploaded = try Sample.merge(base: base, local: first, remote: second).record
        #expect(uploaded.content.notes[2] == Sample.note("c|b"))
        let other = try Sample.merge(base: second, local: second, remote: uploaded)
        #expect(other.record == uploaded && other.local == uploaded && !other.needsSend)
        // A third device that changed the page too joins its text without writing one twice.
        let third = side(Sample.note("d"), changed: 7)
        let all = try Sample.merge(base: base, local: third, remote: uploaded).record
        #expect(all.content.notes[2] == Sample.note("d|c|b"))
        for local in [first, second, third] {
            let again = try Sample.merge(base: local, local: local, remote: all)
            #expect(again.record == all && !again.needsSend)
        }
    }

    // A refused save: the device joins again with a record that already holds its text.
    @Test func joinedTextsMeetWithoutTextTwice() throws {
        let base = side(Sample.note("a"), changed: 1)
        let mine = side(Sample.note("c|b"), changed: 7)
        let server = side(Sample.note("b|a2"), changed: 6)
        let result = try merged(base, mine, server)
        #expect(result.content.notes[2] == Sample.note("c|b|a2"))
    }

    @Test func notesThatCannotBeJoinedWithABaseFail() {
        let base = side(Sample.note("a"), changed: 1)
        #expect(throws: SyncMergeError.notesNotJoined(page: 2)) {
            try SyncMerge.merge(base: base, local: side(Sample.note("b"), changed: 2), remote: side(Sample.note("c"), changed: 3)) { _, _ in nil }
        }
    }

    @Test func notesWithoutBase() throws {
        func text(_ local: SyncRecord, _ remote: SyncRecord) throws -> SyncedPageNotes? { try merged(nil, local, remote).content.notes[2] }
        #expect(try text(side(Sample.note("a")), side(Sample.note("a"))) == Sample.note("a"))
        #expect(try text(side(Sample.note("a")), side(Sample.note(""), opened: 1)) == Sample.note("a"))
        #expect(try text(side(Sample.note(""), opened: 1), side(Sample.note("b"))) == Sample.note("b"))
        #expect(try text(side(Sample.note("a"), opened: 1), side(Sample.note("b"))) == Sample.note("a|b"))
        #expect(try text(side(Sample.note("a")), side(Sample.note("b"), opened: 1)) == Sample.note("b|a"))
        #expect(try text(side(Sample.note("a")), side(Sample.note("b"))) == Sample.note("b|a"))
        #expect(try text(side(Sample.note("a", separate: true)), side(Sample.note("b"))) == Sample.note("b|a", separate: true))
        #expect(try text(side(Sample.note("a")), side(Sample.note("a", separate: true))) == Sample.note("a", separate: true))
        #expect(try text(side(Sample.note("", separate: true)), side(Sample.note("b"))) == Sample.note("b", separate: true))
        // Both texts dated: the later change first, whichever side was opened last.
        #expect(try text(side(Sample.note("a"), changed: 5), side(Sample.note("b"), changed: 4, opened: 1)) == Sample.note("a|b"))
        #expect(try text(side(Sample.note("a"), changed: 4, opened: 1), side(Sample.note("b"), changed: 5)) == Sample.note("b|a"))
    }

    // The base got lost after the upload, or the other device merges for the first time too.
    @Test func aRepeatedFirstMergeChangesNothing() throws {
        for (localOpened, remoteOpened) in [(1, 0), (0, 1), (0, 0)] {
            let mine = side(Sample.note("mine"), changed: 1, opened: localOpened)
            let theirs = side(Sample.note("theirs"), changed: 2, opened: remoteOpened)
            let first = try Sample.merge(base: nil, local: mine, remote: theirs).record
            // Both dated: the later change first, whichever side was opened last.
            #expect(first.content.notes[2] == Sample.note("theirs|mine"))
            for local in [mine, theirs] {
                let again = try Sample.merge(base: nil, local: local, remote: first)
                #expect(again.record == first && again.needsApply && !again.needsSend)
            }
        }
    }

    @Test func notesThatCannotBeJoinedFail() {
        for answer in [nil, Data()] {
            #expect(throws: SyncMergeError.notesNotJoined(page: 2)) {
                try SyncMerge.merge(base: nil, local: side(Sample.note("a")), remote: side(Sample.note("b"))) { _, _ in answer }
            }
        }
    }

    // A recompile with fewer pages: the notes do not depend on the page count.
    @Test func notesOfMissingPagesStay() throws {
        let notes = [0: Sample.note("a"), 40: Sample.note("z")]
        let base = Sample.record(SyncedDeck(notes: notes, lastOpened: Sample.time(0)), fingerprint: Sample.fingerprint("Forty.pdf"))
        let local = Sample.record(base.content, fingerprint: Sample.fingerprint("Three.pdf"))
        let remote = Sample.record(
            SyncedDeck(notes: [0: Sample.note("b"), 40: Sample.note("z")], lastOpened: Sample.time(0)), fingerprint: base.fingerprint
        )
        let result = try merged(base, local, remote)
        #expect(result.content.notes == [0: Sample.note("b"), 40: Sample.note("z")])
        #expect(result.fingerprint == local.fingerprint)
    }

    // MARK: - Drawings

    @Test func backgrounds() throws {
        let base = side(.transparent, changed: 1)
        let white = side(.white, changed: 5)
        #expect(try merged(base, white, base) == white)
        #expect(try merged(base, base, white) == white)
        let both = side(.white, changed: 1)
        // There are only two values, so changes on both sides are equal; the later date counts.
        #expect(try merged(both, side(.transparent, changed: 5), side(.transparent, changed: 6)) == side(.transparent, changed: 6))
    }

    @Test func backgroundsWithoutBase() throws {
        func background(_ local: SyncRecord, _ remote: SyncRecord) throws -> CanvasBackground? {
            try merged(nil, local, remote).content.drawings?[2]?.background
        }
        let empty = Sample.record(SyncedDeck(lastOpened: Sample.time(9)))
        #expect(try background(side(.white), empty) == .white)
        #expect(try background(empty, side(.white)) == .white)
        #expect(try background(side(.white, opened: 1), side(.transparent)) == .white)
        #expect(try background(side(.white), side(.transparent, opened: 1)) == .transparent)
        #expect(try background(side(.white), side(.transparent)) == .transparent)
        // Both dated: the later change, whichever side was opened last.
        #expect(try background(side(.white, changed: 5), side(.transparent, changed: 4, opened: 1)) == .white)
        #expect(try background(side(.white, changed: 4, opened: 1), side(.transparent, changed: 5)) == .transparent)
    }

    @Test func strokes() throws {
        func strokes(_ base: [Int]?, _ local: [Int], _ remote: [Int]) throws -> [SyncedStroke] {
            try merged(base.map { side(strokes: $0) }, side(strokes: local), side(strokes: remote)).content.drawings?[2]?.slideStrokes ?? []
        }
        #expect(try strokes([1, 2], [1, 2, 3], [1, 2]) == Sample.strokes([1, 2, 3]))
        #expect(try strokes([1, 2], [1, 2], [2]) == Sample.strokes([2]))
        // Added on both sides, removed on both sides.
        #expect(try strokes([1, 2, 3], [1, 2, 4], [2, 3, 5]) == Sample.strokes([2, 5, 4]))
        // Cleared on one side, added on the other.
        #expect(try strokes([1, 2], [], [1, 2, 3]) == Sample.strokes([3]))
        #expect(try strokes([1, 2], [1, 2, 3], []) == Sample.strokes([3]))
        // The same stroke came to both sides another way.
        #expect(try strokes([1], [1, 3], [1, 3, 4]) == Sample.strokes([1, 3, 4]))
        // Without a base.
        #expect(try strokes(nil, [1, 2], [3, 2]) == Sample.strokes([3, 2, 1]))
        #expect(try strokes(nil, [1, 2, 3], [1, 2, 3]) == Sample.strokes([1, 2, 3]))
        #expect(try strokes(nil, [1], []) == Sample.strokes([1]))
    }

    // Both devices drew on the canvas that is hidden on the other.
    @Test func canvasesMergeOnTheirOwn() throws {
        let base = side(SyncedPageDrawing(slideStrokes: Sample.strokes([1]), whiteStrokes: Sample.strokes([1])))
        let local = side(
            SyncedPageDrawing(background: .white, slideStrokes: Sample.strokes([1]), whiteStrokes: Sample.strokes([1, 2])), changed: 5
        )
        let remote = side(SyncedPageDrawing(slideStrokes: Sample.strokes([1, 3]), whiteStrokes: Sample.strokes([1])))
        let expected = SyncedPageDrawing(background: .white, slideStrokes: Sample.strokes([1, 3]), whiteStrokes: Sample.strokes([1, 2]))
        #expect(try merged(base, local, remote).content.drawings == [2: expected])
    }

    // DRAW-06: turning Save drawings off, editing, and turning it on again.
    @Test func saveDrawingsOffNeverDeletesDrawings() throws {
        let synced = side(.white, strokes: [1, 2], changed: 1)
        // Off: the device's own drawings are deleted, those of the record stay.
        let off = synced.withoutDrawings()
        let first = try Sample.merge(base: off, local: off, remote: synced)
        #expect(first.record == synced && first.local == off && !first.needsApply && !first.needsSend)

        // Another device draws, and this one writes notes.
        let remote = side(.white, strokes: [1, 2, 3], changed: 1)
        let content = SyncedDeck(notes: [0: Sample.note("a")], drawings: nil, lastOpened: Sample.time(0))
        let second = try Sample.merge(base: off, local: Sample.record(content), remote: remote)
        #expect(second.record.content.drawings == remote.content.drawings)
        #expect(second.record.dates.backgrounds == remote.dates.backgrounds)
        #expect(second.record.content.notes == content.notes)
        #expect(second.local.content == content && !second.needsApply && second.needsSend)

        // On again, without drawings or with a new one: the drawings come back.
        for new in [[], [4]] {
            let on = SyncedDeck(
                notes: content.notes, drawings: [2: SyncedPageDrawing(slideStrokes: Sample.strokes(new))], lastOpened: Sample.time(0)
            )
            let third = try Sample.merge(base: second.local, local: Sample.record(on), remote: second.record)
            #expect(third.record.content.drawings?[2]?.slideStrokes == Sample.strokes([1, 2, 3] + new))
            #expect(third.record.content.drawings?[2]?.background == .white)
            #expect(third.local == third.record && third.needsApply && third.needsSend == !new.isEmpty)
        }
    }

    // The record comes from a device with Save drawings off.
    @Test func aRecordWithoutDrawingsTakesTheLocalOnes() throws {
        let local = side(.white, strokes: [1], changed: 3)
        let remote = side(.transparent).withoutDrawings()
        for base in [nil, remote, local] {
            let result = try Sample.merge(base: base, local: local, remote: remote)
            #expect(result.record == local && !result.needsApply && result.needsSend)
        }
        let neither = try Sample.merge(base: nil, local: remote, remote: remote)
        #expect(neither.record.content.drawings == nil && !neither.needsSend)
    }

    // MARK: - Last opened and fingerprint

    @Test func theLaterOpenAlwaysCounts() throws {
        for base in [nil, side(.text, opened: 3)] {
            #expect(try merged(base, side(.text, opened: 5), side(.text, opened: 4)).content.lastOpened == Sample.time(5))
            #expect(try merged(base, side(.text, opened: 4), side(.text, opened: 5)).content.lastOpened == Sample.time(5))
            #expect(try merged(base, side(.text, opened: 1), side(.text, opened: 2)).content.lastOpened == Sample.time(2))
        }
    }

    @Test func fingerprints() throws {
        func side(_ name: String, _ modified: Int?) -> SyncRecord {
            Sample.record(
                SyncedDeck(lastOpened: Sample.time(0)), fingerprint: Sample.fingerprint(name), pdfModified: modified.map(Sample.time)
            )
        }
        let base = side("A", 5)
        // Only one side changed, also if its file is older.
        #expect(try merged(base, side("B", 1), base) == side("B", 1))
        #expect(try merged(base, base, side("B", nil)) == side("B", nil))
        for base in [base, nil] {
            #expect(try merged(base, side("B", 7), side("C", 6)) == side("B", 7))
            #expect(try merged(base, side("B", 6), side("C", 7)) == side("C", 7))
            #expect(try merged(base, side("B", 6), side("C", 6)) == side("C", 6))
            #expect(try merged(base, side("B", 6), side("C", nil)) == side("C", nil))
            #expect(try merged(base, side("B", nil), side("C", 6)) == side("C", 6))
        }
    }

    @Test func reportsWhatToDo() throws {
        let (old, new) = (side(.text, changed: 1), side(.split, changed: 2))
        let sending = try Sample.merge(base: old, local: new, remote: old)
        #expect(!sending.needsApply && sending.needsSend)
        let applying = try Sample.merge(base: old, local: old, remote: new)
        #expect(applying.needsApply && !applying.needsSend)
        let nothing = try Sample.merge(base: old, local: new, remote: new)
        #expect(!nothing.needsApply && !nothing.needsSend)
        // Only the date is newer: the record needs it to decide against a third device.
        let date = try Sample.merge(base: old, local: side(.split, changed: 3), remote: new)
        #expect(!date.needsApply && date.needsSend)
    }
}

@Suite("Sync merge properties (SYNC-02)") struct SyncMergePropertyTests {
    private static let runs = 2_000

    /// The strokes of a canvas of each page.
    private func strokes(_ record: SyncRecord?, _ page: Int, _ canvas: KeyPath<SyncedPageDrawing, [SyncedStroke]>) -> Set<SyncedStroke.Identity> {
        Set((record?.content.drawings?[page]?[keyPath: canvas] ?? []).map(\.identity))
    }

    @Test func aSideThatDidNotChangeNeverWins() throws {
        var random = SyncGenerator(state: 11)
        for _ in 0..<Self.runs {
            let base = random.record()
            let changed = random.edited(base)
            let sending = try Sample.merge(base: base, local: changed, remote: base)
            #expect(sending.record == changed && sending.local == changed)
            #expect(!sending.needsApply && sending.needsSend == (changed != base))
            let applying = try Sample.merge(base: base, local: base, remote: changed)
            #expect(applying.record == changed && applying.local == changed)
            #expect(applying.needsApply == (changed.content != base.content) && !applying.needsSend)
            for base in [base, nil] {
                let same = try Sample.merge(base: base, local: changed, remote: changed)
                #expect(same.record == changed && !same.needsApply && !same.needsSend)
            }
        }
    }

    @Test func devicesConverge() throws {
        var random = SyncGenerator(state: 12)
        var (conflicts, rounds) = (0, 0)
        for _ in 0..<Self.runs {
            let base = random.record()
            let (first, second) = (random.edited(base), random.edited(base))
            let merged = try Sample.merge(base: base, local: first, remote: second)
            conflicts += merged.record != first && merged.record != second ? 1 : 0
            let other = try Sample.merge(base: base, local: second, remote: merged.record)
            try Self.expectAgreement(merged.record, other: other, rounds: &rounds)
            for base in [merged.record, base, nil] {
                let again = try Sample.merge(base: base, local: merged.record, remote: merged.record)
                #expect(again.record == merged.record && !again.needsApply && !again.needsSend)
            }
        }
        #expect(conflicts > Self.runs / 4 && rounds < Self.runs / 50)
    }

    /// The second device merges the first one's result. Only when a join of notes gave back the
    /// text of the base does it send once more, and the first device then takes that.
    private static func expectAgreement(_ merged: SyncRecord, other: SyncMerge.Result, rounds: inout Int) throws {
        guard other.needsSend else {
            #expect(other.record == merged)
            return
        }
        rounds += 1
        let (mine, theirs) = (other.record.content, merged.content)
        #expect(mine.drawings == theirs.drawings && mine.notesMode == theirs.notesMode && mine.notesPosition == theirs.notesPosition)
        let back = try Sample.merge(base: merged, local: merged, remote: other.record)
        #expect(back.record == other.record && !back.needsSend)
    }

    // The engine commits the fetched record as the base and the result as the local side, and
    // builds the payload by merging that state again (ADR 0025): it must be the same record.
    @Test func mergingTheCommittedStateAgainGivesTheSameRecord() throws {
        var random = SyncGenerator(state: 17)
        for run in 0..<Self.runs {
            let original = random.record()
            let carriesDrawings = run % 3 != 0
            let remote = random.edited(original)
            var local = random.edited(original)
            if !carriesDrawings { local = local.withoutDrawings() }
            for base in [original, nil] {
                let base = carriesDrawings ? base : base?.withoutDrawings()
                let merged = try Sample.merge(base: base, local: local, remote: remote)
                let committedBase = carriesDrawings ? remote : remote.withoutDrawings()
                let again = try Sample.merge(base: committedBase, local: merged.local, remote: remote)
                #expect(again.record == merged.record)
                #expect(again.local == merged.local && !again.needsApply)
                #expect(again.needsSend == merged.needsSend)
            }
        }
    }

    // The device that merges first carries no drawings.
    @Test func devicesConvergeWithoutDrawingsOnOne() throws {
        var random = SyncGenerator(state: 13)
        var rounds = 0
        for _ in 0..<Self.runs {
            let base = random.record()
            let (first, second) = (random.edited(base).withoutDrawings(), random.edited(base))
            let merged = try Sample.merge(base: base.withoutDrawings(), local: first, remote: second)
            #expect(merged.record.content.drawings == second.content.drawings && merged.local == merged.record.withoutDrawings())
            let other = try Sample.merge(base: base, local: second, remote: merged.record)
            try Self.expectAgreement(merged.record, other: other, rounds: &rounds)
        }
        #expect(rounds < Self.runs / 50)
    }

    // Neither the second device nor a repeated first merge changes the first result, also with
    // joined notes and when both decks were opened in the same second.
    @Test func firstMergesConverge() throws {
        var random = SyncGenerator(state: 14)
        var (joined, joinedInTheSameSecond) = (0, 0)
        for _ in 0..<Self.runs {
            let (first, second) = (random.record(), random.record())
            let merged = try Sample.merge(base: nil, local: first, remote: second).record
            for local in [first, second] {
                let again = try Sample.merge(base: nil, local: local, remote: merged)
                #expect(again.record == merged && again.local == merged && !again.needsSend)
            }
            let hasJoinedNotes = merged.content.notes.contains { page, notes in
                ![first, second].contains { ($0.content.notes[page]?.text ?? Data()) == notes.text }
            }
            guard hasJoinedNotes else { continue }
            joined += 1
            joinedInTheSameSecond += first.content.lastOpened == second.content.lastOpened ? 1 : 0
        }
        #expect(joined > Self.runs / 4 && joinedInTheSameSecond > Self.runs / 20)
    }

    @Test func strokesAreNeitherLostNorBroughtBack() throws {
        var random = SyncGenerator(state: 15)
        for _ in 0..<Self.runs {
            let base = random.record()
            let (first, second) = (random.edited(base), random.edited(base))
            let one = try Sample.merge(base: base, local: first, remote: second).record
            let two = try Sample.merge(base: base, local: second, remote: first).record
            for page in 0..<4 {
                for canvas in [\SyncedPageDrawing.slideStrokes, \.whiteStrokes] {
                    let old = strokes(base, page, canvas)
                    let (a, b) = (strokes(first, page, canvas), strokes(second, page, canvas))
                    let result = strokes(one, page, canvas)
                    #expect(result == strokes(two, page, canvas))
                    #expect(result == old.intersection(a).intersection(b).union(a.subtracting(old)).union(b.subtracting(old)))
                }
            }
        }
    }

    @Test func aFirstMergeDropsNothing() throws {
        var random = SyncGenerator(state: 16)
        for _ in 0..<Self.runs {
            let (local, remote) = (random.record(), random.record())
            let result = try Sample.merge(base: nil, local: local, remote: remote).record
            for page in 0..<4 {
                for canvas in [\SyncedPageDrawing.slideStrokes, \.whiteStrokes] {
                    let list = result.content.drawings?[page]?[keyPath: canvas] ?? []
                    #expect(Set(list.map(\.identity)) == strokes(local, page, canvas).union(strokes(remote, page, canvas)))
                    #expect(Set(list.map(\.identity)).count == list.count)
                }
                for side in [local, remote] {
                    guard let notes = side.content.notes[page] else { continue }
                    let merged = try #require(result.content.notes[page])
                    // Joined by paragraph ("|" in the samples): each one stays.
                    let paragraphs = Set(merged.text.split(separator: UInt8(ascii: "|")).map { Data($0) })
                    #expect(notes.text.split(separator: UInt8(ascii: "|")).allSatisfy { paragraphs.contains(Data($0)) })
                    #expect(!notes.isSeparate || merged.isSeparate)
                }
            }
            for side in [local.content, remote.content] {
                #expect(side.notesMode == nil || result.content.notesMode != nil)
                #expect(side.notesPosition == nil || result.content.notesPosition != nil)
                #expect(side.groupsBuildSteps == nil || result.content.groupsBuildSteps != nil)
            }
        }
    }
}
