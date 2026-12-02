import Foundation

/// One entry of a PDF's outline (bookmarks), e.g. a Beamer section (LAY-12).
public struct OutlineEntry: Sendable, Hashable, Identifiable {
    /// The entry's position in the whole outline, read from top to bottom with all levels open.
    public let id: Int
    public let title: String
    /// The page the entry jumps to; `nil` if it has no destination in this PDF.
    public let page: Int?
    public let children: [OutlineEntry]
}

/// The outline of a PDF, as the navigator's contents show it (LAY-12). Empty if the PDF has none.
public struct DocumentOutline: Sendable, Equatable {
    /// An entry as read from the PDF, before the outline numbers it.
    public struct Item: Sendable, Equatable {
        public let title: String
        public let page: Int?
        public let children: [Item]

        public init(title: String, page: Int?, children: [Item] = []) {
            self.title = title
            self.page = page
            self.children = children
        }
    }

    /// The top-level entries.
    public let entries: [OutlineEntry]

    public static let empty = DocumentOutline([], pageCount: 0)

    public var isEmpty: Bool { entries.isEmpty }

    /// Pages outside `0..<pageCount` count as no destination. Titles lose line breaks and
    /// surrounding spaces, which PDF producers leave in them.
    public init(_ items: [Item], pageCount: Int) {
        var nextID = 0
        func entries(_ items: [Item]) -> [OutlineEntry] {
            items.map { item in
                let id = nextID
                nextID += 1
                return OutlineEntry(
                    id: id,
                    title: Self.cleanTitle(item.title),
                    page: item.page.flatMap { (0..<pageCount).contains($0) ? $0 : nil },
                    children: entries(item.children)
                )
            }
        }
        self.entries = entries(items)
    }

    /// The current entry and the entries it is nested in, outermost first; empty if no entry
    /// starts on or before `page`. The current entry is the one whose page is the closest on
    /// or before `page`; of entries on the same page the last, which is the deepest when a
    /// section and its first subsection start there. Not by position alone, so an outline
    /// whose entries are not in page order still finds the right one.
    public func path(toCurrentEntryOnPage page: Int) -> [OutlineEntry.ID] {
        var best: (page: Int, path: [OutlineEntry.ID])?
        var path: [OutlineEntry.ID] = []
        func visit(_ entries: [OutlineEntry]) {
            for entry in entries {
                path.append(entry.id)
                if let start = entry.page, start <= page, start >= best?.page ?? .min {
                    best = (start, path)
                }
                visit(entry.children)
                path.removeLast()
            }
        }
        visit(entries)
        return best?.path ?? []
    }

    /// The entry with this ID, at any level.
    public func entry(withID id: OutlineEntry.ID) -> OutlineEntry? {
        func find(in entries: [OutlineEntry]) -> OutlineEntry? {
            // IDs grow from top to bottom: the entry is in the last sibling that starts before it.
            guard let candidate = entries.last(where: { $0.id <= id }) else { return nil }
            return candidate.id == id ? candidate : find(in: candidate.children)
        }
        return find(in: entries)
    }

    private static func cleanTitle(_ title: String) -> String {
        title.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
