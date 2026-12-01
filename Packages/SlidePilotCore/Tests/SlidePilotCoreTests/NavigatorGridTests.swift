import SlidePilotCore
import Testing

@Suite struct NavigatorGridTests {
    @Test(arguments: [
        (0.0, 1), (139, 1), (140, 1), (291, 1), (292, 2), (443, 2), (444, 3), (596, 4), (748, 5),
    ])
    func columnsFillTheWidth(width: Double, columns: Int) {
        #expect(NavigatorGrid.columns(width: width, minimumItemWidth: 140, spacing: 12) == columns)
    }

    @Test(arguments: [-10.0, -.infinity, .infinity, .nan])
    func unusableWidthsGiveOneColumn(width: Double) {
        #expect(NavigatorGrid.columns(width: width, minimumItemWidth: 140, spacing: 12) == 1)
    }

    @Test func unusableItemWidthGivesOneColumn() {
        #expect(NavigatorGrid.columns(width: 400, minimumItemWidth: 0, spacing: 0) == 1)
    }
}
