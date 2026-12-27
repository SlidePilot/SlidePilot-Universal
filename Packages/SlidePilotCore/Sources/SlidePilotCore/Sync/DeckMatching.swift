import Foundation

/// How sure it is that two fingerprints belong to the same deck (ADR 0025), in ascending order.
public enum DeckMatch: Sendable, Comparable {
    case none
    /// Ask once.
    case weak
    /// Attach silently.
    case strong
}

/// What the contents of two PDFs say.
public enum DeckContentMatch: Sendable, CaseIterable {
    /// The same file, or exactly the same text.
    case identical
    /// Enough equal pages for the same deck after some changes, or for another version of it.
    case similar
    case loose
    case different
    /// Nothing to compare: no text, not read, or hashes of another algorithm.
    case unknown
}

/// What the names of two PDFs say, in ascending order.
enum DeckPlaceMatch: Comparable, CaseIterable {
    case other
    case sameName
    /// The same path in a storage that is the same on every device.
    case samePlace
}

/// The numbers and names behind the matching rules (ADR 0025).
enum DeckMatchRules {
    /// Fewer pages with text than this say too little to compare them page by page.
    static let minimumTextPages = 3
    static let similarOverlap = 0.5
    static let minimumEqualPages = 3
    static let looseOverlap = 0.3
    /// How far the page counts may differ, in percent of the larger one, for a match by name.
    static let pageCountTolerancePercentage = 20.0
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

    /// The decision matrix. Silent only if the content is identical, or if it is the same place
    /// and the content does not contradict; everything else that could fit asks.
    /// - Parameters:
    ///   - hasEqualPageCount: Both PDFs were read and have the same number of pages.
    ///   - hasOwnName: The file names are equal and not generic, and the page counts are close.
    ///   - hasSameTitle: The titles are equal and not generic.
    static func match(
        content: DeckContentMatch, place: DeckPlaceMatch, hasEqualPageCount: Bool, hasOwnName: Bool, hasSameTitle: Bool
    ) -> DeckMatch {
        switch (content, place) {
        case (.identical, _): .strong
        case (.similar, .samePlace): .strong
        case (.similar, _), (.loose, _): .weak
        case (.different, .samePlace): .weak
        case (.different, .sameName): hasOwnName ? .weak : .none
        case (.different, .other): .none
        case (.unknown, .samePlace): hasEqualPageCount ? .strong : .weak
        case (.unknown, .sameName): hasOwnName || hasSameTitle ? .weak : .none
        case (.unknown, .other): hasSameTitle ? .weak : .none
        }
    }
}

extension DeckFingerprint {
    /// Compares two fingerprints with the matrix of ADR 0025. Symmetric. The only place that
    /// decides between strong, weak and none.
    public func match(with other: DeckFingerprint) -> DeckMatch {
        sharesMatchKey(with: other) ? matrixMatch(with: other) : .none
    }

    /// Every sign that can lead to a match in the matrix: the file, its text, the text of a page,
    /// the name and the title, each as a number, sorted. Two decks without a common one never
    /// match, which is far cheaper to see than to compare them: every PDF without a record is
    /// compared with every record without a PDF after each fetch.
    func makeMatchKeys() -> [Int] {
        func key(_ kind: Int, _ text: String) -> Int {
            var hasher = Hasher()
            hasher.combine(kind)
            hasher.combine(text)
            return hasher.finalize()
        }
        var keys: Set = [key(0, nameKey)]
        if let titleKey { keys.insert(key(1, titleKey)) }
        if let fileHash { keys.insert(key(2, fileHash)) }
        if let textHash { keys.insert(key(3, textHash)) }
        for case let hash? in pageHashes.variants.joined() { keys.insert(key(4, hash)) }
        return keys.sorted()
    }

    private func sharesMatchKey(with other: DeckFingerprint) -> Bool {
        var (own, others) = (matchKeys[...], other.matchKeys[...])
        while let first = own.first, let second = others.first {
            if first == second { return true }
            if first < second { own.removeFirst() } else { others.removeFirst() }
        }
        return false
    }

    /// The matrix itself. Internal for the test that `match(with:)` always says the same.
    func matrixMatch(with other: DeckFingerprint) -> DeckMatch {
        let place = placeMatch(with: other)
        return DeckMatchRules.match(
            content: contentMatch(with: other), place: place,
            hasEqualPageCount: isContentRead && other.isContentRead && pageCount == other.pageCount,
            hasOwnName: place != .other && !Self.isGenericName(nameKey) && hasSimilarPageCount(to: other),
            hasSameTitle: titleKey != nil && titleKey == other.titleKey
        )
    }

    /// The one candidate to attach (strong) or to ask about (weak), or `nil`. Only the best result
    /// counts, then the best place, then identical content: the same path is the same file on every
    /// device, while an identical file elsewhere is another one. Several that are still left are
    /// told apart by their equal pages, and only if one is clearly ahead.
    public func bestMatch<ID>(among candidates: [(id: ID, fingerprint: DeckFingerprint)]) -> (id: ID, match: DeckMatch)? {
        let matches = candidates.map { (id: $0.id, fingerprint: $0.fingerprint, match: match(with: $0.fingerprint)) }
        guard let best = matches.map(\.match).max(), best != .none else { return nil }
        var left = matches.filter { $0.match == best }

        let bestPlace = left.map { placeMatch(with: $0.fingerprint) }.max()
        left = left.filter { placeMatch(with: $0.fingerprint) == bestPlace }

        let identical = left.filter { contentMatch(with: $0.fingerprint) == .identical }
        if !identical.isEmpty { left = identical }
        if left.count == 1 { return (left[0].id, best) }

        guard left.allSatisfy({ isComparable(with: $0.fingerprint) }) else { return nil }
        let ranked = left.map { (id: $0.id, overlap: overlap(with: $0.fingerprint)) }.sorted { $0.overlap > $1.overlap }
        // The tolerance only absorbs rounding, so that 1.0 is 0.2 ahead of 0.8.
        guard ranked[0].overlap - ranked[1].overlap >= DeckMatchRules.overlapLead - 1e-9 else { return nil }
        return (ranked[0].id, best)
    }

    /// Symmetric.
    public func contentMatch(with other: DeckFingerprint) -> DeckContentMatch {
        if let fileHash, fileHash == other.fileHash { return .identical }
        guard isContentRead, other.isContentRead, algorithm == other.algorithm, hasText || other.hasText else { return .unknown }
        guard hasText, other.hasText else { return .different }

        let hasSameText = pageCount == other.pageCount && textHash != nil && textHash == other.textHash
        // One or two equal pages can be a title slide of another deck.
        guard isComparable(with: other) else { return hasSameText ? .similar : .different }
        if hasSameText { return .identical }

        let results = pageComparisons(with: other)
        if results.contains(where: { $0.overlap >= DeckMatchRules.similarOverlap && $0.equal >= DeckMatchRules.minimumEqualPages }) {
            return .similar
        }
        return results.contains { $0.overlap >= DeckMatchRules.looseOverlap } ? .loose : .different
    }

    func placeMatch(with other: DeckFingerprint) -> DeckPlaceMatch {
        guard nameKey == other.nameKey else { return .other }
        guard let storage = location.storage, let otherStorage = other.location.storage,
            Self.key(of: storage) == Self.key(of: otherStorage),
            location.folderNames.map(Self.key) == other.location.folderNames.map(Self.key)
        else { return .sameName }
        return .samePlace
    }

    /// How much of the larger deck is also in the other one, from 0 to 1, in the variant of the
    /// page hashes that fits best; 0 if the hashes are not comparable.
    func overlap(with other: DeckFingerprint) -> Double {
        guard algorithm == other.algorithm else { return 0 }
        return pageComparisons(with: other).map(\.overlap).max() ?? 0
    }

    /// Whether `name` (a title, or a file name without extension) consists only of generic and
    /// version words, numbers and punctuation, like "main", "Slides-v2" or "Copy of presentation (1)".
    static func isGenericName(_ name: String) -> Bool {
        let words = key(of: name)
            .folding(options: .diacriticInsensitive, locale: nil)
            .split { !$0.isLetter }
            .map(String.init)
        return words.allSatisfy { DeckMatchRules.genericNames.contains($0) || DeckMatchRules.versionWords.contains($0) }
    }

    /// For each variant, the equal page hashes (as a multiset), also divided by the larger number
    /// of hashed pages.
    private func pageComparisons(with other: DeckFingerprint) -> [(equal: Int, overlap: Double)] {
        zip(pageHashes.variants, other.pageHashes.variants).map { first, second in
            var remaining: [String: Int] = [:]
            for case let hash? in first { remaining[hash, default: 0] += 1 }
            var equal = 0
            for case let hash? in second {
                guard let count = remaining[hash], count > 0 else { continue }
                remaining[hash] = count - 1
                equal += 1
            }
            let larger = max(first.count { $0 != nil }, second.count { $0 != nil })
            return (equal, larger == 0 ? 0 : Double(equal) / Double(larger))
        }
    }

    private var textPageCount: Int { pageHashes.allLines.count { $0 != nil } }

    /// Digits are text here, although they do not count in the page hashes.
    private var hasText: Bool { textHash != nil || textPageCount > 0 }

    private func isComparable(with other: DeckFingerprint) -> Bool {
        algorithm == other.algorithm && min(textPageCount, other.textPageCount) >= DeckMatchRules.minimumTextPages
    }

    private func hasSimilarPageCount(to other: DeckFingerprint) -> Bool {
        guard let pageCount, let otherCount = other.pageCount else { return false }
        // As floating point, which never overflows.
        let (smaller, larger) = (Double(min(pageCount, otherCount)), Double(max(pageCount, otherCount)))
        return smaller * 100 >= larger * (100 - DeckMatchRules.pageCountTolerancePercentage)
    }

    private var nameKey: String {
        let key = Self.key(of: location.fileName)
        return key.hasSuffix(".pdf") ? String(key.dropLast(4)) : key
    }

    /// `nil` also for a generic title, which is no sign of the same deck.
    private var titleKey: String? {
        title.flatMap { Self.isGenericName($0) ? nil : Self.key(of: $0) }
    }

    /// `text` as names are compared: without case, Unicode form and extra whitespace.
    private static func key(of text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
