import CoreGraphics
import SlidePilotCore
import Testing

@Suite
struct PresenterWindowSizeTests {
    // DOC-04: a new presenter window opens at 1400 × 900 when the screen has room.
    @Test func usesThePreferredSizeOnALargeScreen() {
        let size = PresenterWindowSize.size(forVisibleScreen: CGSize(width: 2560, height: 1410))
        #expect(size == CGSize(width: 1400, height: 900))
    }

    // DOC-04: on a smaller screen it takes the visible area, per dimension.
    @Test func fitsASmallerScreen() {
        #expect(PresenterWindowSize.size(forVisibleScreen: CGSize(width: 1280, height: 775))
            == CGSize(width: 1280, height: 775))
        #expect(PresenterWindowSize.size(forVisibleScreen: CGSize(width: 1512, height: 863.5))
            == CGSize(width: 1400, height: 863))
    }

    @Test func unknownScreenGivesThePreferredSize() {
        #expect(PresenterWindowSize.size(forVisibleScreen: .zero) == PresenterWindowSize.preferred)
    }

    // The presentation window outside full screen (DOC-05): centered, at most the visible frame.
    @Test func frameIsCenteredInTheVisibleFrame() {
        let visible = CGRect(x: 1512, y: 0, width: 2560, height: 1410)
        #expect(PresenterWindowSize.frame(centeredIn: visible) == CGRect(x: 2092, y: 255, width: 1400, height: 900))
    }

    @Test func frameFillsASmallScreen() {
        let visible = CGRect(x: 0, y: 25, width: 1280, height: 775)
        #expect(PresenterWindowSize.frame(centeredIn: visible) == visible)
    }
}
