import Foundation
import Observation
import SlidePilotCore
import SlidePilotRendering
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The text notes of one document (NOTES-04, NOTES-05). Reads and writes the notes in the
/// companion file, which marks the document edited and saves them (NOTES-07, DOC-09).
@Observable
final class NotesModel {
    /// Whether the notes editor has the keyboard. Set to `false` to finish editing (⌘↩,
    /// Done, a click outside the editor).
    var isEditing = false
    /// Whether an input method has marked text in the editor, e.g. while composing Chinese.
    /// iCloud sync waits meanwhile (`PresentationSession.acceptsSyncedChange`).
    private(set) var isComposing = false

    func setComposing(_ isComposing: Bool) {
        if self.isComposing != isComposing {
            self.isComposing = isComposing
        }
    }

    @ObservationIgnored private let companion: DocumentCompanion

    /// Done, ⌘↩ or a click outside the editor (NOTES-04).
    func finishEditing() {
        if isEditing {
            isEditing = false
        }
    }

    init(companion: DocumentCompanion) {
        self.companion = companion
    }

    /// The notes, or `nil` before the document's entry is loaded and for notes in a format
    /// this version cannot read.
    private var textNotes: TextNotes? {
        guard companion.entry != nil else { return nil }
        return try? TextNotes(companion.notes)
    }

    /// Notes can be edited once the document's entry is loaded and the notes are readable,
    /// and not while another entry's data is taken over (NOTES-12).
    var isAvailable: Bool { textNotes != nil && !companion.isTakingOver }

    /// Stored notes that this version cannot show, e.g. written by a later version.
    var isUnreadable: Bool { companion.entry != nil && textNotes == nil }

    /// The notes of all build steps of a slide together (NOTES-14).
    private var frameNotes: FrameNotes {
        FrameNotes(
            companion.notes ?? CompanionNotes(format: .rtf, pages: []),
            frames: frames() ?? DeckFrames(pageCount: 1)
        )
    }

    /// The note shown on a page as it is stored; changes when it is edited or replaced.
    func note(forPage page: Int) -> Data { frameNotes.note(forPage: page) }

    /// Whether two pages show and edit the same note.
    func sharesNote(_ page: Int, _ other: Int) -> Bool {
        let notes = frameNotes
        return notes.frame(containing: page).contains(other) && notes.isShared(at: page)
    }

    /// Whether `page` has no notes, so the editor shows its placeholder.
    func isEmpty(page: Int) -> Bool { note(forPage: page).isEmpty }

    /// Whether the document has no notes at all, so the editor points to Import Notes….
    var isEmpty: Bool { companion.notes?.isEmpty ?? true }

    /// The notes of a page; `nil` if they cannot be shown.
    func text(forPage page: Int) -> NSAttributedString? {
        try? textNotes?.page(frameNotes.notePage(for: page))
    }

    /// The stored RTF of a page, for the remote (REM-04); `nil` if the page has no notes or
    /// they cannot be shown.
    func rtf(forPage page: Int) -> Data? {
        guard textNotes != nil else { return nil }
        let note = note(forPage: page)
        return note.isEmpty ? nil : note
    }

    /// Stores the edited notes of a page, or of all build steps that share them. `shown` is
    /// the note the editor had loaded.
    func setText(_ text: NSAttributedString, forPage page: Int, replacing shown: Data?) {
        guard textNotes != nil, let data = try? TextNotes.encode(text) else { return }
        var notes = frameNotes
        if frames() == nil {
            let current = notes.note(forPage: page)
            // An earlier edit counts only while its note is still there (not imported over).
            let earlier = editsBeforeFrames[page].flatMap { $0.edited == current ? $0.original : nil }
            editsBeforeFrames[page] = (earlier ?? current, data)
        }
        notes.setNote(data, forPage: page, replacing: shown)
        companion.setNotes(notes.notes)
    }

    /// The notes with shared ones on every page, for the RTF export (NOTES-06).
    var forExport: CompanionNotes? { companion.notes == nil ? nil : frameNotes.expanded }

    // MARK: - Build steps (NOTES-14)

    /// Set by the session: the deck's frames, or `nil` until they are known.
    @ObservationIgnored var frames: () -> DeckFrames? = { nil }
    /// Whether the user is asked to confirm combining different notes, on this page.
    var confirmsCombining: Int?
    /// The notes the user was asked about: a reload meanwhile may move other ones to the page.
    @ObservationIgnored private var notesToCombine: [Data] = []
    /// Edits made before the frames were known, by page.
    @ObservationIgnored private var editsBeforeFrames: [Int: (original: Data, edited: Data)] = [:]

    func canShare(page: Int) -> Bool { isAvailable && frameNotes.hasBuildSteps(at: page) }

    func canCombine(page: Int) -> Bool { canShare(page: page) && frameNotes.hasDifferentNotes(at: page) }

    func isShared(page: Int) -> Bool { frameNotes.isShared(at: page) }

    /// Different notes are only joined after the user confirms.
    func setShared(_ isShared: Bool, page: Int) {
        guard canShare(page: page) else { return }
        if isShared, canCombine(page: page) {
            askToCombine(page: page)
            return
        }
        var notes = frameNotes
        notes.setShared(isShared, at: page)
        companion.setNotes(notes.notes)
    }

    private func askToCombine(page: Int) {
        guard canCombine(page: page) else { return }
        notesToCombine = frameNotes.distinctNotes(at: page)
        confirmsCombining = page
    }

    /// Joins the different notes of the build steps into one (NOTES-14).
    func combine(page: Int) {
        guard canCombine(page: page) else { return }
        var notes = frameNotes
        guard notes.distinctNotes(at: page) == notesToCombine,
              let combined = try? TextNotes.combined(notesToCombine)
        else { return }
        notes.combine(at: page, into: combined)
        companion.setNotes(notes.notes)
    }

    /// The frames were found: notes typed meanwhile go to all build steps.
    func framesDidArrive() {
        guard !editsBeforeFrames.isEmpty, frames() != nil, textNotes != nil else { return }
        var notes = frameNotes
        let before = notes
        for (page, edit) in editsBeforeFrames.sorted(by: { $0.key < $1.key })
        where notes.notes.pages.indices.contains(page) && notes.notes.pages[page] == edit.edited {
            notes.adoptEdit(ofPage: page, from: edit.original)
        }
        editsBeforeFrames = [:]
        if notes != before {
            companion.setNotes(notes.notes)
        }
    }

    // MARK: - Font size

    /// The size for new text on a page (NOTES-05).
    func fontSize(forPage page: Int) -> CGFloat {
        textNotes?.fontSize(onPage: frameNotes.notePage(for: page), defaultSize: defaultFontSize) ?? defaultFontSize
    }

    /// Format ▸ Font ▸ Bigger / Smaller: ±1 pt on all pages, marks the document edited (NOTES-05).
    func changeFontSize(by delta: CGFloat, onPage page: Int) {
        guard var notes = textNotes else { return }
        let original = notes.notes
        let page = frameNotes.notePage(for: page)
        let before = notes.fontSize(onPage: page, defaultSize: defaultFontSize)
        guard let size = try? notes.changeFontSize(by: delta, onPage: page, defaultSize: defaultFontSize),
              size != before
        else { return }
        if notes.notes == original {
            // No text yet: only new text gets the size.
            emptyNotesFontSize = size
        } else {
            companion.setNotes(notes.notes)
        }
    }

    /// The size chosen with Bigger/Smaller while the notes had no text yet. Kept for the
    /// open document only (not a preference).
    private var emptyNotesFontSize: CGFloat?

    /// The size of new notes: the system's body text size.
    private var defaultFontSize: CGFloat {
        emptyNotesFontSize ?? NotesFont.preferredFont(forTextStyle: .body).pointSize
    }
}
