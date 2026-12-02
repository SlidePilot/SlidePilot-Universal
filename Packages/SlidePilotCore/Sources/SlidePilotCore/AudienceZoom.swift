import CoreGraphics
import Observation

/// The zoom of the current slide that the presenter and the audience see (PRE-03). One per
/// document, never persisted. A class, so a running pinch only redraws the views that read it.
@MainActor
@Observable
public final class AudienceZoom {
    public enum Direction: Sendable, CaseIterable {
        case left, right, up, down
    }

    /// What is shown now; changes with every frame of an animation.
    public private(set) var current = SlideZoom() {
        didSet {
            if isZoomed != current.isZoomed { isZoomed = current.isZoomed }
        }
    }
    /// For menus and modifiers that need no more, so they do not update with every frame.
    public private(set) var isZoomed = false
    /// The mouse or trackpad pointer over the slide in view coordinates (0…1), where the
    /// keyboard zooms; `nil` while it is elsewhere.
    @ObservationIgnored public var hoverLocation: CGPoint?

    /// The zoom the running animation ends with.
    /// Observed, so whoever reads `target` notices when an animation starts and ends; while
    /// it runs, `target` does not read `current` (REM-04 sends the zoom on change).
    private var animationEnd: SlideZoom?
    /// What `magnify` has reached; differs from `current.scale` just above 100 %.
    @ObservationIgnored private var magnifiedScale: Double?
    @ObservationIgnored private(set) var animation: Task<Void, Never>?

    private static let center = CGPoint(x: 0.5, y: 0.5)
    /// How far a Move command moves the view, as a fraction of what is visible.
    private static let moveDistance = 0.5

    public init() {}

    /// Shows the whole slide at once: another slide, a reload or another half (PRE-03).
    public func reset() {
        show(SlideZoom())
    }

    // MARK: - Gestures

    /// Follows a pinch: `slidePoint` stays under the fingers at `viewPoint`.
    public func pinched(to scale: Double, showing slidePoint: CGPoint, at viewPoint: CGPoint) {
        change(animated: false) { $0.zoom(to: scale, showing: slidePoint, at: viewPoint) }
    }

    /// Magnifies by `factor` around `viewAnchor`: trackpad pinch and ⌥ with the scroll wheel.
    /// Small steps add up, also while the slide still snaps to 100 %.
    public func magnify(by factor: Double, at viewAnchor: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        let scale = min(max((magnifiedScale ?? current.scale) * factor, 1), SlideZoom.maximumScale)
        change(animated: false) { $0.zoom(to: scale, at: viewAnchor) }
        magnifiedScale = scale
    }

    /// Follows a drag or scroll; `translation` is a fraction of the view.
    public func pan(by translation: CGSize) {
        change(animated: false) { $0.pan(by: translation) }
    }

    /// The system's smart zoom: zooms in around `viewAnchor`, or back out.
    public func toggle(at viewAnchor: CGPoint, animated: Bool) {
        change(animated: animated) {
            $0.zoom(to: $0.isZoomed ? 1 : SlideZoom.smartScale, at: viewAnchor)
        }
    }

    // MARK: - Commands

    public func zoomIn(animated: Bool) {
        change(animated: animated) { $0.zoomIn(at: anchor) }
    }

    public func zoomOut(animated: Bool) {
        change(animated: animated) { $0.zoomOut(at: anchor) }
    }

    /// Back to 100 %.
    public func showWholeSlide(animated: Bool) {
        change(animated: animated) { $0 = SlideZoom() }
    }

    /// Shows `zoom`, e.g. one a remote controller asked for (REM-05).
    public func show(_ zoom: SlideZoom, animated: Bool) {
        change(animated: animated) { $0 = zoom }
    }

    /// Moves the visible part of a zoomed slide.
    public func move(_ direction: Direction, animated: Bool) {
        let distance = Self.moveDistance
        let translation = switch direction {
        case .left: CGSize(width: distance, height: 0)
        case .right: CGSize(width: -distance, height: 0)
        case .up: CGSize(width: 0, height: distance)
        case .down: CGSize(width: 0, height: -distance)
        }
        change(animated: animated) { $0.pan(by: translation) }
    }

    /// The zoom once a running animation has ended, e.g. to announce it.
    public var target: SlideZoom { animationEnd ?? current }

    // MARK: - Private

    private var anchor: CGPoint { hoverLocation ?? Self.center }

    private func change(animated: Bool, _ body: (inout SlideZoom) -> Void) {
        // A command during an animation continues from where the animation ends, so
        // pressing a key twice quickly is two steps; a gesture takes over what is visible.
        var zoom = animated ? target : current
        body(&zoom)
        if animated {
            animate(to: zoom)
        } else {
            show(zoom)
        }
    }

    private func show(_ zoom: SlideZoom) {
        animation?.cancel()
        animation = nil
        if animationEnd != nil { animationEnd = nil }
        magnifiedScale = nil
        if zoom != current {
            current = zoom
        }
    }

    /// Animates the value itself: the slide, the drawing and the videos, in the presenter
    /// and on the audience's screen, then move together, which SwiftUI animations of
    /// separate windows and canvases do not.
    private func animate(to end: SlideZoom) {
        animation?.cancel()
        if animationEnd != end { animationEnd = end }
        magnifiedScale = nil
        let start = current
        let clock = ContinuousClock()
        let startTime = clock.now
        let duration = Duration.milliseconds(250)
        animation = Task { [weak self] in
            while !Task.isCancelled {
                let time = min((clock.now - startTime) / duration, 1)
                guard let self else { return }
                if time >= 1 {
                    show(end)
                    return
                }
                // Ease in and out.
                current = start.interpolated(to: end, progress: time * time * (3 - 2 * time))
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }
}
