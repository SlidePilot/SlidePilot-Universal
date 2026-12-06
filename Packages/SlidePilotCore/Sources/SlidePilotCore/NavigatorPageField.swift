import Foundation

/// The page-number field of the slide navigator (LAY-06).
///
/// A typed number highlights that page; Return jumps to it. Only digits make a number: a
/// sign (+3, -5) makes it text. A number past the last page highlights the last one, and
/// anything else (letters, an empty field) highlights nothing. Other text searches the
/// slides (`NavigatorQuery`, #169).
///
/// A page label wins over a page number, because it is the number the audience sees
/// (NAV-10); the first page with that label is meant.
public enum NavigatorPageField {
    /// The zero-based page that `text` points to, or `nil` if it is neither a label nor a number.
    public static func page(for text: String, pageCount: Int, labels: PageLabels? = nil) -> Int? {
        if let page = labels?.firstPage(labeled: text), page < pageCount { return page }
        let digits = text.trimmingCharacters(in: .whitespaces)
        guard pageCount > 0,
              !digits.isEmpty,
              digits.allSatisfy({ ("0"..."9").contains($0) }),
              let number = Int(digits)
        else { return nil }
        return min(max(number - 1, 0), pageCount - 1)
    }

    /// Whether a key typed in the thumbnail list moves to the page field: letters and
    /// digits do.
    public static func startsInput(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}
