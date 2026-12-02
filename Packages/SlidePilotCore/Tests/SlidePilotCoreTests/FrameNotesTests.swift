import Foundation
import Testing
@testable import SlidePilotCore

/// Shared notes of a frame's build steps (NOTES-14). Pages 1 to 3 are one frame.
struct FrameNotesTests {
    private static let frames = DeckFrames(pageCount: 5) { $0 == 2 || $0 == 3 }

    private static func data(_ text: String) -> Data { Data(text.utf8) }

    private static func notes(_ pages: [String], separate: Set<Int> = []) -> FrameNotes {
        FrameNotes(
            CompanionNotes(format: .rtf, pages: pages.map(data), separatePages: separate), frames: frames
        )
    }

    private static func shown(_ notes: FrameNotes) -> [String] {
        (0..<5).map { String(decoding: notes.note(forPage: $0), as: UTF8.self) }
    }

    private static func stored(_ notes: FrameNotes) -> [String] {
        notes.notes.pages.map { String(decoding: $0, as: UTF8.self) }
    }

    @Test(arguments: [["t", "A"], ["t", "", "A"], ["t", "", "", "A", ""], ["t", "A", "A", "A"], ["t", "A", "", "A"]])
    func oneNoteBelongsToTheWholeFrame(pages: [String]) {
        let notes = Self.notes(pages)
        #expect(Self.shown(notes) == ["t", "A", "A", "A", ""])
        #expect(notes.isShared(at: 2))
        // Nothing is written until the note is edited.
        #expect(Self.stored(notes) == pages)
    }

    @Test func anEditIsStoredOnEveryPageOfTheFrame() {
        var notes = Self.notes(["t", "", "A"])
        notes.setNote(Self.data("B"), forPage: 3)
        #expect(Self.stored(notes) == ["t", "B", "B", "B"])
        notes.setNote(Data(), forPage: 1)
        #expect(Self.stored(notes) == ["t", "", "", ""])
        #expect(notes.notes.separatePages.isEmpty)
    }

    @Test func firstNoteOfAnEmptyDocument() {
        var notes = Self.notes([])
        notes.setNote(Self.data("A"), forPage: 2)
        #expect(Self.shown(notes) == ["", "A", "A", "A", ""])
        var empty = Self.notes([])
        empty.setNote(Data(), forPage: 2)
        #expect(empty.notes.pages.isEmpty)
    }

    @Test func pagesOutsideTheFrameStayAlone() {
        var notes = Self.notes(["t", "A"])
        notes.setNote(Self.data("u"), forPage: 4)
        #expect(Self.stored(notes) == ["t", "A", "", "", "u"])
        #expect(!notes.hasBuildSteps(at: 4))
        #expect(!notes.isShared(at: 4))
    }

    @Test func differentNotesStaySeparate() {
        let notes = Self.notes(["t", "A", "", "B"])
        #expect(Self.shown(notes) == ["t", "A", "", "B", ""])
        #expect(notes.hasDifferentNotes(at: 1))
        #expect(!notes.isShared(at: 1))
        #expect(notes.distinctNotes(at: 2) == [Self.data("A"), Self.data("B")])
    }

    /// Without the mark, deleting the note of page 3 would show page 1's note there.
    @Test func differentNotesStaySeparateWhileTheyAreEdited() {
        var notes = Self.notes(["t", "A", "", "B"])
        notes.setNote(Data(), forPage: 3)
        #expect(Self.shown(notes) == ["t", "A", "", "", ""])
        #expect(notes.notes.separatePages == [1, 2, 3])
    }

    @Test func anEditOfATextThatIsNotTheSharedNoteStaysOnItsPage() {
        var notes = Self.notes(["", "A"])
        // The editor of page 2 was still empty when the frames were found.
        notes.setNote(Self.data("x"), forPage: 2, replacing: Data())
        #expect(Self.stored(notes) == ["", "A", "x"])
        notes = Self.notes(["", "A"])
        notes.setNote(Self.data("Ax"), forPage: 2, replacing: Self.data("A"))
        #expect(Self.stored(notes) == ["", "Ax", "Ax", "Ax"])
    }

    @Test func sharingCanBeTurnedOffAndOnAgain() {
        var notes = Self.notes(["t", "", "A"])
        notes.setShared(false, at: 1)
        #expect(Self.stored(notes) == ["t", "A", "A", "A"])
        #expect(!notes.isShared(at: 3))
        notes.setNote(Self.data("B"), forPage: 2)
        #expect(Self.shown(notes) == ["t", "A", "B", "A", ""])
        // Different notes need combining first.
        notes.setShared(true, at: 2)
        #expect(!notes.isShared(at: 2))
        notes.setNote(Self.data("A"), forPage: 2)
        notes.setShared(true, at: 2)
        #expect(notes.isShared(at: 2))
        #expect(notes.notes.separatePages.isEmpty)
    }

    @Test func sharingOfAFrameWithoutNotes() {
        var notes = Self.notes([])
        notes.setShared(false, at: 2)
        notes.setNote(Self.data("A"), forPage: 2)
        #expect(Self.shown(notes) == ["", "", "A", "", ""])
    }

    @Test func combining() {
        var notes = Self.notes(["t", "A", "", "B", "u"], separate: [1, 2, 3, 4])
        notes.combine(at: 2, into: Self.data("A+B"))
        #expect(Self.stored(notes) == ["t", "A+B", "A+B", "A+B", "u"])
        #expect(notes.notes.separatePages == [4])
        #expect(notes.isShared(at: 2))
    }

    /// Group Build Steps off, or a PDF without build steps: the notes as they are stored.
    @Test func withoutFramesEveryPageHasItsOwnNote() {
        let stored = CompanionNotes(format: .rtf, pages: ["t", "", "A"].map(Self.data), separatePages: [1])
        var notes = FrameNotes(stored, frames: DeckFrames(pageCount: 5))
        #expect(notes.expanded == stored)
        #expect(notes.note(forPage: 1).isEmpty)
        notes.setNote(Self.data("B"), forPage: 3)
        #expect(Self.stored(notes) == ["t", "", "A", "B"])
        // Pages past the deck: a shorter PDF, or frames that are not known yet.
        notes.setNote(Self.data("C"), forPage: 7)
        #expect(notes.note(forPage: 7) == Self.data("C"))
        #expect(notes.notePage(for: 9) == 9)
    }

    /// A recompile moves the frame by one page: no note is lost, and a separate frame does
    /// not become shared.
    @Test func shiftedFrames() {
        let shifted = DeckFrames(pageCount: 6) { $0 == 3 || $0 == 4 }
        let notes = FrameNotes(Self.notes(["t", "A", "A", "A"], separate: [1, 2, 3]).notes, frames: shifted)
        #expect(!notes.isShared(at: 2))
        #expect(notes.note(forPage: 1) == Self.data("A"))
        let longer = DeckFrames(pageCount: 6) { (2...4).contains($0) }
        #expect(FrameNotes(Self.notes(["t", "A", "A", "A"]).notes, frames: longer).note(forPage: 4) == Self.data("A"))
        #expect(!FrameNotes(Self.notes(["t", "A", "A", "A", "B"]).notes, frames: longer).isShared(at: 1))
    }

    @Test func exportHasTheSharedNoteOnEveryPage() {
        #expect(Self.notes(["t", "", "A"]).expanded.pages == ["t", "A", "A", "A"].map(Self.data))
        #expect(Self.notes(["t", "A", "", "B"]).expanded.pages == ["t", "A", "", "B"].map(Self.data))
    }

    @Test func editsMadeBeforeTheFramesWereKnown() {
        var first = Self.notes(["t", "", "A"])
        first.adoptEdit(ofPage: 2, from: Data())
        #expect(Self.stored(first) == ["t", "A", "A", "A"])
        var changed = Self.notes(["t", "A", "A2", "A"])
        changed.adoptEdit(ofPage: 2, from: Self.data("A"))
        #expect(Self.stored(changed) == ["t", "A2", "A2", "A2"])
        // Another page has a note of its own: both stay.
        var different = Self.notes(["t", "B", "A2", ""])
        different.adoptEdit(ofPage: 2, from: Self.data("A"))
        #expect(Self.stored(different) == ["t", "B", "A2", ""])
        var separate = Self.notes(["t", "A", "A2", "A"], separate: [1, 2, 3])
        separate.adoptEdit(ofPage: 2, from: Self.data("A"))
        #expect(Self.stored(separate) == ["t", "A", "A2", "A"])
    }

    // MARK: - File format (NOTES-10, NOTES-11)

    @Test func separatePagesAreOptionalInTheFile() throws {
        let old = Data(#"{"format":"rtf","pages":["QQ=="]}"#.utf8)
        #expect(try JSONDecoder().decode(CompanionNotes.self, from: old).separatePages.isEmpty)
        let damaged = Data(#"{"format":"rtf","pages":["QQ=="],"separatePages":"x"}"#.utf8)
        let notes = try JSONDecoder().decode(CompanionNotes.self, from: damaged)
        #expect(notes == CompanionNotes(format: .rtf, pages: [Self.data("A")]))
        let encoded = try JSONEncoder().encode(notes)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("separatePages"))
        // Damaged notes themselves still fail, so they are never overwritten.
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(CompanionNotes.self, from: Data(#"{"format":"rtf","pages":[1]}"#.utf8))
        }
    }

    @Test func separatePagesSurviveTheFiles() throws {
        let notes = Self.notes(["t", "A", "B", "A"], separate: [1, 2, 3]).notes
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data(), fileName: "a.pdf", pageCount: 5),
            lastOpened: Date(timeIntervalSince1970: 0), notes: notes
        )
        let stored = try CompanionFileFormat.decode(CompanionFileFormat.encode(entry)).entry
        #expect(stored.notes == notes)
        let file = SlidePilotFile(entry: entry, exportedAt: Date(timeIntervalSince1970: 0))
        #expect(try SlidePilotFileFormat.decode(SlidePilotFileFormat.encode(file)).notes == notes)
    }
}
