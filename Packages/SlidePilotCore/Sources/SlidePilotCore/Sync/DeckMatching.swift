import Foundation

/// How sure it is that two fingerprints belong to the same deck (ADR 0025).
public enum DeckMatch: Sendable, Equatable {
    case none
    /// Ask once.
    case weak
    /// Attach silently.
    case strong
}

/// The numbers and names behind the matching rules, confirmed by the tests (ADR 0025, amendment).
/// A wrong strong match gives a deck the notes of another one, a miss only opens it without
/// synced data, so in doubt they are strict.
enum DeckMatchRules {
    /// Fewer pages with a hash than this on a side count as a PDF without text.
    static let minimumHashedPages = 3
    static let strongOverlap = 0.8
    /// Enough for a strong match together with the same own name, title or folders.
    static let supportedStrongOverlap = 0.5
    static let weakOverlap = 0.3
    /// How far the page counts may differ, in percent of the larger one, for a weak match by name.
    static let pageCountTolerancePercentage = 20
    /// How much higher the best candidate's overlap must be than the next one's.
    static let overlapLead = 0.2

    /// Words of file names and titles that say nothing about the deck, without case and accents.
    static let genericNames: Set<String> = [
        "main", "slides", "presentation", "talk", "lecture", "document", "untitled", "beamer",
        "folien", "vortrag", "praesentation", "prasentation",
        // Titles that apps write into exported PDFs, like "PowerPoint Presentation".
        "powerpoint", "microsoft", "keynote",
    ]
    /// Words that mark a version or copy of a file; numbers are ignored anyway.
    static let versionWords: Set<String> = [
        "v", "version", "rev", "draft", "final", "new", "copy", "kopie", "copie", "of", "von", "de",
    ]
}

extension DeckFingerprint {
    /// Compares two fingerprints with the rules of ADR 0025. Symmetric. The only place that
    /// decides between strong, weak and none.
    public func match(with other: DeckFingerprint) -> DeckMatch {
        if isExactMatch(with: other) { return .strong }
        let overlap = overlap(with: other)
        let sharesName = nameKey == other.nameKey
        let isGeneric = Self.isGenericName(nameKey)
        let sharesOwnName = sharesName && !isGeneric
        let sharesTitle = titleKey != nil && titleKey == other.titleKey
        let sharesFolders = !folderNames.isEmpty && folderKeys == other.folderKeys

        if hasText(comparableWith: other) {
            let isSimilar = overlap >= DeckMatchRules.strongOverlap
                || overlap >= DeckMatchRules.supportedStrongOverlap && (sharesOwnName || sharesTitle || sharesFolders)
            // A similar PDF with another name may be another version of the deck, so the app asks.
            // A generic name is enough here: the evidence is the overlap, not the name.
            if isSimilar, sharesName { return .strong }
        } else if sharesOwnName, pageCount == other.pageCount, sharesTitle || sharesFolders {
            return .strong
        }

        let isWeak = overlap >= DeckMatchRules.weakOverlap
            || sharesOwnName && hasSimilarPageCount(to: other)
            || sharesTitle
            || sharesName && isGeneric && sharesFolders && pageCount == other.pageCount
        return isWeak ? .weak : .none
    }

    /// The same text on every page, digits included, with enough pages that have text: a copied,
    /// renamed or moved file. Decks that differ only in numbers, like two reports from one
    /// template, are not exact.
    public func isExactMatch(with other: DeckFingerprint) -> Bool {
        hasText(comparableWith: other) && pageCount == other.pageCount && pageHashes == other.pageHashes
            && textHash != nil && textHash == other.textHash
    }

    /// The one candidate to attach (strong) or to ask about (weak), or `nil`. Exact matches come
    /// first, and the file name decides among them. Then a single strong match wins that no other
    /// match overlaps more. Otherwise the best one must be clearly ahead of every other match.
    public func bestMatch<ID>(among candidates: [(id: ID, fingerprint: DeckFingerprint)]) -> (id: ID, match: DeckMatch)? {
        let exact = candidates.filter { isExactMatch(with: $0.fingerprint) }
        if !exact.isEmpty {
            let named = exact.count == 1 ? exact : exact.filter { $0.fingerprint.nameKey == nameKey }
            return named.count == 1 ? (named[0].id, .strong) : nil
        }

        let matches = candidates
            .map { (id: $0.id, match: match(with: $0.fingerprint), overlap: overlap(with: $0.fingerprint)) }
            .filter { $0.match != .none }
            .sorted { $0.overlap > $1.overlap }
        guard let best = matches.first else { return nil }
        let strong = matches.filter { $0.match == .strong }
        if strong.count == 1, strong[0].overlap >= best.overlap { return (strong[0].id, .strong) }
        // The tolerance only absorbs rounding, so that 1.0 is 0.2 ahead of 0.8.
        if matches.count > 1, best.overlap - matches[1].overlap < DeckMatchRules.overlapLead - 1e-9 { return nil }
        return (best.id, best.match)
    }

    /// The equal page hashes (as a multiset) divided by the larger number of hashed pages;
    /// 0 if the hashes are not comparable.
    func overlap(with other: DeckFingerprint) -> Double {
        guard algorithm == other.algorithm else { return 0 }
        let larger = max(hashedPageCount, other.hashedPageCount)
        guard larger > 0 else { return 0 }
        var remaining: [String: Int] = [:]
        for case let hash? in pageHashes { remaining[hash, default: 0] += 1 }
        var equal = 0
        for case let hash? in other.pageHashes {
            guard let count = remaining[hash], count > 0 else { continue }
            remaining[hash] = count - 1
            equal += 1
        }
        return Double(equal) / Double(larger)
    }

    /// Whether `name` (a title, or a file name without extension) consists only of
    /// generic and version words, numbers and punctuation, like "main", "Slides-v2" or "Copy of
    /// presentation (1)".
    static func isGenericName(_ name: String) -> Bool {
        let words = key(of: name)
            .folding(options: .diacriticInsensitive, locale: nil)
            .split { !$0.isLetter }
            .map(String.init)
        return words.allSatisfy { DeckMatchRules.genericNames.contains($0) || DeckMatchRules.versionWords.contains($0) }
    }

    private var hashedPageCount: Int { pageHashes.count { $0 != nil } }

    private func hasText(comparableWith other: DeckFingerprint) -> Bool {
        algorithm == other.algorithm
            && min(hashedPageCount, other.hashedPageCount) >= DeckMatchRules.minimumHashedPages
    }

    private func hasSimilarPageCount(to other: DeckFingerprint) -> Bool {
        abs(pageCount - other.pageCount) * 100
            <= max(pageCount, other.pageCount) * DeckMatchRules.pageCountTolerancePercentage
    }

    private var nameKey: String {
        let key = Self.key(of: fileName)
        return key.hasSuffix(".pdf") ? String(key.dropLast(4)) : key
    }

    /// `nil` also for a generic title, which is no sign of the same deck.
    private var titleKey: String? {
        title.flatMap { Self.isGenericName($0) ? nil : Self.key(of: $0) }
    }
    private var folderKeys: [String] { folderNames.map(Self.key) }

    /// `text` as names are compared: without case, Unicode form and extra whitespace.
    private static func key(of text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
