import SlidePilotCore
import SwiftUI

extension View {
    /// Zooms and pans a slide that shows the zoom of `target` with touch, trackpad, mouse and
    /// VoiceOver (PRE-03): the presenter's current slide, the Mac presentation window or a
    /// remote's current slide (REM-07). What each gesture does on `surface` is
    /// `SlideGestures`. Apply it to the slide itself, so locations are relative to the slide.
    @ViewBuilder
    func audienceZoomInput(_ target: some AudienceZoomTarget, on surface: SlideGestures.Surface) -> some View {
        if surface == .presentation {
            modifier(PresentationZoomInput(target: target))
        } else {
            modifier(AudienceZoomInput(target: target, surface: surface))
        }
    }
}

/// The presenter's current slide and the like: the gestures, the zoom button, the window's
/// keys and VoiceOver.
private struct AudienceZoomInput<Target: AudienceZoomTarget>: ViewModifier {
    let target: Target
    let surface: SlideGestures.Surface

    func body(content: Content) -> some View {
        content
            .modifier(AudienceZoomGestures(target: target, surface: surface))
            .audienceZoomAccessibility(target)
            .overlay(alignment: .topTrailing) {
                AudienceZoomButton(target: target)
                    .padding(8)
            }
            .background { AudienceZoomKeys(target: target, notesHaveTheKeys: target.isEditingNotes) }
    }
}

/// The Mac presentation window; an external display of an iPad takes no input.
private struct PresentationZoomInput<Target: AudienceZoomTarget>: ViewModifier {
    let target: Target

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .modifier(AudienceZoomGestures(target: target, surface: .presentation))
            // The presentation window has no notes; the presenter's stay in their window.
            .background { AudienceZoomKeys(target: target, notesHaveTheKeys: false) }
        #else
        content
        #endif
    }
}

/// Pinch, smart zoom, scrolling, dragging and the hover location for the keyboard.
private struct AudienceZoomGestures<Target: AudienceZoomTarget>: ViewModifier {
    let target: Target
    let surface: SlideGestures.Surface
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
            .audienceZoomMouse(target, on: surface, size: size)
            #else
            .audienceZoomTouch(
                zoom, size: size, dragCanMoveZoomedSlide: target.dragCanMoveZoomedSlide(on: surface)
            ) { [target, surface] isZoomed in
                target.slideGestures(on: surface, isZoomed: isZoomed)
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
