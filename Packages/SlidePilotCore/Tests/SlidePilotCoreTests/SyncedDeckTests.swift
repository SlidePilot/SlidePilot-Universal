import Foundation
import Testing
@testable import SlidePilotCore

@Suite("Synced deck content (SYNC-02)") struct SyncedDeckTests {
    /// Every field set, with strokes as an open document holds them.
    private func entry() -> CompanionEntry {
        var settings = DocumentSettings(
            layout: PresenterLayout(arrangement: .single), isNavigatorDisplayed: true, declinedLegacyNotes: true,
            isPointerDisplayed: true, pointerAppearance: .cursor
        )
        settings.notesMode = .text
        settings.notesPosition = .left
        settings.groupsBuildSteps = false
        settings.timerMode = .timer
        settings.timerDuration = 1_200
        settings.timerEndTime = Date(timeIntervalSince1970: 1_000_500.25)
        return CompanionEntry(
            pdf: PDFReference(bookmark: Data([1, 2]), fileName: "Talk.pdf", pageCount: 3, documentIdentifier: 7),
            lastOpened: Date(timeIntervalSince1970: 1_000_000.75),
            settings: settings,
            notes: CompanionNotes(format: .rtf, pages: [SyncSample.text("a"), Data(), SyncSample.text("c")], separatePages: [1, 6]),
            drawings: CompanionDrawings(pages: [
                0: PageDrawing(strokes: [line(1.0 / 3)], background: .white, hiddenStrokes: [line(2.0 / 3)]),
                2: PageDrawing(strokes: [line(1.0 / 7), line(-1.0 / 7)]),
            ]),
            declinedOrphans: [UUID()]
        )
    }

    private func line(_ value: Double) -> DrawingStroke {
        DrawingStroke(color: .magenta, points: [RelativePoint(x: value, y: 1 - value), RelativePoint(x: value * value, y: 0)])
    }

    private func stroke(_ value: Double) throws -> SyncedStroke { try #require(SyncedStroke(line(value))) }

    private func synced(_ entry: CompanionEntry) throws -> SyncedDeck {
        try #require(SyncedDeck(entry, includingDrawings: true))
    }

    private func reloaded(_ entry: CompanionEntry) throws -> CompanionEntry {
        try CompanionFileFormat.decode(CompanionFileFormat.encode(entry)).entry
    }

    @Test func holdsWhatSyncs() throws {
        let deck = try synced(entry())
        #expect(deck.notesMode == .text && deck.notesPosition == .left && deck.groupsBuildSteps == false)
        #expect(deck.timerMode == .timer && deck.timerDuration == 1_200)
        #expect(deck.documentSettings.declinedLegacyNotes == true && deck.documentSettings.pointerAppearance == .cursor)
        // The settings that stay on this device are not part of it.
        #expect(deck.documentSettings.layout == nil && deck.documentSettings.isNavigatorDisplayed == nil)
        #expect(deck.documentSettings.timerEndTime == nil)
        #expect(deck.notes == [
            0: SyncSample.note("a"), 1: SyncSample.note("", separate: true), 2: SyncSample.note("c"), 6: SyncSample.note("", separate: true),
        ])
        let drawings = try #require(deck.drawings)
        #expect(drawings[0]?.background == .white)
        #expect(drawings[0]?.whiteStrokes == [try stroke(1.0 / 3)])
        #expect(drawings[0]?.slideStrokes == [try stroke(2.0 / 3)])
        #expect(drawings[0]?.whiteStrokes.first?.points == [33_333, 66_667, 11_111, 0])
        #expect(drawings[0]?.whiteStrokes.first?.color == [7_200, 1_800, 4_500, 10_000])
        #expect(drawings.keys.sorted() == [0, 2])
    }

    @Test func isTheSameAfterTheCompanionFile() throws {
        var random = SyncGenerator(state: 1)
        for _ in 0..<500 {
            var entry = entry()
            entry.lastOpened = Date(timeIntervalSince1970: .random(in: 0...2_000_000_000, using: &random))
            func value() -> Double { .random(in: -0.2...1.2, using: &random) }
            let strokes = (0..<5).map { _ in
                DrawingStroke(
                    color: StrokeColor(red: value(), green: value(), blue: value(), alpha: value()),
                    points: (0..<10).map { _ in RelativePoint(x: value(), y: value()) }
                )
            }
            entry.drawings = CompanionDrawings(pages: [1: PageDrawing(strokes: strokes)])
            let stored = try reloaded(entry)
            #expect(stored.drawings != entry.drawings)
            #expect(try synced(entry) == synced(stored))
        }
        for seconds in [0.9996, 0.999_999_9, -5.5, Date.distantPast.timeIntervalSince1970] {
            var entry = entry()
            entry.lastOpened = Date(timeIntervalSince1970: seconds)
            #expect(try synced(entry) == synced(reloaded(entry)))
        }
    }

    @Test func pagesWithoutContentAreAbsent() throws {
        var entry = entry()
        entry.notes = CompanionNotes(format: .rtf, pages: [Data(), Data()])
        entry.drawings = nil
        let deck = try synced(entry)
        #expect(deck.notes.isEmpty && deck.drawings == [:] && !deck.hasNotesOrDrawings)
        entry.notes = nil
        #expect(SyncedDeck(entry, includingDrawings: true) == deck)
        #expect(SyncedDeck(entry, includingDrawings: false)?.drawings == .none)
    }

    @Test func knowsWhetherThereAreNotesOrDrawings() throws {
        func has(_ change: (inout CompanionEntry) -> Void) throws -> Bool {
            var entry = entry()
            change(&entry)
            let result = try synced(entry).hasNotesOrDrawings
            #expect(result == entry.holdsUserContent)
            return result
        }
        #expect(try has { _ in })
        #expect(try has { $0.notes = nil })
        #expect(try has { $0.drawings = nil })
        #expect(try !has { $0.notes = CompanionNotes(format: .rtf, pages: [], separatePages: [1]); $0.drawings = nil })
        #expect(try has { $0.notes = nil; $0.drawings = CompanionDrawings(pages: [0: PageDrawing(background: .white)]) })
    }

    // What the canonical form cannot hold must not sync, or it would be lost.
    @Test func otherDataGivesNoContentAndStaysUntouched() {
        let changes: [(inout CompanionEntry) -> Void] = [
            { $0.notes = CompanionNotes(format: .init(rawValue: "future"), pages: [Data([1])]) },
            { $0.notes?.separatePages = [-1] },
            { $0.notes?.separatePages = [Int.max] },
            { $0.drawings?.pages[-1] = PageDrawing(background: .white) },
            { $0.drawings?.pages[1] = PageDrawing(strokes: [DrawingStroke(color: .black, points: [RelativePoint(x: .nan, y: 0)])]) },
            { $0.drawings?.pages[1] = PageDrawing(strokes: [DrawingStroke(color: .black, points: [RelativePoint(x: 0, y: .infinity)])]) },
            { $0.drawings?.pages[1] = PageDrawing(strokes: [DrawingStroke(color: .black, points: [RelativePoint(x: 1e300, y: 0)])]) },
        ]
        let other = SyncedDeck(notes: [0: SyncSample.note("x")], lastOpened: SyncSample.time(5))
        for change in changes {
            var entry = entry()
            change(&entry)
            #expect(SyncedDeck(entry, includingDrawings: true) == nil)
            // Not compared directly, as NaN differs from itself.
            #expect(other.applied(to: entry).lastOpened == entry.lastOpened)
            #expect(other.applied(to: entry).notes == entry.notes)
        }
    }

    // MARK: - Writing back

    @Test func writingBackChangesOnlyWhatSyncs() throws {
        let entry = entry()
        let deck = SyncedDeck(
            notesMode: .split, notes: [1: SyncSample.note("new", separate: true)],
            drawings: [4: SyncedPageDrawing(background: .white, slideStrokes: SyncSample.strokes([1]), whiteStrokes: SyncSample.strokes([2]))],
            lastOpened: SyncSample.time(2_000_000)
        )
        let result = deck.applied(to: entry)
        #expect(SyncedDeck(result, includingDrawings: true) == deck)
        #expect(result.settings.notesMode == .split && result.settings.notesPosition == nil && result.settings.groupsBuildSteps == nil)
        #expect(result.settings.timerMode == nil && result.settings.declinedLegacyNotes == nil)
        // The settings that stay on this device are untouched, also an end time with fractions.
        #expect(result.settings.layout == entry.settings.layout && result.settings.isNavigatorDisplayed == true)
        #expect(result.settings.timerEndTime == entry.settings.timerEndTime)
        #expect(result.notes?.pages == [Data(), SyncSample.text("new"), Data()] && result.notes?.separatePages == [1])
        #expect(result.drawings?.pages[4]?.strokes == [SyncSample.stroke(2).drawingStroke])

        // Everything else is the same: with the synced fields put back, the entry is the old one.
        var restored = result
        restored.settings = result.settings.replacingSynced(with: try #require(entry.settings.syncedValues()))
        restored.notes = entry.notes
        restored.drawings = entry.drawings
        restored.lastOpened = entry.lastOpened
        #expect(restored == entry)
    }

    @Test func writingBackTheSameContentChangesNothing() throws {
        let entry = entry()
        #expect(try synced(entry).applied(to: entry) == entry)
        #expect(try synced(reloaded(entry)).applied(to: entry) == entry)
    }

    @Test func unchangedPagesKeepTheirUnroundedStrokes() throws {
        let entry = entry()
        let deck = try synced(entry)
        var drawings = try #require(deck.drawings)
        drawings[0] = SyncedPageDrawing(slideStrokes: SyncSample.strokes([1]))
        let result = SyncedDeck(drawings: drawings, lastOpened: deck.lastOpened).applied(to: entry)
        #expect(result.drawings?.pages[2] == entry.drawings?.pages[2])
        #expect(result.drawings?.pages[0] == PageDrawing(strokes: [SyncSample.stroke(1).drawingStroke]))
    }

    @Test func withoutDrawingsTheEntryKeepsItsOwn() throws {
        let entry = entry()
        let result = SyncedDeck(drawings: nil, lastOpened: SyncSample.time(9)).applied(to: entry)
        #expect(result.drawings == entry.drawings)
        #expect(SyncedDeck(drawings: [:], lastOpened: SyncSample.time(9)).applied(to: entry).drawings == nil)
    }

    // MARK: - Strokes

    @Test func aStrokeIsIdentifiedByItsStoredValues() throws {
        func identity(_ stroke: DrawingStroke) throws -> SyncedStroke.Identity { try #require(SyncedStroke(stroke)).identity }
        let first = line(1.0 / 3)
        var rounded = first
        rounded.points[0].x = 0.33333
        #expect(try identity(first) == identity(rounded))
        var moved = first
        moved.points[0].x += 0.00002
        var recolored = first
        recolored.color.alpha = 0.5
        var longer = first
        longer.points.append(RelativePoint(x: 0, y: 0))
        let identities = try Set([first, moved, recolored, longer].map(identity))
        #expect(identities.count == 4)
        // The same on every device: SHA-256 of 0, 0, 0 and 10000 as 64-bit little-endian integers.
        #expect(
            try identity(DrawingStroke(color: .black)).digest.map { String(format: "%02x", $0) }.joined()
                == "514dd7b6665c91585e13596a12e336a9d34aca98a5ce3f8e3fc43e3cfbb75d1e"
        )
    }

    @Test func aCanvasHoldsAStrokeOnce() {
        let drawing = SyncedPageDrawing(slideStrokes: SyncSample.strokes([1, 2, 1, 3, 2]), whiteStrokes: SyncSample.strokes([1]))
        #expect(drawing.slideStrokes == SyncSample.strokes([1, 2, 3]))
        #expect(drawing.whiteStrokes == SyncSample.strokes([1]))
    }

    // MARK: - Change dates

    @Test func stampsOnlyWhatChanged() {
        let old = SyncedDeck(
            notesMode: .text, notesPosition: .left, notes: [0: SyncSample.note("a"), 1: SyncSample.note("b"), 2: SyncSample.note("c")],
            drawings: [0: SyncedPageDrawing(slideStrokes: SyncSample.strokes([1])), 1: SyncedPageDrawing(background: .white)],
            lastOpened: SyncSample.time(0)
        )
        let new = SyncedDeck(
            notesMode: .text, notesPosition: nil, groupsBuildSteps: true, notes: [0: SyncSample.note("a"), 1: SyncSample.note("b", separate: true)],
            drawings: [0: SyncedPageDrawing(slideStrokes: SyncSample.strokes([2])), 2: SyncedPageDrawing(background: .white)],
            lastOpened: SyncSample.time(0)
        )
        let first = SyncChangeDates().stamped(from: SyncedDeck(lastOpened: SyncSample.time(0)), to: old, at: SyncSample.time(1).date)
        let second = first.stamped(from: old, to: new, at: SyncSample.time(2).date)
        let (one, two) = (SyncSample.time(1), SyncSample.time(2))
        #expect(second.notesMode == one && second.notesPosition == two && second.groupsBuildSteps == two)
        #expect(second.notes == [0: one, 1: two, 2: two])
        #expect(second.backgrounds == [1: two, 2: two])
        #expect(second.stamped(from: new, to: new, at: SyncSample.time(3).date) == second)
        #expect(second.stamped(from: new, to: new.withoutDrawings(), at: SyncSample.time(3).date).backgrounds.isEmpty)
    }

    /// A change after a version dated in this device's future (another device's clock is ahead)
    /// is dated just after it, not before it.
    @Test func aChangeIsNeverDatedBeforeTheVersionItReplaces() {
        let old = SyncedDeck(notes: [0: SyncSample.note("a")], lastOpened: SyncSample.time(0))
        let new = SyncedDeck(notes: [0: SyncSample.note("b")], lastOpened: SyncSample.time(0))
        let ahead = SyncChangeDates().stamped(from: SyncedDeck(lastOpened: SyncSample.time(0)), to: old, at: SyncSample.time(100).date)
        let next = ahead.stamped(from: old, to: new, at: SyncSample.time(50).date)
        #expect(next.notes[0]?.milliseconds == SyncSample.time(100).milliseconds + 1)
        let later = ahead.stamped(from: old, to: new, at: SyncSample.time(200).date)
        #expect(later.notes[0] == SyncSample.time(200))
    }

    @Test func timesAreWholeMillisecondsAndNeverTrap() {
        var random = SyncGenerator(state: 2)
        for _ in 0..<2_000 {
            let time = SyncTimestamp(Date(timeIntervalSince1970: .random(in: -3_000_000_000...3_000_000_000, using: &random)))
            #expect(SyncTimestamp(time.date) == time)
        }
        for seconds in [Double.nan, .infinity, -.infinity, 1e300] {
            _ = SyncTimestamp(Date(timeIntervalSince1970: seconds))
            _ = SyncTimestamp(wholeSecondsOf: Date(timeIntervalSince1970: seconds))
        }
        let missing: SyncTimestamp? = nil
        #expect(!missing.isLater(than: nil) && !missing.isLater(than: SyncSample.time(-1)))
        #expect(Optional(SyncSample.time(-1)).isLater(than: nil))
    }

    // #300: a highlighter stroke is synced as a fully transparent color, like in the companion file.
    @Test func highlighterStrokesKeepTheirTool() throws {
        let points = [RelativePoint(x: 0.1, y: 0.2), RelativePoint(x: 0.3, y: 0.4)]
        let highlight = DrawingStroke(ink: .highlighter, points: points)
        let synced = try #require(SyncedStroke(highlight))
        #expect(synced.color.last == 0)
        #expect(synced.drawingStroke == highlight)
        let pen = DrawingStroke(color: .blue, points: points)
        #expect(try #require(SyncedStroke(pen)).drawingStroke == pen)
    }
}
