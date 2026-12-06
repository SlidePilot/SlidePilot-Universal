import SlidePilotCore
import SwiftUI

/// Where the zoomed slide is shown, which decides what a drag on it means (PRE-03).
enum AudienceZoomSurface {
    /// The presenter's current slide.
    case presenter
    /// The current slide in draw mode: a drag draws.
    case drawing
    /// The Mac presentation window; an external display of an iPad takes no input.
    case presentation
}

extension View {
    /// Zooms and pans the current slide with touch, trackpad, mouse and VoiceOver (PRE-03).
    /// Apply it to the `SlideSurface` itself, so locations are relative to the slide.
    @ViewBuilder
    func audienceZoomInput(_ session: PresentationSession, in surface: AudienceZoomSurface) -> some View {
        if surface == .presentation {
            modifier(PresentationZoomInput(session: session))
        } else {
            modifier(AudienceZoomInput(target: session, pansWithDrag: surface != .drawing, swipesWithTwoFingers: true))
        }
    }

    /// The same input, button and keys on a slide that shows the zoom of `target`, such as
    /// a remote's current slide (REM-07). A drag pans while zoomed.
    func audienceZoomInput(_ target: some AudienceZoomTarget) -> some View {
        modifier(AudienceZoomInput(target: target, pansWithDrag: true, swipesWithTwoFingers: false))
    }
}

/// The presenter's current slide and the like: the gestures, the zoom button, the window's
/// keys and VoiceOver.
private struct AudienceZoomInput<Target: AudienceZoomTarget>: ViewModifier {
    let target: Target
    let pansWithDrag: Bool
    /// The presenter's slide also takes two-finger swipes (NAV-10), so a pinch waits for them.
    let swipesWithTwoFingers: Bool

    func body(content: Content) -> some View {
        content
            .modifier(AudienceZoomGestures(
                target: target, isEnabled: true, pansWithDrag: pansWithDrag, swipesWithTwoFingers: swipesWithTwoFingers
            ))
            .audienceZoomAccessibility(target)
            .overlay(alignment: .topTrailing) {
                AudienceZoomButton(target: target)
                    .padding(8)
            }
            .background { AudienceZoomKeys(target: target, notesHaveTheKeys: target.isEditingNotes) }
    }
}

/// The Mac presentation window; an external display of an iPad takes no input.
private struct PresentationZoomInput: ViewModifier {
    let session: PresentationSession

    func body(content: Content) -> some View {
        #if os(macOS)
        // A curtain covers the slide and a freeze holds it (CUR-05); zooming below them
        // would surprise the audience later.
        content
            .modifier(AudienceZoomGestures(
                target: session, isEnabled: session.curtain == .none && !session.curtainState.isFrozen,
                pansWithDrag: true, swipesWithTwoFingers: false
            ))
            // The presentation window has no notes; the presenter's stay in their window.
            .background { AudienceZoomKeys(target: session, notesHaveTheKeys: false) }
        #else
        content
        #endif
    }
}

/// Pinch, smart zoom, scrolling, dragging and the hover location for the keyboard.
private struct AudienceZoomGestures<Target: AudienceZoomTarget>: ViewModifier {
    let target: Target
    let isEnabled: Bool
    let pansWithDrag: Bool
    let swipesWithTwoFingers: Bool
    @State private var size = CGSize.zero

    private var zoom: AudienceZoom { target.audienceZoom }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    zoom.hoverLocation = PointerState.relativeLocation(of: location, inSlideOfSize: size)
                case .ended:
                    zoom.hoverLocation = nil
                }
            }
            .onDisappear { zoom.hoverLocation = nil }
            #if os(macOS)
            .audienceZoomMouse(target, size: size, isEnabled: isEnabled, pansWithDrag: pansWithDrag)
            #else
            .audienceZoomTouch(zoom, size: size, pansWithDrag: pansWithDrag, waitsForSwipe: swipesWithTwoFingers) { [target] in
                target.pansZoomWithDrag
            }
            #endif
    }
}

/// The magnification, over the corner of the presenter's current slide while zoomed. A click
/// or tap shows the whole slide again; its context menu has the other commands. The audience
/// does not see it.
private struct AudienceZoomButton<Target: AudienceZoomTarget>: View {
    let target: Target

    var body: some View {
        let zoom = target.audienceZoom
        // Read here, so the text follows the zoom.
        if zoom.current.isZoomed {
            Button {
                target.showWholeSlide()
            } label: {
                Label {
                    Text(zoom.target.percentText)
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }
                .labelStyle(.titleAndIcon)
            }
            // Prominent: its tint is readable over any slide, plain glass in dark mode is not.
            .buttonStyle(.glassProminent)
            .controlSize(AudienceZoomButtonStyle.controlSize)
            .contextMenu {
                ZoomCommandButtons(target: target, hasShortcuts: false)
            }
            .fixedSize()
            // Like a bar button: it must not cover the slide at the largest text sizes.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityShowsLargeContentViewer()
            .help(Text("Show the whole slide"))
            .accessibilityLabel(Text("Show Whole Slide"))
            // Voice Control also answers to the visible text.
            .accessibilityInputLabels([Text("Show Whole Slide"), Text(zoom.target.percentText)])
            .accessibilityValue(Text("Zoom \(zoom.target.percentText)"))
        }
    }
}

/// ⌘= for keyboards where + needs Shift, and ⌘+ and ⌘- for the window: the notes' Bigger and
/// Smaller have the same shortcuts in the menu bar, which would win, but a window's own keys
/// come before it. Hidden buttons, because a menu cannot hide an item and keep its shortcut;
/// not for VoiceOver.
private struct AudienceZoomKeys<Target: AudienceZoomTarget>: View {
    let target: Target
    let notesHaveTheKeys: Bool

    var body: some View {
        Group {
            Button("Zoom In") { target.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom In") { target.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { target.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
        }
        // While the notes are edited, the keys belong to the notes (NOTES-05).
        .disabled(notesHaveTheKeys)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .focusable(false)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// The zoom gestures of VoiceOver and named actions, also to pan.
    func audienceZoomAccessibility(_ target: some AudienceZoomTarget) -> some View {
        self
            .accessibilityZoomAction { action in
                switch action.direction {
                case .zoomIn: target.zoomIn()
                case .zoomOut: target.zoomOut()
                @unknown default: break
                }
            }
            .accessibilityActions {
                Button("Zoom In") { target.zoomIn() }
                if target.audienceZoom.isZoomed {
                    Button("Zoom Out") { target.zoomOut() }
                    Button("Show Whole Slide") { target.showWholeSlide() }
                    ForEach(AudienceZoom.Direction.allCases, id: \.self) { direction in
                        Button(direction.title) { target.moveZoom(direction) }
                    }
                }
            }
    }
}

/// `controlSize` depends on the platform.
enum AudienceZoomButtonStyle {}

/// How far scrolling zooms and pans.
enum AudienceZoomScroll {
    /// One wheel click (about 10 points) is roughly a tenth larger or smaller.
    static let zoomPerPoint = 0.01
    static let pointsPerLine: CGFloat = 10
}
