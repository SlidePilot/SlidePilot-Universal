import CoreGraphics
import Testing
@testable import SlidePilotCore

@Suite("Two-finger swipe (NAV-01, NAV-10, PRE-03)")
struct TwoFingerSwipeTests {
    private let first = CGPoint(x: 300, y: 300)
    private let second = CGPoint(x: 400, y: 300)

    private func swipe(by dx: Double, _ dy: Double = 0, zoomed: Bool = false) -> TwoFingerSwipe {
        var swipe = TwoFingerSwipe(first, second, slideIsZoomed: zoomed)
        // In steps, like touches arrive.
        for step in 1...4 {
            let fraction = Double(step) / 4
            swipe.moved(
                CGPoint(x: first.x + dx * fraction, y: first.y + dy * fraction),
                CGPoint(x: second.x + dx * fraction, y: second.y + dy * fraction)
            )
        }
        return swipe
    }

    @Test func leftIsForwardAndRightIsBackward() {
        #expect(swipe(by: -80).direction == .forward)
        #expect(swipe(by: 80).direction == .backward)
    }

    @Test func untilTheFingersMoveFarEnoughThereIsNoSwipe() {
        #expect(TwoFingerSwipe(first, second, slideIsZoomed: false).direction == nil)
        #expect(swipe(by: -(TwoFingerSwipe.minimumDistance - 1)).direction == nil)
        #expect(swipe(by: -TwoFingerSwipe.minimumDistance).direction == .forward)
    }

    @Test func aMostlyVerticalMovementIsNoSwipe() {
        #expect(swipe(by: -60, 80).direction == nil)
        #expect(swipe(by: -80, 40).direction == .forward)
    }

    @Test func aZoomedSlideNeverSwipes() {
        // Two fingers move the zoomed slide instead (PRE-03).
        let swipe = swipe(by: -120, zoomed: true)
        #expect(swipe.isRejected)
        #expect(swipe.direction == nil)
    }

    @Test func aPinchIsNoSwipeEvenIfTheFingersComeBack() {
        var swipe = TwoFingerSwipe(first, second, slideIsZoomed: false)
        // Spread from 100 to 140 points, moving left.
        swipe.moved(CGPoint(x: 280, y: 300), CGPoint(x: 420, y: 300))
        #expect(swipe.isRejected)
        swipe.moved(CGPoint(x: 200, y: 300), CGPoint(x: 300, y: 300))
        #expect(swipe.direction == nil)
    }

    @Test func aSmallChangeInDistanceStillSwipes() {
        var swipe = TwoFingerSwipe(first, second, slideIsZoomed: false)
        // The second finger trails by 10 points: 10 % of the distance.
        swipe.moved(CGPoint(x: 240, y: 302), CGPoint(x: 330, y: 298))
        #expect(!swipe.isRejected)
        #expect(swipe.direction == .forward)
    }

    @Test func fingersCloseTogetherGetAnAbsoluteTolerance() {
        var swipe = TwoFingerSwipe(CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 300), slideIsZoomed: false)
        // 10 points is 25 % of 40, but within the absolute tolerance.
        swipe.moved(CGPoint(x: 240, y: 300), CGPoint(x: 290, y: 300))
        #expect(swipe.direction == .forward)
    }

    @Test func bothFingersMustMoveTheSameWay() {
        var resting = TwoFingerSwipe(CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 300), slideIsZoomed: false)
        // One finger rests, the other moves 90 points: the middle moves 45.
        resting.moved(CGPoint(x: 300, y: 300), CGPoint(x: 250, y: 300))
        #expect(resting.direction == nil)

        var rotating = TwoFingerSwipe(CGPoint(x: 300, y: 250), CGPoint(x: 300, y: 350), slideIsZoomed: false)
        // A turn: the fingers move in opposite directions.
        rotating.moved(CGPoint(x: 200, y: 260), CGPoint(x: 290, y: 345))
        #expect(rotating.direction == nil)
    }

    @Test func aPinchFromTheWholeSlideStartsBeyondTheSwipeTolerance() {
        let slop = 1 + TwoFingerSwipe.maximumSpreadChange
        #expect(TwoFingerSwipe.pinchScale(fromWholeSlide: 0.8) == 1)
        #expect(TwoFingerSwipe.pinchScale(fromWholeSlide: 1) == 1)
        #expect(TwoFingerSwipe.pinchScale(fromWholeSlide: slop) == 1)
        // Continuous at the edge, then proportional.
        #expect(abs(TwoFingerSwipe.pinchScale(fromWholeSlide: slop * 2) - 2) < 1e-9)
    }
}
