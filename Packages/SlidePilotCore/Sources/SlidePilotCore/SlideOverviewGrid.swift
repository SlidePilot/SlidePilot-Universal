/// The slide overview's grid (LAY-11): how many columns fit and where the arrow keys move
/// the selection. Pages fill the rows in reading order; the last row may be shorter.
public struct SlideOverviewGrid: Sendable, Equatable {
    public enum Move: Sendable {
        case left, right, up, down
    }

    public let pageCount: Int
    public let columns: Int

    public init(pageCount: Int, columns: Int) {
        self.pageCount = max(pageCount, 0)
        self.columns = max(columns, 1)
    }

    /// As many columns of at least `minimumItemWidth` as fit into `width`, at least one.
    public init(pageCount: Int, width: Double, minimumItemWidth: Double, spacing: Double) {
        let slot = minimumItemWidth + spacing
        let fitting = slot > 0 ? (width + spacing) / slot : 1
        self.init(pageCount: pageCount, columns: fitting.isFinite ? Int(fitting) : 1)
    }

    /// `page` clamped to the deck, e.g. after a reload made it shorter.
    public func clamped(_ page: Int) -> Int {
        min(max(page, 0), max(pageCount - 1, 0))
    }

    /// The page selected after `move`. Left and right continue on the neighboring row; up and
    /// down keep the column. Down to a shorter last row selects the last page. At the edges
    /// the selection stays.
    public func page(after move: Move, from page: Int) -> Int {
        let page = clamped(page)
        switch move {
        case .left: return clamped(page - 1)
        case .right: return clamped(page + 1)
        case .up: return page < columns ? page : page - columns
        case .down:
            let isInLastRow = page / columns == clamped(pageCount - 1) / columns
            return isInLastRow ? page : clamped(page + columns)
        }
    }
}
