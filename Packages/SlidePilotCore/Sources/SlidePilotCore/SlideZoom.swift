import CoreGraphics

/// Which part of the current slide is shown, magnified to the slide's full size (PRE-03).
///
/// Two coordinate systems, both 0…1 with the origin top left: *slide* coordinates of the
/// whole slide (with split notes the audience's half), and *view* coordinates of what is
/// visible. They are the same at 100 %. The visible part always lies inside the slide.
public struct SlideZoom: Sendable, Hashable {
    /// The largest magnification, like the remote's own zoom (REM-07).
    public static let maximumScale = 5.0
    /// The magnifications of Zoom In and Zoom Out.
    public static let steps = [1, 1.25, 1.5, 2, 2.5, 3, 4, 5]
    /// The magnification of a smart zoom (two-finger double tap).
    public static let smartScale = 2.5
    /// Less than this is the whole slide, so a pinch back to it needs no precision.
    private static let snapScale = 1.03

    /// The magnification, 1…`maximumScale`.
    public private(set) var scale = 1.0
    /// The slide point at the top-left corner of the view.
    public private(set) var origin = CGPoint.zero

    /// The whole slide.
    public init() {}

    /// A zoom from elsewhere, e.g. a remote controller (REM-05): the scale is limited to
    /// 1…`maximumScale` and snaps to the whole slide like a pinch, the visible part stays
    /// inside the slide. Non-finite values show the whole slide.
    public init(scale: Double, origin: CGPoint) {
        guard scale.isFinite, origin.isFinite else { return }
        self.scale = scale < Self.snapScale ? 1 : min(scale, Self.maximumScale)
        self.origin = origin
        clampOrigin()
    }

    public var isZoomed: Bool { scale > 1 }

    /// The magnification for display, e.g. 250.
    public var percent: Int { Int((scale * 100).rounded()) }

    /// The visible part, in slide coordinates.
    public var visibleRect: CGRect {
        CGRect(x: origin.x, y: origin.y, width: 1 / scale, height: 1 / scale)
    }

    // MARK: - Mapping

    /// The slide point shown at `viewPoint`.
    public func slidePoint(at viewPoint: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + viewPoint.x / scale, y: origin.y + viewPoint.y / scale)
    }

    /// Where `slidePoint` is shown; outside 0…1 when it is not visible.
    public func viewPoint(of slidePoint: CGPoint) -> CGPoint {
        CGPoint(x: (slidePoint.x - origin.x) * scale, y: (slidePoint.y - origin.y) * scale)
    }

    /// Where `slideRect` is shown; may reach outside 0…1.
    public func viewRect(of slideRect: CGRect) -> CGRect {
        CGRect(
            origin: viewPoint(of: slideRect.origin),
            size: CGSize(width: slideRect.width * scale, height: slideRect.height * scale)
        )
    }

    /// The visible part of `section`, the part of the page the whole slide shows (DRAW-02).
    public func visiblePart(of section: RelativeRect) -> RelativeRect {
        RelativeRect(
            x: section.x + origin.x * section.width,
            y: section.y + origin.y * section.height,
            width: section.width / scale,
            height: section.height / scale
        )
    }

    // MARK: - Changes

    /// Changes the magnification; the slide point at `viewAnchor` stays where it is, unless
    /// the slide's edge is in the way.
    public mutating func zoom(to newScale: Double, at viewAnchor: CGPoint) {
        zoom(to: newScale, showing: slidePoint(at: viewAnchor), at: viewAnchor)
    }

    /// Changes the magnification and shows `slidePoint` at `viewPoint`: a pinch that also
    /// moves the slide with the fingers.
    public mutating func zoom(to newScale: Double, showing slidePoint: CGPoint, at viewPoint: CGPoint) {
        guard newScale.isFinite, slidePoint.isFinite, viewPoint.isFinite else { return }
        scale = newScale < Self.snapScale ? 1 : min(newScale, Self.maximumScale)
        origin = CGPoint(x: slidePoint.x - viewPoint.x / scale, y: slidePoint.y - viewPoint.y / scale)
        clampOrigin()
    }

    /// Moves the slide by `translation`, a fraction of the view, like a hand dragging it.
    public mutating func pan(by translation: CGSize) {
        guard translation.width.isFinite, translation.height.isFinite else { return }
        origin.x -= translation.width / scale
        origin.y -= translation.height / scale
        clampOrigin()
    }

    /// The next larger of `steps`.
    public mutating func zoomIn(at viewAnchor: CGPoint) {
        // A margin, so a scale that a pinch left just below a step does not need two presses.
        let next = Self.steps.first { $0 > scale * 1.01 } ?? Self.maximumScale
        zoom(to: next, at: viewAnchor)
    }

    /// The next smaller of `steps`.
    public mutating func zoomOut(at viewAnchor: CGPoint) {
        let previous = Self.steps.last { $0 < scale / 1.01 } ?? 1
        zoom(to: previous, at: viewAnchor)
    }

    /// Between this zoom (0) and `end` (1). What both show at the same place stays there.
    public func interpolated(to end: SlideZoom, progress: Double) -> SlideZoom {
        guard progress < 1 else { return end }
        guard progress > 0 else { return self }
        func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * progress }
        var zoom = SlideZoom()
        zoom.scale = 1 / mix(1 / scale, 1 / end.scale)
        zoom.origin = CGPoint(x: mix(origin.x, end.origin.x), y: mix(origin.y, end.origin.y))
        return zoom
    }

    private mutating func clampOrigin() {
        let limit = 1 - 1 / scale
        origin.x = min(max(origin.x, 0), limit)
        origin.y = min(max(origin.y, 0), limit)
    }
}

private extension CGPoint {
    var isFinite: Bool { x.isFinite && y.isFinite }
}
