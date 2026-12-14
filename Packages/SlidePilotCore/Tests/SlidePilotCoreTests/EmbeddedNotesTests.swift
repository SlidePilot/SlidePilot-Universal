import Foundation
import SlidePilotCore
import Testing

@Suite struct EmbeddedNotesTests {
    // NOTES-15: notes of a page in PDF order, separated by blank lines, as plain text.
    @Test func joinsNotesWithBlankLines() {
        let notes = EmbeddedNotes(pages: [["First", "Second\nline"], []])
        #expect(notes.text(forPage: 0) == "First\n\nSecond\nline")
        #expect(notes.text(forPage: 1) == nil)
        #expect(notes.text(forPage: 2) == nil)
        #expect(notes.text(forPage: -1) == nil)
        #expect(!notes.isEmpty)
    }

    @Test func normalizesLineEndsAndDropsEmptyNotes() {
        let notes = EmbeddedNotes(pages: [["\r\n  One\r\ntwo\rthree \n", "", " \r\n\t", "Last"]])
        #expect(notes.pages == [["One\ntwo\nthree", "Last"]])
    }

    @Test func noteTextsAreKeptAsTheyAre() {
        // No Markdown or other formatting is applied.
        let notes = EmbeddedNotes(pages: [["**bold** and _not_ <b>html</b>"]])
        #expect(notes.text(forPage: 0) == "**bold** and _not_ <b>html</b>")
    }

    @Test func emptyWhenNoPageHasNotes() {
        #expect(EmbeddedNotes.none.isEmpty)
        #expect(EmbeddedNotes(pages: [[], [""], ["  "]]).isEmpty)
    }

    // NOTES-15: first open starts in Embedded Notes only without an SP keyword.
    @Test func firstOpenStartsInEmbeddedNotes() {
        #expect(NotesDisplay(pdfKeywords: [], hasEmbeddedNotes: true) == NotesDisplay(mode: .embedded, position: .none))
        #expect(NotesDisplay(pdfKeywords: ["SP-Left"], hasEmbeddedNotes: true) == NotesDisplay(mode: .split, position: .left))
        #expect(NotesDisplay(pdfKeywords: [], hasEmbeddedNotes: false) == .default)
    }

    @Test func textNotesKeepText() {
        var display = NotesDisplay(pdfKeywords: [], hasEmbeddedNotes: true)
        display.keepsTextNotes()
        #expect(display == .default)
        var split = NotesDisplay(mode: .split, position: .right)
        split.keepsTextNotes()
        #expect(split == NotesDisplay(mode: .split, position: .right))
    }

    @Test func embeddedSource() {
        var display = NotesDisplay(mode: .split, position: .right)
        display.setSource(.embedded)
        #expect(display == NotesDisplay(mode: .embedded, position: .none))
        #expect(display.source == .embedded)
        #expect(display.showsEmbeddedNotes)
        #expect(!display.showsSplitNotes)
        display.setSource(.text)
        #expect(display.source == .text)
        #expect(!display.showsEmbeddedNotes)
        #expect(NotesSource.embedded.shortcutDigit == nil)
        #expect(NotesSource.embedded.position == .none)
    }

    // Like Text: with the notes hidden, a stored half still decides what the audience sees.
    @Test func storedEmbeddedModeCouplesLikeText() {
        var shown = NotesDisplay.default
        shown.applyStored(mode: .embedded, position: .right, notesShown: true)
        #expect(shown == NotesDisplay(mode: .embedded, position: .none))
        var hidden = NotesDisplay.default
        hidden.applyStored(mode: .embedded, position: .right, notesShown: false)
        #expect(hidden == NotesDisplay(mode: .embedded, position: .right))
        #expect(hidden.source == .embedded)
        // Choosing a half switches to Split, as from Text.
        hidden.setPosition(.left, notesShown: false)
        #expect(hidden == NotesDisplay(mode: .split, position: .left))
    }

    // A companion file written by this version decodes; an unknown mode does not break it.
    @Test func storedModeRoundTrips() throws {
        let data = try JSONEncoder().encode(NotesMode.embedded)
        #expect(try JSONDecoder().decode(NotesMode.self, from: data) == .embedded)
    }
}
