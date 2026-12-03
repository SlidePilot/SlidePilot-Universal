#if os(macOS)
import AppKit
import SlidePilotCore
import SwiftUI

/// The slide keys for a window in which nothing has the keyboard, like the old app's
/// window-level key handling (NAV-01, CUR-01, #120).
///
/// SwiftUI's key handlers only receive presses while a SwiftUI view is AppKit's first
/// responder. Right after a window opens (also a restored or second one), or once a
/// focused control goes away, the window itself is first responder and the keys would be
/// lost until a click. A focused text field, list or the notes keep their keys: this
/// only sees presses while the window is the first responder, or a view that has no use
/// for these keys (`PassesSlideKeysToWindow`).
struct WindowKeyboardAnchor: NSViewRepresentable {
    /// Handles a press; returns `true` if it was used.
    let handle: (WindowKey) -> Bool

    enum WindowKey {
        /// A slide key (NAV-01); Space and Return end a break first (CUR-04).
        case slide(SlideKey, shift: Bool)
        case period
        /// Escape: ends a break (CUR-04).
        case endBreak
    }

    func makeNSView(context: Context) -> AnchorView {
        AnchorView()
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.handle = handle
    }

    /// AppKit may release the view without moving it out of its window first.
    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.removeMonitor()
    }

    final class AnchorView: NSView {
        var handle: ((WindowKey) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Safe: local monitors run on the main thread, before AppKit dispatches the
                // event, so the event never leaves it; assumeIsolated traps otherwise.
                nonisolated(unsafe) let mainEvent = event
                let used = MainActor.assumeIsolated { self?.handled(mainEvent) == true }
                return used ? nil : event
            }
        }

        // Only listens; clicks go to the slides.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handled(_ event: NSEvent) -> Bool {
            guard let window, event.window === window,
                  window.firstResponder === window || window.firstResponder is PassesSlideKeysToWindow,
                  // ⌘ and ⌃ combinations stay with the menus (e.g. ⌃⌘→).
                  event.modifierFlags.isDisjoint(with: [.command, .control]),
                  let key = Self.key(for: event) else { return false }
            return handle?(key) == true
        }

        /// Arrows with ⌥ count too and with ⇧ change the frame, like the SwiftUI key
        /// handlers (`SlideChangeKeys`); "." only plain, like `blackCurtainKey(_:)`.
        private static func key(for event: NSEvent) -> WindowKey? {
            let isShifted = event.modifierFlags.contains(.shift)
            if let key = slideKey(for: event) {
                // Space, Return, Home and End without ⌥, like the SwiftUI handlers.
                guard !key.isTextKey || !event.modifierFlags.contains(.option),
                      SlideKeyCommand(key: key, shift: isShifted) != nil else { return nil }
                return .slide(key, shift: isShifted)
            }
            if BreakEndKeys.matches(event) { return .endBreak }
            return event.charactersIgnoringModifiers == "."
                && event.modifierFlags.isDisjoint(with: [.shift, .option]) ? .period : nil
        }

        private static func slideKey(for event: NSEvent) -> SlideKey? {
            switch event.specialKey {
            case .leftArrow?: return .left
            case .rightArrow?: return .right
            case .upArrow?: return .up
            case .downArrow?: return .down
            case .pageUp?: return .pageUp
            case .pageDown?: return .pageDown
            case .home?: return .home
            case .end?: return .end
            case .carriageReturn?, .enter?: return .return
            default: return event.charactersIgnoringModifiers == " " ? .space : nil
            }
        }
    }
}

/// An AppKit view that takes the keyboard but leaves the slide keys and "." to its
/// window, like the drawing canvas (#246).
protocol PassesSlideKeysToWindow: NSView {}
#endif
