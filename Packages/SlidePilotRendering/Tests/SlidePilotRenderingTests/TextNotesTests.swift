import Foundation
import SlidePilotCore
@testable import SlidePilotRendering
import Testing
#if canImport(AppKit)
import AppKit
private typealias Color = NSColor
#else
import UIKit
private typealias Color = UIColor
#endif

@Suite
struct TextNotesTests {
    private func text(_ string: String, font: NotesFont = .systemFont(ofSize: 14), extra: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font].merging(extra) { $1 })
    }

    private func font(_ text: NSAttributedString, at index: Int = 0) throws -> NotesFont {
        try #require(text.attribute(.font, at: index, effectiveRange: nil) as? NotesFont)
    }

    private func isBold(_ font: NotesFont) -> Bool {
        #if canImport(AppKit)
        font.fontDescriptor.symbolicTraits.contains(.bold)
        #else
        font.fontDescriptor.symbolicTraits.contains(.traitBold)
        #endif
    }

    private func isItalic(_ font: NotesFont) -> Bool {
        #if canImport(AppKit)
        font.fontDescriptor.symbolicTraits.contains(.italic)
        #else
        font.fontDescriptor.symbolicTraits.contains(.traitItalic)
        #endif
    }

    private var boldFont: NotesFont { .boldSystemFont(ofSize: 14) }

    private var italicFont: NotesFont {
        let plain = NotesFont.systemFont(ofSize: 14)
        #if canImport(AppKit)
        return NSFontManager.shared.convert(plain, toHaveTrait: .italicFontMask)
        #else
        return UIFont(descriptor: plain.fontDescriptor.withSymbolicTraits(.traitItalic)!, size: 14)
        #endif
    }

    // NOTES-10: pages beyond the stored ones have no notes; no notes stored yet is fine.
    @Test func readsMissingPagesAsEmpty() throws {
        let notes = try TextNotes(nil)
        #expect(try notes.page(3).length == 0)
        #expect(notes.notes == CompanionNotes(format: .rtf, pages: []))
    }

    @Test func rejectsUnknownFormats() {
        #expect(throws: LegacyNotesRTFError.unreadable) {
            try TextNotes(CompanionNotes(format: CompanionNotes.Format(rawValue: "future"), pages: [Data([1])]))
        }
    }

    // NOTES-04: notes are per page; writing a later page fills the pages before it.
    @Test func storesPagesAndFillsTheGap() throws {
        var notes = try TextNotes(nil)
        try notes.setPage(2, to: text("Third"))
        #expect(notes.notes.pages.count == 3)
        #expect(notes.notes.pages[0].isEmpty)
        #expect(notes.notes.pages[1].isEmpty)
        #expect(try notes.page(2).string == "Third")

        try notes.setPage(2, to: NSAttributedString())
        #expect(notes.notes.pages[2].isEmpty)
        #expect(notes.notes.isEmpty)
    }

    @Test func emptyTextOnANewPageAddsNothing() throws {
        var notes = try TextNotes(nil)
        try notes.setPage(5, to: NSAttributedString())
        #expect(notes.notes.pages.isEmpty)
    }

    // NOTES-04: bold, italic, underline and alignment survive storing.
    @Test func keepsFormatting() throws {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let page = NSMutableAttributedString()
        page.append(text("Bold ", font: boldFont, extra: [.paragraphStyle: paragraph]))
        page.append(text("Italic ", font: italicFont, extra: [.paragraphStyle: paragraph]))
        page.append(text("Under", extra: [.underlineStyle: NSUnderlineStyle.single.rawValue, .paragraphStyle: paragraph]))

        var notes = try TextNotes(nil)
        try notes.setPage(0, to: page)
        let stored = try notes.page(0)

        #expect(stored.string == "Bold Italic Under")
        #expect(isBold(try font(stored, at: 0)))
        #expect(isItalic(try font(stored, at: 5)))
        #expect(stored.attribute(.underlineStyle, at: 12, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        let style = try #require(stored.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.alignment == .center)
    }

    // NOTES-04: the editor shows the system text color, so stored notes carry no colors.
    @Test func removesColors() throws {
        var notes = try TextNotes(nil)
        try notes.setPage(0, to: text("Red", extra: [.foregroundColor: Color.red, .backgroundColor: Color.yellow]))
        let stored = try notes.page(0)
        #expect(stored.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
        #expect(stored.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil)
    }

    // NOTES-05: the size of the current page's text, else of any page, else the default.
    @Test func fontSizeComesFromTheText() throws {
        var notes = try TextNotes(nil)
        #expect(notes.fontSize(onPage: 0, defaultSize: 13) == 13)
        try notes.setPage(2, to: text("Big", font: .systemFont(ofSize: 30)))
        #expect(notes.fontSize(onPage: 0, defaultSize: 13) == 30)
        try notes.setPage(0, to: text("Small", font: .systemFont(ofSize: 10)))
        #expect(notes.fontSize(onPage: 0, defaultSize: 13) == 10)
        #expect(notes.fontSize(onPage: 2, defaultSize: 13) == 30)
    }

    // NOTES-05: ±1 pt applies to every page; bold and italic stay.
    @Test func changesTheFontSizeOfAllPagesAndKeepsTraits() throws {
        var notes = try TextNotes(nil)
        let first = NSMutableAttributedString()
        first.append(text("Bold", font: boldFont))
        first.append(text("Italic", font: italicFont))
        try notes.setPage(0, to: first)
        try notes.setPage(2, to: text("Other", font: .systemFont(ofSize: 20)))

        let size = try notes.changeFontSize(by: 1, onPage: 0, defaultSize: 13)
        #expect(size == 15)
        let page0 = try notes.page(0)
        #expect(try font(page0, at: 0).pointSize == 15)
        #expect(isBold(try font(page0, at: 0)))
        #expect(try font(page0, at: 4).pointSize == 15)
        #expect(isItalic(try font(page0, at: 4)))
        #expect(try font(try notes.page(2)).pointSize == 15)
        #expect(notes.notes.pages[1].isEmpty)

        #expect(try notes.changeFontSize(by: -1, onPage: 0, defaultSize: 13) == 14)
        #expect(try font(try notes.page(2)).pointSize == 14)
    }

    @Test func fontSizeStaysInItsRange() throws {
        var notes = try TextNotes(nil)
        try notes.setPage(0, to: text("Tiny", font: .systemFont(ofSize: TextNotes.fontSizes.lowerBound)))
        let before = notes
        #expect(try notes.changeFontSize(by: -1, onPage: 0, defaultSize: 13) == TextNotes.fontSizes.lowerBound)
        #expect(notes == before)
    }

    // NOTES-14: the different notes of a frame's build steps become one.
    @Test func combinesNotes() throws {
        let first = try TextNotes.encode(text("First", font: boldFont))
        let second = try TextNotes.encode(text("Second", font: italicFont))
        let sameText = try TextNotes.encode(text("First", font: italicFont))
        let blank = try TextNotes.encode(text(" \n", font: italicFont))
        var notes = try TextNotes(nil)
        try notes.setPage(0, to: TextNotes.decode(TextNotes.combined([first, blank, second, sameText])))
        let combined = try notes.page(0)
        #expect(combined.string == "First\n\nSecond")
        #expect(isBold(try font(combined, at: 0)))
        #expect(isItalic(try font(combined, at: 7)))
        #expect(try TextNotes.combined([blank]).isEmpty)
    }

    // NOTES-14: combining never drops text, also of many notes, lists and several lines.
    @Test func combiningKeepsEveryText() throws {
        let list = NSMutableParagraphStyle()
        list.textLists = [NSTextList(markerFormat: .disc, options: 0)]
        let texts = ["First line\nsecond line", "\u{2022} Point\n\u{2022} Another point", "Third", "Ümläute & €", "Third and more"]
        let notes = try texts.enumerated().map { index, string in
            try TextNotes.encode(text(string, extra: index == 1 ? [.paragraphStyle: list] : [:]))
        }
        let combined = try TextNotes.decode(TextNotes.combined(notes)).string
        for string in texts {
            #expect(combined.contains(string))
        }
    }

    // SYNC-02: the notes of two devices for one page.
    @Test func joinsTheNotesOfTwoDevices() throws {
        let first = try TextNotes.encode(text("First"))
        let second = try TextNotes.encode(text("Second"))
        let blank = try TextNotes.encode(text(" \n"))
        #expect(try TextNotes.decode(#require(TextNotes.joined(first: first, second: second))).string == "First\n\nSecond")
        #expect(try TextNotes.decode(#require(TextNotes.joined(first: second, second: first))).string == "Second\n\nFirst")
        // The same text with another font is taken once.
        let styled = try TextNotes.encode(text("First", font: .boldSystemFont(ofSize: 20)))
        #expect(TextNotes.joined(first: first, second: styled) == first)
        #expect(TextNotes.joined(first: styled, second: first) == styled)
        #expect(TextNotes.joined(first: blank, second: second) == second)
        #expect(TextNotes.joined(first: second, second: blank) == second)
        #expect(TextNotes.joined(first: blank, second: blank) == blank)
    }

    // SYNC-02: a repeated first merge must not duplicate notes, so even the bytes stay the same.
    @Test func joiningAgainChangesNothing() throws {
        let list = NSMutableParagraphStyle()
        list.textLists = [NSTextList(markerFormat: .disc, options: 0)]
        let notes = try [
            text("First"), text("Second line\n\nafter a gap\n", font: .boldSystemFont(ofSize: 20)), text("  Ümläute & €  \n\n"),
            text("\n\u{2022} Point\n\u{2022} Another point", extra: [.paragraphStyle: list]),
        ].map { try TextNotes.encode($0) }
        for (index, a) in notes.enumerated() {
            for (other, b) in notes.enumerated() where other != index {
                let joined = try #require(TextNotes.joined(first: a, second: b))
                #expect(joined != a && joined != b)
                #expect(TextNotes.joined(first: joined, second: b) == joined, "\(index), \(other)")
                #expect(TextNotes.joined(first: b, second: joined) == joined, "\(index), \(other)")
                #expect(TextNotes.joined(first: joined, second: a) == joined, "\(index), \(other)")
                #expect(TextNotes.joined(first: a, second: joined) == joined, "\(index), \(other)")
            }
        }
    }

    @Test func onlyWholeLinesAreHeld() throws {
        let long = try TextNotes.encode(text("Look at this\n  One \nTwo\n\nThree"))
        for part in ["Look at this", "One\nTwo", " \n\tTwo\n\nThree \n\n", "Three\n"] {
            let note = try TextNotes.encode(text(part))
            #expect(TextNotes.joined(first: long, second: note) == long, "\(part)")
            #expect(TextNotes.joined(first: note, second: long) == long, "\(part)")
        }
        for part in ["ok", "Look", "this\nOne", "Two\nThree", "One\nThree", "two", "Three\nFour"] {
            let note = try TextNotes.encode(text(part))
            let joined = try TextNotes.decode(#require(TextNotes.joined(first: long, second: note))).string
            #expect(joined == "Look at this\n  One \nTwo\n\nThree\n\n" + part)
        }
    }

    // SYNC-02: notes that were joined before meet again (three devices, a refused save).
    @Test func joinedNotesMeetWithoutTextTwice() throws {
        let cb = try TextNotes.encode(text("C\n\nB"))
        let ba = try TextNotes.encode(text("B\n\nA"))
        let joined = try #require(TextNotes.joined(first: cb, second: ba))
        #expect(try TextNotes.decode(joined).string == "C\n\nB\n\nA")
        let a = try TextNotes.encode(text("A"))
        let b = try TextNotes.encode(text("B"))
        let c = try TextNotes.encode(text("C"))
        for note in [a, b, c, cb, ba] {
            #expect(TextNotes.joined(first: joined, second: note) == joined)
            #expect(TextNotes.joined(first: note, second: joined) == joined)
        }
    }

    @Test func joiningInAnyOrderGivesTheSameBytes() throws {
        let notes = try ["A", "B\n\nA", "C\n\nB", "A\n\nD\nE", "D"].map { try TextNotes.encode(text($0)) }
        var all = notes[0]
        for note in notes.dropFirst() {
            all = try #require(TextNotes.joined(first: all, second: note))
        }
        for note in notes + [all] {
            #expect(TextNotes.joined(first: all, second: note) == all)
            #expect(TextNotes.joined(first: note, second: all) == all)
        }
        #expect(try TextNotes.decode(all).string == "B\n\nA\n\nC\n\nD\nE")
    }

    @Test func aParagraphThatDiffersInOneLineIsKeptToo() throws {
        let first = try TextNotes.encode(text("Intro\n\nOne\nTwo"))
        let second = try TextNotes.encode(text("Intro\n\nOne\nTwo, changed"))
        let joined = try TextNotes.decode(#require(TextNotes.joined(first: first, second: second))).string
        #expect(joined == "Intro\n\nOne\nTwo\n\nOne\nTwo, changed")
    }

    @Test func keptParagraphsKeepTheirFormatting() throws {
        let first = try TextNotes.encode(text("Plain"))
        let second = try TextNotes.encode(text("Plain\n\nBold", font: .boldSystemFont(ofSize: 20)))
        let joined = try TextNotes.decode(#require(TextNotes.joined(first: first, second: second)))
        #expect(joined.string == "Plain\n\nBold")
        let font = try #require(joined.attribute(.font, at: joined.length - 1, effectiveRange: nil) as? NotesFont)
        #expect(font.pointSize == 20)
    }

    @Test func doesNotJoinNotesItCannotRead() throws {
        let readable = try TextNotes.encode(text("First"))
        let damaged = Data("not RTF".utf8)
        #expect(TextNotes.joined(first: readable, second: damaged) == nil)
        #expect(TextNotes.joined(first: damaged, second: readable) == nil)
    }
}
