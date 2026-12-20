import SlidePilotCore
import SwiftUI

extension PresentationSession {
    /// The pointer of the chosen appearance (PTR-02). Individual is the custom pointer of
    /// the pointer editor (PTR-04), one for all documents (PTR-05).
    func pointerConfiguration(settings: AppSettings?) -> PointerConfiguration {
        pointer.appearance.configuration(individual: settings?.individualPointer ?? .defaultIndividual)
    }

    /// Where the audience sees the pointer: the presenter's or the remote's (PTR-01, REM-05).
    var visiblePointerLocation: CGPoint? {
        // The remote points at the whole slide; the presenter at what a zoom shows (PRE-03).
        pointer.visibleLocation(remote: remotePointerLocation.map(zoom.current.viewPoint(of:)))
    }
}

/// The pointer on the presentation (PTR-01). It fills the presentation and puts the
/// pointer's hot spot on `slideFrame`, given in this view's coordinates.
struct PresentationPointerLayer: View {
    let session: PresentationSession
    let slideFrame: CGRect
    @Environment(AppSettings.self) private var settings: AppSettings?

    var body: some View {
        PointerMark(
            location: session.visiblePointerLocation,
            configuration: session.pointerConfiguration(settings: settings),
            slideFrame: slideFrame
        )
            // The audience's pointer; VoiceOver users of the presenter gain nothing from it.
            .accessibilityHidden(true)
    }
}

/// Draws the pointer with its hot spot at `location` (relative to `slideFrame`).
private struct PointerMark: View {
    let location: CGPoint?
    let configuration: PointerConfiguration
    let slideFrame: CGRect
    /// 1 draws the pointer at its own size.
    var scale: Double = 1

    var body: some View {
        ZStack {
            if let location, slideFrame.width > 0, slideFrame.height > 0 {
                let hotSpot = PointerImage.hotSpot(of: configuration)
                // A point-sized anchor at the location; the pointer hangs from it by its hot spot.
                Color.clear
                    .frame(width: 0, height: 0)
                    .overlay(alignment: .topLeading) {
                        PointerImage(configuration: configuration)
                            .scaleEffect(scale, anchor: hotSpot)
                            .alignmentGuide(.leading) { $0.width * hotSpot.x }
                            .alignmentGuide(.top) { $0.height * hotSpot.y }
                    }
                    .position(
                        x: slideFrame.minX + location.x * slideFrame.width,
                        y: slideFrame.minY + location.y * slideFrame.height
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

extension View {
    /// Moves the pointer with the mouse, trackpad or Apple Pencil hovering over the
    /// presenter's current slide and, on iPad, with a double tap and hold (PTR-01).
    /// Apply it to the `SlideSurface` itself, so the location is relative to the slide.
    func presenterPointer(_ session: PresentationSession) -> some View {
        modifier(PresenterPointer(session: session))
    }

    /// Over the presentation the mouse pointer looks like the pointer (PTR-06).
    func presentationPointerStyle(_ session: PresentationSession) -> some View {
        #if os(macOS)
        modifier(PresentationPointerStyle(session: session))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct PresentationPointerStyle: ViewModifier {
    let session: PresentationSession
    @Environment(AppSettings.self) private var settings: AppSettings?

    func body(content: Content) -> some View {
        content
            .pointerStyle(session.pointer.isShown ? PointerCursor.style(for: session.pointerConfiguration(settings: settings)) : nil)
    }
}
#endif

private struct PresenterPointer: ViewModifier {
    let session: PresentationSession
    @Environment(AppSettings.self) private var settings: AppSettings?
    @State private var size = CGSize.zero
    #if os(iOS)
    @State private var linkTaps = LinkTaps()
    /// Whether the current double tap toggles the curtain, decided when its first tap began:
    /// one that finished editing the notes does not (NOTES-04).
    @State private var doubleTapTogglesCurtain = true
    private let tip = TouchPointerTip()
    #endif

    private var pointer: PointerState { session.pointer }
    private var isDrawing: Bool { session.drawing.isActive }

    func body(content: Content) -> some View {
        let configuration = session.pointerConfiguration(settings: settings)
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): pointer.presenterMoved(to: location, inSlideOfSize: size)
                case .ended: pointer.presenterEnded()
                }
            }
            #if os(iOS)
            // Double tap and hold or drag points, whether or not the pointer is shown; a plain
            // double tap toggles the curtain (CUR-06). Off where `SlideGestures` says so, e.g.
            // in draw mode, where a finger draws.
            .gesture(
                TouchPointerGesture(
                    isEnabled: session.slideGestures(on: .currentSlide).doubleTapAndHoldPoints,
                    touchBegan: { isSecondTouch in
                        // Set on every touch, so a gesture removed mid-touch leaves no stale value.
                        session.touchIsSecondOfDoubleTap = isSecondTouch
                        if isSecondTouch {
                            linkTaps.secondTouchBegan()
                        } else {
                            doubleTapTogglesCurtain = session.slideGestures(on: .currentSlide).doubleTapTogglesCurtain
                        }
                    },
                    touchesFinished: { session.touchIsSecondOfDoubleTap = false },
                    began: { linkTaps.pointingBegan() },
                    moved: { pointer.touchMoved(to: $0, inSlideOfSize: size) },
                    ended: { wasDoubleTap in
                        linkTaps.pointingEnded()
                        pointer.touchEnded()
                        if wasDoubleTap {
                            // Its first tap followed a link: the link wins (CUR-06). Its
                            // first tap finished editing the notes: that was all it was
                            // for, the audience screen stays as it is (NOTES-04).
                            if !linkTaps.followedLinkDuringDoubleTap, doubleTapTogglesCurtain {
                                session.toggleCurtainByDoubleTap()
                            }
                        } else {
                            // Pointing used the gesture; a double tap for the curtain did not.
                            tip.invalidate(reason: .actionPerformed)
                        }
                    }
                )
            )
            .environment(\.linkTaps, linkTaps)
            .onDisappear {
                pointer.touchEnded()
                session.touchIsSecondOfDoubleTap = false
            }
            // iPad has no cursor image to swap (PTR-06), so the presenter sees the pointer
            // drawn under the finger, Pencil or trackpad pointer.
            .overlay {
                // As large relative to the slide as the audience sees it, not larger than
                // a fingertip needs (PTR-08).
                PointerMark(
                    location: pointer.visibleLocation(remote: nil),
                    configuration: configuration,
                    slideFrame: CGRect(origin: .zero, size: size),
                    scale: PresenterPointerScale.factor(
                        extent: PointerDrawing(configuration)?.extent,
                        presenterSlide: size,
                        audienceSlide: session.audienceSlideSize
                    )
                )
                .accessibilityHidden(true)
            }
            #else
            // Hover stops while a mouse button is held, so a drag keeps the pointer moving.
            // Simultaneous, so clicks still reach links and videos.
            .simultaneousGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { pointer.presenterMoved(to: $0.location, inSlideOfSize: size) },
                isEnabled: pointer.isShown
            )
            // The mouse pointer over the current slide looks like the
            // pointer the audience sees; in draw mode the canvas keeps its own.
            .pointerStyle(pointer.isShown && !isDrawing ? PointerCursor.style(for: configuration) : nil)
            #endif
    }
}
