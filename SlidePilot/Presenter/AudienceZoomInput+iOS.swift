#if os(iOS)
import PencilKit
import SlidePilotCore
import SwiftUI
import UIKit

extension View {
    /// Pinch, one-finger drag while zoomed, and trackpad or mouse scrolling (PRE-03).
    /// `gestures` gives the rules for a slide that is zoomed or not; asked when a pinch moves
    /// and when a drag begins.
    func audienceZoomTouch(
        _ zoom: AudienceZoom, size: CGSize, dragCanMoveZoomedSlide: Bool,
        gestures: @escaping @MainActor (_ isZoomed: Bool) -> SlideGestures
    ) -> some View {
        self
            .gesture(ZoomPinchGesture(zoom: zoom, size: size, gestures: gestures))
            .gesture(ZoomDragGesture(zoom: zoom, size: size, isEnabled: dragCanMoveZoomedSlide, gestures: gestures))
            .gesture(ZoomScrollGesture(zoom: zoom, size: size))
    }
}

private func relative(_ point: CGPoint, in size: CGSize) -> CGPoint? {
    guard size.width > 0, size.height > 0 else { return nil }
    return CGPoint(x: point.x / size.width, y: point.y / size.height)
}

/// Two fingers or the trackpad zoom around their middle and move the slide with them, also
/// in draw mode. UIKit's recognizer, because SwiftUI's reports neither the middle of the
/// fingers while they move nor works next to the drawing canvas.
private struct ZoomPinchGesture: UIGestureRecognizerRepresentable {
    let zoom: AudienceZoom
    let size: CGSize
    let gestures: @MainActor (_ isZoomed: Bool) -> SlideGestures

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        guard let point = relative(context.converter.localLocation, in: size) else { return }
        let coordinator = context.coordinator
        switch recognizer.state {
        case .began:
            coordinator.anchor(recognizer, at: point, zoom: zoom.current)
        case .changed:
            // Lifting one finger moves the middle to the other one; the slide stays. Another
            // slide, a reload or a command during the pinch: it goes on from what is shown.
            if recognizer.numberOfTouches != coordinator.touchCount || zoom.current != coordinator.lastZoom {
                coordinator.anchor(recognizer, at: point, zoom: zoom.current)
            }
            // From the whole slide the zoom may wait for a clear pinch, so a two-finger swipe
            // never zooms on the way (NAV-10).
            let scale: Double
            switch gestures(coordinator.startScale > 1).pinch {
            case .zoom: scale = coordinator.startScale * recognizer.scale
            case .zoomBeyondSwipe: scale = TwoFingerSwipe.pinchScale(fromWholeSlide: recognizer.scale)
            case .nothing: return
            }
            zoom.pinched(to: scale, showing: coordinator.slidePoint, at: point)
            coordinator.lastZoom = zoom.current
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var startScale = 1.0
        var slidePoint = CGPoint.zero
        var touchCount = 0
        /// What the pinch showed last.
        var lastZoom = SlideZoom()

        func anchor(_ recognizer: UIPinchGestureRecognizer, at point: CGPoint, zoom: SlideZoom) {
            recognizer.scale = 1
            touchCount = recognizer.numberOfTouches
            startScale = zoom.scale
            slidePoint = zoom.slidePoint(at: point)
            lastZoom = zoom
        }

        /// The drawing canvas is a scroll view with a pinch of its own that does nothing.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            other.view is PKCanvasView
        }
    }
}

/// One finger, the Pencil or a pressed mouse button moves the zoomed slide; at 100 % it does
/// not begin, so a swipe changes slides.
private struct ZoomDragGesture: UIGestureRecognizerRepresentable {
    let zoom: AudienceZoom
    let size: CGSize
    /// Whether a drag on this slide can ever move it, e.g. not in draw mode, where it draws.
    let isEnabled: Bool
    let gestures: @MainActor (_ isZoomed: Bool) -> SlideGestures

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(zoom: zoom, gestures: gestures) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.isEnabled = isEnabled
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.gestures = gestures
        if recognizer.isEnabled != isEnabled {
            recognizer.isEnabled = isEnabled
        }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard recognizer.state == .began || recognizer.state == .changed, size.width > 0, size.height > 0 else { return }
        let translation = recognizer.translation(in: recognizer.view)
        recognizer.setTranslation(.zero, in: recognizer.view)
        zoom.pan(by: CGSize(width: translation.x / size.width, height: translation.y / size.height))
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let zoom: AudienceZoom
        var gestures: @MainActor (_ isZoomed: Bool) -> SlideGestures

        init(zoom: AudienceZoom, gestures: @escaping @MainActor (_ isZoomed: Bool) -> SlideGestures) {
            self.zoom = zoom
            self.gestures = gestures
        }

        // Decided per drag, not with `isEnabled`, which would change in the middle of a pinch:
        // at 100 % a swipe changes slides, and the second touch of a double tap points.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            gestures(zoom.current.isZoomed).oneFingerDrag == .moveZoomedSlide
        }
    }
}

/// Scrolling with a trackpad or mouse moves the zoomed slide; with Option it zooms, for a
/// mouse that cannot pinch. Any other scroll at 100 % is left to the system.
private struct ZoomScrollGesture: UIGestureRecognizerRepresentable {
    let zoom: AudienceZoom
    let size: CGSize

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(zoom: zoom) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        // Scroll events only, no fingers.
        recognizer.allowedTouchTypes = []
        recognizer.allowedScrollTypesMask = .all
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard recognizer.state == .began || recognizer.state == .changed, size.width > 0, size.height > 0 else { return }
        let translation = recognizer.translation(in: recognizer.view)
        recognizer.setTranslation(.zero, in: recognizer.view)
        if recognizer.modifierFlags.contains(.alternate) {
            guard let point = relative(context.converter.localLocation, in: size) else { return }
            zoom.magnify(by: exp(-translation.y * AudienceZoomScroll.zoomPerPoint), at: point)
        } else {
            zoom.pan(by: CGSize(width: translation.x / size.width, height: translation.y / size.height))
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let zoom: AudienceZoom

        init(zoom: AudienceZoom) {
            self.zoom = zoom
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
            guard event.type == .scroll else { return true }
            return zoom.current.isZoomed || event.modifierFlags.contains(.alternate)
        }
    }
}

extension AudienceZoomButtonStyle {
    /// A finger needs the larger hit area.
    static let controlSize = ControlSize.large
}
#endif
