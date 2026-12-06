#if os(iOS)
import SlidePilotCore
import SwiftUI
import TipKit
import UIKit

/// The double tap and hold gesture on the presenter's current slide (PTR-01): the second
/// touch of a double tap points once it moved or was held (it is no tap), dragging moves the
/// pointer, lifting hides it. A plain double tap, whose second touch lifts as a tap, ends
/// with `wasDoubleTap` (CUR-06) and never shows the pointer: one recognizer decides both.
///
/// A UIKit recognizer, because SwiftUI has no gesture that stays out of the way of swipes
/// and link taps until a touch turns out to be the second touch of a double tap. The timing
/// is `DoubleTapHoldGesture` (SlidePilotCore), shared with the remote controller (REM-07).
struct TouchPointerGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    /// A touch began; `true` for the second touch of a double tap, which may still end as a
    /// plain double tap.
    let touchBegan: (_ isSecondTouch: Bool) -> Void
    /// All fingers lifted or the touch was taken over.
    let touchesFinished: () -> Void
    let began: () -> Void
    let moved: (CGPoint) -> Void
    /// The pointing or the double tap ended; `true` if it was a plain double tap.
    let ended: (_ wasDoubleTap: Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> DoubleTapHoldRecognizer {
        DoubleTapHoldRecognizer()
    }

    func updateUIGestureRecognizer(_ recognizer: DoubleTapHoldRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        recognizer.touchBegan = touchBegan
        recognizer.touchesFinished = touchesFinished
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

/// Feeds one finger's touches into `DoubleTapHoldGesture`. It begins only once the second
/// touch of a double tap moved or was held, and recognizes a plain double tap when that
/// touch lifts. Until then it neither delays nor takes touches, so swipes, link taps and
/// video controls work as before. It begins before a swipe (12 points before 40). A zoomed
/// slide's pan would begin first (about 10 points), so the pan does not begin during a
/// second touch (`touchIsSecondOfDoubleTap`, PRE-03).
final class DoubleTapHoldRecognizer: UIGestureRecognizer {
    private var gesture = DoubleTapHoldGesture()
    private var touch: UITouch?
    /// Starts the pointer of a second touch that stays still, which sends no events.
    private var holdCheck: Task<Void, Never>?
    /// Whether the touch that ended was the second tap of a plain double tap.
    private(set) var endedWithDoubleTap = false
    var touchBegan: (_ isSecondTouch: Bool) -> Void = { _ in }
    var touchesFinished: () -> Void = {}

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
        let isSecondTouch = gesture.began(at: first.location(in: nil), time: first.timestamp)
        touchBegan(isSecondTouch)
        if isSecondTouch {
            scheduleHoldCheck()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        if isPointing {
            state = .changed
        } else if gesture.moved(to: touch.location(in: nil), time: touch.timestamp) {
            state = .began
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        let wasPointing = isPointing
        endedWithDoubleTap = gesture.ended(at: touch.location(in: nil), time: touch.timestamp)
        // A plain double tap is recognized too, so the curtain can toggle (CUR-06).
        state = wasPointing || endedWithDoubleTap ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        gesture.cancel()
        state = isPointing ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        // `gesture` keeps the last tap across touches; only the touch is forgotten.
        touch = nil
        holdCheck?.cancel()
        holdCheck = nil
        touchesFinished()
    }

    private func scheduleHoldCheck() {
        guard let deadline = gesture.pointingDeadline else { return }
        holdCheck?.cancel()
        holdCheck = Task { [weak self] in
            // Touch timestamps count system uptime.
            let wait = deadline - ProcessInfo.processInfo.systemUptime + 0.01
            try? await Task.sleep(for: .seconds(max(wait, 0)))
            guard !Task.isCancelled, let self, self.state == .possible, self.touch != nil else { return }
            if self.gesture.held(until: ProcessInfo.processInfo.systemUptime) {
                self.state = .began
            }
        }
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
    private var lastSecondTouch: ContinuousClock.Instant?
    private var lastFollow: ContinuousClock.Instant?

    func follow(_ action: @MainActor () -> Void) {
        // The second touch of a double tap may end as a tap on the link; it does not follow.
        // It lifts within a tap's duration, or it points.
        if isPointing { return }
        if let lastSecondTouch, ContinuousClock.now - lastSecondTouch < .seconds(DoubleTapHoldGesture.tapDuration + 0.1) { return }
        if let lastPointingEnd, ContinuousClock.now - lastPointingEnd < .milliseconds(100) { return }
        lastFollow = .now
        action()
    }

    /// Whether a link was followed so recently that a double tap ending now started on it.
    var followedLinkDuringDoubleTap: Bool {
        guard let lastFollow else { return false }
        return ContinuousClock.now - lastFollow < .seconds(DoubleTapHoldGesture.doubleTapInterval + 0.05)
    }

    func secondTouchBegan() {
        lastSecondTouch = .now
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
