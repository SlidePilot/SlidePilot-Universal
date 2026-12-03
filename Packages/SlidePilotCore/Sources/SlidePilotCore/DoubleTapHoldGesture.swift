import CoreGraphics
import Foundation

/// Recognizes a double tap whose second touch stays down: the touch gesture that points
/// on a slide (PTR-01 on the presenter's current slide, REM-07 on the remote controller).
/// The second touch points once it is clearly no tap: it moved at least `tapMovement` or
/// was held longer than `tapDuration` (changed 2026-12-03: before, it pointed at once, so a
/// plain double tap showed the pointer for a moment). Dragging it moves the pointer, lifting
/// it hides the pointer. A second touch that lifts as a tap is a plain double tap (CUR-06).
///
/// Feed it one finger's touches in order. Times are seconds on any monotonic clock, points
/// are in one coordinate space. A finger that stays still sends no events: call
/// `held(until:)` at `pointingDeadline` so a held touch starts pointing.
public struct DoubleTapHoldGesture: Sendable, Equatable {
    /// A touch that moves less than this (points) is a tap.
    public static let tapMovement = 12.0
    /// A tap lasts at most this long (seconds).
    public static let tapDuration = 0.3
    /// The second touch starts within this time after the first tap ends …
    public static let doubleTapInterval = 0.35
    /// … and this close to it (points).
    public static let doubleTapDistance = 40.0

    private struct Touch: Sendable, Equatable {
        let start: CGPoint
        let startTime: Double
        let isSecondTouch: Bool
        var isPointing = false
        var isCancelled = false
    }

    private struct Tap: Sendable, Equatable {
        let point: CGPoint
        let time: Double
    }

    private var touch: Touch?
    private var lastTap: Tap?

    public init() {}

    /// Whether the current touch is the second touch of a double tap: it points once it is
    /// no tap, or ends as a plain double tap.
    public var isSecondTouch: Bool { touch?.isSecondTouch == true && touch?.isCancelled == false }

    /// Whether the current touch points.
    public var isPointing: Bool { touch?.isPointing == true && touch?.isCancelled == false }

    /// Whether a touch is down and not cancelled.
    public var isTracking: Bool { touch != nil && touch?.isCancelled == false }

    /// When a second touch that stays still starts pointing; `nil` if the touch is no second
    /// touch or already points.
    public var pointingDeadline: Double? {
        guard let touch, touch.isSecondTouch, !touch.isPointing, !touch.isCancelled else { return nil }
        return touch.startTime + Self.tapDuration
    }

    /// A finger touched down at `point`. Returns whether this is the second touch of a
    /// double tap.
    @discardableResult
    public mutating func began(at point: CGPoint, time: Double) -> Bool {
        let isSecondTouch = isSecondTap(at: point, time: time)
        touch = Touch(start: point, startTime: time, isSecondTouch: isSecondTouch)
        lastTap = nil
        return isSecondTouch
    }

    /// The finger moved to `point`. Returns whether the touch points.
    @discardableResult
    public mutating func moved(to point: CGPoint, time: Double) -> Bool {
        guard let touch else { return false }
        startPointing(if: Self.distance(touch.start, point) >= Self.tapMovement || time - touch.startTime > Self.tapDuration)
        return isPointing
    }

    /// The finger has not moved until `time`. Returns whether the touch points.
    @discardableResult
    public mutating func held(until time: Double) -> Bool {
        guard let touch else { return false }
        startPointing(if: time - touch.startTime > Self.tapDuration)
        return isPointing
    }

    /// The finger lifted at `point`. A short touch that barely moved counts as the first tap
    /// of a double tap; the second touch does not, so a triple tap points only once.
    ///
    /// Returns whether the touch was the second tap of a plain double tap: it never pointed,
    /// was no longer than a tap and barely moved (the curtain, CUR-06).
    @discardableResult
    public mutating func ended(at point: CGPoint, time: Double) -> Bool {
        defer { touch = nil }
        guard let touch, !touch.isCancelled else {
            lastTap = nil
            return false
        }
        let isTap = !touch.isPointing
            && Self.distance(touch.start, point) < Self.tapMovement
            && time - touch.startTime <= Self.tapDuration
        if touch.isSecondTouch {
            lastTap = nil
            return isTap
        }
        lastTap = isTap ? Tap(point: point, time: time) : nil
        return false
    }

    /// The touch was taken over (a second finger, a pinch, the system): it is no tap, and a
    /// pointer it showed ends. Returns whether it pointed.
    @discardableResult
    public mutating func cancel() -> Bool {
        lastTap = nil
        guard var touch, !touch.isCancelled else { return false }
        touch.isCancelled = true
        self.touch = touch
        return touch.isPointing
    }

    private mutating func startPointing(if isNoTap: Bool) {
        guard isNoTap, var touch, touch.isSecondTouch, !touch.isCancelled else { return }
        touch.isPointing = true
        self.touch = touch
    }

    private func isSecondTap(at point: CGPoint, time: Double) -> Bool {
        guard let lastTap else { return false }
        return time - lastTap.time <= Self.doubleTapInterval
            && Self.distance(point, lastTap.point) <= Self.doubleTapDistance
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(b.x - a.x, b.y - a.y)
    }
}
