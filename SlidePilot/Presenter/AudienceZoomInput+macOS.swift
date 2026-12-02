#if os(macOS)
import AppKit
import AVKit
import SlidePilotCore
import SwiftUI

extension View {
    /// Trackpad pinch, smart zoom, scrolling and dragging (PRE-03).
    func audienceZoomMouse(
        _ target: some AudienceZoomTarget, size: CGSize, isEnabled: Bool, pansWithDrag: Bool
    ) -> some View {
        modifier(AudienceZoomMouse(target: target, size: size, isEnabled: isEnabled, pansWithDrag: pansWithDrag))
    }
}

private struct AudienceZoomMouse<Target: AudienceZoomTarget>: ViewModifier {
    let target: Target
    let size: CGSize
    let isEnabled: Bool
    let pansWithDrag: Bool
    /// The translation of the running drag that was already applied.
    @State private var applied: CGSize?

    /// Whether the running drag began on a video, whose controls it belongs to.
    @State private var startedOnVideo = false

    private var zoom: AudienceZoom { target.audienceZoom }

    func body(content: Content) -> some View {
        let isPannable = isEnabled && pansWithDrag && zoom.isZoomed
        content
            // Simultaneous, so clicks still reach links and videos, and the pointer follows
            // the mouse while it is shown (PTR-01).
            .simultaneousGesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        if applied == nil { startedOnVideo = Self.isOnVideo(NSApp.currentEvent) }
                        let last = applied ?? .zero
                        applied = value.translation
                        guard !startedOnVideo, target.pansZoomWithDrag, size.width > 0, size.height > 0 else { return }
                        zoom.pan(by: CGSize(
                            width: (value.translation.width - last.width) / size.width,
                            height: (value.translation.height - last.height) / size.height
                        ))
                    }
                    .onEnded { _ in applied = nil },
                isEnabled: isPannable
            )
            .onChange(of: isPannable) { applied = nil }
            // The shown pointer keeps its own look (PTR-06).
            .pointerStyle(isPannable && !target.isPointerShown ? (applied == nil ? .grabIdle : .grabActive) : nil)
            .background {
                if isEnabled {
                    ZoomEventReader(zoom: zoom)
                }
            }
    }
}

private extension AudienceZoomMouse {
    /// Dragging the player's timeline must not move the slide.
    static func isOnVideo(_ event: NSEvent?) -> Bool {
        guard let event, let root = event.window?.contentView?.superview else { return false }
        var view = root.hitTest(event.locationInWindow)
        while let current = view {
            if current is AVPlayerView { return true }
            view = current.superview
        }
        return false
    }
}

/// Reads the trackpad and scroll wheel events over the slide, which SwiftUI does not offer.
/// It only listens, so clicks go to the links, videos and the drawing canvas above it.
private struct ZoomEventReader: NSViewRepresentable {
    let zoom: AudienceZoom

    func makeNSView(context: Context) -> ReaderView {
        ReaderView(zoom: zoom)
    }

    func updateNSView(_ view: ReaderView, context: Context) {}

    /// AppKit may release the view without moving it out of its window first.
    static func dismantleNSView(_ view: ReaderView, coordinator: ()) {
        view.removeMonitor()
    }

    final class ReaderView: NSView {
        private let zoom: AudienceZoom
        private var monitor: Any?

        init(zoom: AudienceZoom) {
            self.zoom = zoom
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
                // Safe: local monitors run on the main thread, before AppKit dispatches the
                // event, so the event never leaves it; assumeIsolated traps otherwise.
                nonisolated(unsafe) let mainEvent = event
                let used = MainActor.assumeIsolated { self?.handled(mainEvent) == true }
                return used ? nil : event
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handled(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil,
                  bounds.width > 0, bounds.height > 0 else { return false }
            let location = convert(event.locationInWindow, from: nil)
            guard bounds.contains(location) else { return false }
            let point = CGPoint(x: location.x / bounds.width, y: location.y / bounds.height)
            switch event.type {
            case .magnify:
                zoom.magnify(by: 1 + event.magnification, at: point)
                return true
            case .smartMagnify:
                zoom.toggle(at: point, animated: !AudienceZoomMotion.isReduced)
                return true
            case .scrollWheel:
                return scrolled(event, at: point)
            default:
                return false
            }
        }

        private func scrolled(_ event: NSEvent, at point: CGPoint) -> Bool {
            // A wheel counts lines, a trackpad or Magic Mouse points.
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : AudienceZoomScroll.pointsPerLine
            if event.modifierFlags.contains(.option) {
                // Not with the momentum: lifting the finger ends the zoom.
                guard event.momentumPhase.isEmpty else { return true }
                // Forward zooms in, whatever the scroll direction setting.
                let forward = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
                zoom.magnify(by: exp(forward * unit * AudienceZoomScroll.zoomPerPoint), at: point)
                return true
            }
            // At 100 % scrolling is free for the window, e.g. to change slides (#174).
            guard zoom.current.isZoomed else { return false }
            zoom.pan(by: CGSize(
                width: event.scrollingDeltaX * unit / bounds.width,
                height: event.scrollingDeltaY * unit / bounds.height
            ))
            return true
        }
    }
}

extension AudienceZoomButtonStyle {
    static let controlSize = ControlSize.regular
}
#endif
