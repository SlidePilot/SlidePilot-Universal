#if os(macOS)
import AppKit
import SlidePilotCore
import SwiftUI

/// The keys for a window in which nothing has the keyboard (NAV-01, CUR-01).
///
/// SwiftUI's key handlers only receive presses while a SwiftUI view is AppKit's first
/// responder. Right after a window opens (also a restored or second one), or once a
/// focused control goes away, the window itself is first responder and the keys would be
/// lost until a click. A focused text field, list or the notes keep their keys: this
/// only sees presses while the window is the first responder, or a view that has no use
/// for these keys (`PassesSlideKeysToWindow`). The key rules decide what a press does, as
/// for the SwiftUI handlers (`windowKeys`).
struct WindowKeyboardAnchor: NSViewRepresentable {
    /// Handles a press and whether it repeats a held key; returns `true` if it was used.
    let handle: (InputKey, _ isRepeat: Bool) -> Bool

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
        var handle: ((InputKey, Bool) -> Bool)?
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
                  let key = InputKey(event) else { return false }
            return handle?(key, event.isARepeat) == true
        }
    }
}

/// An AppKit view that takes the keyboard but leaves the slide keys, "." and Esc to its
/// window, like the drawing canvas (#246).
protocol PassesSlideKeysToWindow: NSView {}
#endif
