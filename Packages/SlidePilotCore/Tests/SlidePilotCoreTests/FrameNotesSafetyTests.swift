import Foundation
import Testing
@testable import SlidePilotCore

/// No note is ever lost through shared notes (NOTES-14). Random sequences of edits, sharing
/// on and off, combining and changed frames (recompiles, Group Build Steps) are checked after
/// every step: a page's note only changes when the user edited it, or when it was empty or
/// held the very note that was edited or combined.
struct FrameNotesSafetyTests {
    private static let pageRange = 0..<8

    /// Group Build Steps off, two frames, the same frames shifted by a recompile, one frame
    /// for the whole deck, and a shorter deck.
    private static let layouts: [DeckFrames] = [
        DeckFrames(pageCount: 8),
        DeckFrames(pageCount: 8) { [2, 3, 6].contains($0) },
        DeckFrames(pageCount: 8) { [3, 4, 7].contains($0) },
        DeckFrames(pageCount: 8) { $0 > 0 },
        DeckFrames(pageCount: 6) { [2, 3].contains($0) },
    ]

    @Test(arguments: 0..<1000)
    func noNoteIsLost(seed: UInt64) {
        var random = SplitMix(seed: seed)
        var notes = FrameNotes(CompanionNotes(format: .rtf, pages: []), frames: Self.layouts[1])
        var counter = 0
        for step in 0..<60 {
            let before = Self.pages(notes.notes)
            let page = Int(random.next() % UInt64(Self.pageRange.count))
            let context = "seed \(seed), step \(step)"
            switch random.next() % 6 {
            case 0, 1:
                // Typing in the editor of `page`; now and then from a note it no longer shows.
                let shown = notes.note(forPage: page)
                let loaded = random.next() % 5 == 0 ? Self.pick(before, &random, &counter) : shown
                let edited = Self.pick(before, &random, &counter)
                notes.setNote(edited, forPage: page, replacing: loaded)
                let after = Self.pages(notes.notes)
                for other in Self.pageRange where other != page && after[other] != before[other] {
                    #expect(notes.frame(containing: page).contains(other), "\(context)")
                    #expect(before[other].isEmpty || before[other] == shown, "\(context): page \(other)")
                }
                if !edited.isEmpty {
                    #expect(notes.note(forPage: page) == edited, "\(context): edit not shown")
                }
            case 2:
                let shown = notes.note(forPage: page)
                notes.setShared(random.next() % 2 == 0, at: page)
                let after = Self.pages(notes.notes)
                for other in Self.pageRange where after[other] != before[other] {
                    #expect(before[other].isEmpty || before[other] == shown, "\(context): page \(other)")
                }
            case 3:
                // Combining as the user confirmed it: every different note is part of the result.
                let parts = notes.distinctNotes(at: page)
                guard parts.count > 1 else { continue }
                let combined = Data(parts.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "+").utf8)
                notes.combine(at: page, into: combined)
                let after = Self.pages(notes.notes)
                for other in Self.pageRange where after[other] != before[other] {
                    #expect(notes.frame(containing: page).contains(other), "\(context)")
                    #expect(after[other] == combined, "\(context)")
                    #expect(before[other].isEmpty || parts.contains(before[other]), "\(context)")
                }
            case 4:
                // An edit made before the frames were known, taken over once they are.
                let original = notes.note(forPage: page)
                var unknown = FrameNotes(notes.notes, frames: DeckFrames(pageCount: 1))
                let edited = Self.pick(before, &random, &counter)
                unknown.setNote(edited, forPage: page)
                notes = FrameNotes(unknown.notes, frames: Self.layouts[Int(random.next() % 5)])
                let edits = Self.pages(notes.notes)
                notes.adoptEdit(ofPage: page, from: original)
                let after = Self.pages(notes.notes)
                for other in Self.pageRange where other != page && after[other] != edits[other] {
                    #expect(edits[other].isEmpty || edits[other] == original, "\(context): page \(other)")
                }
            default:
                // Recompile, Group Build Steps, or the file stored and read again: nothing changes.
                notes = FrameNotes(Self.roundTrip(notes.notes), frames: Self.layouts[Int(random.next() % 5)])
                #expect(Self.pages(notes.notes) == before, "\(context)")
            }
            Self.expectEveryNoteIsShown(notes, context)
        }
    }

    /// Every stored note is shown on its own page and exported there.
    private static func expectEveryNoteIsShown(_ notes: FrameNotes, _ context: String) {
        let pages = pages(notes.notes)
        let exported = Self.pages(notes.expanded)
        for page in pageRange where !pages[page].isEmpty {
            #expect(notes.note(forPage: page) == pages[page], "\(context): page \(page) hidden")
            #expect(exported[page] == pages[page], "\(context): page \(page) not exported")
        }
    }

    /// An empty note, one that another page has, or a new one.
    private static func pick(_ pages: [Data], _ random: inout SplitMix, _ counter: inout Int) -> Data {
        let existing = pages.filter { !$0.isEmpty }
        switch random.next() % 10 {
        case 0..<3: return Data()
        case 3..<6 where !existing.isEmpty: return existing[Int(random.next() % UInt64(existing.count))]
        default:
            counter += 1
            return Data("n\(counter)".utf8)
        }
    }

    private static func pages(_ notes: CompanionNotes) -> [Data] {
        pageRange.map { notes.pages.indices.contains($0) ? notes.pages[$0] : Data() }
    }

    private static func roundTrip(_ notes: CompanionNotes) -> CompanionNotes {
        (try? JSONDecoder().decode(CompanionNotes.self, from: JSONEncoder().encode(notes))) ?? notes
    }
}

/// A seeded generator, so a failure can be repeated.
private struct SplitMix {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
