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

/// Real fingers, unlike a simulator: they land and lift one after the other, one leads, and
/// the contact points wobble.
@Suite("Two-finger swipe with real fingers (NAV-01, NAV-10)")
struct TwoFingerSwipeRealFingerTests {
    /// Index and middle finger side by side, about 60 points apart.
    private let first = CGPoint(x: 400, y: 500)
    private let second = CGPoint(x: 460, y: 510)

    /// Moves both fingers left by `distance` in `steps`, the second trailing by up to `lag`
    /// points in the middle of the movement, with a wobble of `wobble` points.
    private func swipe(left distance: Double, steps: Int = 8, lag: Double, wobble: Double) -> TwoFingerSwipe {
        var swipe = TwoFingerSwipe(first, second, slideIsZoomed: false)
        for step in 1...steps {
            let fraction = Double(step) / Double(steps)
            let trailing = lag * sin(fraction * .pi)
            let jitter = step.isMultiple(of: 2) ? wobble : -wobble
            swipe.moved(
                CGPoint(x: first.x - distance * fraction + jitter, y: first.y - jitter),
                CGPoint(x: second.x - distance * fraction + trailing - jitter, y: second.y + jitter)
            )
        }
        return swipe
    }

    @Test func aLeadingFingerAndWobbleStillSwipe() {
        let swipe = swipe(left: 120, lag: 12, wobble: 3)
        #expect(!swipe.isRejected)
        #expect(swipe.direction == .forward)
    }

    @Test func aQuickFlickWithFewSamplesSwipes() {
        // Two touch updates, the lifting finger's last location ending it.
        let swipe = swipe(left: 90, steps: 2, lag: 0, wobble: 4)
        #expect(swipe.direction == .forward)
    }

    @Test func theSecondFingerLandingLaterStartsTheSwipeThere() {
        // The first finger already moved 30 points alone (in draw mode a stroke began); the
        // swipe counts from where the second finger landed.
        var swipe = TwoFingerSwipe(CGPoint(x: 370, y: 500), CGPoint(x: 460, y: 505), slideIsZoomed: false)
        swipe.moved(CGPoint(x: 330, y: 502), CGPoint(x: 410, y: 507))
        swipe.moved(CGPoint(x: 290, y: 503), CGPoint(x: 365, y: 506))
        #expect(swipe.direction == .forward)
    }

    @Test func aRealPinchIsStillNoSwipe() {
        // The fingers spread by a third while the hand drifts left.
        var swipe = TwoFingerSwipe(first, second, slideIsZoomed: false)
        swipe.moved(CGPoint(x: 350, y: 500), CGPoint(x: 430, y: 512))
        swipe.moved(CGPoint(x: 300, y: 495), CGPoint(x: 400, y: 515))
        #expect(swipe.isRejected)
        #expect(swipe.direction == nil)
    }

    @Test func aSwipeRightWithALeadingFingerGoesBack() {
        var swipe = TwoFingerSwipe(first, second, slideIsZoomed: false)
        // The right finger leads by 14 points, then the left one catches up.
        swipe.moved(CGPoint(x: 420, y: 501), CGPoint(x: 494, y: 509))
        swipe.moved(CGPoint(x: 470, y: 503), CGPoint(x: 535, y: 508))
        #expect(swipe.direction == .backward)
    }
}
