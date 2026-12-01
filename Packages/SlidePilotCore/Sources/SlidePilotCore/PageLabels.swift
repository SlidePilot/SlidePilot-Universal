import Foundation

/// The page labels of a PDF (NAV-10). Beamer labels each page with the slide number the
/// audience sees, so all build steps of a frame share one.
public struct PageLabels: Sendable, Equatable {
    /// One per page; an empty one is a page without a label.
    private let labels: [String]
    /// The first page of each label, compared case-insensitively.
    private let pages: [String: Int]

    /// `nil` if the labels say nothing that the page numbers don't, or cannot be trusted:
    /// on split-notes decks (`hasSplitNotes`) pgfpages shifts the labels to other pages.
    ///
    /// Also refused are numbers that jump back to anything but the start of a new count
    /// (appendix), as in split-notes decks that are opened without a split position.
    public init?(_ labels: [String?], hasSplitNotes: Bool) {
        let labels = labels.map { ($0 ?? "").trimmingCharacters(in: .whitespaces) }
        guard !hasSplitNotes,
              labels.contains(where: { !$0.isEmpty }),
              labels != labels.indices.map({ String($0 + 1) })
        else { return nil }
        for (label, next) in zip(labels, labels.dropFirst()) {
            if let number = Int(label), let nextNumber = Int(next), nextNumber < number, nextNumber > 1 {
                return nil
            }
        }
        self.labels = labels
        var pages: [String: Int] = [:]
        for (page, label) in labels.enumerated() where !label.isEmpty {
            pages[label.lowercased()] = pages[label.lowercased()] ?? page
        }
        self.pages = pages
    }

    /// The label of `page`; `nil` if it has none.
    public func label(ofPage page: Int) -> String? {
        guard labels.indices.contains(page), !labels[page].isEmpty else { return nil }
        return labels[page]
    }

    /// The first page with exactly this label, ignoring case.
    public func firstPage(labeled text: String) -> Int? {
        pages[text.trimmingCharacters(in: .whitespaces).lowercased()]
    }

    /// Whether some neighboring pages share a label, so the labels count frames.
    var countFrames: Bool {
        zip(labels, labels.dropFirst()).contains { !$0.isEmpty && $0 == $1 }
    }

    /// The labels to reserve room for: the longest number and, as letters differ in width,
    /// the longest others. Capped, so an unusual label does not squeeze the thumbnails.
    public var longest: [String] {
        let unique = Set(labels.map { String($0.prefix(8)) })
        let byLength = unique.sorted { ($0.count, $0) > ($1.count, $1) }
        let isNumber = { (label: String) in label.allSatisfy(\.isNumber) }
        return Array(byLength.filter(isNumber).prefix(1) + byLength.filter { !isNumber($0) }.prefix(3))
    }
}
