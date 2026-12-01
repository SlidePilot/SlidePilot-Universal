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
    func audienceZoomInput(_ session: PresentationSession, in surface: AudienceZoomSurface) -> some View {
        modifier(AudienceZoomInput(session: session, surface: surface))
    }
}

private struct AudienceZoomInput: ViewModifier {
    let session: PresentationSession
    let surface: AudienceZoomSurface
    @State private var size = CGSize.zero

    private var zoom: AudienceZoom { session.zoom }

    func body(content: Content) -> some View {
        if surface == .presentation {
            #if os(macOS)
            // A curtain covers the slide; zooming below it would surprise the audience later.
            input(content, isEnabled: session.curtain == .none)
                .background { AudienceZoomKeys(session: session) }
            #else
            content
            #endif
        } else {
            input(content, isEnabled: true)
                .audienceZoomAccessibility(session)
                .overlay(alignment: .topTrailing) {
                    AudienceZoomButton(session: session)
                        .padding(8)
                }
                .background { AudienceZoomKeys(session: session) }
        }
    }

    private func input(_ content: Content, isEnabled: Bool) -> some View {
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
            .audienceZoomMouse(session, size: size, isEnabled: isEnabled, pansWithDrag: surface != .drawing)
            #else
            .audienceZoomTouch(zoom, size: size, pansWithDrag: surface != .drawing)
            #endif
    }
}

/// The magnification, over the corner of the presenter's current slide while zoomed. A click
/// or tap shows the whole slide again; its context menu has the other commands. The audience
/// does not see it.
private struct AudienceZoomButton: View {
    let session: PresentationSession

    var body: some View {
        let zoom = session.zoom
        // Read here, so the text follows the zoom.
        if zoom.current.isZoomed {
            Button {
                session.showWholeSlide()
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
                ZoomCommandButtons(session: session, hasShortcuts: false)
            }
            .fixedSize()
            // Like a bar button: it must not cover the slide at the largest text sizes.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityShowsLargeContentViewer()
            .help(Text("Show the whole slide"))
            .accessibilityLabel(Text("Actual Size"))
            // Voice Control also answers to the visible text.
            .accessibilityInputLabels([Text("Actual Size"), Text(zoom.target.percentText)])
            .accessibilityValue(Text("Zoom \(zoom.target.percentText)"))
        }
    }
}

/// ⌘= for keyboards where + needs Shift, and ⌘+ and ⌘- for the window: the notes' Bigger and
/// Smaller have the same shortcuts in the menu bar, which would win, but a window's own keys
/// come before it. Hidden buttons, because a menu cannot hide an item and keep its shortcut;
/// not for VoiceOver.
private struct AudienceZoomKeys: View {
    let session: PresentationSession

    var body: some View {
        Group {
            Button("Zoom In") { session.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom In") { session.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { session.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
        }
        // While the notes are edited, the keys belong to the notes (NOTES-05).
        .disabled(session.notes.isEditing)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .focusable(false)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// The zoom gestures of VoiceOver and named actions, also to pan.
    func audienceZoomAccessibility(_ session: PresentationSession) -> some View {
        self
            .accessibilityZoomAction { action in
                switch action.direction {
                case .zoomIn: session.zoomIn()
                case .zoomOut: session.zoomOut()
                @unknown default: break
                }
            }
            .accessibilityActions {
                Button("Zoom In") { session.zoomIn() }
                if session.zoom.isZoomed {
                    Button("Zoom Out") { session.zoomOut() }
                    Button("Actual Size") { session.showWholeSlide() }
                    ForEach(AudienceZoom.Direction.allCases, id: \.self) { direction in
                        Button(direction.title) { session.moveZoom(direction) }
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
