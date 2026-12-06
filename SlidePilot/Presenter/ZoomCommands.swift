import Accessibility
import SlidePilotCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What the zoom input, the zoom button and the zoom commands act on: the presenter's
/// session, or a remote control that zooms the host's audience view (PRE-03, REM-07).
@MainActor
protocol AudienceZoomTarget: AnyObject {
    /// The zoom that gestures and commands change.
    var audienceZoom: AudienceZoom { get }
    /// While notes are edited, ⌘+ and ⌘- change their size instead (NOTES-05).
    var isEditingNotes: Bool { get }
    /// While the pointer is shown, the mouse pointer over the slide keeps its look (PTR-06).
    var isPointerShown: Bool { get }
    /// What the gesture rules need to know besides the zoom (`SlideGestures`).
    var isDrawing: Bool { get }
    /// Whether the current touch is the second touch of a double tap (PTR-01, REM-07).
    var isSecondTouch: Bool { get }
    /// Whether a curtain covers the audience's slide or a freeze holds it (CUR-05).
    var isCovered: Bool { get }
}

extension PresentationSession: AudienceZoomTarget {
    var isEditingNotes: Bool { notes.isEditing }
    var isPointerShown: Bool { pointer.isShown }
    var audienceZoom: AudienceZoom { zoom }
    var isDrawing: Bool { drawing.isActive }
    var isSecondTouch: Bool { touchIsSecondOfDoubleTap }
    var isCovered: Bool { curtain != .none || curtainState.isFrozen }
}

extension AudienceZoomTarget {
    /// What each gesture on `surface` does now (`SlideGestures`). `isZoomed` and
    /// `isSecondTouch` default to what the slide shows and the touch is.
    func slideGestures(
        on surface: SlideGestures.Surface, isZoomed: Bool? = nil, isSecondTouch: Bool? = nil
    ) -> SlideGestures {
        SlideGestures(on: surface, SlideGestures.State(
            isZoomed: isZoomed ?? audienceZoom.current.isZoomed, isEditingNotes: isEditingNotes,
            isDrawing: isDrawing, isSecondTouch: isSecondTouch ?? self.isSecondTouch, isCovered: isCovered
        ))
    }

    /// Whether a one-finger drag on `surface` can move the slide once it is zoomed. The
    /// recognizer stays on for the whole touch; the second touch is asked when a drag begins.
    func dragCanMoveZoomedSlide(on surface: SlideGestures.Surface) -> Bool {
        slideGestures(on: surface, isZoomed: true, isSecondTouch: false).oneFingerDrag == .moveZoomedSlide
    }
}

extension AudienceZoomTarget {
    // The zoom commands of the menu, keyboard and VoiceOver (PRE-03).

    func zoomIn() {
        command { $0.zoomIn(animated: $1) }
    }

    func zoomOut() {
        command { $0.zoomOut(animated: $1) }
    }

    func showWholeSlide() {
        command { $0.showWholeSlide(animated: $1) }
    }

    func moveZoom(_ direction: AudienceZoom.Direction) {
        command { $0.move(direction, animated: $1) }
    }

    /// Animated unless Reduce Motion is on; VoiceOver hears the new magnification.
    private func command(_ body: (AudienceZoom, Bool) -> Void) {
        let before = audienceZoom.target
        body(audienceZoom, !AudienceZoomMotion.isReduced)
        let after = audienceZoom.target
        guard after.scale != before.scale else { return }
        AccessibilityNotification.Announcement(String(localized: "Zoom \(after.percentText)")).post()
    }
}

enum AudienceZoomMotion {
    /// Zoom changes jump instead of animating.
    static var isReduced: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
}

extension SlideZoom {
    /// "250 %", as the language writes it.
    var percentText: String {
        (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)))
    }
}

extension AudienceZoom.Direction {
    var title: LocalizedStringKey {
        switch self {
        case .left: "Move Left"
        case .right: "Move Right"
        case .up: "Move Up"
        case .down: "Move Down"
        }
    }

    var systemImage: String {
        switch self {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .up: "arrow.up"
        case .down: "arrow.down"
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .left: .leftArrow
        case .right: .rightArrow
        case .up: .upArrow
        case .down: .downArrow
        }
    }
}

/// Zoom In, Zoom Out, Show Whole Slide and Zoomed Area in the Presentation menu (PRE-03).
/// In a remote window they zoom the host's audience view (REM-07).
struct ZoomMenuItems: View {
    @FocusedValue(\.slideNavigation) private var session
    @FocusedValue(\.remoteSlideNavigation) private var remote
    /// Only while the notes of the focused window are edited: a click into the Mac
    /// presentation window leaves the presenter's notes in edit state (NAV-01).
    @FocusedValue(\.notesTextActions) private var notesActions

    var body: some View {
        ZoomCommandButtons(
            target: session ?? remote.flatMap { $0.canZoom ? $0 : nil },
            hasShortcuts: true,
            notesHaveSizeKeys: notesActions != nil
        )
    }
}

/// The zoom commands of the Presentation menu and of the zoom button on the slide.
struct ZoomCommandButtons: View {
    let target: (any AudienceZoomTarget)?
    /// Only the menu bar shows the shortcuts; a second set would clash.
    let hasShortcuts: Bool
    /// While the notes of the focused window are edited, ⌘+ and ⌘- change their size
    /// (NOTES-05).
    var notesHaveSizeKeys = false

    var body: some View {
        let hasSizeShortcuts = hasShortcuts && !notesHaveSizeKeys
        let isZoomed = target?.audienceZoom.isZoomed == true
        // Zoom In and Out stay on at their limits: a disabled item would hand ⌘+ and ⌘- to
        // the notes' Bigger and Smaller.
        Button("Zoom In", systemImage: "plus.magnifyingglass") { target?.zoomIn() }
            .keyboardShortcut(hasSizeShortcuts ? KeyboardShortcut("+") : nil)
            .disabled(target == nil)
        Button("Zoom Out", systemImage: "minus.magnifyingglass") { target?.zoomOut() }
            .keyboardShortcut(hasSizeShortcuts ? KeyboardShortcut("-") : nil)
            .disabled(target == nil)
        Button("Show Whole Slide", systemImage: "1.magnifyingglass") { target?.showWholeSlide() }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("0") : nil)
            .disabled(!isZoomed)
        Menu {
            ForEach(AudienceZoom.Direction.allCases, id: \.self) { direction in
                Button(direction.title, systemImage: direction.systemImage) { target?.moveZoom(direction) }
                    .keyboardShortcut(hasShortcuts ? KeyboardShortcut(direction.key, modifiers: [.option, .command]) : nil)
            }
        } label: {
            Label("Zoomed Area", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
        }
        // On at 100 % too: while off, ⌥⌘ and an arrow would change the slide.
        .disabled(target == nil)
    }
}
