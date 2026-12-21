/// Hands the presentation requests of one window (sheets, alerts, popovers, file dialogs) to
/// SwiftUI one at a time, so none of them reaches UIKit while another is still on its way in.
///
/// SwiftUI on iPadOS and iOS loses a presentation that is requested while a different kind
/// is animating in: UIKit refuses it ("Attempt to present … which is already presenting …")
/// and only logs it. A refused alert, popover or file dialog never shows; a refused sheet
/// also blocks every later sheet of that window until the document is opened again. Sheets
/// among themselves and alerts among themselves are safe, any other pair is not.
///
/// A request is admitted right away while nothing is on its way in, which is the usual
/// case. Otherwise it waits, and SwiftUI gets it once the earlier presentation is fully
/// shown. From there SwiftUI does what it always does with a presentation that is up.
public struct PresentationQueue<Request: Hashable & Sendable, Controller: Hashable & Sendable>: Sendable {
    /// What a window presents at one moment.
    public struct Presentations: Sendable {
        /// The presented view controllers, from the window's root up.
        public var presented: [Controller]
        /// Whether one of them is still animating in.
        public var isPresenting: Bool

        public init(presented: [Controller] = [], isPresenting: Bool = false) {
            self.presented = presented
            self.isPresenting = isPresenting
        }
    }

    /// How long an admitted request may take to show before the next one is admitted. SwiftUI
    /// shows a file dialog a moment after the request, a slow device later still; a request
    /// that never shows (its view is gone) must not hold up the others for good.
    public static var startTimeout: Duration { .seconds(2) }

    /// The request SwiftUI has but may not have shown yet.
    private var starting: Starting?

    private struct Starting: Sendable {
        let request: Request
        let admittedAt: ContinuousClock.Instant
        /// What the window presented at that time; anything new is taken for the request.
        let presentedBefore: Set<Controller>
    }

    public init() {}

    /// Whether no request is on its way, so the queue of a window can be dropped.
    public var isIdle: Bool { starting == nil }

    /// Whether SwiftUI may have the request now. Ask again later after `false`; asking again
    /// after `true` changes nothing.
    public mutating func admit(
        _ request: Request,
        window: Presentations,
        now: ContinuousClock.Instant
    ) -> Bool {
        if let starting, starting.request != request, hasStarted(starting, window: window, now: now) {
            self.starting = nil
        }
        if starting?.request == request { return true }
        guard starting == nil, !window.isPresenting else { return false }
        starting = Starting(request: request, admittedAt: now, presentedBefore: Set(window.presented))
        return true
    }

    /// The request ended: it was dismissed, or its view went away.
    public mutating func withdraw(_ request: Request) {
        if starting?.request == request { starting = nil }
    }

    /// Whether the admitted request is fully shown, or took too long to show.
    private func hasStarted(_ starting: Starting, window: Presentations, now: ContinuousClock.Instant) -> Bool {
        if now - starting.admittedAt >= Self.startTimeout { return true }
        return !window.isPresenting && window.presented.contains { !starting.presentedBefore.contains($0) }
    }
}
