import CryptoKit
import Foundation

/// Turns page texts into hashes that survive a recompile (ADR 0025). The result is stored in
/// iCloud: any change here needs a new `DeckFingerprint.currentAlgorithm`.
enum DeckPageText {
    /// A word on at least this share of the pages can belong to a footline, date or author.
    static let commonWordPercentage = 80
    /// Below this, every line is kept: on a few pages, content repeats as often as a footline.
    static let minimumPagesForCommonWords = 5

    static func hashes(of pageTexts: [String]) -> [String?] {
        normalized(pageTexts).map { $0.isEmpty ? nil : hash(of: $0) }
    }

    /// One hash over all pages that keeps digits, repeated lines and the order of the text; only
    /// Unicode form, case and whitespace do not count. `nil` without any text.
    static func strictHash(of pageTexts: [String]) -> String? {
        let pages = pageTexts.map {
            $0.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        // The separator keeps text that moved to another page different.
        return pages.allSatisfy(\.isEmpty) ? nil : hash(of: pages.joined(separator: "\n"))
    }

    /// The words of each page, sorted, without digits and without the lines that consist only
    /// of words found on most pages.
    ///
    /// PDFKit joins parts of a footline with slide text and orders the lines of similar pages
    /// differently, so neither whole lines nor their order are comparable. Removing the common
    /// words from every line instead would change most hashes when one of them, like "the",
    /// crosses the limit.
    static func normalized(_ pageTexts: [String]) -> [String] {
        let pages = pageTexts.map { $0.split(whereSeparator: \.isNewline).map(words(of:)) }
        var common: Set<String> = []
        if pages.count >= minimumPagesForCommonWords {
            var pagesWithWord: [String: Int] = [:]
            for lines in pages {
                for word in Set(lines.joined()) { pagesWithWord[word, default: 0] += 1 }
            }
            common = Set(pagesWithWord.filter { $0.value * 100 >= pages.count * commonWordPercentage }.keys)
        }
        return pages.map { lines in
            lines.filter { !$0.allSatisfy(common.contains) }.joined().sorted().joined(separator: " ")
        }
    }

    /// The words of a line without digits. Compatibility mapping makes ligatures and composed
    /// characters equal, however the PDF stores them.
    private static func words(of line: Substring) -> [String] {
        var scalars = String.UnicodeScalarView()
        for scalar in String(line).precomposedStringWithCompatibilityMapping.unicodeScalars
        where scalar.properties.generalCategory != .decimalNumber {
            scalars.append(scalar)
        }
        return String(scalars).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The first 8 bytes of SHA-256 in hex: the same on every device and launch, unlike `Hasher`.
    private static func hash(of text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { byte in
            let hex = String(byte, radix: 16)
            return byte < 16 ? "0" + hex : hex
        }.joined()
    }
}
