#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// A horizontal two-finger swipe on the presenter's current slide (NAV-01, NAV-10). The
/// decision is `TwoFingerSwipe` (SlidePilotCore); this only feeds it the touches.
///
/// Put it behind the slide. Its recognizer sits on the window, outside SwiftUI's gestures:
/// real fingers never land together, so the first one starts a stroke on the drawing canvas
/// or a pinch before the second lands, and SwiftUI then gives its gestures over the slide no
/// more touches. On the window the recognizer sees every touch that starts on the slide and
/// is never prevented, and it never prevents or delays anything itself.
struct TwoFingerSwipeArea: UIViewRepresentable {
    let isEnabled: Bool
    /// Asked when the second finger lands and when the swipe ends: a zoomed slide moves
    /// instead of swiping.
    let isZoomed: @MainActor () -> Bool
    /// Two fingers are on the slide: the one-finger swipe leaves this movement alone.
    let touchedWithTwoFingers: @MainActor () -> Void
    let swiped: @MainActor (TwoFingerSwipe.Direction) -> Void

    func makeUIView(context: Context) -> TwoFingerSwipeAnchorView {
        let view = TwoFingerSwipeAnchorView()
        update(view)
        return view
    }

    func updateUIView(_ view: TwoFingerSwipeAnchorView, context: Context) {
        update(view)
    }

    private func update(_ view: TwoFingerSwipeAnchorView) {
        let recognizer = view.recognizer
        recognizer.isZoomed = isZoomed
        recognizer.touchedWithTwoFingers = touchedWithTwoFingers
        recognizer.swiped = swiped
        if recognizer.isEnabled != isEnabled {
            recognizer.isEnabled = isEnabled
        }
    }

    static func dismantleUIView(_ view: TwoFingerSwipeAnchorView, coordinator: ()) {
        view.detach()
    }
}

/// Marks the slide's area and keeps the recognizer on its window. It takes no touches itself.
final class TwoFingerSwipeAnchorView: UIView, UIGestureRecognizerDelegate {
    let recognizer = TwoFingerSwipeRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        recognizer.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if recognizer.view !== window {
            detach()
            window?.addGestureRecognizer(recognizer)
        }
    }

    func detach() {
        recognizer.view?.removeGestureRecognizer(recognizer)
    }

    /// Only fingers that land on the slide count.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard window != nil, !isHidden else { return false }
        return bounds.contains(touch.location(in: self))
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// Follows exactly two fingers and swipes when the first of them lifts. A third finger
/// anywhere (the system's undo and redo) makes it fail; Pencil touches are ignored.
final class TwoFingerSwipeRecognizer: UIGestureRecognizer {
    var isZoomed: @MainActor () -> Bool = { false }
    var touchedWithTwoFingers: @MainActor () -> Void = {}
    var swiped: @MainActor (TwoFingerSwipe.Direction) -> Void = { _ in }
    private var fingers: [UITouch] = []
    private var swipe: TwoFingerSwipe?

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    // Only watches: the canvas, the pinch and the one-finger swipe keep working, and they
    // cannot stop it either.
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers.append(contentsOf: touches)
        guard fingers.count <= 2, !hasThirdFinger(event) else {
            state = .failed
            return
        }
        if fingers.count == 2 {
            let (first, second) = locations()
            swipe = TwoFingerSwipe(first, second, slideIsZoomed: isZoomed())
            touchedWithTwoFingers()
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
        touchedWithTwoFingers()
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
        touchedWithTwoFingers()
        // A pinch that zoomed on the way was no swipe.
        if let direction = swipe?.direction, !isZoomed() {
            state = .ended
            swiped(direction)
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
    }

    /// A finger outside the slide counts too: the system's three-finger undo may start beside
    /// it.
    private func hasThirdFinger(_ event: UIEvent) -> Bool {
        let down = event.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }
        return (down?.count ?? 0) > 2
    }

    private func locations() -> (CGPoint, CGPoint) {
        (fingers[0].location(in: view), fingers[1].location(in: view))
    }
}
#endif
