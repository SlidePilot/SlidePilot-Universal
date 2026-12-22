import SlidePilotCore
import Testing

/// One decision table per gesture. A row matches a surface and state; `nil` matches either
/// value. Every combination of surface and state must match exactly one row of each table,
/// and the rules must give that row's result.
struct SlideGesturesTests {
    private typealias Surface = SlideGestures.Surface
    private typealias State = SlideGestures.State

    private struct Row<Result: Equatable> {
        let surface: Surface
        var zoomed: Bool?
        var notes: Bool?
        var drawing: Bool?
        var second: Bool?
        var covered: Bool?
        let result: Result

        func matches(_ surface: Surface, _ state: State) -> Bool {
            surface == self.surface
                && zoomed.map { $0 == state.isZoomed } ?? true
                && notes.map { $0 == state.isEditingNotes } ?? true
                && drawing.map { $0 == state.isDrawing } ?? true
                && second.map { $0 == state.isSecondTouch } ?? true
                && covered.map { $0 == state.isCovered } ?? true
        }
    }

    /// Every combination of the state's values.
    private static let allStates: [State] = {
        let values = [false, true]
        return values.flatMap { zoomed in
            values.flatMap { notes in
                values.flatMap { drawing in
                    values.flatMap { second in
                        values.map { covered in
                            State(
                                isZoomed: zoomed, isEditingNotes: notes, isDrawing: drawing,
                                isSecondTouch: second, isCovered: covered
                            )
                        }
                    }
                }
            }
        }
    }()

    private func check<Result: Equatable>(
        _ table: [Row<Result>], _ result: (SlideGestures) -> Result, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for surface in Surface.allCases {
            for state in Self.allStates {
                let rows = table.filter { $0.matches(surface, state) }
                #expect(rows.count == 1, "\(surface) \(state): \(rows.count) rows", sourceLocation: sourceLocation)
                if let row = rows.first {
                    #expect(
                        result(SlideGestures(on: surface, state)) == row.result, "\(surface) \(state)",
                        sourceLocation: sourceLocation
                    )
                }
            }
        }
    }

    @Test func oneFingerDrag() {
        check([
            // Draw mode: the canvas has one finger (DRAW-01), also while zoomed.
            Row(surface: .currentSlide, drawing: true, result: .draw),
            // The second touch of a double tap points, also on a zoomed slide (PTR-01, PRE-03).
            Row(surface: .currentSlide, drawing: false, second: true, result: .point),
            Row(surface: .currentSlide, zoomed: true, drawing: false, second: false, result: .moveZoomedSlide),
            // Dragging in the notes never changes slides.
            Row(surface: .currentSlide, zoomed: false, notes: true, drawing: false, second: false, result: .nothing),
            Row(surface: .currentSlide, zoomed: false, notes: false, drawing: false, second: false, result: .changeSlide),
            // Beside the current slide a swipe changes slides, also in draw mode and while zoomed.
            Row(surface: .otherSlots, notes: true, result: .nothing),
            Row(surface: .otherSlots, notes: false, result: .changeSlide),
            // The remote's draw mode has the presenter's gestures (REM-08).
            Row(surface: .remoteSlide, drawing: true, result: .draw),
            Row(surface: .remoteSlide, drawing: false, second: true, result: .point),
            Row(surface: .remoteSlide, zoomed: true, drawing: false, second: false, result: .moveZoomedSlide),
            Row(surface: .remoteSlide, zoomed: false, drawing: false, second: false, result: .changeSlide),
            // The Mac presentation window: the mouse moves a zoomed slide unless covered (CUR-05).
            Row(surface: .presentation, zoomed: true, covered: false, result: .moveZoomedSlide),
            Row(surface: .presentation, zoomed: true, covered: true, result: .nothing),
            Row(surface: .presentation, zoomed: false, result: .nothing),
        ], \.oneFingerDrag)
    }

    @Test func twoFingerSwipe() {
        check([
            Row(surface: .currentSlide, notes: true, result: .nothing),
            // A zoomed slide moves with two fingers (PRE-03).
            Row(surface: .currentSlide, zoomed: true, notes: false, result: .nothing),
            Row(surface: .currentSlide, zoomed: false, notes: false, drawing: false, result: .changeFrame),
            // In draw mode one finger draws, so two fingers change slides (NAV-01).
            Row(surface: .currentSlide, zoomed: false, notes: false, drawing: true, result: .changeSlide),
            Row(surface: .otherSlots, result: .nothing),
            Row(surface: .remoteSlide, drawing: false, result: .nothing),
            Row(surface: .remoteSlide, zoomed: true, drawing: true, result: .nothing),
            Row(surface: .remoteSlide, zoomed: false, drawing: true, result: .changeSlide),
            Row(surface: .presentation, result: .nothing),
        ], \.twoFingerSwipe)
    }

    @Test func pinch() {
        check([
            Row(surface: .currentSlide, zoomed: true, result: .zoom),
            // From the whole slide the pinch waits for the two-finger swipe (NAV-10).
            Row(surface: .currentSlide, zoomed: false, result: .zoomBeyondSwipe),
            Row(surface: .otherSlots, result: .nothing),
            // No two-finger swipe on the remote outside draw mode, so it zooms at once.
            Row(surface: .remoteSlide, drawing: false, result: .zoom),
            Row(surface: .remoteSlide, zoomed: true, drawing: true, result: .zoom),
            Row(surface: .remoteSlide, zoomed: false, drawing: true, result: .zoomBeyondSwipe),
            Row(surface: .presentation, covered: false, result: .zoom),
            Row(surface: .presentation, covered: true, result: .nothing),
        ], \.pinch)
    }

    @Test func doubleTapTogglesCurtain() {
        check([
            // Taps draw in draw mode.
            Row(surface: .currentSlide, drawing: true, result: false),
            // A double tap that begins while notes are edited only finishes editing (NOTES-04).
            Row(surface: .currentSlide, notes: true, drawing: false, result: false),
            Row(surface: .currentSlide, notes: false, drawing: false, result: true),
            Row(surface: .otherSlots, result: false),
            Row(surface: .remoteSlide, drawing: true, result: false),
            Row(surface: .remoteSlide, drawing: false, result: true),
            Row(surface: .presentation, result: false),
        ], \.doubleTapTogglesCurtain)
    }

    @Test func doubleTapAndHoldPoints() {
        check([
            Row(surface: .currentSlide, drawing: true, result: false),
            Row(surface: .currentSlide, drawing: false, result: true),
            Row(surface: .otherSlots, result: false),
            Row(surface: .remoteSlide, drawing: true, result: false),
            Row(surface: .remoteSlide, drawing: false, result: true),
            Row(surface: .presentation, result: false),
        ], \.doubleTapAndHoldPoints)
    }

    /// Only a surface that points has a drag that points.
    @Test func onlyPointingSurfacesPoint() {
        for surface in Surface.allCases {
            for state in Self.allStates {
                let gestures = SlideGestures(on: surface, state)
                if gestures.oneFingerDrag == .point {
                    #expect(gestures.doubleTapAndHoldPoints && state.isSecondTouch)
                }
            }
        }
    }

    @Test(arguments: [
        // Just below and at the distance, both ways.
        (dx: -39.9, dy: 0.0, expected: nil),
        (dx: -40.0, dy: 0.0, expected: SlideGestures.Direction.forward),
        (dx: 39.9, dy: 0.0, expected: nil),
        (dx: 40.0, dy: 0.0, expected: .backward),
        (dx: -120.0, dy: 30.0, expected: .forward),
        // Diagonal: as far up or down as sideways is no swipe.
        (dx: -40.0, dy: 40.0, expected: nil),
        (dx: 60.0, dy: -60.0, expected: nil),
        (dx: 60.0, dy: -59.0, expected: .backward),
        // 40 points in total but only about 28 sideways.
        (dx: -28.3, dy: 28.2, expected: nil),
        (dx: 0.0, dy: 100.0, expected: nil),
    ])
    func swipeDirection(dx: Double, dy: Double, expected: SlideGestures.Direction?) {
        #expect(SlideGestures.swipeDirection(dx: dx, dy: dy) == expected)
    }

    @Test func everySwipeUsesOneDistance() {
        #expect(SlideGestures.swipeDistance == 40)
        #expect(TwoFingerSwipe.minimumDistance == SlideGestures.swipeDistance)
    }
}
