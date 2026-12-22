import Foundation

/// What each touch gesture does on a slide, for every surface and state (NAV-01, NAV-10,
/// PRE-03, PTR-01, CUR-06, REM-07). The views ask these rules instead of deciding gesture by
/// gesture. What depends on timing stays with them: which recognizer begins first, whether
/// two fingers touched during the current touch sequence and whether a double tap began on
/// a link.
///
/// The mouse and trackpad of the Mac follow the same rules: a mouse drag is the one-finger
/// drag, a trackpad pinch the pinch.
public struct SlideGestures: Sendable, Equatable {
    /// Where the gesture lands.
    public enum Surface: Sendable, CaseIterable {
        /// The presenter's current slide; in draw mode the draw-mode slide that replaces the
        /// layout (LAY-08).
        case currentSlide
        /// Anywhere else in the presenter window: the next slide, the notes, the time and
        /// the space around the slides, also around the draw-mode slide.
        case otherSlots
        /// The remote's current slide (REM-07), also in its draw mode (REM-08).
        case remoteSlide
        /// The Mac presentation window. An external display of an iPad takes no input.
        case presentation
    }

    /// The state that decides what a gesture does.
    public struct State: Sendable, Hashable {
        /// The slide shows part of itself (PRE-03).
        public var isZoomed: Bool
        /// The presenter's notes are edited (NOTES-04).
        public var isEditingNotes: Bool
        /// Draw mode is on (DRAW-01).
        public var isDrawing: Bool
        /// The touch is the second touch of a double tap, from the moment it touches down
        /// (PTR-01, REM-07).
        public var isSecondTouch: Bool
        /// A curtain covers the audience's slide or a freeze holds it (CUR-01, CUR-05).
        public var isCovered: Bool

        public init(
            isZoomed: Bool = false, isEditingNotes: Bool = false, isDrawing: Bool = false,
            isSecondTouch: Bool = false, isCovered: Bool = false
        ) {
            self.isZoomed = isZoomed
            self.isEditingNotes = isEditingNotes
            self.isDrawing = isDrawing
            self.isSecondTouch = isSecondTouch
            self.isCovered = isCovered
        }
    }

    /// What a one-finger drag does (with the mouse: a drag with the button pressed).
    public enum Drag: Sendable, Equatable {
        /// A horizontal swipe changes the slide (`swipeDirection(dx:dy:)`).
        case changeSlide
        /// The zoomed slide moves with the finger.
        case moveZoomedSlide
        /// The drawing canvas takes it: a finger or Apple Pencil draws, or with "Only Draw
        /// with Apple Pencil" a finger does nothing.
        case draw
        /// The second touch of a double tap points once it is no tap.
        case point
        case nothing
    }

    /// What a horizontal two-finger swipe does.
    public enum Swipe: Sendable, Equatable {
        /// The next or previous frame (NAV-10).
        case changeFrame
        /// The next or previous slide (NAV-01).
        case changeSlide
        case nothing
    }

    /// What two fingers that spread or close do.
    public enum Pinch: Sendable, Equatable {
        /// The zoom follows the fingers.
        case zoom
        /// The slide stays whole until the fingers spread more than a two-finger swipe
        /// allows (`TwoFingerSwipe.pinchScale(fromWholeSlide:)`), so a swipe never zooms on
        /// the way.
        case zoomBeyondSwipe
        case nothing
    }

    public let oneFingerDrag: Drag
    public let twoFingerSwipe: Swipe
    public let pinch: Pinch
    /// Whether a plain double tap toggles the curtain (CUR-06). Asked when its first tap
    /// touches down: a double tap that begins while notes are edited only finishes editing.
    public let doubleTapTogglesCurtain: Bool
    /// Whether the second touch of a double tap points when it is held or dragged (PTR-01).
    public let doubleTapAndHoldPoints: Bool

    public init(on surface: Surface, _ state: State) {
        switch surface {
        case .currentSlide:
            self = Self.currentSlide(state)
        case .otherSlots:
            // While notes are edited, dragging in the text never changes slides.
            oneFingerDrag = state.isEditingNotes ? .nothing : .changeSlide
            twoFingerSwipe = .nothing
            pinch = .nothing
            doubleTapTogglesCurtain = false
            doubleTapAndHoldPoints = false
        case .remoteSlide where state.isDrawing:
            // The canvas needs the same gestures as in the presenter (REM-08).
            self = Self.currentSlide(State(isZoomed: state.isZoomed, isDrawing: true))
        case .remoteSlide:
            // The remote has no notes editing and the host's curtain does not matter to its
            // gestures.
            oneFingerDrag = state.isSecondTouch ? .point : state.isZoomed ? .moveZoomedSlide : .changeSlide
            // No two-finger swipe, so a pinch zooms at once.
            twoFingerSwipe = .nothing
            pinch = .zoom
            doubleTapTogglesCurtain = true
            doubleTapAndHoldPoints = true
        case .presentation:
            // The mouse pans and the trackpad zooms; a curtain or a freeze would hide a
            // zoom that surprises the audience later (CUR-05).
            oneFingerDrag = state.isZoomed && !state.isCovered ? .moveZoomedSlide : .nothing
            twoFingerSwipe = .nothing
            pinch = state.isCovered ? .nothing : .zoom
            doubleTapTogglesCurtain = false
            doubleTapAndHoldPoints = false
        }
    }

    private init(oneFingerDrag: Drag, twoFingerSwipe: Swipe, pinch: Pinch, doubleTapTogglesCurtain: Bool, doubleTapAndHoldPoints: Bool) {
        self.oneFingerDrag = oneFingerDrag
        self.twoFingerSwipe = twoFingerSwipe
        self.pinch = pinch
        self.doubleTapTogglesCurtain = doubleTapTogglesCurtain
        self.doubleTapAndHoldPoints = doubleTapAndHoldPoints
    }

    /// The presenter's current slide. Draw mode gives one finger to the canvas and slide
    /// changes to two fingers (NAV-04, #297); the double tap is off there, where taps draw.
    private static func currentSlide(_ state: State) -> SlideGestures {
        let drag: Drag = if state.isDrawing {
            .draw
        } else if state.isSecondTouch {
            // Also on a zoomed slide: the pan would begin first (PRE-03).
            .point
        } else if state.isZoomed {
            // Also while notes are edited: the notes keep only the slide changes.
            .moveZoomedSlide
        } else if state.isEditingNotes {
            .nothing
        } else {
            .changeSlide
        }
        // A zoomed slide moves with two fingers instead (PRE-03).
        let swipe: Swipe = if state.isEditingNotes || state.isZoomed {
            .nothing
        } else {
            state.isDrawing ? .changeSlide : .changeFrame
        }
        return SlideGestures(
            oneFingerDrag: drag,
            twoFingerSwipe: swipe,
            // Waits for the swipe also while notes are edited, where the swipe is off.
            pinch: state.isZoomed ? .zoom : .zoomBeyondSwipe,
            doubleTapTogglesCurtain: !state.isDrawing && !state.isEditingNotes,
            doubleTapAndHoldPoints: !state.isDrawing
        )
    }
}

extension SlideGestures {
    /// The way a swipe goes.
    public enum Direction: Sendable, Equatable {
        /// The finger moved left: the next slide or frame, like turning a page.
        case forward
        /// The finger moved right.
        case backward
    }

    /// How far (points) a swipe that changes the slide moves sideways: the presenter's
    /// one-finger swipe, the middle of a two-finger swipe and the remote's swipe, so they
    /// all feel alike (NAV-01, NAV-10, REM-07).
    public static let swipeDistance = 40.0

    /// The swipe a movement by `dx`, `dy` (points) makes: at least `swipeDistance` sideways
    /// and more sideways than up or down, so a diagonal slip changes nothing.
    public static func swipeDirection(dx: Double, dy: Double) -> Direction? {
        guard abs(dx) >= swipeDistance, abs(dx) > abs(dy) else { return nil }
        return dx < 0 ? .forward : .backward
    }
}
