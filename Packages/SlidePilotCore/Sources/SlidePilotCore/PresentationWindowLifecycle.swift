/// The lifecycle of one document's Mac presentation window (DOC-05, DOC-07, DOC-12, PRO-03).
///
/// The app only performs the effects this type returns, so the order of events is decided
/// and tested here: opening a window, closing it to open it on another screen, ending the
/// presentation and closing the document can overlap in any order, and a window that is
/// late must neither be lost nor end a presentation that goes on. Screen rules stay in
/// `PresentationScreenPolicy`; this type only sequences them.
///
/// Screens are identified by any stable ID, so the rules stay testable without AppKit.
public struct PresentationWindowLifecycle<ScreenID: Hashable & Sendable>: Hashable, Sendable {
    /// Where a presentation window opens next.
    public struct Destination: Hashable, Sendable {
        /// The screen of the new presentation window; `nil` leaves the choice to macOS.
        public var screen: ScreenID?
        /// The presenter moves there before the window opens, so the two swap (DOC-12).
        public var presenterScreen: ScreenID?
        /// After a screen change: once the new window is there, the presenter is put back
        /// where it was if macOS moved it (DOC-05).
        public var restoresPresenter: Bool

        public init(screen: ScreenID?, presenterScreen: ScreenID? = nil, restoresPresenter: Bool = false) {
            self.screen = screen
            self.presenterScreen = presenterScreen
            self.restoresPresenter = restoresPresenter
        }
    }

    /// What happens once a window that is still opening has attached.
    public enum AfterOpening: Hashable, Sendable {
        /// It presents.
        case present
        /// End Presentation came while it opened: it closes again.
        case end
        /// Another screen was asked for while it opened: it closes and opens there.
        case reopen(Destination)
    }

    public enum State: Hashable, Sendable {
        /// No presentation window.
        case idle
        /// A window was asked for and has not attached yet.
        case opening(Destination, then: AfterOpening)
        /// The window is there; `on` is the screen it was opened on or last seen on.
        case presenting(on: ScreenID?)
        /// The window closes to open again at the destination. No time limit: the new
        /// window opens once the old one is gone, and End Presentation works meanwhile.
        case closingForReopen(Destination)
        /// The window closes and the presentation ends with it.
        case ending
    }

    public enum Event: Hashable, Sendable {
        /// Start Presentation (or opening a document with a second screen).
        case start(Destination)
        /// A presentation window of this document reported itself.
        case windowAttached
        /// The presentation window closed (by the user, by End Presentation or for a reopen).
        case windowClosed
        /// A window that was asked for has not attached in a long time (`openingTimeout`).
        /// Without this the presentation would count as running with no window, and neither
        /// Start nor End Presentation would do anything until the document closes.
        case windowDidNotOpen
        /// End Presentation.
        case end
        /// The presentation should move: a screen change or Presentation Display (DOC-12).
        case reopen(Destination)
        /// The document (its presenter window) closed.
        case documentClosed
        /// The presentation window is on this screen now, for example after the user moved
        /// its full-screen Space in Mission Control. Only send it while the connected screens
        /// are the ones handled last, so a move by macOS during a screen change is not taken.
        case windowMoved(to: ScreenID)
    }

    public enum Effect: Hashable, Sendable {
        /// Start a new trial of the audience output (PRO-03).
        case startTrial
        /// End the trial. The Mac keeps an offer the hidden presenter could not show yet,
        /// except when the document closes.
        case stopTrial(keepingPendingOffer: Bool)
        case movePresenter(to: ScreenID)
        /// The presenter's current place is the one to keep after screen changes.
        case rememberPresenterPlace
        /// Ask SwiftUI for a new presentation window on this screen.
        case openWindow(on: ScreenID?)
        /// The window that attached becomes the document's presentation window.
        case adoptWindow
        /// Close the window that attached without adopting it: nothing asked for it.
        case rejectWindow
        /// Enter full screen and hand out the keyboard (DOC-05, DOC-06).
        case setUpWindow
        /// Put the presenter back where it was before the screen change and remember its
        /// place, once the new window has settled.
        case restorePresenterPlace
        /// Bring the running presentation to the front.
        case showWindow
        /// Close the adopted presentation window.
        case closeWindow
    }

    /// The window that gets the keyboard, or that the user works in.
    public enum Window: Hashable, Sendable {
        case presenter
        case presentation
    }

    public private(set) var state: State

    /// How long a requested window may take to attach before `windowDidNotOpen` gives up on
    /// it. Far longer than SwiftUI takes, so only a window that never comes runs into it.
    public static var openingTimeout: Duration { .seconds(10) }

    public init(state: State = .idle) {
        self.state = state
    }

    /// Whether the document presents, for Start and End Presentation (DOC-05): in every
    /// state except `idle`, so opening, moving and ending count as running.
    public var isRunning: Bool {
        state != .idle
    }

    /// Whether the presentation window is there and presents.
    public var isPresenting: Bool {
        if case .presenting = state { return true }
        return false
    }

    /// The screen the presentation is on, or will open on; `nil` while nothing presents or
    /// while it ends.
    public var screen: ScreenID? {
        switch state {
        case .idle, .ending:
            nil
        case .opening(let destination, then: .present):
            destination.screen
        case .opening(_, then: .reopen(let destination)), .closingForReopen(let destination):
            destination.screen
        case .opening(_, then: .end):
            nil
        case .presenting(let screen):
            screen
        }
    }

    /// The presentation's screen for decisions about the presenter: where the window is,
    /// since the user may have moved its Space, else where it is about to be.
    public func presentationScreen(windowScreen: ScreenID?) -> ScreenID? {
        if isPresenting, let windowScreen { return windowScreen }
        return screen
    }

    /// Handles `event` and returns the effects to perform, in order.
    public mutating func handle(_ event: Event) -> [Effect] {
        switch (state, event) {
        // The document closes: whatever happens, the presentation ends and its trial with it.
        case (_, .documentClosed):
            state = .idle
            return [.closeWindow, .stopTrial(keepingPendingOffer: false)]

        // A window nothing waits for (restored, late, or one too many) is closed again.
        case (.idle, .windowAttached), (.presenting, .windowAttached),
             (.closingForReopen, .windowAttached), (.ending, .windowAttached):
            return [.rejectWindow]

        case (.idle, .start(let destination)):
            state = .opening(destination, then: .present)
            var effects: [Effect] = [.startTrial]
            if let presenterScreen = destination.presenterScreen {
                effects.append(.movePresenter(to: presenterScreen))
            }
            return effects + [.rememberPresenterPlace, .openWindow(on: destination.screen)]
        case (.presenting, .start):
            return [.showWindow]
        case (.opening, .start), (.closingForReopen, .start), (.ending, .start):
            // Already running: a second ⌥⌘P or double click starts nothing.
            return []

        case (.opening(let destination, let next), .windowAttached):
            switch next {
            case .present:
                state = .presenting(on: destination.screen)
                return [.adoptWindow, .setUpWindow] + (destination.restoresPresenter ? [.restorePresenterPlace] : [])
            case .end:
                state = .ending
                return [.adoptWindow, .closeWindow]
            case .reopen(let target):
                state = .closingForReopen(target)
                return [.adoptWindow, .closeWindow]
            }

        // A window closed before it reported itself: as if it attached and closed.
        case (.opening(_, .reopen(let target)), .windowClosed), (.closingForReopen(let target), .windowClosed):
            state = .opening(target, then: .present)
            return Self.open(target)
        case (.opening, .windowClosed), (.presenting, .windowClosed), (.ending, .windowClosed):
            state = .idle
            return [.stopTrial(keepingPendingOffer: true)]
        case (.idle, .windowClosed):
            return []

        // Nothing came: the presentation is over, and a late window is rejected as stray.
        case (.opening, .windowDidNotOpen):
            state = .idle
            return [.stopTrial(keepingPendingOffer: true)]
        case (_, .windowDidNotOpen):
            return []

        case (.opening(let destination, _), .end):
            state = .opening(destination, then: .end)
            return []
        case (.presenting, .end):
            state = .ending
            return [.closeWindow]
        case (.closingForReopen, .end):
            // The window is closing already; the presentation ends with it.
            state = .ending
            return []
        case (.idle, .end), (.ending, .end):
            return []

        case (.opening(let destination, .present), .reopen(let target)),
             (.opening(let destination, .reopen), .reopen(let target)):
            state = .opening(destination, then: .reopen(target))
            return []
        case (.presenting, .reopen(let target)):
            state = .closingForReopen(target)
            return [.closeWindow]
        case (.closingForReopen, .reopen(let target)):
            // Only the destination changes; the window is closing already.
            state = .closingForReopen(target)
            return []
        case (.idle, .reopen), (.opening(_, .end), .reopen), (.ending, .reopen):
            return []

        case (.presenting, .windowMoved(let screen)):
            state = .presenting(on: screen)
            return []
        case (_, .windowMoved):
            return []
        }
    }

    /// Opens a window at `destination`, the presenter moving there first if asked.
    private static func open(_ destination: Destination) -> [Effect] {
        guard let presenterScreen = destination.presenterScreen else {
            return [.openWindow(on: destination.screen)]
        }
        // The new place is the one to keep after screen changes.
        return [.movePresenter(to: presenterScreen), .rememberPresenterPlace, .openWindow(on: destination.screen)]
    }

    // MARK: Keyboard and the hidden presenter (DOC-06)

    /// The window that gets the keyboard when the presentation is set up, shown again or
    /// after a screen change. A presentation on the presenter's screen keeps it: its
    /// full-screen Space hides the presenter, where keys and File ▸ Close would act on a
    /// window nobody sees.
    public static func keyboardWindow(presentationScreen: ScreenID?, presenterScreen: ScreenID?) -> Window {
        PresentationScreenPolicy.presentationHidesPresenter(
            presentationScreen: presentationScreen,
            presenterScreen: presenterScreen
        ) ? .presentation : .presenter
    }

    /// Whether the presenter counts as hidden behind its presentation, so sheets that must be
    /// seen wait (PRO-03). Going to the presenter's Space shows it again; going back to the
    /// presentation hides it. `keyWindow` is `nil` when another window has the keyboard;
    /// then nothing changes.
    public func presenterIsHidden(
        presentationScreen: ScreenID?,
        presenterScreen: ScreenID?,
        keyWindow: Window?,
        wasHidden: Bool
    ) -> Bool {
        guard isRunning else { return false }
        switch keyWindow {
        case .presenter:
            return false
        case .presentation:
            return PresentationScreenPolicy.presentationHidesPresenter(
                presentationScreen: presentationScreen,
                presenterScreen: presenterScreen
            )
        case nil:
            return wasHidden
        }
    }

    /// Whether to ask for full screen once more: macOS ignores the request while the new
    /// window is not ready, and then the presentation would stay a normal window. Only once
    /// no transition has started, since a second toggle during one would leave full screen.
    public func retriesFullScreen(isFullScreen: Bool, didStartEntering: Bool) -> Bool {
        isPresenting && !isFullScreen && !didStartEntering
    }
}
