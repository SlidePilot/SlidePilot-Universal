import Foundation

/// The text notes of a document seen by frame (NOTES-14): all build steps of a frame share
/// one note, unless they have different notes or the user keeps them separate.
///
/// The notes stay stored per page, so older versions read them and a different detection
/// never loses one. A shared note that is edited is written to every page of its frame; one
/// that is not edited stays on the pages that have it and is only shown on the others.
public struct FrameNotes: Sendable, Equatable {
    public private(set) var notes: CompanionNotes
    private let frames: DeckFrames

    public init(_ notes: CompanionNotes, frames: DeckFrames) {
        self.notes = notes
        self.frames = frames
    }

    /// The pages of the frame that holds `page`; only `page` beyond the deck's pages.
    public func frame(containing page: Int) -> Range<Int> {
        let frame = frames.frame(containing: page)
        return frame.contains(page) ? frame : page..<page + 1
    }

    /// Whether the frame has several pages, so its notes can be shared.
    public func hasBuildSteps(at page: Int) -> Bool { frame(containing: page).count > 1 }

    /// Whether the pages of the frame have more than one note.
    public func hasDifferentNotes(at page: Int) -> Bool { distinctNotes(at: page).count > 1 }

    /// Whether all pages of the frame show and edit the same note. `false` for a frame with
    /// one page.
    public func isShared(at page: Int) -> Bool {
        guard hasBuildSteps(at: page), !hasDifferentNotes(at: page) else { return false }
        return notes.separatePages.isDisjoint(with: frame(containing: page))
    }

    /// The page whose stored note is shown on `page`.
    public func notePage(for page: Int) -> Int {
        guard !notes.hasNotes(onPage: page), isShared(at: page) else { return page }
        return frame(containing: page).first { notes.hasNotes(onPage: $0) } ?? page
    }

    /// The note shown on `page`; empty data if it has none.
    public func note(forPage page: Int) -> Data { storedNote(notePage(for: page)) }

    /// The different notes of the frame in page order, without empty ones.
    public func distinctNotes(at page: Int) -> [Data] {
        var result: [Data] = []
        for page in frame(containing: page) {
            let note = storedNote(page)
            if !note.isEmpty, !result.contains(note) {
                result.append(note)
            }
        }
        return result
    }

    /// Stores an edited note. A shared one goes to every page of the frame. Pages with
    /// different notes are marked as separate by the edit; else deleting one of them would
    /// suddenly show another page's note in its place.
    ///
    /// `shown` is the note the edit started from. If the page shows another one by now (the
    /// frames were just found, or the notes were replaced), only this page is written, so a
    /// note the user never saw is not overwritten on the other pages.
    public mutating func setNote(_ note: Data, forPage page: Int, replacing shown: Data? = nil) {
        guard page >= 0 else { return }
        if isShared(at: page), shown ?? self.note(forPage: page) == self.note(forPage: page) {
            store(note, onPages: frame(containing: page))
        } else {
            if hasDifferentNotes(at: page) {
                notes.separatePages.formUnion(frame(containing: page))
            }
            store(note, onPages: page..<page + 1)
        }
    }

    /// Turns sharing off for the frame: every page gets its own copy of the note. Turning it
    /// on again needs `combine(at:into:)` when the notes differ by then.
    public mutating func setShared(_ isShared: Bool, at page: Int) {
        guard hasBuildSteps(at: page), isShared != self.isShared(at: page) else { return }
        let frame = frame(containing: page)
        if isShared {
            guard !hasDifferentNotes(at: page) else { return }
            notes.separatePages.subtract(frame)
        } else {
            store(note(forPage: page), onPages: frame)
            notes.separatePages.formUnion(frame)
        }
    }

    /// Replaces the notes of the frame with one shared note.
    public mutating func combine(at page: Int, into note: Data) {
        let frame = frame(containing: page)
        store(note, onPages: frame)
        notes.separatePages.subtract(frame)
    }

    /// Takes an edit of one page, made before the frames were known, over to its frame: the
    /// other pages still have the note the page had before, or none.
    public mutating func adoptEdit(ofPage page: Int, from original: Data) {
        let frame = frame(containing: page)
        guard frame.count > 1,
              notes.separatePages.isDisjoint(with: frame),
              frame.allSatisfy({ $0 == page || storedNote($0).isEmpty || storedNote($0) == original })
        else { return }
        store(storedNote(page), onPages: frame)
    }

    /// The notes with shared ones on every page of their frame, for the RTF export (NOTES-06).
    public var expanded: CompanionNotes {
        var result = self
        for page in 0..<frames.pageCount where isShared(at: page) {
            result.store(note(forPage: page), onPages: page..<page + 1)
        }
        return result.notes
    }

    private func storedNote(_ page: Int) -> Data {
        notes.pages.indices.contains(page) ? notes.pages[page] : Data()
    }

    private mutating func store(_ note: Data, onPages pages: Range<Int>) {
        let missing = pages.upperBound - notes.pages.count
        if missing > 0, !note.isEmpty {
            notes.pages.append(contentsOf: Array(repeating: Data(), count: missing))
        }
        for page in pages where notes.pages.indices.contains(page) {
            notes.pages[page] = note
        }
    }
}
