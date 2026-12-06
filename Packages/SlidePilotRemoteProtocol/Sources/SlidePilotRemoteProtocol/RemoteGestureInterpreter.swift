import CoreGraphics
import Foundation
import SlidePilotCore

/// Turns single-finger touches (or mouse drags) on the controller's slide into commands
/// (REM-07): a horizontal swipe changes the slide, a double tap whose second touch is held
/// or dragged moves the pointer on the host, and a plain double tap is reported in
/// `endedWithDoubleTap` for the Curtain button's toggle (CUR-06). A touch that stays still
/// sends no events: call `held(time:)` at `pointingDeadline`.
///
/// Pinching is handled by the view; it calls `cancel()` so a pinch is never read as a swipe.
public struct RemoteGestureInterpreter: Sendable {
    /// A point in the view's coordinates (points).
    public struct Point: Sendable, Equatable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        var cgPoint: CGPoint { CGPoint(x: x, y: y) }
    }

    /// The shortest horizontal movement that counts as a swipe.
    public static let swipeDistance = 50.0
    /// A touch that moves less than this is a tap.
    public static let tapMovement = DoubleTapHoldGesture.tapMovement

    /// Double tap timing and hold, shared with the presenter's touch pointer (PTR-01).
    private var doubleTap = DoubleTapHoldGesture()
    /// Where the current touch started; a new start is a new touch.
    private var touchStart: Point?
    /// Where the current touch is on the slide, for a pointer that starts while it is held.
    private var slidePosition: PointerPosition?

    public init() {}

    /// Whether the current touch moves the pointer.
    public var isMovingPointer: Bool { doubleTap.isPointing }

    /// Whether the current touch is the second touch of a double tap, from the moment it
    /// touches down: it may still point, so it does not move a zoomed slide (PRE-03).
    public var isSecondTouch: Bool { doubleTap.isSecondTouch }

    /// Whether a touch is down and neither ended nor cancelled.
    public var isTouching: Bool { touchStart != nil && doubleTap.isTracking }

    /// Whether the current touch started at `start`; a later touch started elsewhere.
    public func isTouch(startedAt start: Point) -> Bool { touchStart == start }

    /// When the current touch, if it stays still, starts moving the pointer (seconds).
    public var pointingDeadline: Double? { doubleTap.pointingDeadline }

    /// Whether the last touch that ended was the second tap of a plain double tap.
    public private(set) var endedWithDoubleTap = false

    /// The touch started at `start` and is now at `location`. `slidePosition` is `location`
    /// relative to the slide (0…1, origin top left).
    public mutating func moved(
        start: Point, location: Point, time: Double, slidePosition: PointerPosition
    ) -> [ControllerCommand] {
        if touchStart != start {
            touchStart = start
            doubleTap.began(at: start.cgPoint, time: time)
        }
        self.slidePosition = slidePosition
        return doubleTap.moved(to: location.cgPoint, time: time) ? [.pointerMoved(slidePosition)] : []
    }

    /// The touch has not moved until `time`; a held second touch starts the pointer.
    public mutating func held(time: Double) -> [ControllerCommand] {
        guard !doubleTap.isPointing, doubleTap.held(until: time), let slidePosition else { return [] }
        return [.pointerMoved(slidePosition)]
    }

    /// The touch ended at `location`.
    public mutating func ended(start: Point, location: Point, time: Double) -> [ControllerCommand] {
        defer {
            touchStart = nil
            slidePosition = nil
        }
        // A cancelled touch already finished its pointer.
        let isTracking = doubleTap.isTracking && touchStart == start
        let wasPointing = doubleTap.isPointing
        let isDoubleTap = doubleTap.ended(at: location.cgPoint, time: time)
        endedWithDoubleTap = isTracking && isDoubleTap
        guard isTracking else { return [] }
        if wasPointing {
            return [.pointerFinished]
        }
        let dx = location.x - start.x
        let dy = location.y - start.y
        if abs(dx) >= Self.swipeDistance, abs(dx) > abs(dy) {
            // Swiping to the left brings the next slide, like turning a page.
            return [dx < 0 ? .nextSlide : .previousSlide]
        }
        return []
    }

    /// A pinch started: the current touch is neither a swipe nor a tap. A pointer it moved
    /// is finished.
    public mutating func cancel() -> [ControllerCommand] {
        endedWithDoubleTap = false
        return doubleTap.cancel() ? [.pointerFinished] : []
    }
}
