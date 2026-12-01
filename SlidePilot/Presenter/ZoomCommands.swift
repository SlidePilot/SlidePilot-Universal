import Accessibility
import SlidePilotCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension PresentationSession {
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
        let before = zoom.target
        body(zoom, !Self.reducesMotion)
        let after = zoom.target
        guard after.scale != before.scale else { return }
        AccessibilityNotification.Announcement(String(localized: "Zoom \(after.percentText)")).post()
    }

    static var reducesMotion: Bool {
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

/// Zoom In, Zoom Out, Actual Size and Zoomed Area in the Presentation menu (PRE-03).
struct ZoomMenuItems: View {
    @FocusedValue(\.slideNavigation) private var session

    var body: some View {
        ZoomCommandButtons(session: session, hasShortcuts: true)
    }
}

/// The zoom commands of the Presentation menu and of the zoom button on the slide.
struct ZoomCommandButtons: View {
    let session: PresentationSession?
    /// Only the menu bar shows the shortcuts; a second set would clash.
    let hasShortcuts: Bool

    var body: some View {
        // While the notes are edited, ⌘+ and ⌘- change their size (NOTES-05).
        let hasSizeShortcuts = hasShortcuts && session?.notes.isEditing != true
        let isZoomed = session?.zoom.isZoomed == true
        // Zoom In and Out stay on at their limits: a disabled item would hand ⌘+ and ⌘- to
        // the notes' Bigger and Smaller.
        Button("Zoom In", systemImage: "plus.magnifyingglass") { session?.zoomIn() }
            .keyboardShortcut(hasSizeShortcuts ? KeyboardShortcut("+") : nil)
            .disabled(session == nil)
        Button("Zoom Out", systemImage: "minus.magnifyingglass") { session?.zoomOut() }
            .keyboardShortcut(hasSizeShortcuts ? KeyboardShortcut("-") : nil)
            .disabled(session == nil)
        Button("Actual Size", systemImage: "1.magnifyingglass") { session?.showWholeSlide() }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("0") : nil)
            .disabled(!isZoomed)
        Menu {
            ForEach(AudienceZoom.Direction.allCases, id: \.self) { direction in
                Button(direction.title, systemImage: direction.systemImage) { session?.moveZoom(direction) }
                    .keyboardShortcut(hasShortcuts ? KeyboardShortcut(direction.key, modifiers: [.option, .command]) : nil)
            }
        } label: {
            Label("Zoomed Area", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
        }
        // On at 100 % too: while off, ⌥⌘ and an arrow would change the slide.
        .disabled(session == nil)
    }
}
