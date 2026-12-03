import CoreGraphics
import Foundation

/// Decides whether two fingers on the presenter's current slide swiped sideways (NAV-01,
/// NAV-10): outside draw mode that goes to the next or previous frame, in draw mode, where
/// one finger draws, to the next or previous slide.
///
/// Two fingers also pinch and move a zoomed slide (PRE-03), so a movement is a swipe only
/// on a slide at 100 %, when both fingers move the same horizontal way, mostly sideways,
/// and their distance barely changes. Once it looked like a pinch, it stays one.
///
/// Feed it both fingers' locations in one coordinate space and read `direction` when the
/// first finger lifts.
public struct TwoFingerSwipe: Sendable, Equatable {
    public enum Direction: Sendable, Equatable {
        /// Fingers moved left: the next frame or slide, like turning a page.
        case forward
        /// Fingers moved right.
        case backward
    }

    /// How far (points) the middle of the fingers moves sideways: the one-finger swipe's
    /// minimum distance, so both feel the same.
    public static let minimumDistance = 40.0
    /// How far (points) each finger moves sideways at least, in the same direction.
    public static let minimumFingerDistance = minimumDistance / 2
    /// How much the distance between the fingers may change, as a fraction of where it
    /// started, before the movement counts as a pinch. Real fingers do not move in step: one
    /// leads, the contact points wobble, and a flick spreads them, so this is generous; a pinch
    /// still moves the fingers apart or together much further, and in opposite directions.
    public static let maximumSpreadChange = 0.25
    /// The same change in points for fingers that start close together.
    public static let minimumSpreadTolerance = 20.0

    private struct Fingers: Sendable, Equatable {
        var first: CGPoint
        var second: CGPoint

        var middle: CGPoint { CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2) }
        var spread: Double { hypot(second.x - first.x, second.y - first.y) }
    }

    private let start: Fingers
    private var latest: Fingers
    /// The slide was zoomed, or the fingers pinched or turned around: no swipe this time.
    public private(set) var isRejected: Bool

    /// Two fingers touched down. On a zoomed slide they move it and never swipe.
    public init(_ first: CGPoint, _ second: CGPoint, slideIsZoomed: Bool) {
        start = Fingers(first: first, second: second)
        latest = start
        isRejected = slideIsZoomed
    }

    /// The fingers moved. A pinch rejects the swipe for good, even if the fingers come
    /// back together afterwards.
    public mutating func moved(_ first: CGPoint, _ second: CGPoint) {
        guard !isRejected else { return }
        latest = Fingers(first: first, second: second)
        let tolerance = max(start.spread * Self.maximumSpreadChange, Self.minimumSpreadTolerance)
        if abs(latest.spread - start.spread) > tolerance {
            isRejected = true
        }
    }

    /// The swipe the fingers made so far; `nil` if they did not swipe.
    public var direction: Direction? {
        guard !isRejected else { return nil }
        let dx = latest.middle.x - start.middle.x
        let dy = latest.middle.y - start.middle.y
        guard abs(dx) >= Self.minimumDistance, abs(dx) > abs(dy) else { return nil }
        let firstDX = latest.first.x - start.first.x
        let secondDX = latest.second.x - start.second.x
        // Both fingers go the same way; one finger resting while the other moves is no swipe.
        let sign = dx < 0 ? -1.0 : 1.0
        guard firstDX * sign >= Self.minimumFingerDistance, secondDX * sign >= Self.minimumFingerDistance else {
            return nil
        }
        return dx < 0 ? .forward : .backward
    }

    /// The scale a pinch that began at 100 % shows, for `fingerScale`, the change in the
    /// fingers' distance. Up to `maximumSpreadChange` the slide stays whole, so a swipe never
    /// zooms on the way; beyond it the zoom follows the fingers without a jump.
    public static func pinchScale(fromWholeSlide fingerScale: Double) -> Double {
        let slop = 1 + maximumSpreadChange
        return fingerScale <= slop ? 1 : fingerScale / slop
    }
}
