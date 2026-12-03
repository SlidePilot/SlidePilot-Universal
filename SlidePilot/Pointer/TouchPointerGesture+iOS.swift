#if os(iOS)
import SlidePilotCore
import SwiftUI
import TipKit
import UIKit

/// The double tap and hold gesture on the presenter's current slide (PTR-01): the held
/// second touch of a double tap points, dragging moves the pointer, lifting hides it. A
/// plain double tap, whose second touch lifts at once, ends with `wasDoubleTap` (CUR-06):
/// one recognizer decides both, so a double tap never points and toggles at the same time.
///
/// A UIKit recognizer, because SwiftUI has no gesture that stays out of the way of swipes
/// and link taps until a touch turns out to be the second touch of a double tap. The timing
/// is `DoubleTapHoldGesture` (SlidePilotCore), shared with the remote controller (REM-07).
struct TouchPointerGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let began: () -> Void
    let moved: (CGPoint) -> Void
    /// The pointing ended; `true` if it was the second tap of a plain double tap.
    let ended: (_ wasDoubleTap: Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> DoubleTapHoldRecognizer {
        DoubleTapHoldRecognizer()
    }

    func updateUIGestureRecognizer(_ recognizer: DoubleTapHoldRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: DoubleTapHoldRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            began()
            moved(context.converter.localLocation)
        case .changed:
            moved(context.converter.localLocation)
        case .ended:
            ended(recognizer.endedWithDoubleTap)
        case .cancelled, .failed:
            ended(false)
        default:
            break
        }
    }
}

/// Feeds one finger's touches into `DoubleTapHoldGesture` and begins only for the held
/// second touch of a double tap. Until then it neither delays nor takes touches, so swipes,
/// link taps and video controls work as before.
final class DoubleTapHoldRecognizer: UIGestureRecognizer {
    private var gesture = DoubleTapHoldGesture()
    private var touch: UITouch?
    /// Whether the touch that ended was the second tap of a plain double tap.
    private(set) var endedWithDoubleTap = false

    init() {
        super.init(target: nil, action: nil)
        // Fingers and Pencil; trackpad and mouse point by hovering.
        allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        delaysTouchesEnded = false
    }

    private var isPointing: Bool { state == .began || state == .changed }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, touches.count == 1, let first = touches.first else {
            // A second finger (pinch, two-finger scroll) is no double tap.
            gesture.cancel()
            state = isPointing ? .cancelled : .failed
            return
        }
        touch = first
        endedWithDoubleTap = false
        if gesture.began(at: first.location(in: nil), time: first.timestamp) {
            state = .began
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch), isPointing else { return }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        let wasPointing = isPointing
        endedWithDoubleTap = gesture.ended(at: touch.location(in: nil), time: touch.timestamp)
        state = wasPointing ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        gesture.cancel()
        state = isPointing ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        // `gesture` keeps the last tap across touches; only the touch is forgotten.
        touch = nil
    }
}

/// Keeps link taps on the current slide apart from the double tap gestures (PTR-01, CUR-06).
/// A tap on a link follows it at once (changed 2026-12-03: links come first). The second
/// touch of a double tap does not follow a link, and a double tap whose first tap followed
/// a link does not toggle the curtain: a double tap on a link may point on the new slide,
/// but never turns the curtain on by surprise.
@MainActor
final class LinkTaps {
    private var isPointing = false
    private var lastPointingEnd: ContinuousClock.Instant?
    private var lastFollow: ContinuousClock.Instant?

    func follow(_ action: @MainActor () -> Void) {
        // The second touch of a double tap may end as a tap on the link; it does not follow.
        if isPointing { return }
        if let lastPointingEnd, ContinuousClock.now - lastPointingEnd < .milliseconds(100) { return }
        lastFollow = .now
        action()
    }

    /// Whether a link was followed so recently that a double tap ending now started on it.
    var followedLinkDuringDoubleTap: Bool {
        guard let lastFollow else { return false }
        return ContinuousClock.now - lastFollow < .seconds(DoubleTapHoldGesture.doubleTapInterval + 0.05)
    }

    func pointingBegan() {
        isPointing = true
    }

    func pointingEnded() {
        isPointing = false
        lastPointingEnd = .now
    }
}

extension EnvironmentValues {
    /// Set on the presenter's current slide on iPad and iPhone.
    @Entry var linkTaps: LinkTaps?
}

/// Explains the double tap and hold gesture, which cannot be guessed (PTR-01). Shown once
/// above the slides after the external display tip (`externalDisplayHint()`); invalidated
/// when it is dismissed or once the gesture has been used. On iPad it also names Show
/// Pointer, which only hover pointing needs; the Pointer menu has no hint of its own (#302).
struct TouchPointerTip: Tip {
    /// Whether the device can point by hovering (trackpad, mouse, Apple Pencil): iPad.
    var mentionsShowPointer = false

    var title: Text { Text("Point with your finger") }
    var message: Text? {
        if mentionsShowPointer {
            Text("Double-tap and hold the current slide to show the pointer to the audience. Drag to move it, lift your finger to hide it. With a trackpad, mouse or Apple Pencil, turn on Show Pointer.")
        } else {
            Text("Double-tap and hold the current slide to show the pointer to the audience. Drag to move it, lift your finger to hide it.")
        }
    }
    var image: Image? { Image(systemName: "hand.point.up.left") }
}
#endif
