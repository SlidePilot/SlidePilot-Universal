import Foundation
import SlidePilotCore
#if canImport(AppKit)
import AppKit
/// The platform font of the notes editor.
public typealias NotesFont = NSFont
#elseif canImport(UIKit)
import UIKit
/// The platform font of the notes editor.
public typealias NotesFont = UIFont
#endif

/// The text notes of one document while they are edited (NOTES-04, NOTES-05).
///
/// Wraps the stored `CompanionNotes` and converts single pages between RTF and the
/// attributed strings of the AppKit/UIKit text view, so a keystroke only encodes its own
/// page. Text colors are never stored: the editor shows the system text color in light
/// and dark mode (NOTES-04, NOTES-09).
public struct TextNotes: Sendable, Equatable {
    /// The smallest and largest notes font size (NOTES-05).
    public static let fontSizes: ClosedRange<CGFloat> = 6...200

    public private(set) var notes: CompanionNotes

    /// Throws for notes in a format this version cannot read, so they are never shown
    /// wrongly or overwritten.
    public init(_ notes: CompanionNotes?) throws(LegacyNotesRTFError) {
        let notes = notes ?? CompanionNotes(format: .rtf, pages: [])
        guard notes.format == .rtf else { throw .unreadable }
        self.notes = notes
    }

    /// The notes of a page; pages beyond the stored ones have none (NOTES-10).
    public func page(_ index: Int) throws(LegacyNotesRTFError) -> NSAttributedString {
        guard notes.pages.indices.contains(index) else { return NSAttributedString() }
        return try Self.decode(notes.pages[index])
    }

    /// Stores the notes of a page. Colors are removed (see above).
    public mutating func setPage(_ index: Int, to text: NSAttributedString) throws(LegacyNotesRTFError) {
        guard index >= 0 else { return }
        let data = try Self.encode(text)
        if index >= notes.pages.count {
            guard !data.isEmpty else { return }
            notes.pages.append(contentsOf: Array(repeating: Data(), count: index + 1 - notes.pages.count))
        }
        notes.pages[index] = data
    }

    /// The notes font size: the size of the first text on `page`, else of the first text on
    /// any page, else `defaultSize`.
    public func fontSize(onPage page: Int, defaultSize: CGFloat) -> CGFloat {
        let order = [page] + notes.pages.indices.filter { $0 != page }
        for index in order {
            guard let text = try? self.page(index), text.length > 0 else { continue }
            if let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NotesFont {
                return font.pointSize
            }
        }
        return defaultSize
    }

    /// Changes the font size of all pages by `delta` points, based on `fontSize(onPage:)`
    /// (NOTES-05). Every text gets the new size; bold, italic and the font family are kept.
    /// Returns the new size.
    @discardableResult
    public mutating func changeFontSize(
        by delta: CGFloat, onPage page: Int, defaultSize: CGFloat
    ) throws(LegacyNotesRTFError) -> CGFloat {
        let current = fontSize(onPage: page, defaultSize: defaultSize)
        let size = min(max(current + delta, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        guard size != current else { return current }
        for index in notes.pages.indices where !notes.pages[index].isEmpty {
            let text = NSMutableAttributedString(attributedString: try self.page(index))
            Self.setFontSize(size, in: text)
            notes.pages[index] = try Self.encode(text)
        }
        return size
    }

    /// One note with the text of all `notes`, separated by an empty line (NOTES-14). Notes
    /// that differ only in formatting are taken once.
    public static func combined(_ notes: [Data]) throws(LegacyNotesRTFError) -> Data {
        let result = NSMutableAttributedString()
        var texts: Set<String> = []
        for note in notes {
            let text = try decode(note)
            let trimmed = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, texts.insert(trimmed).inserted else { continue }
            if result.length > 0 {
                let font = result.attribute(.font, at: result.length - 1, effectiveRange: nil)
                // Plain paragraphs, so a list at the end of a note does not continue.
                let separator = result.string.hasSuffix("\n") ? "\n" : "\n\n"
                result.append(NSAttributedString(string: separator, attributes: font.map { [.font: $0] } ?? [:]))
            }
            result.append(text)
        }
        return try encode(result)
    }

    /// Joins the notes that two devices have for one page (SYNC-02, `SyncMerge.JoinNotes`) by
    /// paragraphs, the runs of lines between empty lines. A paragraph is held by a note if its
    /// lines are a run of whole lines of that note (white space around a line does not count).
    /// If `first` holds every paragraph of `second`, it is returned unchanged, the same bytes;
    /// otherwise if `second` holds every paragraph of `first`, `second`. Otherwise the text of
    /// `first`, an empty line, and the paragraphs of `second` that `first` does not hold, in their
    /// order and with their formatting. So notes that were joined before meet again without text
    /// standing twice. `nil` if one cannot be read, so its text is never dropped.
    public static func joined(first: Data, second: Data) -> Data? {
        guard let firstText = try? decode(first), let secondText = try? decode(second) else { return nil }
        let firstLines = lines(of: firstText)
        let secondLines = lines(of: secondText)
        let secondParagraphs = paragraphs(of: secondText)
        if secondParagraphs.allSatisfy({ holds(firstLines, $0.lines) }) { return first }
        if paragraphs(of: firstText).allSatisfy({ holds(secondLines, $0.lines) }) { return second }
        let result = NSMutableAttributedString(attributedString: firstText)
        for paragraph in secondParagraphs where !holds(firstLines, paragraph.lines) {
            if result.length > 0 {
                let font = result.attribute(.font, at: result.length - 1, effectiveRange: nil)
                // Plain paragraphs, so a list at the end of a note does not continue.
                let separator = result.string.hasSuffix("\n") ? "\n" : "\n\n"
                result.append(NSAttributedString(string: separator, attributes: font.map { [.font: $0] } ?? [:]))
            }
            result.append(secondText.attributedSubstring(from: paragraph.range))
        }
        return try? encode(result)
    }

    private struct Paragraph {
        var lines: [String]
        /// From the start of its first line to the end of its last one.
        var range: NSRange
    }

    /// Every line of `text` without white space around it, with its range.
    private static func allLines(of text: NSAttributedString) -> [(text: String, range: NSRange)] {
        let string = text.string as NSString
        var result: [(text: String, range: NSRange)] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byLines) { line, range, _, _ in
            result.append(((line ?? "").trimmingCharacters(in: .whitespaces), range))
        }
        return result
    }

    /// The lines of a note without white space around them and without empty lines at both ends.
    private static func lines(of text: NSAttributedString) -> [String] {
        let lines = allLines(of: text).map(\.text)
        guard let start = lines.firstIndex(where: { !$0.isEmpty }), let end = lines.lastIndex(where: { !$0.isEmpty })
        else { return [] }
        return Array(lines[start...end])
    }

    private static func paragraphs(of text: NSAttributedString) -> [Paragraph] {
        var result: [Paragraph] = []
        var current: Paragraph?
        for line in allLines(of: text) {
            if line.text.isEmpty {
                if let paragraph = current { result.append(paragraph) }
                current = nil
            } else if var paragraph = current {
                paragraph.lines.append(line.text)
                paragraph.range = NSUnionRange(paragraph.range, line.range)
                current = paragraph
            } else {
                current = Paragraph(lines: [line.text], range: line.range)
            }
        }
        if let paragraph = current { result.append(paragraph) }
        return result
    }

    /// Whether `part` is a run of whole lines of `lines`; one without text always is.
    private static func holds(_ lines: [String], _ part: [String]) -> Bool {
        guard part.count <= lines.count else { return false }
        return (0...(lines.count - part.count)).contains { lines[$0...].starts(with: part) }
    }

    // MARK: - Conversion

    private static func setFontSize(_ size: CGFloat, in text: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: text.length)
        var changes: [(NSRange, NotesFont)] = []
        text.enumerateAttribute(.font, in: all) { value, range, _ in
            let font = (value as? NotesFont).map { resized($0, to: size) } ?? NotesFont.systemFont(ofSize: size)
            changes.append((range, font))
        }
        for (range, font) in changes {
            text.addAttribute(.font, value: font, range: range)
        }
    }

    private static func resized(_ font: NotesFont, to size: CGFloat) -> NotesFont {
        #if canImport(AppKit)
        NSFont(descriptor: font.fontDescriptor, size: size) ?? font
        #else
        font.withSize(size)
        #endif
    }

    /// The notes of one page as RTF, without colors (see above).
    public static func encode(_ text: NSAttributedString) throws(LegacyNotesRTFError) -> Data {
        guard text.length > 0 else { return Data() }
        let stored = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: stored.length)
        stored.removeAttribute(.foregroundColor, range: all)
        stored.removeAttribute(.backgroundColor, range: all)
        // Notes have no images (NOTES-04).
        stored.removeAttribute(.attachment, range: all)
        do {
            return try stored.data(from: all, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        } catch {
            throw .unwritable
        }
    }

    /// Plain text as RTF in the system body font, for the remote: it shows embedded notes
    /// like text notes (NOTES-15, REM-04). `nil` for empty text.
    public static func plainTextRTF(_ text: String) -> Data? {
        guard !text.isEmpty else { return nil }
        let attributed = NSAttributedString(string: text, attributes: [.font: NotesFont.preferredFont(forTextStyle: .body)])
        return try? encode(attributed)
    }

    static func decode(_ data: Data) throws(LegacyNotesRTFError) -> NSAttributedString {
        guard !data.isEmpty else { return NSAttributedString() }
        do {
            return try NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            )
        } catch {
            throw .unreadable
        }
    }
}
