import CoreGraphics
import Observation
import Synchronization
import Testing
@testable import SlidePilotCore

private func isClose(_ a: CGPoint, _ b: CGPoint) -> Bool {
    abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9
}

@Suite struct SlideZoomTests {
    private static let center = CGPoint(x: 0.5, y: 0.5)
    /// 200 %, showing 0.25…0.75 of the slide.
    private var doubled: SlideZoom {
        var zoom = SlideZoom()
        zoom.zoom(to: 2, at: Self.center)
        return zoom
    }

    @Test func startsWithTheWholeSlide() {
        let zoom = SlideZoom()
        #expect(!zoom.isZoomed)
        #expect(zoom.percent == 100)
        #expect(zoom.visibleRect == CGRect(x: 0, y: 0, width: 1, height: 1))
        let point = CGPoint(x: 0.3, y: 0.8)
        #expect(zoom.slidePoint(at: point) == point)
        #expect(zoom.viewPoint(of: point) == point)
        #expect(zoom.visiblePart(of: .fullPage) == .fullPage)
    }

    @Test func zoomsAroundTheAnchor() {
        #expect(doubled.percent == 200)
        #expect(doubled.visibleRect == CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        for anchor in [CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.7, y: 0.2), .zero, CGPoint(x: 1, y: 1)] {
            var zoom = SlideZoom()
            zoom.zoom(to: 3, at: anchor)
            #expect(isClose(zoom.slidePoint(at: anchor), anchor))
            let before = zoom.slidePoint(at: Self.center)
            zoom.zoom(to: 4.5, at: Self.center)
            #expect(isClose(zoom.slidePoint(at: Self.center), before))
        }
    }

    @Test func mapsBothWays() {
        var zoom = SlideZoom()
        zoom.zoom(to: 3.7, at: CGPoint(x: 0.8, y: 0.3))
        for point in [CGPoint.zero, CGPoint(x: 0.4, y: 0.6), CGPoint(x: 1, y: 1)] {
            #expect(isClose(zoom.viewPoint(of: zoom.slidePoint(at: point)), point))
        }
        // A point that is not visible lies outside 0…1.
        #expect(zoom.viewPoint(of: .zero).x < 0)
    }

    @Test func mapsRectangles() {
        let rect = doubled.viewRect(of: CGRect(x: 0.25, y: 0.5, width: 0.1, height: 0.25))
        #expect(isClose(rect.origin, CGPoint(x: 0, y: 0.5)))
        #expect(abs(rect.width - 0.2) < 1e-9 && abs(rect.height - 0.5) < 1e-9)
        // The visible part fills the view.
        let visible = doubled.viewRect(of: doubled.visibleRect)
        #expect(visible == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func showsPartOfASplitNotesHalf() {
        let right = RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1)
        #expect(doubled.visiblePart(of: right) == RelativeRect(x: 0.625, y: 0.25, width: 0.25, height: 0.5))
    }

    /// A drawn point stays on its spot of the slide: the canvas of the visible part maps it
    /// to the same place as the slide's own mapping.
    @Test func drawingsStayOnTheirSpot() {
        var zoom = SlideZoom()
        zoom.zoom(to: 2.6, at: CGPoint(x: 0.9, y: 0.4))
        let left = RelativeRect(x: 0, y: 0, width: 0.5, height: 1)
        let mapping = CanvasMapping(section: zoom.visiblePart(of: left), canvasWidth: 400, canvasHeight: 300)
        let slidePoint = CGPoint(x: 0.8, y: 0.35)
        let drawn = mapping.canvas(RelativePoint(x: slidePoint.x * 0.5, y: slidePoint.y))
        let shown = zoom.viewPoint(of: slidePoint)
        #expect(abs(drawn.x - shown.x * 400) < 1e-6 && abs(drawn.y - shown.y * 300) < 1e-6)
    }

    @Test(arguments: [(0.2, 1.0), (1.0, 1.0), (1.02, 1.0), (1.2, 1.2), (5.0, 5.0), (40.0, 5.0)])
    func limitsTheMagnification(requested: Double, shown: Double) {
        var zoom = SlideZoom()
        zoom.zoom(to: requested, at: Self.center)
        #expect(zoom.scale == shown)
        #expect(zoom.isZoomed == (shown > 1))
    }

    @Test func ignoresInvalidNumbers() {
        var zoom = doubled
        zoom.zoom(to: .nan, at: Self.center)
        zoom.zoom(to: .infinity, at: Self.center)
        zoom.zoom(to: 3, at: CGPoint(x: Double.nan, y: 0))
        zoom.pan(by: CGSize(width: Double.nan, height: 0))
        #expect(zoom == doubled)
    }

    @Test func pansLikeAHand() {
        var zoom = doubled
        let under = zoom.slidePoint(at: Self.center)
        zoom.pan(by: CGSize(width: 0.2, height: -0.1))
        #expect(isClose(zoom.viewPoint(of: under), CGPoint(x: 0.7, y: 0.4)))
    }

    @Test func neverLeavesTheSlide() {
        var zoom = doubled
        zoom.pan(by: CGSize(width: 5, height: 5))
        #expect(zoom.visibleRect == CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        zoom.pan(by: CGSize(width: -5, height: -5))
        #expect(zoom.visibleRect == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        // Zooming out at a corner moves the visible part back in.
        zoom.zoom(to: 1.25, at: .zero)
        #expect(zoom.visibleRect.maxX <= 1 && zoom.visibleRect.maxY <= 1)
        zoom.zoom(to: 1, at: .zero)
        #expect(zoom == SlideZoom())
    }

    @Test func cannotPanTheWholeSlide() {
        var zoom = SlideZoom()
        zoom.pan(by: CGSize(width: 0.4, height: 0.4))
        #expect(zoom == SlideZoom())
    }

    @Test func pinchMovesWithTheFingers() {
        var zoom = SlideZoom()
        let slidePoint = CGPoint(x: 0.5, y: 0.5)
        zoom.zoom(to: 3, showing: slidePoint, at: CGPoint(x: 0.6, y: 0.4))
        #expect(isClose(zoom.viewPoint(of: slidePoint), CGPoint(x: 0.6, y: 0.4)))
    }

    @Test func stepsThroughTheMagnifications() {
        var zoom = SlideZoom()
        var seen = [zoom.scale]
        for _ in 1..<SlideZoom.steps.count {
            zoom.zoomIn(at: Self.center)
            seen.append(zoom.scale)
        }
        #expect(seen == SlideZoom.steps)
        zoom.zoomIn(at: Self.center)
        #expect(zoom.scale == SlideZoom.maximumScale)
        for step in SlideZoom.steps.dropLast().reversed() {
            zoom.zoomOut(at: Self.center)
            #expect(zoom.scale == step)
        }
        zoom.zoomOut(at: Self.center)
        #expect(zoom == SlideZoom())
    }

    @Test func stepsFromAPinchedMagnification() {
        var zoom = SlideZoom()
        zoom.zoom(to: 2.2, at: Self.center)
        zoom.zoomIn(at: Self.center)
        #expect(zoom.scale == 2.5)
        zoom.zoom(to: 1.999, at: Self.center)
        zoom.zoomIn(at: Self.center)
        #expect(zoom.scale == 2.5)
        zoom.zoom(to: 2.2, at: Self.center)
        zoom.zoomOut(at: Self.center)
        #expect(zoom.scale == 2)
    }

    @Test func interpolationKeepsTheAnchorAndStaysOnTheSlide() {
        let anchor = CGPoint(x: 0.8, y: 0.1)
        let start = SlideZoom()
        var end = start
        end.zoom(to: 4, at: anchor)
        #expect(start.interpolated(to: end, progress: 0) == start)
        #expect(start.interpolated(to: end, progress: 1) == end)
        for progress in stride(from: 0.1, to: 1, by: 0.1) {
            let between = start.interpolated(to: end, progress: progress)
            #expect(isClose(between.slidePoint(at: anchor), anchor))
            #expect(between.scale > 1 && between.scale < 4)
            let visible = between.visibleRect
            #expect(visible.minX >= 0 && visible.minY >= 0 && visible.maxX <= 1 + 1e-9 && visible.maxY <= 1 + 1e-9)
        }
    }
}

@MainActor
@Suite struct AudienceZoomTests {
    @Test func commandsZoomAroundThePointer() {
        let zoom = AudienceZoom()
        zoom.hoverLocation = CGPoint(x: 1, y: 0)
        zoom.zoomIn(animated: false)
        #expect(zoom.current.visibleRect.maxX == 1)
        #expect(zoom.current.visibleRect.minY == 0)
    }

    @Test func commandsZoomAroundTheCenterWithoutAPointer() {
        let zoom = AudienceZoom()
        zoom.zoomIn(animated: false)
        #expect(isClose(zoom.current.slidePoint(at: CGPoint(x: 0.5, y: 0.5)), CGPoint(x: 0.5, y: 0.5)))
        zoom.showWholeSlide(animated: false)
        #expect(zoom.current == SlideZoom())
    }

    @Test func smartZoomTogglesAtThePointer() {
        let zoom = AudienceZoom()
        let point = CGPoint(x: 0.2, y: 0.7)
        zoom.toggle(at: point, animated: false)
        #expect(zoom.current.scale == SlideZoom.smartScale)
        #expect(isClose(zoom.current.slidePoint(at: point), point))
        zoom.toggle(at: CGPoint(x: 0.9, y: 0.9), animated: false)
        #expect(zoom.current == SlideZoom())
    }

    @Test func magnifiesStepByStepAndPans() {
        let zoom = AudienceZoom()
        zoom.magnify(by: 1.5, at: CGPoint(x: 0.5, y: 0.5))
        zoom.magnify(by: 2, at: CGPoint(x: 0.5, y: 0.5))
        #expect(abs(zoom.current.scale - 3) < 1e-9)
        zoom.pan(by: CGSize(width: 10, height: 0))
        #expect(zoom.current.visibleRect.minX == 0)
    }

    /// A trackpad pinch reports many tiny changes; each alone would snap back to 100 %.
    @Test func smallMagnificationsAddUp() {
        let zoom = AudienceZoom()
        for _ in 0..<40 { zoom.magnify(by: 1.01, at: CGPoint(x: 0.5, y: 0.5)) }
        #expect(abs(zoom.current.scale - 1.4889) < 0.001)
        // Pinching far beyond 100 % needs no pinching back before it zooms in again.
        for _ in 0..<200 { zoom.magnify(by: 0.97, at: CGPoint(x: 0.5, y: 0.5)) }
        #expect(zoom.current == SlideZoom())
        for _ in 0..<5 { zoom.magnify(by: 1.01, at: CGPoint(x: 0.5, y: 0.5)) }
        #expect(zoom.current.isZoomed)
        zoom.magnify(by: 0, at: .zero)
        zoom.magnify(by: .nan, at: .zero)
        #expect(zoom.current.isZoomed)
    }

    /// A pinch after a command continues from what is shown, not from the pinch before it.
    @Test func magnifiesFromARunningAnimation() {
        let zoom = AudienceZoom()
        let center = CGPoint(x: 0.5, y: 0.5)
        zoom.magnify(by: 3, at: center)
        #expect(zoom.isZoomed)
        zoom.showWholeSlide(animated: true)
        let shown = zoom.current.scale
        zoom.magnify(by: 1.5, at: center)
        #expect(abs(zoom.current.scale - shown * 1.5) < 1e-9)
        zoom.reset()
        #expect(!zoom.isZoomed)
    }

    /// Moving right shows what is to the right.
    @Test(arguments: AudienceZoom.Direction.allCases)
    func movesTheVisiblePart(direction: AudienceZoom.Direction) {
        let zoom = AudienceZoom()
        zoom.pinched(to: 4, showing: CGPoint(x: 0.5, y: 0.5), at: CGPoint(x: 0.5, y: 0.5))
        let before = zoom.current.visibleRect
        zoom.move(direction, animated: false)
        let after = zoom.current.visibleRect
        switch direction {
        case .left: #expect(after.minX < before.minX && after.minY == before.minY)
        case .right: #expect(after.minX > before.minX && after.minY == before.minY)
        case .up: #expect(after.minY < before.minY && after.minX == before.minX)
        case .down: #expect(after.minY > before.minY && after.minX == before.minX)
        }
    }

    @Test func animationsEndAtTheTarget() async {
        let zoom = AudienceZoom()
        zoom.zoomIn(animated: true)
        zoom.zoomIn(animated: true)
        #expect(zoom.target.scale == SlideZoom.steps[2])
        await zoom.animation?.value
        #expect(zoom.current.scale == SlideZoom.steps[2])
        #expect(zoom.target == zoom.current)
    }

    @Test func resetStopsARunningAnimation() async {
        let zoom = AudienceZoom()
        zoom.zoomIn(animated: true)
        let animation = zoom.animation
        zoom.reset()
        await animation?.value
        #expect(zoom.current == SlideZoom())
        #expect(zoom.target == SlideZoom())
    }

    @Test func aGestureTakesOverAnAnimation() async {
        let zoom = AudienceZoom()
        zoom.zoomIn(animated: true)
        let animation = zoom.animation
        zoom.pinched(to: 3, showing: .zero, at: .zero)
        await animation?.value
        #expect(zoom.current.scale == 3)
    }
}

/// A zoom from a remote controller (REM-05, PRE-03).
@Suite struct RemoteSlideZoomTests {
    @Test func keepsAValidZoom() {
        let zoom = SlideZoom(scale: 2, origin: CGPoint(x: 0.25, y: 0.5))
        #expect(zoom.scale == 2)
        #expect(zoom.origin == CGPoint(x: 0.25, y: 0.5))
    }

    @Test func limitsTheScale() {
        #expect(SlideZoom(scale: 20, origin: .zero).scale == SlideZoom.maximumScale)
        #expect(SlideZoom(scale: 0.2, origin: CGPoint(x: 0.5, y: 0.5)) == SlideZoom())
        #expect(SlideZoom(scale: 1.01, origin: .zero) == SlideZoom())
    }

    @Test func keepsTheVisiblePartInsideTheSlide() {
        let zoom = SlideZoom(scale: 2, origin: CGPoint(x: 0.9, y: -1))
        #expect(zoom.origin == CGPoint(x: 0.5, y: 0))
    }

    @Test func nonFiniteValuesShowTheWholeSlide() {
        #expect(SlideZoom(scale: .nan, origin: .zero) == SlideZoom())
        #expect(SlideZoom(scale: 2, origin: CGPoint(x: CGFloat.infinity, y: 0)) == SlideZoom())
    }
}

@MainActor
@Suite struct AudienceZoomShowTests {
    @Test func showsAZoomAtOnce() {
        let audience = AudienceZoom()
        let zoom = SlideZoom(scale: 3, origin: CGPoint(x: 0.1, y: 0.2))
        audience.show(zoom, animated: false)
        #expect(audience.current == zoom)
        #expect(audience.isZoomed)
    }

    @Test func animatedEndsWithTheZoom() {
        let audience = AudienceZoom()
        let zoom = SlideZoom(scale: 2, origin: CGPoint(x: 0.5, y: 0.5))
        audience.show(zoom, animated: true)
        #expect(audience.target == zoom)
    }

    /// Whether reading `target` now notices the next change.
    private func noticesNextChange(of audience: AudienceZoom, after change: () -> Void) -> Bool {
        let changed = Mutex(false)
        withObservationTracking {
            _ = audience.target
        } onChange: {
            changed.withLock { $0 = true }
        }
        change()
        return changed.withLock { $0 }
    }

    // REM-04: the host sends `target` on change. While an animation runs, `target` does not
    // read `current`, so its start and end must be observed themselves.
    @Test func targetIsObservedThroughAnAnimation() {
        let audience = AudienceZoom()
        let zoomed = SlideZoom(scale: 2, origin: .zero)
        #expect(noticesNextChange(of: audience) { audience.show(zoomed, animated: true) })
        // During the animation, its end is replaced by a change without animation.
        #expect(noticesNextChange(of: audience) { audience.show(SlideZoom(scale: 3, origin: .zero), animated: false) })
        #expect(noticesNextChange(of: audience) { audience.show(zoomed, animated: false) })
    }
}
