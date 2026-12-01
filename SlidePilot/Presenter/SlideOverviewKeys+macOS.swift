#if os(macOS)
import AppKit
import SwiftUI

/// Takes the keyboard for the slide overview (LAY-11). SwiftUI focus cannot: usually the
/// window itself is AppKit's first responder, and `WindowKeyboardAnchor` then changes the
/// slide with the arrow keys before SwiftUI sees them (#120). So this view becomes the first
/// responder while the overview is open; closing it gives the keyboard back to the window.
struct SlideOverviewKeyView: NSViewRepresentable {
    /// Handles a press; returns `true` if it was used.
    let handle: (SlideOverviewKey) -> Bool

    func makeNSView(context: Context) -> KeyView {
        KeyView()
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.handle = handle
    }

    /// AppKit may release the view without moving it out of its window first.
    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.stop()
    }

    final class KeyView: NSView {
        var handle: ((SlideOverviewKey) -> Bool)?
        private var monitor: Any?
        private var responderObservation: NSKeyValueObservation?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Safe: local monitors run on the main thread, before AppKit dispatches the
                // event, so the event never leaves it; assumeIsolated traps otherwise.
                nonisolated(unsafe) let mainEvent = event
                let used = MainActor.assumeIsolated { self?.handled(mainEvent) == true }
                return used ? nil : event
            }
            // Also takes the keyboard when a text field that had it goes away (the
            // navigator's page field) and from the notes, which the overview hides.
            responderObservation = window.observe(\.firstResponder) { [weak self] _, _ in
                // Not during the change itself.
                Task { @MainActor in self?.takeKeyboard() }
            }
            // Opening takes the keyboard from any view, once the view hierarchy is settled.
            Task { [weak self] in self?.window?.makeFirstResponder(self) }
        }

        // Only listens; clicks go to the thumbnails.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            responderObservation?.invalidate()
            responderObservation = nil
        }

        private func takeKeyboard() {
            guard let window else { return }
            let isNotes = (window.firstResponder as? NSTextView)?.isFieldEditor == false
            guard isNotes || window.firstResponder === window else { return }
            window.makeFirstResponder(self)
        }

        private func handled(_ event: NSEvent) -> Bool {
            guard let window, event.window === window,
                  // A click between the thumbnails gives the keyboard to the presenter, which
                  // must not change the slide with the arrows either. Only text keeps its keys.
                  !(window.firstResponder is NSText),
                  // ⌘, ⌃ and VoiceOver's ⌃⌥ combinations stay with the system and the menus.
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  let key = Self.key(for: event) else { return false }
            return handle?(key) == true
        }

        private static func key(for event: NSEvent) -> SlideOverviewKey? {
            switch event.specialKey {
            case .leftArrow?: .move(.left)
            case .rightArrow?: .move(.right)
            case .upArrow?: .move(.up)
            case .downArrow?: .move(.down)
            case .pageUp?: .previousSlide
            case .pageDown?: .nextSlide
            case .carriageReturn?, .enter?: .choose
            default:
                switch event.charactersIgnoringModifiers {
                case "\u{1B}": .close
                // Like `WindowKeyboardAnchor`, "." only without Shift.
                case "." where !event.modifierFlags.contains(.shift): .blackScreen
                default: nil
                }
            }
        }
    }
}
#endif
