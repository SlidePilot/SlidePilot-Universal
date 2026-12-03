#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// A horizontal two-finger swipe on the presenter's current slide (NAV-01, NAV-10). The
/// decision is `TwoFingerSwipe` (SlidePilotCore); this only feeds it the touches.
///
/// A UIKit recognizer, because SwiftUI's gestures report one location, and this one must
/// run next to the pinch (PRE-03) and the drawing canvas without taking their touches.
struct TwoFingerSwipeGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    /// Asked when the second finger touches down: a zoomed slide moves instead of swiping.
    let isZoomed: @MainActor () -> Bool
    let swiped: @MainActor (TwoFingerSwipe.Direction) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> TwoFingerSwipeRecognizer {
        let recognizer = TwoFingerSwipeRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: TwoFingerSwipeRecognizer, context: Context) {
        recognizer.isZoomed = isZoomed
        if recognizer.isEnabled != isEnabled {
            recognizer.isEnabled = isEnabled
        }
    }

    func handleUIGestureRecognizerAction(_ recognizer: TwoFingerSwipeRecognizer, context: Context) {
        guard recognizer.state == .ended, let direction = recognizer.direction else { return }
        swiped(direction)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Only watches: the pinch, the canvas and the one-finger swipe keep their touches.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

/// Follows exactly two fingers and recognizes when the first of them lifts after a swipe.
/// It never delays or cancels touches. A third finger anywhere (the system's undo and redo)
/// makes it fail; Pencil touches are ignored.
final class TwoFingerSwipeRecognizer: UIGestureRecognizer {
    var isZoomed: @MainActor () -> Bool = { false }
    private(set) var direction: TwoFingerSwipe.Direction?
    private var fingers: [UITouch] = []
    private var swipe: TwoFingerSwipe?

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers.append(contentsOf: touches)
        guard fingers.count <= 2, !hasThirdFinger(event) else {
            state = .failed
            return
        }
        if fingers.count == 2 {
            let (first, second) = locations()
            swipe = TwoFingerSwipe(first, second, slideIsZoomed: isZoomed())
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard swipe != nil, fingers.count == 2 else { return }
        guard !hasThirdFinger(event) else {
            state = .failed
            return
        }
        let (first, second) = locations()
        swipe?.moved(first, second)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard swipe != nil, fingers.count == 2 else {
            // One finger alone lifted: no two-finger swipe.
            state = .failed
            return
        }
        // The lifting finger's last location counts, so a quick flick is not lost.
        let (first, second) = locations()
        swipe?.moved(first, second)
        if let swiped = swipe?.direction {
            direction = swiped
            state = .ended
        } else {
            state = .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func reset() {
        super.reset()
        fingers = []
        swipe = nil
        direction = nil
    }

    /// A finger outside this view counts too: the system's three-finger undo may start beside
    /// the slide.
    private func hasThirdFinger(_ event: UIEvent) -> Bool {
        let down = event.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }
        return (down?.count ?? 0) > 2
    }

    private func locations() -> (CGPoint, CGPoint) {
        (fingers[0].location(in: view), fingers[1].location(in: view))
    }
}
#endif
