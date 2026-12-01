import SlidePilotCore
import Testing

/// LAY-11: 11 pages in 4 columns, so the last row has 3 pages (8, 9, 10).
@Suite
struct SlideOverviewGridTests {
    private let grid = SlideOverviewGrid(pageCount: 11, columns: 4)

    @Test(arguments: [(0, 1), (3, 4), (9, 10), (10, 10)])
    func rightContinuesOnTheNextRow(from: Int, to: Int) {
        #expect(grid.page(after: .right, from: from) == to)
    }

    @Test(arguments: [(0, 0), (1, 0), (4, 3)])
    func leftContinuesOnThePreviousRow(from: Int, to: Int) {
        #expect(grid.page(after: .left, from: from) == to)
    }

    @Test(arguments: [(0, 0), (3, 3), (4, 0), (10, 6)])
    func upKeepsTheColumn(from: Int, to: Int) {
        #expect(grid.page(after: .up, from: from) == to)
    }

    // Below page 7 the last row has no page, so the last one is selected.
    @Test(arguments: [(0, 4), (6, 10), (7, 10), (8, 8), (10, 10)])
    func downKeepsTheColumnOrSelectsTheLastPage(from: Int, to: Int) {
        #expect(grid.page(after: .down, from: from) == to)
    }

    @Test func aFullLastRowHasNothingBelow() {
        let full = SlideOverviewGrid(pageCount: 8, columns: 4)
        #expect(full.page(after: .down, from: 5) == 5)
        #expect(full.page(after: .down, from: 3) == 7)
    }

    @Test func aSelectionOutsideTheDeckIsClamped() {
        #expect(grid.clamped(40) == 10)
        #expect(grid.clamped(-1) == 0)
        #expect(grid.page(after: .left, from: 40) == 9)
    }

    @Test func singlePageAndEmptyDeckStayPut() {
        for count in [0, 1] {
            let grid = SlideOverviewGrid(pageCount: count, columns: 4)
            for move in [SlideOverviewGrid.Move.left, .right, .up, .down] {
                #expect(grid.page(after: move, from: 0) == 0)
            }
        }
    }

    @Test(arguments: [(800.0, 3), (680.0, 3), (679.0, 2), (220.0, 1), (100.0, 1), (0.0, 1)])
    func columnsFitTheWidth(width: Double, columns: Int) {
        let grid = SlideOverviewGrid(pageCount: 11, width: width, minimumItemWidth: 220, spacing: 10)
        #expect(grid.columns == columns)
    }

    @Test func invalidSizesGiveOneColumn() {
        #expect(SlideOverviewGrid(pageCount: 3, width: 100, minimumItemWidth: 0, spacing: 0).columns == 1)
        #expect(SlideOverviewGrid(pageCount: 3, width: -50, minimumItemWidth: 220, spacing: 10).columns == 1)
        #expect(SlideOverviewGrid(pageCount: 3, columns: 0).columns == 1)
    }
}
